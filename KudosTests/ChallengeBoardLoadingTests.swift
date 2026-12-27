import Testing
@testable import Kudos

/// What a challenge list shows while AO3 is read. `ChallengeBoardLoadSections` switches
/// on `presentation`; these are the loads that switch is given. Nothing here signs in.
@MainActor
struct ChallengeBoardLoadingTests {
    @Test func aFirstLoadIsTheSkeletonAndARefreshKeepsTheRows() {
        let board = ChallengeBoardLoad("Sign-ups", style: .list)
        // Idle is the load that is about to start, not an empty page.
        #expect(board.presentation == .skeleton)

        board.phase = .loading
        #expect(board.presentation == .skeleton)
        #expect(!board.hasContent)

        board.phase = .loaded
        #expect(board.presentation == .content(refreshFailure: nil))
        #expect(board.hasContent)

        // Pull to refresh, and Load more, leave the pages on screen.
        board.phase = .loading
        #expect(board.presentation == .content(refreshFailure: nil))

        board.phase = .failed("offline")
        #expect(board.presentation == .content(refreshFailure: "offline"))
        #expect(board.handoffPhase == .loaded)
    }

    @Test func aFailedFirstLoadIsTheCardNotARefreshNotice() {
        let board = ChallengeBoardLoad("Assignments", style: .list)
        board.phase = .loading
        board.phase = .failed("Sign in to AO3 to view assignments.")
        #expect(board.presentation == .failure("Sign in to AO3 to view assignments."))
        #expect(board.refreshFailure == nil)
        #expect(!board.hasContent)
    }

    @Test func anotherAccountForgetsTheSkeletonAndTheRows() {
        let board = ChallengeBoardLoad("Moderation", style: .list)
        board.phase = .loaded
        board.handoff.noteSkeletonPainted()
        let previous = ObjectIdentifier(board.handoff)

        board.forget()

        #expect(board.phase == .idle)
        #expect(!board.hasContent)
        #expect(board.presentation == .skeleton)
        #expect(ObjectIdentifier(board.handoff) != previous)
        #expect(!board.handoff.skeletonDidShow)
    }

    /// A load that lands before the skeleton is painted does not fade. One that
    /// painted does, which is the opacity `ChallengeBoardArriving` reads.
    @Test func savedRowsDoNotFadeAndAShownSkeletonDoes() {
        let fast = ChallengeBoardLoad("Tag set", style: .list)
        fast.phase = .loading
        fast.handoff.phaseBecame(.loading, waitingOnAO3: false)
        fast.phase = .loaded
        fast.handoff.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(fast.handoff.stage(for: fast.handoffPhase) == .settled)

        let slow = ChallengeBoardLoad("Prompts", style: .cards)
        slow.phase = .loading
        slow.handoff.phaseBecame(.loading, waitingOnAO3: false)
        slow.handoff.noteSkeletonPainted()
        slow.phase = .loaded
        slow.handoff.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(slow.handoff.stage(for: slow.handoffPhase) == .fading)
        #expect(slow.handoff.visual(phase: slow.handoffPhase, reduceMotion: true).contentOpacity < 1)
    }

    /// The list pass calls `showsRows` and `shown`. Signed out, and a generation
    /// that has not loaded, are not a content pass.
    @Test func anotherSessionsRowsAreNotDrawn() {
        let rows = ChallengeBoardPresentation.content(refreshFailure: nil)
        let signedOut = ChallengeBoardSessionStep.needsSignIn
        #expect(!ChallengeBoardLoad.showsRows(
            loadedGeneration: 4, sessionGeneration: 4, isLoggedIn: false
        ))
        #expect(!ChallengeBoardLoad.showsRows(
            loadedGeneration: 4, sessionGeneration: 5, isLoggedIn: true
        ))
        #expect(ChallengeBoardLoad.showsRows(
            loadedGeneration: 5, sessionGeneration: 5, isLoggedIn: true
        ))
        #expect(ChallengeBoardLoad.shown(rows, ownsRows: false, signedOutMessage: nil) == .skeleton)
        #expect(ChallengeBoardLoad.shown(rows, ownsRows: true, signedOutMessage: signedOut) == .failure(signedOut))
        #expect(ChallengeBoardLoad.shown(.skeleton, ownsRows: false, signedOutMessage: signedOut) == .skeleton)
        #expect(
            ChallengeBoardLoad.shown(.content(refreshFailure: "offline"), ownsRows: true, signedOutMessage: nil)
                == .content(refreshFailure: "offline")
        )
    }

    /// Sign-ups, maintainers, settings and the sign-up form call `sessionStep`.
    /// A reappearance does not refetch. Signed out does not fetch.
    @Test func aReappearanceDoesNotRefetchAndSignedOutDoesNot() {
        let message = ChallengeBoardSessionStep.needsSignIn
        #expect(ChallengeBoardLoad.sessionStep(
            loadedGeneration: 5, sessionGeneration: 5, isLoggedIn: true, signedOutMessage: message
        ) == .keep)
        #expect(ChallengeBoardLoad.sessionStep(
            loadedGeneration: nil, sessionGeneration: 5, isLoggedIn: true, signedOutMessage: message
        ) == .reload)
        #expect(ChallengeBoardLoad.sessionStep(
            loadedGeneration: 4, sessionGeneration: 5, isLoggedIn: true, signedOutMessage: message
        ) == .reload)
        #expect(ChallengeBoardLoad.sessionStep(
            loadedGeneration: 4, sessionGeneration: 5, isLoggedIn: false, signedOutMessage: message
        ) == .signedOut(message))
        #expect(!ChallengeBoardLoad.shouldFetch(
            loadedGeneration: nil, sessionGeneration: 5, isLoggedIn: false
        ))
        #expect(ChallengeBoardLoad.shouldFetch(
            loadedGeneration: nil, sessionGeneration: 5, isLoggedIn: true
        ))
    }
}
