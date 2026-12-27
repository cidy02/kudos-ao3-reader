import Foundation
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// Compact search-results chrome (T-683). These call the same helpers SearchView's
/// bar, menu, chips and Clear call.
@MainActor
struct SearchResultsChromeTests {
    @Test func phoneResultsHideTheTabBarUntilTheReaderLeaves() {
        let onResults = SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, showsAO3Results: true
        )
        #expect(onResults)
        // A pushed work keeps the compact row. Only the tab bar notices the path.
        #expect(SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, showsAO3Results: true
        ))
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: onResults, pathIsEmpty: true,
            isSelectingLocal: false, isSelectingRemote: false
        ))
        #expect(!SearchResultsChrome.hidesTabBar(
            showsCompactResults: onResults, pathIsEmpty: false,
            isSelectingLocal: false, isSelectingRemote: false
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: false, showsAO3Results: false
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: false, isFiltersDocked: false, showsAO3Results: true
        ))
        #expect(!SearchResultsChrome.usesCompactTop(
            isPhone: true, isFiltersDocked: true, showsAO3Results: true
        ))
        #expect(!SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, pathIsEmpty: true,
            isSelectingLocal: false, isSelectingRemote: false
        ))
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, pathIsEmpty: true,
            isSelectingLocal: true, isSelectingRemote: false
        ))
        #expect(SearchResultsChrome.hidesTabBar(
            showsCompactResults: false, pathIsEmpty: true,
            isSelectingLocal: false, isSelectingRemote: true
        ))
    }

    @Test func clearKeepsTheTitledSubjectAndDropsTheRest() {
        var typed = AO3SearchFilters(query: "rain")
        typed.completion = .complete
        typed.sort = .kudos
        let keptWords = SearchResultsChrome.clearedFilters(keepingSubjectOf: typed)
        #expect(keptWords.query == "rain")
        #expect(keptWords.completion == .any)
        #expect(keptWords.sort == .relevance)
        #expect(!SearchResultsChrome.showsClear(keptWords))

        var tag = AO3SearchFilters()
        tag.additionalTags = "Time Travel"
        #expect(!SearchResultsChrome.showsClear(tag))
        tag.completion = .complete
        tag.sort = .kudos
        #expect(SearchResultsChrome.chips(for: tag).map(\.text) == ["Complete"])
        #expect(SearchResultsChrome.showsClear(tag))
        let keptTag = SearchResultsChrome.clearedFilters(keepingSubjectOf: tag)
        #expect(keptTag.additionalTags == "Time Travel")
        #expect(keptTag.completion == .any)
        #expect(keptTag.sort == .relevance)
        #expect(SearchResultsChrome.chips(for: keptTag).isEmpty)

        #expect(SearchResultsChrome.barTitle(subject: "rain", query: "rain") == "“rain”")
        #expect(SearchResultsChrome.ao3SectionTitle(
            showsCompactResults: true, hasLibrarySections: true
        ) == "On AO3")
        #expect(SearchResultsChrome.ao3SectionTitle(
            showsCompactResults: false, hasLibrarySections: true
        ) == nil)
        #expect(!SearchResultsChrome.filterButtonIsActive(count: 0))
        #expect(SearchResultsChrome.filterButtonIsActive(count: 1))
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
                pathIsEmpty: true,
                isSelectingLocal: search.isSelectingLocal,
                isSelectingRemote: search.bulkSelection.isSelecting
            ))
            #expect(!search.showsClearFilters)
            #expect(search.resultsFilterBadgeCount == 0)
            #expect(!search.resultsFilterButtonIsActive)
            #expect(search.compactResultsHeading.title == SearchResultsChrome.barTitle(
                subject: search.heroSummary?.subject ?? search.filters.searchSubject.text,
                query: search.filters.query
            ))
            #expect(search.compactAO3SectionTitle == SearchResultsChrome.ao3SectionTitle(
                showsCompactResults: search.showsCompactResultsChrome,
                hasLibrarySections: search.hasLibrarySections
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

    @Test func chipsFollowTheFiltersAndClearKeepsTheSubject() async throws {
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task in
            await task.value
            var edited = search.filters
            edited.query = "rain"
            edited.completion = .complete
            edited.sort = .kudos
            search.filters = edited

            #expect(search.resultFilterChips.map(\.text) == ["Complete"])
            #expect(search.showsClearFilters)
            #expect(search.resultsFilterBadgeCount == SearchFilterBadge.count(for: search.filters))
            #expect(search.resultsFilterButtonIsActive)

            search.clearFiltersKeepingSubject()
            #expect(search.filters.additionalTags == "Time Travel")
            #expect(search.filters.query.isEmpty)
            #expect(search.filters.completion == .any)
            #expect(search.filters.sort == .relevance)
            #expect(search.resultFilterChips.isEmpty)
            #expect(!search.showsClearFilters)
        }
    }

    @Test func longPressClearStillDropsTheTagAndKeepsTheTypedWords() async throws {
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task in
            await task.value
            var edited = search.filters
            edited.query = "rain"
            search.filters = edited
            search.clearAllFilters()
            #expect(search.filters.query == "rain")
            #expect(search.filters.additionalTags.isEmpty)
        }
    }

    @Test func aPushLeavesTheResultsWhereTheyWere() async throws {
        let works = (1 ... 40).map {
            AO3WorkSummary.subscription(id: $0, title: "Work \($0)", authors: [])
        }
        let longPage = AO3SearchPage(
            works: works, currentPage: 1, totalPages: 1,
            summary: .init(total: 40, scope: nil, range: 1 ... 20)
        )
        try await withSearch(fetch: { _, _, _ in longPage }) { search, _, task in
            await task.value
            let window = try #require(UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow })
            window.layoutIfNeeded()
            let list = try #require(resultsList(in: window), "Results list did not scroll")
            list.setContentOffset(CGPoint(x: 0, y: list.contentOffset.y + 180), animated: false)
            window.layoutIfNeeded()
            let before = list.contentOffset.y
            try #require(before > 40)

            search.probeResultsPath()
            try await Task.sleep(for: .milliseconds(50))
            #expect(search.showsCompactResultsChrome)
            #expect(!search.hidesSearchTabBar)
            search.probeResultsPath()
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            let after = try #require(resultsList(in: window))
            #expect(after.contentOffset.y == before)
            #expect(search.hidesSearchTabBar)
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

    private func resultsList(in window: UIWindow) -> UIScrollView? {
        scrollViews(in: window)
            .filter { $0.contentSize.height > $0.bounds.height + 40 && $0.bounds.height > 100 }
            .max { $0.contentSize.height < $1.contentSize.height }
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        if let scroll = view as? UIScrollView { found.append(scroll) }
        for subview in view.subviews {
            found.append(contentsOf: scrollViews(in: subview))
        }
        return found
    }
}
#endif
