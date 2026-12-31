import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Phone test build: HTML copies in a backup file and back (`KudosBackupHTMLCopies`). Every
/// library here shares one Works folder, so "another device" is this one with the copy removed.
/// Invented works; nothing reaches AO3 or a picture's site.
extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct HTMLBackupTests {
    typealias Place = AO3HTMLLibraryStore.Progress
    typealias Chapter = (title: String, body: String)

    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
    nonisolated private static let readAt = Date(timeIntervalSince1970: 1_790_000_000)
    /// A work outlives its library's context otherwise, and reading it then crashes.
    private static var libraries: [ModelContext] = []

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ChapterUpdateEvent.self, SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self, ReadingSession.self, ReadingFavorite.self,
            FandomReadWatermark.self
        ])
        let context = ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
        Self.libraries.append(context)
        return context
    }

    private func withDefaults<T>(_ body: @MainActor (UserDefaults) async throws -> T) async throws -> T {
        let name = "HTMLBackupTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        return try await body(defaults)
    }

    /// AO3's HTML of an invented work with these chapters.
    private func download(_ chapters: [Chapter]) -> Data {
        let text = chapters.enumerated().map { index, chapter in
            """
            <div class="meta group"><h2 class="heading">Chapter \(index + 1): \(chapter.title)</h2></div>
            <!--chapter content--><div class="userstuff">\(chapter.body)</div><!--/chapter content-->
            """
        }.joined()
        return Data("""
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en"><head><title>A</title></head><body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p>The pier.</p></div>
        <div id="chapters" class="userstuff">\(text)</div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p>The end.</p></div></body></html>
        """.utf8)
    }

    private static let two: [Chapter] = [("Lamps", "<p>One lamp.</p>"), ("Tide", "<p>Two tides.</p>")]
    private static let three: [Chapter] = two + [("Morning", "<p>Three gulls.</p>")]

    private func work(_ id: Int, uuid: UUID = UUID(), in context: ModelContext) -> SavedWork {
        let work = SavedWork(
            id: uuid, title: "The Lighthouse Almanac", author: "Riley Harbor",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.hasEPUB = false
        context.insert(work)
        return work
    }

    /// Saves a copy as a download with pictures off would.
    private func save(_ chapters: [Chapter], for work: SavedWork) throws {
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: download(chapters), destinationURL: AO3HTMLLibraryStore.htmlURL(for: work), updatedAt: 1,
            savesPictures: true
        )
        AO3HTMLLibraryStore.setIndexed(work.id, true)
    }

    private func place(_ chapter: Int, _ fraction: Double, of count: Int, readAt: Date = Self.readAt) -> Place {
        Place(
            chapter: chapter, fraction: fraction, readAt: readAt, chapterNumber: chapter, chapterCount: count
        )
    }

    private func epub() throws -> Data {
        try EPUBBuilder.archive(
            metadata: .init(title: "The Lighthouse Almanac", author: "Riley Harbor"),
            chapters: [.init(title: "Lamps", bodyXHTML: "<p>One lamp.</p>")]
        )
    }

    private func file(of work: SavedWork) throws -> Data {
        try Data(contentsOf: AO3HTMLLibraryStore.htmlURL(for: work))
    }

    /// A backup made on a device that isn't this one: what it held is gone from here afterwards.
    private func backUp(
        _ works: [SavedWork], annotations: [ReadingAnnotation] = [], defaults: UserDefaults
    ) throws -> Data {
        let plan = try KudosBackupService.makeExportPlan(
            works: works, bookmarks: [], fonts: [], readingQueues: [], annotations: annotations, defaults: defaults
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).kudosbackup")
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try KudosBackupService.writeArchive(plan, to: url)
        #expect(result.skippedEntries.isEmpty)
        for work in works { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        return try Data(contentsOf: url)
    }

    /// The archive with some entries changed, added or (nil) left out.
    private func contents(_ archive: Data, changing changes: [String: Data?] = [:]) throws -> KudosBackupContents {
        let zip = try MiniZip(data: archive, limits: .backup)
        var entries: [(name: String, data: Data)] = []
        for name in zip.names where changes[name] == nil {
            entries.append((name, try #require(zip.data(named: name))))
        }
        for (name, data) in changes.sorted(by: { $0.key < $1.key }) {
            if let data { entries.append((name, data)) }
        }
        return try KudosBackupContents(zipData: MiniZip.archiveData(entries))
    }

    private func state(_ state: KudosBackupHTMLCopies.State) throws -> Data {
        try KudosBackupContents.makeEncoder().encode(state)
    }

    private func onlyWork(in context: ModelContext) throws -> SavedWork {
        let works = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(works.count == 1)
        return try #require(works.first)
    }

    // MARK: There and back

    @Test(arguments: [BackupImportMode.merge, .replaceLibrary])
    func aCopyItsPicturesPlaceAndMarksComeBackOnAnotherDevice(mode: BackupImportMode) async throws {
        try await withDefaults { defaults in
            let source = try makeContext()
            let theirs = work(930_000_001, in: source)
            let id = theirs.id
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: id) }
            let site = "https://pictures.example.com"
            try save([
                ("Lamps", "<p>One lamp.</p><p><img src=\"\(site)/1.png\" alt=\"A lamp\" /></p>"),
                ("Tide", "<p>Two tides.</p><p><img src=\"\(site)/2.png\" alt=\"The tide\" /></p>")
            ], for: theirs)
            let url = AO3HTMLLibraryStore.htmlURL(for: theirs)
            let wanted = AO3HTMLPictures.wanted(besideCopy: url)
            let first = try #require(wanted.first { $0.url.absoluteString == "\(site)/1.png" })
            let second = try #require(wanted.first { $0.url.absoluteString == "\(site)/2.png" })
            try AO3HTMLPictures.save(Self.png, as: first.name, besideCopy: url)
            try AO3HTMLPictures.setWanted([second], besideCopy: url)
            let since = Date(timeIntervalSince1970: 1_785_000_000)
            AO3HTMLLibraryStore.setCopyChapters(.init(count: 2, postedThen: 4, since: since), forWorkID: id)
            let read = place(2, 0.4, of: 2)
            AO3HTMLLibraryStore.setProgress(read, forWorkID: id)
            let locator = try #require(Place(
                inChapter: 1, title: "Chapter 1: Lamps", fraction: 0.2, chapterCount: 2
            ).locator)
            let mark = ReadingAnnotation(
                work: theirs, kind: .highlight, locatorString: locator, selectedText: "One lamp."
            )
            source.insert(mark)
            let saved = try file(of: theirs)
            let archive = try backUp([theirs], annotations: [mark], defaults: defaults)

            #expect(!AO3HTMLLibraryStore.hasCopy(forWorkID: id))
            #expect(AO3HTMLLibraryStore.progress(forWorkID: id) == nil)
            let context = try makeContext()
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: mode
            )

            let mine = try onlyWork(in: context)
            #expect(mine.id == id)
            #expect(summary.restoredHTMLCopies == 1 && summary.failedHTMLCopies == 0)
            #expect(try file(of: mine) == saved)
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine) && mine.opensHTMLCopy && mine.hasLocalCopy)
            #expect(AO3HTMLPictures.savedNames(besideCopy: url) == [first.name])
            #expect(AO3HTMLPictures.wanted(besideCopy: url) == [second])
            #expect(AO3HTMLLibraryStore.progress(forWorkID: id) == read)
            #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: id)
                == .init(count: 2, postedThen: 4, since: since))
            #expect(try context.fetch(FetchDescriptor<ReadingAnnotation>()).map(\.locatorString) == [locator])
            // A date from before AO3 sent HTML lets Clear Reading History elsewhere take the work.
            #expect(try #require(mine.downloadedAt) >= LocalDataClearDialogs.firstHTMLDownloads)
        }
    }

    /// The work is here under another id, found by its AO3 number.
    @Test func aCopyGoesToTheWorkItBelongsTo() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_002, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(1, 0.5, of: 2), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_002, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.restoredHTMLCopies == 1)
            #expect(try onlyWork(in: context).id == mine.id)
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id)?.chapterNumber == 1)
            #expect(!FileManager.default.fileExists(
                atPath: AO3HTMLLibraryStore.htmlURL(forWorkID: theirs.id).path
            ))
        }
    }

    @Test func theSyncFolderAndAnOlderBackupCarryNoHTML() async throws {
        try await withDefaults { defaults in
            let context = try makeContext()
            let mine = work(930_000_003, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.two, for: mine)
            AO3HTMLLibraryStore.setProgress(place(2, 0.5, of: 2), forWorkID: mine.id)
            let copy = try file(of: mine)

            let synced = try KudosBackupService.makeContents(
                works: [mine], bookmarks: [], fonts: [], readingQueues: [], defaults: defaults
            ).zipData()
            #expect(try MiniZip(data: synced, limits: .backup).names.allSatisfy { !$0.hasPrefix("HTML/") })

            // Such a file replaces the library and leaves the copy and the place alone.
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: synced), into: context, defaults: defaults, mode: .replaceLibrary
            )
            #expect(summary.restoredHTMLCopies == 0 && summary.failedHTMLCopies == 0)
            #expect(try file(of: mine) == copy)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(2, 0.5, of: 2))
        }
    }

    /// Settings' own export, not only the sync folder's: unsaved writing is part of a backup.
    @Test func anExportedBackupCarriesUnsavedWriting() async throws {
        try await withDefaults { defaults in
            let folder = WritingTextRecovery.defaultDirectory
            let name = String(repeating: "b", count: 64) + ".HTMLBACKUPTESTS.json"
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: url) }
            let entry = WritingTextRecovery.Entry(
                text: "An unsaved line.", originalDigest: "x", savedAt: Self.readAt, accountDigest: nil
            )
            try JSONEncoder().encode(entry).write(to: url)
            let plan = try KudosBackupService.makeExportPlan(
                works: [], bookmarks: [], fonts: [], readingQueues: [], defaults: defaults
            )
            let archive = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).kudosbackup")
            defer { try? FileManager.default.removeItem(at: archive) }
            try KudosBackupService.writeArchive(plan, to: archive)
            let manifest = try KudosBackupContents.read(from: archive).manifest
            #expect(manifest.writingRecovery?.contains { $0.fileName == name } == true)
        }
    }

    // MARK: Merge

    @Test func mergeLeavesACopyThatIsHereAlone() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_004, in: try makeContext())
            try save(Self.three, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(3, 0.9, of: 3), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_004, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.two, for: mine)
            AO3HTMLLibraryStore.setProgress(place(1, 0.1, of: 2), forWorkID: mine.id)
            let copy = try file(of: mine)
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.restoredHTMLCopies == 0 && summary.failedHTMLCopies == 0)
            #expect(try file(of: mine) == copy)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(1, 0.1, of: 2))
        }
    }

    @Test func mergeAddsACopyBesideAnEPUBAndReadGoesOnOpeningTheEPUB() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_005, in: try makeContext())
            try save(Self.two, for: theirs)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_005, uuid: theirs.id, in: context)
            mine.hasEPUB = true
            try Data("an EPUB".utf8).write(to: mine.fileURL)
            try context.save()
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id)
                try? FileManager.default.removeItem(at: mine.fileURL)
            }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            #expect(!mine.opensHTMLCopy)
        }
    }

    /// Downloaded again on a new phone, and perhaps opened, before the backup was imported.
    @Test(arguments: [true, false])
    func mergeGivesACopyThatWasNeverReadItsPlace(wasOpened: Bool) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_012, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 0.6, of: 2), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_012, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.three, for: mine)
            if wasOpened { AO3HTMLLibraryStore.noteOpened(forWorkID: mine.id, chapterCount: 3) }
            let here = try file(of: mine)
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.restoredHTMLCopies == 0 && summary.failedHTMLCopies == 0)
            #expect(try file(of: mine) == here)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(2, 0.6, of: 3))
        }
    }

    /// A record from the backup marked as changed now would win over newer ones on the
    /// reader's other devices. One that was here has a new download, as after Download.
    @Test(arguments: [true, false])
    func onlyAWorkThatWasHereIsMarkedAsChanged(wasHere: Bool) async throws {
        try await withDefaults { defaults in
            let old = Date(timeIntervalSince1970: 1_750_000_000)
            let theirs = work(930_000_013, in: try makeContext())
            try save(Self.two, for: theirs)
            theirs.downloadedAt = old
            theirs.lastModifiedAt = old
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id) }
            if wasHere {
                let mine = work(930_000_013, uuid: theirs.id, in: context)
                mine.downloadedAt = old
                mine.lastModifiedAt = old
                try context.save()
            }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            let mine = try onlyWork(in: context)
            #expect(try #require(mine.downloadedAt) >= LocalDataClearDialogs.firstHTMLDownloads)
            #expect((mine.lastModifiedAt > old) == wasHere)
        }
    }

    /// The author took a chapter down since; the new phone has the copy without them, unread.
    @Test func aPlacePastTheLastChapterGoesToTheEndOfWhatIsLeft() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_015, in: try makeContext())
            try save(Self.three, for: theirs)
            AO3HTMLLibraryStore.setCopyChapters(.init(count: 3, postedThen: nil, since: nil), forWorkID: theirs.id)
            AO3HTMLLibraryStore.setProgress(place(3, 0.5, of: 3), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_015, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.two, for: mine)
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            let now = try #require(AO3HTMLLibraryStore.progress(forWorkID: mine.id))
            #expect(now.chapterNumber == 2 && now.fraction == 1 && now.chapterCount == 2)
            #expect(now.readAt == Self.readAt)
        }
    }

    // MARK: Which copy Read opens

    /// A work with both files comes back opening the one it opened.
    @Test(arguments: [true, false], [BackupImportMode.merge, .replaceLibrary])
    func aWorkWithBothCopiesOpensTheSameOne(opensHTML: Bool, mode: BackupImportMode) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_016, in: try makeContext())
            theirs.hasEPUB = true
            try epub().write(to: theirs.fileURL)
            let epubURL = theirs.fileURL
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id)
                try? FileManager.default.removeItem(at: epubURL)
            }
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setOpensHTML(opensHTML, forWorkID: theirs.id)
            #expect(theirs.opensHTMLCopy == opensHTML)
            let archive = try backUp([theirs], defaults: defaults)
            try FileManager.default.removeItem(at: epubURL)

            let context = try makeContext()
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: mode
            )
            let mine = try onlyWork(in: context)
            #expect(mine.hasEPUB && FileManager.default.fileExists(atPath: mine.fileURL.path))
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            #expect(mine.opensHTMLCopy == opensHTML)
        }
    }

    /// "To restore everything, import the saved copy and choose Replace."
    @Test(arguments: [true, false])
    func aSecondReplaceUndoesTheFirst(hasEPUB: Bool) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_017, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(1, 0.5, of: 2), forWorkID: theirs.id)
            let other = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_017, uuid: theirs.id, in: context)
            mine.hasEPUB = hasEPUB
            if hasEPUB { try epub().write(to: mine.fileURL) }
            try context.save()
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id)
                try? FileManager.default.removeItem(at: mine.fileURL)
            }
            let undo = try backUp([mine], defaults: defaults)
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: other), into: context, defaults: defaults, mode: .replaceLibrary
            )
            #expect(mine.opensHTMLCopy)
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: undo), into: context, defaults: defaults, mode: .replaceLibrary
            )
            // The only copy there is opens, from the start.
            #expect(mine.opensHTMLCopy == !hasEPUB)
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            // Never read here, so it isn't in Reading Now either.
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == nil)
        }
    }

    /// A Folder Sync iPad that still has the EPUB, and the phone's backup. What the phone's HTML
    /// copy adds decides, not that an EPUB is here.
    @Test(arguments: [
        // Read later than the EPUB, not longer: goes on there.
        (chapters: 2, readLater: true, opensHTML: true, isAtBackupsPlace: true),
        // Longer, but the EPUB was read later: as Update here, which goes on from the EPUB.
        (chapters: 3, readLater: false, opensHTML: true, isAtBackupsPlace: false),
        (chapters: 2, readLater: false, opensHTML: false, isAtBackupsPlace: true)
    ])
    func mergeBesideAnEPUBOpensTheCopyThatGoesFurther(
        chapters: Int, readLater: Bool, opensHTML: Bool, isAtBackupsPlace: Bool
    ) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_020, in: try makeContext())
            try save(chapters == 3 ? Self.three : Self.two, for: theirs)
            AO3HTMLLibraryStore.setCopyChapters(.init(count: chapters, postedThen: nil, since: nil), forWorkID: theirs.id)
            AO3HTMLLibraryStore.setProgress(place(2, 0.5, of: chapters), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_020, uuid: theirs.id, in: context)
            mine.hasEPUB = true
            mine.knownChapterCount = 2
            mine.lastReadDate = Self.readAt.addingTimeInterval(readLater ? -3_600 : 3_600)
            mine.lastSpineIndex = 1
            try Data("an EPUB".utf8).write(to: mine.fileURL)
            try context.save()
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id)
                try? FileManager.default.removeItem(at: mine.fileURL)
            }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(mine.opensHTMLCopy == opensHTML)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id)
                == (isAtBackupsPlace ? place(2, 0.5, of: chapters) : nil))
        }
    }

    /// The EPUB here ends at chapter 2 and was opened again after the phone read chapter 3.
    @Test func aChapterTheEPUBDoesNotHaveKeepsItsPlace() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_025, in: try makeContext())
            try save(Self.three, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(3, 0.5, of: 3), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_025, uuid: theirs.id, in: context)
            mine.hasEPUB = true
            mine.knownChapterCount = 2
            mine.lastSpineIndex = 2
            mine.lastReadDate = Self.readAt.addingTimeInterval(3_600)
            try Data("an EPUB".utf8).write(to: mine.fileURL)
            try context.save()
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id)
                try? FileManager.default.removeItem(at: mine.fileURL)
            }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(mine.opensHTMLCopy)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(3, 0.5, of: 3))
        }
    }

    @Test func whatCountsAsReadHere() {
        #expect(!AO3HTMLLibraryStore.isRead(nil))
        #expect(!AO3HTMLLibraryStore.isRead(Place(chapter: 0, fraction: 0, readAt: Self.readAt)))
        // What the Mac's reader saves as soon as a copy is open.
        #expect(!AO3HTMLLibraryStore.isRead(place(1, 0, of: 2)))
        var seeded = place(2, 0.5, of: 2)
        seeded.seededFrom = "0123456789abcdef"
        #expect(!AO3HTMLLibraryStore.isRead(seeded))
        #expect(AO3HTMLLibraryStore.isRead(place(1, 0.1, of: 2)))
        #expect(AO3HTMLLibraryStore.isRead(place(2, 0, of: 2)))
        #expect(AO3HTMLLibraryStore.isRead(
            Place(chapter: 0, fraction: 0, readAt: Self.readAt, clearedAt: Self.readAt)
        ))
    }

    /// The phone's copy was only opened, after the EPUB here was read to its second chapter.
    @Test func openingACopyIsNotReadingIt() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_023, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.noteOpened(forWorkID: theirs.id, chapterCount: 2, at: Self.readAt)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_023, uuid: theirs.id, in: context)
            mine.hasEPUB = true
            mine.lastSpineIndex = 2
            mine.lastReadDate = Self.readAt.addingTimeInterval(-3_600)
            try Data("an EPUB".utf8).write(to: mine.fileURL)
            try context.save()
            defer {
                AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id)
                try? FileManager.default.removeItem(at: mine.fileURL)
            }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            #expect(!mine.opensHTMLCopy)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == nil)
        }
    }

    /// Two records of one AO3 work in the backup are one work here: the place read last, and
    /// the copy it is in.
    @Test(arguments: [BackupImportMode.merge, .replaceLibrary])
    func twoRecordsOfOneWorkKeepTheLatestPlace(mode: BackupImportMode) async throws {
        try await withDefaults { defaults in
            let source = try makeContext()
            let ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
            let unread = work(930_000_024, uuid: ids[0], in: source)
            let read = work(930_000_024, uuid: ids[1], in: source)
            try save(Self.two, for: unread)
            try save(Self.three, for: read)
            AO3HTMLLibraryStore.setProgress(place(3, 0.5, of: 3), forWorkID: read.id)
            let archive = try backUp([unread, read], defaults: defaults)

            let context = try makeContext()
            defer { ids.forEach { AO3HTMLLibraryStore.removeCopy(forWorkID: $0) } }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: mode
            )
            let mine = try onlyWork(in: context)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(3, 0.5, of: 3))
            #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: mine.id)?.count == 3)
        }
    }

    /// The EPUB file was freed here; its place, read to after the backup's, is still the one.
    @Test(arguments: [true, false])
    func mergeKeepsALaterPlaceInAnEPUBThatIsGone(hasCopy: Bool) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_022, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(1, 0.2, of: 2), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_022, uuid: theirs.id, in: context)
            mine.lastSpineIndex = 2
            mine.lastReadDate = Self.readAt.addingTimeInterval(3_600)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            if hasCopy { try save(Self.two, for: mine) }
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(mine.opensHTMLCopy)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == nil)
            let opening = AO3HTMLLibraryStore.placeToOpen(for: mine, chapterTitles: ["Chapter 1: Lamps", "Chapter 2: Tide"])
            #expect(opening?.chapterNumber == 2)
        }
    }

    // MARK: While it runs

    /// Read on a work whose copy hasn't come in yet downloads one, which goes on from this.
    @Test func thePlaceIsThereBeforeTheCopyIs() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_021, in: try makeContext())
            let id = theirs.id
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: id) }
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 0.5, of: 2), forWorkID: id)
            let archive = try backUp([theirs], defaults: defaults)
            let context = try makeContext()
            let running = Task { @MainActor in
                try await KudosBackupService.restoreFile(
                    KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
                )
            }
            while AO3HTMLLibraryStore.progress(forWorkID: id) == nil, !AO3HTMLLibraryStore.hasCopy(forWorkID: id) {
                await Task.yield()
            }
            #expect(!AO3HTMLLibraryStore.hasCopy(forWorkID: id))
            #expect(AO3HTMLLibraryStore.progress(forWorkID: id) == place(2, 0.5, of: 2))
            #expect(try await running.value.restoredHTMLCopies == 1)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: id) == place(2, 0.5, of: 2))
        }
    }

    @Test func anImportThatWasCutShortIsSaidOnce() {
        let closed = BackupImportActivity()
        closed.begin()
        let relaunched = BackupImportActivity()
        #expect(!closed.takeUnfinished())
        #expect(relaunched.takeUnfinished())
        #expect(!relaunched.takeUnfinished())
        closed.end()
        relaunched.begin()
        relaunched.end()
        #expect(!relaunched.takeUnfinished())
    }

    // MARK: Pictures

    /// A divider shown more often than a work may have pictures costs one of them, and a second
    /// import brings a picture that a full disk kept out.
    @Test func everyPictureComesBackHoweverOftenOneIsShown() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_018, in: try makeContext())
            let id = theirs.id
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: id) }
            let site = "https://pictures.example.com"
            let divider = String(
                repeating: "<p>~</p><p><img src=\"\(site)/line.png\" alt=\"\" /></p>", count: AO3HTMLPictures.maxPerWork + 5
            )
            try save([("Lamps", divider + "<p><img src=\"\(site)/last.png\" alt=\"\" /></p>")], for: theirs)
            let url = AO3HTMLLibraryStore.htmlURL(for: theirs)
            let wanted = AO3HTMLPictures.wanted(besideCopy: url)
            #expect(wanted.count == 2)
            for picture in wanted { try AO3HTMLPictures.save(Self.png, as: picture.name, besideCopy: url) }
            try AO3HTMLPictures.setWanted([], besideCopy: url)
            AO3HTMLLibraryStore.setProgress(place(1, 0.5, of: 1), forWorkID: id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            // One arrives damaged. It is said, and the text comes in without it.
            let damaged = try contents(archive, changing: [
                KudosBackupHTMLCopies.pictureName(wanted[1].name, of: id): Data("<svg/>".utf8)
            ])
            let first = try await KudosBackupService.restoreFile(damaged, into: context, defaults: defaults, mode: .merge)
            #expect(first.restoredHTMLCopies == 1 && first.failedHTMLPictures == 1)
            #expect(first.conflictMessage.hasPrefix("1 picture in HTML downloads couldn't be saved."))
            #expect(AO3HTMLPictures.savedNames(besideCopy: url) == [wanted[0].name])
            for _ in 1...2 {
                let again = try await KudosBackupService.restoreFile(
                    KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
                )
                #expect(again.failedHTMLPictures == 0)
                #expect(AO3HTMLPictures.savedNames(besideCopy: url) == Set(wanted.map(\.name)))
                try FileManager.default.removeItem(
                    at: AO3HTMLPictures.folder(besideCopy: url).appendingPathComponent(wanted[1].name)
                )
            }
        }
    }

    // MARK: Replace

    /// AO3 may not have a chapter any more, so the longer copy stays; the place is the backup's.
    @Test(arguments: [true, false])
    func replaceKeepsTheLongerCopyAndTakesTheBackupsPlace(backupIsLonger: Bool) async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_006, in: try makeContext())
            try save(backupIsLonger ? Self.three : Self.two, for: theirs)
            let backed = try file(of: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 0.6, of: backupIsLonger ? 3 : 2), forWorkID: theirs.id)
            AO3HTMLLibraryStore.setCopyChapters(
                .init(count: backupIsLonger ? 3 : 2, postedThen: nil, since: nil), forWorkID: theirs.id
            )
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_006, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            let count = backupIsLonger ? 2 : 3
            try save(backupIsLonger ? Self.two : Self.three, for: mine)
            AO3HTMLLibraryStore.setCopyChapters(.init(count: count, postedThen: nil, since: nil), forWorkID: mine.id)
            AO3HTMLLibraryStore.setProgress(place(1, 0.1, of: count, readAt: Date()), forWorkID: mine.id)
            let here = try file(of: mine)
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .replaceLibrary
            )
            #expect(summary.restoredHTMLCopies == (backupIsLonger ? 1 : 0) && summary.failedHTMLCopies == 0)
            #expect(try file(of: mine) == (backupIsLonger ? backed : here))
            #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: mine.id)?.count == 3)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(2, 0.6, of: 3))
        }
    }

    /// Read to the end of the two chapters the backup had: the third is next in the copy here.
    @Test func aPlaceAtTheEndGoesOnInACopyWithMore() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_007, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 1, of: 2), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_007, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.three, for: mine)
            _ = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .replaceLibrary
            )
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id)
                == Place(afterChapter: 2, of: 3, replacing: place(2, 1, of: 2)))
        }
    }

    // MARK: Files this app didn't write

    @Test func aCopyThisAppWouldNotHaveSavedIsRefusedAndTheRestIsRestored() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_008, in: try makeContext())
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id) }
            try save(Self.two, for: theirs)
            let copy = try String(decoding: file(of: theirs), as: UTF8.self)
            let archive = try backUp([theirs], defaults: defaults)
            let entry = KudosBackupHTMLCopies.copyName(theirs.id)

            for added in [
                "<script>x()</script>", "<img src=\"https://a.example.com/x.png\" alt=\"\" />",
                "<iframe src=\"https://a.example.com/\"></iframe>", "<p onclick=\"x()\">Lamp</p>"
            ] {
                let changed = copy.replacingOccurrences(of: "<p>One lamp.</p>", with: "<p>One lamp.</p>\(added)")
                #expect(changed != copy)
                let context = try makeContext()
                let summary = try await KudosBackupService.restoreFile(
                    contents(archive, changing: [entry: Data(changed.utf8)]),
                    into: context, defaults: defaults, mode: .merge
                )
                #expect(summary.failedHTMLCopies == 1 && summary.restoredHTMLCopies == 0, "\(added)")
                #expect(summary.conflictMessage.contains("1 HTML download couldn't be restored"))
                let mine = try onlyWork(in: context)
                #expect(!AO3HTMLLibraryStore.hasReadableHTML(for: mine))
                #expect(!AO3HTMLLibraryStore.hasCopy(forWorkID: mine.id))
                #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == nil)
            }

            // What is around the text is written again, whatever the file had there.
            let framed = copy.replacingOccurrences(of: "<body>", with: "<body onload=\"x()\">")
            #expect(framed != copy)
            let context = try makeContext()
            let summary = try await KudosBackupService.restoreFile(
                contents(archive, changing: [entry: Data(framed.utf8)]),
                into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.restoredHTMLCopies == 1)
            #expect(try file(of: onlyWork(in: context)) == Data(copy.utf8))
        }
    }

    @Test func aCopyThatIsHereOutlivesADamagedOne() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_009, in: try makeContext())
            try save(Self.three, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 0.5, of: 3), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            let mine = work(930_000_009, uuid: theirs.id, in: context)
            try context.save()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: mine.id) }
            try save(Self.three, for: mine)
            AO3HTMLLibraryStore.setProgress(place(1, 0.3, of: 3), forWorkID: mine.id)
            let here = try file(of: mine)
            let summary = try await KudosBackupService.restoreFile(
                contents(archive, changing: [KudosBackupHTMLCopies.copyName(theirs.id): Data("<html>".utf8)]),
                into: context, defaults: defaults, mode: .replaceLibrary
            )
            #expect(summary.failedHTMLCopies == 1)
            #expect(try file(of: mine) == here)
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(2, 0.5, of: 3))
        }
    }

    /// "Your place is kept": the next download goes on from it.
    @Test func thePlaceOfACopyThatFailedWaitsForTheNextOne() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_014, in: try makeContext())
            try save(Self.two, for: theirs)
            AO3HTMLLibraryStore.setProgress(place(2, 0.5, of: 2), forWorkID: theirs.id)
            let archive = try backUp([theirs], defaults: defaults)

            let context = try makeContext()
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id) }
            let summary = try await KudosBackupService.restoreFile(
                contents(archive, changing: [KudosBackupHTMLCopies.copyName(theirs.id): Data("<html>".utf8)]),
                into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.failedHTMLCopies == 1)
            let mine = try onlyWork(in: context)
            #expect(!AO3HTMLLibraryStore.hasReadableHTML(for: mine))
            // A place alone holds no chapters, so "new chapters" doesn't count from it.
            #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: mine.id) == nil)
            try await AO3HTMLLibraryStore.install(download(Self.three), updatedAt: 1, for: mine)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == place(2, 0.5, of: 3))
        }
    }

    @Test func onlyRealPicturesOfTheCopyAndAddressesTheAppAsksForComeIn() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_010, in: try makeContext())
            let id = theirs.id
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: id) }
            let site = "https://pictures.example.com"
            try save([("Lamps", """
            <p>One lamp.</p><p><img src="\(site)/1.png" alt="" /><img src="\(site)/2.png" alt="" /></p>
            """)], for: theirs)
            let url = AO3HTMLLibraryStore.htmlURL(for: theirs)
            let wanted = AO3HTMLPictures.wanted(besideCopy: url)
            #expect(wanted.count == 2)
            let archive = try backUp([theirs], defaults: defaults)

            let stranger = try #require(AO3HTMLPictures.address(for: "https://other.example.com/9.png"))
            let router = try #require(URL(string: "https://192.168.1.1/x.png"))
            let changed: [String: Data?] = [
                // Not a picture, and a picture that no page of the copy shows.
                KudosBackupHTMLCopies.pictureName(wanted[0].name, of: id): Data("<svg/>".utf8),
                KudosBackupHTMLCopies.pictureName(AO3HTMLPictures.name(for: stranger), of: id): Self.png,
                KudosBackupHTMLCopies.stateName(id): try state(.init(
                    progress: nil, chapters: nil, opensHTML: true, wantedPictures: [
                        .init(name: wanted[0].name, url: router),
                        .init(name: wanted[0].name, url: stranger),
                        .init(name: AO3HTMLPictures.name(for: stranger), url: stranger),
                        wanted[1]
                    ]
                ))
            ]
            let context = try makeContext()
            _ = try await KudosBackupService.restoreFile(
                contents(archive, changing: changed), into: context, defaults: defaults, mode: .merge
            )
            #expect(AO3HTMLLibraryStore.hasReadableHTML(for: try onlyWork(in: context)))
            #expect(AO3HTMLPictures.savedNames(besideCopy: url).isEmpty)
            #expect(AO3HTMLPictures.wanted(besideCopy: url) == [wanted[1]])
        }
    }

    @Test(arguments: [
        Place(chapter: 9, fraction: 0.5, readAt: Date(timeIntervalSince1970: 1_790_000_000), chapterNumber: 9, chapterCount: 2),
        Place(chapter: -4, fraction: 0.5, readAt: Date(timeIntervalSince1970: 1_790_000_000), chapterNumber: -4, chapterCount: 2),
        Place(chapter: 3, fraction: 0, readAt: Date(timeIntervalSince1970: 1_790_000_000), chapterCount: 2, chaptersBefore: .max)
    ])
    func aPlaceThatIsNoPlaceInTheCopyLeavesTheDate(place: Place) {
        let checked = place.checked(chapterCount: 2)
        #expect(checked == Place(chapter: 0, fraction: 0, readAt: Self.readAt))
        #expect(checked.moved(toChapters: ["Lamps", "Tide"]).readAt == Self.readAt)
    }

    @Test func aPlacesOtherNumbersAreHeldToWhatTheyCanBe() {
        var odd = place(2, 7, of: -3)
        (odd.part, odd.partCount, odd.partFraction) = (8, 3, 0.5)
        odd.locator = "{\"href\":\"text/chapter1.xhtml\"}"
        odd.seededFrom = String(repeating: "x", count: 5_000)
        odd.seededChapterCount = -1
        #expect(odd.checked(chapterCount: 2) == place(2, 1, of: 2))

        // The first test builds kept only the page.
        let state = KudosBackupHTMLCopies.State(
            progress: Place(chapter: 7, fraction: 0.5), chapters: nil, opensHTML: true, wantedPictures: nil
        )
        #expect(state.checkedProgress == Place(chapter: 7, fraction: 0.5))

        var part = place(1, 0.5, of: 2)
        (part.part, part.partCount, part.partFraction) = (1, 3, 0.25)
        #expect(part.checked(chapterCount: 2) == part)
    }

    @Test func aStateThatCannotBeReadCostsOnlyThePlace() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_011, in: try makeContext())
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id) }
            try save(Self.two, for: theirs)
            let copy = try file(of: theirs)
            let archive = try backUp([theirs], defaults: defaults)
            let context = try makeContext()
            let summary = try await KudosBackupService.restoreFile(
                contents(archive, changing: [KudosBackupHTMLCopies.stateName(theirs.id): Data("[]".utf8)]),
                into: context, defaults: defaults, mode: .merge
            )
            let mine = try onlyWork(in: context)
            #expect(summary.restoredHTMLCopies == 1)
            #expect(try file(of: mine) == copy)
            #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: mine.id)?.count == 2)
            #expect(AO3HTMLLibraryStore.progress(forWorkID: mine.id) == nil)
            #expect(summary.failedHTMLPlaces == 1)
            #expect(summary.conflictMessage == "Your place in 1 HTML download couldn't be read from the backup.")
            #expect(mine.opensHTMLCopy)
        }
    }

    /// One letter changed on the way: the archive's own check finds it.
    @Test func aCopyWhoseBytesChangedIsNotRestored() async throws {
        try await withDefaults { defaults in
            let theirs = work(930_000_019, in: try makeContext())
            defer { AO3HTMLLibraryStore.removeCopy(forWorkID: theirs.id) }
            try save(Self.two, for: theirs)
            var archive = try backUp([theirs], defaults: defaults)
            let word = try #require(archive.range(of: Data("One lamp.".utf8)))
            archive.replaceSubrange(word, with: Data("Two lamp.".utf8))
            let context = try makeContext()
            let summary = try await KudosBackupService.restoreFile(
                KudosBackupContents(zipData: archive), into: context, defaults: defaults, mode: .merge
            )
            #expect(summary.failedHTMLCopies == 1 && summary.restoredHTMLCopies == 0)
            #expect(!AO3HTMLLibraryStore.hasReadableHTML(for: try onlyWork(in: context)))
        }
    }

    @Test func onlyTheNamesAnExportWritesAreCopies() {
        let id = UUID()
        #expect(KudosBackupHTMLCopies.workID(ofCopy: KudosBackupHTMLCopies.copyName(id)) == id)
        for name in [
            KudosBackupHTMLCopies.stateName(id), KudosBackupHTMLCopies.pictureName("a.html", of: id),
            "HTML/\(id.uuidString.lowercased()).html", "HTML/../\(id.uuidString).html", "HTML/.html",
            "Works/\(id.uuidString).html", "\(id.uuidString).html"
        ] {
            #expect(KudosBackupHTMLCopies.workID(ofCopy: name) == nil, "\(name)")
        }
    }
}
}
