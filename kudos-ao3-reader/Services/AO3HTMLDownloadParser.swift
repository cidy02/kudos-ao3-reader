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
        let doc = try parseRegionFragment(fragment)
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
        let doc = try parseRegionFragment(fragment)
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
        let doc = try parseRegionFragment(fragment)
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

    /// Same depth cap as the sanitiser, before SwiftSoup builds the region DOM.
    private static func parseRegionFragment(_ fragment: String) throws -> Document {
        guard !AO3HTMLDownloadSanitizer.markupNestingExceedsLimit(fragment) else {
            throw AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(
                depthLimit: AO3HTMLDownloadSanitizer.maxMarkupDepth
            )
        }
        return try SwiftSoup.parseBodyFragment(fragment)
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
            switch parseOpeningTag(in: bytes, from: index) {
            case let .tag(openTag):
                index = try handleOpeningTag(openTag, in: bytes, tagStart: index, state: &state)
            case .notATag:
                index += 1
            case .unterminated:
                // No '>' remains, so no closing landmark can follow.
                index = count
            }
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
        return id.dropFirst("endnotes".count).allSatisfy(\.isNumber)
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

    private static let voidTags: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "command", "embed",
        "frame", "hr", "img", "input", "keygen", "link", "meta", "param",
        "source", "track", "wbr"
    ]

    /// Same raw-text elements the depth guard skips. `plaintext` runs to EOF.
    private static let rawTextTags: Set<String> = [
        "iframe", "noembed", "noframes", "plaintext", "script", "style", "textarea", "title", "xmp"
    ]

    /// Room for `html` / `body` / landmark wrappers above a chapter at the depth cap.
    private static let maxOpenTags = AO3HTMLDownloadSanitizer.maxMarkupDepth + 8

    /// Start tags that close a `p` in button scope. Keeps a chapter of omitted
    /// `</p>` from filling the stack; the depth guard counts the HTML tree.
    private static let closesOpenParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "dd", "details",
        "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "li",
        "listing", "main", "menu", "nav", "ol", "p", "pre", "section", "summary",
        "table", "ul"
    ]

    private static let paragraphScopeStops: Set<String> = [
        "applet", "button", "caption", "html", "marquee", "object", "table", "td",
        "template", "th"
    ]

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

        if closesOpenParagraph.contains(openTag.tag) {
            closeOpenParagraph(state: &state)
        }

        if state.activeLandmark == nil,
           openTag.tag == "div",
           let kind = landmarkKind(forID: openTag.id) {
            try ensureLandmarkUnseen(kind, state: state)
            if isLeaf {
                recordLandmark(kind, range: tagStart..<openTag.endOffset, state: &state)
            } else {
                state.activeLandmark = ActiveLandmark(kind: kind, depth: state.stack.count, startOffset: tagStart)
                try pushOpenTag(
                    OpenTagEntry(
                        tag: openTag.tag, id: openTag.id, classes: openTag.classes, startOffset: tagStart
                    ),
                    state: &state
                )
            }
            return openTag.endOffset
        }

        if !isLeaf, rawTextTags.contains(openTag.tag) {
            let afterRaw = skipRawTextElement(tag: openTag.tag, in: bytes, from: openTag.endOffset)
            appendDirectChapterChildIfAtRoot(openTag, range: tagStart..<afterRaw, state: &state)
            return afterRaw
        }

        if isLeaf {
            appendDirectChapterChildIfAtRoot(openTag, range: tagStart..<openTag.endOffset, state: &state)
            return openTag.endOffset
        }

        try pushOpenTag(
            OpenTagEntry(
                tag: openTag.tag, id: openTag.id, classes: openTag.classes, startOffset: tagStart
            ),
            state: &state
        )
        return openTag.endOffset
    }

    private static func pushOpenTag(_ entry: OpenTagEntry, state: inout ScannerState) throws {
        state.stack.append(entry)
        if state.stack.count > maxOpenTags {
            throw AO3HTMLDownloadSanitizer.SanitizeError.markupTooDeep(
                depthLimit: AO3HTMLDownloadSanitizer.maxMarkupDepth
            )
        }
    }

    /// Drops an open `p` and whatever it contains when the next start tag would
    /// close it. The landmark `div` sits below that `p` and stays put.
    private static func closeOpenParagraph(state: inout ScannerState) {
        var index = state.stack.count - 1
        while index >= 0 {
            let name = state.stack[index].tag
            if name == "p" {
                state.stack.removeSubrange(index..<state.stack.count)
                return
            }
            if paragraphScopeStops.contains(name) { return }
            index -= 1
        }
    }

    private static func appendDirectChapterChildIfAtRoot(
        _ openTag: ParsedOpenTag,
        range: Range<Int>,
        state: inout ScannerState
    ) {
        guard let landmark = state.activeLandmark,
              landmark.kind == .chapters,
              state.stack.count == landmark.depth + 1
        else { return }
        state.chapterChildren.append(AO3HTMLDownloadChildSlice(
            tag: openTag.tag, id: openTag.id, classes: openTag.classes, range: range
        ))
    }

    private static func handleClosingTag(
        in bytes: [UInt8],
        from start: Int,
        state: inout ScannerState
    ) throws -> Int? {
        let count = bytes.count
        guard start + 2 < count,
              bytes[start + 1] == 0x2F,
              isASCIIAlpha(bytes[start + 2])
        else { return nil }

        var cursor = start + 2
        while cursor < count, isTagNameByte(bytes[cursor]) {
            cursor += 1
        }
        let closedTag = lowercasedASCII(bytes[(start + 2)..<cursor])
        let tagEnd = scanToTagClose(in: bytes, from: cursor)

        if closedTag == "html" { state.sawClosingHTML = true }
        guard let matchIndex = findMatchingOpenTag(closedTag, in: state.stack) else {
            return tagEnd
        }

        let popped = state.stack[matchIndex]
        state.stack.removeSubrange(matchIndex..<state.stack.count)

        if let landmark = state.activeLandmark {
            if landmark.kind == .chapters, state.stack.count == landmark.depth + 1 {
                state.chapterChildren.append(AO3HTMLDownloadChildSlice(
                    tag: popped.tag, id: popped.id, classes: popped.classes, range: popped.startOffset..<tagEnd
                ))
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

// MARK: - Low-Level Tag Tokenising

nonisolated extension AO3HTMLDownloadRegionScanner {
    private struct AttributeStep {
        let name: String
        let value: String?
        let lastNonSpaceByte: UInt8
        let nextCursor: Int
    }

    fileprivate static func skipCommentOrSpecial(in bytes: [UInt8], from start: Int) -> Int? {
        let count = bytes.count
        guard start + 1 < count else { return nil }
        if bytes[start + 1] == 0x3F {
            return scanToFirstGreaterThan(in: bytes, from: start + 2)
        }
        guard bytes[start + 1] == 0x21 else { return nil }

        if start + 3 < count, bytes[start + 2] == 0x2D, bytes[start + 3] == 0x2D {
            return endOfHTMLComment(in: bytes, from: start + 4) ?? count
        }

        let cdataPrefix: [UInt8] = [0x5B, 0x43, 0x44, 0x41, 0x54, 0x41, 0x5B]
        if start + 2 + cdataPrefix.count <= count,
           matchesCaseInsensitiveASCII(bytes, at: start + 2, pattern: cdataPrefix) {
            var cursor = start + 2 + cdataPrefix.count
            while cursor + 2 < count {
                if bytes[cursor] == 0x5D, bytes[cursor + 1] == 0x5D, bytes[cursor + 2] == 0x3E {
                    return cursor + 3
                }
                cursor += 1
            }
            return count
        }

        return scanToFirstGreaterThan(in: bytes, from: start + 2)
    }

    /// First byte after `<!--`. `<!-->` and `<!--->` are empty comments. `--!>` closes too.
    private static func endOfHTMLComment(in bytes: [UInt8], from contentStart: Int) -> Int? {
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

    /// `<!` and `<?` end at the first `>`, whatever the quotes. EOF consumes the rest.
    private static func scanToFirstGreaterThan(in bytes: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor < bytes.count {
            if bytes[cursor] == 0x3E { return cursor + 1 }
            cursor += 1
        }
        return bytes.count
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
                    return scanToTagClose(in: bytes, from: afterName)
                }
            }
            cursor += 1
        }
        return count
    }

    fileprivate enum OpeningTagScan {
        case tag(ParsedOpenTag)
        case notATag
        case unterminated
    }

    fileprivate static func parseOpeningTag(in bytes: [UInt8], from start: Int) -> OpeningTagScan {
        let count = bytes.count
        guard start + 1 < count, isASCIIAlpha(bytes[start + 1]) else { return .notATag }

        var cursor = start + 1
        while cursor < count, isTagNameByte(bytes[cursor]) {
            cursor += 1
        }
        let tagName = lowercasedASCII(bytes[(start + 1)..<cursor])

        var idValue = ""
        var classTokens: [String] = []
        var langValue: String?
        var xmlLangValue: String?
        var lastNonSpaceBeforeClose: UInt8 = 0

        while cursor < count {
            cursor = skipWhitespace(in: bytes, from: cursor)
            guard cursor < count else { break }
            if bytes[cursor] == 0x3E {
                return .tag(ParsedOpenTag(
                    tag: tagName,
                    id: idValue,
                    classes: classTokens,
                    lang: langValue ?? xmlLangValue,
                    isSelfClosing: lastNonSpaceBeforeClose == 0x2F,
                    endOffset: cursor + 1
                ))
            }
            if bytes[cursor] == 0x2F {
                lastNonSpaceBeforeClose = 0x2F
                cursor += 1
                continue
            }

            let step = readNextAttribute(in: bytes, from: cursor)
            lastNonSpaceBeforeClose = step.lastNonSpaceByte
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
        return .unterminated
    }

    private static func readNextAttribute(in bytes: [UInt8], from start: Int) -> AttributeStep {
        let count = bytes.count
        var cursor = start
        var lastByte: UInt8 = bytes[start]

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

    /// A quote starts a value only immediately after `=`. No `>` means the tag
    /// runs to the end of the buffer.
    fileprivate static func scanToTagClose(in bytes: [UInt8], from start: Int) -> Int {
        let count = bytes.count
        var cursor = start
        while cursor < count {
            while cursor < count, isASCIIWhitespace(bytes[cursor]) { cursor += 1 }
            guard cursor < count else { return count }
            if bytes[cursor] == 0x3E { return cursor + 1 }
            if bytes[cursor] == 0x2F {
                cursor += 1
                continue
            }
            while cursor < count {
                let byte = bytes[cursor]
                if isASCIIWhitespace(byte) || byte == 0x3D || byte == 0x3E || byte == 0x2F { break }
                cursor += 1
            }
            var equalsAt = cursor
            while equalsAt < count, isASCIIWhitespace(bytes[equalsAt]) { equalsAt += 1 }
            guard equalsAt < count, bytes[equalsAt] == 0x3D else {
                cursor = equalsAt
                continue
            }
            var valueAt = equalsAt + 1
            while valueAt < count, isASCIIWhitespace(bytes[valueAt]) { valueAt += 1 }
            guard valueAt < count else { return count }
            let quote = bytes[valueAt]
            if quote == 0x22 || quote == 0x27 {
                valueAt += 1
                while valueAt < count, bytes[valueAt] != quote { valueAt += 1 }
                guard valueAt < count else { return count }
                cursor = valueAt + 1
                continue
            }
            cursor = valueAt
            while cursor < count, !isASCIIWhitespace(bytes[cursor]), bytes[cursor] != 0x3E {
                cursor += 1
            }
        }
        return count
    }

    fileprivate static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    fileprivate static func isTagNameByte(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D || byte == 0x3A || byte == 0x5F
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
