import Foundation
import SwiftData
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
    @Test func anUnlinkedLocalWorkWithABlankRatingStaysUncovered() {
        let gate = PrivacyGate()
        let work = SavedWork(title: "Local", author: "Writer")
        work.rating = " \t"
        for mode in MaturePrivacyMode.allCases {
            #expect(!gate.isHidden(work, enabled: true, mode: mode))
            #expect(!gate.isBlurred(work, enabled: true, mode: mode))
        }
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
    @Test(arguments: ["Explicit", "Not Rated", ""])
    func unsavedCommentsRevealSharesTheBackgroundReset(rating: String) {
        withoutBiometricGate {
            let gate = PrivacyGate()
            var remote = AO3WorkSummary.subscription(id: 42, title: "Remote", authors: [])
            remote.rating = rating
            let comments = WorkPrivacyTarget.work(CanonicalWork(local: nil, remote: remote))

            #expect(comments.concealedTarget(gate: gate, enabled: true) != nil)
            comments.reveal(using: gate)
            #expect(gate.hasActiveReveals)
            #expect(comments.concealedTarget(gate: gate, enabled: true) == nil)
            gate.handleScenePhase(.background)
            #expect(comments.concealedTarget(gate: gate, enabled: true) != nil)
        }
    }

    @MainActor
    @Test func canonicalDecisionUsesTheMoreRestrictiveRating() {
        let gate = PrivacyGate()
        let local = SavedWork(title: "Saved", author: "Writer", sourceURL: "https://archiveofourown.org/works/601")
        local.rating = "General Audiences"
        var remote = AO3WorkSummary.subscription(id: 601, title: "Saved", authors: ["Writer"])
        remote.rating = "Explicit"
        let pair = CanonicalWork(local: local, remote: remote)

        #expect(!gate.isConcealed(local, enabled: true))
        #expect(gate.isConcealed(pair, enabled: true))
        #expect(!gate.isConcealed(pair, enabled: false))

        remote.rating = ""
        #expect(!gate.isConcealed(CanonicalWork(local: local, remote: remote), enabled: true))
    }

    @MainActor
    @Test func anAO3CopyWithoutARatingNeedsAReveal() {
        let gate = PrivacyGate()
        let local = SavedWork(title: "Sparse", author: "Writer", sourceURL: "https://archiveofourown.org/works/90")
        local.rating = ""
        #expect(gate.isConcealed(local, enabled: true))
        #expect(gate.isBlurred(local, enabled: true, mode: .hide))

        var remote = AO3WorkSummary.subscription(id: 90, title: "Sparse", authors: ["Writer"])
        remote.rating = "Teen And Up Audiences"
        #expect(!gate.isConcealed(CanonicalWork(local: local, remote: remote), enabled: true))
    }

    @MainActor
    @Test func addToQueueBoundaryConcealsARehiddenTarget() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let local = SavedWork(title: "Saved", author: "Writer", sourceURL: "https://archiveofourown.org/works/602")
            local.rating = "General Audiences"
            var remote = AO3WorkSummary.subscription(id: 602, title: "Saved", authors: ["Writer"])
            remote.rating = "Explicit"
            let sheet = AddToQueueView(work: local, remote: remote)
            let target = sheet.privacyTarget

            #expect(target.concealedTarget(gate: gate, enabled: true) != nil)
            target.reveal(using: gate)
            #expect(gate.isRevealed(local))
            #expect(gate.isRevealed(remote))
            #expect(target.concealedTarget(gate: gate, enabled: true) == nil)
            gate.handleScenePhase(.background)
            #expect(target.concealedTarget(gate: gate, enabled: true) != nil)
        }
    }

    @MainActor
    @Test func serialOnlyRevealArmsTheSnapshotCover() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let draft = AO3SeriesWorkRow(serialWorkID: 18, title: "Draft", position: 1, isDraft: true)
            #expect(draft.sourceWorkID == nil)
            #expect(gate.isConcealed(draft, enabled: true))

            gate.reveal(draft)
            #expect(gate.revealedIDs.isEmpty)
            #expect(gate.revealedRemoteIDs.isEmpty)
            #expect(gate.hasActiveReveals)
            #expect(!gate.isConcealed(draft, enabled: true))

            gate.handleScenePhase(.background)
            #expect(!gate.hasActiveReveals)
            #expect(gate.isConcealed(draft, enabled: true))
        }
    }

    /// Owner decision 2026-12-02 (T-600 review 4): a writer's own manuscript is covered only by a rating
    /// known to be adult. A linked one whose rating is not known here (signed out) is treated like an
    /// unlinked manuscript, since the Studio list names it anyway.
    @MainActor
    @Test func aWritersOwnManuscriptIsCoveredOnlyByAKnownAdultRating() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let gate = PrivacyGate()
        func manuscript(linkedTo id: Int, listedRating: String?) -> StudioWorkItem {
            var listed = AO3WorkSummary.subscription(id: id, title: "Mine", authors: ["Me"])
            listed.rating = listedRating ?? ""
            let local = WritingWork(
                id: UUID(), title: "Mine", ao3WorkID: id, createdAt: .now, updatedAt: .now,
                updatedBy: "test", chapterOrder: []
            )
            return StudioWorkItem(
                id: "local:\(local.id.uuidString)", localWork: local, localChapters: [], storyNotes: [],
                chapterExcerpts: [:], ao3PostedWork: listedRating.map { _ in listed }, ao3DraftWork: nil
            )
        }
        func covered(_ item: StudioWorkItem) -> Bool {
            WorkPrivacyTarget.ownManuscript(ao3ID: item.ao3WorkID, rating: item.ao3Rating, in: context)
                .concealedTarget(gate: gate, enabled: true) != nil
        }

        #expect(!covered(manuscript(linkedTo: 700, listedRating: "General Audiences")))
        #expect(covered(manuscript(linkedTo: 700, listedRating: "Explicit")))
        let signedOut = manuscript(linkedTo: 700, listedRating: nil)
        #expect(signedOut.ao3WorkID == 700 && signedOut.ao3Rating == nil)
        #expect(!covered(signedOut))
        // Elsewhere the same blank rating stays covered.
        #expect(WorkPrivacyTarget.ao3Work(id: 700, in: context).concealedTarget(gate: gate, enabled: true) != nil)

        // A library copy that knows the rating still decides.
        let saved = SavedWork(title: "Mine", author: "Me", sourceURL: "https://archiveofourown.org/works/701")
        saved.rating = "Mature"
        context.insert(saved)
        try context.save()
        #expect(covered(manuscript(linkedTo: 701, listedRating: nil)))
    }

    /// T-600 review 4: reordering keeps each covered row covered wherever it is dragged, and a covered row
    /// does not hold up Save (series) or Done (collections): its place in the order says nothing about it.
    @MainActor
    @Test func aCoveredRowMovesUnderItsCoverAndDoesNotBlockSave() {
        let gate = PrivacyGate()
        let posted = AO3SeriesWorkRow(serialWorkID: 7, title: "Posted", position: 1, rating: "General Audiences")
        let draft = AO3SeriesWorkRow(serialWorkID: 18, title: "Draft", position: 2, isDraft: true)
        var rows = [posted, draft]
        rows.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)

        #expect(rows.map(\.serialWorkID) == [18, 7])
        #expect(WorkPrivacyTarget.seriesRow(rows[0]).concealedTarget(gate: gate, enabled: true) != nil)
        #expect(WorkPrivacyTarget.seriesRow(rows[1]).concealedTarget(gate: gate, enabled: true) == nil)
        #expect(SeriesReorderView.canSave(rowCount: rows.count, isSaving: false))
        #expect(!SeriesReorderView.canSave(rowCount: rows.count, isSaving: true))
        #expect(!SeriesReorderView.canSave(rowCount: 1, isSaving: false))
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
