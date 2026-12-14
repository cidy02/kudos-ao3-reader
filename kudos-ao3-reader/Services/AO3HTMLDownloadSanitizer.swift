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
    static let maxRegionBytes = 16 * 1024 * 1024
    /// SwiftSoup serializes with recursion (`Node.outerHtmlFast`). A region under
    /// the byte cap can still be tens of thousands of nested tags. Reject before
    /// the DOM is built; real chapters are far shallower than this.
    static let maxMarkupDepth = 64
    static let neutralDocumentTitle = "Kudos"
    static let missingImageClass = "kudos-missing-image"
    static let contentSecurityPolicy =
        "default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; "
        + "font-src data:; img-src 'none'; media-src 'none'; frame-src 'none'; "
        + "connect-src 'none'; script-src 'none'"

    enum SanitizeError: LocalizedError, Equatable, Sendable {
        case emptyDocument
        case documentTooLarge(byteCount: Int, limit: Int)
        case regionTooLarge(byteCount: Int, limit: Int)
        case markupTooDeep(depthLimit: Int)
        case invalidUTF8
        case invalidDocumentShape

        var errorDescription: String? {
            switch self {
            case .emptyDocument:
                "The HTML download is empty."
            case .documentTooLarge:
                "The HTML download exceeds the 64 MiB limit."
            case .regionTooLarge:
                "A chapter or section in the HTML download exceeds the 16 MiB limit."
            case .markupTooDeep:
                "The HTML download nests markup too deeply."
            case .invalidUTF8:
                "The HTML download is not valid UTF-8 text."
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
            reservedRootID: "preface"
        )
        let sanitizedChapters = try sanitizeChapterRegions(
            bytes: bytes,
            regions: layout.chapterRegions
        )
        let sanitizedAfterword = try sanitizeSingleSlice(
            bytes: bytes,
            range: layout.afterwordRange,
            reservedRootID: "afterword"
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
        regions: [AO3HTMLDownloadChapterRegion]
    ) throws -> [String] {
        var chunks: [String] = []
        chunks.reserveCapacity(regions.count * 2)
        for region in regions {
            let regionByteCount = region.totalByteCount
            guard regionByteCount <= maxRegionBytes else {
                throw SanitizeError.regionTooLarge(byteCount: regionByteCount, limit: maxRegionBytes)
            }
            switch region {
            case let .postedChapter(header, body):
                let cleanHeader = try sanitizeFragmentSlice(bytes: bytes, range: header.range, reservedRootID: nil)
                let cleanBody = try sanitizeFragmentSlice(bytes: bytes, range: body.range, reservedRootID: nil)
                if !cleanHeader.isEmpty { chunks.append(cleanHeader) }
                if !cleanBody.isEmpty { chunks.append(cleanBody) }
            case let .singleChapter(heading, body):
                let cleanHeading = try sanitizeFragmentSlice(bytes: bytes, range: heading.range, reservedRootID: nil)
                let cleanBody = try sanitizeFragmentSlice(bytes: bytes, range: body.range, reservedRootID: nil)
                if !cleanHeading.isEmpty { chunks.append(cleanHeading) }
                if !cleanBody.isEmpty { chunks.append(cleanBody) }
            case let .auxiliary(child):
                let cleanAux = try sanitizeFragmentSlice(bytes: bytes, range: child.range, reservedRootID: nil)
                if !cleanAux.isEmpty { chunks.append(cleanAux) }
            }
        }
        return chunks
    }

    private static func sanitizeSingleSlice(
        bytes: [UInt8],
        range: Range<Int>,
        reservedRootID: String?
    ) throws -> String {
        let byteCount = range.count
        guard byteCount <= maxRegionBytes else {
            throw SanitizeError.regionTooLarge(byteCount: byteCount, limit: maxRegionBytes)
        }
        return try sanitizeFragmentSlice(bytes: bytes, range: range, reservedRootID: reservedRootID)
    }

    private static func sanitizeFragmentSlice(
        bytes: [UInt8],
        range: Range<Int>,
        reservedRootID: String?
    ) throws -> String {
        guard let sliceString = String(bytes: bytes[range], encoding: .utf8) else {
            throw SanitizeError.invalidUTF8
        }
        guard !markupNestingExceedsLimit(sliceString) else {
            throw SanitizeError.markupTooDeep(depthLimit: maxMarkupDepth)
        }
        let dirtyDocument = try SwiftSoup.parseBodyFragment(sliceString)
        guard let dirtyBody = dirtyDocument.body() else { return "" }

        let cleanDocument = Document.createShell("")
        guard let cleanBody = cleanDocument.body() else { return "" }

        try copyAllowlistedTree(from: dirtyBody, into: cleanBody, reservedRootID: reservedRootID)
        return serializedFragment(cleanBody).trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static let voidTags: Set<String> = ["br", "col", "hr"]

    private static func appendEscaped(_ value: String, into output: inout String, attribute: Bool) {
        for scalar in value.unicodeScalars {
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

    /// True when HTML5 open-element depth exceeds `maxMarkupDepth`.
    /// Runs on the bytes, before `parseBodyFragment`, so the DOM and the
    /// serializer are never built for that input.
    ///
    /// A quote starts an attribute value only right after `=`. Comments end at
    /// `-->`, `<!-->`, `<!--->`, and `--!>`. Raw-text elements hide their
    /// contents. A scan that runs off the end of a tag, comment, or declaration
    /// rejects: it must not report the rest as allowed. `plaintext` stops the
    /// scan. Formatting tags popped by another end tag stay in the depth count
    /// until their own end tag, because HTML reopens them in the next paragraph.
    static func markupNestingExceedsLimit(_ html: String) -> Bool {
        let bytes = Array(html.utf8)
        let count = bytes.count
        var stack: [String] = []
        var formattingCarry: [String: Int] = [:]
        var formattingExtra = 0
        var index = 0
        while index < count {
            guard bytes[index] == 0x3C, index + 1 < count else {
                index += 1
                continue
            }
            switch skipNonTagMarkup(bytes, from: index) {
            case .notMarkup:
                break
            case let .skipped(next):
                index = next
                continue
            case .ranOffEnd:
                return true
            }
            let closing = bytes[index + 1] == 0x2F
            let nameStart = index + (closing ? 2 : 1)
            guard nameStart < count, isASCIIAlpha(bytes[nameStart]) else {
                index += 1
                continue
            }
            var nameEnd = nameStart + 1
            while nameEnd < count, isTagNameByte(bytes[nameEnd]) {
                nameEnd += 1
            }
            let name = asciiLowercased(bytes[nameStart..<nameEnd])
            guard let tagEnd = scanToTagEnd(bytes, from: nameEnd) else { return true }
            index = tagEnd
            if closing {
                let removed = popEndTag(name, stack: &stack)
                noteFormattingPops(
                    removed: removed,
                    ownEndTag: name,
                    carry: &formattingCarry,
                    extra: &formattingExtra
                )
                if stack.count + formattingExtra > maxMarkupDepth { return true }
                continue
            }
            let implied = implyEndTagsBeforeStart(name, stack: &stack)
            noteFormattingPops(
                removed: implied,
                ownEndTag: nil,
                carry: &formattingCarry,
                extra: &formattingExtra
            )
            if name == "plaintext" {
                return !stack.isEmpty || formattingExtra > 0
            }
            if rawTextDepthTags.contains(name) {
                stack.append(name)
                if stack.count + formattingExtra > maxMarkupDepth { return true }
                switch skipRawText(name, bytes, from: index) {
                case let .ended(end):
                    if stack.last == name { stack.removeLast() }
                    index = end
                    continue
                case .textToEnd:
                    return false
                case .ranOffEnd:
                    return true
                }
            }
            if depthVoidTags.contains(name) { continue }
            if pushOpenElement(name, stack: &stack, extra: formattingExtra) { return true }
        }
        return false
    }

    private static let depthVoidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "source", "track", "wbr"
    ]

    /// Contents are text until the matching end tag. `plaintext` is handled apart:
    /// it runs to the end of the file.
    private static let rawTextDepthTags: Set<String> = [
        "iframe", "noembed", "noframes", "script", "style", "textarea", "title", "xmp"
    ]

    /// HTML5 active formatting elements. Popped by another tag, they are reopened.
    private static let formattingTags: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike",
        "strong", "tt", "u"
    ]

    /// HTML "special" category, minus a few obsolete names this scanner never sees.
    /// A formatting end tag (`</span>`) must not pop through one of these.
    private static let specialTags: Set<String> = [
        "address", "area", "article", "aside", "base", "blockquote", "br", "button",
        "caption", "center", "col", "colgroup", "dd", "details", "dir", "div", "dl",
        "dt", "embed", "fieldset", "figcaption", "figure", "footer", "form", "h1",
        "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html",
        "iframe", "img", "input", "li", "link", "listing", "main", "marquee", "menu",
        "meta", "nav", "object", "ol", "p", "pre", "script", "section", "select",
        "style", "summary", "table", "tbody", "td", "template", "textarea", "tfoot",
        "th", "thead", "title", "tr", "ul"
    ]

    /// Stops an `li` / `dt` / `dd` adoption walk. `address`, `div`, and `p` do not.
    private static let listItemWalkStops: Set<String> = specialTags.subtracting(["address", "div", "p"])

    private static let inScopeStops: Set<String> = [
        "applet", "caption", "html", "marquee", "object", "table", "td", "template", "th"
    ]

    private static let buttonScopeStops: Set<String> = inScopeStops.union(["button"])

    private static let listItemScopeStops: Set<String> = inScopeStops.union(["ol", "ul"])

    private static let tableScopeStops: Set<String> = ["html", "table", "template"]

    /// Start tags that close a `p` in button scope before they are inserted.
    private static let closesOpenParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "dd", "details",
        "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "li",
        "listing", "main", "menu", "nav", "ol", "p", "pre", "section", "summary",
        "table", "ul"
    ]

    /// Container end tags pop through phrasing content. Formatting end tags do not
    /// cross `specialTags`.
    private static let blockEndTags: Set<String> = specialTags
        .subtracting(depthVoidTags)
        .subtracting(rawTextDepthTags)
        .subtracting(["title", "textarea", "head"])

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isTagNameByte(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D || byte == 0x3A
    }

    private enum MarkupSkip {
        case notMarkup
        case skipped(Int)
        case ranOffEnd
    }

    /// Comment, CDATA, doctype, or processing instruction. `<!` and `<?` end at
    /// the first `>`, quotes included. A comment also ends at `<!-->`, `<!--->`,
    /// and `--!>`. Running off the end is `.ranOffEnd`, not a skip to EOF.
    private static func skipNonTagMarkup(_ bytes: [UInt8], from index: Int) -> MarkupSkip {
        let marker = bytes[index + 1]
        if marker == 0x3F {
            guard let end = endAtFirstGreaterThan(bytes, from: index + 2) else { return .ranOffEnd }
            return .skipped(end)
        }
        guard marker == 0x21 else { return .notMarkup }
        let count = bytes.count
        if index + 3 < count, bytes[index + 2] == 0x2D, bytes[index + 3] == 0x2D {
            guard let end = endOfHTMLComment(bytes, from: index + 4) else { return .ranOffEnd }
            return .skipped(end)
        }
        let cdataPrefix: [UInt8] = [0x5B, 0x63, 0x64, 0x61, 0x74, 0x61, 0x5B]
        if hasCaseInsensitivePrefix(bytes, at: index + 2, prefix: cdataPrefix) {
            var cursor = index + 2 + cdataPrefix.count
            while cursor + 2 < count {
                if bytes[cursor] == 0x5D, bytes[cursor + 1] == 0x5D, bytes[cursor + 2] == 0x3E {
                    return .skipped(cursor + 3)
                }
                cursor += 1
            }
            return .ranOffEnd
        }
        guard let end = endAtFirstGreaterThan(bytes, from: index + 2) else { return .ranOffEnd }
        return .skipped(end)
    }

    /// Index just after `>`. Nil when the declaration never closes.
    private static func endAtFirstGreaterThan(_ bytes: [UInt8], from start: Int) -> Int? {
        var cursor = start
        while cursor < bytes.count {
            if bytes[cursor] == 0x3E { return cursor + 1 }
            cursor += 1
        }
        return nil
    }

    /// `contentStart` is the first byte after `<!--`.
    private static func endOfHTMLComment(_ bytes: [UInt8], from contentStart: Int) -> Int? {
        let count = bytes.count
        if contentStart < count, bytes[contentStart] == 0x3E { return contentStart + 1 }
        if contentStart + 1 < count,
           bytes[contentStart] == 0x2D,
           bytes[contentStart + 1] == 0x3E {
            return contentStart + 2
        }
        var cursor = contentStart
        while cursor < count {
            if bytes[cursor] == 0x2D, cursor + 1 < count, bytes[cursor + 1] == 0x2D {
                if cursor + 2 < count, bytes[cursor + 2] == 0x3E { return cursor + 3 }
                if cursor + 3 < count,
                   bytes[cursor + 2] == 0x21,
                   bytes[cursor + 3] == 0x3E {
                    return cursor + 4
                }
            }
            cursor += 1
        }
        return nil
    }

    /// Index just after the tag's `>`, or nil when the tag never closes.
    /// A quote starts a value only immediately after `=` (optional whitespace).
    private static func scanToTagEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var cursor = start
        let count = bytes.count
        while cursor < count {
            cursor = skipDepthSpace(bytes, from: cursor)
            guard cursor < count else { return nil }
            if bytes[cursor] == 0x3E { return cursor + 1 }
            if bytes[cursor] == 0x2F {
                cursor += 1
                continue
            }
            while cursor < count {
                let byte = bytes[cursor]
                if isDepthWhitespace(byte) || byte == 0x3D || byte == 0x3E || byte == 0x2F { break }
                cursor += 1
            }
            let equalsAt = skipDepthSpace(bytes, from: cursor)
            guard equalsAt < count, bytes[equalsAt] == 0x3D else {
                cursor = equalsAt
                continue
            }
            var valueAt = skipDepthSpace(bytes, from: equalsAt + 1)
            guard valueAt < count else { return nil }
            let quote = bytes[valueAt]
            if quote == 0x22 || quote == 0x27 {
                valueAt += 1
                while valueAt < count, bytes[valueAt] != quote { valueAt += 1 }
                guard valueAt < count else { return nil }
                cursor = valueAt + 1
                continue
            }
            cursor = valueAt
            while cursor < count, !isDepthWhitespace(bytes[cursor]), bytes[cursor] != 0x3E {
                cursor += 1
            }
        }
        return nil
    }

    private enum RawSkip {
        /// Index just after the end tag.
        case ended(Int)
        /// No end tag. The rest of the file is text.
        case textToEnd
        /// An end tag started and never reached `>`.
        case ranOffEnd
    }

    private static func skipRawText(_ tag: String, _ bytes: [UInt8], from contentStart: Int) -> RawSkip {
        let count = bytes.count
        let closing = Array("</\(tag)".utf8)
        var cursor = contentStart
        while cursor + closing.count <= count {
            if bytes[cursor] == 0x3C, hasCaseInsensitivePrefix(bytes, at: cursor, prefix: closing) {
                let afterName = cursor + closing.count
                if afterName >= count { return .ranOffEnd }
                let next = bytes[afterName]
                if next == 0x3E || next == 0x2F || isDepthWhitespace(next) {
                    guard let end = scanToTagEnd(bytes, from: afterName) else { return .ranOffEnd }
                    return .ended(end)
                }
            }
            cursor += 1
        }
        return .textToEnd
    }

    private static func implyEndTagsBeforeStart(_ name: String, stack: inout [String]) -> [String] {
        var removed: [String] = []
        switch name {
        case "li":
            removed += popThrough(["li"], stops: listItemWalkStops, stack: &stack)
        case "dd", "dt":
            removed += popThrough(["dd", "dt"], stops: listItemWalkStops, stack: &stack)
        case "td", "th":
            removed += popThrough(["td", "th"], stops: tableScopeStops, stack: &stack)
        case "tr":
            removed += popThrough(["tr"], stops: tableScopeStops, stack: &stack)
        default:
            break
        }
        if closesOpenParagraph.contains(name) {
            removed += popThrough(["p"], stops: buttonScopeStops, stack: &stack)
        }
        return removed
    }

    private static func popEndTag(_ name: String, stack: inout [String]) -> [String] {
        switch name {
        case "p":
            return popThrough(["p"], stops: buttonScopeStops, stack: &stack)
        case "li":
            return popThrough(["li"], stops: listItemScopeStops, stack: &stack)
        case "dd", "dt":
            return popThrough(["dd", "dt"], stops: inScopeStops, stack: &stack)
        case "td", "th", "tr":
            return popThrough([name], stops: tableScopeStops, stack: &stack)
        case let other where blockEndTags.contains(other):
            return popThrough([other], stops: inScopeStops, stack: &stack)
        default:
            return popThrough([name], stops: specialTags, stack: &stack)
        }
    }

    /// Pops `names` and everything above it. A tag in `stops` hides any match
    /// below it, so an unmatched `</x>` does not pop a `span`. The matched tag
    /// is first in the returned list.
    private static func popThrough(
        _ names: Set<String>,
        stops: Set<String>,
        stack: inout [String]
    ) -> [String] {
        var index = stack.count - 1
        while index >= 0 {
            let tag = stack[index]
            if names.contains(tag) {
                let removed = Array(stack[index...])
                stack.removeSubrange(index..<stack.count)
                return removed
            }
            if stops.contains(tag) { return [] }
            index -= 1
        }
        return []
    }

    /// `td` / `th` directly under `table` imply `tbody` and `tr`. `tr` implies
    /// `tbody`. Returns whether the open-element depth then passes the cap.
    private static func pushOpenElement(_ name: String, stack: inout [String], extra: Int) -> Bool {
        if stack.last == "table" {
            if name == "td" || name == "th" {
                stack.append("tbody")
                if stack.count + extra > maxMarkupDepth { return true }
                stack.append("tr")
                if stack.count + extra > maxMarkupDepth { return true }
            } else if name == "tr" {
                stack.append("tbody")
                if stack.count + extra > maxMarkupDepth { return true }
            }
        }
        stack.append(name)
        return stack.count + extra > maxMarkupDepth
    }

    /// Formatting tags above the matched element were closed by someone else.
    /// `ownEndTag` clears that tag's carried count: its own end tag arrived.
    private static func noteFormattingPops(
        removed: [String],
        ownEndTag: String?,
        carry: inout [String: Int],
        extra: inout Int
    ) {
        let implied = ownEndTag == nil ? ArraySlice(removed) : removed.dropFirst()
        for tag in implied where formattingTags.contains(tag) {
            carry[tag, default: 0] += 1
            extra += 1
        }
        if let ownEndTag, formattingTags.contains(ownEndTag) {
            extra -= carry[ownEndTag] ?? 0
            carry[ownEndTag] = 0
        }
    }

    private static func skipDepthSpace(_ bytes: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor < bytes.count, isDepthWhitespace(bytes[cursor]) {
            cursor += 1
        }
        return cursor
    }

    private static func asciiLowercased(_ slice: ArraySlice<UInt8>) -> String {
        var lowered: [UInt8] = []
        lowered.reserveCapacity(slice.count)
        for byte in slice {
            lowered.append((byte >= 0x41 && byte <= 0x5A) ? byte + 32 : byte)
        }
        return String(bytes: lowered, encoding: .utf8) ?? ""
    }

    private static func hasCaseInsensitivePrefix(
        _ bytes: [UInt8],
        at offset: Int,
        prefix: [UInt8]
    ) -> Bool {
        guard offset >= 0, offset + prefix.count <= bytes.count else { return false }
        for index in 0..<prefix.count {
            let byte = bytes[offset + index]
            let lowered = (byte >= 0x41 && byte <= 0x5A) ? byte + 32 : byte
            if lowered != prefix[index] { return false }
        }
        return true
    }

    private static func isDepthWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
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
        reservedRootID: String?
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

            if droppedSubtreeTags.contains(tag) { continue }
            if tag == "img" {
                try appendReplacementForImage(element, into: destination)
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

    /// `Sanitize::Config::ARCHIVE[:elements]` minus `img` (`sanitizer_config.rb:6-11` @ 212662125).
    private static let allowedTags: Set<String> = [
        "a", "abbr", "acronym", "address", "b", "big", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn",
        "div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5",
        "h6", "hr", "i", "ins", "kbd", "li", "ol", "p", "pre", "q", "rp", "rt", "ruby",
        "s", "samp", "small", "span", "strike", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var"
    ]

    /// Non-prose / active / form / media / foreign-content elements dropped with all children.
    private static let droppedSubtreeTags: Set<String> = [
        "applet", "audio", "base", "button", "canvas", "datalist", "embed", "form",
        "frame", "frameset", "head", "iframe", "input", "link", "marquee", "math",
        "meta", "noembed", "noframes", "noscript", "object", "optgroup", "option",
        "output", "plaintext", "portal", "script", "select", "source", "style", "svg",
        "template", "textarea", "title", "track", "video", "xmp"
    ]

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
        "ol": ["start", "type"],
        "q": ["cite"],
        "table": ["border", "summary", "width"],
        "td": ["abbr", "axis", "colspan", "height", "rowspan", "width"],
        "th": ["abbr", "axis", "colspan", "height", "rowspan", "scope", "width"],
        "ul": ["type"]
    ]

    private static let reservedTopLevelIDs: Set<String> = ["preface", "chapters", "afterword"]

    fileprivate static let archiveRoutePrefixes: Set<String> = [
        "admin_posts", "bookmarks", "chapters", "collections", "comments",
        "external_works", "fandoms", "gifts", "languages", "media", "people",
        "series", "skins", "tag_sets", "tags", "users", "works"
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
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidIdentifier(trimmed) else { return nil }
            if reservedTopLevelIDs.contains(trimmed.lowercased()), trimmed != allowedReservedID {
                return nil
            }
            return trimmed
        case "name":
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return isValidIdentifier(trimmed) ? trimmed : nil
        case "href", "cite":
            return sanitizeLinkTarget(rawValue)
        case "open":
            return "open"
        case "rel":
            return sanitizeRelTokens(rawValue)
        case "lang":
            return sanitizeLanguageTag(rawValue)
        default:
            return stripControlCharacters(rawValue)
        }
    }

    /// `UserClassSanitizer#valid_class?` (`user_class_sanitizer.rb:30-38` @ 212662125).
    /// `kudos-missing-image` is a legal author class, and SwiftSoup matches it
    /// without regard to case. Keeping any casing would drop that prose from the
    /// chapter hash. `appendReplacementForImage` is the only writer of the token.
    private static func sanitizeClassList(_ rawValue: String) -> String? {
        let validTokens = rawValue
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { isValidIdentifier($0) && $0.lowercased() != missingImageClass }
        return validTokens.isEmpty ? nil : validTokens.joined(separator: " ")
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

    static func sanitizeLinkTarget(_ rawValue: String) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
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
