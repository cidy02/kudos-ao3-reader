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

    private func key(_ user: String, _ generation: Int) -> AccountWorksInlineSectionCache.Key {
        key(.history, user, generation)
    }

    private func key(
        _ kind: AO3AccountWorksList.Kind, _ user: String, _ generation: Int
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

    @Test func anotherSignInsStoreLeavesTheFirstWindowsSnapshot() {
        let cache = AccountWorksInlineSectionCache()
        cache.store(snapshot(1), for: key("alice", 3), now: Self.t0)
        cache.store(snapshot(2), for: key("alice", 5), now: Self.t0)

        #expect(cache.snapshot(for: key("alice", 3), now: Self.t0)?.works.map(\.id) == [1])
        #expect(cache.snapshot(for: key("alice", 5), now: Self.t0)?.works.map(\.id) == [2])
    }

    @Test func aSnapshotHasNoTTLAsBefore() {
        let cache = AccountWorksInlineSectionCache()
        cache.store(snapshot(7), for: key("alice", 3), now: Self.t0)
        let muchLater = Self.t0.addingTimeInterval(30 * 24 * 60 * 60)
        #expect(cache.snapshot(for: key("alice", 3), now: muchLater)?.works.map(\.id) == [7])
    }
}

@MainActor
private func makeSignedInAuth(
    username: String, windows: AO3AuthWindows? = nil
) async -> AO3AuthService {
    let session = AO3Session(
        username: username,
        cookies: [
            AO3StoredCookie(
                name: AO3RequestDefaults.sessionCookieName,
                value: "signed-in-token",
                domain: ".archiveofourown.org",
                path: "/",
                expiresDate: Date().addingTimeInterval(3600),
                isSecure: true,
                isHTTPOnly: true
            )
        ]
    )
    let auth = AO3AuthService(
        vault: MemoryAO3SessionVault(session: session),
        validator: MockAO3SessionValidator(result: .valid(session)),
        loginPerformer: MockAO3LoginPerformer(result: .success(session)),
        cookieManager: MockAO3CookieManager(),
        sessionHintStore: MemoryAO3SessionHintStore(username: username),
        removalTracker: MemoryAO3SessionRemovalTracker(),
        windows: windows ?? AO3AuthWindows()
    )
    await auth.restoreSession()
    return auth
}

@MainActor
struct AO3AccountListCountsCacheScopeTests {
    private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// The scope every screen records and reads counts under.
    private func scope(_ auth: AO3AuthService) -> String {
        AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
    }

    @Test func aCountRecordedForOneAccountIsGoneForAnotherAndAfterSignOut() async {
        let cache = AO3AccountListCountsCache()
        let alice = await makeSignedInAuth(username: "alice")
        let bob = await makeSignedInAuth(username: "bob")
        let aliceScope = scope(alice)
        cache.record(AO3AccountListCount(exact: 12), kind: .myWorks, authenticationScope: aliceScope, now: Self.t0)

        #expect(cache.count(for: .myWorks, authenticationScope: aliceScope, now: Self.t0)?.exact == 12)
        #expect(cache.count(for: .myWorks, authenticationScope: scope(bob), now: Self.t0) == nil)

        await alice.logout()
        #expect(cache.count(for: .myWorks, authenticationScope: scope(alice), now: Self.t0) == nil)
    }

    @Test func theTTLStillExpiresACountAndARecordPurgesIt() {
        let cache = AO3AccountListCountsCache(ttl: 60)
        cache.record(AO3AccountListCount(exact: 4), kind: .drafts, authenticationScope: "a#session-1", now: Self.t0)
        #expect(cache.count(for: .drafts, authenticationScope: "a#session-1", now: Self.t0.addingTimeInterval(59))?.exact == 4)
        #expect(cache.count(for: .drafts, authenticationScope: "a#session-1", now: Self.t0.addingTimeInterval(60)) == nil)
        // An expired exact count no longer outranks a fresh lower bound.
        cache.record(
            AO3AccountListCount(itemsOnPage: 1, totalPages: 2),
            kind: .drafts, authenticationScope: "a#session-1", now: Self.t0.addingTimeInterval(61)
        )
        #expect(
            cache.count(for: .drafts, authenticationScope: "a#session-1", now: Self.t0.addingTimeInterval(61))?
                .lowerBound == 1
        )
    }
}

@MainActor
struct StudioAO3LoadCacheScopeTests {
    private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func storeAda(_ cache: StudioAO3LoadCache, session: Int = 1) {
        cache.storeDocuments(
            session: session, username: "ada",
            posted: [AO3WorkSummary.subscription(id: 9, title: "Ada's", authors: [])],
            drafts: nil, draftsLoaded: true, error: nil, loadedAt: Self.t0
        )
    }

    @Test func documentsForOneAccountAreNotServedToAnotherOrAfterSignOut() {
        let cache = StudioAO3LoadCache()
        storeAda(cache)
        #expect(cache.documents(session: 1, username: "Ada")?.posted.map(\.id) == [9])
        #expect(cache.documents(session: 1, username: "bea") == nil)
        // Sign-out and sign-in again (even as Ada) bump the generation.
        #expect(cache.documents(session: 2, username: "ada") == nil)
        #expect(cache.documents(session: 3, username: "bea") == nil)
    }

    @Test func anotherAccountsStoreReplacesTheDocumentsAndNeverMergesThem() {
        let cache = StudioAO3LoadCache()
        storeAda(cache)
        // Bea's failed first load keeps "the previous list" only from her own entry.
        cache.storeDocuments(
            session: 3, username: "bea", posted: nil, drafts: nil,
            draftsLoaded: false, error: "offline", loadedAt: Self.t0
        )
        #expect(cache.documents(session: 3, username: "bea")?.posted.isEmpty == true)
        #expect(cache.documents(session: 1, username: "ada") == nil)
    }

    private func storeChapter(
        _ cache: StudioAO3LoadCache, workID: Int, session: Int, username: String
    ) {
        cache.storeChapters(
            workID: workID, session: session, username: username,
            chapters: [AO3ChapterRef(id: workID, position: 1, title: "Draft", dateText: "2026-01-01")],
            error: nil, loadedAt: Self.t0
        )
    }

    @Test func aChapterIndexIsNotServedToAnotherAccountEvenAtTheSameGeneration() {
        let cache = StudioAO3LoadCache()
        storeChapter(cache, workID: 9, session: 1, username: "ada")

        #expect(cache.chapters(workID: 9, session: 1, username: "Ada")?.chapters.map(\.id) == [9])
        #expect(cache.chapters(workID: 9, session: 1, username: "bea") == nil)
        #expect(cache.chapters(workID: 9, session: 2, username: "ada") == nil)
        // Bea's failed load never inherits Ada's index.
        cache.storeChapters(
            workID: 9, session: 1, username: "bea", chapters: nil, error: "offline", loadedAt: Self.t0
        )
        #expect(cache.chapters(workID: 9, session: 1, username: "bea")?.chapters.isEmpty == true)
    }

    /// Through the calls Work Files makes: two accounts at the same generation.
    @Test func workFilesNeverReadsAnotherAccountsChapterIndex() async {
        let cache = StudioAO3LoadCache()
        let alice = await makeSignedInAuth(username: "alice")
        let bob = await makeSignedInAuth(username: "bob")
        #expect(alice.sessionGeneration == bob.sessionGeneration)
        cache.storeChapters(
            workID: 9, auth: alice,
            chapters: [AO3ChapterRef(id: 3, position: 1, title: "Alice's", dateText: "2026-01-01")],
            error: nil, loadedAt: Self.t0
        )

        #expect(cache.chapters(workID: 9, auth: alice)?.chapters.map(\.id) == [3])
        #expect(cache.chapters(workID: 9, auth: bob) == nil)
    }

    @Test func anotherWindowsLoadLeavesTheFirstWindowsChapterIndex() {
        let cache = StudioAO3LoadCache()
        storeChapter(cache, workID: 9, session: 1, username: "ada")
        storeChapter(cache, workID: 10, session: 2, username: "ada")

        #expect(cache.chapters(workID: 9, session: 1, username: "ada")?.chapters.map(\.id) == [9])
        #expect(cache.chapters(workID: 10, session: 2, username: "ada")?.chapters.map(\.id) == [10])
    }

    @Test func entriesAreServedHoweverOldAndTheCallerJudgesFreshness() {
        let cache = StudioAO3LoadCache()
        storeAda(cache)
        let entry = cache.documents(session: 1, username: "ada")
        #expect(entry?.loadedAt == Self.t0)
        #expect(StudioAO3Freshness.isStale(entry?.loadedAt, now: Self.t0.addingTimeInterval(15 * 60)))
        #expect(!StudioAO3Freshness.isStale(entry?.loadedAt, now: Self.t0.addingTimeInterval(15 * 60 - 1)))
    }
}

@MainActor
struct StudioStatsPageCacheScopeTests {
    private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func stats(kudos: Int) -> AO3UserStats {
        AO3UserStats(
            wordCount: 100, kudos: kudos, hits: 1, bookmarks: 0, commentThreads: 0, subscriptions: 0,
            fandomGroups: []
        )
    }

    private typealias Key = StudioStatsPageCache.Key

    @Test func aPageForOneAccountIsNeverServedToAnotherOrAfterSignOut() {
        StudioStatsPageCache.removeAll()
        defer { StudioStatsPageCache.removeAll() }
        StudioStatsPageCache.store(stats(kudos: 5), for: Key(account: "ada", sessionGeneration: 2, year: 2026), at: Self.t0)
        StudioStatsPageCache.store(stats(kudos: 6), for: Key(account: "ada", sessionGeneration: 2, year: nil), at: Self.t0)

        #expect(StudioStatsPageCache.entry(for: Key(account: "Ada", sessionGeneration: 2, year: 2026))?.stats.kudos == 5)
        #expect(StudioStatsPageCache.entry(for: Key(account: "ada", sessionGeneration: 2, year: nil))?.stats.kudos == 6)
        #expect(StudioStatsPageCache.entry(for: Key(account: "bea", sessionGeneration: 2, year: 2026)) == nil)
        #expect(StudioStatsPageCache.entry(for: Key(account: "ada", sessionGeneration: 3, year: 2026)) == nil)
    }

    @Test func aNewSignInsStoreDropsEveryYearOfTheOldOne() {
        StudioStatsPageCache.removeAll()
        defer { StudioStatsPageCache.removeAll() }
        StudioStatsPageCache.store(stats(kudos: 5), for: Key(account: "ada", sessionGeneration: 2, year: 2026), at: Self.t0)
        StudioStatsPageCache.store(stats(kudos: 6), for: Key(account: "ada", sessionGeneration: 2, year: nil), at: Self.t0)
        StudioStatsPageCache.store(stats(kudos: 7), for: Key(account: "ada", sessionGeneration: 4, year: nil), at: Self.t0)

        #expect(StudioStatsPageCache.entry(for: Key(account: "ada", sessionGeneration: 2, year: 2026)) == nil)
        #expect(StudioStatsPageCache.entry(for: Key(account: "ada", sessionGeneration: 2, year: nil)) == nil)
        #expect(StudioStatsPageCache.entry(for: Key(account: "ada", sessionGeneration: 4, year: nil))?.stats.kudos == 7)
    }

    @Test func aPageIsKeptHoweverOldAndFreshnessIsJudgedFromFetchedAt() {
        StudioStatsPageCache.removeAll()
        defer { StudioStatsPageCache.removeAll() }
        let key = Key(account: "ada", sessionGeneration: 2, year: nil)
        StudioStatsPageCache.store(stats(kudos: 5), for: key, at: Self.t0)
        let entry = StudioStatsPageCache.entry(for: key)
        #expect(entry?.fetchedAt == Self.t0)
        #expect(StudioStatsFreshness.shouldFetch(
            fetchedAt: entry?.fetchedAt, force: false, now: Self.t0.addingTimeInterval(15 * 60), lastSnapshot: nil
        ))
    }
}

/// The caches are emptied when the sign-in ends, not merely hidden by the next
/// scope: each read below uses the outgoing session's own key, built the way
/// the screens build it from that window's `AO3AuthService`.
@MainActor
@Suite(.serialized)
struct AccountCachesAreEmptiedWhenTheSessionEndsTests {
    @MainActor
    private struct WindowSession {
        let username: String
        let generation: Int
        let countScope: String

        init(_ auth: AO3AuthService) {
            username = auth.username ?? ""
            generation = auth.sessionGeneration
            countScope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        }

        var inlineKey: AccountWorksInlineSectionCache.Key {
            .init(kind: .history, sessionUsername: username, sessionGeneration: generation)
        }

        var statsKey: StudioStatsPageCache.Key {
            .init(account: username, sessionGeneration: generation, year: nil)
        }
    }

    private func fillSharedCaches(for session: WindowSession) {
        AccountWorksInlineSectionCache.shared.store(
            .init(works: [], currentPage: 2, totalPages: 4), for: session.inlineKey
        )
        StudioAO3LoadCache.shared.storeDocuments(
            session: session.generation, username: session.username, posted: [], drafts: nil,
            draftsLoaded: true, error: nil, loadedAt: Date()
        )
        StudioAO3LoadCache.shared.storeChapters(
            workID: 9, session: session.generation, username: session.username,
            chapters: [], error: nil, loadedAt: Date()
        )
        AO3AccountListCountsCache.shared.record(
            AO3AccountListCount(exact: 12), kind: .bookmarks, authenticationScope: session.countScope
        )
        StudioStatsPageCache.store(
            AO3UserStats(
                wordCount: 1, kudos: 1, hits: 1, bookmarks: 0, commentThreads: 0, subscriptions: 0,
                fandomGroups: []
            ),
            for: session.statsKey, at: Date()
        )
    }

    private func cachedCount(for session: WindowSession) -> Int {
        [
            AccountWorksInlineSectionCache.shared.snapshot(for: session.inlineKey) != nil,
            StudioAO3LoadCache.shared.documents(session: session.generation, username: session.username) != nil,
            StudioAO3LoadCache.shared.chapters(
                workID: 9, session: session.generation, username: session.username
            ) != nil,
            AO3AccountListCountsCache.shared.count(
                for: .bookmarks, authenticationScope: session.countScope
            ) != nil,
            StudioStatsPageCache.entry(for: session.statsKey) != nil
        ].filter { $0 }.count
    }

    @Test func signingOutEmptiesEveryAccountCache() async {
        let auth = await makeSignedInAuth(username: "alice658")
        let alice = WindowSession(auth)
        fillSharedCaches(for: alice)
        #expect(cachedCount(for: alice) == 5)

        await auth.logout()
        #expect(cachedCount(for: alice) == 0)
    }

    @Test func anExpiredSessionEmptiesEveryAccountCache() async {
        let auth = await makeSignedInAuth(username: "alice658")
        let alice = WindowSession(auth)
        fillSharedCaches(for: alice)
        #expect(cachedCount(for: alice) == 5)

        let expired = await auth.sessionDidExpire(expectedGeneration: auth.sessionGeneration)
        #expect(expired)
        #expect(cachedCount(for: alice) == 0)
    }

    /// Documents and Stats hold one account at a time (as before T-658c), so one
    /// fill order cannot show both halves: each two-window test runs once with
    /// alice filling last (all five of hers are there to lose) and once with bob
    /// filling last (all five of his are there to keep).
    @Test(arguments: [true, false])
    func aSignOutDropsItsOwnEntriesAndKeepsTheOtherSignedInWindows(departingFillsLast: Bool) async {
        let windows = AO3AuthWindows()
        let first = await makeSignedInAuth(username: "alice658", windows: windows)
        let second = await makeSignedInAuth(username: "bob658", windows: windows)
        let alice = WindowSession(first)
        let bob = WindowSession(second)
        for session in departingFillsLast ? [bob, alice] : [alice, bob] {
            fillSharedCaches(for: session)
        }
        // Whoever filled first has lost Documents and Stats to the other's fill.
        let bobKeeps = departingFillsLast ? 3 : 5
        #expect(cachedCount(for: alice) == (departingFillsLast ? 5 : 3))
        #expect(cachedCount(for: bob) == bobKeeps)

        await first.logout()
        #expect(cachedCount(for: alice) == 0)
        #expect(cachedCount(for: bob) == bobKeeps)

        // Bob then reloads the same work through Work Files' own call: nothing
        // of the signed-out account's index is left beside his.
        StudioAO3LoadCache.shared.storeChapters(
            workID: 9, auth: second, chapters: [], error: nil, loadedAt: Date()
        )
        #expect(StudioAO3LoadCache.shared.chapters(
            workID: 9, session: alice.generation, username: alice.username
        ) == nil)

        fillSharedCaches(for: bob)
        #expect(cachedCount(for: bob) == 5)
        await second.logout()
        #expect(cachedCount(for: bob) == 0)
    }

    @Test(arguments: [true, false])
    func anExpiryInOneWindowDropsItsEntriesAndKeepsTheOtherWindows(departingFillsLast: Bool) async {
        let windows = AO3AuthWindows()
        let first = await makeSignedInAuth(username: "alice658", windows: windows)
        let second = await makeSignedInAuth(username: "bob658", windows: windows)
        let alice = WindowSession(first)
        let bob = WindowSession(second)
        for session in departingFillsLast ? [bob, alice] : [alice, bob] {
            fillSharedCaches(for: session)
        }
        let bobKeeps = departingFillsLast ? 3 : 5
        #expect(cachedCount(for: alice) == (departingFillsLast ? 5 : 3))
        #expect(cachedCount(for: bob) == bobKeeps)

        let expired = await first.sessionDidExpire(expectedGeneration: first.sessionGeneration)
        #expect(expired)
        #expect(second.isLoggedIn)
        #expect(cachedCount(for: alice) == 0)
        #expect(cachedCount(for: bob) == bobKeeps)
        fillSharedCaches(for: bob)
        #expect(cachedCount(for: bob) == 5)
        await second.logout()
        #expect(cachedCount(for: bob) == 0)
    }
}
