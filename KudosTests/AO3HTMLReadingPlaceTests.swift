import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Where an HTML copy reopens, through re-downloads that add, drop or keep chapters.
struct AO3HTMLReadingPlaceTests {
    private typealias Place = AO3HTMLLibraryStore.Progress

    private func book(chapters: Int) throws -> AO3HTMLBook {
        try AO3HTMLBook(data: AO3HTMLDownloadSample.numbered(chapters))
    }

    private func sections(_ book: AO3HTMLBook) -> [ReaderSection] {
        ReaderSectionBuilder.build(
            tocEntries: book.pages.enumerated().map { .init(title: $1.title, spineIndex: $0) },
            spineHrefs: book.pages.map(\.href)
        )
    }

    private func place(
        _ book: AO3HTMLBook, _ page: Int, _ progression: Double, exact: String = "", replacing: Place? = nil
    ) throws -> Place {
        let href = book.pages[page].href
        let locator = """
        {"href":"\(href)","type":"text/html","locations":{"progression":\(progression)},"text":{"highlight":"\(exact)"}}
        """
        return try #require(Place(
            href: href, progression: progression, locator: locator,
            sections: sections(book), replacing: replacing, at: Date(timeIntervalSince1970: 1_000)
        ))
    }

    private func opened(_ book: AO3HTMLBook, _ place: Place?) throws -> (href: String, progression: Double)? {
        let locator = book.openingLocator(for: place)
        guard !locator.isEmpty else { return nil }
        let object = try #require(try JSONSerialization.jsonObject(with: Data(locator.utf8)) as? [String: Any])
        let locations = try #require(object["locations"] as? [String: Any])
        return try (#require(object["href"] as? String), #require(locations["progression"] as? Double))
    }

    @Test func aPlaceInAChapterReopensAtTheExactLine() throws {
        let book = try book(chapters: 3)
        let saved = try place(book, 2, 0.4, exact: "Text 2.")
        #expect(saved.chapterNumber == 2)
        #expect(saved.chapterCount == 3)
        #expect(saved.chaptersBefore == nil)
        #expect(saved.readAt == Date(timeIntervalSince1970: 1_000))
        #expect(book.openingLocator(for: saved) == saved.locator)
    }

    @Test func aNewChapterDoesNotMoveThePlace() throws {
        let saved = try place(book(chapters: 3), 2, 0.4, exact: "Text 2.")
        #expect(try book(chapters: 5).openingLocator(for: saved) == saved.locator)
    }

    @Test func thePlaceSurvivesAReaderThatStillHasTheOldBookOpen() throws {
        // Update counted five; the reader still shows the three it opened with.
        var stored = try place(book(chapters: 3), 2, 0.4)
        stored.chapterCount = 5
        #expect(try place(book(chapters: 3), 3, 0.1, replacing: stored).chapterCount == 5)
    }

    @Test func finishingAndThenANewChapterOpensAtTheNewChapter() throws {
        let old = try book(chapters: 2)
        let finished = try place(old, old.pages.count - 1, 0.5)
        #expect(finished.chapterNumber == nil)
        #expect(finished.chaptersBefore == 2)
        #expect(try opened(old, finished)?.href == "kudos-html-afterword.html")
        let now = try #require(try opened(book(chapters: 3), finished))
        #expect(now == ("kudos-html-chapter-3.html", 0))
    }

    @Test func aChapterTakenDownOpensAtTheEndOfWhatIsLeft() throws {
        let saved = try place(book(chapters: 5), 5, 0.2)
        let now = try #require(try opened(book(chapters: 3), saved))
        #expect(now == ("kudos-html-chapter-3.html", 1))
    }

    @Test func thePrefaceIsAPlaceButNeverHavingReadIsNot() throws {
        let book = try book(chapters: 2)
        let top = try place(book, 0, 0)
        #expect(top.isPlace)
        #expect(try opened(book, top)?.href == "kudos-html-preface.html")
        #expect(try opened(book, nil) == nil)
        #expect(!Place(chapter: 0, fraction: 0, readAt: Date()).isPlace)
        #expect(try opened(book, Place(chapter: 0, fraction: 0, readAt: Date())) == nil)
    }

    @Test func aPlaceFromTheTextReaderOpensAtItsChapter() throws {
        let book = try book(chapters: 3)
        let saved = Place(chapter: 2, fraction: 0.7, chapterNumber: 2, chapterCount: 3)
        #expect(try #require(try opened(book, saved)) == ("kudos-html-chapter-2.html", 0.7))
        // The first test builds stored only an index.
        #expect(try #require(try opened(book, Place(chapter: 3, fraction: 0.1))) == ("kudos-html-chapter-3.html", 0.1))
        #expect(try #require(try opened(book, Place(chapter: 40, fraction: 0.1))) == ("kudos-html-preface.html", 0))
    }

    @Test func aPageOfAnotherBookIsNoPlace() throws {
        let book = try book(chapters: 2)
        #expect(Place(
            href: "OEBPS/chap_2.xhtml", progression: 0.5, locator: "{}",
            sections: sections(book), replacing: nil, at: Date()
        ) == nil)
    }

    @Test func aPlaceSavedBeforeTheSharedReaderStillDecodes() throws {
        let old = Data(#"{"chapter":2,"fraction":0.5,"chapterNumber":2,"chapterCount":4,"part":1}"#.utf8)
        let place = try JSONDecoder().decode(Place.self, from: old)
        #expect(place.locator == nil)
        #expect(place.chapterNumber == 2)
        #expect(place.isPlace)
    }

    @Test func thePlaceFollowsItsNamedChapterWhenANewOneGoesInBeforeIt() throws {
        func book(_ titles: [String]) throws -> AO3HTMLBook {
            try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: titles.map { ($0, "<p>Text.</p>") }))
        }
        let old = try book(["Chapter 1: Lamp", "Chapter 2: Step"])
        var saved = try place(old, 2, 0.4)
        saved.locator = AO3HTMLBook.locator(href: old.pages[2].href, title: old.pages[2].title, progression: 0.4)
        let now = try #require(
            try opened(book(["Chapter 1: Lamp", "Chapter 2: Letter", "Chapter 3: Step"]), saved)
        )
        #expect(now == ("kudos-html-chapter-3.html", 0.4))
        // Renamed where it was: the number still says which it is.
        #expect(try #require(try opened(book(["Chapter 1: Lamp", "Chapter 2: Stair"]), saved))
            == ("kudos-html-chapter-2.html", 0.4))
    }

    // MARK: From the EPUB's place

    @MainActor
    private func seeded(
        _ title: String, _ progression: Double, total: Double = 0.5, known: Int, now: Int
    ) throws -> (href: String, progression: Double)? {
        let context = try ModelContext(ModelContainer(
            for: SavedWork.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        let work = SavedWork(title: "Two Nights", author: "Riley")
        context.insert(work)
        work.knownChapterCount = known
        let titleField = title.isEmpty ? "" : #""title":"\#(title)","#
        work.readiumLocator = #"{"href":"c.xhtml","type":"application/xhtml+xml",\#(titleField)"#
            + #""locations":{"progression":\#(progression),"totalProgression":\#(total)}}"#
        return try opened(book(chapters: now), AO3HTMLLibraryStore.seededPlace(from: work, chapterCount: now))
    }

    @MainActor
    @Test func theFirstHTMLOpenGoesOnFromTheEPUBsPlace() throws {
        let first = "kudos-html-chapter-1.html"
        #expect(try #require(try seeded("Chapter 2: Step", 0.6, known: 3, now: 5))
            == ("kudos-html-chapter-2.html", 0.6))
        #expect(try #require(try seeded("Preface", 0.3, known: 3, now: 5)) == ("kudos-html-preface.html", 0.3))
        #expect(try #require(try seeded("Two Nights", 0.7, known: 1, now: 1)) == (first, 0.7))
        #expect(try #require(try seeded("Two Nights", 0.7, known: 1, now: 2)) == (first, 0.7))
    }

    @MainActor
    @Test func aCaughtUpReaderOpensAtTheFirstNewChapter() throws {
        #expect(try #require(try seeded("Afterword", 1, total: 1, known: 3, now: 5))
            == ("kudos-html-chapter-4.html", 0))
        #expect(try #require(try seeded("Afterword", 0.5, total: 1, known: 3, now: 3))
            == ("kudos-html-afterword.html", 0.5))
        // No chapter names to go by: the end of what the EPUB had, not of the new chapters.
        #expect(try #require(try seeded("", 1, total: 1, known: 3, now: 5)) == ("kudos-html-chapter-3.html", 1))
    }

    @MainActor
    @Test func aWorkNeverOpenedHasNoPlaceToBring() throws {
        let context = try ModelContext(ModelContainer(
            for: SavedWork.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        let work = SavedWork(title: "Two Nights", author: "Riley")
        context.insert(work)
        #expect(AO3HTMLLibraryStore.seededPlace(from: work, chapterCount: 3) == nil)
    }
}
