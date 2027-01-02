import SwiftUI

/// Pure scroll-collapse geometry for subject pages (work, fandom, collection,
/// queue, author, or challenge) that open with their own heading straight under
/// the navigation bar and shrink that heading into the `.inline` bar on scroll.
enum SubjectHeadingScrollCollapse {
    /// Scroll offset at which the inline navigation bar title becomes visible.
    static let showInlineThreshold: CGFloat = 44
    /// Scroll offset at or below which the inline navigation bar title hides again.
    /// Separated from `showInlineThreshold` so resting near the boundary never flickers.
    static let hideInlineThreshold: CGFloat = 28
    /// Maximum scroll offset tracked for the heading shrink transform; beyond this
    /// offset the heading has cleared the bar so scroll geometry stops updating `@State`.
    static let maxTrackedOffset: CGFloat = 60

    static func clampedOffset(_ rawOffset: CGFloat) -> CGFloat {
        min(max(0, rawOffset), maxTrackedOffset).rounded(.toNearestOrEven)
    }

    static func showsInlineTitle(scrollOffset: CGFloat, previouslyVisible: Bool) -> Bool {
        if scrollOffset >= showInlineThreshold { return true }
        if scrollOffset <= hideInlineThreshold { return false }
        return previouslyVisible
    }

    /// Smoothly shrinks the in-page heading from 1.0 → 0.92 as it enters the bar.
    static func headingScale(scrollOffset: CGFloat) -> CGFloat {
        let progress = min(max(scrollOffset / showInlineThreshold, 0), 1)
        return 1.0 - (0.08 * progress)
    }

    /// Smoothly fades the in-page heading as the inline bar title takes over.
    static func headingOpacity(scrollOffset: CGFloat) -> Double {
        let start: CGFloat = 12
        let end: CGFloat = showInlineThreshold + 6
        let progress = min(max((scrollOffset - start) / (end - start), 0), 1)
        return Double(1.0 - progress)
    }
}

extension EnvironmentValues {
    /// Clamped scroll offset published by `subjectOwnHeadingChrome` so an
    /// own-heading page's title shrinks smoothly into the `.inline` bar.
    @Entry var subjectHeadingScrollOffset: CGFloat = 0
}

private struct SubjectOwnHeadingScrollEffect: ViewModifier {
    @Environment(\.subjectHeadingScrollOffset) private var scrollOffset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let scale = reduceMotion ? 1.0 : SubjectHeadingScrollCollapse.headingScale(scrollOffset: scrollOffset)
        let opacity = SubjectHeadingScrollCollapse.headingOpacity(scrollOffset: scrollOffset)
        content
            .scaleEffect(scale, anchor: .topLeading)
            .opacity(opacity)
    }
}

private struct SubjectOwnHeadingChrome: ViewModifier {
    let title: String
    let overrideInlineTitle: String?
    let isActive: Bool

    @State private var scrollOffset: CGFloat = 0
    @State private var showsInlineTitle = false

    func body(content: Content) -> some View {
        #if os(iOS)
        let barTitle = overrideInlineTitle ?? ((isActive && showsInlineTitle) ? title : "")
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                SubjectHeadingScrollCollapse.clampedOffset(
                    geometry.contentOffset.y + geometry.contentInsets.top
                )
            } action: { _, clamped in
                guard isActive else { return }
                scrollOffset = clamped
                let nextVisible = SubjectHeadingScrollCollapse.showsInlineTitle(
                    scrollOffset: clamped,
                    previouslyVisible: showsInlineTitle
                )
                if nextVisible != showsInlineTitle {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showsInlineTitle = nextVisible
                    }
                }
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    scrollOffset = 0
                    showsInlineTitle = false
                }
            }
            .environment(\.subjectHeadingScrollOffset, isActive ? scrollOffset : 0)
            .navigationTitle(barTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(barTitle.isEmpty ? .hidden : .automatic, for: .navigationBar)
        #else
        content
            .navigationTitle(overrideInlineTitle ?? title)
        #endif
    }
}

/// Pushed-screen surface + inline system navigation bar chrome (Rules › "Let iOS do it").
private struct SubjectScreenWash: ViewModifier {
    let title: String?
    let palette: SubjectPalette
    let role: SubjectScreenRole

    func body(content: Content) -> some View {
        if let title {
            styled(content)
                .navigationTitle(title)
        } else {
            styled(content)
        }
    }

    private func styled(_ content: Content) -> some View {
        content
            .subjectScreenSurface(role, palette: palette)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
    }
}

extension View {
    /// Retains the pushed-screen chrome contract while choosing the screen's
    /// visual role. Tab-bar hiding deliberately remains outside this choice.
    @ViewBuilder
    func subjectScreenSurface(_ role: SubjectScreenRole, palette: SubjectPalette) -> some View {
        if role.usesSubjectWash {
            subjectWash(palette)
        } else {
            appScreenSurface(role)
                .screenTint(palette)
        }
    }

    /// Surface, control tint, and small centred `.inline` system bar chrome for a pushed screen.
    func subjectScreenWash(
        title: String? = nil,
        palette: SubjectPalette,
        role: SubjectScreenRole = .grouped
    ) -> some View {
        modifier(SubjectScreenWash(title: title, palette: palette, role: role))
    }

    /// Shrinks an own-heading page's title (`SubjectPageHeading`, `AuthorProfileOverviewHeader`)
    /// into the `.inline` navigation bar as the user scrolls past the heading.
    func subjectOwnHeadingChrome(
        title: String,
        overrideInlineTitle: String? = nil,
        isActive: Bool = true
    ) -> some View {
        modifier(
            SubjectOwnHeadingChrome(
                title: title,
                overrideInlineTitle: overrideInlineTitle,
                isActive: isActive
            )
        )
    }

    /// Visual shrink + fade applied to an own-heading page's title text as it scrolls under the bar.
    func subjectOwnHeadingScrollEffect() -> some View {
        modifier(SubjectOwnHeadingScrollEffect())
    }

    /// Empties the navigation bar's title and background without hiding the bar's toolbar.
    func hidesNavigationBarChrome() -> some View {
        #if os(iOS)
        navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    /// An inline title capped near the size the system's own title stops growing
    /// at, since the bar does not grow taller. Long subject names belong in the
    /// scrolling content: the bar can still constrain this to one line. Hide its
    /// accessibility element when that content supplies the full heading instead.
    /// `isActive: false`
    /// leaves the screen's own title as it was (a large title that only needs this
    /// at the accessibility sizes).
    @ViewBuilder
    func wrappingInlineTitle(
        _ title: String, isActive: Bool = true, accessibilityHidden: Bool = false
    ) -> some View {
        #if os(iOS)
        if isActive {
            navigationTitle(accessibilityHidden ? "" : title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .font(.headline)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.8)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityHidden(accessibilityHidden)
                    }
                }
        } else {
            navigationTitle(title)
        }
        #else
        navigationTitle(title)
        #endif
    }
}

// MARK: - Page body rows

extension View {
    /// A `List` row that sits directly on the page wash: no card, no separator,
    /// no row background, at the screen edge.
    ///
    /// Artboard 1a's page is a stack of these, and it varies only the space
    /// above each block: prose, chips and panels all take the one 16pt edge
    /// (T-484 retired the 22pt panel and 26pt prose gutters). Naming it here
    /// keeps call sites from each spelling out an `EdgeInsets` that has to
    /// agree with the others by eye.
    func pageBodyRow(top: CGFloat, gutter: CGFloat = SubjectMetrics.gutter) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: gutter, bottom: 0, trailing: gutter))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: - Filter chip rail

/// The horizontal rail of active filters and quick pills under a subject
/// header — spec 1k, 1ad, 1l and every other filtered list.
///
/// The spec pins a dashed "Filter" chip at its trailing edge. It is gone (owner,
/// 2026-10-01: one control per action, and the top chrome wins): every screen
/// that draws this rail already has the toolbar `FilterButton`, which carries
/// the active count as its badge. Callers draw the rail only when it has chips.
struct SubjectFilterRail<Chips: View>: View {
    @ViewBuilder var chips: () -> Chips

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) { chips() }
                .padding(.horizontal, SubjectMetrics.gutter)
                .frame(minHeight: 44)
        }
        .horizontalScrollViewport()
        .pillRailHitMargin()
        .dynamicTypeSize(.xSmall ... .accessibility2)
    }
}

// MARK: - Ledger row

extension Color {
    /// The star gold, on every card whatever its own accent — 1aj's filled star and
    /// the reread count on 1ah/1aj's footer. The one mark in the ledger row that is
    /// deliberately *not* the card's hue: it belongs to the star, not to the fandom.
    static let subjectFavoriteGold = Color(red: 0.949, green: 0.784, blue: 0.475)

    /// 1bj's amber, #FF9F0A: a countdown that is a warning, not an act. Fixed
    /// rather than `.orange`, which is #FF9500 in light mode.
    static let subjectAmber = Color(red: 1, green: 0.624, blue: 0.039)
}

extension EnvironmentValues {
    /// True greys a ledger row's fandom label — 1ai's Abandoned rows, which
    /// the spec draws "dropped to grey rather than a fandom accent". An
    /// environment value because the row is built three views down
    /// (`SensitiveWorkRow` → `WorkRow` → here) and only one screen sets it.
    @Entry var ledgerKickerMuted = false
    /// A queue position drawn by `.cardRow(leadingNumber:)` to the left of the
    /// row. Set by the one screen that numbers its rows, for the same
    /// three-views-down reason as `ledgerKickerMuted`. The row itself does not
    /// draw the number.
    @Entry var ledgerPositionNumber: Int?
    /// Whether tapping a work row's fandom label or tag chips triggers an AO3 search.
    /// Off on triage cards (e.g. Sort New) so taps cannot fire hidden searches behind a cover.
    @Entry var workTagSearchEnabled = true
    /// Stacks `WorkPlainRow`'s Under-the-Title trailing controls (star / expand chevron)
    /// onto their own row at accessibility text sizes. Off by default so Library, Queue,
    /// Collection, and Search rows keep their layout; enabled only on narrow triage cards
    /// (Sort New) where star + 44 pt chevron outgrow the card at AX5.
    @Entry var workRowStacksTrailingAtAXSizes = false
}

/// Padding and the separator inset shared by every plain work row.
enum WorkRowMetrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 12
    static let columnGap: CGFloat = 12
    /// The backed list grid, rounded to the point the separator uses.
    ///
    /// Two 24 pt tiles, the 0.12 gap and `round(24 × 0.27)` of padding on each
    /// side: 62.88 pt, so 63. The ledger calls the column 61 and the text 89,
    /// which is the old 51 pt column plus 10. The padding formula adds 12, and
    /// the separator follows the grid the row actually draws.
    static let gridColumn: CGFloat = WorkStatusIconGrid.outerSide(tileSize: 24).rounded()
    static let screenInset: CGFloat = 16
    /// 16 screen + 63 grid + 12 gap. The text column, on a row that is not wide
    /// and not stacked for an accessibility size. Selecting does not move it:
    /// the selection bubble stays at the trailing edge, so there is no leading
    /// check to clear. A wide result keeps the separator at `screenInset`,
    /// because the tags and stats run the full width under the title.
    static let textColumnInset: CGFloat = screenInset + gridColumn + columnGap
    /// Under the Title while selecting: 16 screen + the 24 pt leading check + 12 gap.
    static let selectingUnderTitleInset: CGFloat = screenInset + 24 + columnGap

    /// Where a plain row's separator starts. `selectingInset` is the caller's
    /// inset, which callers pass only while selecting (the leading check).
    static func separatorInset(
        placement: WorkSymbolPlacement, stacked: Bool, wide: Bool, selectingInset: CGFloat?
    ) -> CGFloat {
        // A wide row's summary starts under the check while selecting, so its separator does too.
        if placement == .underTitle || (wide && selectingInset != nil) {
            return selectingInset == nil ? screenInset : selectingUnderTitleInset
        }
        return selectingInset ?? (stacked || wide ? screenInset : textColumnInset)
    }
}

/// One line of an Under the Title work row. `WorkPlainRow` lays these out in
/// `WorkSymbolPlacement.underTitleLines` order, so that array is the order.
struct WorkUnderTitleLine: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        /// Fandom label and the title, including the title's badge.
        case heading
        /// The 1×4 symbol row.
        case symbols
        /// The author.
        case byline
        /// Tags, summary, figures, progress.
        case remainder
    }

    var kind: Kind
    /// Points above this line. Unused on the first line.
    var spacingBefore: CGFloat
}

/// Where a work row draws its four symbols. Settings › Appearance › Work Symbols.
nonisolated enum WorkSymbolPlacement: String, CaseIterable, Identifiable, Sendable {
    /// The backed 2×2 grid in its own column beside the title block, as the boards draw it.
    case beside
    /// One row of four under the title; the text takes the full width.
    case underTitle

    static let storageKey = "workSymbolPlacement"

    /// What a reader who never chose gets. A stored raw value always wins:
    /// `@AppStorage` uses this only when the key is absent, and backup still
    /// exports nothing unless the key was stored.
    static let defaultValue: WorkSymbolPlacement = .underTitle

    /// Under the Title, top to bottom. Title, strip and author stay in the 6pt
    /// group the strip already used; the rest keeps the 12pt column gap.
    static let underTitleLines: [WorkUnderTitleLine] = [
        WorkUnderTitleLine(kind: .heading, spacingBefore: 0),
        WorkUnderTitleLine(kind: .symbols, spacingBefore: 6),
        WorkUnderTitleLine(kind: .byline, spacingBefore: 6),
        WorkUnderTitleLine(kind: .remainder, spacingBefore: 12)
    ]

    /// Under the Title, the star and the expand control sit beside these lines,
    /// top-aligned. The strip is one of them, so a 44 pt target cannot push it
    /// down from the title. Beside the Title keeps those controls in the title line.
    static let underTitleTrailingCluster: [WorkUnderTitleLine.Kind] = [.heading, .symbols, .byline]

    /// Beside the Title the star and chevron stay in the title line. Under the
    /// Title they use `underTitleTrailingCluster` instead.
    var keepsTrailingControlsInTitleLine: Bool { self == .beside }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .beside: "Beside the Title"
        case .underTitle: "Under the Title"
        }
    }
}

/// 0.5 pt system separator. Inset is from the row's own leading edge.
struct WorkRowSeparator: View {
    /// Nil: the text column for the current Work Symbols placement.
    var inset: CGFloat?
    /// Past the leading selection check (only used when `inset` is nil).
    var selecting = false

    @AppStorage(WorkSymbolPlacement.storageKey) private var placement: WorkSymbolPlacement = .defaultValue

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(height: 0.5)
            .padding(.leading, inset ?? WorkRowMetrics.separatorInset(
                placement: placement, stacked: false, wide: false,
                selectingInset: selecting ? WorkRow.selectingSeparatorInset : nil
            ))
            .hidesWhileSwiped(.bottom)
            .accessibilityHidden(true)
    }
}

/// Caption 1 semibold, caps, 0.06 em. No rule: the title under a row label is
/// Headline, not a Title-size heading, so I-18's 16×2 mark stays off this row.
/// The colour is the fandom's, including when the label is also a search button.
struct WorkFandomLabel: View {
    var title: String
    var palette: SubjectPalette
    var additionalCount: Int = 0
    var action: (() -> Void)?

    @Environment(\.ledgerKickerMuted) private var muted
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var tracking: CGFloat = 0.72

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.borderless)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title.uppercased())
                .foregroundStyle(muted ? Color.secondary : palette.accent)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
            if additionalCount > 0 {
                Text("+\(additionalCount)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.weight(.semibold))
        .tracking(tracking)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(additionalCount > 0 ? "\(title), plus \(additionalCount) more" : title)
    }
}

/// The plain work row: a leading grid, the title block, and whatever sits under
/// it. Wide results keep the grid beside the title block and let the rest run
/// the full width. An accessibility size stacks the grid above the text.
/// With Work Symbols set to Under the Title, the column is
/// `WorkSymbolPlacement.underTitleLines`: fandom and title, the symbol row,
/// the author, then the rest. Only the selection check keeps a leading column.
/// Trailing controls passed for that placement sit beside the title block, not
/// in the title line, so the strip keeps the 6 pt under the title.
struct WorkPlainRow<Leading: View, Symbols: View, Heading: View, Byline: View, Remainder: View, Trailing: View>: View {
    var wide = false
    var showsSeparator = true
    var separatorInset: CGFloat? = nil
    var placementOverride: WorkSymbolPlacement?
    /// Under the Title draws `byline` on its own line. False where the author is
    /// already the first line of `remainder` (the library ledger), so that line
    /// is not drawn twice.
    var insertsByline = false
    /// Under the Title, `trailing` sits at the top trailing edge beside the
    /// title block. False leaves the column full width. Ignored Beside the Title.
    var showsUnderTitleTrailing = false
    /// The selection check (or its placeholder) while selecting; nothing otherwise.
    @ViewBuilder var leading: () -> Leading
    /// The four symbols in the arrangement asked for: `.grid` beside, `.row` under the title.
    @ViewBuilder var symbols: (WorkStatusIconGrid.Arrangement) -> Symbols
    /// Fandom and title. Beside the Title passes true and the author stays in
    /// this block. Under the Title passes false.
    @ViewBuilder var heading: (_ includesByline: Bool) -> Heading
    /// The author. Drawn only Under the Title, and only when `insertsByline`.
    @ViewBuilder var byline: () -> Byline
    @ViewBuilder var remainder: () -> Remainder
    /// Star and expand control. Drawn only Under the Title, and only when
    /// `showsUnderTitleTrailing`.
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.workRowStacksTrailingAtAXSizes) private var stacksTrailingAtAXSizes
    @AppStorage(WorkSymbolPlacement.storageKey) private var placement: WorkSymbolPlacement = .defaultValue

    private var stacked: Bool { dynamicTypeSize.isAccessibilitySize }
    private var resolvedPlacement: WorkSymbolPlacement { placementOverride ?? placement }

    /// Under the Title lines this row actually draws. The author line is omitted
    /// when it already leads `remainder`.
    private var underTitleLines: [WorkUnderTitleLine] {
        WorkSymbolPlacement.underTitleLines.filter { insertsByline || $0.kind != .byline }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if resolvedPlacement == .underTitle {
                    HStack(alignment: .center, spacing: WorkRowMetrics.columnGap) {
                        leading()
                        underTitleColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if stacked {
                    besideColumn
                    heading(true)
                    remainder()
                } else if wide {
                    HStack(alignment: .top, spacing: WorkRowMetrics.columnGap) {
                        besideColumn
                        // One column, as in the default branch: a heading of several views
                        // (fandom label, title, byline) otherwise shared the line side by side.
                        VStack(alignment: .leading, spacing: 3) { heading(true) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 4) { remainder() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .top, spacing: WorkRowMetrics.columnGap) {
                        besideColumn
                        VStack(alignment: .leading, spacing: 4) {
                            heading(true)
                            remainder()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, WorkRowMetrics.horizontalPadding)
            .padding(.vertical, WorkRowMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsSeparator {
                WorkRowSeparator(
                    inset: WorkRowMetrics.separatorInset(
                        placement: resolvedPlacement, stacked: stacked, wide: wide, selectingInset: separatorInset
                    )
                )
            }
        }
    }

    /// The check and the 2×2 grid, side by side.
    private var besideColumn: some View {
        HStack(alignment: .center, spacing: 12) {
            leading()
            symbols(.grid)
        }
    }

    /// Fandom and title, the strip, the author, then the rest — the order in
    /// `underTitleLines`, with each line's own gap above it. Trailing controls
    /// sit beside the title block, so they are not part of the title's height.
    private var underTitleColumn: some View {
        let lines = underTitleLines
        let clusterKind = WorkSymbolPlacement.underTitleTrailingCluster
        let cluster = lines.filter { clusterKind.contains($0.kind) }
        let rest = lines.filter { !clusterKind.contains($0.kind) }
        return VStack(alignment: .leading, spacing: 0) {
            if showsUnderTitleTrailing {
                if stacked, stacksTrailingAtAXSizes {
                    // On narrow triage cards at accessibility sizes, star + 44 pt chevron
                    // beside the heading or the four fixed-width symbol tiles outgrow the
                    // card (clipped chevron / mid-word wrap at AX5). Put trailing on its own
                    // row so heading, symbols, and byline all get the full card width.
                    HStack {
                        Spacer(minLength: 0)
                        trailing()
                    }
                    .padding(.bottom, 6)
                    underTitleStack(cluster, padFirst: false)
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        underTitleStack(cluster, padFirst: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        trailing()
                    }
                }
            } else {
                underTitleStack(cluster, padFirst: false)
            }
            underTitleStack(rest, padFirst: !cluster.isEmpty)
        }
    }

    private func underTitleStack(_ lines: [WorkUnderTitleLine], padFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.indices), id: \.self) { index in
                let line = lines[index]
                underTitleLine(line.kind)
                    .padding(.top, index == 0 && !padFirst ? 0 : line.spacingBefore)
            }
        }
    }

    @ViewBuilder
    private func underTitleLine(_ kind: WorkUnderTitleLine.Kind) -> some View {
        switch kind {
        case .heading:
            VStack(alignment: .leading, spacing: 2) { heading(false) }
        case .symbols:
            symbols(.row)
        case .byline:
            VStack(alignment: .leading, spacing: 2) { byline() }
        case .remainder:
            VStack(alignment: .leading, spacing: 4) { remainder() }
        }
    }
}

extension WorkPlainRow where Trailing == EmptyView {
    init(
        wide: Bool = false,
        showsSeparator: Bool = true,
        separatorInset: CGFloat? = nil,
        placementOverride: WorkSymbolPlacement? = nil,
        insertsByline: Bool = false,
        showsUnderTitleTrailing: Bool = false,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder symbols: @escaping (WorkStatusIconGrid.Arrangement) -> Symbols,
        @ViewBuilder heading: @escaping (_ includesByline: Bool) -> Heading,
        @ViewBuilder byline: @escaping () -> Byline,
        @ViewBuilder remainder: @escaping () -> Remainder
    ) {
        self.init(
            wide: wide,
            showsSeparator: showsSeparator,
            separatorInset: separatorInset,
            placementOverride: placementOverride,
            insertsByline: insertsByline,
            showsUnderTitleTrailing: showsUnderTitleTrailing,
            leading: leading,
            symbols: symbols,
            heading: heading,
            byline: byline,
            remainder: remainder,
            trailing: { EmptyView() }
        )
    }
}

/// Chapter bars and the "Ch 7 · 58%" label. Empty when the work has no chapter plan.
struct WorkChapterBarLine: View {
    var layout: ChapterBarLayout
    var label: String?
    /// False where the row knows the work was started but not how far.
    var saysNotStarted = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(layout: ChapterBarLayout, label: String? = nil, saysNotStarted: Bool = true) {
        self.layout = layout
        self.label = label
        self.saysNotStarted = saysNotStarted
    }

    init(items: [ChapterBarItem], label: String? = nil) {
        self.layout = ChapterBarLayout(items: items, scale: .row)
        self.label = label
    }

    var body: some View {
        if !layout.isEmpty {
            if saysNotStarted, label == nil, layout.isUnread {
                Text("Not started")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if WorkProgressLineLayout.stacksLabel(dynamicTypeSize) {
                VStack(alignment: .leading, spacing: 6) {
                    ChapterBars(layout: layout, scale: .row, accessibilityLabel: spoken)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let label {
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    ChapterBars(layout: layout, scale: .row, accessibilityLabel: spoken)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let label {
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: true)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private var spoken: String {
        var parts = [layout.accessibilityLabel]
        if let label { parts.append(label) }
        return parts.joined(separator: ", ")
    }
}

/// The 3 pt read-progress bar on a standard row. Hidden at zero.
struct WorkReadProgressBar: View {
    var progress: Double

    @Environment(\.accentInk) private var accentInk
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let fraction = min(max(progress, 0), 1)
        let percent = Int((fraction * 100).rounded())
        Group {
            if WorkProgressLineLayout.stacksLabel(dynamicTypeSize) {
                VStack(alignment: .leading, spacing: 6) {
                    progressTrack(fraction: fraction, height: 8)
                    Text("\(percent)%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                }
            } else {
                HStack(spacing: 8) {
                    progressTrack(fraction: fraction, height: 3)
                    Text("\(percent)%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(percent) percent read")
    }

    private func progressTrack(fraction: Double, height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule()
                    .fill(accentInk)
                    .frame(width: max(fraction > 0 ? 2 : 0, geo.size.width * fraction))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}


// MARK: - Subject panel

/// A tinted block that groups other content under a heading — spec 1g's
/// per-category panel, where a name, its tallies and a cluster of fandom chips
/// share one surface in that category's hue.
///
/// Distinct from a work row, which *is* its content. A panel is a
/// container, so it takes the much quieter `panelWash`: chips sit inside it and
/// have to stay legible against it.
struct SubjectPanel<Heading: View, Content: View>: View {
    let palette: SubjectPalette
    /// A 32pt tinted tile at the leading edge — the category's glyph in 1g. Nil
    /// drops it and the heading starts at the panel's own inset.
    var leadingSymbol: String?
    /// Drawn at the trailing edge of the heading row when the panel is tappable.
    var showsDisclosure: Bool = true
    @ViewBuilder var heading: () -> Heading
    @ViewBuilder var content: () -> Content

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let leadingSymbol {
                    Image(systemName: leadingSymbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(palette.cardWash)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(themeManager.appTheme.glassStroke(0.14), lineWidth: 0.5)
                                )
                        )
                        .accessibilityHidden(true)
                }

                heading()
                    .frame(maxWidth: .infinity, alignment: .leading)

                if showsDisclosure {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)

            content()
                .padding(.horizontal, 16)
        }
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panelBackground)
    }

    private var panelBackground: some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        return shape
            .fill(themeManager.appTheme.cardBackdrop)
            .overlay(shape.fill(palette.panelWash))
            .overlay(shape.strokeBorder(palette.rowBorder, lineWidth: 0.5))
    }
}

// MARK: - Fandom chip

/// A fandom in a cluster: its name, its work count, and — when you have read
/// something from it — a short bar in the subject's accent. Spec 1g.
///
/// Not a `SubjectChip` case. That type distinguishes chips by *grammar* (a rect
/// states, a pill offers) and draws one run of text; this one has three parts
/// whose relative weight is the whole point — the name reads first, the count
/// second, and the bar is a mark rather than content. Folding it in would have
/// meant three more optional parameters that no other chip uses.
struct FandomClusterChip: View {
    /// The split display title — 1g asks for `FandomDisplayName` splitting here
    /// "so qualifiers do not wrap". The raw tag stays the caller's business: it is
    /// what the tap searches on, and splitting is not reversible.
    let title: String
    /// AO3's delimiter already stripped. Drawn dimmer and after the title, so
    /// "One Piece · All Media Types" and "One Piece · Anime & Manga" differ where
    /// the eye is already looking rather than past a truncation.
    var qualifier: String = ""
    var workCount: Int?
    /// A family's count summed across its sibling tags, which double-counts a
    /// work tagged with two of them — drawn with a leading "~".
    var isApproximateCount: Bool = false
    /// Marks a fandom the reader has actually read from, so a cluster of twenty
    /// names is not uniform. Drawn as a bar rather than a colour change: the
    /// name has to stay equally readable either way.
    var isFamiliar: Bool = false
    let palette: SubjectPalette

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The chip is a name to tap: at the largest sizes it stayed at 12.5pt beside a
    /// category title three times its ordinary size. The cluster's layout hands a
    /// chip wider than its row the row's width, so a long name wraps or truncates.
    @ScaledMetric(relativeTo: .footnote) private var titleSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .caption) private var detailSize: CGFloat = 11
    @ScaledMetric(relativeTo: .footnote) private var barHeight: CGFloat = 14

    var body: some View {
        HStack(spacing: 7) {
            if isFamiliar {
                Capsule()
                    .fill(palette.accent)
                    .frame(width: 2.5, height: barHeight)
            }
            // Stated as the card's own accent rather than `.primary`/`.secondary`.
            //
            // Those are *levels of the inherited foreground style*, not text
            // colours, and every one of these chips is the label of a
            // `.buttonStyle(.borderless)` — which sets that style to the app
            // accent. So the name and count resolved to the app's purple on every
            // card, whatever hue the card itself was: a pink category and a blue
            // one drew identically tinted chips. Naming the colour fixes both the
            // inheritance and the mismatch.
            Text(title)
                .font(.system(size: titleSize, weight: .medium))
                .foregroundStyle(palette.accent)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            if !qualifier.isEmpty {
                Text(qualifier)
                    .font(.system(size: detailSize))
                    .foregroundStyle(palette.accent.opacity(0.62))
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            if let workCount {
                // 1.2K rather than 1,204: the chip is for scanning, not counting.
                Text((isApproximateCount ? "~" : "") + workCount.formatted(.number.notation(.compactName)))
                    .font(.system(size: detailSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.accent.opacity(0.62))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(chipBackground)
        .combinedAccessibilityRow(accessibilityText)
    }

    private var accessibilityText: String {
        var spoken = title
        if !qualifier.isEmpty { spoken += ", \(qualifier)" }
        if let workCount { spoken += ", \(isApproximateCount ? "about " : "")\(workCount.formatted()) works" }
        if isFamiliar { spoken += ", read before" }
        return spoken
    }

    private var chipBackground: some View {
        let shape = SubjectMetrics.controlShape(dynamicTypeSize)
        return shape
            .fill(themeManager.appTheme.glassFill(0.07))
            .overlay(shape.strokeBorder(themeManager.appTheme.glassStroke(0.10), lineWidth: 0.5))
    }
}
