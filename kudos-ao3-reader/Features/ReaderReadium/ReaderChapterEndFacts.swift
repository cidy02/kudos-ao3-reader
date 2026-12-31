import Foundation
import SwiftSoup

/// Pure logic and copy for the Reader's end-of-chapter card (Reader-ChapterEnd, T-554)
/// and the caught-up line on the end-of-work card (Reader-CaughtUp).
enum ReaderChapterEndFacts {
    /// A chapter whose last page is on screen, and the chapter a swipe turns to.
    struct ChapterEnd: Equatable {
        let spineIndex: Int
        /// 1-based story-chapter numbers (never raw spine positions).
        let storyChapter: Int
        let nextSpineIndex: Int
        let nextStoryChapter: Int
    }

    /// The end-of-chapter state for the spine item whose trailing edge is on screen, or nil.
    /// Only a real story chapter with another story chapter after it qualifies: Preface,
    /// Summary, a lone Afterword, and the publication's final page (the end-of-work card's)
    /// never do.
    ///
    /// A long chapter can be split over several files, of which the contents list only the
    /// first; the rest are `.other`. The chapter ends with the last of them, so the card
    /// only ever turns to the very next file and never skips one the reader hasn't seen.
    static func chapterEnd(endingSpineIndex: Int?, sections: [ReaderSection]) -> ChapterEnd? {
        guard let index = endingSpineIndex,
              sections.indices.contains(index), sections.indices.contains(index + 1),
              sections[index].kind == .chapter || sections[index].kind == .other,
              let story = sections[...index].last(where: { $0.kind != .other })?.storyChapterIndex,
              let nextStory = sections[index + 1].storyChapterIndex
        else { return nil }
        let next = sections[index + 1]
        return ChapterEnd(
            spineIndex: index, storyChapter: story,
            nextSpineIndex: next.spineIndex, nextStoryChapter: nextStory
        )
    }

    static func heading(chapter: Int) -> String { "End of Chapter \(chapter)" }

    /// "Chapter 8: The Tide Table"; the section's own title when it already says "Chapter",
    /// "Chapter 8" when the EPUB gave no title.
    static func nextChapterTitle(number: Int, sectionTitle: String) -> String {
        let title = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return "Chapter \(number)" }
        if title.lowercased().hasPrefix("chapter") { return title }
        return "Chapter \(number): \(title)"
    }

    /// "About 15 min" for the next chapter, from the work's per-chapter word counts. Nil when
    /// the counts are missing or do not line up with the story chapters (never a guess).
    static func nextChapterTime(
        chapterWordCounts: [Int], storyChapterTotal: Int, nextStoryChapter: Int
    ) -> String? {
        guard chapterWordCounts.count == storyChapterTotal,
              chapterWordCounts.indices.contains(nextStoryChapter - 1),
              let estimate = ReadingQueueFacts.readingTimeEstimate(
                  wordCount: chapterWordCounts[nextStoryChapter - 1]
              )
        else { return nil }
        return estimate.prefix(1).uppercased() + estimate.dropFirst()
    }

    /// "Chapter 7 of 20 · 12 posted". "Posted" appears only for
    /// a work still in progress (total unknown or larger than the posted count).
    static func footer(chapter: Int, totalChapters: Int?, postedChapters: Int) -> String {
        var parts = [totalChapters.map { "Chapter \(chapter) of \($0)" } ?? "Chapter \(chapter)"]
        if postedChapters > 0, totalChapters.map({ postedChapters < $0 }) ?? true {
            parts.append("\(postedChapters) posted")
        }
        return parts.joined(separator: " · ")
    }

    /// "Chapter 15 of 30 is the latest · updated Nov 3, 2026". AO3 gives a date, not a time, so
    /// the line says "updated <date>" and never invents "2 h ago". Nil with no posted count.
    static func latestChapterLine(
        postedChapters: Int, totalChapters: Int?, updated: String, copyBehind: Bool = false
    ) -> String? {
        guard postedChapters > 0 else { return nil }
        var line = totalChapters.map { "Chapter \(postedChapters) of \($0) is the latest" }
            ?? "Chapter \(postedChapters) is the latest"
        if copyBehind { line = "New chapters on AO3 · " + line }
        let date = updated.trimmingCharacters(in: .whitespacesAndNewlines)
        if !date.isEmpty { line += " · updated \(WorkStat.displayDate(date))" }
        return line
    }

    /// True when AO3 has posted more chapters than the downloaded EPUB holds, so the end of
    /// the book is the end of this copy, not "caught up". Unknown counts never claim it.
    static func isCopyBehind(postedChapters: Int, epubStoryChapters: Int) -> Bool {
        epubStoryChapters > 0 && postedChapters > epubStoryChapters
    }

    /// The same for the open book. An HTML copy that came shorter than AO3's count (chapters
    /// taken down since the count was read) isn't behind until that count moves.
    @MainActor
    static func isCopyBehind(work: SavedWork, copy: ReaderCopy, storyChapters: Int) -> Bool {
        if copy == .html, let held = AO3HTMLLibraryStore.copyChapters(forWorkID: work.id),
           held.count == storyChapters {
            return held.missing(posted: work.postedChapterCount) > 0
        }
        return isCopyBehind(postedChapters: work.postedChapterCount, epubStoryChapters: storyChapters)
    }

    /// Update can bring an HTML copy with more chapters than the open book. The book's end is
    /// not the end of the work then. An EPUB from elsewhere can list fewer chapters than it
    /// holds, so an EPUB whose chapters are all counted as seen ends the work as it always did.
    @MainActor
    static func hasMoreInHTMLCopy(work: SavedWork, copy: ReaderCopy, storyChapters: Int) -> Bool {
        guard AO3HTMLLibraryStore.hasCopy(forWorkID: work.id) else { return false }
        if copy == .epub, work.knownChapterCount > 0, work.knownChapterCount >= work.postedChapterCount { return false }
        return isCopyBehind(work: work, copy: copy, storyChapters: storyChapters)
    }

    /// Largest chapter source the optional note preview will parse.
    nonisolated static let maxNoteSourceBytes = 2_000_000

    /// AO3's trailing end-note block. The card's preview and the page's hide rule both use
    /// this selector, so they agree on which block it is. Opening notes and summaries do not match.
    nonisolated static let ao3EndNoteSelector = "[id^=endnotes], div.end.notes, div.endnotes"

    /// Hides the AO3 block above. Quoted the same way the old in-book card did; the selector is
    /// `ao3EndNoteSelector`.
    nonisolated static let ao3EndNoteHideRule =
        "[id^=\"endnotes\"], div.end.notes, div.endnotes { display: none !important; }"

    /// The same block in a page of an HTML copy, where it is known exactly. "endnotes" is a
    /// class an author can use inside the story, whose words must stay where they are.
    nonisolated static let htmlCopyEndNoteSelector = "body > div.meta[id^=endnotes]"
    nonisolated static let htmlCopyEndNoteHideRule =
        "body > div.meta[id^=\"endnotes\"] { display: none !important; }"

    /// Attribute written onto the one trailing `<aside class="author-note">` `endNote`
    /// returns. The hide rule matches this marker, not `:last-of-type`: an opening aside
    /// in another parent is also the last aside of its own parent.
    nonisolated static let trailingEndNoteMarker = "data-kudos-trailing-endnote"

    /// Hides only the marked trailing aside. A leading aside is the opening note and
    /// must stay on the page.
    nonisolated static let convertedTrailingEndNoteHideRule =
        "[\(trailingEndNoteMarker)] { display: none !important; }"

    /// The author's end note from one chapter's XHTML, or nil when the chapter has none (the
    /// card then leaves the note out). Same AO3 markers the word counter strips as apparatus.
    nonisolated static func endNote(fromChapterXHTML xhtml: String, copy: ReaderCopy = .epub) -> String? {
        trailingEndNote(in: xhtml, copy: copy)?.text
    }

    /// XHTML the navigator serves for one chapter. When `hideTrailingEndNote` is true and this
    /// chapter has the note the card will show, the trailing block is `display: none` and the
    /// text stays in the file (search and Read Aloud still see it). Otherwise the bytes are
    /// unchanged, so a chapter with the card off keeps its note on the page.
    nonisolated static func servedChapterXHTML(
        _ xhtml: String, hideTrailingEndNote: Bool, copy: ReaderCopy = .epub
    ) -> String {
        guard hideTrailingEndNote, let note = trailingEndNote(in: xhtml, copy: copy) else { return xhtml }
        let marked = note.kind == .convertedAside ? markingTrailingAside(in: xhtml) : xhtml
        return injectingHideStyle(note.hideRule, into: marked)
    }

    /// Whether the text that comes `offset` characters into the chapter, not counting spaces, is in the
    /// trailing note the hide rule takes off the page. A place there is gone once the note is hidden.
    /// By place, not by wording: a note can repeat a line of the story.
    nonisolated static func trailingEndNoteHolds(
        textAt offset: Int, chapterXHTML xhtml: String, copy: ReaderCopy = .epub
    ) -> Bool {
        guard trailingEndNote(in: xhtml, copy: copy) != nil, let doc = try? SwiftSoup.parse(xhtml),
              let body = doc.body() else { return false }
        let notes: [Element]
        if copy == .html {
            notes = (try? doc.select(htmlCopyEndNoteSelector).array()) ?? []
        } else if let ao3 = try? doc.select(ao3EndNoteSelector).array(), !ao3.isEmpty {
            notes = ao3
        } else {
            notes = convertedTrailingNote(in: doc).map { [$0] } ?? []
        }
        var passed = 0
        /// Nil until the text at `offset` has gone by.
        func isInNote(_ node: Node, insideNote: Bool) -> Bool? {
            if let text = node as? TextNode {
                // As the page counts it: UTF-16, without what a page and its markup disagree on.
                passed += text.getWholeText().unicodeScalars.reduce(0) { count, scalar in
                    let properties = scalar.properties
                    return properties.isWhitespace || properties.isDefaultIgnorableCodePoint
                        ? count : count + UTF16.width(scalar)
                }
                return passed > offset ? insideNote : nil
            }
            let insideNote = insideNote || notes.contains { $0 === node }
            for child in node.getChildNodes() {
                if let found = isInNote(child, insideNote: insideNote) { return found }
            }
            return nil
        }
        return isInNote(body, insideNote: false) ?? false
    }

    private nonisolated struct TrailingEndNote {
        enum Kind { case ao3, htmlCopy, convertedAside }
        let kind: Kind
        let text: String

        var hideRule: String {
            switch kind {
            case .ao3: ReaderChapterEndFacts.ao3EndNoteHideRule
            case .htmlCopy: ReaderChapterEndFacts.htmlCopyEndNoteHideRule
            case .convertedAside: ReaderChapterEndFacts.convertedTrailingEndNoteHideRule
            }
        }
    }

    /// The same block `endNote` returns, plus which hide rule matches it. Nil for an opening
    /// note, a bare "End Notes:" heading, or a chapter with no end note.
    private nonisolated static func trailingEndNote(in xhtml: String, copy: ReaderCopy) -> TrailingEndNote? {
        guard !xhtml.isEmpty, xhtml.utf8.count <= maxNoteSourceBytes, mayHoldEndNote(xhtml, copy: copy),
              let doc = try? SwiftSoup.parse(xhtml) else { return nil }
        let kind: TrailingEndNote.Kind
        let container: Element
        if copy == .html {
            guard let block = try? doc.select(htmlCopyEndNoteSelector).first() else { return nil }
            kind = .htmlCopy
            container = block
        } else if let ao3 = try? doc.select(ao3EndNoteSelector).first() {
            kind = .ao3
            container = ao3
        } else if let converted = convertedTrailingNote(in: doc) {
            kind = .convertedAside
            container = converted
        } else {
            return nil
        }
        let quote = (try? container.select("blockquote.userstuff, blockquote").first()) ?? nil
        let source = quote ?? container
        guard let text = try? source.text() else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare "End Notes:" heading with no body is not a note.
        let heading = cleaned.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        guard !cleaned.isEmpty, !["notes", "end notes", "endnotes"].contains(heading) else {
            return nil
        }
        return TrailingEndNote(kind: kind, text: cleaned)
    }

    /// False when a chapter can't match any of the selectors, so that it isn't parsed only to
    /// find that out: Find and Read Aloud read every chapter through here.
    nonisolated static func mayHoldEndNote(_ xhtml: String, copy: ReaderCopy) -> Bool {
        if copy == .html { return xhtml.contains(" id=\"endnotes") }
        return ["notes", "author-note"].contains { xhtml.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// A converted (imported) work's author note sits in `<aside class="author-note">`. Only one
    /// that trails the text counts as an end note: a leading note is the chapter's opening note.
    nonisolated private static func convertedTrailingNote(in doc: Document) -> Element? {
        guard let last = (try? doc.select("aside.author-note"))?.last(),
              let parent = last.parent(), parent.children().count > 1 else { return nil }
        let next: Element? = (try? last.nextElementSibling()) ?? nil
        return next == nil ? last : nil
    }

    /// Writes `trailingEndNoteMarker` onto the last `aside.author-note` only — the element
    /// `convertedTrailingNote` returns. The rest of the chapter is not re-serialized.
    private nonisolated static func markingTrailingAside(in xhtml: String) -> String {
        guard let tag = lastAuthorNoteAsideOpenTag(in: xhtml) else { return xhtml }
        if xhtml[tag].localizedCaseInsensitiveContains(trailingEndNoteMarker) { return xhtml }
        var copy = xhtml
        copy.insert(contentsOf: " \(trailingEndNoteMarker)=\"\"", at: tag.upperBound)
        return copy
    }

    /// Range of the last `<aside class="…author-note…">` open tag, up to but not including `>`.
    /// An aside inside `<!-- -->` is not an element (SwiftSoup drops it), so it cannot be the one
    /// `convertedTrailingNote` returns.
    private nonisolated static func lastAuthorNoteAsideOpenTag(in xhtml: String) -> Range<String.Index>? {
        var search = xhtml.startIndex..<xhtml.endIndex
        var last: Range<String.Index>?
        while search.lowerBound < xhtml.endIndex {
            let comment = xhtml.range(of: "<!--", range: search)
            let aside = xhtml.range(of: "<aside", options: [.caseInsensitive], range: search)
            if let comment, aside == nil || comment.lowerBound < aside?.lowerBound ?? comment.lowerBound {
                guard let end = xhtml.range(of: "-->", range: comment.upperBound..<xhtml.endIndex) else {
                    break
                }
                search = end.upperBound..<xhtml.endIndex
                continue
            }
            guard let start = aside else { break }
            let nameEnd = start.upperBound
            if nameEnd < xhtml.endIndex {
                let next = xhtml[nameEnd]
                if next != ">" && next != "/" && !next.isWhitespace {
                    search = nameEnd..<xhtml.endIndex
                    continue
                }
            }
            guard let end = openTagEnd(in: xhtml, from: nameEnd) else { break }
            if tagHasClass(xhtml[start.lowerBound..<end], token: "author-note") {
                last = start.lowerBound..<end
            }
            guard let after = xhtml.index(end, offsetBy: 1, limitedBy: xhtml.endIndex) else { break }
            search = after..<xhtml.endIndex
        }
        return last
    }

    private nonisolated static func openTagEnd(in xhtml: String, from index: String.Index) -> String.Index? {
        var cursor = index
        var quote: Character?
        while cursor < xhtml.endIndex {
            let character = xhtml[cursor]
            if let openQuote = quote {
                if character == openQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                return cursor
            }
            cursor = xhtml.index(after: cursor)
        }
        return nil
    }

    private nonisolated static func tagHasClass(_ tag: Substring, token: String) -> Bool {
        let source = String(tag)
        var cursor = source.startIndex
        while cursor < source.endIndex {
            guard let key = source.range(of: "class", options: [.caseInsensitive], range: cursor..<source.endIndex) else {
                return false
            }
            if key.lowerBound > source.startIndex {
                let previous = source[source.index(before: key.lowerBound)]
                if previous.isLetter || previous.isNumber || previous == "-" || previous == "_" {
                    cursor = key.upperBound
                    continue
                }
            }
            var valueStart = key.upperBound
            while valueStart < source.endIndex, source[valueStart].isWhitespace {
                valueStart = source.index(after: valueStart)
            }
            guard valueStart < source.endIndex, source[valueStart] == "=" else {
                cursor = key.upperBound
                continue
            }
            valueStart = source.index(after: valueStart)
            while valueStart < source.endIndex, source[valueStart].isWhitespace {
                valueStart = source.index(after: valueStart)
            }
            // `class=foo` with no quotes is not this attribute (it may be text inside an
            // earlier one, such as `data-note="class=foo"`). Keep scanning for a real class.
            guard valueStart < source.endIndex, source[valueStart] == "\"" || source[valueStart] == "'" else {
                cursor = valueStart
                continue
            }
            let quote = source[valueStart]
            let tokensStart = source.index(after: valueStart)
            guard let tokensEnd = source[tokensStart...].firstIndex(of: quote) else { return false }
            let tokens = source[tokensStart..<tokensEnd].split { $0.isWhitespace }
            if tokens.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
                return true
            }
            cursor = source.index(after: tokensEnd)
        }
        return false
    }

    /// Inserts the hide rule without rewriting the rest of the chapter, so an opening note's
    /// markup stays byte-for-byte. The rule has no `<`, `>` or `&`. A missing or uppercase
    /// `</head>` still lands inside the document: before `</head>` when one sits above
    /// `</body>`, otherwise before `</body>` or `</html>`. Never after `</html>`.
    private nonisolated static func injectingHideStyle(_ css: String, into xhtml: String) -> String {
        let style = "<style id=\"kudos-hide-trailing-endnote\">\(css)</style>"
        // With its bracket: in the story's own words that is written "&lt;".
        if xhtml.contains("<style id=\"kudos-hide-trailing-endnote\"") { return xhtml }
        guard let anchor = hideStyleInsertionPoint(in: xhtml) else { return xhtml }
        var copy = xhtml
        copy.insert(contentsOf: style, at: anchor)
        return copy
    }

    /// Index at which the style element is inserted. Nil when the chapter has no close
    /// tag the style can sit in front of.
    private nonisolated static func hideStyleInsertionPoint(in xhtml: String) -> String.Index? {
        if let body = xhtml.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            let headLimit = xhtml.startIndex..<body.lowerBound
            if let head = xhtml.range(
                of: "</head>", options: [.caseInsensitive, .backwards], range: headLimit
            ) {
                return head.lowerBound
            }
            return body.lowerBound
        }
        if let html = xhtml.range(of: "</html>", options: [.caseInsensitive, .backwards]) {
            return html.lowerBound
        }
        return nil
    }
}
