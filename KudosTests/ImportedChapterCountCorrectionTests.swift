import Foundation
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
}
}
