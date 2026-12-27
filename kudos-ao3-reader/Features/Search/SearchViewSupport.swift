import SwiftUI

extension SearchView {
    var showsAO3Results: Bool { phase != .idle }

    /// Phone results, including while a work is pushed on top. Docked Duo filters
    /// keep the in-list heading. The tab bar is the part that comes back on a push.
    /// The split, not `isFiltersDocked`: that one ends while a page is pushed or works are
    /// being selected, which traded the open Duo's heading for this row and back.
    var showsCompactResultsChrome: Bool {
        SearchResultsChrome.usesCompactTop(
            isPhone: SearchResultsChrome.isPhone,
            isFiltersDocked: duoInspectorSplit != nil,
            showsAO3Results: showsAO3Results
        )
    }

    var hidesSearchTabBar: Bool {
        SearchResultsChrome.hidesTabBar(
            showsCompactResults: showsCompactResultsChrome,
            pathIsEmpty: path.isEmpty,
            isSelectingLocal: isSelectingLocal,
            isSelectingRemote: bulkSelection.isSelecting
        )
    }

    var resultFilterChips: [AO3SearchFilters.SummaryLabel] {
        SearchResultsChrome.chips(for: filters)
    }

    var showsClearFilters: Bool {
        SearchResultsChrome.showsClear(filters)
    }

    var resultsFilterBadgeCount: Int {
        SearchFilterBadge.count(for: filters)
    }

    var resultsFilterButtonIsActive: Bool {
        SearchResultsChrome.filterButtonIsActive(count: resultsFilterBadgeCount)
    }

    var compactAO3SectionTitle: String? {
        SearchResultsChrome.ao3SectionTitle(
            showsCompactResults: showsCompactResultsChrome,
            hasLibrarySections: hasLibrarySections
        )
    }

    /// "On AO3" over placeholder rows, while a search loads under library matches. The
    /// in-list heading takes its place once there is a total. Compact results have no such
    /// heading, so there it goes as soon as there are works: changing the page put it and
    /// five placeholders above the page still on screen.
    var showsAO3LoadingSection: Bool {
        phase == .loading && hasLibrarySections && (results.isEmpty || !showsCompactResultsChrome)
    }

    @ViewBuilder
    var compactAO3Heading: some View {
        if let title = compactAO3SectionTitle {
            combinedHeader(title)
        }
    }

    var insightsMenuTitle: String? {
        SearchResultsChrome.insightsTitle(hasFacets: !facets.isEmpty)
    }

    /// Nil off the compact results list, so other card lists keep their own ground.
    var compactResultsCanvas: Color? {
        showsCompactResultsChrome ? themeManager.appTheme.cardSurface : nil
    }

    var uprightResultsBackdrop: Color {
        showsCompactResultsChrome
            ? themeManager.appTheme.cardSurface
            : themeManager.appTheme.contentBackdrop
    }

    var resultsSort: Binding<AO3SearchFilters.Sort> {
        Binding(
            get: { filters.sort },
            set: { sort in
                guard filters.sort != sort else { return }
                filters.sort = sort
                dockedDraftFilters = filters
                bulkSelection.selection.removeAll()
                runSearch()
            }
        )
    }

    func openResultsFilters() {
        if SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: isFiltersDocked) {
            router.panel = .searchFilters
        } else {
            filterPanelPresented.wrappedValue = true
            dockedFiltersRevealToken &+= 1
        }
    }

    /// A tapped Insights chip. Same include the Filters sheet would set, then the
    /// search the user just asked for — the facets themselves were already loaded.
    func addInsightFilter(_ entry: AO3FacetEntry, _ kind: AO3SearchFacets.Kind) {
        guard phase != .loading else { return }
        let updated = filters.including(entry, as: kind)
        guard updated != filters else { return }
        filters = updated
        dockedDraftFilters = filters
        bulkSelection.selection.removeAll()
        showingInsights = false
        runSearch()
    }

    private var showsCompactBottomChrome: Bool {
        showsCompactResultsChrome && !bulkSelection.isSelecting && !isSelectingLocal
    }

    var showsResultsBottomAccessory: Bool {
        showPagination || showsCompactBottomChrome
    }

    @ViewBuilder
    var resultsBottomAccessory: some View {
        VStack(spacing: 8) {
            if showPagination {
                paginationBar.padding(.horizontal, SubjectMetrics.gutter)
            }
            if showsCompactBottomChrome {
                compactBottomChrome
            }
        }
    }

    /// Browse returns to the idle screen, which is when the tab bar comes back.
    /// The same glass capsule as the field. At accessibility sizes the word is
    /// hidden (VoiceOver still says it) so the two stay on one line.
    @ViewBuilder
    private var compactBottomChrome: some View {
        let symbolOnly = dynamicTypeSize.isAccessibilitySize
        let browse = Button(action: returnToBrowse) {
            HStack(spacing: 6) {
                Image(systemName: "safari")
                if !symbolOnly {
                    Text("Browse")
                        .lineLimit(1)
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, symbolOnly ? 0 : 14)
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .tint(Color.primary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Browse")
        .accessibilityHint("Leaves these results and shows the tab bar")
        let field = searchField
            .frame(maxWidth: .infinity, minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        HStack(spacing: 8) {
            browse
            field
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.bottom, 8)
    }

    var compactResultsTitle: some View {
        let heading = compactResultsHeading
        return VStack(spacing: 0) {
            Text(heading.title)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let count = heading.count {
                Text(count)
                    .font(.caption2)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .layoutPriority(-1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(heading.spoken)
    }

    func resultsHeroView(_ heroSummary: AO3ResultSummary) -> some View {
        SearchResultsHero(
            summary: heroSummary,
            // The heading already names the subject; the chips must not say it a second time.
            filterLabels: filters.summaryLabels(excluding: filters.searchSubject.text),
            // The field the user actually searched, when there is one — exact, where matching
            // the subject back against the results is a guess a free-text query would get wrong.
            subjectField: filters.searchSubject.field ?? heroSummary.subjectField(inAnyOf: results),
            // On the Duo, open the pane's root without setting `.searchFilters` (which would
            // leave `AppRouter.openAO3Link` waiting for a dismissal).
            onEditFilters: openResultsFilters,
            presentation: .subjectPage,
            // This menu applies immediately; the filter panel keeps its separate Apply action.
            sortSelection: resultsSort,
            // Same column order as Sort By. The hero's own default is `Sort.allCases`,
            // which lists Creator before the dates.
            sortOptions: SearchSortByView.displayedColumns(allowsRelevanceSort: true),
            onSaveSearch: presentResultsSaveDialog,
            query: filters.query,
            showsOnAO3Header: hasLibrarySections,
            rankedResultCount: showsRankedResults ? results.count : nil
        )
    }

    /// A default name for a search: its subject, the same name the results
    /// heading shows (1ax: "seeded from the search subject", which the sheet's
    /// own caption promises). That is the one tag when exactly one tag field holds
    /// exactly one name, else the query. It used to take the query first and then
    /// the *first* of several fandoms, naming a two-fandom search after one of them.
    static func defaultSavedSearchName(for filters: AO3SearchFilters) -> String {
        let subject = filters.searchSubject.text
        return subject == AO3SearchFilters.searchResultsFallback ? "Saved Search" : subject
    }

    /// Computes the membership origin for the search results currently on screen.
    static func queueOrigin(
        filters: AO3SearchFilters,
        activeSavedSearch: ActiveSavedSearch?,
        savedSearches: [SavedSearch]
    ) -> ReadingQueueMembershipOrigin? {
        if let activeSavedSearch, activeSavedSearch.filters == filters {
            return ReadingQueueMembershipOrigin(
                kind: .search,
                searchID: activeSavedSearch.id,
                label: activeSavedSearch.name
            )
        }
        if let matching = savedSearches.first(where: { $0.filters == filters }) {
            return ReadingQueueMembershipOrigin(
                kind: .search,
                searchID: matching.id,
                label: matching.name
            )
        }
        guard filters.isSearchable else { return nil }
        let subject = filters.searchSubject
        let label: String = if subject.text != AO3SearchFilters.searchResultsFallback {
            subject.field == nil ? "“\(subject.text)”" : subject.text
        } else {
            filters.summaryLabels().first?.text ?? "Search"
        }
        return ReadingQueueMembershipOrigin(kind: .search, searchID: nil, label: label)
    }

}

/// What closing the filter panel without Apply puts back: the filters of the results on
/// screen or, during a search's first load, of the request on its way. The typed query is
/// not the panel's, and stays. In Browse there is no search to go back to, so the panel's
/// edits stand: nil.
enum SearchPanelClose {
    static func restored(
        live: AO3SearchFilters, loaded: AO3SearchFilters?, requested: AO3SearchFilters?,
        isIdle: Bool
    ) -> AO3SearchFilters? {
        guard !isIdle, var restored = loaded ?? requested else { return nil }
        restored.query = live.query
        return restored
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

/// Pure rules separating the docked Duo Filters draft from the applied search on screen:
/// panel edits stay in `draft` until Show Works commits them, while results, pagination,
/// refresh and results-toolbar Save remain bound to `applied`.
enum SearchDockedFilterDraft {
    static func syncedDraft(_ draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var updated = draft
        updated.query = query
        return updated
    }

    static func committed(draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var committed = draft
        committed.query = query
        return committed
    }

    static func resetDraft(query: String) -> AO3SearchFilters {
        AO3SearchFilters(query: query)
    }

    /// Result filter chips open `.searchFilters` when Filters is presented on demand,
    /// but never claim router panel ownership in the Duo's docked layout
    /// (which would leave `AppRouter.openAO3Link` waiting for a dismissal).
    static func shouldOpenRouterPanel(isFiltersDocked: Bool) -> Bool {
        !isFiltersDocked
    }
}
