import Foundation
import Testing

#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
@testable import Kudos

/// An HTML copy in the real navigator and web view, as `ReaderOpeningPlaceTests` does for
/// an EPUB: its page policy must not stop the reader's own scripts and styles, and must
/// stop everything else.
@MainActor
@Suite(.serialized)
struct HTMLCopyReaderTests {
    private static let paragraphs = 300

    private static func chapter(_ number: Int) -> String {
        (0 ..< paragraphs).map { index in
            "<p>Marker\(number)x\(index)x. " + String(repeating: "The rain kept on over the harbour. ", count: 8) + "</p>"
        }.joined(separator: "\n")
    }

    private func longBook() throws -> AO3HTMLBook {
        try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(
            chapters: (1 ... 3).map { (title: "Chapter \($0)", text: Self.chapter($0)) }
        ))
    }

    private func open(
        _ html: AO3HTMLBook, in book: ReadiumBook, at locator: Locator?, scroll: Bool = false,
        beforePublication: @escaping () -> Void = {}
    ) async {
        await book.open(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("copy.html"),
            initialLocator: locator,
            config: EPUBNavigatorViewController.Configuration(
                preferences: ReadiumReaderStyleMapper.preferences(
                    style: ReaderTextStyle(), theme: .light, fontFamily: nil,
                    readingMode: scroll ? .scroll : .paged, twoPageSpread: false
                ),
                readiumCSSRSProperties: ReadiumReaderStyleMapper.readingSystemProperties
            ),
            makePublication: {
                beforePublication()
                return ReadiumHTMLPublication.make(html, title: "Two Nights", language: "en")
            }
        )
    }

    private func show(_ navigator: UIViewController) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 768)
        window.rootViewController = navigator
        window.isHidden = false
        return window
    }

    private func locator(_ href: String, _ progression: Double, quote: String? = nil) throws -> Locator {
        try Locator(
            href: #require(AnyURL(string: href)), mediaType: .html,
            locations: Locator.Locations(progression: progression), text: Locator.Text(highlight: quote)
        )
    }

    /// Until `done`, or for twenty seconds.
    private func wait(until done: () async throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while try await !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Every place reported until the reports have been quiet for a second.
    private func reports(at place: Locator, scroll: Bool) async throws -> [Locator] {
        let book = ReadiumBook()
        var places: [Locator] = []
        book.onLocatorSettled = { places.append($0) }
        try await open(longBook(), in: book, at: place, scroll: scroll)
        let window = show(try #require(book.navigator))
        defer { window.isHidden = true }
        var count = 0
        var quiet = ContinuousClock.now
        try await wait {
            if places.count != count { (count, quiet) = (places.count, .now) }
            return count > 0 && ContinuousClock.now - quiet > .seconds(1)
        }
        return places
    }

    @Test(arguments: [true, false], [0, 0.64, 1.0])
    func itOpensAtItsPlace(scroll: Bool, progression: Double) async throws {
        let places = try await reports(at: locator("kudos-html-chapter-2.html", progression), scroll: scroll)
        #expect(!places.isEmpty)
        for place in places {
            #expect(place.href.string.hasSuffix("kudos-html-chapter-2.html"))
            #expect(abs((place.locations.progression ?? -1) - progression) < 0.03)
            #expect(ReaderCopy(locatorString: try #require(place.persistenceString)) == .html)
        }
    }

    /// As a highlight or a search result does. The quote's own progression is wrong on purpose.
    @Test func itFindsAQuote() async throws {
        let places = try await reports(
            at: locator("kudos-html-chapter-2.html", 0.1, quote: "Marker2x200x"), scroll: false
        )
        #expect(!places.isEmpty)
        for place in places {
            #expect(abs((place.locations.progression ?? -1) - 200 / Double(Self.paragraphs)) < 0.03)
        }
    }

    @Test func itShowsASavedPictureAndAsksNoSiteForAnything() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("work.html")
        let raw = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en"><head><title>A</title></head><body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p>P</p></div>
        <div id="chapters" class="userstuff"><h2 class="toc-heading">One</h2><div class="userstuff">
        <p>Start.</p><p><img src="https://pictures.example.com/map.png" alt="A map" /></p>
        <p><img src="https://pictures.example.com/gone.png" alt="A door" /></p></div></div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p>B</p></div></body></html>
        """
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: Data(raw.utf8), destinationURL: url, updatedAt: 1, savesPictures: true
        )
        let picture = try #require(AO3HTMLPictures.wanted(besideCopy: url).first)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        try AO3HTMLPictures.save(png, as: picture.name, besideCopy: url)

        let book = ReadiumBook()
        try await open(AO3HTMLBook(contentsOf: url), in: book, at: locator("kudos-html-chapter-1.html", 0))
        let navigator = try #require(book.navigator)
        let window = show(navigator)
        defer { window.isHidden = true }

        func ask(_ script: String) async -> String { ((try? await navigator.evaluateJavaScript(script).get()) as? String) ?? "" }
        // Its own size, in points or pixels: drawn, not only named in the page.
        try await wait { await ask("String(document.images.length && document.images[0].naturalWidth > 0)") == "true" }
        #expect(await ask("String(document.images.length)") == "1")
        #expect(await ask("String(document.images[0].naturalWidth / document.images[0].naturalHeight)") == "2")
        #expect(await ask("document.querySelector('.kudos-missing-image').textContent") == "A door")

        // What the page's policy is for: something that got into the page anyway.
        _ = await navigator.evaluateJavaScript("""
        window.kudosBlocked = [];
        document.addEventListener('securitypolicyviolation', (e) => window.kudosBlocked.push(e.effectiveDirective));
        const image = new Image(); image.src = 'https://pictures.example.com/x.png'; document.body.append(image);
        const script = document.createElement('script'); script.textContent = 'window.kudosRan = true';
        document.body.append(script); 0
        """)
        try await wait { await ask("String(window.kudosBlocked.length)") == "2" }
        #expect(await ask("window.kudosBlocked.map((d) => d.split('-').slice(0, 2).join('-')).sort().join()")
            == "img-src,script-src")
        #expect(await ask("String(window.kudosRan === true)") == "false")
    }

    /// Readium writes a link's place into a line of script as it is. A synced place and an
    /// EPUB's own links reach it without this app having written them.
    @Test func aPlaceThatIsScriptNeverRuns() async throws {
        let name = "x');document.title='owned';//"
        let locator = try locator("kudos-html-chapter-2.html", 0.5).copy(locations: { $0.fragments = [name] })
        let book = ReadiumBook()
        await open(try longBook(), in: book, at: locator)
        let navigator = try #require(book.navigator)
        let window = show(navigator)
        defer { window.isHidden = true }
        try await wait { book.settledLocationCount > 0 }
        func title() async -> String { ((try? await navigator.evaluateJavaScript("document.title").get()) as? String) ?? "" }
        #expect(await title() == "Chapter 2")

        let link = ReadiumShared.Link(href: "kudos-html-chapter-2.html#x');document.title='owned';//", mediaType: .html)
        #expect(!book.navigator(navigator, shouldNavigateToLink: link))
        book.go(to: link)
        book.go(to: locator)
        try await Task.sleep(for: .seconds(1))
        #expect(await title() == "Chapter 2")

        #expect(link.withSafeAnchor.href == "kudos-html-chapter-2.html")
        #expect(locator.withSafeAnchors.locations.fragments.isEmpty)
        #expect(locator.withSafeAnchors.locations.progression == 0.5)
        let plain = ReadiumShared.Link(href: "kudos-html-chapter-2.html#fn:1", mediaType: .html)
        #expect(plain.withSafeAnchor == plain)
        #expect(book.navigator(navigator, shouldNavigateToLink: plain))
    }

    /// Changing a setting opens the copy again. When that is called off, the page that was
    /// there comes back and its places are still kept.
    @Test func aReopenThatIsCalledOffStillReportsPlaces() async throws {
        let html = try longBook()
        let book = ReadiumBook()
        await open(html, in: book, at: try locator("kudos-html-chapter-2.html", 0.2))
        let navigator = try #require(book.navigator)
        let window = show(navigator)
        defer { window.isHidden = true }
        try await wait { book.settledLocationCount > 0 }

        await Task {
            await open(html, in: book, at: nil, beforePublication: { withUnsafeCurrentTask { $0?.cancel() } })
        }.value
        #expect(book.navigator === navigator)
        #expect(book.publication != nil)

        var places: [Locator] = []
        book.onLocatorChange = { places.append($0) }
        #expect(await navigator.go(to: try locator("kudos-html-chapter-3.html", 0.5)))
        try await wait { places.contains { $0.href.string.hasSuffix("kudos-html-chapter-3.html") } }
        let last = try #require(places.last)
        #expect(last.href.string.hasSuffix("kudos-html-chapter-3.html"))
        #expect(abs((last.locations.progression ?? -1) - 0.5) < 0.03)
    }
}
#endif
