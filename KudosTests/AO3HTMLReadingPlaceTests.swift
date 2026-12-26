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

    private func place(
        _ book: AO3HTMLBook, _ page: Int, _ progression: Double, exact: String = "", replacing: Place? = nil
    ) throws -> Place {
        let href = book.pages[page].href
        let locator = """
        {"href":"\(href)","type":"text/html","locations":{"progression":\(progression)},"text":{"highlight":"\(exact)"}}
        """
        return try #require(Place(
            href: href, progression: progression, locator: locator,
            sections: book.sections, replacing: replacing, at: Date(timeIntervalSince1970: 1_000)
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
            sections: book.sections, replacing: nil, at: Date()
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

    @Test func aChapterTakenOutOfTheMiddleOpensAtTheStartOfTheNext() throws {
        let titles = ["Chapter 1: Lamp", "Chapter 2: Step", "Chapter 3: Door", "Chapter 4: Rain"]
        let saved = Place(inChapter: 2, title: titles[1], fraction: 0.7, chapterCount: 4)
        let now = saved.moved(toChapters: ["Chapter 1: Lamp", "Chapter 2: Door", "Chapter 3: Rain"])
        #expect(now.chapterNumber == 2 && now.fraction == 0 && now.chapterCount == 3)
        #expect(now.locator.map(WorkReadingPosition.title) == "Chapter 2: Door")
        // Renamed, with none taken out: still the same chapter.
        let renamed = saved.moved(toChapters: ["Chapter 1: Lamp", "Chapter 2: Stair"] + titles[2...])
        #expect(renamed.chapterNumber == 2 && renamed.fraction == 0.7)
    }

    // MARK: Through a real install

    @MainActor
    private func work(_ epubPlace: String = "") throws -> (SavedWork, ModelContext) {
        let context = try ModelContext(ModelContainer(
            for: SavedWork.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        let work = SavedWork(title: "Two Nights", author: "Riley")
        context.insert(work)
        work.readiumLocator = epubPlace
        return (work, context)
    }

    private func epubPlace(_ title: String, _ progression: Double, total: Double = 0.5) -> String {
        let titleField = title.isEmpty ? "" : #""title":"\#(title)","#
        return #"{"href":"c.xhtml","type":"application/xhtml+xml",\#(titleField)"#
            + #""locations":{"progression":\#(progression),"totalProgression":\#(total)}}"#
    }

    @MainActor
    @Test func aRedownloadThatDropsTheChapterOpensAtTheEndOfWhatIsLeft() async throws {
        let (work, context) = try work()
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(5), updatedAt: 1, for: work)
        try AO3HTMLLibraryStore.setProgress(place(book(chapters: 5), 5, 0.2), forWorkID: work.id)
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(3), updatedAt: 2, for: work)
        let stored = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(stored.chapterNumber == 3)
        #expect(stored.chapterCount == 3)
        #expect(stored.readAt != nil)
        #expect(try #require(try opened(book(chapters: 3), stored)) == ("kudos-html-chapter-3.html", 1))
    }

    @MainActor
    @Test func aRedownloadThatPutsAChapterInMovesThePlaceWithItsChapter() async throws {
        func copy(_ titles: [String]) throws -> Data {
            try AO3HTMLDownloadSample.saved(chapters: titles.map { ($0, "<p>Text.</p>") })
        }
        let old = try copy(["Chapter 1: Lamp", "Chapter 2: Step"])
        let new = try copy(["Chapter 1: Lamp", "Chapter 2: Letter", "Chapter 3: Step"])
        let (work, context) = try work()
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        try await AO3HTMLLibraryStore.install(old, updatedAt: 1, for: work)
        var saved = try place(AO3HTMLBook(data: old), 2, 0.4)
        saved.locator = AO3HTMLBook.locator(
            href: "kudos-html-chapter-2.html", title: "Chapter 2: Step", progression: 0.4
        )
        AO3HTMLLibraryStore.setProgress(saved, forWorkID: work.id)
        try await AO3HTMLLibraryStore.install(new, updatedAt: 2, for: work)
        let stored = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(stored.chapterNumber == 3)
        #expect(try #require(try opened(AO3HTMLBook(data: new), stored)) == ("kudos-html-chapter-3.html", 0.4))
    }

    @MainActor
    @Test func clearingThePlaceIsNewerThanWhatReadAloudKnew() async throws {
        let (work, context) = try work()
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(2), updatedAt: 1, for: work)
        try AO3HTMLLibraryStore.setProgress(place(book(chapters: 2), 1, 0.2), forWorkID: work.id)
        let known = try #require(AO3HTMLLibraryStore.placeStamp(forWorkID: work.id))
        AO3HTMLLibraryStore.clearPlace(forWorkID: work.id)
        #expect(!AO3HTMLLibraryStore.hasPlace(forWorkID: work.id))
        #expect(try #require(AO3HTMLLibraryStore.placeStamp(forWorkID: work.id)) > known)
        // The shelves still know when it was read.
        #expect(AO3HTMLLibraryStore.lastRead(forWorkID: work.id) == known)
    }

    // MARK: From the EPUB's place

    @MainActor
    private func seeded(
        _ title: String, _ progression: Double, total: Double = 0.5, known: Int, counted: Int = 0, now: Int
    ) throws -> (href: String, progression: Double)? {
        let (work, context) = try work(epubPlace(title, progression, total: total))
        defer { withExtendedLifetime(context) {} }
        work.knownChapterCount = known
        work.chapterWordCounts = Array(repeating: 100, count: counted)
        let book = try book(chapters: now)
        return try opened(book, AO3HTMLLibraryStore.seededPlace(from: work, chapterTitles: book.chapterTitles))
    }

    @MainActor
    @Test func theFirstHTMLOpenGoesOnFromTheEPUBsPlace() throws {
        let first = "kudos-html-chapter-1.html"
        #expect(try #require(try seeded("Chapter 2: Step", 0.6, known: 3, now: 5))
            == ("kudos-html-chapter-2.html", 0.6))
        #expect(try #require(try seeded("Preface", 0.3, known: 3, now: 5)) == ("kudos-html-preface.html", 0.3))
        #expect(try #require(try seeded("Summary", 0.3, known: 3, now: 5)) == ("kudos-html-preface.html", 0))
        // A one-chapter work's chapter has the work's title, whatever that says.
        #expect(try #require(try seeded("Two Nights", 0.7, known: 1, now: 1)) == (first, 0.7))
        #expect(try #require(try seeded("Two Nights", 0.7, known: 1, now: 2)) == (first, 0.7))
        #expect(try #require(try seeded("Chapter 22", 0.1, known: 1, now: 1)) == (first, 0.1))
        #expect(try #require(try seeded("The Ch 3 Incident", 0.1, known: 1, now: 1)) == (first, 0.1))
        #expect(try #require(try seeded("", 0, total: 0.7, known: 1, now: 1)) == (first, 0.7))
    }

    @MainActor
    @Test func aCaughtUpReaderOpensAtTheFirstNewChapter() throws {
        #expect(try #require(try seeded("Afterword", 1, total: 1, known: 3, now: 5))
            == ("kudos-html-chapter-4.html", 0))
        #expect(try #require(try seeded("Afterword", 0.5, total: 1, known: 3, now: 3))
            == ("kudos-html-afterword.html", 0.5))
        // Work Details counts new chapters as known before they are downloaded. The EPUB's
        // own count doesn't move.
        #expect(try #require(try seeded("Afterword", 1, total: 1, known: 5, counted: 3, now: 5))
            == ("kudos-html-chapter-4.html", 0))
        // No chapter names to go by: the end of what the EPUB had, not of the new chapters.
        #expect(try #require(try seeded("", 1, total: 1, known: 3, now: 5)) == ("kudos-html-chapter-4.html", 0))
        // The last chapter's last page.
        #expect(try #require(try seeded("Chapter 3", 0.99, total: 0.98, known: 3, now: 5))
            == ("kudos-html-chapter-4.html", 0))
        #expect(try #require(try seeded("Chapter 3", 0.99, total: 0.98, known: 3, now: 3))
            == ("kudos-html-chapter-3.html", 0.99))
        #expect(try #require(try seeded("Chapter 2", 0.99, known: 3, now: 5)) == ("kudos-html-chapter-2.html", 0.99))
        // A few pages short of it.
        #expect(try #require(try seeded("Chapter 3", 0.96, total: 0.97, known: 3, now: 5))
            == ("kudos-html-chapter-3.html", 0.96))
    }

    /// AO3 splits a long chapter over several pages of an EPUB; the first has its title.
    @MainActor
    @Test func theFirstPageOfASplitChapterIsNotTheWholeChapter() throws {
        #expect(try #require(try seeded("Two Nights", 0.9, total: 0.3, known: 1, now: 1))
            == ("kudos-html-chapter-1.html", 0.3))
        #expect(try #require(try seeded("Chapter 3", 0.99, total: 0.6, known: 3, now: 5))
            == ("kudos-html-chapter-3.html", 0.99))
        // A count that is behind the place itself.
        #expect(try #require(try seeded("Chapter 5", 0.4, known: 1, now: 6)) == ("kudos-html-chapter-5.html", 0.4))
    }

    @MainActor
    @Test func theEPUBsPlaceFollowsItsChapterIntoTheNewCopy() throws {
        let (work, context) = try work(epubPlace("Chapter 2: Step", 0.4))
        defer { withExtendedLifetime(context) {} }
        let titles = ["Chapter 1: Lamp", "Chapter 2: Letter", "Chapter 3: Step"]
        #expect(AO3HTMLLibraryStore.seededPlace(from: work, chapterTitles: titles)?.chapterNumber == 3)
    }

    @MainActor
    @Test func untilTheCopyIsReadItsPlaceIsStillTheEPUBs() async throws {
        let (work, context) = try work(epubPlace("Chapter 1", 0.2))
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(3), updatedAt: 1, for: work)
        let titles = try book(chapters: 3).chapterTitles
        // The EPUB's place moved on (another device, by sync) before the first HTML open.
        work.readiumLocator = epubPlace("Chapter 3", 0.6)
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: titles)?.chapterNumber == 3)
        AO3HTMLLibraryStore.noteOpened(forWorkID: work.id, chapterCount: 3)
        work.readiumLocator = epubPlace("Chapter 1", 0.1)
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: titles)?.chapterNumber == 3)
    }

    /// Update counts the new chapters as known once their copy is in, before it is opened.
    @MainActor
    @Test func countingTheNewChaptersDoesNotMoveThePlaceCarriedOver() async throws {
        let (work, context) = try work(epubPlace("Afterword", 1, total: 1))
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        work.knownChapterCount = 3
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(5), updatedAt: 1, for: work)
        work.knownChapterCount = 5
        let book = try book(chapters: 5)
        let place = AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: book.chapterTitles)
        #expect(try #require(try opened(book, place)) == ("kudos-html-chapter-4.html", 0))
    }

    @Test func readToTheEndThenUpdatedOpensTheFirstNewChapter() throws {
        let read = try place(book(chapters: 3), 3, 0.99)
        let titles = try book(chapters: 4).chapterTitles
        let moved = read.moved(toChapters: titles)
        #expect(moved.chaptersBefore == 3)
        #expect(moved.displayChapter == 3)
        #expect(moved.readAt == read.readAt)
        #expect(moved.moved(toChapters: titles) == moved)
        #expect(try #require(try opened(book(chapters: 4), read)) == ("kudos-html-chapter-4.html", 0))
        #expect(try #require(try opened(book(chapters: 3), read)) == ("kudos-html-chapter-3.html", 0.99))
    }

    @MainActor
    @Test func thePlaceCarriedOverStandsUntilTheEPUBIsReadOn() async throws {
        let (work, context) = try work(epubPlace("Chapter 1", 0.2))
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        func stands() -> Bool {
            AO3HTMLLibraryStore.placeStands(forWorkID: work.id, epubPlaceKey: work.epubPlaceKey)
        }
        #expect(!stands())
        try await AO3HTMLLibraryStore.install(AO3HTMLDownloadSample.numbered(3), updatedAt: 1, for: work)
        #expect(stands())
        work.readiumLocator = epubPlace("Chapter 2", 0.5)
        #expect(!stands())
        let titles = try book(chapters: 3).chapterTitles
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: titles)?.chapterNumber == 2)
        #expect(stands())
        // Cleared on another device before the copy was ever opened.
        work.readiumLocator = ""
        #expect(AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: titles) == nil)
        #expect(!AO3HTMLLibraryStore.hasProgress(forWorkID: work.id))
    }

    @MainActor
    @Test func aCopyWhoseFileWasLostKeepsItsPlace() async throws {
        let (work, context) = try work()
        defer { withExtendedLifetime(context) {} }
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        let copy = try AO3HTMLDownloadSample.numbered(3)
        try await AO3HTMLLibraryStore.install(copy, updatedAt: 1, for: work)
        try AO3HTMLLibraryStore.setProgress(place(book(chapters: 3), 2, 0.4), forWorkID: work.id)
        try FileManager.default.removeItem(at: AO3HTMLLibraryStore.htmlURL(for: work))
        try await AO3HTMLLibraryStore.install(copy, updatedAt: 2, for: work)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: work.id)?.chapterNumber == 2)
    }

    @MainActor
    @Test func aWorkNeverOpenedHasNoPlaceToBring() throws {
        let (work, context) = try work()
        defer { withExtendedLifetime(context) {} }
        #expect(AO3HTMLLibraryStore.seededPlace(from: work, chapterTitles: ["Chapter 1", "Chapter 2"]) == nil)
    }
}
