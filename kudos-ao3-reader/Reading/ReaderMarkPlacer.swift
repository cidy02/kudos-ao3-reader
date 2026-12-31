import Foundation
import SwiftSoup

/// Finds a highlight, note or bookmark in the copy of a work that is open
/// (`docs/html-library/DESIGN.md`, "Anchors").
///
/// A mark is stored as a place in the copy it was made in. The EPUB and the HTML copy of
/// a work hold the same words on differently named pages, and a re-downloaded HTML copy
/// can have its chapters moved along by a new one. So a mark is found again by its
/// chapter and its words, when the book opens. The stored mark is never rewritten: it
/// stays right for the copy it was made in.
nonisolated struct ReaderMarkPlacer: Sendable {
    struct Mark: Equatable, Sendable {
        let id: UUID
        let locatorString: String
        /// The chapter's title when the mark was made.
        let chapterTitle: String
    }

    struct Page: Sendable {
        let href: String
        let mediaType: String
        let title: String
        /// 1-based, nil for the preface and afterword.
        let chapterNumber: Int?
    }

    struct Place: Equatable, Sendable {
        let locatorString: String
        /// The marked words are there, so the page can show the mark. False for a place
        /// that is only the right chapter: the words were edited since, or can't be told
        /// from others like them.
        let showsMark: Bool
    }

    /// Letters compared on each side of a quote to say it is the same place.
    private static let context = 24
    /// Fewer letters than this say nothing: "and" is everywhere.
    private static let evidence = 8

    let pages: [Page]
    var workTitle = ""
    /// The markup of a page, nil when it can't be read. Asked for only as needed: most
    /// marks need just their own chapter.
    let markup: @Sendable (Int) -> String?

    /// A mark with no place here is left out. Call it off the main actor.
    func places(for marks: [Mark]) -> [UUID: Place] {
        var texts: [Int: PageText] = [:]
        func text(_ index: Int) -> PageText {
            if let known = texts[index] { return known }
            let read = PageText(markup: markup(index) ?? "")
            texts[index] = read
            return read
        }
        var places: [UUID: Place] = [:]
        for mark in marks {
            if Task.isCancelled { return [:] }
            places[mark.id] = place(mark, text: text)
        }
        return places
    }

    private func place(_ mark: Mark, text: (Int) -> PageText) -> Place? {
        guard let stored = StoredLocator(mark.locatorString) else { return nil }
        let title = mark.chapterTitle.isEmpty ? stored.title : mark.chapterTitle
        let ownPage = page(named: stored.href)
        let expected = expectedPage(title: title, was: stored.chapterNumber, ownPage: ownPage)
        let asStored = Place(locatorString: mark.locatorString, showsMark: true)

        let quote = Self.letters(stored.highlight)
        guard !quote.isEmpty else {
            // A bookmark is a place in a chapter, with no words to look for.
            guard let expected else { return nil }
            if expected == ownPage { return asStored }
            return Place(locatorString: locator(page: expected, progression: stored.progression), showsMark: true)
        }
        let before = Self.letters(stored.before)
        let after = Self.letters(stored.after)

        if let expected {
            let page = text(expected)
            let found = page.matches(quote, before: before, after: after)
            let clear = found.filter(\.isClear)
            if let best = Self.best(clear, near: stored.progression) ?? (found.count == 1 ? found.first : nil),
               best.isClear || best.isLikely || expected == ownPage && best.agreesBefore && best.agreesAfter {
                // On its own page the reader puts a stored mark back itself, as in an EPUB.
                if expected == ownPage { return asStored }
                return Place(locatorString: locator(page: expected, passage: page.passage(best)), showsMark: true)
            }
        }
        // Not in the chapter it was in: anywhere else, but only as the one place that has
        // the same words around it too, and only when that is enough words to tell.
        if quote.count + min(before.count, Self.context) + min(after.count, Self.context) >= Self.context {
            var found: (page: Int, match: Match)?
            var count = 0
            for index in pages.indices where index != expected && count < 2 {
                for match in text(index).matches(quote, before: before, after: after) where match.isClear {
                    found = (index, match)
                    count += 1
                }
            }
            if count == 1, let found {
                return Place(
                    locatorString: locator(page: found.page, passage: text(found.page).passage(found.match)),
                    showsMark: true
                )
            }
        }
        return expected.map {
            Place(locatorString: locator(page: $0, progression: stored.progression), showsMark: false)
        }
    }

    /// The match with the most of the stored words around it. Several can have them all,
    /// where a passage repeats: then the one nearest to where the mark was.
    private static func best(_ matches: [Match], near progression: Double) -> Match? {
        guard let most = matches.map(\.shared).max() else { return nil }
        return matches.filter { $0.shared == most }
            .min { abs($0.progression - progression) < abs($1.progression - progression) }
    }

    // MARK: Chapters

    private func page(named href: String) -> Int? {
        let key = ReaderSectionBuilder.hrefKey(href)
        return pages.firstIndex { ReaderSectionBuilder.hrefKey($0.href) == key }
    }

    /// The page a mark's chapter is on now.
    private func expectedPage(title: String, was: Int?, ownPage: Int?) -> Int? {
        let stored = ReaderChapterTitles.folded(title)
        if let ownPage, stored.isEmpty || ReaderChapterTitles.folded(pages[ownPage].title) == stored {
            return ownPage
        }
        let meaning = ReaderChapterTitles.meaning(of: title)
        if meaning == .preface || meaning == .afterword, was == nil {
            return pages.firstIndex {
                $0.chapterNumber == nil && ReaderChapterTitles.meaning(of: $0.title) == meaning
            }
        }
        let chapters = pages.indices.filter { pages[$0].chapterNumber != nil }
        return ReaderChapterTitles(chapters.map { pages[$0].title }, workTitle: workTitle).number(for: title, was: was)
            .map { chapters[$0 - 1] } ?? ownPage
    }

    // MARK: Locators

    private func locator(page: Int, progression: Double) -> String {
        encode(page: page, progression: progression, text: nil)
    }

    private func locator(page: Int, passage: PageText.Passage) -> String {
        encode(page: page, progression: passage.progression, text: [
            "before": passage.before, "highlight": passage.quote, "after": passage.after
        ])
    }

    private func encode(page: Int, progression: Double, text: [String: String]?) -> String {
        var object: [String: Any] = [
            "href": pages[page].href, "type": pages[page].mediaType, "title": pages[page].title,
            "locations": ["progression": min(max(progression, 0), 1)]
        ]
        object["text"] = text
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Two marks on the same words in the same place, whichever copies they were made in.
    static func isSamePassage(_ first: String, _ second: String) -> Bool {
        guard let first = StoredLocator(first), let second = StoredLocator(second),
              ReaderSectionBuilder.hrefKey(first.href) == ReaderSectionBuilder.hrefKey(second.href)
        else { return false }
        let quote = letters(first.highlight)
        guard !quote.isEmpty, quote == letters(second.highlight) else { return false }
        // As much as both have: a page gives a selection no more than a line or two.
        func agree(_ one: some Sequence<Unicode.Scalar>, _ other: some Sequence<Unicode.Scalar>) -> Bool {
            zip(one, other).allSatisfy { $0 == $1 }
        }
        return agree(letters(first.before).reversed(), letters(second.before).reversed())
            && agree(letters(first.after), letters(second.after))
    }

    // MARK: Text

    /// The parts of a stored locator this needs, as plain JSON.
    private struct StoredLocator {
        let href: String
        let title: String
        let progression: Double
        let highlight: String
        let before: String
        let after: String

        /// An HTML page's name says which chapter it is.
        var chapterNumber: Int? {
            let key = ReaderSectionBuilder.hrefKey(href)
            guard ReaderCopy(pageHref: key) == .html else { return nil }
            return Int(key.dropFirst(ReaderCopy.htmlPagePrefix.count).filter(\.isNumber))
        }

        init?(_ string: String) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any],
                  let href = object["href"] as? String else { return nil }
            let text = object["text"] as? [String: Any]
            self.href = href
            title = object["title"] as? String ?? ""
            progression = (object["locations"] as? [String: Any])?["progression"] as? Double ?? 0
            highlight = text?["highlight"] as? String ?? ""
            before = text?["before"] as? String ?? ""
            after = text?["after"] as? String ?? ""
        }
    }

    /// Without the white space. The two copies differ in the space between their tags, and
    /// a selection carries whichever its page had.
    private static func letters(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { !isSpace($0) }
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar.value == 0x200B || scalar.value == 0xFEFF || scalar.value == 0xAD
    }

    private struct Match {
        let range: Range<Int>
        let progression: Double
        /// How many letters agree on each side, counted out from the quote.
        let before: Int
        let after: Int
        /// The side agrees as far as it is compared, or as far as either has any.
        let agreesBefore: Bool
        let agreesAfter: Bool
        let quoteLength: Int

        var shared: Int { before + after }

        /// The same place: the words on both sides, and enough of them to mean something.
        /// A mark at the edge of a page has words on one side only.
        var isClear: Bool {
            agreesBefore && agreesAfter
                && (shared >= ReaderMarkPlacer.evidence || quoteLength >= ReaderMarkPlacer.context)
        }

        /// The words on one side only: the author may have edited the other.
        var isLikely: Bool {
            (agreesBefore && before >= ReaderMarkPlacer.evidence)
                || (agreesAfter && after >= ReaderMarkPlacer.evidence)
        }
    }

    /// A page's words, as the reader's page counts them, with the white space taken out
    /// for looking and kept for giving the passage back.
    private struct PageText {
        struct Passage {
            let quote: String
            let before: String
            let after: String
            let progression: Double
        }

        private let raw: [Unicode.Scalar]
        private let letters: [Unicode.Scalar]
        /// Where each letter is in `raw`.
        private let positions: [Int]

        init(markup: String) {
            var text = ""
            if let body = try? SwiftSoup.parse(markup).body() { Self.collect(body, into: &text) }
            raw = Array(text.unicodeScalars)
            var letters: [Unicode.Scalar] = []
            var positions: [Int] = []
            for (index, scalar) in raw.enumerated() where !ReaderMarkPlacer.isSpace(scalar) {
                letters.append(scalar)
                positions.append(index)
            }
            self.letters = letters
            self.positions = positions
        }

        /// What `textContent` gives the page's own script, which puts the mark back.
        private static func collect(_ body: Element, into text: inout String) {
            var stack: [Node] = [body]
            while let node = stack.popLast() {
                if let words = node as? TextNode {
                    text += words.getWholeText()
                } else {
                    stack.append(contentsOf: node.getChildNodes().reversed())
                }
            }
        }

        /// Everywhere the quote is, with how much of the stored context is around it.
        func matches(_ quote: [Unicode.Scalar], before: [Unicode.Scalar], after: [Unicode.Scalar]) -> [Match] {
            guard let first = quote.first, quote.count <= letters.count else { return [] }
            var found: [Match] = []
            for start in 0 ... letters.count - quote.count where letters[start] == first {
                let range = start..<(start + quote.count)
                guard letters[range].elementsEqual(quote) else { continue }
                let sharedBefore = Self.shared(before.reversed(), letters[..<range.lowerBound].reversed())
                let sharedAfter = Self.shared(after, letters[range.upperBound...])
                let compared = ReaderMarkPlacer.context
                found.append(Match(
                    range: range,
                    progression: Double(positions[start]) / Double(max(raw.count, 1)),
                    before: sharedBefore, after: sharedAfter,
                    agreesBefore: sharedBefore >= min(compared, before.count, range.lowerBound),
                    agreesAfter: sharedAfter >= min(compared, after.count, letters.count - range.upperBound),
                    quoteLength: quote.count
                ))
            }
            return found
        }

        private static func shared(
            _ stored: some Sequence<Unicode.Scalar>, _ here: some Sequence<Unicode.Scalar>
        ) -> Int {
            var count = 0
            for (one, other) in zip(stored, here) {
                guard one == other else { break }
                count += 1
            }
            return count
        }

        /// The passage as this page writes it, with a line or so on either side.
        func passage(_ match: Match) -> Passage {
            let start = positions[match.range.lowerBound]
            let end = positions[match.range.upperBound - 1] + 1
            func string(_ range: Range<Int>) -> String {
                var text = String.UnicodeScalarView()
                text.append(contentsOf: raw[range])
                return String(text)
            }
            return Passage(
                quote: string(start..<end),
                before: string(max(0, start - 200)..<start),
                after: string(end..<min(raw.count, end + 200)),
                progression: match.progression
            )
        }
    }
}
