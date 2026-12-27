import Testing
@testable import Kudos

/// What `MediaBrowserView` asks `LoadingHandoff` to draw. The view calls
/// `BrowseCategoryLoading.phase` with the load it is in, and
/// `keptRefreshFailure` for the notice above cards that stayed. Nothing here
/// contacts AO3.
struct BrowseCategoryLoadingTests {
    @Test func namesWithoutCountsStayOnTheSkeleton() {
        #expect(BrowseCategoryLoading.phase(
            failed: false, categoryCount: 0, countsSettled: false, everyCountKnown: false
        ) == .loading)
        // The names landed. The counts have not, and the grace period has not ended.
        #expect(BrowseCategoryLoading.phase(
            failed: false, categoryCount: 11, countsSettled: false, everyCountKnown: false
        ) == .loading)
    }

    @Test func cardsShowOnceTheCountsCatchUpOrTheWaitEnds() {
        #expect(BrowseCategoryLoading.phase(
            failed: false, categoryCount: 11, countsSettled: false, everyCountKnown: true
        ) == .loaded)
        #expect(BrowseCategoryLoading.phase(
            failed: false, categoryCount: 11, countsSettled: true, everyCountKnown: false
        ) == .loaded)
    }

    @Test func aFailedFirstReadIsTheErrorAndAnEmptyOneSaysSo() {
        #expect(BrowseCategoryLoading.phase(
            failed: true, categoryCount: 0, countsSettled: false, everyCountKnown: false
        ) == .failed)
        // A preloaded empty list has settled. It is not left on the skeleton.
        #expect(BrowseCategoryLoading.phase(
            failed: false, categoryCount: 0, countsSettled: true, everyCountKnown: false
        ) == .empty)
    }

    @Test func aFailedRefreshKeepsTheNoticeOnlyWhileTheCardsStay() {
        #expect(BrowseCategoryLoading.keptRefreshFailure(
            message: "Offline", showingCategories: true
        ) == "Offline")
        #expect(BrowseCategoryLoading.keptRefreshFailure(
            message: "Offline", showingCategories: false
        ) == nil)
        #expect(BrowseCategoryLoading.keptRefreshFailure(
            message: nil, showingCategories: true
        ) == nil)
        #expect(BrowseCategoryLoading.keptRefreshFailure(
            message: "", showingCategories: true
        ) == nil)
    }
}
