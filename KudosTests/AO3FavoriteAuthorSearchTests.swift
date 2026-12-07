import Foundation
import Testing
@testable import Kudos

private final class FavoriteAuthorSearchFixtureAnchor {}

private final class FavoriteAuthorSearchStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests: [URLRequest] = []
    private static var handler: (@Sendable (URLRequest) -> (Int, Data))?

    static func reset(handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        lock.lock()
        requests = []
        self.handler = handler
        lock.unlock()
    }

    static var sent: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let current = Self.handler
        Self.lock.unlock()

        let url = request.url ?? URL(string: "https://archiveofourown.org/")!
        let (status, body) = current?(request) ?? (500, Data())
        guard let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// T-662: Batched `/works/search` newest-work prefetch for Favorites → Authors.
/// Every fixture and query assertion cites otwcode/otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740`.
@MainActor
@Suite(.serialized)
struct AO3FavoriteAuthorSearchTests {
    private static let emptySearchResultsHTML = """
    <html><body><div id="main" class="works-search region">
      <h2 class="heading">Search Results</h2>
      <h4 class="heading">You searched for: user_ids:(999)</h4>
      <p>No results found. You may want to edit your search to make it less specific.</p>
    </div></body></html>
    """

    private static let syntaxErrorSearchHTML = """
    <html><body>
      <div class="flash error">Your search failed because of a syntax error. Please try again.</div>
      <div id="main" class="works-search region">
        <h2 class="heading">Search Results</h2>
        <p>No results found. You may want to edit your search to make it less specific.</p>
      </div>
    </body></html>
    """

    /// Same two works for Ada as the fixture, ordered by `revised_at desc` so older WIP 3002
    /// (revised 06 Dec 2026) outranks newer posted 3001 (posted 01 Dec 2026). Used by the
    /// sort-aware stub so reverting `searchURL` to `revised_at` fails the cached-work assertion.
    private static let revisedAtOrderedSearchHTML = """
    <html><body><div id="main" class="works-search region">
      <h2 class="heading">Search Results</h2>
      <h4 class="heading">You searched for: user_ids:(101 OR 102) sort by: date updated descending</h4>
      <h3 class="heading">2 Found</h3>
      <ol class="work index group">
        <li id="work_3002" class="work blurb group" role="article">
          <div class="header module">
            <h4 class="heading">
              <a href="/works/3002">Two Lanterns</a> by
              <a rel="author" href="/users/ada/pseuds/ada">ada</a>,
              <a rel="author" href="/users/bea/pseuds/bea">bea</a>
            </h4>
            <h5 class="fandoms heading"><a class="tag" href="/tags/Original%20Work/works">Original Work</a></h5>
            <p class="datetime">06 Dec 2026</p>
          </div>
          <dl class="stats"><dt class="words">Words:</dt><dd class="words">15,200</dd></dl>
        </li>
        <li id="work_3001" class="work blurb group" role="article">
          <div class="header module">
            <h4 class="heading">
              <a href="/works/3001">Midnight Tide</a> by
              <a rel="author" href="/users/ada/pseuds/dark_ada">dark_ada (ada)</a>
            </h4>
            <h5 class="fandoms heading"><a class="tag" href="/tags/Original%20Work/works">Original Work</a></h5>
            <p class="datetime">01 Dec 2026</p>
          </div>
          <dl class="stats"><dt class="words">Words:</dt><dd class="words">8,400</dd></dl>
        </li>
      </ol>
    </div></body></html>
    """

    // MARK: - Query construction & batching (1, 25, 26 authors)

    @Test func queryStringAndURLForOneTwentyFiveAndTwentySixAuthors() throws {
        // 1 author → 1 batch
        let oneTarget = [AO3FavoriteAuthorSearch.AuthorTarget(username: "ada", userID: 42)]
        let oneBatches = AO3FavoriteAuthorSearch.batches(for: oneTarget)
        try #require(oneBatches.count == 1)
        #expect(oneBatches[0].authors == oneTarget)
        #expect(AO3FavoriteAuthorSearch.queryString(for: oneBatches[0]) == "user_ids:(42)")
        let oneURL = try #require(AO3FavoriteAuthorSearch.searchURL(for: oneBatches[0]))
        let oneParams = try queryItems(from: oneURL)
        let perAuthorURL = try #require(AuthorNewestWorkStore.newestWorkURL(username: "ada"))
        let perAuthorSort = try queryItems(from: perAuthorURL)["work_search[sort_column]"]
        #expect(oneURL.path == "/works/search")
        #expect(oneParams["work_search[query]"] == "user_ids:(42)")
        #expect(oneParams["work_search[sort_column]"] == "created_at")
        #expect(oneParams["work_search[sort_column]"] == perAuthorSort)
        #expect(oneParams["work_search[sort_direction]"] == "desc")
        #expect(oneParams["page"] == "1")
        #expect(oneParams["view_adult"] == nil)

        // 25 authors → 1 batch
        let twentyFive = (1 ... 25).map {
            AO3FavoriteAuthorSearch.AuthorTarget(username: "author_\($0)", userID: $0)
        }
        let twentyFiveBatches = AO3FavoriteAuthorSearch.batches(for: twentyFive)
        try #require(twentyFiveBatches.count == 1)
        let expected25 = "user_ids:(" + (1 ... 25).map(String.init).joined(separator: " OR ") + ")"
        #expect(AO3FavoriteAuthorSearch.queryString(for: twentyFiveBatches[0]) == expected25)

        // 26 authors → 2 batches (25 + 1)
        let twentySix = twentyFive + [
            AO3FavoriteAuthorSearch.AuthorTarget(username: "author_26", userID: 26)
        ]
        let twentySixBatches = AO3FavoriteAuthorSearch.batches(for: twentySix)
        try #require(twentySixBatches.count == 2)
        #expect(twentySixBatches[0].authors.count == 25)
        #expect(
            twentySixBatches[1].authors
                == [AO3FavoriteAuthorSearch.AuthorTarget(username: "author_26", userID: 26)]
        )
        #expect(AO3FavoriteAuthorSearch.queryString(for: twentySixBatches[0]) == expected25)
        #expect(AO3FavoriteAuthorSearch.queryString(for: twentySixBatches[1]) == "user_ids:(26)")
    }

    /// Mirrors otwarchive `212662125a` `QueryCleaner#clean` → `WorkSearchForm#process_options`
    /// → `WorkQuery#escape_slashes`, proving the positive parenthesised OR group reaches ES intact.
    @Test func emittedQuerySurvivesOtwarchiveQueryCleanerAndWorkSearchForm() throws {
        let batch = try #require(
            AO3FavoriteAuthorSearch.batches(for: [
                .init(username: "ada", userID: 101),
                .init(username: "bea", userID: 102),
                .init(username: "cora", userID: 103)
            ]).first
        )
        let url = try #require(AO3FavoriteAuthorSearch.searchURL(for: batch))
        let rawQuery = try #require(try queryItems(from: url)["work_search[query]"])

        for term in ["word", "kudo", "comment", "bookmark", "hit"] {
            let regex = try NSRegularExpression(
                pattern: "\(term)s?\\s*(?:_?count)?\\s*:?\\s*((?:<|>|=|:)\\s*\\d+(?:-\\d+)?)",
                options: [.caseInsensitive]
            )
            #expect(regex.firstMatch(in: rawQuery, range: NSRange(rawQuery.startIndex..., in: rawQuery)) == nil)
        }
        let sortRegex = try NSRegularExpression(
            pattern: "sort(?:ed)?\\s*(?:by)?\\s*:?\\s*(<|>|=|:)\\s*(\\w+)\\s*(ascending|descending)?",
            options: [.caseInsensitive]
        )
        #expect(sortRegex.firstMatch(in: rawQuery, range: NSRange(rawQuery.startIndex..., in: rawQuery)) == nil)
        #expect(!rawQuery.contains("/"))
        #expect(!rawQuery.contains(" -"))
        #expect(rawQuery == "user_ids:(101 OR 102 OR 103)")
    }

    // MARK: - Results-page fixture → newest work per author (2 works, pseud, co-author, invisible)

    @Test func resultsPageFixtureResolvesNewestWorkPerAuthorIncludingTwoWorksPseudAndCoAuthor() throws {
        let html = try loadSearchResultsFixture()
        let page = try AO3Client.parseUpdateSearchPage(html, page: 1)
        let batch = try #require(
            AO3FavoriteAuthorSearch.batches(for: [
                .init(username: "Ada", userID: 101),
                .init(username: "bea", userID: 102),
                .init(username: "cora", userID: 103),
                .init(username: "dax", userID: 104),
                .init(username: "eve", userID: 105)
            ]).first
        )

        let resolution = AO3FavoriteAuthorSearch.resolve(batch: batch, page: page)
        // Fixture orders by created_at desc: Ada's newer posted 3001 (01 Dec 2026, pseud dark_ada)
        // precedes older WIP 3002 revised more recently (06 Dec 2026, co-authored with bea).
        let work3001 = try #require(page.works.first { $0.id == 3001 })
        let work3002 = try #require(page.works.first { $0.id == 3002 })
        #expect(work3001.dateUpdated == "01 Dec 2026")
        #expect(work3002.dateUpdated == "06 Dec 2026")
        #expect(resolution.newestByUsername["ada"]?.id == 3001)
        // Bea's co-authored 3002 precedes older solo 3003 (04 Nov 2026): co-authored 3002 wins.
        #expect(resolution.newestByUsername["bea"]?.id == 3002)
        // Cora and Dax share co-authored 3004: both authors receive 3004.
        #expect(resolution.newestByUsername["cora"]?.id == 3004)
        #expect(resolution.newestByUsername["dax"]?.id == 3004)
        // Eve was absent from results: falls back to per-author fetch.
        #expect(resolution.newestByUsername["eve"] == nil)
        #expect(resolution.fallbackUsernames == ["eve"])

        // Search-invisible author must keep per-author path even if an older public work appeared.
        let invisibleResolution = AO3FavoriteAuthorSearch.resolve(
            batch: batch,
            page: page,
            invisibleUsernames: ["ada"]
        )
        #expect(invisibleResolution.newestByUsername["ada"] == nil)
        #expect(invisibleResolution.fallbackUsernames == ["Ada", "eve"])
    }

    // MARK: - Passive user ID capture from author pages (subscribe form & About profile)

    @Test func passiveUserIDCaptureFromDashboardSubscribeFormAndProfileWithoutExtraRequests() async throws {
        let (defaults, cleanup) = try makeIsolatedDefaults()
        defer { cleanup() }

        // Real AO3 users/show.html.erb has NO dl.meta user ID; it carries subscription[subscribable_id]
        // in users/_header_navigation.html.erb → subscriptions/_form.html.erb (otwarchive 212662125a).
        let subscribeDashboardHTML = """
        <html><body><div class="user home">
          <div class="primary header module">
            <h2 class="heading">Ada</h2>
            <ul class="navigation actions" role="navigation">
              <li>
                <form class="ajax-create-destroy" action="/users/reader/subscriptions" method="post">
                  <input type="hidden" name="subscription[subscribable_id]" value="88421" />
                  <input type="hidden" name="subscription[subscribable_type]" value="User" />
                  <input type="submit" value="Subscribe" />
                </form>
              </li>
            </ul>
          </div>
          <form action="/users/reader/subscriptions" method="post">
            <input type="hidden" name="subscription[subscribable_id]" value="999999" />
            <input type="hidden" name="subscription[subscribable_type]" value="Work" />
          </form>
        </div></body></html>
        """
        let route = try #require(AO3AuthorRoute(username: "Ada", pseud: "dark_ada"))
        let header = try AO3Client.parseAuthorDashboard(subscribeDashboardHTML, route: route)
        #expect(header.identity.userID == 88_421)

        // Unsubscribe form (method=delete) also carries subscribable_id.
        let unsubSubmit = #"<input type="hidden" name="_method" value="delete" />"#
            + #"<input type="submit" value="Unsubscribe" />"#
        let unsubscribeDashboardHTML = subscribeDashboardHTML
            .replacingOccurrences(of: #"value="88421""#, with: #"value="77310""#)
            .replacingOccurrences(of: #"value="Subscribe""#, with: unsubSubmit)
        let unsubHeader = try AO3Client.parseAuthorDashboard(unsubscribeDashboardHTML, route: route)
        #expect(unsubHeader.identity.userID == 77_310)

        // Visiting an author page via AO3AuthorProfileModel records the user ID passively (1 request only).
        var loadedURLs: [URL] = []
        let auth = makeSignedOutAuth()
        let model = AO3AuthorProfileModel(
            route: route,
            dashboardOnly: true,
            pageLoader: { url, _, _ in
                loadedURLs.append(url)
                return AO3AuthorProfileFetcher.Page(html: subscribeDashboardHTML, isStale: false)
            },
            userIDStoreDefaults: defaults
        )
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(loadedURLs == [route.dashboardURL])
        #expect(AO3AuthorUserIDStore.userID(forUsername: "ada", defaults: defaults) == 88_421)

        // Signed-out profile/show.html.erb (dl.meta "My user ID is:") also records passively.
        let signedOutProfileHTML = """
        <html><body><div class="user home profile">
          <dl class="meta">
            <dt>I joined on:</dt><dd>2020-01-02</dd>
            <dt>My user ID is:</dt><dd>54321</dd>
          </dl>
        </div></body></html>
        """
        let beaRoute = try #require(AO3AuthorRoute(username: "Bea"))
        let bareDashboardHTML = #"<html><body><div class="user home">"#
            + #"<div class="primary header module"><h2 class="heading">Bea</h2></div></div></body></html>"#
        let aboutModel = AO3AuthorProfileModel(
            route: beaRoute,
            overviewMode: true,
            pageLoader: { url, _, _ in
                if url == beaRoute.profileURL {
                    return AO3AuthorProfileFetcher.Page(html: signedOutProfileHTML, isStale: false)
                }
                return AO3AuthorProfileFetcher.Page(html: bareDashboardHTML, isStale: false)
            },
            userIDStoreDefaults: defaults
        )
        aboutModel.activate(auth: auth)
        await aboutModel.waitForActiveLoad()
        aboutModel.ensureSectionVisible(.about, auth: auth)
        await aboutModel.waitForActiveLoad()
        #expect(AO3AuthorUserIDStore.userID(forUsername: "bea", defaults: defaults) == 54_321)
    }

    // MARK: - End-to-end prefetch: batched search + missing ID per-author path

    @Test func prefetchBatchesRecordedAuthorsAndUsesPerAuthorPathForMissingID() async throws {
        AuthorNewestWorkStore.removeAll()
        defer { AuthorNewestWorkStore.removeAll() }
        let (defaults, cleanup) = try makeIsolatedDefaults()
        defer { cleanup() }

        AO3AuthorUserIDStore.record(101, forUsername: "ada", defaults: defaults)
        AO3AuthorUserIDStore.record(102, forUsername: "bea", defaults: defaults)
        let missingUsername = "missing_\(UUID().uuidString.prefix(8))"

        let createdAtSearchData = Data(try loadSearchResultsFixture().utf8)
        let revisedAtSearchData = Data(Self.revisedAtOrderedSearchHTML.utf8)
        let missingWorksHTML = Self.minimalAuthorWorksHTML(
            workID: 4001, title: "Solo Debut", username: missingUsername
        )
        let missingWorksData = Data(missingWorksHTML.utf8)
        let client = makeStubClient { request in
            if request.url?.path == "/works/search" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let sortColumn = items.first { $0.name == "work_search[sort_column]" }?.value
                return (200, sortColumn == "created_at" ? createdAtSearchData : revisedAtSearchData)
            }
            if request.url?.path == "/users/\(missingUsername)/works" {
                return (200, missingWorksData)
            }
            return (500, Data())
        }

        let auth = makeSignedOutAuth()
        let complete = await AuthorNewestWorkStore.prefetch(
            usernames: ["ada", "bea", missingUsername],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: client
        )

        #expect(complete)
        let sent = FavoriteAuthorSearchStubProtocol.sent
        try #require(sent.count == 2)
        #expect(sent.compactMap { $0.url?.path } == ["/works/search", "/users/\(missingUsername)/works"])

        let searchRequest = sent[0]
        let searchURL = try #require(searchRequest.url)
        let params = try queryItems(from: searchURL)
        #expect(params["work_search[query]"] == "user_ids:(101 OR 102)")
        #expect(params["work_search[sort_column]"] == "created_at")
        #expect(params["work_search[sort_direction]"] == "desc")
        #expect(
            searchRequest.value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .favoriteAuthorsSearch)
        )
        #expect(
            searchRequest.value(forHTTPHeaderField: "User-Agent")?.contains("feature=favorite-authors-search") == true
        )

        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        // Newer posted 3001 (01 Dec 2026) wins for Ada over older WIP 3002 revised 06 Dec 2026.
        #expect((AuthorNewestWorkStore.cached(username: "ada", scope: scope) ?? nil)?.id == 3001)
        #expect((AuthorNewestWorkStore.cached(username: "bea", scope: scope) ?? nil)?.id == 3002)
        #expect((AuthorNewestWorkStore.cached(username: missingUsername, scope: scope) ?? nil)?.id == 4001)
    }

    // MARK: - Failed search, truncated search, and search-invisible author fallbacks

    @Test func prefetchFallsBackToPerAuthorWhenSearchFails() async throws {
        AuthorNewestWorkStore.removeAll()
        defer { AuthorNewestWorkStore.removeAll() }
        let (defaults, cleanup) = try makeIsolatedDefaults()
        defer { cleanup() }

        let u1 = "fail_ada_\(UUID().uuidString.prefix(6))"
        let u2 = "fail_bea_\(UUID().uuidString.prefix(6))"
        AO3AuthorUserIDStore.record(201, forUsername: u1, defaults: defaults)
        AO3AuthorUserIDStore.record(202, forUsername: u2, defaults: defaults)

        let errorData = Data(Self.syntaxErrorSearchHTML.utf8)
        let u1WorksData = Data(Self.minimalAuthorWorksHTML(workID: 5001, title: "Fallback One", username: u1).utf8)
        let u2WorksData = Data(Self.minimalAuthorWorksHTML(workID: 5002, title: "Fallback Two", username: u2).utf8)
        let client = makeStubClient { request in
            if request.url?.path == "/works/search" {
                return (200, errorData)
            }
            if request.url?.path == "/users/\(u1)/works" {
                return (200, u1WorksData)
            }
            if request.url?.path == "/users/\(u2)/works" {
                return (200, u2WorksData)
            }
            return (404, Data())
        }

        let auth = makeSignedOutAuth()
        let complete = await AuthorNewestWorkStore.prefetch(
            usernames: [u1, u2],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: client
        )

        #expect(complete)
        let paths = FavoriteAuthorSearchStubProtocol.sent.compactMap { $0.url?.path }
        #expect(paths == ["/works/search", "/users/\(u1)/works", "/users/\(u2)/works"])
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        #expect((AuthorNewestWorkStore.cached(username: u1, scope: scope) ?? nil)?.id == 5001)
        #expect((AuthorNewestWorkStore.cached(username: u2, scope: scope) ?? nil)?.id == 5002)
    }

    @Test func prefetchFallsBackForMissingAuthorsOnTruncatedSearchAndLearnsSearchInvisibleAuthors() async throws {
        AuthorNewestWorkStore.removeAll()
        defer { AuthorNewestWorkStore.removeAll() }
        let (defaults, cleanup) = try makeIsolatedDefaults()
        defer { cleanup() }

        let eve = "trunc_eve_\(UUID().uuidString.prefix(6))"
        AO3AuthorUserIDStore.record(101, forUsername: "ada", defaults: defaults)
        AO3AuthorUserIDStore.record(105, forUsername: eve, defaults: defaults)

        // Truncated search (totalPages == 2): ada is on page 1, eve is pushed to page 2 → only eve falls back.
        let truncatedHTML = try loadSearchResultsFixture().replacingOccurrences(
            of: "</ol>",
            with: """
            </ol>
            <ol class="pagination actions"><li class="current">1</li><li><a href="/works/search?page=2">2</a></li></ol>
            """
        )
        let eveWorksData = Data(Self.minimalAuthorWorksHTML(workID: 6001, title: "Page Two Work", username: eve).utf8)
        let client1 = makeStubClient { request in
            if request.url?.path == "/works/search" {
                return (200, Data(truncatedHTML.utf8))
            }
            if request.url?.path == "/users/\(eve)/works" {
                return (200, eveWorksData)
            }
            return (500, Data())
        }

        let auth = makeSignedOutAuth()
        let ok1 = await AuthorNewestWorkStore.prefetch(
            usernames: ["ada", eve],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: client1
        )
        #expect(ok1)
        #expect(
            FavoriteAuthorSearchStubProtocol.sent.compactMap { $0.url?.path }
                == ["/works/search", "/users/\(eve)/works"]
        )
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        #expect((AuthorNewestWorkStore.cached(username: "ada", scope: scope) ?? nil)?.id == 3001)
        #expect((AuthorNewestWorkStore.cached(username: eve, scope: scope) ?? nil)?.id == 6001)
        // Truncated miss must NOT mark eve as search-invisible.
        let anonInvisibleAfterTrunc = AO3AuthorUserIDStore.loadSearchInvisible(
            visibilityScope: "anonymous", defaults: defaults
        )
        #expect(!anonInvisibleAfterTrunc.contains(eve.lowercased()))

        // Untruncated search miss where per-author returns a work → author recorded search-invisible.
        AuthorNewestWorkStore.removeAll()
        let hiddenAuthor = "hidden_\(UUID().uuidString.prefix(6))"
        AO3AuthorUserIDStore.record(301, forUsername: hiddenAuthor, defaults: defaults)
        let emptyData = Data(Self.emptySearchResultsHTML.utf8)
        let hiddenWorksHTML = Self.minimalAuthorWorksHTML(
            workID: 7001, title: "Author Page Only", username: hiddenAuthor
        )
        let hiddenWorksData = Data(hiddenWorksHTML.utf8)
        let client2 = makeStubClient { request in
            if request.url?.path == "/works/search" { return (200, emptyData) }
            if request.url?.path == "/users/\(hiddenAuthor)/works" { return (200, hiddenWorksData) }
            return (500, Data())
        }
        let ok2 = await AuthorNewestWorkStore.prefetch(
            usernames: [hiddenAuthor],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: client2
        )
        #expect(ok2)
        let anonInvisibleAfterMiss = AO3AuthorUserIDStore.loadSearchInvisible(
            visibilityScope: "anonymous", defaults: defaults
        )
        #expect(anonInvisibleAfterMiss.contains(hiddenAuthor.lowercased()))

        // Next pass: hiddenAuthor skips /works/search completely and goes straight to per-author.
        AuthorNewestWorkStore.removeAll()
        await AO3AuthorPageCache.shared.removeAuthorPages(username: hiddenAuthor)
        let client3 = makeStubClient { request in
            if request.url?.path == "/users/\(hiddenAuthor)/works" { return (200, hiddenWorksData) }
            return (500, Data())
        }
        let ok3 = await AuthorNewestWorkStore.prefetch(
            usernames: [hiddenAuthor],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: client3
        )
        #expect(ok3)
        #expect(FavoriteAuthorSearchStubProtocol.sent.compactMap { $0.url?.path } == ["/users/\(hiddenAuthor)/works"])
    }

    @Test func prefetchStopsWithoutFallbackOnMaintenanceAndAuthenticatesSearchWhenSignedIn() async throws {
        AuthorNewestWorkStore.removeAll()
        defer { AuthorNewestWorkStore.removeAll() }
        let (defaults, cleanup) = try makeIsolatedDefaults()
        defer { cleanup() }

        AO3AuthorUserIDStore.record(101, forUsername: "ada", defaults: defaults)
        let auth = makeSignedOutAuth()

        // Maintenance (418) must stop immediately without per-author fallback requests.
        let maintClient = makeStubClient { _ in (418, Data()) }
        let maintOK = await AuthorNewestWorkStore.prefetch(
            usernames: ["ada"],
            auth: auth,
            userIDStoreDefaults: defaults,
            client: maintClient
        )
        #expect(!maintOK)
        #expect(FavoriteAuthorSearchStubProtocol.sent.compactMap { $0.url?.path } == ["/works/search"])

        // Signed-in reader sends session Cookie + feature=favorite-authors-search UA on /works/search.
        let signedInAuth = await makeSignedInAuth(username: "reader")
        #expect(signedInAuth.isLoggedIn)

        let searchData = Data(try loadSearchResultsFixture().utf8)
        let signedInClient = makeStubClient { request in
            if request.url?.path == "/works/search" { return (200, searchData) }
            return (500, Data())
        }
        let signedInOK = await AuthorNewestWorkStore.prefetch(
            usernames: ["ada"],
            auth: signedInAuth,
            userIDStoreDefaults: defaults,
            client: signedInClient
        )
        #expect(signedInOK)
        let req = try #require(FavoriteAuthorSearchStubProtocol.sent.first)
        #expect(req.url?.path == "/works/search")
        #expect(req.value(forHTTPHeaderField: "Cookie")?.contains("_otwarchive_session=signed-in-token") == true)
        #expect(
            req.value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .favoriteAuthorsSearch)
        )
    }
}

private extension AO3FavoriteAuthorSearchTests {
    func makeSignedOutAuth() -> AO3AuthService {
        AO3AuthService(
            vault: MemoryAO3SessionVault(session: nil),
            validator: MockAO3SessionValidator(result: .expired),
            loginPerformer: MockAO3LoginPerformer(result: .failure(.fallbackRequired("unused"))),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(username: nil),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    func makeSignedInAuth(username: String) async -> AO3AuthService {
        let session = AO3Session(
            username: username,
            cookies: [
                AO3StoredCookie(
                    name: AO3RequestDefaults.sessionCookieName,
                    value: "signed-in-token",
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

    nonisolated static func minimalAuthorWorksHTML(workID: Int, title: String, username: String) -> String {
        """
        <html><body><div id="main"><h2 class="heading">1 - 1 of 1 Works by \(username)</h2>
        <ol class="work index group">
          <li id="work_\(workID)" class="work blurb group" role="article">
            <div class="header module">
              <h4 class="heading">
                <a href="/works/\(workID)">\(title)</a> by
                <a rel="author" href="/users/\(username)/pseuds/\(username)">\(username)</a>
              </h4>
              <h5 class="fandoms heading"><a class="tag" href="/tags/Original%20Work/works">Original Work</a></h5>
              <ul class="required-tags">
                <li><span class="rating-general-audience rating"><span class="text">General Audiences</span></span></li>
                <li><span class="warning-no warnings"><span class="text">No Archive Warnings Apply</span></span></li>
                <li><span class="category-gen category"><span class="text">Gen</span></span></li>
                <li><span class="complete-yes iswip"><span class="text">Complete Work</span></span></li>
              </ul>
              <p class="datetime">06 Dec 2026</p>
            </div>
            <dl class="stats"><dt class="words">Words:</dt><dd class="words">1,200</dd></dl>
          </li>
        </ol></div></body></html>
        """
    }

    func loadSearchResultsFixture() throws -> String {
        let url = try #require(
            Bundle(for: FavoriteAuthorSearchFixtureAnchor.self)
                .url(forResource: "ao3_favorite_authors_search_results", withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    func makeStubClient(
        handler: @escaping @Sendable (URLRequest) -> (Int, Data)
    ) -> AO3Client {
        FavoriteAuthorSearchStubProtocol.reset(handler: handler)
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [FavoriteAuthorSearchStubProtocol.self]
        config.urlCache = nil
        return AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { _ in }
        )
    }

    func queryItems(from url: URL) throws -> [String: String] {
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(
            (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    func makeIsolatedDefaults() throws -> (UserDefaults, () -> Void) {
        let suite = "t662-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }
}
