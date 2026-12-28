import Foundation

/// The download dialect is deliberately smaller than HTML. Both passes consume
/// the same balanced events, including explicit events for omitted end tags.
/// Offsets refer to the source, so the document pass never builds a full DOM.
nonisolated struct AO3HTMLDownloadTokenizer {
    typealias Failure = AO3HTMLDownloadSanitizer.SanitizeError

    struct Tag {
        let name: String
        var id: Range<Int>?
        var classes: Range<Int>?
        var language: Range<Int>?
        var xmlLanguage: Range<Int>?
    }

    enum Event {
        case start(Tag, Range<Int>)
        case end(String, Int)
        case text(Range<Int>)
        /// The `<p>` open at this depth turned out to hold a block: it is written as a `<div>`.
        case paragraphIsBlock
    }

    private static let doctype = Array(
        #"<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">"#.utf8
    )
    private static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]
    private static let raw: Set<String> = [
        "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"
    ]
    private static let forbidden: Set<String> = [
        "select", "svg", "math", "template", "form", "frameset", "frame", "plaintext"
    ]
    static let closesParagraph: Set<String> = [
        "address", "article", "blockquote", "center", "dd", "details", "div", "dl", "dt",
        "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "li", "ol",
        "p", "pre", "summary", "table", "ul"
    ]
    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let groups: Set<String> = ["tbody", "thead", "tfoot"]
    private static let cells: Set<String> = ["td", "th"]
    private static let restrictedText: Set<String> = [
        "html", "head", "body", "table", "colgroup", "thead", "tbody", "tfoot", "tr"
    ]

    private let bytes: [UInt8]
    private var cursor: Int
    private let limit: Int
    private let document: Bool

    // Each level inherits the active scope. A pop (including an implied end)
    // restores all counters and boundaries without walking the stack.
    private struct Level {
        var name = ""
        var openLinks = 0
        var openHeadings = 0
        var visibleName = ""
        var paragraphOpen = false
        var rubyInScope = false
        var item: String?
        var unwrapAnnotation = false
        /// A `<p>` that is written as a `<div>`.
        var isBlock = false

        mutating func enter(_ tag: String) {
            let parent = name
            name = tag
            isBlock = false
            switch tag {
            case "a": openLinks += 1
            case "p": paragraphOpen = true
            case "ruby": rubyInScope = true
            case "applet", "caption", "html", "table", "td", "th", "marquee", "object":
                rubyInScope = false
            default: break
            }
            // SwiftSoup 2.13.5 ignores stray annotation starts. Remove both
            // tokens ourselves, preserving the contents and the effective parent.
            // One inside `<b>` in a `<ruby>` is legal on AO3, and stray to it too.
            unwrapAnnotation = (tag == "rt" || tag == "rp") && !(rubyInScope && parent == "ruby")
            if !unwrapAnnotation && tag != "font" && tag != "article" {
                visibleName = tag
            }

            // InBody scans back to the nearest special element except address,
            // div and p. Only count boundaries that survive sanitization.
            switch tag {
            case "li", "dt", "dd": item = tag
            case "h1", "h2", "h3", "h4", "h5", "h6":
                openHeadings += 1
                item = nil
            case "blockquote", "caption", "center", "details", "dl", "figcaption", "figure",
                 "ol", "pre", "summary", "table", "td", "th", "ul":
                item = nil
            default: break
            }
        }
    }

    struct NodeBudget {
        private var remaining = AO3HTMLDownloadSanitizer.maxRegionNodes

        mutating func consume() throws {
            guard remaining > 0 else {
                throw Failure.tooManyNodes(limit: AO3HTMLDownloadSanitizer.maxRegionNodes)
            }
            remaining -= 1
        }
    }

    private var stack: [Level] = []
    private var sawRoot = false
    private var sawHead = false
    private var sawBody = false

    private init(_ bytes: [UInt8], range: Range<Int>, document: Bool) {
        self.bytes = bytes
        self.cursor = range.lowerBound
        self.limit = range.upperBound
        self.document = document
    }

    static func scanDocument(_ bytes: [UInt8], visit: (Event, Int) throws -> Void) throws {
        var scanner = Self(bytes, range: bytes.indices, document: true)
        try scanner.walk(visit)
    }

    /// The only input to SwiftSoup. Emit missing optional ends explicitly and
    /// remove comments, raw text and whole discarded subtrees before parsing.
    static func fragment(_ bytes: [UInt8], range: Range<Int>) throws -> String {
        var scanner = Self(bytes, range: range, document: false)
        var output: [UInt8] = []
        output.reserveCapacity(range.count)
        var skipDepth: Int?
        // Where the `<p>` open at each depth was written.
        var paragraphs: [Int: Int] = [:]
        try scanner.walk { event, depth in
            if case .paragraphIsBlock = event {
                if depth < skipDepth ?? .max, let start = paragraphs[depth] {
                    output.replaceSubrange(start..<(start + 2), with: "<div".utf8)
                }
                return
            }
            if let skipped = skipDepth {
                if case .end = event, depth == skipped { skipDepth = nil }
                return
            }
            switch event {
            case let .start(tag, source):
                if AO3HTMLDownloadSanitizer.droppedSubtreeTags.contains(tag.name) {
                    skipDepth = depth
                    // Emptied, so the sanitiser can say that something was here.
                    if AO3HTMLDownloadSanitizer.mediaTags.contains(tag.name) {
                        output.append(contentsOf: "<audio></audio>".utf8)
                    }
                } else {
                    if tag.name == "p" { paragraphs[depth] = output.count }
                    output.append(contentsOf: bytes[source])
                }
            case let .end(name, _):
                if !Self.void.contains(name) {
                    output.append(contentsOf: "</\(name)>".utf8)
                }
            case let .text(source):
                output.append(contentsOf: bytes[source])
            case .paragraphIsBlock:
                break
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private mutating func walk(_ visit: (Event, Int) throws -> Void) throws {
        if document {
            skipSpace()
            guard take(Self.doctype) else { throw Failure.invalidDocumentShape }
        }
        // Charge source starts (including void and discarded tags) and text
        // runs before emitting the fragment. End tags do not allocate nodes.
        var budget = NodeBudget()
        var voidEnd: (name: String, at: Int)?
        while cursor < limit {
            let start = cursor
            if !consume(60) { // <
                while cursor < limit, bytes[cursor] != 60 { cursor += 1 }
                if stack.isEmpty && document || Self.restrictedText.contains(stack.last?.name ?? "") {
                    guard bytes[start..<cursor].allSatisfy(Self.isSpace) else { throw Failure.invalidMarkup }
                }
                if !document { try budget.consume() }
                try visit(.text(start..<cursor), stack.count)
            } else if take([33, 45, 45]) { // !--
                try comment()
            } else if consume(47) { // /
                let name = try endName()
                // Texts AO3 has kept since before its HTML5 clean-up can spell a void tag with
                // an end, as XHTML does: <param></param>, <source></source>. A browser reads
                // </br> as one more line break, so that one isn't let through.
                if let last = voidEnd, last.at == start, last.name == name, name != "br" { continue }
                while let top = stack.last?.name, top != name, Self.canOmit(top, beforeEnd: name) {
                    try pop(at: start, visit)
                }
                guard stack.last?.name == name else { throw Failure.invalidMarkup }
                try pop(at: cursor, visit)
            } else {
                let tag = try openingTag()
                if !document { try budget.consume() }
                let name = tag.name
                while let top = stack.last?.name, Self.canOmit(top, beforeStart: name) {
                    try pop(at: start, visit)
                }
                try validateParent(of: name)
                if Self.closesParagraph.contains(name), stack.last?.paragraphOpen == true {
                    try writeParagraphAsBlock(visit)
                }
                // The document includes html, body and landmark wrappers. Each
                // actual region is checked independently at exactly the limit.
                let maximum = AO3HTMLDownloadSanitizer.maxMarkupDepth
                guard stack.count < maximum + (document ? 8 : 0) else {
                    throw Failure.markupTooDeep(depthLimit: maximum)
                }
                var level = stack.last ?? Level()
                level.enter(name)
                stack.append(level)
                if document || !level.unwrapAnnotation {
                    try visit(.start(tag, start..<cursor), stack.count)
                }
                if Self.raw.contains(name) {
                    try consumeRawEnd(name)
                    try pop(at: cursor, visit)
                } else if Self.void.contains(name) {
                    voidEnd = (name, cursor)
                    try pop(at: cursor, visit)
                }
            }
        }
        guard stack.isEmpty else { throw Failure.invalidMarkup }
        if document && !(sawRoot && sawHead && sawBody) { throw Failure.invalidDocumentShape }
    }

    private mutating func pop(at end: Int, _ visit: (Event, Int) throws -> Void) throws {
        let depth = stack.count
        let level = stack.removeLast()
        if document || !level.unwrapAnnotation {
            try visit(.end(level.isBlock && !document ? "div" : level.name, end), depth)
        }
    }

    /// Older texts can have a block inside formatting inside a paragraph
    /// (`<p><em><center>***</center></em></p>`). A parser ends the paragraph there and takes
    /// the formatting apart, which moves text. In a `<div>` the same nesting is legal and
    /// every element stays where it is, so that is what the paragraph is written as.
    private mutating func writeParagraphAsBlock(_ visit: (Event, Int) throws -> Void) throws {
        guard let index = stack.lastIndex(where: { $0.name == "p" && !$0.isBlock }) else {
            throw Failure.invalidMarkup
        }
        stack[index].isBlock = true
        for level in index..<stack.count { stack[level].paragraphOpen = false }
        if !document { try visit(.paragraphIsBlock, index + 1) }
    }

    private static func canOmit(_ top: String, beforeStart name: String) -> Bool {
        switch top {
        case "p": closesParagraph.contains(name)
        case "li", "tr", "option": top == name
        case "dt", "dd": name == "dt" || name == "dd"
        case "td", "th": cells.contains(name) || name == "tr"
        default: false
        }
    }

    private static func canOmit(_ top: String, beforeEnd name: String) -> Bool {
        switch top {
        case "p": true
        case "li": name == "ul" || name == "ol"
        case "dt", "dd": name == "dl"
        case "option": name == "datalist"
        case "td", "th": name == "tr" || groups.contains(name)
        case "tr": groups.contains(name)
        default: false
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private mutating func validateParent(of name: String) throws {
        let scope = stack.last ?? Level()
        let parent = stack.last?.name
        switch name {
        case "html":
            guard document, parent == nil, !sawRoot else { throw Failure.invalidDocumentShape }
            sawRoot = true
            return
        case "head":
            guard document, parent == "html", !sawHead, !sawBody else { throw Failure.invalidDocumentShape }
            sawHead = true
            return
        case "body":
            guard document, parent == "html", sawHead, !sawBody else { throw Failure.invalidDocumentShape }
            sawBody = true
            return
        default:
            break
        }
        guard !Self.forbidden.contains(name),
              AO3HTMLDownloadSanitizer.allowedTags.contains(name)
                || AO3HTMLDownloadSanitizer.droppedSubtreeTags.contains(name)
                || name == "img" || name == "font" || name == "article"
        else { throw Failure.invalidMarkup }
        if document && (parent == nil || parent == "html") { throw Failure.invalidDocumentShape }
        if parent == "head", !["title", "style", "meta", "script", "link", "base"].contains(name) {
            throw Failure.invalidMarkup
        }
        if parent == "body", name != "div" { throw Failure.invalidDocumentShape }

        // Never let HTML table foster parenting move an element out of a slice.
        // Check both directions, including col and its otherwise implied group.
        switch parent {
        case "table":
            // A row right in a table gets its group from every parser, SwiftSoup's too.
            guard Self.groups.contains(name) || name == "tr" || name == "caption" || name == "colgroup" else {
                throw Failure.invalidMarkup
            }
        case "colgroup":
            guard name == "col" else { throw Failure.invalidMarkup }
        case "thead", "tbody", "tfoot":
            guard name == "tr" else { throw Failure.invalidMarkup }
        case "tr":
            guard Self.cells.contains(name) else { throw Failure.invalidMarkup }
        default:
            break
        }
        let valid: Bool = switch name {
        case "caption", "colgroup", "thead", "tbody", "tfoot": parent == "table"
        case "col": parent == "colgroup"
        case "tr": parent == "table" || Self.groups.contains(parent ?? "")
        case "td", "th": parent == "tr"
        case "li": scope.item != "li"
        case "dt", "dd": scope.item != "dt" && scope.item != "dd"
        case "option": parent == "datalist"
        case "a": scope.openLinks == 0
        case "h1", "h2", "h3", "h4", "h5", "h6":
            scope.openHeadings == 0 || !Self.headingTags.contains(scope.visibleName)
        default: true
        }
        guard valid else { throw Failure.invalidMarkup }
    }
}

// MARK: - Strict byte grammar

nonisolated extension AO3HTMLDownloadTokenizer {
    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 12
    }

    private mutating func skipSpace() {
        while cursor < limit, Self.isSpace(bytes[cursor]) { cursor += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard cursor < limit, bytes[cursor] == byte else { return false }
        cursor += 1
        return true
    }

    private mutating func take(_ pattern: [UInt8]) -> Bool {
        guard pattern.count <= limit - cursor,
              bytes[cursor..<(cursor + pattern.count)].elementsEqual(pattern)
        else { return false }
        cursor += pattern.count
        return true
    }

    private mutating func comment() throws {
        // A comment cannot start with > or ->, or contain an internal --.
        guard !consume(62), !take([45, 62]) else { throw Failure.invalidMarkup }
        while cursor < limit {
            if bytes[cursor] == 45, take([45, 45]) {
                guard consume(62) else { throw Failure.invalidMarkup }
                return
            }
            cursor += 1
        }
        throw Failure.invalidMarkup
    }

    private mutating func readName(attribute: Bool = false) throws -> String {
        let start = cursor
        guard cursor < limit, Self.isLetter(bytes[cursor]) else { throw Failure.invalidMarkup }
        while cursor < limit {
            let byte = bytes[cursor]
            guard Self.isLetter(byte) || (48...57).contains(byte)
                    || (attribute && (byte == 45 || byte == 58 || byte == 95)) else { break }
            cursor += 1
        }
        // Bound every tag held on the stack and every attribute lookup.
        guard cursor - start <= 64 else { throw Failure.invalidMarkup }
        return String(decoding: bytes[start..<cursor], as: UTF8.self).lowercased()
    }

    private mutating func endName() throws -> String {
        let name = try readName()
        skipSpace()
        guard consume(62) else { throw Failure.invalidMarkup }
        return name
    }

    private mutating func consumeRawEnd(_ name: String) throws {
        // AO3 escapes literal < in the title. Reject nested markup and ambiguous
        // raw text rather than passing it to SwiftSoup's context-dependent lexer.
        while cursor < limit, bytes[cursor] != 60 { cursor += 1 }
        guard take([60, 47]), try endName() == name else { throw Failure.invalidMarkup }
    }

    private mutating func openingTag() throws -> Tag {
        var tag = Tag(name: try readName())
        var seen: Set<String> = []
        while cursor < limit {
            let separator = cursor
            skipSpace()
            if consume(62) { return tag }
            if consume(47) {
                guard Self.void.contains(tag.name), consume(62) else { throw Failure.invalidMarkup }
                return tag
            }
            guard cursor > separator else { throw Failure.invalidMarkup }
            let key = try readName(attribute: true)
            guard seen.count < 64, seen.insert(key).inserted else { throw Failure.invalidMarkup }
            skipSpace()
            guard consume(61) else { throw Failure.invalidMarkup }
            skipSpace()
            guard cursor < limit, bytes[cursor] == 34 || bytes[cursor] == 39 else {
                throw Failure.invalidMarkup
            }
            let quote = bytes[cursor]
            cursor += 1
            let start = cursor
            while cursor < limit, bytes[cursor] != quote {
                guard bytes[cursor] != 0 else { throw Failure.invalidMarkup }
                cursor += 1
            }
            let range = start..<cursor
            guard consume(quote) else { throw Failure.invalidMarkup }
            switch key {
            case "id": tag.id = range
            case "class": tag.classes = range
            case "lang": tag.language = range
            case "xml:lang": tag.xmlLanguage = range
            default: break
            }
        }
        throw Failure.invalidMarkup
    }
}
