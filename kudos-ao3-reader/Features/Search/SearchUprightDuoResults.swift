import SwiftData
import SwiftUI

/// Search's two-column layouts on the Duo's inner screen.
nonisolated enum SearchUprightDuoLayout {
    static let minimumTwoColumnWidth: CGFloat = 560

    static func usesTwoColumnResults(duoLayout: DuoLayoutSignal, accessibilitySize: Bool) -> Bool {
        duoLayout.isUprightFold && !accessibilitySize && duoLayout.width >= minimumTwoColumnWidth
    }

    static func usesTwoColumnLibraryResults(
        duoLayout: DuoLayoutSignal, accessibilitySize: Bool, rightToLeft: Bool
    ) -> Bool {
        guard !accessibilitySize else { return false }
        return duoLayout.isFoldSplitLandscape(rightToLeft: rightToLeft)
            || usesTwoColumnResults(duoLayout: duoLayout, accessibilitySize: false)
    }
}

extension SearchView {
    var usesTwoColumnLibraryResults: Bool {
        SearchUprightDuoLayout.usesTwoColumnLibraryResults(
            duoLayout: duoLayout,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
            rightToLeft: isRightToLeft
        )
    }

    var usesUprightTwoColumnResults: Bool {
        SearchUprightDuoLayout.usesTwoColumnResults(
            duoLayout: duoLayout,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    var duoLocalResultsView: some View {
        SearchDuoLocalResultsView(
            query: localQuery,
            matches: localMatches,
            works: localWorks,
            chips: localChips,
            isSelecting: $isSelectingLocal,
            selection: $localSelection,
            onSearchAO3: { runSearch() },
            onSearchFandom: { setIncludedFandom($0); runSearch() }
        )
        .onChange(of: showsLocalResults) { _, isShowing in
            if !isShowing { exitLocalSelect() }
        }
    }

    /// Upright Duo (`Duo-Portrait-Search`) combined Search results: "In your library"
    /// and "On AO3" (ranked & unranked) in two-column grids reusing existing rows.
    /// SwiftUI `LazyVGrid` cells cannot host `.swipeActions`, so each row's context
    /// menu preserves the same actions.
    var uprightCombinedResultsView: some View {
        let twoColumns = Array(
            repeating: GridItem(.flexible(), spacing: 0, alignment: .top),
            count: 2
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if hasLibrarySections {
                    uprightLibrarySections
                }

                if let heroSummary, !showsCompactResultsChrome {
                    resultsHeroView(heroSummary).padding(.top, 8)
                } else if showsAO3LoadingSection {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionRuleHeader(title: "On AO3")
                        uprightSkeletonGrid(columns: twoColumns)
                    }
                }

                if phase == .loading && results.isEmpty {
                    if heroSummary != nil, !showsCompactResultsChrome {
                        uprightSkeletonGrid(columns: twoColumns)
                    }
                } else if phase == .loaded && results.isEmpty && hasLibrarySections {
                    if compactAO3SectionTitle != nil {
                        compactAO3Heading
                    }
                    ContentUnavailableView.search(text: filters.query)
                        .padding(.horizontal, SubjectMetrics.gutter)
                } else if case let .failed(message) = phase, hasLibrarySections {
                    if compactAO3SectionTitle != nil {
                        compactAO3Heading
                    }
                    ContentUnavailableView {
                        Label("Search failed", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again", action: retryFailedLoad)
                    }
                    .padding(.horizontal, SubjectMetrics.gutter)
                } else {
                    uprightAO3Sections(columns: twoColumns)
                }
            }
            .padding(.bottom, 16)
        }
        .background(uprightResultsBackdrop.ignoresSafeArea())
        .environment(\.subjectScreenRole, .content)
        .refreshable { await refreshCurrentResults() }
        .cancelRefreshOnTabChange($loadTask)
        .overlay { statusOverlay }
        .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
    }

    @ViewBuilder
    private var uprightLibrarySections: some View {
        if !localWorks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SectionRuleHeader(title: "In your library", count: localWorks.count)
                let displayCount = SearchCombinedResultsLogic.displayedWorksCount(
                    total: localWorks.count,
                    isExpanded: isLibraryExpanded
                )
                libraryResultsGrid(displayCount: displayCount)
                if SearchCombinedResultsLogic.showsSeeAllRow(total: localWorks.count, isExpanded: isLibraryExpanded) {
                    Button {
                        withAnimationUnlessReduced(reduceMotion: reduceMotion) { isLibraryExpanded = true }
                    } label: {
                        HStack {
                            Text(SearchCombinedResultsLogic.seeAllRowTitle(total: localWorks.count))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.accentInk)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, SubjectMetrics.gutter)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if !localChips.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionRuleHeader(title: SearchCombinedResultsLogic.chipsSectionTitle)
                SearchLocalChipsView(
                    chips: localChips,
                    collections: localMatches.collections,
                    onTagTap: { name in router.filterLibrary(.userTag, name) },
                    onFandomTap: { name in router.filterLibrary(.fandom, name) }
                )
                .padding(.horizontal, SubjectMetrics.gutter)
            }
        }

        if !localMatches.ao3Fandoms.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionRuleHeader(title: SearchCombinedResultsLogic.ao3FandomsSectionTitle)
                ForEach(Array(localMatches.ao3Fandoms.enumerated()), id: \.element.id) { index, fandom in
                    SearchAO3FandomRow(
                        fandom: fandom,
                        showsTopSeparator: index > 0,
                        onSearchFandom: { name in
                            setIncludedFandom(name)
                            runSearch()
                        }
                    )
                }
            }
        }
    }

    func libraryResultsGrid(displayCount: Int) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: 2),
            alignment: .leading, spacing: 0
        ) {
            ForEach(localWorks.prefix(displayCount)) { work in
                let queueRemoval: ScopedRemoval? = work.isQueueOnlyWork
                    ? ScopedRemoval(title: "Remove from Queues") {
                        pendingRemoval = PendingLibraryRemoval(work: work, fromHistory: false)
                    }
                    : nil
                SensitiveWorkRow(
                    work: work,
                    usesInlineNavigation: true,
                    scopedRemoval: queueRemoval,
                    localSearchQuery: localQuery
                )
            }
        }
    }

    @ViewBuilder
    private func uprightAO3Sections(columns: [GridItem]) -> some View {
        if compactAO3SectionTitle != nil {
            compactAO3Heading
        }
        if rankTop100.showsStatusLine {
            RankTop100ProgressCard(controller: rankTop100, totalPages: totalPages)
                .padding(.horizontal, SubjectMetrics.gutter)
        }

        let partition = ranking.partitioned(results)

        if let line = ReaderResponseCopy.rankedWorksLine(
            loaded: partition.ranked.count,
            rank: ranking.settings.rank,
            seenBeforeLine: partition.seenBeforeLine
        ) {
            RankedWorksCaption(text: line)
        }

        if !partition.ranked.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                ForEach(partition.ranked) { entry in
                    SearchUprightAO3Row(
                        entry: entry,
                        expandAll: expandAllCards,
                        bulkSelection: bulkSelection,
                        ranking: ranking,
                        badgeTitle: AO3WorkRow.localStatus(for: libraryIndex.existingWork(for: entry.work)),
                        showsSummary: showSummaries
                    )
                }
            }
        }

        if !partition.unranked.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SectionRuleHeader(title: "Not ranked", count: partition.unranked.count)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                    ForEach(partition.unranked) { entry in
                        SearchUprightAO3Row(
                            entry: entry,
                            expandAll: expandAllCards,
                            bulkSelection: bulkSelection,
                            ranking: ranking,
                            badgeTitle: AO3WorkRow.localStatus(for: libraryIndex.existingWork(for: entry.work)),
                            showsSummary: showSummaries
                        )
                    }
                }
            }
        }

        if (phase == .loading && !results.isEmpty) || lastAppendError != nil {
            AO3ResultListEndFooter(
                currentPage: currentPage,
                totalPages: totalPages,
                isLoading: phase == .loading,
                targetPage: requestedPage,
                errorMessage: lastAppendError,
                loadNextPage: retryFailedPage
            )
            .padding(.horizontal, SubjectMetrics.gutter)
        }
    }

    private func uprightSkeletonGrid(columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
            ForEach(0 ..< 4, id: \.self) { _ in
                AO3WorkRowSkeleton()
            }
        }
    }
}

/// One remote result cell inside Search's upright Duo two-column grid.
private struct SearchUprightAO3Row: View {
    let entry: RankedWork
    let expandAll: Bool
    let bulkSelection: RemoteWorkSelectionController
    let ranking: SearchRankingSession
    let badgeTitle: String?
    let showsSummary: Bool

    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(\.accentFill) private var accentFill

    var body: some View {
        let isSelected = bulkSelection.isSelecting && bulkSelection.selection.contains(entry.work.id)
        SensitiveWorkRow(
            work: entry.work,
            expandAll: expandAll,
            isSelecting: bulkSelection.isSelecting,
            isSelected: bulkSelection.selection.contains(entry.work.id),
            onToggleSelection: { bulkSelection.toggle(entry.work) },
            presentation: .fandomTop,
            signal: ranking.signal(for: entry),
            qualitySignal: ranking.qualitySignal(for: entry),
            rankedContext: entry,
            badgeTitle: badgeTitle,
            quickQueue: {
                bulkSelection.quickAdd(entry.work, in: context) { saved, queue, context in
                    guard KeepOffline.queueKeeps(queue.keepsWorksOffline) else { return }
                    downloadQueue.enqueue(
                        KeepOffline.downloadItems(for: [saved]).map { item in
                            var item = item
                            item.requiresOfflineQueue = true
                            return item
                        }, into: context
                    )
                }
            },
            showsSummary: showsSummary,
            wide: true,
            usesInlineNavigation: !bulkSelection.isSelecting
        )
        .background(
            isSelected ? accentFill.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        )
    }
}

/// Duo live on-device matches while typing:
/// "In your library" in a two-column `LazyVGrid` of existing `SensitiveWorkRow`s,
/// keeping selection and context menu actions intact.
struct SearchDuoLocalResultsView: View {
    let query: String
    let matches: SearchView.LocalMatches
    let works: [SavedWork]
    var chips: [SearchLocalChip] = []
    @Binding var isSelecting: Bool
    @Binding var selection: Set<UUID>
    let onSearchAO3: () -> Void
    let onSearchFandom: (String) -> Void

    @Environment(AppRouter.self) private var router
    private var privacy = WorkPresentationPrivacy()
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentFill) private var accentFill
    @State private var pendingDelete: PendingLibraryDelete?
    @State private var pendingRemoval: PendingLibraryRemoval?

    private let twoColumns = Array(
        repeating: GridItem(.flexible(), spacing: 0, alignment: .top),
        count: 2
    )

    var body: some View {
        let matchedCollections = matches.collections.filter { $0.modelContext != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionRuleHeader(title: "Archive of Our Own")
                    Button(action: onSearchAO3) {
                        HStack(spacing: 10) {
                            Label("Search AO3 for “\(query)”", systemImage: "magnifyingglass")
                                .font(.body)
                                .foregroundStyle(.accentInk)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, SubjectMetrics.gutter)
                        .padding(.vertical, 12)
                        .background(
                            themeManager.appTheme.cardSurface,
                            in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, SubjectMetrics.gutter)
                }

                if !works.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionRuleHeader(title: "In your library", count: works.count)
                        LazyVGrid(columns: twoColumns, alignment: .leading, spacing: 0) {
                            ForEach(works) { work in
                                localWorkCell(work)
                            }
                        }
                    }
                }

                if !chips.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionRuleHeader(title: SearchCombinedResultsLogic.chipsSectionTitle)
                        SearchLocalChipsView(
                            chips: chips,
                            collections: matchedCollections,
                            onTagTap: { router.filterLibrary(.userTag, $0) },
                            onFandomTap: { router.filterLibrary(.fandom, $0) }
                        )
                        .padding(.horizontal, SubjectMetrics.gutter)
                    }
                }

                if !matches.ao3Fandoms.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionRuleHeader(title: SearchCombinedResultsLogic.ao3FandomsSectionTitle)
                        ForEach(Array(matches.ao3Fandoms.enumerated()), id: \.element.id) { index, fandom in
                            SearchAO3FandomRow(
                                fandom: fandom,
                                showsTopSeparator: index > 0,
                                onSearchFandom: onSearchFandom
                            )
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .appScreenSurface(.content)
        .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
    }

    private func localWorkCell(_ work: SavedWork) -> some View {
        let isSelected = allowsSelection(work) && selection.contains(work.id)
        let queueRemoval: ScopedRemoval? = work.isQueueOnlyWork
            ? ScopedRemoval(title: "Remove from Queues") {
                pendingRemoval = PendingLibraryRemoval(work: work, fromHistory: false)
            }
            : nil
        return SensitiveWorkRow(
            work: work,
            onSelect: isSelecting ? nil : { select(work) },
            isSelecting: isSelecting,
            isSelected: isSelected,
            onToggleSelection: isSelecting ? { toggle(work) } : nil,
            leadingSelection: isSelecting,
            usesInlineNavigation: !isSelecting,
            scopedRemoval: queueRemoval,
            localSearchQuery: query
        )
        .background(
            isSelecting && isSelected ? accentFill.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        )
    }

    private func allowsSelection(_ work: SavedWork) -> Bool {
        privacy.allows(.work(CanonicalWork(local: work, remote: nil)))
    }

    private func select(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        isSelecting = true
        selection = [work.id]
    }

    private func toggle(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }
}
