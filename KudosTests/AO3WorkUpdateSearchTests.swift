import Foundation
import SwiftData
import Testing
@testable import Kudos

private final class UpdateSearchFixtureAnchor {}

private final class UpdateSearchStubProtocol: URLProtocol, @unchecked Sendable {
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

/// T-660: Batched `/works/search` update checks (Home + subscriptions scan).
/// Every fixture and QueryCleaner rule cites otwcode/otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740`.
@MainActor
@Suite(.serialized)
struct AO3WorkUpdateSearchTests {
    private static let emptySearchResultsHTML = """
    <html><body><div id="main" class="works-search region">
      <h2 class="heading">Search Results</h2>
      <h4 class="heading">You searched for: (id:1001) AND revised_at:&gt;=2026-12-01</h4>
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

    // MARK: - Query construction & batching (1, 25, 26 IDs)

    @Test func queryStringAndURLForOneTwentyFiveAndTwentySixIDs() throws {
        let dec1 = try utcDate(2026, 12, 1)
        let nov20 = try utcDate(2026, 11, 20)
        let dec4 = try utcDate(2026, 12, 4)

        // 1 ID → 1 batch
        let oneBatches = AO3WorkUpdateSearch.batches(for: [42], sinceDate: dec1)
        try #require(oneBatches.count == 1)
        #expect(oneBatches[0].workIDs == [42])
        #expect(AO3WorkUpdateSearch.queryString(for: oneBatches[0]) == "(id:42) AND revised_at:>=2026-12-01")
        let oneURL = try #require(AO3WorkUpdateSearch.searchURL(for: oneBatches[0]))
        let oneParams = try queryItems(from: oneURL)
        #expect(oneURL.path == "/works/search")
        #expect(oneParams["work_search[query]"] == "(id:42) AND revised_at:>=2026-12-01")
        #expect(oneParams["work_search[sort_column]"] == "revised_at")
        #expect(oneParams["work_search[sort_direction]"] == "desc")
        #expect(oneParams["page"] == "1")
        #expect(oneParams["view_adult"] == nil)

        // 25 IDs → 1 batch using the oldest last-checked day of the batch
        let twentyFiveCandidates = (1 ... 25).map { id in
            AO3WorkUpdateSearch.Candidate(
                workID: id,
                lastChecked: id == 17 ? nov20 : dec1
            )
        }
        let twentyFiveBatches = AO3WorkUpdateSearch.batches(for: twentyFiveCandidates)
        try #require(twentyFiveBatches.count == 1)
        #expect(twentyFiveBatches[0].workIDs == Array(1 ... 25))
        let expected25IDs = (1 ... 25).map { "id:\($0)" }.joined(separator: " OR ")
        #expect(
            AO3WorkUpdateSearch.queryString(for: twentyFiveBatches[0])
                == "(\(expected25IDs)) AND revised_at:>=2026-11-20"
        )

        // 26 IDs → 2 batches (25 + 1), each with its own oldest last-checked day
        let twentySixCandidates = twentyFiveCandidates + [
            AO3WorkUpdateSearch.Candidate(workID: 26, lastChecked: dec4)
        ]
        let twentySixBatches = AO3WorkUpdateSearch.batches(for: twentySixCandidates)
        try #require(twentySixBatches.count == 2)
        #expect(twentySixBatches[0].workIDs == Array(1 ... 25))
        #expect(twentySixBatches[1].workIDs == [26])
        #expect(
            AO3WorkUpdateSearch.queryString(for: twentySixBatches[0])
                == "(\(expected25IDs)) AND revised_at:>=2026-11-20"
        )
        #expect(
            AO3WorkUpdateSearch.queryString(for: twentySixBatches[1])
                == "(id:26) AND revised_at:>=2026-12-04"
        )
    }

    @Test func neverCheckedOrDistantPastWorkOmitsRevisedAtClause() throws {
        let dec1 = try utcDate(2026, 12, 1)
        let batches = AO3WorkUpdateSearch.batches(for: [
            AO3WorkUpdateSearch.Candidate(workID: 10, lastChecked: dec1),
            AO3WorkUpdateSearch.Candidate(workID: 20, lastChecked: nil)
        ])
        try #require(batches.count == 1)
        #expect(batches[0].sinceDate == nil)
        #expect(AO3WorkUpdateSearch.queryString(for: batches[0]) == "(id:10 OR id:20)")

        let distantPastBatch = AO3WorkUpdateSearch.batches(for: [10], sinceDate: .distantPast)
        try #require(distantPastBatch.count == 1)
        #expect(distantPastBatch[0].sinceDate == nil)
        #expect(AO3WorkUpdateSearch.queryString(for: distantPastBatch[0]) == "(id:10)")
    }

    /// Mirrors otwarchive `212662125a`:
    /// `QueryCleaner#clean` (`app/models/search/query_cleaner.rb`) →
    /// `WorkSearchForm#process_options` (`app/models/search/work_search_form.rb`) →
    /// `WorkQuery#escape_slashes` (`app/models/search/work_query.rb`).
    /// Proves our emitted `work_search[query]` survives AO3's pipeline verbatim.
    @Test func emittedQuerySurvivesOtwarchiveQueryCleanerAndWorkSearchForm() throws {
        let dec1 = try utcDate(2026, 12, 1)
        let batch = try #require(AO3WorkUpdateSearch.batches(for: [1001, 1002, 1003], sinceDate: dec1).first)
        let url = try #require(AO3WorkUpdateSearch.searchURL(for: batch))
        let rawQuery = try #require(try queryItems(from: url)["work_search[query]"])

        // 1. QueryCleaner#clean
        var cleaned = rawQuery
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
        // extract_countables regex (word/kudo/comment/bookmark/hit) must not match anything.
        for term in ["word", "kudo", "comment", "bookmark", "hit"] {
            let regex = try NSRegularExpression(
                pattern: "\(term)s?\\s*(?:_?count)?\\s*:?\\s*((?:<|>|=|:)\\s*\\d+(?:-\\d+)?)",
                options: [.caseInsensitive]
            )
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            #expect(regex.firstMatch(in: cleaned, range: range) == nil)
        }
        // set_sorting regex must not match anything.
        let sortRegex = try NSRegularExpression(
            pattern: "sort(?:ed)?\\s*(?:by)?\\s*:?\\s*(<|>|=|:)\\s*(\\w+)\\s*(ascending|descending)?",
            options: [.caseInsensitive]
        )
        #expect(sortRegex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) == nil)
        // escape_angle_brackets
        cleaned = cleaned
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(cleaned == "(id:1001 OR id:1002 OR id:1003) AND revised_at:&gt;=2026-12-01")

        // 2. WorkSearchForm#clean_up_angle_brackets restores > before WorkQuery#general_query
        let restored = cleaned
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
        // 3. WorkQuery#escape_slashes leaves no stray backslashes
        #expect(!restored.contains("/"))
        #expect(!restored.contains(" -"))
        #expect(restored == "(id:1001 OR id:1002 OR id:1003) AND revised_at:>=2026-12-01")
    }

    // MARK: - Fixture results page → changed set

    @Test func fixtureResultsPageResolvesChangedAndUnchangedWorks() throws {
        let html = try loadSearchResultsFixture()
        let page = try AO3Client.parseUpdateSearchPage(html, page: 1)
        let dec1 = try utcDate(2026, 12, 1)
        let batch = try #require(AO3WorkUpdateSearch.batches(for: [1001, 1002, 1003], sinceDate: dec1).first)

        let resolution = AO3WorkUpdateSearch.resolve(batch: batch, results: page.works)

        #expect(Set(resolution.matched.keys) == [1001, 1002])
        #expect(resolution.matched[1001]?.chapters == "3/?")
        #expect(resolution.matched[1001]?.isRestricted == false)
        #expect(resolution.matched[1002]?.chapters == "8/8")
        #expect(resolution.matched[1002]?.isComplete == true)
        #expect(resolution.matched[1002]?.isRestricted == true)
        #expect(resolution.unchangedWorkIDs == [1003])
        #expect(resolution.fallbackWorkIDs.isEmpty)
    }

    @Test func parseUpdateSearchPageAcceptsEmptyResultsAndRejectsFlashErrorOrUnknownHTML() throws {
        let empty = try AO3Client.parseUpdateSearchPage(Self.emptySearchResultsHTML, page: 1)
        #expect(empty.works.isEmpty)

        #expect(throws: AO3Error.parse) {
            try AO3Client.parseUpdateSearchPage(Self.syntaxErrorSearchHTML, page: 1)
        }
        #expect(throws: AO3Error.parse) {
            try AO3Client.parseUpdateSearchPage(Self.minimalWorkHTML(id: 1001, chapters: "2/?"), page: 1)
        }
    }

    // MARK: - Home WorkUpdateChecker end-to-end (search first, restricted + failed fallbacks)

    @Test func homeUpdateCheckUsesOneSearchRequestForBatchAndUpdatesFromFixture() async throws {
        let context = try makeContext()
        let oldCheck = try utcDate(2026, 12, 1)
        let work1001 = makeWIP(id: 1001, chapters: "2/?", lastChecked: oldCheck, in: context)
        let work1002 = makeWIP(id: 1002, chapters: "7/8", lastChecked: oldCheck, in: context)
        let work1003 = makeWIP(id: 1003, chapters: "4/?", lastChecked: oldCheck, in: context)
        let fixtureData = Data(try loadSearchResultsFixture().utf8)

        let client = makeStubClient { request in
            if request.url?.path == "/works/search" {
                return (200, fixtureData)
            }
            return (500, Data())
        }

        await WorkUpdateChecker.checkForUpdates(
            among: [work1001, work1002, work1003],
            in: context,
            client: client,
            restrictedWorkIDs: []
        )

        let requests = UpdateSearchStubProtocol.sent
        try #require(requests.count == 1)
        let searchRequest = requests[0]
        #expect(searchRequest.url?.path == "/works/search")
        #expect(
            searchRequest.value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .updateSearch)
        )
        #expect(searchRequest.value(forHTTPHeaderField: "User-Agent")?.contains("feature=update-search") == true)

        // Works in fixture updated; work absent from fixture stamped unchanged without a per-work fetch.
        #expect(work1001.chapters == "3/?")
        #expect(work1002.chapters == "8/8")
        #expect(work1003.chapters == "4/?")
        #expect(work1001.lastUpdateCheck != oldCheck)
        #expect(work1002.lastUpdateCheck != oldCheck)
        #expect(work1003.lastUpdateCheck != oldCheck)
    }

    @Test func homeUpdateCheckFallsBackPerWorkForMissingRestrictedWorkOnly() async throws {
        let context = try makeContext()
        let oldCheck = try utcDate(2026, 12, 1)
        let work1001 = makeWIP(id: 1001, chapters: "2/?", lastChecked: oldCheck, in: context)
        let work1002 = makeWIP(id: 1002, chapters: "7/8", lastChecked: oldCheck, in: context)
        let restricted1003 = makeWIP(id: 1003, chapters: "4/?", lastChecked: oldCheck, in: context)
        let fixtureData = Data(try loadSearchResultsFixture().utf8)
        let restrictedHTML = Data(Self.minimalWorkHTML(id: 1003, chapters: "5/?", restricted: true).utf8)

        let client = makeStubClient { request in
            if request.url?.path == "/works/search" {
                return (200, fixtureData)
            }
            if request.url?.path == "/works/1003" {
                return (200, restrictedHTML)
            }
            return (500, Data())
        }

        await WorkUpdateChecker.checkForUpdates(
            among: [work1001, work1002, restricted1003],
            in: context,
            client: client,
            restrictedWorkIDs: [1003]
        )

        let sent = UpdateSearchStubProtocol.sent
        let paths = sent.compactMap { $0.url?.path }
        #expect(paths == ["/works/search", "/works/1003"])
        #expect(work1001.chapters == "3/?")
        #expect(work1002.chapters == "8/8")
        #expect(restricted1003.chapters == "5/?")
        try #require(sent.count == 2)
        #expect(
            sent[1].value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .updateChecks)
        )
    }

    @Test func homeUpdateCheckFallsBackToWholeBatchWhenSearchFails() async throws {
        let context = try makeContext()
        let oldCheck = try utcDate(2026, 12, 1)
        let work1001 = makeWIP(id: 1001, chapters: "2/?", lastChecked: oldCheck, in: context)
        let work1002 = makeWIP(id: 1002, chapters: "7/8", lastChecked: oldCheck, in: context)
        let work1003 = makeWIP(id: 1003, chapters: "4/?", lastChecked: oldCheck, in: context)
        let errorData = Data(Self.syntaxErrorSearchHTML.utf8)

        let client = makeStubClient { request in
            if request.url?.path == "/works/search" {
                return (200, errorData)
            }
            if let last = request.url?.lastPathComponent, let id = Int(last) {
                return (200, Data(Self.minimalWorkHTML(id: id, chapters: "9/?").utf8))
            }
            return (404, Data())
        }

        await WorkUpdateChecker.checkForUpdates(
            among: [work1001, work1002, work1003],
            in: context,
            client: client,
            restrictedWorkIDs: []
        )

        let paths = UpdateSearchStubProtocol.sent.compactMap { $0.url?.path }
        #expect(paths == ["/works/search", "/works/1001", "/works/1002", "/works/1003"])
        #expect(work1001.chapters == "9/?")
        #expect(work1002.chapters == "9/?")
        #expect(work1003.chapters == "9/?")
    }

    // MARK: - Subscriptions scan batched search

    @Test func subscriptionScanUsesFixtureSearchPageAndRecordsUnchangedAndChangedWorks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)
        let page = try AO3Client.parseUpdateSearchPage(try loadSearchResultsFixture(), page: 1)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        seed.upsert(makeSnapshot(workID: 1001, posted: 2, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1002, posted: 8, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1003, posted: 4, checkedAt: checkedAt))
        let store = SubscriptionScanStore(directoryURL: directory, authenticationScope: "signed-in:ada")
        try store.save(seed)

        let fetcher = BatchFakeSubscriptionFetcher(
            follows: [
                SubscriptionScanFollow(workID: 1001, title: "Lanterns Over Harbour", author: "ada"),
                SubscriptionScanFollow(workID: 1002, title: "Locked Sea Glass", author: "bea"),
                SubscriptionScanFollow(workID: 1003, title: "Quiet Tide", author: "cora")
            ],
            searchHandler: { _, _ in page }
        )
        let service = SubscriptionScanService(
            store: store,
            timing: SubscriptionScanTiming(now: { now }, sleep: { _ in }, pause: .zero)
        )

        await service.run(username: "ada", fetcher: fetcher)

        #expect(service.phase == .finished)
        #expect(fetcher.searchBatches.count == 1)
        #expect(fetcher.searchBatches[0].workIDs == [1001, 1002, 1003])
        #expect(fetcher.perWorkRequestedIDs.isEmpty)

        // Work 1001 grew 2 → 3: Waiting update keeps the exact same shape & symbols.
        try #require(service.updates.count == 1)
        let update = service.updates[0]
        #expect(update.workID == 1001)
        #expect(update.change == .newChapter(number: 3))
        #expect(update.rating == "Teen And Up Audiences")
        #expect(update.categories == ["F/M"])
        #expect(update.warnings == ["No Archive Warnings Apply"])
        // Work 1003 was absent from date-filtered search → stamped checkedAt without a work page fetch.
        #expect(service.file.snapshot(for: 1003)?.checkedAt == now)
        #expect(service.file.snapshot(for: 1003)?.chaptersPosted == 4)
    }

    @Test func subscriptionScanFallsBackPerWorkForRestrictedFollowMissingFromSearch() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-restricted-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)
        let page = try AO3Client.parseUpdateSearchPage(try loadSearchResultsFixture(), page: 1)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        seed.upsert(makeSnapshot(workID: 1001, posted: 2, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1002, posted: 8, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1003, posted: 4, checkedAt: checkedAt, requiresPerWorkCheck: true))
        let store = SubscriptionScanStore(directoryURL: directory, authenticationScope: "signed-in:ada")
        try store.save(seed)

        let fetcher = BatchFakeSubscriptionFetcher(
            follows: [
                SubscriptionScanFollow(workID: 1001, title: "Lanterns Over Harbour", author: "ada"),
                SubscriptionScanFollow(workID: 1002, title: "Locked Sea Glass", author: "bea"),
                SubscriptionScanFollow(workID: 1003, title: "Hidden Room", author: "cora")
            ],
            searchHandler: { _, _ in page },
            workFactsByID: [
                1003: SubscriptionScanWorkFacts(
                    title: "Hidden Room", author: "cora", chaptersPosted: 5, chaptersTotal: nil,
                    words: 5_000, updatedText: "05 Dec 2026",
                    updatedAt: SubscriptionScanWorkFacts.parseUpdatedDate("05 Dec 2026"),
                    isComplete: false
                )
            ]
        )
        let service = SubscriptionScanService(
            store: store,
            timing: SubscriptionScanTiming(now: { now }, sleep: { _ in }, pause: .zero)
        )

        await service.run(username: "ada", fetcher: fetcher)

        #expect(service.phase == .finished)
        #expect(fetcher.searchBatches.count == 1)
        #expect(fetcher.perWorkRequestedIDs == [1003])
        #expect(Set(service.updates.map(\.workID)) == [1001, 1003])
        #expect(service.file.snapshot(for: 1003)?.chaptersPosted == 5)
    }

    @Test func subscriptionScanFallsBackToWholeBatchWhenSearchFails() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        for id in [1001, 1002, 1003] {
            seed.upsert(makeSnapshot(workID: id, posted: 2, checkedAt: checkedAt))
        }
        let store = SubscriptionScanStore(directoryURL: directory, authenticationScope: "signed-in:ada")
        try store.save(seed)

        let fetcher = BatchFakeSubscriptionFetcher(
            follows: [1001, 1002, 1003].map {
                SubscriptionScanFollow(workID: $0, title: "Work \($0)", author: "ada")
            },
            searchHandler: { _, _ in throw AO3Error.parse },
            workFactsByID: Dictionary(uniqueKeysWithValues: [1001, 1002, 1003].map { id in
                (id, SubscriptionScanWorkFacts(
                    title: "Work \(id)", author: "ada", chaptersPosted: 3, chaptersTotal: nil,
                    words: 1_000, updatedText: "05 Dec 2026",
                    updatedAt: SubscriptionScanWorkFacts.parseUpdatedDate("05 Dec 2026"),
                    isComplete: false
                ))
            })
        )
        let service = SubscriptionScanService(
            store: store,
            timing: SubscriptionScanTiming(now: { now }, sleep: { _ in }, pause: .zero)
        )

        await service.run(username: "ada", fetcher: fetcher)

        #expect(service.phase == .finished)
        #expect(fetcher.searchBatches.count == 1)
        #expect(fetcher.perWorkRequestedIDs == [1001, 1002, 1003])
        #expect(Set(service.updates.map(\.workID)) == [1001, 1002, 1003])
    }

    @Test func subscriptionScanSplitsTwentySixFollowsIntoTwoSearchBatches() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-26-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        let follows = (1 ... 26).map { id -> SubscriptionScanFollow in
            seed.upsert(makeSnapshot(workID: id, posted: 1, checkedAt: checkedAt))
            return SubscriptionScanFollow(workID: id, title: "Work \(id)", author: "ada")
        }
        let store = SubscriptionScanStore(directoryURL: directory, authenticationScope: "signed-in:ada")
        try store.save(seed)

        let fetcher = BatchFakeSubscriptionFetcher(
            follows: follows,
            searchHandler: { _, page in AO3SearchPage(works: [], currentPage: page, totalPages: 1) }
        )
        let service = SubscriptionScanService(
            store: store,
            timing: SubscriptionScanTiming(now: { now }, sleep: { _ in }, pause: .zero)
        )

        await service.run(username: "ada", fetcher: fetcher)

        #expect(service.phase == .finished)
        try #require(fetcher.searchBatches.count == 2)
        #expect(fetcher.searchBatches[0].workIDs == Array(1 ... 25))
        #expect(fetcher.searchBatches[1].workIDs == [26])
        #expect(fetcher.perWorkRequestedIDs.isEmpty)
        #expect(service.checked == 26)
    }
}

private extension AO3WorkUpdateSearchTests {
    nonisolated static func minimalWorkHTML(id: Int, chapters: String, restricted: Bool = false) -> String {
        let lock = restricted
            ? #"<img src="/images/lockblue.png" width="15" height="15" alt="(Restricted)" title="Restricted">"#
            : ""
        return """
        <html><body>
        <h2 class="title heading">\(lock)Work \(id)</h2>
        <h3 class="byline heading"><a rel="author" href="/users/alice">alice</a></h3>
        <dl class="work meta group">
          <dd class="fandom tags"><ul class="commas"><li><a class="tag" href="#">Fandom</a></li></ul></dd>
          <dl class="stats"><dd class="chapters">\(chapters)</dd></dl>
        </dl>
        </body></html>
        """
    }

    func loadSearchResultsFixture() throws -> String {
        let url = try #require(
            Bundle(for: UpdateSearchFixtureAnchor.self)
                .url(forResource: "ao3_update_search_results", withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) throws -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        return try #require(components.date)
    }

    func makeContext() throws -> ModelContext {
        let schema = Schema([
            ChapterUpdateEvent.self, SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    func makeWIP(
        id: Int,
        chapters: String = "1/?",
        lastChecked: Date?,
        in context: ModelContext
    ) -> SavedWork {
        let work = SavedWork(
            title: "Work \(id)",
            author: "Author",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.chapters = chapters
        work.knownChapterCount = SavedWork.postedChapterCount(from: chapters)
        work.lastUpdateCheck = lastChecked
        context.insert(work)
        return work
    }

    func makeStubClient(
        handler: @escaping @Sendable (URLRequest) -> (Int, Data)
    ) -> AO3Client {
        UpdateSearchStubProtocol.reset(handler: handler)
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [UpdateSearchStubProtocol.self]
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

    func makeSnapshot(
        workID: Int,
        posted: Int,
        checkedAt: Date,
        requiresPerWorkCheck: Bool? = nil
    ) -> SubscriptionScanSnapshot {
        SubscriptionScanSnapshot(
            workID: workID,
            title: "Work \(workID)",
            author: "ada",
            chaptersPosted: posted,
            chaptersTotal: nil,
            words: nil,
            updatedText: "",
            updatedAt: nil,
            isComplete: false,
            gone: false,
            checkedAt: checkedAt,
            lastReportedPosted: nil,
            requiresPerWorkCheck: requiresPerWorkCheck
        )
    }
}

@MainActor
private final class BatchFakeSubscriptionFetcher: SubscriptionScanFetching {
    let follows: [SubscriptionScanFollow]
    let searchHandler: (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage
    let workFactsByID: [Int: SubscriptionScanWorkFacts]
    private(set) var searchBatches: [AO3WorkUpdateSearch.Batch] = []
    private(set) var perWorkRequestedIDs: [Int] = []

    init(
        follows: [SubscriptionScanFollow],
        searchHandler: @escaping (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage,
        workFactsByID: [Int: SubscriptionScanWorkFacts] = [:]
    ) {
        self.follows = follows
        self.searchHandler = searchHandler
        self.workFactsByID = workFactsByID
    }

    var supportsBatchSearch: Bool { true }

    func subscriptionPage(_ page: Int) async throws -> SubscriptionScanListPage {
        page == 1
            ? SubscriptionScanListPage(works: follows, totalPages: 1)
            : SubscriptionScanListPage(works: [], totalPages: 1)
    }

    func searchWorkBatch(_ batch: AO3WorkUpdateSearch.Batch, page: Int) async throws -> AO3SearchPage {
        searchBatches.append(batch)
        return try await searchHandler(batch, page)
    }

    func workFacts(workID: Int) async throws -> SubscriptionScanWorkFacts {
        perWorkRequestedIDs.append(workID)
        guard let facts = workFactsByID[workID] else { throw AO3Error.notFound }
        return facts
    }
}
