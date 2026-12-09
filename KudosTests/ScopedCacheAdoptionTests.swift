import Foundation
import Testing
@testable import Kudos

/// T-658 part c: the account caches that moved onto `ScopedTTLCache`. Each suite
/// drives the cache through the same calls its screen makes and checks that a
/// value stored for one account (or one sign-in) is never served to another.

@MainActor
struct AccountWorksInlineSectionCacheTests {
    private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(_ id: Int, page: Int = 2) -> AccountWorksInlineSectionCache.Snapshot {
        .init(
            works: [AO3WorkSummary.subscription(id: id, title: "W\(id)", authors: [])],
            currentPage: page,
            totalPages: 4
        )
    }

    private func key(
        _ kind: AO3AccountWorksList.Kind = .history, _ user: String, _ generation: Int
    ) -> AccountWorksInlineSectionCache.Key {
        .init(kind: kind, sessionUsername: user, sessionGeneration: generation)
    }

    @Test func aSnapshotIsServedOnlyToTheAccountAndSignInThatStoredIt() {
        let cache = AccountWorksInlineSectionCache()
        cache.store(snapshot(7), for: key("alice", 3), now: Self.t0)

        #expect(cache.snapshot(for: key("alice", 3), now: Self.t0)?.works.map(\.id) == [7])
        #expect(cache.snapshot(for: key("alice", 3), now: Self.t0)?.currentPage == 2)
        #expect(cache.snapshot(for: key("bob", 3), now: Self.t0) == nil)
        // Sign-out bumps the generation and clears the username.
        #expect(cache.snapshot(for: key("", 4), now: Self.t0) == nil)
        // Same user signed back in: a new generation, so the old page is not restored.
        #expect(cache.snapshot(for: key("alice", 4), now: Self.t0) == nil)
        #expect(cache.snapshot(for: key(.markedForLater, "alice", 3), now: Self.t0) == nil)
    }

    @Test func aStoreForANewSignInDropsTheOldSessionsSnapshots() {
        let cache = AccountWorksInlineSectionCache()
        cache.store(snapshot(1), for: key(.history, "alice", 3), now: Self.t0)
        cache.store(snapshot(2), for: key(.markedForLater, "alice", 3), now: Self.t0)
        cache.store(snapshot(3), for: key(.history, "bob", 5), now: Self.t0)

        #expect(cache.snapshot(for: key(.history, "alice", 3), now: Self.t0) == nil)
        #expect(cache.snapshot(for: key(.markedForLater, "alice", 3), now: Self.t0) == nil)
        #expect(cache.snapshot(for: key(.history, "bob", 5), now: Self.t0)?.works.map(\.id) == [3])
    }

    @Test func aSnapshotHasNoTTLAsBefore() {
        let cache = AccountWorksInlineSectionCache()
        cache.store(snapshot(7), for: key("alice", 3), now: Self.t0)
        let muchLater = Self.t0.addingTimeInterval(30 * 24 * 60 * 60)
        #expect(cache.snapshot(for: key("alice", 3), now: muchLater)?.works.map(\.id) == [7])
    }
}
