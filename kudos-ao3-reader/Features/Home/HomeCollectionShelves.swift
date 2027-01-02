import SwiftUI

/// 1bk's "Show on Home adds a shelf above Recently Updated" (T-276): each local
/// collection flagged `showsOnHome` is a Home carousel after Reading Queues.
enum HomeCollectionShelves {
    /// The flagged collections, not in Recently Deleted, in the Library's order
    /// (the reader's `sortOrder`, then name).
    static func shelves(_ collections: [WorkCollection]) -> [WorkCollection] {
        collections
            .filter { $0.showsOnHome && !$0.isPendingDeletion }
            .sorted { lhs, rhs in
                switch (lhs.sortOrder, rhs.sortOrder) {
                case let (left?, right?) where left != right: return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
    }

    /// A shelf's works: the collection's own order, without works in Recently
    /// Deleted or hidden by the privacy gate.
    static func works(in collection: WorkCollection, visible: (SavedWork) -> Bool) -> [SavedWork] {
        collection.inReadingOrder(collection.works.filter { !$0.isPendingDeletion && visible($0) })
    }
}

/// One collection's Home shelf, built from Home's own carousel and cards,
/// switching to a vertical list of `WorkRow` at accessibility sizes (AX5 board).
struct HomeCollectionShelf: View {
    let collection: WorkCollection
    let works: [SavedWork]
    let onSeeAll: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let limit = HomeBoardCopy.pinnedCollectionCardLimit
        if ShelfAccessibilityLayout.usesVerticalRows(dynamicTypeSize) {
            accessibilityRowsSection(limit: limit)
        } else {
            WorkCarouselSection(
                title: collection.name,
                hasItems: !works.isEmpty,
                itemCount: works.isEmpty ? nil : works.count,
                headerSymbol: "pin.fill",
                headerSymbolLabel: "Pinned to Home",
                visibleCount: min(works.count, limit),
                onSeeAll: onSeeAll,
                onOpen: onSeeAll
            ) {
                ForEach(works.prefix(limit)) { work in
                    NavigationLink(value: LocalWorkDestination.reader(work).from(.homeCollection(collection.id))) {
                        SensitiveWorkCoverCard(
                            work: work,
                            progress: work.isFinished ? nil : work.startedReadingProgress
                        )
                    }
                    .buttonStyle(.cardPress)
                    .environment(\.workZoomShelf, .homeCollection(collection.id))
                    .localWorkContextMenu(work: work, shelf: .homeCollection(collection.id))
                }
            } emptyState: {
                SectionEmptyState(
                    message: "Add works to this collection to see them here.",
                    systemImage: "square.stack"
                )
            }
        }
    }

    private func accessibilityRowsSection(limit: Int) -> some View {
        let visibleWorks = Array(works.prefix(limit))
        let decision = SectionSeeAllDecision(
            totalCount: works.count,
            visibleCount: visibleWorks.count
        )
        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(
                title: collection.name,
                count: works.isEmpty ? nil : works.count,
                trailingSymbol: "pin.fill",
                trailingSymbolLabel: "Pinned to Home",
                actionTitle: decision.headerLinkLabel,
                onSeeAll: !works.isEmpty && decision.headerLinkLabel != nil ? onSeeAll : nil,
                onOpen: onSeeAll
            )
            .dashboardLeadingRegion()

            if works.isEmpty {
                SectionEmptyState(
                    message: "Add works to this collection to see them here.",
                    systemImage: "square.stack"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .dashboardLeadingRegion()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visibleWorks.enumerated()), id: \.element.id) { index, work in
                        SensitiveWorkRow(
                            work: work,
                            openMode: .reader,
                            presentation: .ledger,
                            showsFavoriteStar: true,
                            showsFullLedgerStats: true,
                            showsSummary: false,
                            showsSeparator: index < visibleWorks.count - 1 || decision.showsListMoreRow,
                            usesInlineNavigation: true
                        )
                    }

                    if decision.showsListMoreRow {
                        ListMoreRow(
                            count: decision.hiddenCount,
                            sectionTitle: collection.name,
                            leadingInset: WorkRowMetrics.screenInset,
                            action: onSeeAll
                        )
                    }
                }
                .dashboardLeadingRegion()
            }
        }
    }
}
