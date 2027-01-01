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
        for time in 0..<3 {
            router.openLibraryShelf(.readingNow)
            #expect(router.consumeLibraryShelf(into: &stack) == (time == 0))
        }
        #expect(stack.count == 2)

        // The same list, opened by "See All" on Home, has another word above its title.
        var fromHome = path(LibrarySectionRoute(kind: .readingNow, originKicker: "Home"))
        router.openLibraryShelf(.readingNow)
        router.consumeLibraryShelf(into: &fromHome)
        #expect(fromHome.count == 1)
    }

    /// A shortcut a day must not become a pile of pages to go back through.
    @Test func aShortcutTakesThePlaceOfTheOneBefore() {
        let router = AppRouter()
        let earlier = path(RecentlyDeletedDestination())
        var stack = earlier
        for shelf in [LibraryShelfID.readingNow, .wantToRead, .queues, .collections, .readingNow] {
            router.openLibraryShelf(shelf)
            #expect(router.consumeLibraryShelf(into: &stack))
            var expected = earlier
            expected.append(LibraryShelfDestination.destination(for: shelf))
            #expect(stack == expected, "\(shelf)")
        }

        // Something was opened from it: both stay.
        stack.append(ReadingInsightsDestination())
        let underneath = stack
        router.openLibraryShelf(.collections)
        router.consumeLibraryShelf(into: &stack)
        #expect(stack.count == 4)
        stack.removeLast()
        #expect(stack == underneath)
    }

    /// What Fits is opened from the queues. The shortcut for the queues leads to them, and not to it.
    @Test func whatFitsIsNotTakenForTheQueuesUnderIt() {
        let router = AppRouter()
        var stack = NavigationPath()
        router.openLibraryShelf(.queues)
        router.consumeLibraryShelf(into: &stack)
        stack.append(WhatFitsDestination())
        router.libraryPathChanged(to: stack.count)
        let opened = stack
        router.openLibraryShelf(.queues)
        #expect(router.consumeLibraryShelf(into: &stack))
        #expect(stack.count == 3)
        stack.removeLast()
        #expect(stack == opened)
    }

    /// A section that the reader opened in Library is their own, and stays.
    @Test func aShortcutLeavesTheReadersOwnPageAlone() {
        let section = LibrarySectionRoute(kind: .readingNow, originKicker: "Library")
        let router = AppRouter()
        var own = path(section)
        router.openLibraryShelf(.wantToRead)
        router.consumeLibraryShelf(into: &own)
        #expect(own.count == 2)

        // Back past the shortcut's page, and the same section again from its "See All", at the same depth.
        own = NavigationPath()
        router.libraryPathChanged(to: own.count)
        router.openLibraryShelf(.wantToRead)
        router.consumeLibraryShelf(into: &own)
        own.removeLast()
        router.libraryPathChanged(to: own.count)
        own.append(section)
        router.libraryPathChanged(to: own.count)
        router.openLibraryShelf(.wantToRead)
        router.consumeLibraryShelf(into: &own)
        #expect(own == path(section, LibraryShelfDestination.destination(for: .wantToRead)))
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
        router.isPresentingLinkedWorkLogin = true
        #expect(!router.isHomeAtRest)
        router.isPresentingLinkedWorkLogin = false
        router.panel = .libraryFilters
        #expect(!router.isHomeAtRest)
        router.panel = .none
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
        #expect(work.zoomKey(on: nil) == key)
        #expect(work.zoomKey(on: .library(.readingNow)) != key)
        #expect(work.zoomKey(on: .library(.readingNow)) != work.zoomKey(on: .library(.downloaded)))
        #expect(work.zoomKey(on: .homeReading) != work.zoomKey(on: .homeCollection(UUID())))
        #expect(work.zoomKey(on: .library(.downloaded)) == work.zoomKey(on: .library(.downloaded)))
        // Two kept copies of one AO3 work, side by side.
        let copies = [SavedWork(title: "Salt Road", author: "Wren"), SavedWork(title: "Salt Road", author: "Wren")]
        copies.forEach { $0.ao3WorkID = 4242 }
        #expect(copies[0].zoomKey == copies[1].zoomKey)
        #expect(copies[0].zoomKey(on: .library(.downloaded)) != copies[1].zoomKey(on: .library(.downloaded)))
        // The page is told which card it came from, and still opens the same thing.
        let route = LocalWorkDestination.reader(work).from(.library(.downloaded))
        #expect(route.shelf == .library(.downloaded))
        #expect(route.destination == .reader(work))
        #expect(route != LocalWorkDestination.reader(work).from(.library(.readingNow)))
        // And it asks for that card.
        let page = LocalWorkDestinationView(destination: route.destination, zoomShelf: route.shelf)
        #expect(page.zoomKey == work.zoomKey(on: .library(.downloaded)))
        #expect(LocalWorkDestinationView(destination: route.destination).zoomKey == key)
    }

    @Test func aCollectionOnThePageAndInTheIndexHasTwoCards() {
        let collection = WorkCollection(name: "Harbour nights")
        let other = WorkCollection(name: "Harbour nights")
        let visit = UUID()
        let shelf = CollectionCardRoute(collection: collection, place: .libraryShelf)
        let index = CollectionCardRoute(collection: collection, place: .collectionsIndex(page: visit))
        #expect(shelf.zoomKey != index.zoomKey)
        let sameVisit = CollectionCardRoute(collection: collection, place: .collectionsIndex(page: visit))
        #expect(index.zoomKey == sameVisit.zoomKey)
        // The index a second time in the same stack.
        let nextVisit = CollectionCardRoute(collection: collection, place: .collectionsIndex(page: UUID()))
        #expect(index.zoomKey != nextVisit.zoomKey)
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
        // A collection is opened from it, so the index stays, and the next shortcut lies on top.
        let name = fixture.collection.name
        _ = try await host.read(until: name, attempts: 40)
        let tapped = try await host.activate(name, matchSubstring: true)
        try #require(tapped)
        #expect(try await depth(of: host, becomes: 3))
        fixture.router.openLibraryShelf(.wantToRead)
        #expect(try await depth(of: host, becomes: 4))
        // The one after that takes its place, and it is really the other page.
        for (shelf, title) in [(LibraryShelfID.readingNow, "Reading Now"), (.wantToRead, "Want to Read")] {
            fixture.router.openLibraryShelf(shelf)
            #expect(try await depth(of: host, becomes: 4, andStays: true))
            let page = try await host.read(until: title, attempts: 40)
            #expect(page.contains(title), "\(shelf): \(page.accessibility.sorted())")
        }
        // A deep link still starts Library's stack over.
        fixture.router.showLibrarySection(.finished)
        #expect(try await depth(of: host, becomes: 2))
    }

    /// As in the app: Library's tab is off screen whenever a shortcut is chosen.
    private struct TwoTabs: View {
        @Bindable var router: AppRouter

        var body: some View {
            TabView(selection: $router.selection) {
                Tab("Home", systemImage: "house", value: AppTab.home) { Text("The page before") }
                Tab("Library", systemImage: "books.vertical", value: AppTab.library) { LibraryView() }
            }
        }
    }

    @Test func aShortcutTakesTheOthersPlaceWhileLibraryIsOffScreen() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        fixture.router.selection = .home
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: TwoTabs(router: fixture.router))), size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        func choose(_ shelf: LibraryShelfID, showing title: String, depth expected: Int) async throws {
            fixture.router.selection = .home
            let home = try await host.read(until: "The page before", attempts: 40)
            #expect(home.contains("The page before"))
            fixture.router.openLibraryShelf(shelf)
            #expect(try await depth(of: host, becomes: expected), "\(shelf)")
            let page = try await host.read(until: title, attempts: 40)
            #expect(page.contains(title), "\(shelf): \(page.accessibility.sorted())")
        }
        try await choose(.wantToRead, showing: "Want to Read", depth: 2)
        try await choose(.readingNow, showing: "Reading Now", depth: 2)
        try await choose(.queues, showing: "Search queues", depth: 2)

        // A page opened from the queues keeps them, and the same shortcut leads to the queues, not to it.
        let tapped = try await host.activate("What Fits", matchSubstring: true)
        try #require(tapped, "The row leads nowhere")
        #expect(try await depth(of: host, becomes: 3))
        try await choose(.queues, showing: "Search queues", depth: 4)
        // The queues are in the stack twice now, and the row opens from the upper page as well.
        let tappedAbove = try await host.activate("What Fits", matchSubstring: true)
        try #require(tappedAbove, "The row leads nowhere on the second page of queues")
        #expect(try await depth(of: host, becomes: 5))
        try await choose(.collections, showing: fixture.collection.name, depth: 6)
    }

    /// The queues are a page of Home's stack and of Library's. Each has to know what the row opens: one that
    /// doesn't turns the row off, and nothing on screen shows it.
    @Test(arguments: [AppTab.home, .library])
    func whatFitsOpensFromTheQueues(of tab: AppTab) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        fixture.container.mainContext.insert(ReadingQueue(name: "Rainy days"))
        try fixture.container.mainContext.save()
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: Group {
                if tab == .home { HomeView() } else { LibraryView() }
            })),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        if tab == .home {
            let organise = "\(HomeBoardCopy.queuesActionTitle) \(HomeBoardCopy.queuesTitle)"
            _ = try await host.read(until: organise, attempts: 40)
            let opened = try await host.activate(organise)
            try #require(opened, "Home shows no way to its queues")
        } else {
            fixture.router.openLibraryShelf(.queues)
        }
        try #require(try await depth(of: host, becomes: 2))
        let tapped = try await host.activate("What Fits", matchSubstring: true)
        try #require(tapped, "The row leads nowhere")
        #expect(try await depth(of: host, becomes: 3))
        let page = try await host.read(until: WhatFitsBucket.thirtyMinutes.accessibilityLabel, attempts: 40)
        #expect(page.contains(WhatFitsBucket.thirtyMinutes.accessibilityLabel), "\(page.accessibility.sorted())")
    }

    /// A tap on the real card opens the collection itself, and not a page nobody registered: from the
    /// shelf, and from the index, which lies over the page that shows it too.
    @Test(arguments: [false, true])
    func aCollectionsCardOpensItsPage(fromTheIndex: Bool) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        if fromTheIndex { fixture.router.openLibraryShelf(.collections) }
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: LibraryView())), size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        let name = fixture.collection.name
        #expect(try await depth(of: host, becomes: fromTheIndex ? 2 : 1))
        let before = try await host.read(until: name, attempts: 40)
        let tapped = try await host.activate(name, matchSubstring: true)
        try #require(tapped, "No card for the collection in \(before.buttons.keys.sorted())")
        #expect(try await depth(of: host, becomes: fromTheIndex ? 3 : 2))
        // The switch that only a collection's own page has.
        let page = try await host.read(until: "Show on Home", attempts: 40)
        #expect(page.contains("Show on Home"), "It shows \(page.accessibility.sorted())")
    }

    /// Library was left in Select mode. The section still opens as a list to read from.
    @Test func aShortcutEndsASelectModeThatWasLeftOn() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: LibraryView(initiallySelecting: true))),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        #expect(try await depth(of: host, becomes: 1))
        let selecting = WorkSelectionTitle.text(selectedCount: 0)
        let before = try await host.read(until: selecting, attempts: 40)
        try #require(before.contains(selecting), "Library is not selecting: \(before.accessibility.sorted())")
        fixture.router.openLibraryShelf(.readingNow)
        #expect(try await depth(of: host, becomes: 2))
        let list = try await host.read(until: "Reading Now", attempts: 40)
        #expect(list.contains("Reading Now") && !list.contains(selecting))
    }

    /// Read and Work Details in a card's menu say which card they belong to, and only on a shelf.
    @Test(arguments: [WorkZoomShelf?.none, .library(.downloaded)])
    func aCardsMenuOpensOutOfTheCard(shelf: WorkZoomShelf?) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        let work = SavedWork(title: "Salt Road", author: "Wren")
        let stack = NavigationStack {
            WorkCardMenuLink(title: "Read", systemImage: "book", destination: .reader(work), shelf: shelf)
                .navigationDestination(for: LocalWorkDestination.self) { _ in Text("Opened from a row") }
                .navigationDestination(for: ShelfWorkRoute.self) { Text("Opened from \(String(describing: $0.shelf))") }
        }
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: stack)), size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        let tapped = try await host.activate("Read")
        try #require(tapped)
        let expected = shelf.map { "Opened from \(String(describing: $0))" } ?? "Opened from a row"
        let page = try await host.read(until: expected, attempts: 40)
        #expect(page.contains(expected), "\(page.accessibility.sorted())")
    }

    /// The app's own Home page with its sidebar: the button, a shortcut and what the router is told.
    @Test func homesButtonOpensTheSidebarAndAShortcutLeavesForLibrary() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        var layout = DuoLayoutSignal()
        layout.width = 393
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: HomeView().homeDrawerHost().environment(\.duoLayout, layout))),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        fixture.router.selection = .home

        let atRest = try await host.read(until: "Open Sidebar", attempts: 40)
        #expect(atRest.contains("Open Sidebar"))
        #expect(!atRest.contains("Close Sidebar"))
        let pressed = try await host.activate("Open Sidebar")
        try #require(pressed)
        let open = try await host.read(until: "Close Sidebar", attempts: 40)
        for shortcut in HomeDrawerShortcut.allCases { #expect(open.contains(shortcut.title)) }
        try await Task.sleep(for: .milliseconds(700))
        let chosen = try await host.activate("Collections")
        try #require(chosen)
        for _ in 0..<100 where fixture.router.selection != .library { try await Task.sleep(for: .milliseconds(30)) }
        #expect(fixture.router.selection == .library)
        #expect(fixture.router.pendingLibraryShelf == .collections)

        // Back on Home it is closed, and a link closes it where it stands.
        fixture.router.selection = .home
        let back = try await host.read(until: "Open Sidebar", attempts: 40)
        #expect(back.contains("Open Sidebar") && !back.contains("Close Sidebar"))
        let pressedAgain = try await host.activate("Open Sidebar")
        try #require(pressedAgain)
        let openAgain = try await host.read(until: "Close Sidebar", attempts: 40)
        #expect(openAgain.contains("Close Sidebar"))
        fixture.router.selection = .browse
        var left = try await host.read()
        for _ in 0..<40 where left.contains("Close Sidebar") {
            try await Task.sleep(for: .milliseconds(50))
            left = try await host.read()
        }
        #expect(!left.contains("Close Sidebar"))
    }

    /// Turned on its side with the sidebar out, the window has none: the page is back and whole.
    @Test func turningThePhoneClosesTheSidebar() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        var layout = DuoLayoutSignal()
        layout.width = 393
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: HomeView().homeDrawerHost().environment(\.duoLayout, layout))),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        fixture.router.selection = .home
        _ = try await host.read(until: "Open Sidebar", attempts: 40)
        let pressed = try await host.activate("Open Sidebar")
        try #require(pressed)
        let open = try await host.read(until: "Close Sidebar", attempts: 40)
        try #require(open.contains("Close Sidebar"))

        let wide = CGSize(width: 852, height: 393)
        host.window.lockedSize = wide
        host.window.frame = CGRect(origin: .zero, size: wide)
        host.window.layoutIfNeeded()
        var turned = try await host.read()
        for _ in 0..<60 where turned.contains("Close Sidebar") || turned.contains("Open Sidebar") {
            try await Task.sleep(for: .milliseconds(50))
            turned = try await host.read()
        }
        #expect(!turned.contains("Close Sidebar") && !turned.contains("Open Sidebar"))
        let whole = try await host.read(until: "Home", attempts: 40)
        #expect(whole.contains("Home"), "It shows \(whole.accessibility.sorted())")
    }

    /// The number of pages, once it is the expected one and the last push is over.
    private func depth(of host: SweepWindow, becomes expected: Int, andStays stays: Bool = false) async throws -> Bool {
        if stays { try await Task.sleep(for: .milliseconds(600)) }
        for _ in 0..<200 {
            let stack = navigation(in: host.window.rootViewController)
            if stack?.viewControllers.count == expected, stack?.transitionCoordinator == nil {
                try await Task.sleep(for: .milliseconds(400))
                return navigation(in: host.window.rootViewController)?.viewControllers.count == expected
            }
            if stays { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let stack = navigation(in: host.window.rootViewController)
        print("DEPTH \(stack?.viewControllers.count ?? -1), expected \(expected):",
              stack?.viewControllers.map { String(describing: type(of: $0)).prefix(80) } ?? [])
        return false
    }

    private func navigation(in controller: UIViewController?) -> UINavigationController? {
        guard let controller else { return nil }
        if let found = controller as? UINavigationController { return found }
        return controller.children.lazy.compactMap { navigation(in: $0) }.first
    }
    #endif
}
