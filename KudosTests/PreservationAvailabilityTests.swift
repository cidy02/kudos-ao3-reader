import Foundation
import SwiftData
import Testing
@testable import Kudos

/// T-684: AO3 has had EPUB downloads switched off since 2026-12-04, and the download
/// redirects to `/404` (otwarchive `spec/controllers/downloads_controller_spec.rb`
/// @212662125, lines 9-22), which `AO3Client` maps to `AO3Error.notFound`. Preservation
/// used to read that as "the work is gone" and flag live works with the Last Copy
/// badge. These go through `ReadingQueueService.preserve` / `preserveSeries` with the
/// download and the work-page fetch stubbed, so nothing reaches AO3.
@MainActor
struct PreservationAvailabilityTests {
    final class BundleAnchor {}

    /// Counts calls from the `@Sendable` stubs, which don't run on the main actor.
    nonisolated final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func hit() { lock.withLock { value += 1 } }
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private nonisolated static func metadata(_ id: Int) -> AO3WorkMetadata {
        AO3WorkMetadata(id: id, title: "Still Here")
    }

    private func copySampleEPUB() throws -> URL {
        let sample = try #require(Bundle(for: BundleAnchor.self).url(forResource: "sample", withExtension: "epub"))
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        try FileManager.default.copyItem(at: sample, to: temp)
        return temp
    }

    /// A queued work with no file yet, so `preserve` goes to the download.
    private func queuedWork(_ id: Int, in context: ModelContext) -> SavedWork {
        let work = SavedWork(title: "Queued \(id)", author: "Writer", sourceURL: "https://archiveofourown.org/works/\(id)")
        work.ao3WorkID = id
        context.insert(work)
        ReadingQueueService.add(work, to: ReadingQueueService.ensureSavedForLaterQueue(in: context), in: context)
        return work
    }

    /// Metadata complete and the tag refresh on cooldown, so the post-download
    /// metadata sync has nothing to fetch and the test stays offline.
    private func fullyPopulated(_ work: SavedWork) {
        work.workTags = ["Fluff"]
        work.workFandoms = ["A Fandom"]
        work.workWarnings = ["No Archive Warnings Apply"]
        work.workCategories = ["Gen"]
        work.language = "English"
        work.wordCount = 1000
        work.chapters = "1/1"
        work.workTagsFetched = true
        work.authorIdentitiesJSON = "[]"
        work.lastTagRefreshAttemptAt = Date()
    }

    private func summary(_ id: Int) -> AO3WorkSummary {
        AO3WorkSummary(
            id: id,
            title: "Queued \(id)",
            authors: ["Writer"],
            fandoms: ["A Fandom"],
            rating: "Teen And Up Audiences",
            warnings: ["No Archive Warnings Apply"],
            categories: [],
            isComplete: true,
            dateUpdated: "2026-06-30",
            tags: ["Fluff"],
            summary: "Summary",
            language: "English",
            words: 1_000,
            chapters: "1/1",
            comments: nil,
            kudos: nil,
            hits: nil,
            seriesTitle: "Series",
            seriesURL: nil,
            seriesPosition: 1
        )
    }

    // MARK: - A failed download is not a missing work

    @Test func downloadNotFoundWithALivePageKeepsTheWorkAvailable() async throws {
        let context = try makeContext()
        let work = queuedWork(68_401, in: context)
        let pageFetches = Calls()

        let outcome = try await ReadingQueueService.preserve(
            work, in: context,
            downloadEPUB: { _ in throw AO3Error.notFound },
            fetchMetadata: { id in
                pageFetches.hit()
                return Self.metadata(id)
            }
        )

        #expect(!work.ao3Unavailable)
        #expect(work.preservationState == .available)
        #expect(work.epubPreservationStatus == .failed)
        #expect(outcome == .downloadUnavailable)
        #expect(pageFetches.count == 1)
        // Privacy: the line Work Detail shows names no work, so it is safe beside a
        // concealed one.
        let message = ReadingQueueService.preservationFailureMessage(for: outcome)
        #expect(message.contains("still on AO3"))
        #expect(!message.contains(work.title))
    }

    @Test func downloadNotFoundWithAMissingPageMarksTheWorkUnavailable() async throws {
        let context = try makeContext()
        let work = queuedWork(68_402, in: context)

        let outcome = try await ReadingQueueService.preserve(
            work, in: context,
            downloadEPUB: { _ in throw AO3Error.notFound },
            fetchMetadata: { _ in throw AO3Error.notFound }
        )

        #expect(work.ao3Unavailable)
        #expect(work.epubPreservationStatus == .failed)
        #expect(work.metadataSyncStatus == .failed)
        #expect(outcome == .noLongerOnAO3)
    }

    @Test func downloadNotFoundWithARateLimitedPageRecordsNothingAboutAvailability() async throws {
        let context = try makeContext()
        let work = queuedWork(68_403, in: context)

        let outcome = try await ReadingQueueService.preserve(
            work, in: context,
            downloadEPUB: { _ in throw AO3Error.notFound },
            fetchMetadata: { _ in throw AO3Error.rateLimited(retryAfter: 60) }
        )

        #expect(!work.ao3Unavailable)
        #expect(work.lastAvailabilityCheck == nil)
        #expect(work.epubPreservationStatus == .failed)
        #expect(outcome == .failed)
    }

    /// Deleted for good while its copy was asked for: the record can't be read any more.
    /// AO3's refusal still reaches the run, so it stops.
    @Test func aWorkDeletedForGoodDuringItsDownloadIsNotReadAgain() async throws {
        let context = try makeContext()
        let first = queuedWork(68_411, in: context), second = queuedWork(68_412, in: context)
        await #expect(throws: CancellationError.self) {
            _ = try await ReadingQueueService.preserve(first, in: context, downloadEPUB: { _ in
                context.delete(first)
                try context.save()
                throw AO3Error.parse
            })
        }
        await #expect(throws: AO3Error.self) {
            _ = try await ReadingQueueService.preserve(second, in: context, downloadEPUB: { _ in
                context.delete(second)
                try context.save()
                throw AO3Error.forbidden
            }, throwsPushback: true)
        }
    }

    // MARK: - Repairing works already flagged

    @Test func aFlaggedWorkWhosePageLoadsIsUnflaggedAndPreservedInTheSeriesRun() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let work = SavedWork(title: "Queued 68404", author: "Writer", sourceURL: "https://archiveofourown.org/works/68404")
        work.ao3WorkID = 68_404
        work.ao3Unavailable = true
        fullyPopulated(work)
        context.insert(work)
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let pageFetches = Calls()
        let downloads = Calls()
        let epub = try copySampleEPUB()

        let result = await ReadingQueueService.preserveSeries(
            [summary(68_404)],
            to: [queue],
            in: context,
            downloadEPUB: { _ in
                downloads.hit()
                return epub
            },
            fetchMetadata: { id in
                pageFetches.hit()
                return Self.metadata(id)
            },
            pauseNanos: 0
        )

        #expect(!work.ao3Unavailable)
        #expect(work.epubPreservationStatus == .preserved)
        #expect(work.hasEPUB)
        #expect(result.preserved == 1)
        #expect(result.unavailable == 0)
        #expect(pageFetches.count == 1)
        #expect(downloads.count == 1)
    }

    @Test func aFlaggedWorkWhosePage404sStaysSkippedForOneRequest() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let work = queuedWork(68_405, in: context)
        work.ao3Unavailable = true
        try context.save()
        let pageFetches = Calls()
        let downloads = Calls()

        let result = await ReadingQueueService.preserveSeries(
            [summary(68_405)],
            to: [queue],
            in: context,
            downloadEPUB: { _ in
                downloads.hit()
                throw AO3Error.notFound
            },
            fetchMetadata: { _ in
                pageFetches.hit()
                throw AO3Error.notFound
            },
            pauseNanos: 0
        )

        #expect(work.ao3Unavailable)
        #expect(result.unavailable == 1)
        #expect(result.completed == 1)
        #expect(pageFetches.count + downloads.count == 1)
        #expect(pageFetches.count == 1)
    }

    @Test func aDownloadThatFailsRightAfterTheRepairCheckDoesNotFetchThePageAgain() async throws {
        // The repaired work's download still 404s (downloads are off): it counts as
        // "not downloadable", stays available, and costs one page fetch, not two.
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let work = queuedWork(68_406, in: context)
        work.ao3Unavailable = true
        try context.save()
        let pageFetches = Calls()

        let result = await ReadingQueueService.preserveSeries(
            [summary(68_406)],
            to: [queue],
            in: context,
            downloadEPUB: { _ in throw AO3Error.notFound },
            fetchMetadata: { id in
                pageFetches.hit()
                return Self.metadata(id)
            },
            pauseNanos: 0
        )

        #expect(!work.ao3Unavailable)
        #expect(result.downloadUnavailable == 1)
        #expect(result.unavailable == 0)
        #expect(result.summaryParts(verb: "preserved") == ["1 not downloadable from AO3"])
        #expect(pageFetches.count == 1)
    }

    // MARK: Phone-build review round 1 (added unrun)

    @Test func syncKeepsTheNewerAvailabilityCheck() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let older = now.addingTimeInterval(-3600)
        // A newer "present" check on this device clears a flag an older device set.
        #expect(!KudosBackupService.mergedAvailabilityFlag(
            local: false, localCheck: now, incoming: true, incomingCheck: older, now: now
        ))
        // A newer "deleted" check from another device sets it.
        #expect(KudosBackupService.mergedAvailabilityFlag(
            local: false, localCheck: older, incoming: true, incomingCheck: now, now: now
        ))
        // Only one side has a check: that side wins.
        #expect(!KudosBackupService.mergedAvailabilityFlag(
            local: true, localCheck: nil, incoming: false, incomingCheck: older, now: now
        ))
        // Old builds flagged without stamping: keep the old OR rule.
        #expect(KudosBackupService.mergedAvailabilityFlag(
            local: false, localCheck: nil, incoming: true, incomingCheck: nil, now: now
        ))
    }

    @Test func aFutureCheckStampIsNotARecentCheck() {
        let work = SavedWork(title: "Clock", author: "Writer", sourceURL: "https://archiveofourown.org/works/68499")
        let now = Date()
        work.lastAvailabilityCheck = now.addingTimeInterval(3600)
        #expect(!WorkAvailability.wasRecentlyConfirmedPresent(work, now: now))
        work.lastAvailabilityCheck = now.addingTimeInterval(-60)
        #expect(WorkAvailability.wasRecentlyConfirmedPresent(work, now: now))
    }

    @Test func aSuccessfulDownloadClearsTheLastCopyFlag() async throws {
        let context = try makeContext()
        let work = queuedWork(68_498, in: context)
        fullyPopulated(work)
        work.ao3Unavailable = true
        let temp = try copySampleEPUB()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let outcome = try await ReadingQueueService.preserve(
            work, in: context,
            downloadEPUB: { _ in temp },
            fetchMetadata: { _ in throw AO3Error.rateLimited(retryAfter: nil) }
        )

        #expect(outcome == .preserved)
        #expect(!work.ao3Unavailable)
    }
}
