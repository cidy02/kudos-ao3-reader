import Foundation
import SwiftSoup

/// Sanitises an AO3 HTML download one region at a time without parsing the full
/// file into a single DOM (`docs/html-library/DESIGN.md`, "Sanitiser and chapter index").
///
/// Template contract: otwcode/otwarchive @ 212662125 `app/views/layouts/barebones.html.erb`,
/// `app/views/downloads/show.html.erb`, `_download_preface.html.erb`,
/// `_download_chapter.html.erb`, `_download_afterword.html.erb`, and
/// `config/initializers/gem-plugin_config/sanitizer_config.rb`.
nonisolated enum AO3HTMLDownloadSanitizer {
    static let maxDocumentBytes = 64 * 1024 * 1024
    // Limit DOM allocations independently of the byte and nesting limits.
    static let maxRegionNodes = 262_144
    static let maxRegionBytes = 16 * 1024 * 1024
    /// SwiftSoup serializes with recursion (`Node.outerHtmlFast`). A region under
    /// the byte cap can still be tens of thousands of nested tags. Reject before
    /// the DOM is built. AO3 takes a chapter with up to 400 (Nokogiri's own limit), which an
    /// author reaches with scene breaks that are never closed, and wraps it in a few of its own.
    static let maxMarkupDepth = 416
    static let neutralDocumentTitle = "Kudos"
    static let missingImageClass = "kudos-missing-image"
    /// Where a player or an embed was. Its words are in the reader's stylesheet.
    static let missingMediaClass = "kudos-missing-media"
    static let contentSecurityPolicy =
        "default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; "
        + "font-src data:; img-src 'none'; media-src 'none'; frame-src 'none'; "
        + "connect-src 'none'; script-src 'none'"

    enum SanitizeError: LocalizedError, Equatable, Sendable {
        case emptyDocument
        case documentTooLarge(byteCount: Int, limit: Int)
        case regionTooLarge(byteCount: Int, limit: Int)
        case tooManyNodes(limit: Int)
        case markupTooDeep(depthLimit: Int)
        case invalidUTF8
        case invalidDocumentShape
        case invalidMarkup

        var errorDescription: String? {
            switch self {
            case .emptyDocument:
                "The HTML download is empty."
            case .documentTooLarge:
                "The HTML download exceeds the 64 MiB limit."
            case .regionTooLarge:
                "A chapter or section in the HTML download exceeds the 16 MiB limit."
            case let .tooManyNodes(limit):
                "A chapter or section in the HTML download exceeds \(limit) nodes."
            case .markupTooDeep:
                "The HTML download nests markup too deeply."
            case .invalidUTF8:
                "The HTML download is not valid UTF-8 text."
            case .invalidMarkup:
                "The download contains malformed or unsupported HTML markup."
            case .invalidDocumentShape:
                "The file does not have the structure of an AO3 HTML download."
            }
        }
    }

    static func sanitize(_ rawHTML: String) throws -> String {
        let outputData = try sanitize(Data(rawHTML.utf8))
        guard let output = String(data: outputData, encoding: .utf8) else {
            throw SanitizeError.invalidUTF8
        }
        return output
    }

    static func sanitize(_ rawData: Data) throws -> Data {
        var pictures = AO3HTMLPictures.Collector.off
        return try sanitize(rawData, pictures: &pictures)
    }

    /// `pictures` says which pictures stay, under the names of files beside the copy, and
    /// afterwards holds what they were. Any other picture is replaced by its description.
    static func sanitize(_ rawData: Data, pictures: inout AO3HTMLPictures.Collector) throws -> Data {
        guard !rawData.isEmpty else { throw SanitizeError.emptyDocument }
        guard rawData.count <= maxDocumentBytes else {
            throw SanitizeError.documentTooLarge(byteCount: rawData.count, limit: maxDocumentBytes)
        }
        guard String(data: rawData, encoding: .utf8) != nil else {
            throw SanitizeError.invalidUTF8
        }

        let bytes = Array(rawData)
        let layout = try AO3HTMLDownloadRegionScanner.scanDocument(bytes)

        let sanitizedPreface = try sanitizeSingleSlice(
            bytes: bytes,
            range: layout.prefaceRange,
            reservedRootID: "preface",
            pictures: &pictures
        )
        let sanitizedChapters = try sanitizeChapterRegions(
            bytes: bytes,
            regions: layout.chapterRegions,
            pictures: &pictures
        )
        let sanitizedAfterword = try sanitizeSingleSlice(
            bytes: bytes,
            range: layout.afterwordRange,
            reservedRootID: "afterword",
            pictures: &pictures
        )

        let assembled = assembleDocument(
            language: sanitizeLanguageTag(layout.documentLanguage),
            prefaceXHTML: sanitizedPreface,
            chapterRegionsXHTML: sanitizedChapters,
            afterwordXHTML: sanitizedAfterword
        )
        return Data(assembled.utf8)
    }

    // MARK: - Region Sanitising

    private static func sanitizeChapterRegions(
        bytes: [UInt8],
        regions: [AO3HTMLDownloadChapterRegion],
        pictures: inout AO3HTMLPictures.Collector
    ) throws -> [String] {
        func clean(_ slice: AO3HTMLDownloadChildSlice) throws -> String {
            try sanitizeFragmentSlice(
                bytes: bytes, range: slice.range, reservedRootID: nil,
                mayBeEmpty: slice.role == .auxiliary, pictures: &pictures
            )
        }
        var chunks: [String] = []
        chunks.reserveCapacity(regions.count * 2)
        for region in regions {
            let regionByteCount = region.totalByteCount
            guard regionByteCount <= maxRegionBytes else {
                throw SanitizeError.regionTooLarge(byteCount: regionByteCount, limit: maxRegionBytes)
            }
            switch region {
            case let .postedChapter(header, body):
                let cleanHeader = try clean(header)
                let cleanBody = try clean(body)
                if !cleanHeader.isEmpty { chunks.append(cleanHeader) }
                if !cleanBody.isEmpty { chunks.append(cleanBody) }
            case let .singleChapter(heading, body):
                let cleanHeading = try clean(heading)
                let cleanBody = try clean(body)
                if !cleanHeading.isEmpty { chunks.append(cleanHeading) }
                if !cleanBody.isEmpty { chunks.append(cleanBody) }
            case let .auxiliary(child):
                let cleanAux = try clean(child)
                if !cleanAux.isEmpty { chunks.append(cleanAux) }
            }
        }
        return chunks
    }

    private static func sanitizeSingleSlice(
        bytes: [UInt8],
        range: Range<Int>,
        reservedRootID: String?,
        pictures: inout AO3HTMLPictures.Collector
    ) throws -> String {
        let byteCount = range.count
        guard byteCount <= maxRegionBytes else {
            throw SanitizeError.regionTooLarge(byteCount: byteCount, limit: maxRegionBytes)
        }
        return try sanitizeFragmentSlice(
            bytes: bytes, range: range, reservedRootID: reservedRootID, pictures: &pictures
        )
    }

    private static func sanitizeFragmentSlice(
        bytes: [UInt8],
        range: Range<Int>,
        reservedRootID: String?,
        mayBeEmpty: Bool = false,
        pictures: inout AO3HTMLPictures.Collector
    ) throws -> String {
        let fragment = try AO3HTMLDownloadTokenizer.fragment(bytes, range: range)
        let dirtyDocument = try SwiftSoup.parseBodyFragment(fragment)
        guard let dirtyBody = dirtyDocument.body() else { return "" }
        try requireOneRoot(dirtyBody, mayBeEmpty: mayBeEmpty)

        let cleanDocument = Document.createShell("")
        guard let cleanBody = cleanDocument.body() else { return "" }

        try copyAllowlistedTree(
            from: dirtyBody, into: cleanBody, reservedRootID: reservedRootID, pictures: &pictures
        )
        return serializedFragment(cleanBody).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The tokenizer cut this slice as one element. If SwiftSoup reads it as more, or as text
    /// beside one, the two disagree about the file and content could move between regions, so
    /// the file is refused. An element that is dropped whole leaves nothing, which only a slice
    /// that isn't part of a chapter may be.
    private static func requireOneRoot(_ body: Element, mayBeEmpty: Bool) throws {
        let roots = body.children().size()
        guard roots == 1 || (roots == 0 && mayBeEmpty) else { throw SanitizeError.invalidDocumentShape }
        guard roots == 1 else { return }
        for case let text as TextNode in body.getChildNodes() where !text.isBlank() {
            throw SanitizeError.invalidDocumentShape
        }
    }

    /// A saved copy that comes from outside (a backup file), written again around its own text
    /// as `sanitize` writes it, so nothing beside the text comes along. A copy this app saved
    /// comes out as it was. `AO3HTMLBook` checks the text itself, tag by tag.
    static func rebuilt(_ copy: Data) throws -> Data {
        let bytes = Array(copy)
        let layout = try AO3HTMLDownloadRegionScanner.scanDocument(bytes)
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        let chapters = layout.chapterRegions.flatMap { region -> [String] in
            switch region {
            case let .postedChapter(header, body): [text(header.range), text(body.range)]
            case let .singleChapter(heading, body): [text(heading.range), text(body.range)]
            case let .auxiliary(child): [text(child.range)]
            }
        }
        return Data(assembleDocument(
            language: sanitizeLanguageTag(layout.documentLanguage), prefaceXHTML: text(layout.prefaceRange),
            chapterRegionsXHTML: chapters, afterwordXHTML: text(layout.afterwordRange)
        ).utf8)
    }

    private static func assembleDocument(
        language: String?,
        prefaceXHTML: String,
        chapterRegionsXHTML: [String],
        afterwordXHTML: String
    ) -> String {
        let langAttributes = language.map { " lang=\"\($0)\" xml:lang=\"\($0)\"" } ?? ""
        let chaptersBody = chapterRegionsXHTML.joined(separator: "\n")
        let chaptersBlock = chaptersBody.isEmpty
            ? "<div class=\"userstuff\" id=\"chapters\"></div>"
            : "<div class=\"userstuff\" id=\"chapters\">\n\(chaptersBody)\n</div>"

        return """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml"\(langAttributes)>
        <head>
        <meta charset="utf-8" />
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)" />
        <title>\(neutralDocumentTitle)</title>
        </head>
        <body>
        \(prefaceXHTML)
        \(chaptersBlock)
        \(afterwordXHTML)
        </body>
        </html>
        """
    }

    /// Iterative XHTML so a deep but in-cap region cannot recurse through
    /// SwiftSoup's `outerHtmlFast`.
    private static func serializedFragment(_ root: Element) -> String {
        struct Frame {
            let node: Node
            let close: Element?
        }
        var output = ""
        var stack: [Frame] = []
        for child in root.getChildNodes().reversed() {
            stack.append(Frame(node: child, close: nil))
        }
        while let frame = stack.popLast() {
            if let close = frame.close {
                output.append("</")
                output.append(close.tagName())
                output.append(">")
                continue
            }
            if let text = frame.node as? TextNode {
                appendEscaped(text.getWholeText(), into: &output, attribute: false)
                continue
            }
            guard let element = frame.node as? Element else { continue }
            let tag = element.tagName()
            output.append("<")
            output.append(tag)
            if let attributes = element.getAttributes() {
                var pairs: [(String, String)] = []
                for attribute in attributes {
                    pairs.append((attribute.getKey(), attribute.getValue()))
                }
                pairs.sort { $0.0 < $1.0 }
                for pair in pairs {
                    output.append(" ")
                    output.append(pair.0)
                    output.append("=\"")
                    appendEscaped(pair.1, into: &output, attribute: true)
                    output.append("\"")
                }
            }
            let children = element.getChildNodes()
            if children.isEmpty && voidTags.contains(tag) {
                output.append(" />")
                continue
            }
            output.append(">")
            stack.append(Frame(node: element, close: element))
            for child in children.reversed() {
                stack.append(Frame(node: child, close: nil))
            }
        }
        return output
    }

    private static let voidTags: Set<String> = ["br", "col", "hr", "img"]

    private static func appendEscaped(_ value: String, into output: inout String, attribute: Bool) {
        for scalar in value.unicodeScalars {
            // Filter after entity decoding, so raw C0 bytes and numeric
            // references follow the same rule. Keep HTML whitespace.
            if scalar.value < 32, !AO3HTMLDownloadTokenizer.isSpace(UInt8(scalar.value)) { continue }
            switch scalar {
            case "&":
                output.append("&amp;")
            case "<":
                output.append("&lt;")
            case ">":
                output.append("&gt;")
            case "\"" where attribute:
                output.append("&quot;")
            case "\u{00A0}":
                output.append("&#xa0;")
            default:
                output.append(Character(scalar))
            }
        }
    }

    // MARK: - Iterative Allowlist Walk

    private struct WalkFrame {
        let sourceChildren: [Node]
        var nextIndex: Int
        let destination: Element
        let isTopLevelSlice: Bool
        /// Depth of `destination` in the cleaned tree. The slice root is 0.
        let depth: Int
    }

    private static func copyAllowlistedTree(
        from dirtyRoot: Element,
        into cleanRoot: Element,
        reservedRootID: String?,
        pictures: inout AO3HTMLPictures.Collector
    ) throws {
        var stack: [WalkFrame] = [
            WalkFrame(
                sourceChildren: dirtyRoot.getChildNodes(),
                nextIndex: 0,
                destination: cleanRoot,
                isTopLevelSlice: true,
                depth: 0
            )
        ]

        while !stack.isEmpty {
            let topIndex = stack.count - 1
            guard stack[topIndex].nextIndex < stack[topIndex].sourceChildren.count else {
                stack.removeLast()
                continue
            }
            let node = stack[topIndex].sourceChildren[stack[topIndex].nextIndex]
            stack[topIndex].nextIndex += 1
            let destination = stack[topIndex].destination
            let isTopLevel = stack[topIndex].isTopLevelSlice

            if let textNode = node as? TextNode {
                try destination.appendChild(TextNode(textNode.getWholeTextUTF8(), []))
                continue
            }

            guard let element = node as? Element else { continue }
            let tag = element.tagName().lowercased()

            if mediaTags.contains(tag) {
                let attributes = Attributes()
                try attributes.put("class", missingMediaClass)
                try destination.appendChild(Element(try SwiftSoup.Tag.valueOf("span"), [], attributes))
                continue
            }
            if droppedSubtreeTags.contains(tag) { continue }
            if tag == "img" {
                if let name = pictures.name(forSource: (try? element.attr("src")) ?? "") {
                    try appendPicture(element, named: name, into: destination)
                } else {
                    try appendReplacementForImage(element, into: destination)
                }
                continue
            }
            if allowedTags.contains(tag) {
                let childDepth = stack[topIndex].depth + 1
                guard childDepth <= maxMarkupDepth else {
                    throw SanitizeError.markupTooDeep(depthLimit: maxMarkupDepth)
                }
                let allowedRootID = isTopLevel ? reservedRootID : nil
                let cleanAttributes = try buildSortedAttributes(
                    for: element,
                    tag: tag,
                    allowedReservedID: allowedRootID
                )
                let cleanElement = Element(try SwiftSoup.Tag.valueOf(tag), [], cleanAttributes)
                try destination.appendChild(cleanElement)
                let children = element.getChildNodes()
                if !children.isEmpty {
                    stack.append(WalkFrame(
                        sourceChildren: children,
                        nextIndex: 0,
                        destination: cleanElement,
                        isTopLevelSlice: false,
                        depth: childDepth
                    ))
                }
            } else if !isTopLevel {
                // Unknown tags inside an allowlisted parent unwrap so `<font>` keeps
                // its text. At the slice root, unwrapping would hoist a nested
                // `div.meta.group` + `div.userstuff` into `#chapters` and let `decide`
                // replace a previous copy.
                let children = element.getChildNodes()
                if !children.isEmpty {
                    stack.append(WalkFrame(
                        sourceChildren: children,
                        nextIndex: 0,
                        destination: destination,
                        isTopLevelSlice: false,
                        depth: stack[topIndex].depth
                    ))
                }
            }
        }
    }

    /// The picture as AO3 wrote it, with our file's name in place of the address.
    private static func appendPicture(_ image: Element, named name: String, into destination: Element) throws {
        let attributes = try buildSortedAttributes(for: image, tag: "img", allowedReservedID: nil)
        try attributes.put("src", name)
        // An empty description says "decorative"; a missing one has VoiceOver read the name.
        if !attributes.hasKeyIgnoreCase(key: "alt") { try attributes.put("alt", "") }
        try destination.appendChild(Element(try SwiftSoup.Tag.valueOf("img"), [], attributes))
    }

    private static func appendReplacementForImage(_ image: Element, into destination: Element) throws {
        let rawAlt = (try? image.attr("alt")) ?? ""
        let trimmedAlt = rawAlt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlt.isEmpty else { return }
        let attributes = Attributes()
        try attributes.put("class", missingImageClass)
        let span = Element(try SwiftSoup.Tag.valueOf("span"), [], attributes)
        _ = try span.text(trimmedAlt)
        try destination.appendChild(span)
    }

    // MARK: - Element & Attribute Allowlists

    /// `Sanitize::Config::ARCHIVE[:elements]` minus `img` (`sanitizer_config.rb:6-11` @ 212662125),
    /// which `copyAllowlistedTree` handles before it looks here.
    static let allowedTags: Set<String> = [
        "a", "abbr", "acronym", "address", "b", "big", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn",
        "div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5",
        "h6", "hr", "i", "ins", "kbd", "li", "ol", "p", "pre", "q", "rp", "rt", "ruby",
        "s", "samp", "small", "span", "strike", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var"
    ]

    /// Non-prose / active / form / media / foreign-content elements dropped with all children.
    static let droppedSubtreeTags: Set<String> = [
        "applet", "audio", "base", "button", "canvas", "datalist", "embed", "form",
        "frame", "frameset", "head", "iframe", "input", "link", "marquee", "math",
        "meta", "noembed", "noframes", "noscript", "object", "optgroup", "option",
        "output", "param", "plaintext", "portal", "script", "select", "source", "style", "svg",
        "template", "textarea", "title", "track", "video", "xmp"
    ]

    /// The dropped ones a reader would miss: something played or showed here.
    static let mediaTags: Set<String> = ["audio", "embed", "iframe", "object", "video"]

    private static let globalAttributes: Set<String> = [
        "align", "class", "dir", "id", "lang", "title"
    ]

    private static let tagAttributes: [String: Set<String>] = [
        "a": ["href", "name", "rel"],
        "blockquote": ["cite"],
        "col": ["span", "width"],
        "colgroup": ["span", "width"],
        "details": ["open"],
        "hr": ["align", "width"],
        // Not `src`, which only `appendPicture` writes.
        "img": ["alt", "border", "height", "width"],
        "ol": ["start", "type"],
        "q": ["cite"],
        "table": ["border", "summary", "width"],
        "td": ["abbr", "axis", "colspan", "height", "rowspan", "width"],
        "th": ["abbr", "axis", "colspan", "height", "rowspan", "scope", "width"],
        "ul": ["type"]
    ]

    private static let reservedTopLevelIDs: Set<String> = ["preface", "chapters", "afterword"]

    fileprivate static let archiveRoutePrefixes: Set<String> = [
        "admin_posts", "archive_faqs", "bookmarks", "chapters", "collections", "comments",
        "external_works", "fandoms", "gifts", "languages", "media", "people",
        "prompts", "series", "skins", "tag_sets", "tags", "users", "works"
    ]
}

// MARK: - Attribute & Link Policy

nonisolated extension AO3HTMLDownloadSanitizer {
    fileprivate static func buildSortedAttributes(
        for element: Element,
        tag: String,
        allowedReservedID: String?
    ) throws -> Attributes {
        guard let sourceAttributes = element.getAttributes() else {
            return Attributes()
        }
        let perTag = tagAttributes[tag] ?? []
        var accepted: [(key: String, value: String)] = []

        for attribute in sourceAttributes {
            let key = attribute.getKey().lowercased()
            guard !key.hasPrefix("on"),
                  key != "style",
                  !key.hasPrefix("data-"),
                  globalAttributes.contains(key) || perTag.contains(key)
            else { continue }

            if let sanitizedValue = sanitizeAttributeValue(
                key: key,
                rawValue: attribute.getValue(),
                allowedReservedID: allowedReservedID
            ) {
                accepted.append((key: key, value: sanitizedValue))
            }
        }

        accepted.sort { $0.key < $1.key }
        let destination = Attributes()
        for pair in accepted {
            try destination.put(pair.key, pair.value)
        }
        return destination
    }

    private static func sanitizeAttributeValue(
        key: String,
        rawValue: String,
        allowedReservedID: String?
    ) -> String? {
        switch key {
        case "class":
            return sanitizeClassList(rawValue)
        case "id":
            // Never turn a padded identifier into a structural endnotes marker.
            guard isValidIdentifier(rawValue) else { return nil }
            if reservedTopLevelIDs.contains(rawValue.lowercased()), rawValue != allowedReservedID {
                return nil
            }
            return rawValue
        case "name":
            // An author's footnote. Links lead to it, so it keeps every name one can follow.
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return ReaderAnchor.isPlain(trimmed) ? trimmed : nil
        case "href", "cite":
            return sanitizeLinkTarget(rawValue)
        case "open":
            return "open"
        case "rel":
            return sanitizeRelTokens(rawValue)
        case "lang":
            return sanitizeLanguageTag(rawValue)
        case "alt":
            // One line, as the description reads when it stands in the text.
            return stripControlCharacters(rawValue.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        default:
            return stripControlCharacters(rawValue)
        }
    }

    /// `UserClassSanitizer#valid_class?` (`user_class_sanitizer.rb:30-38` @ 212662125).
    /// `kudos-missing-image` is a legal author class, and SwiftSoup matches it
    /// without regard to case. Keeping any casing would drop that prose from the
    /// chapter hash. `appendReplacementForImage` is the only writer of the token, and
    /// `copyAllowlistedTree` of the one for players.
    private static func sanitizeClassList(_ rawValue: String) -> String? {
        var result = ""
        let bytes = rawValue.utf8
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(where: AO3HTMLDownloadTokenizer.isSpace) ?? bytes.endIndex
            let token = String(decoding: bytes[start..<end], as: UTF8.self)
            if isValidIdentifier(token), ![missingImageClass, missingMediaClass].contains(token.lowercased()) {
                if !result.isEmpty { result.append(" ") }
                result.append(token)
            }
            if end == bytes.endIndex { break }
            start = bytes.index(after: end)
        }
        return result.isEmpty ? nil : result
    }

    private static func sanitizeRelTokens(_ rawValue: String) -> String? {
        let tokens = rawValue
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }
            .filter { token in
                !token.isEmpty && token.utf8.allSatisfy { byte in
                    (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D
                }
            }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    fileprivate static func sanitizeLanguageTag(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 35 else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard !parts.isEmpty, let first = parts.first,
              (2...8).contains(first.count),
              first.utf8.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) })
        else { return nil }
        for subtag in parts.dropFirst() {
            guard (1...8).contains(subtag.count),
                  subtag.utf8.allSatisfy({ byte in
                      (byte >= 0x41 && byte <= 0x5A)
                          || (byte >= 0x61 && byte <= 0x7A)
                          || (byte >= 0x30 && byte <= 0x39)
                  })
            else { return nil }
        }
        return trimmed
    }

    private static func isValidIdentifier(_ value: String) -> Bool {
        var iterator = value.utf8.makeIterator()
        guard let first = iterator.next(),
              (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
        else { return false }
        while let byte = iterator.next() {
            let isAllowed = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x5F
                || byte == 0x2D
            if !isAllowed { return false }
        }
        return true
    }

    private static func stripControlCharacters(_ rawValue: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(rawValue.unicodeScalars.count)
        for scalar in rawValue.unicodeScalars {
            if scalar.value >= 0x20 && scalar.value != 0x7F {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Whether a start tag is one `serializedFragment` can have written: an allowed
    /// element, only its allowed attributes, and only links the link policy lets through.
    /// The reader checks a stored file with it before showing it.
    static func writes(startTag: ArraySlice<UInt8>) -> Bool {
        let space = UInt8(ascii: " "), quote = UInt8(ascii: "\"")
        guard startTag.first == UInt8(ascii: "<"), startTag.last == UInt8(ascii: ">") else { return false }
        var rest = startTag.dropFirst().dropLast()
        if rest.last == UInt8(ascii: "/") { rest = rest.dropLast(rest.dropLast().last == space ? 2 : 1) }
        let tag = String(decoding: rest.prefix { $0 != space }, as: UTF8.self)
        guard allowedTags.contains(tag) || tag == "img" else { return false }
        rest = rest.drop { $0 != space }
        while !rest.isEmpty {
            rest = rest.dropFirst()
            guard let equals = rest.firstIndex(of: UInt8(ascii: "=")) else { return false }
            let key = String(decoding: rest[..<equals], as: UTF8.self)
            let isPictureName = tag == "img" && key == "src"
            guard isPictureName || globalAttributes.contains(key) || tagAttributes[tag]?.contains(key) == true,
                  rest[equals...].dropFirst().first == quote else { return false }
            let value = rest[equals...].dropFirst(2)
            guard let end = value.firstIndex(of: quote) else { return false }
            if isPictureName, !AO3HTMLPictures.isName(String(decoding: value[..<end], as: UTF8.self)) { return false }
            if key == "href" || key == "cite" {
                let link = String(decoding: value[..<end], as: UTF8.self)
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&#xa0;", with: "\u{A0}")
                    .replacingOccurrences(of: "&amp;", with: "&")
                guard sanitizeLinkTarget(link) == link else { return false }
            }
            rest = value[end...].dropFirst()
            guard rest.isEmpty || rest.first == space else { return false }
        }
        return true
    }

    static func sanitizeLinkTarget(_ rawValue: String) -> String? {
        // A space inside an address is written as a browser sends it.
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "%20")
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F })
        else { return nil }

        if trimmed.hasPrefix("#") {
            return trimmed.count >= 2 ? trimmed : nil
        }

        if let scheme = extractURIScheme(from: trimmed) {
            guard scheme == "http" || scheme == "https",
                  let components = URLComponents(string: trimmed),
                  let host = components.host,
                  !host.isEmpty
            else { return nil }
            return trimmed
        }

        return isAllowedArchivePath(trimmed) ? trimmed : nil
    }

    private static func extractURIScheme(from value: String) -> String? {
        var schemeBytes: [UInt8] = []
        for byte in value.utf8 {
            if byte == 0x3A { // ':'
                guard !schemeBytes.isEmpty,
                      let rawScheme = String(bytes: schemeBytes, encoding: .utf8)
                else { return nil }
                return rawScheme.lowercased()
            }
            if byte == 0x2F || byte == 0x3F || byte == 0x23 {
                return nil
            }
            let isAlpha = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            let isContinuation = isAlpha || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2B || byte == 0x2D || byte == 0x2E
            if schemeBytes.isEmpty ? !isAlpha : !isContinuation {
                return nil
            }
            schemeBytes.append(byte)
        }
        return nil
    }

    private static func isAllowedArchivePath(_ value: String) -> Bool {
        guard value.hasPrefix("/"),
              !value.hasPrefix("//"),
              !value.contains("\\"),
              let components = URLComponents(string: value),
              components.scheme == nil,
              components.host == nil
        else { return false }

        let rawSegments = components.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        var nonEmptySegments: [String] = []
        for segmentSlice in rawSegments {
            let rawSegment = String(segmentSlice)
            if rawSegment == "." || rawSegment == ".." { return false }
            let decoded = rawSegment.removingPercentEncoding ?? rawSegment
            if decoded == "." || decoded == ".." || decoded.contains("/") || decoded.contains("\\") {
                return false
            }
            if !rawSegment.isEmpty {
                nonEmptySegments.append(rawSegment)
            }
        }
        guard let first = nonEmptySegments.first,
              archiveRoutePrefixes.contains(first)
        else { return false }
        return nonEmptySegments.count >= 2 || components.query != nil
    }
}
