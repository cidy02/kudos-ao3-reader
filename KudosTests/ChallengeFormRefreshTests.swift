#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// Pull to refresh on a form the reader can edit.
@MainActor
struct ChallengeFormRefreshTests {
    enum Edit: CaseIterable { case none, beforeTheRefresh, duringTheRefresh }

    /// The reader's text stays, whether it was typed before the refresh or while it was
    /// out. A sign-up nobody touched takes what AO3 has now.
    @Test(arguments: Edit.allCases)
    func aRefreshKeepsWhatTheReaderTyped(edit: Edit) async throws {
        try await refresh(.signUp, edit: edit) { host in try host.type("Snowfall") } check: { page in
            #expect(page.contains("Snowfall") == (edit != .none))
        }
    }

    /// The same for the settings a maintainer edits: "Set" gives the opening date a value.
    @Test(arguments: Edit.allCases)
    func aRefreshKeepsTheDateAMaintainerSet(edit: Edit) async throws {
        try await refresh(.settingsEdit, edit: edit) { host in
            let pressed = try await host.window.activate("Set")
            #expect(pressed)
        } check: { _ in }
    }

    private func refresh(
        _ screen: ChallengeTestScreen, edit: Edit,
        change: (ChallengeScreenHost) async throws -> Void,
        check: (SweepSurface) -> Void
    ) async throws {
        let host = try await ChallengeScreenHost(screen)
        defer { host.close() }
        let first = try await host.window.read(until: "Elmwood", attempts: 30)
        #expect(first.contains("Elmwood"))
        // Past the skeleton's fade.
        try await Task.sleep(for: .milliseconds(300))

        if edit == .beforeTheRefresh { try await change(host) }
        host.answers.word = "Rosewood"
        host.answers.isHeld = true
        try host.pullToRefresh()
        await host.answers.reaches(2)
        #expect(host.answers.waiting == 1)
        if edit == .duringTheRefresh { try await change(host) }
        host.answers.release()
        await host.answers.isEmptied()

        let kept = edit == .none ? "Rosewood" : "Elmwood"
        let dropped = edit == .none ? "Elmwood" : "Rosewood"
        let page = try await host.window.read(until: kept, attempts: 10)
        #expect(page.contains(kept))
        #expect(!page.contains(dropped))
        #expect(!page.contains("Couldn't refresh"))
        check(page)
        #expect(host.answers.requests == 2)
    }

    /// Two more ways a late copy could undo the reader: they saved while it was out, or
    /// Kudos had only added its own messages to a form they had not touched.
    @Test func aSaveBeatsAnOlderRefreshAndMessagesAreNotEdits() {
        let loaded = ChallengeTestScreen.settingsForm(closes: "Elmwood")
        let saved = ChallengeTestScreen.settingsForm(closes: "Rosewood")
        #expect(!ChallengeFormSnapshot(form: saved, loaded: loaded).takesAnswer(form: saved, loaded: saved))
        #expect(!ChallengeFormSnapshot(form: loaded, loaded: loaded).takesAnswer(form: saved, loaded: saved))

        var flagged = loaded
        flagged.fieldErrors = ["signups_close_at": "This date is before the previous deadline."]
        flagged.generalErrors = ["AO3 did not answer."]
        #expect(ChallengeFormSnapshot(form: flagged.withoutMessages, loaded: loaded)
            .takesAnswer(form: flagged.withoutMessages, loaded: loaded))

        var signUp = ChallengeTestScreen.signUpForm(fandom: "Elmwood")
        signUp.generalErrors = ["AO3 did not answer."]
        #expect(signUp.withoutMessages == ChallengeTestScreen.signUpForm(fandom: "Elmwood"))
    }
}
#endif
