import Foundation
import SwiftUI
import Testing
@testable import Kudos

/// The pilot's handoff clock. Dates are injected; nothing here sleeps or contacts AO3.
struct SkeletonHandoffTests {
    private let start = Date(timeIntervalSinceReferenceDate: 10_000)

    // MARK: Timings live in one place

    @Test func timingsMatchTheSignedOffDuetNumbers() {
        #expect(SkeletonHandoffTiming.showDelay == 0.150)
        #expect(SkeletonHandoffTiming.crossFade == 0.180)
        #expect(SkeletonHandoffTiming.reduceMotionCrossFade == 0.150)
        #expect(SkeletonHandoffTiming.pulsePeriod == 1.1)
        #expect(SkeletonHandoffTiming.pulseMinimumOpacity == 0.55)
        #expect(SkeletonHandoffTiming.pulseRestingOpacity == 1)
        #expect(SkeletonHandoffTiming.fadeDuration(reduceMotion: false) == SkeletonHandoffTiming.crossFade)
        #expect(SkeletonHandoffTiming.fadeDuration(reduceMotion: true) == SkeletonHandoffTiming.reduceMotionCrossFade)
    }

    @Test func crossFadeKeepsSkeletonAndContentOnOneCurve() {
        let ends = SkeletonHandoffTiming.crossFadeOpacities(progress: 0)
        #expect(ends.skeleton == 1)
        #expect(ends.content == 0)
        let done = SkeletonHandoffTiming.crossFadeOpacities(progress: 1)
        #expect(done.skeleton == 0)
        #expect(done.content == 1)
        let mid = SkeletonHandoffTiming.crossFadeOpacities(progress: 0.5)
        #expect(abs((mid.skeleton + mid.content) - 1) < 0.0001)
        // Ease-out is ahead of a straight line at the halfway mark.
        #expect(mid.content > 0.5)
    }

    // MARK: State machine (brief section 6, the cases this pilot owns)

    @Test func openingAlreadyResolvedDoesNotGrowASkeletonLater() {
        let opened = LoadingHandoffState.initialResolvedAt(phase: .loaded, now: start)
        #expect(opened == start)
        #expect(LoadingHandoffState.initialResolvedAt(phase: .empty, now: start) == start)
        #expect(LoadingHandoffState.initialResolvedAt(phase: .failed, now: start) == start)
        #expect(LoadingHandoffState.initialResolvedAt(phase: .loading, now: start) == nil)
        // The view stores that instant. A clock tick seconds later still passes through.
        let later = visual(phase: .loaded, resolved: 0, at: 10, waiting: false)
        #expect(later.passesThrough)
        #expect(!later.skeletonWasShown)
    }

    @Test func dataAt50msNeverShowsASkeleton() {
        let early = visual(phase: .loading, resolved: nil, at: 0.040, waiting: false)
        #expect(!early.showsSkeleton)
        #expect(early.contentOpacity == 0)
        #expect(!early.passesThrough)

        let landed = visual(phase: .loaded, resolved: 0.050, at: 0.050, waiting: false)
        #expect(landed.passesThrough)
        #expect(!landed.showsSkeleton)
        #expect(!landed.skeletonWasShown)
        #expect(landed.contentOpacity == 1)
        #expect(landed.isSettled)

        let later = visual(phase: .loaded, resolved: 0.050, at: 0.400, waiting: false)
        #expect(later.passesThrough)
        #expect(!later.skeletonWasShown)
    }

    @Test func dataAt240msHoldsTheSkeletonFromTheShowDelayThenFades() {
        let before = visual(phase: .loading, resolved: nil, at: SkeletonHandoffTiming.showDelay - 0.001, waiting: false)
        #expect(!before.showsSkeleton)

        let shown = visual(phase: .loading, resolved: nil, at: SkeletonHandoffTiming.showDelay, waiting: false)
        #expect(shown.showsSkeleton)
        #expect(shown.skeletonOpacity == 1)
        #expect(!shown.showsContent)

        let handoff = visual(phase: .loaded, resolved: 0.240, at: 0.240, waiting: false)
        #expect(handoff.showsSkeleton)
        #expect(handoff.showsContent)
        #expect(handoff.skeletonWasShown)
        #expect(!handoff.isSettled)
        #expect(!handoff.passesThrough)
        #expect(handoff.skeletonOpacity == 1)
        #expect(handoff.contentOpacity == 0)

        let halfway = visual(
            phase: .loaded, resolved: 0.240, at: 0.240 + SkeletonHandoffTiming.crossFade / 2, waiting: false
        )
        let curve = SkeletonHandoffTiming.crossFadeOpacities(progress: 0.5)
        #expect(abs(halfway.skeletonOpacity - curve.skeleton) < 0.0001)
        #expect(abs(halfway.contentOpacity - curve.content) < 0.0001)
        #expect(halfway.pulseFrozen)

        let settled = visual(
            phase: .loaded, resolved: 0.240, at: 0.240 + SkeletonHandoffTiming.crossFade, waiting: false
        )
        #expect(settled.isSettled)
        #expect(!settled.showsSkeleton)
        #expect(settled.contentOpacity == 1)
        #expect(settled.skeletonWasShown)
    }

    @Test func dataAt600msHandsOffAt600msWithNoMinimumHold() {
        let still = visual(phase: .loading, resolved: nil, at: 0.599, waiting: false)
        #expect(still.showsSkeleton)
        #expect(!still.showsContent)

        let handoff = visual(phase: .loaded, resolved: 0.600, at: 0.600, waiting: false)
        #expect(handoff.showsSkeleton)
        #expect(handoff.showsContent)
        #expect(!handoff.isSettled)

        let notYet = visual(
            phase: .loaded, resolved: 0.600, at: 0.600 + SkeletonHandoffTiming.crossFade - 0.001, waiting: false
        )
        #expect(!notYet.isSettled)

        let settled = visual(
            phase: .loaded, resolved: 0.600, at: 0.600 + SkeletonHandoffTiming.crossFade, waiting: false
        )
        #expect(settled.isSettled)
        #expect(settled.contentOpacity == 1)
    }

    @Test func pacingHoldShowsTheWaitingLineAndASlowLocalLoadDoesNot() {
        let held = visual(phase: .loading, resolved: nil, at: 0.200, waiting: true)
        #expect(held.showsSkeleton)
        #expect(held.waitingLineOpacity == 1)

        let local = visual(phase: .loading, resolved: nil, at: 0.200, waiting: false)
        #expect(local.showsSkeleton)
        #expect(local.waitingLineOpacity == 0)

        let beforeSkeleton = visual(phase: .loading, resolved: nil, at: 0.050, waiting: true)
        #expect(!beforeSkeleton.showsSkeleton)
        #expect(beforeSkeleton.waitingLineOpacity == 0)
    }

    @Test func failureAtAnyPointReachesTheErrorThroughTheFade() {
        let fast = visual(phase: .failed, resolved: 0.050, at: 0.050, waiting: false)
        #expect(!fast.passesThrough)
        #expect(!fast.showsSkeleton)
        #expect(!fast.skeletonWasShown)
        #expect(fast.showsContent)
        #expect(fast.contentOpacity == 0)
        #expect(fast.contentPhase == .failed)

        let fastDone = visual(
            phase: .failed, resolved: 0.050, at: 0.050 + SkeletonHandoffTiming.crossFade, waiting: false
        )
        #expect(fastDone.isSettled)
        #expect(fastDone.contentPhase == .failed)
        #expect(fastDone.contentOpacity == 1)

        let slow = visual(phase: .failed, resolved: 0.400, at: 0.400, waiting: true)
        #expect(slow.showsSkeleton)
        #expect(slow.skeletonWasShown)
        #expect(slow.contentPhase == .failed)
        #expect(slow.skeletonOpacity == 1)
        #expect(slow.waitingLineOpacity == 1)

        let slowDone = visual(
            phase: .failed, resolved: 0.400, at: 0.400 + SkeletonHandoffTiming.crossFade, waiting: true
        )
        #expect(slowDone.isSettled)
        #expect(!slowDone.showsSkeleton)
        #expect(slowDone.waitingLineOpacity == 0)
    }

    @Test func reduceMotionUsesTheShortFadeAndNoPulse() {
        let mid = visual(
            phase: .loaded, resolved: 0.400, at: 0.400 + 0.149, waiting: false, reduceMotion: true
        )
        #expect(!mid.isSettled)
        let done = visual(
            phase: .loaded, resolved: 0.400, at: 0.400 + SkeletonHandoffTiming.reduceMotionCrossFade,
            waiting: false, reduceMotion: true
        )
        #expect(done.isSettled)
        // The full fade is longer, so the same instant is still crossing.
        let stillFading = visual(
            phase: .loaded, resolved: 0.400, at: 0.400 + SkeletonHandoffTiming.reduceMotionCrossFade,
            waiting: false, reduceMotion: false
        )
        #expect(!stillFading.isSettled)
    }

    @Test func emptyFollowsTheSameFastPathAndFadeAsLoadedContent() {
        let fast = visual(phase: .empty, resolved: 0.050, at: 0.050, waiting: false)
        #expect(fast.passesThrough)
        #expect(fast.contentPhase == .empty)
        #expect(LoadingHandoffPage.choice(for: .empty) == .empty)
        #expect(LoadingHandoffPage.choice(for: .failed) == .failure)
        #expect(LoadingHandoffPage.choice(for: .loaded) == .content)
        #expect(LoadingHandoffPage.choice(for: .loading) == .content)
        let slow = visual(phase: .empty, resolved: 0.400, at: 0.400, waiting: false)
        #expect(slow.showsSkeleton)
        #expect(slow.contentPhase == .empty)
        #expect(!slow.isSettled)
    }

    @Test func voiceOverWaitsUntilThePageIsVisibleAndKeepsFocusAcrossTeardown() {
        // The first fade frame is opacity 0. Focus must not move yet, and the
        // rows stay out of VoiceOver. The resolve date has to be stored too:
        // the view's stand-in clock would otherwise fire on that same pass.
        let hidden = visual(phase: .loaded, resolved: 0.240, at: 0.240, waiting: false, painted: true)
        #expect(hidden.contentOpacity == 0)
        #expect(hidden.showsContent)
        #expect(!hidden.contentAccessible)
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: hidden, resolvedAtStored: true))
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: hidden, resolvedAtStored: false))

        let visible = visual(
            phase: .loaded, resolved: 0.240, at: 0.240 + 1.0 / 60.0, waiting: false, painted: true
        )
        #expect(visible.contentOpacity > 0)
        #expect(visible.contentAccessible)
        #expect(LoadingHandoffFocus.movesVoiceOver(visual: visible, resolvedAtStored: true))
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: visible, resolvedAtStored: false))

        // A teardown snapshot of false must not erase focus tracked while loading.
        #expect(LoadingHandoffFocus.retained(trackedWhileLoading: true, snapshot: false))
        #expect(LoadingHandoffFocus.retained(trackedWhileLoading: true, snapshot: nil))
        #expect(!LoadingHandoffFocus.retained(trackedWhileLoading: false, snapshot: false))
        #expect(LoadingHandoffFocus.retained(trackedWhileLoading: false, snapshot: true))
        let moved = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true,
            focusIsOnLoading: LoadingHandoffFocus.retained(trackedWhileLoading: true, snapshot: false),
            sectionName: "Work", resultCount: nil, phase: .loaded
        )
        #expect(moved == .moveFocus)

        let failed = visual(
            phase: .failed, resolved: 0.400, at: 0.400 + 0.050, waiting: false, painted: true
        )
        #expect(failed.contentOpacity > 0)
        #expect(LoadingHandoffFocus.movesVoiceOver(visual: failed, resolvedAtStored: true))
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: failed, resolvedAtStored: false))
        // A failure before the show delay had no loading element to lose focus from.
        let fastFailure = visual(
            phase: .failed, resolved: 0.050, at: 0.050 + 0.050, waiting: false, painted: false
        )
        #expect(fastFailure.contentOpacity > 0)
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: fastFailure, resolvedAtStored: true))
        let fast = visual(phase: .loaded, resolved: 0.050, at: 0.050, waiting: false, painted: false)
        #expect(fast.passesThrough)
        #expect(!LoadingHandoffFocus.movesVoiceOver(visual: fast, resolvedAtStored: true))

        // The line stays fully on during the fade. The layer opacity is the curve,
        // so a second copy of that curve would square it.
        let fadingLine = visual(
            phase: .loaded, resolved: 0.400,
            at: 0.400 + SkeletonHandoffTiming.crossFade / 2, waiting: true, painted: true
        )
        #expect(fadingLine.waitingLineOpacity == 1)
        #expect(fadingLine.skeletonOpacity < 1)
        #expect(fadingLine.skeletonOpacity > 0)

        // The view passes `waitingForVisual`. A resolve that clears the live
        // flag keeps the line that was already up.
        #expect(LoadingHandoffState.waitingForVisual(phase: .loading, live: true, frozen: false))
        #expect(!LoadingHandoffState.waitingForVisual(phase: .loading, live: false, frozen: true))
        #expect(LoadingHandoffState.waitingForVisual(phase: .loaded, live: false, frozen: true))
        #expect(!LoadingHandoffState.waitingForVisual(phase: .loaded, live: true, frozen: false))
        #expect(LoadingHandoffState.waitingForVisual(phase: .failed, live: false, frozen: true))
        #expect(!LoadingHandoffState.waitingForVisual(phase: .loaded, live: false, frozen: nil))

        #expect(LoadingHandoffFocus.clearsContentFocus(onEntering: .loading))
        #expect(!LoadingHandoffFocus.clearsContentFocus(onEntering: .loaded))
        #expect(!LoadingHandoffFocus.clearsContentFocus(onEntering: .failed))
    }

    @Test func unpaintedSkeletonDoesNotAppearWhenTheTimerWakesLate() {
        let late = visual(phase: .loaded, resolved: 0.165, at: 0.165, waiting: false, painted: false)
        #expect(late.passesThrough)
        #expect(!late.showsSkeleton)
        #expect(!late.skeletonWasShown)
        let painted = visual(phase: .loaded, resolved: 0.165, at: 0.165, waiting: false, painted: true)
        #expect(painted.showsSkeleton)
        #expect(painted.contentOpacity == 0)
        #expect(!painted.passesThrough)
        // A reload's body pass still holds the previous resolve. That is not this load.
        #expect(LoadingHandoffState.suppressesStaleLoadingClock(phase: .loading, resolvedAt: start))
        #expect(!LoadingHandoffState.suppressesStaleLoadingClock(phase: .loading, resolvedAt: nil))
        #expect(!LoadingHandoffState.suppressesStaleLoadingClock(phase: .loaded, resolvedAt: start))
        #expect(!LoadingHandoffState.suppressesStaleLoadingClock(phase: .failed, resolvedAt: start))
    }

    @Test func resolvingEdgeRemembersFocusBeforeTheInstantIsStored() {
        #expect(LoadingHandoffFocus.wasOnLoading(
            phase: .loaded, resolvedAt: nil, loadingFocused: true
        ) == true)
        #expect(LoadingHandoffFocus.wasOnLoading(
            phase: .loaded, resolvedAt: nil, loadingFocused: false
        ) == false)
        #expect(LoadingHandoffFocus.wasOnLoading(
            phase: .loaded, resolvedAt: start, loadingFocused: true
        ) == nil)
        #expect(LoadingHandoffFocus.wasOnLoading(
            phase: .loading, resolvedAt: nil, loadingFocused: true
        ) == nil)
    }

    @Test func reduceMotionSkeletonDoesNotAdvanceTheFrameClock() {
        let held = LoadingHandoffInputs(
            phase: .loading, startedAt: start, resolvedAt: nil, waitingOnAO3: true,
            reduceMotion: true, now: start.addingTimeInterval(0.200), paintedSkeleton: nil
        )
        #expect(!LoadingHandoffState.advancesClock(held))
        #expect(LoadingHandoffState.tick(held) == 0.1)
        let waiting = LoadingHandoffState.visual(held)
        #expect(waiting.showsSkeleton)
        #expect(waiting.waitingLineOpacity == 1)

        let before = LoadingHandoffInputs(
            phase: .loading, startedAt: start, resolvedAt: nil, waitingOnAO3: false,
            reduceMotion: true, now: start.addingTimeInterval(0.040), paintedSkeleton: nil
        )
        #expect(LoadingHandoffState.advancesClock(before))

        let fading = LoadingHandoffInputs(
            phase: .loaded, startedAt: start, resolvedAt: start.addingTimeInterval(0.400),
            waitingOnAO3: false, reduceMotion: true, now: start.addingTimeInterval(0.450),
            paintedSkeleton: nil
        )
        #expect(LoadingHandoffState.advancesClock(fading))
        #expect(LoadingHandoffState.tick(fading) == 1.0 / 60.0)
    }

    // MARK: VoiceOver

    @Test func voiceOverStaysQuietWhenTheSkeletonNeverAppeared() {
        let arrival = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: false, focusIsOnLoading: false, sectionName: "Work",
            resultCount: nil, phase: .loaded
        )
        #expect(arrival == .silent)
        let failed = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: false, focusIsOnLoading: true, sectionName: "Work",
            resultCount: nil, phase: .failed
        )
        #expect(failed == .silent)
    }

    @Test func voiceOverAnnouncesOnceOrMovesFocusAfterASkeleton() {
        let spoken = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true, focusIsOnLoading: false, sectionName: "Work",
            resultCount: nil, phase: .loaded
        )
        #expect(spoken == .announce("Work loaded"))
        let focused = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true, focusIsOnLoading: true, sectionName: "Work",
            resultCount: nil, phase: .loaded
        )
        #expect(focused == .moveFocus)
        let error = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true, focusIsOnLoading: false, sectionName: "Work",
            resultCount: nil, phase: .failed
        )
        #expect(error == .silent)
        let focusedError = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true, focusIsOnLoading: true, sectionName: "Work",
            resultCount: nil, phase: .failed
        )
        #expect(focusedError == .moveFocus)
        #expect(LoadingHandoffState.loadingLabel(sectionName: "Work", waiting: false) == "Loading Work")
        #expect(
            LoadingHandoffState.loadingLabel(sectionName: "Work", waiting: true)
                == "Loading Work. Waiting on AO3."
        )
        #expect(LoadingHandoffState.loadedAnnouncement(sectionName: "Search", resultCount: 1) == "1 result")
        #expect(
            LoadingHandoffState.loadedAnnouncement(sectionName: "Search", resultCount: 1284)
                == "\(1284.formatted()) results"
        )
    }

    // MARK: Shared pulse

    @Test func pulseIsOnePhaseAndFreezesWhenAsked() {
        let half = start.addingTimeInterval(SkeletonHandoffTiming.pulsePeriod / 2)
        let first = SkeletonPulse.opacity(now: half, startedAt: start, frozen: false, reduceMotion: false)
        let second = SkeletonPulse.opacity(now: half, startedAt: start, frozen: false, reduceMotion: false)
        #expect(first == second)
        #expect(abs(first - SkeletonHandoffTiming.pulseMinimumOpacity) < 0.001)
        let resting = SkeletonPulse.opacity(now: start, startedAt: start, frozen: false, reduceMotion: false)
        #expect(abs(resting - SkeletonHandoffTiming.pulseRestingOpacity) < 0.001)
        // A freeze holds the phase at `now`. It does not jump back to rest.
        let frozen = SkeletonPulse.opacity(now: half, startedAt: start, frozen: true, reduceMotion: false)
        #expect(abs(frozen - first) < 0.001)
        let later = start.addingTimeInterval(SkeletonHandoffTiming.pulsePeriod * 0.75)
        let held = SkeletonPulse.sampledNow(
            now: later, resolvedAt: half, frozen: true, reduceMotion: false
        )
        #expect(held == half)
        let live = SkeletonPulse.sampledNow(
            now: later, resolvedAt: half, frozen: false, reduceMotion: false
        )
        #expect(live == later)
        let reduced = SkeletonPulse.opacity(now: half, startedAt: start, frozen: false, reduceMotion: true)
        #expect(reduced == SkeletonHandoffTiming.pulseRestingOpacity)
        let reducedFreeze = SkeletonPulse.sampledNow(
            now: later, resolvedAt: half, frozen: true, reduceMotion: true
        )
        #expect(reducedFreeze == later)
    }

    // MARK: Work Detail wiring the view calls

    @Test func debugDelayHoldsOnlyAPositiveDebugInterval() {
        #expect(WorkDetailDebugDelay.phase(forDelay: 0) == .loaded)
        #expect(WorkDetailDebugDelay.phase(forDelay: -2) == .loaded)
        #expect(WorkDetailDebugDelay.phase(forDelay: 2) == .loading)
    }

    @Test func debugDelayReadsTheLaunchDefault() {
        #if DEBUG
        let defaults = UserDefaults.standard
        let key = WorkDetailDebugDelay.defaultsKey
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(2.5, forKey: key)
        #expect(WorkDetailDebugDelay.seconds == 2.5)
        #expect(WorkDetailDebugDelay.phase(forDelay: WorkDetailDebugDelay.seconds) == .loading)
        defaults.removeObject(forKey: key)
        #expect(WorkDetailDebugDelay.seconds == 0)
        #expect(WorkDetailDebugDelay.phase(forDelay: WorkDetailDebugDelay.seconds) == .loaded)
        #else
        #expect(WorkDetailDebugDelay.seconds == 0)
        #expect(WorkDetailDebugDelay.phase(forDelay: WorkDetailDebugDelay.seconds) == .loaded)
        #endif
    }

    @Test func linkedLandingPhaseMatchesWhatTheScreenPasses() {
        #expect(LinkedWorkLandingLoad.phase(
            hasWork: false, hasSummary: false, hasError: false, needsLogin: false
        ) == .loading)
        #expect(LinkedWorkLandingLoad.phase(
            hasWork: true, hasSummary: false, hasError: true, needsLogin: true
        ) == .loaded)
        #expect(LinkedWorkLandingLoad.phase(
            hasWork: false, hasSummary: true, hasError: false, needsLogin: false
        ) == .loaded)
        #expect(LinkedWorkLandingLoad.phase(
            hasWork: false, hasSummary: false, hasError: true, needsLogin: false
        ) == .failed)
        #expect(LinkedWorkLandingLoad.phase(
            hasWork: false, hasSummary: false, hasError: false, needsLogin: true
        ) == .failed)
    }

    // MARK: AO3 pacing signal (no network)

    @Test func scopedPaceHoldIsVisibleOnlyWhileThatRequestSleeps() async throws {
        let screen = AO3PacingWaitToken()
        let other = AO3PacingWaitToken()
        let now = Date()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                #expect(AO3PacingWaitHub.shared.isWaiting(screen.id))
                #expect(!AO3PacingWaitHub.shared.isWaiting(other.id))
            },
            clock: { now }
        )
        try await screen.scoped {
            try await client.pace()
        }
        #expect(!AO3PacingWaitHub.shared.isWaiting(screen.id))
        screen.refresh()
        other.refresh()
        #expect(!screen.isWaiting)
        #expect(!other.isWaiting)
    }

    @Test func paceWithoutAWaitDoesNotHoldTheToken() async throws {
        let screen = AO3PacingWaitToken()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { _ in
                Issue.record("pace slept when the slot was already free")
            },
            clock: { Date() }
        )
        try await screen.scoped {
            try await client.pace()
        }
        screen.refresh()
        #expect(!screen.isWaiting)
        #expect(!AO3PacingWaitHub.shared.isWaiting(screen.id))
    }

    @Test func joinedFetchLightsTheWaitingLineWhileThatRequestSleeps() async throws {
        let primary = AO3PacingWaitToken()
        let joiner = AO3PacingWaitToken()
        let key = "https://archiveofourown.org/works/123?view_adult=true"
        let otherKey = key + "|other-session"
        let now = Date()
        let lateID = AO3PacingWaitHub.shared.allocate()
        defer { AO3PacingWaitHub.shared.unwatch(key, token: lateID) }
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                #expect(AO3PacingWaitHub.shared.isWaiting(joiner.id))
                #expect(AO3PacingWaitHub.shared.isWaiting(primary.id))
                let stranger = AO3PacingWaitToken()
                AO3PacingWaitHub.shared.watch(otherKey, token: stranger.id)
                #expect(!AO3PacingWaitHub.shared.isWaiting(stranger.id))
                AO3PacingWaitHub.shared.unwatch(otherKey, token: stranger.id)
                // A screen that attaches during the sleep lights, and goes dark
                // again when it leaves, while the sleep itself continues.
                AO3PacingWaitHub.shared.watch(key, token: lateID)
                #expect(AO3PacingWaitHub.shared.isWaiting(lateID))
                AO3PacingWaitHub.shared.unwatch(key, token: lateID)
                #expect(!AO3PacingWaitHub.shared.isWaiting(lateID))
                #expect(AO3PacingWaitHub.shared.isWaiting(primary.id))
            },
            clock: { now }
        )
        // `fetchDataWithURL` registers the screen that starts the fetch as well.
        AO3PacingWaitHub.shared.watch(key, token: primary.id)
        defer { AO3PacingWaitHub.shared.unwatch(key, token: primary.id) }
        AO3PacingWaitHub.shared.watch(key, token: joiner.id)
        defer { AO3PacingWaitHub.shared.unwatch(key, token: joiner.id) }
        try await AO3PacingFetchKey.$current.withValue(key) {
            try await primary.scoped {
                try await client.pace()
            }
        }
        primary.refresh()
        joiner.refresh()
        #expect(!primary.isWaiting)
        #expect(!joiner.isWaiting)
        #expect(!AO3PacingWaitHub.shared.isWaiting(lateID))
    }

    @Test func backgroundPaceDoesNotHoldAnotherScreensToken() async throws {
        let screen = AO3PacingWaitToken()
        let now = Date()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                #expect(!AO3PacingWaitHub.shared.isWaiting(screen.id))
            },
            clock: { now }
        )
        try await client.pace()
        screen.refresh()
        #expect(!screen.isWaiting)
    }

    @Test func cancelledPaceClearsTheHold() async throws {
        let screen = AO3PacingWaitToken()
        let now = Date()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                #expect(AO3PacingWaitHub.shared.isWaiting(screen.id))
                throw CancellationError()
            },
            clock: { now }
        )
        await #expect(throws: CancellationError.self) {
            try await screen.scoped {
                try await client.pace()
            }
        }
        #expect(!AO3PacingWaitHub.shared.isWaiting(screen.id))
        screen.refresh()
        #expect(!screen.isWaiting)
    }

    @Test func skeletonBlocksUseTheThemeFillAndStepForContrast() {
        for theme in ReaderTheme.allCases {
            let resting = SkeletonBlock.fill(theme: theme, increaseContrast: false).hexString
            let stepped = SkeletonBlock.fill(theme: theme, increaseContrast: true).hexString
            #expect(resting == theme.skeletonFillHex(increaseContrast: false))
            #expect(stepped == theme.skeletonFillHex(increaseContrast: true))
            #expect(resting != stepped)
        }
        let sepia = ReaderTheme.sepia.skeletonFillHex(increaseContrast: false)
        #expect(sepia.dropFirst(1).prefix(2) > sepia.suffix(2))
        let oled = SkeletonBlock.fill(theme: .oled, increaseContrast: false)
        let dark = SkeletonBlock.fill(theme: .dark, increaseContrast: false)
        #expect(oled.hexString != "#000000")
        #expect(oled.relativeLuminance > dark.relativeLuminance)
        let paper = SkeletonBlock.fill(theme: .light, increaseContrast: false).relativeLuminance
        let paperStep = SkeletonBlock.fill(theme: .light, increaseContrast: true).relativeLuminance
        #expect(paperStep < paper)
        let night = SkeletonBlock.fill(theme: .dark, increaseContrast: false).relativeLuminance
        let nightStep = SkeletonBlock.fill(theme: .dark, increaseContrast: true).relativeLuminance
        #expect(nightStep > night)
        // Reader skeletons pin the reader's page. A nil pin is the app theme.
        for theme in ReaderTheme.allCases {
            let page = ReaderPageColors.resolve(theme: theme, paperHex: nil)
            let app: ReaderTheme = theme == .light ? .oled : .light
            #expect(SkeletonBlock.fill(page: page, theme: app, increaseContrast: false).hexString
                == theme.skeletonFillHex(increaseContrast: false))
        }
        #expect(SkeletonBlock.fill(page: nil, theme: .sepia, increaseContrast: false).hexString == sepia)
        #expect(SkeletonBlock.fill(page: nil, theme: nil, increaseContrast: false) == Color.primary.opacity(0.12))
    }

    /// Every preset's own fill as the paper, then the ends of the range, both sides of
    /// the light/dark split, and strong colours.
    @Test(arguments: [
        "#E9E9EE", "#D1D1D6", "#E4D0B0", "#CDB892", "#2C2C2E", "#3A3A3C", "#48484A",
        "#FFFFFF", "#000000", "#757575", "#777777", "#BBBBBB", "#BDBDBD", "#0000FF", "#D00000", "#FFFF00"
    ])
    func skeletonBarsStandOffAnyCustomPaper(paper: String) {
        for theme in ReaderTheme.allCases {
            let page = ReaderPageColors.resolve(theme: theme, paperHex: paper)
            let resting = SkeletonBlock.fill(page: page, theme: theme, increaseContrast: false)
            let stepped = SkeletonBlock.fill(page: page, theme: theme, increaseContrast: true)
            #expect(resting.contrastRatio(on: page.background) >= 1.3)
            #expect(stepped.contrastRatio(on: page.background) >= 1.6)
        }
    }

    @Test func refreshCopiesTheHubTheScreenReads() {
        let screen = AO3PacingWaitToken()
        AO3PacingWaitHub.shared.beginHold(screen.id)
        #expect(!screen.isWaiting)
        screen.refresh()
        #expect(screen.isWaiting)
        let other = AO3PacingWaitToken()
        AO3PacingWaitHub.shared.beginHold(other.id)
        AO3PacingWaitHub.shared.endHold(other.id)
        screen.refresh()
        other.refresh()
        #expect(screen.isWaiting)
        #expect(!other.isWaiting)
        AO3PacingWaitHub.shared.endHold(screen.id)
        screen.refresh()
        #expect(!screen.isWaiting)
    }

    private func visual(
        phase: LoadingHandoffPhase,
        resolved: TimeInterval?,
        at seconds: TimeInterval,
        waiting: Bool,
        reduceMotion: Bool = false,
        painted: Bool? = nil
    ) -> LoadingHandoffVisual {
        LoadingHandoffState.visual(LoadingHandoffInputs(
            phase: phase,
            startedAt: start,
            resolvedAt: resolved.map { start.addingTimeInterval($0) },
            waitingOnAO3: waiting,
            reduceMotion: reduceMotion,
            now: start.addingTimeInterval(seconds),
            paintedSkeleton: painted
        ))
    }
}
