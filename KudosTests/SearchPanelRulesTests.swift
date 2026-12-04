import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// The Search tab's filter panel and results screen (wave-3 audit, search-filters:
/// 1au.2, 1k.7, 1k.4, 1ax.2).
@MainActor
struct SearchPanelRulesTests {
    /// Try Again after a failed page tap retries that page, not page 1.
    @Test func retryKeepsTheReaderOnTheirPage() {
        #expect(SearchRetry.page(requested: 5, current: 4, hasResults: true) == 5)
        #expect(SearchRetry.page(requested: nil, current: 4, hasResults: true) == 4)
        // The first load failed: nothing to stay on, so search again from the top.
        #expect(SearchRetry.page(requested: 5, current: 1, hasResults: false) == nil)
    }

    /// Closing the filter panel without Apply drops its edits for the search on screen, or
    /// on its way; in Browse, after Back, there is no search and the edits stand. A search
    /// abandoned during its first load used to come back there (review A32-12).
    @Test func aClosedPanelPutsBackTheSearchOnScreenAndNothingInBrowse() {
        var abandoned = AO3SearchFilters()
        abandoned.fandom = "Fandom A"
        abandoned.completion = .complete
        var edited = AO3SearchFilters(query: "typed since")
        edited.rating = .teen

        var back = abandoned
        back.query = "typed since"
        // Results on screen, and a first search still loading: the edits go, the query stays.
        #expect(SearchPanelClose.restored(live: edited, loaded: abandoned, requested: nil, isIdle: false) == back)
        #expect(SearchPanelClose.restored(live: edited, loaded: nil, requested: abandoned, isIdle: false) == back)
        // Browse: whatever an abandoned search left behind, the edits stand.
        #expect(SearchPanelClose.restored(live: edited, loaded: nil, requested: abandoned, isIdle: true) == nil)
        #expect(SearchPanelClose.restored(live: edited, loaded: nil, requested: nil, isIdle: false) == nil)
    }

    /// The toolbar badge counts what the hero's Filters cell counts: every label
    /// but the subject (the heading names it) and the sort.
    @Test func filterBadgeMatchesTheHeroFiltersCell() {
        var filters = AO3SearchFilters()
        filters.fandom = "Fandom A"
        filters.rating = .teen
        filters.completion = .complete

        let heroCell = filters.summaryLabels(excluding: filters.searchSubject.text)
            .filter { !$0.text.hasPrefix("Sort: ") }
            .count
        #expect(SearchFilterBadge.count(for: filters) == heroCell)
        #expect(SearchFilterBadge.count(for: filters) == 2)
        #expect(SearchFilterBadge.count(for: AO3SearchFilters()) == 0)
    }

    @Test func fandomFilterBadgeExcludesFixedFandomsAndCountsExtraFilters() {
        var singleFandom = AO3SearchFilters()
        singleFandom.fandom = "Star Wars - All Media Types"
        singleFandom.sort = .dateUpdated
        #expect(SearchFilterBadge.count(for: singleFandom, excludingFandoms: ["Star Wars - All Media Types"]) == 0)

        singleFandom.relationships = "Leia Organa/Han Solo"
        singleFandom.completion = .complete
        #expect(SearchFilterBadge.count(for: singleFandom, excludingFandoms: ["Star Wars - All Media Types"]) == 2)

        // A character sharing the fandom's exact name is still an active filter.
        var sameNamedCharacter = AO3SearchFilters()
        sameNamedCharacter.fandom = "Sherlock Holmes"
        sameNamedCharacter.characters = "Sherlock Holmes"
        #expect(SearchFilterBadge.count(for: sameNamedCharacter, excludingFandoms: ["Sherlock Holmes"]) == 1)

        // A fandom family seeds all sibling fandoms into baseline; none count as extra filters.
        var family = AO3SearchFilters()
        family.fandom = "Doctor Who, Doctor Who (2005)"
        family.sort = .kudos
        #expect(SearchFilterBadge.count(for: family, excludingFandoms: ["Doctor Who", "Doctor Who (2005)"]) == 0)
        family.language = AO3SearchFilters.Language(id: "en")
        #expect(SearchFilterBadge.count(for: family, excludingFandoms: ["Doctor Who", "Doctor Who (2005)"]) == 1)
    }

    @Test func tagWorksFilterBadgeCountsEveryExplicitNonSortFilter() {
        // The URL carries the page's tag. An explicit filter with the same text still counts.
        var tagFilters = AO3SearchFilters()
        tagFilters.sort = .dateUpdated
        #expect(SearchFilterBadge.count(forTagWorks: tagFilters) == 0)
        tagFilters.additionalTags = "Slow Burn"
        #expect(SearchFilterBadge.count(forTagWorks: tagFilters) == 1)
        tagFilters.excludedAdditionalTags = "Hurt/Comfort"
        tagFilters.completion = .complete
        #expect(SearchFilterBadge.count(forTagWorks: tagFilters) == 3)
        tagFilters.query = "  "
        #expect(SearchFilterBadge.count(forTagWorks: tagFilters) == 3)
        tagFilters.query = "road trip"
        #expect(SearchFilterBadge.count(forTagWorks: tagFilters) == 4)
    }

    /// Named from the search subject, as the sheet's caption says: never the first
    /// of several fandoms.
    @Test func savedSearchNameIsTheSubject() {
        var twoFields = AO3SearchFilters()
        twoFields.fandom = "Fandom A, Fandom B"
        twoFields.characters = "Character C"
        #expect(SearchView.defaultSavedSearchName(for: twoFields) == "Saved Search")
        twoFields.query = "enemies to lovers"
        #expect(SearchView.defaultSavedSearchName(for: twoFields) == "enemies to lovers")

        var oneCharacter = AO3SearchFilters()
        oneCharacter.characters = "Character C"
        #expect(SearchView.defaultSavedSearchName(for: oneCharacter) == "Character C")

        var oneFandomAndQuery = AO3SearchFilters()
        oneFandomAndQuery.fandom = "Fandom A"
        oneFandomAndQuery.query = "slow burn"
        #expect(SearchView.defaultSavedSearchName(for: oneFandomAndQuery) == "Fandom A")
    }

    /// Docked filter edits stay in the draft until Show Works commits them, so results
    /// summaries, pagination, and Show Works counts reflect the applied query.
    @Test func dockedDraftEditsStayIsolatedUntilShowWorks() {
        var applied = AO3SearchFilters(query: "lighthouse")
        applied.completion = .complete

        var draft = applied
        draft.rating = .mature

        // Draft diverged from applied: Show Works drops the stale count; applied is untouched.
        #expect(AO3FilterPanel.resultsButtonTitle(
            mode: .search, filters: applied, referenceFilters: applied, totalWorks: 42, refineCount: 0
        ) == "Show 42 Works")
        #expect(AO3FilterPanel.resultsButtonTitle(
            mode: .search, filters: draft, referenceFilters: applied, totalWorks: 42, refineCount: 0
        ) == "Show Works")

        // Typing a new query syncs into the draft without discarding unapplied facets.
        let synced = SearchDockedFilterDraft.syncedDraft(draft, query: "sherlock")
        #expect(synced.query == "sherlock")
        #expect(synced.rating == .mature)
        #expect(applied.rating == .any)

        // Show Works commits the draft with the live search-bar query.
        let committed = SearchDockedFilterDraft.committed(draft: draft, query: "sherlock")
        #expect(committed.query == "sherlock")
        #expect(committed.rating == .mature)
        #expect(committed.completion == .complete)

        // Reset in docked mode clears facets in the draft while keeping the query.
        let reset = SearchDockedFilterDraft.resetDraft(query: "sherlock")
        #expect(reset.query == "sherlock")
        #expect(!reset.hasActiveFilters)
    }

    /// Tapping a result filter chip while Filters is docked never claims `.searchFilters`
    /// on the router, so an AO3 link submitted right after opens immediately rather than
    /// waiting for a dismissal callback that never comes.
    @Test func dockedFilterChipNeverStrandsAO3LinkInRouter() throws {
        #expect(!SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: true))
        #expect(SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: false))

        let workURL = try #require(URL(string: "https://archiveofourown.org/works/12345"))
        let router = AppRouter()
        router.selection = .search
        if SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: true) {
            router.panel = .searchFilters
        }
        router.openAO3Link(workURL)
        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 12345)

        // If stale `.searchFilters` ownership was held before entering docked mode,
        // clearing it and invoking `panelDidDismiss()` delivers any queued link.
        let staleRouter = AppRouter()
        staleRouter.selection = .search
        staleRouter.panel = .searchFilters
        staleRouter.openAO3Link(workURL)
        #expect(!staleRouter.isPresentingLinkedWork)
        staleRouter.panel = .none
        staleRouter.panelDidDismiss()
        #expect(staleRouter.isPresentingLinkedWork)
        #expect(staleRouter.pendingWorkLink?.id == 12345)
    }
}

#if os(iOS) && DEBUG
@MainActor
@Suite(.serialized)
struct SearchPanelResetTests {
    private let response = AO3SearchPage(
        works: [.subscription(id: 1, title: "Time travel result", authors: [])],
        currentPage: 1, totalPages: 1, summary: .init(total: 1, scope: nil, range: nil)
    )

    @Test func dockedResetClearsTagResultsAndReturnsToBrowse() async throws {
        try await withSearch(docked: true, fetch: { _, _, _ in response }) { search, _, task in
            await task.value
            let panel = search.filterPanel
            try #require(panel.canReset)
            try #require(search.phase == .loaded && !search.results.isEmpty)
            try #require(panel.appliedFilters?.additionalTags == "Time Travel")
            try #require(search.requestedFilters?.additionalTags == "Time Travel")

            panel.onReset()

            expectBrowseAfterReset(search)
            #expect(!search.filterPanel.canReset)
        }
    }

    @Test(arguments: [true, false])
    func resetWithTypedQueryKeepsResultsAndRespectsPanelMode(docked: Bool) async throws {
        try await withSearch(docked: docked, fetch: { _, _, _ in response }) { search, router, task in
            await task.value
            let previous = try #require(search.filterPanel.appliedFilters)

            // Drill into a second tag to put the first search in Back's history.
            let tag = "Slow Burn"
            router.searchAO3(.freeform, tag)
            for _ in 0..<150 where search.requestedFilters?.additionalTags != tag {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(search.requestedFilters?.additionalTags == tag)
            await search.loadTask?.value

            search.filters.query = "lighthouse"
            search.runSearch()
            await search.loadTask?.value
            if !docked { router.panel = .searchFilters }
            let panel = search.filterPanel
            let applied = search.filters
            let results = search.results
            try #require(panel.canReset && panel.appliedFilters == applied)
            try #require(applied.query == "lighthouse" && applied.additionalTags == tag)
            try #require(search.phase == .loaded && !results.isEmpty)
            try #require(search.rankTop100Pages[response.currentPage]?.works == results)

            panel.onReset()

            let queryOnly = AO3SearchFilters(query: "lighthouse")
            #expect(search.filterPanel.filters == queryOnly)
            #expect(!search.filterPanel.canReset)
            #expect(search.phase == .loaded && search.results == results)
            #expect(search.filterPanel.appliedFilters == applied && search.requestedFilters == applied)
            if docked {
                #expect(search.filters == applied)
                #expect(search.rankTop100Pages[response.currentPage]?.works == results)
                search.goBack()
                #expect(search.phase == .loaded && search.filterPanel.appliedFilters == previous)
            } else {
                #expect(search.filters == queryOnly && router.panel == .searchFilters)
                #expect(search.rankTop100Pages.isEmpty)
                router.panel = .none
                search.goBack()
                expectBrowseAfterReset(search)
            }
        }
    }

    @Test(arguments: [true, false])
    func resetDuringFetchStaysInBrowseAfterThePageArrives(docked: Bool) async throws {
        let fetch = SearchLoadGate()
        defer { fetch.release() }
        try await withSearch(docked: docked, fetch: { _, _, _ in
            // A response can still arrive after cancellation.
            await fetch.pause()
            return response
        }) { search, router, task in
            try await fetch.waitUntilPaused()
            if !docked { router.panel = .searchFilters }
            let panel = search.filterPanel
            try #require(panel.canReset && search.phase == .loading)
            try #require(search.requestedFilters?.additionalTags == "Time Travel")

            panel.onReset()

            #expect(task.isCancelled)
            #expect(router.panel == .none)
            expectBrowseAfterReset(search)
            fetch.release()
            await task.value
            expectBrowseAfterReset(search)
        }
    }

    @Test func resetWhileRememberingThePageCannotRestoreLoadedPhase() async throws {
        let cache = SearchLoadGate()
        defer { cache.release() }
        try await withSearch(docked: true, fetch: { _, _, _ in response }, remember: { _, _ in
            await cache.pause()
        }) { search, _, task in
            try await cache.waitUntilPaused()
            let panel = search.filterPanel
            try #require(panel.canReset && search.phase == .loading)
            try #require(panel.appliedFilters != nil && !search.results.isEmpty)

            panel.onReset()

            expectBrowseAfterReset(search)
            cache.release()
            await task.value
            expectBrowseAfterReset(search)
        }
    }

    private func expectBrowseAfterReset(_ search: SearchView) {
        #expect(!search.filters.isSearchable)
        #expect(search.results.isEmpty)
        #expect(search.filterPanel.appliedFilters == nil)
        #expect(search.requestedFilters == nil)
        #expect(search.requestedPage == nil)
        #expect(SearchView.showsBrowse(phase: search.phase, query: search.localQuery))
    }

    private func withSearch(
        docked: Bool,
        fetch: @escaping SearchView.PageFetch,
        remember: @escaping @MainActor (AO3SearchPage, RankTop100PageRequest) async -> Void = { _, _ in },
        _ test: (SearchView, AppRouter, Task<Void, Never>) async throws -> Void
    ) async throws {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let router = AppRouter()
        router.searchAO3(.freeform, "Time Travel")
        var regions = ReaderHostRegions(verticalBar: .right)
        regions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        let layout = docked ? DuoLayoutSignal(regions: regions, width: 951) : DuoLayoutSignal()
        var mounted: SearchView?
        var search = SearchView()
        search.fetchSearchPage = fetch
        search.rememberSearchPage = remember
        search.didMountForTests = { mounted = $0 }
        let root = search
            .environment(router)
            .environment(AO3AuthService())
            .environment(ThemeManager())
            .environment(PrivacyGate())
            .environment(DownloadQueue())
            .environment(ActionToastCenter())
            .environment(\.duoLayout, layout)
            .modelContainer(container)
        let host = try SweepWindow(root: AnyView(root))
        defer {
            host.close()
            mounted = nil
        }
        for _ in 0..<150 where mounted?.loadTask == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let screen = try #require(mounted, "Search did not mount")
        try #require(screen.isFiltersDocked == docked)
        let task = try #require(screen.loadTask, "Search did not start the tag request")
        try await test(screen, router, task)
    }
}

@MainActor
private final class SearchLoadGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func pause() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func waitUntilPaused() async throws {
        for _ in 0..<150 where waiter == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(waiter != nil, "The Search load did not reach the expected suspension point")
    }

    func release() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }
}
#endif
