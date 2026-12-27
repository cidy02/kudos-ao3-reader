import Foundation
import Testing
@testable import Kudos

/// Phone test build: the download menu, the paced acquire with stubbed GETs, and the
/// HTML reader's text model. All example content is invented. Unrun until a Mac
/// runs the suite.
struct AO3HTMLPhoneBuildTests {
    private final class BundleAnchor {}

    private static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func fixtureData(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html"))
        return try Data(contentsOf: url)
    }

    // MARK: Menu

    @Test func anHTMLPlaceGivesStoryProgressAndAnOlderPlaceDecodes() throws {
        typealias Place = AO3HTMLLibraryStore.Progress
        let middle = Place(chapter: 4, fraction: 0.5, readAt: nil, chapterNumber: 3, chapterCount: 4)
        #expect(middle.storyFraction == 0.625)
        #expect(Place(chapter: 0, fraction: 0, readAt: nil).storyFraction == nil)
        let older = try JSONDecoder().decode(Place.self, from: Data(#"{"chapter":2,"fraction":0.25}"#.utf8))
        #expect(older.chapterNumber == nil)
        #expect(older.storyFraction == nil)
    }

    @Test func theRatingComesOnlyFromTheTrustedMetadataBlock() throws {
        let menuPage = try Self.fixture("ao3_download_work_menu")
        #expect(AO3DownloadPlan.readTrustedRating(html: menuPage) == "General Audiences")
        // The decoy has no trusted rating, and its copies inside the work text don't count.
        #expect(AO3DownloadPlan.readTrustedRating(html: try Self.fixture("ao3_download_metadata_decoy")).isEmpty)
    }

    @Test func epubWinsWhenTheMenuListsIt() throws {
        let menu = AO3DownloadPlan.readMenu(html: try Self.fixture("ao3_download_work_menu"), workID: 900_000_001)
        guard case let .epub(url) = menu else { Issue.record("expected EPUB, got \(menu)"); return }
        #expect(url.path == "/downloads/900000001/Sodium_Lamp.epub")
        #expect(url.host == "archiveofourown.org")
    }

    @Test func htmlOnlyMenuIgnoresTheEPUBTreeInsideTheChapterText() throws {
        let menu = AO3DownloadPlan.readMenu(
            html: try Self.fixture("ao3_download_work_menu_html_only"), workID: 900_000_001
        )
        guard case let .html(url) = menu else { Issue.record("expected HTML, got \(menu)"); return }
        #expect(url.path == "/downloads/900000001/Sodium_Lamp.html")
    }

    @Test func menuWithoutDownloadsIsDownloadsOffAndIgnoresTheDecoy() throws {
        let menu = AO3DownloadPlan.readMenu(
            html: try Self.fixture("ao3_download_work_menu_unavailable"), workID: 900_000_001
        )
        #expect(menu == .noDownloads)
    }

    /// With the page's own blocks gone, what a chapter's text copies of them says is
    /// still nothing: neither its menu nor its rating is read.
    @Test func blocksInsideTheChapterTextAreNeverReadForThePagesOwn() throws {
        func withoutOwn(_ block: String, _ plain: String, in name: String) throws -> String {
            let page = try Self.fixture(name)
            let own = try #require(page.range(of: block))
            let copy = try #require(page.range(of: block, options: .backwards))
            try #require(own != copy)
            return page.replacingCharacters(in: own, with: plain)
        }
        let menuPage = try withoutOwn(
            "<ul class=\"work navigation actions\">", "<ul>", in: "ao3_download_work_menu_html_only"
        )
        #expect(AO3DownloadPlan.readMenu(html: menuPage, workID: 900_000_001) == .notAMenu)
        let ratingPage = try withoutOwn(
            "<dl class=\"work meta group\">", "<dl>", in: "ao3_download_metadata_decoy"
        )
        #expect(AO3DownloadPlan.readTrustedRating(html: ratingPage).isEmpty)
    }

    @Test func adultInterstitialIsNotAMenu() throws {
        let menu = AO3DownloadPlan.readMenu(
            html: try Self.fixture("ao3_download_adult_interstitial"), workID: 900_000_001
        )
        #expect(menu == .notAMenu)
    }

    @Test func chapterPageMenuIsRead() throws {
        let menu = AO3DownloadPlan.readMenu(html: try Self.fixture("ao3_download_chapter_page"), workID: 900_000_002)
        guard case .epub = menu else { Issue.record("expected EPUB, got \(menu)"); return }
    }

    @Test func anotherWorksMenuIsNotThisWorksDownload() throws {
        let menu = AO3DownloadPlan.readMenu(html: try Self.fixture("ao3_download_work_menu"), workID: 900_000_009)
        #expect(menu == .noDownloads)
    }

    @Test func downloadLinksMustBeThisWorksArchiveLinks() throws {
        let good = try #require(URL(string: "https://archiveofourown.org/downloads/7/Sea_Glass.html?updated_at=12"))
        #expect(AO3DownloadPlan.downloadFormat(of: good, workID: 7) == "html")
        let rejects = [
            "http://archiveofourown.org/downloads/7/Sea_Glass.html?updated_at=12",
            "https://archiveofourown.org:8443/downloads/7/Sea_Glass.html?updated_at=12",
            "https://someone@archiveofourown.org/downloads/7/Sea_Glass.html?updated_at=12",
            "https://archive.example/downloads/7/Sea_Glass.html?updated_at=12",
            "https://archiveofourown.org/downloads/8/Sea_Glass.html?updated_at=12",
            "https://archiveofourown.org/downloads/7/Sea_Glass.pdf?updated_at=12",
            "https://archiveofourown.org/downloads/7/.html?updated_at=12",
            "https://archiveofourown.org/downloads/7/Sea_Glass.html",
            "https://archiveofourown.org/downloads/7/Sea_Glass.html?updated_at=-12",
            "https://archiveofourown.org/downloads/7/x/Sea_Glass.html?updated_at=12",
            "https://archiveofourown.org/downloads/7/Sea%2FGlass.html?updated_at=12"
        ]
        for raw in rejects {
            let url = try #require(URL(string: raw))
            #expect(AO3DownloadPlan.downloadFormat(of: url, workID: 7) == nil, "\(raw)")
        }
    }

    @Test func finalURLMustStillBeThisWork() throws {
        let works = "https://archiveofourown.org/works"
        #expect(AO3DownloadPlan.isThisWorksPage(URL(string: "\(works)/7?view_adult=true"), workID: 7))
        #expect(AO3DownloadPlan.isThisWorksPage(URL(string: "\(works)/7/chapters/99"), workID: 7))
        #expect(!AO3DownloadPlan.isThisWorksPage(URL(string: "https://archiveofourown.org/users/login"), workID: 7))
        #expect(!AO3DownloadPlan.isThisWorksPage(URL(string: "https://archiveofourown.org/works/8"), workID: 7))
        #expect(!AO3DownloadPlan.isThisWorksPage(URL(string: "https://archiveofourown.org/404"), workID: 7))
        #expect(!AO3DownloadPlan.isThisWorksPage(nil, workID: 7))
    }

    // MARK: Acquire (stubbed GETs; never reaches AO3)

    private actor Calls {
        var pages = 0
        var html: [URL] = []
        var epub = 0
        func page() { pages += 1 }
        func htmlCall(_ url: URL) { html.append(url) }
        func epubCall() { epub += 1 }
    }

    @MainActor
    @Test func htmlOnlyMenuMakesOnePageGETAndOneDownloadGET() async throws {
        let page = try Self.fixture("ao3_download_work_menu_html_only")
        let body = try Self.fixtureData("ao3_download_one_chapter")
        let calls = Calls()
        let acquired = try await AO3DownloadPlan.acquire(
            workID: 900_000_001,
            fetchWorkPage: { _, request in
                #expect(request == nil)
                await calls.page()
                return (page, URL(string: "https://archiveofourown.org/works/900000001?view_adult=true"))
            },
            downloadHTML: { url, _, _ in
                await calls.htmlCall(url)
                return (body, AO3DownloadGuard.Assessment(
                    failure: nil, replacesStoredFile: true, updatesDownloadTimestamp: true,
                    downloadUpdatedAt: 1_712_016_000
                ))
            },
            downloadEPUB: { _ in
                await calls.epubCall()
                throw AO3Error.notFound
            }
        )
        guard case let .html(data, updatedAt) = acquired else { Issue.record("expected HTML"); return }
        #expect(data == body)
        #expect(updatedAt == 1_712_016_000)
        #expect(await calls.pages == 1)
        #expect(await calls.html.count == 1)
        #expect(await calls.epub == 0)
    }

    private actor PageURLs {
        var urls: [URL] = []
        func add(_ url: URL) { urls.append(url) }
    }

    @MainActor
    @Test func theWorkPageGETIsViewAdultWithoutFullWork() async throws {
        let page = try Self.fixture("ao3_download_work_menu_html_only")
        let seen = PageURLs()
        _ = try await AO3DownloadPlan.acquire(
            workID: 900_000_001,
            fetchWorkPage: { url, _ in
                await seen.add(url)
                return (page, URL(string: "https://archiveofourown.org/works/900000001?view_adult=true"))
            },
            downloadHTML: { _, _, _ in
                (Data(), AO3DownloadGuard.Assessment(
                    failure: nil, replacesStoredFile: true, updatesDownloadTimestamp: true, downloadUpdatedAt: nil
                ))
            },
            downloadEPUB: { _ in throw AO3Error.notFound }
        )
        let urls = await seen.urls
        #expect(urls.map(\.absoluteString) == ["https://archiveofourown.org/works/900000001?view_adult=true"])
    }

    @MainActor
    @Test func anAdultNoticeOnTheChapterHopRepeatsViewAdultOnThatChapterOnly() async throws {
        let notice = try Self.fixture("ao3_download_adult_interstitial")
        let chapter = try Self.fixture("ao3_download_chapter_page")
        let seen = PageURLs()
        let acquired = try await AO3DownloadPlan.acquire(
            workID: 900_000_002,
            fetchWorkPage: { url, _ in
                await seen.add(url)
                if url.path.contains("/chapters/") {
                    return (chapter, url)
                }
                return (notice, URL(string: "https://archiveofourown.org/works/900000002/chapters/900000201"))
            },
            downloadHTML: { _, _, _ in throw AO3Error.notFound },
            downloadEPUB: { _ in URL(fileURLWithPath: "/dev/null") }
        )
        guard case .epub = acquired else { Issue.record("expected EPUB"); return }
        let urls = await seen.urls.map(\.absoluteString)
        #expect(urls == [
            "https://archiveofourown.org/works/900000002?view_adult=true",
            "https://archiveofourown.org/works/900000002/chapters/900000201?view_adult=true"
        ])
    }

    @Test func noRepeatWhenTheChapterAlreadyHadViewAdultOrIsTheWorkPage() {
        let workID = 900_000_002
        #expect(AO3DownloadPlan.adultRepeatURL(
            after: URL(string: "https://archiveofourown.org/works/900000002/chapters/9?view_adult=true"), workID: workID
        ) == nil)
        #expect(AO3DownloadPlan.adultRepeatURL(
            after: URL(string: "https://archiveofourown.org/works/900000002?view_adult=true"), workID: workID
        ) == nil)
        #expect(AO3DownloadPlan.adultRepeatURL(
            after: URL(string: "https://archiveofourown.org/works/900000003/chapters/9"), workID: workID
        ) == nil)
    }

    @MainActor
    @Test func noDownloadsWritesNothingAndMakesNoSecondGET() async throws {
        let page = try Self.fixture("ao3_download_work_menu_unavailable")
        let calls = Calls()
        await #expect(throws: AO3DownloadPlan.PlanError.downloadsOff) {
            _ = try await AO3DownloadPlan.acquire(
                workID: 900_000_001,
                fetchWorkPage: { _, _ in
                    await calls.page()
                    return (page, URL(string: "https://archiveofourown.org/works/900000001"))
                },
                downloadHTML: { url, _, _ in
                    await calls.htmlCall(url)
                    throw AO3Error.notFound
                },
                downloadEPUB: { _ in
                    await calls.epubCall()
                    throw AO3Error.notFound
                }
            )
        }
        #expect(await calls.html.isEmpty)
        #expect(await calls.epub == 0)
    }

    @MainActor
    @Test func aLoginRedirectIsNotAWorkPage() async throws {
        let page = try Self.fixture("ao3_download_work_menu")
        await #expect(throws: AO3DownloadPlan.PlanError.loginRequired) {
            _ = try await AO3DownloadPlan.acquire(
                workID: 900_000_001,
                fetchWorkPage: { _, _ in (page, URL(string: "https://archiveofourown.org/users/login")) },
                downloadHTML: { _, _, _ in throw AO3Error.notFound },
                downloadEPUB: { _ in throw AO3Error.notFound }
            )
        }
    }

    @MainActor
    @Test func aRefusedHTMLDownloadIsAnErrorNotData() async throws {
        let page = try Self.fixture("ao3_download_work_menu_html_only")
        await #expect(throws: AO3DownloadPlan.PlanError.refused(.shape)) {
            _ = try await AO3DownloadPlan.acquire(
                workID: 900_000_001,
                fetchWorkPage: { _, _ in (page, URL(string: "https://archiveofourown.org/works/900000001")) },
                downloadHTML: { _, _, _ in
                    (Data("<p>not it</p>".utf8), AO3DownloadGuard.Assessment(
                        failure: .shape, replacesStoredFile: false, updatesDownloadTimestamp: false,
                        downloadUpdatedAt: nil
                    ))
                },
                downloadEPUB: { _ in throw AO3Error.notFound }
            )
        }
    }

    @MainActor
    @Test func aRefusedEPUBFallsBackToTheListedHTMLOnce() async throws {
        let page = try Self.fixture("ao3_download_work_menu")
        let calls = Calls()
        let acquired = try await AO3DownloadPlan.acquire(
            workID: 900_000_001,
            fetchWorkPage: { _, _ in
                await calls.page()
                return (page, URL(string: "https://archiveofourown.org/works/900000001"))
            },
            downloadHTML: { url, _, _ in
                await calls.htmlCall(url)
                return (Data("<p>Invented text.</p>".utf8), AO3DownloadGuard.Assessment(
                    failure: nil, replacesStoredFile: true, updatesDownloadTimestamp: true, downloadUpdatedAt: 7
                ))
            },
            downloadEPUB: { _ in
                await calls.epubCall()
                throw AO3Error.notFound
            }
        )
        guard case .html = acquired else { Issue.record("expected HTML"); return }
        #expect(await calls.epub == 1)
        #expect(await calls.html.map(\.lastPathComponent) == ["Sodium_Lamp.html"])
    }

    @MainActor
    @Test func aRateLimitedEPUBDoesNotTryHTML() async throws {
        let page = try Self.fixture("ao3_download_work_menu")
        let calls = Calls()
        await #expect(throws: AO3Error.rateLimited(retryAfter: 60)) {
            _ = try await AO3DownloadPlan.acquire(
                workID: 900_000_001,
                fetchWorkPage: { _, _ in (page, URL(string: "https://archiveofourown.org/works/900000001")) },
                downloadHTML: { url, _, _ in
                    await calls.htmlCall(url)
                    throw AO3Error.notFound
                },
                downloadEPUB: { _ in throw AO3Error.rateLimited(retryAfter: 60) }
            )
        }
        #expect(await calls.html.isEmpty)
    }

    @Test func bulkDownloadStopsOnAO3PushbackAndSkipsOneBadWork() {
        #expect(!WorkDownload.bulkDownloadContinues(after: AO3Error.rateLimited(retryAfter: nil)))
        #expect(!WorkDownload.bulkDownloadContinues(after: AO3Error.forbidden))
        #expect(!WorkDownload.bulkDownloadContinues(after: AO3Error.server(status: 503)))
        #expect(!WorkDownload.bulkDownloadContinues(after: URLError(.notConnectedToInternet)))
        #expect(!WorkDownload.bulkDownloadContinues(after: CancellationError()))
        #expect(WorkDownload.bulkDownloadContinues(after: AO3Error.notFound))
        #expect(WorkDownload.bulkDownloadContinues(after: AO3DownloadPlan.PlanError.downloadsOff))
        // A challenge page is not a work page: stop rather than ask again.
        #expect(!WorkDownload.bulkDownloadContinues(after: AO3DownloadPlan.PlanError.notAWorkPage))
        // A restricted work, answered with the sign-in page, is skipped.
        #expect(WorkDownload.bulkDownloadContinues(after: AO3DownloadPlan.PlanError.loginRequired))
    }

    @Test func aFollowedRedirectIsSeenByItsPathNotItsQuery() {
        #expect(AO3Client.wasRedirected(
            from: URL(string: "https://archiveofourown.org/works/1?view_adult=true")!,
            to: URL(string: "https://archiveofourown.org/works/1/chapters/2")
        ))
        #expect(!AO3Client.wasRedirected(
            from: URL(string: "https://archiveofourown.org/works/1?view_adult=true")!,
            to: URL(string: "https://archiveofourown.org/works/1?view_adult=true")
        ))
    }

    // MARK: Shared 429 hold

    @Test func a429HoldsEveryLaterRequestOnThisClient() async throws {
        RateLimitHoldProbe.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RateLimitHoldProbe.self]
        let client = AO3Client(session: URLSession(configuration: config), paceSleep: { _ in })
        var request = URLRequest(url: try #require(URL(string: "https://archiveofourown.org/works/1?view_adult=true")))
        request.setValue("test=1", forHTTPHeaderField: "Cookie")

        await #expect(throws: AO3Error.self) {
            _ = try await client.workMetadata(workID: 1, request: request, retryTransientFailures: false)
        }
        #expect(RateLimitHoldProbe.hits == 1)
        #expect(await (client.rateLimitHoldRemaining ?? 0) > 100)

        do {
            _ = try await client.workMetadata(workID: 2, request: request, retryTransientFailures: false)
            Issue.record("Expected the 429 hold")
        } catch let AO3Error.rateLimited(retryAfter) {
            #expect((retryAfter ?? 0) > 100)
        } catch {
            Issue.record("Expected rateLimited, got \(error)")
        }
        #expect(RateLimitHoldProbe.hits == 1)
    }

    // MARK: Reader text model

    @Test func multiChapterDownloadReadsAsPrefaceChaptersAndAfterword() throws {
        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(try Self.fixture("ao3_download_multi_chapter"))
        let sections = try HTMLReaderDocument.sections(fromHTML: sanitized)
        let chapters = sections.filter(\.isChapter)
        #expect(chapters.count == 2)
        #expect(chapters.first?.title == "Chapter 1: The First Night")
        #expect(sections.first?.isChapter == false)
        #expect(sections.last?.isChapter == false)
        #expect(sections.last?.title == "Afterword")
        let chapterOneText = chapters.first?.blocks.flatMap(\.runs).map(\.text).joined() ?? ""
        #expect(chapterOneText.contains("the lamp hummed"))
        #expect(chapterOneText.contains("The step was still there in the morning."))
        #expect(!chapterOneText.contains("By morning the lamp was cold"))
    }

    @Test func readerTextHasNoMarkupAndScriptStaysText() throws {
        let html = """
        <html><body><div id="preface"><h2 class="toc-heading">Preface</h2></div>
        <div id="chapters" class="userstuff"><h2 class="toc-heading">Sea Glass</h2>
        <div class="userstuff"><p>One <b>bold</b> line<br/>and
        <a href="https://archiveofourown.org/works/1">a link</a>.</p>
        <p>&lt;script&gt;alert(1)&lt;/script&gt;</p><span class="kudos-missing-image">a green bottle</span></div></div>
        <div id="afterword"></div></body></html>
        """
        let sections = try HTMLReaderDocument.sections(fromHTML: html)
        let chapter = try #require(sections.first { $0.isChapter })
        let runs = chapter.blocks.flatMap(\.runs)
        let text = runs.map(\.text).joined()
        #expect(text.contains("<script>alert(1)</script>"))
        #expect(text.contains("[Image not included: a green bottle]"))
        #expect(runs.contains { $0.bold && $0.text == "bold" })
        #expect(runs.contains { $0.link && $0.text == "a link" })
        #expect(!text.contains("href"))
    }

    @Test func sceneBreakSpacersAndWrittenIndentsSurvive() throws {
        let html = """
        <html><body><div id="preface"><h2 class="toc-heading">Preface</h2></div>
        <div id="chapters" class="userstuff"><h2 class="toc-heading">Low Tide</h2>
        <div class="userstuff"><p>The boat sat still.</p><p>&nbsp;</p><p><br/></p>
        <p>\u{3000}\u{3000}Morning came.</p></div></div>
        <div id="afterword"></div></body></html>
        """
        let sections = try HTMLReaderDocument.sections(fromHTML: html)
        let chapter = try #require(sections.first { $0.isChapter })
        let texts = chapter.blocks.filter { $0.kind == .paragraph }.map { $0.runs.map(\.text).joined() }
        // Two spacer paragraphs between the scenes, and the full-width indent kept.
        #expect(texts.count == 4)
        #expect(texts[1] == "\u{00A0}" && texts[2] == "\u{00A0}")
        #expect(texts.last?.hasPrefix("\u{3000}\u{3000}Morning") == true)
        #expect(HTMLReaderDocument.collapseWhitespace("a\u{2003}\u{2003}b \n c") == "a\u{2003}\u{2003}b c")
    }

    private func chapterBlocks(_ inner: String) throws -> [HTMLReaderDocument.Block] {
        let html = """
        <html><body><div id="preface"></div>
        <div id="chapters" class="userstuff"><h2 class="toc-heading">One</h2>
        <div class="userstuff">\(inner)</div></div><div id="afterword"></div></body></html>
        """
        let sections = try HTMLReaderDocument.sections(fromHTML: html)
        let chapter = try #require(sections.first { $0.isChapter })
        return chapter.blocks.filter { $0.kind != .heading(2) }
    }

    private func text(_ block: HTMLReaderDocument.Block) -> String {
        block.prefix + block.runs.map(\.text).joined()
    }

    // Round 15 (unrun): what an author writes in AO3's editor shows as written.
    @Test func alignmentDirectionListsQuotesAndPreformattedTextShowAsWritten() throws {
        let aligned = try chapterBlocks("""
        <p align="center">* * *</p><center><p>The End</p></center><p align="right">Signed, M.</p>
        <p dir="rtl">\u{05E9}\u{05DC}\u{05D5}\u{05DD}</p><p>Plain.</p>
        """)
        #expect(aligned.map(\.alignment) == [.center, .center, .right, .natural, .natural])
        #expect(aligned[3].rightToLeft == true && aligned[4].rightToLeft == nil)

        let items = try chapterBlocks("<ul><li><p>First</p><p>More of it</p></li><li>Second</li></ul>")
        #expect(items.map(text) == ["\u{2022} First", "More of it", "\u{2022} Second"])
        #expect(items[1].continuesListItem && !items[0].continuesListItem)

        let lettered = try chapterBlocks(
            "<ol type=\"a\"><li>x</li><li>y</li></ol><ol type=\"I\" start=\"4\"><li>z</li></ol>"
        )
        #expect(lettered.map(text) == ["a. x", "b. y", "IV. z"])

        let quoted = try chapterBlocks("<p>She said <q>he said <q>no</q></q>.</p>")
        #expect(quoted.map(text) == ["She said \u{201C}he said \u{2018}no\u{2019}\u{201D}."])

        let pre = try chapterBlocks("<pre>line one\nline two\n</pre>")
        #expect(pre.map(text) == ["line one\u{2028}line two"])
    }

    @Test func aLongSectionSplitsIntoPartsAndThePlaceMapsBothWays() {
        let block = HTMLReaderDocument.Block(
            kind: .paragraph, indent: 0, prefix: "", runs: [.init(text: String(repeating: "a", count: 999))]
        )
        let section = HTMLReaderDocument.Section(
            title: "One", isChapter: true, blocks: Array(repeating: block, count: 10)
        )
        let parts = HTMLReaderDocument.parts(of: section, limit: 3_000)
        #expect(parts.ranges == [0..<3, 3..<6, 6..<9, 9..<10])
        let place = parts.place(forSectionFraction: parts.sectionFraction(part: 2, fraction: 0.5))
        #expect(place.part == 2 && abs(place.fraction - 0.5) < 0.001)
        #expect(parts.place(forSectionFraction: 1).part == 3)
        #expect(HTMLReaderDocument.parts(of: section).ranges == [0..<10])
    }

    @Test func aScrollOnlySaveDoesNotRedrawTheShelves() {
        let now = Date()
        let place = AO3HTMLLibraryStore.Progress(
            chapter: 2, fraction: 0.2, readAt: now, chapterNumber: 2, chapterCount: 5
        )
        var scrolled = place
        scrolled.fraction = 0.6
        scrolled.readAt = now.addingTimeInterval(20)
        #expect(!AO3HTMLLibraryStore.changesShelves(from: place, to: scrolled))
        var turned = scrolled
        turned.chapter = 3
        turned.chapterNumber = 3
        #expect(AO3HTMLLibraryStore.changesShelves(from: scrolled, to: turned))
        #expect(AO3HTMLLibraryStore.changesShelves(from: nil, to: place))
    }

    @Test func deepMarkupIsReadAsTextWithoutUnboundedRecursion() throws {
        let depth = 1_000
        let html = "<html><body><div id=\"chapters\"><h2 class=\"toc-heading\">Deep</h2><div class=\"userstuff\">"
            + String(repeating: "<span>", count: depth) + "<b>bottom</b>" + String(repeating: "</span>", count: depth)
            + "</div></div></body></html>"
        let sections = try HTMLReaderDocument.sections(fromHTML: html)
        let runs = sections.flatMap(\.blocks).flatMap(\.runs)
        #expect(runs.map(\.text).joined().contains("bottom"))
        // Past the depth cap a subtree is read for its text alone, so its bold is gone.
        #expect(!runs.contains { $0.bold && $0.text.contains("bottom") })
    }

    /// Unrun (no Swift toolchain where it was written). AO3's Retry-After can be huge,
    /// infinite or not a number; no message or queue line may trap converting it.
    @Test func aHugeOrNonNumericWaitFromAO3NeverTraps() {
        for wait in [TimeInterval.infinity, -TimeInterval.infinity, .nan, 1e300, 86_401] {
            let message = AO3Error.rateLimited(retryAfter: wait).errorDescription ?? ""
            #expect(message.contains("Try again later"))
        }
        #expect(AO3Error.waitMinutes(.nan) == nil)
        #expect(AO3Error.waitMinutes(.infinity) == nil)
        #expect(AO3Error.waitMinutes(1e300) == nil)
        #expect(AO3Error.waitMinutes(600) == 10)
        #expect(AO3Error.rateLimited(retryAfter: 600).errorDescription?.contains("about 10 minutes") == true)
        let now = Date()
        #expect(DownloadQueue.holdSubtitle(until: now.addingTimeInterval(1e12), now: now) == "Try again later")
        #expect(DownloadQueue.holdSubtitle(until: now.addingTimeInterval(30), now: now) == "About a minute")
    }

    /// Unrun (no Swift toolchain where it was written). A damaged copy can be replaced:
    /// an emptied file isn't a usable copy (so Download fetches it again), and neither
    /// load error tells the reader to delete the work.
    @Test func aDamagedCopyIsReplaceableAndItsMessageKeepsTheWork() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appendingPathComponent("empty.html")
        try Data().write(to: empty)
        let full = folder.appendingPathComponent("full.html")
        try Data("<html></html>".utf8).write(to: full)
        #expect(!AO3HTMLLibraryStore.isUsableCopyFile(at: empty))
        #expect(AO3HTMLLibraryStore.isUsableCopyFile(at: full))
        #expect(!AO3HTMLLibraryStore.isUsableCopyFile(at: folder.appendingPathComponent("missing.html")))
        #expect(throws: HTMLReaderDocument.LoadError.self) { try HTMLReaderDocument.load(empty) }
        for error in [HTMLReaderDocument.LoadError.unreadable, .noText] {
            let message = error.errorDescription ?? ""
            #expect(message.contains("Download it again"))
            #expect(!message.contains("Delete"))
        }
    }

    /// Unrun (no Swift toolchain where it was written). A sitting in the HTML reader
    /// starts from the HTML place's chapter, not the EPUB field the HTML reader never
    /// writes, so Insights counts the chapters it read.
    @Test func aSittingInTheHTMLReaderStartsAtTheHTMLPlace() async throws {
        let work = SavedWork(title: "The Lighthouse Almanac", author: "Riley Harbor")
        work.hasEPUB = false
        work.lastSpineIndex = 7
        // No HTML copy: the EPUB field.
        #expect(ReadingLogService.spineIndex(for: work) == 7)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        _ = try await AO3HTMLLibraryStore.install(
            Self.fixtureData("ao3_download_multi_chapter"), updatedAt: 1, for: work
        )
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 2, fraction: 0.5, readAt: Date(), chapterNumber: 2, chapterCount: 2), forWorkID: work.id
        )
        #expect(ReadingLogService.spineIndex(for: work) == 2)
    }

    /// Unrun (no Swift toolchain where it was written). An unopened HTML download, which
    /// has no EPUB, still lends its adult rating to the work's subscription rows, and an
    /// HTML place names its own chapter in Stopped Reading?. Invented work.
    @Test func anUnopenedHTMLCopyKeepsPrivacyAndNamesItsChapter() async throws {
        let work = SavedWork(title: "The Lighthouse Almanac", author: "Riley Harbor")
        work.ao3WorkID = 424_242
        work.rating = "Explicit"
        work.chapters = "6/12"
        work.hasEPUB = false
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        _ = try await AO3HTMLLibraryStore.install(
            Self.fixtureData("ao3_download_one_chapter"), updatedAt: 1, for: work
        )
        #expect(!work.hasEPUB)
        let facts = SubscriptionLibraryFacts.index([work], ids: [424_242])
        #expect(facts[424_242]?.adultRating == "Explicit")

        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 6, fraction: 0.5, readAt: Date(), chapterNumber: 6, chapterCount: 12),
            forWorkID: work.id
        )
        let summary = InsightsStoppedSheet.progressSummary(for: work)
        #expect(summary.contains("Chapter 6"))
        #expect(summary.contains("last read"))
    }

    /// Unrun (no Swift toolchain where it was written).
    @Test func aLongParagraphWithLineBreaksSplitsAtItsLineBreaks() {
        let line = String(repeating: "word ", count: 400)
        let text = Array(repeating: line, count: 30).joined(separator: "\u{2028}\u{2028}")
        let section = HTMLReaderDocument.Section(title: "One", isChapter: true, blocks: [
            .init(kind: .paragraph, indent: 0, prefix: "", runs: [.init(text: text)])
        ])
        let split = HTMLReaderDocument.splittingLongParagraphs(section)
        let limit = HTMLReaderDocument.partCharacterLimit
        #expect(split.blocks.count > 1)
        #expect(split.blocks.allSatisfy { block in block.runs.reduce(0) { $0 + $1.text.utf16.count } <= limit })
        let words = split.blocks.flatMap { block in block.runs.map { $0.text } }.joined()
        let breakFree = text.replacingOccurrences(of: "\u{2028}", with: "")
        #expect(words.replacingOccurrences(of: "\u{2028}", with: "") == breakFree)
    }
}

/// Answers every request with 429 and `Retry-After: 120`, and counts what was sent.
private final class RateLimitHoldProbe: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var hitCount = 0

    static var hits: Int {
        lock.lock()
        defer { lock.unlock() }
        return hitCount
    }

    static func reset() {
        lock.lock()
        hitCount = 0
        lock.unlock()
    }

    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.hitCount += 1
        Self.lock.unlock()
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "120"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
