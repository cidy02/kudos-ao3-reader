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
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task, _, _ in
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
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task, _, _ in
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
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task, _, _ in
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
        try await withSearch(fetch: { _, _, _ in longPage }) { search, _, task, _, _ in
            await task.value
            let window = try #require(keyWindow())
            window.layoutIfNeeded()
            let list = try #require(resultsList(in: window), "Results list did not scroll")
            // The bars above the list make its resting offset negative.
            let start = list.contentOffset.y
            list.setContentOffset(CGPoint(x: 0, y: start + 180), animated: false)
            window.layoutIfNeeded()
            let before = list.contentOffset.y
            try #require(abs(before - start - 180) < 1)

            // A destination Search already has, and one that asks AO3 for nothing.
            search.path.append(WorkCollection(name: "Pushed"))
            try await settle { navigationDepth(in: window) == 2 }
            try #require(navigationDepth(in: window) == 2, "The collection page was not pushed")
            #expect(search.showsCompactResultsChrome)
            #expect(!search.hidesSearchTabBar)

            search.path = NavigationPath()
            try await settle { navigationDepth(in: window) == 1 }
            try await settle()
            window.layoutIfNeeded()
            let after = try #require(resultsList(in: window))
            #expect(after === list, "The push rebuilt the results list")
            #expect(after.contentOffset.y == before)
            #expect(search.hidesSearchTabBar)
        }
    }

    /// The open Duo keeps the in-list heading, also while a page is pushed or works are
    /// being selected: both hide the docked pane.
    @Test func theOpenDuoNeverTakesTheCompactTop() async throws {
        try await withSearch(layout: openDuo, fetch: { _, _, _ in page }) { search, _, task, _, _ in
            await task.value
            try #require(search.isFiltersDocked)
            #expect(!search.showsCompactResultsChrome)

            search.path.append(WorkCollection(name: "Pushed"))
            #expect(!search.isFiltersDocked)
            #expect(!search.showsCompactResultsChrome)
            search.path = NavigationPath()

            search.bulkSelection.isSelecting = true
            #expect(!search.isFiltersDocked)
            #expect(!search.showsCompactResultsChrome)
        }
    }

    /// Changing the page keeps the works on screen. With library matches above them the
    /// first load's "On AO3" and placeholder rows must not come back over them.
    @Test func changingThePageAddsNoPlaceholdersOverTheResults() async throws {
        let gate = PageGate()
        try await withSearch(seed: { $0.insert(WorkCollection(name: "rain")) }, fetch: { _, number, _ in
            if number == 2 { await gate.pause() }
            return page
        }) { search, _, task, _, _ in
            await task.value
            var typed = AO3SearchFilters(query: "rain")
            typed.completion = .complete
            search.filters = typed
            search.clearFiltersKeepingSubject()
            try #require(search.hasLibrarySections)
            #expect(search.phase == .loading && search.results.isEmpty)
            #expect(search.showsAO3LoadingSection)
            await search.loadTask?.value
            try #require(search.phase == .loaded)

            search.retryFailedPage() // Asks for the page after this one.
            try #require(search.phase == .loading && !search.results.isEmpty)
            #expect(!search.showsAO3LoadingSection)
            #expect(search.compactAO3SectionTitle == "On AO3")
            gate.release()
            await search.loadTask?.value
        }
    }

    // MARK: The empty bar

    /// `searchResultsTopBar` is on every Search screen. With nothing in it, a list under it
    /// starts exactly where the same list without it does.
    @Test func anEmptyTopBarTakesNoRoom() async throws {
        let shown = false
        let bare = try await topInset { $0 }
        let empty = try await topInset { list in
            list.searchResultsTopBar { if shown { Text("Bar") } }
        }
        let filled = try await topInset { list in
            list.searchResultsTopBar { Text("Bar").frame(height: 48) }
        }
        #expect(empty == bare)
        #expect(filled == bare + 48)
    }

    /// Search's own first screen and the docked results: nothing between the navigation
    /// bar (and the docked field) and the list.
    @Test(arguments: [false, true])
    func searchWithoutTheCompactTopHasNoExtraInset(docked: Bool) async throws {
        try await withSearch(
            layout: docked ? openDuo : DuoLayoutSignal(),
            seed: { $0.insert(SavedSearch(name: "Rain", filters: AO3SearchFilters(query: "rain"))) },
            fetch: { _, _, _ in page }
        ) { search, _, task, _, _ in
            await task.value
            if !docked { search.goBack() }
            try #require(!search.showsCompactResultsChrome)
            try await settle()
            let window = try #require(keyWindow())
            window.layoutIfNeeded()
            let list = try #require(scrollViews(in: window).filter {
                $0.bounds.height > 100 && $0.contentSize.height > 0
            }.min { windowFrame(of: $0).minX < windowFrame(of: $1).minX })
            var barsEnd = windowFrame(of: try #require(navigationController(in: window)?.navigationBar)).maxY
            if docked {
                // 44pt of glass around the field and 8pt below it.
                barsEnd = windowFrame(of: try #require(textField(in: window))).midY + 22 + 8
            }
            let listStart = windowFrame(of: list).minY + list.adjustedContentInset.top
            #expect(abs(listStart - barsEnd) < 1, "The list starts at \(listStart), the bars end at \(barsEnd)")
        }
    }

    // MARK: Tap areas

    /// Sort, a chip and Clear are drawn 30 to 32pt high. Each takes a tap 5pt above and
    /// below what it draws, on the row that fits and on the one that scrolls.
    ///
    /// Sort is the one that can miss. iOS 27 gives a SwiftUI button near misses too, so the
    /// chip and Clear pass here without their `layoutFreeHitTarget`.
    @Test(arguments: [1, 9])
    func everyPinnedControlTakesATallTap(chipCount: Int) async throws {
        var opened = 0
        var cleared = 0
        var saved = 0
        var below = 0
        let chips = (1 ... chipCount).map { AO3SearchFilters.SummaryLabel(text: "Filter \($0)", symbol: nil) }
        let row = VStack(spacing: 0) {
            SearchResultsControlRow(
                sort: .constant(.relevance), sortOptions: AO3SearchFilters.Sort.allCases,
                chips: chips, showsClear: true,
                onSaveSearch: { saved += 1 },
                onOpenFilters: { opened += 1 }, onClear: { cleared += 1 }
            )
            Color.clear.contentShape(Rectangle()).onTapGesture { below += 1 }
        }
        .padding(.top, 60)
        .environment(ThemeManager())
        let host = try SweepWindow(root: AnyView(row))
        defer { host.close() }
        try await settle()

        // The menu is a UIKit control, so the hit test itself says who gets the touch.
        let sort = try await frame(of: "Sort by: \(AO3SearchFilters.Sort.relevance.title)", in: host)
        let menu = try #require(host.window.hitTest(CGPoint(x: sort.midX, y: sort.midY), with: nil))
        try #require(menu !== host.window.hitTest(CGPoint(x: sort.midX, y: sort.midY + 80), with: nil))
        for offset in [-21.0, 21] {
            let hit = host.window.hitTest(CGPoint(x: sort.midX, y: sort.midY + offset), with: nil)
            // Not `hit === menu` in the macro: a failure would print the whole view graph.
            let isMenu = hit === menu
            #expect(isMenu, "Sort is not hit \(offset)pt from its middle")
        }

        let save = try await frame(of: "Save Search", in: host)
        for offset in [0.0, -21, 21] {
            let before = saved
            let sent = try await HostedTap.send(at: CGPoint(x: save.midX, y: save.midY + offset), in: host.window)
            #expect(saved == before + 1, "Save Search at \(offset): \(sent)")
        }

        let chip = try await frame(of: "Filter 1", in: host)
        for offset in [0.0, -21, 21] {
            let before = opened
            let point = CGPoint(x: chip.midX, y: chip.midY + offset)
            let sent = try await HostedTap.send(at: point, in: host.window)
            #expect(opened == before + 1, "Chip at \(offset): \(sent)")
        }

        if let scroll = scrollViews(in: host.window).first(where: { $0.contentSize.width > $0.bounds.width }) {
            scroll.setContentOffset(CGPoint(x: scroll.contentSize.width - scroll.bounds.width, y: 0), animated: false)
            try await settle()
        }
        let clear = try await frame(of: "Clear all filters", in: host)
        for offset in [0.0, -21, 21] {
            let before = cleared
            let point = CGPoint(x: clear.midX, y: clear.midY + offset)
            let sent = try await HostedTap.send(at: point, in: host.window)
            #expect(cleared == before + 1, "Clear at \(offset): \(sent)")
        }
        // What lies under the row keeps its own taps.
        let taps = opened + cleared
        try #require(below == 0)
        let sent = try await HostedTap.send(at: CGPoint(x: clear.midX, y: clear.midY + 40), in: host.window)
        #expect(below == 1, "Below the row: \(sent)")
        #expect(opened + cleared == taps, "A tap below the row reached it")
    }

    @Test func accessibilitySizeKeepsSortAndSaveReachable() async throws {
        var saved = 0
        let row = SearchResultsControlRow(
            sort: .constant(.relevance), sortOptions: AO3SearchFilters.Sort.allCases,
            chips: [], showsClear: false, onSaveSearch: { saved += 1 },
            onOpenFilters: {}, onClear: {}
        )
        .environment(ThemeManager())
        .environment(\.dynamicTypeSize, .accessibility5)
        let host = try SweepWindow(root: AnyView(row), size: CGSize(width: 320, height: 700))
        defer { host.close() }
        try await settle()
        let sort = try await frame(of: "Sort by: \(AO3SearchFilters.Sort.relevance.title)", in: host)
        let save = try await frame(of: "Save Search", in: host)
        #expect(host.bounds.contains(sort))
        #expect(host.bounds.contains(save))
        #expect(save.minY >= sort.minY)
        let sent = try await HostedTap.send(at: CGPoint(x: save.midX, y: save.midY), in: host.window)
        #expect(saved == 1, "Accessibility Save Search: \(sent)")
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
        }) { search, router, task, _, _ in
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
        try await withSearch(fetch: { _, _, _ in page }) { search, _, task, _, _ in
            await task.value
            search.addInsightFilter(AO3FacetEntry(name: "A/B", count: 3, id: 9), .relationships)
            #expect(search.filters.relationships == "A/B")
            #expect(search.filters.additionalTags == "Time Travel")
        }
    }

    @Test(arguments: [false, true])
    func saveSearchSitsBesideSortAndOpensOneSheet(docked: Bool) async throws {
        try await withSearch(
            layout: docked ? openDuo : DuoLayoutSignal(),
            size: docked ? CGSize(width: 951, height: 669) : nil,
            fetch: { _, _, _ in page }
        ) {
            search, _, task, host, menus in
            await task.value
            try await settle()
            #expect(search.showsCompactResultsChrome != docked)
            try #require(search.isFiltersDocked == docked)
            try #require(!search.results.isEmpty)
            let save: CGRect
            if docked {
                let surface = try await host.read(until: "Save Search", attempts: 12)
                let saves = (surface.buttons["Save Search"] ?? []).filter {
                    let frame = $0.accessibilityFrame
                    return !frame.isEmpty && host.window.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
                }
                try #require(saves.count == 1, "Expected one visible Save Search, found \(saves.count)")
                save = try #require(saves.first).accessibilityFrame
            } else {
                let surface = try await host.read(
                    until: "Sort by: \(AO3SearchFilters.Sort.relevance.title)", attempts: 12
                )
                let sort = try #require(surface.named["Sort by: \(AO3SearchFilters.Sort.relevance.title)"]?
                    .first?.accessibilityFrame, "Sort not found; accessibility names: \(surface.named.keys.sorted())")
                save = try #require(surface.named["Save Search"]?.first(where: {
                    let frame = $0.accessibilityFrame
                    return frame.minX >= sort.maxX && abs(frame.midY - sort.midY) < 10
                })?.accessibilityFrame)
                #expect(save.minX >= sort.maxX)
                #expect(abs(save.midY - sort.midY) < 10)
            }

            for _ in 0 ..< 12 where menus.items(of: "More") == nil {
                try await Task.sleep(for: .milliseconds(40))
            }
            let items = try #require(menus.items(of: "More"))
            menus.hosted = try #require(AnyView(_fromValue: items))
            let menuSurface = try await host.read(until: "Select", attempts: 12)
            let menuFrame = try #require(menus.frame)
            let menuSaves = (menuSurface.buttons["Save Search"] ?? []).filter {
                menuFrame.contains(CGPoint(x: $0.accessibilityFrame.midX, y: $0.accessibilityFrame.midY))
            }
            #expect(menuSaves.isEmpty)
            menus.hosted = nil
            try await settle()

            let tapped = try await HostedTap.send(at: CGPoint(x: save.midX, y: save.midY), in: host.window)
            let sheet = try await host.read(until: "Search name", attempts: 20, minimumSheetDepth: 1)
            #expect(sheet.sheetDepth == 1, "Save Search tap: \(tapped)")
            #expect(sheet.accessibility.contains("Search name"))
            if !docked { #expect(search.showingResultsSaveDialog) }
        }
    }

    /// Filters docked beside the results.
    private var openDuo: DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .right)
        regions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        return DuoLayoutSignal(regions: regions, width: 951)
    }

    private func withSearch(
        layout: DuoLayoutSignal = DuoLayoutSignal(),
        size: CGSize? = nil,
        seed: (ModelContext) -> Void = { _ in },
        fetch: @escaping SearchView.PageFetch,
        _ test: (SearchView, AppRouter, Task<Void, Never>, SweepWindow, SweepMenuItems) async throws -> Void
    ) async throws {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        seed(container.mainContext)
        try container.mainContext.save()
        let router = AppRouter()
        router.searchAO3(.freeform, "Time Travel")
        var mounted: SearchView?
        var search = SearchView()
        search.fetchSearchPage = fetch
        search.didMountForTests = { mounted = $0 }
        let menus = SweepMenuItems()
        let root = VStack(spacing: 0) {
            search.environment(\.observeToolbarMenu) { menus.observe($0) }
            SweepMenuShelf(menus: menus)
        }
            .environment(router)
            .environment(AO3AuthService())
            .environment(ThemeManager())
            .environment(PrivacyGate())
            .environment(DownloadQueue())
            .environment(ActionToastCenter())
            .environment(\.duoLayout, layout)
            .modelContainer(container)
        let host = try SweepWindow(root: AnyView(root), size: size)
        defer {
            host.close()
            mounted = nil
        }
        for _ in 0 ..< 150 where mounted?.loadTask == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let screen = try #require(mounted, "Search did not mount")
        let task = try #require(screen.loadTask, "Search did not start the tag request")
        try await test(screen, router, task, host, menus)
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    /// Gives SwiftUI half a second to commit, less once `done` holds.
    private func settle(until done: () -> Bool = { false }) async throws {
        for _ in 0 ..< 25 where !done() { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func topInset(@ViewBuilder _ bar: (AnyView) -> some View) async throws -> CGFloat {
        let list = AnyView(List(1 ..< 40, id: \.self) { Text("Row \($0)") })
        let host = try SweepWindow(root: AnyView(NavigationStack {
            bar(list).navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        }))
        defer { host.close() }
        try await settle()
        host.window.layoutIfNeeded()
        return try #require(resultsList(in: host.window)).adjustedContentInset.top
    }

    /// Where VoiceOver finds the control.
    private func frame(of label: String, in host: SweepWindow) async throws -> CGRect {
        let surface = try await host.read(until: label, attempts: 5)
        return try #require(surface.named[label]?.first?.accessibilityFrame, "\(label) is not on screen")
    }

    /// Not `convert(bounds)`: a scroll view's bounds move with its content.
    private func windowFrame(of view: UIView) -> CGRect {
        view.superview?.convert(view.frame, to: nil) ?? view.frame
    }

    private func navigationController(in window: UIWindow) -> UINavigationController? {
        var queue = [window.rootViewController].compactMap { $0 }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let navigation = next as? UINavigationController { return navigation }
            queue += next.children
        }
        return nil
    }

    private func navigationDepth(in window: UIWindow) -> Int {
        navigationController(in: window)?.viewControllers.count ?? 0
    }

    private func textField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        for subview in view.subviews {
            if let field = textField(in: subview) { return field }
        }
        return nil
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

/// Holds one page request until the test lets it answer.
@MainActor
private final class PageGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func pause() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }
}
#endif
