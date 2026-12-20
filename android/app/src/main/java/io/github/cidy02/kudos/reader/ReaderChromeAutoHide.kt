package io.github.cidy02.kudos.reader

/**
 * iOS `ReaderChromeAutoHide` (Features/ReaderReadium/ReaderChromeAutoHide.swift, T-562b/f): every
 * show and hide of the reader's controls fades, and a page turn the reader's own input commits
 * hides them.
 *
 * A turn is reported once, by the input path, when Readium accepts it: an edge tap, a key, or an
 * explicit `goForward` / `goBackward` ([ReaderTurnAutoHide]). Nothing is inferred from a locator or
 * viewport change, so a reflow, a link, a jump, a scrub or Read Aloud never hides them.
 */
object ReaderChromeAutoHide {
    /** iOS `fadeDuration` (0.25 s): the bars, the position card and the end cards. */
    const val FADE_MILLIS = 250

    /**
     * iOS `hidesControls(controlsShowing:overlayOpen:voiceOverRunning:)`: only while the controls
     * show, never while a sheet, menu or form is open over the page, and never while TalkBack runs
     * (the controls stay where TalkBack found them).
     */
    fun hidesControls(controlsShowing: Boolean, overlayOpen: Boolean, screenReaderRunning: Boolean): Boolean =
        controlsShowing && !overlayOpen && !screenReaderRunning
}

/**
 * iOS `ReadiumBook`'s turn attribution (`beginExplicitUserTurn`, `endExplicitUserTurn`, `jump`,
 * `invalidatePendingTurnAttribution`, `reportUserTurn`).
 *
 * A directional attempt takes a token when it starts and reports a turn only if Readium accepted
 * the move and no jump or relayout began while it ran. A programmatic navigation runs through
 * [jump], so nothing it causes is taken for a turn. Main thread only, like the navigator.
 */
class ReaderTurnAutoHide(
    /** iOS `isLocatorIngestionBlocked`: the drag that closes the reader is under way. */
    private val ingestionBlocked: () -> Boolean = { false },
    /** iOS `isScrubbing`: the position slider is held. */
    private val scrubbing: () -> Boolean = { false }
) {
    /** iOS `onUserPageTurn`: the view decides whether this hides the controls. */
    var onUserPageTurn: (() -> Unit)? = null

    private var generation = 0L
    private var nextAttemptToken = 0L
    private val inFlightAttempts = mutableMapOf<Long, Long>()
    private var jumpsInFlight = 0

    val hasJumpInFlight: Boolean get() = jumpsInFlight > 0

    /** iOS `beginExplicitUserTurn`: starts a scoped directional attempt. */
    fun beginUserTurn(): Long {
        nextAttemptToken += 1
        val token = nextAttemptToken
        inFlightAttempts[token] = generation
        return token
    }

    /**
     * iOS `endExplicitUserTurn`: Readium accepting the move is the commit; a rejected move, or one
     * begun before a jump or relayout, reports nothing.
     */
    fun endUserTurn(token: Long, moved: Boolean) {
        val began = inFlightAttempts.remove(token) ?: return
        if (!moved || began != generation) return
        reportUserTurn()
    }

    /** Runs a directional move as one attempt and returns Readium's answer. */
    inline fun userTurn(move: () -> Boolean): Boolean {
        val token = beginUserTurn()
        var moved = false
        try {
            moved = move()
        } finally {
            endUserTurn(token, moved)
        }
        return moved
    }

    /** iOS `jump`: a programmatic navigation, so nothing it causes is taken for a turn. */
    fun <T> jump(navigate: () -> T): T {
        jumpsInFlight += 1
        invalidatePendingTurnAttribution()
        try {
            return navigate()
        } finally {
            jumpsInFlight = maxOf(0, jumpsInFlight - 1)
        }
    }

    /** [jump] for a navigation that suspends (the slider's in-chapter scroll). */
    suspend fun <T> jumpSuspending(navigate: suspend () -> T): T {
        jumpsInFlight += 1
        invalidatePendingTurnAttribution()
        try {
            return navigate()
        } finally {
            jumpsInFlight = maxOf(0, jumpsInFlight - 1)
        }
    }

    /**
     * iOS `invalidatePendingTurnAttribution`: a relayout (a preference change, a resize) or a new
     * open drops the attempts under way.
     */
    fun invalidatePendingTurnAttribution() {
        generation += 1
        inFlightAttempts.clear()
    }

    /** iOS `reportUserTurn`: the one place a user turn is reported. */
    private fun reportUserTurn() {
        if (ingestionBlocked() || scrubbing() || jumpsInFlight != 0) return
        onUserPageTurn?.invoke()
    }
}
