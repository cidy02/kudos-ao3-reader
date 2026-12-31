#if os(iOS)
import Foundation
import ReadiumShared
import SwiftData
import Testing
@testable import Kudos

/// An HTML copy in the reader EPUBs open in: what Readium sees of it, and where its
/// place is kept.
@MainActor
struct ReadiumHTMLPublicationTests {
    private func book() throws -> AO3HTMLBook {
        try AO3HTMLBook(data: AO3HTMLDownloadSample.fixture("ao3_download_multi_chapter"))
    }

    private func page(_ publication: Publication, _ index: Int) async throws -> String {
        let resource = try #require(publication.get(publication.readingOrder[index]))
        return try await resource.read().asString().get()
    }

    // MARK: What the reader opens

    @Test func theReaderSeesThePagesAsAReflowableBook() async throws {
        let book = try book()
        let publication = ReadiumHTMLPublication.make(book, title: "Two Nights", language: "fr")
        #expect(publication.conforms(to: .epub))
        #expect(publication.metadata.title == "Two Nights")
        #expect(publication.metadata.languages == ["fr"])
        #expect(publication.metadata.layout == .reflowable)
        #expect(publication.readingOrder.map(\.href) == book.pages.map(\.href))

        let toc = try await publication.tableOfContents().get()
        let sections = ReadiumBook.buildSections(toc: toc, readingOrder: publication.readingOrder)
        #expect(sections.map(\.kind) == [.preface, .chapter, .chapter, .afterword])
        #expect(sections.map(\.storyChapterIndex) == [nil, 1, 2, nil])
        #expect(try await page(publication, 1).contains("the lamp hummed"))
    }

    @Test func nothingButTheBooksPagesIsServed() throws {
        let publication = ReadiumHTMLPublication.make(try book(), title: "Any", language: nil)
        for name in ["style.css", "../kudos-html-preface.html.css", "kudos-html-chapter-9.html"] {
            #expect(try publication.get(#require(AnyURL(string: name))) == nil, "\(name)")
        }
        #expect(publication.manifest.resources.isEmpty)
    }

    @Test func savedPicturesAreServedAsWhatTheyAre() async throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        defer {
            AO3HTMLPictures.remove(besideCopy: copy)
            try? FileManager.default.removeItem(at: copy)
        }
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: AO3HTMLDownloadSample.rawFixture("ao3_download_inline_image"),
            destinationURL: copy, updatedAt: 1, savesPictures: true
        )
        let publication = ReadiumHTMLPublication.make(try AO3HTMLBook(contentsOf: copy), title: "Any", language: nil)
        let name = try #require(AO3HTMLPictures.wanted(besideCopy: copy).first).name
        let href = try #require(AnyURL(string: name))
        #expect(publication.get(href) == nil)
        #expect(try await page(publication, 1).contains(">A glass plate negative of a street lamp</span>"))

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4, 5])
        try AO3HTMLPictures.save(png, as: name, besideCopy: copy)
        let picture = try #require(publication.get(href))
        #expect(try await picture.read().get() == png)
        #expect(try await picture.read(range: 9 ..< 11).get() == Data([2, 3]))
        #expect(try await picture.estimatedLength().get() == 13)
        #expect(try await picture.properties().get().mediaType == .png)
        #expect(try await page(publication, 1).contains("src=\"\(name)\""))
        // Read Aloud says the description, as it does for an EPUB's picture.
        let elements = try #require(publication.content()).iterator()
        var spoken: [String] = []
        while let element = try await elements.next() {
            if let element = element as? ImageContentElement { spoken.append(element.text ?? "") }
        }
        #expect(spoken == ["A glass plate negative of a street lamp"])
    }

    @Test func everyPageHasPositionsForPageCountsAndTimeLeft() async throws {
        let publication = ReadiumHTMLPublication.make(try book(), title: "Any", language: nil)
        let chapters = try await publication.positionsByReadingOrder().get()
        #expect(chapters.count == publication.readingOrder.count)
        #expect(chapters.allSatisfy { !$0.isEmpty })
        #expect(chapters.map { $0.first?.href.string } == publication.readingOrder.map(\.href))
    }

    @Test func readAloudAndFindReadTheText() async throws {
        let publication = ReadiumHTMLPublication.make(try book(), title: "Any", language: "en")
        #expect(publication.isSearchable)
        let elements = try #require(publication.content()).iterator()
        var spoken = ""
        while let element = try await elements.next() {
            spoken += ((element as? TextualContentElement)?.text ?? "") + "\n"
        }
        #expect(spoken.contains("the lamp hummed"))
        #expect(spoken.contains("By morning the lamp was cold."))
        #expect(!spoken.contains("default-src"))
        #expect(!spoken.contains("font-weight"))
    }

    @Test func theChapterCardHidesOnlyTheNoteItShows() async throws {
        let rule = ReaderChapterEndFacts.htmlCopyEndNoteHideRule
        let hiding = ReadiumHTMLPublication.make(try book(), title: "Any", language: nil, hideTrailingEndNotes: true)
        // Chapter 1 has a chapter after it, so it gets the card. The last one doesn't.
        #expect(try await page(hiding, 1).contains(rule))
        #expect(try await page(hiding, 1).contains("The step was still there in the morning."))
        #expect(try await !page(hiding, 2).contains(rule))
        #expect(await ReadiumPublicationLoader.endNote(in: hiding, spineIndex: 1)
            == "The step was still there in the morning.")
        let plain = ReadiumHTMLPublication.make(try book(), title: "Any", language: nil)
        #expect(try await !page(plain, 1).contains(rule))
    }

    /// "endnotes" is a class authors can use.
    @Test func theAuthorsOwnEndnotesStayOnThePage() async throws {
        let chapter = "<p>Before the storm.</p><div class=\"endnotes\"><p>Written in the log.</p></div><p>After it.</p>"
        let book = try AO3HTMLBook(data: AO3HTMLDownloadSample.saved(chapters: [("One", chapter), ("Two", "<p>End.</p>")]))
        let publication = ReadiumHTMLPublication.make(book, title: "Any", language: nil, hideTrailingEndNotes: true)
        #expect(try await page(publication, 1).contains("<div class=\"endnotes\"><p>Written in the log.</p></div>"))
        #expect(try await !page(publication, 1).contains("display: none !important"))
        #expect(await ReadiumPublicationLoader.endNote(in: publication, spineIndex: 1) == nil)

        // Nor does a story that has the rule's own name in it keep the real note on the page.
        let served = ReaderChapterEndFacts.servedChapterXHTML("""
        <html><head></head><body><p>kudos-hide-trailing-endnote</p><div class="meta" id="endnotes1">\
        <blockquote class="userstuff"><p>Thank you.</p></blockquote></div></body></html>
        """, hideTrailingEndNote: true, copy: .html)
        #expect(served.contains(ReaderChapterEndFacts.htmlCopyEndNoteHideRule))
    }

    // MARK: Where its place is kept

    private struct Session {
        let work: SavedWork
        let context: ModelContext
        let persistence = ReadiumProgressPersistence()
        let sections: [ReaderSection]
    }

    /// A work with an EPUB place from another device, and an HTML copy on this one.
    private func session(_ book: AO3HTMLBook) async throws -> Session {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self,
            ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self,
            QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let context = ModelContext(container)
        let work = SavedWork(title: "Two Nights", author: "Riley")
        work.readiumLocator = Self.epubPlace
        work.lastSpineIndex = 4
        work.lastScrollFraction = 0.25
        work.progressModifiedAt = Self.epubDate
        work.lastReadDate = Self.epubDate
        context.insert(work)
        try await AO3HTMLLibraryStore.install(
            AO3HTMLDownloadSample.rawFixture("ao3_download_multi_chapter"), updatedAt: 0, for: work
        )
        let publication = ReadiumHTMLPublication.make(book, title: "Any", language: nil)
        return Session(
            work: work, context: context,
            sections: ReadiumBook.buildSections(toc: publication.readingOrder, readingOrder: publication.readingOrder)
        )
    }

    private static let epubDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let epubPlace =
        #"{"href":"chap_4.xhtml","locations":{"progression":0.25},"title":"Chapter 4","type":"application/xhtml+xml"}"#

    private func locator(_ book: AO3HTMLBook, _ page: Int, _ progression: Double) throws -> Locator {
        try #require(Locator(persistenceString: AO3HTMLBook.locator(
            href: book.pages[page].href, title: book.pages[page].title, progression: progression
        )))
    }

    private func expectEPUBPlaceUntouched(_ work: SavedWork) {
        #expect(work.readiumLocator == Self.epubPlace)
        #expect(work.lastSpineIndex == 4)
        #expect(work.lastScrollFraction == 0.25)
        #expect(work.progressModifiedAt == Self.epubDate)
        #expect(work.lastReadDate == Self.epubDate)
    }

    private func begin(_ session: Session, _ book: AO3HTMLBook, linked: Bool = false)
        -> ReadiumInitialPositionPersistenceGate {
        ReadiumReaderPersistence.beginHTMLSession(
            for: session.work, progressPersistence: session.persistence, opensLinkedChapter: linked,
            chapterCount: book.chapterCount, sections: { session.sections }, in: session.context
        )
    }

    @Test func readingAnHTMLCopyKeepsItsPlaceHereAndLeavesTheSyncedOneAlone() async throws {
        let book = try book()
        let session = try await session(book)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id) }
        #expect(begin(session, book).allowsPersistence)
        #expect(session.persistence.hasSession)
        #expect(session.persistence.epubWriteGuard == nil)

        let place = try locator(book, 2, 0.5)
        let wroteWork = ReadiumReaderPersistence.flushProgress(
            liveLocator: place, work: session.work, sections: session.sections,
            progressPersistence: session.persistence, allowsPersistence: true,
            exitCommitted: false, shelfStamp: true, in: session.context
        )
        #expect(!wroteWork)
        let saved = try #require(AO3HTMLLibraryStore.progress(forWorkID: session.work.id))
        #expect(saved.chapterNumber == 2)
        #expect(saved.fraction == 0.5)
        #expect(saved.chapterCount == 2)
        #expect(saved.locator == place.persistenceString)
        #expect(book.openingLocator(for: saved) == place.persistenceString)
        expectEPUBPlaceUntouched(session.work)
    }

    @Test func detachedReadAloudWritesThroughTheSameDoor() async throws {
        let book = try book()
        let session = try await session(book)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id) }
        let string = try #require(try locator(book, 1, 0.75).persistenceString)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(ReadiumReaderPersistence.writePosition(
            string, to: session.work, sections: session.sections, at: date
        ))
        #expect(AO3HTMLLibraryStore.lastRead(forWorkID: session.work.id) == date)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: session.work.id)?.fraction == 0.75)
        expectEPUBPlaceUntouched(session.work)
    }

    @Test func aCopyDeletedWhileOpenIsNotGivenAPlaceAgain() async throws {
        let book = try book()
        let session = try await session(book)
        AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id)
        let string = try #require(try locator(book, 1, 0.75).persistenceString)
        #expect(!ReadiumReaderPersistence.writePosition(string, to: session.work, sections: session.sections))
        #expect(AO3HTMLLibraryStore.progress(forWorkID: session.work.id) == nil)
        expectEPUBPlaceUntouched(session.work)
    }

    @Test func aChapterLinkWaitsForTheReaderToMoveBeforeReplacingThePlace() async throws {
        let book = try book()
        let session = try await session(book)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id) }
        let before = try #require(AO3HTMLLibraryStore.progress(forWorkID: session.work.id))
        #expect(!begin(session, book, linked: true).allowsPersistence)
        let after = try #require(AO3HTMLLibraryStore.progress(forWorkID: session.work.id))
        #expect(after.chapterNumber == before.chapterNumber)
        #expect(after.fraction == before.fraction)
        #expect(after.readAt != nil)
    }

    @Test func finishingAnHTMLCopyFinishesTheWorkWithoutAProgressStamp() async throws {
        let book = try book()
        let session = try await session(book)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id) }
        session.work.isComplete = true
        _ = begin(session, book)
        try ReadiumReaderPersistence.handlePublicationEnd(
            for: session.work, persistingLocator: locator(book, 3, 1), sections: session.sections,
            progressPersistence: session.persistence, copy: .html, in: session.context
        )
        #expect(session.work.isFinished)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: session.work.id)?.chaptersBefore == 2)
        expectEPUBPlaceUntouched(session.work)
    }

    /// Update brought two more chapters while this book was open.
    @Test func theEndOfABookThatIsBehindIsNotTheEndOfTheWork() async throws {
        let book = try book()
        let session = try await session(book)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: session.work.id) }
        session.work.isComplete = true
        session.work.chapters = "4/4"
        try #require(session.work.postedChapterCount == 4)
        _ = begin(session, book)
        try ReadiumReaderPersistence.handlePublicationEnd(
            for: session.work, persistingLocator: locator(book, 3, 1), sections: session.sections,
            progressPersistence: session.persistence, copy: .html, in: session.context
        )
        #expect(!session.work.isFinished)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: session.work.id)?.chaptersBefore == 2)
    }
}
#endif
