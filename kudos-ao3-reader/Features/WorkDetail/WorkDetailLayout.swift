import SwiftUI

#if os(iOS)
extension WorkDetailPresentation {
    enum PageBlock: Hashable {
        case identity, uprightHero, status, stats, summary, tags, series, myCopy, comments
    }

    /// Board 19's order, top to bottom.
    static let singleColumnBlocks: [PageBlock] = [
        .identity, .status, .stats, .summary, .tags, .series, .myCopy, .comments
    ]

    /// `Duo-Portrait-WorkDetail`: side-by-side hero (identity, inline symbols and stats
    /// beside the 320 pt Resume card), then full-width Summary, Tags and details below.
    static let uprightDuoBlocks: [PageBlock] = [
        .uprightHero, .status, .summary, .tags, .series, .myCopy, .comments
    ]

    /// Fixed Resume card width in `Duo-Portrait-WorkDetail`.
    static let uprightHeroResumeWidth: CGFloat = 320
    static let uprightHeroSpacing: CGFloat = 16
    static let uprightHeroMinimumIdentityWidth: CGFloat = 240
    /// 16 pt outer margins (32) + 240 pt identity/stats + 16 pt gap + 320 pt Resume card = 608 pt.
    static let uprightHeroMinimumWidth: CGFloat =
        SubjectMetrics.gutter * 2 + uprightHeroMinimumIdentityWidth + uprightHeroSpacing + uprightHeroResumeWidth

    /// Side-by-side portrait hero on the upright Duo only, at non-accessibility text sizes,
    /// when the pane width fits both columns without cramping the 3-column stats grid.
    static func usesUprightSideBySideHero(
        duoLayout: DuoLayoutSignal,
        availableWidth: CGFloat,
        accessibilitySize: Bool
    ) -> Bool {
        duoLayout.isUprightFold
            && !accessibilitySize
            && availableWidth >= uprightHeroMinimumWidth
    }

    /// T-455's two regions: identity, Resume and the stats card lead; the
    /// summary, tags, series, My copy and Comments trail.
    static let leadingBlocks: [PageBlock] = [.identity, .status, .stats]
    static let trailingBlocks: [PageBlock] = [.summary, .tags, .series, .myCopy, .comments]

    /// Minima include the existing row gutters; larger type gets a single
    /// readable region rather than squeezing two columns of enlarged controls.
    static func contentPanes(
        in regions: AdaptiveContentRegions, accessibilitySize: Bool, rightToLeft: Bool = false
    ) -> [CGRect] {
        let physical = regions.viewportPanes
        let ordered = rightToLeft ? Array(physical.reversed()) : physical
        let minimum: CGFloat = accessibilitySize ? 480 : 340
        let gutter: CGFloat = 24
        if ordered.count > 1 {
            let pair = Array(ordered.prefix(2))
            if pair.allSatisfy({ $0.width >= minimum && $0.height >= 480 }) {
                return pair.map(readablePane)
            }
            return ordered.first.map { [readablePane($0)] } ?? []
        }
        guard let pane = ordered.first else { return [] }
        guard pane.width >= minimum * 2 + gutter, pane.height >= 480 else { return [readablePane(pane)] }
        let width = (pane.width - gutter) / 2
        let pair = [
            CGRect(x: pane.minX, y: pane.minY, width: width, height: pane.height),
            CGRect(x: pane.minX + width + gutter, y: pane.minY, width: width, height: pane.height)
        ]
        return (rightToLeft ? Array(pair.reversed()) : pair).map(readablePane)
    }

    private static func readablePane(_ pane: CGRect) -> CGRect {
        let width = min(readablePaneWidth, pane.width)
        return CGRect(x: pane.midX - width / 2, y: pane.minY, width: width, height: pane.height)
    }
}

extension WorkDetailView {
    var adaptiveDetailContent: some View {
        WorkDetailDuoLayoutReader { duoLayout in
            GeometryReader { proxy in
                // Always measure this destination, even inside a dashboard/split.
                let regions = AdaptiveContentRegions(viewport: proxy)
                let panes = WorkDetailPresentation.contentPanes(
                    in: regions, accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                    rightToLeft: detailLayoutDirection == .rightToLeft
                )
                let usesUprightHero = panes.count == 1
                    && WorkDetailPresentation.usesUprightSideBySideHero(
                        duoLayout: duoLayout,
                        availableWidth: panes[0].width,
                        accessibilitySize: dynamicTypeSize.isAccessibilitySize
                    )
                DashboardRegionRow(panes: panes, width: regions.viewport.width, fillsHeight: true) {
                    if panes.count == 2 {
                        detailList(WorkDetailPresentation.leadingBlocks)
                            .accessibilityElement(children: .contain)
                            .accessibilitySortPriority(1)
                        detailList(WorkDetailPresentation.trailingBlocks)
                            .environment(\.subjectWashScroll, nil)
                            .accessibilityElement(children: .contain)
                            .accessibilitySortPriority(0)
                    } else if panes.count == 1 {
                        detailList(
                            usesUprightHero
                                ? WorkDetailPresentation.uprightDuoBlocks
                                : WorkDetailPresentation.singleColumnBlocks,
                            singleColumn: true
                        )
                    }
                }
                .modifier(WashPaneCountReset(paneCount: panes.count))
                .frame(width: regions.viewport.width, height: regions.viewport.height)
                .position(x: regions.viewport.midX, y: regions.viewport.midY)
            }
        }
    }

    private func detailList(_ blocks: [WorkDetailPresentation.PageBlock], singleColumn: Bool = false) -> some View {
        List {
            ForEach(blocks, id: \.self) { block in
                switch block {
                case .identity: heroSection
                case .uprightHero: uprightHeroSection
                case .status: statusSection(error: singleColumn ? loadError ?? seriesLoadError : loadError)
                case .stats: statsSection
                case .summary: summarySection(top: singleColumn ? 14 : 20)
                case .tags: tagSections
                case .series:
                    seriesSection
                    if !singleColumn { statusSection(error: seriesLoadError, includesQueueStatus: false) }
                case .comments: commentsSection
                case .myCopy: myCopySection
                }
            }
        }
        .cardList()
        .clipped()
    }

    private var uprightHeroSection: some View {
        let givenNow = ao3WorkID.map { workActions.kudosGivenWorkID == $0 } ?? false
        let cells = WorkDetailStats.cells(
            words: displayWords,
            chapters: displayChapters,
            kudos: displayKudos,
            kudosGiven: (localWork?.hasGivenKudos ?? false) || givenNow,
            hits: displayHits,
            comments: displayComments,
            bookmarks: displayBookmarks,
            published: displayPublishedDate,
            updated: displayUpdatedDate,
            language: displayLanguage
        )
        return Section {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    WorkDetailIdentityHeader(
                        title: displayTitle,
                        authors: displayAuthorList,
                        identities: displayAuthorIdentities,
                        fandoms: displayFandoms,
                        palette: workPalette
                    )
                    WorkStatusIconGrid(
                        rating: displayRating,
                        categories: displayCategories,
                        warnings: displayWarnings,
                        completion: displayCompletionStatus,
                        tileSize: 22,
                        announcesToVoiceOver: true,
                        arrangement: .strip
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, SubjectMetrics.gutter)
                    WorkDetailStatsCard(cells: cells)
                        .padding(.horizontal, SubjectMetrics.gutter)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    resumeCard
                    copyChoiceMenu
                }
                    .frame(width: WorkDetailPresentation.uprightHeroResumeWidth)
                    .padding(.trailing, SubjectMetrics.gutter)
            }
            .pageBodyRow(top: WorkDetailPresentation.headingTopInset, gutter: 0)
        }
    }
}

private struct WorkDetailDuoLayoutReader<Content: View>: View {
    @Environment(\.duoLayout) private var duoLayout
    @ViewBuilder let content: (DuoLayoutSignal) -> Content

    var body: some View {
        content(duoLayout)
    }
}

private struct WashPaneCountReset: ViewModifier {
    let paneCount: Int
    @Environment(\.subjectWashScroll) private var subjectWashScroll

    func body(content: Content) -> some View {
        content.onChange(of: paneCount) { subjectWashScroll?(0) }
    }
}
#endif
