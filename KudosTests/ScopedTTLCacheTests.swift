import Foundation
import Testing
@testable import Kudos

struct ScopedTTLCacheTests {
    private static let t0 = Date(timeIntervalSince1970: 100_000)

    @Test func freshReturnsValueWithinTTLAndNilAtOrAfterTTL() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("page", for: "works/1", scope: "signed-in:alice", generation: 1, now: Self.t0)

        #expect(cache.fresh("works/1", scope: "signed-in:alice", generation: 1, now: Self.t0) == "page")
        #expect(
            cache.fresh(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(299.9)
            ) == "page"
        )
        #expect(
            cache.fresh(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(300)
            ) == nil
        )
        #expect(
            cache.fresh(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(900)
            ) == nil
        )
    }

    @Test func staleReturnsValueWithinWindowAndNilAtOrAfterWindow() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("page", for: "works/1", scope: "signed-in:alice", generation: 1, now: Self.t0)

        #expect(cache.stale("works/1", scope: "signed-in:alice", generation: 1, now: Self.t0) == "page")
        #expect(
            cache.stale(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(300)
            ) == "page"
        )
        #expect(
            cache.stale(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(3_599)
            ) == "page"
        )
        #expect(
            cache.stale(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(3_600)
            ) == nil
        )
        #expect(
            cache.stale(
                "works/1",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(7_200)
            ) == nil
        )
    }

    @Test func otherScopeNeverReturnsFreshOrStaleValue() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("private", for: "inbox", scope: "signed-in:alice", generation: 3, now: Self.t0)

        #expect(cache.fresh("inbox", scope: "signed-in:bob", generation: 3, now: Self.t0) == nil)
        #expect(cache.fresh("inbox", scope: "anonymous", generation: 3, now: Self.t0) == nil)
        #expect(
            cache.stale(
                "inbox",
                scope: "signed-in:bob",
                generation: 3,
                now: Self.t0.addingTimeInterval(600)
            ) == nil
        )
    }

    @Test func otherGenerationNeverReturnsFreshOrStaleValue() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("session-3", for: "comments/1", scope: "signed-in:alice", generation: 3, now: Self.t0)

        #expect(cache.fresh("comments/1", scope: "signed-in:alice", generation: 4, now: Self.t0) == nil)
        #expect(
            cache.stale(
                "comments/1",
                scope: "signed-in:alice",
                generation: 4,
                now: Self.t0.addingTimeInterval(600)
            ) == nil
        )
    }

    @Test func nilAndNonNilGenerationNeverMatchInEitherDirection() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("with-gen", for: "k1", scope: "signed-in:alice", generation: 1, now: Self.t0)
        cache.insert("nil-gen", for: "k2", scope: "signed-in:alice", generation: nil, now: Self.t0)

        #expect(cache.fresh("k1", scope: "signed-in:alice", generation: nil, now: Self.t0) == nil)
        #expect(
            cache.stale(
                "k1",
                scope: "signed-in:alice",
                generation: nil,
                now: Self.t0.addingTimeInterval(600)
            ) == nil
        )
        #expect(cache.fresh("k2", scope: "signed-in:alice", generation: 1, now: Self.t0) == nil)
        #expect(cache.fresh("k2", scope: "signed-in:alice", generation: 0, now: Self.t0) == nil)
        #expect(
            cache.stale(
                "k2",
                scope: "signed-in:alice",
                generation: 1,
                now: Self.t0.addingTimeInterval(600)
            ) == nil
        )
        #expect(cache.fresh("k2", scope: "signed-in:alice", generation: nil, now: Self.t0) == "nil-gen")
    }

    @Test func capEvictsOldestStoredFirstAndReinsertRefreshesAge() {
        var cache = ScopedTTLCache<Int, String>(ttl: 300, staleWindow: 3_600, maxEntries: 2)
        cache.insert("one", for: 1, scope: "s", generation: 1, now: Self.t0)
        cache.insert("two", for: 2, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(10))
        cache.insert("three", for: 3, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(20))

        #expect(cache.stale(1, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(20)) == nil)
        #expect(cache.fresh(2, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(20)) == "two")
        #expect(cache.fresh(3, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(20)) == "three")

        // Updating key 2 refreshes its store time without evicting key 3; inserting key 4 then evicts key 3.
        cache.insert("two-updated", for: 2, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(30))
        cache.insert("four", for: 4, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(40))

        #expect(cache.stale(3, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(40)) == nil)
        #expect(cache.fresh(2, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(40)) == "two-updated")
        #expect(cache.fresh(4, scope: "s", generation: 1, now: Self.t0.addingTimeInterval(40)) == "four")
    }

    @Test func removeAllScopeDropsOnlyThatScopeAndLeavesOthers() {
        var cache = ScopedTTLCache<String, String>(ttl: 300, staleWindow: 3_600)
        cache.insert("alice-shared", for: "shared", scope: "signed-in:alice", generation: 1, now: Self.t0)
        cache.insert("alice-other", for: "alice-only", scope: "signed-in:alice", generation: 2, now: Self.t0)
        cache.insert("bob-shared", for: "shared", scope: "signed-in:bob", generation: 1, now: Self.t0)
        cache.insert("anon", for: "public", scope: "anonymous", generation: nil, now: Self.t0)

        cache.removeAll(scope: "signed-in:alice")

        #expect(cache.stale("shared", scope: "signed-in:alice", generation: 1, now: Self.t0) == nil)
        #expect(cache.stale("alice-only", scope: "signed-in:alice", generation: 2, now: Self.t0) == nil)
        #expect(cache.fresh("shared", scope: "signed-in:bob", generation: 1, now: Self.t0) == "bob-shared")
        #expect(cache.fresh("public", scope: "anonymous", generation: nil, now: Self.t0) == "anon")

        cache.removeAll()
        #expect(cache.stale("shared", scope: "signed-in:bob", generation: 1, now: Self.t0) == nil)
        #expect(cache.stale("public", scope: "anonymous", generation: nil, now: Self.t0) == nil)
    }

    @MainActor
    @Test func adoptedCachesRouteFreshStaleScopeAndGenerationThroughScopedTTLCache() async throws {
        let authorCache = AO3AuthorPageCache(ttl: 60, staleTTL: 120, maxEntries: 2)
        let url = try #require(URL(string: "https://archiveofourown.org/users/alice/works"))
        let aliceAuthor = AO3AuthorPageCache.Key(url: url, authenticationScope: "signed-in:alice")
        let bobAuthor = AO3AuthorPageCache.Key(url: url, authenticationScope: "signed-in:bob")

        await authorCache.insert("alice-works", for: aliceAuthor, now: Self.t0)
        #expect(await authorCache.value(for: aliceAuthor, now: Self.t0) == "alice-works")
        #expect(await authorCache.value(for: bobAuthor, now: Self.t0) == nil)
        #expect(await authorCache.value(for: aliceAuthor, now: Self.t0.addingTimeInterval(60)) == nil)
        #expect(await authorCache.staleValue(for: aliceAuthor, now: Self.t0.addingTimeInterval(60)) == "alice-works")
        #expect(await authorCache.staleValue(for: bobAuthor, now: Self.t0.addingTimeInterval(60)) == nil)

        let commentsCache = CommentsPageCache(ttl: 300)
        let aliceGen1 = CommentsPageCache.Key(
            workID: 42, chapterID: nil, page: 1,
            authenticationScope: "in:alice", sessionGeneration: 1
        )
        let aliceGen2 = CommentsPageCache.Key(
            workID: 42, chapterID: nil, page: 1,
            authenticationScope: "in:alice", sessionGeneration: 2
        )
        let bobGen1 = CommentsPageCache.Key(
            workID: 42, chapterID: nil, page: 1,
            authenticationScope: "in:bob", sessionGeneration: 1
        )
        let recentPage = AO3CommentsPage(
            comments: [AO3Comment(id: 1, author: "Alice", isGuest: false)],
            fetchedAt: Date()
        )
        commentsCache.store(recentPage, for: aliceGen1)
        #expect(commentsCache.freshPage(for: aliceGen1)?.comments.map(\.id) == [1])
        #expect(commentsCache.freshPage(for: aliceGen2) == nil)
        #expect(commentsCache.page(for: aliceGen2) == nil)
        #expect(commentsCache.freshPage(for: bobGen1) == nil)
        #expect(commentsCache.page(for: bobGen1) == nil)

        let expiredKey = CommentsPageCache.Key(
            workID: 42, chapterID: nil, page: 2,
            authenticationScope: "in:alice", sessionGeneration: 1
        )
        let expiredPage = AO3CommentsPage(
            comments: [AO3Comment(id: 2, author: "Alice", isGuest: false)],
            currentPage: 2,
            fetchedAt: Date().addingTimeInterval(-301)
        )
        commentsCache.store(expiredPage, for: expiredKey)
        #expect(commentsCache.freshPage(for: expiredKey) == nil)
        #expect(commentsCache.page(for: expiredKey)?.comments.map(\.id) == [2])

        let draftChapter = [AO3ChapterRef(id: 99, position: 1, title: "Draft")]
        commentsCache.storeChapters(
            draftChapter, forWork: 42,
            authenticationScope: "in:alice", sessionGeneration: 1
        )
        #expect(
            commentsCache.chapters(
                forWork: 42, authenticationScope: "in:alice", sessionGeneration: 1
            ) == draftChapter
        )
        #expect(
            commentsCache.chapters(
                forWork: 42, authenticationScope: "in:alice", sessionGeneration: 2
            ) == nil
        )
        #expect(
            commentsCache.chapters(
                forWork: 42, authenticationScope: "in:bob", sessionGeneration: 1
            ) == nil
        )
    }

    @Test func retainOnlyKeepsExactlyOneScopeAndGeneration() {
        var cache = ScopedTTLCache<String, String>(ttl: .infinity, staleWindow: .infinity)
        cache.insert("a1", for: "k", scope: "alice", generation: 1, now: Self.t0)
        cache.insert("a2", for: "k", scope: "alice", generation: 2, now: Self.t0)
        cache.insert("b2", for: "k", scope: "bob", generation: 2, now: Self.t0)
        cache.insert("a2-other", for: "j", scope: "alice", generation: 2, now: Self.t0)

        cache.retainOnly(scope: "alice", generation: 2)

        #expect(cache.fresh("k", scope: "alice", generation: 1, now: Self.t0) == nil)
        #expect(cache.fresh("k", scope: "bob", generation: 2, now: Self.t0) == nil)
        #expect(cache.fresh("k", scope: "alice", generation: 2, now: Self.t0) == "a2")
        #expect(cache.fresh("j", scope: "alice", generation: 2, now: Self.t0) == "a2-other")
    }
}
