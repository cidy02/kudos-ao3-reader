import SwiftUI

/// Where a card stands, on a page that can show the same work or collection twice.
///
/// The zoom matches a card with its page by id alone. With one id for a work on Reading Now and again
/// on Downloaded, the system picks either card, and a page could grow out of the wrong one. The shelf
/// is part of the id there, and the route carries it to the page.
enum WorkZoomShelf: Hashable {
    case homeResume
    case homeReadingNow
    case homeCollection(UUID)
    case library(LibraryShelfID)
    /// One visit to a pushed grid. The same grid can be further down the same stack.
    case page(UUID)
}

extension WorkZoomKey {
    /// The same work, on one shelf. Unchanged without a shelf.
    func on(_ shelf: WorkZoomShelf?) -> WorkZoomKey {
        shelf.map { .onShelf($0, self) } ?? self
    }
}

/// A work opened from a card that stands on a named shelf. A row, a link or a menu pushes the plain
/// `LocalWorkDestination`, which matches no such card.
struct ShelfWorkRoute: Hashable {
    let destination: LocalWorkDestination
    let shelf: WorkZoomShelf
}

extension LocalWorkDestination {
    func from(_ shelf: WorkZoomShelf) -> ShelfWorkRoute { ShelfWorkRoute(destination: self, shelf: shelf) }
}

extension EnvironmentValues {
    /// Set around the cards of one shelf. `WorkCoverCard` puts it in its zoom id.
    @Entry var workZoomShelf: WorkZoomShelf? = nil
}
