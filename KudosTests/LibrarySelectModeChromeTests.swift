import Foundation
import SwiftUI
import Testing
@testable import Kudos

/// Select-mode chrome contracts on library screens (boards 08, 09 / FID53):
/// 1. No bottom toolbar in select mode on either screen.
/// 2. Header controls match the boards: Select All leading, solid accent Done trailing.
/// 3. All bulk actions remain reachable:
///    - Recently Deleted: Restore (Undo) and Delete Permanently in top-bar Menu.
///    - Shelf list: shared WorkBulkActionBar inside top-bar ellipsis Menu.
@MainActor
struct LibrarySelectModeChromeTests {
    @Test func recentlyDeletedSelectModeUsesNoBottomBar() {
        #expect(RecentlyDeletedView.usesBottomBarInSelectMode == false)
    }

    @Test func recentlyDeletedSelectModeKeepsAllActionsReachable() {
        let actions = RecentlyDeletedView.selectModeActions()
        #expect(actions.contains(.selectAll))
        #expect(actions.contains(.restore))
        #expect(actions.contains(.deletePermanently))
        #expect(actions.contains(.done))

        // Explicitly assert Undo and Delete per FID53 rules:
        #expect(actions.contains(.restore), "Restore (Undo) must be reachable")
        #expect(actions.contains(.deletePermanently), "Delete Permanently must be reachable")
    }

    @Test func librarySectionListSelectModeUsesNoBottomBar() {
        #expect(LibrarySectionListView.usesBottomBarInSelectMode == false)
    }

    @Test func librarySectionListSelectModeReachesSharedWorkBulkActionBar() {
        #expect(LibrarySectionListView.usesBottomBarInSelectMode == false)
        let bar = WorkBulkActionBar(selectedWorks: [], onDeleted: {}, onDone: {})
        let reflected = String(reflecting: type(of: bar.body))
        #expect(reflected.contains("Menu"))
        #expect(reflected.contains("Button"))
    }

    #if os(iOS)
    @Test func localSelectModeMenuUsesTheSharedBulkBar() {
        let work = SavedWork(title: "Visible", author: "Public author")
        let bar = LocalSelectModeActions.bulkBar(
            selectedWorks: [work],
            onExit: {},
            onExportEPUB: {}
        )
        #expect(bar.selectedWorks.map(\.id) == [work.id])

        let actions = LocalSelectModeActions(
            selectedWorks: [work],
            allSelected: false,
            canSelect: true,
            tint: .red,
            onSelectAll: {},
            onExit: {},
            onExportEPUB: {}
        )
        let reflected = String(reflecting: type(of: actions.body))
        #expect(reflected.contains("WorkBulkActionBar"))
        #expect(reflected.contains("Menu"))
    }
    #endif

    @Test func shelfSelectionCountsDropCoveredWorksFromTheSameSelection() {
        let general = SavedWork(title: "General", author: "Author")
        general.rating = "General Audiences"
        let explicit = SavedWork(title: "Explicit", author: "Author")
        explicit.rating = "Explicit"
        let sparse = SavedWork(title: "Sparse AO3 work", author: "Author")
        sparse.ao3WorkID = 1234
        let unselected = SavedWork(title: "Unselected local EPUB", author: "Author")
        let visibleItems = [general, explicit, sparse, unselected]
        let selectedIDs: Set<UUID> = [general.id, explicit.id, sparse.id]
        let gate = PrivacyGate()

        let before = LibraryWorkSwipePrivacy.actionableWorks(
            visibleItems, selectedIDs: selectedIDs, gate: gate, hideMature: false
        )
        let selected = LibraryWorkSwipePrivacy.actionableWorks(
            visibleItems, selectedIDs: selectedIDs, gate: gate, hideMature: true
        )
        let selectable = LibraryWorkSwipePrivacy.actionableWorks(visibleItems, gate: gate, hideMature: true)

        #expect(before.count == 3)
        #expect(selected.map(\.id) == [general.id])
        #expect(WorkSelectionTitle.text(selectedCount: selected.count) == "1 Selected")
        #expect(LibraryShelfHeaderCopy.tallyLine(
            visibleCount: selectable.count,
            totalCount: visibleItems.count,
            orderDescription: "",
            arrangement: .list,
            hasActiveFilters: false,
            isSelecting: true,
            selectedCount: selected.count
        ) == "1 of 2 selected")
    }
}
