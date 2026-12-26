package io.github.cidy02.kudos.ui.subject

import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase.Empty
import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase.Failed
import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase.Loaded
import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase.Loading
import java.text.NumberFormat
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WORK-16: the handoff clock, mirroring iOS `KudosTests/SkeletonHandoffTests.swift` (T-SKEL,
 * T-689) test for test. Instants are injected; nothing here sleeps or contacts AO3.
 */
class SkeletonHandoffStateTest {
    private val start = 10_000.0

    private fun visual(
        phase: LoadingHandoffPhase,
        resolved: Double?,
        at: Double,
        waiting: Boolean,
        reduceMotion: Boolean = false,
        painted: Boolean? = null
    ): LoadingHandoffVisual = LoadingHandoffState.visual(
        LoadingHandoffInputs(
            phase = phase,
            startedAt = start,
            resolvedAt = resolved?.let { start + it },
            waitingOnAO3 = waiting,
            reduceMotion = reduceMotion,
            now = start + at,
            paintedSkeleton = painted
        )
    )

    private fun near(expected: Double, actual: Double, tolerance: Double = 0.0001) =
        assertTrue("expected $expected, got $actual", abs(expected - actual) < tolerance)

    // iOS timingsMatchTheSignedOffDuetNumbers
    @Test fun timingsMatchTheSignedOffDuetNumbers() {
        assertEquals(0.150, SkeletonHandoffTiming.SHOW_DELAY, 0.0)
        assertEquals(0.180, SkeletonHandoffTiming.CROSS_FADE, 0.0)
        assertEquals(0.150, SkeletonHandoffTiming.REDUCE_MOTION_CROSS_FADE, 0.0)
        assertEquals(1.1, SkeletonHandoffTiming.PULSE_PERIOD, 0.0)
        assertEquals(0.55, SkeletonHandoffTiming.PULSE_MINIMUM_OPACITY, 0.0)
        assertEquals(1.0, SkeletonHandoffTiming.PULSE_RESTING_OPACITY, 0.0)
        assertEquals(SkeletonHandoffTiming.CROSS_FADE, SkeletonHandoffTiming.fadeDuration(false), 0.0)
        assertEquals(SkeletonHandoffTiming.REDUCE_MOTION_CROSS_FADE, SkeletonHandoffTiming.fadeDuration(true), 0.0)
    }

    // iOS crossFadeKeepsSkeletonAndContentOnOneCurve
    @Test fun crossFadeKeepsSkeletonAndContentOnOneCurve() {
        val ends = SkeletonHandoffTiming.crossFadeOpacities(0.0)
        assertEquals(1.0, ends.first, 0.0)
        assertEquals(0.0, ends.second, 0.0)
        val done = SkeletonHandoffTiming.crossFadeOpacities(1.0)
        assertEquals(0.0, done.first, 0.0)
        assertEquals(1.0, done.second, 0.0)
        val mid = SkeletonHandoffTiming.crossFadeOpacities(0.5)
        near(1.0, mid.first + mid.second)
        assertTrue(mid.second > 0.5)
    }

    // iOS openingAlreadyResolvedDoesNotGrowASkeletonLater
    @Test fun openingAlreadyResolvedDoesNotGrowASkeletonLater() {
        assertEquals(start, LoadingHandoffState.initialResolvedAt(Loaded, start)!!, 0.0)
        assertEquals(start, LoadingHandoffState.initialResolvedAt(Empty, start)!!, 0.0)
        assertEquals(start, LoadingHandoffState.initialResolvedAt(Failed, start)!!, 0.0)
        assertNull(LoadingHandoffState.initialResolvedAt(Loading, start))
        val later = visual(Loaded, resolved = 0.0, at = 10.0, waiting = false)
        assertTrue(later.passesThrough)
        assertFalse(later.skeletonWasShown)
    }

    // iOS dataAt50msNeverShowsASkeleton
    @Test fun dataAt50msNeverShowsASkeleton() {
        val early = visual(Loading, null, 0.040, false)
        assertFalse(early.showsSkeleton)
        assertEquals(0.0, early.contentOpacity, 0.0)
        assertFalse(early.passesThrough)

        val landed = visual(Loaded, 0.050, 0.050, false)
        assertTrue(landed.passesThrough)
        assertFalse(landed.showsSkeleton)
        assertFalse(landed.skeletonWasShown)
        assertEquals(1.0, landed.contentOpacity, 0.0)
        assertTrue(landed.isSettled)

        val later = visual(Loaded, 0.050, 0.400, false)
        assertTrue(later.passesThrough)
        assertFalse(later.skeletonWasShown)
    }

    // iOS dataAt240msHoldsTheSkeletonFromTheShowDelayThenFades
    @Test fun dataAt240msHoldsTheSkeletonFromTheShowDelayThenFades() {
        assertFalse(visual(Loading, null, SkeletonHandoffTiming.SHOW_DELAY - 0.001, false).showsSkeleton)

        val shown = visual(Loading, null, SkeletonHandoffTiming.SHOW_DELAY, false)
        assertTrue(shown.showsSkeleton)
        assertEquals(1.0, shown.skeletonOpacity, 0.0)
        assertFalse(shown.showsContent)

        val handoff = visual(Loaded, 0.240, 0.240, false)
        assertTrue(handoff.showsSkeleton)
        assertTrue(handoff.showsContent)
        assertTrue(handoff.skeletonWasShown)
        assertFalse(handoff.isSettled)
        assertFalse(handoff.passesThrough)
        assertEquals(1.0, handoff.skeletonOpacity, 0.0)
        assertEquals(0.0, handoff.contentOpacity, 0.0)

        val halfway = visual(Loaded, 0.240, 0.240 + SkeletonHandoffTiming.CROSS_FADE / 2, false)
        val curve = SkeletonHandoffTiming.crossFadeOpacities(0.5)
        near(curve.first, halfway.skeletonOpacity)
        near(curve.second, halfway.contentOpacity)
        assertTrue(halfway.pulseFrozen)

        val settled = visual(Loaded, 0.240, 0.240 + SkeletonHandoffTiming.CROSS_FADE, false)
        assertTrue(settled.isSettled)
        assertFalse(settled.showsSkeleton)
        assertEquals(1.0, settled.contentOpacity, 0.0)
        assertTrue(settled.skeletonWasShown)
    }

    // iOS dataAt600msHandsOffAt600msWithNoMinimumHold
    @Test fun dataAt600msHandsOffAt600msWithNoMinimumHold() {
        val still = visual(Loading, null, 0.599, false)
        assertTrue(still.showsSkeleton)
        assertFalse(still.showsContent)

        val handoff = visual(Loaded, 0.600, 0.600, false)
        assertTrue(handoff.showsSkeleton)
        assertTrue(handoff.showsContent)
        assertFalse(handoff.isSettled)

        assertFalse(visual(Loaded, 0.600, 0.600 + SkeletonHandoffTiming.CROSS_FADE - 0.001, false).isSettled)
        val settled = visual(Loaded, 0.600, 0.600 + SkeletonHandoffTiming.CROSS_FADE, false)
        assertTrue(settled.isSettled)
        assertEquals(1.0, settled.contentOpacity, 0.0)
    }

    // iOS pacingHoldShowsTheWaitingLineAndASlowLocalLoadDoesNot
    @Test fun pacingHoldShowsTheWaitingLineAndASlowLocalLoadDoesNot() {
        val held = visual(Loading, null, 0.200, true)
        assertTrue(held.showsSkeleton)
        assertEquals(1.0, held.waitingLineOpacity, 0.0)

        val local = visual(Loading, null, 0.200, false)
        assertTrue(local.showsSkeleton)
        assertEquals(0.0, local.waitingLineOpacity, 0.0)

        val beforeSkeleton = visual(Loading, null, 0.050, true)
        assertFalse(beforeSkeleton.showsSkeleton)
        assertEquals(0.0, beforeSkeleton.waitingLineOpacity, 0.0)
    }

    // iOS failureAtAnyPointReachesTheErrorThroughTheFade
    @Test fun failureAtAnyPointReachesTheErrorThroughTheFade() {
        val fast = visual(Failed, 0.050, 0.050, false)
        assertFalse(fast.passesThrough)
        assertFalse(fast.showsSkeleton)
        assertFalse(fast.skeletonWasShown)
        assertTrue(fast.showsContent)
        assertEquals(0.0, fast.contentOpacity, 0.0)
        assertEquals(Failed, fast.contentPhase)

        val fastDone = visual(Failed, 0.050, 0.050 + SkeletonHandoffTiming.CROSS_FADE, false)
        assertTrue(fastDone.isSettled)
        assertEquals(Failed, fastDone.contentPhase)
        assertEquals(1.0, fastDone.contentOpacity, 0.0)

        val slow = visual(Failed, 0.400, 0.400, true)
        assertTrue(slow.showsSkeleton)
        assertTrue(slow.skeletonWasShown)
        assertEquals(Failed, slow.contentPhase)
        assertEquals(1.0, slow.skeletonOpacity, 0.0)
        assertEquals(1.0, slow.waitingLineOpacity, 0.0)

        val slowDone = visual(Failed, 0.400, 0.400 + SkeletonHandoffTiming.CROSS_FADE, true)
        assertTrue(slowDone.isSettled)
        assertFalse(slowDone.showsSkeleton)
        assertEquals(0.0, slowDone.waitingLineOpacity, 0.0)
    }

    // iOS reduceMotionUsesTheShortFadeAndNoPulse
    @Test fun reduceMotionUsesTheShortFadeAndNoPulse() {
        assertFalse(visual(Loaded, 0.400, 0.400 + 0.149, false, reduceMotion = true).isSettled)
        assertTrue(
            visual(Loaded, 0.400, 0.400 + SkeletonHandoffTiming.REDUCE_MOTION_CROSS_FADE, false, reduceMotion = true).isSettled
        )
        assertFalse(
            visual(Loaded, 0.400, 0.400 + SkeletonHandoffTiming.REDUCE_MOTION_CROSS_FADE, false, reduceMotion = false).isSettled
        )
    }

    // iOS emptyFollowsTheSameFastPathAndFadeAsLoadedContent
    @Test fun emptyFollowsTheSameFastPathAndFadeAsLoadedContent() {
        val fast = visual(Empty, 0.050, 0.050, false)
        assertTrue(fast.passesThrough)
        assertEquals(Empty, fast.contentPhase)
        assertEquals(LoadingHandoffPage.Empty, LoadingHandoffPage.choice(Empty))
        assertEquals(LoadingHandoffPage.Failure, LoadingHandoffPage.choice(Failed))
        assertEquals(LoadingHandoffPage.Content, LoadingHandoffPage.choice(Loaded))
        assertEquals(LoadingHandoffPage.Content, LoadingHandoffPage.choice(Loading))
        val slow = visual(Empty, 0.400, 0.400, false)
        assertTrue(slow.showsSkeleton)
        assertEquals(Empty, slow.contentPhase)
        assertFalse(slow.isSettled)
    }

    // iOS voiceOverWaitsUntilThePageIsVisibleAndKeepsFocusAcrossTeardown
    @Test fun screenReaderWaitsUntilThePageIsVisibleAndKeepsFocusAcrossTeardown() {
        val hidden = visual(Loaded, 0.240, 0.240, false, painted = true)
        assertEquals(0.0, hidden.contentOpacity, 0.0)
        assertTrue(hidden.showsContent)
        assertFalse(hidden.contentAccessible)
        assertFalse(LoadingHandoffFocus.movesVoiceOver(hidden, resolvedAtStored = true))
        assertFalse(LoadingHandoffFocus.movesVoiceOver(hidden, resolvedAtStored = false))

        val visible = visual(Loaded, 0.240, 0.240 + 1.0 / 60.0, false, painted = true)
        assertTrue(visible.contentOpacity > 0)
        assertTrue(visible.contentAccessible)
        assertTrue(LoadingHandoffFocus.movesVoiceOver(visible, resolvedAtStored = true))
        assertFalse(LoadingHandoffFocus.movesVoiceOver(visible, resolvedAtStored = false))

        assertTrue(LoadingHandoffFocus.retained(trackedWhileLoading = true, snapshot = false))
        assertTrue(LoadingHandoffFocus.retained(trackedWhileLoading = true, snapshot = null))
        assertFalse(LoadingHandoffFocus.retained(trackedWhileLoading = false, snapshot = false))
        assertTrue(LoadingHandoffFocus.retained(trackedWhileLoading = false, snapshot = true))
        val moved = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown = true,
            focusIsOnLoading = LoadingHandoffFocus.retained(trackedWhileLoading = true, snapshot = false),
            sectionName = "Work", resultCount = null, phase = Loaded
        )
        assertEquals(LoadingHandoffArrival.MoveFocus, moved)

        val failed = visual(Failed, 0.400, 0.400 + 0.050, false, painted = true)
        assertTrue(failed.contentOpacity > 0)
        assertTrue(LoadingHandoffFocus.movesVoiceOver(failed, resolvedAtStored = true))
        assertFalse(LoadingHandoffFocus.movesVoiceOver(failed, resolvedAtStored = false))
        val fastFailure = visual(Failed, 0.050, 0.050 + 0.050, false, painted = false)
        assertTrue(fastFailure.contentOpacity > 0)
        assertFalse(LoadingHandoffFocus.movesVoiceOver(fastFailure, resolvedAtStored = true))
        val fast = visual(Loaded, 0.050, 0.050, false, painted = false)
        assertTrue(fast.passesThrough)
        assertFalse(LoadingHandoffFocus.movesVoiceOver(fast, resolvedAtStored = true))

        val fadingLine = visual(Loaded, 0.400, 0.400 + SkeletonHandoffTiming.CROSS_FADE / 2, true, painted = true)
        assertEquals(1.0, fadingLine.waitingLineOpacity, 0.0)
        assertTrue(fadingLine.skeletonOpacity < 1)
        assertTrue(fadingLine.skeletonOpacity > 0)

        // T-689: a resolve that clears the live flag keeps the line that was already up.
        assertTrue(LoadingHandoffState.waitingForVisual(Loading, live = true, frozen = false))
        assertFalse(LoadingHandoffState.waitingForVisual(Loading, live = false, frozen = true))
        assertTrue(LoadingHandoffState.waitingForVisual(Loaded, live = false, frozen = true))
        assertFalse(LoadingHandoffState.waitingForVisual(Loaded, live = true, frozen = false))
        assertTrue(LoadingHandoffState.waitingForVisual(Failed, live = false, frozen = true))
        assertFalse(LoadingHandoffState.waitingForVisual(Loaded, live = false, frozen = null))

        assertTrue(LoadingHandoffFocus.clearsContentFocus(Loading))
        assertFalse(LoadingHandoffFocus.clearsContentFocus(Loaded))
        assertFalse(LoadingHandoffFocus.clearsContentFocus(Failed))
    }

    // iOS unpaintedSkeletonDoesNotAppearWhenTheTimerWakesLate
    @Test fun unpaintedSkeletonDoesNotAppearWhenTheTimerWakesLate() {
        val late = visual(Loaded, 0.165, 0.165, false, painted = false)
        assertTrue(late.passesThrough)
        assertFalse(late.showsSkeleton)
        assertFalse(late.skeletonWasShown)
        val painted = visual(Loaded, 0.165, 0.165, false, painted = true)
        assertTrue(painted.showsSkeleton)
        assertEquals(0.0, painted.contentOpacity, 0.0)
        assertFalse(painted.passesThrough)
        assertTrue(LoadingHandoffState.suppressesStaleLoadingClock(Loading, start))
        assertFalse(LoadingHandoffState.suppressesStaleLoadingClock(Loading, null))
        assertFalse(LoadingHandoffState.suppressesStaleLoadingClock(Loaded, start))
        assertFalse(LoadingHandoffState.suppressesStaleLoadingClock(Failed, start))
    }

    // iOS resolvingEdgeRemembersFocusBeforeTheInstantIsStored
    @Test fun resolvingEdgeRemembersFocusBeforeTheInstantIsStored() {
        assertEquals(true, LoadingHandoffFocus.wasOnLoading(Loaded, null, loadingFocused = true))
        assertEquals(false, LoadingHandoffFocus.wasOnLoading(Loaded, null, loadingFocused = false))
        assertNull(LoadingHandoffFocus.wasOnLoading(Loaded, start, loadingFocused = true))
        assertNull(LoadingHandoffFocus.wasOnLoading(Loading, null, loadingFocused = true))
    }

    // iOS reduceMotionSkeletonDoesNotAdvanceTheFrameClock
    @Test fun reduceMotionSkeletonDoesNotAdvanceTheFrameClock() {
        val held = LoadingHandoffInputs(Loading, start, null, waitingOnAO3 = true, reduceMotion = true, now = start + 0.200)
        assertFalse(LoadingHandoffState.advancesClock(held))
        assertEquals(0.1, LoadingHandoffState.tick(held), 0.0)
        val waiting = LoadingHandoffState.visual(held)
        assertTrue(waiting.showsSkeleton)
        assertEquals(1.0, waiting.waitingLineOpacity, 0.0)

        val before = LoadingHandoffInputs(Loading, start, null, waitingOnAO3 = false, reduceMotion = true, now = start + 0.040)
        assertTrue(LoadingHandoffState.advancesClock(before))

        val fading = LoadingHandoffInputs(
            Loaded, start, start + 0.400, waitingOnAO3 = false, reduceMotion = true, now = start + 0.450
        )
        assertTrue(LoadingHandoffState.advancesClock(fading))
        assertEquals(1.0 / 60.0, LoadingHandoffState.tick(fading), 0.0)
    }

    // iOS voiceOverStaysQuietWhenTheSkeletonNeverAppeared
    @Test fun screenReaderStaysQuietWhenTheSkeletonNeverAppeared() {
        assertEquals(
            LoadingHandoffArrival.Silent,
            LoadingHandoffState.voiceOverArrival(false, false, "Work", null, Loaded)
        )
        assertEquals(
            LoadingHandoffArrival.Silent,
            LoadingHandoffState.voiceOverArrival(false, true, "Work", null, Failed)
        )
    }

    // iOS voiceOverAnnouncesOnceOrMovesFocusAfterASkeleton
    @Test fun screenReaderAnnouncesOnceOrMovesFocusAfterASkeleton() {
        assertEquals(
            LoadingHandoffArrival.Announce("Work loaded"),
            LoadingHandoffState.voiceOverArrival(true, false, "Work", null, Loaded)
        )
        assertEquals(LoadingHandoffArrival.MoveFocus, LoadingHandoffState.voiceOverArrival(true, true, "Work", null, Loaded))
        assertEquals(LoadingHandoffArrival.Silent, LoadingHandoffState.voiceOverArrival(true, false, "Work", null, Failed))
        assertEquals(LoadingHandoffArrival.MoveFocus, LoadingHandoffState.voiceOverArrival(true, true, "Work", null, Failed))
        assertEquals("Loading Work", LoadingHandoffState.loadingLabel("Work", waiting = false))
        assertEquals("Loading Work. Waiting on AO3.", LoadingHandoffState.loadingLabel("Work", waiting = true))
        assertEquals("1 result", LoadingHandoffState.loadedAnnouncement("Search", 1))
        assertEquals(
            "${NumberFormat.getIntegerInstance().format(1284)} results",
            LoadingHandoffState.loadedAnnouncement("Search", 1284)
        )
    }

    // iOS pulseIsOnePhaseAndFreezesWhenAsked
    @Test fun pulseIsOnePhaseAndFreezesWhenAsked() {
        val half = start + SkeletonHandoffTiming.PULSE_PERIOD / 2
        val first = SkeletonPulse.opacity(half, start, reduceMotion = false)
        val second = SkeletonPulse.opacity(half, start, reduceMotion = false)
        assertEquals(first, second, 0.0)
        near(SkeletonHandoffTiming.PULSE_MINIMUM_OPACITY, first, 0.001)
        near(SkeletonHandoffTiming.PULSE_RESTING_OPACITY, SkeletonPulse.opacity(start, start, false), 0.001)
        val later = start + SkeletonHandoffTiming.PULSE_PERIOD * 0.75
        assertEquals(half, SkeletonPulse.sampledNow(later, half, frozen = true, reduceMotion = false), 0.0)
        assertEquals(later, SkeletonPulse.sampledNow(later, half, frozen = false, reduceMotion = false), 0.0)
        assertEquals(SkeletonHandoffTiming.PULSE_RESTING_OPACITY, SkeletonPulse.opacity(half, start, reduceMotion = true), 0.0)
        assertEquals(later, SkeletonPulse.sampledNow(later, half, frozen = true, reduceMotion = true), 0.0)
    }
}
