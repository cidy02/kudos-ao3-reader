import Foundation
import Testing
@testable import Kudos

// MARK: - Subscriptions scan batched search

extension AO3WorkUpdateSearchTests {
    @Test func subscriptionScanUsesFixtureSearchPageAndRecordsUnchangedAndChangedWorks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)
        let page = try AO3Client.parseUpdateSearchPage(try loadSearchResultsFixture(), page: 1)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        seed.upsert(makeSnapshot(workID: 1001, posted: 2, checkedAt: checkedAt, seenBySearch: true))
        seed.upsert(makeSnapshot(workID: 1002, posted: 8, checkedAt: checkedAt, seenBySearch: true))
        seed.upsert(makeSnapshot(workID: 1003, posted: 4, checkedAt: checkedAt, seenBySearch: true))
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
        try #require(fetcher.searchBatches.count == 1)
        #expect(fetcher.searchBatches[0].workIDs == [1001, 1002, 1003])
        #expect(
            AO3WorkUpdateSearch.queryString(for: fetcher.searchBatches[0])
                == "(id:1001 OR id:1002 OR id:1003) AND revised_at:>=2026-11-30"
        )
        #expect(fetcher.perWorkRequestedIDs.isEmpty)

        // Work 1001 grew 2 → 3: Waiting update keeps the exact same shape & symbols.
        try #require(service.updates.count == 1)
        let update = service.updates[0]
        #expect(update.workID == 1001)
        #expect(update.change == .newChapter(number: 3))
        #expect(update.rating == "Teen And Up Audiences")
        #expect(update.categories == ["F/M"])
        #expect(update.warnings == ["No Archive Warnings Apply"])
        // Work 1003 was previously seen by search and absent from date-filtered search → stamped unchanged.
        #expect(service.file.snapshot(for: 1003)?.checkedAt == now)
        #expect(service.file.snapshot(for: 1003)?.chaptersPosted == 4)
        #expect(service.file.snapshot(for: 1003)?.seenBySearch == true)
    }

    @Test func subscriptionScanUpgradedBatchRunsUnfilteredOnceSeedsSeenThenFiltersNextPass() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-seed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let clock = MutableClock(try utcDate(2026, 12, 6))
        let page = try AO3Client.parseUpdateSearchPage(try loadSearchResultsFixture(), page: 1)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        seed.upsert(makeSnapshot(workID: 1001, posted: 3, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1002, posted: 8, checkedAt: checkedAt))
        let store = SubscriptionScanStore(directoryURL: directory, authenticationScope: "signed-in:ada")
        try store.save(seed)

        let follows = [
            SubscriptionScanFollow(workID: 1001, title: "Lanterns Over Harbour", author: "ada"),
            SubscriptionScanFollow(workID: 1002, title: "Locked Sea Glass", author: "bea")
        ]
        let firstFetcher = BatchFakeSubscriptionFetcher(
            follows: follows,
            searchHandler: { _, _ in page }
        )
        let service = SubscriptionScanService(
            store: store,
            timing: SubscriptionScanTiming(now: { clock.now }, sleep: { _ in }, pause: .zero)
        )

        await service.run(username: "ada", fetcher: firstFetcher)

        #expect(service.phase == .finished)
        try #require(firstFetcher.searchBatches.count == 1)
        #expect(firstFetcher.searchBatches[0].sinceDate == nil)
        #expect(AO3WorkUpdateSearch.queryString(for: firstFetcher.searchBatches[0]) == "(id:1001 OR id:1002)")
        #expect(firstFetcher.perWorkRequestedIDs.isEmpty)
        #expect(service.file.snapshot(for: 1001)?.seenBySearch == true)
        #expect(service.file.snapshot(for: 1002)?.seenBySearch == true)

        // Next scan 7 hours later: both are now seenBySearch so the query is date-filtered
        // (Dec 6 minus 1-day margin → 2026-12-05) and stamps both unchanged with 0 per-work fetches.
        clock.advance(by: 7 * 3600)
        let secondFetcher = BatchFakeSubscriptionFetcher(
            follows: follows,
            searchHandler: { _, pageNum in AO3SearchPage(works: [], currentPage: pageNum, totalPages: 1) }
        )
        await service.run(username: "ada", fetcher: secondFetcher)

        #expect(service.phase == .finished)
        try #require(secondFetcher.searchBatches.count == 1)
        #expect(secondFetcher.searchBatches[0].sinceDate != nil)
        #expect(
            AO3WorkUpdateSearch.queryString(for: secondFetcher.searchBatches[0])
                == "(id:1001 OR id:1002) AND revised_at:>=2026-12-05"
        )
        #expect(secondFetcher.perWorkRequestedIDs.isEmpty)
        #expect(service.file.snapshot(for: 1001)?.checkedAt == clock.now)
        #expect(service.file.snapshot(for: 1002)?.checkedAt == clock.now)
    }

    @Test func subscriptionScanFallsBackPerWorkForPreT660SnapshotNeverSeenBySearch() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-pre-t660-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let clock = MutableClock(try utcDate(2026, 12, 6))
        let page = try AO3Client.parseUpdateSearchPage(try loadSearchResultsFixture(), page: 1)

        // Pre-T-660 snapshots have no `seenBySearch` key in JSON (decodes as `nil`).
        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        seed.upsert(makeSnapshot(workID: 1001, posted: 2, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1002, posted: 8, checkedAt: checkedAt))
        seed.upsert(makeSnapshot(workID: 1003, posted: 4, checkedAt: checkedAt))
        let encodedSeed = try JSONEncoder().encode(seed)
        #expect(String(data: encodedSeed, encoding: .utf8)?.contains("seenBySearch") == false)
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
            timing: SubscriptionScanTiming(now: { clock.now }, sleep: { _ in }, pause: .zero)
        )

        #expect(service.file.snapshot(for: 1003)?.seenBySearch == nil)
        await service.run(username: "ada", fetcher: fetcher)

        #expect(service.phase == .finished)
        try #require(fetcher.searchBatches.count == 1)
        #expect(fetcher.searchBatches[0].sinceDate == nil)
        #expect(AO3WorkUpdateSearch.queryString(for: fetcher.searchBatches[0]) == "(id:1001 OR id:1002 OR id:1003)")
        // 1003 was absent from the unfiltered search → falls back per-work and records seenBySearch = false.
        #expect(fetcher.perWorkRequestedIDs == [1003])
        #expect(Set(service.updates.map(\.workID)) == [1001, 1003])
        #expect(service.file.snapshot(for: 1001)?.seenBySearch == true)
        #expect(service.file.snapshot(for: 1002)?.seenBySearch == true)
        #expect(service.file.snapshot(for: 1003)?.chaptersPosted == 5)
        #expect(service.file.snapshot(for: 1003)?.seenBySearch == false)

        // Next scan 7 hours later with empty search results: batch is now date-filtered,
        // 1001 & 1002 stay unchanged without per-work fetches, and 1003 still falls back per-work.
        clock.advance(by: 7 * 3600)
        let secondFetcher = BatchFakeSubscriptionFetcher(
            follows: fetcher.follows,
            searchHandler: { _, pageNum in AO3SearchPage(works: [], currentPage: pageNum, totalPages: 1) },
            workFactsByID: [
                1003: SubscriptionScanWorkFacts(
                    title: "Hidden Room", author: "cora", chaptersPosted: 6, chaptersTotal: nil,
                    words: 6_000, updatedText: "06 Dec 2026",
                    updatedAt: SubscriptionScanWorkFacts.parseUpdatedDate("06 Dec 2026"),
                    isComplete: false
                )
            ]
        )
        await service.run(username: "ada", fetcher: secondFetcher)

        #expect(service.phase == .finished)
        try #require(secondFetcher.searchBatches.count == 1)
        #expect(
            AO3WorkUpdateSearch.queryString(for: secondFetcher.searchBatches[0])
                == "(id:1001 OR id:1002 OR id:1003) AND revised_at:>=2026-12-05"
        )
        #expect(secondFetcher.perWorkRequestedIDs == [1003])
        #expect(service.file.snapshot(for: 1003)?.chaptersPosted == 6)
        #expect(service.file.snapshot(for: 1003)?.seenBySearch == false)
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
        #expect(service.file.snapshot(for: 1001)?.seenBySearch == nil)
    }

    @Test func subscriptionScanSplitsTwentySixFollowsIntoTwoSearchBatches() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("t660-scan-26-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkedAt = try utcDate(2026, 12, 1)
        let now = try utcDate(2026, 12, 6)

        var seed = SubscriptionScanFile.empty(scope: "signed-in:ada")
        let follows = (1 ... 26).map { id -> SubscriptionScanFollow in
            seed.upsert(makeSnapshot(workID: id, posted: 1, checkedAt: checkedAt, seenBySearch: true))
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

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        current = initial
    }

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
