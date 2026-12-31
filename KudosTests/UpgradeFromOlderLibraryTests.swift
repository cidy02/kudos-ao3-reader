import Foundation
#if os(iOS)
import ReadiumShared
#endif
import SQLite3
import SwiftData
import Testing
@testable import Kudos

/// Add a version here when the version people have changes. Never replace one: people skip versions.
nonisolated let olderLibraries = ["library-2026-08-11-c878800e1"]

extension PersistenceGateSuites {
/// An update must open the library the reader already has. `MyApp` stops the app when it can't open the store, so a
/// change that breaks this is a crash at every launch, for everyone who has the older version.
///
/// The library was written by the older version itself, in a simulator (Scripts/ci/upgrade/make-fixture.sh, filled by
/// UpgradeFixtureMaker.swift), so the store has that version's real tables. Beside it is that version's own account
/// of what the library holds. Everything in it is invented.
@MainActor
@Suite(.serialized)
struct UpgradeFromOlderLibraryTests {
    @Test(arguments: olderLibraries)
    func everythingInTheOlderLibraryKeepsItsValue(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let context = try library.open()
        await library.launch(context)

        let before = library.facts
        let after = try library.account(of: context)
        // Counted by hand, so an empty library can't agree with an empty account.
        for (kind, count) in ["works": 7, "bookmarks": 2, "collections": 2, "readingQueues": 2,
                              "readingQueueMemberships": 3, "tombstones": 4] {
            #expect((before[kind] as? [Any])?.count == count, "\(kind) in the older version's account")
            #expect((after[kind] as? [Any])?.count == count, "\(kind) after the update")
        }
        for kind in ["works", "bookmarks", "fonts", "collections", "readingQueues", "readingQueueMemberships",
                     "tombstones"] {
            let key = kind == "bookmarks" ? "urlString" : kind == "fonts" ? "fileName" : "id"
            let now = try #require(after[kind] as? [[String: Any]])
            for old in try #require(before[kind] as? [[String: Any]]) {
                let identity = try #require(old[key] as? String)
                let new = try #require(now.first { $0[key] as? String == identity }, "\(kind): \(identity) is gone")
                let label = (old["title"] ?? old["name"] ?? old[key]) as? String ?? "?"
                expectSame(old, new, in: "\(kind) \(label)")
            }
        }
        let settings = try #require(before["settings"] as? [String: Any])
        // Or an update that switches Hide Mature off would go unseen.
        #expect(settings["hideMatureContent"] as? Bool == true)
        expectSame(settings, try #require(after["settings"] as? [String: Any]), in: "settings")
    }

    @Test(arguments: olderLibraries)
    func worksKeepTheirPlacesAndTheirBooks(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let context = try library.open()
        await library.launch(context)
        let works = try context.fetch(FetchDescriptor<SavedWork>())
        func work(_ id: Int) throws -> SavedWork { try #require(works.first { $0.ao3WorkID == id }) }

        let tally = try work(910_001)
        #expect(tally.title == "The Lamplighter's Tally")
        #expect(tally.author == "saltmarsh")
        #expect(tally.isSaved && tally.isFavorite && tally.isInProgress)
        #expect(tally.tags.map(\.name).sorted() == ["comfort", "read again"])
        #expect(tally.readingProgress == 0.46)
        #expect(tally.lastReadDate == ISO8601DateFormatter().date(from: "2026-08-02T21:15:00Z"))
        #expect(tally.verifiedAuthorIdentities.first?.username == "saltmarsh")
        #if os(iOS)
        let place = try #require(Locator(persistenceString: tally.readiumLocator))
        #expect(place.href.string == "chapter2.xhtml")
        #expect(place.locations.progression == 0.5)
        #endif

        let ledger = try work(910_002)
        #expect(ledger.lastSpineIndex == 1 && ledger.lastScrollFraction == 0.4)
        #expect(ledger.isInProgress)

        let kettle = try work(910_003)
        #expect(kettle.hasUpdate, "a new chapter found before the update is forgotten")
        #expect(kettle.knownChapterCount == 1)

        let door = try work(910_004)
        #expect(door.isFinished && !door.hasEPUB)
        #expect(door.readingState == .finished)
        #expect(door.rating == "Explicit", "Hide Mature goes by the rating")

        let letters = try work(910_006)
        #expect(letters.isPendingDeletion)
        #expect(!works.contains { $0.ao3WorkID == 910_007 }, "a work deleted for good is back")

        let boathouse = try #require(works.first { $0.ao3WorkID == nil })
        #expect(boathouse.title == "Notes from the Boathouse")

        // Six books, each the very file the older version kept, each still a book.
        let books = works.filter(\.hasEPUB)
        #expect(books.count == 6)
        for work in books {
            let kept = try #require(library.books[work.fileURL.lastPathComponent], "\(work.title) lost its file name")
            #expect(try Data(contentsOf: work.fileURL) == kept, "\(work.title)")
            #expect(try EPUBDocument.inspectPackage(ofEPUBAt: work.fileURL).metadata.title == work.title)
            #expect(work.epubDigest == Storage.fileDigest(at: work.fileURL), "\(work.title)")
        }
    }

    @Test(arguments: olderLibraries)
    func shelvesAndQueuesKeepWhatIsInThem(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let context = try library.open()
        await library.launch(context)

        let shelves = try context.fetch(FetchDescriptor<WorkCollection>())
        let shelf = try #require(shelves.first { $0.name == "Harbour shelf" })
        #expect(Set(shelf.works.map(\.ao3WorkID)) == [910_001, 910_003])
        #expect(shelves.first { $0.name == "Old shelf" }?.isPendingDeletion == true)

        let queues = try context.fetch(FetchDescriptor<ReadingQueue>())
        let later = try #require(queues.first { $0.kind == .savedForLater })
        #expect(ReadingQueueService.orderedWorks(in: later).map(\.ao3WorkID) == [910_005])
        #expect(later.memberships.first?.note == "After the storm chapter")
        let winter = try #require(queues.first { $0.name == "Winter reading" })
        #expect(ReadingQueueService.orderedWorks(in: winter).map(\.ao3WorkID) == [910_003, 910_001])
    }

    /// Today's filters have no column in the older store, and a value was missing for each: the library of a reader
    /// with a saved search didn't open at all, and the app stopped at every launch (`OlderSavedSearches`).
    @Test(arguments: olderLibraries)
    func savedSearchesKeepTheirFilters(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let context = try library.open()
        await library.launch(context)
        try checkSavedSearches(in: context)
        #expect(!FileManager.default.fileExists(atPath: OlderSavedSearches.file(beside: library.store).path))

        // Deleted now, they stay deleted: nothing puts them back a second time.
        for search in try context.fetch(FetchDescriptor<SavedSearch>()) { context.delete(search) }
        try context.save()
        let again = try library.open()
        #expect(try again.fetchCount(FetchDescriptor<SavedSearch>()) == 0)
    }

    private func checkSavedSearches(in context: ModelContext) throws {
        let searches = try context.fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.count == 2)
        let quays = try #require(searches.first { $0.name == "Quays" })
        #expect(quays.id.uuidString == "397939CE-91FE-4CEA-A4C5-C216B347AA31")
        #expect(quays.filters == AO3SearchFilters(query: "quay"))
        var filters = AO3SearchFilters(query: "lighthouse")
        filters.fandom = "Harbour Lights (Invented Series)"
        filters.excludedAdditionalTags = "Angst"
        filters.rating = .teen
        filters.ratingMatch = .orHigher
        filters.includeNotRated = false
        filters.warnings = [.noWarnings]
        filters.categories = [.gen]
        filters.completion = .complete
        filters.wordsFrom = "1000"
        filters.updated = .month
        filters.language = AO3SearchFilters.Language(id: "en")
        filters.sort = .kudos
        #expect(searches.first { $0.name == "Finished lighthouses" }?.filters == filters)
    }

    /// The app can be stopped between any two steps. The next launch finds each search once.
    @Test(arguments: olderLibraries)
    func anUpdateStoppedHalfwayKeepsTheSavedSearches(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        // Stopped after they were taken out: nothing is left in the store, and the file isn't emptied for that.
        try OlderSavedSearches.setAside(from: library.store)
        let file = OlderSavedSearches.file(beside: library.store)
        let kept = try Data(contentsOf: file)
        try OlderSavedSearches.setAside(from: library.store)
        #expect(try Data(contentsOf: file) == kept)
        try checkSavedSearches(in: library.open())

        // Stopped after they were put back, before the file was gone.
        try kept.write(to: file)
        try checkSavedSearches(in: library.open())
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// A value from another version costs its own filter, not the search.
    @Test(arguments: olderLibraries)
    func anUnknownValueCostsOnlyItsOwnFilter(_ name: String) throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        try library.run("UPDATE ZSAVEDSEARCH SET ZRATING = 'nobody knows this one' WHERE ZNAME = 'Finished lighthouses'")
        let searches = try library.open().fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.count == 2)
        let lighthouses = try #require(searches.first { $0.name == "Finished lighthouses" })
        #expect(lighthouses.filters.rating == .any)
        #expect(lighthouses.filters.ratingMatch == .orHigher && lighthouses.filters.categories == [.gen])
    }

    /// Today's library has every column, and nothing may be taken out of it.
    @Test func todaysSavedSearchesAreLeftAlone() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("default.store")
        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: store)
        let context = try ModelContext(MyApp.openLibrary(at: place))
        context.insert(SavedSearch(name: "Quays", filters: AO3SearchFilters(query: "quay", title: "Harbour")))
        try context.save()

        try OlderSavedSearches.setAside(from: store)
        #expect(!FileManager.default.fileExists(atPath: OlderSavedSearches.file(beside: store).path))
        let again = try ModelContext(MyApp.openLibrary(at: place))
        let searches = try again.fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.map(\.filters) == [AO3SearchFilters(query: "quay", title: "Harbour")])
    }

    /// A deletion is remembered by the link's identity, which this store has no column for. Two links with one identity
    /// would mean that deleting one deletes the other at the next sync. They do share one: the update gives every link
    /// the same new identity.
    @Test(arguments: olderLibraries)
    func savedLinksDontShareAnIdentity(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let context = try library.open()
        await library.launch(context)
        let links = try context.fetch(FetchDescriptor<Bookmark>())
        #expect(links.count == 2)
        withKnownIssue("After an update from August 11, 2026 all saved links have one identity.") {
            #expect(Set(links.map(\.id)).count == links.count)
        }
    }

    /// The first launch rewrites the store. The second one must find the same library in it.
    @Test(arguments: olderLibraries)
    func theLibraryIsStillThereAtTheNextLaunch(_ name: String) async throws {
        let library = try OlderLibrary(name)
        defer { library.remove() }
        let first = try library.open()
        await library.launch(first)
        let work = try #require(try first.fetch(FetchDescriptor<SavedWork>()).first { $0.ao3WorkID == 910_002 })
        work.isFavorite = true
        try first.save()
        let before = try library.account(of: first)

        let second = try library.open()
        await library.launch(second)
        let after = try library.account(of: second)
        for kind in ["works", "bookmarks", "collections", "readingQueues", "readingQueueMemberships", "savedSearches",
                     "tombstones"] {
            let old = try #require(before[kind] as? [[String: Any]])
            let new = try #require(after[kind] as? [[String: Any]])
            #expect(!old.isEmpty && old.count == new.count, "\(kind)")
            for record in old {
                let key = kind == "bookmarks" ? "urlString" : "id"
                let same = try #require(new.first { $0[key] as? String == record[key] as? String }, "\(kind)")
                expectSame(record, same, in: "\(kind) at the second launch")
            }
        }
        // What the older version deleted without a signature is signed now, or a sync would bring it back.
        let tombstones = try second.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstones.allSatisfy { !$0.signature.isEmpty })
    }

    // MARK: Comparing two accounts

    private func expectSame(_ old: [String: Any], _ new: [String: Any], in what: String) {
        for (key, value) in old where !Self.changesOnPurpose.contains(key) {
            #expect(Self.same(value, new[key]), "\(what): \(key) was \(value), is \(new[key] ?? "gone")")
        }
        // A date the older version left out was not set, and nothing may have set it since.
        for key in ["deletedAt", "permanentDeletionScheduledAt", "lastReadDate"] where old[key] == nil {
            #expect(new[key] == nil || new[key] is NSNull, "\(what): \(key) appeared, \(new[key] ?? "")")
        }
    }

    /// `metadataSyncStatusRaw` goes from "unknown" to "pending" once a look-up is due again, which depends on the day.
    private static let changesOnPurpose: Set<String> = ["metadataSyncStatusRaw"]

    private static func same(_ old: Any, _ new: Any?) -> Bool {
        guard let new else { return false }
        if let old = old as? [String: Any], let new = new as? [String: Any] {
            return old.allSatisfy { same($0.value, new[$0.key]) }
        }
        if let old = old as? [Any], let new = new as? [Any] {
            return old.count == new.count && zip(old, new).allSatisfy { same($0, $1) }
        }
        if let old = old as? String, let new = new as? String {
            let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            guard old != new else { return true }
            guard let old = try? dates.parse(old), let new = try? dates.parse(new) else { return false }
            return abs(old.timeIntervalSince(new)) < 0.01
        }
        return (old as? NSObject) == (new as? NSObject)
    }
}
}

/// The older version's store, books and settings, unpacked where today's code expects them.
@MainActor
private final class OlderLibrary {
    /// What the older version said the library holds: its backup manifest.
    let facts: [String: Any]
    /// The books by file name, as the older version left them.
    let books: [String: Data]
    let defaults: UserDefaults

    private var containers: [ModelContainer] = []
    private let folder: URL
    private let suite = "UpgradeFromOlderLibraryTests.\(UUID().uuidString)"
    private let signingKey = TombstoneSigning.keyOverride

    init(_ name: String) throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Upgrade/\(name)")
        let account = try Data(contentsOf: source.appendingPathExtension("json"))
        facts = try #require(try JSONSerialization.jsonObject(with: account) as? [String: Any])
        let zip = try MiniZip(data: Data(contentsOf: source.appendingPathExtension("zip")))

        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try #require(zip.data(named: "default.store"))
        try store.write(to: folder.appendingPathComponent("default.store"))

        var books: [String: Data] = [:]
        for name in zip.names where name.hasPrefix("Works/") {
            let book = try #require(zip.data(named: name))
            books[(name as NSString).lastPathComponent] = book
        }
        self.books = books
        for (name, data) in books {
            try data.write(to: Storage.worksDirectory.appendingPathComponent(name))
        }

        defaults = try #require(UserDefaults(suiteName: suite))
        let plist = try #require(zip.data(named: "defaults.plist"))
        let settings = try #require(
            try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        )
        defaults.setPersistentDomain(settings, forName: suite)
        TombstoneSigning.keyOverride = TombstoneSigning.makePrivateKey()
    }

    func remove() {
        TombstoneSigning.keyOverride = signingKey
        defaults.removePersistentDomain(forName: suite)
        for name in books.keys {
            try? FileManager.default.removeItem(at: Storage.worksDirectory.appendingPathComponent(name))
        }
        try? FileManager.default.removeItem(at: folder)
    }

    var store: URL { folder.appendingPathComponent("default.store") }

    /// As `MyApp` opens it, at a path of its own.
    func open() throws -> ModelContext {
        let place = ModelConfiguration(schema: MyApp.sharedModelContainer.schema, url: store)
        let container = try MyApp.openLibrary(at: place)
        containers.append(container)
        return container.mainContext
    }

    /// Changes the store before it's opened.
    func run(_ sql: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let opened = sqlite3_open(store.path, &database)
        try #require(opened == SQLITE_OK)
        let ran = sqlite3_exec(database, sql, nil, nil, nil)
        try #require(ran == SQLITE_OK)
        try #require(sqlite3_changes(database) == 1)
    }

    /// What `ContentView` does to the library when the app starts, in its order.
    func launch(_ context: ModelContext) async {
        ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.normalizeAllQueuedWorks(in: context)
        let state = await PersistenceMigrationService.runIfNeeded(in: context, defaults: defaults)
        #expect(state == .completed)
        PreservedWorkService.sweepExpired(in: context)
        await WorkSearchIndex.rebuildIfNeeded(in: context)
    }

    /// Today's account of the same library, to hold against `facts`.
    func account(of context: ModelContext) throws -> [String: Any] {
        let data = try KudosBackupService.makeContents(
            works: context.fetch(FetchDescriptor<SavedWork>()),
            bookmarks: context.fetch(FetchDescriptor<Bookmark>()),
            fonts: context.fetch(FetchDescriptor<CustomFont>()),
            collections: context.fetch(FetchDescriptor<WorkCollection>()),
            readingQueues: context.fetch(FetchDescriptor<ReadingQueue>()),
            savedSearches: context.fetch(FetchDescriptor<SavedSearch>()),
            tombstones: context.fetch(FetchDescriptor<SyncTombstone>()),
            defaults: defaults
        ).manifestData()
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
