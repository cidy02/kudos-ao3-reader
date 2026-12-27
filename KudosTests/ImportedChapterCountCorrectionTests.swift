import Foundation
import os
import SwiftData
import Testing
@testable import Kudos

/// The one-time fix for works imported before imports counted story chapters only:
/// a count the old import took from the spine ("3/3" for a Preface and two chapters)
/// becomes the story chapter count ("2/2"). Titles are invented.
extension PersistenceGateSuites {
// The pass takes the process-wide persistence gate, so it runs under the umbrella
// that serializes every suite that does.
@MainActor
@Suite(.serialized)
struct ImportedChapterCountCorrectionTests {
    // MARK: The decision

    @Test func aSpineCountWithFewerStoryChaptersIsCorrected() {
        #expect(ImportedChapterCountCorrection.correctedChapters(current: "3/3", spineCount: 3, storyCount: 2) == "2/2")
        #expect(ImportedChapterCountCorrection.correctedChapters(current: " 12 / 12 ", spineCount: 12, storyCount: 11)
            == "11/11")
    }

    @Test func anyOtherCountIsLeftAlone() {
        let cases: [(String, Int, Int?)] = [
            ("3/3", 4, 2),   // not the spine's length: came from somewhere else
            ("2/3", 3, 2),   // a work in progress, not written by an import
            ("3/3", 3, 3),   // already right
            ("3/3", 3, 4),   // more story chapters than counted: not this bug
            ("3/3", 3, nil), // couldn't measure
            ("3/3", 3, 0),
            ("3/3", 3, 1),   // one titled chapter against a longer spine: a failed split
            ("5/5", 5, 1),
            ("1/1", 1, 1),
            ("", 3, 2),
            ("3/?", 3, 2)
        ]
        for (current, spine, story) in cases {
            #expect(
                ImportedChapterCountCorrection.correctedChapters(current: current, spineCount: spine, storyCount: story)
                    == nil,
                "\(current) spine \(spine) story \(String(describing: story))"
            )
        }
    }

    // MARK: The pass

    private func container() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private final class Replacement { var happened = false }
    private final class SaveOrder { var calls = 0; var dirty = false; var recorded = false }
    private final class Measurement { var happened = false; var insideGate = false }
    private final class Opens { var count = 0 }
    /// Touched from the final block and from a main-queue block queued there.
    private nonisolated final class GateWatch: @unchecked Sendable {
        var scheduled = 0
        var ran = 0
        var sawHeld = false
    }

    private func insert(_ context: ModelContext, chapters: String, data: Data) throws -> SavedWork {
        let work = SavedWork(title: "Invented Old Import", author: "Invented Author", sourceURL: "")
        work.hasEPUB = true
        work.chapters = chapters
        try FileManager.default.createDirectory(
            at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: work.fileURL)
        context.insert(work)
        return work
    }

    private func storyEPUB(_ titles: [String]) throws -> Data {
        let words = { (count: Int) in "<p>\(String(repeating: "word ", count: count))</p>" }
        let chapters = titles.enumerated().map { index, title in
            EPUBBuilder.Chapter(title: title, bodyXHTML: words(200 * (index + 1)))
        }
        return try EPUBBuilder.archive(metadata: .init(title: "Invented Old Import"), chapters: chapters)
    }

    private func epub(withPreface: Bool) throws -> Data {
        let words = { (count: Int) in "<p>\(String(repeating: "word ", count: count))</p>" }
        var chapters: [EPUBBuilder.Chapter] = []
        if withPreface { chapters.append(.init(title: "Preface", bodyXHTML: words(20))) }
        chapters.append(.init(title: "Chapter 1", bodyXHTML: words(300)))
        chapters.append(.init(title: "Chapter 2", bodyXHTML: words(900)))
        return try EPUBBuilder.archive(metadata: .init(title: "Invented Old Import"), chapters: chapters)
    }

    private func savedWork(
        in context: ModelContext, chapters: String, preface: Bool, sourceURL: String = ""
    ) throws -> SavedWork {
        let work = SavedWork(title: "Invented Old Import", author: "Invented Author", sourceURL: sourceURL)
        work.hasEPUB = true
        work.chapters = chapters
        try FileManager.default.createDirectory(
            at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try epub(withPreface: preface).write(to: work.fileURL)
        context.insert(work)
        return work
    }

    @Test func correctsOldImportsAndLeavesTheRest() async throws {
        let container = try container()
        let context = ModelContext(container)
        let oldImport = try savedWork(in: context, chapters: "3/3", preface: true)
        let noPreface = try savedWork(in: context, chapters: "2/2", preface: false)
        let fromAO3 = try savedWork(
            in: context, chapters: "3/3", preface: true, sourceURL: "https://archiveofourown.org/works/900000123"
        )
        let before = Date(timeIntervalSince1970: 1_700_000_000)
        oldImport.lastModifiedAt = before
        noPreface.lastModifiedAt = before
        try context.save()
        defer {
            for work in [oldImport, noPreface, fromAO3] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        let byID = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0) })
        #expect(byID[oldImport.id]?.chapters == "2/2")
        #expect(byID[noPreface.id]?.chapters == "2/2")
        #expect(byID[fromAO3.id]?.chapters == "3/3")
        // The clock moves just past the old stamp, so Folder Sync carries the corrected
        // count rather than the folder's equally dated old one; an untouched work keeps its.
        let stepped = before.addingTimeInterval(ImportedChapterCountCorrection.clockStep)
        #expect(byID[oldImport.id]?.lastModifiedAt == stepped)
        #expect(byID[noPreface.id]?.lastModifiedAt == before)
        // And the next Folder Sync upload is requested, so other devices get it.
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)
    }

    /// A sync that brings the old count back, or a work restored later, is corrected
    /// on the next launch; a work whose file hasn't arrived yet waits for it.
    @Test func laterArrivalsAndRevertedCountsAreCorrectedNextLaunch() async throws {
        let container = try container()
        let context = ModelContext(container)
        let synced = try savedWork(in: context, chapters: "3/3", preface: true)
        let pending = try savedWork(in: context, chapters: "3/3", preface: true)
        let pendingFile = try Data(contentsOf: pending.fileURL)
        try FileManager.default.removeItem(at: pending.fileURL)
        try context.save()
        defer {
            for work in [synced, pending] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        var works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(works.first { $0.id == synced.id }?.chapters == "2/2")
        #expect(works.first { $0.id == pending.id }?.chapters == "3/3")

        // Sync puts the old count back on one work; the other's file arrives.
        let edit = ModelContext(container)
        try edit.fetch(FetchDescriptor<SavedWork>()).first { $0.id == synced.id }?.chapters = "3/3"
        try edit.save()
        try pendingFile.write(to: pending.fileURL)

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(works.first { $0.id == synced.id }?.chapters == "2/2")
        #expect(works.first { $0.id == pending.id }?.chapters == "2/2")
    }

    /// Two corrected works ask for one upload, a pass that corrects nothing asks for
    /// none, and neither does one with Folder Sync off or not automatic.
    @Test(arguments: [(true, true, 1), (true, false, 0), (false, true, 0)])
    func aPassAsksForOneUpload(connected: Bool, automatic: Bool, expected: Int) async throws {
        let container = try container()
        let context = ModelContext(container)
        let works = try (0..<2).map { _ in try savedWork(in: context, chapters: "3/3", preface: true) }
        try context.save()
        defer { for work in works { try? FileManager.default.removeItem(at: work.fileURL) } }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if connected { defaults.set(Data([1]), forKey: "folderSyncBookmarkData") }
        FolderSyncService.setAutoSyncEnabled(automatic, defaults: defaults)
        #expect(FolderSyncService.snapshot(defaults: defaults).isConnected == connected)
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .kudosSyncRelevantSettingChanged, object: nil, queue: nil
        ) { note in
            // Suites outside this umbrella post the same name while this one runs.
            if note.object is ImportedChapterCountCorrection { posts.withLock { $0 += 1 } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.map(\.chapters) == ["2/2", "2/2"])
        #expect(posts.withLock { $0 } == expected)

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        #expect(posts.withLock { $0 } == expected)
    }

    /// The app's own context has the work loaded, and changes its title before the
    /// correction (not saved yet) or after it. On disk, as in the app. A save there
    /// stores every field, so with an unsaved change the correction waits for the next
    /// launch; either way both changes are in the store in the end.
    @Test(arguments: [true, false])
    func aChangeInTheAppsContextAndTheCorrectionBothSurvive(changedFirst: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("correction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = try self.container().schema
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, url: folder.appendingPathComponent("test.store"))]
        )
        let main = container.mainContext
        main.autosaveEnabled = false
        let work = try savedWork(in: main, chapters: "3/3", preface: true)
        try main.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func stored() throws -> SavedWork {
            try #require(try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).first)
        }

        if changedFirst { work.title = "Renamed" }
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        #expect(try stored().chapters == (changedFirst ? "3/3" : "2/2"))
        if !changedFirst { work.title = "Renamed" }
        try main.save()
        #expect(try stored().title == "Renamed")
        #expect(try stored().chapters == (changedFirst ? "3/3" : "2/2"))

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        #expect(try stored().title == "Renamed")
        #expect(try stored().chapters == "2/2")
    }

    /// Where a reader can be in a Preface and two chapters, and whether the count may
    /// change under them.
    struct Place: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var spineIndex = 0
        var opened = false
        var wholeBook: Double?
        var isCorrected = false
    }

    nonisolated static let places = [
        Place(testDescription: "not started", isCorrected: true),
        Place(testDescription: "first part, whole-book position", opened: true, wholeBook: 0.05, isCorrected: true),
        Place(testDescription: "opened, no position", opened: true),
        Place(testDescription: "Chapter 1, no position", spineIndex: 1, opened: true),
        Place(testDescription: "Chapter 1, whole-book position", spineIndex: 1, opened: true, wholeBook: 0.3)
    ]

    /// Stopped at Chapter 1 (the second part of three), "2/2" would read as 100%, as
    /// "Chapter 2 of 2" and as caught up. Such a work keeps "3/3", unopened.
    @Test(arguments: places)
    func aCorrectionNeverMovesTheReaderOn(place: Place) async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        work.lastSpineIndex = place.spineIndex
        work.lastReadDate = place.opened ? Date(timeIntervalSince1970: 1_700_000_000) : nil
        work.legacyReaderProgress = place.wholeBook
        try context.save()
        let progressBefore = work.readingProgress
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try #require(try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).first)
        #expect(saved.chapters == (place.isCorrected ? "2/2" : "3/3"))
        if place.opened { #expect(saved.readingProgress == progressBefore) }
        let records = defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey) ?? [:]
        #expect((records[work.id.uuidString] != nil) == place.isCorrected)
    }

    /// The reader starts the work between the measurement and the save.
    @Test func aWorkStartedDuringTheMeasurementKeepsItsCount() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.beforeSaveForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ImportedChapterCountCorrection.beforeSaveForTesting = { _ in
            work.lastSpineIndex = 1
            try? context.save()
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try #require(try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).first)
        #expect(saved.lastSpineIndex == 1)
        #expect(saved.chapters == "3/3")
    }

    /// Five chapters, of which the contents list names one or two. The others may be
    /// chapters too, so the old spine count stays, and the file is recorded so the next
    /// launch does not open it again.
    @Test(arguments: [1, 2])
    func anIncompleteContentsListIsNotACount(listed: Int) async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = SavedWork(title: "Invented One Title", author: "Invented Author", sourceURL: "")
        work.hasEPUB = true
        work.chapters = "5/5"
        try FileManager.default.createDirectory(
            at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Self.partlyListedEPUB(spineCount: 5, listed: listed).write(to: work.fileURL)
        context.insert(work)
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "5/5")
        let checked = defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)
        #expect(checked?[work.id.uuidString] != nil)
        let opens = Opens()
        ImportedChapterCountCorrection.duringMeasureForTesting = { opens.count += 1 }
        defer { ImportedChapterCountCorrection.duringMeasureForTesting = nil }
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        #expect(opens.count == 0)
    }

    /// A sync that lands after the file is measured and before the gate keeps its date.
    /// The correction still applies, stepped from that newer date, and the read that
    /// decides it happens while the gate is held.
    @Test func aChangeBeforeTheGateKeepsTheNewerDate() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        work.lastModifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try context.save()
        defer {
            ImportedChapterCountCorrection.beforeSaveForTesting = nil
            ImportedChapterCountCorrection.duringRereadForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = Date(timeIntervalSince1970: 1_800_000_000)
        let seen = Measurement()
        ImportedChapterCountCorrection.beforeSaveForTesting = { _ in
            #expect(PersistenceOperationGate.active == nil)
            let edit = ModelContext(container)
            let row = try? edit.fetch(FetchDescriptor<SavedWork>()).first { $0.id == work.id }
            row?.title = "Synced Title"
            row?.lastModifiedAt = newer
            try? edit.save()
            seen.happened = true
        }
        ImportedChapterCountCorrection.duringRereadForTesting = {
            seen.insideGate = PersistenceOperationGate.active == .migration
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        #expect(seen.happened)
        #expect(seen.insideGate)
        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        let row = saved.first { $0.id == work.id }
        #expect(row?.chapters == "2/2")
        #expect(row?.title == "Synced Title")
        #expect(row?.lastModifiedAt == newer.addingTimeInterval(ImportedChapterCountCorrection.clockStep))
    }

    /// An AO3 identity merged in after the file was measured is no longer this pass's to change.
    @Test func anAO3IdentityArrivedBeforeTheSaveIsLeftAlone() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.beforeSaveForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ImportedChapterCountCorrection.beforeSaveForTesting = { _ in
            let edit = ModelContext(container)
            let row = try? edit.fetch(FetchDescriptor<SavedWork>()).first { $0.id == work.id }
            row?.ao3WorkID = 900000123
            try? edit.save()
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
        #expect(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[work.id.uuidString] == nil)
    }

    /// Other main-actor work never observes the gate during a pass that corrects two works.
    /// The probe is queued from inside the final block; it runs only once that block has returned.
    @Test func theGateIsNotHeldAcrossOtherMainActorWork() async throws {
        let container = try container()
        let context = ModelContext(container)
        let first = try savedWork(in: context, chapters: "3/3", preface: true)
        let second = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.duringRereadForTesting = nil
            for work in [first, second] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let watch = GateWatch()
        ImportedChapterCountCorrection.duringRereadForTesting = {
            watch.scheduled += 1
            // Queued, so it runs only after this synchronous block has released the gate.
            // A plain queue block is not the main actor; the read of the gate is.
            DispatchQueue.main.async {
                let held = MainActor.assumeIsolated { PersistenceOperationGate.active != nil }
                watch.ran += 1
                if held { watch.sawHeld = true }
            }
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }

        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == first.id }?.chapters == "2/2")
        #expect(saved.first { $0.id == second.id }?.chapters == "2/2")
        #expect(watch.scheduled == 2)
        #expect(watch.ran == 2)
        #expect(watch.sawHeld == false)
    }

    /// The upload is requested before the save, so a save that fails still leaves Folder Sync dirty.
    @Test func aFailedSaveStillMarksSyncDirty() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.saveForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ImportedChapterCountCorrection.saveForTesting = { _ in throw CocoaError(.fileWriteUnknown) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)
        #expect(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[work.id.uuidString] == nil)
    }

    /// Three failures of one stamp rest for seven days. The same stamp, once readable, is corrected then and not before.
    @Test func aRestedFileIsCorrectedAfterSevenDays() async throws {
        let container = try container()
        let context = ModelContext(container)
        let readable = try epub(withPreface: true)
        let work = try insert(context, chapters: "3/3", data: Data(count: readable.count))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: work.fileURL.path)
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let actor = ImportedChapterCountCorrection(modelContainer: container)

        for _ in 0..<ImportedChapterCountCorrection.failedOpenLimit {
            try await actor.run(defaults: defaults, now: stamp)
        }
        try readable.write(to: work.fileURL)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: work.fileURL.path)

        let early = stamp.addingTimeInterval(ImportedChapterCountCorrection.failureRest - 1)
        try await actor.run(defaults: defaults, now: early)
        var saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")

        let due = stamp.addingTimeInterval(ImportedChapterCountCorrection.failureRest)
        try await actor.run(defaults: defaults, now: due)
        saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "2/2")
    }

    /// Thirty one-chapter files sit in front of a correctable one. They are recorded
    /// on the first launch, so the next launch reaches the correctable file.
    @Test func oneChapterBooksDoNotStarveTheNext() async throws {
        let container = try container()
        let context = ModelContext(container)
        let oneChapter = try Self.partlyListedEPUB(spineCount: 5, listed: 1)
        let preface = try epub(withPreface: true)
        var files: [URL] = []
        for index in 0..<ImportedChapterCountCorrection.filesPerPass {
            let work = try insert(context, chapters: "5/5", data: oneChapter)
            work.dateAdded = Date(timeIntervalSince1970: Double(index))
            files.append(work.fileURL)
        }
        let fix = try insert(context, chapters: "3/3", data: preface)
        fix.dateAdded = Date(timeIntervalSince1970: 10_000)
        files.append(fix.fileURL)
        try context.save()
        defer { for url in files { try? FileManager.default.removeItem(at: url) } }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let actor = ImportedChapterCountCorrection(modelContainer: container)

        try await actor.run(defaults: defaults)
        var saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == fix.id }?.chapters == "3/3")

        try await actor.run(defaults: defaults)
        saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == fix.id }?.chapters == "2/2")
    }

    /// Thirty files that fail to open sit in front of a correctable one. Each is
    /// tried three times, and the launch after that reaches the correctable file.
    @Test func unreadableBooksDoNotStarveTheNext() async throws {
        let container = try container()
        let context = ModelContext(container)
        let preface = try epub(withPreface: true)
        var files: [URL] = []
        for index in 0..<ImportedChapterCountCorrection.filesPerPass {
            let work = try insert(context, chapters: "3/3", data: Data("not an epub \(index)".utf8))
            work.dateAdded = Date(timeIntervalSince1970: Double(index))
            files.append(work.fileURL)
        }
        let fix = try insert(context, chapters: "3/3", data: preface)
        fix.dateAdded = Date(timeIntervalSince1970: 10_000)
        files.append(fix.fileURL)
        try context.save()
        defer { for url in files { try? FileManager.default.removeItem(at: url) } }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let actor = ImportedChapterCountCorrection(modelContainer: container)

        for _ in 0..<ImportedChapterCountCorrection.failedOpenLimit {
            try await actor.run(defaults: defaults)
            let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
            #expect(saved.first { $0.id == fix.id }?.chapters == "3/3")
        }
        try await actor.run(defaults: defaults)
        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == fix.id }?.chapters == "2/2")
    }

    /// An unreadable file is opened three times, then left. A new size opens it again.
    @Test func anUnreadableFileStopsAfterThreeTries() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try insert(context, chapters: "3/3", data: Data("not an epub".utf8))
        try context.save()
        defer {
            ImportedChapterCountCorrection.duringMeasureForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let opens = Opens()
        ImportedChapterCountCorrection.duringMeasureForTesting = { opens.count += 1 }
        let actor = ImportedChapterCountCorrection(modelContainer: container)

        for _ in 0..<4 { try await actor.run(defaults: defaults) }
        #expect(opens.count == ImportedChapterCountCorrection.failedOpenLimit)

        try Data("not an epub, and longer now".utf8).write(to: work.fileURL)
        try await actor.run(defaults: defaults)
        #expect(opens.count == ImportedChapterCountCorrection.failedOpenLimit + 1)
        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
    }

    @Test func anOldStringIsNotACheck() throws {
        #expect(ImportedChapterCountCorrection.checkedFile(stored: "3/3") == nil)
        #expect(ImportedChapterCountCorrection.checkedFile(stored: ["chapters": 2]) == nil)
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["work": "3/3"], forKey: ImportedChapterCountCorrection.checkedKey)
        let asString = try #require(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey))
        #expect(ImportedChapterCountCorrection.checkedFile(stored: try #require(asString["work"])) == nil)
        defaults.set(
            ["work": ["chapters": "2/2", "bytes": 40, "modified": 1.5]],
            forKey: ImportedChapterCountCorrection.checkedKey
        )
        let asRecord = try #require(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey))
        #expect(
            ImportedChapterCountCorrection.checkedFile(stored: try #require(asRecord["work"]))
                == ImportedChapterCountCorrection.CheckedFile(chapters: "2/2", bytes: 40, modified: 1.5)
        )
    }

    /// A plain string remembered by an older build does not stop the pass. A file
    /// that fails to open is counted once, and the real file is corrected once it is readable.
    @Test func aFailedOpenIsRetriedAndAnOldStringDoesNotCount() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        let readable = try Data(contentsOf: work.fileURL)
        try Data("not an epub".utf8).write(to: work.fileURL)
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([work.id.uuidString: "3/3"], forKey: ImportedChapterCountCorrection.checkedKey)

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        var saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
        let stored = try #require(
            defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[work.id.uuidString]
        )
        #expect(ImportedChapterCountCorrection.checkedFile(stored: stored)?.failures == 1)

        try readable.write(to: work.fileURL)
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "2/2")
    }

    /// The same "3/3" on a different file is opened again. A check for a deleted work is dropped.
    @Test func aReplacedFileIsMeasuredAgainAndGoneWorksAreDropped() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try insert(context, chapters: "3/3", data: try storyEPUB(["Chapter 1", "Chapter 2", "Chapter 3"]))
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ghost = UUID().uuidString
        defaults.set(
            [ghost: ["chapters": "4/4", "bytes": 8, "modified": 1.0]],
            forKey: ImportedChapterCountCorrection.checkedKey
        )

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        var saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
        #expect(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[ghost] == nil)
        #expect(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[work.id.uuidString] != nil)

        try epub(withPreface: true).write(to: work.fileURL)
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "2/2")
    }

    /// Replacing the EPUB after it was measured and before the save must not store that measurement.
    @Test func aFileReplacedBeforeTheSaveIsLeftUnchecked() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.beforeSaveForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let replaced = Replacement()
        ImportedChapterCountCorrection.beforeSaveForTesting = { url in
            #expect(PersistenceOperationGate.active == nil)
            try? Data("replaced-during-measure".utf8).write(to: url)
            replaced.happened = true
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        #expect(replaced.happened)
        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "3/3")
        #expect(defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[work.id.uuidString] == nil)
    }

    /// The upload flag and the check for one work are stored before the next file is saved.
    @Test func eachSaveMarksSyncDirtyBeforeTheNextFile() async throws {
        let container = try container()
        let context = ModelContext(container)
        let first = try savedWork(in: context, chapters: "3/3", preface: true)
        let second = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.beforeSaveForTesting = nil
            for work in [first, second] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seen = SaveOrder()
        ImportedChapterCountCorrection.beforeSaveForTesting = { _ in
            seen.calls += 1
            if seen.calls == 2 {
                seen.dirty = FolderSyncService.snapshot(defaults: defaults).isDirty
                let stored = defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey) ?? [:]
                seen.recorded = stored[first.id.uuidString] != nil || stored[second.id.uuidString] != nil
            }
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        #expect(seen.calls == 2)
        #expect(seen.dirty)
        #expect(seen.recorded)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)
    }

    /// Files are opened with the migration gate free. A save waits for it, and does not happen while it is held.
    @Test func theGateIsHeldOnlyAroundTheSave() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer {
            ImportedChapterCountCorrection.duringMeasureForTesting = nil
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let measured = Measurement()
        ImportedChapterCountCorrection.duringMeasureForTesting = {
            measured.happened = true
            #expect(PersistenceOperationGate.active == nil)
        }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        #expect(measured.happened)
        var saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "2/2")

        ImportedChapterCountCorrection.duringMeasureForTesting = nil
        let blocked = try savedWork(in: context, chapters: "3/3", preface: true)
        try context.save()
        defer { try? FileManager.default.removeItem(at: blocked.fileURL) }
        let tookGate = PersistenceOperationGate.begin(.migration)
        #expect(tookGate)
        defer { if tookGate { PersistenceOperationGate.end(.migration) } }
        let blockedDefaults = try #require(UserDefaults(suiteName: suite + ".blocked"))
        defer { blockedDefaults.removePersistentDomain(forName: suite + ".blocked") }
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: blockedDefaults)
        saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == blocked.id }?.chapters == "3/3")
        #expect(blockedDefaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)?[blocked.id.uuidString] == nil)
    }

    /// `spineCount` chapter files, and a nav document that names only the first `listed`.
    static func partlyListedEPUB(spineCount: Int, listed: Int) throws -> Data {
        let names = (1...spineCount).map { "chapter-\($0).xhtml" }
        let manifest = names.enumerated().map { index, name in
            "    <item id=\"chapter-\(index + 1)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n")
        let spine = names.indices.map { "    <itemref idref=\"chapter-\($0 + 1)\"/>" }.joined(separator: "\n")
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">invented-one-title</dc:identifier>
            <dc:title>Invented One Title</dc:title>
            <dc:language>en</dc:language>
            <meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(manifest)
          </manifest>
          <spine>
        \(spine)
          </spine>
        </package>
        """
        let links = names.prefix(listed).enumerated().map { index, name in
            "<li><a href=\"\(name)\">Chapter \(index + 1)</a></li>"
        }.joined()
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="en">
          <head><title>Contents</title></head>
          <body>
            <nav epub:type="toc" id="toc">
              <ol>
                \(links)
              </ol>
            </nav>
          </body>
        </html>
        """
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        func chapter(_ title: String) -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
              <head><title>\(title)</title></head>
              <body><h1>\(title)</h1><p>\(String(repeating: "word ", count: 40))</p></body>
            </html>
            """.utf8)
        }
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", Data(nav.utf8))
        ]
        for (index, name) in names.enumerated() {
            let title = index == 0 ? "Chapter 1" : "Untitled \(index + 1)"
            entries.append(("OEBPS/\(name)", chapter(title)))
        }
        return try MiniZip.archiveData(entries)
    }
}
}
