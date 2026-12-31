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

    /// Captured with the original two services at 02cad4f5a and pinned SwiftSoup 2.13.5.
    @Test func realDownloadBytesAndIndexesMatchBeforeRebuild() throws {
        typealias Entry = AO3HTMLDownloadParser.ChapterIndexEntry
        let fixtures: [(String, Int, String, [Entry])] = [
            (
                "ao3_download_one_chapter", 2669,
                "e0780a6bd2d0d7e57b2ca76cde8d855b0ff6371f8248f09f7293638cfa943607",
                [
                    Entry(
                        position: 1, title: "Sodium Lamp",
                        contentHash: "8c1a6dbdf55a288b8b60b55f6bb5b58316cc3b03f98abc201a67d996129c3fd3"
                    )
                ]
            ),
            (
                "ao3_download_multi_chapter", 4619,
                "6a4d18c7281474dfffba8cb0d273f2093c216753c2511a38e3eb5d2ab14407e9",
                [
                    Entry(
                        position: 1, title: "Chapter 1: The First Night",
                        contentHash: "84c2847325d22b6a4db27fbf05eb6b53b2b94e9ee47fc5b6f46f141126aff693"
                    ),
                    Entry(
                        position: 2, title: "Chapter 2: Morning",
                        contentHash: "8900586a0aba903f1d57b1798ae99b4e806a9b65d0f7c4426259e307d0f47247"
                    )
                ]
            ),
            (
                "ao3_download_no_chapters", 2018,
                "db938af98c08445840f490790ab3a19ef055797e13fc287225236d6be88903b2",
                []
            ),
            (
                "ao3_download_inline_image", 2439,
                "de5651282e8fdc3dd44dc9208118402b942ef8fbea80f6dd444aa145fe3cd5d3",
                [
                    Entry(
                        position: 1, title: "Glass Negative",
                        contentHash: "09d7092c12f80086f47a2ad2e61139614f0cc89e0f9f04351ccec31dbfa8804a"
                    )
                ]
            ),
            (
                "ao3_download_wip_one_chapter", 3076,
                "a4ec22e57dbd3f95659ed71dbda7e59f0d5b2daebf190adc0d7954904d47a96a",
                [
                    Entry(
                        position: 1, title: "Chapter 1: The Lamp",
                        contentHash: "8351eeae7fa8991aa3427e4301c0b81b0b712b460d3075498a622763055ba13a"
                    )
                ]
            )
        ]
        for (name, count, digest, entries) in fixtures {
            let raw = try rawFixture(name)
            let bytes = try AO3HTMLDownloadSanitizer.sanitize(Data(raw.utf8))
            #expect(bytes.count == count)
            let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            #expect(fingerprint == digest)
            #expect(try AO3HTMLDownloadParser.chapterIndex(in: bytes) == entries)
            #expect(try AO3HTMLDownloadParser.chapterIndex(in: raw) == entries)
        }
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

    @Test(arguments: ["endnotes１", " endnotes1", "endnotes1 "])
    func onlyLiteralASCIIEndnoteIDsCanHideAChapter(_ id: String) throws {
        let fixture = try rawFixture("ao3_download_one_chapter")
        let body = #"<div class="userstuff">"#
        try #require(fixture.contains(body))
        let raw = fixture.replacingOccurrences(of: body, with: "<div class=\"userstuff\" id=\"\(id)\">")
        let scanned = try AO3HTMLDownloadParser.chapters(in: raw)
        let sanitized = try AO3HTMLDownloadParser.chapters(inRawDownload: Data(raw.utf8))
        try #require(scanned.count == 1)
        #expect(sanitized == scanned)
        #expect(scanned[0].proseText.contains("Riley counted"))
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
          <div class="userstuff"><p>Body beside a note header.</p></div>
          <div class="meta group"><h2 class="heading">Heading beside a note body</h2></div>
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
        #expect(sanitized.contains("Body beside a note header."))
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
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidMarkup) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    private func unterminatedChapterPrefix() throws -> String {
        let raw = try rawFixture("ao3_download_one_chapter")
        let chapter = try #require(raw.range(of: "<div id=\"chapters\" class=\"userstuff\">"))
        return String(raw[..<chapter.upperBound])
    }

    @Test func refusesMoreThan65536ChapterRegions() throws {
        let prefix = try unterminatedChapterPrefix()
        let suffix = "</div><div id='afterword'></div></body></html>"
        let regions = String(repeating: "<div></div>", count: 65_535)
        let atLimit = prefix + regions + "<div></div>" + suffix
        let layout = try AO3HTMLDownloadRegionScanner.scanDocument(Array(atLimit.utf8))
        #expect(layout.chapterRegions.count == 65_536)
        for extra in ["<div></div><div></div>", "<h2 class='toc-heading'></h2><div></div>"] {
            let input = prefix + regions + extra + suffix
            #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidMarkup) {
                _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(input.utf8))
            }
        }
    }

    @Test func manyUnterminatedOpeningTagsFailAsInvalidMarkup() throws {
        let raw = try unterminatedChapterPrefix() + String(repeating: "<a ", count: 100_000)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidMarkup) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    /// One pass. The same input rescanned from every `<` does not finish in a minute.
    @Test(.timeLimit(.minutes(1)))
    func unterminatedOpeningTagsAreOnePass() async throws {
        let raw = try unterminatedChapterPrefix() + String(repeating: "<a ", count: 1_000_000)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidMarkup) {
            _ = try AO3HTMLDownloadParser.chapters(in: raw)
        }
    }

    @Test func scannerCapsItsOwnStackBeforeAnyFragmentChecks() throws {
        let raw = try rawFixture("ao3_download_one_chapter")
        func nested(_ count: Int) -> [UInt8] {
            let tree = String(repeating: "<i>", count: count) + "x" + String(repeating: "</i>", count: count)
            return Array(raw.replacingOccurrences(of: "Riley counted", with: tree).utf8)
        }
        // html/body/chapters/userstuff/p are five open elements.
        let limit = AO3HTMLDownloadSanitizer.maxMarkupDepth
        let layout = try AO3HTMLDownloadRegionScanner.scanDocument(nested(limit + 3))
        #expect(layout.chapterRegions.count == 1)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(depthLimit: limit)) {
            _ = try AO3HTMLDownloadRegionScanner.scanDocument(nested(limit + 4))
        }
        let unmatched = try unterminatedChapterPrefix() + "<div class='userstuff'>"
            + String(repeating: "<i>", count: 1_000) + String(repeating: "</b>", count: 1_000)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(depthLimit: limit)) {
            _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(unmatched.utf8))
        }
    }

    @Test func parserEnforcesTheSmallerRegionDepthIndependently() throws {
        let raw = try rawFixture("ao3_download_one_chapter")
        let limit = AO3HTMLDownloadSanitizer.maxMarkupDepth
        let deep = String(repeating: "<i>", count: limit - 1) + "x" + String(repeating: "</i>", count: limit - 1)
        let changed = raw.replacingOccurrences(of: "Riley counted", with: deep)
        _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(changed.utf8))
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(depthLimit: limit)) {
            _ = try AO3HTMLDownloadParser.chapters(in: changed)
        }
    }

    @Test func requiresACompleteHTMLRootAndClosingLandmarks() throws {
        let raw = try rawFixture("ao3_download_one_chapter")
        typealias Failure = AO3HTMLDownloadSanitizer.SanitizeError
        for close in ["</html", "</html.foo>", "</html/>", "</1>", "", "</html><html></html>"] {
            let changed = raw.replacingOccurrences(of: "</html>", with: close)
            let expected: Failure = close == "</html><html></html>" ? .invalidDocumentShape : .invalidMarkup
            #expect(throws: expected) {
                _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(changed.utf8))
            }
        }
        for token in ["<html ", "<body>", "</head>", "id=\"preface\"", "id=\"afterword\"", "id=\"chapters\""] {
            let changed = raw.replacingOccurrences(of: token, with: "")
            let expected: Failure = token == "<html " ? .invalidMarkup : .invalidDocumentShape
            #expect(throws: expected) {
                _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(changed.utf8))
            }
        }
    }

    @Test func unquotedSlashCannotTruncateTheSecondChapter() throws {
        let raw = try rawFixture("ao3_download_multi_chapter")
        let original = try AO3HTMLDownloadParser.chapters(inRawDownload: Data(raw.utf8))
        let paragraph = "<p>The first night"
        try #require(raw.contains(paragraph))
        let bad = raw.replacingOccurrences(of: paragraph, with: "<div title=path/>inside</div>" + paragraph)
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidMarkup) {
            _ = try AO3HTMLDownloadParser.chapters(in: bad)
        }
        let good = raw.replacingOccurrences(of: paragraph, with: "<div title='path/'>inside</div>" + paragraph)
        let chapters = try AO3HTMLDownloadParser.chapters(inRawDownload: Data(good.utf8))
        try #require(chapters.count == 2)
        #expect(chapters[1] == original[1])
        #expect(chapters[0].proseText.contains("inside"))
    }

    @Test func rawProseAndManyImageAltsHaveSeparateProvenance() throws {
        let raw = try rawFixture("ao3_download_one_chapter")
        let images = (1...2_000).map { "<img alt='Diagram \($0)' />" }.joined()
        let change = "<span class='Kudos-Missing-Image'>Riley</span>" + images + " counted"
        let modified = raw.replacingOccurrences(of: "Riley counted", with: change)
        let chapters = try AO3HTMLDownloadParser.chapters(inRawDownload: Data(modified.utf8))
        let original = try AO3HTMLDownloadParser.chapters(inRawDownload: Data(raw.utf8))
        try #require(chapters.count == 1)
        #expect(chapters[0].proseText == original[0].proseText)
        #expect(chapters[0].contentHash == original[0].contentHash)
        #expect(chapters[0].missingImageAltTexts == (1...2_000).map { "Diagram \($0)" })
    }
}
