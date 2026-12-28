import OSLog
import SwiftUI

/// The account's subscriptions on Home: the last list, what went wrong since, and the
/// one retry Try Again may have running.
@MainActor
@Observable
final class HomeSubscriptionsLoader {
    struct Source {
        /// The session's generation, nil when signed out.
        let session: () -> Int?
        /// Whose list it is, nil when signed out.
        let account: () -> String?
        let fetch: () async throws -> [AO3WorkSummary]
        /// What AO3's pagination said of the list just fetched.
        let count: () -> AO3AccountListCount?
    }

    var works: [AO3WorkSummary] = []
    /// The size AO3's pagination gave the last successful load, taken from
    /// `AO3AccountListCountsCache` at that moment so the header count cannot
    /// outlive (or predate) the cards it describes.
    private(set) var listCount: AO3AccountListCount?
    /// This session's subscriptions have loaded or failed once. Until then the section
    /// shows its skeleton, not an empty state nobody has checked.
    private(set) var hasAnswer = false
    /// The first load failed and nothing was ever shown. Keeps the empty state
    /// from telling a signed-in reader they are not subscribed to anything.
    private(set) var loadFailed = false
    /// Why the last load failed, for the notice over rows still on screen.
    private(set) var refreshFailure: String?
    private var retryTask: Task<Void, Never>?
    /// The last session whose own answer, list or error, is in the state above.
    @ObservationIgnored private var answeredSession: Int?
    @ObservationIgnored private var answeredAt: ContinuousClock.Instant?
    /// The reader's own subscribes and unsubscribes when that answer was asked for.
    @ObservationIgnored private var answeredWrites = 0
    /// Whose rows are on screen.
    @ObservationIgnored private var shownAccount: String?
    /// Requests still out, by the session that sent them.
    @ObservationIgnored private var running: [Int: Int] = [:]

    var isRetrying: Bool { retryTask != nil }

    /// A second tap leaves the request that is already running alone.
    func retry(from source: Source) {
        guard retryTask == nil else { return }
        retryTask = Task {
            await load(from: source)
            // Cancelled: `cancelRetry` cleared it, and it may be a newer retry by now.
            if !Task.isCancelled { retryTask = nil }
        }
    }

    func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    /// How long Home's list stands before coming back to Home asks AO3 again. Pull to
    /// refresh always asks.
    static let freshness: Duration = .seconds(15 * 60)

    /// Coming back to Home: asks only when this session has no good answer from just now, or
    /// the reader has subscribed or unsubscribed since.
    func loadIfNeeded(from source: Source, freshness: Duration = HomeSubscriptionsLoader.freshness) async {
        if let session = source.session(), session == answeredSession, refreshFailure == nil,
           answeredWrites == AO3SubscriptionWrites.revision,
           let answeredAt, answeredAt.duration(to: .now) < freshness { return }
        await load(from: source)
    }

    /// Another account signed in without Home seeing a signed-out moment: the rows on
    /// screen are the last account's, and nothing of theirs may stay under the new one.
    private func dropAnotherAccountsRows(_ source: Source) -> Bool {
        guard let shownAccount, let account = source.account(), account != shownAccount else { return false }
        clear()
        return true
    }

    private func clear() {
        works = []
        listCount = nil
        loadFailed = false
        refreshFailure = nil
        hasAnswer = false
        shownAccount = nil
    }

    /// A retry belongs to the session that asked. If one is still signed in, it asks again,
    /// unless that session has asked already. So does an account that takes another's place.
    func sessionChanged(source: Source) {
        guard dropAnotherAccountsRows(source) || isRetrying else { return }
        if let session = source.session(), hasAsked(for: session) { return }
        cancelRetry()
        if source.session() != nil { retry(from: source) }
    }

    private func hasAsked(for session: Int) -> Bool {
        answeredSession == session || running[session, default: 0] > 0
    }

    func load(from source: Source) async {
        // No request happens when signed out, so the signed-out empty state shows
        // immediately. The next session starts unanswered.
        guard let session = source.session() else {
            clear()
            return
        }
        _ = dropAnotherAccountsRows(source)
        let result: Result<[AO3WorkSummary], any Error>
        let writes = AO3SubscriptionWrites.revision
        running[session, default: 0] += 1
        do {
            result = .success(try await source.fetch())
        } catch {
            result = .failure(error)
            Log.network.notice(
                "Subscriptions refresh failed: \(UserFacingError.message(for: error), privacy: .public)"
            )
        }
        let stillOut = running[session, default: 1] - 1
        running[session] = stillOut > 0 ? stillOut : nil
        // A cancelled load (sign-out, tab switch) is no failure, and its answer may still
        // arrive. A cancelled first load is asked again when Home comes back or the
        // session changes.
        guard !Task.isCancelled else { return }
        // Whose answer this is: a late one, list or error, must not land in another
        // session (audit A19-5). Still signed in (Verify Session moved the session on) and
        // nobody has asked for the new session: ask here, or the skeleton stays up for good
        // (audit A20-6).
        guard source.session() == session else {
            if let current = source.session(), !hasAsked(for: current) { await load(from: source) }
            return
        }
        answeredSession = session
        answeredAt = .now
        answeredWrites = writes
        switch result {
        case .success(let loaded):
            works = loaded
            shownAccount = source.account()
            listCount = source.count()
            loadFailed = false
            refreshFailure = nil
        case .failure(let error):
            // The list already on screen stays. With nothing to show, the empty state
            // says the load failed instead.
            loadFailed = works.isEmpty
            // Kept either way: updates from mail can be on screen without the account's list.
            refreshFailure = UserFacingError.message(for: error)
        }
        hasAnswer = true
    }
}
