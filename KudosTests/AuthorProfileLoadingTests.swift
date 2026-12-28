import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// What an author page and its lists show for the state their model is in.
@MainActor
struct AuthorProfileLoadingTests {
    @Test func aListKeepsItsSkeletonUntilItsOwnRowsLand() {
        // The page is still being read: the list's skeleton starts with it.
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true, header: .loading) == .loading)
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loading, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true) == .empty)
        #expect(AuthorProfileLoading.content(.failed("No"), isEmpty: true) == .failed)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true, header: .failed) == .failed)
    }

    @Test func rowsOnScreenAreNeverReplacedByASkeleton() {
        for phase: AO3AuthorProfileModel.Phase in [.idle, .loading, .loaded, .failed("No")] {
            #expect(AuthorProfileLoading.content(phase, isEmpty: false) == .loaded)
        }
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: true) == "No")
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: false) == nil)
        #expect(AuthorProfileLoading.refreshFailure(.loaded, hasContent: true) == nil)
    }

    /// A section nobody scrolled to has asked for nothing, so nothing ticks for it.
    @Test func anUnrequestedSectionRunsNoClock() {
        #expect(AuthorProfileLoading.driven(.loading, by: .idle) == .loaded)
        #expect(AuthorProfileLoading.driven(.loading, by: .loading) == .loading)
        #expect(AuthorProfileLoading.driven(.empty, by: .loaded) == .empty)
    }

    /// Through the real model: the first failure is a page, a failed refresh is a
    /// notice over the author who is still there.
    @Test func aFailedRefreshKeepsTheAuthorOnScreen() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var isOffline = true
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if isOffline { throw Offline() }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        func landing() -> LoadingHandoffPhase {
            AuthorProfileLoading.header(model.headerPhase, hasHeader: model.header != nil)
        }

        #expect(landing() == .loading)
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .failed)

        isOffline = false
        model.retry(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .loaded)

        isOffline = true
        await model.refresh(auth: auth)
        #expect(landing() == .loaded)
        #expect(AuthorProfileLoading.refreshFailure(model.headerPhase, hasContent: model.header != nil) != nil)
    }

    /// Pull to refresh with Most Kudos still on its way, and AO3 out of reach for the author's
    /// page: the section's own read goes on, and its skeleton ends.
    @Test func aFailedRefreshLeavesNoSectionLoadingForGood() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let works = try fixture("ao3_author_works")
        var isOffline = false
        var holdsWorks = true
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                while holdsWorks { try await Task.sleep(for: .milliseconds(10)) }
                return .init(html: works, isStale: false)
            }
            if isOffline { throw Offline() }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        try await wait { model.popularPhase == .loading }

        isOffline = true
        await model.refresh(auth: auth)
        holdsWorks = false
        try await wait { model.popularPhase == .loaded }
        #expect(model.popularPhase == .loaded)
        #expect(!model.popularWorks.isEmpty)
    }

    /// The same section, read by a refresh this time, when Try Again (About had failed) takes
    /// that refresh's place.
    @Test func tryAgainFinishesTheSectionsItInterrupted() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let works = try fixture("ao3_author_works")
        var failsAbout = false
        var worksFails = true
        var holdsWorks = false
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                if worksFails { throw Offline() }
                while holdsWorks { try await Task.sleep(for: .milliseconds(10)) }
                return .init(html: works, isStale: false)
            }
            if failsAbout, url.path.hasSuffix("/profile") { throw Offline() }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        await model.waitForActiveLoad()

        worksFails = false
        holdsWorks = true
        failsAbout = true
        Task { await model.refresh(auth: auth) }
        try await wait { model.popularPhase == .loading }
        failsAbout = false
        model.retry(auth: auth)
        holdsWorks = false
        await model.waitForActiveLoad()
        #expect(model.popularPhase == .loaded)
    }

    /// Subscribe, tapped while the author's works are still on their way, reads the header
    /// again. That takes the place of the works' own read, which has to end all the same.
    @Test func readingTheHeaderAgainFinishesTheListItInterrupted() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        var holdsWorks = true
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: false) { url, _, _ in
            guard url.path.hasSuffix("/works") else { return .init(html: dashboard, isStale: false) }
            while holdsWorks { try await Task.sleep(for: .milliseconds(10)) }
            return .init(html: works, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        try await wait { model.contentPhase == .loading }
        // Comes back with the header: the button's spinner doesn't last as long as the list.
        await model.reloadHeaderTracked(auth: auth)
        #expect(model.headerPhase == .loaded)
        #expect(model.contentPhase == .loading)
        holdsWorks = false
        await model.waitForActiveLoad()
        #expect(model.contentPhase == .loaded)
    }

    /// A work opened from a page still loading stops the load. Coming back goes on with it,
    /// and a page that had loaded asks AO3 for nothing.
    @Test(arguments: [true, false])
    func comingBackFinishesTheLoadThatLeavingStopped(isOverview: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let works = try fixture("ao3_author_works")
        var isHeld = true
        var requests = 0
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: isOverview) { url, _, _ in
            requests += 1
            let isRows = url.path.hasSuffix(isOverview ? "/profile" : "/works")
            while isRows, isHeld { try await Task.sleep(for: .milliseconds(10)) }
            let page = url.path.hasSuffix("/profile") ? about : url.path.hasSuffix("/works") ? works : dashboard
            return .init(html: page, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        try await wait { model.contentPhase == .loading }
        model.cancel()
        isHeld = false
        model.resumeInterruptedLoad(auth: auth)
        await model.waitForActiveLoad()
        #expect(model.headerPhase == .loaded)
        #expect(model.contentPhase == .loaded)

        let asked = requests
        model.cancel()
        model.resumeInterruptedLoad(auth: auth)
        await model.waitForActiveLoad()
        #expect(requests == asked)
    }

    /// "Waiting on AO3…" shows over the section whose own request is queued, so that
    /// request has to carry that section's token, on a retry too.
    @Test func eachOverviewSectionsRequestCarriesItsOwnWait() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var tokens: [UInt64?] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                tokens.append(AO3PacingWaitScope.tokenID)
                throw Offline()
            }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        let handoffs = AuthorOverviewHandoffs()
        model.activate(auth: auth)
        await model.waitForActiveLoad()

        handoffs.request(.popular) { model.ensureSectionVisible(.popular, auth: auth) }
        await model.waitForActiveLoad()
        handoffs.request(.popular) { model.retrySection(.popular, auth: auth) }
        await model.waitForActiveLoad()
        #expect(tokens == [handoffs.popularWait.id, handoffs.popularWait.id])

        var others: [UInt64?] = []
        handoffs.request(.series) { others.append(AO3PacingWaitScope.tokenID) }
        handoffs.request(.bookmarks) { others.append(AO3PacingWaitScope.tokenID) }
        #expect(others == [handoffs.seriesWait.id, handoffs.bookmarksWait.id])
    }

    /// A pseud switch reads the page and its sections in one task. Each section's
    /// read still has to light that section's line.
    @Test func aPseudSwitchReloadsEachSectionUnderItsOwnWait() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let works = try fixture("ao3_author_works")
        var tokens: [UInt64?] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                tokens.append(AO3PacingWaitScope.tokenID)
                return .init(html: works, isStale: false)
            }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        let handoffs = AuthorOverviewHandoffs()
        let page = AO3PacingWaitToken()
        model.overviewWaitIDs = handoffs.waitIDs
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        handoffs.request(.popular) { model.ensureSectionVisible(.popular, auth: auth) }
        await model.waitForActiveLoad()

        let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
        AO3PacingWaitScope.$tokenID.withValue(page.id) { model.selectScope(pseud, auth: auth) }
        await model.waitForActiveLoad()
        #expect(tokens == [handoffs.popularWait.id, handoffs.popularWait.id])
    }

    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<150 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
    }

    #if os(iOS)
    /// The list is what the reader came for: heard once, when its rows are there,
    /// and never the author before it.
    @Test(arguments: [true, false])
    func voiceOverHearsTheListAndNotTheAuthorBeforeIt(authorIsCached: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let series = try fixture("ao3_author_series")
        var holdsAuthor = !authorIsCached
        var holdsList = true
        var heard: [String] = []
        let host = try window(tab: .series, hears: { heard.append($0) }, loader: { url, _, _ in
            let isList = url.path.hasSuffix("/series")
            while isList ? holdsList : holdsAuthor { try await Task.sleep(for: .milliseconds(10)) }
            return .init(html: isList ? series : dashboard, isStale: false)
        })
        defer { host.close() }

        // Past the show delay, then past the author's own fade.
        try await Task.sleep(for: .milliseconds(500))
        holdsAuthor = false
        try await Task.sleep(for: .milliseconds(800))
        #expect(heard.isEmpty)

        holdsList = false
        try await wait { !heard.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard == ["Series loaded"])
    }

    /// Through the real button: the retry is the page's own request, so its line can
    /// show, and the list that lands is heard.
    @Test func tryAgainOnAFailedTabIsThePagesRequest() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let series = try fixture("ao3_author_series")
        var isOffline = true
        var isHeld = false
        var tokens: [UInt64?] = []
        var heard: [String] = []
        let host = try window(tab: .series, hears: { heard.append($0) }, loader: { url, _, _ in
            guard url.path.hasSuffix("/series") else { return .init(html: dashboard, isStale: false) }
            tokens.append(AO3PacingWaitScope.tokenID)
            if isOffline { throw Offline() }
            while isHeld { try await Task.sleep(for: .milliseconds(10)) }
            return .init(html: series, isStale: false)
        })
        defer { host.close() }

        #expect(try await host.read(until: "Try Again", attempts: 40).contains("Try Again"))
        isOffline = false
        isHeld = true
        #expect(try await host.activate("Try Again"))
        try await wait { tokens.count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        isHeld = false
        try await wait { !heard.isEmpty }
        #expect(heard == ["Series loaded"])
        #expect(tokens.count == 2)
        #expect(tokens.first != .some(nil))
        #expect(tokens.last == tokens.first)
    }

    /// Through the real row in About's Pseuds.
    @Test func choosingAPseudIsThePagesRequest() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let pseudDashboard = try fixture("ao3_author_pseud_dashboard")
        let about = try fixture("ao3_author_profile")
        var authorTokens: [UInt64?] = []
        var pseudTokens: [UInt64?] = []
        let host = try window(tab: .about, loader: { url, _, _ in
            if url.path.contains("/pseuds/") {
                pseudTokens.append(AO3PacingWaitScope.tokenID)
                return .init(html: pseudDashboard, isStale: false)
            }
            authorTokens.append(AO3PacingWaitScope.tokenID)
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        })
        defer { host.close() }

        #expect(try await host.read(until: "Avery Writes", attempts: 40).contains("Avery Writes"))
        #expect(try await host.activate("Avery Writes"))
        try await wait { !pseudTokens.isEmpty }
        let page = try #require(authorTokens.first ?? nil)
        #expect(pseudTokens.first == .some(page))
    }

    private func window(
        tab: AO3AuthorProfileTab, hears: @escaping (String) -> Void = { _ in },
        loader: @escaping AO3AuthorProfileModel.PageLoader
    ) throws -> SweepWindow {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        return try SweepWindow(root: AnyView(
            NavigationStack { AuthorProfileView(route: route, initialTab: tab, pageLoader: loader) }
                .environment(\.loadingHandoffAnnouncer, hears)
                .environment(AppRouter())
                .environment(AO3AuthService())
                .environment(ThemeManager())
                .environment(PrivacyGate())
                .environment(DownloadQueue())
                .environment(ActionToastCenter())
                .modelContainer(container)
        ), size: CGSize(width: 393, height: 800))
    }
    #endif

    private final class BundleAnchor {}

    private func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }
}
