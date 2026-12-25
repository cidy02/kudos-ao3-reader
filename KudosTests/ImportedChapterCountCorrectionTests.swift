import Foundation
import SwiftData
import Testing
@testable import Kudos

/// The one-time fix for works imported before imports counted story chapters only:
/// a count the old import took from the spine ("3/3" for a Preface and two chapters)
/// becomes the story chapter count ("2/2"). Titles are invented.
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

    @Test func correctsOldImportsOnceAndLeavesTheRest() async throws {
        let container = try container()
        let context = ModelContext(container)
        let oldImport = try savedWork(in: context, chapters: "3/3", preface: true)
        let noPreface = try savedWork(in: context, chapters: "2/2", preface: false)
        let fromAO3 = try savedWork(
            in: context, chapters: "3/3", preface: true, sourceURL: "https://archiveofourown.org/works/900000123"
        )
        try context.save()
        defer {
            for work in [oldImport, noPreface, fromAO3] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let check = ModelContext(container)
        let works = try check.fetch(FetchDescriptor<SavedWork>())
        let chapters = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0.chapters) })
        #expect(chapters[oldImport.id] == "2/2")
        #expect(chapters[noPreface.id] == "2/2")
        #expect(chapters[fromAO3.id] == "3/3")
        #expect(defaults.bool(forKey: ImportedChapterCountCorrection.doneKey))

        // Once only: a work that looks the same later is not touched again.
        let later = try check.fetch(FetchDescriptor<SavedWork>()).first { $0.id == oldImport.id }
        later?.chapters = "3/3"
        try check.save()
        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        let recheck = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).first { $0.id == oldImport.id }
        #expect(recheck?.chapters == "3/3")
    }
}
