package io.github.cidy02.kudos.ui.components

import android.annotation.SuppressLint
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalView

/**
 * The haptics iOS plays outside the reader (iOS `UIComponents/TactileFeedback.swift` `Haptics`,
 * and the `.sensoryFeedback(.selection / .success / .error)` sites).
 *
 * Played through [View.performHapticFeedback], never `Vibrator`: that needs no
 * `android.permission.VIBRATE`, and it honours the system touch-feedback setting the way iOS
 * honours System Haptics. Reduce Motion does not silence it, as on iOS: T-582's Reduce Motion
 * rule covers the symbol bounce and replace animations, not the haptics.
 */
enum class KudosHaptic {
    /** iOS `UISelectionFeedbackGenerator` / `.sensoryFeedback(.selection)`: a local toggle, a row ticked. */
    Selection,

    /** iOS `UINotificationFeedbackGenerator` `.success` / `.sensoryFeedback(.success)`: a write AO3 accepted. */
    Success,

    /** iOS `.sensoryFeedback(.error)`: a write AO3 refused or that failed. */
    Error
}

object KudosHaptics {
    /**
     * The [HapticFeedbackConstants] value for [kind] on [sdkInt]. CONFIRM and REJECT arrived in
     * Android 11 (API 30); before that LONG_PRESS is the one constant every device plays firmly.
     */
    @SuppressLint("InlinedApi") // Each newer constant is chosen only when sdkInt allows it.
    fun feedbackConstant(kind: KudosHaptic, sdkInt: Int = Build.VERSION.SDK_INT): Int = when (kind) {
        KudosHaptic.Selection -> HapticFeedbackConstants.CLOCK_TICK
        KudosHaptic.Success ->
            if (sdkInt >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM
            else HapticFeedbackConstants.LONG_PRESS
        KudosHaptic.Error ->
            if (sdkInt >= Build.VERSION_CODES.R) HapticFeedbackConstants.REJECT
            else HapticFeedbackConstants.LONG_PRESS
    }

    /**
     * Plays [kind] from [view]. Returns false when nothing played (view detached, touch feedback
     * off). Never throws: feedback is a nicety, never a reason an action fails. Call on the main
     * thread.
     */
    fun perform(view: View, kind: KudosHaptic): Boolean =
        runCatching { view.performHapticFeedback(feedbackConstant(kind)) }.getOrDefault(false)
}

/** Plays [KudosHaptic]s from one place, so call sites read like iOS's `Haptics.selection()`. */
@Stable
class KudosHapticsPlayer internal constructor(private val play: (KudosHaptic) -> Unit) {
    fun selection() = play(KudosHaptic.Selection)
    fun success() = play(KudosHaptic.Success)
    fun error() = play(KudosHaptic.Error)
}

/** A [KudosHapticsPlayer] bound to the composition's own view. */
@Composable
fun rememberKudosHaptics(): KudosHapticsPlayer {
    val view = LocalView.current
    return remember(view) { KudosHapticsPlayer { kind -> KudosHaptics.perform(view, kind) } }
}

/**
 * iOS `RemoteWorkSelection`: `.sensoryFeedback(.selection, trigger: selection.count) { isSelecting }`
 * ticks once per change in the selected count while selecting, and not for the clear when
 * selection mode ends.
 */
internal fun selectionCountShouldTick(previousCount: Int, count: Int, isSelecting: Boolean): Boolean =
    isSelecting && count != previousCount
