import Foundation
import Testing
@testable import Kudos

/// T-609: a covered work (blurred and not revealed, or hidden) is never in a
/// selection, Select All, a bulk or reorder target, or a Hide-mode header fact.
@MainActor
struct T609ConcealedBulkTests {
    private func work(_ title: String, rating: String) -> SavedWork {
        let work = SavedWork(title: title, author: "Author")
        work.rating = rating
        return work
    }

    @Test func selectionKeepsOnlyUncoveredWorks() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        let unrated = work("Unrated", rating: "Not Rated")
        let general = work("Safe", rating: "General Audiences")
        let all = [explicit, unrated, general]

        #expect(LibraryWorkSwipePrivacy.actionableWorks(all, gate: gate, hideMature: true).map(\.id) == [general.id])
        // Privacy off: nothing is covered, so everything is selectable.
        #expect(LibraryWorkSwipePrivacy.actionableWorks(all, gate: gate, hideMature: false).count == 3)
    }

    @Test func executionRecheckDropsAWorkCoveredAfterSelecting() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        let general = work("Safe", rating: "General Audiences")

        gate.toggleRevealAll()
        let selected = LibraryWorkSwipePrivacy.actionableWorks([explicit, general], gate: gate, hideMature: true)
        #expect(selected.count == 2)

        // Relock between selecting and acting: the action's own read drops it.
        gate.toggleRevealAll()
        let atExecution = LibraryWorkSwipePrivacy.actionableWorks(selected, gate: gate, hideMature: true)
        #expect(atExecution.map(\.id) == [general.id])
        // A single-work ask that was open is refused too, so it can be cleared.
        let pending = PendingLibraryDelete(work: explicit, twin: nil)
        #expect(LibraryWorkSwipePrivacy.confirmableDelete(pending, gate: gate, hideMature: true) == nil)
    }

    @Test func hideModeHeaderFactsLeaveOutTheHiddenWorkAndItsOfflineCopy() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        explicit.wordCount = 6_000
        let general = work("Safe", rating: "General Audiences")
        general.wordCount = 6_000
        let preserved: Set<UUID> = [explicit.id]

        func header(_ mode: MaturePrivacyMode) -> (works: [SavedWork], preservedIDs: Set<UUID>) {
            ReadingQueueFacts.headerPopulation(works: [explicit, general], preservedIDs: preserved) {
                !gate.isHidden($0, enabled: true, mode: mode)
            }
        }

        let hidden = header(.hide)
        #expect(hidden.works.map(\.id) == [general.id])
        #expect(hidden.preservedIDs.isEmpty)
        let line = ReadingQueueFacts.headerDetail(for: hidden.works, offlineCount: hidden.preservedIDs.count)
        #expect(line == ReadingQueueFacts.headerDetail(for: [general], offlineCount: 0))
        #expect(line.hasPrefix("1 work"))
        #expect(!line.contains("offline"))

        // Blur keeps the row on the page, so the header still counts it.
        let blurred = header(.obscure)
        #expect(blurred.works.count == 2)
        #expect(blurred.preservedIDs == preserved)
    }

    @Test func recentlyDeletedActsOnlyOnUncoveredEntries() {
        let gate = PrivacyGate()
        let explicit = work("Secret", rating: "Explicit")
        func entry(_ savedWork: SavedWork?) -> RecentlyDeletedEntry {
            RecentlyDeletedEntry(
                id: savedWork?.id ?? UUID(),
                kicker: "Work",
                noun: savedWork == nil ? "collection" : "work",
                title: savedWork?.title ?? "Shelf",
                detail: "",
                savedWork: savedWork,
                daysRemaining: 30,
                restore: { true },
                deletionMessage: { "" },
                deletePermanently: {}
            )
        }
        let covered = entry(explicit)
        let collection = entry(nil)

        let actionable = RecentlyDeletedView.actionableEntries([covered, collection], gate: gate, hideMature: true)
        #expect(actionable.map(\.id) == [collection.id])
        gate.toggleRevealAll()
        #expect(RecentlyDeletedView.actionableEntries([covered, collection], gate: gate, hideMature: true).count == 2)
    }
}
