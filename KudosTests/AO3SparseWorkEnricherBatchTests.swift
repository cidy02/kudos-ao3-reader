import Foundation
import os
import Testing
@testable import Kudos

private final class WorkIDSearchFixtureAnchor {}

private final class WorkIDSearchStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests: [URLRequest] = []
    private static var body = Data()

    static func reset(body: Data) {
        lock.lock()
        requests = []
        self.body = body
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
        let data = Self.body
        Self.lock.unlock()
        let url = request.url ?? URL(string: "https://archiveofourown.org/")!
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Records what the enricher asked AO3 for, and answers from a fixed table.
/// Holds a stubbed search until the test opens it.
private actor SearchGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private actor LookupLog {
    private(set) var searches: [[Int]] = []
    private(set) var workFetches: [Int] = []

    func search(_ ids: [Int]) { searches.append(ids) }
    func fetch(_ id: Int) { workFetches.append(id) }
}

/// Batched card lookups for sparse subscription rows: one `/works/search` id
/// query per 20 works, per-work pages only for works the search did not return.
/// All titles and names are invented.
@MainActor
@Suite(.serialized)
struct AO3SparseWorkEnricherBatchTests {
    // MARK: - Helpers

    nonisolated static func sparse(_ id: Int) -> AO3WorkSummary {
        .subscription(id: id, title: "Listing \(id)", authors: ["tidepool"])
    }

    nonisolated static func full(_ id: Int, title: String = "") -> AO3WorkSummary {
        var work = AO3WorkSummary.subscription(id: id, title: title, authors: [])
        work.rating = "General Audiences"
        work.chapters = "4/?"
        work.fandoms = ["Original Work"]
        return work
    }

    /// An enricher whose search returns `searchable` ids and whose per-work page
    /// returns any id, both logged. `searchError` replaces the search answer.
    private func makeEnricher(
        log: LookupLog,
        searchable: Set<Int>,
        searchError: Error? = nil,
        window: Duration = .zero,
        clock: TestClock = TestClock()
    ) -> AO3SparseWorkEnricher {
        AO3SparseWorkEnricher(
            searchByIDs: { ids in
                await log.search(ids)
                if let searchError { throw searchError }
                return ids.filter { searchable.contains($0) }.map { Self.full($0) }
            },
            fetchWork: { id in
                await log.fetch(id)
                return Self.full(id)
            },
            gatherWindow: window,
            now: { clock.now }
        )
    }

    // MARK: - Batching

    @Test func prefetchLooksUpAPageWithOneSearchAndFallsBackOnlyForMisses() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [11, 12])
        let rows = [Self.sparse(11), Self.sparse(12), Self.sparse(13)]

        await enricher.prefetch(rows)
        #expect(await log.searches == [[11, 12, 13]])
        #expect(await log.workFetches.isEmpty)

        let first = await enricher.enrich(rows[0])
        #expect(first?.rating == "General Audiences")
        // The listing's title and author fill in what the blurb lacked.
        #expect(first?.title == "Listing 11")
        #expect(first?.authors == ["tidepool"])
        #expect(await enricher.enrich(rows[1]) != nil)
        #expect(await log.workFetches.isEmpty)

        // 13 was not in the search results: its own page, once.
        #expect(await enricher.enrich(rows[2]) != nil)
        #expect(await enricher.enrich(rows[2]) != nil)
        #expect(await log.workFetches == [13])
        #expect(await log.searches.count == 1)
    }

    @Test func fortyFiveRowsCostThreeSearchesOfAtMostTwenty() async {
        let log = LookupLog()
        let ids = Array(101...145)
        let enricher = makeEnricher(log: log, searchable: Set(ids))

        await enricher.prefetch(ids.map(Self.sparse))

        let searches = await log.searches
        #expect(searches.map(\.count) == [20, 20, 5])
        #expect(searches.flatMap { $0 } == ids)
        for id in ids {
            #expect(await enricher.enrich(Self.sparse(id)) != nil)
        }
        #expect(await log.workFetches.isEmpty)
    }

    @Test func rowsAskingTogetherShareOneSearch() async {
        let log = LookupLog()
        // A wide window, so all three rows join before it closes even on a busy host.
        let enricher = makeEnricher(log: log, searchable: [21, 22, 23], window: .milliseconds(500))

        async let first = enricher.enrich(Self.sparse(21))
        async let second = enricher.enrich(Self.sparse(22))
        async let third = enricher.enrich(Self.sparse(23))
        let results = await [first, second, third]

        #expect(results.allSatisfy { $0 != nil })
        #expect(await log.searches.count == 1)
        #expect(Set(await log.searches.first ?? []) == [21, 22, 23])
        #expect(await log.workFetches.isEmpty)
    }

    @Test func aLoneRowSkipsTheSearchAndFetchesItsOwnPage() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [31])

        #expect(await enricher.enrich(Self.sparse(31)) != nil)
        #expect(await log.searches.isEmpty)
        #expect(await log.workFetches == [31])
    }

    @Test func fullRowsAndRepeatsAreNeverLookedUp() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [41, 42])

        await enricher.prefetch([Self.sparse(41), Self.full(99), Self.sparse(41), Self.sparse(42)])
        #expect(await log.searches == [[41, 42]])

        // Already known: no second search.
        await enricher.prefetch([Self.sparse(41), Self.sparse(42)])
        #expect(await log.searches.count == 1)
        #expect(await enricher.enrich(Self.full(99)) == nil)
    }

    // MARK: - Leaving the screen

    /// An enricher whose searches wait at `gate`, or whose work pages do.
    private func makeGatedEnricher(log: LookupLog, gate: SearchGate, window: Duration) -> AO3SparseWorkEnricher {
        AO3SparseWorkEnricher(
            searchByIDs: { ids in
                await log.search(ids)
                await gate.wait()
                return ids.map { Self.full($0) }
            },
            fetchWork: { id in
                await log.fetch(id)
                return Self.full(id)
            },
            gatherWindow: window,
            now: { Date() }
        )
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    @Test(arguments: [[301], [301, 302]])
    func leavingDuringTheGatheringPauseSendsNothing(ids: [Int]) async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: Set(ids), window: .milliseconds(400))
        let cards = ids.map { id in Task { await enricher.enrich(Self.sparse(id)) } }
        await settle()

        cards.forEach { $0.cancel() }
        for card in cards { #expect(await card.value == nil) }
        try? await Task.sleep(for: .milliseconds(600))
        #expect(await log.searches.isEmpty)
        #expect(await log.workFetches.isEmpty)

        // The same cards on screen again are looked up as usual.
        await enricher.prefetch(ids.map(Self.sparse))
        #expect(await enricher.enrich(Self.sparse(301)) != nil)
        #expect(await log.searches.count + log.workFetches.count == 1)
    }

    @Test func leavingBetweenTwoGroupsSendsNoSecondOne() async {
        let log = LookupLog()
        let gate = SearchGate()
        let enricher = makeGatedEnricher(log: log, gate: gate, window: .zero)
        let page = Task { await enricher.prefetch((401...430).map(Self.sparse)) }
        while await log.searches.isEmpty { await settle() }

        page.cancel()
        await settle()
        await gate.open()
        await page.value

        #expect(await log.searches.map(\.count) == [20])
        #expect(await log.workFetches.isEmpty)
    }

    @Test func cancellationAtTheFirstAnswerDoesNotWaitForLeave() async {
        let log = LookupLog()
        let gate = SearchGate()
        let pendingLeaves = OSAllocatedUnfairLock(initialState: [@Sendable () async -> Void]())
        let enricher = AO3SparseWorkEnricher(
            searchByIDs: { ids in
                await log.search(ids)
                await gate.wait()
                return ids.map { Self.full($0) }
            },
            fetchWork: { id in
                await log.fetch(id)
                return Self.full(id)
            },
            gatherWindow: .zero,
            scheduleLeave: { action in pendingLeaves.withLock { $0.append(action) } }
        )
        let page = Task { await enricher.prefetch((431...460).map(Self.sparse)) }
        while await log.searches.isEmpty { await settle() }

        // Keep leave queued until the first answer and lookup have completed.
        page.cancel()
        await gate.open()
        await page.value

        #expect(await log.searches.map(\.count) == [20])
        #expect(await log.workFetches.isEmpty)
        let leaves = pendingLeaves.withLock { $0 }
        #expect(leaves.count == 1)
        for leave in leaves { await leave() }
    }

    /// One of the two cards goes away. The other one is alone now, so its own page is the
    /// one request, and nothing is asked about the card that left.
    @Test func theCardThatStaysStillGetsItsAnswer() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [501, 502], window: .milliseconds(400))
        let leaving = Task { await enricher.enrich(Self.sparse(501)) }
        let staying = Task { await enricher.enrich(Self.sparse(502)) }
        await settle()

        leaving.cancel()
        #expect(await staying.value?.rating == "General Audiences")
        #expect(await leaving.value == nil)
        #expect(await log.searches.isEmpty)
        #expect(await log.workFetches == [502])
    }

    /// Two callers for the same 30 works: the search goes on for the one that stays.
    @Test func aSharedLookupGoesOnForTheCallerThatStays() async {
        let log = LookupLog()
        let gate = SearchGate()
        let pendingLeaves = OSAllocatedUnfairLock(initialState: [@Sendable () async -> Void]())
        let enricher = AO3SparseWorkEnricher(
            searchByIDs: { ids in
                await log.search(ids)
                await gate.wait()
                return ids.map { Self.full($0) }
            },
            fetchWork: { id in
                await log.fetch(id)
                return Self.full(id)
            },
            gatherWindow: .milliseconds(600),
            scheduleLeave: { action in pendingLeaves.withLock { $0.append(action) } }
        )
        let rows = (601...630).map(Self.sparse)
        let leaving = Task { await enricher.prefetch(rows) }
        await settle()
        let staying = Task { await enricher.prefetch(Array(rows.suffix(5))) }
        while await log.searches.isEmpty { await settle() }

        leaving.cancel()
        await gate.open()
        await staying.value
        await leaving.value

        // The first 20 were already out; of the other ten only the five still wanted follow.
        #expect(await log.searches.map(\.count) == [20, 5])
        #expect(await log.searches.last == Array(626...630))
        let leaves = pendingLeaves.withLock { $0 }
        for leave in leaves { await leave() }
    }

    /// A work page still queued behind the pacer when its card goes away is not fetched.
    @Test func aWorkPageIsCancelledWithItsLastCard() async {
        let cancelled = LockedIDs()
        let started = LockedIDs()
        let enricher = AO3SparseWorkEnricher(
            searchByIDs: { _ in [] },
            fetchWork: { id in
                started.append([id])
                do { try await Task.sleep(for: .seconds(5)) } catch { cancelled.append([id]); throw error }
                return Self.full(id)
            },
            gatherWindow: .zero,
            now: { Date() }
        )
        let card = Task { await enricher.enrich(Self.sparse(701)) }
        while started.ids.isEmpty { await settle() }

        card.cancel()
        #expect(await card.value == nil)
        #expect(cancelled.ids == [701])
    }

    // MARK: - Failures

    @Test(arguments: [
        AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited(retryAfter: nil),
        AO3Error.authenticationRequired
    ])
    func aStoppingErrorSendsNoPerWorkPagesBehindIt(error: AO3Error) async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [], searchError: error)
        let rows = (51...53).map(Self.sparse)

        await enricher.prefetch(rows)
        for row in rows {
            #expect(await enricher.enrich(row) == nil)
        }
        #expect(await log.searches.count == 1)
        #expect(await log.workFetches.isEmpty)
    }

    @Test func afterThePauseTheNextAppearanceAsksAgain() async {
        let log = LookupLog()
        let clock = TestClock()
        let enricher = makeEnricher(
            log: log, searchable: [], searchError: AO3Error.forbidden, clock: clock
        )
        let rows = (81...82).map(Self.sparse)

        await enricher.prefetch(rows)
        await enricher.prefetch(rows)
        #expect(await enricher.enrich(rows[0]) == nil)
        #expect(await log.searches.count == 1)

        clock.advance(by: AO3SparseWorkEnricher.pauseAfterStop + 1)
        await enricher.prefetch(rows)
        #expect(await log.searches.count == 2)
    }

    @Test func aStoppingErrorSkipsTheRestOfTheLookup() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [], searchError: AO3Error.maintenance)

        await enricher.prefetch((201...230).map(Self.sparse))
        // The first 20 stopped; the next 10 were never asked for.
        #expect(await log.searches.map(\.count) == [20])
    }

    @Test(arguments: [AO3Error.server(status: 502), AO3Error.network("offline")])
    func aServerErrorLeavesRowsSparseWithoutPerWorkPages(error: AO3Error) async {
        let log = LookupLog()
        let clock = TestClock()
        let enricher = makeEnricher(log: log, searchable: [], searchError: error, clock: clock)
        let rows = (71...73).map(Self.sparse)

        // The page walk after a failed prefetch: no further search, no work pages.
        await enricher.prefetch(rows)
        for row in rows {
            #expect(await enricher.enrich(row) == nil)
        }
        #expect(await log.searches.count == 1)
        #expect(await log.workFetches.isEmpty)

        // A short hold, not a stop: once it passes, the next appearance asks again.
        clock.advance(by: AO3SparseWorkEnricher.pauseAfterFailure + 1)
        await enricher.prefetch(rows)
        #expect(await log.searches.count == 2)
    }

    @Test func aLookupStillGatheringWhenAnotherStopsSendsNothing() async {
        let log = LookupLog()
        let gate = SearchGate()
        let enricher = AO3SparseWorkEnricher(
            searchByIDs: { ids in
                await log.search(ids)
                await gate.wait()
                throw AO3Error.forbidden
            },
            fetchWork: { id in
                await log.fetch(id)
                return Self.full(id)
            },
            // Wide, so the second lookup is still gathering when the first stops,
            // even on a busy host.
            gatherWindow: .seconds(1),
            now: { Date() }
        )

        let first = Task { await enricher.prefetch([Self.sparse(91), Self.sparse(92)]) }
        while await log.searches.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        // The first search is out; a second page of rows starts gathering behind it.
        let second = Task { await enricher.prefetch([Self.sparse(93), Self.sparse(94)]) }
        try? await Task.sleep(for: .milliseconds(20))
        await gate.open()
        await first.value
        await second.value

        #expect(await log.searches.count == 1)
        #expect(await log.workFetches.isEmpty)
    }

    @Test func anUnreadableSearchPageFallsBackPerWork() async {
        let log = LookupLog()
        let enricher = makeEnricher(log: log, searchable: [], searchError: AO3Error.parse)
        let rows = (61...62).map(Self.sparse)

        await enricher.prefetch(rows)
        for row in rows {
            #expect(await enricher.enrich(row) != nil)
        }
        #expect(await log.workFetches.sorted() == [61, 62])
    }

    @Test func stopsFallbackMatchesTheSubscriptionScan() {
        let errors: [Error] = [
            AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited(retryAfter: 30),
            AO3Error.authenticationRequired, CancellationError(),
            AO3Error.parse, AO3Error.notFound, AO3Error.server(status: 502), URLError(.timedOut)
        ]
        for error in errors {
            #expect(
                AO3SparseWorkEnricher.stopsFallback(error)
                    == SubscriptionScanService.isFatalBatchError(error)
            )
        }
    }

    // MARK: - Page walk

    @Test func pageEnrichmentRunsPrefetchOnceOverEverySparseRowFirst() async {
        let prefetched = LockedIDs()
        let fetched = LockedIDs()
        let rows = [Self.sparse(71), Self.full(72), Self.sparse(73), Self.sparse(71)]

        await AO3SubscriptionsPageEnrichment.enrichPage(
            rows,
            generation: 1,
            sessionGeneration: { 1 },
            note: { _ in },
            prefetch: { works in
                #expect(fetched.ids.isEmpty)
                prefetched.append(works.map(\.id))
            },
            fetch: { work in
                fetched.append([work.id])
                return nil
            }
        )
        #expect(prefetched.ids == [71, 73])
        #expect(fetched.ids.sorted() == [71, 73])
    }

    // MARK: - Request shape (fixture)

    @Test func workIDSearchURLHasTheIDGroupAndNoDateClause() throws {
        let url = try #require(AO3Client.workIDSearchURL(for: [1001, 1002, 1002, -4, 1003]))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = components.queryItems?.first { $0.name == "work_search[query]" }?.value
        #expect(query == "(id:1001 OR id:1002 OR id:1003)")
        #expect(url.path == "/works/search")

        #expect(AO3Client.workIDSearchURL(for: []) == nil)
        #expect(AO3Client.workIDSearchURL(for: Array(1...20)) != nil)
        #expect(AO3Client.workIDSearchURL(for: Array(1...21)) == nil)
    }

    @Test func workIDSearchSendsOneTaggedRequestAndParsesTheFixture() async throws {
        let fixtureURL = try #require(
            Bundle(for: WorkIDSearchFixtureAnchor.self)
                .url(forResource: "ao3_update_search_results", withExtension: "html")
        )
        WorkIDSearchStubProtocol.reset(body: try Data(contentsOf: fixtureURL))
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [WorkIDSearchStubProtocol.self]
        config.urlCache = nil
        let client = AO3Client(session: URLSession(configuration: config), paceSleep: { _ in })

        let page = try await client.workIDSearchPage(for: [1001, 1002, 1003])

        let request = try #require(WorkIDSearchStubProtocol.sent.only)
        #expect(
            request.value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .workIDSearch)
        )
        // No date filter in the query or its own fields. `sort_column=revised_at` is
        // expected: the shared builder always sorts, which drops no work.
        let sentURL = try #require(request.url)
        let items = try #require(URLComponents(url: sentURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(
            items.first { $0.name == "work_search[query]" }?.value == "(id:1001 OR id:1002 OR id:1003)"
        )
        let dateFields: Set = ["work_search[revised_at]", "work_search[date_from]", "work_search[date_to]"]
        #expect(!items.contains { dateFields.contains($0.name) })
        #expect(page.works.map(\.id) == [1001, 1002])
        #expect(page.works.allSatisfy { !AO3SparseWorkEnricher.isSparse($0) })
    }

    @Test func featureTagIsItsOwn() {
        #expect(AO3AutomatedFeature.workIDSearch.token == "feature=work-id-search")
        #expect(AO3RequestDefaults.userAgent(feature: .workIDSearch).contains("feature=work-id-search"))
    }
}

private final class LockedIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []

    var ids: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ more: [Int]) {
        lock.lock()
        stored.append(contentsOf: more)
        lock.unlock()
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(interval)
        lock.unlock()
    }
}

private extension Collection {
    var only: Element? { count == 1 ? first : nil }
}
