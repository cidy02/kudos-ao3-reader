import SwiftUI

/// Where a card stands, on a page that can show the same work or collection twice.
///
/// The zoom matches a card with its page by id alone. With one id for a work on Reading Now and again
/// on Downloaded, the system picks either card, and a page could grow out of the wrong one. The shelf
/// is part of the id there, and the route carries it to the page.
enum WorkZoomShelf: Hashable {
    /// Home's Resume card and the covers after it: one list, where a work read last moves to the front.
    /// The page then closes into the Resume card.
    case homeReading
    case homeCollection(UUID)
    case library(LibraryShelfID)
    /// One visit to a pushed grid. The same grid can be further down the same stack.
    case page(UUID)
}

extension SavedWork {
    /// The work's card on one shelf, or its ordinary key without a shelf. A shelf holds works kept here,
    /// and so does the page it opens: their own ids also tell two kept copies of one AO3 work apart.
    func zoomKey(on shelf: WorkZoomShelf?) -> WorkZoomKey {
        shelf.map { .onShelf($0, id) } ?? zoomKey
    }
}

/// A work opened from a card that stands on a named shelf, by a tap or from the card's menu. A row or
/// a link elsewhere pushes the plain `LocalWorkDestination`.
struct ShelfWorkRoute: Hashable {
    let destination: LocalWorkDestination
    let shelf: WorkZoomShelf
}

/// A link in the menu of a work's card. It opens the page out of the card the menu belongs to.
struct WorkCardMenuLink: View {
    let title: String
    let systemImage: String
    let destination: LocalWorkDestination
    let shelf: WorkZoomShelf?

    var body: some View {
        if let shelf {
            NavigationLink(value: destination.from(shelf)) { Label(title, systemImage: systemImage) }
        } else {
            NavigationLink(value: destination) { Label(title, systemImage: systemImage) }
        }
    }
}

extension LocalWorkDestination {
    func from(_ shelf: WorkZoomShelf) -> ShelfWorkRoute { ShelfWorkRoute(destination: self, shelf: shelf) }
}

extension EnvironmentValues {
    /// Set around a card. `WorkCoverCard` puts it in its zoom id. A card's menu gets the shelf as a value
    /// (`localWorkContextMenu(shelf:)`), and this must not reach it: the menu's sheets would inherit it, and
    /// their own stacks do not know a `ShelfWorkRoute`.
    @Entry var workZoomShelf: WorkZoomShelf? = nil
}
