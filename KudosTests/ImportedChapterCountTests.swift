import Foundation
import SwiftData
import Testing
@testable import Kudos

/// A converted import with front matter (a PDF's "Preface") counts its story
/// chapters the way the chapter bars measure them. The spine count included the
/// Preface, so the work read one chapter more than the bars had lengths for, and
/// every bar drew at one height.
@MainActor
struct ImportedChapterCountTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    @Test func aPrefaceIsNotCountedAsAChapter() async throws {
        let words = { (count: Int) in "<p>\(String(repeating: "word ", count: count))</p>" }
        let data = try EPUBBuilder.archive(
            metadata: .init(title: "Invented Converted Work", author: "Invented Author"),
            chapters: [
                .init(title: "Preface", bodyXHTML: words(20)),
                .init(title: "Chapter 1", bodyXHTML: words(300)),
                .init(title: "Chapter 2", bodyXHTML: words(900))
            ]
        )
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-count-\(UUID().uuidString).epub")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let context = try makeContext()
        let result = try await UserDocumentImport.perform(source, verifyAvailability: false, into: context)
        let work = result.outcome.work
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let lengths = try EPUBDocument.storyChapterLengths(ofEPUBAt: work.fileURL)
        #expect(work.chapters == "\(lengths.words.count)/\(lengths.words.count)")
        #expect(work.chapters == "2/2")
    }

    /// Five chapters, of which the file's contents list names one or two: the import
    /// counts all five. With the list complete it counts the same five.
    @Test(arguments: [1, 2, 5])
    func anIncompleteContentsListCountsEveryPart(listed: Int) async throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-count-\(UUID().uuidString).epub")
        try PersistenceGateSuites.ImportedChapterCountCorrectionTests
            .partlyListedEPUB(spineCount: 5, listed: listed).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let context = try makeContext()
        let result = try await UserDocumentImport.perform(source, verifyAvailability: false, into: context)
        let work = result.outcome.work
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        #expect(work.chapters == "5/5")
    }
}
