import Foundation

/// Extra AO3 search filters expressed as Elasticsearch `query_string` terms
/// appended to `work_search[query]` (T-661).
///
/// AO3's works search passes `work_search[query]` to Elasticsearch's
/// `query_string` query with `default_operator: "AND"`, allowing direct queries
/// on indexed work document fields (`otwcode/otwarchive`
/// `212662125ae5d7e67b2c3e32f8c592848b54c740`:
/// `app/models/search/work_query.rb:251-263`,
/// `app/models/search/work_indexer.rb:32-134`).
///
/// Every term below avoids `<`, `>` (round-tripped by `QueryCleaner` and
/// `WorkSearchForm#clean_up_angle_brackets`) and `/` (escaped by
/// `Query#escape_slashes`, `app/models/search/query.rb:213-215`).
nonisolated struct AO3ExtraSearchFilters: Equatable, Codable, Sendable {
    /// Series membership constraint.
    nonisolated enum SeriesFilter: String, CaseIterable, Identifiable, Codable, Sendable {
        case any
        /// Part 1 of a series, or not in a series: hides later parts only (owner 2026-12-07).
        case skipLaterParts
        /// Part 1 of a series only; standalone works are hidden too.
        case firstPartsOnly
        case notInSeries

        var id: String { rawValue }
    }

    /// Work format constraint, backed by AO3's indexed `work_types` keyword field.
    nonisolated enum FormatFilter: String, CaseIterable, Identifiable, Codable, Sendable {
        case any
        case podficOnly
        case hideArtAndVideo

        var id: String { rawValue }
    }

    /// Only works tagged with a single canonical relationship (`otp:true`).
    var onePairingOnly: Bool = false
    /// Exclude incomplete works not revised in the past year.
    var hideAbandonedWorks: Bool = false
    /// Only works whose author set an expected chapter count (not `?`).
    var hasPlannedEnding: Bool = false
    /// Restrict by series position or standalone status.
    var series: SeriesFilter = .any
    /// Restrict to audio/podfic or exclude art and video works.
    var format: FormatFilter = .any
    /// Exclude works imported from external archives (`imported_from_url`).
    var hideImported: Bool = false
    /// Exclude works whose author backdated the publication date (`backdate`).
    var hideBackdated: Bool = false

    private enum CodingKeys: CodingKey {
        case onePairingOnly, hideAbandonedWorks, hasPlannedEnding,
            series, format, hideImported, hideBackdated
    }

    init(
        onePairingOnly: Bool = false,
        hideAbandonedWorks: Bool = false,
        hasPlannedEnding: Bool = false,
        series: SeriesFilter = .any,
        format: FormatFilter = .any,
        hideImported: Bool = false,
        hideBackdated: Bool = false
    ) {
        self.onePairingOnly = onePairingOnly
        self.hideAbandonedWorks = hideAbandonedWorks
        self.hasPlannedEnding = hasPlannedEnding
        self.series = series
        self.format = format
        self.hideImported = hideImported
        self.hideBackdated = hideBackdated
    }

    init(from decoder: Decoder) throws {
        // Lenient per-key decode so older or partial JSON payloads still load.
        // `encode(to:)` stays synthesized so SwiftData composite reflection and
        // JSON encoders write every column/key consistently.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        onePairingOnly = try container.decodeIfPresent(Bool.self, forKey: .onePairingOnly) ?? false
        hideAbandonedWorks = try container.decodeIfPresent(Bool.self, forKey: .hideAbandonedWorks) ?? false
        hasPlannedEnding = try container.decodeIfPresent(Bool.self, forKey: .hasPlannedEnding) ?? false
        series = try container.decodeIfPresent(SeriesFilter.self, forKey: .series) ?? .any
        format = try container.decodeIfPresent(FormatFilter.self, forKey: .format) ?? .any
        hideImported = try container.decodeIfPresent(Bool.self, forKey: .hideImported) ?? false
        hideBackdated = try container.decodeIfPresent(Bool.self, forKey: .hideBackdated) ?? false
    }

    /// True when at least one extra filter option is enabled.
    var hasActiveFilters: Bool {
        onePairingOnly
            || hideAbandonedWorks
            || hasPlannedEnding
            || series != .any
            || format != .any
            || hideImported
            || hideBackdated
    }

    /// Builds the Elasticsearch `query_string` terms for `filters`, ANDed onto
    /// `userQuery` when non-empty. Returns trimmed `userQuery` unchanged (or
    /// `""` when empty) if every option is off.
    ///
    /// AO3's `WorkQuery#general_query` (`app/models/search/work_query.rb:257-262`,
    /// `otwcode/otwarchive` `212662125ae5d7e67b2c3e32f8c592848b54c740`) uses
    /// `default_operator: "AND"`, so space-separated clauses are ANDed together.
    /// If `userQuery` contains a top-level `OR` / `||`, it is wrapped in
    /// parentheses before appending extra terms so each extra term applies to
    /// the whole user expression rather than only the last branch.
    static func queryTerms(
        for filters: AO3ExtraSearchFilters,
        userQuery: String = ""
    ) -> String {
        let trimmedUser = userQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraClauses = clauses(for: filters)
        guard !extraClauses.isEmpty else { return trimmedUser }

        var parts: [String] = []
        if !trimmedUser.isEmpty {
            if containsTopLevelOr(trimmedUser) {
                parts.append("(\(trimmedUser))")
            } else {
                parts.append(trimmedUser)
            }
        }
        parts.append(contentsOf: extraClauses)
        return parts.joined(separator: " ")
    }

    /// Individual Elasticsearch `query_string` clauses in deterministic order
    /// (cache-key stability for `RequestCoalescer` and `URLCache`).
    private static func clauses(for filters: AO3ExtraSearchFilters) -> [String] {
        var result: [String] = []

        if filters.onePairingOnly {
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:93 (`methods: [:otp]`),
            // app/models/work.rb:1274-1280 (`Work#otp` true iff 1 canonical relationship).
            result.append("otp:true")
        }

        if filters.hideAbandonedWorks {
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:67,80,82 (`complete` boolean, `revised_at` datetime),
            // db/schema.rb:1321,1326 (`complete` non-null default false, `revised_at` datetime).
            // Positive De Morgan equivalent of `NOT (complete:false AND revised_at:[* TO now-1y})`:
            // avoids pure-negative standalone queries, `<`/`>` QueryCleaner round-tripping,
            // and `/` escaping in Query#escape_slashes (app/models/search/query.rb:213-215).
            result.append("(complete:true OR revised_at:[now-1y TO *])")
        }

        if filters.hasPlannedEnding {
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:78 (`only: [:expected_number_of_chapters]`),
            // app/models/work.rb:738-745 (`wip_length`: nil when "?", positive integer when planned),
            // db/schema.rb:1307 (`t.integer "expected_number_of_chapters", default: 1`).
            result.append("_exists_:expected_number_of_chapters")
        }

        switch filters.series {
        case .any:
            break
        case .skipLaterParts:
            // Same fields as the two cases below: part 1 of a series, or no series at all. AO3 sends this text to an
            // Elasticsearch query_string (otwarchive 212662125a app/models/search/work_query.rb:253-279), where
            // `(a OR -b)` means "a AND NOT b" and matches nothing; the negative clause needs its own match-all group.
            result.append("(series.position:1 OR (*:* -_exists_:series.id))")
        case .firstPartsOnly:
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:49-51,108,126-134 (`series: { type: "object" }`,
            // `series_data` indexes `{ id, title, position }`),
            // app/models/serial_work.rb:5 (`acts_as_list scope: :series`, 1-based),
            // db/schema.rb:1028 (`t.integer "position", default: 1`).
            result.append("series.position:1")
        case .notInSeries:
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:49-51,108,126-134 (standalone works index
            // `series: []`, so `series.id` does not exist).
            result.append("-_exists_:series.id")
        }

        switch filters.format {
        case .any:
            break
        case .podficOnly:
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:61-63,94 (`work_types: { type: "keyword" }`),
            // app/models/work.rb:1284-1298 (`audio_ids = [70308, 1098169] # Podfic, Audio Content`
            // -> `"Audio"`, case-sensitive keyword).
            result.append("work_types:Audio")
        case .hideArtAndVideo:
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:61-63,94 (`work_types: { type: "keyword" }`),
            // app/models/work.rb:1284-1298 (`video_ids = [44011] # Video` -> `"Video"`,
            // `art_ids = [7844, 125758, 3863] # Fanart, Arts` -> `"Art"`). Negated directly
            // so works tagged Art/Video with >200 words (which also carry `"Text"`) stay hidden.
            result.append("-work_types:Art -work_types:Video")
        }

        if filters.hideImported {
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:58-60,82 (`imported_from_url: { type: "keyword" }`),
            // db/schema.rb:1325 (`t.string "imported_from_url"`),
            // app/models/story_parser.rb:304 (set only on imported works).
            result.append("-_exists_:imported_from_url")
        }

        if filters.hideBackdated {
            // otwcode/otwarchive 212662125ae5d7e67b2c3e32f8c592848b54c740:
            // app/models/search/work_indexer.rb:81 (`only: [:backdate]`),
            // db/schema.rb:1323 (`t.boolean "backdate", default: false, null: false`).
            result.append("backdate:false")
        }

        return result
    }

    /// True when `query` contains an unquoted, unparenthesised Lucene `OR` or `||`
    /// operator and its parentheses are balanced (so wrapping in `(...)` is safe).
    private static func containsTopLevelOr(_ query: String) -> Bool {
        let scalars = Array(query.unicodeScalars)
        var inQuotes = false
        var escaped = false
        var depth = 0
        var foundOr = false

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if escaped {
                escaped = false
                index += 1
                continue
            }
            if scalar == "\\" {
                escaped = true
                index += 1
                continue
            }
            if scalar == "\"" {
                inQuotes.toggle()
                index += 1
                continue
            }
            if !inQuotes {
                if scalar == "(" {
                    depth += 1
                } else if scalar == ")" {
                    depth -= 1
                    if depth < 0 { return false }
                } else if depth == 0 {
                    if scalar == "|", index + 1 < scalars.count, scalars[index + 1] == "|" {
                        foundOr = true
                        index += 2
                        continue
                    }
                    if scalar == "O",
                       index + 1 < scalars.count,
                       scalars[index + 1] == "R",
                       isWhitespaceOrBoundary(scalars, at: index - 1),
                       isWhitespaceOrBoundary(scalars, at: index + 2) {
                        foundOr = true
                        index += 2
                        continue
                    }
                }
            }
            index += 1
        }
        return foundOr && !inQuotes && depth == 0
    }

    private static func isWhitespaceOrBoundary(_ scalars: [UnicodeScalar], at index: Int) -> Bool {
        guard index >= 0, index < scalars.count else { return true }
        return CharacterSet.whitespacesAndNewlines.contains(scalars[index])
    }
}
