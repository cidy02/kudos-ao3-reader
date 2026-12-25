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
        /// that is only the right chapter: the words were edited since, or are in it more
        /// than once.
        let showsMark: Bool
    }

    let pages: [Page]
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
        let expected = expectedPage(title: title, chapter: stored.chapterNumber, ownPage: ownPage)
        let quote = Self.folded(stored.highlight)

        guard !quote.isEmpty else {
            // A bookmark is a place in a chapter, with no words to look for.
            guard let expected else { return nil }
            if expected == ownPage { return Place(locatorString: mark.locatorString, showsMark: true) }
            return Place(locatorString: locator(page: expected, progression: stored.progression), showsMark: true)
        }

        let before = Self.folded(stored.before)
        let after = Self.folded(stored.after)
        if let expected {
            let page = text(expected)
            if let hit = page.onlyMatch(quote, before: before, after: after) {
                if expected == ownPage { return Place(locatorString: mark.locatorString, showsMark: true) }
                return Place(locatorString: locator(page: expected, passage: page.passage(hit)), showsMark: true)
            }
        }
        // Not in the chapter it was in: anywhere else, but only as the one place that has
        // the same words around it too, and only when that is enough words to tell.
        var found: (page: Int, hit: Range<Int>)?
        let tells = quote.count + min(before.count, Self.flankLength) + min(after.count, Self.flankLength) >= 24
        for index in pages.indices where tells && index != expected {
            let hits = text(index).matches(quote, before: before, after: after)
            guard !hits.isEmpty else { continue }
            guard found == nil, hits.count == 1 else {
                found = nil
                break
            }
            found = (index, hits[0])
        }
        if let found {
            return Place(
                locatorString: locator(page: found.page, passage: text(found.page).passage(found.hit)),
                showsMark: true
            )
        }
        return expected.map {
            Place(locatorString: locator(page: $0, progression: stored.progression), showsMark: false)
        }
    }

    // MARK: Chapters

    private func page(named href: String) -> Int? {
        let key = ReaderSectionBuilder.hrefKey(href)
        return pages.firstIndex { ReaderSectionBuilder.hrefKey($0.href) == key }
    }

    /// The page a mark's chapter is on now. A chapter's own name follows it when a new
    /// chapter goes in before it; a chapter with no name of its own is known by its number.
    private func expectedPage(title: String, chapter: Int?, ownPage: Int?) -> Int? {
        let name = Self.chapterName(title)
        if let ownPage, title.isEmpty || Self.chapterName(pages[ownPage].title) == name { return ownPage }
        if let name {
            let named = pages.indices.filter { Self.chapterName(pages[$0].title) == name }
            if named.count == 1 { return named[0] }
        }
        if let number = Self.chapterNumber(title) ?? chapter,
           let numbered = pages.firstIndex(where: { $0.chapterNumber == number }) {
            return numbered
        }
        return ownPage
    }

    /// "Chapter 3: The Lamp" and "The Lamp" are "the lamp"; "Chapter 3" has no name.
    static func chapterName(_ title: String) -> String? {
        var rest = Substring(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        if let number = rest.range(of: #"^chapter\s+\d+\s*(?::\s*|$)"#, options: .regularExpression) {
            rest = rest[number.upperBound...]
        }
        return rest.isEmpty ? nil : String(rest)
    }

    static func chapterNumber(_ title: String) -> Int? {
        guard let match = title.range(of: #"(?i)^\s*chapter\s+\d+"#, options: .regularExpression) else { return nil }
        return Int(title[match].filter(\.isNumber))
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
        let quote = folded(first.highlight)
        guard !quote.isEmpty, quote == folded(second.highlight) else { return false }
        return flanks(folded(first.before).reversed(), folded(second.before).reversed())
            && flanks(folded(first.after), folded(second.after))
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

    /// Letters and marks only. The two copies differ in the space between their tags, and
    /// a selection carries whichever its page had.
    private static func folded(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { !isSpace($0) }
    }

    fileprivate static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar.value == 0x200B || scalar.value == 0xFEFF || scalar.value == 0xAD
    }

    private static let flankLength = 24

    /// As much as either side has, up to a few words. A mark at the very start of a page
    /// has nothing before it to compare.
    fileprivate static func flanks(
        _ stored: some Sequence<Unicode.Scalar>, _ here: some Sequence<Unicode.Scalar>
    ) -> Bool {
        zip(stored, here).prefix(flankLength).allSatisfy { $0 == $1 }
    }

    /// A page's words, as the reader's page counts them, with the spaces taken out for
    /// looking and kept for giving the passage back.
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

        private func occurrences(of quote: [Unicode.Scalar]) -> [Range<Int>] {
            guard let first = quote.first, quote.count <= letters.count else { return [] }
            var found: [Range<Int>] = []
            var index = 0
            while index + quote.count <= letters.count {
                if letters[index] == first, letters[index..<(index + quote.count)].elementsEqual(quote) {
                    found.append(index..<(index + quote.count))
                }
                index += 1
            }
            return found
        }

        /// Where the quote is with the same words on both sides.
        func matches(_ quote: [Unicode.Scalar], before: [Unicode.Scalar], after: [Unicode.Scalar]) -> [Range<Int>] {
            occurrences(of: quote).filter { hasBefore(before, $0) && hasAfter(after, $0) }
        }

        /// The one place the quote can be, or nil when it could be more than one. A quote
        /// that is in the chapter once may have had the words on one side edited.
        func onlyMatch(
            _ quote: [Unicode.Scalar], before: [Unicode.Scalar], after: [Unicode.Scalar]
        ) -> Range<Int>? {
            let all = occurrences(of: quote)
            if all.count == 1, let only = all.first {
                return hasBefore(before, only) || hasAfter(after, only) ? only : nil
            }
            let exact = all.filter { hasBefore(before, $0) && hasAfter(after, $0) }
            return exact.count == 1 ? exact[0] : nil
        }

        private func hasBefore(_ before: [Unicode.Scalar], _ hit: Range<Int>) -> Bool {
            ReaderMarkPlacer.flanks(before.reversed(), letters[..<hit.lowerBound].reversed())
        }

        private func hasAfter(_ after: [Unicode.Scalar], _ hit: Range<Int>) -> Bool {
            ReaderMarkPlacer.flanks(after, letters[hit.upperBound...])
        }

        /// The passage as this page writes it, with a line or so on either side.
        func passage(_ hit: Range<Int>) -> Passage {
            let start = positions[hit.lowerBound]
            let end = positions[hit.upperBound - 1] + 1
            func string(_ range: Range<Int>) -> String {
                var text = String.UnicodeScalarView()
                text.append(contentsOf: raw[range])
                return String(text)
            }
            return Passage(
                quote: string(start..<end),
                before: string(max(0, start - 200)..<start),
                after: string(end..<min(raw.count, end + 200)),
                progression: Double(start) / Double(max(raw.count, 1))
            )
        }
    }
}
