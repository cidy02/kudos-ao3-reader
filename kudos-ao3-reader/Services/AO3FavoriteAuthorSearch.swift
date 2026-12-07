import Foundation

/// Batched AO3 `/works/search` first pass for Favorites → Authors newest-work
/// prefetch (T-662). Replaces up to 25 per-author works-page requests with one
/// `user_ids:(N1 OR N2 …)` search sorted by Date Posted (`created_at`)
/// descending, matching `AuthorNewestWorkStore.newestWorkURL`.
///
/// Ground truth: otwcode/otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740`:
/// - `app/models/search/work_indexer.rb`: `document(object)` indexes `:created_at`
///   directly (`only: […, :created_at, …]`), and `creator_data(work)` indexes
///   `user_ids: work.user_ids` (all pseuds of a user and all co-creators on a
///   co-authored work) and `pseud_ids: work.pseud_ids` when `!work.anonymous? &&
///   !work.unrevealed?`; anonymous and unrevealed works omit both fields.
///   `user_ids` matches `/users/<login>/works` (all pseuds of the account).
/// - `app/models/search/work_search_form.rb`: `SORT_OPTIONS` accepts
///   `["Date Posted", "created_at"]` (default direction `"desc"`), and neither
///   `QueryCleaner#clean` nor `WorkSearchForm#process_options` alters
///   `user_ids:(N1 OR N2 …)`.
/// - `app/models/search/work_query.rb`: `general_query` sends `work_search[query]`
///   to Elasticsearch `query_string` with `default_operator: "AND"` (only `/` is
///   escaped). Positive `OR` clauses must stay parenthesised (`user_ids:(N1 OR N2)`).
///   `sort` orders by `[{ "created_at" => { order: "desc" } }, { id: { order: "desc" } }]`,
///   so the first work returned for an author on page 1 is strictly their most
///   recently posted search-visible work (an older WIP revised yesterday does not
///   outrank a newer posted work), even when `totalPages > 1`.
/// - `app/controllers/works_controller.rb`: `work_search_params` permits
///   `:sort_column` and `:sort_direction`; `search` sets
///   `show_restricted = current_user.present? || logged_in_as_admin?`. Signed-out
///   search cannot see restricted works, and search never indexes hidden,
///   unrevealed, or anonymous-collection works under `user_ids`.
/// - `app/views/users/_header_navigation.html.erb`, `app/views/subscriptions/_form.html.erb`,
///   `app/controllers/users_controller.rb`, `app/controllers/pseuds_controller.rb`,
///   `app/controllers/profile_controller.rb`, `app/views/profile/show.html.erb`:
///   author dashboards, pseud pages, and profiles expose `@user.id` in
///   `subscription[subscribable_id]` (`subscribable_type == "User"`) when signed
///   in, and `profile/show.html.erb` also renders `My user ID is: <id>` signed out.
nonisolated enum AO3FavoriteAuthorSearch {
    /// Maximum favorite authors combined into one `/works/search` query.
    static let maxBatchSize = 25

    /// One registered favorite author eligible for batched `user_ids:(…)` lookup.
    struct AuthorTarget: Equatable, Hashable, Sendable {
        let username: String
        let userID: Int
    }

    /// One `/works/search` request's input: up to `maxBatchSize` distinct authors.
    struct Batch: Equatable, Sendable {
        let authors: [AuthorTarget]
    }

    /// Partition of a batch after page 1 of its `/works/search` results is parsed.
    struct BatchResolution: Sendable {
        /// Newest posted search-visible work per author, keyed by lowercased username.
        /// First match in AO3's `created_at desc, id desc` order wins; co-authored
        /// works credit every matching author in the batch.
        let newestByUsername: [String: AO3WorkSummary]
        /// Original-case usernames from `batch.authors` that must fall back to
        /// today's per-author works-page fetch (preserving batch order): authors
        /// known to be search-invisible and authors absent from page 1 (whether
        /// pushed off page 1 by truncation or having no search-visible works).
        let fallbackUsernames: [String]
    }

    /// Splits authors into ordered, case-insensitively deduplicated batches of
    /// at most `maxBatchSize`, skipping blank usernames and non-positive IDs.
    static func batches(for authors: [AuthorTarget]) -> [Batch] {
        var seen = Set<String>()
        var ordered: [AuthorTarget] = []
        for author in authors {
            let trimmed = author.username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, author.userID > 0 else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            ordered.append(AuthorTarget(username: trimmed, userID: author.userID))
        }
        guard !ordered.isEmpty else { return [] }

        var result: [Batch] = []
        var index = 0
        while index < ordered.count {
            let end = min(index + maxBatchSize, ordered.count)
            result.append(Batch(authors: Array(ordered[index ..< end])))
            index = end
        }
        return result
    }

    /// Builds the positive, parenthesised Elasticsearch `query_string` for a
    /// batch of AO3 user IDs: `user_ids:(N1 OR N2 …)`.
    static func queryString(for userIDs: [Int]) -> String? {
        var seen = Set<Int>()
        let unique = userIDs.filter { $0 > 0 && seen.insert($0).inserted }
        guard !unique.isEmpty else { return nil }
        return "user_ids:(" + unique.map(String.init).joined(separator: " OR ") + ")"
    }

    static func queryString(for batch: Batch) -> String? {
        queryString(for: batch.authors.map(\.userID))
    }

    /// Builds the `/works/search` URL through `AO3Client.searchURL`, sorted by
    /// Date Posted (`created_at`) descending so it matches
    /// `AuthorNewestWorkStore.newestWorkURL`.
    static func searchURL(for batch: Batch, page: Int = 1) -> URL? {
        guard let query = queryString(for: batch) else { return nil }
        var filters = AO3SearchFilters()
        filters.sort = .datePosted
        filters.sortDirection = .descending
        return AO3Client.searchURL(filters: filters, page: page, additionalQueryClause: query)
    }

    /// Maps a parsed `/works/search` results page to each author's newest posted
    /// work and the ordered list of authors that must fall back to per-author fetch.
    ///
    /// - Parameters:
    ///   - batch: The batch that was queried.
    ///   - page: Parsed page 1 results (sorted by `created_at desc, id desc`).
    ///   - invisibleUsernames: Lowercased usernames whose newest work is known
    ///     to be invisible to search; always routed to `fallbackUsernames` so an
    ///     older public work on page 1 can never appear as a stale "newest".
    static func resolve(
        batch: Batch,
        page: AO3SearchPage,
        invisibleUsernames: Set<String> = []
    ) -> BatchResolution {
        let targetKeys = Set(batch.authors.map { $0.username.lowercased() })
        let invisibleKeys = Set(invisibleUsernames.map { $0.lowercased() })

        var newestByUsername: [String: AO3WorkSummary] = [:]
        for work in page.works {
            for identity in work.authorIdentities {
                guard identity.kind == .registered || identity.kind == .orphaned,
                      let rawUsername = identity.username?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawUsername.isEmpty
                else { continue }
                let key = rawUsername.lowercased()
                guard targetKeys.contains(key),
                      !invisibleKeys.contains(key),
                      newestByUsername[key] == nil
                else { continue }
                newestByUsername[key] = work
            }
        }

        var fallback: [String] = []
        for author in batch.authors {
            let key = author.username.lowercased()
            if invisibleKeys.contains(key) || newestByUsername[key] == nil {
                fallback.append(author.username)
            }
        }

        return BatchResolution(
            newestByUsername: newestByUsername,
            fallbackUsernames: fallback
        )
    }
}

/// Device-local persistent cache of passively learned AO3 `username → user_id`
/// mappings (from visited author dashboards, pseud pages, and profiles — never
/// from extra requests) plus auth-visibility-scoped markers for authors whose
/// newest work was observed to be invisible to `/works/search`.
///
/// Rebuildable cache: excluded from `.kudosbackup` and Folder Sync.
nonisolated enum AO3AuthorUserIDStore {
    private static let mapKey = "favoriteAuthors.ao3UserIDs"
    private static let orderKey = "favoriteAuthors.ao3UserIDOrder"
    private static let invisibleKeyPrefix = "favoriteAuthors.searchInvisible."
    static let maxStoredAuthors = 500

    static func visibilityScope(isLoggedIn: Bool) -> String {
        isLoggedIn ? "authenticated" : "anonymous"
    }

    static func userID(
        forUsername username: String,
        defaults: UserDefaults = .standard
    ) -> Int? {
        let key = normalized(username)
        guard !key.isEmpty,
              let stored = defaults.dictionary(forKey: mapKey) as? [String: Int],
              let id = stored[key],
              id > 0
        else { return nil }
        return id
    }

    static func allUserIDs(defaults: UserDefaults = .standard) -> [String: Int] {
        guard let stored = defaults.dictionary(forKey: mapKey) as? [String: Int] else { return [:] }
        return stored.filter { !$0.key.isEmpty && $0.value > 0 }
    }

    static func record(
        _ userID: Int,
        forUsername username: String,
        defaults: UserDefaults = .standard,
        maxStoredAuthors: Int = maxStoredAuthors
    ) {
        let key = normalized(username)
        guard !key.isEmpty, userID > 0 else { return }
        guard maxStoredAuthors > 0 else {
            defaults.removeObject(forKey: mapKey)
            defaults.removeObject(forKey: orderKey)
            return
        }

        var map = (defaults.dictionary(forKey: mapKey) as? [String: Int] ?? [:])
            .filter { !$0.key.isEmpty && $0.value > 0 }
        var order = (defaults.array(forKey: orderKey) as? [String] ?? [])
            .filter { map[$0] != nil && $0 != key }
        map[key] = userID
        order.append(key)

        if order.count > maxStoredAuthors {
            let overflow = order.count - maxStoredAuthors
            for evicted in order.prefix(overflow) {
                map.removeValue(forKey: evicted)
            }
            order = Array(order.suffix(maxStoredAuthors))
        }

        defaults.set(map, forKey: mapKey)
        defaults.set(order, forKey: orderKey)
    }

    static func remove(username: String, defaults: UserDefaults = .standard) {
        let key = normalized(username)
        guard !key.isEmpty else { return }
        if var map = defaults.dictionary(forKey: mapKey) as? [String: Int],
           map.removeValue(forKey: key) != nil {
            defaults.set(map, forKey: mapKey)
        }
        if var order = defaults.array(forKey: orderKey) as? [String] {
            order.removeAll { $0 == key }
            defaults.set(order, forKey: orderKey)
        }
    }

    static func loadSearchInvisible(
        visibilityScope: String,
        defaults: UserDefaults = .standard
    ) -> Set<String> {
        let storageKey = invisibleKeyPrefix + visibilityScope
        guard let stored = defaults.array(forKey: storageKey) as? [String] else { return [] }
        return Set(stored.map(normalized).filter { !$0.isEmpty })
    }

    static func recordSearchInvisible(
        username: String,
        visibilityScope: String,
        defaults: UserDefaults = .standard,
        maxStoredAuthors: Int = maxStoredAuthors
    ) {
        let key = normalized(username)
        guard !key.isEmpty else { return }
        let storageKey = invisibleKeyPrefix + visibilityScope
        guard maxStoredAuthors > 0 else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        var ordered = (defaults.array(forKey: storageKey) as? [String] ?? [])
            .map(normalized)
            .filter { !$0.isEmpty && $0 != key }
        ordered.append(key)
        if ordered.count > maxStoredAuthors {
            ordered = Array(ordered.suffix(maxStoredAuthors))
        }
        defaults.set(ordered, forKey: storageKey)
    }

    static func clearSearchInvisible(
        username: String,
        visibilityScope: String,
        defaults: UserDefaults = .standard
    ) {
        let key = normalized(username)
        guard !key.isEmpty else { return }
        let storageKey = invisibleKeyPrefix + visibilityScope
        guard let stored = defaults.array(forKey: storageKey) as? [String] else { return }
        let filtered = stored.map(normalized).filter { !$0.isEmpty && $0 != key }
        guard filtered.count != stored.count else { return }
        defaults.set(filtered, forKey: storageKey)
    }

    private static func normalized(_ username: String) -> String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
