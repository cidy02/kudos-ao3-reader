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
            case .unreadable: "This saved copy couldn't be read. Delete the work and open it again to download it."
            case .noText: "This saved copy has no text to show."
            }
        }
    }

    static func load(_ url: URL) throws -> [Section] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= AO3HTMLDownloadSanitizer.maxDocumentBytes,
              let html = String(data: data, encoding: .utf8)
        else { throw LoadError.unreadable }
        let sections = try sections(fromHTML: html)
        guard sections.contains(where: { $0.blocks.contains { !$0.isBlank } }) else { throw LoadError.noText }
        return sections
    }

    /// Preface, then one section per chapter (a `div.meta.group` or `h2.toc-heading`
    /// starts one; the body and end notes after it belong to it), then the afterword.
    static func sections(fromHTML html: String) throws -> [Section] {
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

        if let chapters = try? body.getElementById("chapters") {
            var title: String?
            var members: [Element] = []
            var chapterCount = 0
            func flush() {
                guard title != nil || !members.isEmpty else { return }
                chapterCount += 1
                let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(chapterCount)"
                let blocks = render(members, skippingFirstHeading: false)
                sections.append(Section(title: name, isChapter: true, blocks: blocks))
                title = nil
                members = []
            }
            for child in chapters.children().array() {
                let startsChapter = (child.tagName() == "div" && child.hasClass("meta") && child.hasClass("group"))
                    || (child.tagName() == "h2" && child.hasClass("toc-heading"))
                if startsChapter {
                    flush()
                    title = chapterTitle(of: child)
                }
                members.append(child)
            }
            flush()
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
            if block.kind != .preformatted, var last = block.runs.last {
                last.text = String(last.text.reversed().drop(while: { $0 == " " }).reversed())
                block.runs[block.runs.count - 1] = last
            }
            if block.isBlank, block.prefix.isEmpty { return }
            blocks.append(block)
        }

        func append(_ text: String, style: Style) {
            if current == nil {
                current = Block(kind: .paragraph, indent: indent, prefix: "", runs: [])
            }
            var piece = style.preformatted ? text : HTMLReaderDocument.collapseWhitespace(text)
            if !style.preformatted {
                let endsInSpace = current?.runs.last?.text.last.map { $0 == " " || $0 == "\n" } ?? true
                if endsInSpace { piece = String(piece.drop(while: { $0 == " " })) }
            }
            guard !piece.isEmpty else { return }
            let run = Run(
                text: piece, bold: style.bold, italic: style.italic, underline: style.underline,
                strike: style.strike, monospace: style.monospace, link: style.link,
                superscript: style.superscript, subscriptText: style.subscriptText
            )
            guard var block = current else { return }
            if let last = block.runs.last, sameStyle(last, run) {
                block.runs[block.runs.count - 1].text += piece
            } else {
                block.runs.append(run)
            }
            current = block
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
            builder.append("\n", style: Style(preformatted: true))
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
            let start = Int((try? element.attr("start")) ?? "") ?? 1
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
                builder.lists[builder.lists.count - 1].next += 1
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
            if blockTags.contains(tag) {
                builder.flush()
                walkChildren()
                builder.flush()
            } else {
                walkChildren()
            }
        }
    }

    static func collapseWhitespace(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        var lastWasSpace = false
        for character in text {
            if character.isWhitespace {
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
