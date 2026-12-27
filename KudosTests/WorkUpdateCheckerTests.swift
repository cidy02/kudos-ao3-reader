import Foundation
import SwiftData
import Testing
@testable import Kudos

private final class WorkUpdateProbe: URLProtocol, @unchecked Sendable {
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

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let body = Self.body
        Self.lock.unlock()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// T-255 & T-653: Home's update sweep runs from a `.task` that SwiftUI cancels on
/// a tab switch. It caps each pass at 15 due works (most recently read first),
/// paces requests ≥ 3 s apart with `feature=update-checks`, skips works covered
/// by mail subscriptions while mail is connected, and stops cleanly on cancel.
@MainActor
@Suite(.serialized)
struct WorkUpdateCheckerTests {
    private actor FetchCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    private actor IDRecorder {
        private(set) var ids: [Int] = []
        func record(_ id: Int) { ids.append(id) }
    }

    private final class WaitRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [TimeInterval] = []
        func append(_ wait: TimeInterval) {
            lock.lock()
            values.append(wait)
            lock.unlock()
        }
        var all: [TimeInterval] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    private static let minimalWorkHTML = """
    <html><body>
    <h2 class="title heading">A WIP</h2>
    <h3 class="byline heading"><a rel="author" href="/users/alice">alice</a></h3>
    <dl class="work meta group">
      <dd class="fandom tags"><ul class="commas"><li><a class="tag" href="#">Fandom</a></li></ul></dd>
      <dl class="stats"><dd class="chapters">2/?</dd></dl>
    </dl>
    </body></html>
    """

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ChapterUpdateEvent.self, SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private func makeWIP(
        id: Int,
        lastReadDate: Date? = nil,
        in context: ModelContext
    ) -> SavedWork {
        let work = SavedWork(
            title: "WIP \(id)",
            author: "Someone",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.chapters = "1/?"
        work.lastReadDate = lastReadDate
        context.insert(work)
        return work
    }

    private func makeGroups(chapters: String = "2/?") -> AO3WorkTagGroups {
        var groups = AO3WorkTagGroups()
        groups.fandoms = ["A Fandom"]
        groups.chapters = chapters
        return groups
    }

    private func makeStubClient(
        waits: WaitRecorder = WaitRecorder(),
        paceSleep: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) -> AO3Client {
        WorkUpdateProbe.reset(body: Data(Self.minimalWorkHTML.utf8))
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [WorkUpdateProbe.self]
        config.urlCache = nil
        return AO3Client(
            session: URLSession(configuration: config),
            paceSleep: paceSleep ?? { wait in waits.append(wait) }
        )
    }

    @Test func stackingResumesOnlyForChaptersPostedAfterEntering() async throws {
        let context = try makeContext()
        let work = SavedWork(title: "WIP", author: "Writer")
        work.ao3WorkID = 42
        work.chapters = "4/?"
        work.knownChapterCount = 2
        work.setReadingStatus(.stacking)
        work.stackThreshold = 3
        context.insert(work)
        for posted in [6, 7] {
            var groups = AO3WorkTagGroups()
            groups.fandoms = ["Fandom"]
            groups.chapters = "\(posted)/?"
            let response = groups
            work.lastUpdateCheck = nil
            await WorkUpdateChecker.checkForUpdates(among: [work], in: context) { _ in response }
            #expect(work.readingStatusRaw == (posted == 6 ? "stacking" : "reading"))
        }
        let events = try context.fetch(FetchDescriptor<ChapterUpdateEvent>(sortBy: [SortDescriptor(\.chapterCount)]))
        try #require(events.count == 2)
        #expect(events.map(\.workID) == [work.id, work.id])
        #expect(events.map(\.previousChapterCount) == [4, 6])
        #expect(events.map(\.chapterCount) == [6, 7])
    }

    /// `fetchThrows`: the in-flight fetch sees the cancellation (the usual case) or
    /// finishes first. Either way the sweep stops after it, and no work it never
    /// asked AO3 about is stamped.
    @Test(arguments: [true, false])
    func aCancelledSweepStopsAfterTheFetchInFlight(fetchThrows: Bool) async throws {
        let context = try makeContext()
        let works = (1...3).map { makeWIP(id: $0, in: context) }
        let counter = FetchCounter()

        await Task {
            await WorkUpdateChecker.checkForUpdates(among: works, in: context) { _ in
                await counter.increment()
                withUnsafeCurrentTask { $0?.cancel() }
                if fetchThrows { throw CancellationError() }
                var groups = AO3WorkTagGroups()
                groups.fandoms = ["A Fandom"]
                groups.chapters = "2/?"
                return groups
            }
        }.value

        #expect(await counter.count == 1)
        #expect((works[0].lastUpdateCheck != nil) == !fetchThrows)
        #expect(works[1].lastUpdateCheck == nil)
        #expect(works[2].lastUpdateCheck == nil)
    }

    @Test func capsPassAtFifteenMostRecentlyReadFirstAndLeavesSixteenthUnstamped() async throws {
        let context = try makeContext()
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        // Work 16 was never read (`lastReadDate == nil`); works 1..15 have
        // increasing `lastReadDate` so work 15 is most recently read, work 1 oldest.
        // Insert in ascending order (worst case for an unsorted sweep).
        let unread = makeWIP(id: 16, lastReadDate: nil, in: context)
        let readWorks = (1...15).map { id in
            makeWIP(id: id, lastReadDate: base.addingTimeInterval(Double(id) * 60), in: context)
        }
        let works = [unread] + readWorks
        let recorder = IDRecorder()
        let response = makeGroups()

        await WorkUpdateChecker.checkForUpdates(among: works, in: context) { id in
            await recorder.record(id)
            return response
        }

        #expect(WorkUpdateChecker.maxPerPass == 15)
        let firstPass = await recorder.ids
        #expect(firstPass == Array((1...15).reversed()))
        for work in readWorks {
            #expect(work.lastUpdateCheck != nil)
        }
        #expect(unread.lastUpdateCheck == nil)

        // A second pass picks up the leftover 16th work without re-fetching the 15.
        let secondRecorder = IDRecorder()
        await WorkUpdateChecker.checkForUpdates(among: works, in: context) { id in
            await secondRecorder.record(id)
            return response
        }
        #expect(await secondRecorder.ids == [16])
        #expect(unread.lastUpdateCheck != nil)
    }

    @Test func skipsSubscribedWorksWhileMailIsConnectedAndChecksThemWhenDisconnected() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let loadedSubWork = makeWIP(id: 101, lastReadDate: now.addingTimeInterval(500), in: context)
        let scanSubWork = makeWIP(id: 102, lastReadDate: now.addingTimeInterval(400), in: context)
        let mailPinnedWork = makeWIP(id: 103, lastReadDate: now.addingTimeInterval(300), in: context)
        let authorMailWork = makeWIP(id: 104, lastReadDate: now.addingTimeInterval(200), in: context)
        let unsubscribedWork = makeWIP(id: 105, lastReadDate: now.addingTimeInterval(100), in: context)
        let works = [loadedSubWork, scanSubWork, mailPinnedWork, authorMailWork, unsubscribedWork]

        let loadedSubs = [AO3WorkSummary.subscription(id: 101, title: "Sub", authors: ["Author"])]
        let scanFollows = [102]
        let mailUpdates = [
            SubscriptionUpdate(
                uid: 1, workID: 103, chapterID: 9001, chapterNumber: 2, isNewWork: false,
                isContested: false, isAnchoredToWork: true, workTitle: "Pinned", author: "A",
                at: now, source: .work
            ),
            SubscriptionUpdate(
                uid: 2, workID: 104, chapterID: nil, chapterNumber: nil, isNewWork: false,
                isContested: false, isAnchoredToWork: false, workTitle: "By Author", author: "B",
                at: now, source: .author("b")
            ),
        ]

        let connectedIDs = WorkUpdateChecker.mailCoveredWorkIDs(
            mailConnected: true,
            loadedSubscriptions: loadedSubs,
            scanFollowedWorkIDs: scanFollows,
            mailUpdates: mailUpdates
        )
        let response = makeGroups()
        let connectedRecorder = IDRecorder()

        await WorkUpdateChecker.checkForUpdates(
            among: works,
            in: context,
            mailCoveredWorkIDs: { connectedIDs }
        ) { id in
            await connectedRecorder.record(id)
            return response
        }

        // Works 101, 102, 103 are skipped and unstamped; 104 (unpinned author mail) and 105 are checked.
        #expect(await connectedRecorder.ids == [104, 105])
        #expect(loadedSubWork.lastUpdateCheck == nil)
        #expect(scanSubWork.lastUpdateCheck == nil)
        #expect(mailPinnedWork.lastUpdateCheck == nil)
        #expect(authorMailWork.lastUpdateCheck != nil)
        #expect(unsubscribedWork.lastUpdateCheck != nil)

        // When mail is disconnected, those same subscription sources no longer skip works.
        let disconnectedIDs = WorkUpdateChecker.mailCoveredWorkIDs(
            mailConnected: false,
            loadedSubscriptions: loadedSubs,
            scanFollowedWorkIDs: scanFollows,
            mailUpdates: mailUpdates
        )
        #expect(disconnectedIDs.isEmpty)
        let disconnectedRecorder = IDRecorder()

        await WorkUpdateChecker.checkForUpdates(
            among: works,
            in: context,
            mailCoveredWorkIDs: { disconnectedIDs }
        ) { id in
            await disconnectedRecorder.record(id)
            return response
        }

        #expect(await disconnectedRecorder.ids == [101, 102, 103])
    }

    @Test func mailSkippedWorkDoesNotConsumePassSlot() async throws {
        let context = try makeContext()
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        // 16 due works: the most recently read (id 16) is covered by mail,
        // so all 15 non-covered works still fit in one pass.
        let works = (1...16).map { id in
            makeWIP(id: id, lastReadDate: base.addingTimeInterval(Double(id) * 60), in: context)
        }
        let recorder = IDRecorder()
        let response = makeGroups()

        await WorkUpdateChecker.checkForUpdates(
            among: works,
            in: context,
            mailCoveredWorkIDs: { [16] }
        ) { id in
            await recorder.record(id)
            return response
        }

        #expect(await recorder.ids == Array((1...15).reversed()))
        #expect(works[15].lastUpdateCheck == nil)
    }

    @Test func productionFetchSendsUpdateChecksUserAgentAndPacesThreeSecondsApart() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let first = makeWIP(id: 201, lastReadDate: now.addingTimeInterval(120), in: context)
        let second = makeWIP(id: 202, lastReadDate: now.addingTimeInterval(60), in: context)
        let waits = WaitRecorder()
        let client = makeStubClient(waits: waits)

        let suite = "work-update-checker-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        await WorkUpdateChecker.checkForUpdates(
            among: [second, first],
            in: context,
            client: client,
            seenStoreDefaults: defaults
        )

        // Probe answers every URL with `minimalWorkHTML` (not a search results page),
        // so the batched search fails parsing and falls back to per-work fetches.
        let requests = WorkUpdateProbe.sent
        try #require(requests.count == 3)
        #expect(requests[0].url?.path == "/works/search")
        #expect(
            requests[0].value(forHTTPHeaderField: "User-Agent")
                == AO3RequestDefaults.userAgent(feature: .updateSearch)
        )
        #expect(requests[1].url?.absoluteString == "https://archiveofourown.org/works/201?view_adult=true")
        #expect(requests[2].url?.absoluteString == "https://archiveofourown.org/works/202?view_adult=true")
        let expectedUA = AO3RequestDefaults.userAgent(feature: .updateChecks)
        #expect(expectedUA.contains("feature=update-checks"))
        for request in requests.dropFirst() {
            #expect(request.value(forHTTPHeaderField: "User-Agent") == expectedUA)
        }
        // paceSleep records instead of sleeping, so subsequent update-check starts owe ~3 s.
        #expect(waits.all.contains { $0 >= 2.5 && $0 <= 3.0 })
        #expect(first.lastUpdateCheck != nil)
        #expect(second.lastUpdateCheck != nil)

        // Other callers using default `workTags(workID:)` keep the plain UA and no 3 s update-check pace.
        let plainWaits = WaitRecorder()
        let plainClient = makeStubClient(waits: plainWaits)
        _ = try await plainClient.workTags(workID: 301)
        _ = try await plainClient.workTags(workID: 302)
        let plainRequests = WorkUpdateProbe.sent
        try #require(plainRequests.count == 2)
        for request in plainRequests {
            #expect(request.value(forHTTPHeaderField: "User-Agent") == AO3RequestDefaults.userAgent)
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("feature=update-checks") != true)
        }
        #expect(plainWaits.all.allSatisfy { $0 < 2.5 })
    }

    @Test func cancelledPassDuringThreeSecondPaceStopsWithoutStamping() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let first = makeWIP(id: 401, lastReadDate: now.addingTimeInterval(120), in: context)
        let second = makeWIP(id: 402, lastReadDate: now.addingTimeInterval(60), in: context)
        let client = makeStubClient(paceSleep: { wait in
            if wait >= 2.5 {
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        })

        let suite = "work-update-checker-cancel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        await Task {
            await WorkUpdateChecker.checkForUpdates(
                among: [first, second],
                in: context,
                client: client,
                seenStoreDefaults: defaults
            )
        }.value

        // Request 1 is the batched search (returns `minimalWorkHTML` → parse error);
        // cancelling during the 3 s pace before fallback work 401 leaves both works unstamped.
        #expect(WorkUpdateProbe.sent.count == 1)
        #expect(WorkUpdateProbe.sent[0].url?.path == "/works/search")
        #expect(first.lastUpdateCheck == nil)
        #expect(second.lastUpdateCheck == nil)
    }

    /// While AO3's 429 pause runs, every request is refused before it is sent. A check that
    /// stamped the work then would hide a new chapter for good: the stamp is the date the
    /// next search looks from.
    @Test(arguments: [true, false])
    func aPassUnderAO3sPauseMarksNothingAsChecked(searches: Bool) async throws {
        let context = try makeContext()
        let works = [makeWIP(id: 501, in: context), makeWIP(id: 502, in: context)]
        let asked = FetchCounter()
        let suite = "work-update-checker-pause-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let search: @Sendable (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage = { _, _ in
            await asked.increment()
            throw AO3Error.rateLimited(retryAfter: 60)
        }
        await WorkUpdateChecker.checkForUpdates(
            among: works,
            in: context,
            searchBatch: searches ? search : nil,
            seenStoreDefaults: defaults,
            fetchTags: { _ in
                await asked.increment()
                throw AO3Error.rateLimited(retryAfter: 60)
            }
        )
        // The first refusal ends the pass.
        #expect(await asked.count == 1)
        #expect(works.allSatisfy { $0.lastUpdateCheck == nil })
    }

    /// Offline, or AO3 failing: nothing was learned, so nothing is stamped, and the pass
    /// ends after two in a row. A page that did come and couldn't be read waits its turn.
    @Test func aPassWithNoAnswersMarksNothingAsChecked() async throws {
        let context = try makeContext()
        for error in [URLError(.notConnectedToInternet) as any Error, AO3Error.server(status: 503)] {
            let works = (601...605).map { makeWIP(id: $0, in: context) }
            let asked = FetchCounter()
            await WorkUpdateChecker.checkForUpdates(among: works, in: context, fetchTags: { _ in
                await asked.increment()
                throw error
            })
            #expect(await asked.count == 2)
            #expect(works.allSatisfy { $0.lastUpdateCheck == nil })
        }

        let unreadable = (611...613).map { makeWIP(id: $0, in: context) }
        await WorkUpdateChecker.checkForUpdates(among: unreadable, in: context, fetchTags: { _ in
            throw AO3Error.parse
        })
        #expect(unreadable.allSatisfy { $0.lastUpdateCheck != nil })
    }
}
