import Foundation

/// A paragraph block together with UTF-16 ranges for inline italic and bold runs.
nonisolated struct PDFStyledBlock: Equatable, Sendable {
    var text: String
    var italicRanges: [NSRange]
    var boldRanges: [NSRange]
    var isCentered: Bool
    var isLargerThanBody: Bool

    init(
        text: String,
        italicRanges: [NSRange] = [],
        boldRanges: [NSRange] = [],
        isCentered: Bool = false,
        isLargerThanBody: Bool = false
    ) {
        self.text = text
        self.italicRanges = italicRanges
        self.boldRanges = boldRanges
        self.isCentered = isCentered
        self.isLargerThanBody = isLargerThanBody
    }

    init(_ block: KudosPDFBlock) {
        self.text = block.text
        self.italicRanges = block.italicRanges.map(\.rangeValue)
        self.boldRanges = block.boldRanges.map(\.rangeValue)
        self.isCentered = block.isCentered
        self.isLargerThanBody = block.isLargerThanBody
    }

    /// Trims leading and trailing whitespace/newlines while keeping all style ranges
    /// aligned to the exact same characters.
    func trimmed() -> PDFStyledBlock {
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        while start < scalars.endIndex,
              CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        var end = scalars.endIndex
        while end > start {
            let prev = scalars.index(before: end)
            if CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        guard start < end else { return PDFStyledBlock(text: "") }

        let trimmedText = String(scalars[start..<end])
        let leadingUTF16 = text.utf16.distance(from: text.utf16.startIndex, to: start)
        let keptLength = trimmedText.utf16.count
        return PDFStyledBlock(
            text: trimmedText,
            italicRanges: Self.shiftedAndClamped(italicRanges, by: -leadingUTF16, limit: keptLength),
            boldRanges: Self.shiftedAndClamped(boldRanges, by: -leadingUTF16, limit: keptLength),
            isCentered: isCentered,
            isLargerThanBody: isLargerThanBody
        )
    }

    /// Drops the first or last line when it is `candidate`, and the newline that joined it to the paragraph.
    /// Style ranges move with the characters that stay. Returns nil when nothing of the paragraph remains.
    /// A block with no newline is returned unchanged: the caller drops that whole block.
    func removingEdgeLine(_ candidate: String, atTop: Bool) -> PDFStyledBlock? {
        guard !candidate.isEmpty, let newline = atTop ? text.firstIndex(of: "\n") : text.lastIndex(of: "\n") else {
            return self
        }
        let lineEnd = atTop ? newline : text.endIndex
        let lineStart = atTop ? text.startIndex : text.index(after: newline)
        guard text[lineStart..<lineEnd].trimmingCharacters(in: .whitespacesAndNewlines) == candidate else {
            return self
        }
        let keptStart = atTop ? text.index(after: newline) : text.startIndex
        let keptEnd = atTop ? text.endIndex : newline
        let kept = String(text[keptStart..<keptEnd])
        guard !kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let delta = atTop ? -text.utf16.distance(from: text.utf16.startIndex, to: keptStart) : 0
        let keptLength = kept.utf16.count
        return PDFStyledBlock(
            text: kept,
            italicRanges: Self.shiftedAndClamped(italicRanges, by: delta, limit: keptLength),
            boldRanges: Self.shiftedAndClamped(boldRanges, by: delta, limit: keptLength),
            isCentered: isCentered,
            isLargerThanBody: isLargerThanBody
        )
    }

    /// Joins `self` and `other` with one space, shifting `other`'s ranges past the join
    /// and bridging adjacent runs separated only by that space.
    func joinedWithSpace(to other: PDFStyledBlock) -> PDFStyledBlock {
        let joinedText = text + " " + other.text
        let offset = text.utf16.count + 1
        let shiftedItalic = other.italicRanges.map {
            NSRange(location: $0.location + offset, length: $0.length)
        }
        let shiftedBold = other.boldRanges.map {
            NSRange(location: $0.location + offset, length: $0.length)
        }
        return PDFStyledBlock(
            text: joinedText,
            italicRanges: Self.mergedRanges(italicRanges + shiftedItalic, in: joinedText),
            boldRanges: Self.mergedRanges(boldRanges + shiftedBold, in: joinedText)
        )
    }

    /// Merges overlapping, adjacent, or single-space-separated UTF-16 ranges in `text`.
    static func mergedRanges(_ ranges: [NSRange], in text: String) -> [NSRange] {
        let units = Array(text.utf16)
        let limit = units.count
        guard limit > 0, !ranges.isEmpty else { return [] }

        let sorted = ranges
            .compactMap { range -> NSRange? in
                guard range.length > 0, range.location < limit else { return nil }
                let start = max(0, range.location)
                let end = min(limit, range.location + range.length)
                return end > start ? NSRange(location: start, length: end - start) : nil
            }
            .sorted { lhs, rhs in
                lhs.location != rhs.location ? lhs.location < rhs.location : lhs.length < rhs.length
            }

        var merged: [NSRange] = []
        for range in sorted {
            if let prev = merged.last {
                let prevEnd = prev.location + prev.length
                let adjacent = range.location <= prevEnd
                let singleSpace = !adjacent
                    && range.location == prevEnd + 1
                    && (units[prevEnd] == 0x0020 || units[prevEnd] == 0x00A0)
                if adjacent || singleSpace {
                    let newEnd = max(prevEnd, range.location + range.length)
                    merged[merged.count - 1] = NSRange(location: prev.location, length: newEnd - prev.location)
                    continue
                }
            }
            merged.append(range)
        }
        return merged
    }

    private static func shiftedAndClamped(_ ranges: [NSRange], by delta: Int, limit: Int) -> [NSRange] {
        guard limit > 0, !ranges.isEmpty else { return [] }
        return ranges.compactMap { range in
            guard range.length > 0 else { return nil }
            let start = max(0, range.location + delta)
            let end = min(limit, range.location + range.length + delta)
            return end > start ? NSRange(location: start, length: end - start) : nil
        }
    }
}

/// Cleans per-page PDF paragraph blocks before chapter assembly.
///
/// The PDF text layer (KudosPDFText) gives one array of paragraph blocks per page, so a paragraph that wraps
/// across a page break — or changes spacing or italics mid-paragraph — arrives split
/// into two blocks. Scene breaks that happen to land at a page edge were also caught
/// by the running-header filter and deleted across the whole document.
///
/// Every function here is pure and preserves page count so
/// `PDFWorkConverter.outlineChapters` can still slice by PDF page index.
nonisolated enum PDFParagraphRepair {
    /// Canonical rendering for every recognised scene break.
    static let normalizedSeparator = "* * *"

    /// Minimum length for a block ending in a lowercase letter to join into a
    /// capitalised next block (e.g. a proper noun: "…she said to / Harry"). Shorter
    /// lines before a capital stay separate so titles and headings survive.
    private static let longParagraphThreshold = 60

    private static let maxSeparatorLength = 30
    private static let maxPureOrnamentLength = 12

    /// Core symbols that mark a scene break on a short symbol-only line (or paired
    /// with an `o0o`/`xXx` ornament).
    private static let separatorSymbols: Set<Character> = Set("*~#•·=_-–—❦❧✦✧★☆◆◇❖○●+§⁂")
    private static let ornamentCharacters: Set<Character> = Set("oO0xX")
    private static let ornamentLetters: Set<Character> = Set("oOxX")

    private static let closingDelimiters: Set<Character> = Set("\"”'’)]»›")
    private static let closingQuotes: Set<Character> = Set("\"”'’»›")
    private static let terminalPunctuation: Set<Character> = Set(".!?…")
    private static let openingQuotes: Set<Character> = Set("\"“'‘«‹")
    private static let hyphensAndDashes: Set<Character> = Set("-–—")

    /// Whole-line headings that `chapter` / `part` patterns miss. Matched as the
    /// entire block, or `epilogue: subtitle`, so "the epilogue" still joins.
    private static let standaloneHeadings: Set<String> = [
        "prologue", "epilogue", "interlude", "preface", "afterword"
    ]

    /// Runs the full cleanup pipeline: removes running headers, footers, and bare
    /// page numbers while sparing separators, then normalises separators and rejoins
    /// paragraphs split across page breaks. Page count stays the same so outline
    /// slices still line up with PDF page indexes.
    static func repair(_ pages: [[String]]) -> [[String]] {
        repair(pages.map { $0.map { PDFStyledBlock(text: $0) } }).map { $0.map(\.text) }
    }

    static func repair(_ pages: [[PDFStyledBlock]]) -> [[PDFStyledBlock]] {
        joinBrokenParagraphs(withoutRunningHeadersAndFooters(pages))
    }

    // MARK: - Running headers & footers

    /// Drops bare page numbers and lines that repeat at the top or bottom of pages.
    ///
    /// A repeated header or footer is removed only where it sits as the first or last
    /// non-empty block of a page, never mid-page, and scene-break separators are
    /// never removed regardless of how often they land on a page edge. A sentence
    /// that repeats there is a refrain, not a footer. The first copy of a repeated
    /// chapter heading stays on each pass; later copies are the running header. A block
    /// that repeats in full still comes off whole, including a print header of several
    /// lines. When the extractor left a header on the first line of a paragraph that
    /// does not itself repeat (one block, lines joined by newlines), only that line is
    /// removed and the paragraph stays. The same applies to a footer on the block's
    /// last line. A bare page number on either edge line is removed when the line is
    /// labelled as one, or when the numbers at that edge count up by one on consecutive
    /// pages and share a form. A line that remains after that peel and itself repeats
    /// is dropped too.
    static func withoutRunningHeadersAndFooters(_ pages: [[String]]) -> [[String]] {
        withoutRunningHeadersAndFooters(pages.map { $0.map { PDFStyledBlock(text: $0) } })
            .map { $0.map(\.text) }
    }

    static func withoutRunningHeadersAndFooters(_ pages: [[PDFStyledBlock]]) -> [[PDFStyledBlock]] {
        guard !pages.isEmpty else { return pages }

        // Strip bare page numbers at the edges at any document length first so a
        // running footer sitting directly above a page number still sits at the page
        // edge when frequencies are counted. A year or list number in the body is not
        // a page number. A number that is only the first or last line of a paragraph
        // needs more than the shape of the line: a label (`Page 3`) or the same edge
        // counting 1, 2, 3 on consecutive pages, in the same form. A year on a later
        // page, or `1/2` beside `2/3`, stays.
        let numberedAtTop = sequencedPageIndexes(edgeNumberSamples(pages, atTop: true))
        let numberedAtBottom = sequencedPageIndexes(edgeNumberSamples(pages, atTop: false))
        let withoutPageNumbers: [[PDFStyledBlock]] = pages.enumerated().map { pageIndex, page in
            guard let edges = edgeIndices(of: page) else { return page }
            return page.enumerated().compactMap { index, original -> PDFStyledBlock? in
                guard index == edges.first || index == edges.last else { return original }
                var block = original
                let atFirst = index == edges.first
                let atLast = index == edges.last
                if atFirst, block.text.contains("\n") {
                    let line = edgeLine(of: block, atTop: true)
                    if edgeLineIsPageNumber(line, onPage: pageIndex, sequenced: numberedAtTop) {
                        guard let stripped = block.removingEdgeLine(line, atTop: true) else { return nil }
                        block = stripped
                    }
                }
                if atLast, block.text.contains("\n") {
                    let line = edgeLine(of: block, atTop: false)
                    if edgeLineIsPageNumber(line, onPage: pageIndex, sequenced: numberedAtBottom) {
                        guard let stripped = block.removingEdgeLine(line, atTop: false) else { return nil }
                        block = stripped
                    }
                }
                let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return block }
                return isBarePageNumber(trimmed) ? nil : block
            }
        }

        guard pages.count >= 2 else { return withoutPageNumbers }

        // Peel repeated edge chrome up to two passes so stacked headers/footers (e.g. a
        // browser print header emitted immediately above a footer at the end of each page)
        // both come off while repeated story sentences ending in terminal punctuation stay.
        // Each pass keeps the first remaining copy of a chapter heading. A heading that
        // pass 1 left under a stacked header is that pass's kept copy, not a second one.
        var current = withoutPageNumbers
        for _ in 0..<2 {
            var keptHeading: Set<String> = []
            // One pass per page: a line that is both the header and the footer counts once.
            var edgeCounts: [String: Int] = [:]
            var nonEmptyPageCount = 0
            for page in current {
                guard let edges = edgeIndices(of: page) else { continue }
                nonEmptyPageCount += 1
                let firstBlock = page[edges.first]
                let lastBlock = page[edges.last]
                var candidates: Set<String> = []
                func addEdge(_ text: String) {
                    if isRepeatedEdgeCandidate(text) { candidates.insert(text) }
                }
                addEdge(edgeLine(of: firstBlock, atTop: true))
                addEdge(edgeLine(of: lastBlock, atTop: false))
                // The whole block, when it repeats, is chrome (a browser print header of
                // several lines). A paragraph under a running head does not repeat in full.
                if firstBlock.text.contains("\n") {
                    addEdge(firstBlock.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                if edges.last != edges.first, lastBlock.text.contains("\n") {
                    addEdge(lastBlock.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                for candidate in candidates {
                    edgeCounts[candidate, default: 0] += 1
                }
            }

            guard nonEmptyPageCount >= 2 else { break }

            // On 2–3 page PDFs, require the edge line on every non-empty page; at 4+
            // pages, repeating on a third of the pages (at least 3) is enough.
            let threshold = pages.count >= 4 ? max(3, pages.count / 3) : nonEmptyPageCount
            let repeated = Set(edgeCounts.filter { $0.value >= threshold }.keys)
            guard !repeated.isEmpty else { break }

            current = removingRepeatedEdgeBlocks(repeated, from: current, keptHeading: &keptHeading)
        }
        return current
    }

    private static func removingRepeatedEdgeBlocks(
        _ repeated: Set<String>,
        from pages: [[PDFStyledBlock]],
        keptHeading: inout Set<String>
    ) -> [[PDFStyledBlock]] {
        var cleaned: [[PDFStyledBlock]] = []
        cleaned.reserveCapacity(pages.count)
        for page in pages {
            guard let edges = edgeIndices(of: page) else {
                cleaned.append(page)
                continue
            }
            var kept: [PDFStyledBlock] = []
            kept.reserveCapacity(page.count)
            for (index, original) in page.enumerated() {
                var block = original
                let atFirst = index == edges.first
                let atLast = index == edges.last
                if atFirst || atLast {
                    let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    // The whole block first. A repeated print header of several lines is one
                    // block; peeling only its last line would leave the line above it.
                    if dropEdge(trimmed, repeated: repeated, keptHeading: &keptHeading) {
                        continue
                    }
                    // Only a line this pass actually peeled may expose another repeated line.
                    // Calling dropEdge again on a line it just kept (the first chapter heading)
                    // would delete that copy.
                    var peeled = false
                    if atFirst, block.text.contains("\n"),
                       dropEdge(edgeLine(of: block, atTop: true), repeated: repeated, keptHeading: &keptHeading) {
                        guard let stripped = block.removingEdgeLine(edgeLine(of: block, atTop: true), atTop: true) else {
                            continue
                        }
                        if stripped.text != block.text {
                            block = stripped
                            peeled = true
                        }
                    }
                    if atLast, block.text.contains("\n"),
                       dropEdge(edgeLine(of: block, atTop: false), repeated: repeated, keptHeading: &keptHeading) {
                        guard let stripped = block.removingEdgeLine(edgeLine(of: block, atTop: false), atTop: false) else {
                            continue
                        }
                        if stripped.text != block.text {
                            block = stripped
                            peeled = true
                        }
                    }
                    if peeled, !block.text.contains("\n"),
                       dropEdge(block.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                repeated: repeated, keptHeading: &keptHeading) {
                        continue
                    }
                }
                kept.append(block)
            }
            cleaned.append(kept)
        }
        return cleaned
    }

    // MARK: - Paragraph joining & separator normalisation

    /// Normalises scene-break blocks to `* * *` and joins a paragraph that a page break cut in two: only the first block
    /// of a page joins the block before it. Within a page the extractor's separate blocks are real paragraph gaps; joining there
    /// merged the author's own unpunctuated paragraphs ("…against Elsa's" / "She smiled…", 8 in the owner's PDF) and
    /// fixed one split in 3,476 blocks. Preserves page count for outline slicing.
    static func joinBrokenParagraphs(_ pages: [[String]]) -> [[String]] {
        joinBrokenParagraphs(pages.map { $0.map { PDFStyledBlock(text: $0) } })
            .map { $0.map(\.text) }
    }

    static func joinBrokenParagraphs(_ pages: [[PDFStyledBlock]]) -> [[PDFStyledBlock]] {
        var result: [[PDFStyledBlock]] = Array(repeating: [], count: pages.count)
        var lastPageIndex: Int?

        for pageIndex in pages.indices {
            var placedOnThisPage = false
            for rawBlock in pages[pageIndex] {
                let block = rawBlock.trimmed()
                guard !block.text.isEmpty else { continue }

                defer { placedOnThisPage = true }
                if isSeparator(block.text) {
                    result[pageIndex].append(PDFStyledBlock(text: normalizedSeparator))
                    lastPageIndex = pageIndex
                    continue
                }

                if !placedOnThisPage,
                   let previousPage = lastPageIndex, previousPage < pageIndex,
                   let previousBlock = result[previousPage].last,
                   shouldJoin(previousBlock.text, with: block.text) {
                    // Join with one space; hyphens stay untouched (stutters and
                    // cut-off speech like `y- your` and `Wha- really`).
                    result[previousPage][result[previousPage].count - 1] =
                        previousBlock.joinedWithSpace(to: block)
                    continue
                }

                result[pageIndex].append(block)
                lastPageIndex = pageIndex
            }
        }
        return result
    }

    // MARK: - Classification

    /// Whether `text` is a scene-break divider (`* * *`, `~~~`, `o0o`, `❦`, `-x-x-x-`, `Line Break`, …).
    static func isSeparator(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxSeparatorLength, !trimmed.contains("\n") else {
            return false
        }
        let collapsed = trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if collapsed.lowercased() == "line break" { return true }
        return isSymbolSeparator(trimmed) || isOrnamentSeparator(trimmed)
    }

    /// Whether `second` continues the sentence/paragraph started in `first`.
    static func shouldJoin(_ first: String, with second: String) -> Bool {
        let lhs = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = second.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }

        // Verse/lyrics blocks carry deliberate internal line breaks and never reflow across pages.
        if lhs.contains("\n") || rhs.contains("\n") { return false }
        if isSeparator(lhs) || isSeparator(rhs) { return false }
        if endsWithTerminalPunctuation(lhs) { return false }

        guard let nextFirst = rhs.first, let lastChar = lhs.last else { return false }
        // Case is the continuation signal. Han, kana, Arabic and Hebrew letters are
        // neither lowercase nor uppercase, so a page of those does not join the next.
        let nextStartsLowercase = nextFirst.isLowercase
        let nextStartsUppercase = nextFirst.isUppercase

        // "chapter 3" is a heading even though it starts lowercase. A heading cut
        // after its colon ("Chapter 1:" / "the return") is still one heading.
        if isExplicitChapterHeading(rhs) { return false }
        if isExplicitChapterHeading(lhs) {
            let titleContinues = nextStartsLowercase
                && (lastChar == ":" || hyphensAndDashes.contains(lastChar))
            if !titleContinues { return false }
        }

        // Comma or semicolon (including `,"` / `,”` before a dialogue tag) always
        // continues onto the next block, even before a capitalised name or quote.
        if endsWithClauseBreak(lhs) { return true }

        if nextStartsLowercase {
            return lastChar == ":"
                || openingQuotes.contains(lastChar)
                || hyphensAndDashes.contains(lastChar)
                || lastChar.isLetter
                || closingDelimiters.contains(lastChar)
        }

        // A long prose block ending in a lowercase letter continues into a capitalised
        // word (usually a proper noun like "…she said to / Harry").
        if nextStartsUppercase, lhs.count >= longParagraphThreshold, lastChar.isLowercase {
            return true
        }

        return false
    }

    // MARK: - Helpers

    /// The line a header or footer pass sees. One line is the whole block. A block whose
    /// lines were joined with newlines contributes its first line at the top of the page
    /// and its last line at the bottom, so a running head that was not split off the
    /// paragraph can still be counted and removed on its own.
    private static func edgeLine(of block: PDFStyledBlock, atTop: Bool) -> String {
        let text = block.text
        guard let newline = atTop ? text.firstIndex(of: "\n") : text.lastIndex(of: "\n") else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let line = atTop ? text[..<newline] : text[text.index(after: newline)...]
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `trimmed` is repeated edge chrome that this pass should remove.
    /// The first copy of a chapter heading stays; a later call returns true for it.
    private static func dropEdge(
        _ trimmed: String,
        repeated: Set<String>,
        keptHeading: inout Set<String>
    ) -> Bool {
        guard !trimmed.isEmpty, !isSeparator(trimmed), repeated.contains(trimmed) else { return false }
        if isExplicitChapterHeading(trimmed), keptHeading.insert(trimmed).inserted {
            return false
        }
        return true
    }

    private static func edgeIndices(of page: [PDFStyledBlock]) -> (first: Int, last: Int)? {
        let isNonEmpty: (PDFStyledBlock) -> Bool = {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let first = page.firstIndex(where: isNonEmpty),
              let last = page.lastIndex(where: isNonEmpty)
        else { return nil }
        return (first, last)
    }

    private static func isBarePageNumber(_ trimmed: String) -> Bool {
        guard trimmed.count <= 24, !trimmed.contains("\n") else { return false }
        if trimmed.range(of: #"^[\-–—\s]*\d{1,4}[.\-–—\s]*$"#, options: .regularExpression) != nil {
            return true
        }
        return trimmed.range(
            of: #"^(?:page\s+)?\d{1,4}\s*(?:/|of)\s*\d{1,4}$|^page\s+\d{1,4}$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// `Page 3` and `Page 3 of 9`. A bare `7319.` or `1/2` is not a label.
    private static func isLabelledPageNumber(_ trimmed: String) -> Bool {
        guard isBarePageNumber(trimmed) else { return false }
        return trimmed.range(of: #"page\s+\d"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A bare page number's value and, for `a/b` or `a of b`, the shared total.
    /// Nil for a label, for prose, or for a fraction whose page is past its total.
    private static func barePageIndex(_ trimmed: String) -> (value: Int, total: Int?)? {
        guard isBarePageNumber(trimmed), !isLabelledPageNumber(trimmed) else { return nil }
        if trimmed.range(
            of: #"\d{1,4}\s*(?:/|of)\s*\d{1,4}"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return fractionPageNumber(trimmed).map { ($0.value, $0.total) }
        }
        guard let match = trimmed.range(of: #"\d{1,4}"#, options: .regularExpression),
              let value = Int(trimmed[match]) else { return nil }
        return (value, nil)
    }

    /// `1/9` and `2 of 9`. A fraction with the page past the total is not a page number.
    private static func fractionPageNumber(_ trimmed: String) -> (value: Int, total: Int)? {
        let folded = trimmed.lowercased()
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,4})\s*(?:/|of)\s*(\d{1,4})"#) else {
            return nil
        }
        let range = NSRange(folded.startIndex..., in: folded)
        guard let match = regex.firstMatch(in: folded, range: range),
              match.numberOfRanges == 3,
              let valueRange = Range(match.range(at: 1), in: folded),
              let totalRange = Range(match.range(at: 2), in: folded),
              let value = Int(folded[valueRange]),
              let total = Int(folded[totalRange]),
              value <= total
        else { return nil }
        return (value, total)
    }

    /// One sample per page that has a bare edge number. Pages with none are absent, so a
    /// run has to check the page index itself.
    private static func edgeNumberSamples(
        _ pages: [[PDFStyledBlock]],
        atTop: Bool
    ) -> [(page: Int, value: Int, total: Int?)] {
        var samples: [(page: Int, value: Int, total: Int?)] = []
        for (pageIndex, page) in pages.enumerated() {
            guard let edges = edgeIndices(of: page) else { continue }
            let block = page[atTop ? edges.first : edges.last]
            let line = edgeLine(of: block, atTop: atTop)
            if let number = barePageIndex(line) {
                samples.append((pageIndex, number.value, number.total))
            }
        }
        return samples
    }

    /// Pages whose edge numbers are 1, 2, 3 on consecutive pages, in one form.
    /// A bare integer does not continue `1/3`, and a gap of unnumbered pages ends the run.
    private static func sequencedPageIndexes(
        _ samples: [(page: Int, value: Int, total: Int?)]
    ) -> Set<Int> {
        var proven = Set<Int>()
        var runStart = 0
        var index = 1
        while index <= samples.count {
            let continues = index < samples.count
                && samples[index].page == samples[index - 1].page + 1
                && samples[index].value == samples[index - 1].value + 1
                && samples[index].total == samples[index - 1].total
            if !continues {
                if index - runStart >= 2 {
                    for sample in samples[runStart..<index] {
                        proven.insert(sample.page)
                    }
                }
                runStart = index
            }
            index += 1
        }
        return proven
    }

    /// A line of a multi-line edge block is a page number when it says so, or when this page's edge
    /// belongs to an increasing run of the same form on consecutive pages. A lone `7319.` does not.
    private static func edgeLineIsPageNumber(_ line: String, onPage pageIndex: Int, sequenced: Set<Int>) -> Bool {
        if isLabelledPageNumber(line) { return true }
        return barePageIndex(line) != nil && sequenced.contains(pageIndex)
    }

    /// A repeated edge line is a header or footer. A sentence that happens to end
    /// the page is a refrain. Chapter headings are counted so the first copy can
    /// be kept and the running copies dropped.
    private static func isRepeatedEdgeCandidate(_ trimmed: String) -> Bool {
        if trimmed.isEmpty || isSeparator(trimmed) { return false }
        if endsWithTerminalPunctuation(trimmed), !isExplicitChapterHeading(trimmed) {
            return false
        }
        return true
    }

    private static func isSymbolSeparator(_ trimmed: String) -> Bool {
        var coreCount = 0
        var hyphenOnly = true
        for character in trimmed {
            if character.isWhitespace { continue }
            // A face (`:-)`, `^_^`) or any other prose made of symbols is not a break.
            guard separatorSymbols.contains(character) else { return false }
            if character != "-" { hyphenOnly = false }
            coreCount += 1
        }
        // A lone "-" is a bullet, a pause, or a stutter, not a scene break.
        if hyphenOnly, coreCount < 2 { return false }
        return coreCount > 0
    }

    private static func isOrnamentSeparator(_ trimmed: String) -> Bool {
        var ornamentChars: [Character] = []
        var letters = Set<Character>()
        var symbolCount = 0

        for character in trimmed {
            if character.isWhitespace { continue }
            if ornamentCharacters.contains(character) {
                ornamentChars.append(character)
                if ornamentLetters.contains(character) {
                    for lowered in character.lowercased() {
                        letters.insert(lowered)
                    }
                }
            } else if separatorSymbols.contains(character) {
                symbolCount += 1
            } else {
                return false
            }
        }

        // One letter only: `xXx` / `o0o` / `oOo` are breaks. `Xox`, `oxo` and `ox` are names.
        guard letters.count == 1 else { return false }
        let hasRepeatingOrnament = Set(ornamentChars.map { $0.lowercased() }).count < ornamentChars.count

        if symbolCount == 0 {
            return trimmed.count <= maxPureOrnamentLength
                && ornamentChars.count >= 3
                && hasRepeatingOrnament
        }

        // Combined ornament like `-x-x-x-` or `~o0o~`: require repeating ornament
        // characters (≥3, or ≥2 with ≥2 symbols) so stutters like `O-` stay prose.
        guard ornamentChars.count <= maxPureOrnamentLength, hasRepeatingOrnament else {
            return false
        }
        return ornamentChars.count >= 3 || (ornamentChars.count >= 2 && symbolCount >= 2)
    }

    private static func endsWithTerminalPunctuation(_ text: String) -> Bool {
        var slice = text[...]
        var strippedClosingQuote = false
        while let last = slice.last, closingDelimiters.contains(last) {
            if closingQuotes.contains(last) {
                strippedClosingQuote = true
            }
            slice = slice.dropLast()
        }
        guard let coreLast = slice.last else { return false }
        if terminalPunctuation.contains(coreLast) { return true }
        // Interrupted dialogue ending with a dash inside closing quotes (`—”`, `—"`).
        if strippedClosingQuote, coreLast == "—" || coreLast == "–" { return true }
        return false
    }

    private static func endsWithClauseBreak(_ text: String) -> Bool {
        var slice = text[...]
        while let last = slice.last, closingQuotes.contains(last) {
            slice = slice.dropLast()
        }
        guard let coreLast = slice.last else { return false }
        return coreLast == "," || coreLast == ";"
    }

    static func isExplicitChapterHeading(_ text: String) -> Bool {
        guard !text.contains("\n") else { return false }
        if isStandaloneHeading(text) { return true }
        if PlainTextWorkConverter.isChapterHeading(text) { return true }
        let stripped = text
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "_", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty, stripped.count <= 100 else { return false }
        return isStandaloneHeading(stripped) || PlainTextWorkConverter.isChapterHeading(stripped)
    }

    private static func isStandaloneHeading(_ text: String) -> Bool {
        guard text.count <= 100 else { return false }
        let lowered = text.lowercased()
        if standaloneHeadings.contains(lowered) { return true }
        guard let colon = text.firstIndex(of: ":") else { return false }
        let word = text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard standaloneHeadings.contains(word) else { return false }
        let subtitle = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return !PlainTextWorkConverter.isProseSubtitle(subtitle)
    }
}
