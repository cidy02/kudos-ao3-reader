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

    struct Block: Equatable, Sendable {
        var kind: BlockKind
        var indent: Int
        var prefix: String
        var runs: [Run]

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
                "This saved copy couldn't be read. Delete the work, empty it from Recently Deleted, "
                    + "then download it again."
            case .noText: "This saved copy has no text to show."
            }
        }
    }

    static func load(_ url: URL) throws -> [Section] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= AO3HTMLDownloadSanitizer.maxDocumentBytes,
              String(data: data, encoding: .utf8) != nil
        else { throw LoadError.unreadable }
        let sections = try sections(fromBytes: Array(data))
        guard sections.contains(where: { $0.blocks.contains { !$0.isBlank } }) else { throw LoadError.noText }
        return sections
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
    }

    private struct ListFrame {
        var ordered: Bool
        var next: Int
    }

    private final class Builder {
        var blocks: [Block] = []
        var current: Block?
        var indent = 0
        var lists: [ListFrame] = []
        var skipHeadingOnce: Bool

        init(skipHeadingOnce: Bool) {
            self.skipHeadingOnce = skipHeadingOnce
        }

        func open(_ kind: BlockKind, prefix: String = "") {
            flush()
            current = Block(kind: kind, indent: indent, prefix: prefix, runs: [])
        }

        func flush() {
            guard var block = current else { return }
            current = nil
            // `<p>&nbsp;</p>` and `<p><br></p>` are how AO3's editor spaces scenes apart.
            let isSpacer = block.kind == .paragraph && block.prefix.isEmpty
                && block.runs.contains { $0.text.contains("\u{00A0}") || $0.text.contains("\u{2028}") }
            if block.kind != .preformatted, var last = block.runs.last {
                last.text = String(
                    last.text.reversed().drop(while: { $0 == " " || $0 == "\n" || $0 == "\u{2028}" }).reversed()
                )
                block.runs[block.runs.count - 1] = last
            }
            if block.isBlank, block.prefix.isEmpty {
                guard isSpacer, var spacer = block.runs.first else { return }
                spacer.text = "\u{00A0}"
                block.runs = [spacer]
            }
            blocks.append(block)
        }

        func append(_ text: String, style: Style) {
            if current == nil {
                current = Block(kind: .paragraph, indent: indent, prefix: "", runs: [])
            }
            var piece = style.preformatted ? text : HTMLReaderDocument.collapseWhitespace(text)
            if !style.preformatted {
                let endsInSpace = current?.runs.last?.text.last
                    .map { $0 == " " || $0 == "\n" || $0 == "\u{2028}" } ?? true
                if endsInSpace { piece = String(piece.drop(while: { $0 == " " })) }
            }
            guard !piece.isEmpty else { return }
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

    /// Past this depth a subtree is read for its text only. The sanitiser already
    /// refuses deeper markup; this keeps recursion bounded regardless.
    private static let maxRenderDepth = 96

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
            builder.append((try? element.text()) ?? "", style: style)
            return
        }
        let tag = element.tagName().lowercased()
        var style = style
        let children = element.getChildNodes()
        func walkChildren() {
            for child in children { walk(child, style: style, depth: depth + 1, builder: builder) }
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
            builder.flush()
            let start = min(max(Int((try? element.attr("start")) ?? "") ?? 1, -1_000_000), 1_000_000)
            builder.lists.append(ListFrame(ordered: tag == "ol", next: start))
            builder.indent += 1
            walkChildren()
            builder.flush()
            builder.indent -= 1
            builder.lists.removeLast()
        case "li":
            var prefix = "\u{2022} "
            if let frame = builder.lists.last, frame.ordered {
                prefix = "\(frame.next). "
                builder.lists[builder.lists.count - 1].next &+= 1
            }
            builder.open(.paragraph, prefix: prefix)
            walkChildren()
            builder.flush()
        case "td", "th":
            if builder.current?.runs.isEmpty == false {
                builder.append("  \u{00B7}  ", style: Style(preformatted: true))
            }
            if tag == "th" { style.bold = true }
            walkChildren()
        case "rp":
            return
        case "rt":
            builder.append(" (", style: style)
            walkChildren()
            builder.append(")", style: style)
        case "span" where element.hasClass("kudos-missing-image"):
            var image = style
            image.italic = true
            builder.append("[Image: " + collapseWhitespace((try? element.text()) ?? "") + "]", style: image)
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
