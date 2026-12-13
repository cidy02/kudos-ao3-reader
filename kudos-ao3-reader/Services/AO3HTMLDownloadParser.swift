import CryptoKit
import Foundation
import SwiftSoup

/// Builds the posted-chapter index of an AO3 HTML download by walking only the
/// direct children of `#chapters` one region at a time (`docs/html-library/DESIGN.md`,
/// "Sanitiser and chapter index").
///
/// Template contract: otwcode/otwarchive @ 212662125 `app/views/downloads/show.html.erb`
/// and `app/views/downloads/_download_chapter.html.erb`.
nonisolated enum AO3HTMLDownloadParser {
    /// Persisted chapter-index entry (`htmlChapterIndexJSON`). Does not store the
    /// chapter plain text a second time (`DESIGN.md` line 85).
    struct ChapterIndexEntry: Codable, Equatable, Sendable {
        let position: Int
        let title: String
        let contentHash: String
    }

    /// In-memory parsed chapter for commit checks, index construction, and reading.
    struct Chapter: Equatable, Sendable {
        let position: Int
        let title: String
        let contentHash: String
        let proseText: String
        let missingImageAltTexts: [String]

        var indexEntry: ChapterIndexEntry {
            ChapterIndexEntry(position: position, title: title, contentHash: contentHash)
        }

        var isReadable: Bool {
            if !proseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return missingImageAltTexts.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    static func chapters(in html: String) throws -> [Chapter] {
        try chapters(in: Data(html.utf8))
    }

    static func chapters(in htmlData: Data) throws -> [Chapter] {
        guard !htmlData.isEmpty else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.emptyDocument
        }
        guard htmlData.count <= AO3HTMLDownloadSanitizer.maxDocumentBytes else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.documentTooLarge(
                byteCount: htmlData.count,
                limit: AO3HTMLDownloadSanitizer.maxDocumentBytes
            )
        }
        guard String(data: htmlData, encoding: .utf8) != nil else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidUTF8
        }

        let bytes = Array(htmlData)
        let layout = try AO3HTMLDownloadRegionScanner.scanDocument(bytes)

        var parsed: [Chapter] = []
        for region in layout.chapterRegions {
            let regionByteCount = region.totalByteCount
            guard regionByteCount <= AO3HTMLDownloadSanitizer.maxRegionBytes else {
                throw AO3HTMLDownloadSanitizer.SanitizeError.regionTooLarge(
                    byteCount: regionByteCount,
                    limit: AO3HTMLDownloadSanitizer.maxRegionBytes
                )
            }
            switch region {
            case let .postedChapter(header, body):
                let position = parsed.count + 1
                let title = try parsePostedChapterTitle(bytes: bytes, range: header.range, position: position)
                let bodyContent = try parseChapterBody(bytes: bytes, range: body.range)
                parsed.append(Chapter(
                    position: position,
                    title: title,
                    contentHash: sha256Hex(of: bodyContent.proseText),
                    proseText: bodyContent.proseText,
                    missingImageAltTexts: bodyContent.missingImageAltTexts
                ))
            case let .singleChapter(heading, body):
                let position = parsed.count + 1
                let title = try parseSingleChapterTitle(bytes: bytes, range: heading.range, position: position)
                let bodyContent = try parseChapterBody(bytes: bytes, range: body.range)
                parsed.append(Chapter(
                    position: position,
                    title: title,
                    contentHash: sha256Hex(of: bodyContent.proseText),
                    proseText: bodyContent.proseText,
                    missingImageAltTexts: bodyContent.missingImageAltTexts
                ))
            case .auxiliary:
                continue
            }
        }
        return parsed
    }

    static func chapterIndex(in html: String) throws -> [ChapterIndexEntry] {
        try chapters(in: html).map(\.indexEntry)
    }

    static func chapterIndex(in htmlData: Data) throws -> [ChapterIndexEntry] {
        try chapters(in: htmlData).map(\.indexEntry)
    }

    static func encodeChapterIndex(_ entries: [ChapterIndexEntry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entries)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidUTF8
        }
        return json
    }

    static func decodeChapterIndex(_ json: String) throws -> [ChapterIndexEntry] {
        guard !json.isEmpty else { return [] }
        return try JSONDecoder().decode([ChapterIndexEntry].self, from: Data(json.utf8))
    }

    static func sha256Hex(of plainText: String) -> String {
        SHA256.hash(data: Data(plainText.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - Per-Region Parsing

    private static func parsePostedChapterTitle(
        bytes: [UInt8],
        range: Range<Int>,
        position: Int
    ) throws -> String {
        guard let fragment = String(bytes: bytes[range], encoding: .utf8) else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidUTF8
        }
        let doc = try SwiftSoup.parseBodyFragment(fragment)
        guard let metaGroup = doc.body()?.children().first() else {
            return "Chapter \(position)"
        }
        let directHeading = metaGroup.children().first { child in
            child.tagName().lowercased() == "h2" && child.hasClass("heading")
        }
        let text = ((try? directHeading?.text()) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Chapter \(position)" : text
    }

    private static func parseSingleChapterTitle(
        bytes: [UInt8],
        range: Range<Int>,
        position: Int
    ) throws -> String {
        guard let fragment = String(bytes: bytes[range], encoding: .utf8) else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidUTF8
        }
        let doc = try SwiftSoup.parseBodyFragment(fragment)
        let heading = doc.body()?.children().first()
        let text = ((try? heading?.text()) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Chapter \(position)" : text
    }

    private struct BodyExtraction {
        let proseText: String
        let missingImageAltTexts: [String]
    }

    private static func parseChapterBody(
        bytes: [UInt8],
        range: Range<Int>
    ) throws -> BodyExtraction {
        guard let fragment = String(bytes: bytes[range], encoding: .utf8) else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidUTF8
        }
        let doc = try SwiftSoup.parseBodyFragment(fragment)
        guard let userstuff = doc.body()?.children().first() else {
            return BodyExtraction(proseText: "", missingImageAltTexts: [])
        }

        // Only the text-only span the sanitiser emits for an image alt. An
        // authored `p.kudos-missing-image` (or a span that wraps elements) is prose.
        let missingImageSpans = try userstuff
            .select("span.\(AO3HTMLDownloadSanitizer.missingImageClass)")
            .array()
            .filter { span in
                !span.getChildNodes().contains { !($0 is TextNode) }
            }
        var altTexts: [String] = []
        for span in missingImageSpans {
            let text = (try span.text()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { altTexts.append(text) }
        }
        for span in missingImageSpans {
            try span.remove()
        }

        for image in try userstuff.select("img[alt]").array() {
            let alt = (try image.attr("alt")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !alt.isEmpty { altTexts.append(alt) }
        }

        let proseText = (try userstuff.text()).trimmingCharacters(in: .whitespacesAndNewlines)
        return BodyExtraction(proseText: proseText, missingImageAltTexts: altTexts)
    }
}

// MARK: - Lexical Region Scanner (No Full-File DOM)

nonisolated struct AO3HTMLDownloadChildSlice: Equatable, Sendable {
    let tag: String
    let id: String
    let classes: [String]
    let range: Range<Int>

    var byteCount: Int { range.count }
}

nonisolated enum AO3HTMLDownloadChapterRegion: Equatable, Sendable {
    case postedChapter(header: AO3HTMLDownloadChildSlice, body: AO3HTMLDownloadChildSlice)
    case singleChapter(heading: AO3HTMLDownloadChildSlice, body: AO3HTMLDownloadChildSlice)
    case auxiliary(AO3HTMLDownloadChildSlice)

    var totalByteCount: Int {
        switch self {
        case let .postedChapter(header, body):
            header.byteCount + body.byteCount
        case let .singleChapter(heading, body):
            heading.byteCount + body.byteCount
        case let .auxiliary(child):
            child.byteCount
        }
    }
}

nonisolated struct AO3HTMLDownloadDocumentLayout: Equatable, Sendable {
    let documentLanguage: String?
    let prefaceRange: Range<Int>
    let chaptersRange: Range<Int>
    let chapterRegions: [AO3HTMLDownloadChapterRegion]
    let afterwordRange: Range<Int>
}

nonisolated enum AO3HTMLDownloadRegionScanner {
    fileprivate enum LandmarkKind {
        case preface, chapters, afterword
    }

    fileprivate struct OpenTagEntry {
        let tag: String
        let id: String
        let classes: [String]
        let startOffset: Int
    }

    fileprivate struct ActiveLandmark {
        let kind: LandmarkKind
        let depth: Int
        let startOffset: Int
    }

    fileprivate struct ParsedOpenTag {
        let tag: String
        let id: String
        let classes: [String]
        let lang: String?
        let isSelfClosing: Bool
        let endOffset: Int
    }

    static func scanDocument(_ bytes: [UInt8]) throws -> AO3HTMLDownloadDocumentLayout {
        var state = ScannerState()
        let count = bytes.count
        var index = 0

        while let ltIndex = bytes[index..<count].firstIndex(of: 0x3C) {
            index = ltIndex
            if let commentEnd = skipCommentOrSpecial(in: bytes, from: index) {
                index = commentEnd
                continue
            }
            if let closeEnd = try handleClosingTag(in: bytes, from: index, state: &state) {
                index = closeEnd
                continue
            }
            if let openTag = parseOpeningTag(in: bytes, from: index) {
                index = try handleOpeningTag(openTag, in: bytes, tagStart: index, state: &state)
                continue
            }
            // A tag start whose tag never closes runs to the end of the file (the
            // tokenizer drops it). Stop here instead of rescanning every later `<`.
            if index + 1 < count, isTagStartByte(bytes[index + 1]) { break }
            index += 1
        }

        guard state.activeLandmark == nil,
              state.sawClosingHTML,
              let prefaceRange = state.prefaceRange,
              let chaptersRange = state.chaptersRange,
              let afterwordRange = state.afterwordRange,
              prefaceRange.upperBound <= chaptersRange.lowerBound,
              chaptersRange.upperBound <= afterwordRange.lowerBound
        else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape
        }

        return AO3HTMLDownloadDocumentLayout(
            documentLanguage: state.documentLanguage,
            prefaceRange: prefaceRange,
            chaptersRange: chaptersRange,
            chapterRegions: groupChapterRegions(from: state.chapterChildren),
            afterwordRange: afterwordRange
        )
    }

    static func groupChapterRegions(
        from directChildren: [AO3HTMLDownloadChildSlice]
    ) -> [AO3HTMLDownloadChapterRegion] {
        var regions: [AO3HTMLDownloadChapterRegion] = []
        var cursor = 0
        while cursor < directChildren.count {
            let current = directChildren[cursor]
            if cursor + 1 < directChildren.count {
                let next = directChildren[cursor + 1]
                // `div#endnotes` / `div#endnotesN` are notes (`_download_chapter.html.erb`,
                // `_download_afterword.html.erb`). Class `meta group` plus a following
                // `div.userstuff` is not enough when either id is an endnote.
                let nextIsBody = next.tag == "div"
                    && next.classes.contains("userstuff")
                    && !next.classes.contains("meta")
                    && !isEndnoteIdentifier(next.id)
                if nextIsBody, !isEndnoteIdentifier(current.id) {
                    if current.tag == "div",
                       current.classes.contains("meta"),
                       current.classes.contains("group") {
                        regions.append(.postedChapter(header: current, body: next))
                        cursor += 2
                        continue
                    }
                    if current.tag == "h2", current.classes.contains("toc-heading") {
                        regions.append(.singleChapter(heading: current, body: next))
                        cursor += 2
                        continue
                    }
                }
            }
            regions.append(.auxiliary(current))
            cursor += 1
        }
        return regions
    }

    /// `endnotes` or `endnotes` plus digits. `endnotes1` is chapter 1's end notes;
    /// `endnotes` is the work's. `endnotes-extra` is not.
    static func isEndnoteIdentifier(_ id: String) -> Bool {
        guard id.hasPrefix("endnotes") else { return false }
        return id.utf8.dropFirst("endnotes".utf8.count).allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    // MARK: - Scanner State & Transitions

    private struct ScannerState {
        var stack: [OpenTagEntry] = []
        var activeLandmark: ActiveLandmark?
        var documentLanguage: String?
        var sawHTMLRoot = false
        var sawClosingHTML = false
        var prefaceRange: Range<Int>?
        var chaptersRange: Range<Int>?
        var afterwordRange: Range<Int>?
        var chapterChildren: [AO3HTMLDownloadChildSlice] = []
    }

    fileprivate static let voidTags: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "command", "embed",
        "frame", "hr", "img", "input", "keygen", "link", "meta", "param",
        "source", "track", "wbr"
    ]

    fileprivate static let rawTextTags: Set<String> = [
        "iframe", "noembed", "noframes", "plaintext", "script", "style", "textarea", "title", "xmp"
    ]

    /// Open-element cap for the whole-file scan. Far above any AO3 download; it bounds
    /// the stack walk in `findMatchingOpenTag`.
    static let maxScannerStackDepth = 512
    /// Direct children of `#chapters`: two or three per chapter. Far above any real
    /// work, and low enough that a file of bare `<br>` tags can't fill memory with them.
    static let maxChapterChildren = 60_000

    private static func handleOpeningTag(
        _ openTag: ParsedOpenTag,
        in bytes: [UInt8],
        tagStart: Int,
        state: inout ScannerState
    ) throws -> Int {
        if openTag.tag == "html", !state.sawHTMLRoot {
            state.sawHTMLRoot = true
            state.documentLanguage = openTag.lang
        }

        let isLeaf = openTag.isSelfClosing || voidTags.contains(openTag.tag)

        if state.activeLandmark == nil,
           openTag.tag == "div",
           let kind = landmarkKind(forID: openTag.id) {
            try ensureLandmarkUnseen(kind, state: state)
            if isLeaf {
                recordLandmark(kind, range: tagStart..<openTag.endOffset, state: &state)
            } else {
                state.activeLandmark = ActiveLandmark(kind: kind, depth: state.stack.count, startOffset: tagStart)
                state.stack.append(OpenTagEntry(
                    tag: openTag.tag, id: openTag.id, classes: openTag.classes, startOffset: tagStart
                ))
            }
            return openTag.endOffset
        }

        if !isLeaf, rawTextTags.contains(openTag.tag) {
            let afterRaw = skipRawTextElement(tag: openTag.tag, in: bytes, from: openTag.endOffset)
            if scriptHasEscapedText(tag: openTag.tag, in: bytes, contentStart: openTag.endOffset, end: afterRaw) {
                throw AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape
            }
            try appendDirectChapterChildIfAtRoot(openTag, range: tagStart..<afterRaw, state: &state)
            return afterRaw
        }

        if isLeaf {
            try appendDirectChapterChildIfAtRoot(openTag, range: tagStart..<openTag.endOffset, state: &state)
            return openTag.endOffset
        }

        state.stack.append(OpenTagEntry(
            tag: openTag.tag, id: openTag.id, classes: openTag.classes, startOffset: tagStart
        ))
        if state.stack.count > maxScannerStackDepth {
            throw AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(depthLimit: maxScannerStackDepth)
        }
        return openTag.endOffset
    }

    private static func appendDirectChapterChildIfAtRoot(
        _ openTag: ParsedOpenTag,
        range: Range<Int>,
        state: inout ScannerState
    ) throws {
        guard let landmark = state.activeLandmark,
              landmark.kind == .chapters,
              state.stack.count == landmark.depth + 1
        else { return }
        try appendChapterChild(AO3HTMLDownloadChildSlice(
            tag: openTag.tag, id: openTag.id, classes: openTag.classes, range: range
        ), state: &state)
    }

    private static func appendChapterChild(_ child: AO3HTMLDownloadChildSlice, state: inout ScannerState) throws {
        guard state.chapterChildren.count < maxChapterChildren else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape
        }
        state.chapterChildren.append(child)
    }

    private static func handleClosingTag(
        in bytes: [UInt8],
        from start: Int,
        state: inout ScannerState
    ) throws -> Int? {
        let count = bytes.count
        guard start + 1 < count, bytes[start + 1] == 0x2F else { return nil }
        guard start + 2 < count else { return count }
        if bytes[start + 2] == 0x3E { return start + 3 }
        guard isTagStartByte(bytes[start + 2]) else {
            // `</` then anything else is a bogus comment up to the first `>`.
            return firstTagClose(in: bytes, from: start + 2)
        }
        guard let parsed = parseTagBody(in: bytes, nameStart: start + 2) else { return count }
        let closedTag = parsed.tag
        let tagEnd = parsed.endOffset

        if closedTag == "html" { state.sawClosingHTML = true }
        guard let matchIndex = findMatchingOpenTag(closedTag, in: state.stack) else {
            return tagEnd
        }

        let popped = state.stack[matchIndex]
        state.stack.removeSubrange(matchIndex..<state.stack.count)

        if let landmark = state.activeLandmark {
            if landmark.kind == .chapters, state.stack.count == landmark.depth + 1 {
                try appendChapterChild(AO3HTMLDownloadChildSlice(
                    tag: popped.tag, id: popped.id, classes: popped.classes, range: popped.startOffset..<tagEnd
                ), state: &state)
            } else if state.stack.count == landmark.depth {
                recordLandmark(landmark.kind, range: landmark.startOffset..<tagEnd, state: &state)
                state.activeLandmark = nil
            }
        }
        return tagEnd
    }

    private static func findMatchingOpenTag(_ closedTag: String, in stack: [OpenTagEntry]) -> Int? {
        var index = stack.count - 1
        while index >= 0 {
            let entryTag = stack[index].tag
            if entryTag == closedTag { return index }
            if entryTag == "div", closedTag != "div", closedTag != "body", closedTag != "html" {
                return nil
            }
            index -= 1
        }
        return nil
    }

    private static func landmarkKind(forID id: String) -> LandmarkKind? {
        switch id {
        case "preface": .preface
        case "chapters": .chapters
        case "afterword": .afterword
        default: nil
        }
    }

    private static func ensureLandmarkUnseen(_ kind: LandmarkKind, state: ScannerState) throws {
        let alreadySeen: Bool = switch kind {
        case .preface: state.prefaceRange != nil
        case .chapters: state.chaptersRange != nil
        case .afterword: state.afterwordRange != nil
        }
        if alreadySeen {
            throw AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape
        }
    }

    private static func recordLandmark(_ kind: LandmarkKind, range: Range<Int>, state: inout ScannerState) {
        switch kind {
        case .preface: state.prefaceRange = range
        case .chapters: state.chaptersRange = range
        case .afterword: state.afterwordRange = range
        }
    }
}

// MARK: - Nesting Guard

nonisolated extension AO3HTMLDownloadRegionScanner {
    /// End tags SwiftSoup closes on the way to a matching ancestor without a fuss.
    private static let impliedEndTags: Set<String> = [
        "dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc"
    ]

    /// True when one slice could nest deeper than `limit` once SwiftSoup builds it.
    ///
    /// Runs on the bytes, before any DOM exists: a very deep DOM can overflow the stack
    /// while it is copied, serialised or freed. The count errs high. An end tag pops only
    /// when it closes the innermost open element, or closes an ancestor across nothing
    /// but implied-end elements (`p`, `li`, …). Any other end tag (a stray one, one inside
    /// a table, a misnested formatting tag that SwiftSoup's adoption steps may re-open)
    /// pops nothing. AO3's own markup is well formed, so it never comes near the limit;
    /// hostile markup cannot hide depth behind end tags that don't really close.
    static func nestingExceeds(_ bytes: [UInt8], limit: Int) -> Bool {
        let count = bytes.count
        var stack: [String] = []
        var index = 0
        while index < count, let lt = bytes[index...].firstIndex(of: 0x3C) {
            index = lt
            guard index + 1 < count else { break }
            if let end = skipCommentOrSpecial(in: bytes, from: index) {
                index = end
                continue
            }
            if bytes[index + 1] == 0x2F {
                guard index + 2 < count else { break }
                if bytes[index + 2] == 0x3E {
                    index += 3
                    continue
                }
                guard isTagStartByte(bytes[index + 2]) else {
                    index = firstTagClose(in: bytes, from: index + 2)
                    continue
                }
                guard let closing = parseTagBody(in: bytes, nameStart: index + 2) else { break }
                if stack.last == closing.tag {
                    stack.removeLast()
                } else if let match = stack.lastIndex(of: closing.tag),
                          stack[(match + 1)...].allSatisfy(impliedEndTags.contains) {
                    stack.removeSubrange(match...)
                }
                index = closing.endOffset
                continue
            }
            guard isTagStartByte(bytes[index + 1]) else {
                index += 1
                continue
            }
            guard let open = parseTagBody(in: bytes, nameStart: index + 1) else { break }
            index = open.endOffset
            if open.isSelfClosing || voidTags.contains(open.tag) { continue }
            if rawTextTags.contains(open.tag) {
                let afterRaw = skipRawTextElement(tag: open.tag, in: bytes, from: open.endOffset)
                if scriptHasEscapedText(tag: open.tag, in: bytes, contentStart: open.endOffset, end: afterRaw) {
                    return true
                }
                index = afterRaw
                continue
            }
            stack.append(open.tag)
            if stack.count > limit { return true }
        }
        return false
    }
}

// MARK: - Low-Level Tag Tokenising

nonisolated extension AO3HTMLDownloadRegionScanner {
    private struct AttributeStep {
        let name: String
        let value: String?
        let lastNonSpaceByte: UInt8
        let nextCursor: Int
    }

    /// Comments and other markup declarations, ended the way the HTML tokenizer (and
    /// SwiftSoup) ends them, so the scanner and the parser agree on what is markup.
    fileprivate static func skipCommentOrSpecial(in bytes: [UInt8], from start: Int) -> Int? {
        let count = bytes.count
        guard start + 1 < count else { return nil }
        if bytes[start + 1] == 0x3F {
            // `<?…>` is a bogus comment: it ends at the first `>`, quotes or not.
            return firstTagClose(in: bytes, from: start + 2)
        }
        guard bytes[start + 1] == 0x21 else { return nil }

        if start + 3 < count, bytes[start + 2] == 0x2D, bytes[start + 3] == 0x2D {
            let body = start + 4
            // `<!-->` and `<!--->` are complete (empty) comments.
            if body < count, bytes[body] == 0x3E { return body + 1 }
            if body + 1 < count, bytes[body] == 0x2D, bytes[body + 1] == 0x3E { return body + 2 }
            var cursor = body
            while cursor + 2 < count {
                if bytes[cursor] == 0x2D, bytes[cursor + 1] == 0x2D {
                    if bytes[cursor + 2] == 0x3E { return cursor + 3 }
                    if bytes[cursor + 2] == 0x21, cursor + 3 < count, bytes[cursor + 3] == 0x3E {
                        return cursor + 4
                    }
                }
                cursor += 1
            }
            return count
        }

        let cdataPrefix: [UInt8] = Array("[CDATA[".utf8)
        if start + 2 + cdataPrefix.count <= count,
           Array(bytes[(start + 2)..<(start + 2 + cdataPrefix.count)]) == cdataPrefix {
            var cursor = start + 2 + cdataPrefix.count
            while cursor + 2 < count {
                if bytes[cursor] == 0x5D, bytes[cursor + 1] == 0x5D, bytes[cursor + 2] == 0x3E {
                    return cursor + 3
                }
                cursor += 1
            }
            return count
        }

        // A doctype ends at its first `>`, even inside a quoted identifier, as the
        // tokenizer ends it. So does any other `<!…>`, a bogus comment.
        return firstTagClose(in: bytes, from: start + 2)
    }

    fileprivate static func firstTagClose(in bytes: [UInt8], from start: Int) -> Int {
        guard start < bytes.count else { return bytes.count }
        if let close = bytes[start...].firstIndex(of: 0x3E) { return close + 1 }
        return bytes.count
    }

    /// A script whose text holds `<!--` enters the tokenizer's escaped script states,
    /// where `</script>` may not end it. AO3 never sends script; such a file is refused
    /// rather than guessed at.
    fileprivate static func scriptHasEscapedText(tag: String, in bytes: [UInt8], contentStart: Int, end: Int) -> Bool {
        guard tag == "script", contentStart < end else { return false }
        let pattern: [UInt8] = [0x3C, 0x21, 0x2D, 0x2D]
        var cursor = contentStart
        while cursor + pattern.count <= end {
            if bytes[cursor] == 0x3C, Array(bytes[cursor..<(cursor + pattern.count)]) == pattern { return true }
            cursor += 1
        }
        return false
    }

    fileprivate static func skipRawTextElement(tag: String, in bytes: [UInt8], from contentStart: Int) -> Int {
        let count = bytes.count
        if tag == "plaintext" { return count }
        let pattern = Array(tag.utf8)
        let limit = count - (2 + pattern.count)
        guard contentStart < limit else { return count }
        var cursor = contentStart
        while cursor < limit, let ltIndex = bytes[cursor..<limit].firstIndex(of: 0x3C) {
            cursor = ltIndex
            if bytes[cursor + 1] == 0x2F,
               matchesCaseInsensitiveASCII(bytes, at: cursor + 2, pattern: pattern) {
                let afterName = cursor + 2 + pattern.count
                let nextByte = bytes[afterName]
                if nextByte == 0x3E || nextByte == 0x2F || isASCIIWhitespace(nextByte) {
                    return parseTagBody(in: bytes, nameStart: cursor + 2)?.endOffset ?? count
                }
            }
            cursor += 1
        }
        return count
    }

    fileprivate static func parseOpeningTag(in bytes: [UInt8], from start: Int) -> ParsedOpenTag? {
        guard start + 1 < bytes.count, isTagStartByte(bytes[start + 1]) else { return nil }
        return parseTagBody(in: bytes, nameStart: start + 1)
    }

    /// Reads a tag from its name to its `>` the way the HTML tokenizer does: the name
    /// runs to whitespace, `/` or `>`; quotes matter only around an attribute value;
    /// the tag is self-closing only when `/` comes right before `>`. `nil` when the
    /// file ends inside the tag. Used for start and end tags alike.
    fileprivate static func parseTagBody(in bytes: [UInt8], nameStart: Int) -> ParsedOpenTag? {
        let count = bytes.count
        var cursor = nameStart
        while cursor < count, !isASCIIWhitespace(bytes[cursor]), bytes[cursor] != 0x2F, bytes[cursor] != 0x3E {
            cursor += 1
        }
        let tagName = lowercasedASCII(bytes[nameStart..<cursor])

        var idValue = ""
        var classTokens: [String] = []
        var langValue: String?
        var xmlLangValue: String?
        var selfClosing = false

        while cursor < count {
            cursor = skipWhitespace(in: bytes, from: cursor)
            guard cursor < count else { break }
            if bytes[cursor] == 0x3E {
                return ParsedOpenTag(
                    tag: tagName,
                    id: idValue,
                    classes: classTokens,
                    lang: langValue ?? xmlLangValue,
                    isSelfClosing: selfClosing,
                    endOffset: cursor + 1
                )
            }
            if bytes[cursor] == 0x2F {
                selfClosing = cursor + 1 < count && bytes[cursor + 1] == 0x3E
                cursor += 1
                continue
            }
            selfClosing = false

            let step = readNextAttribute(in: bytes, from: cursor)
            cursor = step.nextCursor
            guard let attrValue = step.value else { continue }

            switch step.name {
            case "id": idValue = attrValue.trimmingCharacters(in: .whitespacesAndNewlines)
            case "class": classTokens = attrValue.split(whereSeparator: \.isWhitespace).map(String.init)
            case "lang": langValue = attrValue
            case "xml:lang": xmlLangValue = attrValue
            default: break
            }
        }
        return nil
    }

    private static func readNextAttribute(in bytes: [UInt8], from start: Int) -> AttributeStep {
        let count = bytes.count
        var cursor = start
        var lastByte: UInt8 = bytes[start]
        // The tokenizer keeps a leading `=` in the attribute name.
        if bytes[cursor] == 0x3D { cursor += 1 }

        while cursor < count,
              !isASCIIWhitespace(bytes[cursor]),
              bytes[cursor] != 0x3D,
              bytes[cursor] != 0x3E,
              bytes[cursor] != 0x2F {
            lastByte = bytes[cursor]
            cursor += 1
        }
        let attrName = lowercasedASCII(bytes[start..<cursor])
        cursor = skipWhitespace(in: bytes, from: cursor)
        guard cursor < count, bytes[cursor] == 0x3D else {
            return AttributeStep(name: attrName, value: nil, lastNonSpaceByte: lastByte, nextCursor: cursor)
        }

        lastByte = 0x3D
        cursor = skipWhitespace(in: bytes, from: cursor + 1)
        guard cursor < count else {
            return AttributeStep(name: attrName, value: nil, lastNonSpaceByte: lastByte, nextCursor: cursor)
        }

        let quote = bytes[cursor]
        if quote == 0x22 || quote == 0x27 {
            lastByte = quote
            cursor += 1
            let valueStart = cursor
            while cursor < count, bytes[cursor] != quote { cursor += 1 }
            let value = String(bytes: bytes[valueStart..<cursor], encoding: .utf8) ?? ""
            if cursor < count { cursor += 1 }
            return AttributeStep(name: attrName, value: value, lastNonSpaceByte: lastByte, nextCursor: cursor)
        }

        let valueStart = cursor
        while cursor < count, !isASCIIWhitespace(bytes[cursor]), bytes[cursor] != 0x3E {
            lastByte = bytes[cursor]
            cursor += 1
        }
        let value = String(bytes: bytes[valueStart..<cursor], encoding: .utf8) ?? ""
        return AttributeStep(name: attrName, value: value, lastNonSpaceByte: lastByte, nextCursor: cursor)
    }

    private static func skipWhitespace(in bytes: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor < bytes.count, isASCIIWhitespace(bytes[cursor]) {
            cursor += 1
        }
        return cursor
    }

    fileprivate static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    /// True when `<` or `</` is followed by a byte of 0x80 or more anywhere in the file.
    /// SwiftSoup reads such a `<` as a tag only when the character is a letter; the
    /// scanner can't tell letters apart without decoding, so the file is refused.
    static func hasNonASCIITagStart(_ bytes: [UInt8]) -> Bool {
        let count = bytes.count
        var index = 0
        while index < count, let lt = bytes[index...].firstIndex(of: 0x3C) {
            var next = lt + 1
            if next < count, bytes[next] == 0x2F { next += 1 }
            if next < count, bytes[next] >= 0x80 { return true }
            index = lt + 1
        }
        return false
    }

    /// What may follow `<` to start a tag. SwiftSoup takes any letter, not only ASCII;
    /// a non-ASCII byte is counted as a start so the scanner never misses one.
    fileprivate static func isTagStartByte(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || byte >= 0x80
    }

    fileprivate static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    fileprivate static func lowercasedASCII(_ slice: ArraySlice<UInt8>) -> String {
        var lowered: [UInt8] = []
        lowered.reserveCapacity(slice.count)
        for byte in slice {
            lowered.append((byte >= 0x41 && byte <= 0x5A) ? (byte + 32) : byte)
        }
        return String(bytes: lowered, encoding: .utf8) ?? ""
    }

    private static func matchesCaseInsensitiveASCII(_ bytes: [UInt8], at offset: Int, pattern: [UInt8]) -> Bool {
        guard offset + pattern.count <= bytes.count else { return false }
        for index in 0..<pattern.count {
            let candidate = bytes[offset + index]
            let loweredCandidate = (candidate >= 0x41 && candidate <= 0x5A) ? (candidate + 32) : candidate
            let target = pattern[index]
            let loweredTarget = (target >= 0x41 && target <= 0x5A) ? (target + 32) : target
            if loweredCandidate != loweredTarget { return false }
        }
        return true
    }
}
