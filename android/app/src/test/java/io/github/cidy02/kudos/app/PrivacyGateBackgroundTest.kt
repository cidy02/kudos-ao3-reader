package io.github.cidy02.kudos.app

import androidx.fragment.app.FragmentActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-6: leaving Kudos re-hides every revealed mature work (iOS `PrivacyGate.handleScenePhase`),
 * and a prompt still showing when reveals are cleared cannot reveal afterwards (iOS
 * `revealGeneration`).
 */
class PrivacyGateBackgroundTest {
    /** Holds each prompt open until the test answers it. */
    private class PendingAuthenticator : RevealAuthenticator {
        val pending = mutableListOf<(Boolean) -> Unit>()
        override fun authenticate(activity: FragmentActivity?, onResult: (Boolean) -> Unit) {
            pending += onResult
        }
    }

    /** Mirrors iOS MatureContentTests.backgroundScenePhaseClearsRevealsWhileInactiveDoesNot. */
    @Test
    fun backgroundScenePhaseClearsRevealsWhileInactiveDoesNot() {
        val gate = PrivacyGate()
        assertFalse(gate.hasActiveReveals)
        gate.reveal("local-1")
        assertTrue(gate.hasActiveReveals)
        gate.reveal("99")
        gate.toggleRevealAll()

        gate.handleScenePhase(AppScenePhase.Active)
        gate.handleScenePhase(AppScenePhase.Inactive)
        assertTrue(gate.hasActiveReveals)
        assertTrue(gate.state.value.revealAll)
        assertTrue(gate.isRevealed("local-1"))
        assertTrue(gate.isRevealed("99"))

        gate.handleScenePhase(AppScenePhase.Background)
        assertFalse(gate.hasActiveReveals)
        assertFalse(gate.state.value.revealAll)
        assertTrue(gate.state.value.revealedIds.isEmpty())
        assertFalse(gate.isRevealed("local-1"))
        assertFalse(gate.isRevealed("99"))
    }

    /** Mirrors iOS MatureContentTests.aRevealedBookAndItsRemoteTwinAreConcealedAfterBackgrounding. */
    @Test
    fun aRevealedBookAndItsRemoteTwinAreConcealedAfterBackgrounding() {
        val gate = PrivacyGate()
        gate.reveal(setOf("local-501", "501"))
        assertTrue(gate.isRevealed("local-501"))
        assertTrue(gate.isRevealed("501"))

        gate.handleScenePhase(AppScenePhase.Background)

        assertFalse(gate.isRevealed("local-501"))
        assertFalse(gate.isRevealed("501"))
    }

    @Test
    fun hasActiveRevealsFollowsEachKindOfReveal() {
        assertFalse(PrivacyRevealState().hasActiveReveals)
        assertTrue(PrivacyRevealState(revealAll = true).hasActiveReveals)
        assertTrue(PrivacyRevealState(revealedIds = setOf("w")).hasActiveReveals)
    }

    @Test
    fun backgroundingWithNothingRevealedEmitsNoNewState() {
        val gate = PrivacyGate()
        val before = gate.state.value
        gate.handleScenePhase(AppScenePhase.Background)
        assertTrue(before === gate.state.value)
    }

    @Test
    fun aPromptAnsweredAfterClearRevealsDoesNotReveal() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.requireBiometricToReveal = true

        gate.reveal("w1")
        assertEquals(1, auth.pending.size)
        gate.clearReveals() // another account signed in while the prompt was up
        auth.pending.single()(true)

        assertFalse(gate.isRevealed("w1"))
        assertFalse(gate.hasActiveReveals)
    }

    @Test
    fun aRevealAllPromptAnsweredAfterReHidingDoesNotRevealAll() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.requireBiometricToReveal = true

        gate.toggleRevealAll()
        gate.clearReveals()
        auth.pending.single()(true)

        assertFalse(gate.state.value.revealAll)
    }

    @Test
    fun reHidingAllDiscardsAPromptThatWasShowing() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.toggleRevealAll() // setting off: no prompt
        gate.requireBiometricToReveal = true
        gate.reveal("w1")
        gate.toggleRevealAll() // Hide: iOS toggleRevealAll → clearReveals bumps the generation
        auth.pending.single()(true)

        assertFalse(gate.isRevealed("w1"))
    }

    /**
     * Android difference: on older Android the PIN fallback is its own screen and stops Kudos's
     * Activity, so the background it causes must not discard the prompt's answer. Reveals made
     * before the prompt are still cleared.
     */
    @Test
    fun aBackgroundWhileThePromptIsShowingClearsEarlierRevealsButKeepsThePrompt() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.reveal("earlier") // setting off: no prompt
        gate.requireBiometricToReveal = true

        gate.reveal("w1")
        gate.handleScenePhase(AppScenePhase.Background)
        assertFalse(gate.isRevealed("earlier"))
        auth.pending.single()(true)

        assertTrue(gate.isRevealed("w1"))
        assertFalse(gate.isRevealed("earlier"))
    }

    @Test
    fun aCancelledPromptRevealsNothing() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.requireBiometricToReveal = true

        gate.reveal("w1")
        auth.pending.single()(false)

        assertFalse(gate.isRevealed("w1"))
        assertFalse(gate.hasActiveReveals)
    }

    @Test
    fun theSettingOffNeverAsksTheAuthenticator() {
        val auth = PendingAuthenticator()
        val gate = PrivacyGate(auth)
        gate.reveal("w1")
        assertTrue(auth.pending.isEmpty())
        assertTrue(gate.isRevealed("w1"))
    }
}
