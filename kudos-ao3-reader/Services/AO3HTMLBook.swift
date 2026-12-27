import Foundation
import SwiftSoup

/// A saved HTML download as the pages of a book: the preface, one page per posted
/// chapter, and the afterword, in the order AO3 wrote them. `ReadiumHTMLPublication`
/// hands these pages to the reader (`docs/html-library/DESIGN.md`, "Reader").
///
/// Nothing is converted or written. The file on disk stays the sanitiser's own output,
/// and a page is a slice of it, wrapped in a head of ours, made when it is asked for. Its
/// pictures are the files in the folder beside it (`AO3HTMLPictures`).
nonisolated struct AO3HTMLBook: Sendable {
    enum PageKind: Equatable, Sendable {
        case preface
        /// 1-based, in the order the file posts them.
        case chapter(Int)
        case afterword

        var chapterNumber: Int? {
            if case let .chapter(number) = self { number } else { nil }
        }
    }

    struct Page: Equatable, Sendable {
        let kind: PageKind
        /// Flat and unique, and the same for the same chapter number every time, so a
        /// stored place still names its page after a re-download adds chapters.
        let href: String
        let title: String
        /// The parts of the file this page shows, in order.
        fileprivate let ranges: [Range<Int>]
    }

    enum LoadError: LocalizedError, Equatable {
        case unreadable
        case noText

        var errorDescription: String? {
            switch self {
            case .unreadable: "This saved copy couldn't be read."
            case .noText: "This saved copy has no text to show."
            }
        }
    }

    let pages: [Page]
    private let data: Data
    /// Which pages hold an element with this id or name, so a link to a note on another page
    /// can name that page.
    private let anchorPages: [String: [Int]]
    /// The ids on each page. An author's footnote has only a name (AO3 strips ids), and is
    /// given its name as an id too, unless something on the page has that id.
    private let ids: [Set<String>]
    /// The saved file, whose pictures are kept beside it. Nil for a book from data alone.
    private let copy: URL?

    /// Reads a saved copy. Call it off the main actor: a long work is several megabytes.
    init(contentsOf url: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LoadError.unreadable
        }
        try self.init(data: data, copy: url)
    }

    init(data: Data, copy: URL? = nil) throws {
        guard !data.isEmpty, data.count <= AO3HTMLDownloadSanitizer.maxDocumentBytes else {
            throw LoadError.unreadable
        }
        let bytes = Array(data)
        guard let layout = try? AO3HTMLDownloadRegionScanner.scanDocument(bytes),
              Self.isSanitised(bytes, layout: layout) else { throw LoadError.unreadable }
        try Task.checkCancellation()
        let pages = Self.pages(of: bytes, layout: layout)
        guard pages.contains(where: { $0.kind.chapterNumber != nil }) else { throw LoadError.noText }
        self.pages = pages
        // Ranges count from 0; a slice handed in may not.
        self.data = data.startIndex == 0 ? data : Data(data)
        (anchorPages, ids) = Self.anchors(in: bytes, pages: pages)
        self.copy = copy
    }

    var chapterCount: Int { chapterTitles.count }

    /// The story chapters' titles: chapter N is at N - 1.
    var chapterTitles: [String] { pages.filter { $0.kind.chapterNumber != nil }.map(\.title) }

    /// The pages as the reader lists them.
    var sections: [ReaderSection] {
        ReaderSectionBuilder.build(
            tocEntries: pages.enumerated().map { .init(title: $1.title, spineIndex: $0) },
            spineHrefs: pages.map(\.href)
        )
    }

    static func href(ofChapter number: Int) -> String { "\(ReaderCopy.htmlPagePrefix)chapter-\(number).html" }

    /// Where `chapter` (its number on AO3) is among the pages.
    func pageIndex(ofChapter chapter: Int) -> Int? {
        pages.firstIndex { $0.kind.chapterNumber == chapter }
    }

    func pageIndex(ofHref href: String) -> Int? {
        let key = ReaderSectionBuilder.hrefKey(href)
        return pages.firstIndex { $0.href == key }
    }

    // MARK: Pages

    private static func pages(of bytes: [UInt8], layout: AO3HTMLDownloadDocumentLayout) -> [Page] {
        var pages: [Page] = []
        func add(_ kind: PageKind, href: String, title: String, ranges: [Range<Int>]) {
            pages.append(Page(kind: kind, href: href, title: title, ranges: ranges))
        }

        // The hidden heading ("Preface", "Afterword") is a hint for AO3's own EPUB
        // conversion. The Contents list names the page, and Read Aloud would speak it.
        let preface = removing(hiddenHeading(in: bytes, range: layout.prefaceRange), from: layout.prefaceRange)
        if preface.contains(where: { hasText(bytes, in: $0) }) {
            add(.preface, href: "\(ReaderCopy.htmlPagePrefix)preface.html", title: "Preface", ranges: preface)
        }

        var number = 0
        var title = ""
        var ranges: [Range<Int>] = []
        func finishChapter() {
            guard number > 0 else { return }
            add(.chapter(number), href: href(ofChapter: number), title: title, ranges: ranges)
        }
        for region in layout.chapterRegions {
            switch region {
            case let .postedChapter(header, body):
                finishChapter()
                number += 1
                title = chapterTitle(in: bytes, header: header.range, number: number)
                // Anything loose before the first chapter stays with it.
                ranges = (number == 1 ? ranges : []) + [header.range, body.range]
            case let .singleChapter(heading, body):
                finishChapter()
                number += 1
                title = chapterTitle(in: bytes, header: heading.range, number: number)
                // A one-chapter work's heading is its title, hidden on AO3's page too.
                ranges = (number == 1 ? ranges : []) + [body.range]
            case let .auxiliary(child):
                // End notes belong to the chapter before them.
                ranges.append(child.range)
            }
        }
        finishChapter()

        let afterword = removing(hiddenHeading(in: bytes, range: layout.afterwordRange), from: layout.afterwordRange)
        if afterword.contains(where: { hasText(bytes, in: $0) }) {
            add(
                .afterword, href: "\(ReaderCopy.htmlPagePrefix)afterword.html", title: "Afterword", ranges: afterword
            )
        }
        return pages
    }

    /// The chapter's own heading, as an EPUB's contents lists it. A title the reader
    /// would take for front or back matter ("Afterword" is a fine name for a chapter)
    /// gets its number instead, so it still counts as a chapter.
    private static func chapterTitle(in bytes: [UInt8], header: Range<Int>, number: Int) -> String {
        var text = ""
        if let heading = firstElement(named: "h2", in: bytes, range: header),
           let body = try? SwiftSoup.parseBodyFragment(String(decoding: bytes[heading], as: UTF8.self)).body() {
            text = ((try? body.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, !["preface", "summary", "afterword"].contains(text.lowercased()) else {
            return text.isEmpty ? "Chapter \(number)" : "Chapter \(number): \(text)"
        }
        return text
    }

    private static func hiddenHeading(in bytes: [UInt8], range: Range<Int>) -> Range<Int>? {
        guard let heading = firstElement(named: "h2", in: bytes, range: range),
              let tag = tags(in: bytes, range: heading).first,
              attribute(classKey, in: bytes, tag: tag).map({ String(decoding: bytes[$0], as: UTF8.self) })
              == "toc-heading"
        else { return nil }
        return heading
    }

    private static func removing(_ hole: Range<Int>?, from range: Range<Int>) -> [Range<Int>] {
        guard let hole else { return [range] }
        return [range.lowerBound..<hole.lowerBound, hole.upperBound..<range.upperBound].filter { !$0.isEmpty }
    }

    // MARK: Serving

    /// A page's own bytes in the file, without our head or stylesheet: what its length
    /// is measured by.
    func text(at index: Int) -> Data {
        guard pages.indices.contains(index) else { return Data() }
        return pages[index].ranges.reduce(into: Data()) { $0.append(data[$1.lowerBound..<$1.upperBound]) }
    }

    /// The pictures on a page, in order, there or not.
    func pictureNames(at index: Int) -> [String] {
        let bytes = Array(text(at: index))
        return Self.tags(in: bytes, range: bytes.indices).filter { Self.isPicture(bytes, tag: $0) }.compactMap { tag in
            Self.attribute(Self.srcKey, in: bytes, tag: tag).map { String(decoding: bytes[$0], as: UTF8.self) }
        }
    }

    /// The file of a picture this book shows, once it is there.
    func picture(named name: String) -> URL? {
        guard let copy, AO3HTMLPictures.isName(name) else { return nil }
        let file = AO3HTMLPictures.folder(besideCopy: copy).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// One page as a whole HTML document. The content security policy lets the page use
    /// the reader's own styles and fonts, the book's saved pictures and nothing else: no
    /// script, no network, whatever the file on disk says. The reader's scripts are injected
    /// by the app, which a page's policy doesn't govern.
    func html(at index: Int, language: String? = nil) -> Data {
        guard pages.indices.contains(index) else { return Data() }
        let page = pages[index]
        let langAttributes = language.map(Self.escaped).map { " lang=\"\($0)\" xml:lang=\"\($0)\"" } ?? ""
        var output = Data()
        output.reserveCapacity(page.ranges.reduce(2_048) { $0 + $1.count })
        output.append(contentsOf: """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml"\(langAttributes)>
        <head>
        <meta charset="utf-8" />
        <meta http-equiv="Content-Security-Policy" content="\(Self.contentSecurityPolicy)" />
        <title>\(Self.escaped(page.title))</title>
        <style>\(Self.stylesheet)</style>
        </head>
        <body>

        """.utf8)
        var given: Set<String> = []
        for range in page.ranges {
            appendMarkup(range, onPage: index, given: &given, to: &output)
            output.append(0x0A)
        }
        output.append(contentsOf: "</body>\n</html>\n".utf8)
        return output
    }

    static let contentSecurityPolicy =
        "default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'none'; "
        + "style-src readium: 'unsafe-inline'; font-src readium: data:; img-src readium:"

    /// Ours, and only shape: the reader's settings own the type, colours and margins. Words of
    /// ours that stand in for something missing are here and not in the text, which Read Aloud
    /// speaks, Find searches and highlights are found in.
    static let stylesheet = """
    h1, h2, .byline { text-align: center; }
    h1 { font-size: 1.5em; }
    h2 { font-size: 1.25em; }
    dt { font-weight: 600; }
    dd { margin: 0 0 0.6em 1.2em; }
    .meta > p { font-weight: 600; margin-bottom: 0.3em; }
    blockquote.userstuff { margin: 0 0 1em 1.2em; }
    pre { white-space: pre-wrap; }
    table { max-width: 100%; }
    .\(AO3HTMLDownloadSanitizer.missingImageClass), .\(AO3HTMLDownloadSanitizer.missingMediaClass) {
      font-style: italic; opacity: 0.75;
    }
    .\(AO3HTMLDownloadSanitizer.missingImageClass)::before { content: "Image: "; }
    .\(AO3HTMLDownloadSanitizer.missingImageClass):empty::before { content: "Image: not saved, no description"; }
    .\(AO3HTMLDownloadSanitizer.missingMediaClass)::before { content: "Audio or video, on the work's page on AO3"; }
    """

    /// AO3's site-relative links ("/works/1") are written for its own pages, and an
    /// anchor ("#endnotes") for the one long page this file was. Both are pointed at
    /// where they lead now. The reader looks a place up by its id, so an author's named one
    /// gets that. A picture whose file isn't there shows its description. Every other byte is
    /// copied as it is.
    /// `given` are the ids handed out on this page so far.
    private func appendMarkup(
        _ range: Range<Int>, onPage index: Int, given: inout Set<String>, to output: inout Data
    ) {
        let slice = Array(data[range])
        var copied = 0
        for tag in Self.tags(in: slice, range: slice.indices) {
            if Self.isPicture(slice, tag: tag) {
                let name = Self.attribute(Self.srcKey, in: slice, tag: tag).map { slice[$0] } ?? []
                guard picture(named: String(decoding: name, as: UTF8.self)) == nil else { continue }
                output.append(contentsOf: slice[copied..<tag.lowerBound])
                let alt = Self.attribute(Self.altKey, in: slice, tag: tag).map { slice[$0] } ?? []
                output.append(contentsOf: "<span class=\"\(AO3HTMLDownloadSanitizer.missingImageClass)\">".utf8)
                if alt.contains(where: { $0 > 0x20 }) { output.append(contentsOf: alt) }
                output.append(contentsOf: "</span>".utf8)
                copied = tag.upperBound
                continue
            }
            guard Self.isLink(slice, tag: tag) else { continue }
            if let value = Self.attribute(Self.nameKey, in: slice, tag: tag) {
                let name = String(decoding: slice[value], as: UTF8.self)
                if ReaderAnchor.isPlain(name), !Self.isOurs(name), !ids[index].contains(name),
                   given.insert(name).inserted {
                    let start = tag.lowerBound + 2
                    output.append(contentsOf: slice[copied..<start])
                    output.append(contentsOf: " id=\"\(name)\"".utf8)
                    copied = start
                }
            }
            guard let value = Self.attribute(Self.hrefKey, in: slice, tag: tag), let first = slice[value].first
            else { continue }
            let prefix: String
            if first == UInt8(ascii: "/"), slice[value].dropFirst().first != UInt8(ascii: "/") {
                prefix = Self.archiveOrigin
            } else if first == UInt8(ascii: "#") {
                let name = String(decoding: slice[value].dropFirst(), as: UTF8.self)
                guard let name = name.removingPercentEncoding, ReaderAnchor.isPlain(name) else {
                    // Not one the reader will follow (`ReaderAnchor`), so the page doesn't have it.
                    output.append(contentsOf: slice[copied..<value.lowerBound])
                    output.append(contentsOf: "#-".utf8)
                    copied = value.upperBound
                    continue
                }
                guard let holders = anchorPages[name], !holders.contains(index), let target = holders.first
                else { continue }
                prefix = pages[target].href
            } else {
                continue
            }
            output.append(contentsOf: slice[copied..<value.lowerBound])
            output.append(contentsOf: prefix.utf8)
            copied = value.lowerBound
        }
        output.append(contentsOf: slice[copied...])
    }

    /// A name that would pass for something of AO3's or the app's own: an author's anchor may
    /// have it, and a link finds its page, but it doesn't become an id.
    private static func isOurs(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["endnotes", "preface", "chapters", "afterword", "kudos", "readium", "r2-"]
            .contains { name.hasPrefix($0) }
    }

    static let archiveOrigin = "https://archiveofourown.org"

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Every tag the reader would show is one the sanitiser writes, with only the
    /// attributes it writes. Nothing else should be able to change the file; if something
    /// did, it doesn't open.
    private static func isSanitised(_ bytes: [UInt8], layout: AO3HTMLDownloadDocumentLayout) -> Bool {
        guard layout.prefaceRange.lowerBound < layout.afterwordRange.upperBound else { return false }
        return tags(in: bytes, range: layout.prefaceRange.lowerBound..<layout.afterwordRange.upperBound)
            .allSatisfy { AO3HTMLDownloadSanitizer.writes(startTag: bytes[$0]) }
    }

    // MARK: Reading the sanitiser's markup

    // The sanitiser writes `<` and `>` only as markup, and escapes `"` inside an
    // attribute (`appendEscaped`), so a tag runs from `<` to the next `>` and a value
    // from its quote to the next one. That holds for no other HTML, and nothing else is
    // read this way.

    private static let idKey = Array(" id=\"".utf8)
    private static let nameKey = Array(" name=\"".utf8)
    private static let classKey = Array(" class=\"".utf8)
    private static let hrefKey = Array(" href=\"".utf8)
    private static let srcKey = Array(" src=\"".utf8)
    private static let altKey = Array(" alt=\"".utf8)

    private static func anchors(in bytes: [UInt8], pages: [Page]) -> ([String: [Int]], ids: [Set<String>]) {
        var anchors: [String: [Int]] = [:]
        var ids = [Set<String>](repeating: [], count: pages.count)
        for (index, page) in pages.enumerated() {
            for range in page.ranges {
                for tag in tags(in: bytes, range: range) {
                    for key in [idKey, nameKey] {
                        guard let value = attribute(key, in: bytes, tag: tag) else { continue }
                        let anchor = String(decoding: bytes[value], as: UTF8.self)
                        if key == idKey { ids[index].insert(anchor) }
                        if anchors[anchor]?.last != index { anchors[anchor, default: []].append(index) }
                    }
                }
            }
        }
        return (anchors, ids)
    }

    /// Start tags, each from its `<` to past its `>`.
    private static func tags(in bytes: [UInt8], range: Range<Int>) -> [Range<Int>] {
        var tags: [Range<Int>] = []
        bytes.withUnsafeBufferPointer { buffer in
            var cursor = range.lowerBound
            while cursor < range.upperBound {
                guard buffer[cursor] == UInt8(ascii: "<") else {
                    cursor += 1
                    continue
                }
                let start = cursor
                while cursor < range.upperBound, buffer[cursor] != UInt8(ascii: ">") { cursor += 1 }
                cursor = min(cursor + 1, range.upperBound)
                if start + 1 < cursor, buffer[start + 1] != UInt8(ascii: "/") { tags.append(start..<cursor) }
            }
        }
        return tags
    }

    private static func isLink(_ bytes: [UInt8], tag: Range<Int>) -> Bool {
        tag.count > 3 && bytes[tag.lowerBound + 1] == UInt8(ascii: "a")
            && bytes[tag.lowerBound + 2] == UInt8(ascii: " ")
    }

    private static func isPicture(_ bytes: [UInt8], tag: Range<Int>) -> Bool {
        tag.count > 5 && bytes[tag].starts(with: "<img ".utf8)
    }

    /// The bytes between an attribute's quotes.
    private static func attribute(_ key: [UInt8], in bytes: [UInt8], tag: Range<Int>) -> Range<Int>? {
        guard tag.count > key.count else { return nil }
        var cursor = tag.lowerBound
        var quoted = false
        while cursor + key.count <= tag.upperBound {
            if !quoted, bytes[cursor] == key[0], bytes[cursor..<(cursor + key.count)].elementsEqual(key) {
                let start = cursor + key.count
                guard let end = bytes[start..<tag.upperBound].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
                return start..<end
            }
            if bytes[cursor] == UInt8(ascii: "\"") { quoted.toggle() }
            cursor += 1
        }
        return nil
    }

    /// The first `name` element in `range`, start tag to end tag. For headings, which
    /// can't nest.
    private static func firstElement(named name: String, in bytes: [UInt8], range: Range<Int>) -> Range<Int>? {
        let open = Array("<\(name)".utf8)
        let close = Array("</\(name)>".utf8)
        guard let start = tags(in: bytes, range: range).first(where: { tag in
            guard tag.count > open.count, bytes[tag].starts(with: open) else { return false }
            let next = bytes[tag.lowerBound + open.count]
            return next == UInt8(ascii: ">") || next == UInt8(ascii: " ")
        }) else { return nil }
        var cursor = start.upperBound
        while cursor + close.count <= range.upperBound {
            if bytes[cursor] == close[0], bytes[cursor..<(cursor + close.count)].elementsEqual(close) {
                return start.lowerBound..<(cursor + close.count)
            }
            cursor += 1
        }
        return nil
    }

    /// Something to show: words or a picture.
    private static func hasText(_ bytes: [UInt8], in range: Range<Int>) -> Bool {
        if tags(in: bytes, range: range).contains(where: { isPicture(bytes, tag: $0) }) { return true }
        var inTag = false
        for byte in bytes[range] {
            if byte == UInt8(ascii: "<") {
                inTag = true
            } else if byte == UInt8(ascii: ">") {
                inTag = false
            } else if !inTag, byte > 0x20 {
                return true
            }
        }
        return false
    }
}
