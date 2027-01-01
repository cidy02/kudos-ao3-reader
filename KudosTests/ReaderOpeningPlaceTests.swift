import Foundation
import Testing

#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
@testable import Kudos

/// The app saves every place the navigator reports, so the first report after
/// opening has to be the place the book was opened at (T-592). These run the
/// real navigator and web view.
@MainActor
@Suite(.serialized)
struct ReaderOpeningPlaceTests {
    private static let paragraphs = 600

    private static let epub = epub(paragraphs: paragraphs, sentences: 12)
    /// Several pages per chapter, with a distinct marker on the last one.
    private static let shortEPUB = epub(paragraphs: 160, sentences: 1)

    private static func epub(paragraphs: Int, sentences: Int) -> URL {
        let body = (0 ..< paragraphs).map { index in
            "<p id=\"p\(index)\">Marker\(index)x. " + String(repeating: "The rain kept on over the harbour. ", count: sentences) + "</p>"
        }.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opening-place-\(UUID().uuidString).epub")
        let data = try? EPUBBuilder.archive(
            metadata: EPUBBuilder.Metadata(title: "Opening place"),
            chapters: ["One", "Two", "Three"].map { EPUBBuilder.Chapter(title: $0, bodyXHTML: body) }
        )
        try? data?.write(to: url)
        return url
    }

    /// Opens the second chapter at `locations`, does `then`, and returns every
    /// place reported until the reports have been quiet for a second.
    private func reports(
        scroll: Bool,
        twoPages: Bool = false,
        height: CGFloat = 768,
        epub: URL = Self.epub,
        text: Locator.Text = Locator.Text(),
        locations: Locator.Locations,
        with: ((ReadiumBook) async throws -> Void)? = nil,
        then: ((EPUBNavigatorViewController, EPUBPreferences) async throws -> Void)? = nil
    ) async throws -> [Locator] {
        let publication = try await ReadiumPublicationLoader.openEPUB(at: epub)
        try #require(publication.readingOrder.indices.contains(1))
        let locator = Locator(
            href: publication.readingOrder[1].url(),
            mediaType: .xhtml,
            locations: locations,
            text: text
        )
        let book = ReadiumBook()
        var places: [Locator] = []
        book.onLocatorSettled = { places.append($0) }

        let preferences = ReadiumReaderStyleMapper.preferences(
            style: ReaderTextStyle(),
            theme: .light,
            fontFamily: nil,
            readingMode: scroll ? .scroll : .paged,
            twoPageSpread: twoPages
        )
        await book.open(
            fileURL: epub,
            initialLocator: locator,
            config: EPUBNavigatorViewController.Configuration(
                preferences: preferences,
                readiumCSSRSProperties: ReadiumReaderStyleMapper.readingSystemProperties
            )
        )
        let navigator = try #require(book.navigator)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: twoPages ? 1024 : 402, height: height)
        window.rootViewController = navigator
        window.isHidden = false
        defer { window.isHidden = true }

        try await then?(navigator, preferences)
        try await with?(book)

        let end = ContinuousClock.now + .seconds(60) // GitHub's Macs can be slow; elsewhere it ends far sooner
        var quiet = ContinuousClock.now
        var count = 0
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            if places.count != count {
                count = places.count
                quiet = .now
            }
            if count > 0, ContinuousClock.now - quiet > .seconds(1) { break }
        }
        return places
    }

    /// Two percent is about three screens of this chapter: the page the place
    /// is on, or the last screen for a place past it.
    private func expectPlace(_ places: [Locator], at progression: Double, chapter: Int = 2, _ what: String) {
        #expect(!places.isEmpty, "\(what): nothing reported")
        for place in places {
            #expect(place.href.string.contains("chapter-\(chapter)"), "\(what): \(place.href)")
            let found = place.locations.progression ?? -1
            #expect(abs(found - progression) < 0.02, "\(what): opened at \(progression), reported \(found)")
        }
    }

    private func locator(like place: Locator, at progression: Double) -> Locator {
        Locator(href: place.href, mediaType: place.mediaType, locations: Locator.Locations(progression: progression))
    }

    @Test(arguments: [true, false], [0, 0.64, 1.0])
    func everyReportIsTheOpeningPlace(scroll: Bool, progression: Double) async throws {
        let places = try await reports(
            scroll: scroll, locations: Locator.Locations(progression: progression)
        )
        expectPlace(places, at: progression, scroll ? "scroll" : "paged")
    }

    @Test(arguments: [true, false])
    func openingOnTheLastPageOffersOnlyTheChapterTab(scroll: Bool) async throws {
        var opened: ReadiumBook?
        _ = try await reports(
            scroll: scroll, epub: Self.shortEPUB,
            locations: Locator.Locations(progression: 1.0), with: { opened = $0 }
        )
        let book = try #require(opened)
        let boundary = try #require(book.endCard.boundary)
        #expect(boundary.kind(isComplete: true, copyBehind: false).heading == "End of Chapter 2")
        #expect(book.endCard.presented == nil)
        #expect(!book.isAtPublicationEnd)
    }

    @Test func aWrappedReadAloudLineKeepsItsSpaceWhilePagesAreMeasured() {
        let book = ReadiumBook()
        defer { book.cancelPageBoxRemeasure() }
        book.setEndTabHeight(96)
        book.setShowsSpeechBar(true) { nil }
        book.setSpeechSeekHeight(124)
        let wrapped = book.pageFooterHeight
        #expect(wrapped >= 96 + 124 + ReadiumBook.speechBarRowHeight)
        book.setSpeechSeekHeight(54)
        #expect(book.pageFooterHeight == wrapped)
        book.setShowsSpeechBar(false) { nil }
        #expect(book.pageFooterHeight == 96)
    }

    @Test(arguments: [0.64])
    func twoPages(progression: Double) async throws {
        let places = try await reports(
            scroll: false, twoPages: true, locations: Locator.Locations(progression: progression)
        )
        expectPlace(places, at: progression, "two pages")
    }

    /// The quote's own progression is wrong on purpose: the text has to be found.
    @Test(arguments: [true, false])
    func anElementOrAQuoteLandsOnIt(scroll: Bool) async throws {
        let index = 400
        let expected = Double(index) / Double(Self.paragraphs)
        let element = try await reports(scroll: scroll, locations: Locator.Locations(fragments: ["p\(index)"]))
        expectPlace(element, at: expected, "element")
        let quote = try await reports(
            scroll: scroll,
            text: Locator.Text(highlight: "Marker\(index)x"),
            locations: Locator.Locations(progression: 0.1)
        )
        expectPlace(quote, at: expected, "quote")
    }

    /// "Card at chapter ends" shows or hides the chapter's trailing note, and the book opens
    /// again. The same share of a chapter that is now longer or shorter is another page: the
    /// reload opens on the page that was on screen, though its first paragraph began on the one before.
    @Test(arguments: [true, false], [true, false])
    func theEndCardSettingKeepsThePage(scroll: Bool, hidesAfter: Bool) async throws {
        let epub = Self.epubWithLongNote
        let (book, window) = try await open(epub, scroll: scroll, hides: !hidesAfter, at: .init(progression: 0.6))
        let before = try await pageStart(in: book)
        let live = try #require(book.locatorForSameFileReload(of: epub))

        // As the reader does it: the same book opens the file again where it was.
        let (_, newWindow) = try await open(epub, in: book, scroll: scroll, hides: hidesAfter, at: live)
        window.isHidden = true
        defer { newWindow.isHidden = true }
        let after = try await pageStart(in: book)
        #expect(after == before, "began at \(before) characters, opened at \(after)")
    }

    /// The reader was in the note when the setting hid it: the chapter's own last page.
    @Test func hidingTheNoteBeingReadOpensAtTheChaptersEnd() async throws {
        let epub = Self.epubWithLongNote
        let (book, window) = try await open(epub, scroll: false, hides: false, at: .init(progression: 0.97))
        defer { window.isHidden = true }
        let live = try #require(book.locatorForSameFileReload(of: epub))
        let hidden = await book.reloadLocator(from: live, hidingTrailingEndNotes: true)
        #expect(hidden.locations.progression == 1)
        #expect(hidden.locations.totalProgression == live.locations.totalProgression)
        #expect(hidden.text.highlight == nil)
        // Nothing changes, so neither does the place.
        #expect(await book.reloadLocator(from: live, hidingTrailingEndNotes: false) == live)
    }

    /// At its very top a chapter shows more than its first line does: the space above it.
    @Test func theTopOfAChapterStaysItsTop() async throws {
        let epub = Self.epubWithLongNote
        let (book, window) = try await open(epub, scroll: true, hides: false, at: .init(progression: 0))
        defer { window.isHidden = true }
        let live = try #require(book.locatorForSameFileReload(of: epub))
        #expect(await book.reloadLocator(from: live, hidingTrailingEndNotes: true) == live)
    }

    /// Readium goes to a page too early for words in a right-to-left book's pages, so there the
    /// reload keeps to its share of the chapter.
    @Test func aRightToLeftBooksPageIsReopenedAtItsShare() async throws {
        let epub = Self.epubWithLongNote
        let publication = try await ReadiumPublicationLoader.openEPUB(at: epub)
        let locator = Locator(
            href: publication.readingOrder[1].url(), mediaType: .xhtml, locations: .init(progression: 0.5)
        )
        let (book, window) = try await open(epub, scroll: false, hides: false, at: locator, rightToLeft: true)
        defer { window.isHidden = true }
        try #require(book.navigator?.presentation.readingProgression == .rtl)
        let live = try #require(book.locatorForSameFileReload(of: epub))
        #expect(await book.reloadLocator(from: live, hidingTrailingEndNotes: true) == live)
    }

    /// The last chapter has no card, so its note stays on the page whatever the setting is. Going to the
    /// chapter's end there is going to the end of the work, which finishes it.
    @Test func hidingNotesLeavesAPlaceInTheLastChaptersNoteAlone() async throws {
        let epub = Self.epubWithLongNote
        let (book, window) = try await open(
            epub, chapter: 2, scroll: false, hides: false, at: .init(progression: 0.9)
        )
        defer { window.isHidden = true }
        let live = try #require(book.locatorForSameFileReload(of: epub))
        let place = await book.reloadLocator(from: live, hidingTrailingEndNotes: true)
        #expect(place.locations.progression == live.locations.progression)
        // The words, and those before them: the same sentence is on this page six times a paragraph.
        #expect(place.text.highlight?.isEmpty == false)
        #expect(place.text.before?.isEmpty == false)
    }

    private static let epubWithLongNote: URL = {
        func paragraphs(_ word: String, _ count: Int) -> String {
            (0 ..< count).map { index in
                "<p>\(word)\(index)x. " + String(repeating: "The rain kept on over the harbour. ", count: 6) + "</p>"
            }.joined(separator: "\n")
        }
        let body = paragraphs("Marker", 200)
            + "\n<aside class=\"author-note\">" + paragraphs("Notesentence", 60) + "</aside>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opening-note-\(UUID().uuidString).epub")
        let data = try? EPUBBuilder.archive(
            metadata: EPUBBuilder.Metadata(title: "Long note"),
            chapters: ["One", "Two", "Three"].map { EPUBBuilder.Chapter(title: $0, bodyXHTML: body) }
        )
        try? data?.write(to: url)
        return url
    }()

    private func open(
        _ epub: URL, chapter: Int = 1, scroll: Bool, hides: Bool, at locations: Locator.Locations
    ) async throws -> (ReadiumBook, UIWindow) {
        let publication = try await ReadiumPublicationLoader.openEPUB(at: epub)
        try #require(publication.readingOrder.indices.contains(chapter))
        return try await open(epub, scroll: scroll, hides: hides, at: Locator(
            href: publication.readingOrder[chapter].url(), mediaType: .xhtml, locations: locations
        ))
    }

    /// Opens at `locator` in a phone-sized window and waits for the landing to be reported.
    private func open(
        _ epub: URL, in openBook: ReadiumBook? = nil, scroll: Bool, hides: Bool, at locator: Locator,
        rightToLeft: Bool = false
    ) async throws -> (ReadiumBook, UIWindow) {
        let book = openBook ?? ReadiumBook()
        var preferences = ReadiumReaderStyleMapper.preferences(
            style: ReaderTextStyle(), theme: .light, fontFamily: nil,
            readingMode: scroll ? .scroll : .paged, twoPageSpread: false
        )
        if rightToLeft { preferences.readingProgression = .rtl }
        await book.open(
            fileURL: epub, initialLocator: locator,
            config: EPUBNavigatorViewController.Configuration(
                preferences: preferences,
                readiumCSSRSProperties: ReadiumReaderStyleMapper.readingSystemProperties
            ),
            hideTrailingEndNotes: hides
        )
        let navigator = try #require(book.navigator)
        var settled = false
        book.onLocatorSettled = { _ in settled = true }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 768)
        window.rootViewController = navigator
        window.isHidden = false
        for _ in 0 ..< 400 where !(settled && book.hasPresentedFirstPage) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(1))
        return (book, window)
    }

    /// How far into the chapter the page begins, in characters.
    private func pageStart(in book: ReadiumBook) async throws -> Int {
        try #require(await book.wholePageText(within: .seconds(10))).offset
    }

    /// Read Aloud jumps to its place as soon as the book is open. The opening
    /// place must not undo it, at whatever point of the load it comes in.
    @Test(arguments: [0, 1500])
    func aJumpDuringTheLoadIsTheLanding(milliseconds: Int) async throws {
        let places = try await reports(
            scroll: true, locations: Locator.Locations(progression: 0.37)
        ) { navigator, _ in
            try await Task.sleep(for: .milliseconds(milliseconds))
            let opening = try #require(navigator.currentLocation)
            #expect(await navigator.go(to: self.locator(like: opening, at: 0.64)))
            try await Task.sleep(for: .seconds(1))
        }
        let before = places.prefix { ($0.locations.progression ?? 0) < 0.5 }
        if !before.isEmpty { expectPlace(Array(before), at: 0.37, "before the jump") }
        expectPlace(Array(places.dropFirst(before.count)), at: 0.64, "jump after \(milliseconds) ms")
    }

    /// A settings change during the load builds the pages again.
    @Test(arguments: [0, 1500])
    func aReloadDuringTheLoadKeepsThePlace(milliseconds: Int) async throws {
        let places = try await reports(
            scroll: true, locations: Locator.Locations(progression: 0.64)
        ) { navigator, preferences in
            try await Task.sleep(for: .milliseconds(milliseconds))
            var paged = preferences
            paged.scroll = false
            navigator.submitPreferences(paged)
            try await Task.sleep(for: .seconds(2))
        }
        expectPlace(places, at: 0.64, "reload after \(milliseconds) ms")
    }

    /// A relayout around the landing: before it, between it and the page being
    /// ready, and after that, when the reflow hold takes over.
    @Test(arguments: [true, false], [1400, 1600])
    func aBiggerFontAroundTheLandingKeepsThePlace(scroll: Bool, milliseconds: Int) async throws {
        let places = try await reports(
            scroll: scroll, locations: Locator.Locations(progression: 0.64)
        ) { navigator, preferences in
            try await Task.sleep(for: .milliseconds(milliseconds))
            var bigger = preferences
            bigger.fontSize = 1.6
            navigator.submitPreferences(bigger)
            try await Task.sleep(for: .seconds(1))
        }
        expectPlace(places, at: 0.64, "bigger font after \(milliseconds) ms")
    }

    /// The place before the first report is the top of the chapter. Going there
    /// within the 0.3 s a scroll is waited out is still a change.
    @Test(arguments: [true, false])
    func goingToTheStartRightAfterTheLandingIsReported(scroll: Bool) async throws {
        let places = try await reports(
            scroll: scroll, locations: Locator.Locations(progression: 0.64)
        ) { navigator, _ in
            while navigator.viewport == nil { try await Task.sleep(for: .milliseconds(5)) }
            let opening = try #require(navigator.currentLocation)
            _ = await navigator.go(to: self.locator(like: opening, at: 0))
            try await Task.sleep(for: .seconds(1))
        }
        expectPlace(Array(places.prefix(1)), at: 0.64, "opened")
        expectPlace(Array(places.suffix(1)), at: 0, "went to the start")
    }

    @Test func turningBackLandsOnTheEndOfTheChapterBefore() async throws {
        var opened: [Locator] = []
        let places = try await reports(scroll: false, locations: Locator.Locations(progression: 0)) { navigator, _ in
            try await Task.sleep(for: .seconds(4))
            opened = [navigator.currentLocation].compactMap { $0 }
            _ = await navigator.goBackward(options: NavigatorGoOptions())
            try await Task.sleep(for: .seconds(1))
        }
        expectPlace(opened, at: 0, "opened")
        let last = try #require(places.last)
        expectPlace([last], at: 1, chapter: 1, "turned back")
        #expect(!places.contains { $0.href.string.contains("chapter-1") && ($0.locations.progression ?? 0) < 0.9 })
    }

    /// The bar shortens the page, so a paged book lays out again; scroll only ends sooner.
    @Test(arguments: [true, false])
    func readAloudsBarComingAndGoingKeepsThePlace(scroll: Bool) async throws {
        var heights: [CGFloat] = []
        let places = try await reports(
            scroll: scroll, locations: Locator.Locations(progression: 0.64),
            with: { book in
                for _ in 0 ..< 100 where book.currentLocator?.locations.progression ?? 0 < 0.5 {
                    try await Task.sleep(for: .milliseconds(50))
                }
                for shows in [true, false] {
                    book.setShowsSpeechBar(shows) { nil }
                    heights.append(book.speechBarHeight)
                    try await Task.sleep(for: .seconds(1.2))
                }
            }
        )
        #expect(heights == [ReadiumBook.speechBarHeight(safeBottom: 0), 0])
        expectPlace(places, at: 0.64, scroll ? "scroll" : "paged")
    }

    /// Stop, away from the voice, keeps the text that began the page, including the last page.
    @Test func stoppingReadAloudKeepsThePageThroughTheEndOfAChapter() async throws {
        let onPage = """
        (function () {
          const range = document.createRange();
          const nodes = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const texts = [];
          while (nodes.nextNode()) {
            range.selectNodeContents(nodes.currentNode);
            const shows = [...range.getClientRects()].some((rect) =>
              rect.width > 0 && rect.left + rect.width / 2 >= 0 && rect.left + rect.width / 2 < innerWidth);
            if (shows && nodes.currentNode.data.trim()) { texts.push(nodes.currentNode.data.trim()); }
          }
          return texts;
        })();
        """
        _ = try await reports(
            scroll: false,
            epub: Self.shortEPUB,
            locations: Locator.Locations(progression: 0),
            with: { book in
                let navigator = try #require(book.navigator)
                while navigator.viewport == nil { try await Task.sleep(for: .milliseconds(50)) }
                try await Task.sleep(for: .seconds(1))
                let chapter = try #require(book.currentLocator)
                for target in ["p40", "p90", "p125", "p159"] {
                    book.setShowsSpeechBar(true) { nil }
                    try await Task.sleep(for: .milliseconds(600))
                    let place = Locator(
                        href: chapter.href, mediaType: .xhtml, locations: Locator.Locations(fragments: [target])
                    )
                    #expect(await navigator.go(to: place))
                    try await Task.sleep(for: .milliseconds(600))
                    let before = try #require(await navigator.evaluateJavaScript(onPage).get() as? [String])
                    let first = try #require(before.first)
                    book.setShowsSpeechBar(false) { nil }
                    try await Task.sleep(for: .seconds(1))
                    let after = try #require(await navigator.evaluateJavaScript(onPage).get() as? [String])
                    #expect(after.contains(first), "\(target): began at \(first), now \(after.first ?? "") to \(after.last ?? "")")
                }
            }
        )
    }

    /// Readium turns a seek away while another runs: Stop's comes after it.
    @Test func stoppingReadAloudWaitsForASeekUnderWay() async throws {
        _ = try await reports(
            scroll: false, locations: Locator.Locations(progression: 0.64),
            with: { book in
                for _ in 0 ..< 100 where book.currentLocator?.locations.progression ?? 0 < 0.5 {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let page = try #require(book.currentLocator)
                let heard = locator(like: page, at: 0.65), stopped = locator(like: page, at: 0.66)
                var asked: [Locator] = []
                var isSeeking = true
                book.testGoToLocator = { place in
                    asked.append(place)
                    while asked.count == 1, isSeeking { try? await Task.sleep(for: .milliseconds(10)) }
                    return true
                }
                book.setShowsSpeechBar(true) { nil }
                book.goForSpeech(to: heard)
                book.setShowsSpeechBar(false) { stopped }
                try await Task.sleep(for: .milliseconds(700))
                #expect(asked == [heard])
                isSeeking = false
                try await Task.sleep(for: .milliseconds(700))
                #expect(asked == [heard, stopped])
            }
        )
    }

    /// What Read Aloud starts from is what the page shows.
    @Test(arguments: [true, false])
    func thePageTextIsTheTextOnThePage(scroll: Bool) async throws {
        let chapter = (0 ..< 160).map {
            TTSSpeechUnit(text: "Marker\($0)x. The rain kept on over the harbour. ", locator: nil)
        }
        _ = try await reports(
            scroll: scroll, epub: Self.shortEPUB, locations: Locator.Locations(progression: 0.4),
            with: { book in
                for _ in 0 ..< 100 where book.currentLocator?.locations.progression ?? 0 < 0.3 {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try await Task.sleep(for: .seconds(1))
                let page = try #require(await book.pageText())
                let start = try #require(page.start(of: chapter)?.first?.text)
                let shown = try #require(await book.navigator?.evaluateJavaScript("""
                [...document.querySelectorAll('p')].filter((p) => {
                  const rect = p.getClientRects()[0];
                  return rect && rect.left >= 0 && rect.left < innerWidth && rect.top > -rect.height / 2 && rect.top < innerHeight;
                }).map((p) => p.textContent);
                """).get() as? [String])
                #expect(page.href.contains("chapter-2"))
                #expect(shown.prefix(2).contains { $0.contains(start) || start.contains($0) }, "\(start) / \(shown.first ?? "")")
                #expect(shown.count > 5)
            }
        )
    }

    /// A scroll seek leaves its line under the status bar, also where the chapter ends too
    /// soon to bring it all the way up.
    @Test func aLineReadInScrollModeIsBelowTheTop() async throws {
        _ = try await reports(
            scroll: true, height: 800, epub: Self.shortEPUB, locations: Locator.Locations(progression: 0),
            with: { book in
                let navigator = try #require(book.navigator)
                while navigator.viewport == nil { try await Task.sleep(for: .milliseconds(50)) }
                book.updatePageBoxGeometry(
                    size: CGSize(width: 402, height: 800), safeInsets: UIEdgeInsets(top: 62, left: 0, bottom: 0, right: 0)
                )
                try await Task.sleep(for: .seconds(1))
                let chapter = try #require(book.currentLocator)
                let page = try #require(ReadiumBook.allWKWebViews(in: navigator.view).first {
                    navigator.view.bounds.contains($0.convert(CGPoint(x: 100, y: 100), to: navigator.view))
                })
                var tops: [Double] = []
                for index in [60, 60] + Array(145 ..< 160) {
                    book.goForSpeech(to: Locator(
                        href: chapter.href, mediaType: .xhtml,
                        locations: Locator.Locations(otherLocations: ["cssSelector": .string("#p\(index)")]),
                        text: Locator.Text(highlight: "Marker\(index)x. The rain\n kept on over the harbour.")
                    ))
                    // The seek is over when the book says so: Readium has scrolled, and the book has then moved the
                    // line out from under the status bar. The page and its scroll view tell each other only later where
                    // they are, and may both go back for a moment. So this waits until the line stays below the top.
                    let end = ContinuousClock.now + .seconds(20)
                    while book.hasJumpInFlight, ContinuousClock.now < end {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    #expect(!book.hasJumpInFlight)
                    var top = 0.0, turnsInPlace = 0
                    repeat {
                        try await Task.sleep(for: .milliseconds(40))
                        let place = try #require(await navigator.evaluateJavaScript(
                            "[document.querySelector('#p\(index)').getBoundingClientRect().top, window.scrollY]"
                        ).get() as? [Double])
                        // What shows is the scroll view's place. The page's own can differ near the chapter's end.
                        let shown = place[0] + place[1] - page.scrollView.contentOffset.y
                        turnsInPlace = shown > 58 && abs(shown - top) < 1 ? turnsInPlace + 1 : 0
                        top = shown
                    } while turnsInPlace < 5 && ContinuousClock.now < end
                    tops.append(top)
                }
                #expect(tops.allSatisfy { $0 > 58 && $0 < 800 }, "\(tops)")
                #expect(tops[0] < 80 && abs(tops[0] - tops[1]) < 1)
                // The last lines can't come up that far, and stay where they are.
                #expect(tops.contains { $0 > 80 }, "\(tops)")
            }
        )
    }
}
#endif
