#if DEBUG
import Foundation

/// Generated books for the demo library's multi-chapter works (`installFixtureEPUBs`).
extension DebugLaunchRoute {
    /// Words per generated chapter, cycled. Uneven on purpose: the chapter bars draw them.
    static let demoChapterWords = [400, 1_100, 200, 700, 600, 900, 300, 1_300, 500]

    /// A demo work with more posted chapters than `demo_work.epub`'s two gets one generated
    /// chapter per posted chapter. With the shared two-chapter book the measured count never
    /// matched, so every bar fell back to one height. One- and two-chapter works return nil
    /// here. Two chapters without that shared file use `twoChapterDemoEPUB`.
    static func chapteredEPUB(for work: SavedWork) -> Data? {
        let posted = SavedWork.postedChapterCount(from: work.chapters)
        guard posted > 2 else { return nil }
        let words = (0 ..< posted).map { demoChapterWords[$0 % demoChapterWords.count] }
        return try? chapteredEPUB(wordCounts: words)
    }

    /// Last fallback for a two-chapter demo work when `demo_work.epub` is absent.
    /// One chapter stays the 2,048-byte placeholder. Bars stay equal width; the
    /// 400- and 1,100-word chapters are what makes the heights differ.
    static func twoChapterDemoEPUB(for work: SavedWork) -> Data? {
        let posted = SavedWork.postedChapterCount(from: work.chapters)
        guard posted == 2 else { return nil }
        let words = (0 ..< posted).map { demoChapterWords[$0 % demoChapterWords.count] }
        return try? chapteredEPUB(wordCounts: words)
    }

    /// Generated text only, in the same EPUB 2 shape as `chapterEndNoteEPUB()`.
    static func chapteredEPUB(wordCounts: [Int]) throws -> Data {
        let filler = "The lanterns glowed along the path while two friends walked slowly toward the old greenhouse"
            .split(separator: " ")
        guard !wordCounts.isEmpty else { throw MiniZipError.malformedArchive }
        let numbers = Array(1 ... wordCounts.count)
        func manifestItem(_ number: Int) -> String {
            "<item id=\"c\(number)\" href=\"ch\(number).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }
        func navPoint(_ number: Int) -> String {
            "<navPoint id=\"n\(number)\" playOrder=\"\(number)\"><navLabel><text>Chapter \(number)</text></navLabel>"
                + "<content src=\"ch\(number).xhtml\"/></navPoint>"
        }
        func chapter(_ number: Int, words: Int) -> Data {
            let paragraphs = stride(from: 0, to: words, by: 60).map { start in
                let text = (start ..< min(words, start + 60)).map { filler[$0 % filler.count] }
                return "<p>" + text.joined(separator: " ") + ".</p>"
            }
            return Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
            <head><title>Chapter \(number)</title></head>
            <body>
              <h2>Chapter \(number)</h2>
              \(paragraphs.joined(separator: "\n  "))
            </body>
            </html>
            """.utf8)
        }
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
            <dc:identifier id="id">demo-chapters-\(wordCounts.count)</dc:identifier>
            <dc:title>Demo</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            \(numbers.map { manifestItem($0) }.joined(separator: "\n    "))
          </manifest>
          <spine toc="ncx">
            \(numbers.map { "<itemref idref=\"c\($0)\"/>" }.joined(separator: "\n    "))
          </spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            \(numbers.map { navPoint($0) }.joined(separator: "\n    "))
          </navMap>
        </ncx>
        """
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/toc.ncx", Data(ncx.utf8)),
        ]
        for (number, words) in zip(numbers, wordCounts) {
            entries.append((name: "OEBPS/ch\(number).xhtml", data: chapter(number, words: words)))
        }
        return try MiniZip.archiveData(entries)
    }

    /// `shot:readerend` opens on the last page of the book this work actually has.
    /// A generated book has one chapter per posted chapter, so a hardcoded `ch2.xhtml`
    /// lands on chapter 2 of a 30-chapter work. A two-chapter book still ends on `ch2`.
    struct ReaderEndSeed: Equatable {
        var spineIndex: Int
        var locator: String
    }

    static func readerEndSeed(for work: SavedWork) -> ReaderEndSeed {
        let chapter = max(work.postedChapterCount, 1)
        let href = "ch\(chapter).xhtml"
        return ReaderEndSeed(
            spineIndex: chapter - 1,
            locator: #"{"href":"\#(href)","locations":{"progression":1.0,"totalProgression":1.0}}"#
        )
    }

    /// Loads `demo_work.epub` from `-KudosFixtureDir` when configured.
    static func sharedFixtureEPUB(defaults: UserDefaults = .standard) -> Data? {
        defaults.string(forKey: "KudosFixtureDir")
            .map { URL(fileURLWithPath: $0).appendingPathComponent("demo_work.epub") }
            .flatMap { try? Data(contentsOf: $0) }
    }

    /// A file this installer may replace. The placeholder is 2,048 zero bytes.
    /// Generated books and the end-note shot store their identifiers uncompressed,
    /// so those bytes are visible without unzipping. The shared fixture (`demo_work.epub`)
    /// matches `shared` directly or carries `urn:uuid:kudos-demo-work` in its compressed
    /// OPF, so simulators previously seeded with `-KudosFixtureDir` upgrade cleanly.
    /// A downloaded EPUB has none of these, and anything over a megabyte is skipped.
    static func isDemoOwnedEPUB(at url: URL, shared: Data? = nil) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 1_000_000,
              let data = try? Data(contentsOf: url) else { return false }
        if data == Data(repeating: 0, count: 2_048) { return true }
        if let shared, data == shared { return true }
        if data.range(of: Data("demo-chapters-".utf8)) != nil { return true }
        if data.range(of: Data("chapter-end-note-shot".utf8)) != nil { return true }
        if let zip = try? MiniZip(data: data),
           let opf = zip.data(named: "OEBPS/content.opf"),
           opf.range(of: Data("urn:uuid:kudos-demo-work".utf8)) != nil {
            return true
        }
        return false
    }

    /// Works whose file on disk is one this installer wrote. Home's debug route
    /// passes this list, not the whole library.
    static func demoOwnedWorks(_ works: [SavedWork], defaults: UserDefaults = .standard) -> [SavedWork] {
        let shared = sharedFixtureEPUB(defaults: defaults)
        return works.filter { isDemoOwnedEPUB(at: $0.fileURL, shared: shared) }
    }
}
#endif
