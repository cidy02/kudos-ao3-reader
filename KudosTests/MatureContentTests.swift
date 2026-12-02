import Foundation
import SwiftUI
import Testing
@testable import Kudos

struct MatureContentTests {
    @Test func ratingAdultnessFailsClosedAndNormalizesCaseAndWhitespace() {
        let cases: [(rating: String?, isAdult: Bool)] = [
            ("General Audiences", false),
            ("  GENERAL   AUDIENCES\n", false),
            ("Teen And Up Audiences", false),
            ("\tteen and up audiences  ", false),
            ("Mature", true),
            (" explicit ", true),
            ("Not Rated", true),
            (nil, true),
            // Blank = not supplied yet; the gate conceals a blank remote work instead.
            ("", false),
            (" \n\t ", false),
            ("Everyone", true),
            ("General\u{00A0}Audiences", false),
            ("Teen\u{00A0}And\u{00A0}Up\u{00A0}Audiences", false),
            ("Not General Audiences", true),
            ("Teen And Up Audiences Extra", true)
        ]

        for testCase in cases {
            #expect(MatureContentRating.isAdult(testCase.rating) == testCase.isAdult)
        }
    }

    @MainActor
    @Test func savedAndRemoteWorksUseTheSharedRatingDecision() {
        let ratings = [
            "General Audiences", "Teen And Up Audiences", "Mature", "Explicit", "Not Rated", ""
        ]
        for rating in ratings {
            let saved = SavedWork(title: "Local", author: "Writer")
            saved.rating = rating
            var remote = AO3WorkSummary.subscription(id: 1, title: "Remote", authors: ["Writer"])
            remote.rating = rating

            #expect(saved.isAdult == MatureContentRating.isAdult(rating))
            #expect(remote.isAdult == saved.isAdult)
        }
    }

    /// Mail updates and scan snapshots: known by id, maybe with a rating.
    @MainActor
    @Test func idOnlyRowsOmitKnownAdultAndBlurAnUnknownRating() {
        let gate = PrivacyGate()
        #expect(gate.isHidden(remoteID: 1, rating: "Explicit", enabled: true, mode: .hide))
        #expect(!gate.isBlurred(remoteID: 1, rating: "Explicit", enabled: true, mode: .hide))
        #expect(gate.isBlurred(remoteID: 1, rating: "Not Rated", enabled: true, mode: .obscure))
        for rating in [nil, "", "  "] as [String?] {
            #expect(!gate.isHidden(remoteID: 2, rating: rating, enabled: true, mode: .hide))
            #expect(gate.isBlurred(remoteID: 2, rating: rating, enabled: true, mode: .hide))
            #expect(gate.isBlurred(remoteID: 2, rating: rating, enabled: true, mode: .obscure))
        }
        #expect(!gate.isBlurred(remoteID: 3, rating: "General Audiences", enabled: true, mode: .obscure))
        #expect(!gate.isHidden(remoteID: 1, rating: "Explicit", enabled: false, mode: .hide))
        #expect(!gate.isBlurred(remoteID: 2, rating: nil, enabled: false, mode: .obscure))
    }

    @MainActor
    @Test func remoteHideDecisionPreservesDisabledBlurAndHideSemantics() {
        var remote = AO3WorkSummary.subscription(id: 1, title: "Remote", authors: ["Writer"])
        remote.rating = "Mature"
        let gate = PrivacyGate()

        #expect(!gate.isHidden(remote, enabled: false, mode: .hide))
        #expect(!gate.isHidden(remote, enabled: true, mode: .obscure))
        #expect(gate.isHidden(remote, enabled: true, mode: .hide))
    }

    /// Sign-out and a different username both drop `revealAll` and the two id
    /// sets. Repeating the same username does not — that is a session refresh,
    /// not an account change.
    @MainActor
    @Test func signOutAndAccountChangeClearBothRevealSets() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            gate.noteSignedInAccount("alice")
            let local = SavedWork(title: "Local", author: "Writer")
            var remote = AO3WorkSummary.subscription(id: 42, title: "Remote", authors: ["Writer"])
            remote.rating = "Explicit"
            let onlyViaRevealAll = SavedWork(title: "Only via reveal all", author: "Writer")

            gate.reveal(local)
            gate.reveal(remote)
            gate.toggleRevealAll()
            #expect(gate.revealAll)
            #expect(gate.revealedIDs.contains(local.id))
            #expect(gate.isRevealed(local))
            #expect(gate.isRevealed(remote))
            #expect(gate.isRevealed(onlyViaRevealAll))

            gate.noteSignedInAccount("alice")
            #expect(gate.revealAll)
            #expect(gate.isRevealed(local))
            #expect(gate.isRevealed(remote))

            gate.noteSignedInAccount(nil)
            #expect(!gate.revealAll)
            #expect(gate.revealedIDs.isEmpty)
            #expect(!gate.isRevealed(local))
            #expect(!gate.isRevealed(remote))
            #expect(!gate.isRevealed(onlyViaRevealAll))

            gate.noteSignedInAccount("alice")
            gate.reveal(local)
            gate.reveal(remote)
            gate.toggleRevealAll()
            gate.noteSignedInAccount("bob")
            #expect(!gate.revealAll)
            #expect(gate.revealedIDs.isEmpty)
            #expect(!gate.isRevealed(local))
            #expect(!gate.isRevealed(remote))
        }
    }

    /// Reveal-all, then the same control again, returns both works to hidden
    /// and still allows a later single-work reveal.
    @MainActor
    @Test func revealAllThenRehideClearsLocalAndRemoteReveals() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let local = SavedWork(title: "Local", author: "Writer")
            var remote = AO3WorkSummary.subscription(id: 7, title: "Remote", authors: ["Writer"])
            remote.rating = "Mature"
            local.rating = "Mature"

            gate.reveal(local)
            gate.reveal(remote)
            gate.toggleRevealAll()
            #expect(gate.revealAll)
            #expect(gate.isRevealed(local))
            #expect(gate.isRevealed(remote))

            gate.toggleRevealAll()
            #expect(!gate.revealAll)
            #expect(gate.revealedIDs.isEmpty)
            #expect(!gate.isRevealed(local))
            #expect(!gate.isRevealed(remote))
            #expect(gate.isHidden(local, enabled: true, mode: .hide))
            #expect(gate.isHidden(remote, enabled: true, mode: .hide))

            gate.reveal(local)
            #expect(gate.isRevealed(local))
            #expect(!gate.isRevealed(remote))
            #expect(!gate.revealAll)
        }
    }

    /// Backgrounding re-hides every revealed work (board `Privacy`), while `.inactive`
    /// leaves reveals intact so Face ID prompts and Control Center do not immediately
    /// re-blur a work.
    @MainActor
    @Test func backgroundScenePhaseClearsRevealsWhileInactiveDoesNot() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let local = SavedWork(title: "Local", author: "Writer")
            local.rating = "Explicit"
            var remote = AO3WorkSummary.subscription(id: 99, title: "Remote", authors: ["Writer"])
            remote.rating = "Mature"

            #expect(!gate.hasActiveReveals)
            gate.reveal(local)
            #expect(gate.hasActiveReveals)
            gate.reveal(remote)
            gate.toggleRevealAll()

            gate.handleScenePhase(.active)
            gate.handleScenePhase(.inactive)
            #expect(gate.hasActiveReveals)
            #expect(gate.revealAll)
            #expect(gate.isRevealed(local))
            #expect(gate.isRevealed(remote))

            gate.handleScenePhase(.background)
            #expect(!gate.hasActiveReveals)
            #expect(!gate.revealAll)
            #expect(gate.revealedIDs.isEmpty)
            #expect(gate.revealedRemoteIDs.isEmpty)
            #expect(!gate.isRevealed(local))
            #expect(!gate.isRevealed(remote))
        }
    }

    @MainActor
    @Test func aRevealedBookAndItsRemoteTwinAreConcealedAfterBackgrounding() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let openWork = SavedWork(
                title: "Open", author: "Writer", sourceURL: "https://archiveofourown.org/works/501"
            )
            openWork.rating = "Explicit"
            var openRemoteTwin = AO3WorkSummary.subscription(id: 501, title: "Open", authors: ["Writer"])
            openRemoteTwin.rating = "Explicit"

            gate.reveal(openWork)
            #expect(!gate.isConcealed(openWork, enabled: true))
            #expect(gate.isRevealed(openRemoteTwin))
            #expect(gate.isRevealed(remoteID: 501))

            gate.handleScenePhase(.background)

            #expect(gate.isConcealed(openWork, enabled: true))
            #expect(gate.isConcealed(openRemoteTwin, enabled: true))
            #expect(!gate.isRevealed(remoteID: 501))
        }
    }

    @MainActor
    @Test func unsavedCommentsRevealSharesTheBackgroundReset() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let workID = 42
            @MainActor func isConcealed() -> Bool {
                CommentsHeaderLayout.isWorkConcealed(
                    rating: "Explicit", hideMature: true, isRevealed: gate.isRevealed(remoteID: workID)
                )
            }

            #expect(isConcealed())
            gate.reveal(remoteID: workID)
            #expect(gate.hasActiveReveals)
            #expect(!isConcealed())
            gate.handleScenePhase(.background)
            #expect(isConcealed())
        }
    }

    @MainActor
    @Test func workDetailConcealsSavedRemoteAndPairedMatureWorksAcrossLock() {
        withoutBiometricGate {
            let gate = PrivacyGate()

            // Saved work: concealed even before `localWork` resolves, reveals, then re-conceals on lock.
            let saved = SavedWork(
                title: "Explicit Saved", author: "Writer", sourceURL: "https://archiveofourown.org/works/601"
            )
            saved.rating = "Explicit"
            #expect(WorkDetailView.isConcealed(
                source: .saved(saved), localWork: nil, refreshedRemote: nil, gate: gate, enabled: true
            ))
            WorkDetailView.reveal(source: .saved(saved), localWork: nil, refreshedRemote: nil, gate: gate)
            #expect(!WorkDetailView.isConcealed(
                source: .saved(saved), localWork: saved, refreshedRemote: nil, gate: gate, enabled: true
            ))
            gate.handleScenePhase(.background)
            #expect(WorkDetailView.isConcealed(
                source: .saved(saved), localWork: saved, refreshedRemote: nil, gate: gate, enabled: true
            ))

            // Unsaved remote work: Explicit and undetermined (blank) ratings conceal until revealed.
            var remote = AO3WorkSummary.subscription(id: 602, title: "Remote Explicit", authors: ["Writer"])
            remote.rating = "Explicit"
            #expect(WorkDetailView.isConcealed(
                source: .remote(remote), localWork: nil, refreshedRemote: nil, gate: gate, enabled: true
            ))
            WorkDetailView.reveal(source: .remote(remote), localWork: nil, refreshedRemote: nil, gate: gate)
            #expect(!WorkDetailView.isConcealed(
                source: .remote(remote), localWork: nil, refreshedRemote: nil, gate: gate, enabled: true
            ))
            gate.handleScenePhase(.background)
            #expect(WorkDetailView.isConcealed(
                source: .remote(remote), localWork: nil, refreshedRemote: nil, gate: gate, enabled: true
            ))

            let unratedRemote = AO3WorkSummary.subscription(id: 603, title: "Sparse", authors: ["Writer"])
            #expect(WorkDetailView.isConcealed(
                source: .remote(unratedRemote), localWork: nil, refreshedRemote: nil, gate: gate, enabled: true
            ))
            let safeLocal = SavedWork(
                title: "Sparse", author: "Writer", sourceURL: "https://archiveofourown.org/works/603"
            )
            safeLocal.rating = "General Audiences"
            #expect(!WorkDetailView.isConcealed(
                source: .remote(unratedRemote), localWork: safeLocal, refreshedRemote: nil, gate: gate, enabled: true
            ))

            // Remote paired with local Explicit twin: one reveal unlocks both sides, lock hides both.
            var pairedRemote = AO3WorkSummary.subscription(id: 601, title: "Explicit Saved", authors: ["Writer"])
            pairedRemote.rating = "Explicit"
            #expect(WorkDetailView.isConcealed(
                source: .remote(pairedRemote), localWork: saved, refreshedRemote: nil, gate: gate, enabled: true
            ))
            WorkDetailView.reveal(source: .remote(pairedRemote), localWork: saved, refreshedRemote: nil, gate: gate)
            #expect(!WorkDetailView.isConcealed(
                source: .remote(pairedRemote), localWork: saved, refreshedRemote: nil, gate: gate, enabled: true
            ))
            #expect(gate.isRevealed(saved))
            #expect(gate.isRevealed(pairedRemote))
            gate.handleScenePhase(.background)
            #expect(WorkDetailView.isConcealed(
                source: .remote(pairedRemote), localWork: saved, refreshedRemote: nil, gate: gate, enabled: true
            ))
        }
    }
}

/// `PrivacyGate.reveal` consults this UserDefaults flag and would otherwise
/// present a system auth prompt. Tests force it off and put the previous value back.
@MainActor
private func withoutBiometricGate(_ body: () -> Void) {
    let key = "requireBiometricToReveal"
    let previous = UserDefaults.standard.object(forKey: key)
    UserDefaults.standard.set(false, forKey: key)
    defer {
        if let previous {
            UserDefaults.standard.set(previous, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    body()
}
