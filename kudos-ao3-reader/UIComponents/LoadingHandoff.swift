import SwiftUI

// The views that run `LoadingHandoffState` (SkeletonHandoff.swift). Rows inside a
// `List` are in SkeletonHandoffRows.swift.

/// How a `LoadingHandoff` lays its skeleton out.
nonisolated enum LoadingHandoffLayout {
    /// Loose blocks that fill the screen. The handoff brings the scroll view, the
    /// page gutter and the content background.
    case page
    /// The skeleton is laid out like the page itself: a `List`, or panes. The
    /// handoff adds no scroll view, no gutter and no background, so a wash or a
    /// screen background behind it keeps showing.
    case list
}

/// What a row draws. It only changes at the four edges, so a row that reads it is
/// not rebuilt on every frame of the pulse.
enum LoadingHandoffStage: Equatable {
    /// Loading, inside the show delay.
    case waiting
    case skeleton
    case fading
    case settled
}

/// The instant every skeleton on screen pulses from. The first load to start sets
/// it and the ones that start while it runs join it, so two sections that began a
/// moment apart are still in step. One load alone pulses from its own start.
@MainActor
final class SkeletonPulseAnchor {
    static let shared = SkeletonPulseAnchor()

    private var anchor: Date?
    private var running = 0

    func join(startedAt: Date) -> Date {
        running += 1
        let instant = anchor ?? startedAt
        anchor = instant
        return instant
    }

    func leave() {
        running = max(0, running - 1)
        if running == 0 { anchor = nil }
    }
}

/// What one handoff remembers between frames. `LoadingHandoff` owns its own. A
/// section inside a `List` has no view of its own to keep it, so its screen does.
@MainActor
@Observable
final class LoadingHandoffModel {
    private(set) var startedAt: Date
    private(set) var now: Date
    private(set) var resolvedAt: Date?
    private(set) var pulseStartedAt: Date
    private(set) var skeletonDidShow = false
    /// The fade has run, or there was none. Leftover skeleton rows close on it.
    private(set) var fadeFinished = false
    /// Set once the arriving page should take VoiceOver from the loading element.
    private(set) var contentFocused = false
    /// The height rows are laid out in, for "fill the visible height".
    private(set) var viewportHeight: CGFloat?
    /// Waiting flag from the last loading frame. The resolving turn can clear
    /// the live flag before the body runs; the fade keeps this snapshot.
    private(set) var waitingAtResolution: Bool?

    @ObservationIgnored private var knownPhase: LoadingHandoffPhase?
    @ObservationIgnored private var loadingFocused = false
    @ObservationIgnored private var focusWasOnLoading = false
    @ObservationIgnored private var didArrive = false

    /// A section's model is made before its phase is known; the driver tells it.
    init(phase: LoadingHandoffPhase? = nil) {
        let opened = Date()
        startedAt = opened
        now = opened
        pulseStartedAt = opened
        knownPhase = phase
        resolvedAt = phase.flatMap { LoadingHandoffState.initialResolvedAt(phase: $0, now: opened) }
    }

    /// A model that remembers nothing of the load, for a screen that starts another
    /// one. The viewport is still the same, and nothing would report it again.
    func fresh() -> LoadingHandoffModel {
        let model = LoadingHandoffModel()
        model.viewportHeight = viewportHeight
        return model
    }

    // MARK: What to draw

    func stage(for phase: LoadingHandoffPhase) -> LoadingHandoffStage {
        if phase == .loading {
            // The body runs before the driver has reset the last load.
            return resolvedAt == nil && skeletonDidShow ? .skeleton : .waiting
        }
        // A failure fades in even when no skeleton was up, as a page's does.
        return (skeletonDidShow || phase == .failed) && !fadeFinished ? .fading : .settled
    }

    func visual(
        phase: LoadingHandoffPhase, waitingOnAO3: Bool? = nil, reduceMotion: Bool
    ) -> LoadingHandoffVisual {
        LoadingHandoffState.visual(inputs(
            phase: phase, waitingOnAO3: waitingOnAO3 ?? waitingAtResolution ?? false,
            reduceMotion: reduceMotion, at: now
        ))
    }

    func inputs(
        phase: LoadingHandoffPhase, waitingOnAO3: Bool, reduceMotion: Bool, at instant: Date
    ) -> LoadingHandoffInputs {
        let waiting = LoadingHandoffState.waitingForVisual(
            phase: phase, live: waitingOnAO3, frozen: waitingAtResolution
        )
        if LoadingHandoffState.suppressesStaleLoadingClock(phase: phase, resolvedAt: resolvedAt) {
            return LoadingHandoffInputs(
                phase: phase,
                startedAt: instant,
                resolvedAt: nil,
                waitingOnAO3: waiting,
                reduceMotion: reduceMotion,
                now: instant,
                paintedSkeleton: false
            )
        }
        return LoadingHandoffInputs(
            phase: phase,
            startedAt: startedAt,
            resolvedAt: phase == .loading ? nil : resolvedAt ?? instant,
            waitingOnAO3: waiting,
            reduceMotion: reduceMotion,
            now: instant,
            paintedSkeleton: phase == .loading ? nil : skeletonDidShow
        )
    }

    func pulseClock(frozen: Bool, reduceMotion: Bool) -> SkeletonPulseClock {
        SkeletonPulseClock(
            startedAt: pulseStartedAt,
            now: SkeletonPulse.sampledNow(
                now: now, resolvedAt: resolvedAt, frozen: frozen, reduceMotion: reduceMotion
            ),
            frozen: frozen || reduceMotion,
            reduceMotion: reduceMotion
        )
    }

    /// During the load, a pacing hold fades the line in and out on the shared duration.
    static func waitingLine(opacity: Double, isLeaving: Bool, reduceMotion: Bool) -> SkeletonWaitingLineState {
        SkeletonWaitingLineState(
            opacity: opacity,
            fadeDuration: isLeaving ? nil : SkeletonHandoffTiming.fadeDuration(reduceMotion: reduceMotion)
        )
    }

    // MARK: What the driver reports

    /// Also called when the driver appears. An opening phase it already knows is
    /// not a change. True when results replaced the empty or failed page directly.
    @discardableResult
    func phaseBecame(_ phase: LoadingHandoffPhase, waitingOnAO3: Bool) -> Bool {
        let old = knownPhase
        guard phase != old else { return false }
        knownPhase = phase
        let instant = Date()
        if phase == .loading {
            startedAt = instant
            now = instant
            pulseStartedAt = instant
            resolvedAt = nil
            focusWasOnLoading = false
            skeletonDidShow = false
            fadeFinished = false
            didArrive = false
            waitingAtResolution = waitingOnAO3
            if LoadingHandoffFocus.clearsContentFocus(onEntering: phase) {
                contentFocused = false
            }
            return false
        }
        // Straight from the empty or failed page to results, as a pull to refresh
        // that kept that page does: that is an arrival too, skeleton or not.
        let fromPage = phase == .loaded && (old == .empty || old == .failed)
        if fromPage { didArrive = false }
        guard old == .loading || old == nil else { return fromPage }
        noteResolution(phase: phase, at: instant)
        now = instant
        return fromPage
    }

    func noteWaiting(_ waiting: Bool) {
        if waitingAtResolution != waiting { waitingAtResolution = waiting }
    }

    func noteSkeletonPainted() {
        if !skeletonDidShow { skeletonDidShow = true }
    }

    func noteViewport(height: CGFloat) {
        if viewportHeight != height { viewportHeight = height }
    }

    /// Read while the loading element is still the focus target. The resolving
    /// edge can run after a hide has already cleared it.
    func noteLoadingFocus(_ focused: Bool, phase: LoadingHandoffPhase) {
        loadingFocused = focused
        guard phase == .loading else { return }
        focusWasOnLoading = focused
    }

    /// Stores the resolving instant and whether VoiceOver was on the skeleton.
    /// Both the phase change and the clock call this; the first one wins.
    private func noteResolution(phase: LoadingHandoffPhase, at instant: Date) {
        guard let snapshot = LoadingHandoffFocus.wasOnLoading(
            phase: phase, resolvedAt: resolvedAt, loadingFocused: loadingFocused
        ) else { return }
        focusWasOnLoading = LoadingHandoffFocus.retained(
            trackedWhileLoading: focusWasOnLoading, snapshot: snapshot
        )
        resolvedAt = instant
    }

    /// The page can take VoiceOver now. Moves focus here, and returns what is left
    /// for the caller to say.
    func arrive(phase: LoadingHandoffPhase, sectionName: String, resultCount: Int?) -> String? {
        guard !didArrive else { return nil }
        // A failure is not the arrival. A retry can go straight from the error to
        // the page without a loading frame, and that page still has to be heard.
        didArrive = phase != .failed
        let arrival = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown: true,
            focusIsOnLoading: focusWasOnLoading,
            sectionName: sectionName,
            resultCount: resultCount,
            phase: phase
        )
        switch arrival {
        case .silent:
            return nil
        case .moveFocus:
            contentFocused = true
            // Spent. If this was the failure, a page that follows it directly is
            // announced: setting an already true focus flag would move nothing.
            focusWasOnLoading = false
            return nil
        case .announce(let text):
            return text
        }
    }

    /// `closesRows` animates the space leftover skeleton rows give back.
    func followClock(
        phase: LoadingHandoffPhase, waitingOnAO3: Bool, reduceMotion: Bool, closesRows: Bool,
        refreshWaiting: () -> Void
    ) async {
        func snapshot(at instant: Date) -> LoadingHandoffInputs {
            inputs(phase: phase, waitingOnAO3: waitingOnAO3, reduceMotion: reduceMotion, at: instant)
        }
        guard !LoadingHandoffState.visual(snapshot(at: Date())).passesThrough else {
            fadeFinished = true
            return
        }
        if phase == .loading {
            let anchor = SkeletonPulseAnchor.shared.join(startedAt: startedAt)
            if anchor != pulseStartedAt { pulseStartedAt = anchor }
        }
        defer { if phase == .loading { SkeletonPulseAnchor.shared.leave() } }
        while !Task.isCancelled {
            refreshWaiting()
            let instant = Date()
            noteResolution(phase: phase, at: instant)
            // Ask with the stored `now`. A fresh instant already past the show
            // delay would look like a static skeleton and the delay would never land.
            if LoadingHandoffState.advancesClock(snapshot(at: now)) {
                now = instant
            }
            let current = snapshot(at: now)
            let shown = LoadingHandoffState.visual(current)
            if shown.passesThrough || shown.isSettled {
                if closesRows {
                    withAnimationUnlessReduced(reduceMotion: reduceMotion) { fadeFinished = true }
                } else {
                    fadeFinished = true
                }
                return
            }
            let pause = LoadingHandoffState.tick(current)
            try? await Task.sleep(for: .seconds(pause))
        }
    }
}

/// Runs a model's clock and its VoiceOver arrival. The only view that has to be
/// evaluated on every frame when the rows are inside a `List`.
struct LoadingHandoffDriver: ViewModifier {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let sectionName: String
    var waitingOnAO3 = false
    var resultCount: Int?
    /// False on a section that is not the screen's primary content: one
    /// announcement per screen. Focus still moves off its loading element.
    var announces = true
    var closesRows = false
    /// Where the row count is remembered, and the count to remember.
    var countKey: String?
    var rowCount: Int?
    let refreshWaiting: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.loadingHandoffAnnounce) private var announce

    func body(content: Content) -> some View {
        content
            // Keyed on the model too: a screen can hand over a fresh one mid-load.
            .onChange(of: clockID, initial: true) { _, _ in
                // No skeleton settles into results that replace the empty or failed
                // page, so they arrive here. Only a count of results is said: the
                // next page's failed footer going away is no arrival.
                if handoff.phaseBecame(phase, waitingOnAO3: waitingOnAO3), resultCount != nil { arrive() }
            }
            .onChange(of: loadingWaitingMemory, initial: true) { _, waiting in
                if let waiting { handoff.noteWaiting(waiting) }
            }
            .onChange(of: paintedToken) { _, painted in
                if painted { handoff.noteSkeletonPainted() }
            }
            .onChange(of: settleToken) { _, token in
                guard token != nil else { return }
                // The phase change first, whichever handler runs first: it lets results
                // after a failure arrive, and once applied the clock's handler skips it.
                handoff.phaseBecame(phase, waitingOnAO3: waitingOnAO3)
                arrive()
            }
            .onChange(of: countToRemember, initial: true) { _, count in
                if let count, let countKey { SkeletonRowCount.remember(count, key: countKey) }
            }
            .task(id: clockID) {
                await handoff.followClock(
                    phase: phase, waitingOnAO3: waitingOnAO3, reduceMotion: reduceMotion,
                    closesRows: closesRows, refreshWaiting: refreshWaiting
                )
            }
    }

    private func arrive() {
        let text = handoff.arrive(phase: phase, sectionName: sectionName, resultCount: resultCount)
        guard let text, announces else { return }
        if let announce {
            announce(text)
        } else if voiceOver {
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private var clockID: String {
        "\(phase)-\(reduceMotion)-\(ObjectIdentifier(handoff).hashValue)"
    }

    private var visual: LoadingHandoffVisual {
        handoff.visual(phase: phase, waitingOnAO3: waitingOnAO3, reduceMotion: reduceMotion)
    }

    private var settleToken: String? {
        let visual = visual
        guard LoadingHandoffFocus.movesVoiceOver(
            visual: visual, resolvedAtStored: handoff.resolvedAt != nil
        ) else { return nil }
        return "\(visual.contentPhase)"
    }

    /// True only on a loading frame that has painted the skeleton. A resolve
    /// that never passed through that frame must not invent one.
    private var paintedToken: Bool {
        guard phase == .loading else { return handoff.skeletonDidShow }
        return visual.showsSkeleton
    }

    /// The live flag while the skeleton can still change. `nil` once the load
    /// has resolved, so the stored snapshot is what the fade draws.
    private var loadingWaitingMemory: Bool? {
        phase == .loading ? waitingOnAO3 : nil
    }

    /// Stored after the fade, not at the landing: the rows that are fading out
    /// are still counted from the last value.
    private var countToRemember: Int? {
        guard phase == .loaded || phase == .empty, handoff.stage(for: phase) == .settled else { return nil }
        return rowCount
    }
}

/// Cross-fades a skeleton into content, empty, or the error. The show delay,
/// the fade, and the waiting line all come from `LoadingHandoffState`.
///
/// **A whole list screen.** Skeleton and content are each their own `List`:
///
///     LoadingHandoff(phase: phase, sectionName: "Bookmarks", layout: .list,
///                    countKey: "account.bookmarks", rowCount: works.count, …) {
///         List { SkeletonRows(rowHeight: 220) { _ in AO3WorkRowSkeleton() }.skeletonListRows() }.cardList()
///     } content: { BookmarksList(…) } failure: { … } empty: { … }
///
/// **One section, or a few rows, inside a `List`.** The screen keeps
/// `@State private var handoff = LoadingHandoffModel()`, one per section:
///
///     let count = handoff.skeletonCount(key: key, rowHeight: 80)
///     List {
///         ForEach(Array(works.enumerated()), id: \.element.id) { index, work in
///             Row(work).handoffRow(handoff, phase: phase, index: index, count: count) { RowSkeleton() }
///         }
///         LoadingHandoffSkeletonRows(handoff, phase: phase, sectionName: "Inbox",
///                                    count: count, landed: works.count) { _ in RowSkeleton() }
///     }
///     .loadingHandoff(handoff, phase: phase, sectionName: "Inbox", countKey: key, rowCount: works.count)
///
/// An empty or failed state is one row: give it `.handoffRow(index: 0)` and pass
/// `landed: 1`. Put `.cardRow()` and other list-row modifiers outside `.handoffRow`.
///
/// Either way: if saved content is on screen, pass `.loaded`, not `.loading`, and
/// show `RefreshFailedNotice` near the top when its refresh fails. Wrap the AO3
/// call in `AO3PacingWaitToken.scoped` and pass that token for the waiting line,
/// which shows in the first `SkeletonWaitingSlot` of the skeleton.
struct LoadingHandoff<Skeleton: View, Content: View, Failure: View, Empty: View>: View {
    var phase: LoadingHandoffPhase
    var sectionName: String
    var layout: LoadingHandoffLayout
    var waitingOnAO3: Bool
    var resultCount: Int?
    var announces: Bool
    var countKey: String?
    var rowCount: Int?
    var refreshWaiting: () -> Void
    private let skeleton: () -> Skeleton
    private let content: () -> Content
    private let failure: () -> Failure
    private let empty: () -> Empty

    init(
        phase: LoadingHandoffPhase,
        sectionName: String,
        layout: LoadingHandoffLayout = .page,
        waitingOnAO3: Bool = false,
        resultCount: Int? = nil,
        announces: Bool = true,
        countKey: String? = nil,
        rowCount: Int? = nil,
        refreshWaiting: @escaping () -> Void = {},
        @ViewBuilder skeleton: @escaping () -> Skeleton,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder failure: @escaping () -> Failure,
        @ViewBuilder empty: @escaping () -> Empty
    ) {
        self.phase = phase
        self.sectionName = sectionName
        self.layout = layout
        self.waitingOnAO3 = waitingOnAO3
        self.resultCount = resultCount
        self.announces = announces
        self.countKey = countKey
        self.rowCount = rowCount
        self.refreshWaiting = refreshWaiting
        self.skeleton = skeleton
        self.content = content
        self.failure = failure
        self.empty = empty
    }

    // The page is built here, outside the surface that follows the clock: once
    // when it lands, not again on every frame of the fade.
    var body: some View {
        LoadingHandoffSurface(
            phase: phase,
            sectionName: sectionName,
            layout: layout,
            waitingOnAO3: waitingOnAO3,
            resultCount: resultCount,
            announces: announces,
            countKey: countKey,
            rowCount: rowCount,
            refreshWaiting: refreshWaiting,
            skeleton: skeleton(),
            page: page
        )
    }

    /// Nothing is built while loading: `content` may have nothing to show yet.
    @ViewBuilder
    private var page: some View {
        if phase != .loading {
            switch LoadingHandoffPage.choice(for: phase) {
            case .failure:
                failure()
            case .empty:
                empty()
            case .content:
                content()
            }
        }
    }
}

private struct LoadingHandoffSurface<Skeleton: View, Page: View>: View {
    let phase: LoadingHandoffPhase
    let sectionName: String
    let layout: LoadingHandoffLayout
    let waitingOnAO3: Bool
    let resultCount: Int?
    let announces: Bool
    let countKey: String?
    let rowCount: Int?
    let refreshWaiting: () -> Void
    let skeleton: Skeleton
    let page: Page

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var handoff: LoadingHandoffModel
    @AccessibilityFocusState private var loadingFocused: Bool
    @AccessibilityFocusState private var contentFocused: Bool

    init(
        phase: LoadingHandoffPhase, sectionName: String, layout: LoadingHandoffLayout,
        waitingOnAO3: Bool, resultCount: Int?, announces: Bool, countKey: String?, rowCount: Int?,
        refreshWaiting: @escaping () -> Void, skeleton: Skeleton, page: Page
    ) {
        self.phase = phase
        self.sectionName = sectionName
        self.layout = layout
        self.waitingOnAO3 = waitingOnAO3
        self.resultCount = resultCount
        self.announces = announces
        self.countKey = countKey
        self.rowCount = rowCount
        self.refreshWaiting = refreshWaiting
        self.skeleton = skeleton
        self.page = page
        _handoff = State(initialValue: LoadingHandoffModel(phase: phase))
    }

    var body: some View {
        let visual = handoff.visual(phase: phase, waitingOnAO3: waitingOnAO3, reduceMotion: reduceMotion)
        // Pass-through is the only branch that skips the stack. Once a skeleton
        // or a fade has started, the page stays in `handoffStack` through settle
        // so SwiftUI does not destroy it and build a second copy.
        Group {
            if visual.passesThrough {
                page
            } else {
                handoffStack(visual)
            }
        }
        .modifier(LoadingHandoffDriver(
            handoff: handoff,
            phase: phase,
            sectionName: sectionName,
            waitingOnAO3: waitingOnAO3,
            resultCount: resultCount,
            announces: announces,
            countKey: countKey,
            rowCount: rowCount,
            refreshWaiting: refreshWaiting
        ))
        .onChange(of: loadingFocused) { _, focused in
            handoff.noteLoadingFocus(focused, phase: phase)
        }
        .onChange(of: handoff.contentFocused) { _, wantsFocus in
            contentFocused = wantsFocus
        }
    }

    @ViewBuilder
    private func handoffStack(_ visual: LoadingHandoffVisual) -> some View {
        let stack = ZStack(alignment: .top) {
            if visual.showsContent {
                page
                    .opacity(visual.contentOpacity)
                    .accessibilityHidden(!visual.contentAccessible)
                    .accessibilityFocused($contentFocused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if visual.showsSkeleton {
                skeletonLayer(visual)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        switch layout {
        case .page:
            stack.appScreenSurface(.content)
        case .list:
            // Measured before the skeleton shows, so its row count is right from
            // the first frame.
            stack.onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                handoff.noteViewport(height: $0)
            }
        }
    }

    private func skeletonLayer(_ visual: LoadingHandoffVisual) -> some View {
        skeletonBlocks(visual)
            // Decorative. Its offset is not the page's, so a drag would be thrown
            // away when the page's own list arrives and the reader would be back
            // at the top. A tall accessibility size is clipped until then.
            .scrollDisabled(true)
            .opacity(visual.skeletonOpacity)
            .environment(\.skeletonWaitingLine, LoadingHandoffModel.waitingLine(
                opacity: visual.waitingLineOpacity, isLeaving: visual.showsContent, reduceMotion: reduceMotion
            ))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                LoadingHandoffState.loadingLabel(
                    sectionName: sectionName,
                    waiting: visual.waitingLineOpacity > 0
                )
            )
            .accessibilityFocused($loadingFocused)
            // The page is in the tree from the first fade frame, at opacity 0.
            // Keep this element until that page can take focus (`contentAccessible`).
            .accessibilityHidden(visual.contentAccessible)
            // The skeleton is on top of the fading page. While both are up, taps
            // belong to the page.
            .allowsHitTesting(!visual.showsContent)
    }

    @ViewBuilder
    private func skeletonBlocks(_ visual: LoadingHandoffVisual) -> some View {
        switch layout {
        case .page:
            // Nothing here adds space above the skeleton. It starts where the page
            // starts, and it brings the page's own top inset.
            ScrollView {
                skeleton
                    .padding(.horizontal, SubjectMetrics.gutter)
            }
            .environment(\.skeletonPulseClock, handoff.pulseClock(
                frozen: visual.pulseFrozen, reduceMotion: reduceMotion
            ))
        case .list:
            // The model, not a new date each frame: a changing environment value
            // would update the whole `List` 60 times a second.
            skeleton
                .environment(\.skeletonPulseSource, handoff)
                .environment(\.skeletonRowCountKey, countKey)
                .environment(\.skeletonViewportHeight, handoff.viewportHeight)
        }
    }
}
