import Foundation
import SwiftData
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct T609ConcealedBulkTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self,
            ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self,
            QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
    }

    private func work(_ title: String, rating: String) -> SavedWork {
        let work = SavedWork(title: title, author: "Author")
        work.rating = rating
        return work
    }

    private func allowRevealWithoutBiometrics() -> () -> Void {
        let defaults = UserDefaults.standard
        let key = "requireBiometricToReveal"
        let previous = defaults.object(forKey: key)
        defaults.set(false, forKey: key)
        return {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    @Test func selectionKeepsOnlyUncoveredWorks() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        let unrated = work("Unrated", rating: "Not Rated")
        let undetermined = work("No rating yet", rating: "")
        undetermined.ao3WorkID = 42
        let general = work("Safe", rating: "General Audiences")
        let all = [explicit, unrated, undetermined, general]

        #expect(LibraryWorkSwipePrivacy.actionableWorks(all, gate: gate, hideMature: true).map(\.id) == [general.id])
        #expect(LibraryWorkSwipePrivacy.actionableWorks(all, gate: gate, hideMature: false).count == all.count)
    }

    @Test func relockInvalidatesTheExactTargetsOfAnOpenConfirmation() {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        let general = work("Safe", rating: "General Audiences")
        let works = [explicit, general]
        let asked = Set(works.map(\.id))

        gate.reveal(explicit)
        let targets = LibraryWorkSwipePrivacy.confirmationTargets(asked, in: works, gate: gate, hideMature: true)
        #expect(targets?.map(\.id) == works.map(\.id))

        gate.clearReveals()
        #expect(LibraryWorkSwipePrivacy.confirmationTargets(asked, in: works, gate: gate, hideMature: true) == nil)
        #expect(LibraryWorkSwipePrivacy.confirmableDelete(
            PendingLibraryDelete(work: explicit, twin: nil), gate: gate, hideMature: true
        ) == nil)
    }

    @Test func queueFactsExcludeCoveredWorksAndTheirOfflineCopiesInBothModes() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        explicit.wordCount = 6_000
        let general = work("Safe", rating: "General Audiences")
        general.wordCount = 6_000

        let facts = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [explicit.id], gate: gate, hideMature: true
        )
        #expect(facts.works.map(\.id) == [general.id])
        #expect(facts.preservedIDs.isEmpty)
        let line = ReadingQueueFacts.headerDetail(for: facts.works, offlineCount: facts.preservedIDs.count)
        #expect(line == ReadingQueueFacts.headerDetail(for: [general], offlineCount: 0))
    }

    @Test func recentlyDeletedRestoreAndPermanentConfirmationResolveLiveTargets() {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        var restored: [UUID] = []
        func entry(_ savedWork: SavedWork?) -> RecentlyDeletedEntry {
            let id = savedWork?.id ?? UUID()
            return RecentlyDeletedEntry(
                id: id,
                kicker: "Work",
                noun: savedWork == nil ? "collection" : "work",
                title: savedWork?.title ?? "Shelf",
                detail: "",
                savedWork: savedWork,
                daysRemaining: 30,
                restore: {
                    restored.append(id)
                    return true
                },
                deletionMessage: { "" },
                deletePermanently: {}
            )
        }
        let covered = entry(explicit)
        let collection = entry(nil)
        let entries = [covered, collection]
        let chosen = Set(entries.map(\.id))
        gate.reveal(explicit)
        #expect(RecentlyDeletedView.confirmationTargets(chosen, in: entries, gate: gate, hideMature: true)?.count == 2)

        gate.clearReveals()
        #expect(RecentlyDeletedView.confirmationTargets(chosen, in: entries, gate: gate, hideMature: true) == nil)
        let live = RecentlyDeletedView.targetEntries(chosen, in: entries, gate: gate, hideMature: true)
        _ = RecentlyDeletedView.restore(chosen, in: live)
        #expect(restored == [collection.id])
    }

    @Test func sortRejectsRetainedCommitAndUndoAfterRelock() throws {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let context = try makeContext()
        let gate = PrivacyGate()
        let queue = ReadingQueue(name: "Queue")
        let explicit = work("Secret", rating: "Explicit")
        let general = work("Safe", rating: "General Audiences")
        context.insert(queue)
        context.insert(explicit)
        context.insert(general)
        let secret = ReadingQueueService.add(explicit, to: queue, state: .new, in: context)
        let safe = ReadingQueueService.add(general, to: queue, state: .new, in: context)
        try context.save()
        let ids = [secret.id, safe.id]
        func allows(_ work: SavedWork) -> Bool {
            LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: true)
        }

        gate.reveal(explicit)
        var session = QueueSortSession(queueID: queue.id, membershipIDs: ids, requiresNewState: true)
        let revealed = QueueSortNew.actionableMemberships(ids, in: queue, allowsWork: allows)
        #expect(revealed.map(\.id) == ids)

        gate.clearReveals()
        let batch = QueueSortNew.actionableMemberships(ids, in: queue, allowsWork: allows)
        ReadingQueueService.sortIntoLine(batch, in: queue, context: context)
        #expect(safe.state == .inLine)
        let blocked = QueueSortNew.apply(
            .keep, session: &session, queue: queue, context: context,
            expectedMembershipID: secret.id, expectedWorkID: explicit.id, allowsWork: allows
        )
        #expect(!blocked)
        #expect(secret.state == .new)

        gate.reveal(explicit)
        let applied = QueueSortNew.apply(.keep, session: &session, queue: queue, context: context, allowsWork: allows)
        #expect(applied)
        gate.clearReveals()
        let undo = QueueSortNew.undo(session: &session, queue: queue, context: context, isVisible: allows)
        guard case .hidden = undo else {
            Issue.record("A covered work's decision must stay pending.")
            return
        }
        #expect(secret.state == .inLine)
    }

    @Test func reorderKeepsCoveredSlotsAndRefusesAStalePreview() throws {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let context = try makeContext()
        let gate = PrivacyGate()
        let queue = ReadingQueue(name: "Queue")
        context.insert(queue)
        let a = work("First", rating: "General Audiences")
        let explicit = work("Secret", rating: "Explicit")
        let b = work("Last", rating: "Teen and Up Audiences")
        let all = [a, explicit, b]
        var memberships: [ReadingQueueMembership] = []
        for work in all {
            context.insert(work)
            memberships.append(ReadingQueueService.add(work, to: queue, in: context))
        }
        let covered = try #require(memberships.first { $0.work?.id == explicit.id })
        let oldSlot = covered.sortOrderInQueue
        let oldModified = covered.lastModifiedAt

        gate.reveal(explicit)
        let retained = [b.id, a.id, explicit.id]
        gate.clearReveals()
        #expect(LibraryWorkSwipePrivacy.reorderTargets(retained, in: all, candidates: all, gate: gate, hideMature: true) == nil)

        let order = try #require(LibraryWorkSwipePrivacy.reorderTargets(
            [b.id, a.id], in: all, candidates: all, gate: gate, hideMature: true
        ))
        ReadingQueueService.reorder(order, in: queue, context: context, preservingUnmovedSlots: true)
        #expect(ReadingQueueService.orderedMemberships(in: queue).compactMap { $0.work?.id } == [b.id, explicit.id, a.id])
        #expect(covered.sortOrderInQueue == oldSlot)
        #expect(covered.lastModifiedAt == oldModified)
    }

    @Test func downloadRechecksBeforeUsingTheFetchedFile() async throws {
        let context = try makeContext()
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        explicit.ao3WorkID = 42
        explicit.hasEPUB = false
        context.insert(explicit)
        try context.save()
        do {
            let restorePreference = allowRevealWithoutBiometrics()
            defer { restorePreference() }
            gate.reveal(explicit)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("unused download".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        var fetchStarted = false

        do {
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: explicit, in: context,
                downloadEPUB: { _ in
                    await Task.yield()
                    fetchStarted = true
                    gate.clearReveals()
                    return temp
                },
                allowsWork: { LibraryWorkSwipePrivacy.allowsRowActions(for: $0, gate: gate, hideMature: true) }
            )
            Issue.record("A relock must cancel the file write.")
        } catch is CancellationError {
            #expect(fetchStarted)
        }
        #expect(!explicit.hasEPUB)
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test func toastUndoCannotRunAfterRelock() {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        let center = ActionToastCenter(announce: { _ in })
        var undoCount = 0
        gate.reveal(explicit)
        center.showUndo(message: "Moved to Recently Deleted.", allowsUndo: {
            LibraryWorkSwipePrivacy.allowsRowActions(for: explicit, gate: gate, hideMature: true)
        }) {
            undoCount += 1
        }
        #expect(center.current != nil)
        gate.clearReveals()
        #expect(center.current == nil)
        center.performUndo()
        #expect(undoCount == 0)
        center.dismiss()
    }
}
