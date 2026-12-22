package io.github.cidy02.kudos.auth

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIND-4 review round 2, P3: a caller cancelled while the session is being cleared (here, while
 * the durable store's delete is suspended) must not leave the state saying signed in with no
 * session and the account's cookies still installed. The clear runs to the end. Before this
 * round the cancel stopped it at the delete. iOS has no equivalent test: its clear is not
 * suspended part-way.
 */
class AO3SessionClearCancelTest {
    @Test fun anExpiryCancelledMidClearStillEndsExpiredWithCookiesCleared() = runTest {
        val store = GatedDeleteStore(testSession("invented_reader"))
        val cookies = ClearTrackingCookieStore()
        val repository = AO3AuthRepository(sessionStore = store, cookieStore = cookies)
        repository.restoreSession()
        assertEquals(AO3AuthState.SignedIn("invented_reader"), repository.state.value)

        val job = launch { repository.sessionDidExpire() }
        store.deleteStarted.await()
        job.cancel()
        store.allowDelete.complete(Unit)
        job.join()

        assertTrue(repository.state.value is AO3AuthState.Expired)
        assertNull(repository.username())
        assertNull(store.session)
        assertTrue(cookies.cleared)
        assertEquals("Your AO3 session expired. Please log in again.", repository.noticeMessage.value)
    }

    @Test fun aLogoutCancelledMidClearStillEndsSignedOutWithCookiesCleared() = runTest {
        val store = GatedDeleteStore(testSession("invented_reader"))
        val cookies = ClearTrackingCookieStore()
        val repository = AO3AuthRepository(sessionStore = store, cookieStore = cookies)
        repository.restoreSession()

        val job = launch { repository.logout() }
        store.deleteStarted.await()
        job.cancel()
        store.allowDelete.complete(Unit)
        job.join()

        assertEquals(AO3AuthState.SignedOut, repository.state.value)
        assertNull(repository.username())
        assertTrue(cookies.cleared)
        assertEquals("Logged out of AO3.", repository.noticeMessage.value)
    }
}

private class GatedDeleteStore(var session: AO3Session?) : AO3SessionStore {
    val deleteStarted = CompletableDeferred<Unit>()
    val allowDelete = CompletableDeferred<Unit>()
    private var removalPending = false

    override suspend fun load(): AO3Session? = session
    override suspend fun save(session: AO3Session) {
        this.session = session
    }
    override suspend fun delete(): Boolean {
        deleteStarted.complete(Unit)
        allowDelete.await()
        session = null
        return true
    }
    override suspend fun isRemovalPending(): Boolean = removalPending
    override suspend fun markRemovalPending() {
        removalPending = true
    }
    override suspend fun clearRemovalPending() {
        removalPending = false
    }
}

private class ClearTrackingCookieStore : AO3CookieStore {
    var cleared = false
    override suspend fun captureSession(username: String): AO3Session? = null
    override suspend fun install(session: AO3Session) {
        cleared = false
    }
    override suspend fun clear() {
        cleared = true
    }
}
