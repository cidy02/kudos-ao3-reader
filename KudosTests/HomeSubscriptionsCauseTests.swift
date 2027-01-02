import Foundation
import Testing
@testable import Kudos

@MainActor
struct HomeSubscriptionsCauseTests {
    @Test func offlineSaysSubscriptionsWaitAndOtherCausesKeepTheirSentence() {
        #expect(HomeSubscriptionsCopy.failureMessage(for: URLError(.notConnectedToInternet))
            == "You're offline. Subscriptions update when you're back.")
        let slow = URLError(.timedOut)
        #expect(HomeSubscriptionsCopy.failureMessage(for: slow) == UserFacingError.message(for: slow))
        #expect(HomeSubscriptionsCopy.emptyMessage(isLoggedIn: true, loadFailed: true, failure: "x") == "x")
    }
}
