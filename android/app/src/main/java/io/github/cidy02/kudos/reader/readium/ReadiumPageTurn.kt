package io.github.cidy02.kudos.reader.readium

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import io.github.cidy02.kudos.reader.ReaderTurnAutoHide
import io.github.cidy02.kudos.reader.ReaderViewport
import io.github.cidy02.kudos.reader.settings.ReaderPageTransition
import org.readium.r2.navigator.OverflowableNavigator
import org.readium.r2.navigator.input.InputListener
import org.readium.r2.navigator.input.KeyEvent
import org.readium.r2.navigator.input.TapEvent
import org.readium.r2.navigator.util.DirectionalNavigationAdapter
import org.readium.r2.shared.ExperimentalReadiumApi

/**
 * iOS `ReadiumPageTurnController` (Features/ReaderReadium/ReadiumPageTurn.swift), on stock Readium
 * Kotlin 3.3.0: edge taps and keys turn pages through Readium's own [DirectionalNavigationAdapter],
 * and only a tap the adapter leaves alone (the centre) reaches the chrome toggle, which the host
 * registers after [listener].
 *
 * Readium's defaults are kept, as iOS keeps them: horizontal edges (30% of the width, at least 80
 * px), edge taps ignored while scrolling, arrows and space. Progress is not written here; Readium
 * reports the settled location as for any other move, and that remains the only save.
 */
@OptIn(ExperimentalReadiumApi::class)
internal class ReadiumPageTurnBinding(
    navigator: OverflowableNavigator,
    turns: ReaderTurnAutoHide,
    transition: () -> ReaderPageTransition,
    canTurn: (forward: Boolean) -> Boolean = { true },
    fade: (move: () -> Boolean) -> Boolean = { it() },
    consumeForward: () -> Boolean = { false }
) {
    val proxy = ReaderTurnTrackingNavigator(navigator, turns, transition, canTurn, fade, consumeForward)

    /** `animatedTransition` stays false: the proxy picks the transition at each turn. */
    private val adapter = DirectionalNavigationAdapter(navigator = proxy)

    /** Register on the navigator ahead of the chrome toggle. */
    val listener: InputListener = EdgeConsumingInput(adapter, proxy) { navigator.overflow.value.scroll }
}

/**
 * iOS `DirectionalTurnTrackingNavigator`: stands in for the navigator the adapter turns, so each
 * edge tap or key reports its start and Readium's answer to [ReaderTurnAutoHide], and so the
 * transition is read at the moment of the turn (iOS refreshes `animatedTransition` before each).
 */
@OptIn(ExperimentalReadiumApi::class)
internal class ReaderTurnTrackingNavigator(
    private val base: OverflowableNavigator,
    private val turns: ReaderTurnAutoHide,
    private val transition: () -> ReaderPageTransition,
    private val canTurn: (forward: Boolean) -> Boolean,
    private val fade: (move: () -> Boolean) -> Boolean,
    /**
     * READ-18 (iOS `DirectionalTurnTrackingNavigator.consumeForward`, T-END1/T-END3): true when a
     * forward edge tap or key opens or continues the end card instead of moving the navigator.
     * Read at the turn, never at bind. Readium Kotlin's adapter turns left and right into forward
     * and backward by the reading progression, so this one check covers both directions.
     */
    private val consumeForward: () -> Boolean = { false }
) : OverflowableNavigator by base {
    /**
     * Directional moves begun so far, accepted or not: lets [EdgeConsumingInput] see that a tap
     * landed in an edge zone even when Readium refused to move (iOS `beganTurnCount`).
     */
    var beganTurnCount = 0
        private set

    override fun goForward(animated: Boolean): Boolean {
        if (consumeForward()) return true
        return track(forward = true) { base.goForward(it) }
    }

    override fun goBackward(animated: Boolean): Boolean = track(forward = false) { base.goBackward(it) }

    private inline fun track(forward: Boolean, crossinline move: (animated: Boolean) -> Boolean): Boolean {
        beganTurnCount += 1
        return turns.userTurn {
            // Readium Kotlin answers true for a reflowable turn even on the publication's last
            // page; Readium Swift answers false there. Asking first keeps a turn off the end from
            // counting as a turn (and hiding the chrome), as on iOS.
            if (!canTurn(forward)) {
                false
            } else {
                when (transition()) {
                    ReaderPageTransition.None -> move(false)
                    ReaderPageTransition.Slide -> move(true)
                    ReaderPageTransition.Fade -> fade { move(false) }
                }
            }
        }
    }
}

/**
 * iOS `EdgeActivationObserver`: a tap that landed in an edge zone starts a directional move
 * whether or not Readium accepts it. Readium reports only whether it moved, so a refused edge tap
 * (first page, last page) would reach the centre-tap chrome toggle registered after it. Consuming
 * it here keeps an edge tap an edge tap.
 *
 * Keys: in scroll mode Readium Kotlin's `goForward` jumps to the next chapter rather than moving
 * by a screen, so keys are left alone there (READ-10 decision); paged, they turn as on iOS.
 */
@OptIn(ExperimentalReadiumApi::class)
internal class EdgeConsumingInput(
    private val inner: InputListener,
    private val proxy: ReaderTurnTrackingNavigator,
    private val scrolling: () -> Boolean
) : InputListener {
    override fun onTap(event: TapEvent): Boolean {
        val before = proxy.beganTurnCount
        val handled = inner.onTap(event)
        return handled || proxy.beganTurnCount != before
    }

    override fun onKey(event: KeyEvent): Boolean {
        // A reflowable page's keys arrive on the web view's JavaScript bridge thread (Readium's
        // `R2BasicWebView.onKey`), not the main thread, and a turn touches views. The page's
        // script has already consumed the key, so nothing waits on the answer: turn on the main
        // thread instead.
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { onKey(event) }
            return false
        }
        if (scrolling()) return false
        return inner.onKey(event)
    }

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
}

/**
 * Whether a directional turn can move at all, from the navigator's own last reported viewport:
 * forward stops on the publication's last page and backward on its first, as Readium Swift's
 * `goForward` / `goBackward` answer. An unknown viewport lets the turn through.
 */
internal fun readerCanTurn(viewport: ReaderViewport?, spineCount: Int, forward: Boolean): Boolean {
    if (viewport == null || spineCount <= 0 || viewport.pageCount <= 0) return true
    return if (forward) {
        !(viewport.spineIndex >= spineCount - 1 && viewport.page >= viewport.pageCount)
    } else {
        !(viewport.spineIndex <= 0 && viewport.page <= 1)
    }
}

/**
 * The Fast Fade turn (iOS fork's cross-dissolve): a picture of the page as it was is laid over the
 * navigator, the page turns without animation underneath, and the picture fades out once the new
 * page has landed. Nothing is drawn into the book and no position is touched.
 */
internal class ReaderPageFade(val container: ViewGroup) {
    private var overlay: ImageView? = null

    /**
     * Fades from [source] to whatever [move] lands on. [awaitLanding] calls back once the new page
     * is up (or a timeout passes). A picture that cannot be taken turns without the fade.
     */
    fun crossFade(source: View, move: () -> Boolean, awaitLanding: (onLanded: () -> Unit) -> Unit): Boolean {
        finish()
        val width = source.width
        val height = source.height
        if (width <= 0 || height <= 0) return move()
        val picture = runCatching {
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { source.draw(Canvas(it)) }
        }.getOrNull() ?: return move()
        val view = ImageView(container.context).apply {
            setImageBitmap(picture)
            scaleType = ImageView.ScaleType.FIT_XY
            // A picture of the page: TalkBack reads the page itself, and touches go through.
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            isClickable = false
            isFocusable = false
        }
        container.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        overlay = view
        val moved = try {
            move()
        } catch (error: RuntimeException) {
            finish()
            throw error
        }
        if (!moved) {
            finish()
            return false
        }
        awaitLanding {
            if (overlay !== view) return@awaitLanding
            view.animate()
                .alpha(0f)
                .setDuration(FADE_MILLIS)
                .withEndAction { if (overlay === view) finish() }
                .start()
        }
        return true
    }

    /** Removes a picture still showing (a new turn, the reader closing). */
    fun finish() {
        val view = overlay ?: return
        overlay = null
        view.animate().cancel()
        container.removeView(view)
        view.setImageDrawable(null)
    }

    companion object {
        /**
         * The dissolve's length. iOS's Readium fork draws a "true cross-dissolve" whose length is
         * not in this repository; 180 ms is a short fade, to check beside iOS on a device.
         */
        const val FADE_MILLIS = 180L

        /** How long to wait for the new page's location before fading anyway. */
        const val LANDING_TIMEOUT_MILLIS = 300L
    }
}
