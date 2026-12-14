import CryptoKit
import Foundation
import Testing
@testable import Kudos

struct AO3HTMLDownloadParserTests {
    private func sanitizedFixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        let raw = try String(contentsOf: url, encoding: .utf8)
        return try AO3HTMLDownloadSanitizer.sanitize(raw)
    }

    private func rawFixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Independent of `AO3HTMLDownloadParser.sha256Hex`. A parser that hashes a
    /// constant, or that ignores the passage, still matches a test that calls
    /// the same function on both sides.
    private func passageDigest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    @Test func parsesOneChapterFixtureWithWorkTitleAndProseOnly() throws {
        let sanitized = try sanitizedFixture("ao3_download_one_chapter")
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 1)

        let expectedProse = "The lamp at the end of the pier stayed lit after the town went dark. "
            + "Riley counted twelve boats and wrote the number in the margin."
        #expect(chapters[0].position == 1)
        #expect(chapters[0].title == "Sodium Lamp")
        #expect(chapters[0].proseText == expectedProse)
        #expect(chapters[0].missingImageAltTexts.isEmpty)
        #expect(chapters[0].contentHash == passageDigest(expectedProse))
        #expect(chapters[0].isReadable)
    }

    @Test func parsesMultiChapterFixtureAndExcludesSummariesAndNotes() throws {
        let sanitized = try sanitizedFixture("ao3_download_multi_chapter")
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 2)

        let expectedFirst = "The first night on the pier, the lamp hummed and the water took the light. "
            + "Riley stayed until the tide covered the lowest step."
        let expectedSecond = "By morning the lamp was cold. "
            + "Riley copied the count into a clean notebook and closed it."

        #expect(chapters[0].position == 1)
        #expect(chapters[0].title == "Chapter 1: The First Night")
        #expect(chapters[0].proseText == expectedFirst)
        #expect(chapters[0].contentHash == passageDigest(expectedFirst))
        #expect(chapters[0].contentHash != chapters[1].contentHash)

        #expect(chapters[1].position == 2)
        #expect(chapters[1].title == "Chapter 2: Morning")
        #expect(chapters[1].proseText == expectedSecond)
        #expect(chapters[1].contentHash == passageDigest(expectedSecond))

        // The notes are still in the saved document. A sanitiser that deletes
        // `#endnotes`, `#endnotesN`, or the afterword would otherwise leave the
        // "not in chapter prose" checks green.
        #expect(sanitized.contains("id=\"endnotes1\""))
        #expect(sanitized.contains("The step was still there in the morning."))
        #expect(sanitized.contains("id=\"endnotes2\""))
        #expect(sanitized.contains("The notebook stayed shut."))
        #expect(sanitized.contains("id=\"endnotes\""))
        #expect(sanitized.contains("That is the whole pier."))

        // Preface summary/notes, chapter summaries/notes, `#endnotes1`, `#endnotes2`, and `#endnotes`
        // must never appear in chapter prose or inflate the chapter count.
        for chapter in chapters {
            #expect(!chapter.proseText.contains("Tide times are invented."))
            #expect(!chapter.proseText.contains("The step was still there in the morning."))
            #expect(!chapter.proseText.contains("The notebook stayed shut."))
            #expect(!chapter.proseText.contains("That is the whole pier."))
        }
    }

    @Test func parsesInlineImageFixtureExcludingMissingImageSpanFromProseAndHash() throws {
        let sanitized = try sanitizedFixture("ao3_download_inline_image")
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 1)

        let expectedProse = "The plate shows the lamp as a pale column against a dark street. "
            + "The caption is scratched into the glass."
        #expect(chapters[0].position == 1)
        #expect(chapters[0].title == "Glass Negative")
        #expect(chapters[0].proseText == expectedProse)
        #expect(!chapters[0].proseText.contains("A glass plate negative of a street lamp"))
        #expect(chapters[0].missingImageAltTexts == ["A glass plate negative of a street lamp"])
        #expect(chapters[0].contentHash == passageDigest(expectedProse))
    }

    @Test func parsesWIPOneOfUnknownFixtureFollowingChapterPartialMarkupAndExcludingNotes() throws {
        let sanitized = try sanitizedFixture("ao3_download_wip_one_chapter")
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 1)

        let expectedProse = "The lamp stayed lit while the next chapter was still unwritten."
        #expect(chapters[0].position == 1)
        #expect(chapters[0].title == "Chapter 1: The Lamp")
        #expect(chapters[0].proseText == expectedProse)
        #expect(chapters[0].contentHash == passageDigest(expectedProse))
        #expect(sanitized.contains("id=\"endnotes1\""))
        #expect(sanitized.contains("The rest is not written yet."))
        #expect(sanitized.contains("id=\"endnotes\""))
        #expect(sanitized.contains("More when the tide turns."))
        #expect(sanitized.contains("Posted as far as the lamp."))
        #expect(!chapters[0].proseText.contains("Posted as far as the lamp."))
        #expect(!chapters[0].proseText.contains("The rest is not written yet."))
        #expect(!chapters[0].proseText.contains("More when the tide turns."))
    }

    @Test func nestedChapterMarkupInsideProseOrNotesDoesNotAddAChapterOrMoveLaterProse() throws {
        let baseMulti = try rawFixture("ao3_download_multi_chapter")
        let originalChapters = try AO3HTMLDownloadParser.chapters(
            in: try AO3HTMLDownloadSanitizer.sanitize(baseMulti)
        )
        try #require(originalChapters.count == 2)

        let targetNeedle = "<p>The first night on the pier, the lamp hummed and the water took the light. "
            + "Riley stayed until the tide covered the lowest step.</p>"
        let injectedProse = """
        \(targetNeedle)
        <div class="meta group">
          <h2 class="heading">Chapter 99: Nested Decoy</h2>
        </div>
        <div class="userstuff">
          <p>Quoted meta block inside chapter one.</p>
        </div>
        <p>Trailing sentence still inside chapter one.</p>
        """
        let endnoteNeedle = "<blockquote class=\"userstuff\">"
            + "<p>The step was still there in the morning.</p></blockquote>"
        let injectedEndnote = """
        \(endnoteNeedle)
        <div class="meta group"><h2 class="heading">Chapter 100: Endnote Decoy</h2></div>
        <div class="userstuff"><p>Decoy inside endnotes1.</p></div>
        """

        let modified = baseMulti
            .replacingOccurrences(of: targetNeedle, with: injectedProse)
            .replacingOccurrences(of: endnoteNeedle, with: injectedEndnote)
        #expect(modified != baseMulti)

        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(modified)
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 2)

        #expect(chapters[0].position == 1)
        #expect(chapters[0].title == "Chapter 1: The First Night")
        #expect(chapters[0].proseText.contains("The first night on the pier"))
        #expect(chapters[0].proseText.contains("Quoted meta block inside chapter one."))
        #expect(chapters[0].proseText.contains("Trailing sentence still inside chapter one."))
        #expect(!chapters[0].proseText.contains("Decoy inside endnotes1."))

        // Chapter 2 must retain its exact title, position, prose, and hash.
        #expect(chapters[1] == originalChapters[1])
        #expect(chapters[0].contentHash != chapters[1].contentHash)
        #expect(chapters[1].contentHash == passageDigest(chapters[1].proseText))
    }

    @Test func endnoteIDsAreNotPostedChaptersEvenWhenClassesLookLikeOne() throws {
        let raw = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Notes - Author - Fandom</title></head>
        <body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
        <div id="chapters" class="userstuff">
          <div class="meta group" id="endnotes1">
            <h2 class="heading">Chapter 9: Not a chapter</h2>
          </div>
          <div class="userstuff" id="endnotes2">
            <p>This note must not be indexed as a chapter.</p>
          </div>
          <div class="meta group">
            <h2 class="heading">Chapter 1: Real</h2>
          </div>
          <div class="userstuff">
            <p>Real chapter prose.</p>
          </div>
        </div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
        </body>
        </html>
        """
        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(sanitized.contains("id=\"endnotes1\""))
        #expect(sanitized.contains("id=\"endnotes2\""))
        #expect(sanitized.contains("This note must not be indexed as a chapter."))
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 1)
        #expect(chapters[0].title == "Chapter 1: Real")
        #expect(chapters[0].proseText == "Real chapter prose.")
        #expect(!chapters[0].proseText.contains("This note must not be indexed"))
        #expect(chapters[0].contentHash == passageDigest("Real chapter prose."))
    }

    @Test func skeletonHasEmptyIndexAndEncodedIndexOmitsPlainText() throws {
        let skeleton = try sanitizedFixture("ao3_download_no_chapters")
        let skeletonChapters = try AO3HTMLDownloadParser.chapters(in: skeleton)
        #expect(skeletonChapters.isEmpty)

        let multi = try sanitizedFixture("ao3_download_multi_chapter")
        let entries = try AO3HTMLDownloadParser.chapterIndex(in: multi)
        try #require(entries.count == 2)
        let json = try AO3HTMLDownloadParser.encodeChapterIndex(entries)

        #expect(!json.contains("lamp hummed"))
        #expect(!json.contains("proseText"))
        let decoded = try AO3HTMLDownloadParser.decodeChapterIndex(json)
        #expect(decoded == entries)
    }

    @Test func parserRejectsAHundredSelfClosingDivsBeforeBuildingTheDOM() throws {
        let divs = String(repeating: "<div/>", count: 100)
        let raw = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Deep - Author - Fandom</title></head>
        <body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
        <div id="chapters" class="userstuff">
          <h2 class="toc-heading">Deep</h2>
          <div class="userstuff">\(divs)</div>
        </div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
        </body>
        </html>
        """
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(
            depthLimit: AO3HTMLDownloadSanitizer.maxMarkupDepth
        )) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    @Test func manyUnterminatedOpeningTagsFailAsInvalidDocumentShape() throws {
        let raw = String(repeating: "<a ", count: 100_000)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    /// One pass. The same input rescanned from every `<` does not finish in a minute.
    @Test(.timeLimit(.minutes(1)))
    func unterminatedOpeningTagsAreOnePass() async throws {
        let raw = String(repeating: "<a ", count: 1_000_000)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    /// The scanner caps its stack before `findMatchingOpenTag` walks every `<i>`.
    @Test func unmatchedEndTagsCannotGrowTheScannerStack() throws {
        let opens = String(repeating: "<i>", count: 1_000)
        let closes = String(repeating: "</b>", count: 1_000)
        let raw = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Stack - Author - Fandom</title></head>
        <body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
        <div id="chapters" class="userstuff">
          <h2 class="toc-heading">Stack</h2>
          <div class="userstuff">\(opens)\(closes)</div>
        </div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
        </body>
        </html>
        """
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(
            depthLimit: AO3HTMLDownloadSanitizer.maxMarkupDepth
        )) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }
}
