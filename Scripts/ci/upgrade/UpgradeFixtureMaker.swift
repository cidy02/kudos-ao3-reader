import Foundation
import ReadiumShared
import SwiftData
import Testing
@testable import Kudos

/// Runs INSIDE THE OLDER VERSION of Kudos, never in today's: `make-fixture.sh` drops this file into a checkout of
/// that version and runs it there. It fills the library the way a reader would, through that version's own import,
/// queue, collection and delete code, in the store that version opens at launch. Then it copies out the store, the
/// books and the settings, with that version's own account of what is in them (its backup manifest).
/// `UpgradeFromOlderLibraryTests` opens the result with today's code.
///
/// Everything here is invented. AO3's names point at the runner, so the look-ups the imports start fail at once.
@MainActor
struct UpgradeFixtureMaker {
    private let books: URL
    private let out: URL
    private let context = MyApp.sharedModelContainer.mainContext

    init() throws {
        let environment = ProcessInfo.processInfo.environment
        books = URL(fileURLWithPath: try #require(environment["UPGRADE_BOOKS"]))
        out = URL(fileURLWithPath: try #require(environment["UPGRADE_OUT"]))
    }

    @Test func fillALibraryAndCopyItOut() async throws {
        #expect(try context.fetchCount(FetchDescriptor<SavedWork>()) == 0)
        try await launchToFinish()
        chooseSettings()

        let tally = try await download(910_001, complete: true, series: "https://archiveofourown.org/series/920001",
                                       chapters: 3)
        refreshed(tally, chapters: "3/3", kudos: 412, comments: 37, hits: 9120)
        tally.seriesTitle = "Harbour Lights"
        tally.seriesPosition = 1
        WorkLifecycle.setSaved(tally, true, in: context)
        tally.isFavorite = true
        for name in ["comfort", "read again"] {
            let tag = Tag(name: name)
            context.insert(tag)
            tally.tags.append(tag)
        }
        // The place, in the form this version's reader saves it.
        let place = Locator(
            href: try #require(AnyURL(string: "chapter2.xhtml")), mediaType: .xhtml, title: "Chapter 2: The Missing Light",
            locations: .init(progression: 0.5, totalProgression: 0.46, position: 4)
        )
        tally.readiumLocator = try #require(place.persistenceString)
        tally.markProgressModified(date("2026-08-02T21:15:00Z"))

        // A place from before the current reader: a chapter and how far down it.
        let ledger = try await download(910_002, complete: true, chapters: 1)
        ledger.lastSpineIndex = 1
        ledger.lastScrollFraction = 0.4
        ledger.markProgressModified(date("2026-07-20T08:00:00Z"))

        // A work with a chapter the reader hasn't got yet.
        let kettle = try await download(910_003, complete: false, chapters: 1)
        refreshed(kettle, chapters: "2/?", kudos: 58, comments: 4, hits: 700)

        // Finished and not kept, so this version frees the file and keeps the entry: history.
        let door = try await download(910_004, complete: true, chapters: 1)
        // What Hide Mature, which is on here, goes by.
        door.rating = "Explicit"
        door.markProgressModified(date("2026-07-11T22:40:00Z"))
        WorkLifecycle.markFinished(door, in: context)
        #expect(!door.hasEPUB)

        let guild = try await download(910_005, complete: true, chapters: 1)
        let later = ReadingQueueService.add(
            guild, to: ReadingQueueService.ensureSavedForLaterQueue(in: context), in: context
        )
        later.note = "After the storm chapter"

        let letters = try await download(910_006, complete: true, chapters: 1)
        PreservedWorkService.softDelete(letters, in: context)
        // The real window is 90 days. This one never ends, or the test would start to fail in the spring.
        letters.permanentDeletionScheduledAt = date("2099-01-01T00:00:00Z")

        let gone = try await download(910_007, complete: true, chapters: 1)
        WorkLifecycle.hardDelete(gone, in: context)

        let boathouse = try await importUserEPUB(books.appendingPathComponent("boathouse.epub"), into: context).work
        #expect(boathouse.ao3WorkID == nil)

        shelve(tally, ledger, kettle)
        rememberSearches()
        for (title, path) in [("Lamp Guild", "collections/LampGuild"), ("Harbour glossary", "works/910002")] {
            context.insert(Bookmark(title: title, urlString: "https://archiveofourown.org/\(path)"))
        }
        try context.save()

        try copyOut()
    }

    /// The app that hosts this test runs its own launch work on the same store. A reader adds books after that.
    private func launchToFinish() async throws {
        for _ in 0 ..< 100 where PersistenceStatusStore.snapshot().migrationState != .completed {
            try await Task.sleep(for: .milliseconds(200))
        }
        try #require(PersistenceStatusStore.snapshot().migrationState == .completed)
    }

    // MARK: What a reader does

    private func download(
        _ id: Int, complete: Bool, series: String = "", chapters: Int
    ) async throws -> SavedWork {
        // The import moves the file it is given, as it does with a finished download.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(id).epub")
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.copyItem(at: books.appendingPathComponent("\(id).epub"), to: file)
        return try await importEPUB(
            file, source: URL(string: "https://archiveofourown.org/works/\(id)"), isComplete: complete,
            seriesURL: series, knownChapterCount: chapters, into: context
        )
    }

    /// What `WorkTags.refreshFromAO3` writes after AO3 answered, which it can't do here.
    private func refreshed(_ work: SavedWork, chapters: String, kudos: Int, comments: Int, hits: Int) {
        work.chapters = chapters
        work.kudos = kudos
        work.comments = comments
        work.hits = hits
        work.wordCount = 12_345
        work.workFandoms = ["Harbour Lights (Invented Series)"]
        work.workRelationships = ["Wren Alder & Captain Osk"]
        work.workCharacters = ["Wren Alder", "Captain Osk"]
        work.workFreeforms = ["Lighthouses", "Slow Mornings"]
        work.workWarnings = ["No Archive Warnings Apply"]
        work.workCategories = ["Gen"]
        work.workTags = work.workFandoms + work.workRelationships + work.workCharacters + work.workFreeforms
        work.workTagsFetched = true
        if let route = AO3AuthorRoute(username: work.author, pseud: work.author) {
            work.verifiedAuthorIdentities = [AO3AuthorIdentity(route: route)]
        }
        work.markModified()
        WorkSearchIndex.reindex(work)
    }

    private func shelve(_ tally: SavedWork, _ ledger: SavedWork, _ kettle: SavedWork) {
        let shelf = WorkCollection(name: "Harbour shelf")
        context.insert(shelf)
        CollectionWorkPicker.add([tally, ledger, kettle], to: shelf, in: context)
        // Taken off the shelf again, as the collection sheet does it.
        SyncTombstones.recordCollectionMembershipRemoval(work: ledger, collection: shelf, in: context)
        ledger.collections.removeAll { $0.id == shelf.id }

        let old = WorkCollection(name: "Old shelf")
        context.insert(old)
        CollectionWorkPicker.add([kettle], to: old, in: context)
        PreservedWorkService.softDelete(old, in: context)
        old.permanentDeletionScheduledAt = date("2099-01-01T00:00:00Z")

        let winter = ReadingQueueService.createQueue(named: "Winter reading", in: context)
        ReadingQueueService.add(tally, to: winter, in: context)
        ReadingQueueService.add(kettle, to: winter, in: context)
        ReadingQueueService.reorder([kettle.id, tally.id], in: winter, context: context)
    }

    private func rememberSearches() {
        var filters = AO3SearchFilters()
        filters.query = "lighthouse"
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
        filters.language = .english
        filters.sort = .kudos
        context.insert(SavedSearch(name: "Finished lighthouses", filters: filters))
        context.insert(SavedSearch(name: "Quays", filters: AO3SearchFilters(query: "quay")))
    }

    private func chooseSettings() {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: FolderSyncOnboardingState.permanentlyDismissedKey)
        var settings = KudosBackupSettings.capture()
        settings.readerMode = ReadingMode.paged.rawValue
        settings.readerCustomize = true
        settings.readerFontPt = 21
        settings.readerLineHeight = 1.8
        settings.readerMargin = 36
        settings.readerJustify = true
        settings.confirmBeforeDelete = false
        settings.hideMatureContent = true
        settings.matureContentMode = MaturePrivacyMode.hide.rawValue
        settings.appTheme = ReaderTheme.sepia.rawValue
        settings.readerTheme = ReaderTheme.dark.rawValue
        settings.matchAppReaderTheme = false
        settings.accentColorHex = "#336699"
        settings.autoPreserveSmallSeriesOnSaveForLater = true
        settings.autoPreserveSeriesWorkThreshold = 7
        settings.apply()
    }

    // MARK: Out of the simulator

    private func copyOut() throws {
        let files = FileManager.default
        let library = out.appendingPathComponent("library", isDirectory: true)
        try? files.removeItem(at: out)
        try files.createDirectory(at: library, withIntermediateDirectories: true)

        // This version's own words for what the library holds.
        let contents = try KudosBackupService.makeDocument(
            works: context.fetch(FetchDescriptor<SavedWork>()),
            bookmarks: context.fetch(FetchDescriptor<Bookmark>()),
            fonts: context.fetch(FetchDescriptor<CustomFont>()),
            collections: context.fetch(FetchDescriptor<WorkCollection>()),
            readingQueues: context.fetch(FetchDescriptor<ReadingQueue>()),
            tombstones: context.fetch(FetchDescriptor<SyncTombstone>())
        ).contents
        let manifest = try contents.fileWrapper().fileWrappers?["manifest.json"]?.regularFileContents
        try #require(manifest).write(to: out.appendingPathComponent("facts.json"))

        let store = try #require(MyApp.sharedModelContainer.configurations.first?.url)
        #expect(store.lastPathComponent == "default.store")
        for name in ["default.store", "default.store-wal"] {
            try files.copyItem(
                at: store.deletingLastPathComponent().appendingPathComponent(name), to: library.appendingPathComponent(name)
            )
        }
        try files.copyItem(at: Storage.worksDirectory, to: library.appendingPathComponent("Works"))

        let domain = try #require(Bundle.main.bundleIdentifier)
        let settings = try #require(UserDefaults.standard.persistentDomain(forName: domain))
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
            .write(to: library.appendingPathComponent("defaults.plist"))
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }
}
