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
            workTitle: "Two Nights",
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
        #expect(try find(mark("Chapter 7: The Step"), in: placer)?.href == "kudos-html-chapter-2.html")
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

    // MARK: Repeated passages

    /// A chorus: sung twice in one chapter and once in the next.
    private static let chorus = "<p>Hold on to the rail.</p><p>Hold on, hold on.</p><p>The night is long and wide.</p>"
    private static let sung = [
        ("Chapter 1: Verse", "<p>Morning came.</p>" + chorus + "<p>Noon came.</p>" + chorus),
        ("Chapter 2: Coda", "<p>Night came.</p>" + chorus)
    ]

    @Test func aRepeatedPassageStaysWhereItWasMarkedInItsOwnCopy() throws {
        let placer = try placer(Self.sung)
        let mark = try mark(
            "Chapter 1: Verse", href: "kudos-html-chapter-1.html", progression: 0.2, "Hold on, hold on.",
            before: "Morning came.Hold on to the rail.", after: "The night is long and wide.Noon came."
        )
        #expect(placer.places(for: [mark])[mark.id] == .init(locatorString: mark.locatorString, showsMark: true))
    }

    @Test func aShortLineSaidThreeTimesKeepsItsHighlightInItsOwnCopy() throws {
        let asked = "<p>\"Are you still there, Riley?\"</p>"
        let placer = try placer([("Chapter 1", asked + "<p>\"Yes.\"</p>" + asked + "<p>\"Yes.\"</p>" + asked)])
        let mark = try mark(
            "Chapter 1", href: "kudos-html-chapter-1.html", "Yes.", before: "Are you still there, Riley?\"\"",
            after: "\"\"Are you still there, Riley?\""
        )
        #expect(placer.places(for: [mark])[mark.id]?.showsMark == true)
    }

    @Test func fromTheOtherCopyARepeatedPassageIsTheOneWithMostOfTheSameWordsAround() throws {
        let placer = try placer(Self.sung)
        func place(_ progression: Double, before: String, after: String) throws -> Double {
            let mark = try mark(
                "Chapter 1: Verse", progression: progression, "Hold on, hold on.", before: before, after: after
            )
            let place = try #require(placer.places(for: [mark])[mark.id])
            #expect(place.showsMark)
            let object = try JSONSerialization.jsonObject(with: Data(place.locatorString.utf8)) as? [String: Any]
            #expect(object?["href"] as? String == "kudos-html-chapter-1.html")
            return try #require((object?["locations"] as? [String: Any])?["progression"] as? Double)
        }
        let rail = "Hold on to the rail. ", wide = " The night is long and wide."
        let first = try place(0, before: "Morning came. " + rail, after: wide + " Noon came.")
        let second = try place(0, before: "Noon came. " + rail, after: wide)
        #expect(first < second)
        // The same words around both: the nearest to where it was.
        #expect(try place(0.1, before: rail, after: wide) == first)
        #expect(try place(0.9, before: rail, after: wide) == second)
    }

    @Test func aWordAtThePagesStartIsNotFoundInsideAnotherOnceItIsGone() throws {
        let placer = try placer([("Two Nights", "<p>Snow fell on the pier all night.</p><p>Raining, by morning.</p>")])
        let mark = try mark(
            "Two Nights", href: "kudos-html-chapter-1.html", "Rain", after: " fell on the pier all night."
        )
        #expect(placer.places(for: [mark])[mark.id]?.showsMark == false)
    }

    // MARK: Pages an EPUB has that an HTML copy doesn't

    @Test func aBookmarkOnTheSummaryPageIsInThePreface() throws {
        #expect(try find(mark("Summary"), in: placer(lampAndStep))?.href == "kudos-html-preface.html")
    }

    @Test func aBookmarkInAOneChapterWorkStaysInChapterOneWhenItGrows() throws {
        let grown = try placer([("Chapter 1", Self.lamp), ("Chapter 2: Two Nights", Self.step)])
        #expect(try find(mark("Two Nights"), in: grown)?.href == "kudos-html-chapter-1.html")
        let html = try mark("Two Nights", href: "kudos-html-chapter-1.html")
        #expect(grown.places(for: [html])[html.id] == .init(locatorString: html.locatorString, showsMark: true))
    }

    @Test func aPageWithNoTitleIsNotGuessedAt() throws {
        #expect(try find(mark("Section 5"), in: placer(lampAndStep)) == nil)
    }
}
