import SwiftUI

/// The removal a Library shelf row swipes to, so its hold menu offers it under the
/// same name (task 9).
extension ScopedRemoval {
    static func libraryShelfTitle(fromHistory: Bool) -> String {
        fromHistory ? "Remove from History" : "Remove from Queues"
    }

    /// Nil where the row's removal is the star or Delete, which the menu already has.
    static func libraryShelf(
        _ work: SavedWork,
        kind: LibrarySectionKind,
        isFavoritesList: Bool,
        ask: @escaping (PendingLibraryRemoval) -> Void
    ) -> ScopedRemoval? {
        let fromHistory = kind == .history
        guard !isFavoritesList, fromHistory || work.isQueueOnlyWork else { return nil }
        return ScopedRemoval(title: libraryShelfTitle(fromHistory: fromHistory)) {
            ask(PendingLibraryRemoval(work: work, fromHistory: fromHistory))
        }
    }
}
