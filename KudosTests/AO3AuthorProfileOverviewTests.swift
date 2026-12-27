import Foundation
import Testing
@testable import Kudos

struct AuthorProfileSeeAllTests {
    @Test func seeAllOnlyWhenSomethingIsHidden() {
        #expect(AuthorProfileSeeAll.isShown(visibleCount: 3, totalCount: 42, hasMore: false))
        #expect(AuthorProfileSeeAll.isShown(visibleCount: 3, totalCount: 3, hasMore: true))
        #expect(AuthorProfileSeeAll.isShown(visibleCount: 2, totalCount: nil, hasMore: true))
        #expect(!AuthorProfileSeeAll.isShown(visibleCount: 3, totalCount: 3, hasMore: false))
        #expect(!AuthorProfileSeeAll.isShown(visibleCount: 2, totalCount: 2, hasMore: false))
        #expect(!AuthorProfileSeeAll.isShown(visibleCount: 0, totalCount: 0, hasMore: false))
        #expect(!AuthorProfileSeeAll.isShown(visibleCount: 2, totalCount: nil, hasMore: false))
        #expect(!AuthorProfileSeeAll.isShown(visibleCount: 3, totalCount: 1, hasMore: false))
    }
}

@MainActor
struct AO3AuthorProfileOverviewTests {
    final class BundleAnchor {}

    private func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func parsesGiftsIndexAndRecognizesEmptyGiftsList() throws {
        let page = try AO3Client.parseAuthorWorksPage(fixture("ao3_author_gifts"), page: 1)
        #expect(page.works.count == 1)
        #expect(page.works.first?.id == 1001)
        #expect(page.works.first?.title == "Two Voices at Dawn")
        #expect(page.totalPages == 2)
        #expect(page.works.first?.giftRecipients == ["Avery_Archive"])

        let empty = try AO3Client.parseAuthorWorksPage(
            "<html><body><ul class='gift work index group'></ul></body></html>",
            page: 1
        )
        #expect(empty.works.isEmpty)
    }

    @Test func dashboardSidebarCountsMatchExactListPaths() throws {
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let baseHTML = try fixture("ao3_author_dashboard")
        let dashboardRange = try #require(baseHTML.range(of: "<div id=\"dashboard\">"))
        let headerRange = try #require(baseHTML.range(of: "<div class=\"primary header module\">"))
        #expect(dashboardRange.lowerBound < headerRange.lowerBound)
        let html = baseHTML.replacingOccurrences(
            of: "<div id=\"dashboard\">",
            with: """
            <div id="dashboard"><ul class="navigation actions">\
            <li><a href="/users/Avery_Archive/works">Works (42)</a></li>\
            <li><a href="/users/Avery_Archive/works/collected">Works in Collections (3)</a></li>\
            <li><a href="/users/Avery_Archive/series">Series (6)</a></li>\
            <li><a href="/users/Avery_Archive/bookmarks">Bookmarks (128)</a></li>\
            <li><a href="/users/Avery_Archive/gifts">Gifts (9)</a></li>\
            </ul>
            """
        )
        let header = try AO3Client.parseAuthorDashboard(html, route: route)
        #expect(header.listCount(for: .works, route: route) == 42)
        #expect(header.listCount(for: .collectedWorks, route: route) == 3)
        #expect(header.listCount(for: .series, route: route) == 6)
        #expect(header.listCount(for: .bookmarks, route: route) == 128)
        #expect(header.listCount(for: .gifts, route: route) == 9)
        #expect(header.actions.contains { $0.kind == .gifts })
    }

    @Test func dashboardCountedLinkWinsEvenWhenHeaderComesFirst() throws {
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let html = """
        <html><body><div class="user home">
        <div class="primary header module"><ul class="navigation actions">
        <li><a href="/users/Avery_Archive/works">Works</a></li>
        </ul></div>
        <div id="dashboard"><ul class="navigation actions">
        <li><a href="/users/Avery_Archive/works">Works (42)</a></li>
        </ul></div>
        </div></body></html>
        """
        let header = try AO3Client.parseAuthorDashboard(html, route: route)
        #expect(header.listCount(for: .works, route: route) == 42)
    }

    @Test func pseudGiftsUseTheUserLevelURLAndCount() throws {
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "NightShift"))
        #expect(route.contentURL(.gifts).absoluteString
            == "https://archiveofourown.org/users/Avery_Archive/gifts")

        let html = try fixture("ao3_author_dashboard").replacingOccurrences(
            of: "<div id=\"dashboard\">",
            with: """
            <div id="dashboard"><ul class="navigation actions">\
            <li><a href="/users/Avery_Archive/gifts">Gifts (9)</a></li>\
            </ul>
            """
        )
        let header = try AO3Client.parseAuthorDashboard(html, route: route)
        #expect(header.listCount(for: .gifts, route: route) == 9)
    }

    @Test func aboutIgnoresLocationMetadata() throws {
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let html = try fixture("ao3_author_profile").replacingOccurrences(
            of: "<dt>I joined on:</dt>",
            with: "<dt>Location</dt><dd>London</dd><dt>I joined on:</dt>"
        )
        let about = try AO3Client.parseAuthorAbout(html, route: route)
        #expect(about.joinedDate == "2014-03-12")
        #expect(!about.bio.plainText.contains("London"))
    }

    @Test func overviewSubtitleFormatsJoinedDateInAppStyleAndFallsBack() throws {
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let about = try AO3Client.parseAuthorAbout(fixture("ao3_author_profile"), route: route)
        let us = Locale(identifier: "en_US")
        #expect(
            AuthorProfileOverviewHeader.identitySubtitle(
                about: about,
                pseudCount: 2,
                route: route,
                locale: us
            ) == "Joined Mar 12, 2014 · 2 pseuds"
        )
        #expect(
            AuthorProfileOverviewHeader.identitySubtitle(
                about: about,
                pseudCount: 2,
                route: route,
                locale: Locale(identifier: "en_US@tz=ushnl")
            ) == "Joined Mar 12, 2014 · 2 pseuds"
        )
        #expect(
            AuthorProfileOverviewHeader.identitySubtitle(
                about: AO3AuthorAbout(joinedDate: "Spring 2014"),
                pseudCount: 2,
                route: route,
                locale: us
            ) == "Joined Spring 2014 · 2 pseuds"
        )
        #expect(
            AuthorProfileOverviewHeader.identitySubtitle(
                about: AO3AuthorAbout(joinedDate: "   "),
                pseudCount: 1,
                route: route,
                locale: us
            ) == nil
        )
    }

    @Test func overviewActivateLoadsDashboardAndAboutOnly() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        let about = try fixture("ao3_author_profile")
        var requests: [URL] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            requests.append(url)
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            if url.path.hasSuffix("/works") {
                return .init(html: works, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(requests.map(\.path) == [
            "/users/Avery_Archive",
            "/users/Avery_Archive/profile"
        ])
        #expect(model.about?.joinedDate == "2014-03-12")
        #expect(model.works.isEmpty)
        #expect(model.popularWorks.isEmpty)
        #expect(model.series.isEmpty)
        #expect(model.bookmarks.isEmpty)
    }

    @Test func overviewPopularSectionFetchesKudosSortWithoutClobberingWorks() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        let about = try fixture("ao3_author_profile")
        var requests: [URL] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            requests.append(url)
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            if url.path.hasSuffix("/works") {
                return .init(html: works, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        await model.waitForActiveLoad()
        let popular = try #require(requests.last)
        #expect(popular.path == "/users/Avery_Archive/works")
        let items = URLComponents(url: popular, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains { $0.name == "work_search[sort_column]" && $0.value == "kudos_count" })
        #expect(model.popularWorks.count == 3)
        #expect(model.works.isEmpty)
        #expect(model.popularPhase == .loaded)
    }

    @Test func overviewCancelDropsInFlightSectionLoad() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        let about = try fixture("ao3_author_profile")
        var popularStarted = false
        var popularCancelled = false
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                popularStarted = true
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    popularCancelled = true
                    throw error
                }
                return .init(html: works, isStale: false)
            }
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        while !popularStarted { await Task.yield() }
        model.cancel()
        for _ in 0..<200 where !popularCancelled { await Task.yield() }
        #expect(popularCancelled)
        #expect(model.popularWorks.isEmpty)
        #expect(model.popularPhase == .idle)
    }

    @Test func giftsTabStaysPairedWithGiftsScopeAcrossPseudChange() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let gifts = try fixture("ao3_author_gifts")
        var requests: [URL] = []
        let account = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "NightShift"))
        let model = AO3AuthorProfileModel(route: account) { url, _, _ in
            requests.append(url)
            return .init(
                html: url.path.hasSuffix("/gifts") ? gifts : dashboard,
                isStale: false
            )
        }
        let auth = AO3AuthService()
        model.applyInitialTab(.gifts)

        model.selectScope(pseud, auth: auth)
        await model.waitForActiveLoad()

        #expect(model.selectedTab == .gifts)
        #expect(model.worksScope == .gifts)
        #expect(requests.last?.path == "/users/Avery_Archive/gifts")
        #expect(model.works.count == 1)
    }

    @Test func refreshReloadsARequestedSectionThatItCancelled() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        let about = try fixture("ao3_author_profile")
        var popularAttempts = 0
        var firstAttemptStarted = false
        var firstAttemptCancelled = false
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                popularAttempts += 1
                if popularAttempts == 1 {
                    firstAttemptStarted = true
                    do {
                        try await Task.sleep(for: .seconds(2))
                    } catch {
                        firstAttemptCancelled = true
                        throw error
                    }
                }
                return .init(html: works, isStale: false)
            }
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        while !firstAttemptStarted { await Task.yield() }

        await model.refresh(auth: auth)

        #expect(firstAttemptCancelled)
        #expect(popularAttempts == 2)
        #expect(model.popularPhase == .loaded)
        #expect(model.popularWorks.count == 3)
    }

    /// A section that scrolls into view while the page is being read again asks for
    /// itself, and the page does not ask for it a second time.
    @Test(arguments: [true, false])
    func aSectionThatAppearsDuringAReloadIsAskedForOnce(isRefresh: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        let about = try fixture("ao3_author_profile")
        // A pseud switch reads About again only when the first read had not landed.
        var holdsAbout = !isRefresh
        var aboutRequests = 0
        var popularRequests = 0
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                popularRequests += 1
                return .init(html: works, isStale: false)
            }
            guard url.path.hasSuffix("/profile") else { return .init(html: dashboard, isStale: false) }
            aboutRequests += 1
            while holdsAbout { try await Task.sleep(for: .milliseconds(5)) }
            return .init(html: about, isStale: false)
        }
        let auth = AO3AuthService()
        func wait(until isDone: () -> Bool) async throws {
            for _ in 0..<400 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
        }
        model.activate(auth: auth)
        try await wait { aboutRequests == 1 }
        if isRefresh {
            await model.waitForActiveLoad()
            holdsAbout = true
            Task { await model.refresh(auth: auth) }
        } else {
            let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
            model.selectScope(pseud, auth: auth)
        }
        try await wait { aboutRequests == 2 }
        #expect(aboutRequests == 2)

        model.ensureSectionVisible(.popular, auth: auth)
        try await wait { popularRequests == 1 }
        holdsAbout = false
        await model.waitForActiveLoad()
        #expect(popularRequests == 1)
        #expect(model.popularPhase == .loaded)
    }

    @Test func failedSectionDoesNotRefetchOnReappearButExplicitRetryDoes() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var popularAttempts = 0
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                popularAttempts += 1
                throw AO3Error.server(status: 503)
            }
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()

        model.ensureSectionVisible(.popular, auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.popular, auth: auth)
        await model.waitForActiveLoad()
        #expect(popularAttempts == 1)

        model.retrySection(.popular, auth: auth)
        await model.waitForActiveLoad()
        #expect(popularAttempts == 2)
    }

    /// A pseud whose page fails takes the open sections with it. They do not ask again
    /// when they come back, so the retry has to, once each.
    @Test func aRetryAfterAFailedPseudSwitchAsksOnceForEachOpenSection() async throws {
        let dashboard = try fixture("ao3_author_dashboard").replacingOccurrences(of: "</body>", with: """
        <div id="user-series"><li class="series blurb"></li></div>
        <div id="user-bookmarks"><li class="bookmark blurb"></li></div>
        </body>
        """)
        let pages = [
            "works": try fixture("ao3_author_works"),
            "series": try fixture("ao3_author_series"),
            "bookmarks": try fixture("ao3_author_bookmarks"),
            "profile": try fixture("ao3_author_profile")
        ]
        var isOffline = false
        var asked: [String] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if isOffline { throw AO3Error.server(status: 503) }
            let name = url.lastPathComponent
            if pages[name] != nil { asked.append(name) }
            return .init(html: pages[name] ?? dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        let sections: [AuthorProfileOverviewSection] = [.popular, .series, .bookmarks]
        func appear() async {
            for section in sections { model.ensureSectionVisible(section, auth: auth) }
            await model.waitForActiveLoad()
        }
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        await appear()
        #expect(asked.sorted() == ["bookmarks", "profile", "series", "works"])

        isOffline = true
        let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
        model.selectScope(pseud, auth: auth)
        await model.waitForActiveLoad()
        guard case .failed = model.headerPhase else {
            Issue.record("Expected the pseud's page to fail, got \(model.headerPhase)")
            return
        }

        isOffline = false
        asked = []
        model.retry(auth: auth)
        await model.waitForActiveLoad()
        await appear()
        #expect(asked.filter { $0 != "profile" } == ["works", "series", "bookmarks"])
        #expect(model.popularPhase == .loaded)
        #expect(model.seriesPhase == .loaded)
        #expect(model.bookmarksPhase == .loaded)
    }

    enum Reload: CaseIterable, Sendable { case refresh, pseudSwitch, retry }

    /// Leaving the screen ends the reload where it is: no later page is asked for and no
    /// section is left loading, so each can ask for itself, once, on the way back.
    @Test(arguments: Reload.allCases, ["header", "profile", "works", "series"])
    func leavingDuringAReloadLeavesNoSectionLoading(reload: Reload, heldPage: String) async throws {
        let dashboard = try fixture("ao3_author_dashboard").replacingOccurrences(of: "</body>", with: """
        <div id="user-series"><li class="series blurb"></li></div>
        <div id="user-bookmarks"><li class="bookmark blurb"></li></div>
        </body>
        """)
        let pages = [
            "works": try fixture("ao3_author_works"),
            "series": try fixture("ao3_author_series"),
            "bookmarks": try fixture("ao3_author_bookmarks"),
            "profile": try fixture("ao3_author_profile")
        ]
        var isOffline = false
        // A refresh keeps what is on screen, so only empty sections can go back to loading.
        var sectionsFail = reload == .refresh
        var held: String?
        var asked: [String] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            let name = pages[url.lastPathComponent] == nil ? "header" : url.lastPathComponent
            asked.append(name)
            while held == name { try await Task.sleep(for: .milliseconds(5)) }
            if isOffline || (sectionsFail && !["header", "profile"].contains(name)) {
                throw AO3Error.server(status: 503)
            }
            return .init(html: pages[name] ?? dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        func open() async {
            model.activate(auth: auth)
            await model.waitForActiveLoad()
            for section in [AuthorProfileOverviewSection.about, .popular, .series, .bookmarks] {
                model.ensureSectionVisible(section, auth: auth)
            }
            await model.waitForActiveLoad()
        }
        func expectNothingLoading() {
            #expect(model.contentPhase != .loading)
            #expect(model.popularPhase != .loading)
            #expect(model.seriesPhase != .loading)
            #expect(model.bookmarksPhase != .loading)
        }
        await open()
        sectionsFail = false

        let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
        if reload == .retry {
            isOffline = true
            model.selectScope(pseud, auth: auth)
            await model.waitForActiveLoad()
            isOffline = false
        }
        held = heldPage
        asked = []
        switch reload {
        case .refresh: Task { await model.refresh(auth: auth) }
        case .pseudSwitch: model.selectScope(pseud, auth: auth)
        case .retry: model.retry(auth: auth)
        }
        for _ in 0..<400 where !asked.contains(heldPage) { try await Task.sleep(for: .milliseconds(5)) }
        model.cancel()
        // Long enough for the cancelled task to end.
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.last == heldPage)
        expectNothingLoading()

        held = nil
        asked = []
        await open()
        expectNothingLoading()
        #expect(Set(asked).count == asked.count, "\(asked)")
        if reload != .refresh {
            #expect(model.popularPhase == .loaded)
            #expect(model.seriesPhase == .loaded)
            #expect(model.bookmarksPhase == .loaded)
        }
    }

    /// A refresh stops a list still on its way, then cannot read the author's page: nobody
    /// reads that list now, so it says so instead of pulsing under the author kept on screen.
    @Test(arguments: [true, false])
    func aRefreshThatFailsLeavesNothingLoading(isOverview: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var isOffline = false
        var isWaiting = false
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: isOverview) { url, _, _ in
            if isOffline { throw AO3Error.server(status: 503) }
            if url.lastPathComponent == "works" {
                isWaiting = true
                try await Task.sleep(for: .seconds(30))
            }
            return .init(html: url.lastPathComponent == "profile" ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        if isOverview {
            await model.waitForActiveLoad()
            model.ensureSectionVisible(.popular, auth: auth)
        }
        for _ in 0..<400 where !isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        #expect((isOverview ? model.popularPhase : model.contentPhase) == .loading)

        isOffline = true
        await model.refresh(auth: auth)
        #expect(model.header != nil)
        guard case .failed = isOverview ? model.popularPhase : model.contentPhase else {
            Issue.record("Expected a failure, got \(model.popularPhase) and \(model.contentPhase)")
            return
        }
    }

    /// Leaving during the refresh of a list that is empty: it was read, so nothing asks for
    /// it on the way back, and it must not go back to a skeleton.
    @Test func leavingDuringTheRefreshOfAnEmptyListKeepsItEmpty() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        var isHeld = false
        var asked = 0
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route) { url, _, _ in
            guard url.lastPathComponent == "series" else { return .init(html: dashboard, isStale: false) }
            asked += 1
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            return .init(html: "<html><body><ul class='series index group'></ul></body></html>", isStale: false)
        }
        let auth = AO3AuthService()
        model.applyInitialTab(.series)
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(model.contentPhase == .loaded)

        isHeld = true
        Task { await model.refresh(auth: auth) }
        for _ in 0..<400 where asked < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.contentPhase == .loading)
        model.cancel()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(asked == 2)
        #expect(model.contentPhase == .loaded)
    }

    /// A mute (or a subscription) reads the author's page again. About, still on its way
    /// then, lands all the same, and each page is asked for as often as before.
    @Test(arguments: [false, true])
    func anAuthorActionLetsTheLoadOnItsWayEnd(leaves: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let confirm = try fixture("ao3_author_confirm_mute")
        var isHeld = true
        var hasSubmitted = false
        var asked: [String] = []
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "Reader", password: "pw")
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
        let action = CommentsView.muteAction(for: route, by: "Reader")
        let model = AO3AuthorProfileModel(route: route, overviewMode: true, pageLoader: { url, _, _ in
            if url == action.url { return .init(html: confirm, isStale: false) }
            let isAbout = url.lastPathComponent == "profile"
            asked.append(isAbout ? "about" : "author")
            while isAbout, isHeld { try await Task.sleep(for: .milliseconds(5)) }
            return .init(html: isAbout ? about : dashboard, isStale: false)
        }, moderationSubmitter: { form, _ in
            hasSubmitted = true
            return form.kind.successMessage
        })
        model.activate(auth: auth)
        for _ in 0..<400 where !asked.contains("about") { try await Task.sleep(for: .milliseconds(5)) }
        await model.beginModeration(action: action, auth: auth)
        let mute = Task { await model.confirmPendingModeration(auth: auth) }
        for _ in 0..<400 where !hasSubmitted { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        if leaves { model.cancel() }
        isHeld = false
        await mute.value
        await model.waitForActiveLoad()
        #expect(asked == (leaves ? ["author", "about"] : ["author", "about", "author"]))
        #expect(model.contentPhase == (leaves ? .idle : .loaded))
        #expect((model.about == nil) == leaves)
    }

    /// About appears as soon as the retried page lands, while the retry is reading it.
    @Test func aRetryAfterAFailedFirstOpenAsksOnceForAbout() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var isOffline = true
        var holdsAbout = true
        var aboutRequests = 0
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if isOffline { throw AO3Error.server(status: 503) }
            guard url.path.hasSuffix("/profile") else { return .init(html: dashboard, isStale: false) }
            aboutRequests += 1
            while holdsAbout { try await Task.sleep(for: .milliseconds(5)) }
            return .init(html: about, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        isOffline = false
        model.retry(auth: auth)
        for _ in 0..<400 where aboutRequests == 0 { try await Task.sleep(for: .milliseconds(5)) }
        model.ensureSectionVisible(.about, auth: auth)
        try await Task.sleep(for: .milliseconds(50))
        holdsAbout = false
        await model.waitForActiveLoad()
        #expect(aboutRequests == 1)
        #expect(model.about != nil)
    }

    @Test func overviewSeriesAndBookmarksKeepIndependentPhases() async throws {
        let dashboard = try fixture("ao3_author_dashboard").replacingOccurrences(
            of: "</body>",
            with: """
            <div id="user-series"><li class="series blurb"></li></div>
            <div id="user-bookmarks"><li class="bookmark blurb"></li></div>
            </body>
            """
        )
        let bookmarks = try fixture("ao3_author_bookmarks")
        let about = try fixture("ao3_author_profile")
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/series") {
                throw AO3Error.server(status: 503)
            }
            if url.path.hasSuffix("/bookmarks") {
                return .init(html: bookmarks, isStale: false)
            }
            if url.path.hasSuffix("/profile") {
                return .init(html: about, isStale: false)
            }
            return .init(html: dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        model.activate(auth: auth)
        await model.waitForActiveLoad()

        model.ensureSectionVisible(.series, auth: auth)
        await model.waitForActiveLoad()
        model.ensureSectionVisible(.bookmarks, auth: auth)
        await model.waitForActiveLoad()

        guard case .failed = model.seriesPhase else {
            Issue.record("Expected the Series section to keep its failure")
            return
        }
        #expect(model.bookmarksPhase == .loaded)
        #expect(!model.bookmarks.isEmpty)
    }

    @Test func mostKudosSeeAllLoadsAKudosSortedWorksURL() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let works = try fixture("ao3_author_works")
        var requests: [URL] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route) { url, _, _ in
            requests.append(url)
            return .init(
                html: url.path.hasSuffix("/works") ? works : dashboard,
                isStale: false
            )
        }
        model.applyInitialTab(.works)
        model.applyInitialWorksSort(.mostKudos)

        model.activate(auth: AO3AuthService())
        await model.waitForActiveLoad()

        let worksURL = try #require(requests.last)
        let items = URLComponents(url: worksURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(worksURL.path == "/users/Avery_Archive/works")
        #expect(items.contains { $0.name == "work_search[sort_column]" && $0.value == "kudos_count" })
    }
}
