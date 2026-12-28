import Foundation
import SwiftData
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct WorkActionUndoTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
    }

    private func makeWork(
        _ title: String,
        saved: Bool = true,
        hasEPUB: Bool = true,
        in context: ModelContext
    ) -> SavedWork {
        let workID = Int.random(in: 1000 ... 999_999)
        let work = SavedWork(
            title: title,
            author: "Author",
            summary: "",
            sourceURL: "https://archiveofourown.org/works/\(workID)"
        )
        work.isSaved = saved
        work.hasEPUB = hasEPUB
        context.insert(work)
        return work
    }

    @Test func undoRestoresQueueMembershipPositionMetadataAndRetractsTombstone() throws {
        let context = try makeContext()
        let queue = ReadingQueue(name: "Weekend")
        context.insert(queue)
        let w0 = makeWork("First", in: context)
        let w1 = makeWork("Second", in: context)
        let w2 = makeWork("Third", in: context)

        _ = ReadingQueueService.add(w0, to: queue, state: .inLine, origin: nil, sortOrder: 0, in: context)
        let origin = ReadingQueueMembershipOrigin(kind: .search, label: "Slow Burn")
        let middle = ReadingQueueService.add(w1, to: queue, state: .new, origin: origin, sortOrder: 1, in: context)
        middle.note = "Save for flight"
        let originalID = middle.id
        let originalQueuedAt = middle.queuedAt
        _ = ReadingQueueService.add(w2, to: queue, state: .inLine, origin: nil, sortOrder: 2, in: context)
        try context.save()

        let outcome = try #require(WorkActionUndo.removeFromQueue(w1, from: queue, in: context))
        #expect(outcome.message == "Removed from Weekend.")
        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.id) == [w0.id, w2.id])
        let tombstonesAfterRemove = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstonesAfterRemove.contains {
            $0.recordType == .readingQueueMembership && $0.recordID == originalID
        })

        let restored = WorkActionUndo.undo(outcome.record, in: context)
        #expect(restored)
        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.id) == [w0.id, w1.id, w2.id])

        let restoredMembership = try #require(w1.queueMemberships.first { $0.queue?.id == queue.id })
        #expect(restoredMembership.id == originalID)
        #expect(restoredMembership.sortOrderInQueue == 1)
        #expect(restoredMembership.queuedAt == originalQueuedAt)
        #expect(restoredMembership.note == "Save for flight")
        #expect(restoredMembership.state == .new)
        #expect(restoredMembership.origin == origin)

        let tombstonesAfterUndo = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(!tombstonesAfterUndo.contains {
            $0.recordType == .readingQueueMembership && $0.recordID == originalID
        })
    }

    @Test func undoRestoresQueueOnlySoftDeletedWorkWithBoardCopy() throws {
        let context = try makeContext()
        let wantToRead = ReadingQueue(name: "Saved for Later", kind: .savedForLater)
        context.insert(wantToRead)
        let work = makeWork("Queue Only", saved: false, hasEPUB: true, in: context)
        // ReadingQueueService.add re-reads hasEPUB from disk, so the book must really exist.
        try Data("epub".utf8).write(to: work.fileURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let membership = ReadingQueueService.add(
            work, to: wantToRead, state: .inLine, origin: nil, sortOrder: 4, in: context
        )
        let membershipID = membership.id
        try context.save()

        let outcome = try #require(WorkActionUndo.removeFromQueue(
            work,
            from: wantToRead,
            deleteIfQueueOnly: true,
            in: context
        ))
        #expect(outcome.message == "Removed from Want to Read. The offline copy is in Recently Deleted.")
        #expect(work.isPendingDeletion)
        #expect(work.queueMemberships.isEmpty)

        let restored = WorkActionUndo.undo(outcome.record, in: context)
        #expect(restored)
        #expect(!work.isPendingDeletion)
        #expect(work.deletedAt == nil)
        #expect(work.permanentDeletionScheduledAt == nil)
        #expect(work.isInSavedForLaterQueue)
        #expect(work.queueMemberships.first?.id == membershipID)
        #expect(work.queueMemberships.first?.sortOrderInQueue == 4)

        let tombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(!tombstones.contains { $0.recordType == .savedWork && $0.recordID == work.id })
        #expect(!tombstones.contains { $0.recordType == .readingQueueMembership && $0.recordID == membershipID })
    }

    @Test func undoRestoresSoftDeletedWorkAndRetractsTombstone() throws {
        let context = try makeContext()
        let work = makeWork("Library Fic", saved: true, in: context)
        try context.save()

        let outcome = try #require(WorkActionUndo.softDelete(work, in: context))
        #expect(outcome.message == "Moved to Recently Deleted.")
        #expect(work.isPendingDeletion)
        #expect(work.deletedAt != nil)
        #expect(work.permanentDeletionScheduledAt != nil)

        let restored = WorkActionUndo.undo(outcome.record, in: context)
        #expect(restored)
        #expect(!work.isPendingDeletion)
        #expect(work.deletedAt == nil)
        #expect(work.permanentDeletionScheduledAt == nil)

        let tombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(!tombstones.contains { $0.recordType == .savedWork && $0.recordID == work.id })
    }

    @Test func undoRestoresBatchQueueRemovalAndBatchSoftDelete() throws {
        let context = try makeContext()
        let queue = ReadingQueue(name: "Longfics")
        context.insert(queue)
        let works = (0 ..< 4).map { makeWork("Work \($0)", in: context) }
        for (index, work) in works.enumerated() {
            _ = ReadingQueueService.add(work, to: queue, state: .inLine, origin: nil, sortOrder: index, in: context)
        }
        try context.save()

        let queueOutcome = try #require(WorkActionUndo.removeFromQueue([works[1], works[2]], from: queue, in: context))
        #expect(queueOutcome.message == "Removed 2 works from Longfics.")
        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.id) == [works[0].id, works[3].id])

        #expect(WorkActionUndo.undo(queueOutcome.record, in: context))
        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.id) == works.map(\.id))

        let deleteOutcome = try #require(WorkActionUndo.softDelete([works[0], works[3]], in: context))
        #expect(deleteOutcome.message == "Moved 2 works to Recently Deleted.")
        #expect(works[0].isPendingDeletion && works[3].isPendingDeletion)
        #expect(!works[1].isPendingDeletion && !works[2].isPendingDeletion)

        #expect(WorkActionUndo.undo(deleteOutcome.record, in: context))
        #expect(works.allSatisfy { !$0.isPendingDeletion })
    }

    @Test func undoRemoveFromAllQueuesRestoresEveryQueueAndPosition() throws {
        let context = try makeContext()
        let q1 = ReadingQueue(name: "Saved for Later", kind: .savedForLater)
        let q2 = ReadingQueue(name: "Favorites List")
        context.insert(q1)
        context.insert(q2)
        let anchor = makeWork("Anchor", in: context)
        let target = makeWork("Target", in: context)
        _ = ReadingQueueService.add(anchor, to: q1, state: .inLine, origin: nil, sortOrder: 0, in: context)
        _ = ReadingQueueService.add(target, to: q1, state: .inLine, origin: nil, sortOrder: 1, in: context)
        _ = ReadingQueueService.add(target, to: q2, state: .new, origin: nil, sortOrder: 0, in: context)
        _ = ReadingQueueService.add(anchor, to: q2, state: .inLine, origin: nil, sortOrder: 1, in: context)
        try context.save()

        let outcome = try #require(WorkActionUndo.removeFromAllQueues(target, in: context))
        #expect(outcome.message == "Removed from 2 queues.")
        #expect(ReadingQueueService.orderedWorks(in: q1).map(\.id) == [anchor.id])
        #expect(ReadingQueueService.orderedWorks(in: q2).map(\.id) == [anchor.id])

        #expect(WorkActionUndo.undo(outcome.record, in: context))
        #expect(ReadingQueueService.orderedWorks(in: q1).map(\.id) == [anchor.id, target.id])
        #expect(ReadingQueueService.orderedWorks(in: q2).map(\.id) == [target.id, anchor.id])
    }

    @Test func undoSkipsReinsertingDuplicateMembershipIfWorkRejoinedQueue() throws {
        let context = try makeContext()
        let queue = ReadingQueue(name: "Cozy")
        context.insert(queue)
        let work = makeWork("Rejoined", in: context)
        _ = ReadingQueueService.add(work, to: queue, state: .inLine, origin: nil, sortOrder: 0, in: context)
        try context.save()

        let outcome = try #require(WorkActionUndo.removeFromQueue(work, from: queue, in: context))
        _ = ReadingQueueService.add(work, to: queue, state: .inLine, origin: nil, sortOrder: 5, in: context)

        let restored = WorkActionUndo.undo(outcome.record, in: context)
        #expect(!restored)
        #expect(queue.memberships.count == 1)
    }

    /// A download that fails in the background says so after the Undo the reader still has.
    @Test func aNoticeWaitsForUndo() async throws {
        var said: [String] = []
        let center = ActionToastCenter(
            defaultDuration: .milliseconds(50), isVoiceOverRunning: { false }, announce: { said.append($0) }
        )
        var didUndo = false
        center.showUndo(message: "Removed from Want to Read.") { didUndo = true }
        center.showNotice("Couldn't download the work.")
        #expect(center.current?.offersUndo == true)
        #expect(!said.contains("Couldn't download the work."))
        center.performUndo()
        #expect(didUndo)
        #expect(center.current?.message == "Couldn't download the work.")
        #expect(said.last == "Couldn't download the work.")

        center.dismiss()
        #expect(center.current == nil)

        // Two of them come one after the other.
        center.showUndo(message: "Removed from Want to Read.") {}
        center.showNotice("Couldn't download the work.")
        center.showNotice("Couldn't download 2 works.")
        center.performUndo()
        #expect(center.current?.message == "Couldn't download the work.")
        center.dismiss()
        #expect(center.current?.message == "Couldn't download 2 works.")

        // The same when the Undo runs out by itself.
        center.dismiss()
        #expect(center.current == nil)
        center.showUndo(message: "Removed from Want to Read.") {}
        center.showNotice("Downloads stopped.")
        for _ in 0 ..< 100 where said.last != "Downloads stopped." { try await Task.sleep(for: .milliseconds(20)) }
        #expect(said.last == "Downloads stopped.")
    }

    @Test func toastCenterAnnouncesPerformsUndoAndRespectsVoiceOverTimeout() async throws {
        var announcements: [String] = []
        var voiceOverOn = false
        let center = ActionToastCenter(
            defaultDuration: .milliseconds(50),
            voiceOverDuration: .seconds(1),
            isVoiceOverRunning: { voiceOverOn },
            announce: { announcements.append($0) }
        )

        var didUndo = false
        center.showUndo(message: "Moved to Recently Deleted.") {
            didUndo = true
        }
        #expect(center.current?.message == "Moved to Recently Deleted.")
        #expect(announcements.last == "Moved to Recently Deleted. Undo available.")

        center.performUndo()
        #expect(didUndo)
        #expect(center.current == nil)
        #expect(announcements.last == "Undone.")

        // Standard timeout auto-dismisses.
        center.showUndo(message: "Removed from Want to Read.") {}
        #expect(center.current != nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(center.current == nil)

        // VoiceOver extends timeout so Undo stays reachable.
        voiceOverOn = true
        center.showUndo(message: "Removed from Want to Read.") {}
        // Wide margins so a loaded simulator cannot flip either check.
        try await Task.sleep(for: .milliseconds(400))
        #expect(center.current != nil)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(center.current == nil)
    }
}
