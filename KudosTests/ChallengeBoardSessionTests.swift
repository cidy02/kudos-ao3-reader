#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// A challenge screen's load belongs to the session and the load it started with.
@MainActor
struct ChallengeBoardSessionTests {
    /// Try Again is still out when alice signs out and bob signs in. bob's own load shows;
    /// alice's answer, arriving after it, changes nothing.
    @Test(arguments: ChallengeTestScreen.allCases, [false, true])
    func aRetryFromThePreviousAccountChangesNothing(screen: ChallengeTestScreen, fails: Bool) async throws {
        let host = try await ChallengeScreenHost(screen) { $0.failures = 1 }
        defer { host.close() }
        let failed = try await host.window.read(until: "Try Again", attempts: 30)
        #expect(failed.contains("Try Again"))

        host.answers.isHeld = true
        host.answers.failures = fails ? 1 : 0
        let pressed = try await host.window.activate("Try Again")
        #expect(pressed)
        await host.answers.reaches(2)
        #expect(host.answers.waiting == 1)
        host.answers.isHeld = false

        try await host.switchToBob()
        await host.answers.reaches(3)
        let loaded = try await host.window.read(until: ChallengeAnswers.bob, attempts: 30)
        #expect(loaded.contains(ChallengeAnswers.bob))

        host.answers.release()
        await host.answers.isEmptied()
        #expect(host.answers.waiting == 0)
        let later = try await host.window.read(until: ChallengeAnswers.bob, attempts: 5)
        #expect(later.contains(ChallengeAnswers.bob))
        #expect(!later.contains(ChallengeAnswers.alice))
        #expect(!later.contains("Couldn't"))
        // alice's first load and retry, bob's one load.
        #expect(host.answers.requests == 3)
    }

    /// Two loads of one session: the later one's answer stays, whichever lands last.
    @Test func aNewerLoadTakesTheOldersPlace() async throws {
        let auth = try await signedIn()
        let board = ChallengeBoardLoad("Sign-ups", style: .list)
        let gate = Signal()
        var stored: [String] = []
        let older = Task {
            await board.load(for: auth) { _ in
                await gate.wait()
                return "older"
            } store: { stored.append($0) }
        }
        await Task.yield()
        await board.load(for: auth) { _ in "newer" } store: { stored.append($0) }
        await gate.fire()
        await older.value
        #expect(stored == ["newer"])
        #expect(board.phase == .loaded)
    }

    /// Between two requests of one read. The next account is asked for nothing on the
    /// previous one's behalf.
    @Test func aReadWhoseSessionEndedAsksForNothingMore() async throws {
        let auth = try await signedIn()
        let board = ChallengeBoardLoad("Challenge", style: .form)
        var asked = 0
        await board.load(for: auth) { turn in
            asked += 1
            await auth.logout()
            await auth.login(username: "bob", password: "fixture")
            try turn.check()
            asked += 1
            return asked
        } store: { _ in Issue.record("stored another session's answer") }
        #expect(auth.username == "bob")
        #expect(asked == 1)
        #expect(board.loadedSession == nil)
    }

    /// The reader leaves before a refresh answers: not a failure, and not still loading.
    @Test func aRefreshLeftBeforeItAnswersKeepsWhatWasThere() async throws {
        let auth = try await signedIn()
        let board = ChallengeBoardLoad("Challenge", style: .form)
        await board.load(for: auth) { _ in 1 } store: { _ in }
        #expect(board.ownsRows(for: auth))
        await board.load(for: auth) { _ in throw CancellationError() } store: { (_: Int) in }
        #expect(board.phase == .loaded)
        #expect(board.refreshFailure == nil)
        #expect(board.ownsRows(for: auth))
    }

    private func signedIn() async throws -> AO3AuthService {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "fixture")
        try #require(auth.isLoggedIn)
        return auth
    }
}
#endif
