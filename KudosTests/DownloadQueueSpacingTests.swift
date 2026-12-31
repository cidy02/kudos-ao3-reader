import Foundation
import SwiftData
import Testing
@testable import Kudos

/// T-655: `DownloadQueue` paces consecutive queued EPUB downloads to at least
/// 2 s between starts (`batchStartSpacing`, matching `preservationRequestPauseNanos`),
/// skips any wait for a single download, and cancels a pending gap wait at once.
@MainActor
@Suite(.serialized)
struct DownloadQueueSpacingTests {
    final class BundleAnchor {}

    private func context() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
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

    private func copySampleEPUB() throws -> URL {
        let sample = try #require(Bundle(for: BundleAnchor.self).url(forResource: "sample", withExtension: "epub"))
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        try FileManager.default.copyItem(at: sample, to: temp)
        return temp
    }

    private func item(_ id: Int) -> DownloadQueue.Item {
        DownloadQueue.Item(
            id: id,
            title: "Work \(id)",
            sourceURL: URL(string: "https://archiveofourown.org/works/\(id)"),
            isComplete: true,
            seriesURL: ""
        )
    }

    private func cleanupImportedEPUBs(in context: ModelContext) {
        guard let works = try? context.fetch(FetchDescriptor<SavedWork>()) else { return }
        for work in works {
            try? FileManager.default.removeItem(at: work.fileURL)
        }
    }

    private func waitUntilFinished(_ queue: DownloadQueue, maxChecks: Int = 200) async {
        for _ in 0..<maxChecks where queue.isRunning {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!queue.isRunning)
    }

    @Test func twoQueuedItemsStartAtLeastTwoSecondsApart() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }

        #expect(DownloadQueue.batchStartSpacing == 2.0)

        var clock = Date(timeIntervalSinceReferenceDate: 10_000)
        var starts: [(id: Int, at: Date)] = []
        var sleeps: [TimeInterval] = []

        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append((id, clock))
                // First download finishes quickly (0.4 s) so the next must wait 1.6 s;
                // second download already takes 2.5 s so the third starts right away.
                clock = clock.addingTimeInterval(id == 65501 ? 0.4 : 2.5)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            now: { clock },
            sleep: { seconds in
                sleeps.append(seconds)
                clock = clock.addingTimeInterval(seconds)
            }
        )

        queue.enqueue([item(65501), item(65502), item(65503)], into: context)
        await waitUntilFinished(queue)

        #expect(starts.map(\.id) == [65501, 65502, 65503])
        #expect(queue.items.map(\.status) == [.done, .done, .done])
        #expect(sleeps.count == 1)
        #expect(abs(sleeps[0] - 1.6) < 0.001)
        #expect(starts[1].at.timeIntervalSince(starts[0].at) >= 2.0)
        #expect(starts[2].at.timeIntervalSince(starts[1].at) >= 2.0)
    }

    @Test func singleQueuedItemDoesNotWait() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }

        var clock = Date(timeIntervalSinceReferenceDate: 20_000)
        var starts: [Int] = []
        var sleeps: [TimeInterval] = []

        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append(id)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            now: { clock },
            sleep: { seconds in
                sleeps.append(seconds)
                clock = clock.addingTimeInterval(seconds)
            }
        )

        queue.enqueue([item(65511)], into: context)
        await waitUntilFinished(queue)

        #expect(starts == [65511])
        #expect(sleeps.isEmpty)
        #expect(queue.items.map(\.status) == [.done])
    }

    @Test func cancelDuringSpacingGapStopsImmediatelyAndStartsNothingMore() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }

        let clock = Date(timeIntervalSinceReferenceDate: 30_000)
        var starts: [Int] = []
        var sleeps: [TimeInterval] = []
        var enteredGap: CheckedContinuation<Void, Never>?
        var gapWasCancelled = false

        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append(id)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            now: { clock },
            sleep: { seconds in
                sleeps.append(seconds)
                enteredGap?.resume()
                enteredGap = nil
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    gapWasCancelled = true
                    throw CancellationError()
                }
            }
        )

        await withCheckedContinuation { continuation in
            enteredGap = continuation
            queue.enqueue([item(65521), item(65522)], into: context)
        }

        #expect(starts == [65521])
        #expect(sleeps == [2.0])
        #expect(queue.isRunning)

        queue.cancel()
        await waitUntilFinished(queue, maxChecks: 50)

        #expect(gapWasCancelled)
        #expect(starts == [65521])
        #expect(queue.items.map(\.id) == [65521])
        #expect(queue.items.map(\.status) == [.done])
    }

    @Test func skippedItemBeforeDownloadDoesNotTriggerSpacingWait() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }

        let existing = SavedWork(
            title: "Already Local",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/65531"
        )
        existing.ao3WorkID = 65531
        existing.hasEPUB = true
        context.insert(existing)

        var clock = Date(timeIntervalSinceReferenceDate: 40_000)
        var starts: [Int] = []
        var sleeps: [TimeInterval] = []

        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append(id)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            now: { clock },
            sleep: { seconds in
                sleeps.append(seconds)
                clock = clock.addingTimeInterval(seconds)
            }
        )

        queue.enqueue([item(65531), item(65532)], into: context)
        await waitUntilFinished(queue)

        #expect(starts == [65532])
        #expect(sleeps.isEmpty)
        #expect(queue.items.map(\.status) == [.skipped, .done])
    }

    /// A 429 hold as a test sets it: `end()` lets the wait finish.
    private actor FakeHold {
        private var remaining: TimeInterval?
        private(set) var waits = 0

        init(_ remaining: TimeInterval?) { self.remaining = remaining }

        func left() -> TimeInterval? { remaining }
        func end() { remaining = nil }
        func waitOut() async throws {
            waits += 1
            while remaining != nil { try await Task.sleep(for: .milliseconds(10)) }
        }

        nonisolated var hold: DownloadQueue.RateLimitHold {
            DownloadQueue.RateLimitHold(
                remaining: { await self.left() }, waitOut: { try await self.waitOut() }
            )
        }
    }

    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aQueueWaitsForAO3sPauseBeforeItStarts() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }
        let fake = FakeHold(3_000)
        var starts: [Int] = []
        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append(id)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            rateLimitHold: fake.hold
        )

        queue.enqueue([item(65541)], into: context)
        await waitUntil { await fake.waits == 1 && queue.holdingUntil != nil }
        #expect(queue.holdingUntil != nil)
        #expect(starts.isEmpty)
        #expect(queue.isRunning)

        await fake.end()
        await waitUntilFinished(queue)
        #expect(starts == [65541])
        #expect(queue.holdingUntil == nil)
        #expect(queue.items.map(\.status) == [.done])
    }

    @Test func cancelEndsTheWaitForAO3sPauseAtOnce() async throws {
        let context = try context()
        defer { cleanupImportedEPUBs(in: context) }
        let fake = FakeHold(3_000)
        var starts: [Int] = []
        let queue = DownloadQueue(
            downloadEPUB: { id, _ in
                starts.append(id)
                return try self.copySampleEPUB()
            },
            verifyAvailability: { _, _ in },
            rateLimitHold: fake.hold
        )

        queue.enqueue([item(65551), item(65552)], into: context)
        await waitUntil { await fake.waits == 1 && queue.holdingUntil != nil }
        #expect(queue.isRunning)

        queue.cancel()
        await waitUntilFinished(queue)
        #expect(starts.isEmpty)
        #expect(queue.items.isEmpty)
        #expect(queue.holdingUntil == nil)
        // The hold itself is still on: only the wait ended.
        #expect(await fake.left() != nil)
    }
}
