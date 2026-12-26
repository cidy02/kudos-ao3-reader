import Foundation
import Testing
import WebKit
@testable import Kudos

/// The duplicate-post prevention state machine: a POST can begin at most once
/// per identical submission, ambiguity blocks resubmission until verification,
/// and drafts survive everything short of verified success.
@MainActor
struct CommentSubmissionTests {

    private func key(
        body: String = "Great chapter!",
        parent: Int? = nil,
        identity: String = "reader"
    ) -> CommentSubmissionKey {
        CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: parent),
            body: body,
            identity: identity
        )
    }

    // MARK: Key normalization

    @Test func keysNormalizeWhitespaceButPreserveCase() {
        #expect(key(body: "Great   chapter!\n") == key(body: "Great chapter!"))
        #expect(key(body: "great chapter!") != key(body: "Great chapter!"))
        #expect(key(body: "Great chapter!", parent: 5) != key(body: "Great chapter!"))
        #expect(key(identity: "a") != key(identity: "b"))
    }

    /// `postCommentReply`/`postComment` don't take a chapter — the same
    /// logical reply composed from an Inbox focused thread (chapter-scoped)
    /// and from a work-comments screen (`.all`, no chapter) must dedup to the
    /// same key, or an unresolved block recorded on one surface silently
    /// wouldn't apply on the other.
    @Test func keysIgnoreChapterScopeForTheSameParentAndBody() {
        let chapterScoped = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5),
            body: "Great chapter!", identity: "reader"
        )
        let workScoped = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: nil, parentCommentID: 5),
            body: "Great chapter!", identity: "reader"
        )
        #expect(chapterScoped == workScoped)

        let differentChapter = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 3, parentCommentID: 5),
            body: "Great chapter!", identity: "reader"
        )
        #expect(chapterScoped == differentChapter)

        // Top-level (no parent) keys are equally chapter-agnostic.
        let topLevelChapterScoped = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: nil),
            body: "Loved it!", identity: "reader"
        )
        let topLevelWorkScoped = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: nil, parentCommentID: nil),
            body: "Loved it!", identity: "reader"
        )
        #expect(topLevelChapterScoped == topLevelWorkScoped)
    }

    // MARK: Single flight

    @Test func secondBeginWhileInFlightIsRejected() {
        let guardrail = CommentSubmissionGuard()
        #expect(guardrail.begin(key()))
        // A rapid second tap — same or different content — cannot start a POST.
        #expect(!guardrail.begin(key()))
        #expect(!guardrail.begin(key(body: "Other text")))
        #expect(guardrail.phase == .submitting)
    }

    @Test func identicalSubmissionAfterSuccessIsBlockedInsideWindow() {
        var now = Date(timeIntervalSince1970: 1_000)
        let guardrail = CommentSubmissionGuard(duplicateWindow: 300, now: { now })

        #expect(guardrail.begin(key()))
        guardrail.succeed()
        #expect(guardrail.phase == .succeeded)

        // Re-tapping Post with the same text right away: blocked, reads as done.
        #expect(!guardrail.begin(key()))

        // A different comment is fine immediately.
        #expect(guardrail.begin(key(body: "A second, different thought.")))
        guardrail.succeed()

        // And the identical text becomes postable again once the window passes
        // (deliberate repeat, e.g. "🧡" on every chapter).
        now = now.addingTimeInterval(301)
        #expect(guardrail.begin(key()))
    }

    // MARK: Ambiguity → verification

    @Test func ambiguousOutcomeBlocksResubmitUntilResolved() {
        let guardrail = CommentSubmissionGuard()
        #expect(guardrail.begin(key()))
        guardrail.markAmbiguous("Connection dropped.")

        // The same submission cannot be re-POSTed while unresolved.
        #expect(!guardrail.begin(key()))

        guardrail.beginVerifying()
        #expect(guardrail.phase == .verifying)
        #expect(!guardrail.begin(key()))

        // Verification found the comment on AO3 → success; still no re-POST.
        guardrail.resolveAmbiguity(.found)
        #expect(guardrail.phase == .succeeded)
        #expect(!guardrail.begin(key()))
    }

    @Test func verifiedAbsenceReleasesAsFailureAllowingExplicitRetry() {
        let guardrail = CommentSubmissionGuard()
        #expect(guardrail.begin(key()))
        guardrail.markAmbiguous("Connection dropped.")
        guardrail.beginVerifying()
        guardrail.resolveAmbiguity(.absent)

        guard case .failed = guardrail.phase else {
            Issue.record("expected .failed, got \(String(describing: guardrail.phase))")
            return
        }
        // Verification says it never landed → an explicit retry may POST again.
        #expect(guardrail.begin(key()))
    }

    @Test func unknownVerificationKeepsResubmissionBlocked() {
        let guardrail = CommentSubmissionGuard()
        #expect(guardrail.begin(key()))
        guardrail.markAmbiguous("Connection dropped.")
        guardrail.beginVerifying()
        // Couldn't reach AO3 to check — this must NOT unlock a re-POST.
        guardrail.resolveAmbiguity(.unknown)

        guard case .ambiguous = guardrail.phase else {
            Issue.record("expected .ambiguous, got \(String(describing: guardrail.phase))")
            return
        }
        #expect(!guardrail.begin(key()))

        // A later check that definitively finds it resolves to success.
        guardrail.beginVerifying()
        guardrail.resolveAmbiguity(.found)
        #expect(guardrail.phase == .succeeded)
        #expect(!guardrail.begin(key()))
    }

    @Test func hiddenCommentEvidenceSurvivesGuardRecreationAndUnknownRecheck() {
        let store = UnresolvedCommentSubmissionStore()
        let pending = key()
        let original = CommentSubmissionGuard(store: store)
        #expect(original.begin(pending))
        original.markAmbiguous(
            "AO3 did not confirm the post.", commentMayBeHidden: true
        )
        #expect(original.pendingCommentMayBeHidden)

        let reopened = CommentSubmissionGuard(store: store)
        reopened.adopt(pending)
        #expect(reopened.pendingCommentMayBeHidden)
        reopened.beginVerifying()
        reopened.resolveAmbiguity(.unknown)

        #expect(reopened.pendingCommentMayBeHidden)
        #expect(!CommentSubmissionGuard(store: store).begin(pending))
    }

    @Test func definitiveFailureAllowsRetry() {
        let guardrail = CommentSubmissionGuard()
        #expect(guardrail.begin(key()))
        guardrail.fail("AO3 rejected the comment.")
        #expect(guardrail.begin(key()))
    }

    // MARK: Durable unresolved-submission store (T91-RF2)
    //
    // `CommentSubmissionGuard.begin`/`markAmbiguous`/etc. above exercise one
    // long-lived guard instance. In the app, `CommentsModel` — and the guard
    // it owns — is recreated on target switches, popping back to Inbox and
    // reopening, and Comments-screen recreation in general; only a store that
    // outlives any one guard instance can keep an unresolved submission
    // blocked through that. These tests construct a fresh guard per "screen"
    // the way `CommentsModel` would, sharing one store the way the app shares
    // `UnresolvedCommentSubmissionStore.shared`.

    @Test func distinctTargetProceedsWithoutErasingAnUnresolvedOne() {
        let store = UnresolvedCommentSubmissionStore()
        let keyA = key(parent: 5)
        let keyB = key(parent: 6)

        let guardA = CommentSubmissionGuard(store: store)
        #expect(guardA.begin(keyA))
        guardA.markAmbiguous("Connection dropped.")

        // A distinct target (different parent → different key) proceeds and
        // resolves normally without touching A's entry.
        let guardB = CommentSubmissionGuard(store: store)
        guardB.adopt(keyB)
        #expect(guardB.phase == .idle)
        #expect(guardB.begin(keyB))
        guardB.succeed()
        #expect(guardB.phase == .succeeded)

        // A → B → A: reopening on A (even via a brand-new guard, as a popped
        // and reopened Comments screen would produce) still shows it blocked.
        let guardA2 = CommentSubmissionGuard(store: store)
        guardA2.adopt(keyA)
        #expect(guardA2.phase == .ambiguous("Connection dropped."))
        #expect(!guardA2.begin(keyA))
    }

    @Test func ambiguousAPopAndReopenStaysBlocked() {
        let store = UnresolvedCommentSubmissionStore()
        let keyA = key()

        let firstScreen = CommentSubmissionGuard(store: store)
        #expect(firstScreen.begin(keyA))
        firstScreen.markAmbiguous("Connection dropped.")
        // Popping back to Inbox discards this guard instance entirely — no
        // `reset()`/`succeed()`/`fail()` call, just abandonment.

        // Reopening the same reply target creates a brand-new CommentsModel
        // (and guard) — as if the pushed CommentsView had been destroyed.
        let reopenedScreen = CommentSubmissionGuard(store: store)
        reopenedScreen.adopt(keyA)
        #expect(reopenedScreen.phase == .ambiguous("Connection dropped."))
        #expect(!reopenedScreen.begin(keyA))
    }

    @Test func modelRecreationRetainsTheGuardWhereRequired() {
        let store = UnresolvedCommentSubmissionStore()
        let keyA = key()

        let original = CommentSubmissionGuard(store: store)
        #expect(original.begin(keyA))
        original.markAmbiguous("Connection dropped.")

        // A brand-new guard for the same key (simulating `CommentsModel`
        // reconstruction) must adopt the block immediately, and `begin` must
        // reject it even without an explicit `adopt` call first.
        let recreated = CommentSubmissionGuard(store: store)
        #expect(!recreated.begin(keyA))
        if case .ambiguous = recreated.phase {} else {
            Issue.record("expected .ambiguous, got \(String(describing: recreated.phase))")
        }
    }

    @Test func resolvingOneUnresolvedKeyDoesNotAffectAnother() {
        let store = UnresolvedCommentSubmissionStore()
        let keyA = key(parent: 5)
        let keyB = key(parent: 6)

        let guardA = CommentSubmissionGuard(store: store)
        #expect(guardA.begin(keyA))
        guardA.markAmbiguous("Connection dropped.")

        let guardB = CommentSubmissionGuard(store: store)
        #expect(guardB.begin(keyB))
        guardB.markAmbiguous("Connection dropped.")

        // Verification proves A never posted — A resolves to a definitive
        // failure (explicit retry becomes possible for A only).
        guardA.resolveAmbiguity(.absent)
        #expect(guardA.begin(keyA))

        // B's entry is untouched: a fresh guard for B is still blocked.
        let guardB2 = CommentSubmissionGuard(store: store)
        #expect(!guardB2.begin(keyB))
    }

    @Test func oneAccountsUnresolvedStateIsUnavailableToAnother() {
        let store = UnresolvedCommentSubmissionStore()
        let keyAccountA = key(identity: "accountA")
        let keyAccountB = key(identity: "accountB")

        let guardA = CommentSubmissionGuard(store: store)
        #expect(guardA.begin(keyAccountA))
        guardA.markAmbiguous("Connection dropped.")

        // Same context/body, different signed-in identity: B's key is simply
        // a different key, structurally invisible to A's entry.
        let guardB = CommentSubmissionGuard(store: store)
        #expect(guardB.begin(keyAccountB))
    }

    @Test func logoutInvalidatesTheLoggedOutAccountsUnresolvedState() {
        let store = UnresolvedCommentSubmissionStore()
        let keyA = key(identity: "accountA")

        let guardA = CommentSubmissionGuard(store: store)
        #expect(guardA.begin(keyA))
        guardA.markAmbiguous("Connection dropped.")
        #expect(store.entry(for: keyA) != nil)

        // What AO3AuthService.logout()/clearStoredSession() do on sign-out.
        store.clear(identity: "accountA")
        #expect(store.entry(for: keyA) == nil)

        // A fresh guard (as a reopened composer would use) is no longer blocked.
        let afterLogout = CommentSubmissionGuard(store: store)
        #expect(afterLogout.begin(keyA))
    }

    @Test func multipleUnresolvedKeysDoNotOverwriteEachOther() {
        let store = UnresolvedCommentSubmissionStore()
        let keys = (0 ..< 3).map { key(body: "Reply #\($0)", parent: $0) }

        for (index, aKey) in keys.enumerated() {
            let guardForKey = CommentSubmissionGuard(store: store)
            #expect(guardForKey.begin(aKey))
            guardForKey.markAmbiguous("Ambiguous #\(index)")
        }

        // Every key is still independently retrievable and blocking.
        for (index, aKey) in keys.enumerated() {
            #expect(store.entry(for: aKey)?.message == "Ambiguous #\(index)")
            let guardForKey = CommentSubmissionGuard(store: store)
            #expect(!guardForKey.begin(aKey))
        }
    }

    @Test func storeMarkAmbiguousAnchorsTheOriginalSubmissionTime() {
        var now = Date(timeIntervalSince1970: 1_000)
        let store = UnresolvedCommentSubmissionStore(now: { now })
        let aKey = key()

        store.markAmbiguous(aKey, message: "First check.", submittedAt: now)
        now = now.addingTimeInterval(120)
        // A later "Check Again" re-records the same key — the timing anchor
        // for verification must stay the ORIGINAL attempt, not this retry.
        store.markAmbiguous(aKey, message: "Still checking.", submittedAt: now)

        #expect(store.entry(for: aKey)?.submittedAt == Date(timeIntervalSince1970: 1_000))
        #expect(store.entry(for: aKey)?.message == "Still checking.")
    }

    @Test func guardAnchorsSubmittedAtWhenTheAttemptBegins() {
        var now = Date(timeIntervalSince1970: 1_000)
        let store = UnresolvedCommentSubmissionStore(now: { now })
        let guardrail = CommentSubmissionGuard(now: { now }, store: store)
        let pending = key()

        #expect(guardrail.begin(pending))
        #expect(guardrail.pendingSubmittedAt == Date(timeIntervalSince1970: 1_000))
        now = now.addingTimeInterval(600)
        guardrail.markAmbiguous("The response arrived late.")

        #expect(store.entry(for: pending)?.submittedAt == Date(timeIntervalSince1970: 1_000))
        #expect(guardrail.pendingSubmittedAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func storeEntriesExpireAfterMaxAge() {
        var now = Date(timeIntervalSince1970: 1_000)
        let store = UnresolvedCommentSubmissionStore(maxAge: 60, now: { now })
        let aKey = key()

        store.markAmbiguous(aKey, message: "Ambiguous.", submittedAt: now)
        #expect(store.entry(for: aKey) != nil)

        now = now.addingTimeInterval(61)
        #expect(store.entry(for: aKey) == nil)
    }

    @Test func guardAdoptShowsIdleForAKeyTheStoreHasNoEntryFor() {
        let store = UnresolvedCommentSubmissionStore()
        let guardrail = CommentSubmissionGuard(store: store)
        guardrail.adopt(key())
        #expect(guardrail.phase == .idle)
        #expect(guardrail.pendingKey == nil)
    }

    @Test func guardAdoptNeverClobbersAnInFlightSubmission() {
        let store = UnresolvedCommentSubmissionStore()
        let guardrail = CommentSubmissionGuard(store: store)
        #expect(guardrail.begin(key()))
        #expect(guardrail.phase == .submitting)

        // Some other key becoming unresolved in the store must not interrupt
        // this guard's own in-flight POST.
        guardrail.adopt(key(body: "A different target's text", parent: 9))
        #expect(guardrail.phase == .submitting)
    }

    /// An ambiguous reply recorded from an Inbox focused thread (`.byChapter`)
    /// must still block the identical reply attempted from the work-comments
    /// screen (`.all`) — the two surfaces produce different `AO3CommentContext`
    /// values but must dedup to the same `CommentSubmissionKey`.
    @Test func unresolvedBlockFollowsTheSameReplyAcrossChapterScopes() {
        let store = UnresolvedCommentSubmissionStore()
        let fromInbox = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5),
            body: "Great chapter!", identity: "reader"
        )
        let fromWorkComments = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: nil, parentCommentID: 5),
            body: "Great chapter!", identity: "reader"
        )

        let inboxGuard = CommentSubmissionGuard(store: store)
        #expect(inboxGuard.begin(fromInbox))
        inboxGuard.markAmbiguous("Connection dropped.")

        // A fresh guard for the SAME logical reply, reached from the other
        // surface, must see it as blocked, not as a distinct submission.
        let workCommentsGuard = CommentSubmissionGuard(store: store)
        #expect(!workCommentsGuard.begin(fromWorkComments))
    }

    // MARK: Verification target (T-95 follow-up)
    //
    // `CommentsModel.reverify` ("Check Again") must authoritatively check the
    // ORIGINAL ambiguous submission, never whatever text happens to be in the
    // composer at the moment the user taps it — a "Check Again" tap after
    // editing the text would otherwise verify the wrong body, get a spurious
    // `.absent`, and erase the block on the real unresolved submission
    // (re-enabling a genuine duplicate POST for it). `CommentsModel.
    // verificationTarget` is the pure function that enforces this; it
    // deliberately has no parameter for "the composer's current text" so that
    // can't leak in by construction.

    @Test func verificationTargetsThePendingKeysBodyNeverTheComposersLiveText() {
        let pendingKey = CommentSubmissionKey(
            context: AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5),
            body: "Original ambiguous text",
            identity: "reader"
        )
        let composerContext = AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5)

        let target = CommentsModel.verificationTarget(
            pendingKey: pendingKey, composerContext: composerContext
        )
        #expect(target?.body == "Original ambiguous text")
        #expect(target?.context == composerContext)
    }

    @Test func verificationTargetIsNilWithNoPendingKey() {
        let target = CommentsModel.verificationTarget(
            pendingKey: nil, composerContext: AO3CommentContext(workID: 42)
        )
        #expect(target == nil)
    }

    /// End-to-end through the guard: begin an ambiguous reply, simulate the
    /// user editing the composer to different text (never fed into
    /// `verificationTarget`), then resolve using the target's body. The
    /// original key must be the one resolved — not some key built from the
    /// edited text — proving the fix closes the exact regression the review
    /// described.
    @Test func resolvingAfterAComposerEditStillTargetsTheOriginalSubmission() {
        let store = UnresolvedCommentSubmissionStore()
        let guardrail = CommentSubmissionGuard(store: store)
        let originalKey = key(body: "Original ambiguous text")

        #expect(guardrail.begin(originalKey))
        guardrail.markAmbiguous("Connection dropped.")

        // The user edits the composer text — a distinct, different key that
        // is NEVER passed to `verificationTarget`.
        let editedKey = key(body: "Something totally different now")
        #expect(editedKey != originalKey)

        let target = CommentsModel.verificationTarget(
            pendingKey: guardrail.pendingKey,
            composerContext: AO3CommentContext(workID: 42, chapterID: 7)
        )
        #expect(target?.body == originalKey.normalizedBody)

        // Resolving with that target's (correct) body releases the ORIGINAL
        // key, exactly as a real `.absent` verification result would.
        guardrail.resolveAmbiguity(.absent)
        #expect(store.entry(for: originalKey) == nil)
        // The edited text was never at risk of being blocked by this
        // resolution (it was never in the store to begin with) — begin for
        // it succeeds independently, confirming no cross-key confusion.
        #expect(guardrail.begin(editedKey))
    }

    @Test func verificationTargetFoundResolvesThePendingKeyToSuccess() {
        let store = UnresolvedCommentSubmissionStore()
        let guardrail = CommentSubmissionGuard(store: store)
        let pendingKey = key()
        #expect(guardrail.begin(pendingKey))
        guardrail.markAmbiguous("Connection dropped.")

        let target = CommentsModel.verificationTarget(
            pendingKey: guardrail.pendingKey,
            composerContext: AO3CommentContext(workID: 42, chapterID: 7)
        )
        #expect(target != nil)
        guardrail.resolveAmbiguity(.found)
        #expect(guardrail.phase == .succeeded)
        #expect(store.entry(for: pendingKey) == nil)
    }

    // MARK: Ambiguity classification

    @Test func onlyPossiblySentErrorsCountAsAmbiguous() {
        #expect(CommentsModel.isAmbiguousSubmitError(URLError(.timedOut)))
        #expect(CommentsModel.isAmbiguousSubmitError(URLError(.networkConnectionLost)))
        // A final-200 page with neither error nor success flash: the POST reached
        // AO3 but nothing confirms it was recorded (CAA-2).
        #expect(CommentsModel.isAmbiguousSubmitError(AO3WriteError.unconfirmed))
        // Never reached the server → nothing could have been posted.
        #expect(!CommentsModel.isAmbiguousSubmitError(URLError(.notConnectedToInternet)))
        #expect(!CommentsModel.isAmbiguousSubmitError(URLError(.cannotConnectToHost)))
        // Definitive server answers are not ambiguous.
        #expect(!CommentsModel.isAmbiguousSubmitError(AO3Error.rateLimited(retryAfter: 10)))
        #expect(!CommentsModel.isAmbiguousSubmitError(AO3WriteError.rejected("nope")))
        // Pre-POST refusals are definitive — nothing was ever sent.
        #expect(!CommentsModel.isAmbiguousSubmitError(AO3WriteError.noPseudControl))
        #expect(!CommentsModel.isAmbiguousSubmitError(AO3WriteError.noCSRFToken))
    }

    @Test func ambiguousBannerNamesTheRightAmbiguityShape() {
        let unconfirmed = CommentsModel.ambiguousSubmitMessage(for: AO3WriteError.unconfirmed)
        let dropped = CommentsModel.ambiguousSubmitMessage(for: URLError(.timedOut))
        #expect(unconfirmed.contains("didn't confirm"))
        #expect(dropped.contains("connection dropped"))
        #expect(unconfirmed != dropped)
    }

    // MARK: Drafts

    @Test func draftsPersistPerContextAndEmptySaveClears() {
        let suiteName = "CommentSubmissionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CommentDraftStore(defaults: defaults)

        let topLevel = AO3CommentContext(workID: 42, chapterID: nil)
        let reply = AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5)

        store.save("Half-typed thought…", for: topLevel)
        store.save("Reply in progress", for: reply)

        #expect(store.draft(for: topLevel) == "Half-typed thought…")
        #expect(store.draft(for: reply) == "Reply in progress")

        // Saving an effectively-empty draft removes the entry.
        store.save("   \n", for: reply)
        #expect(store.draft(for: reply).isEmpty)
    }

    /// Audits A19-7 and A20-1: a draft typed before the session had a name follows the account
    /// that verification names, and never replaces a draft that account already has.
    @Test func anUnnamedSessionsDraftsMoveToTheAccountThatIsThenNamed() {
        let suiteName = "CommentSubmissionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CommentDraftStore(defaults: defaults)
        let chapter = AO3CommentContext(workID: 42, chapterID: 7)
        let reply = AO3CommentContext(workID: 42, chapterID: 7, parentCommentID: 5)

        let unnamed = CommentDraftIdentity.unnamedSession(3)
        #expect(unnamed.hasPrefix(CommentDraftIdentity.unnamedSessionPrefix))
        #expect(unnamed == CommentDraftIdentity.unnamedSession(3))
        #expect(unnamed != CommentDraftIdentity.unnamedSession(4))
        store.save("typed offline", for: chapter, identity: unnamed)
        store.save("a reply typed offline", for: reply, identity: unnamed)
        store.save("alice's own reply", for: reply, identity: "alice")
        store.save("someone else", for: chapter, identity: "bob")
        // Audit A30-2. What an earlier launch left under its own "session 3" (the count
        // starts again at each launch) may be another account's: it is not handed over.
        let earlierLaunch = AO3CommentContext(workID: 43, chapterID: 1)
        store.save("another launch's session 3", for: earlierLaunch, identity: "unknown-session:3")

        store.move(from: unnamed, to: "alice")

        #expect(store.draft(for: chapter, identity: "alice") == "typed offline")
        // Both kept where the account already had a draft there, the one just typed first.
        #expect(store.draft(for: reply, identity: "alice") == "a reply typed offline\n\nalice's own reply")
        #expect(store.draft(for: chapter, identity: unnamed).isEmpty)
        #expect(store.draft(for: reply, identity: unnamed).isEmpty)
        #expect(store.draft(for: chapter, identity: "bob") == "someone else")
        #expect(store.draft(for: earlierLaunch, identity: "alice").isEmpty)
        #expect(store.draft(for: earlierLaunch, identity: "unknown-session:3") == "another launch's session 3")
    }

    @Test func draftsAreAccountScopedAndVerifiedSuccessClearsChapterVariants() {
        let suiteName = "CommentSubmissionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CommentDraftStore(defaults: defaults)
        let chapter = AO3CommentContext(workID: 42, chapterID: 7)
        let all = AO3CommentContext(workID: 42, chapterID: nil)

        store.save("Alice", for: chapter, identity: "alice")
        store.save("Bob", for: chapter, identity: "bob")
        store.save("Alice all", for: all, identity: "alice")

        #expect(store.draft(for: chapter, identity: "alice") == "Alice")
        #expect(store.draft(for: chapter, identity: "bob") == "Bob")
        store.clearVariants(for: all, identity: "alice")
        #expect(store.draft(for: chapter, identity: "alice").isEmpty)
        #expect(store.draft(for: chapter, identity: "bob") == "Bob")
    }
}

/// T-692: builds before drafts had an owner filed them as `w<work>-c<chapter>-p<parent>`.
/// Everything goes through `CommentsModel`, as the composer does.
extension CommentSubmissionTests {
    private static let draftsKey = "ao3CommentDrafts"

    private struct OldDraftFixture {
        let defaults: UserDefaults
        let suiteName: String
        let workID: Int
        var oldKey: String { "w\(workID)-c0-p0" }

        init(workID: Int, drafts: [String: String]) {
            self.workID = workID
            suiteName = "CommentSubmissionTests-old-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            defaults.set(drafts, forKey: CommentSubmissionTests.draftsKey)
        }

        var stored: [String: String] {
            defaults.dictionary(forKey: CommentSubmissionTests.draftsKey) as? [String: String] ?? [:]
        }

        @MainActor func model(
            guardStore: UnresolvedCommentSubmissionStore = .init(),
            submitter: @escaping CommentsModel.CommentSubmitter = { _, _, _, _, _, _ in },
            verifier: @escaping CommentsModel.CommentVerifier = { _, _, _, _, _, _ in .unknown }
        ) -> CommentsModel {
            CommentsModel(
                workID: workID,
                workContext: AO3CommentsWorkContext(title: "Work", authors: ["Creator"]),
                pageLoader: { _, _, _, _ in AO3CommentsPage() },
                commentSubmitter: submitter,
                commentVerifier: verifier,
                submissionGuard: CommentSubmissionGuard(store: guardStore),
                draftStore: CommentDraftStore(defaults: defaults),
                pageCache: CommentsPageCache()
            )
        }
    }

    private static func oldDraftAuth(unnamed: Bool = false) -> AO3AuthService {
        AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: NamesTheSessionValidator(),
            loginPerformer: unnamed ? NamelessLoginPerformer() : DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    @Test func anOldDraftOpensForAnAccountAndIsThenItsAlone() async {
        let fixture = OldDraftFixture(workID: 94_001, drafts: ["w94001-c0-p0": "typed before the update"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let model = fixture.model()

        await auth.login(username: "alice", password: "password")
        model.startComposer(auth: auth)
        #expect(model.composerText == "typed before the update")
        model.composerText = "typed before the update, and after"
        model.saveDraft()
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "typed before the update, and after"])

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        model.startComposer(auth: auth)
        #expect(model.composerText.isEmpty)
    }

    /// Opening the composer on an old draft and closing it (Cancel and the screen going away
    /// both save) takes nothing: the next account is still shown it. An edit still takes it.
    @Test func openingAndClosingAnOldDraftLeavesItForTheNextAccount() async {
        let fixture = OldDraftFixture(workID: 94_019, drafts: ["w94019-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let alices = fixture.model()
        alices.startComposer(auth: auth)
        #expect(alices.composerText == "old")
        alices.saveDraft()
        alices.saveDraft()
        alices.closeComposer()
        #expect(fixture.stored == [fixture.oldKey: "old"])

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        let bobs = fixture.model()
        bobs.startComposer(auth: auth)
        #expect(bobs.composerText == "old")
        bobs.saveDraft()
        bobs.closeComposer()
        #expect(fixture.stored == [fixture.oldKey: "old"])

        await auth.logout()
        await auth.login(username: "alice", password: "password")
        let alicesAgain = fixture.model()
        alicesAgain.startComposer(auth: auth)
        alicesAgain.composerText = "old, and alice's"
        alicesAgain.saveDraft()
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old, and alice's"])

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        let bobsAgain = fixture.model()
        bobsAgain.startComposer(auth: auth)
        #expect(bobsAgain.composerText.isEmpty)
    }

    /// Two composers open on the same old draft; Alice takes it in one, then Bob signs in. The
    /// other can neither save it as Bob's nor post it as him.
    @Test func aComposerStillOpenOnATakenOldDraftNeverGivesItToTheNextAccount() async {
        let fixture = OldDraftFixture(workID: 94_009, drafts: ["w94009-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        var posts = 0
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let first = fixture.model()
        let second = fixture.model(submitter: { _, _, _, _, _, _ in posts += 1 })
        first.startComposer(auth: auth)
        second.startComposer(auth: auth)
        #expect(second.composerText == "old")
        first.composerText = "old, and more"
        first.saveDraft()

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        // The composer's own autosave can fire before the screen hears of the change, and after.
        second.saveDraft()
        second.syncAuthenticationContext(auth: auth)
        #expect(second.composerContext == nil)
        #expect(second.composerText.isEmpty)
        second.saveDraft()
        await second.submit(auth: auth)
        #expect(posts == 0)
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old, and more"])
        second.startComposer(auth: auth)
        #expect(second.composerText.isEmpty)
    }

    /// Two composers open for one account. The one left untouched never writes its old copy over
    /// what was typed in the other, or back after a clear; text typed in it is saved, the last
    /// save winning.
    @Test func onlyTextTypedInAComposerReplacesANewerDraft() async {
        let fixture = OldDraftFixture(workID: 94_011, drafts: ["alice|w94011-c0-p0": "first"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let own = "alice|\(fixture.oldKey)"
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let first = fixture.model()
        let second = fixture.model()
        first.startComposer(auth: auth)
        second.startComposer(auth: auth)

        first.composerText = "first, and more"
        first.saveDraft()
        second.saveDraft()
        #expect(fixture.stored == [own: "first, and more"])

        second.composerText = "first, typed elsewhere"
        second.saveDraft()
        #expect(fixture.stored == [own: "first, typed elsewhere"])
        // Now the first one holds the old copy, though it was the one typed in before.
        first.saveDraft()
        #expect(fixture.stored == [own: "first, typed elsewhere"])

        second.composerText = ""
        second.saveDraft()
        first.saveDraft()
        #expect(fixture.stored.isEmpty)
    }

    /// The same with the second composer opened signed out: closing it must not put the draft
    /// back where any account would find it.
    @Test func aSignedOutComposerDoesNotPutBackAnOldDraftAnAccountHasTaken() async {
        let fixture = OldDraftFixture(workID: 94_010, drafts: ["w94010-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let signedOut = fixture.model()
        signedOut.startComposer(auth: auth)
        #expect(signedOut.composerText == "old")

        await auth.login(username: "alice", password: "password")
        let alices = fixture.model()
        alices.startComposer(auth: auth)
        alices.composerText = "old, and alice's"
        alices.saveDraft()
        signedOut.syncAuthenticationContext(auth: auth)
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old, and alice's"])

        await auth.logout()
        let later = fixture.model()
        later.startComposer(auth: auth)
        #expect(later.composerText.isEmpty)
        await auth.login(username: "bob", password: "password")
        let bobs = fixture.model()
        bobs.startComposer(auth: auth)
        #expect(bobs.composerText.isEmpty)
    }

    /// What the reader went on to type there is theirs: it is kept, for signed-out use only.
    @Test func textTypedSignedOutOnATakenOldDraftIsKeptSignedOutOnly() async {
        let fixture = OldDraftFixture(workID: 94_012, drafts: ["w94012-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let signedOut = fixture.model()
        signedOut.startComposer(auth: auth)
        signedOut.composerText = "old, typed signed out"

        await auth.login(username: "alice", password: "password")
        let alices = fixture.model()
        alices.startComposer(auth: auth)
        alices.composerText = "old, and alice's"
        alices.saveDraft()
        signedOut.syncAuthenticationContext(auth: auth)
        #expect(fixture.stored == [
            "alice|\(fixture.oldKey)": "old, and alice's", "|\(fixture.oldKey)": "old, typed signed out"
        ])

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        let bobs = fixture.model()
        bobs.startComposer(auth: auth)
        #expect(bobs.composerText.isEmpty)
    }

    /// Alice has taken the old draft and is still typing when a sync brings another one to the
    /// same place. She never saw it, so nothing she saves or clears may remove it.
    @Test func anOldDraftSyncedInAfterTheFirstWasTakenIsKept() async {
        let fixture = OldDraftFixture(workID: 94_013, drafts: ["w94013-c0-p0": "from phone"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let own = "alice|\(fixture.oldKey)"
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let model = fixture.model()
        model.startComposer(auth: auth)
        model.composerText = "from phone, edited"
        model.saveDraft()
        fixture.defaults.set(
            fixture.stored.merging([fixture.oldKey: "from ipad"]) { $1 }, forKey: Self.draftsKey
        )

        model.composerText = "from phone, edited twice"
        model.saveDraft()
        #expect(fixture.stored == [own: "from phone, edited twice", fixture.oldKey: "from ipad"])
        model.composerText = ""
        model.saveDraft()
        model.composerText = "again"
        model.saveDraft()
        #expect(fixture.stored == [own: "again", fixture.oldKey: "from ipad"])
    }

    /// The composer opened on one old draft, and a sync put another in its place before the
    /// first save. The reader never saw that one, so the save neither removes nor overwrites it,
    /// signed in or out, and posting leaves it too.
    @Test func anOldDraftSyncedInBeforeTheFirstSaveIsKept() async {
        let fixture = OldDraftFixture(workID: 94_015, drafts: ["w94015-c0-p0": "from phone"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let signedOut = fixture.model()
        signedOut.startComposer(auth: auth)
        #expect(signedOut.composerText == "from phone")
        await auth.login(username: "alice", password: "password")
        let alices = fixture.model()
        alices.startComposer(auth: auth)
        #expect(alices.composerText == "from phone")
        fixture.defaults.set([fixture.oldKey: "from ipad"], forKey: Self.draftsKey)

        signedOut.composerText = "from phone, typed signed out"
        signedOut.saveDraft()
        #expect(fixture.stored == ["|\(fixture.oldKey)": "from phone, typed signed out", fixture.oldKey: "from ipad"])
        alices.composerText = "from phone, edited"
        alices.saveDraft()
        #expect(fixture.stored == [
            "|\(fixture.oldKey)": "from phone, typed signed out",
            "alice|\(fixture.oldKey)": "from phone, edited",
            fixture.oldKey: "from ipad"
        ])
        await alices.submit(auth: auth)
        #expect(fixture.stored == ["|\(fixture.oldKey)": "from phone, typed signed out", fixture.oldKey: "from ipad"])
    }

    /// Where no account has taken it, an unnamed session goes on working on the old draft itself.
    @Test func anUnnamedComposerKeepsItsHoldOnAnOldDraft() async {
        let fixture = OldDraftFixture(workID: 94_014, drafts: ["w94014-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let nameless = Self.oldDraftAuth(unnamed: true)
        await nameless.login(username: "alice", password: "password")
        let unnamed = fixture.model()
        unnamed.startComposer(auth: nameless)
        unnamed.composerText = "old, three"
        unnamed.saveDraft()
        #expect(fixture.stored[fixture.oldKey] == "old")
        // Clearing the edits clears what they were made from.
        unnamed.composerText = ""
        unnamed.saveDraft()
        #expect(fixture.stored.isEmpty)
    }

    /// Text typed signed out on an old draft no account has taken is the signed-out reader's
    /// alone, like any signed-out draft: no account is shown it or can post it, and the old
    /// draft stays as it was for whoever signs in.
    @Test func textTypedSignedOutOnAnUntakenOldDraftIsNeverShownToAnAccount() async {
        let fixture = OldDraftFixture(workID: 94_016, drafts: ["w94016-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let signedOutDraft = "|\(fixture.oldKey)"
        let auth = Self.oldDraftAuth()
        let signedOut = fixture.model()
        signedOut.startComposer(auth: auth)
        #expect(signedOut.composerText == "old")
        for text in ["old, one", "old, two"] {
            signedOut.composerText = text
            signedOut.saveDraft()
            #expect(fixture.stored == [fixture.oldKey: "old", signedOutDraft: text])
        }
        signedOut.closeComposer()
        signedOut.startComposer(auth: auth)
        #expect(signedOut.composerText == "old, two")
        signedOut.closeComposer()

        var posted: [String] = []
        await auth.login(username: "alice", password: "password")
        let alices = fixture.model(submitter: { _, _, body, _, _, _ in posted.append(body) })
        alices.startComposer(auth: auth)
        #expect(alices.composerText == "old")
        await alices.submit(auth: auth)
        #expect(posted == ["old"])
        #expect(fixture.stored == [signedOutDraft: "old, two"])
    }

    @Test func anOldDraftClearedByOneAccountIsGoneForEveryone() async {
        let fixture = OldDraftFixture(workID: 94_002, drafts: ["w94002-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let model = fixture.model()
        await auth.login(username: "alice", password: "password")
        model.startComposer(auth: auth)
        model.composerText = ""
        model.saveDraft()
        #expect(fixture.stored.isEmpty)
    }

    /// The account's own draft wins, and clearing or retyping it must not take the old one,
    /// which was never on screen.
    @Test func anAccountsOwnDraftWinsAndTheOldOneIsKept() async {
        let fixture = OldDraftFixture(
            workID: 94_003, drafts: ["w94003-c0-p0": "old", "alice|w94003-c0-p0": "alice's own"]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        let model = fixture.model()
        await auth.login(username: "alice", password: "password")
        model.startComposer(auth: auth)
        #expect(model.composerText == "alice's own")
        model.composerText = ""
        model.saveDraft()
        model.composerText = "started over"
        model.saveDraft()
        #expect(fixture.stored[fixture.oldKey] == "old")
        #expect(fixture.stored["alice|\(fixture.oldKey)"] == "started over")

        // Posting her own leaves the old one, which says something else, to be opened next.
        await model.submit(auth: auth)
        #expect(fixture.stored == [fixture.oldKey: "old"])
        model.startComposer(auth: auth)
        #expect(model.composerText == "old")
    }

    @Test func openingAnOldDraftSignedOutOrUnnamedDoesNotStrandIt() async {
        let fixture = OldDraftFixture(workID: 94_004, drafts: ["w94004-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }

        let signedOut = Self.oldDraftAuth()
        let model = fixture.model()
        model.startComposer(auth: signedOut)
        #expect(model.composerText == "old")
        model.composerText = "old, edited signed out"
        model.saveDraft()
        model.closeComposer()

        let nameless = Self.oldDraftAuth(unnamed: true)
        await nameless.login(username: "alice", password: "password")
        let namelessModel = fixture.model()
        namelessModel.startComposer(auth: nameless)
        #expect(namelessModel.composerText == "old")
        namelessModel.saveDraft()
        namelessModel.closeComposer()

        let auth = Self.oldDraftAuth()
        await auth.login(username: "bob", password: "password")
        let named = fixture.model()
        named.startComposer(auth: auth)
        #expect(named.composerText == "old")
    }

    /// Edited before the session had a name: the edits and the original both go to the
    /// account that verification then names, and nobody else is shown either meanwhile.
    @Test func anOldDraftEditedByAnUnnamedSessionFollowsItsName() async {
        let fixture = OldDraftFixture(workID: 94_005, drafts: ["w94005-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let nameless = Self.oldDraftAuth(unnamed: true)
        await nameless.login(username: "alice", password: "password")
        let model = fixture.model()
        model.startComposer(auth: nameless)
        model.composerText = "old, and more"
        model.saveDraft()
        #expect(fixture.stored[fixture.oldKey] == "old")

        let auth = Self.oldDraftAuth()
        await auth.login(username: "bob", password: "password")
        let bobs = fixture.model()
        bobs.startComposer(auth: auth)
        #expect(bobs.composerText.isEmpty)

        await nameless.verifySession()
        #expect(nameless.username == "alice")
        model.startComposer(auth: nameless)
        #expect(model.composerText == "old, and more")
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old, and more"])
    }

    /// The hold is on the text the session was shown. When a sync puts another old draft in its
    /// place (another device on an older build), the session is not shown it, and getting its
    /// name neither takes it nor removes it.
    @Test func aHeldOldDraftASyncReplacedIsNeitherTakenNorRemoved() {
        let fixture = OldDraftFixture(workID: 94_017, drafts: ["w94017-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let store = CommentDraftStore(defaults: fixture.defaults)
        let context = AO3CommentContext(workID: 94_017, chapterID: nil, parentCommentID: nil)
        let session = CommentDraftIdentity.unnamedSession(1)
        store.save("old, and more", for: context, identity: session, takingOld: "old")
        #expect(fixture.stored == [fixture.oldKey: "old", "\(session)|\(fixture.oldKey)": "old, and more"])
        fixture.defaults.set(
            fixture.stored.merging([fixture.oldKey: "other"]) { $1 }, forKey: Self.draftsKey
        )

        #expect(!store.showsOldDraft(for: context, identity: session))
        #expect(store.shownOldDraft(for: context, identity: session) == nil)
        store.move(from: session, to: "alice")
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old, and more", fixture.oldKey: "other"])
    }

    /// The same when the sync lands while the session's post is on its way: the post clears
    /// what it took, not the old draft that came in meanwhile.
    @Test func postingFromAnUnnamedSessionKeepsAnOldDraftSyncedInMeanwhile() async {
        let fixture = OldDraftFixture(workID: 94_018, drafts: ["w94018-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let defaults = fixture.defaults
        let oldKey = fixture.oldKey
        var posted: [String] = []
        let nameless = Self.oldDraftAuth(unnamed: true)
        await nameless.login(username: "alice", password: "password")
        let model = fixture.model(submitter: { _, _, body, _, _, _ in
            posted.append(body)
            var all = defaults.dictionary(forKey: Self.draftsKey) as? [String: String] ?? [:]
            all[oldKey] = "other"
            defaults.set(all, forKey: Self.draftsKey)
        })
        model.startComposer(auth: nameless)
        model.composerText = "old, and more"
        model.saveDraft()
        await model.submit(auth: nameless)
        #expect(posted == ["old, and more"])
        #expect(fixture.stored == [oldKey: "other"])
    }

    /// If that session never gets a name, the hold ends with the launch.
    @Test func anEarlierLaunchsHoldFreesTheOldDraft() async {
        let fixture = OldDraftFixture(workID: 94_006, drafts: ["w94006-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        fixture.defaults.set(
            [fixture.oldKey: ["unknown-session:earlier-launch:3", "old"]], forKey: "ao3CommentDraftsHeldForSession"
        )
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let model = fixture.model()
        model.startComposer(auth: auth)
        #expect(model.composerText == "old")
    }

    /// Posted without an edit, so no save ran first.
    @Test func postingAnOldDraftUnchangedClearsIt() async {
        let fixture = OldDraftFixture(
            workID: 94_007, drafts: ["w94007-c0-p0": "old", "w94007-c7-p0": " old\n", "w94007-c8-p0": "other"]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let model = fixture.model()
        model.startComposer(auth: auth)
        await model.submit(auth: auth)
        // The same text under another chapter would be the same comment again; other text is kept.
        #expect(fixture.stored == ["w94007-c8-p0": "other"])
    }

    /// An unconfirmed post keeps its draft, for that account only, and stays blocked.
    @Test func anUnconfirmedPostOfAnOldDraftStaysBlockedAndBelongsToItsAccount() async {
        let fixture = OldDraftFixture(workID: 94_008, drafts: ["w94008-c0-p0": "old"])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let guardStore = UnresolvedCommentSubmissionStore()
        var posts = 0
        let submitter: CommentsModel.CommentSubmitter = { _, _, _, _, _, _ in
            posts += 1
            throw AO3WriteError.unconfirmed
        }
        let auth = Self.oldDraftAuth()
        await auth.login(username: "alice", password: "password")
        let first = fixture.model(guardStore: guardStore, submitter: submitter)
        first.startComposer(auth: auth)
        await first.submit(auth: auth)
        #expect(posts == 1)
        #expect(fixture.stored == ["alice|\(fixture.oldKey)": "old"])

        let second = fixture.model(guardStore: guardStore, submitter: submitter)
        second.startComposer(auth: auth)
        #expect(second.composerText == "old")
        guard case .ambiguous = second.submissionGuard.phase else {
            Issue.record("expected the unconfirmed post to stay blocked")
            return
        }
        await second.submit(auth: auth)
        #expect(posts == 1)

        await auth.logout()
        await auth.login(username: "bob", password: "password")
        let bobs = fixture.model(guardStore: guardStore, submitter: submitter)
        bobs.startComposer(auth: auth)
        #expect(bobs.composerText.isEmpty)
    }
}

/// Validation names a session that signed in without one.
private struct NamesTheSessionValidator: AO3SessionValidating {
    func validate(_ session: AO3Session) async throws -> AO3SessionValidation {
        .valid(AO3Session(username: session.username.isEmpty ? "alice" : session.username, cookies: session.cookies))
    }
}

@MainActor
private final class NamelessLoginPerformer: AO3LoginPerforming {
    lazy var webView = WKWebView()

    func login(username: String, password: String) async throws -> AO3Session {
        AO3Session(username: "", cookies: [
            AO3StoredCookie(name: "_otwarchive_session", value: "session-\(username)")
        ])
    }
}
