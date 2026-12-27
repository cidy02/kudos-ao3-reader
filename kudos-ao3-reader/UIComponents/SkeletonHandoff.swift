import SwiftUI

// One place for the skeleton handoff timings (owner, Dec 22: Duet's 180 ms fade,
// no row step, no minimum hold, 150 ms show delay). Screens read these; they
// do not spell the numbers again.

enum SkeletonHandoffTiming {
    static let showDelay: TimeInterval = 0.150
    static let crossFade: TimeInterval = 0.180
    static let reduceMotionCrossFade: TimeInterval = 0.150
    /// 100% to 55% and back, ease-in-out. One shared clock, so every block on
    /// a screen is at the same point in this period.
    static let pulsePeriod: TimeInterval = 1.1
    static let pulseMinimumOpacity: Double = 0.55
    static let pulseRestingOpacity: Double = 1

    static func fadeDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reduceMotionCrossFade : crossFade
    }

    /// Ease-out. Skeleton and content are complements, so they cross on the same frame.
    static func crossFadeOpacities(progress: Double) -> (skeleton: Double, content: Double) {
        let t = min(1, max(0, progress))
        let eased = 1 - (1 - t) * (1 - t)
        return (1 - eased, eased)
    }
}

/// What a screen is waiting on. `loading` is the only phase that can show a skeleton.
enum LoadingHandoffPhase: Equatable {
    case loading
    case loaded
    case empty
    case failed
}

/// Which builder a phase draws. Pass-through and the fade both ask this, so a
/// fast `.empty` does not draw the populated page.
enum LoadingHandoffPage: Equatable {
    case content
    case empty
    case failure

    static func choice(for phase: LoadingHandoffPhase) -> LoadingHandoffPage {
        switch phase {
        case .failed: .failure
        case .empty: .empty
        case .loaded, .loading: .content
        }
    }
}

/// VoiceOver focus has to be read on the resolving edge, before `resolvedAt` is stored.
/// The clock task and `onChange` can run in either order.
enum LoadingHandoffFocus {
    static func wasOnLoading(
        phase: LoadingHandoffPhase,
        resolvedAt: Date?,
        loadingFocused: Bool
    ) -> Bool? {
        guard phase != .loading, resolvedAt == nil else { return nil }
        return loadingFocused
    }

    /// Hiding the loading element clears `loadingFocused` before this edge can
    /// read it. Focus tracked while that element was up wins over the false
    /// snapshot. `nil` means the edge was already stored, so the tracked flag stays.
    static func retained(trackedWhileLoading: Bool, snapshot: Bool?) -> Bool {
        trackedWhileLoading || snapshot == true
    }

    /// Focus and the announcement wait until the page can take VoiceOver.
    /// Opacity 0 is the first fade frame: a focus request aimed at it is dropped,
    /// and hiding the loading element on that frame races the snapshot above.
    /// `resolvedAtStored` is the date the view stored, not the clock's stand-in.
    /// A failure counts too: it also removes the loading element. Whether anything
    /// moves is `voiceOverArrival`'s answer.
    static func movesVoiceOver(visual: LoadingHandoffVisual, resolvedAtStored: Bool) -> Bool {
        guard resolvedAtStored else { return false }
        guard visual.skeletonWasShown, !visual.passesThrough else { return false }
        guard visual.contentPhase != .loading else { return false }
        return visual.contentOpacity > 0
    }

    /// A new load drops the previous content-focus edge. Leaving it `true`
    /// means the next arrival's `true` is not a change, so focus never moves.
    static func clearsContentFocus(onEntering phase: LoadingHandoffPhase) -> Bool {
        phase == .loading
    }
}

struct LoadingHandoffInputs: Equatable {
    var phase: LoadingHandoffPhase
    var startedAt: Date
    var resolvedAt: Date?
    var waitingOnAO3: Bool
    var reduceMotion: Bool
    var now: Date
    /// `nil` infers the skeleton from the resolve time. The view passes whether
    /// it actually painted one, so a timer that wakes after the data cannot fade
    /// in a skeleton that was never on screen.
    var paintedSkeleton: Bool?
}

struct LoadingHandoffVisual: Equatable {
    var showsSkeleton: Bool
    var skeletonOpacity: Double
    var showsContent: Bool
    var contentOpacity: Double
    var contentPhase: LoadingHandoffPhase
    var waitingLineOpacity: Double
    var contentAccessible: Bool
    var pulseFrozen: Bool
    var skeletonWasShown: Bool
    var isSettled: Bool
    /// Content was ready before the show delay. Draw it with no wrapper and no fade.
    var passesThrough: Bool
}

enum LoadingHandoffArrival: Equatable {
    case silent
    case announce(String)
    case moveFocus
}

/// The shared pulse. `skeletonShimmer()` calls `opacity` when a handoff has
/// published a clock; every block on that screen passes the same dates.
enum SkeletonPulse {
    /// Freeze holds the wave at the handoff instant. Reduce Motion is the resting
    /// tone. Snapping a freeze back to rest flashes the blocks brighter on the
    /// frame they start fading out.
    static func sampledNow(now: Date, resolvedAt: Date?, frozen: Bool, reduceMotion: Bool) -> Date {
        if frozen, !reduceMotion, let resolvedAt { return resolvedAt }
        return now
    }

    static func opacity(now: Date, startedAt: Date, frozen _: Bool, reduceMotion: Bool) -> Double {
        if reduceMotion { return SkeletonHandoffTiming.pulseRestingOpacity }
        // Freeze is `sampledNow` holding `now` on the handoff instant. The wave
        // below is that instant; Reduce Motion is the only path that rests.
        let period = SkeletonHandoffTiming.pulsePeriod
        guard period > 0 else { return SkeletonHandoffTiming.pulseRestingOpacity }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed > 0 else { return SkeletonHandoffTiming.pulseRestingOpacity }
        let phase = elapsed.truncatingRemainder(dividingBy: period) / period
        let wave = (1 + cos(phase * 2 * .pi)) / 2
        let floor = SkeletonHandoffTiming.pulseMinimumOpacity
        let rest = SkeletonHandoffTiming.pulseRestingOpacity
        return floor + (rest - floor) * wave
    }
}

struct SkeletonPulseClock: Equatable, Sendable {
    var startedAt: Date
    var now: Date
    var frozen: Bool
    var reduceMotion: Bool
}

private struct SkeletonPulseClockKey: EnvironmentKey {
    static let defaultValue: SkeletonPulseClock? = nil
}

extension EnvironmentValues {
    var skeletonPulseClock: SkeletonPulseClock? {
        get { self[SkeletonPulseClockKey.self] }
        set { self[SkeletonPulseClockKey.self] = newValue }
    }
}

/// The "Waiting on AO3…" line, as `LoadingHandoff` publishes it to its skeleton.
struct SkeletonWaitingLineState: Equatable, Sendable {
    var opacity: Double
    /// `nil` while the skeleton is leaving: the layer's opacity is the only curve
    /// then, so the two do not multiply.
    var fadeDuration: TimeInterval?
}

private struct SkeletonWaitingLineKey: EnvironmentKey {
    static let defaultValue: SkeletonWaitingLineState? = nil
}

extension EnvironmentValues {
    var skeletonWaitingLine: SkeletonWaitingLineState? {
        get { self[SkeletonWaitingLineKey.self] }
        set { self[SkeletonWaitingLineKey.self] = newValue }
    }
}

/// The line's reserved place: the skeleton's first placeholder. The placeholder
/// gives way while the line shows. The line is an overlay, so it never takes
/// part in layout and no row moves at any text size. A row of its own above the
/// blocks pushed them below the page they hand off to. A skeleton without this
/// slot draws no line; VoiceOver still hears it from the loading label.
struct SkeletonWaitingSlot<Placeholder: View>: View {
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.skeletonWaitingLine) private var line

    var body: some View {
        let opacity = line?.opacity ?? 0
        let fade = line?.fadeDuration.map { Animation.easeOut(duration: $0) }
        placeholder()
            .skeletonShimmer()
            .animation(fade) { $0.opacity(1 - opacity) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                // Outside the shimmer: words do not pulse. One line, so it
                // stays inside the slot; a narrow screen at AX5 shrinks it.
                Text("Waiting on AO3…")
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(fade) { $0.opacity(opacity) }
                    .accessibilityHidden(true)
            }
    }
}

/// `AO3WorkRowSkeleton`'s two title bars. They do not grow with the text, so at the
/// accessibility sizes the line takes the place of both: it would run into the second.
struct SkeletonWorkRowTitle: View {
    let hasWaitingSlot: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let first = SkeletonTextLine(height: 17, width: 200)
        let second = SkeletonTextLine(height: 17, width: 140)
        VStack(alignment: .leading, spacing: 6) {
            if !hasWaitingSlot {
                first
                second
            } else if dynamicTypeSize.isAccessibilitySize {
                SkeletonWaitingSlot {
                    VStack(alignment: .leading, spacing: 6) {
                        first
                        second
                    }
                }
            } else {
                SkeletonWaitingSlot { first }
                second.skeletonShimmer()
            }
        }
    }
}

/// Pure handoff. `LoadingHandoff` calls these with the dates it stored; tests call
/// the same functions with a clock they choose.
enum LoadingHandoffState {
    /// `Date.addingTimeInterval(0.150).timeIntervalSince` lands a few hundred
    /// picoseconds under 0.150, so a closed boundary written as `>=` never fires
    /// for the show delay or the Reduce Motion fade. One microsecond covers that
    /// rounding and stays inside the 1 ms gap around those marks.
    private static let boundarySlack: TimeInterval = 0.000_001

    static func reached(_ elapsed: TimeInterval, _ mark: TimeInterval) -> Bool {
        elapsed + boundarySlack >= mark
    }

    /// A screen that opens already resolved records that instant. Leaving
    /// `resolvedAt` nil makes a late clock tick treat "opened loaded" as a slow
    /// load and flash the skeleton.
    static func initialResolvedAt(phase: LoadingHandoffPhase, now: Date) -> Date? {
        phase == .loading ? nil : now
    }

    static func visual(_ input: LoadingHandoffInputs) -> LoadingHandoffVisual {
        if input.phase == .loading {
            return loadingVisual(input)
        }
        let resolvedAt = input.resolvedAt ?? input.now
        let inferred = reached(
            resolvedAt.timeIntervalSince(input.startedAt), SkeletonHandoffTiming.showDelay
        )
        let showedSkeleton = input.paintedSkeleton ?? inferred
        if input.phase != .failed && !showedSkeleton {
            return passThrough(input.phase)
        }
        let fade = SkeletonHandoffTiming.fadeDuration(reduceMotion: input.reduceMotion)
        let elapsed = input.now.timeIntervalSince(resolvedAt)
        if !reached(elapsed, fade) {
            let progress = fade > 0 ? max(0, elapsed / fade) : 1
            return fadeVisual(input, showedSkeleton: showedSkeleton, progress: progress)
        }
        return settled(input.phase, skeletonWasShown: showedSkeleton)
    }

    /// The fade draws the waiting line as it was on the last loading frame.
    /// The live flag can clear on the same turn the load resolves. Reading it
    /// then puts the placeholder back on the first fade frame, and that frame
    /// has no line animation, so the swap is instant.
    static func waitingForVisual(phase: LoadingHandoffPhase, live: Bool, frozen: Bool?) -> Bool {
        if phase == .loading { return live }
        return frozen ?? live
    }

    static func loadingLabel(sectionName: String, waiting: Bool) -> String {
        let base = "Loading \(sectionName)"
        return waiting ? base + ". Waiting on AO3." : base
    }

    static func loadedAnnouncement(sectionName: String, resultCount: Int?) -> String {
        if let resultCount {
            let noun = resultCount == 1 ? "result" : "results"
            return "\(resultCount.formatted()) \(noun)"
        }
        return "\(sectionName) loaded"
    }

    /// Nothing is said when the skeleton never appeared. Focus on the loading
    /// element moves into the content instead of a second announcement.
    /// A failure moves focus the same way, or VoiceOver is left on an element that
    /// is gone. Focus anywhere else stays put, and nothing is announced: the
    /// error view has its own text.
    static func voiceOverArrival(
        skeletonWasShown: Bool,
        focusIsOnLoading: Bool,
        sectionName: String,
        resultCount: Int?,
        phase: LoadingHandoffPhase
    ) -> LoadingHandoffArrival {
        guard skeletonWasShown, phase != .loading else { return .silent }
        if focusIsOnLoading { return .moveFocus }
        if phase == .failed { return .silent }
        return .announce(loadedAnnouncement(sectionName: sectionName, resultCount: resultCount))
    }

    /// How long the view clock sleeps. Pending loads sleep until the show delay;
    /// a visible skeleton or a fade sleeps one frame. Reduce Motion's static
    /// skeleton only polls the waiting line.
    static func tick(_ input: LoadingHandoffInputs) -> TimeInterval {
        let shown = visual(input)
        if shown.passesThrough || shown.isSettled { return 0 }
        if input.reduceMotion, input.phase == .loading, shown.showsSkeleton {
            return 0.1
        }
        if !shown.showsSkeleton && !shown.showsContent {
            let due = input.startedAt.addingTimeInterval(SkeletonHandoffTiming.showDelay)
            return max(1.0 / 60.0, due.timeIntervalSince(input.now))
        }
        return 1.0 / 60.0
    }

    /// The body runs before `onChange` resets the clock. A reload that is already
    /// `.loading` while the previous resolve is still stored would otherwise treat
    /// that old elapsed time as this load and flash a skeleton.
    static func suppressesStaleLoadingClock(phase: LoadingHandoffPhase, resolvedAt: Date?) -> Bool {
        phase == .loading && resolvedAt != nil
    }

    /// The frame clock moves the fade and the show delay. A Reduce Motion skeleton
    /// that is already up does not change between frames, so the view leaves `now` put.
    static func advancesClock(_ input: LoadingHandoffInputs) -> Bool {
        if input.reduceMotion, input.phase == .loading, visual(input).showsSkeleton {
            return false
        }
        return true
    }

    private static func loadingVisual(_ input: LoadingHandoffInputs) -> LoadingHandoffVisual {
        let show = reached(input.now.timeIntervalSince(input.startedAt), SkeletonHandoffTiming.showDelay)
        let waiting = show && input.waitingOnAO3
        return LoadingHandoffVisual(
            showsSkeleton: show,
            skeletonOpacity: show ? 1 : 0,
            showsContent: false,
            contentOpacity: 0,
            contentPhase: .loading,
            waitingLineOpacity: waiting ? 1 : 0,
            contentAccessible: false,
            pulseFrozen: false,
            skeletonWasShown: show,
            isSettled: false,
            passesThrough: false
        )
    }

    private static func fadeVisual(
        _ input: LoadingHandoffInputs, showedSkeleton: Bool, progress: Double
    ) -> LoadingHandoffVisual {
        let curve = SkeletonHandoffTiming.crossFadeOpacities(progress: progress)
        let waiting = showedSkeleton && input.waitingOnAO3
        return LoadingHandoffVisual(
            showsSkeleton: showedSkeleton,
            skeletonOpacity: showedSkeleton ? curve.skeleton : 0,
            showsContent: true,
            contentOpacity: curve.content,
            contentPhase: input.phase,
            // The layer opacity is the fade. The line stays fully on so the two
            // opacities do not multiply and drop the line early. `waiting` is
            // the last loading frame, so a flag that drops on this turn cannot
            // put the placeholder back with no animation.
            waitingLineOpacity: waiting ? 1 : 0,
            // Opacity 0 is not a VoiceOver target. Rows stay out until the fade
            // has drawn the page; the loading element stays up until this is true.
            contentAccessible: curve.content > 0,
            pulseFrozen: true,
            skeletonWasShown: showedSkeleton,
            isSettled: false,
            passesThrough: false
        )
    }

    private static func settled(
        _ phase: LoadingHandoffPhase, skeletonWasShown: Bool
    ) -> LoadingHandoffVisual {
        LoadingHandoffVisual(
            showsSkeleton: false,
            skeletonOpacity: 0,
            showsContent: true,
            contentOpacity: 1,
            contentPhase: phase,
            waitingLineOpacity: 0,
            contentAccessible: true,
            pulseFrozen: true,
            skeletonWasShown: skeletonWasShown,
            isSettled: true,
            passesThrough: false
        )
    }

    private static func passThrough(_ phase: LoadingHandoffPhase) -> LoadingHandoffVisual {
        var visual = settled(phase, skeletonWasShown: false)
        visual.passesThrough = true
        return visual
    }
}

// The view that runs this state is `LoadingHandoff`, in LoadingHandoff.swift.
