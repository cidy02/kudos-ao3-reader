import Foundation
import SwiftData
import Testing
@testable import Kudos

/// AO3 as these tests need it: one work page and one HTML download, counted, with room
/// for whatever happens meanwhile. Nothing here reaches the network.
@MainActor
private final class FakeAO3 {
    private(set) var pages = 0
    private(set) var downloads = 0
    var pageHTML = ""
    var finalURL: URL?
    var copy = Data()
    /// Runs before the page (or the download) is answered: what the reader does while it
    /// loads, or the error AO3 answers with.
    var beforePage: (() async throws -> Void)?
    var beforeDownload: (() async throws -> Void)?
    /// When each work page was asked for.
    private(set) var pageTimes: [ContinuousClock.Instant] = []

    /// The HTML-only menu page for `id`, rated `rating`.
    init(id: Int, rating: String = "General Audiences") throws {
        pageHTML = try Self.fixture("ao3_download_work_menu_html_only")
            .replacingOccurrences(of: "900000001", with: String(id))
            .replacingOccurrences(of: ">General Audiences<", with: ">\(rating)<")
        finalURL = URL(string: "https://archiveofourown.org/works/\(id)")
        copy = Data(try Self.fixture("ao3_download_one_chapter").utf8)
    }

    static func fixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func page() async throws -> (html: String, finalURL: URL?) {
        pages += 1
        pageTimes.append(.now)
        try await beforePage?()
        return (pageHTML, finalURL)
    }

    private func download() async throws -> (data: Data, assessment: AO3DownloadGuard.Assessment) {
        downloads += 1
        try await beforeDownload?()
        return (copy, AO3DownloadGuard.Assessment(
            failure: nil, replacesStoredFile: true, updatesDownloadTimestamp: true, downloadUpdatedAt: 7
        ))
    }

    var requests: AO3DownloadPlan.Requests {
        AO3DownloadPlan.Requests(
            workPage: { _, _ in try await self.page() },
            html: { _, _, _ in try await self.download() },
            epub: { _ in throw AO3Error.notFound }
        )
    }
}

/// The phone test build's downloads end to end, AO3 stood in for: the rating a work's page
/// shows, what a failed download leaves behind, and what the queue and a bulk run do next.
@MainActor
@Suite(.serialized)
struct HTMLDownloadPathTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ChapterUpdateEvent.self, SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self, ReadingSession.self, ReadingFavorite.self,
            FandomReadWatermark.self
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
    }

    private func works(in context: ModelContext) throws -> [SavedWork] {
        try context.fetch(FetchDescriptor<SavedWork>())
    }

    private func cleanUp(_ context: ModelContext, id: Int) {
        for work in (try? works(in: context)) ?? [] {
            AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        AO3LearnedRatings.shared.note("General Audiences", forWorkID: id)
    }

    @discardableResult
    private func record(_ id: Int, rating: String = "General Audiences", in context: ModelContext) -> SavedWork {
        let work = SavedWork(
            title: "The Lighthouse Almanac", author: "Riley Harbor",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.rating = rating
        work.hasEPUB = false
        context.insert(work)
        return work
    }

    private func item(_ id: Int, rating: String = "General Audiences") -> DownloadQueue.Item {
        DownloadQueue.Item(
            id: id, title: "The Lighthouse Almanac",
            sourceURL: URL(string: "https://archiveofourown.org/works/\(id)"),
            isComplete: true, seriesURL: "", rating: rating
        )
    }

    private func queue(_ ao3: FakeAO3, hold: DownloadQueue.RateLimitHold? = nil) -> DownloadQueue {
        DownloadQueue(
            verifyAvailability: { _, _ in }, sleep: { _ in }, rateLimitHold: hold, menuRequests: ao3.requests
        )
    }

    private func finish(_ queue: DownloadQueue) async {
        for _ in 0..<500 where queue.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!queue.isRunning)
    }

    // MARK: The rating the page shows

    @Test func aRatingRaisedOnAO3StaysThoughTheDownloadThenFails() async throws {
        let id = 910_000_001
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        let twin = record(id, in: context)
        let ao3 = try FakeAO3(id: id, rating: "Explicit")
        ao3.beforeDownload = { throw AO3Error.notFound }

        await #expect(throws: AO3Error.notFound) {
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: work, in: context, signedIn: false, requests: ao3.requests
            )
        }
        #expect(work.rating == "Explicit")
        // A second record of the same work doesn't go on showing it.
        #expect(twin.rating == "Explicit")
        #expect(!WorkReaderPreparation.hasReadableCopy(for: work))
    }

    @Test func anUpdateKeepsTheRatingItsPageShowed() async throws {
        let id = 910_000_002
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.hasEPUB = true
        work.chapters = "3/3"
        work.knownChapterCount = 1
        try Data("an invented EPUB".utf8).write(to: work.fileURL)
        #expect(work.hasUpdate)
        let ao3 = try FakeAO3(id: id, rating: "Mature")
        ao3.beforeDownload = { throw AO3Error.notFound }

        await #expect(throws: AO3Error.notFound) {
            _ = try await WorkReaderPreparation.updateDownloadedEPUB(for: work, in: context, requests: ao3.requests)
        }
        #expect(ao3.pages == 1)
        #expect(work.rating == "Mature")
    }

    /// The listing was read before the rating went up, and the record the failed download
    /// made is gone: the work stays covered all the same.
    @Test func aListingReadBeforeTheRatingWentUpIsCoveredToo() async throws {
        let id = 910_000_003
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        var listing = AO3WorkSummary.subscription(id: id, title: "The Lighthouse Almanac", authors: ["riley"])
        listing.rating = "General Audiences"
        let gate = PrivacyGate()
        #expect(!gate.isHidden(listing, enabled: true, mode: .hide))

        let ao3 = try FakeAO3(id: id, rating: "Explicit")
        ao3.beforeDownload = { throw AO3Error.notFound }
        let queue = queue(ao3)
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(try works(in: context).isEmpty)
        #expect(gate.isHidden(listing, enabled: true, mode: .hide))
        #expect(gate.isBlurred(listing, enabled: true, mode: .obscure))
        #expect(gate.isConcealed(listing, enabled: true))
        #expect(gate.isHidden(remoteID: id, rating: "General Audiences", enabled: true, mode: .hide))
        #expect(gate.isBlurred(remoteID: id, rating: "General Audiences", enabled: true, mode: .obscure))
        #expect(!gate.isHidden(listing, enabled: false, mode: .hide))
        // A record made from that listing starts with the rating AO3 shows now.
        let made = try ReadingQueueService.ensureLocalMetadata(for: listing, in: context)
        #expect(made.rating == "Explicit")

        AO3LearnedRatings.shared.note("Teen And Up Audiences", forWorkID: id)
        #expect(!gate.isHidden(listing, enabled: true, mode: .hide))
    }

    // MARK: The queue

    @Test func aWorkRatedUpWhileItWaitedIsSkippedNotFailed() async throws {
        let id = 910_000_004
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let ao3 = try FakeAO3(id: id, rating: "Explicit")
        let queue = queue(ao3)
        queue.enqueue([item(id)], into: context, allowsItem: { _ in !AO3LearnedRatings.shared.isAdult(id) })
        await finish(queue)

        #expect(ao3.pages == 1)
        #expect(ao3.downloads == 0)
        #expect(queue.items.map(\.status) == [.skipped])
        // Nothing is said about it, and nothing is left of it.
        #expect(queue.stopNotice == nil)
        #expect(try works(in: context).isEmpty)
    }

    /// AO3's pause as the queue sees it: on from the first 429, off once it is waited out.
    private actor Pause {
        private var remaining: TimeInterval?
        private(set) var waits = 0
        func start() { remaining = 60 }
        func left() -> TimeInterval? { remaining }
        func waitOut() {
            waits += 1
            remaining = nil
        }

        nonisolated var hold: DownloadQueue.RateLimitHold {
            DownloadQueue.RateLimitHold(remaining: { await self.left() }, waitOut: { await self.waitOut() })
        }
    }

    @Test func aWorkAO3PausedOnIsTriedAgainOnce() async throws {
        let id = 910_000_005
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let ao3 = try FakeAO3(id: id)
        let pause = Pause()
        ao3.beforePage = {
            guard ao3.pages == 1 else { return }
            await pause.start()
            throw AO3Error.rateLimited(retryAfter: 60)
        }
        let queue = queue(ao3, hold: pause.hold)
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(ao3.pages == 2)
        #expect(await pause.waits == 1)
        #expect(queue.items.map(\.status) == [.done])
        let saved = try #require(try works(in: context).first)
        #expect(WorkReaderPreparation.hasReadableCopy(for: saved))
    }

    @Test func aSecondPauseOnTheSameWorkEndsTheRun() async throws {
        let id = 910_000_006
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let ao3 = try FakeAO3(id: id)
        let pause = Pause()
        ao3.beforePage = {
            await pause.start()
            throw AO3Error.rateLimited(retryAfter: 60)
        }
        let queue = queue(ao3, hold: pause.hold)
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(ao3.pages == 2)
        #expect(queue.items.map(\.status) == [.failed])
        #expect(queue.stopNotice?.contains("1 work wasn't downloaded.") == true)
        #expect(try works(in: context).isEmpty)
    }

    @Test func aWorkCancelledWhileAO3PausedDoesNotComeBack() async throws {
        let id = 910_000_007
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let ao3 = try FakeAO3(id: id)
        let pause = Pause()
        let queue = queue(ao3, hold: pause.hold)
        ao3.beforePage = {
            queue.cancel()
            await pause.start()
            throw AO3Error.rateLimited(retryAfter: 60)
        }
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(ao3.pages == 1)
        #expect(await pause.waits == 0)
        #expect(queue.items.map(\.status) == [.skipped])
        #expect(try works(in: context).isEmpty)
    }

    /// Only works for registered users failed: that is the one failure signing in helps with.
    @Test func theEndNoticeSaysSignInOnlyWhenSigningInHelps() async throws {
        let id = 910_000_008
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let restricted = try FakeAO3(id: id)
        restricted.finalURL = URL(string: "https://archiveofourown.org/users/login")
        let first = queue(restricted)
        first.enqueue([item(id)], into: context)
        await finish(first)
        #expect(first.stopNotice?.contains("registered users") == true)

        let missing = try FakeAO3(id: id)
        missing.beforeDownload = { throw AO3Error.notFound }
        let second = queue(missing)
        second.enqueue([item(id)], into: context)
        await finish(second)
        #expect(second.stopNotice?.contains("Couldn't download the work.") == true)
        #expect(second.stopNotice?.contains("registered users") == false)
    }

    // MARK: What a failed download leaves

    private func recentlyDeleted(_ id: Int, in context: ModelContext) -> (work: SavedWork, deletedAt: Date, due: Date) {
        let work = record(id, in: context)
        let deletedAt = Date(timeIntervalSince1970: 1_796_000_000)
        let due = Date().addingTimeInterval(40 * 86_400)
        PreservedWorkService.softDelete(work, priorDates: (deletedAt, due), in: context)
        return (work, deletedAt, due)
    }

    @Test func aFailedDownloadPutsAWorkBackInRecentlyDeleted() async throws {
        let id = 910_000_009
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let (work, deletedAt, due) = recentlyDeleted(id, in: context)
        let ao3 = try FakeAO3(id: id)
        ao3.beforePage = { #expect(!work.isPendingDeletion) }
        ao3.beforeDownload = { throw AO3Error.notFound }
        let queue = queue(ao3)
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(ao3.downloads == 1)
        #expect(work.isPendingDeletion)
        #expect(work.deletedAt == deletedAt)
        #expect(work.permanentDeletionScheduledAt == due)
    }

    /// The reader favorited it while it downloaded: deleting it again would take it, and
    /// the favorite, off their other devices.
    @Test func aFailedDownloadLeavesAWorkTheReaderKeptMeanwhile() async throws {
        let id = 910_000_010
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let (work, _, _) = recentlyDeleted(id, in: context)
        let ao3 = try FakeAO3(id: id)
        ao3.beforeDownload = {
            work.isFavorite = true
            throw AO3Error.notFound
        }
        let queue = queue(ao3)
        queue.enqueue([item(id)], into: context)
        await finish(queue)

        #expect(ao3.downloads == 1)
        #expect(!work.isPendingDeletion)
        #expect(work.isFavorite)
        #expect(work.deletedAt == nil)
    }

    /// Deleted while it waits its turn: the download would bring it back, here and on
    /// every device that syncs. One that was already deleted when it was asked for comes back.
    @Test func aWorkDeletedWhileItWaitsStaysDeleted() async throws {
        let ids = [910_000_041, 910_000_042, 910_000_043]
        let context = try makeContext()
        defer { ids.forEach { cleanUp(context, id: $0) } }
        let first = record(ids[0], in: context), waiting = record(ids[1], in: context)
        let (alreadyDeleted, _, _) = recentlyDeleted(ids[2], in: context)
        var asked: [Int] = []
        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                asked.append(id)
                if id == ids[0] { PreservedWorkService.softDelete(waiting, in: context) }
                throw AO3Error.notFound
            },
            verifyAvailability: { _, _ in }, sleep: { _ in }
        )
        queue.enqueue(ids.map { item($0) }, into: context)
        await finish(queue)

        #expect(asked == [ids[0], ids[2]])
        #expect(waiting.isPendingDeletion)
        #expect(queue.items.map(\.status) == [.failed, .skipped, .failed])
        #expect(first.modelContext != nil && alreadyDeleted.modelContext != nil)
    }

    /// The same for a copy that arrived meanwhile: finding it must not undo the delete.
    @Test func aWorkDeletedWithItsCopyWhileItWaitsStaysDeleted() async throws {
        let ids = [910_000_044, 910_000_045]
        let context = try makeContext()
        defer { ids.forEach { cleanUp(context, id: $0) } }
        record(ids[0], in: context)
        let waiting = record(ids[1], in: context)
        let queue = DownloadQueue(
            downloadEPUB: { _, _ in
                try FileManager.default.createDirectory(
                    at: waiting.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try Data("copy".utf8).write(to: waiting.fileURL)
                waiting.hasEPUB = true
                PreservedWorkService.softDelete(waiting, in: context)
                throw AO3Error.notFound
            },
            verifyAvailability: { _, _ in }, sleep: { _ in }
        )
        queue.enqueue(ids.map { item($0) }, into: context)
        await finish(queue)

        #expect(waiting.isPendingDeletion)
        #expect(waiting.deletedAt != nil)
    }

    /// Taken out of the collection that asked for it, while it waited.
    @Test func aCollectionAsksOnlyForWhatItStillHolds() throws {
        let context = try makeContext()
        defer { cleanUp(context, id: 910_000_046) }
        let work = record(910_000_046, in: context)
        let collection = WorkCollection(name: "Harbor")
        context.insert(collection)
        collection.keepsWorksOffline = true
        work.collections.append(collection)
        let id = collection.id
        #expect(KeepOffline.collection(id, keeps: work))
        collection.keepsWorksOffline = false
        #expect(!KeepOffline.collection(id, keeps: work))
        collection.keepsWorksOffline = true
        work.collections.removeAll()
        #expect(!KeepOffline.collection(id, keeps: work))
    }

    /// Work Details, a picker or the reader shows the work when its download fails.
    @Test func aRecordOnAScreenGoesWithTheScreen() async throws {
        let context = try makeContext()
        defer { cleanUp(context, id: 910_000_037) }
        let work = record(910_000_037, in: context)
        var screen: WorkRecordHold? = WorkRecordHold([work])
        var sheet: WorkRecordHold? = WorkRecordHold([work])
        DownloadRecordUndo(existing: nil).undo(work, in: context)
        #expect(work.modelContext != nil)
        sheet = nil
        _ = sheet
        try await Task.sleep(for: .milliseconds(50))
        #expect(work.modelContext != nil)
        screen = nil
        _ = screen
        for _ in 0 ..< 100 where work.modelContext != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try works(in: context).isEmpty)

        // One that the reader kept meanwhile stays.
        let kept = record(910_000_037, in: context)
        screen = WorkRecordHold([kept])
        DownloadRecordUndo(existing: nil).undo(kept, in: context)
        kept.isFavorite = true
        screen = nil
        try await Task.sleep(for: .milliseconds(50))
        #expect(try works(in: context).map(\.id) == [kept.id])
    }

    /// The app was closed in the middle of a download.
    @Test func aRecordLeftWithoutItsCopyGoesAtTheNextLaunch() throws {
        let context = try makeContext()
        defer {
            cleanUp(context, id: 910_000_038)
            cleanUp(context, id: 910_000_039)
            cleanUp(context, id: 910_000_040)
        }
        let left = record(910_000_038, in: context), saved = record(910_000_039, in: context)
        let deleted = record(910_000_040, in: context)
        var undo = DownloadRecordUndo(existing: nil)
        for work in [left, saved, deleted] { undo.begin(work, in: context) }
        saved.isSaved = true
        // The reader's own delete: it waits in Recently Deleted.
        PreservedWorkService.softDelete(deleted, in: context)
        try context.save()
        DownloadRecordUndo.dropLeftovers(in: context, isFirst: true)
        #expect(Set(try works(in: context).map(\.id)) == [saved.id, deleted.id])
        #expect(deleted.isPendingDeletion)
    }

    @Test func aNewRecordGoesUnlessTheReaderUsedIt() throws {
        let id = 910_000_011
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let undo = DownloadRecordUndo(existing: nil)
        #expect(undo.changedLibrary)
        let unused = record(id, in: context)
        undo.undo(unused, in: context)
        #expect(try works(in: context).isEmpty)

        let kept = record(id, in: context)
        kept.isFavorite = true
        undo.undo(kept, in: context)
        #expect(try works(in: context).map(\.id) == [kept.id])

        // One that was in the library already is never this download's to take.
        kept.isFavorite = false
        let untouched = DownloadRecordUndo(existing: kept)
        #expect(!untouched.changedLibrary)
        untouched.undo(kept, in: context)
        #expect(try works(in: context).map(\.id) == [kept.id])
    }

    /// A copy that came as HTML, with its download date, is the download's own doing: it
    /// must not read as the reader's change, or Undo would leave the work behind.
    @Test func anHTMLCopyIsNotTheReadersOwnChange() async throws {
        let id = 910_000_012
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        let baseline = RevivedWorkBaseline.capture(work, in: context)
        let ao3 = try FakeAO3(id: id)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        #expect(work.downloadedAt != nil)
        #expect(!work.hasEPUB)
        #expect(!baseline.hasChanges(on: work, in: context))

        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(baseline.hasChanges(on: work, in: context))
    }

    /// Finished syncs, so a Download (not a Read) leaves it alone.
    @Test func downloadLeavesFinishedAndReadStartsAgain() async throws {
        let id = 910_000_016
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.isFinished = true
        let ao3 = try FakeAO3(id: id)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        #expect(work.isFinished)

        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: true, requests: ao3.requests
        )
        #expect(!work.isFinished)
    }

    /// A work whose EPUB was read and freed long ago, downloaded again as HTML: its date
    /// moves, so another device's Clear Reading History sees it may be read here.
    @Test func aFirstHTMLCopyCountsAsANewDownload() async throws {
        let id = 910_000_017
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.epubDigest = "abc"
        work.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(-90 * 86_400)
        #expect(LocalDataClearDialogs.freedHistory(from: [work]).map(\.id) == [work.id])
        let baseline = RevivedWorkBaseline.capture(work, in: context)
        let ao3 = try FakeAO3(id: id)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        #expect(try #require(work.downloadedAt) >= LocalDataClearDialogs.firstHTMLDownloads)
        // The date is the download's doing, not the reader's.
        #expect(!baseline.hasChanges(on: work, in: context))
        // As the other device has it: the record, and no copy.
        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(LocalDataClearDialogs.freedHistory(from: [work]).isEmpty)
    }

    // MARK: New chapters

    @Test func anUpdateThatComesAsHTMLIsTheCopyThatOpens() async throws {
        let id = 910_000_018
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.hasEPUB = true
        work.chapters = "2/2"
        work.knownChapterCount = 1
        work.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(-90 * 86_400)
        try Data("an invented EPUB".utf8).write(to: work.fileURL)
        let ao3 = try FakeAO3(id: id)
        ao3.copy = Data(try FakeAO3.fixture("ao3_download_multi_chapter").utf8)

        let cameAsHTML = try await WorkReaderPreparation.updateDownloadedEPUB(
            for: work, in: context, requests: ao3.requests
        )
        #expect(cameAsHTML)
        #expect(AO3HTMLLibraryStore.opensHTML(forWorkID: work.id))
        #expect(!WorkReaderPreparation.hasReadableEPUB(for: work))
        #expect(!work.hasUpdate)
        // Another device frees its EPUB: its Clear Reading History leaves this work alone.
        #expect(LocalDataClearDialogs.mayHaveCopyElsewhere(work))
        // The EPUB and its highlights stay beside it.
        #expect(work.hasEPUB)
        #expect(FileManager.default.fileExists(atPath: work.fileURL.path))

        // Opening the EPUB instead offers no Update: the copy beside it has the chapter.
        AO3HTMLLibraryStore.setOpensHTML(false, forWorkID: work.id)
        #expect(!work.opensHTMLCopy)
        #expect(!work.hasUpdate)
        #expect(work.newChapterCount == 0)
        // Another device has the record and its own EPUB, not this copy. Its Update stays.
        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(work.hasUpdate)
        #expect(work.newChapterCount == 1)
    }

    /// Caught up in an EPUB that was freed since, with its place in the Afterword. AO3 has
    /// posted one more chapter: the copy opens at its top, not at its end.
    @Test func aFreedEPUBsPlaceDoesntSkipTheNewChapter() async throws {
        let id = 910_000_035
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.chapters = "2/?"
        work.knownChapterCount = 1
        work.readiumLocator = #"{"href":"afterword.xhtml","type":"application/xhtml+xml","title":"Afterword","#
            + #""locations":{"progression":0.5,"totalProgression":0.99}}"#
        let ao3 = try FakeAO3(id: id)
        ao3.copy = Data(try FakeAO3.fixture("ao3_download_multi_chapter").utf8)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: true, requests: ao3.requests
        )
        let place = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(place.chapterCount == 2)
        #expect(place.chaptersBefore == 1)
        #expect(place.fraction < 1)
        #expect((work.readingProgress ?? 0) < 0.9)
    }

    /// Update from inside an EPUB leaves that book open. What was read on in it is where the
    /// HTML copy opens, until the copy itself is read.
    @Test func anUnreadCopyOpensWhereTheEPUBWasReadTo() async throws {
        let context = try makeContext()
        let id = 910_000_036
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.knownChapterCount = 2
        func readEPUB(chapter: Int, at date: Date) {
            work.readiumLocator = #"{"href":"c.xhtml","type":"application/xhtml+xml","title":"Chapter "#
                + #"\#(chapter)","locations":{"progression":0.5,"totalProgression":0.5}}"#
            work.lastReadDate = date
        }
        readEPUB(chapter: 1, at: Date().addingTimeInterval(-600))
        try await AO3HTMLLibraryStore.install(
            Data(try FakeAO3.fixture("ao3_download_multi_chapter").utf8),
            updatedAt: 1, for: work, seedingFromChapters: 2
        )
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work)?.chapterNumber == 1)

        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: work.id)
        #expect(work.usesHTMLPlace)

        // Read on in the EPUB, here or on another device, also before this copy came.
        readEPUB(chapter: 2, at: Date().addingTimeInterval(-300))
        #expect(!work.usesHTMLPlace)
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work)?.chapterNumber == 2)
        #expect(work.usesHTMLPlace)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: work.id)?.chapterNumber == 2)

        // Clear Reading Positions on another device leaves the date and takes the place.
        let place = work.readiumLocator
        work.readiumLocator = ""
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work) == nil)
        work.readiumLocator = place
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work)?.chapterNumber == 2)

        // Read in the copy since: that place is the copy's own.
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 1, fraction: 0.2, readAt: Date(), chapterNumber: 1, chapterCount: 2), forWorkID: work.id
        )
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work)?.chapterNumber == 1)
    }

    /// The iPhone freed its EPUB and downloads the work again, as HTML. The iPad still has
    /// the EPUB, and the count that syncs is the EPUB's.
    @Test func anHTMLDownloadLeavesAnotherDevicesEPUBBehind() async throws {
        let id = 910_000_034
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.epubDigest = "an invented digest"
        work.chapters = "2/2"
        work.knownChapterCount = 1
        let ao3 = try FakeAO3(id: id)
        ao3.copy = Data(try FakeAO3.fixture("ao3_download_multi_chapter").utf8)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        #expect(!work.hasUpdate)
        #expect(work.knownChapterCount == 1)
        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(work.hasUpdate)
    }

    @Test func updateOnAnHTMLCopyFetchesTheChaptersItLacks() async throws {
        let id = 910_000_019
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        work.chapters = "1/?"
        let ao3 = try FakeAO3(id: id)
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        // A work that came without a count starts with the copy's.
        #expect(work.knownChapterCount == 1)
        #expect(!work.hasUpdate)
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 1, fraction: 0.4, readAt: nil, chapterNumber: 1, chapterCount: 1), forWorkID: work.id
        )

        // Chapter 2 is posted, and another device has fetched it: its count synced here.
        work.chapters = "2/?"
        work.knownChapterCount = 2
        #expect(work.hasUpdate)
        #expect(work.newChapterCount == 1)
        // Opening the copy doesn't mark the chapter it lacks as seen.
        HomeView.markUpdateSeen(work, in: context)
        #expect(work.hasUpdate)

        // The copy came with an earlier build, which left the EPUB's old date.
        work.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(-90 * 86_400)
        ao3.copy = Data(try FakeAO3.fixture("ao3_download_multi_chapter").utf8)
        try await WorkReaderPreparation.updateHTMLCopy(for: work, in: context, requests: ao3.requests)
        #expect(LocalDataClearDialogs.mayHaveCopyElsewhere(work))
        #expect(ao3.downloads == 2)
        #expect(!work.hasUpdate)
        let place = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(place.chapterNumber == 1)
        #expect(place.fraction == 0.4)
        #expect(place.chapterCount == 2)
    }

    // MARK: Runs over many works

    /// AO3 asking for a pause ends a run: the next work isn't asked for.
    @Test func aBulkRunStopsWhenAO3AsksForAPause() async throws {
        let id = 910_000_020
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let works = [record(id, in: context), record(id, in: context)]
        let ao3 = try FakeAO3(id: id)
        ao3.beforePage = { throw AO3Error.rateLimited(retryAfter: 60) }
        let outcome = await WorkDownload.downloadCopies(
            works, in: context, queue: nil, marksSaved: true, requests: ao3.requests, allowsWork: { _ in true }
        )
        #expect(ao3.pages == 1)
        #expect(outcome.saved == 0)
        #expect(outcome.stoppedBy as? AO3Error == .rateLimited(retryAfter: 60))
    }

    @Test func aBulkRunLeavesTwoSecondsBetweenWorks() async throws {
        let id = 910_000_021
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let works = [record(id, in: context), record(id, in: context)]
        let ao3 = try FakeAO3(id: id)
        let outcome = await WorkDownload.downloadCopies(
            works, in: context, queue: nil, marksSaved: true, requests: ao3.requests, allowsWork: { _ in true }
        )
        #expect(outcome.saved == 2)
        try #require(ao3.pageTimes.count == 2)
        #expect(ao3.pageTimes[1] - ao3.pageTimes[0] >= .seconds(2))
    }

    /// A full disk fails every work the same way, two requests each.
    @Test func aFullDiskEndsARunAndAnUnreadableWorkDoesNot() {
        #expect(!WorkDownload.bulkDownloadContinues(after: AO3HTMLLibraryStore.InstallError.couldNotSave))
        #expect(WorkDownload.bulkDownloadContinues(after: AO3HTMLLibraryStore.InstallError.noReadableChapters))
    }


    @Test func aBulkRunSaysWhyAndCountsNothingHidden() async throws {
        let id = 910_000_013
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        var said: [String] = []
        let report = ActionToastCenter(announce: { said.append($0) })

        let restricted = try FakeAO3(id: id)
        restricted.finalURL = URL(string: "https://archiveofourown.org/users/login")
        await WorkDownload.downloadCopies(
            [work], in: context, queue: nil, marksSaved: true, report: report,
            requests: restricted.requests, allowsWork: { _ in true }
        )
        #expect(said.last?.contains("registered users") == true)

        let missing = try FakeAO3(id: id)
        missing.beforeDownload = { throw AO3Error.notFound }
        await WorkDownload.downloadCopies(
            [work], in: context, queue: nil, marksSaved: true, report: report,
            requests: missing.requests, allowsWork: { _ in true }
        )
        #expect(said.count == 2)
        #expect(said.last?.contains("registered users") == false)

        // Rated up on the page just read: skipped, and no notice tells of it.
        let raised = try FakeAO3(id: id, rating: "Explicit")
        let outcome = await WorkDownload.downloadCopies(
            [work], in: context, queue: nil, marksSaved: true, report: report,
            requests: raised.requests, allowsWork: { $0.rating != "Explicit" }
        )
        #expect(raised.downloads == 0)
        #expect(outcome.saved == 0)
        #expect(outcome.stoppedBy == nil)
        #expect(said.count == 2)
    }

    @Test func aHiddenWorkLeavesTheBulkRunsCount() async throws {
        let gate = PrivacyGate()
        let queue = DownloadQueue(downloadEPUB: { _, _ in throw AO3Error.notFound })
        var hidden = 0
        queue.beginBulkRun(total: 3, hiddenCount: { hidden }, cancel: {})
        #expect(queue.feedback(gate: gate, privacyEnabled: true)?.title == "Downloading 1 of 3")
        hidden = 1
        #expect(queue.feedback(gate: gate, privacyEnabled: true)?.title == "Downloading 1 of 2")
        hidden = 3
        #expect(queue.feedback(gate: gate, privacyEnabled: true)?.title == "Downloading")
        queue.endBulkRun()
        #expect(queue.feedback(gate: gate, privacyEnabled: true) == nil)
    }

    /// Download tapped on a work that something else is already fetching: it is kept when
    /// that copy lands, as it would be on its own.
    @Test func aDownloadTappedWhileItsCopyIsOnTheWayKeepsTheWork() async throws {
        let id = 910_000_014
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        let ao3 = try FakeAO3(id: id)
        let queue = queue(ao3)
        ao3.beforeDownload = {
            try await WorkDownload.downloadCopy(
                for: work, in: context, queue: queue, marksSaved: true, requests: ao3.requests,
                allowsWork: { _ in true }
            )
            #expect(!work.isSaved)
        }
        try await WorkDownload.downloadCopy(
            for: work, in: context, queue: queue, signedIn: false, marksSaved: false, requests: ao3.requests,
            allowsWork: { _ in true }
        )
        #expect(ao3.pages == 1)
        #expect(ao3.downloads == 1)
        #expect(work.isSaved)
    }

    /// While a work's copy is on its way, closing Add to Queue without picking anything
    /// doesn't take the record out from under it.
    @Test func aRecordIsNotDroppedWhileItsCopyIsOnTheWay() async throws {
        let id = 910_000_015
        let context = try makeContext()
        defer { cleanUp(context, id: id) }
        let work = record(id, in: context)
        let ao3 = try FakeAO3(id: id)
        ao3.beforeDownload = { ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context) }
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: false, forReading: false, requests: ao3.requests
        )
        #expect(work.modelContext != nil)
        #expect(WorkReaderPreparation.hasReadableCopy(for: work))
    }
}
