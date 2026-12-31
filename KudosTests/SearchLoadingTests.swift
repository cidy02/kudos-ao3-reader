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

    /// A pull to refresh keeps what was on screen: the list that owns the pull stays.
    @Test func aRefreshKeepsTheFirstPagePhaseAndCountsAsNoOtherPage() {
        #expect(SearchLoading.firstPage(.loading, hasResults: false, refreshKept: .loaded) == .empty)
        #expect(SearchLoading.firstPage(.loading, hasResults: false, refreshKept: .failed("No")) == .failed)
        #expect(SearchLoading.firstPage(.idle, hasResults: false, refreshKept: .loaded) == .loading)
        #expect(SearchLoading.nextPage(
            .loading, hasResults: true, requested: 1, current: 2, hasError: false, refreshing: true
        ) == .loaded)
        #expect(SearchLoading.noticeTitle(failedPage: 1, currentPage: 2, refreshed: true) == "Couldn't refresh")
    }

    /// Pulling on a page with no results: the empty page stays up while AO3 answers,
    /// instead of a skeleton that would take the list, and the pull, away.
    @Test func aRefreshOfAnEmptyPageKeepsTheEmptyPage() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { _ in
            requests += 1
            if requests == 1 { return Self.page(1, of: 1, title: "First result") }
            if requests > 2 { try await gate.wait() }
            return AO3SearchPage(
                works: [], currentPage: 1, totalPages: 1, summary: .init(total: 0, scope: nil, range: nil)
            )
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        #expect(screen.results.isEmpty)
        #expect(screen.firstPagePhase == .empty)

        let refresh = Task { await screen.refreshCurrentResults() }
        try await becomes { requests == 3 }
        #expect(screen.phase == .loading)
        #expect(screen.firstPagePhase == .empty)
        // The "No results" message draws from it, so it stays up too.
        #expect(screen.shownPhase == .loaded)
        gate.open()
        await refresh.value
        #expect(screen.phase == .loaded)
        #expect(screen.firstPagePhase == .empty)
    }

    /// Pulling on page 2 reloads page 1, but it is the refresh: no rows at the end,
    /// and a failure says so.
    @Test func aRefreshFromALaterPageIsNotAnotherPage() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { page in
            requests += 1
            if requests == 3 {
                try await gate.wait()
                throw AO3Error.notFound
            }
            return Self.page(page, of: 2, title: page == 1 ? "First result" : "Second result")
        }
        defer {
            gate.open()
            host.close()
        }
        screen.loadPage(2)
        await screen.loadTask?.value
        try #require(screen.currentPage == 2)

        let refresh = Task { await screen.refreshCurrentResults() }
        try await becomes { requests == 3 }
        #expect(screen.phase == .loading)
        #expect(screen.nextPagePhase == .loaded)
        gate.open()
        await refresh.value
        #expect(screen.results.first?.title == "Second result")
        #expect(screen.refreshFailedTitle == "Couldn't refresh")
        #expect(screen.nextPageError == nil)
    }

    /// A load cancelled with nothing newer behind it puts back what was on screen.
    @Test func aCancelledLoadPutsBackThePageBeforeIt() {
        #expect(SearchLoading.afterCancel(.loading, hasResults: true) == .loaded)
        #expect(SearchLoading.afterCancel(.loaded, hasResults: false) == .loaded)
        #expect(SearchLoading.afterCancel(.failed("No"), hasResults: false) == .failed("No"))
        // A first load had nothing before it: it fails plainly, so Try Again can run it again.
        #expect(SearchLoading.afterCancel(.loading, hasResults: false) == .failed(SearchLoading.cancelledMessage))
        #expect(SearchLoading.afterCancel(.idle, hasResults: false) == nil)
    }

    /// A search under library matches is left before AO3 answers. Coming back, the
    /// "On AO3" section says the search stopped, not a skeleton with nothing behind
    /// it, and its Try Again sends the search again.
    @Test func aTabChangeDuringAFirstLoadLeavesAFailureThatTryAgainReruns() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: true)
        try await becomes { screen.ao3Section.skeletonDidShow }
        try #require(requests == 2)

        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.phase == .failed(SearchLoading.cancelledMessage))
        #expect(screen.ao3SectionPhase == .failed)
        #expect(screen.requestedPage == nil)

        screen.retryFailedLoad()
        try await becomes { requests == 3 }
        #expect(screen.phase == .loading)
    }

    /// Only leaving Search stops its load. A jump into it (a tag chip in Library)
    /// starts the new search in the same update, and the jump must not stop it.
    @Test func onlyLeavingTheOwningTabCancelsItsLoad() {
        #expect(CancelRefreshOnTabChange.cancels(from: .search, to: .library, owningTab: .search))
        #expect(!CancelRefreshOnTabChange.cancels(from: .library, to: .search, owningTab: .search))
        #expect(!CancelRefreshOnTabChange.cancels(from: .home, to: .library, owningTab: .search))
        // Screens that name no tab keep cancelling on any change.
        #expect(CancelRefreshOnTabChange.cancels(from: .library, to: .search, owningTab: nil))
    }

    /// Results are on screen and the reader is in Library. A tag chip there opens
    /// Search with a new search, which the jump itself does not stop.
    @Test func aTagSearchFromAnotherTabIsNotStoppedByTheJump() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        router.selection = .library
        try await Task.sleep(for: .milliseconds(100))

        router.searchAO3(.freeform, "Found Family")
        try await becomes { requests == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(screen.phase == .loading)
        gate.open()
        try await becomes { screen.phase == .loaded }
        #expect(screen.results.first?.title == "First result")
    }

    /// Coming back to Search runs again the first load that leaving it stopped, unless
    /// a tag or saved search is on its way in.
    @Test func onlyAStoppedFirstLoadRunsAgainOnReturn() {
        let stopped = SearchView.Phase.failed(SearchLoading.cancelledMessage)
        #expect(SearchLoading.resumesOnReturn(stopped, from: .home, to: .search, routePending: false, edited: false))
        #expect(!SearchLoading.resumesOnReturn(stopped, from: .home, to: .search, routePending: true, edited: false))
        #expect(!SearchLoading.resumesOnReturn(stopped, from: .search, to: .home, routePending: false, edited: false))
        #expect(!SearchLoading.resumesOnReturn(.failed("No"), from: .home, to: .search, routePending: false, edited: false))
        #expect(!SearchLoading.resumesOnReturn(.loaded, from: .home, to: .search, routePending: false, edited: false))
        // The field was edited since: that text was never submitted.
        #expect(!SearchLoading.resumesOnReturn(stopped, from: .home, to: .search, routePending: false, edited: true))
    }

    /// The reader leaves Search before "On AO3" lands and comes back: the search is sent
    /// again, not left as "Search failed".
    @Test func comingBackToAStoppedSearchRunsItAgain() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: true)
        try await becomes { requests == 2 }
        router.selection = .home
        try await becomes { screen.phase != .loading }
        try #require(screen.phase == .failed(SearchLoading.cancelledMessage))

        router.selection = .search
        try await becomes { requests == 3 }
        #expect(screen.phase == .loading)
        gate.open()
        try await becomes { screen.phase == .loaded }
        #expect(screen.results.first?.title == "First result")
    }

    /// Clearing the query while a search loads goes back to Browse for good: the
    /// search's answer does not put its results back.
    @Test func clearingTheQueryDuringALoadKeepsBrowse() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: false)
        try await becomes { requests == 2 }

        let abandoned = try #require(screen.loadTask)
        screen.clearQuery()
        #expect(abandoned.isCancelled)
        #expect(screen.phase == .idle)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(screen.phase == .idle)
        #expect(screen.results.isEmpty)
    }

    /// The same for Clear All Filters when no query is left to search.
    @Test func clearingAllFiltersDuringALoadKeepsBrowse() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        var tagOnly = AO3SearchFilters()
        tagOnly.additionalTags = "Qxheld tag"
        screen.filters = tagOnly
        try await Task.sleep(for: .milliseconds(400))
        screen.runSearch()
        try await becomes { requests == 2 }

        let abandoned = try #require(screen.loadTask)
        screen.clearAllFilters()
        #expect(abandoned.isCancelled)
        #expect(screen.phase == .idle)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(screen.phase == .idle)
        #expect(screen.results.isEmpty)
    }

    /// A tag tapped in the results, whose page 2 then fails. Back to the first tag
    /// shows its own results with no error carried over from the later level.
    @Test func goingBackALevelDropsTheLaterLevelsPageError() async throws {
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            switch requests {
            case 1: return Self.page(page, of: 1, title: "First result")
            case 2: return Self.page(page, of: 2, title: "Second level")
            default: throw AO3Error.notFound
            }
        }
        defer { host.close() }
        let firstOrigin = screen.bulkSelection.origin
        router.searchAO3(.fandom, "Qxsecond fandom")
        try await becomes { screen.phase == .loaded && screen.results.first?.title == "Second level" }
        try #require(screen.bulkSelection.origin != firstOrigin)
        screen.loadPage(2)
        await screen.loadTask?.value
        try #require(screen.lastAppendError != nil)
        try #require(screen.failedPage == 2)

        screen.goBack()
        #expect(screen.results.first?.title == "First result")
        #expect(screen.lastAppendError == nil)
        #expect(screen.failedPage == nil)
        #expect(screen.requestedPage == nil)
        #expect(screen.nextPageError == nil)
        #expect(screen.refreshFailedTitle == nil)
        // Works put in a queue from here are filed under this search, not the one left.
        #expect(screen.bulkSelection.origin == firstOrigin)
    }

    /// A tag tapped on a library match before the typed search was sent. Back shows the
    /// typed text's matches again, not "No Results" for a search AO3 never saw.
    @Test func goingBackToATypedButUnsentSearchIsNotNoResults() async throws {
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            return Self.page(page, of: 1, title: "Tag result")
        }
        defer { host.close() }
        screen.clearAllFilters()
        try #require(screen.phase == .idle)
        screen.filters = AO3SearchFilters(query: "Qxtyped")
        try await Task.sleep(for: .milliseconds(400))
        router.searchAO3(.fandom, "Qxtapped fandom")
        try await becomes { requests == 2 && screen.phase == .loaded }

        screen.goBack()
        #expect(screen.phase == .idle)
        #expect(screen.filters.query == "Qxtyped")
        #expect(screen.showsLocalResults)
        #expect(screen.loadedFilters == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(requests == 2)
    }

    /// More typed over a search AO3 never answered, then the same tap. Back shows what was
    /// typed, not sent; the later level's request is stopped.
    @Test func goingBackToTextTypedOverAFailedSearchSendsNothing() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            if requests == 2 { throw AO3Error.notFound }
            if requests == 3 { try await gate.wait() }
            return Self.page(page, of: 1, title: "Tag result")
        }
        defer {
            gate.open()
            host.close()
        }
        screen.filters = AO3SearchFilters(query: "Qxfailed")
        screen.runSearch()
        await screen.loadTask?.value
        try #require(requests == 2 && screen.loadedFilters == nil)
        screen.filters = AO3SearchFilters(query: "Qxfailed and more")
        try await Task.sleep(for: .milliseconds(400))
        router.searchAO3(.fandom, "Qxtapped fandom")
        try await becomes { requests == 3 }
        let laterLevel = try #require(screen.loadTask)

        screen.goBack()
        #expect(laterLevel.isCancelled)
        #expect(screen.phase == .idle)
        #expect(screen.filters.query == "Qxfailed and more")
        try await Task.sleep(for: .milliseconds(200))
        #expect(requests == 3)
    }

    /// A saved search AO3 had not answered, run again by Back, still counts as opened.
    @Test func goingBackToAnUnansweredSavedSearchRecordsItsOpen() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        let saved = SavedSearch(name: "Kept", filters: AO3SearchFilters(query: "Qxkept"))
        var requests = 0
        let (host, screen) = try await searched(router: router, saved: saved) { page in
            requests += 1
            if requests == 2 || requests == 3 { try await gate.wait() }
            return Self.page(page, of: 1, title: requests == 4 ? "Kept result" : "Other result")
        }
        defer {
            gate.open()
            host.close()
        }
        router.pendingQueueSearch = QueueSearchRoute(searchID: saved.id, queueID: UUID(), page: nil)
        try await becomes { requests == 2 }
        router.searchAO3(.fandom, "Qxtapped fandom")
        try await becomes { requests == 3 }
        try #require(saved.lastOpenedAt == nil)

        screen.goBack()
        try await becomes { requests == 4 && screen.phase == .loaded }
        #expect(screen.results.first?.title == "Kept result")
        #expect(saved.lastOpenedAt != nil)
    }

    /// The same tap while the first search is still out: Back sends that search again,
    /// and the later level's request is stopped.
    @Test func goingBackToAnUnansweredSearchRunsIt() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            if requests == 2 || requests == 3 { try await gate.wait() }
            return Self.page(page, of: 1, title: requests == 4 ? "Held result" : "Other result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: true)
        try await becomes { requests == 2 }
        router.searchAO3(.fandom, "Qxtapped fandom")
        try await becomes { requests == 3 }
        let laterLevel = try #require(screen.loadTask)

        screen.goBack()
        #expect(laterLevel.isCancelled)
        try await becomes { requests == 4 && screen.phase == .loaded }
        #expect(screen.filters.query == "Qxheld")
        #expect(screen.results.first?.title == "Held result")
    }

    /// "Couldn't refresh" is up, the reader taps page 2 and leaves the tab before it
    /// lands. The notice comes back with its message.
    @Test func aTabChangeDuringAnotherPagePutsBackTheRefreshNotice() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            switch requests {
            case 1: return Self.page(page, of: 2, title: "First result")
            case 2: throw AO3Error.notFound
            default:
                try await gate.wait()
                return Self.page(page, of: 2, title: "Second result")
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        try #require(screen.refreshFailedTitle == "Couldn't refresh")
        let message = screen.lastAppendError

        screen.loadPage(2)
        try await becomes { requests == 3 }
        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.currentPage == 1)
        #expect(screen.refreshFailedTitle == "Couldn't refresh")
        #expect(screen.lastAppendError == message)
        #expect(screen.nextPageError == nil)
    }

    /// Pulling on a failed search keeps its message, with Try Again, while AO3
    /// answers. Leaving the tab cancels the refresh and puts the failure back,
    /// not a blank page.
    @Test func aTabChangeDuringARefreshOfAFailedSearchPutsTheFailureBack() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { _ in
            requests += 1
            switch requests {
            case 1: return Self.page(1, of: 1, title: "First result")
            case 2: return Self.noResults
            case 3: throw AO3Error.notFound
            default:
                try await gate.wait()
                return Self.noResults
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .failed)
        let failure = screen.phase

        Task { await screen.refreshCurrentResults() }
        try await becomes { requests == 4 }
        #expect(screen.phase == .loading)
        #expect(screen.shownPhase == failure)

        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.phase == failure)
        #expect(screen.refreshKept == nil)
        #expect(screen.requestedPage == nil)
    }

    /// Leaving the tab while page 2 is on its way: its skeleton rows go, and the
    /// page bar, which waits for no load, works again.
    @Test func aTabChangeDuringANextPagePutsBackTheResults() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        let (host, screen) = try await searched(router: router) { page in
            if page == 2 { try await gate.wait() }
            return Self.page(page, of: 2, title: page == 1 ? "First result" : "Second result")
        }
        defer {
            gate.open()
            host.close()
        }
        screen.loadPage(2)
        try #require(screen.nextPagePhase == .loading)

        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.phase == .loaded)
        #expect(screen.nextPagePhase == .loaded)
        #expect(screen.requestedPage == nil)
        #expect(screen.currentPage == 1)
        #expect(screen.results.first?.title == "First result")
    }

    /// A refresh over results fails, the reader pulls again and leaves the tab. The
    /// "Couldn't refresh" notice goes back, not an end-of-list error whose Try Again
    /// would ask for the next page.
    @Test func aTabChangeDuringASecondRefreshPutsBackTheFailedRefresh() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            switch requests {
            case 1: return Self.page(page, of: 2, title: "First result")
            case 2: throw AO3Error.notFound
            default:
                try await gate.wait()
                return Self.page(page, of: 2, title: "First result")
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        try #require(screen.refreshFailedTitle == "Couldn't refresh")

        Task { await screen.refreshCurrentResults() }
        try await becomes { requests == 3 }
        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.refreshFailedTitle == "Couldn't refresh")
        #expect(screen.nextPageError == nil)
        #expect(requests == 3)
    }

    /// Try Again on "Couldn't refresh", then a tab change before AO3 answers: the
    /// notice comes back with its message, not just the page it failed on.
    @Test func aTabChangeDuringTryAgainPutsBackTheRefreshNotice() async throws {
        let gate = SearchPageGate()
        let router = AppRouter()
        var requests = 0
        let (host, screen) = try await searched(router: router) { page in
            requests += 1
            switch requests {
            case 1: return Self.page(page, of: 2, title: "First result")
            case 2: throw AO3Error.notFound
            default:
                try await gate.wait()
                return Self.page(page, of: 2, title: "First result")
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        try #require(screen.refreshFailedTitle == "Couldn't refresh")
        let message = screen.lastAppendError

        screen.retryFailedPage()
        try await becomes { requests == 3 }
        router.selection = .home
        try await becomes { screen.phase != .loading }
        #expect(screen.refreshFailedTitle == "Couldn't refresh")
        #expect(screen.lastAppendError == message)
        #expect(screen.nextPageError == nil)
        #expect(requests == 3)
    }

    /// A search fails after its skeleton was painted, and a pull brings results
    /// straight in. The phase change and the settle both see that arrival; it is
    /// heard once.
    @Test func resultsThatReplaceAFailureAfterASkeletonAreHeardOnce() async throws {
        let gate = SearchPageGate()
        let heard = SearchHeard()
        var requests = 0
        let (host, screen) = try await searched(heard: heard) { page in
            requests += 1
            if requests == 2 {
                try await gate.wait()
                throw AO3Error.notFound
            }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: false)
        // Past the show delay, so the skeleton is painted before the failure.
        try await Task.sleep(for: .milliseconds(400))
        gate.open()
        try await becomes { screen.firstPagePhase == .failed }
        try await Task.sleep(for: .milliseconds(400))
        heard.texts = []

        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .loaded)
        try await becomes { !heard.texts.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard.texts == ["1 result"])
    }

    /// A refresh of a failed search finds results. They land before the load ends,
    /// and no "Search failed" is drawn over them meanwhile.
    @Test func aRefreshOfAFailedSearchDrawsNoFailureOverItsResults() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { page in
            requests += 1
            switch requests {
            case 2: return Self.noResults
            case 3: throw AO3Error.notFound
            default: return Self.page(page, of: 1, title: "First result")
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .failed)

        // Held where the page is remembered: after the results, before `.loaded`.
        var held = screen
        held.rememberSearchPage = { _, _ in _ = try? await gate.wait() }
        Task { [held] in await held.refreshCurrentResults() }
        try await becomes { !screen.results.isEmpty }
        try #require(screen.phase == .loading)
        let surface = try await host.read(until: "First result", attempts: 30)
        #expect(surface.contains("First result"))
        #expect(!surface.contains("Search failed"))
    }

    /// The failed search's Try Again does nothing while a pull to refresh of it is
    /// out: no second request, and the refresh is not cancelled.
    @Test func tryAgainDuringARefreshOfAFailedSearchSendsNothing() async throws {
        let gate = SearchPageGate()
        var requests = 0
        let (host, screen) = try await searched { page in
            requests += 1
            switch requests {
            case 1: return Self.page(page, of: 1, title: "First result")
            case 2: return Self.noResults
            case 3: throw AO3Error.notFound
            default:
                try await gate.wait()
                return Self.noResults
            }
        }
        defer {
            gate.open()
            host.close()
        }
        await screen.refreshCurrentResults()
        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .failed)

        Task { await screen.refreshCurrentResults() }
        try await becomes { requests == 4 }
        screen.retryFailedLoad()
        #expect(screen.refreshKept != nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(requests == 4)
        #expect(screen.phase == .loading)
    }

    /// The first page and the empty one land inside the show delay, so no skeleton
    /// is painted. Results that then replace the empty page are still heard.
    @Test func resultsThatReplaceTheEmptyPageAreHeardWithoutASkeleton() async throws {
        let heard = SearchHeard()
        var requests = 0
        let (host, screen) = try await searched(heard: heard) { page in
            requests += 1
            return requests == 2 ? Self.noResults : Self.page(page, of: 1, title: "First result")
        }
        defer { host.close() }
        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .empty)
        try await Task.sleep(for: .milliseconds(300))
        heard.texts = []

        await screen.refreshCurrentResults()
        try #require(screen.firstPagePhase == .loaded)
        try await becomes { !heard.texts.isEmpty }
        #expect(heard.texts == ["1 result"])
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

    /// A search under library matches is left while its skeleton is up. A saved search
    /// that opens from memory is simply there: no fade, and nothing is said.
    @Test func aCachedSearchAfterAnAbandonedOneNeitherFadesNorSpeaks() async throws {
        let gate = SearchPageGate()
        let heard = SearchHeard()
        let router = AppRouter()
        let saved = SavedSearch(name: "Kept", filters: AO3SearchFilters(query: "Qxkept"))
        var requests = 0
        let (host, screen) = try await searched(router: router, saved: saved, heard: heard) { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: true)
        try await becomes { screen.ao3Section.skeletonDidShow }

        screen.goBack()
        #expect(screen.phase == .idle)
        #expect(!screen.ao3Section.skeletonDidShow)
        // Hold one again, so the saved search itself takes over from a skeleton.
        try await holdASearch(on: screen, underLibraryMatch: true)
        try await becomes { screen.ao3Section.skeletonDidShow }
        heard.texts = []
        router.pendingQueueSearch = QueueSearchRoute(
            searchID: saved.id, queueID: UUID(), page: Self.page(1, of: 1, title: "Cached result")
        )
        try await becomes { screen.results.first?.title == "Cached result" }
        #expect(!screen.ao3Section.skeletonDidShow)
        #expect(screen.ao3Section.stage(for: screen.ao3SectionPhase) == .settled)
        #expect(!screen.nextPage.skeletonDidShow)
        let surface = try await host.read(until: "Cached result", attempts: 30)
        #expect(surface.contains("Cached result"))
        try await Task.sleep(for: .milliseconds(400))
        #expect(heard.texts.isEmpty)
    }

    /// Library matches turn up while AO3 is still out, so the screen's own skeleton
    /// ends early. Only AO3's answer is announced.
    @Test func nothingIsAnnouncedBeforeAO3Answers() async throws {
        let gate = SearchPageGate()
        let heard = SearchHeard()
        var requests = 0
        let (host, screen) = try await searched(heard: heard) { page in
            requests += 1
            if requests > 1 { try await gate.wait() }
            return Self.page(page, of: 1, title: "First result")
        }
        defer {
            gate.open()
            host.close()
        }
        try await holdASearch(on: screen, underLibraryMatch: false)
        let loading = try await host.read(until: "Loading Search", attempts: 30)
        #expect(loading.contains("Loading Search"))
        heard.texts = []

        screen.localMatches.ao3Fandoms = [Self.fandom]
        try await becomes { screen.ao3Section.skeletonDidShow }
        try await Task.sleep(for: .milliseconds(400))
        #expect(screen.phase == .loading)
        #expect(heard.texts.isEmpty)

        gate.open()
        try await becomes { !heard.texts.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard.texts == ["1 result"])
    }

    private static let fandom = AO3Fandom(name: "Qxheld fandom", workCount: 1)

    /// Starts a search the fake holds. A library match is put in by hand, after the
    /// screen's own pass over the library for this query has run.
    private func holdASearch(on screen: SearchView, underLibraryMatch: Bool) async throws {
        screen.filters = AO3SearchFilters(query: "Qxheld")
        try await Task.sleep(for: .milliseconds(400))
        screen.runSearch()
        if underLibraryMatch { screen.localMatches.ao3Fandoms = [Self.fandom] }
        #expect(screen.phase == .loading)
        #expect(screen.hasLibrarySections == underLibraryMatch)
    }

    private func becomes(_ condition: () -> Bool) async throws {
        for _ in 0..<150 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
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

    private static var noResults: AO3SearchPage {
        AO3SearchPage(works: [], currentPage: 1, totalPages: 1, summary: .init(total: 0, scope: nil, range: nil))
    }

    /// Search with its first page on screen, answered by `fetch` (given the page number).
    private func searched(
        duoLayout: DuoLayoutSignal = DuoLayoutSignal(), size: CGSize? = nil,
        router: AppRouter? = nil, saved: SavedSearch? = nil, heard: SearchHeard? = nil,
        fetch: @escaping @MainActor (Int) async throws -> AO3SearchPage
    ) async throws -> (SweepWindow, SearchView) {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        if let saved {
            container.mainContext.insert(saved)
            try container.mainContext.save()
        }
        let router = router ?? AppRouter()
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
                .environment(\.loadingHandoffAnnounce) { heard?.texts.append($0) }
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

/// What the handoffs would have VoiceOver say.
@MainActor
private final class SearchHeard {
    var texts: [String] = []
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
