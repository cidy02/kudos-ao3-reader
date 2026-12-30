import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// A shortcut from Home's sidebar opens a real Library page, once, on top of what Library had open.
@MainActor
struct LibraryShelfShortcutTests {
    private func path(_ pages: any Hashable...) -> NavigationPath {
        pages.reduce(into: NavigationPath()) { $0.append($1) }
    }

    @Test func eachShortcutOpensItsOwnPage() {
        let expected: [(HomeDrawerShortcut, any Hashable)] = [
            (.readingNow, LibrarySectionRoute(kind: .readingNow, originKicker: "Library")),
            (.wantToRead, LibrarySectionRoute(kind: .savedForLater, originKicker: "Library")),
            (.readingQueues, AllReadingQueuesDestination(initialQueueID: nil)),
            (.collections, AllCollectionsDestination())
        ]
        #expect(expected.map(\.0) == HomeDrawerShortcut.allCases)
        for (shortcut, page) in expected {
            let router = AppRouter()
            var stack = NavigationPath()
            router.openLibraryShelf(shortcut.shelf)
            #expect(router.selection == .library)
            router.consumeLibraryShelf(into: &stack)
            #expect(stack == path(page), "\(shortcut)")
            #expect(router.pendingLibraryShelf == nil)
        }
    }

    @Test func whatLibraryHadOpenStaysUnderneath() {
        let router = AppRouter()
        let earlier = path(RecentlyDeletedDestination(), ReadingInsightsDestination())
        var stack = earlier
        router.openLibraryShelf(.collections)
        router.consumeLibraryShelf(into: &stack)
        #expect(stack.count == 3)
        stack.removeLast()
        #expect(stack == earlier)
    }

    @Test func thePageOnTopIsNotAddedAgain() {
        let router = AppRouter()
        var stack = path(RecentlyDeletedDestination())
        for _ in 0..<3 {
            router.openLibraryShelf(.readingNow)
            router.consumeLibraryShelf(into: &stack)
        }
        #expect(stack.count == 2)
        router.openLibraryShelf(.wantToRead)
        router.consumeLibraryShelf(into: &stack)
        #expect(stack.count == 3)

        // The same list, opened by "See All" on Home, has another word above its title.
        var fromHome = path(LibrarySectionRoute(kind: .readingNow, originKicker: "Home"))
        router.openLibraryShelf(.readingNow)
        router.consumeLibraryShelf(into: &fromHome)
        #expect(fromHome.count == 1)
    }

    @Test func aShortcutNobodyCollectedIsForgottenOnAnotherTab() {
        let router = AppRouter()
        var stack = NavigationPath()
        router.openLibraryShelf(.collections)
        router.selection = .browse
        #expect(router.pendingLibraryShelf == nil)
        router.selection = .library
        router.consumeLibraryShelf(into: &stack)
        #expect(stack.isEmpty)
    }

    @Test func deepLinksAreLeftAsTheyWere() {
        let router = AppRouter()
        router.showLibrarySection(.finished, from: "Home")
        #expect(router.pendingLibrarySection == .finished)
        #expect(router.pendingLibrarySectionOrigin == "Home")
        #expect(router.pendingLibraryShelf == nil)
    }

    @Test func homeIsAtRestOnlyOnItsOwnFirstPage() {
        let router = AppRouter()
        #expect(router.isHomeAtRest)
        router.isHomeReadyForAccountInspector = false
        #expect(!router.isHomeAtRest)
        router.isHomeReadyForAccountInspector = true
        router.isPresentingAccount = true
        #expect(!router.isHomeAtRest)
        router.isPresentingAccount = false
        router.isPresentingLinkedWork = true
        #expect(!router.isHomeAtRest)
        router.isPresentingLinkedWork = false
        router.isPresentingWebBrowser = true
        #expect(!router.isHomeAtRest)
        router.isPresentingWebBrowser = false
        #expect(router.isHomeAtRest)
        router.selection = .library
        #expect(!router.isHomeAtRest)
    }

    // MARK: A card and its page

    @Test func aWorkOnTwoShelvesHasTwoCards() {
        let work = SavedWork(title: "Salt Road", author: "Wren")
        let key = work.zoomKey
        #expect(key.on(nil) == key)
        #expect(key.on(.library(.readingNow)) != key)
        #expect(key.on(.library(.readingNow)) != key.on(.library(.downloaded)))
        #expect(key.on(.homeResume) != key.on(.homeReadingNow))
        #expect(key.on(.library(.downloaded)) == work.zoomKey.on(.library(.downloaded)))
        // The page is told which card it came from, and still opens the same thing.
        let route = LocalWorkDestination.reader(work).from(.library(.downloaded))
        #expect(route.shelf == .library(.downloaded))
        #expect(route.destination == .reader(work))
        #expect(route != LocalWorkDestination.reader(work).from(.library(.readingNow)))
    }

    @Test func aCollectionOnThePageAndInTheIndexHasTwoCards() {
        let collection = WorkCollection(name: "Harbour nights")
        let other = WorkCollection(name: "Harbour nights")
        let visit = UUID()
        let shelf = CollectionCardRoute(collection: collection, place: .libraryShelf)
        let index = CollectionCardRoute(collection: collection, place: .collectionsIndex(page: visit))
        #expect(shelf.zoomKey != index.zoomKey)
        #expect(index.zoomKey == CollectionCardRoute(collection: collection, place: .collectionsIndex(page: visit)).zoomKey)
        // The index a second time in the same stack.
        #expect(index.zoomKey != CollectionCardRoute(collection: collection, place: .collectionsIndex(page: UUID())).zoomKey)
        // Two collections with one name.
        #expect(shelf.zoomKey != CollectionCardRoute(collection: other, place: .libraryShelf).zoomKey)
    }

    #if os(iOS)
    // MARK: The real Library

    /// The app's own Library page, in a window, answering the router.
    @Test func libraryPushesTheRealPagesAndKeepsItsStack() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        // Chosen before Library was ever opened.
        fixture.router.openLibraryShelf(.collections)
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: LibraryView())), size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }

        #expect(try await depth(of: host, becomes: 2))
        #expect(fixture.router.pendingLibraryShelf == nil)
        fixture.router.openLibraryShelf(.collections)
        #expect(try await depth(of: host, becomes: 2, andStays: true))
        fixture.router.openLibraryShelf(.queues)
        #expect(try await depth(of: host, becomes: 3))
        fixture.router.openLibraryShelf(.wantToRead)
        #expect(try await depth(of: host, becomes: 4))
        fixture.router.openLibraryShelf(.readingNow)
        #expect(try await depth(of: host, becomes: 5))
        // A deep link still starts Library's stack over.
        fixture.router.showLibrarySection(.finished)
        #expect(try await depth(of: host, becomes: 2))
    }

    private func depth(of host: SweepWindow, becomes expected: Int, andStays stays: Bool = false) async throws -> Bool {
        if stays { try await Task.sleep(for: .milliseconds(600)) }
        for _ in 0..<200 {
            if navigation(in: host.window.rootViewController)?.viewControllers.count == expected { return true }
            if stays { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func navigation(in controller: UIViewController?) -> UINavigationController? {
        guard let controller else { return nil }
        if let found = controller as? UINavigationController { return found }
        return controller.children.lazy.compactMap { navigation(in: $0) }.first
    }
    #endif
}
