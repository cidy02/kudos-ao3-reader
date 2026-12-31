import CryptoKit
import Foundation
import SwiftSoup
import Testing
@testable import Kudos

struct AO3HTMLDownloadSanitizerTests {
    private func fixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func wrapDownload(
        headExtra: String = "",
        title: String = "Secret Title - Secret Author - Secret Fandom",
        chaptersInnerHTML: String
    ) -> String {
        """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
        <head>
          <meta charset="utf-8" />
          \(headExtra)
          <title>\(title)</title>
          <style type="text/css">
            body { background-image: url(https://tracker.example/head.png); }
          </style>
        </head>
        <body>
        <div id="preface">
          <h2 class="toc-heading">Preface</h2>
          <p class="message">Posted originally at <a href="https://archiveofourown.org/works/900000001">work</a>.</p>
        </div>
        <div id="chapters" class="userstuff">
          \(chaptersInnerHTML)
        </div>
        <div id="afterword">
          <h2 class="toc-heading">Afterword</h2>
          <p class="message">Comment link.</p>
        </div>
        </body>
        </html>
        """
    }

    /// Independent of `AO3HTMLDownloadParser.sha256Hex`, so a constant hash cannot pass.
    private func passageDigest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private struct Golden: Decodable {
        struct Field: Decodable { let html: String? }
        struct Sample: Decodable {
            let id: String
            let content: Field
            let notes: Field
            let summary: Field
        }
        let cases: [Sample]
    }

    /// otwarchive's stored HTML, including the hand-written examples and generated corpus.
    @Test func acceptsStoredEditorOutputsInDownloadChapters() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("editor-core/test/golden/sanitize.golden.json")
        let golden = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
        var checked = 0
        for sample in golden.cases {
            for (field, value) in [("content", sample.content), ("notes", sample.notes), ("summary", sample.summary)] {
                // Upstream errors have no stored HTML. An empty string is still an output.
                guard let html = value.html else { continue }
                let raw = wrapDownload(chaptersInnerHTML: """
                <h2 class="toc-heading">Fixture</h2><div class="userstuff">\(html)</div>
                """)
                do {
                    _ = try AO3HTMLDownloadSanitizer.sanitize(raw)
                } catch {
                    Issue.record("Rejected \(sample.id) \(field) with \(error)")
                }
                checked += 1
            }
        }
        #expect(checked >= 5_915)
    }

    @Test func sanitizeIsDeterministicAndStabilizesAttributeOrder() throws {
        let raw = try fixture("ao3_download_multi_chapter")
        let first = try AO3HTMLDownloadSanitizer.sanitize(raw)
        let second = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(first.utf8.elementsEqual(second.utf8))

        let attrOrderA = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">One</h2>
            <div class="userstuff"><p dir="ltr" align="center" title="note" lang="en">Same paragraph. e\u{301}</p></div>
            """
        )
        let attrOrderB = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">One</h2>
            <div class="userstuff"><p title="note" lang="en" align="center" dir="ltr">Same paragraph. e\u{301}</p></div>
            """
        )
        let sanitizedA = try AO3HTMLDownloadSanitizer.sanitize(attrOrderA)
        let sanitizedB = try AO3HTMLDownloadSanitizer.sanitize(attrOrderB)
        #expect(sanitizedA.utf8.elementsEqual(sanitizedB.utf8))
        #expect(sanitizedA.contains(#"<p align="center" dir="ltr" lang="en" title="note">"#))
        #expect(sanitizedA.utf8.contains("e\u{301}".utf8))
    }

    @Test func dropsActiveTagsEventHandlersStylesCSSUrlsAndInjectsCSP() throws {
        let hostile = wrapDownload(
            headExtra: """
            <meta http-equiv="refresh" content="0;url=https://evil.example/redirect" />
            <link rel="stylesheet" href="https://evil.example/sheet.css" />
            <script src="https://evil.example/head.js"></script>
            """,
            chaptersInnerHTML: """
            <div class="meta group"><h2 class="heading">Chapter 1</h2></div>
            <div class="userstuff" onclick="steal()" style="background: url(https://evil.example/inline.png)">
              <p id="kept" class="kept" dir="ltr" color="fuchsia" bgcolor="white"
                onmouseover="hover()"
                style="color: red; list-style-image: URL('https://evil.example/bullet.gif')">Kept <em>prose</em>.</p>
              <a id="archive" href="https://archiveofourown.org/works/900000001">Archive link</a>
              <font color="red">font text</font>
              <article>article text</article>
              <script>window.location = 'https://evil.example/script';</script>
              <style>@import url("https://evil.example/body.css");</style>
              <iframe src="https://evil.example/frame">iframe fallback</iframe>
              <object data="https://evil.example/obj">object fallback</object>
              <embed src="https://evil.example/embed" />
                <input type="text" value="secret" />
                <button type="submit">Submit</button>
                <textarea>textarea secret</textarea>
              <audio controls="controls"><source src="https://evil.example/a.mp3" />audio fallback</audio>
              <video controls="controls"><track src="https://evil.example/t.vtt" />video fallback</video>
              <link rel="preload" href="https://evil.example/preload" />
              <meta http-equiv="refresh" content="0;url=https://evil.example/body-refresh" />
            </div>
            """
        )

        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(hostile)
        let doc = try SwiftSoup.parse(sanitized)

        #expect(sanitized.contains("Kept"))
        // The period is a text node after `</em>`, so the saved bytes are
        // `prose</em>.`, not the contiguous string `prose.`.
        #expect(sanitized.contains("<em>prose</em>."))
        #expect(!sanitized.lowercased().contains("evil.example"))
        #expect(!sanitized.lowercased().contains("tracker.example"))
        #expect(!sanitized.lowercased().contains("url("))
        #expect(!sanitized.lowercased().contains("onclick"))
        #expect(!sanitized.lowercased().contains("onmouseover"))
        #expect(!sanitized.contains("iframe fallback"))
        #expect(!sanitized.contains("textarea secret"))

        let forbiddenSelector = [
            "script", "iframe", "object", "embed", "form", "input", "button",
            "textarea", "audio", "video", "source", "track", "link", "style", "svg",
            "meta[http-equiv=refresh]"
        ].joined(separator: ", ")
        #expect(try doc.select(forbiddenSelector).isEmpty())
        #expect(try doc.select("[style]").isEmpty())

        let kept = try #require(doc.select("p#kept").first())
        #expect(try kept.attr("class") == "kept")
        #expect(try kept.attr("dir") == "ltr")
        #expect(try kept.attr("id") == "kept")
        #expect(!kept.hasAttr("color"))
        #expect(!kept.hasAttr("bgcolor"))
        #expect(try kept.select("em").first()?.text() == "prose")
        #expect(try kept.text() == "Kept prose.")
        let archiveLink = try #require(doc.select("a#archive").first())
        #expect(try archiveLink.attr("href") == "https://archiveofourown.org/works/900000001")
        #expect(try doc.select("font").isEmpty())
        #expect(try doc.select("article").isEmpty())

        // The literal from DESIGN.md. Comparing to `contentSecurityPolicy` stays
        // green when that constant, and the meta that copies it, are both weakened.
        let requiredPolicy = [
            "default-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
            "style-src 'unsafe-inline'",
            "font-src data:",
            "img-src 'none'",
            "media-src 'none'",
            "frame-src 'none'",
            "connect-src 'none'",
            "script-src 'none'"
        ].joined(separator: "; ")
        let policies = try doc.select("meta[http-equiv=Content-Security-Policy]").array()
        try #require(policies.count == 1)
        #expect(try policies[0].attr("content") == requiredPolicy)
    }

    @Test func replacesDocumentTitleWithNeutralTitleWithoutExposingWorkMetadata() throws {
        for fixtureName in [
            "ao3_download_one_chapter",
            "ao3_download_multi_chapter",
            "ao3_download_inline_image",
            "ao3_download_wip_one_chapter"
        ] {
            let sanitized = try AO3HTMLDownloadSanitizer.sanitize(try fixture(fixtureName))
            let doc = try SwiftSoup.parse(sanitized)
            let head = try #require(doc.head())
            let headHTML = try head.html()

            #expect(try doc.title() == AO3HTMLDownloadSanitizer.neutralDocumentTitle)
            #expect(!headHTML.contains("Sodium Lamp"))
            #expect(!headHTML.contains("Two Nights"))
            #expect(!headHTML.contains("Glass Negative"))
            #expect(!headHTML.contains("One Lamp"))
            #expect(!headHTML.contains("Riley"))
            #expect(!headHTML.contains("riley"))
            #expect(!headHTML.contains("Original Work"))
        }
    }

    @Test func replacesRemoteImagesWithEscapedAltSpanAndDropsEmptyAlt() throws {
        let sanitizedFixture = try AO3HTMLDownloadSanitizer.sanitize(try fixture("ao3_download_inline_image"))
        let fixtureDoc = try SwiftSoup.parse(sanitizedFixture)
        #expect(try fixtureDoc.select("img").isEmpty())
        #expect(!sanitizedFixture.contains("cdn.example.org"))

        let fixtureSpans = try fixtureDoc.select("span.kudos-missing-image").array()
        try #require(fixtureSpans.count == 1)
        #expect(try fixtureSpans[0].text() == "A glass plate negative of a street lamp")

        let mixedImages = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Images</h2>
            <div class="userstuff">
              <p><img src="https://cdn.example.org/1.png" alt="Diagram &lt;1&gt; &amp; &lt;script&gt;alert(1)&lt;/script&gt;" /></p>
              <p><img src="https://cdn.example.org/2.png" alt="" /></p>
              <p><img src="https://cdn.example.org/3.png" alt="   \n\t  " /></p>
              <p><img src="https://cdn.example.org/4.png" /></p>
            </div>
            """
        )
        let sanitizedMixed = try AO3HTMLDownloadSanitizer.sanitize(mixedImages)
        let mixedDoc = try SwiftSoup.parse(sanitizedMixed)

        #expect(try mixedDoc.select("img").isEmpty())
        #expect(try mixedDoc.select("script").isEmpty())
        #expect(!sanitizedMixed.contains("cdn.example.org"))
        #expect(!sanitizedMixed.contains("<script>"))
        #expect(sanitizedMixed.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))

        let spans = try mixedDoc.select("span.kudos-missing-image").array()
        try #require(spans.count == 1)
        #expect(try spans[0].text() == "Diagram <1> & <script>alert(1)</script>")
        #expect(sanitizedMixed.contains(
            "<span class=\"kudos-missing-image\">Diagram &lt;1&gt; &amp; &lt;script&gt;alert(1)&lt;/script&gt;</span>"
        ))
    }

    @Test func authoredMissingImageClassStaysInTheChapterHash() throws {
        let raw = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Class Collision</h2>
            <div class="userstuff">
              <p class="kudos-missing-image">Genuine authored prose stays.</p>
              <div class="kudos-missing-image story">Nested <em>sentence</em> stays.</div>
              <span class="kudos-missing-image" id="authored">Span prose stays.</span>
              <span class="kudos-missing-image">Span prose stays.</span>
              <span class="Kudos-Missing-Image">Case prose stays.</span>
              <p><img src="https://cdn.example.org/x.png" alt="Only the alt is a placeholder" /></p>
            </div>
            """
        )
        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(sanitized.contains(
            "<span class=\"kudos-missing-image\">Only the alt is a placeholder</span>"
        ))
        let doc = try SwiftSoup.parse(sanitized)
        #expect(try doc.select("p.kudos-missing-image").isEmpty())
        #expect(try doc.select("div.kudos-missing-image").isEmpty())
        #expect(try doc.select("span#authored.kudos-missing-image").isEmpty())
        #expect(try doc.select("span#authored").first()?.text() == "Span prose stays.")
        #expect(try doc.select("div.story").first()?.text() == "Nested sentence stays.")
        let placeholders = try doc.select("span.kudos-missing-image").array()
        try #require(placeholders.count == 1)
        #expect(try placeholders[0].text() == "Only the alt is a placeholder")

        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        try #require(chapters.count == 1)
        #expect(chapters[0].proseText.contains("Genuine authored prose stays."))
        #expect(chapters[0].proseText.contains("Nested sentence stays."))
        #expect(chapters[0].proseText.contains("Span prose stays."))
        #expect(chapters[0].proseText.contains("Case prose stays."))
        #expect(chapters[0].proseText.components(separatedBy: "Span prose stays.").count - 1 == 2)
        #expect(!chapters[0].proseText.contains("Only the alt is a placeholder"))
        #expect(chapters[0].missingImageAltTexts == ["Only the alt is a placeholder"])
        #expect(chapters[0].contentHash == passageDigest(chapters[0].proseText))
    }

    @Test func deeplyNestedMarkupUnderTheByteCapIsRejectedBeforeSerialization() throws {
        let shallowOpen = String(repeating: "<div>", count: 4)
        let shallowClose = String(repeating: "</div>", count: 4)
        let shallow = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Nested</h2>
            <div class="userstuff">\(shallowOpen)<p>Shallow prose.</p>\(shallowClose)</div>
            """
        )
        let sanitizedShallow = try AO3HTMLDownloadSanitizer.sanitize(shallow)
        #expect(sanitizedShallow.contains("Shallow prose."))

        let extra = AO3HTMLDownloadSanitizer.maxMarkupDepth
        let deepOpen = String(repeating: "<div>", count: extra)
        let deepClose = String(repeating: "</div>", count: extra)
        let deep = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Nested</h2>
            <div class="userstuff">\(deepOpen)<p>Deep prose.</p>\(deepClose)</div>
            """
        )
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(
            depthLimit: AO3HTMLDownloadSanitizer.maxMarkupDepth
        )) {
            _ = try AO3HTMLDownloadSanitizer.sanitize(deep)
        }
    }

    private typealias Failure = AO3HTMLDownloadSanitizer.SanitizeError
    private let limit = AO3HTMLDownloadSanitizer.maxMarkupDepth

    private func fragment(_ html: String) throws -> String {
        let bytes = Array(html.utf8)
        return try AO3HTMLDownloadTokenizer.fragment(bytes, range: bytes.indices)
    }

    @Test(arguments: [
        "<div_x></div>", "<div.foo></div>", "<div:foo></div>", "<script.></script>",
        "<div!></div>", "<1div></1div>", "<divé></div>", "<div_x></div_x>"
    ])
    func rejectsNonDownloadTagNames(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test(arguments: [
        "<span =\"x\"></span>", "<span =\">", "<span x\"></span>", "<span disabled></span>",
        "<p title=unquoted></p>", "<p title=it's>It's a lamp.</p>", "<div title=path/></div>",
        "<p title=\"a\"id=\"b\"></p>", "<p id='x' ID='y'></p>", "<p é='x'></p>",
        "<p <span></p>", "<p title='a\u{0}b'></p>"
    ])
    func refusesAmbiguousAttributes(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    private func expectInvalidMarkupInChapter(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
        let raw = wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">Probe</h2><div class="userstuff">\(markup)</div>
        """)
        #expect(throws: Failure.invalidMarkup) { _ = try AO3HTMLDownloadParser.chapters(in: raw) }
    }

    @Test(arguments: ["section", "nobr", "x"])
    func refusesElementsOutsideTheDownloadVocabulary(_ name: String) {
        expectInvalidMarkupInChapter("<\(name)>text</\(name)>")
    }

    // Independent of the production set so removing a member cannot remove its test.
    @Test(arguments: [
        "address", "article", "blockquote", "center", "dd", "details", "div", "dl", "dt",
        "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "li", "ol",
        "p", "pre", "summary", "table", "ul"
    ])
    func aBlockInsideFormattingStaysWhereItIs(_ name: String) throws {
        let block: String = switch name {
        case "hr": "<hr>inside"
        case "table": "<table><tbody><tr><td>inside</td></tr></tbody></table>"
        default: "<\(name)>inside</\(name)>"
        }
        // The block itself must be valid so its own grammar cannot mask a missing rule.
        #expect(try fragment(block) == block)
        // A parser would end the paragraph at the block and take the bold apart, which can
        // move text out of a chapter. As a `<div>` the paragraph holds both.
        let written = try fragment("<p align='center'><b title='long'>before\(block)</b>after</p><p>next</p>")
        #expect(written == "<div align='center'><b title='long'>before\(block)</b>after</div><p>next</p>")
        let body = try #require(SwiftSoup.parseBodyFragment(written).body())
        #expect(body.children().array().map { $0.tagName() } == ["div", "p"])
        #expect(try body.select("div > b > \(name)").count == 1)
        #expect(try body.select("div > b").count == 1)
        #expect(try body.text().contains("after"))
    }

    /// `<p><em><center>***</center></em></p>`: a scene break as older editors wrote it. The
    /// whole work used to be refused for one.
    @Test func anOldSceneBreakDoesntCostTheWork() throws {
        let raw = wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">T</h2><div class="userstuff"><p>One</p><p><em><center>***</center></em></p>\
        <p>Two <span>words<p>inside</p></span></p><p>Three</p></div>
        """)
        let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(clean.contains("<p>One</p><div><em><center>***</center></em></div>"))
        #expect(clean.contains("<div>Two <span>words<p>inside</p></span></div><p>Three</p>"))
        let chapters = try AO3HTMLDownloadParser.chapters(in: clean)
        #expect(chapters.count == 1)
        #expect(chapters.first?.proseText.contains("Three") == true)
        // What was saved opens again.
        #expect(try AO3HTMLDownloadSanitizer.sanitize(clean) == clean)
    }

    /// A paragraph inside formatting that ends without an end tag of its own. Nothing is
    /// left open for a parser to close and reopen somewhere else.
    @Test func aParagraphLeftOpenInsideFormattingEndsWithIt() throws {
        let written = try fragment("<p><i>x<p>y</i></p><p>z</p>")
        #expect(written == "<div><i>x<p>y</p></i></div><p>z</p>")
        let body = try #require(SwiftSoup.parseBodyFragment(written).body())
        #expect(try body.select("i").count == 1)
        #expect(try body.select("body > p").text() == "z")
    }

    /// The same inside what is thrown away: every start still gets its own end.
    @Test func aDroppedPlayerLeavesTheRestWhole() throws {
        let player = "<audio><p><b><div>x</div></b></p></audio>"
        #expect(try fragment("<p>a</p><p>b\(player)c</p><p>d</p>")
            == "<p>a</p><div>b<audio></audio>c</div><p>d</p>")
    }

    @Test func paragraphClosersCoverSwiftSoupInBodyRules() throws {
        // Probe the pinned tree builder directly, bypassing our tokenizer. An
        // ignored start tag has no candidate. A p closer puts it beside the p.
        var closers = Set<String>()
        for tag in AO3HTMLDownloadSanitizer.allowedTags {
            let doc = try SwiftSoup.parseBodyFragment("<p>before<\(tag) id='candidate'>")
            if try doc.getElementById("candidate")?.parent()?.tagName() == "body" {
                closers.insert(tag)
            }
        }
        #expect(closers.contains("div"))
        #expect(closers.subtracting(AO3HTMLDownloadTokenizer.closesParagraph).isEmpty)
    }

    @Test func capsNamesAndAttributeCountsIndependently() throws {
        let name = String(repeating: "a", count: 65)
        expectInvalidMarkupInChapter("<\(name)></\(name)>")
        // Exercise the same name reader on a known element, without a vocabulary refusal.
        expectInvalidMarkupInChapter("<p \(name)='v'></p>")
        let attributes = (1...64).map { " a\($0)='v'" }.joined()
        let valid = "<p\(attributes)>x</p>"
        #expect(try fragment(valid) == valid)
        expectInvalidMarkupInChapter("<p\(attributes) a65='v'>x</p>")
    }

    @Test func limitsNodesBeforeBuildingADOM() throws {
        let limit = 262_144
        let failure = Failure.tooManyNodes(limit: limit)
        let breaks = String(repeating: "<br>", count: limit)
        // Exercise the inclusive boundary without allocating a quarter-million DOM nodes.
        let accepted = try fragment(breaks)
        #expect(accepted.utf8.count == limit * 4)
        #expect(throws: failure) { _ = try fragment(breaks + "<br>") }
        #expect(throws: failure) { _ = try fragment(breaks + "text") }
        let mixed = String(repeating: "<br>text", count: limit / 2)
        #expect(throws: failure) { _ = try fragment(mixed + "<br>") }
    }

    @Test func headerAndBodyShareTheChapterNodeLimit() throws {
        // Two heading nodes, one body wrapper and 262,142 breaks. Each slice
        // would pass separately. The pair must fail before parsing either.
        let breaks = String(repeating: "<br>", count: 262_142)
        let raw = wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">Heading</h2><div class="userstuff">\(breaks)</div>
        """)
        let failure = Failure.tooManyNodes(limit: 262_144)
        #expect(throws: failure) { _ = try AO3HTMLDownloadSanitizer.sanitize(raw) }
        #expect(throws: failure) { _ = try AO3HTMLDownloadParser.chapters(in: raw) }
    }

    @Test func acceptsOnlySeparatedQuotedValuesAndRealNames() throws {
        let source = #"<P title="it's > 1" data-key='value'>Prose.</p >"#
        #expect(try fragment(source) == #"<P title="it's > 1" data-key='value'>Prose.</p>"#)
    }

    @Test(arguments: [
        "<div></1></div>", "<div></ div>", "<div></>", "<div></div.foo>",
        "<div></div x='1'>", "<div></div/>", "<div></div_x>", "<span></div>", "</x>", "<br></br>"
    ])
    func endTagsMustMatchExactly(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test(arguments: [
        "<!-->", "<!--->", "<!-- x --!>", "<!-- a--b -->", "<!-->x-->",
        "<!--->x-->", "<!-- x --!> -->", "<!-- a--->"
    ])
    func rejectsAbruptOrInternalCommentDelimiters(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
        let raw = wrapDownload(chaptersInnerHTML: "<div>\(markup)</div>")
        #expect(throws: Failure.invalidMarkup) { _ = try AO3HTMLDownloadParser.chapters(in: raw) }
    }

    @Test(arguments: ["<![CDATA[x]]>", "<![cdata[>x]]>", "<?x?>", "<!x>", "<!DOCTYPE html>", "<!x\">", "<?x\">"])
    func refusesDeclarationsInsideARegion(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test func onlyOneLeadingDownloadDoctypeIsAllowed() throws {
        let raw = try fixture("ao3_download_one_chapter")
        let declaration = String(try #require(raw.split(separator: "\n").first))
        let missing = Array(raw.dropFirst(declaration.count).utf8)
        #expect(throws: Failure.invalidDocumentShape) { _ = try AO3HTMLDownloadRegionScanner.scanDocument(missing) }
        for changed in [declaration + raw,
                        raw.replacingOccurrences(of: "<body>", with: "<body>" + declaration)] {
            #expect(throws: Failure.invalidMarkup) { _ = try AO3HTMLDownloadRegionScanner.scanDocument(Array(changed.utf8)) }
        }
    }

    @Test(arguments: ["<div/>", "<span />", "<iframe/>", "<script />", "<svg/>", "<p/ >", "<br/ >"])
    func onlyVoidElementsMaySelfClose(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test func voidElementsCountAtTheDepthBoundary() throws {
        let opens = String(repeating: "<span>", count: limit - 1)
        let closes = String(repeating: "</span>", count: limit - 1)
        let valid = opens + "<br/><hr /><img alt='x'>" + closes
        #expect(try fragment(valid) == valid)
        #expect(throws: Failure.markupTooDeep(depthLimit: limit)) {
            _ = try fragment("<div>" + valid + "</div>")
        }
    }

    @Test(arguments: ["select", "svg", "math", "template", "form", "frameset", "frame", "plaintext"])
    func refusesForbiddenElementsEvenWhenBalanced(_ tag: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment("<\(tag)></\(tag)>") }
    }

    @Test(arguments: ["html", "head", "body"])
    func documentTagsAreIllegalInContent(_ tag: String) {
        let inner = "<div><\(tag)></\(tag)></div>"
        #expect(throws: Failure.invalidDocumentShape) { _ = try fragment(inner) }
        #expect(throws: Failure.invalidDocumentShape) {
            _ = try AO3HTMLDownloadParser.chapters(in: wrapDownload(chaptersInnerHTML: inner))
        }
    }

    @Test(arguments: ["caption", "colgroup", "thead", "tbody", "tfoot", "tr", "td", "th", "col"])
    func tablePartsRequireTheirParents(_ tag: String) {
        let markup = tag == "col" ? "<col />" : "<\(tag)>x</\(tag)>"
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test(arguments: [
        "<table><td></td></table>", "<table><col /></table>",
        "<table><tbody><th></th></tbody></table>", "<table><thead><td></td></thead></table>",
        "<table><tfoot><td></td></tfoot></table>", "<table>misplaced</table>",
        "<table><div class='meta group'></div><div class='userstuff'>Note</div></table>",
        "<table><tbody><tr><p>text</p></tr></tbody></table>"
    ])
    func refusesImplicitOrFosteredTableParts(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test func explicitTableCountsEveryLevel() throws {
        let row = "<table><tbody><tr><td>x</td></tr></tbody></table>"
        let around = limit - 4
        let valid = String(repeating: "<div>", count: around) + row + String(repeating: "</div>", count: around)
        #expect(try fragment(valid) == valid)
        #expect(throws: Failure.markupTooDeep(depthLimit: limit)) {
            _ = try fragment("<div>" + valid + "</div>")
        }
    }

    @Test(arguments: ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"])
    func rawTextRequiresOneExactEndAndNeverReachesSwiftSoup(_ tag: String) throws {
        let start = "<\(tag.uppercased())>"
        let end = "</\(tag) >"
        let player = tag == "iframe" ? "<audio></audio>" : ""
        #expect(try fragment("a" + start + "opaque" + end + "b") == "a\(player)b")
        for invalid in [start, start + "text", start + "</\(tag)", start + "</\(tag)x>" + end,
                        start + "</\(tag) a='b'>", start + "<span></span>" + end,
                        "<\(tag)/>", start + "</div>" + end] {
            #expect(throws: Failure.invalidMarkup) { _ = try fragment(invalid) }
        }
    }

    @Test func droppedTreesAreGoneAtTheParserBoundary() throws {
        let source = "<div>A<object><b>hidden</b></object><audio><source /></audio>"
            + "<button>hidden</button><input><title>plain</TiTlE>B</div>"
        // Empty, one for each thing that played or showed.
        #expect(try fragment(source) == "<div>A<audio></audio><audio></audio>B</div>")
    }

    @Test(arguments: [
        "<p><b class='k'>x</p>", "<form><span></form>",
        "<span><noscript></span>", "<select><title>hidden</title></select>",
        "<span></x></span>", "<b><i>x</b></i>", "<div><span></div>", "<a><a></a></a>"
    ])
    func mismatchesCannotReopenFormatting(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test(arguments: ["<", "</", "<div", "<div ", "<span title='abc", "<span title=\"ok\"",
                      "<div></div", "<!-- no end", "<!--x--", "<!doctype", "<span>", "<b>x"])
    func truncatedTokensAndUnclosedElementsAreRefused(_ markup: String) {
        #expect(throws: Failure.invalidMarkup) { _ = try fragment(markup) }
    }

    @Test func previousBypassesFailBeforeAnyDOMIsBuilt() {
        let opens = String(repeating: "<div>", count: 70)
        let nesting = opens + String(repeating: "</div>", count: 70)
        let spans = String(repeating: "<span>", count: 70) + String(repeating: "</span>", count: 70)
        let repeated = ["<div_x></div>", "<div/>", "<span></x>", "<div></1></div>",
                        "<p><b class=k>x</p>", "<form><span></form>", "<span><noscript></span>"]
        let carried = (1...70).map { "<p><b class='a\($0)'><b class='b\($0)'>x</p></b>" }.joined()
        let attempts = repeated.map { String(repeating: $0, count: 100) } + [
            carried, "<span =\">" + nesting + "\"></span>", "<span x\">" + nesting + "\"></span>",
            "<!x\">" + nesting, "<?x\">" + nesting, "<![cdata[>" + spans + "]]>",
            "<script.foo>" + spans + "</script>", "<title>" + spans + "</TiTlE>",
            "<title>" + String(repeating: "<x>", count: 100) + "</title>",
            "<select><title>" + nesting + "</title></select>", "<iframe/>" + nesting,
            "<script/>" + String(repeating: "<span title=x/>", count: 70) + "</script>",
            "<svg>" + String(repeating: "<path/>", count: 70) + "</svg>",
            "<math>" + String(repeating: "<mi/>", count: 70) + "</math>",
            "<plaintext>" + nesting, "<!-->" + nesting + "-->", "<!--->" + nesting + "-->",
            "<!-- x --!>" + nesting + "-->", "<iframe>" + String(repeating: "</div>", count: 70) + "</iframe>"
        ]
        for attempt in attempts {
            #expect(throws: Failure.invalidMarkup) { _ = try fragment(attempt) }
        }
        for tag in ["iframe", "textarea", "noembed", "xmp", "style", "script", "noscript", "noframes"] {
            #expect(throws: Failure.invalidMarkup) { _ = try fragment("<\(tag)>" + spans + "</\(tag)>") }
        }
    }

    @Test func acceptsItemsOnlyWhereSwiftSoupWillKeepThemInPlace() throws {
        let items = "<li>one<li>two</li><dt>term<dd>meaning</dd>"
        #expect(try fragment(items) == "<li>one</li><li>two</li><dt>term</dt><dd>meaning</dd>")
        let wrapped = "<ul><a href='/works/1'><li>link</li></a></ul>"
        let nested = "<li><ol><li>child</li></ol></li><dd><dl><dt>term</dt></dl></dd>"
        #expect(try fragment(wrapped + nested) == wrapped + nested)
        for invalid in ["<li><b><li>x</li></b></li>", "<dd><div><dt>x</dt></div></dd>",
                        "<dt><address><dd>x</dd></address></dt>", "<li><p><b><li>x</li></b></p></li>"] {
            #expect(throws: Failure.invalidMarkup) { _ = try fragment(invalid) }
        }
    }

    @Test func annotationsAndHeadingsRespectTheCurrentNodeAndScope() throws {
        let ruby = "<ruby>漢<rp>(</rp><rt>kan</rt><rp>)</rp></ruby>"
        let heading = "<h2>outer<u><h3>inner</h3></u></h2><h1>next</h1>"
        let links = "<a>one</a><a>two</a>"
        #expect(try fragment(ruby + heading + links) == ruby + heading + links)
        #expect(try fragment("<p><rt>x</rt><rp>(</rp></p>") == "<p>x(</p>")
        let cell = "<ruby><table><tbody><tr><td><rt>x</rt></td></tr></tbody></table></ruby>"
        #expect(try fragment(cell) == "<ruby><table><tbody><tr><td>x</td></tr></tbody></table></ruby>")
        // AO3 keeps a base and its reading inside one <b>. The words stay.
        #expect(try fragment("<ruby><b>漢<rt>kan</rt></b></ruby>") == "<ruby><b>漢kan</b></ruby>")
        for invalid in ["<h2><h3>x</h3></h2>",
                        "<h2><rt><h3>x</h3></rt></h2>", "<a><b><a>x</a></b></a>"] {
            #expect(throws: Failure.invalidMarkup) { _ = try fragment(invalid) }
        }
    }

    @Test func literalLessThanInsideQuotesIsDataAndImageAltStaysOutOfProse() throws {
        let body = #"<p title="I <3 you">Prose<img alt='<3'></p>"#
        let raw = wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">Hearts</h2><div class="userstuff">\(body)</div>
        """)
        let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(clean.contains(#"title="I &lt;3 you""#))
        #expect(clean.contains(#"<span class="kudos-missing-image">&lt;3</span>"#))
        let chapter = try #require(AO3HTMLDownloadParser.chapters(in: clean).first)
        #expect(chapter.missingImageAltTexts == ["<3"])
        #expect(chapter.contentHash == passageDigest("Prose"))
    }

    @Test func legacyObjectParametersAreVoidAndNeverReachSwiftSoup() throws {
        let object = "<object><param name='movie' value='hidden'></param><param></object>"
        #expect(try fragment("<div>A" + object + "<param/><param>B</div>") == "<div>A<audio></audio>B</div>")
        #expect(throws: Failure.invalidMarkup) { _ = try fragment("<param>text</param>") }
    }

    /// Texts AO3 has kept since before its HTML5 clean-up.
    @Test func oldSpellingsOfVoidTagsAndTablesAreRead() throws {
        #expect(try fragment("<div>a<img alt='x'></img>b<hr></hr></div>") == "<div>a<img alt='x'>b<hr></div>")
        #expect(try fragment("<audio><source src='x'></source></audio>") == "<audio></audio>")
        #expect(try fragment("<embed src='x'></embed>") == "<audio></audio>")
        #expect(throws: Failure.invalidMarkup) { _ = try fragment("<br></br>") }
        #expect(throws: Failure.invalidMarkup) { _ = try fragment("<hr> </hr>") }
        let table = "<table><tr><td>One</td></tr><tr><td>Two</td></tr></table>"
        let clean = try AO3HTMLDownloadSanitizer.sanitize(wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">T</h2><div class="userstuff"><p>Before</p>\(table)<p>After</p></div>
        """))
        #expect(clean.contains("<table><tbody><tr><td>One</td></tr><tr><td>Two</td></tr></tbody></table><p>After</p>"))
    }

    @Test func whatPlayedOrShowedLeavesAMark() throws {
        let clean = try AO3HTMLDownloadSanitizer.sanitize(wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">T</h2><div class="userstuff"><p>Listen:</p><p><audio controls="controls">\
        <source src="https://example.org/a.mp3" />words</audio></p><p class="kudos-missing-media">Mine</p>\
        <iframe src="https://example.org/v"></iframe></div>
        """))
        let mark = "<span class=\"kudos-missing-media\"></span>"
        #expect(clean.contains("<p>Listen:</p><p>\(mark)</p><p>Mine</p>\(mark)"))
        #expect(!clean.contains("example.org") && !clean.contains("words"))
        // No words of the app's own in the chapter's text.
        #expect(try AO3HTMLDownloadParser.chapters(in: clean).map(\.proseText) == ["Listen: Mine"])
    }

    /// AO3 strips ids from what authors write, so their footnotes are named anchors.
    @Test(arguments: ["note1", "1", "_ftn1", "fn:1", "Anm. 3", "заметка"])
    func footnotesKeepTheirNames(_ name: String) throws {
        let clean = try AO3HTMLDownloadSanitizer.sanitize(wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">T</h2><div class="userstuff"><p><a name="\(name)"></a>Note</p></div>
        """))
        #expect(clean.contains("<a name=\"\(name)\"></a>"))
    }

    @Test func aSpaceInAnAddressIsWrittenAsABrowserSendsIt() {
        typealias Policy = AO3HTMLDownloadSanitizer
        #expect(Policy.sanitizeLinkTarget(" https://example.org/my page.html?q=a b ")
            == "https://example.org/my%20page.html?q=a%20b")
        #expect(Policy.sanitizeLinkTarget("https://example.org/a\tb") == nil)
        #expect(Policy.sanitizeLinkTarget("java script:x") == nil)
        #expect(Policy.sanitizeLinkTarget("/archive_faqs/1") == "/archive_faqs/1")
        #expect(!Policy.writes(startTag: Array("<a href=\"https://example.org/a b\">".utf8)[...]))
    }

    @Test func stripsRawAndDecodedTextControlsButKeepsHTMLWhitespace() throws {
        let raw = wrapDownload(chaptersInnerHTML: """
        <div class="userstuff"><p>a\u{0}b\u{1}c\u{b}d\u{1f}e&#1;f&#x0B;g&#31;h&#0;i</p>
        <pre>before\t\n\u{c}after</pre></div>
        """)
        let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(!clean.utf8.contains { $0 < 32 && ![9, 10, 12, 13].contains($0) })
        #expect(clean.contains("before\t\n\u{c}after"))
        #expect(clean.contains("<p>abcdefghi</p>"))
    }

    @Test func classTokensUseOnlyHTMLWhitespaceAcrossBothScans() throws {
        // Structural classes must be literal ASCII. Exercise Unicode inside
        // the chapter, where the sanitizer also has to avoid inventing tokens.
        for separator in ["\u{a0}", "\u{85}", "\u{2028}"] {
            let raw = wrapDownload(chaptersInnerHTML: """
            <div class="userstuff"><p class="meta\(separator)group keep">Story.</p></div>
            """)
            let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
            #expect(clean.contains(#"<p class="keep">Story.</p>"#))
        }
        for separator in ["\u{b}", " ", "\r", "\n", "\t", "\u{c}"] {
            let raw = wrapDownload(chaptersInnerHTML: """
            <div class="meta\(separator)group"><h2 class="heading">Title</h2></div>
            <div class="userstuff"><p>Story.</p></div>
            """)
            let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
            let expected = [" ", "\r", "\n", "\t", "\u{c}"].contains(separator)
            #expect(clean.contains(#"class="meta group""#) == expected)
            for document in [raw, clean] {
                let layout = try AO3HTMLDownloadRegionScanner.scanDocument(Array(document.utf8))
                #expect((layout.chapterRegions.count == 1) == expected)
            }
        }
    }

    @Test func omittedEndsAndOrdinaryCommentsRemainShallow() throws {
        let paragraph = (1...80).map { "<p>Paragraph \($0)" }.joined()
        let list = String(repeating: "<li>Item", count: 80)
        let definitions = String(repeating: "<dt>Term<dd>Definition", count: 80)
        let rows = String(repeating: "<tr><th>Name<td>Cell", count: 80)
        let comment = "<!-- " + String(repeating: "<div>", count: 70) + " -->"
        let raw = wrapDownload(chaptersInnerHTML: """
        <h2 class="toc-heading">Simple</h2>
        <div class="userstuff">\(comment)\(paragraph)<ul>\(list)</ul><dl>\(definitions)</dl>
        <table><tbody>\(rows)</tbody></table><p>Visible prose.</p></div>
        """)
        let clean = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(clean.contains(">Paragraph 1</p>"))
        #expect(clean.contains(">Paragraph 80</p>"))
        #expect(clean.components(separatedBy: "<li>Item</li>").count == 81)
        #expect(clean.components(separatedBy: "<dt>Term</dt><dd>Definition</dd>").count == 81)
        #expect(clean.components(separatedBy: "<tr><th>Name</th><td>Cell</td></tr>").count == 81)
        #expect(!clean.contains("<!--"))
        #expect(clean.contains("Visible prose."))
        #expect(try fragment("<datalist><option>x<option>y</datalist>") == "")
        let closed = String(repeating: "<p><b>x</b></p>", count: 100)
        #expect(try fragment(closed) == closed)
    }

    @Test func sanitizerChecksDepthBeforeUnwrappingUnknownParents() {
        let nested = String(repeating: "<article>", count: limit) + "x"
            + String(repeating: "</article>", count: limit)
        let raw = wrapDownload(chaptersInnerHTML: "<div class='userstuff'>\(nested)</div>")
        #expect(throws: Failure.markupTooDeep(depthLimit: limit)) {
            _ = try AO3HTMLDownloadSanitizer.sanitize(raw)
        }
    }

    @Test func enforcesLinkProtocolAndRelativeHrefRulesWhileKeepingLinkText() throws {
        let raw = wrapDownload(
            chaptersInnerHTML: """
            <div class="meta group"><h2 class="heading">Chapter 1</h2></div>
            <div class="userstuff">
              <p><a id="frag" href="#endnotes1">Fragment link</a></p>
              <p><a id="https" href="https://archiveofourown.org/works/900000001">HTTPS link</a></p>
              <p><a id="http" href="http://example.org/reference">HTTP link</a></p>
              <p><a id="workpath" href="/works/900000002/chapters/900000021">Archive work path</a></p>
              <p><a id="userpath" href="/users/riley/pseuds/Riley">Archive user path</a></p>
              <p><a id="mailto" href="mailto:author@example.org">Email author</a></p>
              <p><a id="ftp" href="ftp://files.example.org/story.txt">FTP mirror</a></p>
              <p><a id="js" href="javascript:alert(1)">JS link</a></p>
              <p><a id="relfile" href="chapter2.html">Relative file</a></p>
              <p><a id="dotdot" href="/works/../etc/passwd">Traversal path</a></p>
              <p><a id="localpath" href="/etc/passwd">System path</a></p>
              <p><a id="schemeless" href="//evil.example/works/900000001">Protocol-relative</a></p>
            </div>
            <div class="meta" id="endnotes1"><p>Chapter End Notes</p></div>
            """
        )

        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
        let doc = try SwiftSoup.parse(sanitized)

        struct KeptLink {
            let id: String
            let href: String
            let text: String
        }
        let keptExpectations: [KeptLink] = [
            KeptLink(id: "frag", href: "#endnotes1", text: "Fragment link"),
            KeptLink(id: "https", href: "https://archiveofourown.org/works/900000001", text: "HTTPS link"),
            KeptLink(id: "http", href: "http://example.org/reference", text: "HTTP link"),
            KeptLink(id: "workpath", href: "/works/900000002/chapters/900000021", text: "Archive work path"),
            KeptLink(id: "userpath", href: "/users/riley/pseuds/Riley", text: "Archive user path")
        ]
        for expected in keptExpectations {
            let link = try #require(doc.select("a#\(expected.id)").first())
            #expect(try link.attr("href") == expected.href)
            #expect(try link.text() == expected.text)
        }

        let strippedExpectations: [(id: String, text: String)] = [
            ("mailto", "Email author"),
            ("ftp", "FTP mirror"),
            ("js", "JS link"),
            ("relfile", "Relative file"),
            ("dotdot", "Traversal path"),
            ("localpath", "System path"),
            ("schemeless", "Protocol-relative")
        ]
        for expected in strippedExpectations {
            let link = try #require(doc.select("a#\(expected.id)").first())
            #expect(!link.hasAttr("href"))
            #expect(try link.text() == expected.text)
        }
    }

    @Test func sanitizesPerDirectChildRegionOfChaptersWith16MiBRegionCap() throws {
        // Two 9 MiB chapters total 18 MiB (> 16 MiB), proving `#chapters` is not
        // capped as a single blob; each direct-child chapter region is under 16 MiB.
        let nineMiBText = String(repeating: "a", count: 9 * 1024 * 1024)
        let twoNineMiBChapters = wrapDownload(
            chaptersInnerHTML: """
            <div class="meta group"><h2 class="heading">Chapter 1</h2></div>
            <div class="userstuff"><p>\(nineMiBText)</p></div>
            <div class="meta group"><h2 class="heading">Chapter 2</h2></div>
            <div class="userstuff"><p>\(nineMiBText)</p></div>
            """
        )
        let sanitizedTwoChapters = try AO3HTMLDownloadSanitizer.sanitize(twoNineMiBChapters)
        #expect(sanitizedTwoChapters.utf8.count > AO3HTMLDownloadSanitizer.maxRegionBytes)

        // A single chapter region over 16 MiB (16_777_216 bytes) is rejected before DOM build.
        let oversizedText = String(repeating: "b", count: AO3HTMLDownloadSanitizer.maxRegionBytes)
        let header = #"<div class="meta group"><h2 class="heading">Chapter 1</h2></div>"#
        let body = "<div class=\"userstuff\"><p>\(oversizedText)</p></div>"
        let oneOversizedChapter = wrapDownload(chaptersInnerHTML: header + "\n" + body)
        #expect(throws: Failure.regionTooLarge(
            byteCount: header.utf8.count + body.utf8.count, limit: AO3HTMLDownloadSanitizer.maxRegionBytes
        )) {
            _ = try AO3HTMLDownloadSanitizer.sanitize(oneOversizedChapter)
        }
    }

    @Test func rejectsNonDownloadPagesAndPreservesLegacyHTMLWorkSanitizer() throws {
        for refusalFixture in [
            "ao3_download_unknown_format",
            "ao3_download_maintenance",
            "ao3_download_restricted_signed_out",
            "ao3_download_work_menu",
            "ao3_download_missing_work",
            "ao3_download_work_menu_html_only",
            "ao3_download_work_menu_unavailable",
            "ao3_download_chapter_page",
            "ao3_download_adult_interstitial"
        ] {
            let html = try fixture(refusalFixture)
            #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape) {
                _ = try AO3HTMLDownloadSanitizer.sanitize(html)
            }
        }

        // `HTMLWorkSanitizer` stays intact on the existing community HTML->EPUB path.
        let fragmentDoc = try SwiftSoup.parseBodyFragment("<p>Community copy prose.</p>")
        let body = try #require(fragmentDoc.body())
        let legacyOutput = try HTMLWorkSanitizer.fragment(of: body)
        #expect(legacyOutput == "<p>Community copy prose.</p>")
    }
}
