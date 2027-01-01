import SwiftUI

/// A collection opened from one of its cards. The page grows out of that card and closes into it.
///
/// Everything else (Home's "See All", Search, a launch route) pushes the plain `WorkCollection`, which
/// has no card on screen and keeps the ordinary push.
struct CollectionCardRoute: Hashable {
    /// The Library page stays underneath the index, so one collection can be on both at once, and a
    /// shortcut can open the index a second time further up the same stack.
    enum Place: Hashable {
        /// Its card or its ledger row: one section, whichever way it is drawn when the page closes.
        case libraryShelf
        case collectionsIndex(page: UUID)
    }

    struct ZoomKey: Hashable {
        let id: UUID
        let place: Place
    }

    let collection: WorkCollection
    let place: Place

    var zoomKey: ZoomKey { ZoomKey(id: collection.id, place: place) }
}

private struct CollectionZoomSource: ViewModifier {
    @Environment(\.workCardTransitionNamespace) private var namespace
    let route: CollectionCardRoute

    func body(content: Content) -> some View {
        content.workCardZoomSource(route.zoomKey, in: namespace)
    }
}

private struct CollectionCardPage: View {
    @Environment(\.workCardTransitionNamespace) private var namespace
    let route: CollectionCardRoute

    var body: some View {
        CollectionDetailView(collection: route.collection)
            .workCardZoomDestination(route.zoomKey, in: namespace)
    }
}

private struct ShelfWorkPage: View {
    let route: ShelfWorkRoute

    var body: some View {
        LocalWorkDestinationView(destination: route.destination, zoomShelf: route.shelf)
    }
}

extension View {
    /// Marks a card as what `route`'s page grows out of.
    func collectionZoomSource(_ route: CollectionCardRoute) -> some View {
        modifier(CollectionZoomSource(route: route))
    }

    /// The pages Library's own cards open: a collection's and a work's. What Fits stands in the queues.
    func libraryCardDestinations() -> some View {
        navigationDestination(for: CollectionCardRoute.self) { CollectionCardPage(route: $0) }
            .navigationDestination(for: ShelfWorkRoute.self) { ShelfWorkPage(route: $0) }
            .whatFitsDestination()
    }
}
