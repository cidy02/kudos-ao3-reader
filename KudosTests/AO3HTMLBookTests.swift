import Foundation
import Testing
@testable import Kudos

/// An HTML copy as the pages of a book. Fixtures are invented AO3-shaped downloads, run
/// through the same sanitiser a saved copy goes through.
struct AO3HTMLBookTests {
    private func html(_ book: AO3HTMLBook, _ index: Int, language: String? = nil) -> String {
        String(decoding: book.html(at: index, language: language), as: UTF8.self)
    }

    @Test func aMultiChapterDownloadIsOnePagePerChapterBetweenPrefaceAndAfterword() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.fixture("ao3_download_multi_chapter"))
        let count = book.chapterCount
        #expect(count > 1)
        #expect(book.pages.map(\.kind) == [.preface] + (1 ... count).map { .chapter($0) } + [.afterword])
        #expect(book.pages.map(\.href) == ["kudos-html-preface.html"]
            + (1 ... count).map { "kudos-html-chapter-\($0).html" } + ["kudos-html-afterword.html"])
        #expect(book.pages.first?.title == "Preface")
        #expect(book.pages.last?.title == "Afterword")
    }

    @Test func aOneChapterWorkHasOneChapterPage() throws {
        for name in ["ao3_download_one_chapter", "ao3_download_wip_one_chapter", "ao3_download_inline_image"] {
            let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.fixture(name))
            #expect(book.pages.map(\.kind) == [.preface, .chapter(1), .afterword], "\(name)")
        }
    }

    @Test func theReaderCountsTheSameChaptersTheBookDoes() throws {
        // "Preface" and "Afterword" are fine names for a chapter, but the reader takes
        // a page so titled for front or back matter.
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(
            chapters: [
                ("Afterword", "<p>One.</p>"), ("  ", "<p>Two.</p>"), ("Chapter 3: Home &amp; dry", "<p>Three.</p>")
            ]
        ))
        #expect(book.sections.map(\.storyChapterIndex) == book.pages.map(\.kind.chapterNumber))
        #expect(book.pages.map(\.title) == [
            "Preface", "Chapter 1: Afterword", "Chapter 2", "Chapter 3: Home & dry", "Afterword"
        ])
    }

    @Test func everyWordOfTheFileIsOnExactlyOnePage() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(
            chapters: [("Chapter 1", "<p>alpha</p>"), ("Chapter 2", "<p>bravo</p>")],
            preface: "<p>opening</p>", afterword: "<p>closing</p>"
        ))
        for (index, word) in ["opening", "alpha", "bravo", "closing"].enumerated() {
            #expect(book.pages.indices.filter { html(book, $0).contains(word) } == [index])
        }
        // The outline hints for AO3's converter would be spoken and shown twice.
        #expect(!book.pages.indices.contains { html(book, $0).contains("toc-heading") })
    }

    @Test func aPageCannotRunScriptOrReachTheNetworkWhateverTheFileSays() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.fixture("ao3_download_multi_chapter"))
        let policy = AO3HTMLBook.contentSecurityPolicy
        #expect(policy.hasPrefix("default-src 'none'"))
        #expect(policy.contains("script-src 'none'"))
        #expect(!policy.contains("http"))
        #expect(!policy.contains("*"))
        #expect(!AO3HTMLBook.stylesheet.contains("url("))
        for index in book.pages.indices {
            let page = html(book, index)
            // Before anything of the work's own, or it wouldn't cover it.
            let policyAt = try #require(page.range(of: "Content-Security-Policy"))
            let bodyAt = try #require(page.range(of: "<body>"))
            #expect(policyAt.lowerBound < bodyAt.lowerBound)
            #expect(page.contains(policy))
            #expect(!page.contains("<script"))
            #expect(!page.contains("<img"))
        }
    }

    @Test func aTitleCannotBreakOutOfThePageHead() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(
            chapters: [("&lt;/title&gt;&lt;script&gt;x&lt;/script&gt; &quot;hi&quot;", "<p>One.</p>")]
        ))
        let page = html(book, 1, language: "en\"><script>")
        #expect(!page.contains("<script"))
        #expect(page.contains("<title>&lt;/title&gt;&lt;script&gt;x&lt;/script&gt; &quot;hi&quot;</title>"))
    }

    @Test func thePageSaysTheWorksLanguageNotTheDownloads() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.fixture("ao3_download_one_chapter"))
        #expect(html(book, 1, language: "fr").contains("lang=\"fr\" xml:lang=\"fr\""))
        #expect(!html(book, 1).contains("<html xmlns=\"http://www.w3.org/1999/xhtml\" lang="))
    }

    @Test func linksStillLeadWhereTheyDidInTheOneLongPage() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(
            chapters: [("Chapter 1", "<p id=\"here\">One <a href=\"#here\">same page</a> "
                + "<a href=\"#endnotes\">end notes</a> <a href=\"#nowhere\">lost</a> "
                + "<a href=\"/works/900000001\">this work</a> "
                + "<a href=\"https://example.com/a?b=1&amp;c=2\">elsewhere</a></p>")],
            afterword: "<div id=\"endnotes\"><p>Thanks.</p></div>"
        ))
        let page = html(book, 1)
        #expect(page.contains("href=\"#here\""))
        #expect(page.contains("href=\"kudos-html-afterword.html#endnotes\""))
        #expect(page.contains("href=\"#nowhere\""))
        #expect(page.contains("href=\"https://archiveofourown.org/works/900000001\""))
        #expect(page.contains("href=\"https://example.com/a?b=1&amp;c=2\""))
    }

    /// The reader looks for a place by id, and AO3 lets authors write only names.
    @Test func aFootnotesNameIsAnIdOnItsPage() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: [
            ("Chapter 1", """
            <p>Tide<a name="back1" href="#note1">[1]</a> <a href="#fn%3A2">[2]</a> <a href="#endnotes">end</a></p>
            <p><a name="note1" href="#back1">[1]</a> By the clock. <a name="note1">Again</a> <a name="endnotes">E</a></p>
            """),
            ("Chapter 2", "<p><a name=\"fn:2\"></a>Two</p>")
        ]))
        let first = html(book, 1)
        #expect(first.contains("<a id=\"back1\" href=\"#note1\" name=\"back1\">[1]</a>"))
        #expect(first.contains("<a id=\"note1\" href=\"#back1\" name=\"note1\">[1]</a>"))
        // One id, the first; and none that is AO3's own.
        #expect(first.contains("<a name=\"note1\">Again</a> <a name=\"endnotes\">E</a>"))
        #expect(first.contains("<a href=\"kudos-html-chapter-2.html#fn%3A2\">[2]</a>"))
        #expect(html(book, 2).contains("<a id=\"fn:2\" name=\"fn:2\"></a>Two"))
    }

    /// Readium writes a link's place between the quotes of a line of script (`ReaderAnchor`).
    @Test(arguments: [
        "#x');document.title='owned';//", "#x%27);document.title=1;//", "#a%5C", "#a%0Ab", "#%", "#a%E2%80%A8b"
    ])
    func aLinkThatCouldRunAsScriptLeadsNowhere(_ link: String) throws {
        let data = try AO3HTMLDownloadSample.saved(chapters: [("Chapter 1", "<p><a href=\"\(link)\">[1]</a> A</p>")])
        // A copy that has one still opens.
        #expect(String(decoding: data, as: UTF8.self).contains("<a href=\"\(link)\">"))
        #expect(try html(AO3HTMLBook(data: data), 1).contains("<p><a href=\"#-\">[1]</a> A</p>"))
    }

    @Test func aPlainAnchorHasNothingThatEndsAString() {
        for name in ["note1", "1", "_ftn1", "fn:1", "a b", "заметка", "a-b.c~(1)"] { #expect(ReaderAnchor.isPlain(name)) }
        for name in ["", "a'", "a\"", "a\\", "a`", "a\n", "a\u{0}", "a\u{2028}", "a\u{200F}", "<a", "a&b", "a%27", "a;b",
                     String(repeating: "a", count: 513)] {
            #expect(!ReaderAnchor.isPlain(name), "\(name.debugDescription)")
        }
        #expect(ReaderAnchor.isEndNote("endnotes") && ReaderAnchor.isEndNote("endnotes12"))
        #expect(!ReaderAnchor.isEndNote("endnotesx") && !ReaderAnchor.isEndNote("note"))
    }

    /// Read Aloud speaks the page's text, Find counts it and highlights are found in it.
    @Test func whatStandsForSomethingMissingIsNotText() throws {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: [
            ("Chapter 1", "<p>One</p><p><audio src=\"https://example.org/a.mp3\"></audio></p><p>Two</p>")
        ]))
        #expect(html(book, 1).contains("<p>One</p><p><span class=\"kudos-missing-media\"></span></p><p>Two</p>"))
        #expect(AO3HTMLBook.stylesheet.contains(".kudos-missing-media::before { content:"))
    }

    @Test func aFileThatIsNotASavedCopyOpensAsAnError() throws {
        #expect(throws: AO3HTMLBook.LoadError.unreadable) { try AO3HTMLBook(data: Data()) }
        #expect(throws: AO3HTMLBook.LoadError.unreadable) {
            try AO3HTMLBook(data: Data("<html><body>Hello</body></html>".utf8))
        }
        #expect(throws: AO3HTMLBook.LoadError.unreadable) {
            try AO3HTMLBook(contentsOf: URL(fileURLWithPath: "/nonexistent/kudos.html"))
        }
    }

    @Test(arguments: [
        "<script>x()</script>", "<p onclick=\"x()\">a</p>", "<iframe src=\"https://example.com\"></iframe>",
        "<meta http-equiv=\"refresh\" content=\"0;url=https://example.com\" />", "<style>@import 'x';</style>",
        "<img src=\"https://example.com/a.png\" />", "<a href=\"javascript:x()\">a</a>",
        "<a href=\"&#106;avascript:x()\">a</a>", "<base href=\"https://example.com\" />",
        "<p style=\"background:url(https://example.com)\">a</p>", "<object data=\"x\"></object>",
        "<video src=\"https://example.com/a.mp4\"></video>", "<link rel=\"stylesheet\" href=\"https://example.com\" />"
    ])
    func aFileChangedSinceItWasSavedDoesNotOpen(added: String) throws {
        let saved = String(decoding: try AO3HTMLDownloadSample.numbered(2), as: UTF8.self)
        let changed = saved.replacingOccurrences(of: "<p>Text 1.</p>", with: "<p>Text 1.</p>" + added)
        #expect(changed != saved)
        #expect(throws: AO3HTMLBook.LoadError.unreadable) { try AO3HTMLBook(data: Data(changed.utf8)) }
    }

    @Test func everythingTheSanitiserWritesOpens() throws {
        // Quotes, entities and combining marks beside the quotes of an attribute.
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: [("Chapter 1", """
        <p title="\u{301}a &quot;b&quot; &lt;c&gt;&#160;" class="one two" align="center">a<br />b</p><hr width="50%" />
        <p><a href="https://example.com/?a=1&amp;b=%22" rel="nofollow">x</a><a name="n1">y</a></p>
        <ol start="3"><li>z</li></ol><p><a href="/users/riley">z</a> <a href="#n1">y</a></p>
        <details open="open"><summary>s</summary><p>d</p></details>
        """)]))
        #expect(book.chapterCount == 1)
    }

    // MARK: Which copy a place is in

    @Test func aLocatorSaysWhichCopyItIsIn() {
        #expect(ReaderCopy(locatorString: #"{"href":"kudos-html-chapter-2.html","type":"text/html"}"#) == .html)
        #expect(ReaderCopy(locatorString: #"{"href":"OEBPS/chap_2.xhtml","type":"text/html"}"#) == .epub)
        // A chapter named after our pages is still a place in the EPUB.
        #expect(ReaderCopy(
            locatorString: #"{"href":"chap_2.xhtml","title":"kudos-html-chapter-2.html"}"#
        ) == .epub)
        #expect(ReaderCopy(locatorString: "") == .epub)
        #expect(ReaderCopy(locatorString: "kudos-html-") == .epub)
        #expect(ReaderCopy(pageHref: "kudos-html-chapter-2.html#p4") == .html)
        #expect(ReaderCopy(pageHref: "/") == .epub)
    }

    // MARK: Language

    @Test(arguments: [
        ("English", "en"), ("Français", "fr"), ("Português brasileiro", "pt-BR"), ("Português europeu", "pt"),
        ("中文-普通话 國語", "zh"), ("中文-广东话 粵語", "zh-HK"), ("Bahasa Indonesia", "id"),
        ("Bahasa Malaysia", "ms"), ("Русский", "ru"), ("한국어", "ko"), (" español ", "es")
    ])
    func anAO3LanguageNameHasItsTag(name: String, code: String) {
        #expect(WorkLanguageCode.code(forAO3Name: name) == code)
    }

    @Test func anUnknownLanguageHasNoTag() {
        #expect(WorkLanguageCode.code(forAO3Name: "") == nil)
        #expect(WorkLanguageCode.code(forAO3Name: "Quenya of the invented sort") == nil)
    }
}
