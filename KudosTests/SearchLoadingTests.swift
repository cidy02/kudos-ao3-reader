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
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let router = AppRouter()
        router.searchAO3(.freeform, "Time Travel")
        var mounted: SearchView?
        var requests = 0
        var search = SearchView()
        search.fetchSearchPage = { _, _, _ in
            requests += 1
            guard requests == 1 else { throw AO3Error.notFound }
            return AO3SearchPage(
                works: [.subscription(id: 1, title: "Kept result", authors: [])],
                currentPage: 1, totalPages: 1, summary: .init(total: 1, scope: nil, range: nil)
            )
        }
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
                .modelContainer(container)
        ))
        defer { host.close() }
        for _ in 0..<150 where mounted?.loadTask == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let screen = try #require(mounted)
        await screen.loadTask?.value
        try #require(screen.results.count == 1)

        await screen.refreshCurrentResults()
        #expect(requests == 2)
        #expect(screen.results.count == 1)
        let surface = try await host.read(until: "Couldn't refresh", attempts: 20)
        #expect(surface.contains("Couldn't refresh"))
        mounted = nil
    }
}
#endif
