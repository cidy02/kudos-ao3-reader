import Testing
@testable import Kudos

/// What `AO3AccountWorksList` asks `LoadingHandoff` to draw. The view calls these
/// with its phase and whether the page is already on screen. Nothing signs in.
struct AccountWorksLoadingTests {
    @Test func aFirstLoadIsTheSkeletonAndAFastPageIsNot() {
        #expect(AccountWorksLoading.handoffPhase(.idle, hasWorks: false, keepsEmptyScreen: false) == .loading)
        #expect(AccountWorksLoading.handoffPhase(.loading, hasWorks: false, keepsEmptyScreen: false) == .loading)
        // Pull to refresh, and the next page, leave the rows up.
        #expect(AccountWorksLoading.handoffPhase(.loading, hasWorks: true, keepsEmptyScreen: false) == .loaded)
        #expect(AccountWorksLoading.handoffPhase(.loaded, hasWorks: true, keepsEmptyScreen: false) == .loaded)
    }

    @Test func anEmptyListIsEmptyExceptSubscriptions() {
        #expect(AccountWorksLoading.handoffPhase(.loaded, hasWorks: false, keepsEmptyScreen: false) == .empty)
        // Series and Authors are still on that screen.
        #expect(AccountWorksLoading.handoffPhase(.loaded, hasWorks: false, keepsEmptyScreen: true) == .loaded)
    }

    @Test func aFailedRefreshKeepsTheRowsAndAFailedFirstLoadDoesNot() {
        #expect(AccountWorksLoading.handoffPhase(
            .failed("offline"), hasWorks: true, keepsEmptyScreen: false
        ) == .loaded)
        #expect(AccountWorksLoading.refreshFailure(.failed("offline"), hasWorks: true) == "offline")
        #expect(AccountWorksLoading.handoffPhase(
            .failed("offline"), hasWorks: false, keepsEmptyScreen: false
        ) == .failed)
        #expect(AccountWorksLoading.refreshFailure(.failed("offline"), hasWorks: false) == nil)
        #expect(AccountWorksLoading.refreshFailure(.loading, hasWorks: true) == nil)
    }

    @Test func eachListRemembersItsOwnRowCount() {
        #expect(AccountWorksLoading.countKey(.bookmarks) == "account.bookmarks")
        #expect(AccountWorksLoading.countKey(.history) != AccountWorksLoading.countKey(.bookmarks))
        #expect(AccountWorksLoading.countKey(.collection(name: "salt", title: "Salt"))
            == "account.collection.salt")
    }
}
