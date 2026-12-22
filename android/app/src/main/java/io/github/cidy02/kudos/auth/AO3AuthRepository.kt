package io.github.cidy02.kudos.auth

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class AO3AuthRepository(
    private val sessionStore: AO3SessionStore,
    private val cookieStore: AO3CookieStore,
    private val cookieJar: AO3CookieJar = AO3CookieJar(),
    private val sessionValidator: AO3SessionValidating? = null,
    private val commentDraftStore: io.github.cidy02.kudos.network.ao3.comments.CommentDraftStore? = null
) {
    private val mutableState = MutableStateFlow<AO3AuthState>(AO3AuthState.Restoring)
    val state: StateFlow<AO3AuthState> = mutableState.asStateFlow()

    private val mutableNoticeMessage = MutableStateFlow<String?>(null)
    val noticeMessage: StateFlow<String?> = mutableNoticeMessage.asStateFlow()

    private val mutableSessionHealth = MutableStateFlow<AO3SessionHealth>(AO3SessionHealth.Unknown)
    /**
     * Orthogonal to [state]: confidence that an already-held session is still live.
     * Driven by launch-time [restoreSession] validation and on-demand [verifySession].
     */
    val sessionHealth: StateFlow<AO3SessionHealth> = mutableSessionHealth.asStateFlow()

    private var currentSession: AO3Session? = null
    private var didRestore = false

    /**
     * Bumped on every identity transition (restore start, login start, logout,
     * expiry clear, successful verify-refresh). Continuations that captured an
     * older generation must not write session state or install cookies.
     * Port of iOS `AO3AuthService.sessionGeneration`.
     */
    private var sessionGeneration: Int = 0
    private val mutableGeneration = MutableStateFlow(0)
    val generation: StateFlow<Int> = mutableGeneration.asStateFlow()

    /**
     * Short critical-section lock for generation check + session mutation.
     * Never held across network validation — only around local apply/clear.
     */
    private val sessionMutex = Mutex()

    /**
     * Loads the persisted session once per process. When a [sessionValidator]
     * is configured, GETs a cheap AO3 page with the stored cookies:
     * - clearly logged-out → clear session ([AO3AuthState.Expired])
     * - network / non-AO3 failure → keep session (offline-preserving)
     * - logged-in → optionally refresh cookies/username and sign in
     */
    suspend fun restoreSession() {
        if (didRestore) return
        didRestore = true
        try { readAndCheckSavedSession() } finally { savedSessionRead.complete(Unit) }
    }

    private val savedSessionRead = kotlinx.coroutines.CompletableDeferred<Unit>()

    /**
     * Returns once [restoreSession] has put the saved session back, or found there is none: the
     * file's read, not its check against AO3, which can take as long as the network does.
     *
     * The session's generation is advanced when the restore *starts*, so a page that reloads on
     * that asks AO3 before the session is there and is told to log in. The app draws no page
     * until this returns, so no page is in that position.
     */
    suspend fun awaitSavedSession() = savedSessionRead.await()

    /** A warm screenshot launch can enter the fixture session after an ordinary signed-out launch. */
    internal suspend fun useDebugDemoSession() {
        if (io.github.cidy02.kudos.BuildConfig.DEBUG &&
            io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive &&
            io.github.cidy02.kudos.network.ao3.DemoNetwork.signedIn &&
            mutableState.value != AO3AuthState.SignedIn("AO3_Reader")) {
            readAndCheckSavedSession()
        }
    }

    private suspend fun readAndCheckSavedSession() {
        // Design review only (iOS AO3AuthService `DemoNetworkBlock.demoSignedIn`): a local demo
        // session; every AO3 request in the demo is answered by the fixtures.
        if (io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive &&
            io.github.cidy02.kudos.network.ao3.DemoNetwork.signedIn
        ) {
            sessionMutex.withLock {
                advanceSessionGenerationLocked()
                val demoCookie = AO3StoredCookie(
                    name = AO3StoredCookie.SessionCookieName,
                    value = "demo",
                    domain = "archiveofourown.org",
                    path = "/"
                )
                currentSession = AO3Session(username = "AO3_Reader", cookies = listOf(demoCookie))
                mutableState.value = AO3AuthState.SignedIn("AO3_Reader")
            }
            return
        }
        val expectedGeneration = sessionMutex.withLock {
            mutableState.value = AO3AuthState.Restoring
            advanceSessionGenerationLocked()
        }

        // A previous logout/expiry couldn't fully clear the durable store.
        // Retry delete, but never restore a leftover blob this launch.
        if (sessionStore.isRemovalPending()) {
            retryPendingRemoval()
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) return
                currentSession = null
                mutableState.value = AO3AuthState.SignedOut
                mutableSessionHealth.value = AO3SessionHealth.Unknown
            }
            return
        }

        // sessionStore.load() only guarantees catching malformed-content errors
        // (IllegalArgumentException/SerializationException) internally; a plain
        // IOException (corrupt/half-written file, disk error) must not crash
        // launch — fall back to signed-out, same as a missing session.
        val restored = try {
            sessionStore.load()?.identityOnly()
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }
        if (restored == null || !restored.hasSessionCookie()) {
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) return
                currentSession = null
                mutableState.value = AO3AuthState.SignedOut
                mutableSessionHealth.value = AO3SessionHealth.Unknown
            }
            return
        }

        sessionMutex.withLock {
            if (sessionGeneration != expectedGeneration) return
            currentSession = restored
            // Install under the lock so a concurrent logout cannot clear cookies
            // only to have this continuation reinstall them immediately after.
            cookieStore.install(restored)
        }
        savedSessionRead.complete(Unit)

        val validator = sessionValidator
        if (validator == null) {
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) return
                mutableState.value = AO3AuthState.SignedIn(restored.username)
                mutableSessionHealth.value = AO3SessionHealth.Unknown
            }
            return
        }

        try {
            when (val validation = validator.validate(restored)) {
                is AO3SessionValidation.Valid -> {
                    sessionMutex.withLock {
                        if (sessionGeneration != expectedGeneration) return
                        if (currentSession != restored) return
                        applyValidSessionLocked(validation.session, markHealthy = true)
                    }
                }
                AO3SessionValidation.Expired -> {
                    sessionMutex.withLock {
                        if (sessionGeneration != expectedGeneration) return
                        expireSessionLocked()
                    }
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            // Connectivity or non-definitive response — keep the saved session.
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) return
                if (currentSession != restored) return
                mutableState.value = AO3AuthState.SignedIn(restored.username)
                mutableSessionHealth.value = AO3SessionHealth.Unreachable
            }
        }
    }

    /**
     * On-demand re-validation of the stored session, driven by the account UI's
     * "Verify Session" control. Unlike [restoreSession] (single-shot at launch),
     * this can run whenever the user asks. Mirrors restore's valid/expired/
     * transient handling: a transient failure keeps the session and reports
     * [AO3SessionHealth.Unreachable] rather than logging the user out.
     *
     * Captures [sessionGeneration] before the network call; after return, the
     * check-plus-apply runs under [sessionMutex] so a concurrent [logout] that
     * advanced the generation cannot be overwritten by this continuation.
     */
    suspend fun verifySession() {
        val (session, expectedGeneration) = sessionMutex.withLock {
            val current = currentSession
            if (current == null || mutableState.value !is AO3AuthState.SignedIn) {
                mutableSessionHealth.value = AO3SessionHealth.Unknown
                return
            }
            current to sessionGeneration
        }
        val validator = sessionValidator
        if (validator == null) {
            // No live check available — leave health as-is / unknown.
            mutableSessionHealth.value = AO3SessionHealth.Unknown
            return
        }

        sessionMutex.withLock {
            if (sessionGeneration != expectedGeneration) return
            mutableSessionHealth.value = AO3SessionHealth.Verifying
        }
        try {
            // Network — intentionally outside the mutex so logout is not stalled.
            when (val validation = validator.validate(session)) {
                is AO3SessionValidation.Valid -> {
                    sessionMutex.withLock {
                        if (sessionGeneration != expectedGeneration) return
                        if (currentSession != session) return
                        // Bump generation so any other in-flight continuation
                        // that captured the pre-refresh generation goes stale.
                        moveUnnamedDraftsLocked(validation.session, expectedGeneration)
                        advanceSessionGenerationLocked()
                        applyValidSessionLocked(validation.session, markHealthy = true)
                    }
                }
                AO3SessionValidation.Expired -> {
                    sessionMutex.withLock {
                        if (sessionGeneration != expectedGeneration) return
                        expireSessionLocked()
                    }
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            // Transient (offline / server hiccup): keep the session, flag unverified.
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) return
                mutableSessionHealth.value = AO3SessionHealth.Unreachable
            }
        }
    }

    suspend fun acceptWebLogin(username: String): AO3Result<AO3Session> {
        val expectedGeneration = sessionMutex.withLock {
            mutableState.value = AO3AuthState.SigningIn
            advanceSessionGenerationLocked()
        }
        return try {
            acceptWebLogin(username, expectedGeneration)
        } catch (cancelled: CancellationException) {
            // The login screen went away mid-capture: nothing was saved, and "Signing in" must
            // not stay on screen for good (A61 #1).
            kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
                sessionMutex.withLock {
                    if (sessionGeneration == expectedGeneration && mutableState.value == AO3AuthState.SigningIn) {
                        mutableState.value = AO3AuthState.SignedOut
                    }
                }
            }
            throw cancelled
        }
    }

    private suspend fun acceptWebLogin(username: String, expectedGeneration: Int): AO3Result<AO3Session> {
        val trimmed = username.trim()
        if (trimmed.isBlank()) {
            val error = AO3Error.Validation("AO3 username could not be detected.")
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) {
                    return AO3Result.Failure(error)
                }
                mutableState.value = AO3AuthState.Error(error.message)
                mutableSessionHealth.value = AO3SessionHealth.Unknown
            }
            return AO3Result.Failure(error)
        }

        val session = cookieStore.captureSession(trimmed)?.identityOnly()
        if (session == null) {
            val error = AO3Error.AuthenticationRequired
            sessionMutex.withLock {
                if (sessionGeneration != expectedGeneration) {
                    return AO3Result.Failure(error)
                }
                mutableState.value = AO3AuthState.Error("AO3 login did not produce a usable session.")
                mutableSessionHealth.value = AO3SessionHealth.Unknown
            }
            return AO3Result.Failure(error)
        }

        sessionMutex.withLock {
            if (sessionGeneration != expectedGeneration) {
                // Logout / another login won while we captured cookies — do not
                // reinstall this (possibly stale) WebView snapshot.
                return AO3Result.Failure(AO3Error.AuthenticationRequired)
            }
            // Fresh login is trusted for gating but has not been re-checked on demand. Once the
            // save starts it finishes; a store that cannot save securely is an error shown to
            // the reader, not an exception out of the login screen (A61 #3).
            try {
                kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
                    applyValidSessionLocked(session, markHealthy = false)
                }
            } catch (failure: Exception) {
                if (failure is CancellationException) throw failure
                currentSession = null
                cookieStore.clear()
                mutableState.value = AO3AuthState.Error("AO3 logged in, but the session could not be saved securely.")
                mutableSessionHealth.value = AO3SessionHealth.Unknown
                return AO3Result.Failure(AO3Error.Validation("The session could not be saved securely."))
            }
        }
        return AO3Result.Success(session)
    }

    fun authenticatedHeaders(url: String): AO3Result<Map<String, String>> {
        val session = currentSession ?: return AO3Result.Failure(AO3Error.AuthenticationRequired)
        val cookieHeader = cookieJar.cookieHeader(session, url)
            ?: return AO3Result.Failure(AO3Error.AuthenticationRequired)
        return AO3Result.Success(mapOf("Cookie" to cookieHeader))
    }

    fun username(): String? = currentSession?.username

    suspend fun sessionDidExpire(expectedGeneration: Int? = null) {
        sessionMutex.withLock {
            if (expectedGeneration != null && expectedGeneration != sessionGeneration) return
            expireSessionLocked()
        }
    }

    suspend fun logout() {
        sessionMutex.withLock {
            clearSessionLocked { deleted ->
                mutableState.value = AO3AuthState.SignedOut
                mutableSessionHealth.value = AO3SessionHealth.Unknown
                mutableNoticeMessage.value = if (!deleted) {
                    "Signed out here, but this device couldn't fully remove the saved AO3 session. " +
                        "It won't be restored automatically — we'll keep retrying."
                } else {
                    "Logged out of AO3."
                }
            }
        }
    }

    /**
     * Must be called while [sessionMutex] is held. Writes durable session +
     * installs cookies + updates in-memory state.
     */
    private suspend fun applyValidSessionLocked(rawSession: AO3Session, markHealthy: Boolean) {
        val session = rawSession.identityOnly()
        moveUnnamedDraftsLocked(session, sessionGeneration)
        sessionStore.save(session)
        // save() also clears removal-pending on file stores; call explicitly so
        // in-memory / custom stores stay consistent.
        sessionStore.clearRemovalPending()
        cookieStore.install(session)
        currentSession = session
        mutableState.value = AO3AuthState.SignedIn(session.username)
        mutableNoticeMessage.value = null
        mutableSessionHealth.value = if (markHealthy) {
            AO3SessionHealth.Healthy(System.currentTimeMillis())
        } else {
            AO3SessionHealth.Unknown
        }
    }

    private suspend fun moveUnnamedDraftsLocked(session: AO3Session, generation: Int) {
        if (currentSession?.username?.isBlank() == true && session.username.isNotBlank()) {
            commentDraftStore?.move(
                io.github.cidy02.kudos.network.ao3.comments.CommentDraftIdentity.unnamedSession(generation), session.username
            )
        }
    }

    /** Must be called while [sessionMutex] is held: clears the session and says it expired. */
    private suspend fun expireSessionLocked() {
        clearSessionLocked {
            mutableState.value = AO3AuthState.Expired()
            mutableNoticeMessage.value = "Your AO3 session expired. Please log in again."
            mutableSessionHealth.value = AO3SessionHealth.Expired
        }
    }

    /**
     * Must be called while [sessionMutex] is held. Advances generation so every
     * in-flight continuation becomes stale, then clears memory + durable store
     * + cookies. Honours delete failure by marking removal pending. [settle] then sets the
     * state that says why (expired or signed out).
     *
     * The whole clear, [settle] included, runs to the end even if the caller is cancelled
     * (FIND-4 review round 2, P3): stopped half-way it left the state saying signed in with no
     * session, A's cookies still in the WebView, and the removal marker unset.
     */
    private suspend fun clearSessionLocked(settle: (deleted: Boolean) -> Unit) {
        kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
            currentSession?.username?.takeIf { it.isNotBlank() }?.let {
                io.github.cidy02.kudos.network.ao3.comments.CommentSubmissionStore.shared.clear(it)
            }
            advanceSessionGenerationLocked()
            currentSession = null
            val deleted = sessionStore.delete()
            if (deleted) {
                sessionStore.clearRemovalPending()
            } else {
                sessionStore.markRemovalPending()
            }
            cookieStore.clear()
            settle(deleted)
        }
    }

    private fun advanceSessionGenerationLocked(): Int {
        io.github.cidy02.kudos.network.ao3.AO3PageCache.shared.clear()
        // iOS `purgeAccountCaches` (`StudioAO3LoadCache.shared.clear()`): the ending session's chapter indexes, owner-only
        // titles included, leave memory. Their keys already carry the session, so this frees rather than fences them.
        io.github.cidy02.kudos.writing.studio.files.StudioWorkChaptersCache.clear()
        sessionGeneration += 1
        mutableGeneration.value = sessionGeneration
        return sessionGeneration
    }

    /** Best-effort retry of a previously failed durable delete. */
    private suspend fun retryPendingRemoval() {
        val deleted = sessionStore.delete()
        if (deleted) {
            sessionStore.clearRemovalPending()
        }
        if (!deleted) {
            mutableNoticeMessage.value = "Couldn't finish removing a previous AO3 session from this device. " +
                "We'll keep retrying; you are not signed in."
        }
        // If still failing, leave the marker set so the next launch also refuses.
    }
}
