import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Pins `AO3ExtraSearchFilters` query generation, URL encoding across AO3 search
/// endpoints, and persistence through `SavedSearch` (SwiftData) and `Codable`
/// backup payloads (T-661).
///
/// Every expected query term below rests on `otwcode/otwarchive`
/// `212662125ae5d7e67b2c3e32f8c592848b54c740` (`app/models/search/work_indexer.rb`,
/// `work_query.rb`, `work_search_form.rb`, `query.rb`, `query_cleaner.rb`,
/// `app/models/work.rb`, `serial_work.rb`, `story_parser.rb`).
struct AO3ExtraSearchFiltersTests {
    private struct OptionFixture: Sendable {
        let name: String
        let extra: AO3ExtraSearchFilters
        let expectedTerm: String
    }

    private static let optionFixtures: [OptionFixture] = [
        OptionFixture(
            name: "onePairingOnly",
            extra: AO3ExtraSearchFilters(onePairingOnly: true),
            expectedTerm: "otp:true"
        ),
        OptionFixture(
            name: "hideAbandonedWorks",
            extra: AO3ExtraSearchFilters(hideAbandonedWorks: true),
            expectedTerm: "(complete:true OR revised_at:[now-1y TO *])"
        ),
        OptionFixture(
            name: "hasPlannedEnding",
            extra: AO3ExtraSearchFilters(hasPlannedEnding: true),
            expectedTerm: "_exists_:expected_number_of_chapters"
        ),
        OptionFixture(
            name: "series.skipLaterParts",
            extra: AO3ExtraSearchFilters(series: .skipLaterParts),
            expectedTerm: "(series.position:1 OR (*:* -_exists_:series.id))"
        ),
        OptionFixture(
            name: "series.firstPartsOnly",
            extra: AO3ExtraSearchFilters(series: .firstPartsOnly),
            expectedTerm: "series.position:1"
        ),
        OptionFixture(
            name: "series.notInSeries",
            extra: AO3ExtraSearchFilters(series: .notInSeries),
            expectedTerm: "-_exists_:series.id"
        ),
        OptionFixture(
            name: "format.podficOnly",
            extra: AO3ExtraSearchFilters(format: .podficOnly),
            expectedTerm: "work_types:Audio"
        ),
        OptionFixture(
            name: "format.hideArtAndVideo",
            extra: AO3ExtraSearchFilters(format: .hideArtAndVideo),
            expectedTerm: "-work_types:Art -work_types:Video"
        ),
        OptionFixture(
            name: "hideImported",
            extra: AO3ExtraSearchFilters(hideImported: true),
            expectedTerm: "-_exists_:imported_from_url"
        ),
        OptionFixture(
            name: "hideBackdated",
            extra: AO3ExtraSearchFilters(hideBackdated: true),
            expectedTerm: "backdate:false"
        )
    ]

    private func queryParam(in url: URL) throws -> String? {
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return components.queryItems?.first { $0.name == "work_search[query]" }?.value
    }

    // MARK: - Per-option query terms & search URL fixtures

    @Test func onePairingOnlyGeneratesOtpTerm() throws {
        let extra = AO3ExtraSearchFilters(onePairingOnly: true)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "otp:true")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "otp:true")
    }

    @Test func hideAbandonedWorksGeneratesActiveOrCompleteTerm() throws {
        let extra = AO3ExtraSearchFilters(hideAbandonedWorks: true)
        let expected = "(complete:true OR revised_at:[now-1y TO *])"
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == expected)
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == expected)
    }

    @Test func hasPlannedEndingGeneratesExpectedChaptersExistsTerm() throws {
        let extra = AO3ExtraSearchFilters(hasPlannedEnding: true)
        let expected = "_exists_:expected_number_of_chapters"
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == expected)
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == expected)
    }

    @Test func seriesFirstPartsOnlyGeneratesPositionOneTerm() throws {
        let extra = AO3ExtraSearchFilters(series: .firstPartsOnly)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "series.position:1")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "series.position:1")
    }

    @Test func seriesSkipLaterPartsKeepsPartOneAndStandaloneWorks() throws {
        let extra = AO3ExtraSearchFilters(series: .skipLaterParts)
        // `(a OR -b)` is "a AND NOT b" in query_string; the standalone side must be its own match-all group.
        let expected = "(series.position:1 OR (*:* -_exists_:series.id))"
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == expected)
        // ANDed after a reader query, the group must stay intact.
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "lighthouse") == "lighthouse " + expected)
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == expected)
    }

    @Test func seriesNotInSeriesGeneratesNegatedSeriesExistsTerm() throws {
        let extra = AO3ExtraSearchFilters(series: .notInSeries)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "-_exists_:series.id")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "-_exists_:series.id")
    }

    @Test func formatPodficOnlyGeneratesAudioWorkTypeTerm() throws {
        let extra = AO3ExtraSearchFilters(format: .podficOnly)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "work_types:Audio")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "work_types:Audio")
    }

    @Test func formatHideArtAndVideoExcludesArtAndVideoWorkTypes() throws {
        let extra = AO3ExtraSearchFilters(format: .hideArtAndVideo)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "-work_types:Art -work_types:Video")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "-work_types:Art -work_types:Video")
    }

    @Test func hideImportedExcludesImportedFromURLTerm() throws {
        let extra = AO3ExtraSearchFilters(hideImported: true)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "-_exists_:imported_from_url")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "-_exists_:imported_from_url")
    }

    @Test func hideBackdatedGeneratesBackdateFalseTerm() throws {
        let extra = AO3ExtraSearchFilters(hideBackdated: true)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra) == "backdate:false")
        let url = try #require(AO3Client.searchURL(filters: AO3SearchFilters(extraFilters: extra), page: 1))
        #expect(try queryParam(in: url) == "backdate:false")
    }

    @Test func everyOptionFixtureReachesSearchFandomAndFilteredTagURLs() throws {
        let tagURL = try #require(URL(string: "https://archiveofourown.org/tags/Fluff/works"))
        for fixture in Self.optionFixtures {
            let filters = AO3SearchFilters(extraFilters: fixture.extra)
            #expect(filters.hasActiveFilters, "\(fixture.name) should mark filters active")
            #expect(filters.isSearchable, "\(fixture.name) should make filters searchable")

            let searchURL = try #require(AO3Client.searchURL(filters: filters, page: 1))
            let fandomURL = try #require(AO3Client.fandomWorksURL(fandom: "Naruto", filters: filters, page: 1))
            let filteredURL = AO3Client.filteredWorksURL(tagURL, filters: filters, page: 1)

            #expect(try queryParam(in: searchURL) == fixture.expectedTerm, "\(fixture.name) searchURL")
            #expect(try queryParam(in: fandomURL) == fixture.expectedTerm, "\(fixture.name) fandomWorksURL")
            #expect(try queryParam(in: filteredURL) == fixture.expectedTerm, "\(fixture.name) filteredWorksURL")
        }
    }

    // MARK: - All-off & combination behaviour

    @Test func allOffAddsNothingToQueryOrURL() throws {
        let extra = AO3ExtraSearchFilters()
        #expect(!extra.hasActiveFilters)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra).isEmpty)
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "slow burn") == "slow burn")
        #expect(AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "  angst OR fluff  ") == "angst OR fluff")

        let defaultFilters = AO3SearchFilters(extraFilters: extra)
        #expect(defaultFilters.extraFilters == nil)
        #expect(!defaultFilters.hasActiveFilters)
        #expect(defaultFilters.searchQuery.isEmpty)

        let url = try #require(AO3Client.searchURL(filters: defaultFilters, page: 1))
        #expect(try queryParam(in: url) == nil)
    }

    @Test func combinesWithPlainUserQueryAndOtherSearchClauses() throws {
        var filters = AO3SearchFilters(query: "slow burn")
        filters.excludedWarnings = [.violence]
        filters.extra.onePairingOnly = true
        filters.extra.hasPlannedEnding = true
        filters.extra.hideBackdated = true

        let expected = "slow burn otp:true _exists_:expected_number_of_chapters backdate:false -archive_warning_ids:17"
        #expect(filters.searchQuery == expected)

        let url = try #require(AO3Client.searchURL(
            filters: filters,
            page: 1,
            additionalQueryClause: "filter_ids:(27785 OR 99117)"
        ))
        #expect(try queryParam(in: url) == "filter_ids:(27785 OR 99117) \(expected)")
    }

    @Test func groupsUserQueryContainingTopLevelOrBeforeAndingExtraTerms() throws {
        let extra = AO3ExtraSearchFilters(onePairingOnly: true, hideImported: true)

        // Top-level OR must be grouped so extra terms apply to every branch.
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "angst OR fluff")
                == "(angst OR fluff) otp:true -_exists_:imported_from_url"
        )
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "angst || fluff")
                == "(angst || fluff) otp:true -_exists_:imported_from_url"
        )
        // Quoted "OR", already-grouped "(...)", lowercase "or", and words starting with "OR"
        // do not need extra parentheses.
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "\"angst OR fluff\"")
                == "\"angst OR fluff\" otp:true -_exists_:imported_from_url"
        )
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "(angst OR fluff)")
                == "(angst OR fluff) otp:true -_exists_:imported_from_url"
        )
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "ORDER of the phoenix")
                == "ORDER of the phoenix otp:true -_exists_:imported_from_url"
        )
        #expect(
            AO3ExtraSearchFilters.queryTerms(for: extra, userQuery: "dead or alive")
                == "dead or alive otp:true -_exists_:imported_from_url"
        )

        var filters = AO3SearchFilters(query: "angst OR fluff")
        filters.extra = extra
        let url = try #require(AO3Client.searchURL(filters: filters, page: 1))
        #expect(try queryParam(in: url) == "(angst OR fluff) otp:true -_exists_:imported_from_url")
    }

    // MARK: - URL encoding

    @Test func urlEncodingPercentEncodesBracketsAndSpacesWhileRoundTrippingCleanly() throws {
        var filters = AO3SearchFilters(query: "found family")
        filters.extra = AO3ExtraSearchFilters(
            onePairingOnly: true,
            hideAbandonedWorks: true,
            hasPlannedEnding: true,
            series: .notInSeries,
            format: .hideArtAndVideo,
            hideImported: true,
            hideBackdated: true
        )
        let url = try #require(AO3Client.searchURL(filters: filters, page: 1))
        let rawQuery = try #require(url.query)

        // Brackets in `work_search[query]` and `[now-1y TO *]` plus spaces must be percent-encoded.
        #expect(rawQuery.contains("work_search%5Bquery%5D="))
        #expect(rawQuery.contains("%5Bnow-1y%20TO%20*%5D"))
        #expect(!rawQuery.contains(" "))

        // Parsing the URL back yields the exact unescaped Elasticsearch query text.
        let expected = [
            "found family",
            "otp:true",
            "(complete:true OR revised_at:[now-1y TO *])",
            "_exists_:expected_number_of_chapters",
            "-_exists_:series.id",
            "-work_types:Art -work_types:Video",
            "-_exists_:imported_from_url",
            "backdate:false"
        ].joined(separator: " ")
        #expect(try queryParam(in: url) == expected)
    }

    // MARK: - Persistence (Codable, backup omission, SwiftData)

    @Test func codableRoundTripAndPartialJSONDecode() throws {
        let active = AO3ExtraSearchFilters(
            onePairingOnly: true,
            hideAbandonedWorks: true,
            hasPlannedEnding: true,
            series: .firstPartsOnly,
            format: .podficOnly,
            hideImported: true,
            hideBackdated: true
        )
        let encoded = try JSONEncoder().encode(active)
        let decoded = try JSONDecoder().decode(AO3ExtraSearchFilters.self, from: encoded)
        #expect(decoded == active)

        // Partial JSON from older/newer payloads defaults omitted keys to off.
        let partial = try JSONDecoder().decode(
            AO3ExtraSearchFilters.self,
            from: Data(#"{"onePairingOnly":true}"#.utf8)
        )
        #expect(partial == AO3ExtraSearchFilters(onePairingOnly: true))
    }

    @Test func defaultExtraFiltersAreOmittedFromEncodedSearchFiltersJSON() throws {
        // Cross-platform backup golden compatibility: untouched filters must not
        // emit an `"extraFilters"` key at all.
        let defaultFilters = AO3SearchFilters(query: "portable query")
        let data = try JSONEncoder().encode(defaultFilters)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(jsonObject["extraFilters"] == nil)

        // Turning an option on then back off collapses `extraFilters` to nil again.
        var toggled = defaultFilters
        toggled.extra.onePairingOnly = true
        #expect(toggled.extraFilters != nil)
        toggled.extra.onePairingOnly = false
        #expect(toggled.extraFilters == nil)
        #expect(toggled == defaultFilters)
    }

    @Test func activeExtraFiltersSurviveSavedSearchSwiftDataAndBackupRoundTrip() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])

        var activeFilters = AO3SearchFilters(query: "time travel")
        activeFilters.extra = AO3ExtraSearchFilters(
            onePairingOnly: true,
            hideAbandonedWorks: true,
            hasPlannedEnding: true,
            series: .notInSeries,
            format: .hideArtAndVideo,
            hideImported: true,
            hideBackdated: true
        )
        let defaultFilters = AO3SearchFilters(query: "plain search")

        let writeContext = ModelContext(container)
        writeContext.insert(SavedSearch(name: "Active Extra", filters: activeFilters))
        writeContext.insert(SavedSearch(name: "Default Extra", filters: defaultFilters))
        try writeContext.save()

        let readContext = ModelContext(container)
        let reloaded = try readContext.fetch(FetchDescriptor<SavedSearch>())
        try #require(reloaded.count == 2)

        let reloadedActive = try #require(reloaded.first { $0.name == "Active Extra" })
        #expect(reloadedActive.filters == activeFilters)
        #expect(reloadedActive.filters.extra == activeFilters.extra)

        let reloadedDefault = try #require(reloaded.first { $0.name == "Default Extra" })
        #expect(reloadedDefault.filters == defaultFilters)
        #expect(reloadedDefault.filters.extraFilters == nil)

        // Backup transport struct round-trip.
        let backupItem = KudosBackupSavedSearch(
            id: reloadedActive.id,
            name: reloadedActive.name,
            dateAdded: reloadedActive.dateAdded,
            filters: reloadedActive.filters
        )
        let backupData = try JSONEncoder().encode(backupItem)
        let decodedBackup = try JSONDecoder().decode(KudosBackupSavedSearch.self, from: backupData)
        #expect(decodedBackup == backupItem)
        #expect(decodedBackup.filters.extra == activeFilters.extra)
    }
}
