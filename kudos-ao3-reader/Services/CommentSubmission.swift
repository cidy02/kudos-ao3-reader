import Foundation

/// The lifecycle of one comment submission. The state machine exists to make
/// double-posting structurally impossible: a POST is attempted at most once per
/// submission; anything ambiguous routes through verification, never a blind
/// retry (see `docs/ai/COMMENTS_HANDOFF.md`).
enum CommentSubmissionPhase: Equatable {
    case idle
    /// The single POST is in flight (post button disabled).
    case submitting
    /// The POST result was ambiguous (timeout / dropped connection after send);
    /// a verification fetch is checking whether the comment actually landed.
    case verifying
    case succeeded
    /// Verification couldn't confirm either way — resubmitting stays blocked
    /// until the user explicitly retries after seeing the warning.
    case ambiguous(String)
    /// Definitive failure (AO3 rejected it / network failed before send) —
    /// nothing was posted; retrying is safe.
    case failed(String)

    var isBusy: Bool {
        self == .submitting || self == .verifying
    }
}

/// Identity of one attempted submission: where it's going plus the normalized
/// body. Two taps producing the same key are the same comment.
/// `nonisolated` value (T-659), like its `AO3CommentContext`: the store's nonisolated init
/// builds a dictionary keyed by it, which needs a nonisolated `Hashable`.
nonisolated struct CommentSubmissionKey: Hashable, Sendable {
    /// Chapter-stripped (see `dedupContext`) — not necessarily the exact
    /// `AO3CommentContext` the composer is showing; verification and draft
    /// storage must keep using their own live context, not this one.
    let context: AO3CommentContext
    let normalizedBody: String
    /// The signed-in username (guests can't post in Kudos), so an account switch
    /// mid-session never suppresses a legitimately different submission.
    let identity: String

    init(context: AO3CommentContext, body: String, identity: String) {
        self.context = Self.dedupContext(context)
        self.normalizedBody = Self.normalize(body)
        self.identity = identity
    }

    /// `postCommentReply(parentCommentID:)` and `postComment(workID:)` are
    /// both chapter-agnostic — a reply's parent id and a top-level comment's
    /// work id are all AO3 needs. Stripping `chapterID` here means the SAME
    /// logical submission gets the same key whether it was composed from an
    /// Inbox focused thread (chapter-scoped) or a work-comments screen
    /// (`.all`), so an unresolved block recorded from one surface still
    /// blocks the other instead of silently not applying.
    private static func dedupContext(_ context: AO3CommentContext) -> AO3CommentContext {
        AO3CommentContext(workID: context.workID, chapterID: nil, parentCommentID: context.parentCommentID)
    }

    /// Whitespace-insensitive, case-preserving normalization: AO3 trims and
    /// re-wraps whitespace when rendering, so byte-equality would miss real
    /// duplicates while case-folding would merge legitimately distinct edits.
    static func normalize(_ body: String) -> String {
        body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Auth-scoped record of comment submissions left unresolved by an ambiguous
/// POST outcome. `CommentSubmissionGuard` is created fresh with every
/// `CommentsModel` — a new Comments screen, a switched Reply target, or a
/// popped-and-reopened Inbox thread all recreate it — so a guard's own
/// in-memory state cannot be what keeps a duplicate POST blocked. This store
/// is the durable source of truth every guard instance reads through and
/// writes through to.
///
/// Keyed by the full `CommentSubmissionKey` (context + normalized body +
/// identity) and partitioned by `identity`, so a distinct submission (a
/// different target, or genuinely different text to the same target) can
/// proceed without disturbing an unresolved one, and one AO3 account's
/// unresolved state is neither visible to nor cleared by another's.
///
/// In-memory only, process-lifetime (same tradeoff as `CommentsModel`'s own
/// `CommentsPageCache`): comment text and submission timing are live session
/// state, not something to persist to disk, and nothing stored here is a
/// credential (no cookies/CSRF/HTML). `maxAge` bounds retention so a missed
/// resolution can't accumulate forever.
@MainActor
final class UnresolvedCommentSubmissionStore {
    struct Entry: Equatable {
        let message: String
        /// When the POST attempt that produced this entry was made — the
        /// timing anchor `verifyCommentPosted` matches candidate replies
        /// against. Re-recording the same key (e.g. a "Check Again" retry
        /// that finds it still ambiguous) keeps this original value rather
        /// than resetting it.
        let submittedAt: Date
        /// The form warned that a successful comment may be hidden from its
        /// visible thread (moderation / Anonymous Creator). Verification may
        /// find it, but absence is never authoritative while this is true.
        let commentMayBeHidden: Bool
    }

    /// The process-lifetime store production code shares across every
    /// `CommentsModel`/`CommentSubmissionGuard` and that `AO3AuthService`
    /// clears on logout/session loss. Tests construct their own instance
    /// (`CommentSubmissionGuard`'s default) so runs never share state.
    static let shared = UnresolvedCommentSubmissionStore()

    private var entriesByIdentity: [String: [CommentSubmissionKey: Entry]]
    private let maxAge: TimeInterval
    /// `@Sendable` so the nonisolated init may store it (T-659).
    private let now: @Sendable () -> Date

    // Default-constructible from a non-isolated context (e.g. as another
    // MainActor type's default parameter value) — every other member stays
    // actor-isolated, so this only defers, never bypasses, the isolation check.
    // `entriesByIdentity` is set here, not by a default value: a main-actor property's
    // default does not run in a nonisolated init under strict concurrency (T-659).
    nonisolated init(maxAge: TimeInterval = 3600, now: @escaping @Sendable () -> Date = Date.init) {
        self.entriesByIdentity = [:]
        self.maxAge = maxAge
        self.now = now
    }

    /// The unresolved entry for `key`, or nil if there isn't one or it aged out.
    func entry(for key: CommentSubmissionKey) -> Entry? {
        guard let stored = entriesByIdentity[key.identity]?[key] else { return nil }
        guard now().timeIntervalSince(stored.submittedAt) < maxAge else {
            entriesByIdentity[key.identity]?.removeValue(forKey: key)
            return nil
        }
        return stored
    }

    /// Records (or re-records) `key` as unresolved.
    func markAmbiguous(
        _ key: CommentSubmissionKey,
        message: String,
        submittedAt: Date,
        commentMayBeHidden: Bool = false
    ) {
        let existing = entriesByIdentity[key.identity]?[key]
        entriesByIdentity[key.identity, default: [:]][key] = Entry(
            message: message,
            submittedAt: existing?.submittedAt ?? submittedAt,
            commentMayBeHidden: existing?.commentMayBeHidden == true || commentMayBeHidden
        )
    }

    /// Authoritative resolution (verified success, or a definitive failure that
    /// proves nothing was posted): the block on `key` is lifted.
    func resolve(_ key: CommentSubmissionKey) {
        entriesByIdentity[key.identity]?.removeValue(forKey: key)
    }

    /// Logout / account change: `identity`'s unresolved state must not leak
    /// into, or keep blocking, whatever session follows.
    func clear(identity: String) {
        entriesByIdentity.removeValue(forKey: identity)
    }
}

/// Single-flight + recent-success guard for comment POSTs. Displays state for
/// whatever key its owning composer currently targets; the durable
/// `UnresolvedCommentSubmissionStore` (not this instance) is what actually
/// keeps an unresolved submission blocked across navigation.
///
/// Rules enforced:
/// - `begin` fails while any submission is in flight (`submitting`/`verifying`).
/// - `begin` fails for a key that already succeeded within `duplicateWindow` —
///   a re-tap after success can't re-post the same text to the same place.
/// - After an ambiguous outcome, `begin` fails for that key — even from a
///   brand-new guard instance — until `resolveAmbiguity` runs (verification),
///   keeping "retry" explicit and safe.
@MainActor
@Observable
final class CommentSubmissionGuard {
    private(set) var phase: CommentSubmissionPhase = .idle
    /// Keys that completed with a verified success, with when. Instance-local
    /// (not durable) — this dedup window is a courtesy against a fast re-tap,
    /// not a correctness invariant like the unresolved-submission block.
    private var recentSuccesses: [CommentSubmissionKey: Date] = [:]
    /// The key this guard instance is currently displaying status for.
    private(set) var pendingKey: CommentSubmissionKey?
    /// Captured when `begin` claims the attempt, before any form GET or POST.
    /// An error handled minutes later must not move verification's time anchor.
    private var startedAt: Date?

    /// How long an identical submission stays blocked after a success. Long
    /// enough to cover any double-tap/re-open flow, short enough to allow a
    /// genuinely repeated (identical) comment later on purpose.
    let duplicateWindow: TimeInterval
    private let now: () -> Date
    private let store: UnresolvedCommentSubmissionStore

    init(
        duplicateWindow: TimeInterval = 300,
        now: @escaping () -> Date = Date.init,
        store: UnresolvedCommentSubmissionStore = UnresolvedCommentSubmissionStore()
    ) {
        self.duplicateWindow = duplicateWindow
        self.now = now
        self.store = store
    }

    /// The durable-store timestamp of the POST attempt behind `pendingKey`
    /// (nil once resolved/idle) — the timing evidence verification anchors to.
    var pendingSubmittedAt: Date? {
        guard let pendingKey else { return nil }
        return store.entry(for: pendingKey)?.submittedAt ?? startedAt
    }

    var pendingCommentMayBeHidden: Bool {
        guard let pendingKey else { return false }
        return store.entry(for: pendingKey)?.commentMayBeHidden ?? false
    }

    /// Re-syncs `phase`/`pendingKey` for `key` against the durable store.
    /// Call whenever the composer opens or switches targets, so a key already
    /// unresolved — from an earlier attempt, possibly by a since-recreated
    /// guard — shows its true blocked state instead of a fresh idle one.
    func adopt(_ key: CommentSubmissionKey) {
        guard !phase.isBusy else { return }
        if let entry = store.entry(for: key) {
            pendingKey = key
            startedAt = entry.submittedAt
            phase = .ambiguous(entry.message)
        } else {
            pendingKey = nil
            startedAt = nil
            phase = .idle
        }
    }

    /// Claims the right to POST `key`. Returns false (and sets a user-readable
    /// phase) when posting must not proceed.
    func begin(_ key: CommentSubmissionKey) -> Bool {
        if phase.isBusy { return false }
        if let entry = store.entry(for: key) {
            // Unresolved earlier attempt for this exact comment — verification,
            // not a second POST, is the only way forward.
            pendingKey = key
            startedAt = entry.submittedAt
            phase = .ambiguous(entry.message)
            return false
        }
        if let succeededAt = recentSuccesses[key],
           now().timeIntervalSince(succeededAt) < duplicateWindow {
            phase = .succeeded
            return false
        }
        pendingKey = key
        startedAt = now()
        phase = .submitting
        return true
    }

    /// The POST returned a definitive success (or verification found the comment).
    func succeed() {
        if let pendingKey {
            recentSuccesses[pendingKey] = now()
            store.resolve(pendingKey)
        }
        pendingKey = nil
        startedAt = nil
        phase = .succeeded
    }

    /// The POST failed before anything could have been recorded server-side
    /// (rejected by AO3, no connection, signed out). Safe to retry explicitly.
    func fail(_ message: String) {
        if let pendingKey { store.resolve(pendingKey) }
        pendingKey = nil
        startedAt = nil
        phase = .failed(message)
    }

    /// The POST's outcome is unknown (e.g. timeout after the request was sent).
    /// Keeps the key pending in the durable store; `begin` for it stays
    /// blocked for every guard instance, not just this one.
    func markAmbiguous(_ message: String, commentMayBeHidden: Bool = false) {
        guard let pendingKey else { return }
        store.markAmbiguous(
            pendingKey,
            message: message,
            submittedAt: startedAt ?? now(),
            commentMayBeHidden: commentMayBeHidden
        )
        phase = .ambiguous(message)
    }

    /// A verification pass is running for the pending ambiguous key.
    func beginVerifying() {
        phase = .verifying
    }

    /// Verification finished. `found` → success. `absent` → AO3 was checked and
    /// the comment isn't there, so the attempt is released as a definitive
    /// failure and an explicit retry becomes possible. `unknown` → stays
    /// ambiguous: resubmission remains blocked (re-posting on a guess is the
    /// double-post path); the UI offers "Check Again" instead.
    func resolveAmbiguity(_ verification: AO3AuthService.CommentVerification) {
        switch verification {
        case .found:
            succeed()
        case .absent:
            fail("The comment didn't reach AO3. You can try posting again.")
        case .unknown:
            // No key to keep blocked (shouldn't happen — verification only
            // ever runs with one pending — but a stuck `.verifying` would be
            // worse than resetting to idle if some future caller manages it).
            guard let pendingKey else {
                phase = .idle
                return
            }
            let message = "We couldn't confirm whether this posted on AO3. "
                + "Your draft is saved. Check again before re-posting."
            store.markAmbiguous(
                pendingKey,
                message: message,
                submittedAt: startedAt ?? now(),
                commentMayBeHidden: pendingCommentMayBeHidden
            )
            phase = .ambiguous(message)
        }
    }

    /// Back to rest for this guard's own display (e.g. composer dismissed
    /// after success/failure was seen, or switching to a distinct target). An
    /// unresolved store entry for `pendingKey` is untouched — `adopt` restores
    /// this or any other guard's phase from it the next time something targets
    /// that key again — so this can never silently unblock a duplicate.
    func reset() {
        guard !phase.isBusy else { return }
        pendingKey = nil
        startedAt = nil
        phase = .idle
    }

    /// Drops only this screen's presentation state when another authentication
    /// generation takes over. Any durable ambiguous entry remains owned by its
    /// original identity in `store`; a stale continuation must not keep the new
    /// account's composer permanently busy.
    func resetForAuthenticationChange() {
        pendingKey = nil
        startedAt = nil
        phase = .idle
    }
}

/// How a draft's owner is named while a session has no account name yet (a session restored
/// offline): by the session, so that it is never mistaken for another account's.
enum CommentDraftIdentity {
    static let unnamedSessionPrefix = "unknown-session:"
    /// New at every launch. The session count starts again each time the app does, so
    /// "session 1" of an earlier launch may have been another account's, and the drafts
    /// left under it were handed to whoever was named as session 1 this time (audit A30-2).
    /// ponytail: a draft typed in a launch that never learns the account's name stays on
    /// disk and is not shown again. To carry it to the next launch, keep an owner token
    /// with the stored session and change it at every sign-in and sign-out.
    private static let launch = UUID().uuidString
    static func unnamedSession(_ generation: Int) -> String {
        "\(unnamedSessionPrefix)\(launch):\(generation)"
    }

    static func isUnnamed(_ identity: String) -> Bool { identity.hasPrefix(unnamedSessionPrefix) }
    static func isUnnamedInThisLaunch(_ identity: String) -> Bool {
        identity.hasPrefix("\(unnamedSessionPrefix)\(launch):")
    }
}

/// Per-context comment drafts, persisted so nothing typed is lost to a dismissal,
/// an app exit, or an offline gap. Cleared only on *verified* success.
/// One exception, chosen over handing a draft to the wrong account: a draft typed while
/// the session had no account name, in a launch that ended before it got one, is kept
/// on disk but not shown again (`CommentDraftIdentity`).
///
/// **Old drafts (T-692).** Builds before drafts had an owner filed them by place alone
/// (`w1-c0-p0`). Such a draft is shown to whoever opens that place and has no draft of their
/// own there, until one account takes it: an edit, a send or a clear by a named account moves
/// it to that account. Opening it and closing it again takes nothing, for anyone. A session with no name yet cannot be given it for good,
/// so its edits go under the session and the original is only held for it (`heldKey`): it
/// goes with the edits when the session gets its name, and is free again at the next launch
/// if it never does. The hold keeps the text it was taken on, and lasts only while the old
/// draft still says that: one a sync puts there later is free, and never removed by the hold.
/// Signed out, its edits go under the signed-out key, never shown to an account, and the
/// original stays for any.
@MainActor
final class CommentDraftStore {
    private let defaults: UserDefaults
    private let storageKey = "ao3CommentDrafts"
    /// Old key → the unnamed session that edited or sent that draft, and the draft's text then,
    /// stored as `[holder, text]`. Device-local.
    private let heldKey = "ao3CommentDraftsHeldForSession"

    private struct Hold: Equatable {
        let holder: String
        let text: String
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func oldKey(for context: AO3CommentContext) -> String {
        "w\(context.workID)-c\(context.chapterID ?? 0)-p\(context.parentCommentID ?? 0)"
    }

    private func key(for context: AO3CommentContext, identity: String) -> String {
        "\(identity)|\(oldKey(for: context))"
    }

    func draft(for context: AO3CommentContext, identity: String = "") -> String {
        let all = drafts()
        if let own = all[key(for: context, identity: identity)] { return own }
        let old = oldKey(for: context)
        return isOldDraftFree(old, for: identity, in: all) ? all[old] ?? "" : ""
    }

    /// Whether what `draft(for:identity:)` returns is, or came from, a draft with no owner.
    /// The composer passes this back when it saves, so an old draft that was never on screen
    /// (the account had its own) is never taken for one the reader edited or cleared.
    func showsOldDraft(for context: AO3CommentContext, identity: String) -> Bool {
        let all = drafts()
        let old = oldKey(for: context)
        guard all[old] != nil else { return false }
        if holder(of: old, in: all) == identity { return true }
        return all[key(for: context, identity: identity)] == nil && isOldDraftFree(old, for: identity, in: all)
    }

    /// The old draft's text, when `showsOldDraft`. A session it is held for is shown its own
    /// edits of it, so this is not always the text on screen.
    func shownOldDraft(for context: AO3CommentContext, identity: String) -> String? {
        showsOldDraft(for: context, identity: identity) ? drafts()[oldKey(for: context)] : nil
    }

    private func isOldDraftFree(_ old: String, for identity: String, in all: [String: String]) -> Bool {
        guard let holder = holder(of: old, in: all), holder != identity else { return true }
        return !CommentDraftIdentity.isUnnamedInThisLaunch(holder)
    }

    /// Who holds the old draft at `old`, while it still says what it said when they took it.
    private func holder(of old: String, in all: [String: String]) -> String? {
        guard let hold = held()[old], all[old] == hold.text else { return nil }
        return hold.holder
    }

    /// Hands every draft filed under one identity to another. Where the other already has a
    /// different draft for the same place both are kept, the moved one first: it is the one
    /// just typed, and nothing typed is thrown away.
    func move(from old: String, to new: String) {
        guard old != new else { return }
        var all = drafts()
        let prefix = old + "|"
        var changed = false
        for (key, text) in all where key.hasPrefix(prefix) {
            let moved = new + "|" + key.dropFirst(prefix.count)
            if let existing = all[moved], existing != text {
                all[moved] = text + "\n\n" + existing
            } else {
                all[moved] = text
            }
            all.removeValue(forKey: key)
            changed = true
        }
        // The originals of the old drafts this session edited follow their edits, while they
        // still say what the session took. Another text there now was never on its screen.
        var holders = held()
        for (place, hold) in holders where hold.holder == old {
            if all[place] != hold.text {
                holders[place] = nil
            } else if CommentDraftIdentity.isUnnamed(new) {
                holders[place] = Hold(holder: new, text: hold.text)
            } else {
                holders[place] = nil
                all[place] = nil
            }
            changed = true
        }
        if changed {
            defaults.set(all, forKey: storageKey)
            setHeld(holders)
        }
    }

    /// `takingOld`: the old draft's text as the composer loaded it (`shownOldDraft`). The old
    /// draft is taken or removed only while it still holds that text: one a sync brought in
    /// since was never on screen, and is left alone.
    /// `sending`: it is about to be posted, which takes the draft even if it was not changed.
    /// Returns the old draft's text as this save leaves it, for the composer to pass next time,
    /// or nil once nothing it holds is the composer's to take.
    @discardableResult
    func save(
        _ text: String, for context: AO3CommentContext, identity: String = "",
        takingOld loadedOld: String? = nil, sending: Bool = false
    ) -> String? {
        var all = drafts()
        let own = key(for: context, identity: identity)
        let old = oldKey(for: context)
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let takingOld = loadedOld != nil && all[old] == loadedOld
        if loadedOld != nil, !takingOld, held()[old]?.holder == identity {
            // Held for edits made from another text: the one there now is not theirs to take.
            var holders = held()
            holders[old] = nil
            setHeld(holders)
        }
        if takingOld, identity.isEmpty, let original = all[old] {
            // Signed out: there is no account to give it to, and what is typed signed out is
            // never shown to one. The edits go under the signed-out key; the old draft stays
            // as it was, where any account will find it.
            guard sending || all[own] != nil || text != original else { return original }
            all[own] = isEmpty ? nil : text
            defaults.set(all, forKey: storageKey)
            return nil
        }
        if takingOld, let original = all[old] {
            // Unchanged and not sent: the composer was only opened and closed, which takes
            // nothing, named or not. Only an edit, a clear or a send takes the old draft.
            guard sending || all[own] != nil || text != original else { return original }
            var holders = held()
            if CommentDraftIdentity.isUnnamed(identity), !isEmpty {
                holders[old] = Hold(holder: identity, text: original)
            } else {
                all[old] = nil
                holders[old] = nil
            }
            setHeld(holders)
        }
        all[own] = isEmpty ? nil : text
        defaults.set(all, forKey: storageKey)
        return takingOld ? all[old] : nil
    }

    /// A verified post is work/parent-scoped on AO3, so clear every chapter
    /// variant of that same account's draft rather than leaving a stale sibling.
    /// An old draft goes too when this identity had taken it, or when it is the very text
    /// that was posted (keeping it would invite a double post); one that says something else
    /// is kept.
    func clearVariants(for context: AO3CommentContext, identity: String, sentBody: String? = nil) {
        var all = drafts()
        var holders = held()
        let place = "w\(context.workID)-"
        let suffix = "-p\(context.parentCommentID ?? 0)"
        let sent = sentBody.map(CommentSubmissionKey.normalize)
        for (key, text) in all where key.hasSuffix(suffix) {
            let isOwn = key.hasPrefix("\(identity)|\(place)")
            let isHeld = holders[key].map { $0.holder == identity && $0.text == text } ?? false
            let isTakenOld = key.hasPrefix(place) && (isHeld
                || (isOldDraftFree(key, for: identity, in: all) && CommentSubmissionKey.normalize(text) == sent))
            if holders[key]?.holder == identity, !isHeld { holders[key] = nil }
            guard isOwn || isTakenOld else { continue }
            all[key] = nil
            holders[key] = nil
        }
        defaults.set(all, forKey: storageKey)
        setHeld(holders)
    }

    /// A hold stored without its text (an earlier test build) is not read: the draft is free.
    private func held() -> [String: Hold] {
        let stored = defaults.dictionary(forKey: heldKey) as? [String: [String]] ?? [:]
        return stored.compactMapValues { pair in
            pair.count == 2 ? Hold(holder: pair[0], text: pair[1]) : nil
        }
    }

    /// Writes only a change: most saves have none, and every write wakes the settings observer.
    private func setHeld(_ holders: [String: Hold]) {
        guard holders != held() else { return }
        defaults.set(holders.mapValues { [$0.holder, $0.text] }, forKey: heldKey)
    }

    private func drafts() -> [String: String] {
        defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
    }
}
