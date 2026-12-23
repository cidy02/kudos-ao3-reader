import Foundation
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
        #expect(held.reservesWaitingSlot)
        #expect(held.waitingLineOpacity == 1)

        let local = visual(phase: .loading, resolved: nil, at: 0.200, waiting: false)
        #expect(local.showsSkeleton)
        #expect(local.reservesWaitingSlot)
        #expect(local.waitingLineOpacity == 0)

        let beforeSkeleton = visual(phase: .loading, resolved: nil, at: 0.050, waiting: true)
        #expect(!beforeSkeleton.showsSkeleton)
        #expect(!beforeSkeleton.reservesWaitingSlot)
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
        #expect(!slowDone.reservesWaitingSlot)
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
        let slow = visual(phase: .empty, resolved: 0.400, at: 0.400, waiting: false)
        #expect(slow.showsSkeleton)
        #expect(slow.contentPhase == .empty)
        #expect(!slow.isSettled)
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
        let frozen = SkeletonPulse.opacity(now: half, startedAt: start, frozen: true, reduceMotion: false)
        #expect(frozen == SkeletonHandoffTiming.pulseRestingOpacity)
        let reduced = SkeletonPulse.opacity(now: half, startedAt: start, frozen: false, reduceMotion: true)
        #expect(reduced == SkeletonHandoffTiming.pulseRestingOpacity)
    }

    // MARK: Work Detail wiring the view calls

    @Test func debugDelayHoldsOnlyAPositiveDebugInterval() {
        #expect(WorkDetailDebugDelay.phase(forDelay: 0) == .loaded)
        #expect(WorkDetailDebugDelay.phase(forDelay: -2) == .loaded)
        #expect(WorkDetailDebugDelay.phase(forDelay: 2) == .loading)
    }

    @Test func debugDelayReadsTheLaunchDefault() {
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
        reduceMotion: Bool = false
    ) -> LoadingHandoffVisual {
        LoadingHandoffState.visual(LoadingHandoffInputs(
            phase: phase,
            startedAt: start,
            resolvedAt: resolved.map { start.addingTimeInterval($0) },
            waitingOnAO3: waiting,
            reduceMotion: reduceMotion,
            now: start.addingTimeInterval(seconds)
        ))
    }
}
