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
