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

    @Test func aCoveredWorkKeepsItsNumberInLineAndAHiddenOneHasNone() {
        let gate = PrivacyGate()
        let first = work("First", rating: "General Audiences")
        let covered = work("Covered", rating: "Explicit")
        let second = work("Second", rating: "Teen And Up Audiences")
        let ordered = [first, covered, second].map { ReadingQueueMembership(queue: nil, work: $0) }
        let blurred = ReadingQueueFacts.pageMemberships(ordered, gate: gate, hideMature: true, mode: .obscure)
        #expect(ReadingQueueFacts.linePositions(blurred) == [first.id: 1, covered.id: 2, second.id: 3])
        let hidden = ReadingQueueFacts.pageMemberships(ordered, gate: gate, hideMature: true, mode: .hide)
        #expect(ReadingQueueFacts.linePositions(hidden) == [first.id: 1, second.id: 2])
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

    @Test(arguments: [MaturePrivacyMode.obscure, .hide])
    func queueFactsExcludeCoveredWorksAndTheirOfflineCopiesFromProgress(_ mode: MaturePrivacyMode) {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        explicit.wordCount = 6_000
        let general = work("Safe", rating: "General Audiences")
        general.wordCount = 6_000

        let facts = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [explicit.id], gate: gate, hideMature: true, mode: mode
        )
        #expect(facts.population.uncovered.map(\.id) == [general.id])
        #expect(facts.population.showsReadingTime == (mode == .hide))
        #expect(facts.preservedIDs.isEmpty)
        let line = facts.population.headerDetail(offlineCount: facts.preservedIDs.count)
        let expected = mode == .hide ? ReadingQueueFacts.headerDetail(for: [general], offlineCount: 0) : "2 works"
        #expect(line == expected)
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
        ReadingQueueService.reorderInLine(retained, in: queue, context: context, gate: gate, hideMature: true)
        #expect(ReadingQueueService.orderedMemberships(in: queue).compactMap { $0.work?.id } == all.map(\.id))

        let saved = ReadingQueueService.reorderInLine(
            [b.id, a.id], in: queue, context: context, gate: gate, hideMature: true
        )
        #expect(saved)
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

    @Test func inLineReorderRenumbersTiedSlotsWithPrivacyOff() throws {
        let context = try makeContext()
        context.autosaveEnabled = true
        let queue = ReadingQueue(name: "Merged queue")
        let newest = work("Newest", rating: "General Audiences")
        let oldest = work("Oldest", rating: "Explicit")
        context.insert(queue)
        context.insert(newest)
        context.insert(oldest)
        let first = ReadingQueueService.add(newest, to: queue, in: context)
        let second = ReadingQueueService.add(oldest, to: queue, in: context)
        first.sortOrderInQueue = 4
        second.sortOrderInQueue = 4
        first.queuedAt = Date(timeIntervalSince1970: 200)
        second.queuedAt = Date(timeIntervalSince1970: 100)
        try context.save()
        try #require(ReadingQueueService.orderedMemberships(in: queue).map(\.id) == [first.id, second.id])

        // The first implementation passed this slot-preserving policy even
        // with privacy off. The timestamps make the proposed move unrepresentable
        // without renumbering, so it deterministically refused the write.
        let requested = [oldest.id, newest.id]
        let legacyResult = ReadingQueueService.reorder(requested, in: queue, context: context, preservingUnmovedSlots: true)
        #expect(!legacyResult)
        #expect(first.sortOrderInQueue == second.sortOrderInQueue)

        let saved = ReadingQueueService.reorderInLine(requested, in: queue, context: context, gate: PrivacyGate(),
                                                    hideMature: false)
        #expect(saved)
        let readback = ModelContext(context.container)
        let queueID = queue.id
        let persisted = try readback.fetch(FetchDescriptor<ReadingQueue>(predicate: #Predicate { $0.id == queueID }))
        let storedQueue = try #require(persisted.first)
        let stored = ReadingQueueService.orderedMemberships(in: storedQueue)
        #expect(stored.compactMap { $0.work?.id } == requested)
        #expect(stored.map(\.sortOrderInQueue) == [0, 1])
    }

    @Test func hideModeQueueEmptyStatePositionsAndReorderUseTheShownPopulation() {
        let gate = PrivacyGate()
        let first = work("First", rating: "General Audiences")
        let hidden = work("Hidden", rating: "Explicit")
        let second = work("Second", rating: "Teen And Up Audiences")
        let ordered = [first, hidden, second].map { ReadingQueueMembership(queue: nil, work: $0) }
        let empty = ReadingQueueFacts.pageMemberships([], gate: gate, hideMature: true, mode: .hide)
        let hiddenOnly = ReadingQueueFacts.pageMemberships(
            ordered.filter { $0.work?.id == hidden.id }, gate: gate, hideMature: true, mode: .hide
        )
        #expect(empty.isEmpty && hiddenOnly.isEmpty)
        let hiddenLine = ReadingQueueFacts.actionableInLine(hiddenOnly, gate: gate, hideMature: true)
        #expect(!ReadingQueueFacts.reorderMenu(inLineCount: hiddenLine.count, isNarrowed: false).isEnabled)

        let shown = ReadingQueueFacts.pageMemberships(ordered, gate: gate, hideMature: true, mode: .hide)
        let inLine = ReadingQueueFacts.actionableInLine(shown, gate: gate, hideMature: true)
        #expect(ReadingQueueFacts.inLinePositions(inLine) == [first.id: 1, second.id: 2])
        let menu = ReadingQueueFacts.reorderMenu(inLineCount: inLine.count, isNarrowed: false)
        #expect(menu.title == "Reorder")
        #expect(menu.isEnabled)
    }

    @Test func collectionSelectAllAndRetainedRemovalLeaveCoveredMembershipIntact() throws {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let context = try makeContext()
        let gate = PrivacyGate()
        let collection = WorkCollection(name: "Shelf")
        let covered = work("Secret", rating: "Explicit")
        let general = work("Safe", rating: "General Audiences")
        let works = [covered, general]
        context.insert(collection)
        context.insert(covered)
        context.insert(general)
        CollectionWorkPicker.add(works, to: collection, in: context)
        try context.save()

        #expect(CollectionWorkPicker.selectAllIDs(works, gate: gate, hideMature: true) == [general.id])
        gate.reveal(covered)
        let asked = CollectionWorkPicker.selectAllIDs(works, gate: gate, hideMature: true)
        #expect(asked == Set(works.map(\.id)))
        let retainedTargets = works.filter { asked.contains($0.id) }

        gate.clearReveals()
        CollectionWorkPicker.remove(retainedTargets, from: collection, in: context, gate: gate, hideMature: true)
        #expect(covered.collections.map(\.id) == [collection.id])
        #expect(general.collections.isEmpty)
        let tombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstones.filter { $0.recordType == .workCollectionMembership }.map(\.recordID) == [
            SyncTombstone.collectionMembershipID(collectionID: collection.id, workID: general.id)
        ])
    }

    @Test func retainedOriginalFileExportCannotStageOrNameItsFileAfterRelock() throws {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let gate = PrivacyGate()
        let covered = work("Secret", rating: "Explicit")
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = Data("Preserved original".utf8)
        try original.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let retained = RecentlyDeletedEntry(
            id: covered.id, kicker: "Work", noun: "work", title: covered.title, detail: "",
            savedWork: covered, daysRemaining: 30, restore: { true }, deletionMessage: { "" },
            deletePermanently: {}, originalFile: (source, "Secret original.txt")
        )
        gate.reveal(covered)
        let staged = try #require(RecentlyDeletedView.prepareOriginalExport(for: retained, gate: gate, hideMature: true))
        defer { staged.cleanUp() }
        let stagedBytes = try Data(contentsOf: staged.url)
        #expect(stagedBytes == original)

        gate.clearReveals()
        #expect(RecentlyDeletedView.originalFile(for: retained, gate: gate, hideMature: true) == nil)
        let afterRelock = RecentlyDeletedView.prepareOriginalExport(for: retained, gate: gate, hideMature: true)
        defer { afterRelock?.cleanUp() }
        #expect(afterRelock == nil)
    }

    @Test func abandonedActionIsAbsentAndItsRetainedWriteRefusedWhileCovered() throws {
        let restorePreference = allowRevealWithoutBiometrics()
        defer { restorePreference() }
        let context = try makeContext()
        let gate = PrivacyGate()
        let covered = work("Abandoned", rating: "Explicit")
        covered.hasEPUB = true
        covered.chapters = "10/10"
        covered.lastSpineIndex = 3
        covered.lastReadDate = Date().addingTimeInterval(-ReadingLogService.defaultAbandonedThreshold - 86_400)
        context.insert(covered)
        try context.save()
        try #require(ReadingLogService.isAbandoned(work: covered))
        #expect(!MoveBackToInProgressButton.canMoveBack(covered, gate: gate, hideMature: true))
        gate.reveal(covered)
        #expect(MoveBackToInProgressButton.canMoveBack(covered, gate: gate, hideMature: true))

        gate.clearReveals()
        MoveBackToInProgressButton.moveBack(covered, in: context, gate: gate, hideMature: true)
        #expect(!covered.keepInProgressOverride)
        gate.reveal(covered)
        MoveBackToInProgressButton.moveBack(covered, in: context, gate: gate, hideMature: true)
        #expect(covered.keepInProgressOverride)
    }

    @Test func bulkMoveIncludesExistingDestinationMembersAndNeverMovesToTheSource() throws {
        let context = try makeContext()
        let source = ReadingQueue(name: "Source")
        let destination = ReadingQueue(name: "Destination")
        let shared = work("Already there", rating: "General Audiences")
        let new = work("Joining", rating: "General Audiences")
        context.insert(source)
        context.insert(destination)
        context.insert(shared)
        context.insert(new)
        _ = ReadingQueueService.add(shared, to: source, in: context)
        _ = ReadingQueueService.add(new, to: source, in: context)
        let destinationMembership = ReadingQueueService.add(shared, to: destination, in: context)

        let sameQueue = ReadingQueueService.prepareBulkMove(
            [shared, new], to: source, excluding: source.id, state: .new, origin: nil, in: context
        )
        #expect(sameQueue.moved.isEmpty)
        let allAlreadyThere = ReadingQueueService.prepareBulkMove(
            [shared], to: destination, excluding: source.id, state: .new, origin: nil, in: context
        )
        #expect(allAlreadyThere.moved.map(\.id) == [shared.id])
        #expect(allAlreadyThere.added.isEmpty)

        let mixed = ReadingQueueService.prepareBulkMove(
            [shared, new], to: destination, excluding: source.id, state: .new, origin: nil, in: context
        )
        #expect(mixed.moved.map(\.id) == [shared.id, new.id])
        #expect(mixed.added.map(\.id) == [new.id])
        ReadingQueueService.removeFromQueue(mixed.moved, from: source, in: context)
        #expect(ReadingQueueService.orderedMemberships(in: source).isEmpty)
        let memberships = ReadingQueueService.orderedMemberships(in: destination)
        #expect(memberships.compactMap { $0.work?.id } == [shared.id, new.id])
        #expect(memberships.first?.id == destinationMembership.id)
    }

    @Test func historyTracksCoveredPlaceholdersOnlyInTheirOwnPeriodWithoutCountingThem() throws {
        let context = try makeContext()
        let general = work("Uncovered", rating: "General Audiences")
        let within = work("Hidden this week", rating: "Explicit")
        let earlier = work("Hidden last week", rating: "Explicit")
        context.insert(general)
        context.insert(within)
        context.insert(earlier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let reference = Date(timeIntervalSince1970: 1_800_000_000)
        let period = ReadingHistoryTimeline.interval(for: .week, containing: reference, calendar: calendar)
        // Reading days turn at 4:00: 5:00 is this week's, 1:00 still last week's.
        let start = period.start.addingTimeInterval(5 * 3600)
        let priorStart = period.start.addingTimeInterval(3600)
        context.insert(ReadingSession(workID: within.id, startedAt: start, endedAt: start + 120, durationSeconds: 120))
        context.insert(ReadingSession(workID: earlier.id, startedAt: priorStart, endedAt: priorStart + 180,
                                      durationSeconds: 180))
        context.insert(ReadingSession(workID: general.id, startedAt: start, endedAt: start + 60, durationSeconds: 60))
        try context.save()

        let timeline = try ReadingHistoryTimeline.make(
            scope: .week, containing: reference, works: [general], coveredWorkIDs: [within.id, earlier.id],
            in: context, now: reference, calendar: calendar
        )
        #expect(timeline.coveredWorkIDs == [within.id])
        #expect(timeline.days.flatMap(\.sittings).map(\.workID) == [general.id])
        #expect(timeline.totalSeconds == 60)
    }

    @Test func homeQueueDistinguishesBlurPlaceholdersFromAnEmptyQueue() {
        let gate = PrivacyGate()
        let covered = work("Secret", rating: "Explicit")
        func label(_ kind: ReadingQueueKind, _ works: [SavedWork], mode: MaturePrivacyMode) -> String {
            ReadingQueueFacts.noVisibleWorksLabel(kind: kind, works: works, gate: gate, hideMature: true, mode: mode)
        }
        #expect(label(.custom, [covered], mode: .obscure) == "Hidden works")
        #expect(label(.smart, [covered], mode: .obscure) == "Hidden works")
        #expect(label(.custom, [covered], mode: .hide) == label(.custom, [], mode: .hide))
        #expect(label(.smart, [covered], mode: .hide) == label(.smart, [], mode: .hide))
    }
}
