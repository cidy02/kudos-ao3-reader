import SwiftUI

// The parts of the skeleton handoff that live inside a `List`: remembered row
// counts, rows that fade in place of their skeletons, and the notice for a refresh
// that failed while saved rows stayed on screen. The doc comment on
// `LoadingHandoff` says how a screen adopts them.

// MARK: - Remembered row counts

/// How many rows a list had last time, so its skeleton is as long as what lands.
/// Device-only: `KudosBackupSettings` lists the keys a backup and Folder Sync carry,
/// and these are not among them.
nonisolated enum SkeletonRowCount {
    static let keyPrefix = "skeletonRowCount."
    /// Before the list has been measured.
    static let unmeasuredScreenful = 6

    static func clamped(_ count: Int, screenful: Int) -> Int {
        min(max(count, 1), max(screenful, 1))
    }

    /// Rows that fill `viewport`, the last one possibly cut by its edge.
    static func screenful(viewport: CGFloat?, rowHeight: CGFloat) -> Int {
        guard let viewport, viewport > 0, rowHeight > 0 else { return unmeasuredScreenful }
        return max(1, Int((viewport / rowHeight).rounded(.up)))
    }

    /// The last count for `key`, or a screenful with no key or no memory.
    static func rows(key: String?, screenful: Int, defaults: UserDefaults = .standard) -> Int {
        guard let key, let stored = defaults.object(forKey: keyPrefix + key) as? Int else {
            return max(screenful, 1)
        }
        return clamped(stored, screenful: screenful)
    }

    static func remember(_ count: Int, key: String, defaults: UserDefaults = .standard) {
        // A screenful depends on the device's posture, so the real top is applied
        // on read. No screen is 100 rows tall.
        defaults.set(clamped(count, screenful: 100), forKey: keyPrefix + key)
    }
}

extension LoadingHandoffModel {
    /// Skeleton rows for a section. `rowHeight` is the skeleton's at the default size.
    func skeletonCount(key: String?, rowHeight: CGFloat) -> Int {
        SkeletonRowCount.rows(
            key: key, screenful: SkeletonRowCount.screenful(viewport: viewportHeight, rowHeight: rowHeight)
        )
    }
}

extension EnvironmentValues {
    /// The clock a skeleton inside a `List` reads for itself.
    @Entry var skeletonPulseSource: LoadingHandoffModel?
    @Entry var skeletonRowCountKey: String?
    @Entry var skeletonViewportHeight: CGFloat?
}

/// The rows of a `.list` handoff's skeleton: as many as this list had last time,
/// or enough to fill the screen. Only the first can show the waiting line.
struct SkeletonRows<Row: View>: View {
    @ScaledMetric private var rowHeight: CGFloat
    private let columns: Int
    private let row: (Int) -> Row

    @Environment(\.skeletonRowCountKey) private var countKey
    @Environment(\.skeletonViewportHeight) private var viewportHeight

    /// `rowHeight` is one row's at the default text size; it scales from there.
    /// `columns` is a grid's, so a screenful counts every cell.
    init(rowHeight: CGFloat, columns: Int = 1, @ViewBuilder row: @escaping (Int) -> Row) {
        _rowHeight = ScaledMetric(wrappedValue: rowHeight)
        self.columns = columns
        self.row = row
    }

    var body: some View {
        let count = SkeletonRowCount.rows(
            key: countKey,
            screenful: SkeletonRowCount.screenful(viewport: viewportHeight, rowHeight: rowHeight) * columns
        )
        ForEach(0 ..< count, id: \.self) { index in
            row(index)
                .transformEnvironment(\.skeletonWaitingLine) { line in
                    if index > 0 { line = nil }
                }
        }
    }
}

// MARK: - Rows inside a list

/// One skeleton row of a section: its place in the fade, its pulse, and for the
/// first row the waiting line and the section's one VoiceOver element.
private struct LoadingHandoffSkeletonLayer: ViewModifier {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let isLead: Bool
    /// Nil where the row lies over a real one, which speaks for itself.
    let sectionName: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.loadingFocusObserver) private var observer
    @AccessibilityFocusState private var focused: Bool

    func body(content: Content) -> some View {
        let stage = handoff.stage(for: phase)
        let isWaiting = handoff.waitingAtResolution ?? false
        content
            .environment(\.skeletonPulseSource, handoff)
            .environment(\.skeletonWaitingLine, isLead ? LoadingHandoffModel.waitingLine(
                opacity: isWaiting ? 1 : 0, isLeaving: stage == .fading, reduceMotion: reduceMotion
            ) : nil)
            .opacity(opacity(stage))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LoadingHandoffState.loadingLabel(
                sectionName: sectionName ?? "", waiting: isWaiting
            ))
            .accessibilityFocused($focused)
            .accessibilityHidden(!isLead || sectionName == nil || stage != .skeleton)
            .onChange(of: focused) { _, isFocused in
                if isLead, sectionName != nil { handoff.noteLoadingFocus(isFocused, phase: phase) }
            }
            .onAppear {
                if observer != nil, isLead, sectionName != nil { handoff.noteLoadingFocus(true, phase: phase) }
            }
    }

    /// Before the show delay the row takes its space and draws nothing, so the
    /// sections under it do not move when it appears.
    private func opacity(_ stage: LoadingHandoffStage) -> Double {
        switch stage {
        case .waiting, .settled: 0
        case .skeleton: 1
        case .fading: handoff.visual(phase: phase, reduceMotion: reduceMotion).skeletonOpacity
        }
    }
}

/// A section's skeleton rows. While loading, all of them. During the fade, the ones
/// past `landed` that no real row replaced; when it ends their space closes with
/// the list's own animation.
struct LoadingHandoffSkeletonRows<Row: View>: View {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let sectionName: String
    let count: Int
    let landed: Int
    let row: (Int) -> Row

    init(
        _ handoff: LoadingHandoffModel, phase: LoadingHandoffPhase, sectionName: String,
        count: Int, landed: Int = 0, @ViewBuilder row: @escaping (Int) -> Row
    ) {
        self.handoff = handoff
        self.phase = phase
        self.sectionName = sectionName
        self.count = count
        self.landed = landed
        self.row = row
    }

    var body: some View {
        ForEach(
            Self.range(phase: phase, stage: handoff.stage(for: phase), count: count, landed: landed),
            id: \.self
        ) { index in
            row(index).modifier(LoadingHandoffSkeletonLayer(
                handoff: handoff, phase: phase, isLead: index == 0, sectionName: sectionName
            ))
        }
    }

    static func range(
        phase: LoadingHandoffPhase, stage: LoadingHandoffStage, count: Int, landed: Int
    ) -> Range<Int> {
        let end = max(count, 0)
        if phase == .loading { return 0 ..< end }
        guard stage == .fading else { return 0 ..< 0 }
        return min(max(landed, 0), end) ..< end
    }
}

/// A real row, fading in where a skeleton row fades out.
private struct LoadingHandoffRow<Skeleton: View>: ViewModifier {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let index: Int
    let count: Int
    let skeleton: () -> Skeleton

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isFading = handoff.stage(for: phase) == .fading
        // Asked for only while fading: a settled row does not follow the clock.
        let visual = isFading ? handoff.visual(phase: phase, reduceMotion: reduceMotion) : nil
        content
            .opacity(visual?.contentOpacity ?? 1)
            .accessibilityHidden(!(visual?.contentAccessible ?? true))
            .loadingArrivalFocus(handoff, isFirst: index == 0)
            .overlay(alignment: .top) {
                // Not if no skeleton was up (a failure inside the show delay).
                if isFading, handoff.skeletonDidShow, index < count {
                    skeleton().modifier(LoadingHandoffSkeletonLayer(
                        handoff: handoff, phase: phase, isLead: index == 0, sectionName: nil
                    ))
                }
            }
    }
}

/// VoiceOver goes here when it was on the skeleton that this row replaces.
private struct LoadingArrivalFocus: ViewModifier {
    let handoff: LoadingHandoffModel
    let isFirst: Bool

    @Environment(\.loadingFocusObserver) private var observer
    @AccessibilityFocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($focused)
            .onChange(of: handoff.contentFocused) { _, wantsFocus in
                if isFirst { focused = wantsFocus }
            }
            .background {
                if isFirst, let observer, handoff.contentFocused {
                    Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { observer($0) }
                }
            }
    }
}

extension EnvironmentValues {
    /// Set by a test, where VoiceOver is off: a skeleton then counts as having the focus,
    /// and this hears the frame of the row it was sent to.
    @Entry var loadingFocusObserver: ((CGRect) -> Void)?
}

extension View {
    /// Marks the first real row, for a screen whose rows do not go through `handoffRow`.
    /// Inside the list-row modifiers.
    func loadingArrivalFocus(_ handoff: LoadingHandoffModel, isFirst: Bool = true) -> some View {
        modifier(LoadingArrivalFocus(handoff: handoff, isFirst: isFirst))
    }

    /// `cardRow(chrome: .plain)`'s metrics for a group of skeleton rows. Not `cardRow`
    /// itself: around a group that makes one list row of them all, and a blank one
    /// when the group is empty.
    func skeletonListRows() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// Drives a section's handoff. Put it on the `List` (or scroll view), not on the
    /// section: a modifier there is applied to every row. `announces` is true for
    /// the screen's primary content only.
    func loadingHandoff(
        _ handoff: LoadingHandoffModel,
        phase: LoadingHandoffPhase,
        sectionName: String,
        waitingOnAO3: Bool = false,
        resultCount: Int? = nil,
        announces: Bool = true,
        countKey: String? = nil,
        rowCount: Int? = nil,
        refreshWaiting: @escaping () -> Void = {}
    ) -> some View {
        // Behind the list, so following the clock does not rebuild the list.
        background {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    handoff.noteViewport(height: $0)
                }
                .modifier(LoadingHandoffDriver(
                    handoff: handoff,
                    phase: phase,
                    sectionName: sectionName,
                    waitingOnAO3: waitingOnAO3,
                    resultCount: resultCount,
                    announces: announces,
                    closesRows: true,
                    countKey: countKey,
                    rowCount: rowCount,
                    refreshWaiting: refreshWaiting
                ))
                .accessibilityHidden(true)
        }
    }

    /// Fades this row in over the skeleton row it replaces. `index` counts every
    /// real row of the section, in order; `count` is the section's skeleton count.
    func handoffRow(
        _ handoff: LoadingHandoffModel, phase: LoadingHandoffPhase, index: Int, count: Int,
        @ViewBuilder skeleton: @escaping () -> some View
    ) -> some View {
        modifier(LoadingHandoffRow(
            handoff: handoff, phase: phase, index: index, count: count, skeleton: skeleton
        ))
    }
}

// MARK: - A refresh that failed

/// A refresh failed and the rows it would have replaced are still on screen. Goes
/// near the top of the view, where the reader who pulled is looking.
struct RefreshFailedNotice: View {
    var title = "Couldn't refresh"
    let message: String
    let retry: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Beside the words at accessibility sizes the button would leave them a
        // few letters a line.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Try Again", action: retry)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.accentInk)
                .buttonStyle(.borderless)
                .minimumHitTarget()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
