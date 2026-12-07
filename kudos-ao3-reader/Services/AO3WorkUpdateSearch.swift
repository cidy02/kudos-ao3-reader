import Foundation

/// Batched AO3 `/works/search` first pass for Home update checks and the
/// subscriptions scan (T-660). Replaces up to 25 per-work page requests with
/// one `(id:N1 OR id:N2 OR …) AND revised_at:>=YYYY-MM-DD` search sorted by
/// `revised_at`.
///
/// Ground truth: otwcode/otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740`:
/// - `app/models/search/work_query.rb`: `general_query` sends `work_search[query]`
///   to Elasticsearch `query_string` with `default_operator: "AND"` (only `/` is
///   escaped). Positive `OR` clauses must be parenthesised as one group before
///   `AND`ing `revised_at:>=YYYY-MM-DD` (unparenthesised or negated `OR` clauses
///   change operator precedence in ES `query_string`).
/// - `app/models/search/work_indexer.rb`: `id` and `revised_at` are indexed.
/// - `app/models/search/query_cleaner.rb` + `work_search_form.rb`: `QueryCleaner`
///   escapes `>` to `&gt;`, and `WorkSearchForm#clean_up_angle_brackets` restores
///   `&gt;` back to `>` before `WorkQuery` runs; neither `extract_countables` nor
///   `set_sorting` touches `id:` or `revised_at:`.
/// - `config/application.rb`: `config.time_zone = "UTC"`.
/// - `lib/searchable.rb`, `app/models/indexing/scheduled_reindex_job.rb`,
///   `app/models/search/index_sweeper.rb`, `config/resque_schedule.yml`,
///   `config/schedule.rb`, `app/models/work.rb`: `Work` saves enqueue onto
///   `IndexQueue(:main)` (drained every 1m; background every 11m; failed jobs
///   retried every 10m; document errors re-enqueued onto `reindex_failures`).
///   Subtracting `indexLagSafetyMarginDays` (1 UTC day) from `revised_at:>=`
///   covers midnight-UTC reindex lag and past-date chapter timestamps.
nonisolated enum AO3WorkUpdateSearch {
    /// Maximum work IDs combined into one `/works/search` query.
    static let maxBatchSize = 25

    /// UTC days subtracted from the batch's oldest `lastChecked` when emitting
    /// `revised_at:>=YYYY-MM-DD`, so updates queued near midnight UTC while
    /// AO3's async reindex trails writes are never skipped on the next check.
    static let indexLagSafetyMarginDays = 1

    /// One search request's input: up to `maxBatchSize` unique positive work IDs
    /// and the oldest last-checked timestamp across the batch (`nil` when any
    /// work in the batch has never been checked or has not yet been probed by
    /// search, so the batch runs unfiltered).
    struct Batch: Equatable, Sendable {
        let workIDs: [Int]
        let sinceDate: Date?
    }

    /// Input work paired with when AO3 was last checked for it (`nil` if never).
    struct Candidate: Equatable, Sendable {
        let workID: Int
        let lastChecked: Date?
    }

    /// Partition of a batch after its search response(s) are parsed.
    struct BatchResolution: Sendable {
        /// Works returned by search, keyed by work ID.
        let matched: [Int: AO3WorkSummary]
        /// Missing batch IDs that must fall back to a per-work page fetch
        /// (preserving batch order): any ID search has never returned (including
        /// upgraded libraries, restricted works on anonymous search, hidden /
        /// unrevealed works, or IDs evicted from a local cap), any missing ID on
        /// an unfiltered batch, or any missing ID when pagination was truncated.
        let fallbackWorkIDs: [Int]
        /// Missing batch IDs previously seen by search and confirmed unchanged
        /// since `batch.sinceDate` (minus `indexLagSafetyMarginDays`).
        let unchangedWorkIDs: [Int]
    }

    /// Earliest date emitted in a `revised_at:>=YYYY-MM-DD` filter. Dates whose
    /// margin-adjusted UTC day predates the Unix epoch (notably `Date.distantPast`)
    /// omit the date clause so Elasticsearch never sees a sub-4-digit or negative year.
    private static let minimumFilterDate = Date(timeIntervalSince1970: 0)

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    /// UTC calendar-day formatter matching AO3's `config.time_zone = "UTC"`.
    static let utcDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = utcCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Returns the UTC date used in `revised_at:>=YYYY-MM-DD` after subtracting
    /// `indexLagSafetyMarginDays`, or `nil` when `sinceDate` is absent or falls
    /// before `minimumFilterDate` once the margin is applied.
    static func filterDate(for sinceDate: Date?) -> Date? {
        guard let sinceDate,
              let adjusted = utcCalendar.date(
                  byAdding: .day,
                  value: -indexLagSafetyMarginDays,
                  to: sinceDate
              ),
              adjusted >= minimumFilterDate
        else { return nil }
        return adjusted
    }

    /// Splits candidates into ordered, deduplicated batches of up to `maxBatchSize`.
    /// A batch's `sinceDate` is the oldest `lastChecked` among its works, or `nil`
    /// if any work in the batch has no prior check, is absent from `probedWorkIDs`
    /// (so upgraded or newly-seen libraries run unfiltered once to seed visibility),
    /// or predates 1970-01-01.
    static func batches(
        for candidates: [Candidate],
        probedWorkIDs: Set<Int>? = nil
    ) -> [Batch] {
        var order: [Int] = []
        var oldestByID: [Int: Date?] = [:]
        for candidate in candidates where candidate.workID > 0 {
            if let existing = oldestByID[candidate.workID] {
                switch (existing, candidate.lastChecked) {
                case (nil, _), (_, nil):
                    oldestByID[candidate.workID] = .some(nil)
                case let (lhs?, rhs?):
                    oldestByID[candidate.workID] = .some(min(lhs, rhs))
                }
            } else {
                order.append(candidate.workID)
                oldestByID[candidate.workID] = .some(candidate.lastChecked)
            }
        }
        guard !order.isEmpty else { return [] }

        var result: [Batch] = []
        var index = 0
        while index < order.count {
            let end = min(index + maxBatchSize, order.count)
            let slice = Array(order[index ..< end])
            let sinceDate = batchSinceDate(
                for: slice,
                oldestByID: oldestByID,
                probedWorkIDs: probedWorkIDs
            )
            result.append(Batch(workIDs: slice, sinceDate: sinceDate))
            index = end
        }
        return result
    }

    /// Convenience batcher when all IDs share a single `sinceDate` (or `nil`).
    static func batches(for workIDs: [Int], sinceDate: Date?) -> [Batch] {
        batches(for: workIDs.map { Candidate(workID: $0, lastChecked: sinceDate) })
    }

    /// Builds the positive, parenthesised Elasticsearch `query_string` for a batch:
    /// `(id:N1 OR id:N2 OR …) AND revised_at:>=YYYY-MM-DD` (after subtracting
    /// `indexLagSafetyMarginDays` from `sinceDate`), or `(id:N1 OR …)` when
    /// `filterDate(for: sinceDate)` is `nil`.
    static func queryString(for workIDs: [Int], sinceDate: Date?) -> String? {
        var seen = Set<Int>()
        let unique = workIDs.filter { $0 > 0 && seen.insert($0).inserted }
        guard !unique.isEmpty else { return nil }

        let idGroup = "(" + unique.map { "id:\($0)" }.joined(separator: " OR ") + ")"
        if let filterDate = filterDate(for: sinceDate) {
            return "\(idGroup) AND revised_at:>=\(utcDayFormatter.string(from: filterDate))"
        }
        return idGroup
    }

    static func queryString(for batch: Batch) -> String? {
        queryString(for: batch.workIDs, sinceDate: batch.sinceDate)
    }

    /// Builds the `/works/search` URL through `AO3Client.searchURL`, sorted by
    /// `revised_at` descending.
    static func searchURL(for batch: Batch, page: Int = 1) -> URL? {
        guard let query = queryString(for: batch) else { return nil }
        var filters = AO3SearchFilters()
        filters.sort = .dateUpdated
        filters.sortDirection = .descending
        return AO3Client.searchURL(filters: filters, page: page, additionalQueryClause: query)
    }

    /// Partitions a batch after search results arrive.
    ///
    /// - Parameters:
    ///   - batch: The batch that was queried.
    ///   - results: Parsed work summaries from page 1 (and page 2 when needed).
    ///   - seenBySearch: Work IDs that search has previously returned. Any absent
    ///     ID not in this set falls back to per-work fetch instead of being
    ///     stamped unchanged, so restricted/hidden/unrevealed/upgraded works and
    ///     IDs evicted from a local cap always fail toward fallback.
    ///   - isTruncated: `true` if AO3 reported additional result pages we could not
    ///     fetch, so any unseen ID cannot safely be called unchanged.
    static func resolve(
        batch: Batch,
        results: [AO3WorkSummary],
        seenBySearch: Set<Int> = [],
        isTruncated: Bool = false
    ) -> BatchResolution {
        let requested = Set(batch.workIDs)
        var matched: [Int: AO3WorkSummary] = [:]
        for summary in results where requested.contains(summary.id) {
            if matched[summary.id] == nil {
                matched[summary.id] = summary
            }
        }

        let unfiltered = filterDate(for: batch.sinceDate) == nil
        var fallback: [Int] = []
        var unchanged: [Int] = []
        for id in batch.workIDs where matched[id] == nil {
            if unfiltered || isTruncated || !seenBySearch.contains(id) {
                fallback.append(id)
            } else {
                unchanged.append(id)
            }
        }
        return BatchResolution(
            matched: matched,
            fallbackWorkIDs: fallback,
            unchangedWorkIDs: unchanged
        )
    }

    private static func batchSinceDate(
        for ids: [Int],
        oldestByID: [Int: Date?],
        probedWorkIDs: Set<Int>?
    ) -> Date? {
        var oldest: Date?
        for id in ids {
            if let probedWorkIDs, !probedWorkIDs.contains(id) {
                return nil
            }
            guard let entry = oldestByID[id], let date = entry, filterDate(for: date) != nil else {
                return nil
            }
            if let current = oldest {
                if date < current { oldest = date }
            } else {
                oldest = date
            }
        }
        return oldest
    }
}

/// Device-local memory of anonymous Home `/works/search` visibility.
/// - `seenWorkIDs`: IDs search has actually returned. Only these IDs may be
///   stamped unchanged when absent from a later date-filtered batch.
/// - `invisibleWorkIDs`: IDs absent from an unfiltered, untruncated search (or
///   locked on per-work fetch). Kept separate from `seenWorkIDs` so they still
///   fall back per-work without forcing their batch unfiltered on every pass.
/// Any ID in neither set is unprobed and causes its batch to run unfiltered
/// once; eviction from either cap fails safe toward re-probe / per-work fallback.
/// Excluded from backups and sync.
nonisolated enum WorkUpdateSearchSeenStore {
    private static let key = "workUpdateSearch.seenWorkIDs"
    private static let invisibleKey = "workUpdateSearch.invisibleWorkIDs"
    static let maxStoredIDs = 500

    static func load(defaults: UserDefaults = .standard) -> Set<Int> {
        loadIDs(forKey: key, defaults: defaults)
    }

    static func loadInvisible(defaults: UserDefaults = .standard) -> Set<Int> {
        loadIDs(forKey: invisibleKey, defaults: defaults)
    }

    static func loadProbed(defaults: UserDefaults = .standard) -> Set<Int> {
        load(defaults: defaults).union(loadInvisible(defaults: defaults))
    }

    static func record(
        _ id: Int,
        defaults: UserDefaults = .standard,
        maxStoredIDs: Int = maxStoredIDs
    ) {
        record([id], defaults: defaults, maxStoredIDs: maxStoredIDs)
    }

    static func record(
        _ newIDs: some Sequence<Int>,
        defaults: UserDefaults = .standard,
        maxStoredIDs: Int = maxStoredIDs
    ) {
        let validNew = newIDs.filter { $0 > 0 }
        guard !validNew.isEmpty else { return }
        appendLRU(validNew, forKey: key, defaults: defaults, maxStoredIDs: maxStoredIDs)
        remove(Set(validNew), forKey: invisibleKey, defaults: defaults)
    }

    static func recordInvisible(
        _ id: Int,
        defaults: UserDefaults = .standard,
        maxStoredIDs: Int = maxStoredIDs
    ) {
        recordInvisible([id], defaults: defaults, maxStoredIDs: maxStoredIDs)
    }

    static func recordInvisible(
        _ newIDs: some Sequence<Int>,
        defaults: UserDefaults = .standard,
        maxStoredIDs: Int = maxStoredIDs
    ) {
        let validNew = newIDs.filter { $0 > 0 }
        guard !validNew.isEmpty else { return }
        appendLRU(validNew, forKey: invisibleKey, defaults: defaults, maxStoredIDs: maxStoredIDs)
        remove(Set(validNew), forKey: key, defaults: defaults)
    }

    static func clear(_ id: Int, defaults: UserDefaults = .standard) {
        remove([id], forKey: key, defaults: defaults)
        remove([id], forKey: invisibleKey, defaults: defaults)
    }

    private static func loadIDs(forKey storageKey: String, defaults: UserDefaults) -> Set<Int> {
        guard let stored = defaults.array(forKey: storageKey) as? [Int] else { return [] }
        return Set(stored.filter { $0 > 0 })
    }

    private static func appendLRU(
        _ validNew: [Int],
        forKey storageKey: String,
        defaults: UserDefaults,
        maxStoredIDs: Int
    ) {
        guard maxStoredIDs > 0 else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let existing = (defaults.array(forKey: storageKey) as? [Int] ?? []).filter { $0 > 0 }
        let newSet = Set(validNew)
        var seen = Set<Int>()
        var ordered: [Int] = []
        for id in existing where !newSet.contains(id) && seen.insert(id).inserted {
            ordered.append(id)
        }
        for id in validNew where seen.insert(id).inserted {
            ordered.append(id)
        }
        let trimmed = ordered.count > maxStoredIDs ? Array(ordered.suffix(maxStoredIDs)) : ordered
        defaults.set(trimmed, forKey: storageKey)
    }

    private static func remove(
        _ ids: Set<Int>,
        forKey storageKey: String,
        defaults: UserDefaults
    ) {
        guard !ids.isEmpty,
              let existing = defaults.array(forKey: storageKey) as? [Int]
        else { return }
        let filtered = existing.filter { $0 > 0 && !ids.contains($0) }
        guard filtered.count != existing.count else { return }
        defaults.set(filtered, forKey: storageKey)
    }
}
