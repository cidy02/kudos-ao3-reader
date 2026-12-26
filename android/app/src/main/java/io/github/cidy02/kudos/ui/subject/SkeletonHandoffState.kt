package io.github.cidy02.kudos.ui.subject

import java.text.NumberFormat
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min

// iOS UIComponents/SkeletonHandoff.swift (T-SKEL 49935f66, T-689 b231f230): the pure handoff.
// One place for the timings (owner, Dec 22: Duet's 180 ms fade, no row step, no minimum hold,
// 150 ms show delay). Screens read these; they do not spell the numbers again. Times are
// seconds on one monotonic clock (the frame clock on screen, any clock in tests).

object SkeletonHandoffTiming {
    const val SHOW_DELAY: Double = 0.150
    const val CROSS_FADE: Double = 0.180
    const val REDUCE_MOTION_CROSS_FADE: Double = 0.150

    /** 100% to 55% and back. One shared clock, so every block on a screen is at the same point. */
    const val PULSE_PERIOD: Double = 1.1
    const val PULSE_MINIMUM_OPACITY: Double = 0.55
    const val PULSE_RESTING_OPACITY: Double = 1.0

    /** iOS Reduce Motion is Android's "Remove animations" (animator duration scale 0). */
    fun fadeDuration(reduceMotion: Boolean): Double = if (reduceMotion) REDUCE_MOTION_CROSS_FADE else CROSS_FADE

    /** Ease-out. Skeleton and content are complements, so they cross on the same frame. */
    fun crossFadeOpacities(progress: Double): Pair<Double, Double> {
        val t = min(1.0, max(0.0, progress))
        val eased = 1 - (1 - t) * (1 - t)
        return (1 - eased) to eased
    }
}

/** What a screen is waiting on. [Loading] is the only phase that can show a skeleton. */
enum class LoadingHandoffPhase { Loading, Loaded, Empty, Failed }

/** Which builder a phase draws, so a fast [LoadingHandoffPhase.Empty] does not draw the populated page. */
enum class LoadingHandoffPage {
    Content, Empty, Failure;

    companion object {
        fun choice(phase: LoadingHandoffPhase): LoadingHandoffPage = when (phase) {
            LoadingHandoffPhase.Failed -> Failure
            LoadingHandoffPhase.Empty -> Empty
            LoadingHandoffPhase.Loaded, LoadingHandoffPhase.Loading -> Content
        }
    }
}

data class LoadingHandoffInputs(
    val phase: LoadingHandoffPhase,
    val startedAt: Double,
    val resolvedAt: Double?,
    val waitingOnAO3: Boolean,
    val reduceMotion: Boolean,
    val now: Double,
    /**
     * Null infers the skeleton from the resolve time. The view passes whether it actually painted
     * one, so a timer that wakes after the data cannot fade in a skeleton that was never on screen.
     */
    val paintedSkeleton: Boolean? = null
)

data class LoadingHandoffVisual(
    val showsSkeleton: Boolean,
    val skeletonOpacity: Double,
    val showsContent: Boolean,
    val contentOpacity: Double,
    val contentPhase: LoadingHandoffPhase,
    val waitingLineOpacity: Double,
    val contentAccessible: Boolean,
    val pulseFrozen: Boolean,
    val skeletonWasShown: Boolean,
    val isSettled: Boolean,
    /** Content was ready before the show delay. Draw it with no wrapper and no fade. */
    val passesThrough: Boolean
)

sealed interface LoadingHandoffArrival {
    data object Silent : LoadingHandoffArrival
    data class Announce(val text: String) : LoadingHandoffArrival
    data object MoveFocus : LoadingHandoffArrival
}

/** Screen-reader focus, read on the resolving edge before `resolvedAt` is stored (iOS `LoadingHandoffFocus`). */
object LoadingHandoffFocus {
    fun wasOnLoading(phase: LoadingHandoffPhase, resolvedAt: Double?, loadingFocused: Boolean): Boolean? {
        if (phase == LoadingHandoffPhase.Loading || resolvedAt != null) return null
        return loadingFocused
    }

    /**
     * Hiding the loading element clears its focus before the resolving edge can read it. Focus
     * tracked while that element was up wins over the false snapshot.
     */
    fun retained(trackedWhileLoading: Boolean, snapshot: Boolean?): Boolean =
        trackedWhileLoading || snapshot == true

    /**
     * Focus and the announcement wait until the page can take TalkBack. Opacity 0 is the first fade
     * frame. A failure counts too: it also removes the loading element.
     */
    fun movesVoiceOver(visual: LoadingHandoffVisual, resolvedAtStored: Boolean): Boolean {
        if (!resolvedAtStored) return false
        if (!visual.skeletonWasShown || visual.passesThrough) return false
        if (visual.contentPhase == LoadingHandoffPhase.Loading) return false
        return visual.contentOpacity > 0
    }

    /** A new load drops the previous content-focus edge. */
    fun clearsContentFocus(onEntering: LoadingHandoffPhase): Boolean = onEntering == LoadingHandoffPhase.Loading
}

/** iOS `SkeletonPulse`: the shared pulse every block of one handoff reads. */
object SkeletonPulse {
    /** Freeze holds the wave at the handoff instant. Reduce Motion is the resting tone. */
    fun sampledNow(now: Double, resolvedAt: Double?, frozen: Boolean, reduceMotion: Boolean): Double =
        if (frozen && !reduceMotion && resolvedAt != null) resolvedAt else now

    fun opacity(now: Double, startedAt: Double, reduceMotion: Boolean): Double {
        if (reduceMotion) return SkeletonHandoffTiming.PULSE_RESTING_OPACITY
        val period = SkeletonHandoffTiming.PULSE_PERIOD
        if (period <= 0) return SkeletonHandoffTiming.PULSE_RESTING_OPACITY
        val elapsed = now - startedAt
        if (elapsed <= 0) return SkeletonHandoffTiming.PULSE_RESTING_OPACITY
        val phase = (elapsed % period) / period
        val wave = (1 + cos(phase * 2 * Math.PI)) / 2
        val floor = SkeletonHandoffTiming.PULSE_MINIMUM_OPACITY
        val rest = SkeletonHandoffTiming.PULSE_RESTING_OPACITY
        return floor + (rest - floor) * wave
    }
}

/** Pure handoff (iOS `LoadingHandoffState`). The composable calls these with its stored instants. */
object LoadingHandoffState {
    /** Floating-point sums land a hair under a mark; one microsecond covers it (iOS `boundarySlack`). */
    private const val BOUNDARY_SLACK: Double = 0.000_001

    fun reached(elapsed: Double, mark: Double): Boolean = elapsed + BOUNDARY_SLACK >= mark

    /** A screen that opens already resolved records that instant, so a late tick cannot flash a skeleton. */
    fun initialResolvedAt(phase: LoadingHandoffPhase, now: Double): Double? =
        if (phase == LoadingHandoffPhase.Loading) null else now

    fun visual(input: LoadingHandoffInputs): LoadingHandoffVisual {
        if (input.phase == LoadingHandoffPhase.Loading) return loadingVisual(input)
        val resolvedAt = input.resolvedAt ?: input.now
        val inferred = reached(resolvedAt - input.startedAt, SkeletonHandoffTiming.SHOW_DELAY)
        val showedSkeleton = input.paintedSkeleton ?: inferred
        if (input.phase != LoadingHandoffPhase.Failed && !showedSkeleton) return passThrough(input.phase)
        val fade = SkeletonHandoffTiming.fadeDuration(input.reduceMotion)
        val elapsed = input.now - resolvedAt
        if (!reached(elapsed, fade)) {
            val progress = if (fade > 0) max(0.0, elapsed / fade) else 1.0
            return fadeVisual(input, showedSkeleton, progress)
        }
        return settled(input.phase, showedSkeleton)
    }

    /**
     * The fade draws the waiting line as it was on the last loading frame (T-689). The live flag
     * can clear on the same turn the load resolves; reading it then would snap the placeholder back.
     */
    fun waitingForVisual(phase: LoadingHandoffPhase, live: Boolean, frozen: Boolean?): Boolean {
        if (phase == LoadingHandoffPhase.Loading) return live
        return frozen ?: live
    }

    fun loadingLabel(sectionName: String, waiting: Boolean): String {
        val base = "Loading $sectionName"
        return if (waiting) "$base. Waiting on AO3." else base
    }

    fun loadedAnnouncement(sectionName: String, resultCount: Int?): String {
        if (resultCount != null) {
            val noun = if (resultCount == 1) "result" else "results"
            return "${NumberFormat.getIntegerInstance().format(resultCount)} $noun"
        }
        return "$sectionName loaded"
    }

    /**
     * Nothing is said when the skeleton never appeared. Focus on the loading element moves into the
     * content (or the error, so TalkBack is not left on an element that is gone). Focus anywhere
     * else stays put, and a failure says nothing: the error view has its own text.
     */
    fun voiceOverArrival(
        skeletonWasShown: Boolean,
        focusIsOnLoading: Boolean,
        sectionName: String,
        resultCount: Int?,
        phase: LoadingHandoffPhase
    ): LoadingHandoffArrival {
        if (!skeletonWasShown || phase == LoadingHandoffPhase.Loading) return LoadingHandoffArrival.Silent
        if (focusIsOnLoading) return LoadingHandoffArrival.MoveFocus
        if (phase == LoadingHandoffPhase.Failed) return LoadingHandoffArrival.Silent
        return LoadingHandoffArrival.Announce(loadedAnnouncement(sectionName, resultCount))
    }

    /**
     * How long the clock sleeps. Pending loads sleep until the show delay; a visible skeleton or a
     * fade sleeps one frame. Reduce Motion's static skeleton only polls the waiting line.
     */
    fun tick(input: LoadingHandoffInputs): Double {
        val shown = visual(input)
        if (shown.passesThrough || shown.isSettled) return 0.0
        if (input.reduceMotion && input.phase == LoadingHandoffPhase.Loading && shown.showsSkeleton) return 0.1
        if (!shown.showsSkeleton && !shown.showsContent) {
            val due = input.startedAt + SkeletonHandoffTiming.SHOW_DELAY
            return max(1.0 / 60.0, due - input.now)
        }
        return 1.0 / 60.0
    }

    /** A reload already loading while the previous resolve is still stored is not this load. */
    fun suppressesStaleLoadingClock(phase: LoadingHandoffPhase, resolvedAt: Double?): Boolean =
        phase == LoadingHandoffPhase.Loading && resolvedAt != null

    /** A Reduce Motion skeleton that is already up does not change between frames. */
    fun advancesClock(input: LoadingHandoffInputs): Boolean =
        !(input.reduceMotion && input.phase == LoadingHandoffPhase.Loading && visual(input).showsSkeleton)

    private fun loadingVisual(input: LoadingHandoffInputs): LoadingHandoffVisual {
        val show = reached(input.now - input.startedAt, SkeletonHandoffTiming.SHOW_DELAY)
        val waiting = show && input.waitingOnAO3
        return LoadingHandoffVisual(
            showsSkeleton = show,
            skeletonOpacity = if (show) 1.0 else 0.0,
            showsContent = false,
            contentOpacity = 0.0,
            contentPhase = LoadingHandoffPhase.Loading,
            waitingLineOpacity = if (waiting) 1.0 else 0.0,
            contentAccessible = false,
            pulseFrozen = false,
            skeletonWasShown = show,
            isSettled = false,
            passesThrough = false
        )
    }

    private fun fadeVisual(input: LoadingHandoffInputs, showedSkeleton: Boolean, progress: Double): LoadingHandoffVisual {
        val (skeleton, content) = SkeletonHandoffTiming.crossFadeOpacities(progress)
        val waiting = showedSkeleton && input.waitingOnAO3
        return LoadingHandoffVisual(
            showsSkeleton = showedSkeleton,
            skeletonOpacity = if (showedSkeleton) skeleton else 0.0,
            showsContent = true,
            contentOpacity = content,
            contentPhase = input.phase,
            // The layer opacity is the fade. The line stays fully on so the two do not multiply.
            waitingLineOpacity = if (waiting) 1.0 else 0.0,
            // Opacity 0 is not a screen-reader target; the loading element stays until this is true.
            contentAccessible = content > 0,
            pulseFrozen = true,
            skeletonWasShown = showedSkeleton,
            isSettled = false,
            passesThrough = false
        )
    }

    private fun settled(phase: LoadingHandoffPhase, skeletonWasShown: Boolean) = LoadingHandoffVisual(
        showsSkeleton = false,
        skeletonOpacity = 0.0,
        showsContent = true,
        contentOpacity = 1.0,
        contentPhase = phase,
        waitingLineOpacity = 0.0,
        contentAccessible = true,
        pulseFrozen = true,
        skeletonWasShown = skeletonWasShown,
        isSettled = true,
        passesThrough = false
    )

    private fun passThrough(phase: LoadingHandoffPhase) = settled(phase, skeletonWasShown = false).copy(passesThrough = true)
}
