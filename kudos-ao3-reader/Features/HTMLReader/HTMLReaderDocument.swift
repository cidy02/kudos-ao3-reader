import Foundation
import SwiftSoup

/// Turns a stored, sanitised HTML download into plain text blocks for the HTML
/// reader (T-678, PHONE TEST BUILD). Nothing here runs or loads anything: there is no
/// web view, no `NSAttributedString(html:)`, no image or link loading. Elements become
/// styled runs of text, links are only coloured, and anything this does not know is
/// read for its text alone. That holds even if the file on disk were not sanitised.
nonisolated enum HTMLReaderDocument {
    struct Run: Equatable, Sendable {
        var text: String
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var monospace = false
        var link = false
        var superscript = false
        var subscriptText = false
    }

    enum BlockKind: Equatable, Sendable {
        case paragraph
        case heading(Int)
        case preformatted
        case rule
    }

    /// The author's `align`, or `<center>`. Natural follows the text's direction.
    enum Alignment: Equatable, Sendable {
        case natural, left, center, right, justified
    }

    struct Block: Equatable, Sendable {
        var kind: BlockKind
        var indent: Int
        var prefix: String
        var runs: [Run]
        var alignment: Alignment = .natural
        /// The author's `dir`: true for right to left, false for left to right, nil
        /// to let the text's first strong character decide.
        var rightToLeft: Bool? = nil
        /// A later paragraph of a list item: it lines up with the item's text, past
        /// the marker.
        var continuesListItem = false

        var isBlank: Bool {
            kind != .rule && runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    struct Section: Equatable, Sendable {
        var title: String
        var isChapter: Bool
        var blocks: [Block]
    }

    enum LoadError: LocalizedError {
        case unreadable
        case noText

        var errorDescription: String? {
            switch self {
            case .unreadable:
                "This saved copy couldn't be read. Download it again to replace it; your place is kept."
            case .noText:
                "This saved copy has no text to show. Download it again to replace it; your place is kept."
            }
        }
    }

    static func load(_ url: URL) throws -> [Section] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // Bytes that aren't UTF-8 read as replacement characters, as everywhere else
        // this file is decoded; a whole-file String copy just to check costs too much.
        guard data.count <= AO3HTMLDownloadSanitizer.maxDocumentBytes else { throw LoadError.unreadable }
        let sections = try sections(fromBytes: Array(data)).map { splittingLongParagraphs($0) }
        guard sections.contains(where: { $0.blocks.contains { !$0.isBlank } }) else { throw LoadError.noText }
        return sections
    }

    /// A chapter written as one paragraph with line breaks (`<br>`) would be one block
    /// too long for a part, laid out whole on the main thread. Such a paragraph is
    /// split at its line breaks, preferring a blank line, into paragraphs that fit.
    static func splittingLongParagraphs(_ section: Section, limit: Int = partCharacterLimit) -> Section {
        func length(_ block: Block) -> Int {
            block.prefix.utf16.count + block.runs.reduce(0) { $0 + $1.text.utf16.count }
        }
        guard section.blocks.contains(where: { $0.kind == .paragraph && length($0) > limit }) else { return section }
        var section = section
        var blocks: [Block] = []
        for block in section.blocks {
            guard block.kind == .paragraph, length(block) > limit else {
                blocks.append(block)
                continue
            }
            var current = block
            current.runs = []
            var size = block.prefix.utf16.count
            var next = block
            next.prefix = ""
            next.runs = []
            next.continuesListItem = block.continuesListItem || !block.prefix.isEmpty
            for run in block.runs {
                let lines = run.text.components(separatedBy: "\u{2028}")
                for (offset, line) in lines.enumerated() {
                    var text = line
                    if offset > 0 {
                        // A blank line (not just a break that ends a styled run), or the
                        // next line would not fit.
                        let blankLine = line.isEmpty && offset < lines.count - 1
                        if size >= limit / 4, blankLine || size + line.utf16.count + 1 > limit {
                            blocks.append(current)
                            current = next
                            size = 0
                        } else if !current.runs.isEmpty {
                            text = "\u{2028}" + line
                        }
                    }
                    guard !text.isEmpty else { continue }
                    var piece = run
                    piece.text = text
                    current.runs.append(piece)
                    size += text.utf16.count
                }
            }
            if !current.runs.isEmpty { blocks.append(current) }
        }
        section.blocks = blocks
        return section
    }

    /// A long section is shown a part at a time, so one text view never lays out a
    /// whole long one-shot on the main thread. Parts break between blocks; a single
    /// block longer than the limit is a part of its own.
    struct Parts: Equatable, Sendable {
        var ranges: [Range<Int>]
        /// Characters in each part, to turn a place in a part into a place in the
        /// section and back.
        var sizes: [Int]

        var total: Int { max(sizes.reduce(0, +), 1) }

        /// The place in the whole section for a place in one part.
        func sectionFraction(part: Int, fraction: Double) -> Double {
            guard sizes.indices.contains(part) else { return min(max(fraction, 0), 1) }
            let before = sizes[..<part].reduce(0, +)
            let within = Double(sizes[part]) * min(max(fraction, 0), 1)
            return min(max((Double(before) + within) / Double(total), 0), 1)
        }

        /// The part, and the place in it, for a place in the whole section.
        func place(forSectionFraction value: Double) -> (part: Int, fraction: Double) {
            guard sizes.count > 1 else { return (0, min(max(value, 0), 1)) }
            let target = Double(total) * min(max(value, 0), 1)
            var before = 0.0
            for (part, size) in sizes.enumerated() {
                let end = before + Double(size)
                if target < end || part == sizes.count - 1 {
                    return (part, size > 0 ? min(max((target - before) / Double(size), 0), 1) : 0)
                }
                before = end
            }
            return (0, 0)
        }
    }

    static let partCharacterLimit = 24_000

    static func parts(of section: Section, limit: Int = partCharacterLimit) -> Parts {
        var ranges: [Range<Int>] = []
        var sizes: [Int] = []
        var start = 0
        var size = 0
        for (position, block) in section.blocks.enumerated() {
            let length = block.prefix.utf16.count + block.runs.reduce(0) { $0 + $1.text.utf16.count } + 1
            if size > 0, size + length > limit {
                ranges.append(start..<position)
                sizes.append(size)
                start = position
                size = 0
            }
            size += length
        }
        ranges.append(start..<section.blocks.count)
        sizes.append(size)
        return Parts(ranges: ranges, sizes: sizes)
    }

    static func sections(fromHTML html: String) throws -> [Section] {
        try sections(fromBytes: Array(html.utf8))
    }

    /// A stored copy that isn't laid out like a sanitised download is only read whole
    /// up to this size. Anything larger is refused rather than parsed in one piece.
    static let maxWholeDocumentBytes = 2 * 1024 * 1024

    /// Preface, then one section per chapter, then the afterword. A stored copy is the
    /// sanitiser's own output, so the same lexical scan that sanitised it finds its
    /// regions, and each region is parsed on its own: no DOM of the whole file, which
    /// can be up to `AO3HTMLDownloadSanitizer.maxDocumentBytes`.
    static func sections(fromBytes bytes: [UInt8]) throws -> [Section] {
        guard let layout = try? AO3HTMLDownloadRegionScanner.scanDocument(bytes) else {
            guard bytes.count <= maxWholeDocumentBytes else { throw LoadError.unreadable }
            return try sectionsFromWholeDocument(String(decoding: bytes, as: UTF8.self))
        }
        var sections: [Section] = []

        if let preface = rootElement(of: bytes, range: layout.prefaceRange) {
            let blocks = render([preface], skippingFirstHeading: true)
            if blocks.contains(where: { !$0.isBlank }) {
                sections.append(Section(title: "About This Work", isChapter: false, blocks: blocks))
            }
        }

        var chapters = ChapterCollector()
        for region in layout.chapterRegions {
            // Leaving the reader stops a long work's parse between chapters.
            if Task.isCancelled { throw CancellationError() }
            switch region {
            case let .postedChapter(header, body), let .singleChapter(header, body):
                guard let headerElement = rootElement(of: bytes, range: header.range) else { continue }
                chapters.start(title: chapterTitle(of: headerElement))
                chapters.add(headerElement)
                if let bodyElement = rootElement(of: bytes, range: body.range) { chapters.add(bodyElement) }
            case let .auxiliary(child):
                if let element = rootElement(of: bytes, range: child.range) { chapters.add(element) }
            }
            chapters.renderPending()
        }
        chapters.finish()
        sections.append(contentsOf: chapters.sections)

        if let afterword = rootElement(of: bytes, range: layout.afterwordRange) {
            let blocks = render([afterword], skippingFirstHeading: false)
            if blocks.contains(where: { !$0.isBlank }) {
                sections.append(Section(title: "Afterword", isChapter: false, blocks: blocks))
            }
        }
        return sections
    }

    /// Collects chapter members and renders them as soon as they are added, so only one
    /// region's DOM is alive at a time. End notes and other loose children belong to the
    /// chapter before them.
    private struct ChapterCollector {
        var sections: [Section] = []
        private var title: String?
        private var blocks: [Block] = []
        private var pending: [Element] = []
        private var hasContent = false

        mutating func start(title newTitle: String) {
            finish()
            title = newTitle
            hasContent = true
        }

        mutating func add(_ element: Element) {
            pending.append(element)
            hasContent = true
        }

        mutating func renderPending() {
            guard !pending.isEmpty else { return }
            blocks.append(contentsOf: HTMLReaderDocument.render(pending, skippingFirstHeading: false))
            pending = []
        }

        mutating func finish() {
            renderPending()
            guard hasContent else { return }
            let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(sections.count + 1)"
            sections.append(Section(title: name, isChapter: true, blocks: blocks))
            title = nil
            blocks = []
            hasContent = false
        }
    }

    private static func rootElement(of bytes: [UInt8], range: Range<Int>) -> Element? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= bytes.count else { return nil }
        let fragment = String(decoding: bytes[range], as: UTF8.self)
        guard let body = try? SwiftSoup.parseBodyFragment(fragment).body() else { return nil }
        return body.children().first()
    }

    private static func sectionsFromWholeDocument(_ html: String) throws -> [Section] {
        guard let document = try? SwiftSoup.parse(html), let body = document.body() else {
            throw LoadError.unreadable
        }
        var sections: [Section] = []

        if let preface = try? body.getElementById("preface") {
            let blocks = render([preface], skippingFirstHeading: true)
            if blocks.contains(where: { !$0.isBlank }) {
                sections.append(Section(title: "About This Work", isChapter: false, blocks: blocks))
            }
        }

        if let chapterRoot = try? body.getElementById("chapters") {
            var chapters = ChapterCollector()
            for child in chapterRoot.children().array() {
                let startsChapter = (child.tagName() == "div" && child.hasClass("meta") && child.hasClass("group"))
                    || (child.tagName() == "h2" && child.hasClass("toc-heading"))
                if startsChapter { chapters.start(title: chapterTitle(of: child)) }
                chapters.add(child)
            }
            chapters.finish()
            sections.append(contentsOf: chapters.sections)
        }

        if let afterword = try? body.getElementById("afterword") {
            let blocks = render([afterword], skippingFirstHeading: false)
            if blocks.contains(where: { !$0.isBlank }) {
                sections.append(Section(title: "Afterword", isChapter: false, blocks: blocks))
            }
        }
        return sections
    }

    private static func chapterTitle(of header: Element) -> String {
        let heading = header.tagName() == "h2" ? header : (try? header.select("h2").first())
        let text = (try? heading?.text()) ?? ""
        return collapseWhitespace(text).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Rendering

    private struct Style {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var monospace = false
        var link = false
        var superscript = false
        var subscriptText = false
        var preformatted = false
        var quoteDepth = 0
    }

    private struct ListFrame {
        var ordered: Bool
        var next: Int
        /// `ol type`: "1", "a", "A", "i" or "I".
        var marker: Character = "1"

        func label(_ number: Int) -> String {
            switch marker {
            case "a": HTMLReaderDocument.letters(number, uppercase: false)
            case "A": HTMLReaderDocument.letters(number, uppercase: true)
            case "i": HTMLReaderDocument.roman(number)?.lowercased() ?? "\(number)"
            case "I": HTMLReaderDocument.roman(number) ?? "\(number)"
            default: "\(number)"
            }
        }
    }

    static func letters(_ number: Int, uppercase: Bool) -> String {
        guard number > 0 else { return "\(number)" }
        var value = number
        var output = ""
        while value > 0 {
            value -= 1
            let scalar = UnicodeScalar(UInt8((uppercase ? 65 : 97) + value % 26))
            output = String(Character(scalar)) + output
            value /= 26
        }
        return output
    }

    static func roman(_ number: Int) -> String? {
        guard (1...3999).contains(number) else { return nil }
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
            (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var value = number
        var output = ""
        for (amount, symbol) in table {
            while value >= amount {
                output += symbol
                value -= amount
            }
        }
        return output
    }

    private final class Builder {
        var blocks: [Block] = []
        var current: Block?
        var indent = 0
        var lists: [ListFrame] = []
        var skipHeadingOnce: Bool
        var alignment: Alignment = .natural
        var rightToLeft: Bool?
        /// A list item's marker, waiting for the item's first text, so
        /// `<li><p>…</p></li>` keeps the marker on the line with the text.
        var pendingPrefix: String?
        var openListItems = 0

        init(skipHeadingOnce: Bool) {
            self.skipHeadingOnce = skipHeadingOnce
        }

        func newBlock(_ kind: BlockKind) -> Block {
            let prefix = pendingPrefix ?? ""
            pendingPrefix = nil
            return Block(
                kind: kind, indent: indent, prefix: prefix, runs: [],
                alignment: alignment, rightToLeft: rightToLeft,
                continuesListItem: prefix.isEmpty && openListItems > 0
            )
        }

        func open(_ kind: BlockKind) {
            flush()
            current = newBlock(kind)
        }

        /// A list item with no text of its own before a nested list keeps its marker.
        func emitPendingPrefix() {
            guard pendingPrefix != nil else { return }
            flush()
            current = newBlock(.paragraph)
            flush()
        }

        func flush() {
            guard var block = current else { return }
            current = nil
            // `<p>&nbsp;</p>` and `<p><br></p>` are how AO3's editor spaces scenes apart.
            let isSpacer = block.kind == .paragraph && block.prefix.isEmpty
                && block.runs.contains { $0.text.contains("\u{00A0}") || $0.text.contains("\u{2028}") }
            if var last = block.runs.last {
                let preformatted = block.kind == .preformatted
                last.text = String(last.text.reversed().drop(while: {
                    $0 == "\u{2028}" || (!preformatted && ($0 == " " || $0 == "\n"))
                }).reversed())
                block.runs[block.runs.count - 1] = last
            }
            if block.kind == .preformatted, var first = block.runs.first {
                first.text = String(first.text.drop(while: { $0 == "\u{2028}" }))
                block.runs[0] = first
            }
            if block.isBlank, block.prefix.isEmpty {
                guard isSpacer, var spacer = block.runs.first else { return }
                spacer.text = "\u{00A0}"
                block.runs = [spacer]
            }
            blocks.append(block)
        }

        func append(_ text: String, style: Style) {
            // Preformatted line ends are line separators, not paragraph breaks, so a
            // `<pre>` keeps single spacing (as `<br>` does).
            var piece = style.preformatted
                ? text.replacingOccurrences(of: "\r\n", with: "\u{2028}")
                    .replacingOccurrences(of: "\n", with: "\u{2028}")
                    .replacingOccurrences(of: "\r", with: "\u{2028}")
                : HTMLReaderDocument.collapseWhitespace(text)
            if !style.preformatted {
                let endsInSpace = current?.runs.last?.text.last
                    .map { $0 == " " || $0 == "\n" || $0 == "\u{2028}" } ?? true
                if endsInSpace { piece = String(piece.drop(while: { $0 == " " })) }
            }
            guard !piece.isEmpty else { return }
            if current == nil { current = newBlock(.paragraph) }
            let run = Run(
                text: piece, bold: style.bold, italic: style.italic, underline: style.underline,
                strike: style.strike, monospace: style.monospace, link: style.link,
                superscript: style.superscript, subscriptText: style.subscriptText
            )
            // Mutate in place: copying the block out and back would copy its runs on
            // every text node, which is quadratic over a long chapter.
            let lastIndex = (current?.runs.count ?? 0) - 1
            if lastIndex >= 0, let last = current?.runs[lastIndex], sameStyle(last, run) {
                current?.runs[lastIndex].text += piece
            } else {
                current?.runs.append(run)
            }
        }

        private func sameStyle(_ lhs: Run, _ rhs: Run) -> Bool {
            var left = lhs
            left.text = rhs.text
            return left == rhs
        }
    }

    /// Past this depth a subtree is read without its styles, in a loop. The sanitiser lets
    /// deeper markup through (scene breaks that were never closed), and a call for every
    /// level of it would run out of stack.
    private static let maxRenderDepth = 96

    /// A subtree's text in its paragraphs, without styles.
    private static func appendPlainly(_ root: Element, style: Style, builder: Builder) {
        enum Step { case visit(Node), endOfBlock }
        var steps: [Step] = [.visit(root)]
        while let step = steps.popLast() {
            guard case let .visit(node) = step else {
                builder.flush()
                continue
            }
            if let text = node as? TextNode {
                builder.append(text.getWholeText(), style: style)
                continue
            }
            guard let element = node as? Element else { continue }
            let tag = element.tagName().lowercased()
            if tag == "br" {
                builder.append("\u{2028}", style: Style(preformatted: true))
            } else if tag == "hr" {
                builder.flush()
                builder.blocks.append(Block(kind: .rule, indent: builder.indent, prefix: "", runs: []))
            } else {
                if alignedTags.contains(tag) {
                    builder.flush()
                    steps.append(.endOfBlock)
                }
                steps += element.getChildNodes().reversed().map(Step.visit)
            }
        }
    }

    private static let blockTags: Set<String> = [
        "p", "div", "address", "center", "figure", "figcaption", "details", "summary",
        "dl", "dt", "dd", "table", "caption", "tr", "section", "article", "header", "footer"
    ]

    static func render(_ roots: [Element], skippingFirstHeading: Bool) -> [Block] {
        let builder = Builder(skipHeadingOnce: skippingFirstHeading)
        for root in roots {
            walk(root, style: Style(), depth: 0, builder: builder)
        }
        builder.flush()
        return builder.blocks
    }

    private static func walk(_ node: Node, style: Style, depth: Int, builder: Builder) {
        if let text = node as? TextNode {
            builder.append(text.getWholeText(), style: style)
            return
        }
        guard let element = node as? Element else { return }
        if depth > maxRenderDepth {
            appendPlainly(element, style: style, builder: builder)
            return
        }
        let tag = element.tagName().lowercased()
        var style = style
        let children = element.getChildNodes()
        func walkChildren() {
            for child in children { walk(child, style: style, depth: depth + 1, builder: builder) }
        }
        // A block's `align`, `<center>` and `dir` hold for the blocks inside it.
        let outerAlignment = builder.alignment
        let outerDirection = builder.rightToLeft
        if alignedTags.contains(tag) {
            if tag == "center" { builder.alignment = .center }
            if let align = alignment(named: (try? element.attr("align")) ?? "") { builder.alignment = align }
            switch ((try? element.attr("dir")) ?? "").lowercased() {
            case "rtl": builder.rightToLeft = true
            case "ltr": builder.rightToLeft = false
            default: break
            }
        }
        defer {
            builder.alignment = outerAlignment
            builder.rightToLeft = outerDirection
        }

        switch tag {
        case "br":
            // A line separator, not a paragraph break: poetry keeps single spacing.
            builder.append("\u{2028}", style: Style(preformatted: true))
        case "hr":
            builder.flush()
            builder.blocks.append(Block(kind: .rule, indent: builder.indent, prefix: "", runs: []))
        case "h1", "h2", "h3", "h4", "h5", "h6":
            if builder.skipHeadingOnce {
                builder.skipHeadingOnce = false
                return
            }
            builder.open(.heading(Int(tag.dropFirst()) ?? 2))
            style.bold = true
            walkChildren()
            builder.flush()
        case "pre":
            builder.open(.preformatted)
            style.preformatted = true
            style.monospace = true
            walkChildren()
            builder.flush()
        case "blockquote":
            builder.flush()
            builder.indent += 1
            walkChildren()
            builder.flush()
            builder.indent -= 1
        case "ul", "ol":
            builder.emitPendingPrefix()
            builder.flush()
            let start = min(max(Int((try? element.attr("start")) ?? "") ?? 1, -1_000_000), 1_000_000)
            let type = ((try? element.attr("type")) ?? "").trimmingCharacters(in: .whitespaces)
            let marker: Character = ["a", "A", "i", "I"].contains(type) ? Character(type) : "1"
            builder.lists.append(ListFrame(ordered: tag == "ol", next: start, marker: marker))
            builder.indent += 1
            walkChildren()
            builder.flush()
            builder.indent -= 1
            builder.lists.removeLast()
        case "li":
            var prefix = "\u{2022} "
            if let frame = builder.lists.last, frame.ordered {
                prefix = "\(frame.label(frame.next)). "
                builder.lists[builder.lists.count - 1].next &+= 1
            }
            builder.emitPendingPrefix()
            builder.flush()
            builder.pendingPrefix = prefix
            builder.openListItems += 1
            walkChildren()
            builder.openListItems -= 1
            // An empty item still shows its marker.
            builder.emitPendingPrefix()
            builder.flush()
        case "td", "th":
            if builder.current?.runs.isEmpty == false {
                builder.append("  \u{00B7}  ", style: Style(preformatted: true))
            }
            if tag == "th" { style.bold = true }
            walkChildren()
        case "q":
            let outer = style.quoteDepth.isMultiple(of: 2)
            builder.append(outer ? "\u{201C}" : "\u{2018}", style: style)
            style.quoteDepth += 1
            walkChildren()
            style.quoteDepth -= 1
            builder.append(outer ? "\u{201D}" : "\u{2019}", style: style)
        case "rp":
            return
        case "rt":
            builder.append(" (", style: style)
            walkChildren()
            builder.append(")", style: style)
        case "span" where element.hasClass("kudos-missing-image"), "img":
            var image = style
            image.italic = true
            let words = tag == "img" ? try? element.attr("alt") : try? element.text()
            let alt = collapseWhitespace(words ?? "").trimmingCharacters(in: .whitespaces)
            builder.append(alt.isEmpty ? "[Image not included]" : "[Image not included: " + alt + "]", style: image)
        case "span" where element.hasClass(AO3HTMLDownloadSanitizer.missingMediaClass):
            var media = style
            media.italic = true
            builder.append("[Audio or video, on the work's page on AO3]", style: media)
        default:
            style = inlineStyle(for: tag, inside: style)
            if blockTags.contains(tag) {
                builder.flush()
                walkChildren()
                builder.flush()
            } else {
                walkChildren()
            }
        }
    }

    /// Elements whose `align` and `dir` this reader follows.
    private static let alignedTags: Set<String> = blockTags.union([
        "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "ul", "ol", "li"
    ])

    private static func alignment(named value: String) -> Alignment? {
        switch value.trimmingCharacters(in: .whitespaces).lowercased() {
        case "center", "middle": .center
        case "right": .right
        case "left": .left
        case "justify": .justified
        default: nil
        }
    }

    private static func inlineStyle(for tag: String, inside base: Style) -> Style {
        var style = base
        switch tag {
        case "b", "strong": style.bold = true
        case "i", "em", "cite", "dfn", "var": style.italic = true
        case "u", "ins": style.underline = true
        case "s", "strike", "del": style.strike = true
        case "code", "kbd", "samp", "tt": style.monospace = true
        case "a": style.link = true
        case "sup": style.superscript = true
        case "sub": style.subscriptText = true
        default: break
        }
        return style
    }

    private static let htmlWhitespace: Set<Character> = [" ", "\t", "\n", "\r", "\r\n", "\u{000C}"]

    static func collapseWhitespace(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        var lastWasSpace = false
        for character in text {
            // HTML's own whitespace only: an em space, a full-width space or a narrow
            // no-break space is written on purpose (indents, French punctuation).
            if htmlWhitespace.contains(character) {
                if !lastWasSpace { output.append(" ") }
                lastWasSpace = true
            } else {
                output.append(character)
                lastWasSpace = false
            }
        }
        return output
    }
}
