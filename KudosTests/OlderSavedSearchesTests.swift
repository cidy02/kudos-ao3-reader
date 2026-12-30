import Foundation
import SQLite3
import SwiftData
import Testing
@testable import Kudos

extension PersistenceGateSuites {
/// The saved searches of a library from before the newer filters, on their way into today's (`OlderSavedSearches`).
/// `UpgradeFromOlderLibraryTests` looks at the ordinary way. These are the ways it can go wrong.
@MainActor
@Suite(.serialized)
struct OlderSavedSearchesTests {
    /// The app can be stopped between any two steps. The next launch finds each search once.
    @Test(arguments: olderLibraries)
    func anUpdateStoppedHalfwayKeepsEverySearchOnce(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        // Stopped after they were taken out: nothing is left in the store, and the file isn't emptied for that.
        try OlderSavedSearches.setAside(from: library.store)
        let file = OlderSavedSearches.file(beside: library.store)
        let kept = try Data(contentsOf: file)
        try OlderSavedSearches.setAside(from: library.store)
        #expect(try Data(contentsOf: file) == kept)
        try library.checkSavedSearches(in: library.open())

        // Stopped after they were put back, before the file was gone.
        try kept.write(to: file)
        try library.checkSavedSearches(in: library.open())
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // Stopped after the file was written, with the searches still in the store.
        let another = try OlderLibrary(name)
        defer { another.remove() }
        try kept.write(to: OlderSavedSearches.file(beside: another.store))
        try another.checkSavedSearches(in: another.open())
    }

    /// On a phone the last changes are nearly always still in the journal beside the store.
    @Test(arguments: olderLibraries)
    func changesStillInTheJournalComeAlong(_ name: String) throws {
        let source = try OlderLibrary(name)
        defer { source.remove() }
        let library = try OlderLibrary(name)
        defer { library.remove() } // the later one first: each gives back the signing key it found
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let opened = sqlite3_open(source.store.path, &database)
        try #require(opened == SQLITE_OK)
        let ran = sqlite3_exec(database, """
        PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;
        UPDATE ZSAVEDSEARCH SET ZNAME = 'Piers' WHERE ZNAME = 'Quays';
        """, nil, nil, nil)
        try #require(ran == SQLITE_OK)
        // Copied while the other connection is open, or closing it would empty the journal.
        try FileManager.default.removeItem(at: library.store)
        try FileManager.default.copyItem(at: source.store, to: library.store)
        try FileManager.default.copyItem(atPath: source.store.path + "-wal", toPath: library.store.path + "-wal")
        #expect(try Data(contentsOf: library.store).range(of: Data("Piers".utf8)) == nil, "not only in the journal")

        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(Set(searches.map(\.name)) == ["Piers", "Finished lighthouses"])
    }

    /// A full disk, for example. Nothing leaves the store before it is safe somewhere else.
    @Test(arguments: olderLibraries)
    func searchesStayInTheStoreWhenTheyCantBeWrittenDown(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let file = OlderSavedSearches.file(beside: library.store)
        let inTheWay = file.appendingPathComponent("in the way")
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try OlderSavedSearches.setAside(from: library.store) }
        try FileManager.default.removeItem(at: file)
        try library.checkSavedSearches(in: library.open())
    }

    /// As long as the searches can't be written down, their library can't be opened either. The app stays and says so,
    /// and once there's space again the next try finds everything.
    @Test(arguments: olderLibraries)
    func aLibraryThatCantOpenYetCanBeTriedAgain(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let file = OlderSavedSearches.file(beside: library.store)
        let inTheWay = file.appendingPathComponent("in the way")
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)

        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: library.store)
        let launch = LibraryAtLaunch { try MyApp.openLibrary(at: place) }
        for _ in 1 ... 2 {
            #expect(launch.container == nil)
            #expect(launch.problem?.isEmpty == false)
            launch.tryToOpen()
        }

        try FileManager.default.removeItem(at: file)
        launch.tryToOpen()
        #expect(launch.problem == nil)
        let context = try #require(launch.container).mainContext
        try library.checkSavedSearches(in: context)
        #expect(try context.fetchCount(FetchDescriptor<SavedWork>()) == (library.facts["works"] as? [Any])?.count)
    }

    /// Somebody else changes a search after the copy was made and before the originals go. Either the change is refused,
    /// or it comes along.
    @Test(arguments: olderLibraries)
    func aChangeMadeMeanwhileIsNotLost(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        var other: OpaquePointer?
        defer { sqlite3_close(other) }
        let opened = sqlite3_open(library.store.path, &other)
        try #require(opened == SQLITE_OK)
        var answer: Int32?
        try OlderSavedSearches.setAside(from: library.store) { data, file in
            try OlderSavedSearches.writeToDisk(data, to: file)
            answer = sqlite3_exec(other, "UPDATE ZSAVEDSEARCH SET ZNAME = 'Piers' WHERE ZNAME = 'Quays'", nil, nil, nil)
        }
        sqlite3_close(other)
        other = nil
        let names = try library.open().fetch(FetchDescriptor<SavedSearch>()).map(\.name)
        #expect(Set(names) == [answer == SQLITE_OK ? "Piers" : "Quays", "Finished lighthouses"], "\(answer ?? -1)")
    }

    /// The copy isn't what it should be: the originals stay.
    @Test(arguments: olderLibraries)
    func aCopyThatIsNotWholeCostsNothing(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        #expect(throws: (any Error).self) {
            try OlderSavedSearches.setAside(from: library.store) { _, file in try Data("[]".utf8).write(to: file) }
        }
        try library.checkSavedSearches(in: library.open())
    }

    /// A file from an earlier launch that can't be read any more may be all that's left of some searches.
    @Test(arguments: olderLibraries)
    func aFileThatCantBeReadIsKeptAsItIs(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let file = OlderSavedSearches.file(beside: library.store)
        let damaged = Data(#"[{"id":"397939CE-91FE-4CEA-A4C5"#.utf8)
        try damaged.write(to: file)
        try library.checkSavedSearches(in: library.open())
        let folder = library.store.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.contains { (try? Data(contentsOf: $0)) == damaged }, "\(files.map(\.lastPathComponent))")
    }

    /// Two libraries in one folder don't get each other's searches.
    @Test(arguments: olderLibraries)
    func everyLibraryHasAFileOfItsOwn(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let second = library.store.deletingLastPathComponent().appendingPathComponent("second.store")
        try FileManager.default.copyItem(at: library.store, to: second)
        try OlderSavedSearches.setAside(from: second)
        try library.run("DELETE FROM ZSAVEDSEARCH")
        #expect(try library.open().fetchCount(FetchDescriptor<SavedSearch>()) == 0)
        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: second)
        try library.checkSavedSearches(in: ModelContext(MyApp.openLibrary(at: place)))
    }

    /// Searches still waiting from an earlier try stay with the ones that come now.
    @Test(arguments: olderLibraries)
    func searchesAlreadyWaitingAreKept(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let waiting = OlderSavedSearches.Search(
            id: UUID(), name: "Waiting", dateAdded: .now, filters: AO3SearchFilters(query: "pier")
        )
        try JSONEncoder().encode([waiting]).write(to: OlderSavedSearches.file(beside: library.store))
        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(Set(searches.map(\.name)) == ["Waiting", "Quays", "Finished lighthouses"])
    }

    /// A search deleted since then, here or on another device, isn't brought back by a file that was left behind.
    @Test(arguments: olderLibraries)
    func aDeletedSearchIsNotPutBack(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        try OlderSavedSearches.setAside(from: library.store)
        let file = OlderSavedSearches.file(beside: library.store)
        let kept = try Data(contentsOf: file)
        let context = try library.open()
        let quays = try #require(try context.fetch(FetchDescriptor<SavedSearch>()).first { $0.name == "Quays" })
        SyncTombstones.recordDeletion(of: quays, in: context)
        context.delete(quays)
        try context.save()

        try kept.write(to: file)
        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.map(\.name) == ["Finished lighthouses"])
    }

    /// Every filter the older version had, each with a value of its own.
    @Test(arguments: olderLibraries)
    func everyFilterComesAlong(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        try library.run("""
        UPDATE ZSAVEDSEARCH SET ZCHARACTERS = 'Ada', ZRELATIONSHIPS = 'Ada/Bo', ZADDITIONALTAGS = 'Rain',
          ZEXCLUDEDFANDOMS = 'Fog', ZEXCLUDEDCHARACTERS = 'Cy', ZEXCLUDEDRELATIONSHIPS = 'Bo/Cy', ZWORDSTO = '9000',
          ZCROSSOVER = 'exclude', ZEXCLUDEDWARNINGS = ZWARNINGS, ZEXCLUDEDCATEGORIES = ZCATEGORIES
        WHERE ZNAME = 'Finished lighthouses'
        """)
        var filters = OlderLibrary.lighthouses
        filters.characters = "Ada"
        filters.relationships = "Ada/Bo"
        filters.additionalTags = "Rain"
        filters.excludedFandoms = "Fog"
        filters.excludedCharacters = "Cy"
        filters.excludedRelationships = "Bo/Cy"
        filters.wordsTo = "9000"
        filters.crossover = .exclude
        filters.excludedWarnings = filters.warnings
        filters.excludedCategories = filters.categories
        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.first { $0.name == "Finished lighthouses" }?.filters == filters)
    }

    /// A value from another version costs its own filter, not the search.
    @Test(arguments: olderLibraries)
    func anUnknownValueCostsOnlyItsOwnFilter(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        try library.run("UPDATE ZSAVEDSEARCH SET ZRATING = 'unheard of' WHERE ZNAME = 'Finished lighthouses'")
        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.count == 2)
        var filters = OlderLibrary.lighthouses
        filters.rating = .any
        #expect(searches.first { $0.name == "Finished lighthouses" }?.filters == filters)
    }

    /// Test builds of August kept the language in the column that holds the identity in every other version.
    @Test(arguments: olderLibraries)
    func anIdentityInTheNextColumnIsFound(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        try library.run("ALTER TABLE ZSAVEDSEARCH RENAME COLUMN ZID TO ZID1")
        try library.run("ALTER TABLE ZSAVEDSEARCH RENAME COLUMN ZLANGUAGE TO ZID")
        try OlderSavedSearches.setAside(from: library.store)
        let searches = try JSONDecoder().decode(
            [OlderSavedSearches.Search].self, from: Data(contentsOf: OlderSavedSearches.file(beside: library.store))
        )
        let lighthouses = try #require(searches.first { $0.name == "Finished lighthouses" })
        #expect(lighthouses.id.uuidString == "974A9B15-3CE2-46EC-9FDA-44A019C5FDE7")
        #expect(lighthouses.filters == OlderLibrary.lighthouses)
    }

    /// Today's library has every column, and nothing may be taken out of it.
    @Test func todaysSavedSearchesAreLeftAlone() throws {
        let store = try newStore()
        defer { try? FileManager.default.removeItem(at: store.deletingLastPathComponent()) }
        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: store)
        let context = try ModelContext(MyApp.openLibrary(at: place))
        context.insert(SavedSearch(name: "Quays", filters: AO3SearchFilters(query: "quay", title: "Harbour")))
        try context.save()
        try expectLeftAlone(store, filters: AO3SearchFilters(query: "quay", title: "Harbour"))
    }

    /// A build from between September and December 2026 had every filter but `extraFilters`, which is optional, so its
    /// library opens as it is.
    @Test func savedSearchesFromTheAutumnOpenAsTheyAre() throws {
        let store = try newStore()
        defer { try? FileManager.default.removeItem(at: store.deletingLastPathComponent()) }
        let schema = Schema([AutumnLibrary.SavedSearch.self])
        let place = ModelConfiguration(schema: schema, url: store)
        let context = try ModelContext(ModelContainer(for: schema, configurations: [place]))
        var filters = AutumnLibrary.AO3SearchFilters()
        filters.query = "quay"
        filters.title = "Harbour"
        filters.rating = .teen
        filters.warnings = [.noWarnings]
        filters.kudosFrom = "50"
        filters.language = AO3SearchFilters.Language(id: "fr")
        filters.sortDirection = .ascending
        context.insert(AutumnLibrary.SavedSearch(name: "Quays", filters: filters))
        try context.save()

        var today = AO3SearchFilters(query: "quay", title: "Harbour")
        today.rating = .teen
        today.warnings = [.noWarnings]
        today.kudosFrom = "50"
        today.language = AO3SearchFilters.Language(id: "fr")
        today.sortDirection = .ascending
        try expectLeftAlone(store, filters: today)
    }

    // MARK: Helpers

    private func newStore() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("default.store")
    }

    private func expectLeftAlone(_ store: URL, filters: AO3SearchFilters) throws {
        try OlderSavedSearches.setAside(from: store)
        #expect(!FileManager.default.fileExists(atPath: OlderSavedSearches.file(beside: store).path))
        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: store)
        let searches = try ModelContext(MyApp.openLibrary(at: place)).fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.map(\.filters) == [filters])
    }
}
}

/// Saved searches as the app kept them between September and December 2026, under the same names, because the
/// store holds them by name.
enum AutumnLibrary {
    nonisolated struct AO3SearchFilters: Codable {
        var query = ""
        var title = ""
        var creators = ""
        var fandom = ""
        var characters = ""
        var relationships = ""
        var additionalTags = ""
        var excludedFandoms = ""
        var excludedCharacters = ""
        var excludedRelationships = ""
        var excludedAdditionalTags = ""
        var rating = Kudos.AO3SearchFilters.Rating.any
        var ratingMatch = Kudos.AO3SearchFilters.RatingMatch.exact
        var includeNotRated = true
        var warnings: Set<Kudos.AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<Kudos.AO3SearchFilters.Warning> = []
        var categories: Set<Kudos.AO3SearchFilters.Category> = []
        var excludedCategories: Set<Kudos.AO3SearchFilters.Category> = []
        var crossover = Kudos.AO3SearchFilters.Crossover.any
        var completion = Kudos.AO3SearchFilters.Completion.any
        var chapterCount = Kudos.AO3SearchFilters.ChapterCount.any
        var wordsFrom = ""
        var wordsTo = ""
        var hitsFrom = ""
        var hitsTo = ""
        var kudosFrom = ""
        var kudosTo = ""
        var commentsFrom = ""
        var commentsTo = ""
        var bookmarksFrom = ""
        var bookmarksTo = ""
        var updated = Kudos.AO3SearchFilters.Updated.any
        var dateFrom: Date?
        var dateTo: Date?
        var language = Kudos.AO3SearchFilters.Language.any
        var sort = Kudos.AO3SearchFilters.Sort.relevance
        var sortDirection = Kudos.AO3SearchFilters.SortDirection.descending
    }

    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: AO3SearchFilters = AO3SearchFilters()
        var lastOpenedAt: Date?

        init(name: String, filters: AO3SearchFilters) {
            self.name = name
            self.filters = filters
        }
    }
}
