import Foundation
import Testing
@testable import Kudos

/// What an author page and its lists show for the state their model is in.
@MainActor
struct AuthorProfileLoadingTests {
    @Test func aListKeepsItsSkeletonUntilItsOwnRowsLand() {
        // The page is still being read: the list's skeleton starts with it.
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true, header: .loading) == .loading)
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loading, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true) == .empty)
        #expect(AuthorProfileLoading.content(.failed("No"), isEmpty: true) == .failed)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true, header: .failed) == .failed)
    }

    @Test func rowsOnScreenAreNeverReplacedByASkeleton() {
        for phase: AO3AuthorProfileModel.Phase in [.idle, .loading, .loaded, .failed("No")] {
            #expect(AuthorProfileLoading.content(phase, isEmpty: false) == .loaded)
        }
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: true) == "No")
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: false) == nil)
        #expect(AuthorProfileLoading.refreshFailure(.loaded, hasContent: true) == nil)
    }

    /// A section nobody scrolled to has asked for nothing, so nothing ticks for it.
    @Test func anUnrequestedSectionRunsNoClock() {
        #expect(AuthorProfileLoading.driven(.loading, by: .idle) == .loaded)
        #expect(AuthorProfileLoading.driven(.loading, by: .loading) == .loading)
        #expect(AuthorProfileLoading.driven(.empty, by: .loaded) == .empty)
    }

    /// Through the real model: the first failure is a page, a failed refresh is a
    /// notice over the author who is still there.
    @Test func aFailedRefreshKeepsTheAuthorOnScreen() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var isOffline = true
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if isOffline { throw Offline() }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        func landing() -> LoadingHandoffPhase {
            AuthorProfileLoading.header(model.headerPhase, hasHeader: model.header != nil)
        }

        #expect(landing() == .loading)
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .failed)

        isOffline = false
        model.retry(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .loaded)

        isOffline = true
        await model.refresh(auth: auth)
        #expect(landing() == .loaded)
        #expect(AuthorProfileLoading.refreshFailure(model.headerPhase, hasContent: model.header != nil) != nil)
    }

    /// "Waiting on AO3…" shows over the section whose own request is queued, so that
    /// request has to carry that section's token, on a retry too.
    @Test func eachOverviewSectionsRequestCarriesItsOwnWait() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var tokens: [UInt64?] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                tokens.append(AO3PacingWaitScope.tokenID)
                throw Offline()
            }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        let handoffs = AuthorOverviewHandoffs()
        model.activate(auth: auth)
        await model.waitForActiveLoad()

        handoffs.request(.popular) { model.ensureSectionVisible(.popular, auth: auth) }
        await model.waitForActiveLoad()
        handoffs.request(.popular) { model.retrySection(.popular, auth: auth) }
        await model.waitForActiveLoad()
        #expect(tokens == [handoffs.popularWait.id, handoffs.popularWait.id])

        var others: [UInt64?] = []
        handoffs.request(.series) { others.append(AO3PacingWaitScope.tokenID) }
        handoffs.request(.bookmarks) { others.append(AO3PacingWaitScope.tokenID) }
        #expect(others == [handoffs.seriesWait.id, handoffs.bookmarksWait.id])
    }

    private final class BundleAnchor {}

    private func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }
}
