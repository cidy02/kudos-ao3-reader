import Foundation
import Testing
#if os(iOS)
import ReadiumNavigator
import ReadiumShared
#endif
@testable import Kudos

@MainActor
struct ReaderChapterEndHTMLTests {
    private final class FixtureBundleAnchor {}

    private func loadFixture(_ name: String) throws -> String {
        if let url = Bundle(for: FixtureBundleAnchor.self).url(
            forResource: name, withExtension: "xhtml"
        ) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/\(name).xhtml")
        return try String(contentsOf: fallback, encoding: .utf8)
    }

    #if os(iOS)
    @Test func originalChapterReachesTheNavigatorAndSuppliesTheNativeNote() async throws {
        let first = try loadFixture("epub_chapter_with_endnotes")
        let last = try loadFixture("epub_chapter_no_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: first, ch2XHTML: last)
        defer { try? FileManager.default.removeItem(at: file) }

        let publication = try await ReadiumPublicationLoader.openEPUB(at: file)
        try #require(publication.readingOrder.count == 4)
        let chapter = try #require(publication.get(publication.readingOrder[1]))
        let source = try await chapter.read().asString().get()
        #expect(source == first)
        let note = try #require(await ReadiumPublicationLoader.endNote(in: publication, spineIndex: 1))
        #expect(note.contains("Thank you & watch out for <spoilers>"))
        #expect(await ReadiumPublicationLoader.endNote(in: publication, spineIndex: 2) == nil)
        let search = try await publication.search(query: "Give Kudos").get()
        let batch = try await search.next().get()
        #expect(batch == nil)
    }

    /// The page hides the trailing end note only while the card is on, and only on a
    /// chapter that gets a chapter card. Deleting `servedChapterXHTML`'s hide rule
    /// (`ReaderChapterEndFacts.swift` injectingHideStyle) or the loader's call to it
    /// (`ReadiumPublicationLoader.swift` mapAsString) makes this fail.
    @Test func trailingEndNoteIsHiddenOnTheServedChapterOnlyWhileTheCardIsOn() async throws {
        let withNote = try loadFixture("epub_chapter_with_endnotes")
        let withoutNote = try loadFixture("epub_chapter_no_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: withNote, ch2XHTML: withoutNote)
        defer { try? FileManager.default.removeItem(at: file) }

        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        let served = try await resourceString(hidden, spineIndex: 1)
        #expect(served.contains(ReaderChapterEndFacts.ao3EndNoteHideRule))
        #expect(!served.contains(ReaderChapterEndFacts.convertedTrailingEndNoteHideRule))
        #expect(served.contains("Thank you &amp; watch out for &lt;spoilers&gt;"))
        #expect(served.contains("See the end of the chapter for"))
        let note = try #require(await ReadiumPublicationLoader.endNote(in: hidden, spineIndex: 1))
        #expect(note.contains("Thank you & watch out for <spoilers>"))

        // Opening note, and a last chapter: the card does not repeat them, so they stay.
        let opening = try await resourceString(hidden, spineIndex: 2)
        #expect(opening == withoutNote)
        #expect(opening.contains("Opening note only — must never appear as an end note."))
        #expect(!opening.contains("kudos-hide-trailing-endnote"))
        let preface = try await resourceString(hidden, spineIndex: 0)
        #expect(!preface.contains("kudos-hide-trailing-endnote"))

        let shown = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: false)
        #expect(try await resourceString(shown, spineIndex: 1) == withNote)

        let hiddenPositions = try await hidden.positionsByReadingOrder().get().map(\.count)
        let shownPositions = try await shown.positionsByReadingOrder().get().map(\.count)
        #expect(hiddenPositions == shownPositions)
        #expect(!hiddenPositions.isEmpty)
    }

    /// The last story chapter keeps its end note on the page: there is no next chapter
    /// and no chapter card to show it.
    @Test func lastStoryChapterKeepsItsEndNoteOnThePage() async throws {
        let withNote = try loadFixture("epub_chapter_with_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: withNote, ch2XHTML: withNote)
        defer { try? FileManager.default.removeItem(at: file) }
        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        #expect(try await resourceString(hidden, spineIndex: 1).contains(ReaderChapterEndFacts.ao3EndNoteHideRule))
        #expect(try await resourceString(hidden, spineIndex: 2) == withNote)
    }

    /// A converted trailing aside is hidden only when the card is on. A leading aside
    /// is the opening note and is never the hide target.
    @Test func convertedTrailingAsideIsHiddenOnlyWhenTheCardIsOn() async throws {
        let trailing = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
        <aside class="author-note"><p>Opening note stays visible.</p></aside>
        <p>Story prose.</p>
        <aside class="author-note"><p>Closing note &lt;moves&gt; into card.</p></aside>
        </body></html>
        """
        let following = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 2</title></head><body><p>Next.</p></body></html>
        """
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: trailing, ch2XHTML: following)
        defer { try? FileManager.default.removeItem(at: file) }

        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        let served = try await resourceString(hidden, spineIndex: 1)
        #expect(served.contains(ReaderChapterEndFacts.convertedTrailingEndNoteHideRule))
        #expect(!served.contains("[id^=\"endnotes\"]"))
        #expect(served.contains("Opening note stays visible."))
        #expect(served.contains("Closing note &lt;moves&gt; into card."))
        let note = try #require(await ReadiumPublicationLoader.endNote(in: hidden, spineIndex: 1))
        #expect(note.contains("Closing note <moves> into card."))

        let shown = try await ReadiumPublicationLoader.openEPUB(at: file)
        #expect(try await resourceString(shown, spineIndex: 1) == trailing)

        let leadingOnly = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
        <aside class="author-note"><p>Opening note only.</p></aside>
        <p>Story prose.</p>
        </body></html>
        """
        let leadingFile = try makeTwoChapterFixtureEPUB(ch1XHTML: leadingOnly, ch2XHTML: following)
        defer { try? FileManager.default.removeItem(at: leadingFile) }
        let leading = try await ReadiumPublicationLoader.openEPUB(at: leadingFile, hideTrailingEndNotes: true)
        let leadingServed = try await resourceString(leading, spineIndex: 1)
        #expect(leadingServed == leadingOnly)
        #expect(!leadingServed.contains("aside.author-note:last-of-type"))
        #expect(leadingServed.contains("Opening note only."))
    }

    /// A position saved mid-chapter, and one saved at a chapter end (`1 - 1e-6`, the
    /// old card's stored end), keep progression, position and totalProgression.
    /// Deleting `ReadiumReaderPersistence.locatorForRestore` (the call in
    /// `ReadiumReaderView.openBook`) makes this fail.
    @Test func savedReadingPositionRestoresWithoutScaling() throws {
        let mid = """
        {"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.42,"position":7,"totalProgression":0.18}}
        """
        let restoredMid = try #require(ReadiumReaderPersistence.locatorForRestore(persistenceString: mid))
        #expect(restoredMid.locations.progression == 0.42)
        #expect(restoredMid.locations.position == 7)
        #expect(restoredMid.locations.totalProgression == 0.18)

        let endProgression = 1 - 1e-6
        let end = """
        {"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":\(endProgression),"position":10,"totalProgression":0.5}}
        """
        let parsed = try #require(Locator(persistenceString: end))
        let restoredEnd = try #require(ReadiumReaderPersistence.locatorForRestore(persistenceString: end))
        #expect(restoredEnd.locations.progression == parsed.locations.progression)
        #expect(restoredEnd.locations.position == 10)
        #expect(restoredEnd.locations.totalProgression == 0.5)
        #expect((restoredEnd.locations.progression ?? 0) < 1)
        #expect((restoredEnd.locations.progression ?? 0) > 0.999998)
    }

    private func resourceString(_ publication: Publication, spineIndex: Int) async throws -> String {
        let link = try #require(publication.readingOrder.indices.contains(spineIndex)
            ? publication.readingOrder[spineIndex] : nil)
        let resource = try #require(publication.get(link))
        return try await resource.read().asString().get()
    }

    private func makeTwoChapterFixtureEPUB(ch1XHTML: String, ch2XHTML: String) throws -> URL {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">chapter-end-fixture</dc:identifier>
            <dc:title>Tide Table</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="pre" href="preface.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
            <item id="aft" href="afterword.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="pre"/>
            <itemref idref="c1"/>
            <itemref idref="c2"/>
            <itemref idref="aft"/>
          </spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="n1" playOrder="1">
              <navLabel><text>Preface</text></navLabel>
              <content src="preface.xhtml"/>
            </navPoint>
            <navPoint id="n2" playOrder="2">
              <navLabel><text>Low Water</text></navLabel>
              <content src="ch1.xhtml"/>
            </navPoint>
            <navPoint id="n3" playOrder="3">
              <navLabel><text>The Tide Table</text></navLabel>
              <content src="ch2.xhtml"/>
            </navPoint>
            <navPoint id="n4" playOrder="4">
              <navLabel><text>Afterword</text></navLabel>
              <content src="afterword.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        let preface = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Preface</title></head><body><p>Summary.</p></body>
        </html>
        """
        let afterword = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Afterword</title></head><body><p>End.</p></body>
        </html>
        """
        let data = try MiniZip.archiveData([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/toc.ncx", Data(ncx.utf8)),
            ("OEBPS/preface.xhtml", Data(preface.utf8)),
            ("OEBPS/ch1.xhtml", Data(ch1XHTML.utf8)),
            ("OEBPS/ch2.xhtml", Data(ch2XHTML.utf8)),
            ("OEBPS/afterword.xhtml", Data(afterword.utf8)),
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChapterEndFixture-\(UUID().uuidString)")
            .appendingPathExtension("epub")
        try data.write(to: url)
        return url
    }
    #endif
}
