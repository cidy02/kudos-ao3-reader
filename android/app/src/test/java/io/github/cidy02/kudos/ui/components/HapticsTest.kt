package io.github.cidy02.kudos.ui.components

import android.app.Application
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The shared haptics helper (iOS `UIComponents/TactileFeedback.swift` `Haptics` and the
 * `.sensoryFeedback` sites of T-582). iOS has no unit test for its haptics; these pin the
 * Android mapping and the no-permission guarantee DATA-15 is about.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class HapticsTest {

    @Test
    fun successAndErrorUseConfirmAndRejectFromAndroid11() {
        assertEquals(HapticFeedbackConstants.CONFIRM, KudosHaptics.feedbackConstant(KudosHaptic.Success, Build.VERSION_CODES.R))
        assertEquals(HapticFeedbackConstants.REJECT, KudosHaptics.feedbackConstant(KudosHaptic.Error, Build.VERSION_CODES.R))
        assertEquals(HapticFeedbackConstants.CONFIRM, KudosHaptics.feedbackConstant(KudosHaptic.Success, 35))
    }

    @Test
    fun successAndErrorFallBackToLongPressBeforeAndroid11() {
        assertEquals(HapticFeedbackConstants.LONG_PRESS, KudosHaptics.feedbackConstant(KudosHaptic.Success, Build.VERSION_CODES.Q))
        assertEquals(HapticFeedbackConstants.LONG_PRESS, KudosHaptics.feedbackConstant(KudosHaptic.Error, Build.VERSION_CODES.O))
    }

    @Test
    fun selectionIsAClockTickOnEveryVersion() {
        assertEquals(HapticFeedbackConstants.CLOCK_TICK, KudosHaptics.feedbackConstant(KudosHaptic.Selection, Build.VERSION_CODES.O))
        assertEquals(HapticFeedbackConstants.CLOCK_TICK, KudosHaptics.feedbackConstant(KudosHaptic.Selection, 35))
    }

    /**
     * DATA-15: the shake confirm buzz used `Vibrator.vibrate` without `android.permission.VIBRATE`,
     * so it threw a SecurityException that was swallowed. A view haptic needs no permission.
     */
    @Test
    fun viewHapticPlaysWithoutTheVibratePermission() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val view = View(context)
        // Detached here, so nothing plays (false), but nothing throws either.
        KudosHaptic.entries.forEach { kind -> KudosHaptics.perform(view, kind) }
    }

    @Test
    fun playerRoutesEachCallToItsKind() {
        val played = mutableListOf<KudosHaptic>()
        val player = KudosHapticsPlayer { played += it }
        player.selection()
        player.success()
        player.error()
        assertEquals(listOf(KudosHaptic.Selection, KudosHaptic.Success, KudosHaptic.Error), played)
    }

    /** iOS RemoteWorkSelection: `.sensoryFeedback(.selection, trigger: selection.count) { isSelecting }`. */
    @Test
    fun selectionTicksPerCountChangeOnlyWhileSelecting() {
        assertTrue(selectionCountShouldTick(previousCount = 0, count = 1, isSelecting = true)) // long-press enters with one
        assertTrue(selectionCountShouldTick(previousCount = 2, count = 1, isSelecting = true)) // a row unticked
        assertTrue(selectionCountShouldTick(previousCount = 1, count = 20, isSelecting = true)) // Select All
        assertFalse(selectionCountShouldTick(previousCount = 3, count = 0, isSelecting = false)) // the clear on exit
        assertFalse(selectionCountShouldTick(previousCount = 2, count = 2, isSelecting = true)) // recomposition only
    }
}
