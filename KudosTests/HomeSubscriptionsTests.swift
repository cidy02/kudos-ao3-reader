import Testing
@testable import Kudos

/// Home's Subscriptions header and empty state, and the Recently Updated empty
/// state beside it (wave-3 audit 1b.7, 1b.8, 1b.9).
@MainActor
struct HomeSubscriptionsTests {
    /// Home loads page 1 only. The header may print the number of cards only
    /// when that page was the whole list, which is what an exact count records.
    @Test func headerCountsOnlyAWholeList() {
        #expect(HomeSubscriptionsCount.itemCount(
            shown: 12,
            recorded: AO3AccountListCount(itemsOnPage: 12, totalPages: 1)
        ) == 12)
        // 25 is otwarchive's ITEMS_PER_PAGE: a second page means more exist.
        #expect(HomeSubscriptionsCount.itemCount(
            shown: 25,
            recorded: AO3AccountListCount(itemsOnPage: 25, totalPages: 2)
        ) == nil)
        #expect(HomeSubscriptionsCount.itemCount(shown: 3, recorded: nil) == nil)
    }

    @Test func aFailedLoadDoesNotSayNotSubscribed() {
        let failed = HomeSubscriptionsCopy.emptyMessage(isLoggedIn: true, loadFailed: true)
        #expect(!failed.contains("not subscribed"))
        #expect(failed.contains("Couldn't load"))

        #expect(HomeSubscriptionsCopy.emptyMessage(isLoggedIn: true, loadFailed: false)
            == "You have no work or series subscriptions yet. When you subscribe on AO3, updates appear here.")
        // Signed out wins over a stale failure flag.
        for loadFailed in [false, true] {
            #expect(HomeSubscriptionsCopy.emptyMessage(isLoggedIn: false, loadFailed: loadFailed)
                == "Log in to AO3 to see updates from works and series you subscribe to.")
        }
    }

    /// Recently Updated is built from unfinished library works, not from
    /// subscriptions, so its empty state must not name them.
    @Test func recentlyUpdatedEmptyStateDoesNotNameSubscriptions() {
        #expect(!HomeSectionKind.recentlyUpdated.emptyMessage.lowercased().contains("subscri"))
    }

    // MARK: Try Again

    @Test func aSecondTapLeavesTheRunningRetryAlone() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        loader.retry(from: ao3.source)
        try await ao3.waitForRequests(1)
        #expect(loader.isRetrying)

        loader.retry(from: ao3.source)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ao3.requests.count == 1)

        ao3.answer(0, with: .success([ao3.work]))
        try await ao3.wait { !loader.isRetrying }
        #expect(loader.works.map(\.id) == [ao3.work.id])
    }

    /// The account changes while a retry waits: the new session asks for itself, and the
    /// old answer, which still arrives, changes nothing.
    @Test func aRetryEndsWithItsSession() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        loader.retry(from: ao3.source)
        try await ao3.waitForRequests(1)
        ao3.session = 2
        loader.sessionChanged(source: ao3.source)
        try await ao3.waitForRequests(2)

        ao3.answer(0, with: .failure(HeldSubscriptions.Offline()))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!loader.hasAnswer && !loader.loadFailed && loader.refreshFailure == nil)
        #expect(loader.isRetrying)

        ao3.answer(1, with: .success([ao3.work]))
        try await ao3.wait { !loader.isRetrying }
        #expect(loader.works.map(\.id) == [ao3.work.id])
        #expect(!loader.loadFailed && loader.refreshFailure == nil)

        // Signed out, a waiting retry just ends.
        loader.retry(from: ao3.source)
        try await ao3.waitForRequests(3)
        ao3.session = nil
        loader.sessionChanged(source: ao3.source)
        #expect(!loader.isRetrying)
        ao3.answer(2, with: .failure(HeldSubscriptions.Offline()))
        try await Task.sleep(for: .milliseconds(50))
        #expect(ao3.requests.count == 3)
        #expect(loader.refreshFailure == nil)
    }

    /// A retry and a pull to refresh both wait on the old session when it changes. The
    /// retry asks for the new one; the pull's late answer must not ask again, whether the
    /// replacement has finished or is still out.
    @Test(arguments: [true, false])
    func aSessionChangeAsksOnceForTheNewSession(replacementFinishesFirst: Bool) async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        loader.retry(from: ao3.source)
        try await ao3.waitForRequests(1)
        var pullEnded = false
        Task {
            await loader.load(from: ao3.source)
            pullEnded = true
        }
        try await ao3.waitForRequests(2)

        ao3.session = 2
        loader.sessionChanged(source: ao3.source)
        try await ao3.waitForRequests(3)
        if replacementFinishesFirst {
            ao3.answer(2, with: .success([ao3.work]))
            try await ao3.wait { !loader.isRetrying }
        }
        ao3.answer(0, with: .success([]))
        ao3.answer(1, with: .success([]))
        // Not `wait`: with the bug the pull is held by a request this test never answers.
        try await Task.sleep(for: .milliseconds(100))
        #expect(ao3.requests.count == 3)
        #expect(pullEnded)
        if !replacementFinishesFirst {
            ao3.answer(2, with: .success([ao3.work]))
            try await ao3.wait { !loader.isRetrying }
        }
        #expect(loader.works.map(\.id) == [ao3.work.id])
    }

    /// The old answer can also arrive before Home hears of the new session. The retry has
    /// then asked for it already, and the news must not make it ask twice.
    @Test func aRetryThatAlreadyMovedOnIsNotRestarted() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        loader.retry(from: ao3.source)
        try await ao3.waitForRequests(1)
        ao3.session = 2
        ao3.answer(0, with: .success([]))
        try await ao3.waitForRequests(2)
        loader.sessionChanged(source: ao3.source)
        try await Task.sleep(for: .milliseconds(100))
        #expect(ao3.requests.count == 2)
        ao3.answer(1, with: .success([ao3.work]))
        try await ao3.wait { !loader.isRetrying }
        #expect(loader.works.map(\.id) == [ao3.work.id])
    }

    /// Pull to refresh is not cancelled by a new sign-in, so its late failure has to be
    /// told apart by session.
    @Test func aLateFailureFromAnOldSessionIsNotShown() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        let load = Task { await loader.load(from: ao3.source) }
        try await ao3.waitForRequests(1)
        ao3.session = 2
        ao3.answer(0, with: .failure(HeldSubscriptions.Offline()))
        try await ao3.waitForRequests(2)
        #expect(!loader.hasAnswer && !loader.loadFailed && loader.refreshFailure == nil)
        ao3.answer(1, with: .success([ao3.work]))
        await load.value
        #expect(loader.works.map(\.id) == [ao3.work.id])
    }

    /// Bob signs in over Alice, with no signed-out moment Home could see: her rows go at
    /// once, and stay gone when his own list can't be read.
    @Test func anotherAccountsRowsNeverStay() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        let first = Task { await loader.load(from: ao3.source) }
        try await ao3.waitForRequests(1)
        ao3.answer(0, with: .success([ao3.work]))
        await first.value

        // Verify Session moves the session on for the same account: the rows stay.
        ao3.session = 2
        loader.sessionChanged(source: ao3.source)
        #expect(loader.works.map(\.id) == [ao3.work.id])
        #expect(ao3.requests.count == 1)

        ao3.session = 3
        ao3.account = "bob"
        loader.sessionChanged(source: ao3.source)
        #expect(loader.works.isEmpty && !loader.hasAnswer)
        try await ao3.waitForRequests(2)
        ao3.answer(1, with: .failure(HeldSubscriptions.Offline()))
        try await ao3.wait { !loader.isRetrying }
        #expect(loader.works.isEmpty && loader.loadFailed)

        ao3.session = nil
        await loader.load(from: ao3.source)
        #expect(!loader.hasAnswer && !loader.loadFailed && loader.refreshFailure == nil)
    }

    /// Going to another tab and back asks AO3 for nothing while its answer is from just now,
    /// and asks again after a failure, a new session, or a while.
    @Test func comingBackToHomeDoesNotAskAgain() async throws {
        let ao3 = HeldSubscriptions()
        let loader = HomeSubscriptionsLoader()
        func comeBack(freshness: Duration = .seconds(60), answer: Result<[AO3WorkSummary], any Error>?) async throws {
            let count = ao3.requests.count
            let load = Task { await loader.loadIfNeeded(from: ao3.source, freshness: freshness) }
            if let answer {
                try await ao3.waitForRequests(count + 1)
                ao3.answer(count, with: answer)
            }
            await load.value
            #expect(ao3.requests.count == count + (answer == nil ? 0 : 1))
        }
        try await comeBack(answer: .success([ao3.work]))
        try await comeBack(answer: nil)
        try await comeBack(freshness: .zero, answer: .failure(HeldSubscriptions.Offline()))
        #expect(loader.refreshFailure != nil)
        try await comeBack(answer: .success([ao3.work]))
        ao3.session = 2
        try await comeBack(answer: .success([ao3.work]))
        // Subscribed or unsubscribed on a work's page meanwhile: the list on Home is old.
        AO3SubscriptionWrites.note()
        try await comeBack(answer: .success([ao3.work]))
        try await comeBack(answer: nil)
    }
}

/// AO3's answers, held until the test gives them. Like a request that has already come
/// back, a held one answers even when its task was cancelled.
@MainActor
private final class HeldSubscriptions {
    struct Offline: Error {}

    var session: Int? = 1
    var account = "alice"
    let work = AO3WorkSummary.subscription(id: 7, title: "Salt", authors: ["Wren"])
    private(set) var requests: [CheckedContinuation<[AO3WorkSummary], any Error>] = []

    var source: HomeSubscriptionsLoader.Source {
        HomeSubscriptionsLoader.Source(
            session: { self.session },
            account: { self.session == nil ? nil : self.account },
            fetch: { try await withCheckedThrowingContinuation { self.requests.append($0) } },
            count: { nil }
        )
    }

    func answer(_ index: Int, with result: Result<[AO3WorkSummary], any Error>) {
        requests[index].resume(with: result)
    }

    func waitForRequests(_ count: Int) async throws {
        try await wait { self.requests.count >= count }
    }

    func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
