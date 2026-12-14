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

    @Test func sanitizeIsDeterministicAndStabilizesAttributeOrder() throws {
        let raw = try fixture("ao3_download_multi_chapter")
        let first = try AO3HTMLDownloadSanitizer.sanitize(raw)
        let second = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(first == second)

        let attrOrderA = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">One</h2>
            <div class="userstuff"><p dir="ltr" align="center" title="note" lang="en">Same paragraph.</p></div>
            """
        )
        let attrOrderB = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">One</h2>
            <div class="userstuff"><p title="note" lang="en" align="center" dir="ltr">Same paragraph.</p></div>
            """
        )
        let sanitizedA = try AO3HTMLDownloadSanitizer.sanitize(attrOrderA)
        let sanitizedB = try AO3HTMLDownloadSanitizer.sanitize(attrOrderB)
        #expect(sanitizedA == sanitizedB)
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
              <svg><style>rect { fill: url(https://evil.example/svg.png); }</style><text>svg text</text></svg>
              <iframe src="https://evil.example/frame">iframe fallback</iframe>
              <object data="https://evil.example/obj">object fallback</object>
              <embed src="https://evil.example/embed" />
              <form action="https://evil.example/form">
                <input type="text" value="secret" />
                <button type="submit">Submit</button>
                <textarea>textarea secret</textarea>
              </form>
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
        #expect(!sanitized.contains("svg text"))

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
              <p><img src="https://cdn.example.org/1.png" alt="Diagram &lt;1&gt; &amp; <script>alert(1)</script>" /></p>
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

    @Test func markupDepthFollowsHTML5SoVoidSlashAndUnmatchedEndsDoNotHideNesting() throws {
        let selfClosingDivs = String(repeating: "<div/>", count: 100)
        let slashWrapped = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Nested</h2>
            <div class="userstuff">\(selfClosingDivs)</div>
            """
        )
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(slashWrapped))

        let unmatchedEnds = String(repeating: "<span></x>", count: 100)
        let unmatchedWrapped = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Nested</h2>
            <div class="userstuff">\(unmatchedEnds)</div>
            """
        )
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(unmatchedWrapped))

        let paragraphs = (1...70).map { "<p>Paragraph \($0)" }.joined()
        let omittedCloses = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Paragraphs</h2>
            <div class="userstuff">\(paragraphs)</div>
            """
        )
        let sanitizedParagraphs = try AO3HTMLDownloadSanitizer.sanitize(omittedCloses)
        #expect(sanitizedParagraphs.contains(">Paragraph 1</p>"))
        #expect(sanitizedParagraphs.contains(">Paragraph 70</p>"))

        let commentedDivs = String(repeating: "<div>", count: 70)
        let commented = wrapDownload(
            chaptersInnerHTML: """
            <h2 class="toc-heading">Comment</h2>
            <div class="userstuff"><!-- \(commentedDivs) --><p>Visible prose.</p></div>
            """
        )
        let sanitizedComment = try AO3HTMLDownloadSanitizer.sanitize(commented)
        #expect(sanitizedComment.contains("Visible prose."))
    }

    /// The guard itself, not the allowlist walk. A quote that is not an attribute
    /// value must not hide the divs, and a tag that never ends rejects.
    @Test func quoteThatIsNotAnAttributeValueCannotHideNesting() {
        let divs = String(repeating: "<div>", count: 100)
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<span x\">" + divs))
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<!x\">" + divs))
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<?x\">" + divs))
        let prose = "<p title=it's>It's a lamp.</p><p>Second paragraph.</p><p>Third paragraph.</p>"
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(prose) == false)
    }

    /// `<!-->`, `<!--->`, and `--!>` end a comment. A normal comment still hides its divs.
    @Test func abruptCommentClosersCannotHideNesting() {
        let divs = String(repeating: "<div>", count: 100)
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<!-->" + divs))
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<!--->" + divs))
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit("<!-- x --!>" + divs))
        let hidden = "<!-- " + String(repeating: "<div>", count: 70) + " -->"
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(hidden) == false)
    }

    /// `iframe` is raw text, so the closing divs inside it do not pop the opens.
    @Test func rawTextIframeDoesNotLetClosingDivsUnwindTheStack() {
        let round = String(repeating: "<div>", count: 60)
            + "<iframe>"
            + String(repeating: "</div>", count: 60)
            + "</iframe>"
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(String(repeating: round, count: 10)))
    }

    /// `</p>` pops `<b>` off the open stack and HTML reopens it in the next paragraph.
    @Test func formattingReopenedByParagraphEndCountsTowardDepth() {
        let reopened = (1...100).map { "<p><b class=k\($0)>x</p>" }.joined()
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(reopened))
        let closed = String(repeating: "<p><b>x</b></p>", count: 100)
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(closed) == false)
    }

    /// A cell directly under `table` implies `tbody` and `tr`. A row implies `tbody`.
    @Test func impliedTablePartsCountTowardDepth() {
        let opens = String(repeating: "<div>", count: 62)
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(opens + "<table><td></td></table>"))
        #expect(AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(opens + "<table><tr></tr></table>"))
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
        let oneOversizedChapter = wrapDownload(
            chaptersInnerHTML: """
            <div class="meta group"><h2 class="heading">Chapter 1</h2></div>
            <div class="userstuff"><p>\(oversizedText)</p></div>
            """
        )
        #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.self) {
            _ = try AO3HTMLDownloadSanitizer.sanitize(oneOversizedChapter)
        }
    }

    @Test func rejectsNonDownloadPagesAndPreservesLegacyHTMLWorkSanitizer() throws {
        for refusalFixture in [
            "ao3_download_unknown_format",
            "ao3_download_maintenance",
            "ao3_download_restricted_signed_out",
            "ao3_download_work_menu"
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
