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
        /// What the chapter's pictures show, in order, whether or not the picture is kept.
        let missingImageAltTexts: [String]
        /// A picture kept beside the copy: a chapter can be nothing else.
        let hasPicture: Bool

        var indexEntry: ChapterIndexEntry {
            ChapterIndexEntry(position: position, title: title, contentHash: contentHash)
        }

        var isReadable: Bool {
            if !proseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return hasPicture || missingImageAltTexts.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    /// Only use the reserved placeholder class in trusted, already sanitized bytes.
    /// Raw imports must pass through the sanitizer exactly once before indexing.
    static func chapters(inRawDownload data: Data) throws -> [Chapter] {
        try chapters(in: AO3HTMLDownloadSanitizer.sanitize(data))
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
                    missingImageAltTexts: bodyContent.missingImageAltTexts,
                    hasPicture: bodyContent.hasPicture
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
                    missingImageAltTexts: bodyContent.missingImageAltTexts,
                    hasPicture: bodyContent.hasPicture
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
        let doc = try parseRegionFragment(bytes, range: range)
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
        let doc = try parseRegionFragment(bytes, range: range)
        let heading = doc.body()?.children().first()
        let text = ((try? heading?.text()) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Chapter \(position)" : text
    }

    private struct BodyExtraction {
        let proseText: String
        let missingImageAltTexts: [String]
        let hasPicture: Bool
    }

    private static func parseChapterBody(
        bytes: [UInt8],
        range: Range<Int>
    ) throws -> BodyExtraction {
        let doc = try parseRegionFragment(bytes, range: range)
        guard let userstuff = doc.body()?.children().first() else {
            return BodyExtraction(proseText: "", missingImageAltTexts: [], hasPicture: false)
        }

        // Only the text-only span the sanitiser emits for an image alt. An
        // authored `p.kudos-missing-image` (or a span that wraps elements) is prose.
        // A saved picture's description counts the same, in the same place.
        let images = try userstuff.select("span.\(AO3HTMLDownloadSanitizer.missingImageClass), img").array()
        var altTexts: [String] = []
        var hasPicture = false
        for image in images {
            if image.tagName() == "img" {
                hasPicture = true
                let alt = (try image.attr("alt")).trimmingCharacters(in: .whitespacesAndNewlines)
                if !alt.isEmpty { altTexts.append(alt) }
                continue
            }
            guard !image.getChildNodes().contains(where: { !($0 is TextNode) }) else { continue }
            let text = (try image.text()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { altTexts.append(text) }
            // Empty inline elements contribute no text. Removing siblings one
            // at a time makes SwiftSoup reindex the remaining suffix each time.
            image.empty()
        }

        let proseText = (try userstuff.text()).trimmingCharacters(in: .whitespacesAndNewlines)
        return BodyExtraction(proseText: proseText, missingImageAltTexts: altTexts, hasPicture: hasPicture)
    }

    private static func parseRegionFragment(_ bytes: [UInt8], range: Range<Int>) throws -> Document {
        let fragment = try AO3HTMLDownloadTokenizer.fragment(bytes, range: range)
        return try SwiftSoup.parseBodyFragment(fragment)
    }
}

// MARK: - Direct download children

nonisolated struct AO3HTMLDownloadChildSlice: Equatable, Sendable {
    enum Role: Sendable { case postedHeading, singleHeading, body, auxiliary }
    let role: Role
    let range: Range<Int>
}

nonisolated enum AO3HTMLDownloadChapterRegion: Equatable, Sendable {
    case postedChapter(header: AO3HTMLDownloadChildSlice, body: AO3HTMLDownloadChildSlice)
    case singleChapter(heading: AO3HTMLDownloadChildSlice, body: AO3HTMLDownloadChildSlice)
    case auxiliary(AO3HTMLDownloadChildSlice)

    var totalByteCount: Int {
        switch self {
        case let .postedChapter(header, body), let .singleChapter(header, body):
            header.range.count + body.range.count
        case let .auxiliary(child):
            child.range.count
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
    private typealias Tokenizer = AO3HTMLDownloadTokenizer
    private typealias Failure = AO3HTMLDownloadSanitizer.SanitizeError
    private typealias Child = AO3HTMLDownloadChildSlice

    /// Only three body landmarks, in template order. Keep one pending heading
    /// rather than building a second array of children and splitting every class.
    static func scanDocument(_ bytes: [UInt8]) throws -> AO3HTMLDownloadDocumentLayout {
        let landmarks = ["preface", "chapters", "afterword"]
        var ranges: [Range<Int>] = []
        var language: String?
        var landmarkStart = 0
        var childStart = 0
        var role = Child.Role.auxiliary
        var pending: Child?
        var chapterBudget = Tokenizer.NodeBudget()
        var regions: [AO3HTMLDownloadChapterRegion] = []

        try Tokenizer.scanDocument(bytes) { event, depth in
            switch event {
            case let .start(tag, _) where depth == 1:
                if let lang = tag.language ?? tag.xmlLanguage {
                    language = String(decoding: bytes[lang], as: UTF8.self)
                }
            case let .start(tag, source) where depth == 3 && tag.name == "div":
                guard ranges.count < landmarks.count, let id = tag.id,
                      bytes[id].elementsEqual(landmarks[ranges.count].utf8) else {
                    throw Failure.invalidDocumentShape
                }
                landmarkStart = source.lowerBound
            case let .end("div", end) where depth == 3:
                if let last = pending {
                    regions.append(.auxiliary(last))
                    pending = nil
                }
                ranges.append(landmarkStart..<end)
            case let .text(source) where depth == 3 && ranges.count == 1:
                guard bytes[source].allSatisfy(Tokenizer.isSpace) else { throw Failure.invalidDocumentShape }
            case let .start(tag, source) where depth == 4 && ranges.count == 1:
                guard tag.name == "div" || tag.name == "h2" else { throw Failure.invalidDocumentShape }
                childStart = source.lowerBound
                role = try childRole(tag, bytes: bytes)
                // A paired heading and body are separate DOMs but share the
                // chapter's allowance. Whitespace between slices is never parsed.
                if pending == nil || role != .body { chapterBudget = Tokenizer.NodeBudget() }
                try chapterBudget.consume()
            case .start where depth > 4 && ranges.count == 1,
                 .text where depth >= 4 && ranges.count == 1:
                try chapterBudget.consume()
            case let .end(_, end) where depth == 4 && ranges.count == 1:
                // Bound retained metadata even when each individual region is tiny.
                guard regions.count < 65_536 else { throw Failure.invalidMarkup }
                let child = Child(role: role, range: childStart..<end)
                if let header = pending {
                    pending = nil
                    if role == .body {
                        regions.append(header.role == .postedHeading
                            ? .postedChapter(header: header, body: child)
                            : .singleChapter(heading: header, body: child))
                        return
                    }
                    regions.append(.auxiliary(header))
                    guard regions.count < 65_536 else { throw Failure.invalidMarkup }
                }
                if role == .singleHeading || role == .postedHeading {
                    pending = child
                } else {
                    regions.append(.auxiliary(child))
                }
            default:
                break
            }
        }
        guard ranges.count == 3 else { throw Failure.invalidDocumentShape }
        return AO3HTMLDownloadDocumentLayout(
            documentLanguage: language,
            prefaceRange: ranges[0],
            chaptersRange: ranges[1],
            chapterRegions: regions,
            afterwordRange: ranges[2]
        )
    }

    private static func childRole(_ tag: Tokenizer.Tag, bytes: [UInt8]) throws -> Child.Role {
        // Structural attributes are literal in the download templates. Do not let
        // entity decoding or Unicode whitespace turn a different token into a marker.
        if let id = tag.id {
            guard !bytes[id].contains(38) else { throw Failure.invalidMarkup }
            let value = bytes[id]
            if value.starts(with: "endnotes".utf8), value.dropFirst(8).allSatisfy({ (48...57).contains($0) }) {
                return .auxiliary
            }
        }
        guard let classes = tag.classes else { return .auxiliary }
        var meta = false
        var group = false
        var body = false
        var heading = false
        var cursor = classes.lowerBound
        while cursor < classes.upperBound {
            let start = cursor
            while cursor < classes.upperBound, !Tokenizer.isSpace(bytes[cursor]) {
                guard bytes[cursor] < 128, bytes[cursor] != 38 else { throw Failure.invalidMarkup }
                cursor += 1
            }
            let token = bytes[start..<cursor]
            if token.elementsEqual("meta".utf8) { meta = true }
            if token.elementsEqual("group".utf8) { group = true }
            if token.elementsEqual("userstuff".utf8) { body = true }
            if token.elementsEqual("toc-heading".utf8) { heading = true }
            cursor += 1
        }
        if tag.name == "h2" { return heading ? .singleHeading : .auxiliary }
        if meta && group { return .postedHeading }
        return body && !meta ? .body : .auxiliary
    }
}
