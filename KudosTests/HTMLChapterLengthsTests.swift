import Foundation
import Testing
@testable import Kudos

/// An HTML-only download (AO3 no longer serves EPUBs) still gives its chapter
/// bars real heights: the words per chapter are counted from the saved file,
/// locally, with no request.
struct HTMLChapterLengthsTests {
    private func savedDownload(_ name: String) throws -> URL {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(String(contentsOf: fixture, encoding: .utf8))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("html-lengths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("work.html")
        try Data(sanitized.utf8).write(to: file)
        return file
    }

    @Test func countsWordsPerChapterOfASavedDownload() throws {
        let file = try savedDownload("ao3_download_multi_chapter")
        let lengths = try ChapterLengthCache.htmlChapterLengths(ofHTMLAt: file)
        // Prose words plus the heading's: "Chapter 1: The First Night" adds 5, "Chapter 2: Morning" 3.
        #expect(lengths.words == [29, 20])
        // Progress for an HTML work counts chapters equally, so the weights stay equal.
        #expect(lengths.positions == [1, 1])
    }

    @Test func cachesUntilTheFileChanges() throws {
        let file = try savedDownload("ao3_download_multi_chapter")
        let cache = file.deletingLastPathComponent().appendingPathComponent("cache", isDirectory: true)
        let id = UUID()
        // A whole second: a finer time can come back a hair off after it is set again below.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_796_600_000)], ofItemAtPath: file.path
        )

        let first = ChapterLengthCache.htmlLengths(workID: id, fileURL: file, directory: cache)
        #expect(first?.words == [29, 20])
        // The EPUB key for the same work is untouched by the HTML record.
        #expect(ChapterLengthCache.weights(workID: id, fileURL: file, directory: cache) == nil)

        // The record answers, not a second read: other text of the same size and date
        // gives the same counts.
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let date = try #require(attributes[.modificationDate] as? Date)
        let size = try #require((attributes[.size] as? NSNumber)?.intValue)
        try Data(repeating: UInt8(ascii: "x"), count: size).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(ChapterLengthCache.htmlLengths(workID: id, fileURL: file, directory: cache)?.words == [29, 20])

        try Data("<html><body>replaced</body></html>".utf8).write(to: file)
        #expect(ChapterLengthCache.htmlLengths(workID: id, fileURL: file, directory: cache) == nil)
    }
}
