#if os(iOS)
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// Search's loading states: which part loads, how tall its skeleton row is, and what a
/// failed refresh leaves on screen. No request is made.
@MainActor
struct SearchLoadingTests {
    @Test func theFirstPageIsLoadingOnlyWithNothingOnScreen() {
        #expect(SearchLoading.firstPage(.loading, hasResults: false) == .loading)
        #expect(SearchLoading.firstPage(.loading, hasResults: true) == .loaded)
        #expect(SearchLoading.firstPage(.loaded, hasResults: false) == .empty)
        #expect(SearchLoading.firstPage(.failed("No"), hasResults: false) == .failed)
    }

    @Test func onlyAnotherPageShowsRowsAtTheEnd() {
        func phase(_ phase: SearchView.Phase, requested: Int?, hasError: Bool = false) -> LoadingHandoffPhase {
            SearchLoading.nextPage(phase, hasResults: true, requested: requested, current: 2, hasError: hasError)
        }
        #expect(phase(.loading, requested: 3) == .loading)
        // A pull to refresh of the page on screen.
        #expect(phase(.loading, requested: 2) == .loaded)
        #expect(phase(.loaded, requested: nil) == .loaded)
        #expect(phase(.loaded, requested: nil, hasError: true) == .failed)
        #expect(SearchLoading.nextPage(
            .loading, hasResults: false, requested: 1, current: 2, hasError: false
        ) == .loaded)
    }

    @Test func aFailedRefreshIsReportedAtTheTopAndALaterPageAtTheEnd() {
        #expect(SearchLoading.noticeTitle(failedPage: 2, currentPage: 2) == "Couldn't refresh")
        #expect(SearchLoading.noticeTitle(failedPage: 1, currentPage: 2) == "Couldn't load page 1")
        #expect(SearchLoading.noticeTitle(failedPage: 3, currentPage: 2) == nil)
        #expect(SearchLoading.noticeTitle(failedPage: nil, currentPage: 2) == nil)
    }

    /// The skeleton is as tall as the row that replaces it, so the row under it stays put.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theSkeletonRowIsAsTallAsAResult(size: DynamicTypeSize) throws {
        let author = try #require(AO3AuthorIdentity(displayName: "Wren", href: "/users/Wren"))
        let work = AO3WorkSummary(
            id: 1, title: "Salt", authors: ["Wren"], authorIdentities: [author], fandoms: ["Dune"],
            rating: "General Audiences", warnings: [], categories: ["Gen"], isComplete: true,
            dateUpdated: "2026-01-02", tags: ["Sand"], summary: "A\nB\nC", language: "English",
            words: 2, chapters: "1/1", comments: 3, kudos: 4, bookmarks: 5, hits: 6
        )
        let row = AO3WorkRow(work: work, presentation: .fandomTop, wide: true)
        let real = height(row, size: size)
        let skeleton = height(AO3WorkRowSkeleton(presentation: .fandomTop), size: size)
        #expect(real > 0)
        #expect(abs(real - skeleton) <= 1, "\(size): skeleton \(skeleton) against row \(real)")
    }

    private func height(_ view: some View, size: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: view
            .fixedSize(horizontal: false, vertical: true)
            .environment(ThemeManager())
            .environment(AppRouter())
            .environment(DownloadQueue())
            .environment(PrivacyGate())
            .environment(ActionToastCenter())
            .dynamicTypeSize(size))
            .sizeThatFits(in: CGSize(width: 393, height: 10_000)).height
    }

    /// Pull to refresh fails: the results stay, and the notice says so.
    @Test func aFailedRefreshKeepsTheResultsAndShowsTheNotice() async throws {
        var requests = 0
        let (host, screen) = try await searched { _ in
            requests += 1
            guard requests == 1 else { throw AO3Error.notFound }
            return Self.page(1, of: 1, title: "Kept result")
        }
        defer { host.close() }

        await screen.refreshCurrentResults()
        #expect(requests == 2)
        #expect(screen.results.count == 1)
        let surface = try await host.read(until: "Couldn't refresh", attempts: 20)
        #expect(surface.contains("Couldn't refresh"))
    }

    /// Page 2 is on its way: two skeleton rows at the end of the list and no spinner
    /// among the rows, until it lands.
    @Test func theNextPageShowsTwoSkeletonRowsInTheList() async throws {
        let gate = SearchPageGate()
        let (host, screen) = try await searched { page in
            if page == 2 { try await gate.wait() }
            return Self.page(page, of: 2, title: page == 1 ? "First result" : "Second result")
        }
        defer {
            gate.open()
            host.close()
        }
        _ = try await host.read(until: "First result", attempts: 20)
        // The heading and one result, once the first page's own skeleton list has gone.
        let settled = 2
        try await expectRows(settled, in: host)

        screen.loadPage(2)
        // Only the first skeleton row speaks, so the rows are counted.
        try await expectRows(settled + 2, in: host)
        try await expectLoadingRows(host)

        gate.open()
        let landed = try await host.read(until: "Second result", attempts: 30)
        #expect(landed.contains("Second result"))
        try await expectRows(settled, in: host)
    }

    private func expectRows(_ count: Int, in host: SweepWindow) async throws {
        for _ in 0..<100 where rowCount(in: host.window) != count {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(rowCount(in: host.window) == count, "Lists on screen: \(lists(in: host.window))")
    }

    private func lists(in view: UIView) -> [String] {
        var found: [String] = []
        if let list = view as? UICollectionView {
            let rows = (0 ..< list.numberOfSections).map { list.numberOfItems(inSection: $0) }
            let cells = list.visibleCells.map { "\($0.frame.integral)" }.sorted()
            found.append("\(type(of: list)) \(list.frame.integral) rows \(rows) cells \(cells)")
        }
        return found + view.subviews.flatMap { lists(in: $0) }
    }

    /// The same in the upright Duo's two-column grid.
    @Test func theNextPageShowsSkeletonRowsInTheUprightDuoGrid() async throws {
        var regions = ReaderHostRegions(verticalBar: .none)
        regions.fold = CGRect(x: 0, y: 470, width: 669, height: 10)
        let gate = SearchPageGate()
        let (host, screen) = try await searched(
            duoLayout: DuoLayoutSignal(regions: regions, width: 669), size: CGSize(width: 669, height: 850)
        ) { page in
            if page == 2 { try await gate.wait() }
            return Self.page(page, of: 2, title: page == 1 ? "First result" : "Second result")
        }
        defer {
            gate.open()
            host.close()
        }
        _ = try await host.read(until: "First result", attempts: 20)
        try #require(rowCount(in: host.window) == nil, "The grid is not a List")

        screen.loadPage(2)
        try await expectLoadingRows(host)

        gate.open()
        let landed = try await host.read(until: "Second result", attempts: 30)
        #expect(landed.contains("Second result"))
        #expect(!landed.contains("Loading page 2 of 2"))
    }

    private func expectLoadingRows(_ host: SweepWindow) async throws {
        let loading = try await host.read(until: "Loading page 2 of 2", attempts: 30)
        #expect(loading.contains("Loading page 2 of 2"))
        #expect(loading.contains("First result"))
        #expect(!hasSpinnerAmongRows(host.window))
    }

    private static func page(_ page: Int, of total: Int, title: String) -> AO3SearchPage {
        // Without a rating the mature cover hides the title.
        var work = AO3WorkSummary.subscription(id: page, title: title, authors: [])
        work.rating = "General Audiences"
        return AO3SearchPage(
            works: [work],
            currentPage: page, totalPages: total, summary: .init(total: total, scope: nil, range: nil)
        )
    }

    /// Search with its first page on screen, answered by `fetch` (given the page number).
    private func searched(
        duoLayout: DuoLayoutSignal = DuoLayoutSignal(), size: CGSize? = nil,
        fetch: @escaping @MainActor (Int) async throws -> AO3SearchPage
    ) async throws -> (SweepWindow, SearchView) {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let router = AppRouter()
        router.searchAO3(.freeform, "Time Travel")
        var mounted: SearchView?
        var search = SearchView()
        search.fetchSearchPage = { _, page, _ in try await fetch(page) }
        search.rememberSearchPage = { _, _ in }
        search.didMountForTests = { mounted = $0 }
        let host = try SweepWindow(root: AnyView(
            search
                .environment(router)
                .environment(AO3AuthService())
                .environment(ThemeManager())
                .environment(PrivacyGate())
                .environment(DownloadQueue())
                .environment(ActionToastCenter())
                .environment(\.duoLayout, duoLayout)
                .modelContainer(container)
        ), size: size)
        for _ in 0..<150 where mounted?.loadTask == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        do {
            let screen = try #require(mounted)
            await screen.loadTask?.value
            try #require(screen.results.count == 1)
            return (host, screen)
        } catch {
            host.close()
            throw error
        }
    }

    /// Rows in the results `List`; nil when there is none.
    private func rowCount(in view: UIView) -> Int? {
        if let list = view as? UICollectionView {
            return (0 ..< list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
        }
        return view.subviews.lazy.compactMap { self.rowCount(in: $0) }.first
    }

    /// The page control at the bottom keeps its own small spinner, outside the rows.
    private func hasSpinnerAmongRows(_ view: UIView, scrolls: Bool = false) -> Bool {
        if scrolls, let spinner = view as? UIActivityIndicatorView, spinner.isAnimating { return true }
        let inside = scrolls || view is UIScrollView
        return view.subviews.contains { hasSpinnerAmongRows($0, scrolls: inside) }
    }
}

/// Holds a page request until the test lets it finish.
@MainActor
private final class SearchPageGate {
    private var isOpen = false

    func open() { isOpen = true }

    func wait() async throws {
        while !isOpen { try await Task.sleep(for: .milliseconds(10)) }
    }
}
#endif
