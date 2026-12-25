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

    /// A retry belongs to the session that asked. If one is still signed in, it asks again.
    func sessionChanged(source: Source) {
        guard isRetrying else { return }
        cancelRetry()
        if source.session() != nil { retry(from: source) }
    }

    func load(from source: Source) async {
        // No request happens when signed out, so the signed-out empty state shows
        // immediately. The next session starts unanswered.
        guard let session = source.session() else {
            works = []
            listCount = nil
            loadFailed = false
            refreshFailure = nil
            hasAnswer = false
            return
        }
        let result: Result<[AO3WorkSummary], any Error>
        do {
            result = .success(try await source.fetch())
        } catch {
            result = .failure(error)
            Log.network.notice(
                "Subscriptions refresh failed: \(UserFacingError.message(for: error), privacy: .public)"
            )
        }
        // A cancelled load (sign-out, tab switch) is no failure, and its answer may still
        // arrive. A cancelled first load is asked again when Home comes back or the
        // session changes.
        guard !Task.isCancelled else { return }
        // Whose answer this is: a late one, list or error, must not land in another
        // session (audit A19-5). Still signed in (Verify Session moved the session on):
        // nothing else would ask again, and the skeleton stayed up for good (audit A20-6).
        guard source.session() == session else {
            if source.session() != nil { await load(from: source) }
            return
        }
        switch result {
        case .success(let loaded):
            works = loaded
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
