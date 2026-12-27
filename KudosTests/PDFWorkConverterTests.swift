import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import Kudos

/// Tests PDF → EPUB conversion against PDFs generated in-test, so each case states
/// exactly the document shape it depends on.
///
/// Fixtures are drawn with CoreGraphics rather than checked in: it keeps the inputs
/// readable, and it is the only way to produce an honestly *text-free* PDF for the
/// OCR path.
struct PDFWorkConverterTests {
    // MARK: - Fixture building

    /// Draws each element of `pages` as a page of text, one line per array entry.
    private func makePDF(pages: [[String]], attributes: [CFString: Any] = [:]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-\(UUID().uuidString)")
            .appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(
            url as CFURL,
            mediaBox: &box,
            attributes as CFDictionary
        ) else { throw PDFTestError.contextUnavailable }

        // CoreText rather than `CGContext.showText`, which is unavailable on iOS, and
        // rather than UIKit's PDF renderer, which would make this file iOS-only.
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for lines in pages {
            context.beginPage(mediaBox: &box)
            context.setFillColor(gray: 0, alpha: 1)
            var y = box.height - 72
            for line in lines {
                let attributed = NSAttributedString(
                    string: line,
                    attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
                )
                context.textPosition = CGPoint(x: 72, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
                y -= 16
            }
            context.endPage()
        }
        context.closePDF()
        return url
    }

    /// A PDF with no text operators at all — just a filled rectangle. Stands in for
    /// a scan, which is the case the OCR path exists for.
    private func makeImageOnlyPDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scan-\(UUID().uuidString)")
            .appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [:] as CFDictionary) else {
            throw PDFTestError.contextUnavailable
        }
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 20, y: 20, width: 260, height: 160))
        context.endPage()
        context.closePDF()
        return url
    }

    private enum PDFTestError: Error { case contextUnavailable }

    private func convert(_ url: URL, title: String = "Fallback Title") throws -> HTMLWorkConverter.Result {
        try PDFWorkConverter.convert(fileAt: url, fallbackTitle: title)
    }

    private func bodies(_ result: HTMLWorkConverter.Result) -> String {
        result.chapters.map(\.bodyXHTML).joined(separator: "\n")
    }

    // MARK: - Text layer

    /// Two paragraphs with a horizontal rule drawn between them (`rule: true`) or across the first paragraph's line
    /// (`rule: false`, a strike-through), the way calibre draws a FanFiction.net `<hr>`: a thin grey stroked path.
    private func makeRulePDF(ruleBetweenParagraphs: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-rule-\(UUID().uuidString)")
            .appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [:] as CFDictionary) else {
            throw PDFTestError.contextUnavailable
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        func draw(_ line: String, at y: CGFloat) {
            let attributed = NSAttributedString(string: line, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
            context.textPosition = CGPoint(x: 72, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0, alpha: 1)
        draw("The first scene ends with the door closing behind her.", at: 700)
        draw("The second scene opens on the morning after the storm.", at: 640)
        context.setStrokeColor(gray: 0.5, alpha: 1)
        context.setLineWidth(1)
        let ruleY: CGFloat = ruleBetweenParagraphs ? 672 : 704
        context.move(to: CGPoint(x: 72, y: ruleY))
        context.addLine(to: CGPoint(x: 540, y: ruleY))
        context.strokePath()
        context.endPage()
        drawFillerPage(in: context, box: &box)
        context.closePDF()
        return url
    }

    @Test func aRuleDrawnBetweenParagraphsBecomesASceneBreak() throws {
        let url = try makeRulePDF(ruleBetweenParagraphs: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        let first = try #require(body.range(of: "door closing behind her"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after the storm"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
    }

    @Test func aTypedSceneBreakStaysInsideItsChapter() throws {
        // No outline, so this takes the plain-text path, where `* * *` alone on a line used to start a new chapter.
        // Over 200 characters, or the page would be OCR'd instead (`textLayerThreshold`).
        let url = try makePDF(pages: [[
            "The first scene ends with the door closing behind her.",
            "",
            "* * *",
            "",
            "The second scene opens on the morning after the storm.",
            "The rain had stopped by the time the carriage reached the bridge, and the river",
            "below ran high and brown with everything the storm had carried down from the hills."
        ]])
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try convert(url)
        #expect(result.chapters.count == 1)
        let body = bodies(result)
        let first = try #require(body.range(of: "door closing behind her"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after the storm"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
    }

    @Test func aRuleThroughTextIsNotASceneBreak() throws {
        let url = try makeRulePDF(ruleBetweenParagraphs: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        #expect(body.contains("door closing behind her"))
        #expect(!body.contains("* * *"))
    }

    /// Letter page. `draw` is PDF user space (origin at the bottom left).
    /// A second page of ordinary prose. The converter treats a document under 200 characters as a scan and OCRs it
    /// (`textLayerThreshold`), which never sees drawn rules, so a one-page rule fixture would test the OCR path instead
    /// (LESSONS T3). Page 1, which the rule tests are about, is unchanged.
    private func drawFillerPage(in context: CGContext, box: inout CGRect) {
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0, alpha: 1)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let lines = [
            "Filler page. The rain had stopped by the time the carriage reached the bridge,",
            "and the river below ran high and brown with everything the storm had carried down",
            "from the hills. Nobody spoke until the lamps of the town came into view at last.",
        ]
        for (index, line) in lines.enumerated() {
            let attributed = NSAttributedString(string: line, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 16)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        context.endPage()
    }

    private func drawPDF(width: CGFloat = 612, height: CGFloat = 792, _ draw: (CGContext) -> Void) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-draw-\(UUID().uuidString)")
            .appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [:] as CFDictionary) else {
            throw PDFTestError.contextUnavailable
        }
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0, alpha: 1)
        context.setStrokeColor(gray: 0.5, alpha: 1)
        context.setLineWidth(1)
        draw(context)
        context.endPage()
        drawFillerPage(in: context, box: &box)
        context.closePDF()
        return url
    }

    private func drawLine(_ text: String, at point: CGPoint, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attributed = NSAttributedString(
            string: text,
            attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
        )
        context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }

    private func stroke(_ a: CGPoint, _ b: CGPoint, in context: CGContext) {
        context.move(to: a)
        context.addLine(to: b)
        context.strokePath()
    }

    private func sceneBreakCount(in body: String) -> Int {
        body.components(separatedBy: "* * *").count - 1
    }

    @Test func aRuleBesideOtherTextIsStillASceneBreak() throws {
        // The note shares the rule's height and does not touch it. A crosses-text test that ignores x would drop the rule.
        let url = try drawPDF { context in
            drawLine("The first scene ends with the door closing behind her.", at: CGPoint(x: 72, y: 700), in: context)
            drawLine("Aside.", at: CGPoint(x: 450, y: 672), in: context)
            drawLine("The second scene opens on the morning after the storm.", at: CGPoint(x: 72, y: 640), in: context)
            stroke(CGPoint(x: 72, y: 672), CGPoint(x: 400, y: 672), in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        let first = try #require(body.range(of: "door closing behind her"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after the storm"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
        #expect(sceneBreakCount(in: body) == 1)
    }

    @Test func aBoxAroundAQuoteIsNotASceneBreak() throws {
        // Four strokes, not one rectangle: the top and bottom are wide enough to look like rules unless a vertical side crosses them.
        let url = try drawPDF { context in
            drawLine("Before the quote.", at: CGPoint(x: 72, y: 720), in: context)
            drawLine("A quoted line sits inside the box.", at: CGPoint(x: 90, y: 668), in: context)
            drawLine("After the quote.", at: CGPoint(x: 72, y: 600), in: context)
            stroke(CGPoint(x: 72, y: 700), CGPoint(x: 540, y: 700), in: context)
            stroke(CGPoint(x: 72, y: 640), CGPoint(x: 540, y: 640), in: context)
            stroke(CGPoint(x: 72, y: 640), CGPoint(x: 72, y: 700), in: context)
            stroke(CGPoint(x: 540, y: 640), CGPoint(x: 540, y: 700), in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        #expect(body.contains("Before the quote."))
        #expect(body.contains("inside the box"))
        #expect(body.contains("After the quote."))
        #expect(sceneBreakCount(in: body) == 0)
    }

    @Test func aShortFootnoteRuleIsNotASceneBreak() throws {
        // 128 pt is under 40% of a 612 pt page. A footnote rule is about that long; a scene break spans the text.
        let url = try drawPDF { context in
            drawLine("The chapter ends here.", at: CGPoint(x: 72, y: 700), in: context)
            stroke(CGPoint(x: 72, y: 660), CGPoint(x: 200, y: 660), in: context)
            drawLine("A note about the ending.", at: CGPoint(x: 72, y: 620), in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        #expect(body.contains("The chapter ends here."))
        #expect(body.contains("A note about the ending."))
        #expect(sceneBreakCount(in: body) == 0)
    }

    @Test func twoCloseStrokesAreOneSceneBreak() throws {
        let url = try drawPDF { context in
            drawLine("The first scene ends with the door closing behind her.", at: CGPoint(x: 72, y: 700), in: context)
            stroke(CGPoint(x: 72, y: 672), CGPoint(x: 540, y: 672), in: context)
            stroke(CGPoint(x: 72, y: 670), CGPoint(x: 540, y: 670), in: context)
            drawLine("The second scene opens on the morning after the storm.", at: CGPoint(x: 72, y: 640), in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        let first = try #require(body.range(of: "door closing behind her"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after the storm"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
        #expect(sceneBreakCount(in: body) == 1)
    }

    @Test func aRuleAtThePageEdgeIsNotASceneBreakAndOneInsetFromItIs() throws {
        let url = try drawPDF { context in
            stroke(CGPoint(x: 72, y: 788), CGPoint(x: 540, y: 788), in: context)
            stroke(CGPoint(x: 72, y: 740), CGPoint(x: 540, y: 740), in: context)
            drawLine("The first scene ends with the door closing behind her.", at: CGPoint(x: 72, y: 700), in: context)
            drawLine("The second scene opens on the morning after the storm.", at: CGPoint(x: 72, y: 640), in: context)
            stroke(CGPoint(x: 72, y: 100), CGPoint(x: 540, y: 100), in: context)
            stroke(CGPoint(x: 72, y: 4), CGPoint(x: 540, y: 4), in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let body = bodies(try convert(url))
        #expect(sceneBreakCount(in: body) == 2)
        let leading = try #require(body.range(of: "* * *"))
        let first = try #require(body.range(of: "door closing behind her"))
        let second = try #require(body.range(of: "morning after the storm"))
        let trailing = try #require(body.range(of: "* * *", options: .backwards))
        #expect(leading.upperBound < first.lowerBound)
        #expect(second.upperBound < trailing.lowerBound)
        #expect(leading != trailing)
    }

    @Test func aPrivateUseCharacterInTheProseStaysProse() throws {
        // The plain-text path used to replace every U+E000, so this sentence became a second scene break.
        // Over 200 characters, or the page would be OCR'd instead (`textLayerThreshold`).
        let marked = "She wrote \u{E000} in the margin."
        let url = try makePDF(pages: [[
            "The first scene ends with the door closing behind her.",
            "",
            "* * *",
            "",
            marked,
            "",
            "The second scene opens on the morning after the storm.",
            "The rain had stopped by the time the carriage reached the bridge, and the river",
            "below ran high and brown with everything the storm had carried down from the hills."
        ]])
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try convert(url)
        #expect(result.chapters.count == 1)
        let body = bodies(result)
        #expect(sceneBreakCount(in: body) == 1)
        #expect(body.contains(marked))
        #expect(!body.contains("She wrote * * *"))
        let first = try #require(body.range(of: "door closing behind her"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after the storm"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
    }

    @Test func outlineAndPlainTextKeepTheSameSceneBreak() throws {
        let url = try makePDF(pages: [
            [
                "The first scene ends with the door closing behind her.",
                "",
                "* * *",
                "",
                "The second scene opens on the morning after the storm."
            ],
            [
                "The next chapter starts on a new page, long after the rain had stopped and the carriage",
                "had crossed the bridge into a town that was only beginning to wake. (Enough text that the",
                "document has a real text layer: under 200 characters it is OCR'd, LESSONS T3.)"
            ]
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let plain = try convert(url)
        #expect(plain.chapters.count == 1)
        let plainBody = bodies(plain)
        let plainFirst = try #require(plainBody.range(of: "door closing behind her"))
        let plainRule = try #require(plainBody.range(of: "* * *"))
        let plainSecond = try #require(plainBody.range(of: "morning after the storm"))
        #expect(plainFirst.upperBound < plainRule.lowerBound && plainRule.upperBound < plainSecond.lowerBound)

        // shortcut: the outline half of this check is left out: PDFKit's `write(to:)` drops an outline added in code (on
        // macOS and iOS, verified 2026-11-27), so the fixture can't take the outline path; build the fixture with a
        // CoreGraphics outline if this path changes.
    }

    @Test func extractsProseAndRejoinsHardWrappedLines() throws {
        // PDF text comes out one line per *display* line; naive conversion would make
        // each its own paragraph and read terribly once reflowed.
        let url = try makePDF(pages: [[
            "Chapter 1: The Return",
            "",
            "She opened the door and found the room",
            "exactly as she had left it, down to the",
            "half-finished cup on the table.",
            "",
            "Nothing had moved for years."
        ]])
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try convert(url)
        let body = bodies(result)
        #expect(body.contains("She opened the door and found the room exactly as she had left it"))
        #expect(body.contains("<p>Nothing had moved for years.</p>"))
    }

    @Test func splitsOnChapterHeadingsUsingTheSharedTextRules() throws {
        let url = try makePDF(pages: [
            ["Chapter 1: Start", "", "First chapter prose."],
            ["Chapter 2: Finish", "", "Second chapter prose."]
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try convert(url)
        #expect(result.chapters.map(\.title) == ["Chapter 1: Start", "Chapter 2: Finish"])
    }

    @Test func dropsRunningHeadersAndPageNumbers() throws {
        // A running header on every page plus a bare page number is the single most
        // common reason a PDF conversion reads badly.
        let pages = (1...6).map { index in
            ["A Rescued Fic", "", "Body text for page \(index) of the story.", "", "\(index)"]
        }
        let url = try makePDF(pages: pages)
        defer { try? FileManager.default.removeItem(at: url) }

        let body = bodies(try convert(url))
        #expect(body.contains("Body text for page 1 of the story."))
        // The header repeats on every page, so it must not survive as prose.
        #expect(!body.contains("<p>A Rescued Fic</p>"))
        #expect(!body.contains("<p>3</p>"))
    }

    @Test func dehyphenatesWordsBrokenAcrossLines() throws {
        let url = try makePDF(pages: [["The corridor was unremark-", "able in every way."]])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(bodies(try convert(url)).contains("unremarkable in every way."))
    }

    @Test func readsTitleAuthorAndKeywordsFromDocumentAttributes() throws {
        let url = try makePDF(
            pages: [["Some prose to import."]],
            attributes: [
                kCGPDFContextTitle: "The Real Title",
                kCGPDFContextAuthor: "PDF Author",
                kCGPDFContextKeywords: "Fluff, Angst"
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try convert(url)
        #expect(result.metadata.title == "The Real Title")
        #expect(result.metadata.author == "PDF Author")
        // calibre writes a fic's tags into Keywords when it makes a PDF.
        #expect(result.metadata.subjects.contains("Fluff"))
        #expect(result.metadata.subjects.contains("Angst"))
    }

    @Test func fallsBackToTheFileNameWhenThePDFHasNoTitle() throws {
        let url = try makePDF(pages: [["Prose with no metadata."]])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try convert(url, title: "Named By File").metadata.title == "Named By File")
    }

    /// Draws `runs` as separate CoreText draws on the *same* baseline, which is how a
    /// real PDF stores a line whose font changes mid-way — around curly quotes, most
    /// often. `PDFPage.string` then reports each run as its own newline-separated
    /// entry, and the first version of this converter read each as a paragraph end.
    private func makeMultiRunPDF(lines: [[String]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("runs-\(UUID().uuidString)")
            .appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [:] as CFDictionary) else {
            throw PDFTestError.contextUnavailable
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0, alpha: 1)
        var y = box.height - 72
        for runs in lines {
            // An empty run list means a blank line: advance without drawing, so the
            // page really has the vertical gap that separates two paragraphs.
            guard !runs.isEmpty else {
                y -= 16
                continue
            }
            var x: CGFloat = 72
            for run in runs {
                let attributed = NSAttributedString(
                    string: run,
                    attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
                )
                let ctLine = CTLineCreateWithAttributedString(attributed)
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(ctLine, context)
                x += CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            }
            y -= 16
        }
        context.endPage()
        context.closePDF()
        return url
    }

    @Test func aLineSplitIntoSeveralRunsStaysOneParagraph() throws {
        // The regression the owner hit on a real file: one printed paragraph came out
        // as three, split at the quote marks. Runs on a shared baseline are one line,
        // and paragraph structure must come from geometry, not from `page.string`.
        let url = try makeMultiRunPDF(lines: [
            ["Yes I should be working on \"you're in the army now.", "\" I will finish it. I swear."],
            ["I'm just not feeling it right now, so enjoy this instead of the other thing."],
            [], [],                   // blank lines: the real paragraph separator
            ["Cold."]
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let body = bodies(try convert(url))
        // The two runs on the first baseline must stay one paragraph with their
        // continuation, never split at the quote. Quotes are XML-escaped in the body.
        #expect(body.contains("army now.&quot; I will finish it."))
        #expect(!body.contains("<p>&quot; I will finish it. I swear.</p>"))

        // NOT asserted here: that "Cold." after the blank lines becomes its own
        // paragraph. On iOS this fixture's multi-run page falls back to the
        // text-only heuristic — `numberOfCharacters` matches neither of PDFKit's
        // index conventions for it — so paragraph *separation* is not exercised by
        // this input, only fragment *joining* is. Separation is covered by
        // `extractsProseAndRejoinsHardWrappedLines`, whose page does take the
        // geometry path. Verifying both at once needs a real multi-run PDF; see
        // TASKS.md T-157 for that outstanding on-device check.
    }

    @Test func theTitleIsNotRepeatedAsTheFirstParagraph() throws {
        // Also from the real file: a PDF carries its title as ordinary page text, and
        // EPUBBuilder already emits the chapter title as an <h1>, so it appeared twice.
        let url = try makePDF(
            pages: [["Traveling Sword", "", "The story itself starts here and runs on."]],
            attributes: [kCGPDFContextTitle: "Traveling Sword"]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try convert(url)
        #expect(result.metadata.title == "Traveling Sword")
        let body = bodies(result)
        #expect(!body.contains("<p>Traveling Sword</p>"))
        #expect(body.contains("The story itself starts here"))
    }

    @Test func aCalibreMetadataPageFillsInRatingStatusAndFandom() throws {
        // The owner's report was that imported works showed only title, author and a
        // chapter count. Everything else comes from AO3's `dt`/`dd` markup, which a
        // synthesized EPUB had none of — so the preface now emits that block and the
        // importer's existing scanner reads it.
        let url = try makePDF(pages: [
            [
                "A Rescued Fic",
                "Story: A Rescued Fic",
                "Storylink: https://www.fanfiction.net/s/12345/1/",
                "Category: Frozen",
                "Genre: Romance/Fantasy",
                "Rating: M",
                "Status: Complete",
                "Words: 112438",
                "Content: Chapter 1 to 31 of 31 chapters",
                "Summary: The only copy left."
            ],
            ["Chapter 1: Start", "", "The story itself begins here and runs on for a while."]
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try convert(url)
        let body = bodies(result)
        // Rating is mapped to AO3's spelling, which is what the importer matches on:
        // an unmapped "M" was dropped entirely.
        #expect(body.contains("<dt>Rating:</dt>"))
        #expect(body.contains("Mature"))
        #expect(body.contains("<dt>Status:</dt>"))
        #expect(body.contains("Complete"))
        #expect(body.contains("<dt>Fandom:</dt>"))
        #expect(body.contains("Frozen"))
        #expect(body.contains("<dt>Chapters:</dt>"))
        #expect(body.contains("31/31"))
        // The story link survives as dc:source, which is what makes the origin badge
        // read FFN rather than "Imported".
        #expect(result.metadata.sourceURL == "https://www.fanfiction.net/s/12345/1/")
        // And the raw rating is not also dumped into the tag list, where it showed up
        // as a stray "M" freeform.
        #expect(!result.metadata.subjects.contains("M"))
    }

    // MARK: - Whole-pipeline behavior

    @Test func convertsThroughTheImporterAndProducesAReadableEPUB() throws {
        let url = try makePDF(pages: [
            ["Chapter 1: One", "", "Chapter one prose."],
            ["Chapter 2: Two", "", "Chapter two prose."]
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        // PDF must now be a supported format rather than a "convert it yourself" error.
        #expect(ImportedFileFormat.detect(at: url) == .pdf)
        #expect(ImportedFileFormat.pdf.isConvertible)

        let outcome = try ImportedDocumentConverter.convert(fileAt: url)
        guard case let .converted(data, from) = outcome else {
            Issue.record("expected a converted outcome, got \(outcome)")
            return
        }
        #expect(from == .pdf)

        let epubURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out-\(UUID().uuidString).epub")
        try data.write(to: epubURL)
        defer { try? FileManager.default.removeItem(at: epubURL) }
        #expect(try EPUBDocument.inspectPackage(ofEPUBAt: epubURL).readableItemCount == 2)
    }

    // MARK: - Failure paths

    @Test func anUnopenablePDFFailsWithItsOwnMessage() throws {
        // Right magic bytes, garbage body — sniffs as PDF, then PDFKit refuses it.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("broken-\(UUID().uuidString).pdf")
        try Data("%PDF-1.7\nnot actually a pdf".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(throws: ImportedDocumentConverter.ConversionError.pdfUnreadable) {
            _ = try PDFWorkConverter.convert(fileAt: url, fallbackTitle: "Broken")
        }
    }

    @Test func failureMessagesNamePDFAndSayWhatToDo() {
        let locked = ImportedDocumentConverter.ConversionError.pdfPasswordProtected.errorDescription ?? ""
        #expect(locked.contains("password"))
        let empty = ImportedDocumentConverter.ConversionError.pdfHasNoExtractableText.errorDescription ?? ""
        #expect(empty.lowercased().contains("scan"))
    }

    // MARK: - OCR

    @Test func aTypedSceneBreakSurvivesOCR() throws {
        // Under 200 characters on purpose, so the page is rendered and read by Vision. At scale 2, Vision on iOS 27.3
        // returned no line at all for the break.
        let url = try makePDF(pages: [[
            "The first scene ends with the door closing behind her.",
            "",
            "* * *",
            "",
            "The second scene opens on the morning after the storm."
        ]])
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try convert(url)
        #expect(result.chapters.count == 1)
        // Only the break is checked exactly: Vision's wording of the prose can change with the OS.
        let body = bodies(result)
        #expect(sceneBreakCount(in: body) == 1)
        #expect(body.contains("<p>* * *</p>"))
        let first = try #require(body.range(of: "door closing"))
        let rule = try #require(body.range(of: "* * *"))
        let second = try #require(body.range(of: "morning after"))
        #expect(first.upperBound < rule.lowerBound && rule.upperBound < second.lowerBound)
    }

    private let sceneEnd = "The first scene ends with the door closing behind her."
    private let sceneStart = "The second scene opens on the morning after the storm."

    @Test(arguments: [
        "line break", "Line break", "—", "--", "xxx", "Oooo", "Oooo—", "xxx xxx", "o0o", "xXx", "x x x",
        "•", "·"
    ])
    func aLineThatCanBePartOfASentenceStaysInIt(_ lastLine: String) {
        let start = "She read the message twice, and at the end of it was a"
        let page = PDFWorkConverter.ocrParagraphs([start, lastLine, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[start + " " + lastLine, sceneStart]])
    }

    @Test(arguments: ["Line Break", "o0o", "xXx", "x x x"])
    func anOCRdBreakWithLettersOnItsOwnIsStillABreak(_ label: String) {
        // "She left." is short, so it ends its paragraph and the label stands alone.
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", label, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She left.", "* * *", sceneStart]])
    }

    @Test(arguments: ["* * *", "***", "** *", "~~~", "---", "❦", "❧", "⁂", "**", "~~", "§§", "★★", "❖ ❖"])
    func anOCRdBreakIsItsOwnParagraph(_ line: String) {
        // The prose lines fill the measure, so nothing but the break itself ends the paragraph before it.
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, line, sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [sceneEnd, "* * *", sceneStart])
    }

    @Test(arguments: ["*", "§", "❖", "◆", "★", "✦", "~", "#"])
    func aLoneBulletOrFootnoteMarkIsNotABreak(_ mark: String) {
        // Vision returns a list bullet, a footnote mark or a speck as a line of its own.
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, mark, sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [sceneEnd + " " + mark, sceneStart])
    }

    @Test(arguments: ["xXx", "oOo", "XxX", "o0o", "-x-x-x-", "~o0o~", "xXx—", "oOo~", "~o0o", "o0o~"])
    func aLetterOrnamentAfterAFullWidthSentenceIsABreak(_ ornament: String) {
        // `sceneEnd` fills the measure, so only its full stop says the paragraph has ended.
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, ornament, sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [sceneEnd, "* * *", sceneStart])
    }

    @Test(arguments: ["Oooo", "xxx", "OOO", "Oooo—", "xxx~"])
    func aWordInOneCaseAfterAFullWidthSentenceStaysProse(_ word: String) {
        // Kisses or a gasp at the end of a letter, not an ornament: the word stays.
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, word, sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [sceneEnd + " " + word, sceneStart])
    }

    @Test(arguments: ["OOOooo—", "OOo—", "Ooooo~"])
    func aShoutWithOneSymbolAfterAFullWidthSentenceStaysProse(_ word: String) {
        // A capital after the first letter is not enough beside one symbol: only `xXx—` alternates.
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, word, sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [sceneEnd + " " + word, sceneStart])
    }

    private let shortLine = "Things to pack:"

    @Test(arguments: [
        "*", "§", "❖", "◆", "★", "✦", "~", "#", "•", "·", "--", "Oooo", "xxx", "OOO", "Oooo—", "Ooo-ooo",
        "OOOooo—", "OOo—"
    ])
    func aMarkOrAWordInOneCaseAfterAShortLineStaysProse(_ line: String) {
        // The short line has already ended its paragraph, so the mark would stand alone and
        // the repair pass would replace it with a break.
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "", shortLine, line, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd, shortLine + " " + line, sceneStart]])
    }

    @Test(arguments: zip(
        ["x x x", "Line Break", "xXx", "x x x", "~~~", "x x x", "~~~", "xXx—"],
        ["Oooo", "•", "•", "Oooo—", "§", "OOOooo—", "OOo—", "OOOooo—"]
    ))
    func aMarkOrAWordInOneCaseRightAfterABreakStartsTheNextParagraph(_ label: String, _ line: String) {
        // "She left." is short, so the break stands alone. The mark after it was glued onto the break,
        // which then read as prose (`x x x Oooo`), or swallowed by it (`xXx •` is still a break).
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", label, line, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She left.", "* * *", line + " " + sceneStart]])
    }

    @Test(arguments: ["•", "Oooo", "xxx", "Oooo—"])
    func aMarkRightAfterABreakAtThePageEndGoesBackOntoTheParagraphBeforeIt(_ line: String) {
        // Standing alone at the end of the page, the repair pass made the mark a second break.
        let page = PDFWorkConverter.ocrParagraphs([sceneStart, sceneEnd, "She left.", "x x x", line])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneStart + " " + sceneEnd + " She left. " + line, "* * *"]])
    }

    @Test(arguments: ["•", "Oooo"])
    func aMarkRightAfterABreakIsCarriedPastABlankLine(_ line: String) {
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", "x x x", line, "", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She left.", "* * *", line + " " + sceneStart]])
    }

    @Test func aMarkRightAfterABreakGoesBackBeforeAHeading() {
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", "x x x", "•", "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She left. •", "* * *", "Chapter 2", sceneStart]])
    }

    @Test(arguments: ["OOOooo—", "OOo—"])
    func aShoutWithOneSymbolAfterAShortSentenceStaysProse(_ word: String) {
        // Its letters alone ("OOOooo") read as an ornament, so the shout stood alone and became a break.
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She screamed.", word, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She screamed. " + word, sceneStart]])
    }

    @Test(arguments: ["•", "Oooo"])
    func aMarkAfterABreakThatOpensThePageStaysBeforeAHeadingAtThePageEnd(_ line: String) {
        // Carried past the heading, the mark stood alone after it, and chapter 2 opened on a false break.
        let page = PDFWorkConverter.ocrParagraphs(["* * *", line, "Chapter 2"])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "* * *", "Chapter 2"]])
    }

    @Test(arguments: ["Oooo", "xxx", "OOO", "Oooo—"])
    func aWordAfterABreakThatOpensThePageLeadsTheProseAfterAHeading(_ word: String) {
        // Standing alone before the heading, the word became a second break and was lost.
        let page = PDFWorkConverter.ocrParagraphs(["* * *", word, "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "Chapter 2", word + " " + sceneStart]])
    }

    @Test func onlyTheWordOfAHeldLeadCrossesAHeadingWithNoParagraphBeforeIt() {
        // "• Oooo" crossed whole, so a chapter-1 mark started chapter 2's text. The mark stands alone like a
        // lone "•"; the word still leads the prose, since standing alone it would be lost.
        let page = PDFWorkConverter.ocrParagraphs(["* * *", "•", "Oooo", "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "* * *", "Chapter 2", "Oooo " + sceneStart]])
    }

    @Test(arguments: ["•", "Oooo"])
    func aMarkAfterTwoBreaksGoesBackOntoTheParagraphBeforeThem(_ line: String) {
        // Looking only one block back, it found the first break: "Oooo" crossed the heading into chapter 2 and
        // "•" stood alone as a third break.
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "~~~", "~~~", line, "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [
            [sceneEnd + " " + line, "* * *", "* * *", "Chapter 2", sceneStart]
        ])
    }

    @Test(arguments: ["•", "Oooo"])
    func aMarkAfterTwoBreaksAtThePageEndGoesBackOntoTheParagraphBeforeThem(_ line: String) {
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "~~~", "~~~", line])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " " + line, "* * *", "* * *"]])
    }

    @Test func aMarkKeptOffALineThatJoinsTheProseStillLeadsIt() throws {
        // On a page this short "x x x" fills the measure, so it does not end its block and the prose joins it.
        // The held "Oooo" was kept off it and came back at the next break, after the prose it should lead.
        let page = PDFWorkConverter.ocrParagraphs(["~~~", "Oooo", "x x x", sceneEnd, "~~~"])
        let blocks = try #require(PDFParagraphRepair.repair([page]).first)
        try #require(blocks.count == 3)
        #expect(blocks[0] == "* * *" && blocks[2] == "* * *")
        #expect(blocks[1].contains("Oooo") && blocks[1].hasSuffix(sceneEnd))
    }

    @Test(arguments: ["•", "*", "§"])
    func aLetterlessMarkAfterABreakThatOpensThePageStillStandsAloneBeforeAHeading(_ mark: String) {
        let page = PDFWorkConverter.ocrParagraphs(["* * *", mark, "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "* * *", "Chapter 2", sceneStart]])
    }

    @Test func aMarkAfterABreakThatOpensThePageDoesNotLeadTheNextChapter() {
        // Carried past the heading, a chapter-1 mark started chapter 2's text ("• The second scene…").
        let page = PDFWorkConverter.ocrParagraphs(["* * *", "•", "Chapter 2", sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "* * *", "Chapter 2", sceneStart]])
    }

    @Test(arguments: ["~~~", "xXx", "x x x"])
    func aMarkRightAfterABreakGoesBackBeforeAnotherBreak(_ label: String) {
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", "x x x", "•", label, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd + " She left. •", "* * *", "* * *", sceneStart]])
    }

    @Test(arguments: zip(["Oooo", "•", "xxx"], ["•", "•", "xxx"]))
    func twoMarksRightAfterABreakAreBothKept(_ first: String, _ second: String) {
        // Standing alone, "Oooo •", "• •" and "xxx xxx" read as one break; before prose, both lead it.
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "She left.", "x x x", first, second, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [
            [sceneEnd + " She left.", "* * *", first + " " + second + " " + sceneStart]
        ])
    }

    @Test(arguments: zip(["•", "Oooo"], ["Oooo", "•"]))
    func twoMarksAfterABreakThatOpensThePageBothLeadTheNextParagraph(_ first: String, _ second: String) {
        // With no paragraph before the break, the first mark stood alone and became a second break.
        let page = PDFWorkConverter.ocrParagraphs(["x x x", first, second, sceneStart, sceneEnd])
        #expect(PDFParagraphRepair.repair([page]) == [
            ["* * *", first + " " + second + " " + sceneStart + " " + sceneEnd]
        ])
    }

    @Test(arguments: ["~~~", "x x x"])
    func aMarkAfterABreakThatOpensThePageIsCarriedPastAnotherBreak(_ label: String) {
        let page = PDFWorkConverter.ocrParagraphs(["x x x", "•", label, sceneStart, sceneEnd])
        #expect(PDFParagraphRepair.repair([page]) == [["* * *", "* * *", "• " + sceneStart + " " + sceneEnd]])
    }

    @Test(arguments: ["* * *", "❦", "⁂", "§§", "xXx", "~o0o~", "x x x", "Line Break", "o0o", "xXx—"])
    func aBreakAfterAShortLineIsStillABreak(_ line: String) {
        let page = PDFWorkConverter.ocrParagraphs([sceneEnd, "", shortLine, line, sceneStart])
        #expect(PDFParagraphRepair.repair([page]) == [[sceneEnd, shortLine, "* * *", sceneStart]])
    }

    @Test func aLetterOrnamentAfterALineEndingInALetterStaysProse() {
        let start = "The first scene ends with the door closing behind her and"
        let joined = PDFWorkConverter.ocrParagraphs([start, "xXx", sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [start + " xXx", sceneStart])
    }

    @Test(arguments: [
        "*Never*, she thought, and closed the door on him",
        "** she had underlined it twice in the margin",
        "and the note on the door said only room #",
        "#she would not cry, not in front of them all"
    ])
    func anOCRdLineThatStartsOrEndsWithASymbolStaysProse(_ line: String) {
        let joined = PDFWorkConverter.ocrParagraphs([sceneEnd, line, sceneStart]).filter { !$0.isEmpty }
        #expect(!joined.contains("* * *"))
        #expect(joined.contains { $0.contains(line) })
    }

    @Test func anOCRdBreakAfterAHyphenLeavesTheHyphen() {
        let cutOff = "The first scene ends with the door closing behind her and-"
        let joined = PDFWorkConverter.ocrParagraphs([cutOff, "~~~", sceneStart]).filter { !$0.isEmpty }
        #expect(joined == [cutOff, "* * *", sceneStart])
    }

    @Test func ocrdBreaksAtPageEdgesAndInARowSurviveTheRepairPass() {
        let pages = [
            ["~~~", sceneEnd, "~~~"],
            ["***", sceneStart, sceneEnd, "~~~", "~~~"]
        ].map(PDFWorkConverter.ocrParagraphs)
        #expect(PDFParagraphRepair.repair(pages) == [
            ["* * *", sceneEnd, "* * *"],
            ["* * *", sceneStart + " " + sceneEnd, "* * *", "* * *"]
        ])
    }

    @Test func ocrScaleIsThreeUntilThePageIsHuge() {
        #expect(PDFWorkConverter.ocrScale(for: CGSize(width: 612, height: 792)) == 3)
        // The largest page box stays within 64 million pixels.
        let huge = PDFWorkConverter.ocrScale(for: CGSize(width: 14_400, height: 14_400))
        #expect(abs(huge * 14_400 - 8000) < 1)
        // A story printed as one tall page keeps at least the old scale.
        #expect(PDFWorkConverter.ocrScale(for: CGSize(width: 612, height: 20_000)) > 2)
    }

    @Test(arguments: [
        CGSize(width: 4e18, height: 0),
        CGSize(width: 1e25, height: 1e-6),
        CGSize(width: 1e200, height: 1e200),
        CGSize(width: CGFloat.infinity, height: 792),
        CGSize(width: CGFloat.nan, height: 792)
    ])
    func aCorruptPageSizeHasNoBitmap(_ size: CGSize) {
        #expect(PDFWorkConverter.ocrPixelSize(for: size) == nil)
    }

    @Test func aPDFWithACorruptMediaBoxFailsInsteadOfCrashing() throws {
        let width = "1" + String(repeating: "0", count: 25)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("box-\(UUID().uuidString).pdf")
        try Data("""
        %PDF-1.4
        1 0 obj
        << /Type /Catalog /Pages 2 0 R >>
        endobj
        2 0 obj
        << /Type /Pages /Kids [3 0 R] /Count 1 >>
        endobj
        3 0 obj
        << /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width).0 0.000001] >>
        endobj
        trailer
        << /Size 4 /Root 1 0 R >>
        %%EOF
        """.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        // The box has to reach the converter as written, or this proves nothing.
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        #expect(box.width > 1e24 && box.height < 0.001, "PDFKit reports \(box)")
        #expect(throws: ImportedDocumentConverter.ConversionError.noReadableText) {
            _ = try convert(url)
        }
    }

    @Test func eachOCRPageReleasesWhatItAutoreleased() throws {
        let url = try makeImageOnlyPDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(AutoreleasingDocument(url: url))
        _ = PDFWorkConverter.ocrLines(onPage: 0, of: document)
        #expect(document.pagesRead == 1)
        #expect(document.lastAutoreleased == nil)
    }

    /// Leaves an object in the current autorelease pool each time a page is read.
    private nonisolated final class AutoreleasingDocument: PDFDocument {
        weak var lastAutoreleased: NSObject?
        var pagesRead = 0

        override func page(at index: Int) -> PDFPage? {
            let object = NSObject()
            lastAutoreleased = object
            pagesRead += 1
            _ = Unmanaged.passRetained(object).autorelease()
            return super.page(at: index)
        }
    }

    @Test func aPDFWithNoTextLayerTakesTheOCRPathAndFailsHonestlyWhenThereIsNothingToRead() throws {
        // A grey rectangle has no text layer *and* no glyphs to recognize, so this
        // asserts the OCR path runs and then reports honestly rather than importing a
        // blank work. A real, noisy scan is left to the on-device check recorded in
        // TASKS.md; `aTypedSceneBreakSurvivesOCR` covers a cleanly drawn page.
        let url = try makeImageOnlyPDF()
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(throws: (any Error).self) {
            _ = try PDFWorkConverter.convert(fileAt: url, fallbackTitle: "Scan")
        }
    }
}
