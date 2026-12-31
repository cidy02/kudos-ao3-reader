import SwiftUI

// Work Detail's first-load shape, built from the skeleton kit (blocks and lines)
// to match the landed page: identity, the symbol strip, the detail Resume card,
// the stats card, and the start of the summary. No board file shipped with this
// pilot, so spacing follows `SubjectMetrics` and the page's own accessibility
// branches (`WorkStatusIconGrid.workDetailArrangement`, the stats card's stacked
// list) instead of inventing a second layout.
//
// Every block sits in its real counterpart's line box, so each one starts where
// that part of the page starts. The shape is a work this device has not opened,
// which is what a fetched link lands on: a one-line title and no progress ring.
//
// The skeleton names nothing about the work. A concealed work never reaches it:
// `workPrivacyBoundary` replaces the page with the cover.

/// The skeleton in the page's own panes: one readable column, two columns where
/// the page has them, or the upright Duo's side-by-side hero. It makes the same
/// choice from the same numbers as `adaptiveDetailContent`.
struct WorkDetailSkeletonPage: View {
    #if os(iOS)
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GeometryReader { proxy in
            let regions = AdaptiveContentRegions(viewport: proxy)
            let accessibilitySize = dynamicTypeSize.isAccessibilitySize
            let panes = WorkDetailPresentation.contentPanes(
                in: regions, accessibilitySize: accessibilitySize, rightToLeft: layoutDirection == .rightToLeft
            )
            DashboardRegionRow(panes: panes, width: regions.viewport.width, fillsHeight: true) {
                if panes.count == 2 {
                    pane { WorkDetailSkeleton(showsSummary: false) }
                    pane { WorkDetailSkeletonSummary().skeletonShimmer().padding(.top, 20) }
                } else if panes.count == 1 {
                    if WorkDetailPresentation.usesUprightSideBySideHero(
                        duoLayout: duoLayout, availableWidth: panes[0].width, accessibilitySize: accessibilitySize
                    ) {
                        pane { uprightHero }
                    } else {
                        pane { WorkDetailSkeleton() }
                    }
                }
            }
            .frame(width: regions.viewport.width, height: regions.viewport.height)
            .position(x: regions.viewport.midX, y: regions.viewport.midY)
        }
    }

    private var uprightHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: WorkDetailPresentation.uprightHeroSpacing) {
                VStack(alignment: .leading, spacing: 12) {
                    WorkDetailSkeletonHeading()
                    VStack(alignment: .leading, spacing: 12) {
                        WorkDetailSkeletonSymbols()
                        WorkDetailSkeletonStats()
                    }
                    .skeletonShimmer()
                }
                WorkDetailSkeletonResume()
                    .frame(width: WorkDetailPresentation.uprightHeroResumeWidth)
                    .skeletonShimmer()
            }
            WorkDetailSkeletonSummary().skeletonShimmer()
        }
        .padding(.top, WorkDetailPresentation.headingTopInset)
    }
    #else
    var body: some View {
        pane { WorkDetailSkeleton() }
    }
    #endif

    /// A scroll view only so a tall text size is cut at the bottom, not squeezed.
    private func pane(@ViewBuilder _ blocks: () -> some View) -> some View {
        ScrollView {
            blocks().padding(.horizontal, SubjectMetrics.gutter)
        }
    }
}

struct WorkDetailSkeleton: View {
    /// False in two panes, where the summary leads the second one.
    var showsSummary = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkDetailSkeletonHeading()
            VStack(alignment: .leading, spacing: 14) {
                WorkDetailSkeletonSymbols()
                WorkDetailSkeletonResume()
                WorkDetailSkeletonStats()
                if showsSummary { WorkDetailSkeletonSummary() }
            }
            .skeletonShimmer()
        }
        // `WorkDetailSkeletonPage` pads by the page gutter, and that gutter is
        // inside the pane. The blocks stop two gutters short of the pane and a
        // wider screen centres them.
        .frame(maxWidth: WorkDetailPresentation.skeletonColumnMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, WorkDetailPresentation.headingTopInset)
    }
}

/// `SubjectKicker` as the page draws it, and the place the waiting line shows.
/// At every text size it is taller than that line.
struct WorkDetailSkeletonKicker: View {
    @ScaledMetric(relativeTo: .caption2) private var scale: CGFloat = 1

    var body: some View {
        SkeletonWaitingSlot {
            VStack(alignment: .leading, spacing: 6) {
                SkeletonLineBox(font: .system(size: 13 * scale, weight: .bold), height: 11 * scale, width: 120)
                SkeletonBlock(height: SubjectMetrics.kickerRuleHeight, width: 16, cornerRadius: 1)
            }
        }
    }
}

/// `SubjectPageHeading`'s three rows, at its 6 pt spacing.
struct WorkDetailSkeletonHeading: View {
    @ScaledMetric(relativeTo: .title) private var titleHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var authorHeight: CGFloat = 17

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WorkDetailSkeletonKicker()
            VStack(alignment: .leading, spacing: 6) {
                SkeletonLineBox(font: .title.bold(), height: titleHeight, width: 240)
                SkeletonLineBox(font: .body, height: authorHeight, width: 160)
            }
            .skeletonShimmer()
        }
    }
}

struct WorkDetailSkeletonSymbols: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The names are not under the tiles' size cap, as in `WorkStatusIconGrid`.
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13

    var body: some View {
        let isList = WorkStatusIconGrid.workDetailArrangement(for: dynamicTypeSize) == .verticalList
        WorkStatusGridMatched(tileSize: 22) { gridHeight in
            let side = gridHeight / (2 + WorkStatusIconGrid.gapRatio)
            if isList {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 14) {
                            tile(side)
                            SkeletonLineBox(
                                font: .system(size: labelSize, weight: .semibold),
                                height: labelSize, width: 140
                            )
                        }
                    }
                }
            } else {
                HStack(spacing: side * WorkStatusIconGrid.gapRatio) {
                    ForEach(0..<4, id: \.self) { _ in tile(side) }
                }
            }
        }
    }

    private func tile(_ side: CGFloat) -> some View {
        SkeletonBlock(height: side, width: side, cornerRadius: side * WorkStatusIconGrid.cornerRadiusRatio)
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct WorkDetailSkeletonResume: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var chapterHeight: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var legendHeight: CGFloat = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonLineBox(font: .headline, height: chapterHeight, width: 180)
            if dynamicTypeSize.isAccessibilitySize {
                // The page's chapter block is empty here for an unopened work, and
                // still takes its spacing.
                Color.clear.frame(height: 0)
                button
                #if os(iOS)
                button
                #endif
                circle(ResumeCardVariant.detail.primaryHeight * 1.35)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonBlock(height: ResumeCardVariant.detail.barsHeight, cornerRadius: 8)
                    SkeletonLineBox(font: .caption, height: legendHeight, width: 200)
                }
                HStack(spacing: 10) {
                    button
                    circle(ResumeCardVariant.detail.primaryHeight)
                    #if os(iOS)
                    circle(ResumeCardVariant.detail.primaryHeight)
                    #endif
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkDetailSkeletonCard())
    }

    /// `KudosButtonStyle`'s confirm size: a headline with 8 pt above and below.
    private var button: some View {
        Text(verbatim: "A")
            .font(.headline)
            .lineLimit(1)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: KudosButtonStyle.Size.confirm.minHeight)
            .hidden()
            .overlay {
                GeometryReader { geometry in
                    SkeletonBlock(
                        height: geometry.size.height,
                        cornerRadius: dynamicTypeSize.isAccessibilitySize
                            ? SubjectMetrics.cornerRadius : geometry.size.height / 2
                    )
                }
            }
    }

    private func circle(_ side: CGFloat) -> some View {
        SkeletonBlock(height: side, width: side, cornerRadius: side / 2)
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct WorkDetailSkeletonStats: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 9
    @ScaledMetric(relativeTo: .headline) private var valueHeight: CGFloat = 15
    /// `SubjectFormRow`'s own size, for the stacked list.
    @ScaledMetric(relativeTo: .body) private var rowTextSize: CGFloat = 15

    var body: some View {
        Group {
            // The stats card already stacks one labelled row per figure at
            // accessibility sizes (`SubjectFormRow`: label over value, 12×14).
            // A side-by-side pair clips the figure at AX5, which is why this
            // branch stays.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    ForEach(0..<9, id: \.self) { index in
                        // `SubjectRowSeparator`'s height.
                        if index > 0 { Color.clear.frame(height: 0.5) }
                        statRow
                    }
                }
            } else {
                VStack(spacing: 14) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { _ in statCell }
                        }
                    }
                }
                .padding(.vertical, 14)
            }
        }
        .modifier(WorkDetailSkeletonCard())
    }

    private var statCell: some View {
        VStack(spacing: 2) {
            SkeletonLineBox(
                font: .caption2.weight(.semibold), height: labelHeight, width: 52, alignment: .center
            )
            SkeletonLineBox(
                font: .system(.headline, design: .rounded, weight: .bold),
                height: valueHeight, width: 36, alignment: .center
            )
        }
        .padding(.horizontal, 4)
    }

    private var statRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            SkeletonLineBox(font: .system(size: rowTextSize), height: rowTextSize, width: 88)
            SkeletonLineBox(font: .system(size: rowTextSize), height: rowTextSize, width: 48)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
    }
}

/// The Summary header and its three-line clamp.
private struct WorkDetailSkeletonSummary: View {
    @ScaledMetric(relativeTo: .title3) private var headerHeight: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkeletonLineBox(font: .title3.weight(.bold), height: headerHeight, width: 96)
            VStack(alignment: .leading, spacing: 0) {
                SkeletonLineBox(font: .body, height: lineHeight)
                SkeletonLineBox(font: .body, height: lineHeight)
                SkeletonLineBox(font: .body, height: lineHeight, width: 220)
            }
        }
    }
}

/// Same panel as `WorkDetailStatsCard`: `subjectPanelFill`, and the light
/// hairline. `cardSurface` is white on the light page, so the cards vanished.
private struct WorkDetailSkeletonCard: ViewModifier {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    private var fill: Color {
        themeManager?.appTheme.subjectPanelFill ?? Color.primary.opacity(0.05)
    }

    private var hairline: Color {
        guard themeManager?.appTheme == .light else { return .clear }
        return themeManager?.appTheme.glassStroke(0.13) ?? .clear
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        content
            .background { shape.fill(fill) }
            .overlay { shape.strokeBorder(hairline, lineWidth: 0.5) }
    }
}

/// Debug-only hold so a reviewer can see Work Detail's skeleton on the demo
/// library, where the network is blocked and a saved work is ready immediately.
/// Release builds report no delay.
enum WorkDetailDebugDelay {
    #if DEBUG
    /// Launch argument `-KudosDebugWorkDetailDelay <seconds>`. UserDefaults
    /// maps that argument; this type only reads it.
    static let defaultsKey = "KudosDebugWorkDetailDelay"

    static var seconds: TimeInterval {
        let value = UserDefaults.standard.double(forKey: defaultsKey)
        return value > 0 ? value : 0
    }
    #else
    static var seconds: TimeInterval { 0 }
    #endif

    static func phase(forDelay seconds: TimeInterval) -> LoadingHandoffPhase {
        seconds > 0 ? .loading : .loaded
    }
}
