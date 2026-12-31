import Foundation
import SwiftData
import Testing
@testable import Kudos

@MainActor
struct ReadingQueueTests {
    final class BundleAnchor {}

    private var sampleEPUB: URL {
        get throws {
            try #require(Bundle(for: BundleAnchor.self).url(forResource: "sample", withExtension: "epub"))
        }
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return ModelContext(container)
    }

    private func summary(_ id: Int, seriesURL: String? = nil) -> AO3WorkSummary {
        AO3WorkSummary(
            id: id,
            title: "Series Work \(id)",
            authors: ["Writer"],
            fandoms: ["Fandom"],
            rating: "Teen And Up Audiences",
            warnings: ["No Archive Warnings Apply"],
            categories: [],
            isComplete: true,
            dateUpdated: "2026-06-30",
            tags: ["Freeform"],
            summary: "Summary \(id)",
            language: "English",
            words: 1_000,
            chapters: "1/1",
            comments: nil,
            kudos: nil,
            hits: nil,
            seriesTitle: "Series",
            seriesURL: seriesURL,
            seriesPosition: id
        )
    }

    @Test func seriesWorkPinsAfterSeriesMetadataArrives() throws {
        let context = try makeContext()
        let remote = summary(50, seriesURL: "https://archiveofourown.org/series/5")
        let work = try ReadingQueueService.ensureLocalMetadata(for: remote, in: context)

        #expect(work.ao3SeriesID == 5)
        #expect(work.generatedCoverRecipe.part == 50)
        #expect(work.generatedCoverRecipe.shapeSeed == remote.generatedCoverRecipe.shapeSeed)
        #expect(work.generatedCoverRecipe.motif == remote.generatedCoverRecipe.motif)
    }

    @Test func freshLibraryCreatesOnlyThePermanentEmptyQueue() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let repeated = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        try context.save()

        #expect(queue.id == repeated.id)
        #expect(queue.kind == .savedForLater)
        #expect(try context.fetchCount(FetchDescriptor<ReadingQueue>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<SavedWork>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<ReadingQueueMembership>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<WorkCollection>()) == 0)
    }

    @Test func queueOnlyWorkStaysOutOfNormalLibrarySections() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(
            title: "Queue Only",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/123"
        )
        work.hasEPUB = true
        work.lastReadDate = Date()
        work.lastScrollFraction = 0.4
        work.isFinished = true
        context.insert(work)
        try Data("queue-only".utf8).write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)

        let works = [work]
        let visible: (SavedWork) -> Bool = { _ in true }

        #expect(LibrarySectionKind.savedForLater.works(from: works, visible: visible).map(\.id) == [work.id])
        #expect(LibrarySectionKind.readingNow.works(from: works, visible: visible).isEmpty)
        #expect(LibrarySectionKind.finished.works(from: works, visible: visible).isEmpty)
        #expect(LibrarySectionKind.downloaded.works(from: works, visible: visible).isEmpty)

        work.isSaved = true
        #expect(LibrarySectionKind.downloaded.works(from: works, visible: visible).map(\.id) == [work.id])
    }

    @Test func duplicateMembershipsAreNotCreated() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(title: "One Queue Entry", author: "Writer")
        context.insert(work)
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)

        let first = ReadingQueueService.add(work, to: queue, in: context)
        let second = ReadingQueueService.add(work, to: queue, in: context)

        #expect(first.id == second.id)
        #expect(work.queueMemberships.count == 1)
        #expect(queue.memberships.count == 1)
    }

    /// 1h's "Add N": picked works go on the end of the queue, in the order
    /// picked, and a work already in the queue (or picked twice) is not added
    /// again.
    /// Edit Queue writes the sheet's fields onto the queue: a blank name keeps
    /// the old one, unpicked tags come off the queue only, and offline is
    /// written only when it changes — reporting a turn-on so the caller fetches.
    @Test func updateQueueWritesTheEditSheetsFields() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Before", tagNames: ["Angst", "Fluff"], in: context)
        let work = SavedWork(title: "Tagged", author: "Writer")
        context.insert(work)
        let angst = try #require(queue.tags.first { $0.name == "Angst" })
        work.tags.append(angst)

        let keep = NewQueueOptions(keepsWorksOffline: true, tagNames: ["Fluff", "Slow Burn"], colorHex: "#1E90FF")
        #expect(!ReadingQueueService.updateQueue(queue, name: "  ", hue: 0.5, options: keep, in: context))
        #expect(queue.name == "Before")
        #expect(queue.hue == 0.5 && queue.colorHex == "#1E90FF")
        #expect(queue.keepsWorksOffline == nil)
        #expect(Set(queue.tags.map(\.name)) == ["Fluff", "Slow Burn"])
        #expect(work.tags.map(\.name) == ["Angst"])

        let off = NewQueueOptions(keepsWorksOffline: false, tagNames: [])
        #expect(!ReadingQueueService.updateQueue(queue, name: "After", hue: nil, options: off, in: context))
        #expect(queue.name == "After")
        #expect(queue.hue == nil && queue.colorHex == nil)
        #expect(queue.keepsWorksOffline == false)
        #expect(queue.tags.isEmpty)
        #expect(ReadingQueueService.updateQueue(queue, name: "After", hue: nil, options: keep, in: context))
    }

    @Test func appendAddsAtTheEndInOrderWithoutDuplicates() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Append Test", in: context)
        let works = (1 ... 4).map { SavedWork(title: "Work \($0)", author: "Writer") }
        for work in works {
            context.insert(work)
        }
        ReadingQueueService.add(works[0], to: queue, in: context)
        ReadingQueueService.add(works[1], to: queue, in: context)

        ReadingQueueService.append([works[3], works[0], works[2], works[3]], to: queue, in: context)

        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.title) == ["Work 1", "Work 2", "Work 4", "Work 3"])
        #expect(queue.memberships.count == 4)
        #expect(works.allSatisfy { $0.queueMemberships.count == 1 })
        #expect(AddLibraryWorksSheet.confirmationTitle(count: 0) == "Add")
        #expect(AddLibraryWorksSheet.confirmationTitle(count: 3) == "Add 3")
    }

    @Test func batchedAppendMatchesSingleAddsAndSavesOnce() throws {
        let context = try makeContext()
        let sequential = ReadingQueueService.createQueue(named: "Sequential", in: context)
        let batched = ReadingQueueService.createQueue(named: "Batched", in: context)
        let existing = SavedWork(title: "Existing", author: "Writer")
        let pending = SavedWork(title: "Pending", author: "Writer")
        let first = SavedWork(title: "First new", author: "Writer")
        let second = SavedWork(title: "Second new", author: "Writer")
        for work in [existing, pending, first, second] { context.insert(work) }
        for queue in [sequential, batched] {
            ReadingQueueService.add(existing, to: queue, in: context).sortOrderInQueue = 4
            let hidden = ReadingQueueService.add(pending, to: queue, in: context)
            hidden.sortOrderInQueue = 11
            hidden.isPendingDeletion = true
        }

        let inputs = [second, existing, first, pending, second]
        let origin = ReadingQueueMembershipOrigin(kind: .manual, label: "Picker")
        for work in inputs {
            ReadingQueueService.add(work, to: sequential, state: .new, origin: origin, in: context)
        }
        try context.save()
        context.autosaveEnabled = true
        let budget = SaveBestEffortTesting.SaveBudget(1)
        SaveBestEffortTesting.$budget.withValue(budget) {
            ReadingQueueService.append(inputs, to: batched, origin: origin, in: context)
        }
        #expect(budget.remaining == 0)
        #expect(!context.hasChanges)

        let stored = ModelContext(context.container)
        let queues = try stored.fetch(FetchDescriptor<ReadingQueue>())
        let expected = try #require(queues.first { $0.id == sequential.id })
        let actual = try #require(queues.first { $0.id == batched.id })
        let expectedRows = expected.memberships.sorted { $0.sortOrderInQueue < $1.sortOrderInQueue }
        let actualRows = actual.memberships.sorted { $0.sortOrderInQueue < $1.sortOrderInQueue }
        #expect(actualRows.map { $0.work?.id } == expectedRows.map { $0.work?.id })
        #expect(actualRows.map(\.sortOrderInQueue) == expectedRows.map(\.sortOrderInQueue))
        #expect(actualRows.map(\.sortOrderInQueue) == [4, 11, 12, 13])
        #expect(actualRows.map(\.state) == expectedRows.map(\.state))
        #expect(actualRows.map(\.stateWasRecorded) == expectedRows.map(\.stateWasRecorded))
        #expect(actualRows.map(\.origin) == expectedRows.map(\.origin))
        #expect(actualRows.map(\.isPendingDeletion) == expectedRows.map(\.isPendingDeletion))
        let works = try stored.fetch(FetchDescriptor<SavedWork>())
        #expect(works.count == 4)
        for work in works {
            #expect(work.queueMemberships.count == 2)
            #expect(work.queueMemberships.contains { $0.queue?.id == actual.id })
        }
    }

    /// `add` sets `isQueuedForLater`; the batch relies on `normalize` seeing the inverse it assigns in one go.
    @Test func batchedAppendMarksAWorkQueuedOnlyByTheBatch() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Batched", in: context)
        let work = SavedWork(title: "Only here", author: "Writer")
        context.insert(work)
        try context.save()
        #expect(!work.isQueuedForLater)
        ReadingQueueService.append([work], to: queue, in: context)
        #expect(work.isQueuedForLater)
        let stored = ModelContext(context.container)
        let saved = try #require(try stored.fetch(FetchDescriptor<SavedWork>()).first { $0.id == work.id })
        #expect(saved.isQueuedForLater)
        #expect(saved.queueMemberships.contains { $0.queue?.id == queue.id })
    }

    @Test func batchedRemovalMatchesSingleRemovalsAndSavesOnce() throws {
        let context = try makeContext()
        let sequential = ReadingQueueService.createQueue(named: "Sequential", in: context)
        let batched = ReadingQueueService.createQueue(named: "Batched", in: context)
        let other = ReadingQueueService.createQueue(named: "Other", in: context)
        let exclusive = SavedWork(title: "Queue only", author: "Writer")
        exclusive.isSaved = false
        let shared = SavedWork(title: "Shared", author: "Writer")
        let retained = SavedWork(title: "Retained", author: "Writer")
        for work in [exclusive, shared, retained] { context.insert(work) }
        var removedIDs = Set<UUID>()
        for queue in [sequential, batched] {
            removedIDs.insert(ReadingQueueService.add(exclusive, to: queue, in: context).id)
            removedIDs.insert(ReadingQueueService.add(shared, to: queue, in: context).id)
            ReadingQueueService.add(retained, to: queue, state: .new, in: context).sortOrderInQueue = 9
        }
        ReadingQueueService.add(shared, to: other, in: context)
        let inputs = [exclusive, shared, exclusive]
        for work in inputs { ReadingQueueService.removeFromQueue(work, from: sequential, in: context) }
        try context.save()
        context.autosaveEnabled = true
        let budget = SaveBestEffortTesting.SaveBudget(1)
        SaveBestEffortTesting.$budget.withValue(budget) {
            ReadingQueueService.removeFromQueue(inputs, from: batched, in: context)
        }
        #expect(budget.remaining == 0)
        #expect(!context.hasChanges)

        let stored = ModelContext(context.container)
        let rows = try stored.fetch(FetchDescriptor<ReadingQueueMembership>())
        let expected = try #require(rows.first { $0.queue?.id == sequential.id })
        let actual = try #require(rows.first { $0.queue?.id == batched.id })
        #expect(rows.count == 3)
        #expect(actual.work?.id == expected.work?.id && actual.work?.id == retained.id)
        #expect(actual.sortOrderInQueue == expected.sortOrderInQueue && actual.sortOrderInQueue == 9)
        #expect(actual.state == expected.state)
        let tombstones = try stored.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstones.count == removedIDs.count)
        #expect(Set(tombstones.filter { $0.recordType == .readingQueueMembership }.map(\.recordID)) == removedIDs)
        let works = try stored.fetch(FetchDescriptor<SavedWork>())
        let removed = try #require(works.first { $0.id == exclusive.id })
        let keptInOtherQueue = try #require(works.first { $0.id == shared.id })
        #expect(removed.queueMemberships.isEmpty && !removed.isQueuedForLater && !removed.isPendingDeletion)
        #expect(keptInOtherQueue.queueMemberships.map { $0.queue?.id } == [other.id])
        #expect(keptInOtherQueue.isQueuedForLater)
    }

    @Test func savedForLaterMergeKeepsFirstMembershipAndSourceRows() throws {
        let context = try makeContext()
        let primary = ReadingQueue(name: "Primary", kind: .savedForLater, sortOrder: 0)
        let first = ReadingQueue(name: "First duplicate", kind: .savedForLater, sortOrder: 1)
        let second = ReadingQueue(name: "Second duplicate", kind: .savedForLater, sortOrder: 2)
        let shared = SavedWork(title: "Shared", author: "Writer")
        let transferred = SavedWork(title: "Transferred", author: "Writer")
        for queue in [primary, first, second] { context.insert(queue) }
        for work in [shared, transferred] { context.insert(work) }
        let kept = ReadingQueueService.add(shared, to: primary, in: context)
        ReadingQueueService.add(shared, to: first, state: .new, in: context)
        let origin = ReadingQueueMembershipOrigin(kind: .manual, label: "Original queue")
        let moved = ReadingQueueService.add(transferred, to: first, state: .new, origin: origin, in: context)
        moved.sortOrderInQueue = 17
        moved.note = "Keep this note"
        ReadingQueueService.add(transferred, to: second, in: context)

        let search = SavedSearch(name: "Search", filters: AO3SearchFilters())
        context.insert(search)
        let keptSource = QueueSavedSearchLink(queue: first, search: search)
        context.insert(keptSource)
        context.insert(QueueSavedSearchLink(queue: second, search: search))
        let expectedIDs = Set([kept.id, moved.id])
        let movedID = moved.id
        let keptSourceID = keptSource.id
        try context.save()

        let merged = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        #expect(merged.id == primary.id)
        try context.save()
        let stored = ModelContext(context.container)
        let queues = try stored.fetch(FetchDescriptor<ReadingQueue>())
        let loaded = try #require(queues.first)
        #expect(queues.count == 1 && loaded.id == primary.id)
        #expect(Set(loaded.memberships.map(\.id)) == expectedIDs)
        #expect(try stored.fetchCount(FetchDescriptor<ReadingQueueMembership>()) == 2)
        let member = try #require(loaded.memberships.first { $0.id == movedID })
        #expect(member.work?.id == transferred.id && member.queue?.id == primary.id)
        #expect(member.sortOrderInQueue == 17 && member.state == .new)
        #expect(member.origin == origin && member.note == "Keep this note")
        #expect(loaded.searchLinks.map(\.id) == [keptSourceID])
        #expect(try stored.fetchCount(FetchDescriptor<QueueSavedSearchLink>()) == 1)
    }

    /// The picker never offers a work the queue already has, nor a queue-only
    /// preservation record that isn't in the Library.
    @Test func appendCandidatesSkipMembersAndQueueOnlyWorks() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Picker Test", in: context)
        let other = ReadingQueueService.createQueue(named: "Other", in: context)
        let member = SavedWork(title: "Member", author: "Writer")
        let saved = SavedWork(title: "Saved", author: "Writer")
        let queueOnly = SavedWork(title: "Queue Only", author: "Writer")
        let savedElsewhere = SavedWork(title: "Saved Elsewhere", author: "Writer")
        for work in [member, saved, queueOnly, savedElsewhere] {
            context.insert(work)
        }
        member.isSaved = true
        saved.isSaved = true
        savedElsewhere.isSaved = true
        queueOnly.isSaved = false
        _ = ReadingQueueService.add(member, to: queue, in: context)
        ReadingQueueService.add(queueOnly, to: other, in: context)
        ReadingQueueService.add(savedElsewhere, to: other, in: context)

        let candidates = ReadingQueueService.appendCandidates(
            from: [member, saved, queueOnly, savedElsewhere], notIn: queue
        )

        #expect(candidates.map(\.title) == ["Saved", "Saved Elsewhere"])
    }

    @Test func reorderRewritesSortOrderAndMarksMembershipsPending() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Reorder Test", in: context)
        let works = (1 ... 3).map { SavedWork(title: "Work \($0)", author: "Writer") }
        for work in works {
            context.insert(work)
            ReadingQueueService.add(work, to: queue, in: context)
        }
        // Insertion order: Work 1, 2, 3 (sortOrderInQueue 0, 1, 2).
        #expect(queue.memberships.sorted { $0.sortOrderInQueue < $1.sortOrderInQueue }.compactMap(\.work?.title)
            == ["Work 1", "Work 2", "Work 3"])
        for membership in queue.memberships {
            membership.syncStatusRaw = SyncRecordStatus.synced.rawValue
        }

        // Drag Work 3 to the front.
        let newOrder = [works[2].id, works[0].id, works[1].id]
        ReadingQueueService.reorder(newOrder, in: queue, context: context)

        #expect(queue.memberships.sorted { $0.sortOrderInQueue < $1.sortOrderInQueue }.compactMap(\.work?.title)
            == ["Work 3", "Work 1", "Work 2"])
        // A user-dragged reorder is a real local change — it must be visible to sync,
        // not silently dropped because nothing else about the membership changed.
        #expect(queue.memberships.allSatisfy { $0.syncStatus == .pending })
    }

    @Test func reorderIgnoresUnknownWorkIDs() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Reorder Test", in: context)
        let work = SavedWork(title: "Solo Work", author: "Writer")
        context.insert(work)
        ReadingQueueService.add(work, to: queue, in: context)

        // A stale/unrelated UUID in the dragged order (e.g. a work removed mid-drag)
        // must not crash or corrupt the real membership's order.
        ReadingQueueService.reorder([UUID(), work.id], in: queue, context: context)

        #expect(queue.memberships.first?.sortOrderInQueue == 1)
    }

    // MARK: - moveOffsets (compact-grid VoiceOver Move Up/Down/to Top/to Bottom actions)

    @Test func moveOffsetsForwardAddsOneToToOffset() {
        // Matches WorkReorderDropDelegate.dropEntered's own convention: moving an
        // item later in the array needs toOffset past the gap the removal leaves.
        let result = ReadingQueueService.moveOffsets(currentIndex: 0, requestedIndex: 2, count: 4)
        #expect(result?.from == IndexSet(integer: 0))
        #expect(result?.to == 3)
    }

    @Test func moveOffsetsBackwardUsesRequestedIndexDirectly() {
        let result = ReadingQueueService.moveOffsets(currentIndex: 3, requestedIndex: 1, count: 4)
        #expect(result?.from == IndexSet(integer: 3))
        #expect(result?.to == 1)
    }

    @Test func moveOffsetsClampsPastTheEndToTheLastIndex() {
        // "Move to Bottom" from anywhere requests count-1; also covers a Move Down
        // that overshoots the array (should land on the last index, not go out of bounds).
        let result = ReadingQueueService.moveOffsets(currentIndex: 1, requestedIndex: 99, count: 4)
        #expect(result?.from == IndexSet(integer: 1))
        #expect(result?.to == 4) // last index (3) + 1, since it's a forward move
    }

    @Test func moveOffsetsClampsBeforeTheStartToZero() {
        let result = ReadingQueueService.moveOffsets(currentIndex: 2, requestedIndex: -99, count: 4)
        #expect(result?.from == IndexSet(integer: 2))
        #expect(result?.to == 0)
    }

    @Test func moveOffsetsIsANoOpAlreadyAtTheRequestedIndex() {
        #expect(ReadingQueueService.moveOffsets(currentIndex: 2, requestedIndex: 2, count: 4) == nil)
    }

    @Test func moveOffsetsIsANoOpMovingUpFromTheTop() {
        // The Move Up action at index 0 requests index -1, which clamps back to 0 —
        // the same index it's already at, so this must be a safe no-op, not a crash.
        #expect(ReadingQueueService.moveOffsets(currentIndex: 0, requestedIndex: -1, count: 4) == nil)
    }

    @Test func moveOffsetsIsANoOpMovingDownFromTheBottom() {
        #expect(ReadingQueueService.moveOffsets(currentIndex: 3, requestedIndex: 4, count: 4) == nil)
    }

    @Test func moveOffsetsIsANoOpOnAnEmptyQueue() {
        #expect(ReadingQueueService.moveOffsets(currentIndex: 0, requestedIndex: 0, count: 0) == nil)
    }

    // MARK: - reorderedIDs (compact-grid live drag-over reorder, WorkReorderDropDelegate.dropEntered)

    @Test func reorderedIDsMovesForward() {
        let ids = [UUID(), UUID(), UUID(), UUID()] // A B C D
        let result = ReadingQueueService.reorderedIDs(base: ids, moving: ids[0], over: ids[2])
        #expect(result == [ids[1], ids[2], ids[0], ids[3]]) // B C A D
    }

    @Test func reorderedIDsMovesBackward() {
        let ids = [UUID(), UUID(), UUID(), UUID()] // A B C D
        let result = ReadingQueueService.reorderedIDs(base: ids, moving: ids[3], over: ids[1])
        #expect(result == [ids[0], ids[3], ids[1], ids[2]]) // A D B C
    }

    @Test func reorderedIDsIsANoOpHoveringItsOwnSourceCard() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(ReadingQueueService.reorderedIDs(base: ids, moving: ids[0], over: ids[0]) == ids)
    }

    @Test func reorderedIDsIsANoOpForAnUnknownDraggedID() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(ReadingQueueService.reorderedIDs(base: ids, moving: UUID(), over: ids[1]) == ids)
    }

    @Test func reorderedIDsIsANoOpForAnUnknownTargetID() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(ReadingQueueService.reorderedIDs(base: ids, moving: ids[0], over: UUID()) == ids)
    }

    @Test func reorderedIDsComposesAcrossSequentialCallsInTheSameDrag() {
        // The exact path automation couldn't reach live (T-127 F1): dropEntered's
        // `base` is the previous call's result while a single drag gesture crosses
        // multiple cards in a row, not the original pre-drag order each time.
        let ids = [UUID(), UUID(), UUID(), UUID()] // A B C D
        let afterFirstCrossing = ReadingQueueService.reorderedIDs(base: ids, moving: ids[0], over: ids[1])
        #expect(afterFirstCrossing == [ids[1], ids[0], ids[2], ids[3]]) // B A C D
        let afterSecondCrossing = ReadingQueueService.reorderedIDs(
            base: afterFirstCrossing, moving: ids[0], over: ids[3]
        )
        #expect(afterSecondCrossing == [ids[1], ids[2], ids[3], ids[0]]) // B C D A
    }

    @Test func queuedWorkKeepsEPUBWhenMarkedFinished() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(
            title: "Protected Queue Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/456"
        )
        work.hasEPUB = true
        context.insert(work)
        try Data("queued-finished".utf8).write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)

        WorkLifecycle.markFinished(work, in: context)

        #expect(work.isFinished)
        #expect(work.hasEPUB)
        #expect(FileManager.default.fileExists(atPath: work.fileURL.path))
        #expect(work.epubPreservationStatus == .preserved)
    }

    @Test func removeLastQueueMembershipDoesNotDeleteWorkByDefault() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(
            title: "Queue Only Removal",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/654"
        )
        work.hasEPUB = true
        context.insert(work)
        try Data("queue-only-removal".utf8).write(to: work.fileURL)
        let fileURL = work.fileURL

        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)

        ReadingQueueService.removeFromQueue(work, from: queue, in: context)

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.id == work.id)
        #expect(!restored.isQueuedForLater)
        #expect(restored.queueMemberships.isEmpty)
        #expect(queue.memberships.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func removeLastQueueMembershipDestructiveVariantDeletesQueueOnlyWork() throws {
        let context = try makeContext()

        let work = SavedWork(
            title: "Queue Only Destructive Removal",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/655"
        )
        work.hasEPUB = true
        context.insert(work)
        try Data("queue-only-destruction".utf8).write(to: work.fileURL)
        let fileURL = work.fileURL

        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)

        ReadingQueueService.removeFromQueueAndDeleteIfQueueOnly(work, from: queue, in: context)

        // Deletion now moves the work to Recently Deleted (PreservedWorkService.softDelete)
        // rather than an instant, unrecoverable removal — the record and its EPUB both
        // survive the 90-day recovery window.
        let remaining = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(remaining.count == 1)
        #expect(remaining.first?.isPendingDeletion == true)
        #expect(queue.memberships.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func detailRemovalPathRevivesQueueOnlyWorkBeforeMutation() throws {
        // Work Details' "Remove from Later" can soft-delete a queue-only work
        // while the detail screen stays bound to it. Any later mutation from
        // that screen must revive the record first (restore + act), never
        // mutate it while hidden — docs/DATA_AND_PERSISTENCE_INVARIANTS.md.
        let context = try makeContext()

        let work = SavedWork(
            title: "Detail Removal Revive",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/656"
        )
        work.hasEPUB = true
        context.insert(work)

        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)
        ReadingQueueService.removeFromQueueAndDeleteIfQueueOnly(work, from: queue, in: context)

        #expect(work.isPendingDeletion)
        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).contains { $0.recordID == work.id })

        // The view's withLocalWork guard: revive, then run the action (Save).
        PreservedWorkService.restore(work, in: context)
        WorkLifecycle.setSaved(work, true, in: context)

        #expect(!work.isPendingDeletion)
        #expect(work.deletedAt == nil)
        #expect(work.isSaved)
        #expect(!(try context.fetch(FetchDescriptor<SyncTombstone>()).contains { $0.recordID == work.id }))
    }

    // MARK: 1j's "Copy all N" — the count must be what seeding delivers

    @Test func seedCountMatchesWhatSeedingActuallyCopies() throws {
        let context = try makeContext()
        let saved = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        var works: [SavedWork] = []
        for id in 1...3 {
            let work = SavedWork(title: "Saved \(id)", author: "W",
                                 sourceURL: "https://archiveofourown.org/works/77\(id)")
            context.insert(work)
            ReadingQueueService.add(work, to: saved, in: context)
            works.append(work)
        }
        // The awkward case: a work in Recently Deleted. `softDelete` leaves its
        // membership in place, so a count and a seed built on raw memberships
        // both said 3 while the Saved for Later card beside the sheet said 2.
        PreservedWorkService.softDelete(works[2], in: context)

        let promised = ReadingQueueService.savedForLaterSeedCount(in: context)
        let shown = ReadingQueueService.orderedWorks(in: saved)
        let seeded = ReadingQueueService.createQueue(
            named: "Seeded", seededFrom: .savedForLater, in: context
        )
        #expect(promised == 2)
        #expect(promised == shown.count)
        #expect(promised == seeded.memberships.count)
        // "In the same order" — the order Saved for Later shows, not the fetch's.
        #expect(ReadingQueueService.orderedWorks(in: seeded).map(\.id) == shown.map(\.id))
    }

    @Test func seedCountNeverCreatesTheQueueItCounts() throws {
        // `ensureSavedForLaterQueue` would insert one; a sheet previewing a
        // choice must not write, so a fresh library reads zero and stays empty.
        let context = try makeContext()
        #expect(ReadingQueueService.savedForLaterSeedCount(in: context) == 0)
        let queues = try context.fetch(FetchDescriptor<ReadingQueue>())
        #expect(queues.isEmpty)
    }

    // MARK: 1bh — renaming a tag onto another tag's name

    /// Pins the SwiftData behaviour `QueueTagEditSheet.renameConflict` exists
    /// to keep away from a Save button — measured, not assumed (an earlier
    /// comment guessed the save would throw and poison the context; it does
    /// neither). If this starts failing, the guard's rationale has changed.
    /// The tag manager's "Remove from N works": off this queue's works and
    /// vocabulary, and nowhere else — a work outside the queue keeps it.
    @Test func removeTagFromWorksStaysInsideTheQueue() throws {
        let context = try makeContext()
        let comfort = Kudos.Tag(name: "comfort")
        context.insert(comfort)
        let member = SavedWork(title: "Member", author: "X")
        let outsider = SavedWork(title: "Outsider", author: "X")
        context.insert(member)
        context.insert(outsider)
        member.tags.append(comfort)
        outsider.tags.append(comfort)
        let queue = ReadingQueueService.createQueue(named: "Q", in: context)
        _ = ReadingQueueService.add(member, to: queue, in: context)
        queue.tags.append(comfort)
        try context.save()

        queue.removeTagFromWorks(comfort)
        try context.save()

        #expect(member.tags.isEmpty)
        #expect(outsider.tags.map(\.name) == ["comfort"])
        #expect(queue.tags.isEmpty)
    }

    @Test func collidingTagRenameCollapsesTheTwoTags() throws {
        let context = try makeContext()
        let slowBurn = Kudos.Tag(name: "slow burn")
        let fluff = Kudos.Tag(name: "fluff")
        context.insert(slowBurn)
        context.insert(fluff)
        let first = SavedWork(title: "First", author: "X",
                              sourceURL: "https://archiveofourown.org/works/991")
        let second = SavedWork(title: "Second", author: "X",
                               sourceURL: "https://archiveofourown.org/works/992")
        context.insert(first)
        context.insert(second)
        first.tags.append(slowBurn)
        second.tags.append(fluff)
        let queue = ReadingQueueService.createQueue(named: "Q", in: context)
        queue.tags.append(slowBurn)
        try context.save()

        slowBurn.name = "fluff"
        try context.save()   // does not throw

        let tags = try context.fetch(FetchDescriptor<Kudos.Tag>())
        #expect(tags.map(\.name) == ["fluff"])
        #expect(Set(tags[0].works.map(\.title)) == ["First", "Second"])
        #expect(queue.tags.map(\.name) == ["fluff"])

        // The constraint is case-sensitive: these two coexist.
        let upper = Kudos.Tag(name: "Angst")
        let other = Kudos.Tag(name: "hurt")
        context.insert(upper)
        context.insert(other)
        try context.save()
        other.name = "angst"
        try context.save()
        let names = try context.fetch(FetchDescriptor<Kudos.Tag>()).map(\.name).sorted()
        #expect(names == ["Angst", "angst", "fluff"])
    }

    @Test func aRenameOntoAnExistingTagIsCaughtCaseInsensitively() throws {
        let context = try makeContext()
        let slowBurn = Kudos.Tag(name: "slow burn")
        let fluff = Kudos.Tag(name: "Fluff")
        context.insert(slowBurn)
        context.insert(fluff)
        let all = [slowBurn, fluff]
        #expect(Kudos.Tag.renameConflict(for: slowBurn, proposedName: " fluff ", among: all) === fluff)
        #expect(Kudos.Tag.renameConflict(for: slowBurn, proposedName: "angst", among: all) == nil)
    }

    @Test func aCaseOnlyRenameOfItselfIsNotAConflict() throws {
        let context = try makeContext()
        let slowBurn = Kudos.Tag(name: "slow burn")
        context.insert(slowBurn)
        #expect(Kudos.Tag.renameConflict(for: slowBurn, proposedName: "Slow Burn", among: [slowBurn]) == nil)
        #expect(Kudos.Tag.renameConflict(for: slowBurn, proposedName: "   ", among: [slowBurn]) == nil)
    }

    @Test func tagCountsAreThisQueuesAndSkipRecentlyDeleted() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Counted", in: context)
        let comfort = Kudos.Tag(name: "comfort")
        context.insert(comfort)
        var works: [SavedWork] = []
        for id in 1...3 {
            let work = SavedWork(title: "W\(id)", author: "A",
                                 sourceURL: "https://archiveofourown.org/works/88\(id)")
            context.insert(work)
            work.tags.append(comfort)
            ReadingQueueService.add(work, to: queue, in: context)
            works.append(work)
        }
        // Tagged but outside the queue: must not count.
        let outside = SavedWork(title: "Outside", author: "A",
                                sourceURL: "https://archiveofourown.org/works/889")
        context.insert(outside)
        outside.tags.append(comfort)
        PreservedWorkService.softDelete(works[2], in: context)

        #expect(queue.workCountsByTag()[comfort.persistentModelID] == 2)
    }

    @Test func orderedWorksProjectionSortsAndSkipsSoftDeleted() throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "Projection", in: context)

        let first = SavedWork(title: "First", author: "A",
                              sourceURL: "https://archiveofourown.org/works/661")
        let second = SavedWork(title: "Second", author: "B",
                               sourceURL: "https://archiveofourown.org/works/662")
        let hidden = SavedWork(title: "Hidden", author: "C",
                               sourceURL: "https://archiveofourown.org/works/663")
        for work in [first, second, hidden] {
            context.insert(work)
            ReadingQueueService.add(work, to: queue, in: context)
        }
        // Reverse the assigned order so the sort is actually exercised.
        ReadingQueueService.reorder([second.id, first.id, hidden.id], in: queue, context: context)
        PreservedWorkService.softDelete(hidden, in: context)

        let ordered = ReadingQueueService.orderedWorks(in: queue)
        #expect(ordered.map(\.title) == ["Second", "First"])
    }

    @Test func removeOneQueueMembershipKeepsWorkIfOtherMembershipExists() throws {
        let context = try makeContext()
        let work = SavedWork(
            title: "Two Queue Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/656"
        )
        context.insert(work)
        let firstQueue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let secondQueue = ReadingQueueService.createQueue(named: "Weekend", in: context)
        ReadingQueueService.add(work, to: firstQueue, in: context)
        ReadingQueueService.add(work, to: secondQueue, in: context)

        ReadingQueueService.removeFromQueue(work, from: firstQueue, in: context)

        #expect(work.isQueuedForLater)
        #expect(work.queueMemberships.count == 1)
        #expect(work.queueMemberships.first?.queue?.id == secondQueue.id)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).first?.id == work.id)
    }

    @Test func removeLastQueueMembershipRecomputesQueueFlag() throws {
        let context = try makeContext()
        let work = SavedWork(
            title: "Queue Flag Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/657"
        )
        context.insert(work)
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)
        #expect(work.isQueuedForLater)

        ReadingQueueService.removeFromQueue(work, from: queue, in: context)

        #expect(!work.isQueuedForLater)
        #expect(work.epubPreservationStatus == .notPreserved)
    }

    @Test func removingQueueFromSavedWorkKeepsRecordAndFile() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(
            title: "Saved Queue Removal",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/987"
        )
        work.isSaved = true
        work.hasEPUB = true
        context.insert(work)
        try Data("saved-queue-removal".utf8).write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(work, to: queue, in: context)

        ReadingQueueService.removeFromQueue(work, from: queue, in: context)

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.id == work.id)
        #expect(restored.isSaved)
        #expect(!restored.isQueuedForLater)
        #expect(restored.queueMemberships.isEmpty)
        #expect(restored.hasEPUB)
        #expect(FileManager.default.fileExists(atPath: restored.fileURL.path))
    }

    @Test func normalizeClearsStaleQueueFlagWithoutMembership() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(title: "Stale Queue Flag", author: "Writer")
        work.isQueuedForLater = true
        work.epubPreservationStatus = .preserved
        context.insert(work)

        ReadingQueueService.normalizeAllQueuedWorks(in: context)

        #expect(!work.isQueuedForLater)
        #expect(work.queueMemberships.isEmpty)
        #expect(work.epubPreservationStatus == .notPreserved)
        #expect(try context.fetch(FetchDescriptor<ReadingQueueMembership>()).isEmpty)
    }

    @Test func existingWorkMatchesCanonicalAO3URLVariants() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(
            title: "Canonical Match",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/downloads/2468/work.epub"
        )
        context.insert(work)

        let summary = AO3WorkSummary(
            id: 2468,
            title: "Canonical Match",
            authors: ["Writer"],
            fandoms: [],
            rating: "",
            warnings: [],
            categories: [],
            isComplete: nil,
            dateUpdated: "",
            tags: [],
            summary: "",
            language: "",
            words: nil,
            chapters: "",
            comments: nil,
            kudos: nil,
            hits: nil,
            seriesTitle: nil,
            seriesURL: nil,
            seriesPosition: nil
        )

        #expect(ReadingQueueService.existingWork(for: summary, in: context)?.id == work.id)
    }

    @Test func atomicEPUBReplaceFailureKeepsExistingFile() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(title: "Atomic Failure", author: "Writer")
        context.insert(work)
        let original = Data("original-epub".utf8)
        try original.write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("epub")
        try Data("not an epub".utf8).write(to: invalid)
        defer { try? FileManager.default.removeItem(at: invalid) }

        #expect(throws: (any Error).self) {
            try ReadingQueueService.replaceEPUB(for: work, with: invalid)
        }
        #expect(try Data(contentsOf: work.fileURL) == original)
    }

    @Test func atomicEPUBReplaceSuccessUpdatesFile() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(title: "Atomic Success", author: "Writer")
        context.insert(work)
        try Data("old".utf8).write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let replacement = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("epub")
        try FileManager.default.copyItem(at: try sampleEPUB, to: replacement)

        try ReadingQueueService.replaceEPUB(for: work, with: replacement)

        #expect(try EPUBDocument.metadata(ofEPUBAt: work.fileURL).title == "A Test Work")
        #expect(!FileManager.default.fileExists(atPath: replacement.path))
    }

    @Test func seriesManualConfirmationShowsSizeOrUnknownWarning() {
        let preview = AO3SeriesPreview(
            works: [summary(1), summary(2)],
            currentPage: 1,
            totalPages: 1
        )
        let exact = ReadingQueueService.seriesPrompt(for: preview, threshold: 5)
        #expect(exact.message.contains("2 works"))
        #expect(!exact.message.contains("at least"))

        let partial = ReadingQueueService.seriesPrompt(
            for: AO3SeriesPreview(works: [summary(1)], currentPage: 1, totalPages: 3),
            threshold: 5
        )
        #expect(partial.message.contains("at least 1 work"))
        #expect(partial.message.contains("other pages"))

        let unknown = ReadingQueueService.seriesPrompt(for: nil, threshold: 5, previewFailed: true)
        #expect(unknown.message.contains("couldn't check"))
    }

    @Test func autoPreserveSettingDefaultOffThresholdFiveRules() {
        let smallPreview = AO3SeriesPreview(
            works: [summary(1), summary(2), summary(3), summary(4), summary(5)],
            currentPage: 1,
            totalPages: 1
        )
        let defaultPrompt = ReadingQueueService.seriesPrompt(for: smallPreview, threshold: 5)
        #expect(defaultPrompt.canAutoPreserve)
        #expect(defaultPrompt.autoPreserveLabel == "Always auto-preserve series under 5 works")

        let lowerThreshold = ReadingQueueService.seriesPrompt(for: smallPreview, threshold: 4)
        #expect(!lowerThreshold.canAutoPreserve)

        let multiPage = ReadingQueueService.seriesPrompt(
            for: AO3SeriesPreview(works: [summary(1)], currentPage: 1, totalPages: 2),
            threshold: 5
        )
        #expect(!multiPage.canAutoPreserve)
    }

    @Test func seriesPreviewUsedForThresholdDecision() {
        let exactSmall = ReadingQueueService.seriesPrompt(
            for: AO3SeriesPreview(works: [summary(1), summary(2)], currentPage: 1, totalPages: 1),
            threshold: 2
        )
        #expect(exactSmall.canAutoPreserve)
        #expect(exactSmall.canUsePreviewForPreservation)

        let exactTooLarge = ReadingQueueService.seriesPrompt(
            for: AO3SeriesPreview(
                works: [summary(1), summary(2), summary(3)],
                currentPage: 1,
                totalPages: 1
            ),
            threshold: 2
        )
        #expect(!exactTooLarge.canAutoPreserve)
        #expect(exactTooLarge.canUsePreviewForPreservation)

        let partial = ReadingQueueService.seriesPrompt(
            for: AO3SeriesPreview(works: [summary(1), summary(2)], currentPage: 1, totalPages: 2),
            threshold: 5
        )
        #expect(!partial.canAutoPreserve)
        #expect(!partial.canUsePreviewForPreservation)
    }

    @Test func seriesResultCountsAlreadyPreservedSeparately() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let work = SavedWork(
            title: "Series Work 10",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/10"
        )
        work.ao3WorkID = 10
        context.insert(work)
        ReadingQueueService.add(work, to: queue, in: context)
        work.hasEPUB = true
        work.epubPreservationStatus = .preserved
        try context.save()

        let result = await ReadingQueueService.preserveSeries(
            [summary(10)],
            to: [queue],
            in: context,
            preserveWork: { _, _, _ in
                throw AO3Error.network("Preserver should not be called.")
            },
            pauseNanos: 0
        )

        #expect(result.total == 1)
        #expect(result.alreadyPreserved == 1)
        #expect(result.preserved == 0)
        #expect(result.failed == 0)
    }

    @Test func seriesResultCountsUnavailableSeparately() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let work = SavedWork(
            title: "Unavailable Series Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/11"
        )
        work.ao3WorkID = 11
        work.ao3Unavailable = true
        context.insert(work)
        ReadingQueueService.add(work, to: queue, in: context)

        // T-684: a flagged work is re-checked against its page first; this page 404s,
        // so the skip stands. Stubbed so the test never reaches AO3.
        let result = await ReadingQueueService.preserveSeries(
            [summary(11)],
            to: [queue],
            in: context,
            preserveWork: { _, _, _ in
                throw AO3Error.network("Preserver should not be called.")
            },
            fetchMetadata: { _ in throw AO3Error.notFound },
            pauseNanos: 0
        )

        #expect(result.unavailable == 1)
        #expect(result.failed == 0)
    }

    @Test func seriesResultPartialFailureDoesNotFailEntireSeries() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let summaries = [summary(20), summary(21), summary(22)]

        let result = await ReadingQueueService.preserveSeries(
            summaries,
            to: [queue],
            in: context,
            preserveWork: { summary, queues, context in
                if summary.id == 21 { throw AO3Error.notFound }
                if summary.id == 22 { throw AO3Error.network("offline") }
                let work = SavedWork(
                    title: summary.title,
                    author: summary.authorText,
                    sourceURL: summary.workURL.absoluteString
                )
                work.ao3WorkID = summary.id
                context.insert(work)
                for queue in queues {
                    ReadingQueueService.add(work, to: queue, in: context)
                }
                work.hasEPUB = true
                work.epubPreservationStatus = .preserved
                try context.save()
                return work
            },
            pauseNanos: 0
        )

        #expect(result.preserved == 1)
        #expect(result.unavailable == 1)
        #expect(result.failed == 1)
        #expect(result.completed == 3)
    }

    /// The reader deletes two works while a series is added: the one being fetched and one
    /// still to come. Both stay deleted, and the works after them are added.
    @Test func aWorkDeletedDuringASeriesRunStaysDeletedAndTheRunGoesOn() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        func record(_ id: Int) -> SavedWork {
            let work = SavedWork(
                title: "Series Work \(id)", author: "Writer",
                sourceURL: "https://archiveofourown.org/works/\(id)"
            )
            work.ao3WorkID = id
            context.insert(work)
            return work
        }
        let waiting = record(72), before = record(73)
        PreservedWorkService.softDelete(before, in: context)
        try context.save()
        var asked: [Int] = []

        let result = await ReadingQueueService.preserveSeries(
            [summary(71), summary(72), summary(73), summary(74)],
            to: [queue],
            in: context,
            preserveWork: { summary, _, context in
                asked.append(summary.id)
                if summary.id == 71 {
                    PreservedWorkService.softDelete(waiting, in: context)
                    throw CancellationError()
                }
                let work = summary.id == 73 ? before : record(summary.id)
                work.hasEPUB = true
                work.epubPreservationStatus = .preserved
                return work
            },
            pauseNanos: 0
        )

        #expect(asked == [71, 73, 74])
        #expect(waiting.isPendingDeletion)
        // Already in Recently Deleted when the series was asked for: it comes back.
        #expect(!before.isPendingDeletion)
        #expect(result.skipped == 2)
        #expect(result.preserved == 2)
        #expect(result.cancelled == 0)
    }

    @Test func customQueueSeriesOptionAddsSeriesWhenEnabled() async throws {
        let context = try makeContext()
        let firstQueue = ReadingQueueService.createQueue(named: "Weeknight", in: context)
        let secondQueue = ReadingQueueService.createQueue(named: "Longfic", in: context)

        let result = await ReadingQueueService.preserveSeries(
            [summary(30), summary(31)],
            to: [firstQueue, secondQueue],
            in: context,
            preserveWork: { summary, queues, context in
                let work = SavedWork(
                    title: summary.title,
                    author: summary.authorText,
                    sourceURL: summary.workURL.absoluteString
                )
                work.ao3WorkID = summary.id
                context.insert(work)
                for queue in queues {
                    ReadingQueueService.add(work, to: queue, in: context)
                }
                work.hasEPUB = true
                work.epubPreservationStatus = .preserved
                try context.save()
                return work
            },
            pauseNanos: 0
        )

        let works = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(result.preserved == 2)
        #expect(works.count == 2)
        #expect(works.allSatisfy { $0.queueMemberships.count == 2 })
        #expect(firstQueue.memberships.count == 2)
        #expect(secondQueue.memberships.count == 2)
    }

    @Test func customQueueSeriesOptionPreventsDuplicateMemberships() async throws {
        let context = try makeContext()
        let queue = ReadingQueueService.createQueue(named: "No Duplicates", in: context)
        let work = SavedWork(
            title: "Series Work 40",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/40"
        )
        work.ao3WorkID = 40
        context.insert(work)
        ReadingQueueService.add(work, to: queue, in: context)
        work.hasEPUB = true
        work.epubPreservationStatus = .preserved
        try context.save()

        let result = await ReadingQueueService.preserveSeries(
            [summary(40)],
            to: [queue],
            in: context,
            preserveWork: { _, _, _ in
                throw AO3Error.network("Preserver should not be called.")
            },
            pauseNanos: 0
        )

        #expect(result.alreadyPreserved == 1)
        #expect(work.queueMemberships.count == 1)
        #expect(queue.memberships.count == 1)
    }

    @Test func saveForLaterRemoteDownloadFailureKeepsMetadata() async throws {
        let context = try makeContext()
        let summary = summary(50, seriesURL: "https://archiveofourown.org/series/5")

        let work = try await ReadingQueueService.addToSavedForLater(
            summary,
            in: context,
            downloadEPUB: { _ in throw AO3Error.network("offline") }
        )

        #expect(work.title == summary.title)
        #expect(work.author == summary.authorText)
        #expect(work.summary == summary.summary)
        #expect(work.sourceURL == summary.workURL.absoluteString)
        #expect(work.ao3WorkID == summary.id)
        #expect(work.isInSavedForLaterQueue)
        #expect(work.epubPreservationStatus == .failed)
        #expect(work.workFandoms == summary.fandoms)
        #expect(work.workFreeforms == summary.tags)
    }

    @Test func ensureLocalMetadataCreatesStubWithoutEPUB() throws {
        let context = try makeContext()
        let remote = summary(8801)

        let created = try ReadingQueueService.ensureLocalMetadata(for: remote, in: context)

        #expect(created.ao3WorkID == 8801)
        #expect(created.title == remote.title)
        #expect(!created.hasEPUB)
        #expect(!created.isSaved)
        #expect(!created.isQueuedForLater)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).count == 1)

        // Second call reuses the same row — no duplicate, still no download.
        let again = try ReadingQueueService.ensureLocalMetadata(for: remote, in: context)
        #expect(again.id == created.id)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).count == 1)
    }

    @Test func discardUnattachedMetadataRemovesOrphansButKeepsRealItems() throws {
        let context = try makeContext()
        let remote = summary(8802)
        let stub = try ReadingQueueService.ensureLocalMetadata(for: remote, in: context)

        ReadingQueueService.discardUnattachedMetadataIfNeeded(stub, in: context)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)

        let kept = try ReadingQueueService.ensureLocalMetadata(for: summary(8803), in: context)
        let queue = ReadingQueueService.createQueue(named: "Keep Me", in: context)
        ReadingQueueService.add(kept, to: queue, in: context)
        ReadingQueueService.discardUnattachedMetadataIfNeeded(kept, in: context)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).count == 1)
        #expect(kept.isQueuedForLater)

        // A reading status set while its download ran is the reader's, too.
        let stopped = try ReadingQueueService.ensureLocalMetadata(for: summary(8804), in: context)
        stopped.setReadingStatus(.stopped)
        ReadingQueueService.discardUnattachedMetadataIfNeeded(stopped, in: context)
        #expect(stopped.modelContext != nil)

        // Read as HTML before a restore, or on another device: neither the copy nor its
        // reading date came along, and the work still isn't the picker's to drop.
        let restored = try ReadingQueueService.ensureLocalMetadata(for: summary(8805), in: context)
        restored.downloadedAt = Date()
        ReadingQueueService.discardUnattachedMetadataIfNeeded(restored, in: context)
        #expect(restored.modelContext != nil)
    }

    @Test func createQueueAppendsChosenWorksAfterTheSavedForLaterCopy() throws {
        let context = try makeContext()
        let saved = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let holding = ReadingQueueService.createQueue(named: "Hold", in: context)
        let later = SavedWork(title: "Later", author: "W", sourceURL: "https://archiveofourown.org/works/1")
        let first = SavedWork(title: "First", author: "W", sourceURL: "https://archiveofourown.org/works/2")
        let second = SavedWork(title: "Second", author: "W", sourceURL: "https://archiveofourown.org/works/3")
        let queueOnly = SavedWork(title: "Queue Only", author: "W", sourceURL: "https://archiveofourown.org/works/4")
        for work in [later, first, second, queueOnly] {
            context.insert(work)
        }
        ReadingQueueService.add(later, to: saved, in: context)
        ReadingQueueService.add(queueOnly, to: holding, in: context)

        let queue = ReadingQueueService.createQueue(
            named: "Picked",
            seededFrom: .savedForLater,
            seedWorkIDs: [second.id, queueOnly.id, first.id, later.id],
            in: context
        )

        // Later is copied by the seed and not added again. Queue Only is not a
        // library work, so the id list cannot put it in. First follows Second.
        #expect(ReadingQueueService.orderedWorks(in: queue).map(\.title) == ["Later", "Second", "First"])
    }
}

extension ReadingQueueTests {
    @Test func newQueuePreviewCoverMatchesCreatedQueueIdentityAndRecipe() throws {
        let context = try makeContext()
        var options = NewQueueOptions()
        let draftID = options.draftID
        options.seed = .savedForLater
        options.tagNames = ["Fluff"]
        options.keepsWorksOffline = false
        #expect(options.draftID == draftID)

        let previewIdentity = NewReadingQueueSheet.coverIdentity(for: nil, options: options)
        #expect(previewIdentity == draftID)
        let previewFace = NewReadingQueueSheet.previewCoverFace(
            name: "Night Reads",
            identity: previewIdentity,
            hue: nil,
            pickedHex: options.colorHex
        )

        let created = ReadingQueueService.createQueue(
            id: options.draftID,
            named: "Night Reads",
            hue: nil,
            colorHex: options.colorHex,
            keepsWorksOffline: options.keepsWorksOffline,
            seededFrom: options.seed,
            tagNames: options.tagNames,
            seedWorkIDs: options.seedWorkIDs,
            in: context
        )

        #expect(created.id == draftID)
        #expect(previewFace.identity == created.id)
        #expect(previewFace.hue == created.hue)
        #expect(previewFace.pickedHex == created.colorHex)
        #expect(previewFace.name == created.displayName)

        let editOptions = EditReadingQueueSheet.editOptions(for: created)
        let editIdentity = NewReadingQueueSheet.coverIdentity(for: created, options: editOptions)
        let editFace = NewReadingQueueSheet.previewCoverFace(
            name: created.displayName,
            identity: editIdentity,
            hue: created.hue,
            pickedHex: editOptions.colorHex
        )
        #expect(editIdentity == created.id)
        #expect(editFace.identity == previewFace.identity)
        #expect(editFace.hue == previewFace.hue)
        #expect(editFace.pickedHex == previewFace.pickedHex)

        let previewRecipe = GeneratedCoverRecipe(
            collection: previewFace.name,
            identity: previewFace.identity?.uuidString,
            hue: GeneratedCoverRecipe.collectionHue(for: try #require(previewFace.identity)),
            graphite: false
        )
        let createdRecipe = GeneratedCoverRecipe(
            collection: created.displayName,
            identity: created.id.uuidString,
            hue: GeneratedCoverRecipe.collectionHue(for: created.id),
            graphite: false
        )
        #expect(previewRecipe == createdRecipe)

        let unseeded = ReadingQueueService.createQueue(named: "Night Reads", in: context)
        #expect(unseeded.id != draftID)
        let unseededRecipe = GeneratedCoverRecipe(
            collection: unseeded.displayName,
            identity: unseeded.id.uuidString,
            hue: GeneratedCoverRecipe.collectionHue(for: unseeded.id),
            graphite: false
        )
        #expect(unseededRecipe.author != previewRecipe.author)
        #expect(unseededRecipe != previewRecipe)
    }

    @Test func newQueuePreviewCoverMatchesCreatedTintedQueueRecipe() throws {
        let context = try makeContext()
        var tintedOptions = NewQueueOptions()
        tintedOptions.colorHex = "#808080"
        let tintedHue = 0.3
        let tintedIdentity = NewReadingQueueSheet.coverIdentity(for: nil, options: tintedOptions)
        let tintedFace = NewReadingQueueSheet.previewCoverFace(
            name: "Graphite Reads",
            identity: tintedIdentity,
            hue: tintedHue,
            pickedHex: tintedOptions.colorHex
        )
        let tintedQueue = ReadingQueueService.createQueue(
            id: tintedOptions.draftID,
            named: "Graphite Reads",
            hue: tintedHue,
            colorHex: tintedOptions.colorHex,
            in: context
        )
        let tintedSwatch = GeneratedCoverRecipe.collectionSwatch(
            tintedFace.pickedHex,
            fallback: Int(tintedHue * 360)
        )
        let createdSwatch = GeneratedCoverRecipe.collectionSwatch(
            tintedQueue.colorHex,
            fallback: Int((tintedQueue.hue ?? 0) * 360)
        )
        #expect(tintedFace.identity == tintedQueue.id)
        #expect(
            GeneratedCoverRecipe(
                collection: tintedFace.name,
                identity: tintedFace.identity?.uuidString,
                hue: tintedSwatch.hue,
                graphite: tintedSwatch.chroma == 0.012
            ) == GeneratedCoverRecipe(
                collection: tintedQueue.displayName,
                identity: tintedQueue.id.uuidString,
                hue: createdSwatch.hue,
                graphite: createdSwatch.chroma == 0.012
            )
        )
    }

    @Test func secondNewQueueSheetGetsDifferentDraftID() {
        let first = NewQueueOptions()
        let second = NewQueueOptions()
        #expect(first.draftID != second.draftID)
        #expect(
            NewReadingQueueSheet.coverIdentity(for: nil, options: first)
                != NewReadingQueueSheet.coverIdentity(for: nil, options: second)
        )
    }
}
