import Foundation
import SwiftData
import Testing
@testable import Kudos

private final class OffMainActorParseBundleAnchor {}

/// Thread-safe recorder capturing `(label, isMainThread)` observations emitted
/// by `AO3HTMLParseTelemetry.onParse` from the cooperative thread pool.
private final class OffMainActorParseRecorder: @unchecked Sendable {
    nonisolated struct Event: Sendable {
        let label: String
        let isMainThread: Bool
    }

    private let lock = NSLock()
    private var recorded: [Event] = []

    nonisolated func record(label: String) {
        let onMain = Thread.isMainThread
        lock.lock()
        recorded.append(Event(label: label, isMainThread: onMain))
        lock.unlock()
    }

    nonisolated func events(matching label: String) -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        return recorded.filter { $0.label == label }
    }

    nonisolated func allEvents() -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

/// Independent `URLProtocol` stub for `AO3OffMainActorParsingTests` so tests
/// never share static state with any other suite.
private final class OffMainActorURLStub: URLProtocol, @unchecked Sendable {
    nonisolated struct Reply: Sendable {
        var status: Int = 200
        var body: String
        var headers: [String: String]?
        var finalURL: URL?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responder: (@Sendable (URLRequest) -> Reply)?

    static func reset(_ handler: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock()
        responder = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let handler = Self.responder
        Self.lock.unlock()

        guard let reply = handler?(request),
              let response = HTTPURLResponse(
                  url: reply.finalURL ?? url,
                  statusCode: reply.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: reply.headers
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// T-657: verifies that every AO3 HTML parse reached from `@MainActor` code
/// runs off the main thread on the cooperative thread pool and produces the
/// exact same parsed values as direct synchronous parsing on existing fixtures.
@Suite(.serialized)
@MainActor
struct AO3OffMainActorParsingTests {
    private static func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: OffMainActorParseBundleAnchor.self)
                .url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func makeClient() -> AO3Client {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OffMainActorURLStub.self]
        return AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { _ in }
        )
    }

    private static func makeSignedInAuth(username: String = "Avery_Archive") async -> AO3AuthService {
        let session = AO3Session(
            username: username,
            cookies: [
                AO3StoredCookie(
                    name: AO3RequestDefaults.sessionCookieName,
                    value: "test-session",
                    domain: ".archiveofourown.org",
                    path: "/",
                    expiresDate: Date().addingTimeInterval(3600),
                    isSecure: true,
                    isHTTPOnly: true
                )
            ]
        )
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(session: session),
            validator: MockAO3SessionValidator(result: .valid(session)),
            loginPerformer: MockAO3LoginPerformer(result: .success(session)),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(username: username),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.restoreSession()
        return auth
    }

    private static func expectOffMainActor(
        _ recorder: OffMainActorParseRecorder,
        label: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let hits = recorder.events(matching: label)
        #expect(!hits.isEmpty, "Expected parse label '\(label)' to run via parseOffMainActor",
                sourceLocation: sourceLocation)
        for hit in hits {
            #expect(!hit.isMainThread, "Expected '\(label)' to run off the main thread",
                    sourceLocation: sourceLocation)
        }
    }

    // MARK: - 1. Inbox (`Features/Account/AO3InboxModel.swift`)

    @Test func inboxModelParsesOffMainActorAndMatchesFixture() async throws {
        MainActor.assertIsolated()
        let html = try Self.fixture("ao3_inbox_manage")
        let expected = try AO3Client.parseInboxPage(html, page: 1)
        let auth = await Self.makeSignedInAuth(username: "tester")
        let model = AO3InboxModel(pageLoader: { _, _, _, _, _ in
            AO3AuthorProfileFetcher.Page(html: html, isStale: false)
        })
        model.syncAuthenticationContext(auth: auth)

        let recorder = OffMainActorParseRecorder()
        await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            await model.refresh(auth: auth)
        }

        Self.expectOffMainActor(recorder, label: "AO3InboxModel.parseInboxPage")
        #expect(model.phase == .loaded)
        #expect(model.items == expected.items)
        #expect(model.currentPage == expected.currentPage)
        #expect(model.totalPages == expected.totalPages)
        #expect(model.totalComments == expected.totalComments)
        #expect(model.unreadCount == expected.unreadCount)
        #expect(model.bulkForm == expected.bulkForm)
        #expect(model.filterForm == expected.filterForm)

        // Malformed HTML still surfaces `AO3Error.parse` on the main actor.
        let brokenModel = AO3InboxModel(pageLoader: { _, _, _, _, _ in
            AO3AuthorProfileFetcher.Page(html: "<html><body><p>Unexpected</p></body></html>", isStale: false)
        })
        brokenModel.syncAuthenticationContext(auth: auth)
        await brokenModel.refresh(auth: auth)
        #expect(brokenModel.phase == .failed(AO3Error.parse.errorDescription ?? ""))
    }

    // MARK: - 2. Account Inline Lists (`Features/Account/AccountComponents.swift`)

    @Test func accountWorksInlineSectionParsesAllListKindsOffMainActor() async throws {
        MainActor.assertIsolated()
        let bookmarksHTML = try Self.fixture("ao3_author_bookmarks")
        let subscriptionsHTML = try Self.fixture("ao3_subscriptions")
        let readingsHTML = try Self.fixture("ao3_readings")

        let expectedBookmarks = try AO3Client.parseBookmarksPage(bookmarksHTML, page: 1)
        let expectedSubscriptions = try AO3Client.parseSubscriptionsPage(subscriptionsHTML, page: 1)
        let expectedSearch = try AO3Client.parseSearchPage(readingsHTML, page: 1)

        let recorder = OffMainActorParseRecorder()
        let (bookmarks, subscriptions, search) = try await AO3HTMLParseTelemetry.$onParse.withValue(
            { recorder.record(label: $0) }
        ) {
            let bPage = try await AccountWorksInlineSection.parse(bookmarksHTML, kind: .bookmarks, page: 1)
            let sPage = try await AccountWorksInlineSection.parse(subscriptionsHTML, kind: .subscriptions, page: 1)
            let mPage = try await AccountWorksInlineSection.parse(readingsHTML, kind: .markedForLater, page: 1)
            return (bPage, sPage, mPage)
        }

        Self.expectOffMainActor(recorder, label: "AccountWorksInlineSection.bookmarks")
        Self.expectOffMainActor(recorder, label: "AccountWorksInlineSection.subscriptions")
        Self.expectOffMainActor(recorder, label: "AccountWorksInlineSection.search")

        #expect(bookmarks.works == expectedBookmarks.works)
        #expect(bookmarks.totalPages == expectedBookmarks.totalPages)
        #expect(subscriptions.works == expectedSubscriptions.works)
        #expect(subscriptions.totalPages == expectedSubscriptions.totalPages)
        #expect(search.works == expectedSearch.works)
        #expect(search.totalPages == expectedSearch.totalPages)
    }

    // MARK: - 3. Series Detail (`Features/Authors/AO3SeriesDetailView.swift`)

    @Test func seriesDetailParsesWorksHeaderAndSubscriptionOffMainActor() async throws {
        MainActor.assertIsolated()
        let html = try Self.fixture("ao3_demo_dawn_series")
        let expectedWorks = try AO3Client.parseAuthorWorksPage(html, page: 1)
        let expectedHeader = AO3ParsedSeries.parse(
            html: html,
            ao3SeriesID: 321,
            pageWorkIDs: expectedWorks.works.map(\.id),
            isWholeList: expectedWorks.currentPage >= expectedWorks.totalPages
        )
        let expectedSubscribed = AO3Client.parseSubscription(from: html).isSubscribed

        let recorder = OffMainActorParseRecorder()
        let parsed = try await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            try await AO3SeriesDetailView.parseSeriesPage(
                html,
                seriesID: 321,
                page: 1,
                isLoggedIn: true
            )
        }

        Self.expectOffMainActor(recorder, label: "AO3SeriesDetailView.parseSeriesPage")
        #expect(parsed.worksPage.works == expectedWorks.works)
        #expect(parsed.worksPage.totalPages == expectedWorks.totalPages)
        #expect(parsed.header == expectedHeader)
        #expect(parsed.isSubscribed == expectedSubscribed)

        await #expect(throws: AO3Error.parse) {
            _ = try await AO3SeriesDetailView.parseSeriesPage(
                "<html><body><div>not a series</div></body></html>",
                seriesID: 321,
                page: 1,
                isLoggedIn: false
            )
        }
    }

    // MARK: - 4. Author Profile Service (`Services/AO3AuthorProfileService.swift`)

    @Test func authorProfileModelParsesAllTabsStatsModerationAndPreloadedOffMainActor() async throws {
        MainActor.assertIsolated()
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")

        let dashboardHTML = try Self.fixture("ao3_author_dashboard")
        let worksHTML = try Self.fixture("ao3_author_works")
        let seriesHTML = try Self.fixture("ao3_author_series")
        let bookmarksHTML = try Self.fixture("ao3_author_bookmarks")
        let aboutHTML = try Self.fixture("ao3_author_profile")
        let statsHTML = try Self.fixture("ao3_user_stats")
        let blockHTML = try Self.fixture("ao3_author_confirm_block")

        let expectedHeader = try AO3Client.parseAuthorDashboard(dashboardHTML, route: route)
        let expectedWorks = try AO3Client.parseAuthorWorksPage(worksHTML, page: 1)
        let expectedSeries = try AO3Client.parseAuthorSeriesPage(seriesHTML, page: 1)
        let expectedBookmarks = try AO3Client.parseAuthorBookmarksPage(bookmarksHTML, page: 1)
        let expectedAbout = try AO3Client.parseAuthorAbout(aboutHTML, route: route)
        let expectedStats = try AO3Client.parseUserStats(from: statsHTML)

        let blockURL = URL(string: "https://archiveofourown.org/users/Avery_Archive/blocked/users/confirm_block")!
        let expectedModeration = try AO3Client.parseAuthorModerationForm(
            blockHTML,
            referer: blockURL,
            webKind: .block,
            targetUsername: route.username
        )

        let model = AO3AuthorProfileModel(route: route) { url, _, _ in
            let path = url.path
            let html: String
            if path.hasSuffix("/stats") {
                html = statsHTML
            } else if path.hasSuffix("/works") {
                html = worksHTML
            } else if path.hasSuffix("/series") {
                html = seriesHTML
            } else if path.hasSuffix("/bookmarks") {
                html = bookmarksHTML
            } else if path.hasSuffix("/profile") {
                html = aboutHTML
            } else if path.contains("confirm_block") {
                html = blockHTML
            } else {
                html = dashboardHTML
            }
            return AO3AuthorProfileFetcher.Page(html: html, isStale: false)
        }

        let recorder = OffMainActorParseRecorder()
        await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            model.activate(auth: auth)
            await model.waitForActiveLoad()

            model.selectTab(.series, auth: auth)
            await model.waitForActiveLoad()

            model.selectTab(.bookmarks, auth: auth)
            await model.waitForActiveLoad()

            model.selectTab(.about, auth: auth)
            await model.waitForActiveLoad()

            await model.beginModeration(
                action: AO3AuthorWebAction(label: "Block", url: blockURL, kind: .block),
                auth: auth
            )
        }

        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorDashboard")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorWorksPage")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseUserStats")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorSeriesPage")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorBookmarksPage")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorAbout")
        Self.expectOffMainActor(recorder, label: "AO3AuthorProfileModel.parseAuthorModerationForm")

        #expect(model.header?.identity == expectedHeader.identity)
        #expect(model.works == expectedWorks.works)
        #expect(model.series == expectedSeries.series)
        #expect(model.bookmarks == expectedBookmarks.bookmarks)
        #expect(model.about == expectedAbout)
        #expect(model.stats == expectedStats)
        #expect(model.pendingModerationForm == expectedModeration)

        // Overview popular section + preloaded works + cached avatar lookup
        let signedOutAuth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: MockAO3SessionValidator(result: .expired),
            loginPerformer: MockAO3LoginPerformer(result: .failure(.invalidCredentials("Signed out"))),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await signedOutAuth.restoreSession()

        let preloadedModel = AO3AuthorProfileModel(
            route: route,
            pageLoader: { _, _, _ in AO3AuthorProfileFetcher.Page(html: dashboardHTML, isStale: false) },
            preloadedWorksHTML: worksHTML
        )
        let overviewModel = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/profile") {
                return AO3AuthorProfileFetcher.Page(html: aboutHTML, isStale: false)
            }
            if url.path.hasSuffix("/works") {
                return AO3AuthorProfileFetcher.Page(html: worksHTML, isStale: false)
            }
            return AO3AuthorProfileFetcher.Page(html: dashboardHTML, isStale: false)
        }

        let cacheKey = AO3AuthorPageCache.Key(
            url: route.dashboardURL,
            authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        )
        await AO3AuthorPageCache.shared.insert(dashboardHTML, for: cacheKey)
        defer { Task { await AO3AuthorPageCache.shared.removeValue(for: cacheKey) } }

        let extraRecorder = OffMainActorParseRecorder()
        let avatarURL = await AO3HTMLParseTelemetry.$onParse.withValue({ extraRecorder.record(label: $0) }) {
            preloadedModel.activate(auth: signedOutAuth)
            await preloadedModel.waitForActiveLoad()

            overviewModel.activate(auth: signedOutAuth)
            await overviewModel.waitForActiveLoad()
            overviewModel.ensureSectionVisible(.popular, auth: signedOutAuth)
            await overviewModel.waitForActiveLoad()

            return await AO3AuthorProfileFetcher.cachedDashboardAvatarURL(for: route, auth: auth)
        }

        Self.expectOffMainActor(extraRecorder, label: "AO3AuthorProfileModel.parseAuthorWorksPage.preloaded")
        Self.expectOffMainActor(extraRecorder, label: "AO3AuthorProfileModel.parseAuthorWorksPage.popular")
        Self.expectOffMainActor(extraRecorder, label: "AO3AuthorProfileFetcher.parseAuthorDashboard")
        #expect(preloadedModel.works == expectedWorks.works)
        #expect(overviewModel.popularWorks == expectedWorks.works)
        #expect(avatarURL == expectedHeader.identity.avatarURL)
    }

    // MARK: - 5. AuthorNewestWorkStore & SavedSeriesWeeklyCheck

    @Test func authorNewestWorkStoreAndWeeklySeriesCheckParseOffMainActor() async throws {
        MainActor.assertIsolated()
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")
        let worksHTML = try Self.fixture("ao3_author_works")
        let expectedNewest = try AO3Client.parseAuthorWorksPage(worksHTML, page: 1).works.first
        let url = try #require(AuthorNewestWorkStore.newestWorkURL(username: "OffMainAuthor"))
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        let cacheKey = AO3AuthorPageCache.Key(url: url, authenticationScope: scope)

        AuthorNewestWorkStore.removeAll()
        await AO3AuthorPageCache.shared.insert(worksHTML, for: cacheKey)
        defer {
            AuthorNewestWorkStore.removeAll()
            Task { await AO3AuthorPageCache.shared.removeValue(for: cacheKey) }
        }

        let seriesHTML = try Self.fixture("ao3_demo_dawn_series")
        let expectedPage = try AO3Client.parseSearchPage(seriesHTML, page: 1)
        let expectedSeries = try #require(AO3ParsedSeries.parse(
            html: seriesHTML,
            ao3SeriesID: 321,
            pageWorkIDs: expectedPage.works.map(\.id),
            isWholeList: false
        ))

        let schema = Schema([SavedSeries.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let context = ModelContext(container)
        context.insert(SavedSeries(ao3SeriesID: 321, checkedAt: .distantPast))
        let defaults = UserDefaults(suiteName: "t657.\(UUID().uuidString)")!
        defaults.set(true, forKey: SavedSeriesWeeklyCheck.enabledKey)

        let recorder = OffMainActorParseRecorder()
        let fetchedWork = await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            let work = await AuthorNewestWorkStore.newestWork(username: "OffMainAuthor", auth: auth)
            await SavedSeriesWeeklyCheck.run(
                in: context,
                mail: { (false, []) },
                isScreenActive: { true },
                defaults: defaults,
                sleep: { _ in },
                isHeld: { false },
                fetch: { _ in seriesHTML }
            )
            return work
        }

        Self.expectOffMainActor(recorder, label: "AuthorNewestWorkStore.parseAuthorWorksPage")
        Self.expectOffMainActor(recorder, label: "SavedSeriesWeeklyCheck.parseSeriesPage")
        #expect(fetchedWork == expectedNewest)

        let saved = try #require(SavedSeriesStore.series(for: 321, in: context))
        #expect(saved.title == expectedSeries.title)
        #expect(saved.partCount == expectedSeries.partCount)
        #expect(saved.wordCount == expectedSeries.wordCount)
        #expect(saved.isComplete == expectedSeries.isComplete)
        // `ao3_demo_dawn_series` lists 2 of 3 parts, so `hasCompleteWorkList` is false.
        #expect(saved.partWorkIDs.isEmpty)
    }

    // MARK: - 6. Stats & Preferences (`AO3Client+Stats.swift`, `AO3PreferencesActions.swift`)

    @Test func statsAndPreferencesParseOffMainActorAndMatchFixtures() async throws {
        MainActor.assertIsolated()
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")
        let client = Self.makeClient()

        let statsHTML = try Self.fixture("ao3_user_stats")
        let prefsHTML = try Self.fixture("ao3_preferences")
        let helpHTML = try Self.fixture("ao3_help_preferences_privacy")
        let helpRef = AO3PreferenceHelpRef(
            title: "Privacy",
            url: URL(string: "https://archiveofourown.org/help/preferences-privacy.html")!
        )

        OffMainActorURLStub.reset { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/stats") { return .init(body: statsHTML) }
            if path.hasSuffix("/preferences") { return .init(body: prefsHTML) }
            if path.contains("/help/") { return .init(body: helpHTML) }
            return .init(status: 404, body: "")
        }

        let expectedStats = try AO3Client.parseUserStats(from: statsHTML)
        let expectedPrefs = try AO3Client.parsePreferencesForm(from: prefsHTML)
        let expectedHelp = try AO3Client.parseHelpPage(from: helpHTML, sourceURL: helpRef.url)

        let recorder = OffMainActorParseRecorder()
        let (stats, prefs, help) = try await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            let stats = try await auth.loadUserStats(using: client)
            let prefs = try await auth.loadPreferences(using: client)
            let help = try await auth.loadPreferenceHelp(helpRef, using: client)
            return (stats, prefs, help)
        }

        Self.expectOffMainActor(recorder, label: "AO3AuthService.parseUserStats")
        Self.expectOffMainActor(recorder, label: "AO3PreferencesActions.parsePreferencesForm")
        Self.expectOffMainActor(recorder, label: "AO3PreferencesActions.parseHelpPage")
        #expect(stats == expectedStats)
        #expect(prefs == expectedPrefs)
        #expect(help == expectedHelp)
    }

    // MARK: - 7. Write & Work Actions (`AO3WriteActions.swift`, `AO3WorkActions.swift`)

    @Test func writeAndWorkActionsParseOffMainActorAndMatchFixtures() async throws {
        MainActor.assertIsolated()
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")
        let client = Self.makeClient()

        let workHTML = try Self.fixture("ao3_work_bookmarked_subscribed")
        let manageHTML = try Self.fixture("ao3_demo_series_manage")

        OffMainActorURLStub.reset { request in
            let path = request.url?.path ?? ""
            if path.contains("/works/45053872") { return .init(body: workHTML) }
            if path.hasSuffix("/manage") { return .init(body: manageHTML) }
            return .init(status: 404, body: "")
        }

        let expectedBookmark = AO3Client.parseExistingBookmark(from: workHTML)
        let expectedSubscribed = AO3Client.parseSubscription(from: workHTML).isSubscribed
        let expectedManage = try AO3Client.parseSeriesManagePage(from: manageHTML)

        let recorder = OffMainActorParseRecorder()
        let (actionStates, manage) = try await AO3HTMLParseTelemetry.$onParse.withValue(
            { recorder.record(label: $0) }
        ) {
            let states = try await auth.workActionStates(workID: 45_053_872, using: client)
            let rows = try await auth.loadSeriesManagePage(seriesID: 321, using: client)
            return (states, rows)
        }

        Self.expectOffMainActor(recorder, label: "AO3WriteActions.parseCSRFToken")
        Self.expectOffMainActor(recorder, label: "AO3WriteActions.parseWorkActionStates")
        Self.expectOffMainActor(recorder, label: "AO3WorkActions.parseSeriesManagePage")
        #expect(actionStates.existingBookmark == expectedBookmark)
        #expect(actionStates.isSubscribed == expectedSubscribed)
        #expect(manage == expectedManage)
    }

    // MARK: - 8. Writing Requests (`AO3WritingRequestActions.swift`)

    @Test func writingRequestActionsParseOffMainActorAndMatchFixtures() async throws {
        MainActor.assertIsolated()
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")
        let client = Self.makeClient()

        let creatorshipsHTML = try Self.fixture("ao3_creatorships")
        let giftsHTML = try Self.fixture("ao3_gifts_accepted")
        let relatedHTML = try Self.fixture("ao3_demo_related_works")
        let orphanHTML = try Self.fixture("ao3_orphan_work")
        let importHTML = try Self.fixture("ao3_work_import_form")

        OffMainActorURLStub.reset { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/creatorships") { return .init(body: creatorshipsHTML) }
            if path.hasSuffix("/gifts") { return .init(body: giftsHTML) }
            if path.hasSuffix("/related_works") { return .init(body: relatedHTML) }
            if path.hasSuffix("/orphans/new") { return .init(body: orphanHTML) }
            if path.hasSuffix("/works/new") { return .init(body: importHTML) }
            return .init(status: 404, body: "")
        }

        let expectedCreatorships = try AO3Client.parseCoCreatorRequests(from: creatorshipsHTML, page: 1)
        let expectedGifts = try AO3Client.parseGiftsPage(from: giftsHTML, refused: false, page: 1)
        let expectedRelated = try AO3Client.parseRelatedWorks(from: relatedHTML)
        let expectedOrphan = try AO3Client.parseOrphanForm(from: orphanHTML, target: .work(424_242))
        let expectedImport = try AO3Client.parseImportForm(from: importHTML)

        let recorder = OffMainActorParseRecorder()
        try await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            let creatorships = try await auth.loadCoCreatorRequests(page: 1, using: client)
            let gifts = try await auth.loadGifts(refused: false, page: 1, using: client)
            let related = try await auth.loadRelatedWorks(using: client)
            let orphan = try await auth.loadOrphanForm(.work(424_242), using: client)
            let importForm = try await auth.loadImportForm(using: client)

            #expect(creatorships == expectedCreatorships)
            #expect(gifts == expectedGifts)
            #expect(related == expectedRelated)
            #expect(orphan == expectedOrphan)
            #expect(importForm == expectedImport)
        }

        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.checkSessionHTML")
        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.parseCoCreatorRequests")
        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.parseGiftsPage")
        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.parseRelatedWorks")
        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.parseOrphanForm")
        Self.expectOffMainActor(recorder, label: "AO3WritingRequestActions.parseImportForm")
    }

    // MARK: - 9. Collection & Challenge Actions (`AO3CollectionActions.swift`, `AO3ChallengeActions.swift`)

    @Test func collectionAndChallengeActionsParseOffMainActorAndMatchFixtures() async throws {
        MainActor.assertIsolated()
        let auth = await Self.makeSignedInAuth(username: "Avery_Archive")
        let client = Self.makeClient()

        let collectionItemsHTML = try Self.fixture("ao3_collection_items")
            .replacingOccurrences(
                of: "</head>",
                with: #"<meta name="csrf-token" content="csrf-item"></head>"#
            )
        let challengeSettingsHTML = try Self.fixture("ao3_challenge_settings")
        let challengeForm = try AO3Client.parseChallengeSettingsForm(
            challengeSettingsHTML, slug: "fest", kind: .giftExchange
        )

        OffMainActorURLStub.reset { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" {
                if path.contains("gift_exchange") {
                    return .init(
                        status: 200,
                        body: #"<div class="flash notice">Challenge was successfully updated.</div>"#
                            + challengeSettingsHTML
                    )
                }
                return .init(status: 200, body: #"<div class="flash notice">Collection items updated!</div>"#)
            }
            if path.contains("gift_exchange/edit") {
                return .init(body: #"<html><head><meta name="csrf-token" content="challenge-csrf"></head></html>"#)
            }
            if path.hasSuffix("/items") { return .init(body: collectionItemsHTML) }
            return .init(status: 404, body: "")
        }

        let recorder = OffMainActorParseRecorder()
        let outcome = try await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            let itemDraft = AO3CollectionItemDraft(
                itemID: 42,
                creatorApproval: nil,
                moderatorApproval: .approved,
                isUnrevealed: false,
                isAnonymous: false,
                remove: false
            )
            try await auth.updateCollectionItems(slug: "fest", drafts: [itemDraft], using: client)
            return try await auth.updateChallengeSettings(
                challengeForm,
                expectedGeneration: auth.sessionGeneration,
                using: client
            )
        }

        if case let .saved(_, savedForm) = outcome {
            #expect(savedForm.collectionSlug == challengeForm.collectionSlug)
        } else {
            Issue.record("Expected challenge settings update to succeed")
        }
        Self.expectOffMainActor(recorder, label: "AO3CollectionActions.parseCollectionItemsPage")
        Self.expectOffMainActor(recorder, label: "AO3ChallengeActions.parseChallengeSettingsForm")
    }

    // MARK: - 7. Session Validator (`Services/AO3AuthService.swift`)

    @Test func liveSessionValidatorInspectsHTMLOffMainActor() async throws {
        MainActor.assertIsolated()
        let loggedInHTML = try Self.fixture("ao3_logged_in")
        let loggedOutHTML = try Self.fixture("ao3_logged_out")

        let recorder = OffMainActorParseRecorder()
        let (signedIn, signedOut) = await AO3HTMLParseTelemetry.$onParse.withValue({ recorder.record(label: $0) }) {
            let inResult = await LiveAO3SessionValidator.inspectSessionHTML(loggedInHTML)
            let outResult = await LiveAO3SessionValidator.inspectSessionHTML(loggedOutHTML)
            return (inResult, outResult)
        }

        Self.expectOffMainActor(recorder, label: "LiveAO3SessionValidator.inspectHTML")
        #expect(signedIn.isAO3Page)
        #expect(signedIn.isLoggedIn)
        #expect(signedIn.username == LiveAO3SessionValidator.username(in: loggedInHTML))
        #expect(signedOut.isAO3Page)
        #expect(!signedOut.isLoggedIn)
        #expect(signedOut.username == nil)
    }
}
