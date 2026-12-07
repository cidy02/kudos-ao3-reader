import Foundation

/// The newest work by one author, for artboard **1ak**'s "Newest work" line.
///
/// **Sorted by Date Posted, explicitly.** A user's works page defaults to
/// `revised_at` (Date Updated), so its first row is the most recently *edited*
/// work — a 2019 WIP touched yesterday outranks something posted last week. 1ak
/// asks for the newest work, so the request pins `work_search[sort_column]` to
/// `created_at`. Both the parameter and the default were probed against a live
/// page on 2026-09-15: the page returns 200 and reports "Date Posted" selected.
///
/// **What the line can say.** A works-page blurb carries one date, and the parser
/// stores it as `AO3WorkSummary.dateUpdated` — because that is what AO3 shows
/// there. The artboard's line reads "posted 2 Sep 2026"; the app writes "updated",
/// because it does not have the posted date and a wrong label is worse than a
/// plainer one.
///
/// Results are cached in memory for the session with a TTL, keyed by the author
/// and the session scope. The underlying HTML fetch is already cached and
/// concurrency-limited by `AO3AuthorProfileFetcher` / `AO3RequestCoordinator`;
/// this caches the *parsed* answer so redrawing a row does not re-parse ~180KB of
/// markup.
@MainActor
enum AuthorNewestWorkStore {
    /// Long enough that scrolling a list back and forth costs nothing, short
    /// enough that a newly posted work shows up in the same sitting.
    static let ttl: TimeInterval = 30 * 60

    /// `nil` work is a real answer — this author has no visible works — and is
    /// cached like any other, so an author with none is not refetched on every
    /// appearance.
    private struct Entry {
        let work: AO3WorkSummary?
        let fetchedAt: Date
    }

    private static var cache: [String: Entry] = [:]

    private static func key(_ username: String, scope: String) -> String {
        "\(scope)|\(username.lowercased())"
    }

    /// The cached answer, if one is still fresh. Returns `.some(nil)` for "fetched,
    /// and there is nothing", `nil` for "not fetched".
    static func cached(username: String, scope: String, now: Date = Date()) -> AO3WorkSummary?? {
        guard let entry = cache[key(username, scope: scope)],
              now.timeIntervalSince(entry.fetchedAt) < ttl
        else { return nil }
        return .some(entry.work)
    }

    static func store(_ work: AO3WorkSummary?, username: String, scope: String, now: Date = Date()) {
        cache[key(username, scope: scope)] = Entry(work: work, fetchedAt: now)
    }

    /// Clears everything — call when the session changes, so one account's cached
    /// answers cannot outlive it.
    static func removeAll() {
        cache.removeAll()
    }

    /// The URL 1ak's line reads: the author's works, newest-posted first.
    static func newestWorkURL(username: String) -> URL? {
        guard let route = AO3AuthorRoute(username: username) else { return nil }
        var components = URLComponents(url: route.contentURL(.works), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "work_search[sort_column]", value: "created_at")]
        return components?.url
    }

    /// Fetches and caches this author's newest work. Returns the cached answer
    /// without a request when one is fresh.
    ///
    /// Transient failures cache nothing: a 525 or a dropped connection is not
    /// evidence that an author has no works, and caching it as such would hide the
    /// line for the rest of the session. A byline with no readable works page at
    /// all is the one exception — see `FetchOutcome.unresolvable`.
    static func newestWork(
        username: String,
        auth: AO3AuthService,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> AO3WorkSummary? {
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        if let cached = cached(username: username, scope: scope) {
            return cached
        }
        _ = await fetchAndStore(username: username, auth: auth, isCurrent: isCurrent)
        return cached(username: username, scope: scope) ?? nil
    }

    /// Why one author's fetch ended. A batch needs the difference, and it is the
    /// same line `AO3InboxModel` draws for Inbox metadata hydration: a byline that
    /// has no readable page is gone for good and must not stall every author queued
    /// behind it, while offline / rate-limited / CDN / parser trouble is likely to
    /// hit the rest too, so carrying on would only multiply retries.
    private enum FetchOutcome {
        case answered
        /// No page to read — an unroutable byline or a 404. Cached as "no visible
        /// works", because for a byline with no works page that *is* the honest
        /// answer, unlike a 525, which is evidence of nothing either way.
        case unresolvable
        /// Includes cancellation: both mean stop, and neither caches anything.
        case systemicFailure
    }

    private struct PrefetchContext {
        let auth: AO3AuthService
        let scope: String
        let visibilityScope: String
        let invisible: Set<String>
        let isCurrent: @MainActor () -> Bool
        let userIDStoreDefaults: UserDefaults
        let client: AO3Client
    }

    private static func fetchAndStore(
        username: String,
        auth: AO3AuthService,
        isCurrent: @escaping @MainActor () -> Bool,
        client: AO3Client = .shared
    ) async -> FetchOutcome {
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        guard let url = newestWorkURL(username: username) else {
            store(nil, username: username, scope: scope)
            return .unresolvable
        }
        do {
            let page = try await AO3AuthorProfileFetcher.page(
                at: url,
                auth: auth,
                cacheScope: scope,
                isCurrent: isCurrent,
                client: client
            )
            let html = page.html
            let parsed = try await AO3Client.parseOffMainActor(
                label: "AuthorNewestWorkStore.parseAuthorWorksPage"
            ) {
                try AO3Client.parseAuthorWorksPage(html, page: 1)
            }
            try Task.checkCancellation()
            guard isCurrent() else { return .systemicFailure }
            store(parsed.works.first, username: username, scope: scope)
            return .answered
        } catch AO3Error.notFound {
            guard isCurrent() else { return .systemicFailure }
            store(nil, username: username, scope: scope)
            return .unresolvable
        } catch {
            return .systemicFailure
        }
    }

    /// Fetches every distinct author in the order presented by Favorites' Authors
    /// scope. Authors with a passively recorded AO3 user ID (and not marked
    /// search-invisible for this authentication scope) are queried first via one
    /// paced `/works/search` request per ≤ 25 authors (`user_ids:(N1 OR N2 …)`,
    /// sorted by Date Posted `created_at` descending, matching `newestWorkURL`,
    /// tagged `feature=favorite-authors-search`).
    ///
    /// Any author with no recorded user ID, marked search-invisible, absent from
    /// page 1 (including when `totalPages > 1` truncates results), or belonging
    /// to a batch whose search failed falls back to today's sequential per-author
    /// fetch. Maintenance, 403, 429, expired auth, and cancellation stop the
    /// batch immediately without issuing per-author fallback traffic.
    ///
    /// Returns false after a systemic failure or cancellation.
    static func prefetch(
        usernames: [String],
        auth: AO3AuthService,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        userIDStoreDefaults: UserDefaults = .standard,
        client: AO3Client = .shared
    ) async -> Bool {
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        let visibilityScope = AO3AuthorUserIDStore.visibilityScope(isLoggedIn: auth.isLoggedIn)
        var distinctUsernames: [String] = []
        var seen = Set<String>()
        for username in usernames where seen.insert(username.lowercased()).inserted {
            distinctUsernames.append(username)
        }

        let uncached = distinctUsernames.filter { cached(username: $0, scope: scope) == nil }
        guard !uncached.isEmpty else {
            return !Task.isCancelled && isCurrent()
        }

        let invisible = AO3AuthorUserIDStore.loadSearchInvisible(
            visibilityScope: visibilityScope,
            defaults: userIDStoreDefaults
        )
        let context = PrefetchContext(
            auth: auth,
            scope: scope,
            visibilityScope: visibilityScope,
            invisible: invisible,
            isCurrent: isCurrent,
            userIDStoreDefaults: userIDStoreDefaults,
            client: client
        )

        var searchableTargets: [AO3FavoriteAuthorSearch.AuthorTarget] = []
        var perAuthorUsernames: [String] = []
        for username in uncached {
            let key = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let recordedID = AO3AuthorUserIDStore.userID(forUsername: username, defaults: userIDStoreDefaults)
            if let recordedID, recordedID > 0, !invisible.contains(key) {
                searchableTargets.append(
                    AO3FavoriteAuthorSearch.AuthorTarget(username: username, userID: recordedID)
                )
            } else {
                perAuthorUsernames.append(username)
            }
        }

        for batch in AO3FavoriteAuthorSearch.batches(for: searchableTargets) {
            guard !Task.isCancelled, isCurrent() else { return false }
            if !(await runBatchedSearch(batch, context: context)) { return false }
        }

        guard await fetchPerAuthor(perAuthorUsernames, context: context) else { return false }

        return !Task.isCancelled
            && isCurrent()
            && distinctUsernames.allSatisfy { cached(username: $0, scope: scope) != nil }
    }

    private static func runBatchedSearch(
        _ batch: AO3FavoriteAuthorSearch.Batch,
        context: PrefetchContext
    ) async -> Bool {
        guard let url = AO3FavoriteAuthorSearch.searchURL(for: batch, page: 1) else {
            return await fetchPerAuthor(batch.authors.map(\.username), context: context)
        }
        let request: URLRequest?
        if context.auth.isLoggedIn {
            // Never silently downgrade a signed-in reader to anonymous search:
            // anonymous search hides restricted works and could surface a stale "newest".
            guard let authenticated = try? context.auth.authenticatedRequest(for: url) else {
                return false
            }
            request = authenticated
        } else {
            request = nil
        }

        do {
            let page = try await context.client.favoriteAuthorsSearchPage(for: batch, request: request)
            guard !Task.isCancelled, context.isCurrent() else { return false }
            let resolution = AO3FavoriteAuthorSearch.resolve(
                batch: batch,
                page: page,
                invisibleUsernames: context.invisible
            )
            for (usernameKey, work) in resolution.newestByUsername {
                store(work, username: usernameKey, scope: context.scope)
            }
            for fallbackUsername in resolution.fallbackUsernames {
                guard !Task.isCancelled, context.isCurrent() else { return false }
                if cached(username: fallbackUsername, scope: context.scope) != nil { continue }
                switch await fetchAndStore(
                    username: fallbackUsername,
                    auth: context.auth,
                    isCurrent: context.isCurrent,
                    client: context.client
                ) {
                case .answered:
                    // Absent from an untruncated search yet visible on the author's own
                    // works page → remember search-invisibility so future passes skip search.
                    if page.totalPages <= 1, (cached(username: fallbackUsername, scope: context.scope) ?? nil) != nil {
                        AO3AuthorUserIDStore.recordSearchInvisible(
                            username: fallbackUsername,
                            visibilityScope: context.visibilityScope,
                            defaults: context.userIDStoreDefaults
                        )
                    }
                case .unresolvable:
                    continue
                case .systemicFailure:
                    return false
                }
            }
            return true
        } catch is CancellationError {
            return false
        } catch AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited, AO3Error.authenticationRequired {
            return false
        } catch {
            return await fetchPerAuthor(batch.authors.map(\.username), context: context)
        }
    }

    private static func fetchPerAuthor(
        _ usernames: [String],
        context: PrefetchContext
    ) async -> Bool {
        for username in usernames {
            guard !Task.isCancelled, context.isCurrent() else { return false }
            if cached(username: username, scope: context.scope) != nil { continue }
            switch await fetchAndStore(
                username: username,
                auth: context.auth,
                isCurrent: context.isCurrent,
                client: context.client
            ) {
            case .answered, .unresolvable:
                continue
            case .systemicFailure:
                return false
            }
        }
        return true
    }
}
