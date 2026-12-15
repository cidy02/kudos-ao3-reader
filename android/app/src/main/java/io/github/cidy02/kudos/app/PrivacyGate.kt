package io.github.cidy02.kudos.app

import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.util.concurrent.atomic.AtomicInteger

/** Snapshot of session reveal state — see `PrivacyGate`. */
data class PrivacyRevealState(
    val revealAll: Boolean = false,
    val revealedIds: Set<String> = emptySet()
) {
    fun isRevealed(workId: String): Boolean = revealAll || workId in revealedIds

    /** iOS `PrivacyGate.hasActiveReveals`: anything is shown that the setting would conceal. */
    val hasActiveReveals: Boolean get() = revealAll || revealedIds.isNotEmpty()
}

/**
 * The app-level lifecycle phase the gate reacts to, named after SwiftUI's `ScenePhase`.
 * Android has no scene; the shell reports [Background] when the last started Activity
 * stops (not for a configuration-change recreate). [Inactive] is a pause, such as a system
 * dialog or the biometric prompt over the app.
 */
enum class AppScenePhase { Active, Inactive, Background }

/**
 * Asks the person to authenticate before a reveal. [onResult] is called at most once,
 * with true only on success; a cancel, an error or no host Activity is false.
 */
fun interface RevealAuthenticator {
    fun authenticate(activity: FragmentActivity?, onResult: (Boolean) -> Unit)
}

/**
 * Tracks which sensitive (Mature/Explicit) works have been temporarily revealed this
 * session. Port of Apple `PrivacyGate` (Features/Privacy/MatureContent.swift).
 *
 * Session-only and in-memory by design, never persisted — a reveal or a reveal-all
 * resets the next time the process starts, exactly like the "Hide mature content"
 * setting itself resets to on.
 *
 * When [requireBiometricToReveal] is true, [reveal]/[toggleRevealAll] gate on
 * `BiometricPrompt` with biometric-or-device-credential (iOS
 * `LAContext.evaluatePolicy(.deviceOwnerAuthentication)`). Callers must pass a
 * [FragmentActivity]; without one the content stays hidden (no silent downgrade).
 * If the device has no lock enrolled, reveal proceeds — same as iOS.
 */
class PrivacyGate(
    private val authenticator: RevealAuthenticator = BiometricRevealAuthenticator
) {
    private val _state = MutableStateFlow(PrivacyRevealState())
    val state: StateFlow<PrivacyRevealState> = _state.asStateFlow()

    /**
     * Mirrors Settings → Privacy → "Require biometric to reveal".
     * Updated from the app shell when settings flow emits; never read from disk here.
     */
    @Volatile
    var requireBiometricToReveal: Boolean = false

    /**
     * iOS `revealGeneration`: bumped by [clearReveals], so a prompt that was already showing
     * when the reveals were cleared (Hide again, another account) cannot reveal afterwards.
     */
    private val revealGeneration = AtomicInteger(0)

    fun isRevealed(workId: String): Boolean = _state.value.isRevealed(workId)

    val hasActiveReveals: Boolean get() = _state.value.hasActiveReveals

    /** Reveals a single work (an Obscure-mode tap), optionally gated by biometric/passcode. */
    fun reveal(workId: String, activity: FragmentActivity? = null) {
        reveal(setOf(workId), activity)
    }

    /**
     * One authentication reveals a local work and its AO3 id together. A remote blurb and the
     * saved copy are different ids; prompting twice for one tap would leave the other blurred.
     */
    fun reveal(workIds: Set<String>, activity: FragmentActivity? = null) {
        if (workIds.isEmpty()) return
        authenticate(activity) {
            _state.update { it.copy(revealedIds = it.revealedIds + workIds) }
        }
    }

    /**
     * Shows or re-hides every sensitive work for the session.
     * Re-hiding never requires auth; revealing-all does when the setting is on.
     */
    fun toggleRevealAll(activity: FragmentActivity? = null) {
        if (_state.value.revealAll) {
            clearReveals()
        } else {
            authenticate(activity) {
                _state.update { current -> current.copy(revealAll = true) }
            }
        }
    }

    /** Forgets every reveal (re-hide all, another AO3 account signed in). */
    fun clearReveals() {
        revealGeneration.incrementAndGet()
        _state.value = PrivacyRevealState()
    }

    /**
     * iOS `PrivacyGate.handleScenePhase`: re-hides revealed works when Kudos leaves the
     * foreground (lock, home, app switch). [AppScenePhase.Inactive] is ignored so the
     * biometric prompt and system dialogs do not immediately re-hide a work.
     *
     * Android difference: a prompt still showing is not cancelled. On older Android the
     * device-credential (PIN) fallback is a separate screen, which stops Kudos's Activity
     * and so reads as a background; discarding its result would make a PIN reveal
     * impossible there. Every reveal made before the prompt is still cleared.
     */
    fun handleScenePhase(phase: AppScenePhase) {
        if (phase != AppScenePhase.Background) return
        _state.value = PrivacyRevealState()
    }

    private fun authenticate(activity: FragmentActivity?, onSuccess: () -> Unit) {
        if (!requireBiometricToReveal) {
            onSuccess()
            return
        }
        val generation = revealGeneration.get()
        authenticator.authenticate(activity) { success ->
            if (success && generation == revealGeneration.get()) onSuccess()
        }
    }
}

/** The shipped [RevealAuthenticator]: `BiometricPrompt` with biometric or device credential. */
object BiometricRevealAuthenticator : RevealAuthenticator {
    override fun authenticate(activity: FragmentActivity?, onResult: (Boolean) -> Unit) {
        // Setting is on but we have no Activity to host the prompt — stay locked.
        // Never silently reveal when the user asked for a biometric gate.
        if (activity == null) {
            onResult(false)
            return
        }

        val manager = BiometricManager.from(activity)
        val authenticators =
            BiometricManager.Authenticators.BIOMETRIC_STRONG or
                BiometricManager.Authenticators.DEVICE_CREDENTIAL
        val canAuth = manager.canAuthenticate(authenticators)
        // No passcode/biometrics enrolled — don't lock the user out of their library
        // (iOS: canEvaluatePolicy fails → onSuccess).
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            onResult(true)
            return
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    super.onAuthenticationSucceeded(result)
                    onResult(true)
                }

                // Cancel / error: leave content hidden (iOS parity). A failed attempt
                // (onAuthenticationFailed) is not final; the prompt stays up.
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    super.onAuthenticationError(errorCode, errString)
                    onResult(false)
                }
            }
        )

        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle("View mature content")
            .setAllowedAuthenticators(authenticators)
            .build()

        prompt.authenticate(promptInfo)
    }
}
