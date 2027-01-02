import Testing
@testable import Kudos

/// Home and Library: the + is a short menu, and the Subscriptions heading opens the tab
/// that holds what its rows show.
@MainActor
struct HeadingAndAddMenuTests {
    @Test func homeLeadsWithNewQueueAndLibraryWithNewCollection() {
        #expect(LibraryAddAction.menuOrder(queueFirst: true) == [.newQueue, .newCollection, .importFiles])
        #expect(LibraryAddAction.menuOrder(queueFirst: false) == [.newCollection, .newQueue, .importFiles])
    }

    @Test func theMenuOffersEveryAddOnce() {
        for queueFirst in [true, false] {
            let order = LibraryAddAction.menuOrder(queueFirst: queueFirst)
            #expect(Set(order) == Set(LibraryAddAction.allCases))
            #expect(order.count == LibraryAddAction.allCases.count)
        }
        #expect(LibraryAddAction.allCases.map(\.title) == ["New Collection", "New Queue", "Import Files…"])
    }

    @Test func theSubscriptionsHeadingOpensWhatTheRowsShow() {
        let waiting = SubscriptionsRoute(tab: .waiting)
        #expect(HomeSubscriptionsDestination.route(
            hasUpdates: true, hasEntries: true, hasFollowedTags: true) == waiting)
        #expect(HomeSubscriptionsDestination.route(
            hasUpdates: false, hasEntries: true, hasFollowedTags: true) == SubscriptionsRoute(tab: .following))
        #expect(HomeSubscriptionsDestination.route(
            hasUpdates: false, hasEntries: false, hasFollowedTags: true)
            == SubscriptionsRoute(tab: .following, kind: .tags))
        // Nothing to show yet: the heading still opens the page, on Waiting.
        #expect(HomeSubscriptionsDestination.route(
            hasUpdates: false, hasEntries: false, hasFollowedTags: false) == waiting)
    }
}
