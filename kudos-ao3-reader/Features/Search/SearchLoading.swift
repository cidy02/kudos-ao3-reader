import SwiftUI

// Search's loading states: the first page, "On AO3" under library matches, the next
// page, and a page that failed over kept results. The timing is `LoadingHandoff`'s.

/// Pure rules for which part of Search is loading. The two parts are never loading
/// together: a new search clears the results.
enum SearchLoading {
    static let countKey = "search.results"
    /// `AO3WorkRowSkeleton(presentation: .fandomTop)` at the default text size.
    static let rowHeight: CGFloat = 300

    /// `refreshKept` is what was on screen when a pull to refresh started. The
    /// list that owns the pull stays through it: building the skeleton in its
    /// place would end the pull, and cancel the refresh with it.
    static func firstPage(
        _ phase: SearchView.Phase, hasResults: Bool, refreshKept: SearchView.Phase? = nil
    ) -> LoadingHandoffPhase {
        if hasResults { return .loaded }
        switch phase {
        case .idle: return .loading
        case .loading: return refreshKept.map { firstPage($0, hasResults: false) } ?? .loading
        case .loaded: return .empty
        case .failed: return .failed
        }
    }

    /// Another page than the one on screen is on its way. A pull to refresh has the
    /// system's control and no rows, whichever page it reloads.
    static func nextPage(
        _ phase: SearchView.Phase, hasResults: Bool, requested: Int?, current: Int, hasError: Bool,
        refreshing: Bool = false
    ) -> LoadingHandoffPhase {
        if phase == .loading, hasResults, !refreshing, let requested, requested != current { return .loading }
        return hasError ? .failed : .loaded
    }

    /// Shown when a first load is cancelled (the reader left the tab) before AO3
    /// answered. Its Try Again runs the search again.
    static let cancelledMessage = "The search stopped before AO3 answered."

    /// What a load cancelled with no newer one behind it puts back. A first load had
    /// nothing on screen before it, so it fails plainly: left `.loading`, its skeleton
    /// would stay up with no request behind it, and Try Again would be blocked.
    static func afterCancel(_ before: SearchView.Phase, hasResults: Bool) -> SearchView.Phase? {
        if hasResults { return .loaded }
        switch before {
        case .loaded, .failed: return before
        case .loading: return .failed(cancelledMessage)
        case .idle: return nil
        }
    }

    /// Whether coming back to Search runs again a first load that leaving it stopped,
    /// so "Search failed" is not shown over a search that never failed. A tag or saved
    /// search on its way in replaces it anyway. A field edited since then waits for the
    /// reader to submit it: only the search that was stopped is sent again.
    static func resumesOnReturn(
        _ phase: SearchView.Phase, from old: AppTab, to new: AppTab, routePending: Bool, edited: Bool
    ) -> Bool {
        old != .search && new == .search && !routePending && !edited && phase == .failed(cancelledMessage)
    }

    /// How far a level's own search got before a tag was tapped on it.
    enum LevelAnswer {
        /// AO3 answered: its results, or none, are kept and shown again.
        case landed
        /// Only typed, or typed over a search AO3 never answered. The tag was on a library match.
        case unsent
        /// Sent, but still loading, failed or stopped.
        case unanswered
    }

    static func levelAnswer(phase: SearchView.Phase, hasLoaded: Bool, edited: Bool) -> LevelAnswer {
        if hasLoaded { return .landed }
        return phase == .idle || edited ? .unsent : .unanswered
    }

    /// The title of the notice above kept results. Nil when the page that failed
    /// comes after them: that one is reported at the end of the list, where the
    /// reader asked for it.
    static func noticeTitle(failedPage: Int?, currentPage: Int, refreshed: Bool = false) -> String? {
        guard let failedPage, failedPage <= currentPage else { return nil }
        return failedPage == currentPage || refreshed
            ? "Couldn't refresh" : "Couldn't load page \(failedPage.formatted())"
    }
}

/// Which page Try Again reloads after a failed search load. With results on
/// screen the failure was a next-page load or refresh, so the page asked for (or,
/// failing that, the one showing) is retried; `runSearch` would drop the reader
/// back on page 1. With nothing on screen the first load failed, and nil tells
/// the caller to run the search again from the top.
enum SearchRetry {
    static func page(requested: Int?, current: Int, hasResults: Bool) -> Int? {
        guard hasResults else { return nil }
        return requested ?? current
    }
}

extension SearchView {
    /// The phase on screen. A pull to refresh keeps the one it started from.
    var shownPhase: Phase {
        phase == .loading ? refreshKept ?? phase : phase
    }

    var firstPagePhase: LoadingHandoffPhase {
        // Under library matches the list stays anyway: the screen's handoff is loaded.
        SearchLoading.firstPage(
            phase, hasResults: !results.isEmpty, refreshKept: hasLibrarySections ? nil : refreshKept
        )
    }

    /// The "On AO3" section's own phase. With no library matches above it the whole
    /// screen is the handoff, and this one has nothing to do.
    var ao3SectionPhase: LoadingHandoffPhase {
        hasLibrarySections ? firstPagePhase : .loaded
    }

    var nextPagePhase: LoadingHandoffPhase {
        SearchLoading.nextPage(
            phase, hasResults: !results.isEmpty, requested: requestedPage, current: currentPage,
            hasError: lastAppendError != nil, refreshing: refreshKept != nil
        )
    }

    /// Skeleton rows of the "On AO3" section.
    var ao3SkeletonCount: Int {
        SkeletonRowCount.rows(key: SearchLoading.countKey, screenful: SkeletonRowCount.screenful(
            viewport: ao3Section.viewportHeight, rowHeight: resultRowHeight
        ) * (usesUprightTwoColumnResults ? 2 : 1))
    }

    /// Real rows standing where skeleton rows were: the results, or the one message.
    var ao3LandedCount: Int {
        if ao3SectionPhase == .loading { return 0 }
        return max(results.count, 1)
    }

    /// The first page. The list itself is the content in every state: it draws the
    /// empty and failed messages over itself, so pull to refresh works on both.
    var resultsPage: some View {
        LoadingHandoff(
            phase: hasLibrarySections ? .loaded : firstPagePhase,
            sectionName: "Search",
            layout: .list,
            waitingOnAO3: pacingWait.isWaiting,
            resultCount: announcedTotal,
            // Under library matches the "On AO3" section speaks, once AO3 has answered.
            announces: !hasLibrarySections,
            countKey: SearchLoading.countKey,
            rowCount: hasLibrarySections ? nil : results.count,
            refreshWaiting: { pacingWait.refresh() },
            skeleton: { SearchResultsSkeleton(twoColumns: usesUprightTwoColumnResults) },
            content: { resultsList.modifier(ao3Handoffs) },
            failure: { resultsList.modifier(ao3Handoffs) },
            empty: { resultsList.modifier(ao3Handoffs) }
        )
    }

    private var announcedTotal: Int { resultSummary?.total ?? results.count }

    private var ao3Handoffs: SearchHandoffs {
        SearchHandoffs(
            section: ao3Section, sectionPhase: ao3SectionPhase, total: announcedTotal,
            loadedCount: hasLibrarySections ? results.count : nil,
            nextPage: nextPage, nextPagePhase: nextPagePhase, currentPage: currentPage,
            pacingWait: pacingWait
        )
    }

    /// "Loading page 2 of 10", without the verb the loading label brings.
    private var loadingPageName: String {
        "page \((requestedPage ?? currentPage).formatted()) of \(totalPages.formatted())"
    }

    var ao3SkeletonRows: some View {
        LoadingHandoffSkeletonRows(
            ao3Section, phase: ao3SectionPhase, sectionName: "results on AO3",
            count: ao3SkeletonCount, landed: ao3LandedCount
        ) { _ in AO3WorkRowSkeleton(presentation: .fandomTop) }
    }

    /// Two rows at the end of the list. The new page replaces the list, so none of
    /// them is left to fade.
    var nextPageSkeletonRows: some View {
        LoadingHandoffSkeletonRows(
            nextPage, phase: nextPagePhase, sectionName: loadingPageName, count: 2, landed: 2
        ) { _ in AO3WorkRowSkeleton(presentation: .fandomTop) }
    }

    /// A result (or the message in its place) in both handoffs: it replaces a
    /// skeleton row of the first page, and fades in with a page that follows.
    func resultRow(_ row: some View, at index: Int) -> some View {
        // A page that failed changed nothing on screen: its rows stay put, and
        // VoiceOver is not sent to the top.
        let pageFailed = nextPagePhase == .failed
        return row
            .handoffRow(
                nextPage, phase: pageFailed ? .loading : nextPagePhase,
                index: pageFailed ? index + 1 : index, count: 0
            ) { EmptyView() }
            .handoffRow(ao3Section, phase: ao3SectionPhase, index: index, count: ao3SkeletonCount) {
                AO3WorkRowSkeleton(presentation: .fandomTop)
            }
    }

    /// Nil when there is no notice to show.
    var refreshFailedTitle: String? {
        guard lastAppendError != nil, phase != .loading else { return nil }
        return SearchLoading.noticeTitle(
            failedPage: failedPage, currentPage: currentPage, refreshed: refreshKept != nil
        )
    }

    @ViewBuilder
    var refreshFailedNotice: some View {
        if let lastAppendError, let title = refreshFailedTitle {
            RefreshFailedNotice(title: title, message: lastAppendError, retry: retryFailedPage)
        }
    }

    /// The failed overlay's Try Again: the page that failed when results are on
    /// screen, a fresh search when the first load itself failed.
    func retryFailedLoad() {
        // A pull to refresh keeps this message up, with its Try Again, until AO3 answers.
        guard phase != .loading else { return }
        if let page = SearchRetry.page(
            requested: requestedPage,
            current: currentPage,
            hasResults: !results.isEmpty
        ) {
            load(page: page, recordingOpenOf: pendingSavedSearchID)
        } else {
            runSearch(recordingOpenOf: pendingSavedSearchID)
        }
    }

    /// A first load under library matches, stopped by leaving Search, runs again when the
    /// reader comes back. Without matches the load isn't stopped: it lands meanwhile.
    func resumeCancelledSearch(from old: AppTab, to new: AppTab) {
        let routePending = router.pendingTagSearch != nil || router.pendingQueueSearch != nil
        guard SearchLoading.resumesOnReturn(
            phase, from: old, to: new, routePending: routePending, edited: filters != requestedFilters
        ) else { return }
        retryFailedLoad()
    }

    func retryFailedPage() {
        let page = failedPage ?? (currentPage + 1)
        guard phase != .loading, page <= totalPages else { return }
        // Try Again after a failed refresh is still the refresh, not another page.
        load(page: page, refreshing: refreshKept != nil)
        // Cleared after `load` has kept it, so a cancelled Try Again puts the notice back.
        lastAppendError = nil
    }

    func loadPage(_ page: Int) {
        guard phase != .loading, page >= 1, page <= totalPages, page != currentPage else { return }
        bulkSelection.selection.removeAll()
        load(page: page)
        // Cleared after `load` has kept it, so a cancelled page puts the notice back.
        lastAppendError = nil
    }

    /// For a search that starts, comes back or is cleared: what the last one's
    /// skeletons did must not make this one fade or speak.
    func startFreshHandoffs() {
        ao3Section = ao3Section.fresh()
        nextPage = nextPage.fresh()
        refreshKept = nil
    }

    /// The message at the end of the list when a later page failed.
    var nextPageError: String? {
        guard phase != .loading,
              SearchLoading.noticeTitle(
                  failedPage: failedPage, currentPage: currentPage, refreshed: refreshKept != nil
              ) == nil
        else { return nil }
        return lastAppendError
    }

    /// The end of the list when a later page failed. It takes VoiceOver from the
    /// skeleton rows it replaces: no result row does, so focus would be lost.
    func nextPageFailedFooter(_ message: String) -> some View {
        AO3ResultListEndFooter(
            currentPage: currentPage,
            totalPages: totalPages,
            isLoading: false,
            errorMessage: message,
            loadNextPage: retryFailedPage
        )
        .handoffRow(nextPage, phase: nextPagePhase, index: 0, count: 0) { EmptyView() }
    }
}

/// Drives the "On AO3" section and the next page from behind the results list.
struct SearchHandoffs: ViewModifier {
    let section: LoadingHandoffModel
    let sectionPhase: LoadingHandoffPhase
    let total: Int
    /// The count to remember. Nil while the whole screen's handoff remembers it.
    let loadedCount: Int?
    let nextPage: LoadingHandoffModel
    let nextPagePhase: LoadingHandoffPhase
    let currentPage: Int
    let pacingWait: AO3PacingWaitToken

    func body(content: Content) -> some View {
        content
            .loadingHandoff(
                section, phase: sectionPhase, sectionName: "Search",
                waitingOnAO3: pacingWait.isWaiting, resultCount: total,
                // Without library matches the whole screen's handoff speaks.
                announces: loadedCount != nil,
                countKey: SearchLoading.countKey, rowCount: loadedCount,
                refreshWaiting: { pacingWait.refresh() }
            )
            .loadingHandoff(
                nextPage, phase: nextPagePhase, sectionName: "Page \(currentPage.formatted())",
                waitingOnAO3: pacingWait.isWaiting, refreshWaiting: { pacingWait.refresh() }
            )
    }
}

// MARK: - Skeletons

/// The first page before anything has landed: the heading, then rows.
struct SearchResultsSkeleton: View {
    var twoColumns = false

    var body: some View {
        if twoColumns {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SearchHeroSkeleton().padding(.top, 8)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: 2),
                        alignment: .leading, spacing: 0
                    ) { rows }
                }
            }
            .appScreenSurface(.content)
        } else {
            List {
                Section {
                    SearchHeroSkeleton().pageBodyRow(top: 8, gutter: 0)
                }
                Section {
                    rows.skeletonListRows()
                }
            }
            .cardList()
            .appScreenSurface(.content)
        }
    }

    private var rows: some View {
        SkeletonRows(rowHeight: SearchLoading.rowHeight, columns: twoColumns ? 2 : 1) { _ in
            AO3WorkRowSkeleton(presentation: .fandomTop)
        }
    }
}

/// `SearchResultsHero`'s subject page: title, range, and the sort control.
struct SearchHeroSkeleton: View {
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = SearchResultsHero.subjectTitleBaseSize
    @ScaledMetric(relativeTo: .subheadline) private var rangeHeight: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                SkeletonLineBox(font: .system(size: titleSize, weight: .bold), height: titleSize * 0.8, width: 190)
                SkeletonLineBox(font: .subheadline, height: rangeHeight, width: 170)
            }
            SearchSortSkeleton()
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .skeletonShimmer()
    }
}

/// The "On AO3" heading while its section loads: the real title, where the hero puts
/// it, so it stays when the count and the sort control arrive.
struct SearchOnAO3LoadingHeader: View {
    var body: some View {
        // The hero's own rule for when the sort control drops under the title.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 0)
                SearchSortSkeleton().fixedSize(horizontal: true, vertical: false).skeletonShimmer()
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                SearchSortSkeleton().skeletonShimmer()
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
    }

    private var title: some View {
        Text("On AO3")
            .font(.title3.weight(.bold))
            .foregroundStyle(Color.primary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The sort control's capsule: a subheadline with 6 pt above and below, 32 pt at least.
private struct SearchSortSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(verbatim: "Best Match")
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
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
}

/// `AO3WorkRow(presentation: .fandomTop, wide: true)` for a work with a one-line title,
/// tags, a three-line summary and every figure. Laid out by the same `WorkPlainRow`,
/// so it stacks where the real row does.
struct SearchWorkRowSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var captionHeight: CGFloat = 9
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var textHeight: CGFloat = 11

    var body: some View {
        WorkPlainRow(wide: true, placementOverride: .underTitle, insertsByline: true) {
            EmptyView()
        } symbols: { _ in
            symbols.skeletonShimmer()
        } heading: { _ in
            VStack(alignment: .leading, spacing: 5) {
                kicker
                SkeletonLineBox(font: .headline.weight(.semibold), height: titleHeight, width: 220)
                    .skeletonShimmer()
            }
        } byline: {
            // A linked name keeps a 28 pt target, grown downward.
            SkeletonLineBox(font: .subheadline, height: textHeight, width: 130)
                .frame(minHeight: 28, alignment: .top)
                .skeletonShimmer()
        } remainder: {
            Group {
                tags
                SkeletonTextBox("A\nA\nA", style: .subheadline, lineHeight: 20)
                figures
            }
            .skeletonShimmer()
        }
    }

    /// The fandom, and the row's 44 pt expand control: beside it, or under it at
    /// accessibility sizes.
    @ViewBuilder
    private var kicker: some View {
        let line = SkeletonWaitingSlot {
            SkeletonLineBox(font: .caption.weight(.semibold), height: captionHeight, width: 120)
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                line
                Color.clear.frame(height: 44)
            }
        } else {
            line.frame(minHeight: 44)
        }
    }

    private var symbols: some View {
        WorkStatusGridMatched(tileSize: 24) { gridHeight in
            let side = gridHeight / (2 + WorkStatusIconGrid.gapRatio)
            HStack(spacing: side * WorkStatusIconGrid.gapRatio) {
                ForEach(0 ..< 4, id: \.self) { _ in
                    SkeletonBlock(height: side, width: side, cornerRadius: side * WorkStatusIconGrid.cornerRadiusRatio)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            ForEach([96, 72] as [CGFloat], id: \.self) { width in
                SkeletonLineBox(font: .caption, height: captionHeight * 2, width: width)
                    .frame(maxWidth: width)
            }
        }
        .padding(.vertical, 3)
        .frame(minHeight: 28)
    }

    private var figures: some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return VStack(spacing: 2) {
            ForEach(0 ..< 8 / columns, id: \.self) { _ in
                HStack(spacing: 12) {
                    ForEach(0 ..< columns, id: \.self) { _ in
                        SkeletonLineBox(font: .caption, height: captionHeight, width: 58)
                    }
                }
            }
        }
    }
}
