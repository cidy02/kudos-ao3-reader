import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// Compact search-results chrome (T-683). These call the same helpers SearchView's
/// bar, menu, chips and Clear call.
@MainActor
struct SearchResultsChromeTests {
    @Test func phoneResultsHideTheTabBarUntilTheReaderLeaves() {
        let onResults = SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, pathIsEmpty: true, showsAO3Results: true
        )
        #expect(onResults)
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: onResults, isSelectingLocal: false, isSelectingRemote: false
        ))
        // Idle Browse, a pushed work, iPad, and docked Duo filters keep the bar.
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, pathIsEmpty: true, showsAO3Results: false
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, pathIsEmpty: false, showsAO3Results: true
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: false, isFiltersDocked: false, pathIsEmpty: true, showsAO3Results: true
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: true, pathIsEmpty: true, showsAO3Results: true
        ))
        #expect(!SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, isSelectingLocal: false, isSelectingRemote: false
        ))
        // Selecting still hides it, including on iPad where results are not compact.
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, isSelectingLocal: true, isSelectingRemote: false
        ))
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, isSelectingLocal: false, isSelectingRemote: true
        ))
    }

    @Test func chipsAreTheActiveFiltersWithoutTheSubjectOrTheSort() {
        var filters = AO3SearchFilters(query: "rain")
        filters.fandom = "Naruto"
        filters.completion = .complete
        filters.sort = .kudos

        #expect(SearchResultsChrome.chips(for: filters).map(\.text) == ["Complete"])
        #expect(SearchResultsChrome.showsClear(filters))

        let cleared = SearchResultsChrome.clearedFilters(keepingQueryOf: filters)
        #expect(cleared.query == "rain")
        #expect(cleared.fandom.isEmpty)
        #expect(cleared.completion == .any)
        #expect(cleared.sort == .relevance)
        #expect(!SearchResultsChrome.showsClear(cleared))
        #expect(SearchResultsChrome.chips(for: cleared).isEmpty)
    }

    @Test func barCountAndMenuTitles() {
        #expect(SearchResultsChrome.barCount(total: 40, range: 1 ... 20, rankedCount: nil) == "1–20 of 40 works")
        #expect(SearchResultsChrome.barCount(total: 1, range: 1 ... 1, rankedCount: nil) == "1–1 of 1 work")
        #expect(SearchResultsChrome.barCount(total: 40, range: 1 ... 20, rankedCount: 5) == "1–5 of 40 works")
        #expect(SearchResultsChrome.barCount(total: nil, range: nil, rankedCount: nil) == nil)
        #expect(SearchResultsChrome.spokenTitle("Naruto", count: "1–20 of 40 works")
            == "Naruto, 1 to 20 of 40 works")
        #expect(SearchResultsChrome.insightsTitle(hasFacets: true) == "Insights")
        #expect(SearchResultsChrome.insightsTitle(hasFacets: false) == nil)
        #expect(SearchResultsChrome.saveSearchMenuTitle(usesCompactTop: true) == "Save Search")
        #expect(SearchResultsChrome.saveSearchMenuTitle(usesCompactTop: false) == nil)
    }
}

#if os(iOS) && DEBUG
@MainActor
@Suite(.serialized)
struct SearchResultsChromeHostTests {
    private let facets = AO3SearchFacets(
        relationships: [AO3FacetEntry(name: "A/B", count: 3, id: 9)]
    )

    private var page: AO3SearchPage {
        AO3SearchPage(
            works: [.subscription(id: 1, title: "Time travel result", authors: [])],
            currentPage: 1,
            totalPages: 2,
            summary: .init(total: 40, scope: nil, range: 1 ... 20),
            facets: facets
        )
    }

    @Test func resultsHideTheTabBarAndLeavingBringsItBack() async throws {
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task in
            await task.value
            try #require(search.phase == .loaded)
            #expect(search.hidesSearchTabBar == SearchResultsChrome.hidesTabBar(
                showsCompactResults: search.showsCompactResultsChrome,
                isSelectingLocal: search.isSelectingLocal,
                isSelectingRemote: search.bulkSelection.isSelecting
            ))
            #expect(search.compactResultsHeading.title == "Time Travel")
            #expect(search.compactResultsHeading.count == "1–20 of 40 works")
            #expect(search.compactResultsHeading.spoken == "Time Travel, 1 to 20 of 40 works")
            #expect(search.saveSearchMenuTitle == SearchResultsChrome.saveSearchMenuTitle(
                usesCompactTop: search.showsCompactResultsChrome
            ))

            search.bulkSelection.isSelecting = true
            #expect(search.hidesSearchTabBar)
            search.bulkSelection.isSelecting = false
            search.isSelectingLocal = true
            #expect(search.hidesSearchTabBar)
            search.isSelectingLocal = false

            search.goBack()
            #expect(search.phase == .idle)
            #expect(!search.showsCompactResultsChrome)
            #expect(!search.hidesSearchTabBar)
        }
    }

    @Test func chipsFollowTheFiltersAndClearKeepsTheQuery() async throws {
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task in
            await task.value
            var edited = search.filters
            edited.query = "rain"
            edited.completion = .complete
            search.filters = edited

            #expect(search.resultFilterChips.map(\.text) == ["Complete"])
            #expect(search.showsClearFilters)

            search.clearAllFilters()
            #expect(search.filters.query == "rain")
            #expect(search.filters.additionalTags.isEmpty)
            #expect(search.filters.completion == .any)
            #expect(search.filters.sort == .relevance)
            #expect(search.resultFilterChips.isEmpty)
            #expect(!search.showsClearFilters)
        }
    }

    @Test func insightsComeFromTheLoadedPageAndBackRestoresThem() async throws {
        try await withSearch(fetch: { filters, _, _ in
            filters.characters == "Harry"
                ? AO3SearchPage(
                    works: [.subscription(id: 2, title: "Harry result", authors: [])],
                    currentPage: 1, totalPages: 1,
                    summary: .init(total: 1, scope: nil, range: nil)
                )
                : page
        }) { search, router, task in
            await task.value
            #expect(search.insightsMenuTitle == "Insights")

            router.searchAO3(.character, "Harry")
            for _ in 0 ..< 200 where search.filters.characters != "Harry" || search.phase != .loaded {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(search.filters.characters == "Harry")
            try #require(search.phase == .loaded)
            #expect(search.insightsMenuTitle == nil)

            search.goBack()
            #expect(search.filters.additionalTags == "Time Travel")
            #expect(search.insightsMenuTitle == "Insights")
        }
    }

    @Test func anInsightChipBecomesThatIncludeFilter() async throws {
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task in
            await task.value
            search.addInsightFilter(AO3FacetEntry(name: "A/B", count: 3, id: 9), .relationships)
            #expect(search.filters.relationships == "A/B")
            #expect(search.filters.additionalTags == "Time Travel")
        }
    }

    private func withSearch(
        fetch: @escaping SearchView.PageFetch,
        _ test: (SearchView, AppRouter, Task<Void, Never>) async throws -> Void
    ) async throws {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let router = AppRouter()
        router.searchAO3(.freeform, "Time Travel")
        var mounted: SearchView?
        var search = SearchView()
        search.fetchSearchPage = fetch
        search.didMountForTests = { mounted = $0 }
        let root = search
            .environment(router)
            .environment(AO3AuthService())
            .environment(ThemeManager())
            .environment(PrivacyGate())
            .environment(DownloadQueue())
            .environment(ActionToastCenter())
            .modelContainer(container)
        let host = try SweepWindow(root: AnyView(root))
        defer {
            host.close()
            mounted = nil
        }
        for _ in 0 ..< 150 where mounted?.loadTask == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let screen = try #require(mounted, "Search did not mount")
        let task = try #require(screen.loadTask, "Search did not start the tag request")
        try await test(screen, router, task)
    }
}
#endif
