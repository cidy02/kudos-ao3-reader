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

    private static let epub: URL = {
        let body = (0 ..< paragraphs).map { index in
            "<p id=\"p\(index)\">Marker\(index)x. " + String(repeating: "The rain kept on over the harbour. ", count: 12) + "</p>"
        }.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opening-place-\(UUID().uuidString).epub")
        let data = try? EPUBBuilder.archive(
            metadata: EPUBBuilder.Metadata(title: "Opening place"),
            chapters: ["One", "Two", "Three"].map { EPUBBuilder.Chapter(title: $0, bodyXHTML: body) }
        )
        try? data?.write(to: url)
        return url
    }()

    /// Opens the second chapter at `locations`, does `then`, and returns every
    /// place reported until the reports have been quiet for a second.
    private func reports(
        scroll: Bool,
        twoPages: Bool = false,
        text: Locator.Text = Locator.Text(),
        locations: Locator.Locations,
        with: ((ReadiumBook) async throws -> Void)? = nil,
        then: ((EPUBNavigatorViewController, EPUBPreferences) async throws -> Void)? = nil
    ) async throws -> [Locator] {
        let publication = try await ReadiumPublicationLoader.openEPUB(at: Self.epub, chapterEnd: nil)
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
            fileURL: Self.epub,
            initialLocator: locator,
            config: EPUBNavigatorViewController.Configuration(
                preferences: preferences,
                readiumCSSRSProperties: ReadiumReaderStyleMapper.readingSystemProperties
            )
        )
        let navigator = try #require(book.navigator)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: twoPages ? 1024 : 402, height: 768)
        window.rootViewController = navigator
        window.isHidden = false
        defer { window.isHidden = true }

        try await then?(navigator, preferences)
        try await with?(book)

        let end = ContinuousClock.now + .seconds(20)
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
}
#endif
