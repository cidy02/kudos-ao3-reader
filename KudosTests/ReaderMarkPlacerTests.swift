import Foundation
import Testing
@testable import Kudos

/// Highlights and bookmarks made in one copy of a work, found in the other, and in an
/// HTML copy whose chapters moved.
struct ReaderMarkPlacerTests {
    private static let lamp = "<p>The lamp hummed. Nobody spoke for a while.</p>"
        + "<p>The tide came in, and it went out again.</p>"
    private static let step = "<p>By morning the step was dry. Nobody spoke for a while.</p>"
        + "<p>Then the ferry called.</p>"

    private func placer(_ chapters: [(title: String, text: String)]) throws -> ReaderMarkPlacer {
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: chapters))
        return ReaderMarkPlacer(
            pages: book.pages.map {
                .init(href: $0.href, mediaType: "text/html", title: $0.title, chapterNumber: $0.kind.chapterNumber)
            },
            markup: { String(decoding: book.html(at: $0), as: UTF8.self) }
        )
    }

    private func mark(
        _ title: String, href: String = "OEBPS/split_002.xhtml", progression: Double = 0.5,
        _ highlight: String = "", before: String = "", after: String = ""
    ) throws -> ReaderMarkPlacer.Mark {
        var object: [String: Any] = [
            "href": href, "type": "application/xhtml+xml", "title": title,
            "locations": ["progression": progression, "position": 7, "cssSelector": "#x"]
        ]
        if !highlight.isEmpty { object["text"] = ["before": before, "highlight": highlight, "after": after] }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return .init(id: UUID(), locatorString: String(decoding: data, as: UTF8.self), chapterTitle: title)
    }

    private struct Found: Equatable {
        var href: String
        var quote: String?
        var showsMark: Bool
    }

    private func find(_ mark: ReaderMarkPlacer.Mark, in placer: ReaderMarkPlacer) throws -> Found? {
        guard let place = placer.places(for: [mark])[mark.id] else { return nil }
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(place.locatorString.utf8)) as? [String: Any]
        )
        return try Found(
            href: #require(object["href"] as? String),
            quote: (object["text"] as? [String: String])?["highlight"], showsMark: place.showsMark
        )
    }

    private let lampAndStep = [("Chapter 1: The Lamp", lamp), ("Chapter 2: The Step", step)]

    @Test func anEPUBHighlightIsFoundByItsWordsInItsChapter() throws {
        // The EPUB's page breaks its lines elsewhere.
        let mark = try mark(
            "Chapter 1: The Lamp", "hummed.\n   Nobody\u{A0}spoke", before: "Chapter 1: The Lamp\n\n  The lamp ",
            after: " for a while.\n\n\n  The tide"
        )
        let placer = try placer(lampAndStep)
        #expect(try find(mark, in: placer)
            == Found(href: "kudos-html-chapter-1.html", quote: "hummed. Nobody spoke", showsMark: true))
    }

    @Test func aHighlightAcrossParagraphsComesBackAsThisPageWritesIt() throws {
        let mark = try mark(
            "Chapter 1: The Lamp", "a while.\n\n\nThe tide came in", before: "Nobody spoke for ", after: ", and it went"
        )
        let found = try #require(try find(mark, in: placer(lampAndStep)))
        // No space between the paragraphs here: that is what this page's own text holds,
        // and the mark is put back by matching it.
        #expect(found.quote == "a while.The tide came in")
        #expect(found.showsMark)
    }

    @Test func aSentenceInTwoChaptersStaysInItsOwn() throws {
        let sentence = "Nobody spoke for a while."
        let placer = try placer(lampAndStep)
        let second = try mark("Chapter 2: The Step", sentence, before: "the step was dry. ", after: "Then the")
        #expect(try find(second, in: placer)?.href == "kudos-html-chapter-2.html")
        let first = try mark("Chapter 1: The Lamp", sentence, before: "The lamp hummed. ", after: "The tide")
        #expect(try find(first, in: placer)?.href == "kudos-html-chapter-1.html")
    }

    @Test func twoCopiesOfOneSentenceInAChapterAreToldApartByWhatIsAround() throws {
        let placer = try placer([("Chapter 1", "<p>First: go home. Then rain.</p><p>Second: go home. Then sun.</p>")])
        let second = try mark("Chapter 1", "go home.", before: "Then rain. Second: ", after: " Then sun.")
        let place = try #require(placer.places(for: [second])[second.id])
        #expect(place.showsMark)
        #expect(place.locatorString.contains("Then sun."))
        // Nothing around it to go by: the chapter, not a guess at which one.
        let bare = try mark("Chapter 1", "go home.")
        #expect(try find(bare, in: placer) == Found(href: "kudos-html-chapter-1.html", quote: nil, showsMark: false))
    }

    @Test func aMarkFollowsItsChapterWhenANewOneGoesInBeforeIt() throws {
        let moved = try placer([
            ("Chapter 1: The Lamp", Self.lamp), ("Chapter 2: The Letter", "<p>New.</p>"),
            ("Chapter 3: The Step", Self.step)
        ])
        let href = "kudos-html-chapter-2.html"
        let highlight = try mark(
            "Chapter 2: The Step", href: href, "the ferry called", before: "for a while.Then ", after: "."
        )
        #expect(try find(highlight, in: moved)?.href == "kudos-html-chapter-3.html")
        #expect(try find(mark("Chapter 2: The Step", href: href), in: moved)
            == Found(href: "kudos-html-chapter-3.html", quote: nil, showsMark: true))
    }

    @Test func aMarkInAnUnnamedChapterIsFoundByItsWordsWhenTheNumbersMove() throws {
        let moved = try placer([("Chapter 1", "<p>New.</p>"), ("Chapter 2", Self.lamp), ("Chapter 3", Self.step)])
        let highlight = try mark(
            "Chapter 1", href: "kudos-html-chapter-1.html", "The tide came in", before: "Nobody spoke for a while.",
            after: ", and it went out again."
        )
        #expect(try find(highlight, in: moved)?.href == "kudos-html-chapter-2.html")
    }

    @Test func aMarkOnUnchangedTextIsLeftExactlyAsStored() throws {
        let placer = try placer(lampAndStep)
        let highlight = try mark(
            "Chapter 1: The Lamp", href: "kudos-html-chapter-1.html", "The lamp hummed.", after: " Nobody spoke"
        )
        let bookmark = try mark("Chapter 2: The Step", href: "kudos-html-chapter-2.html", progression: 0.9)
        let places = placer.places(for: [highlight, bookmark])
        #expect(places[highlight.id] == .init(locatorString: highlight.locatorString, showsMark: true))
        #expect(places[bookmark.id] == .init(locatorString: bookmark.locatorString, showsMark: true))
    }

    @Test func wordsTheAuthorTookOutLeaveTheMarkInItsChapterUnshown() throws {
        let mark = try mark("Chapter 2: The Step", "a sentence that is gone", before: "was dry. ", after: " Then")
        #expect(try find(mark, in: placer(lampAndStep))
            == Found(href: "kudos-html-chapter-2.html", quote: nil, showsMark: false))
    }

    @Test func aShortWordIsNotGuessedAtInAnotherChapter() throws {
        let mark = try mark("Chapter 2: The Step", "lamp")
        #expect(try find(mark, in: placer(lampAndStep))?.showsMark == false)
    }

    @Test func aBookmarkFindsItsChapterByNameThenNumber() throws {
        let placer = try placer(lampAndStep)
        #expect(try find(mark("The Step"), in: placer)?.href == "kudos-html-chapter-2.html")
        #expect(try find(mark("Chapter 2: An Older Name"), in: placer)?.href == "kudos-html-chapter-2.html")
        #expect(try find(mark("Preface"), in: placer)?.href == "kudos-html-preface.html")
        #expect(try find(mark("Chapter 9"), in: placer) == nil)
    }

    @Test func anUnreadableMarkIsLeftOut() throws {
        let mark = ReaderMarkPlacer.Mark(id: UUID(), locatorString: "not a locator", chapterTitle: "Chapter 1")
        #expect(try placer(lampAndStep).places(for: [mark]).isEmpty)
    }

    @Test func highlightingTheSameWordsAgainFindsTheOldMark() throws {
        let placer = try placer(lampAndStep)
        let old = try mark("Chapter 1: The Lamp", "Nobody spoke", before: "The lamp hummed. ", after: " for a while.")
        let placed = try #require(placer.places(for: [old])[old.id]).locatorString
        func selection(_ words: String, before: String, after: String, page: Int = 1) throws -> String {
            try mark("", href: "kudos-html-chapter-\(page).html", words, before: before, after: after).locatorString
        }
        #expect(try ReaderMarkPlacer.isSamePassage(
            placed, selection("Nobody  spoke", before: "lamp hummed. ", after: " for a")
        ))
        #expect(try !ReaderMarkPlacer.isSamePassage(
            placed, selection("Nobody", before: "lamp hummed. ", after: " spoke for a")
        ))
        #expect(try !ReaderMarkPlacer.isSamePassage(
            placed, selection("Nobody spoke", before: "step was dry. ", after: " for a", page: 2)
        ))
    }

    @Test func aChapterNameIsTheTitleWithoutItsNumber() {
        #expect(ReaderMarkPlacer.chapterName("Chapter 3: The Lamp") == "the lamp")
        #expect(ReaderMarkPlacer.chapterName("The Lamp") == "the lamp")
        #expect(ReaderMarkPlacer.chapterName("Chapter 12") == nil)
        #expect(ReaderMarkPlacer.chapterName("Chapter 12 and after") == "chapter 12 and after")
        #expect(ReaderMarkPlacer.chapterNumber("chapter 12: x 4") == 12)
        #expect(ReaderMarkPlacer.chapterNumber("The Lamp") == nil)
    }
}
