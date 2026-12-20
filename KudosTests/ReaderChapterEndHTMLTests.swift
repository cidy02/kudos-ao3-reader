import Foundation
import SwiftData
import Testing
#if os(iOS)
import ReadiumNavigator
import ReadiumShared
#endif
@testable import Kudos

@MainActor
struct ReaderChapterEndHTMLTests {
    private final class FixtureBundleAnchor {}

    private func loadFixture(_ name: String) throws -> String {
        if let url = Bundle(for: FixtureBundleAnchor.self).url(
            forResource: name, withExtension: "xhtml"
        ) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/\(name).xhtml")
        return try String(contentsOf: fallback, encoding: .utf8)
    }

    #if os(iOS)
    @Test func originalChapterReachesTheNavigatorAndSuppliesTheNativeNote() async throws {
        let first = try loadFixture("epub_chapter_with_endnotes")
        let last = try loadFixture("epub_chapter_no_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: first, ch2XHTML: last)
        defer { try? FileManager.default.removeItem(at: file) }

        let publication = try await ReadiumPublicationLoader.openEPUB(at: file)
        try #require(publication.readingOrder.count == 4)
        let chapter = try #require(publication.get(publication.readingOrder[1]))
        let source = try await chapter.read().asString().get()
        #expect(source == first)
        let note = try #require(await ReadiumPublicationLoader.endNote(in: publication, spineIndex: 1))
        #expect(note.contains("Thank you & watch out for <spoilers>"))
        #expect(await ReadiumPublicationLoader.endNote(in: publication, spineIndex: 2) == nil)
        let search = try await publication.search(query: "Give Kudos").get()
        let batch = try await search.next().get()
        #expect(batch == nil)
    }

    /// The page hides the trailing end note only while the card is on, and only on a
    /// chapter that gets a chapter card. Deleting `servedChapterXHTML`'s hide rule
    /// (`ReaderChapterEndFacts.swift` injectingHideStyle) or the loader's call to it
    /// (`ReadiumPublicationLoader.swift` mapAsString) makes this fail.
    @Test func trailingEndNoteIsHiddenOnTheServedChapterOnlyWhileTheCardIsOn() async throws {
        let withNote = try loadFixture("epub_chapter_with_endnotes")
        let withoutNote = try loadFixture("epub_chapter_no_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: withNote, ch2XHTML: withoutNote)
        defer { try? FileManager.default.removeItem(at: file) }

        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        let served = try await resourceString(hidden, spineIndex: 1)
        #expect(served.contains(ReaderChapterEndFacts.ao3EndNoteHideRule))
        #expect(!served.contains(ReaderChapterEndFacts.convertedTrailingEndNoteHideRule))
        #expect(served.contains("Thank you &amp; watch out for &lt;spoilers&gt;"))
        #expect(served.contains("See the end of the chapter for"))
        let note = try #require(await ReadiumPublicationLoader.endNote(in: hidden, spineIndex: 1))
        #expect(note.contains("Thank you & watch out for <spoilers>"))

        // Opening note, and a last chapter: the card does not repeat them, so they stay.
        let opening = try await resourceString(hidden, spineIndex: 2)
        #expect(opening == withoutNote)
        #expect(opening.contains("Opening note only — must never appear as an end note."))
        #expect(!opening.contains("kudos-hide-trailing-endnote"))
        let preface = try await resourceString(hidden, spineIndex: 0)
        #expect(!preface.contains("kudos-hide-trailing-endnote"))

        let shown = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: false)
        #expect(try await resourceString(shown, spineIndex: 1) == withNote)

        let hiddenPositions = try await hidden.positionsByReadingOrder().get().map(\.count)
        let shownPositions = try await shown.positionsByReadingOrder().get().map(\.count)
        #expect(hiddenPositions == shownPositions)
        #expect(!hiddenPositions.isEmpty)
    }

    /// The last story chapter keeps its end note on the page: there is no next chapter
    /// and no chapter card to show it.
    @Test func lastStoryChapterKeepsItsEndNoteOnThePage() async throws {
        let withNote = try loadFixture("epub_chapter_with_endnotes")
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: withNote, ch2XHTML: withNote)
        defer { try? FileManager.default.removeItem(at: file) }
        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        #expect(try await resourceString(hidden, spineIndex: 1).contains(ReaderChapterEndFacts.ao3EndNoteHideRule))
        #expect(try await resourceString(hidden, spineIndex: 2) == withNote)
    }

    /// A converted trailing aside is hidden only when the card is on. A leading aside
    /// is the opening note and is never the hide target.
    @Test func convertedTrailingAsideIsHiddenOnlyWhenTheCardIsOn() async throws {
        let trailing = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
        <aside class="author-note"><p>Opening note stays visible.</p></aside>
        <p>Story prose.</p>
        <aside class="author-note"><p>Closing note &lt;moves&gt; into card.</p></aside>
        </body></html>
        """
        let following = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 2</title></head><body><p>Next.</p></body></html>
        """
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: trailing, ch2XHTML: following)
        defer { try? FileManager.default.removeItem(at: file) }

        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        let served = try await resourceString(hidden, spineIndex: 1)
        #expect(served.contains(ReaderChapterEndFacts.convertedTrailingEndNoteHideRule))
        #expect(!served.contains("aside.author-note:last-of-type"))
        #expect(!served.contains("[id^=\"endnotes\"]"))
        #expect(served.contains("Opening note stays visible."))
        #expect(served.contains("Closing note &lt;moves&gt; into card."))
        let openingNote = try #require(served.range(of: "Opening note stays visible."))
        let marker = "\(ReaderChapterEndFacts.trailingEndNoteMarker)=\"\""
        let marked = try #require(served.range(of: marker))
        #expect(served.components(separatedBy: marker).count == 2)
        #expect(marked.lowerBound > openingNote.upperBound)
        let note = try #require(await ReadiumPublicationLoader.endNote(in: hidden, spineIndex: 1))
        #expect(note.contains("Closing note <moves> into card."))

        let shown = try await ReadiumPublicationLoader.openEPUB(at: file)
        #expect(try await resourceString(shown, spineIndex: 1) == trailing)

        let leadingOnly = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
        <aside class="author-note"><p>Opening note only.</p></aside>
        <p>Story prose.</p>
        </body></html>
        """
        let leadingFile = try makeTwoChapterFixtureEPUB(ch1XHTML: leadingOnly, ch2XHTML: following)
        defer { try? FileManager.default.removeItem(at: leadingFile) }
        let leading = try await ReadiumPublicationLoader.openEPUB(at: leadingFile, hideTrailingEndNotes: true)
        let leadingServed = try await resourceString(leading, spineIndex: 1)
        #expect(leadingServed == leadingOnly)
        #expect(!leadingServed.contains("aside.author-note:last-of-type"))
        #expect(leadingServed.contains("Opening note only."))
    }

    /// A position saved mid-chapter, and one saved at a chapter end (`1 - 1e-6`, the
    /// old card's stored end), keep progression, position and totalProgression.
    /// Deleting `ReadiumReaderPersistence.locatorForRestore` makes this fail.
    /// `sessionResume` calls it when no page has been presented yet.
    @Test func savedReadingPositionRestoresWithoutScaling() throws {
        let mid = """
        {"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.42,"position":7,"totalProgression":0.18}}
        """
        let restoredMid = try #require(ReadiumReaderPersistence.locatorForRestore(persistenceString: mid))
        #expect(restoredMid.locations.progression == 0.42)
        #expect(restoredMid.locations.position == 7)
        #expect(restoredMid.locations.totalProgression == 0.18)

        let endProgression = 1 - 1e-6
        let end = """
        {"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":\(endProgression),"position":10,"totalProgression":0.5}}
        """
        let parsed = try #require(Locator(persistenceString: end))
        let restoredEnd = try #require(ReadiumReaderPersistence.locatorForRestore(persistenceString: end))
        #expect(restoredEnd.locations.progression == parsed.locations.progression)
        #expect(restoredEnd.locations.position == 10)
        #expect(restoredEnd.locations.totalProgression == 0.5)
        #expect((restoredEnd.locations.progression ?? 0) < 1)
        #expect((restoredEnd.locations.progression ?? 0) > 0.999998)
    }

    /// A card-setting (or font, or privacy) reload flushes the debounced page and
    /// reopens there. A comment deep link that the reader has already left is not
    /// armed again. Deleting `resumeForBookReload`'s `flushLivePosition()` call,
    /// or the `hasPresentedFirstPage` branch in `sessionResume`, makes this fail.
    /// `ReadiumReaderView.openBook` calls `resumeForBookReload` and then
    /// `beginSession(initialSpineIndex: resume.openingSpineIndex)`.
    @Test func reloadKeepsTheUnflushedPageAndDoesNotReopenALeftDeepLink() throws {
        let context = try makeEndCardContext()
        let work = SavedWork(title: "Tide Table", author: "M. Hale")
        work.readiumLocator = try pageString(href: "ch1.xhtml", progression: 0.2, position: 3, total: 0.1)
        work.lastSpineIndex = 4
        context.insert(work)
        try context.save()

        let sections = spineSections()
        let persistence = ReadiumProgressPersistence()
        defer { persistence.cancelTrailingWrite() }
        var gate = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: 4,
            sections: { sections },
            in: context
        )
        let landing = try pageString(href: "ch5.xhtml", progression: 0, position: 40, total: 0.8)
        gate.observeSettledLocator(landing)
        #expect(!gate.allowsPersistence)
        let settled = try makePage(href: "ch1.xhtml", progression: 0.42, position: 7, total: 0.18)
        gate.observeSettledLocator(try #require(settled.persistenceString))
        #expect(gate.allowsPersistence)
        ReadiumReaderPersistence.noteSettledLocator(settled, progressPersistence: persistence)
        #expect(parsed(work.readiumLocator)?.position == 7)

        let endProgression = 1 - 1e-6
        let live = try makePage(href: "ch2.xhtml", progression: endProgression, position: 18, total: 0.44)
        ReadiumReaderPersistence.noteSettledLocator(live, progressPersistence: persistence)
        #expect(parsed(work.readiumLocator)?.position == 7)
        #expect(persistence.locatorForFlush() != nil)

        let (resume, reopened) = reloadLikeOpenBook(
            hasPresentedFirstPage: true,
            liveLocator: live,
            gate: gate,
            persistence: persistence,
            work: work,
            sections: sections,
            initialSpineIndex: 4,
            context: context
        )
        #expect(resume.flushLivePosition)
        #expect(resume.openingSpineIndex == nil)
        #expect(resume.fallbackSpineIndex == nil)
        #expect(resume.locator?.locations.position == 18)
        #expect(resume.locator?.locations.progression == live.locations.progression)
        #expect(resume.locator?.locations.totalProgression == 0.44)
        #expect((resume.locator?.locations.progression ?? 0) > 0.999998)
        #expect((resume.locator?.locations.progression ?? 0) < 1)
        let stored = try #require(parsed(work.readiumLocator))
        #expect(stored.position == 18)
        #expect(stored.progression == Locator(persistenceString: try #require(live.persistenceString))?.locations.progression)
        #expect(stored.total == 0.44)
        #expect(work.lastSpineIndex == 1)
        let seeded = try #require(parsed(persistence.latestLocatorString ?? ""))
        #expect(seeded.position == 18)
        #expect(reopened.allowsPersistence)
        #expect(persistence.locatorForFlush() == nil)
    }

    /// Still on the comment's landing page: do not write that landing over the
    /// saved resume, and keep the gate armed. Deleting the `allowsPersistence`
    /// check on `flushLivePosition` / `openingSpineIndex` in `sessionResume` makes
    /// this fail.
    @Test func reloadOnAnUnleftDeepLinkKeepsTheSavedResume() throws {
        let context = try makeEndCardContext()
        let work = SavedWork(title: "Tide Table", author: "M. Hale")
        let saved = try pageString(href: "ch1.xhtml", progression: 0.2, position: 3, total: 0.1)
        work.readiumLocator = saved
        work.lastSpineIndex = 2
        context.insert(work)
        try context.save()

        let sections = spineSections()
        let persistence = ReadiumProgressPersistence()
        defer { persistence.cancelTrailingWrite() }
        var gate = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: 4,
            sections: { sections },
            in: context
        )
        let landing = try makePage(href: "ch5.xhtml", progression: 0.05, position: 20, total: 0.8)
        gate.observeSettledLocator(try #require(landing.persistenceString))
        #expect(!gate.allowsPersistence)

        let (resume, reopened) = reloadLikeOpenBook(
            hasPresentedFirstPage: true,
            liveLocator: landing,
            gate: gate,
            persistence: persistence,
            work: work,
            sections: sections,
            initialSpineIndex: 4,
            context: context
        )
        #expect(!resume.flushLivePosition)
        #expect(resume.openingSpineIndex == 4)
        #expect(resume.fallbackSpineIndex == nil)
        #expect(resume.locator?.locations.position == 20)
        #expect(resume.locator?.locations.progression == 0.05)
        #expect(parsed(work.readiumLocator)?.position == 3)
        #expect(parsed(work.readiumLocator)?.progression == 0.2)
        #expect(work.lastSpineIndex == 2)
        #expect(!reopened.allowsPersistence)
    }

    /// No presented page yet: a comment deep link still wins, and a normal open
    /// still restores the saved locator without scaling. A live locator passed in
    /// is ignored. Deleting the `hasPresentedFirstPage` guard in `sessionResume`
    /// makes the deep-link case flush and reopen on that locator.
    @Test func firstOpenStillUsesTheDeepLinkOrTheSavedLocator() throws {
        let endProgression = 1 - 1e-6
        let saved = try pageString(href: "ch1.xhtml", progression: endProgression, position: 10, total: 0.5)
        let stale = try makePage(href: "ch2.xhtml", progression: 0.42, position: 7, total: 0.18)
        var flushed = false
        let deepLink = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: stale,
            savedLocatorString: saved,
            initialSpineIndex: 4,
            legacySpineIndex: 3,
            allowsPersistence: true,
            flushLivePosition: { flushed = true }
        )
        #expect(!flushed)
        #expect(!deepLink.flushLivePosition)
        #expect(deepLink.locator == nil)
        #expect(deepLink.fallbackSpineIndex == 4)
        #expect(deepLink.openingSpineIndex == 4)

        let restored = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: stale,
            savedLocatorString: saved,
            initialSpineIndex: nil,
            legacySpineIndex: 3,
            allowsPersistence: true,
            flushLivePosition: { flushed = true }
        )
        #expect(!flushed)
        #expect(restored.locator?.locations.position == 10)
        #expect(restored.locator?.locations.totalProgression == 0.5)
        #expect(restored.locator?.locations.progression == Locator(persistenceString: saved)?.locations.progression)
        #expect((restored.locator?.locations.progression ?? 0) > 0.999998)
        #expect((restored.locator?.locations.progression ?? 0) < 1)
        #expect(restored.fallbackSpineIndex == nil)
        #expect(restored.openingSpineIndex == nil)

        let legacy = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: nil,
            savedLocatorString: "",
            initialSpineIndex: nil,
            legacySpineIndex: 3,
            allowsPersistence: true,
            flushLivePosition: { flushed = true }
        )
        #expect(!flushed)
        #expect(legacy.locator == nil)
        #expect(legacy.fallbackSpineIndex == 3)
        #expect(legacy.openingSpineIndex == nil)
    }

    /// A second card toggle before the reloaded spread paints. `book.open` has
    /// already cleared the presented page, so the resume stored before that
    /// clear is the page. A left deep link stays open; an unmoved one reopens
    /// on its landing and does not overwrite the saved resume. Deleting the
    /// `inFlightLocator` branch in `sessionResume` makes the left case fall
    /// through to `initialSpineIndex` and skip the flush.
    /// `ReadiumReaderView.openBook` passes `inFlightResumeLocator` into
    /// `resumeForBookReload`, then `beginSession(initialSpineIndex:)`.
    @Test func secondReloadBeforePaintKeepsThePageAndTheGate() throws {
        let context = try makeEndCardContext()
        let work = SavedWork(title: "Tide Table", author: "M. Hale")
        let saved = try pageString(href: "ch1.xhtml", progression: 0.2, position: 3, total: 0.1)
        work.readiumLocator = saved
        work.lastSpineIndex = 2
        context.insert(work)
        try context.save()
        let sections = spineSections()
        let persistence = ReadiumProgressPersistence()
        defer { persistence.cancelTrailingWrite() }
        _ = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: nil,
            sections: { sections },
            in: context
        )

        let leftPage = try makePage(href: "ch5.xhtml", progression: 0.55, position: 12, total: 0.4)
        var leftFlushed = false
        let left = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: nil,
            inFlightLocator: leftPage,
            savedLocatorString: work.readiumLocator,
            initialSpineIndex: 4,
            legacySpineIndex: work.lastSpineIndex,
            allowsPersistence: true,
            flushLivePosition: {
                leftFlushed = true
                ReadiumReaderPersistence.flushProgress(
                    liveLocator: leftPage,
                    work: work,
                    sections: sections,
                    progressPersistence: persistence,
                    allowsPersistence: true,
                    exitCommitted: false,
                    shelfStamp: false,
                    in: context
                )
            }
        )
        #expect(leftFlushed)
        #expect(left.flushLivePosition)
        #expect(left.openingSpineIndex == nil)
        #expect(left.fallbackSpineIndex == nil)
        #expect(left.locator?.locations.progression == 0.55)
        #expect(left.locator?.locations.position == 12)
        #expect(left.locator?.locations.totalProgression == 0.4)
        let reopened = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: left.openingSpineIndex,
            sections: { sections },
            in: context
        )
        #expect(reopened.allowsPersistence)
        let storedLeft = try #require(parsed(work.readiumLocator))
        let persistedLeft = try #require(leftPage.persistenceString)
        let roundTrip = try #require(parsed(persistedLeft))
        #expect(storedLeft.position == 12)
        #expect(storedLeft.progression == roundTrip.progression)
        #expect(storedLeft.total == roundTrip.total)

        work.readiumLocator = saved
        work.lastSpineIndex = 2
        try context.save()
        let landing = try makePage(href: "ch5.xhtml", progression: 0.05, position: 20, total: 0.8)
        var landingFlushed = false
        let unmoved = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: nil,
            inFlightLocator: landing,
            savedLocatorString: work.readiumLocator,
            initialSpineIndex: 4,
            legacySpineIndex: work.lastSpineIndex,
            allowsPersistence: false,
            flushLivePosition: {
                landingFlushed = true
                ReadiumReaderPersistence.flushProgress(
                    liveLocator: landing,
                    work: work,
                    sections: sections,
                    progressPersistence: persistence,
                    allowsPersistence: false,
                    exitCommitted: false,
                    shelfStamp: false,
                    in: context
                )
            }
        )
        #expect(!landingFlushed)
        #expect(!unmoved.flushLivePosition)
        #expect(unmoved.openingSpineIndex == 4)
        #expect(unmoved.fallbackSpineIndex == nil)
        #expect(unmoved.locator?.locations.progression == 0.05)
        #expect(unmoved.locator?.locations.position == 20)
        #expect(unmoved.locator?.locations.totalProgression == 0.8)
        let stillArmed = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: unmoved.openingSpineIndex,
            sections: { sections },
            in: context
        )
        #expect(!stillArmed.allowsPersistence)
        #expect(parsed(work.readiumLocator)?.position == 3)
        #expect(parsed(work.readiumLocator)?.progression == 0.2)
        #expect(work.lastSpineIndex == 2)

        let stale = try makePage(href: "ch1.xhtml", progression: 0.1, position: 2, total: 0.05)
        var staleFlushed = false
        let presented = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: true,
            liveLocator: leftPage,
            inFlightLocator: stale,
            savedLocatorString: saved,
            initialSpineIndex: 4,
            legacySpineIndex: 2,
            allowsPersistence: true,
            flushLivePosition: { staleFlushed = true }
        )
        #expect(staleFlushed)
        #expect(presented.locator?.locations.position == 12)
        #expect(presented.locator?.locations.progression == 0.55)
        #expect(presented.openingSpineIndex == nil)
        #expect(presented.fallbackSpineIndex == nil)

        var firstOpenFlushed = false
        let firstOpen = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: false,
            liveLocator: leftPage,
            inFlightLocator: nil,
            savedLocatorString: saved,
            initialSpineIndex: 4,
            legacySpineIndex: 2,
            allowsPersistence: true,
            flushLivePosition: { firstOpenFlushed = true }
        )
        #expect(!firstOpenFlushed)
        #expect(firstOpen.locator == nil)
        #expect(firstOpen.fallbackSpineIndex == 4)
        #expect(firstOpen.openingSpineIndex == 4)
    }

    /// The stored resume is only for this file, and only while the new spread
    /// has not painted. Deleting the file or presented-page check in
    /// `inFlightResumeLocator` makes the other-file or on-screen case return
    /// the stored page. `openBook` calls this and passes the result as
    /// `inFlightLocator`.
    @Test func inFlightResumeLocatorIsTheSameFileBeforePaint() throws {
        let file = URL(fileURLWithPath: "/tmp/kudos-endcard-same.epub")
        let other = URL(fileURLWithPath: "/tmp/kudos-endcard-other.epub")
        let page = try makePage(href: "ch5.xhtml", progression: 0.55, position: 12, total: 0.4)
        let kept = try #require(ReadiumReaderPersistence.inFlightResumeLocator(
            hasPresentedFirstPage: false,
            reloadFileURL: file,
            workFileURL: file,
            reloadLocator: page
        ))
        #expect(kept.locations.progression == 0.55)
        #expect(kept.locations.position == 12)
        #expect(kept.locations.totalProgression == 0.4)
        #expect(ReadiumReaderPersistence.inFlightResumeLocator(
            hasPresentedFirstPage: false,
            reloadFileURL: file,
            workFileURL: other,
            reloadLocator: page
        ) == nil)
        #expect(ReadiumReaderPersistence.inFlightResumeLocator(
            hasPresentedFirstPage: true,
            reloadFileURL: file,
            workFileURL: file,
            reloadLocator: page
        ) == nil)
        #expect(ReadiumReaderPersistence.inFlightResumeLocator(
            hasPresentedFirstPage: false,
            reloadFileURL: nil,
            workFileURL: file,
            reloadLocator: page
        ) == nil)
    }

    /// The page inside the debounce window is mid-chapter. Deleting
    /// `resumeForBookReload`'s flush, or `sessionResume`'s live-locator branch,
    /// leaves the saved position in place.
    @Test func reloadKeepsAnUnflushedMidChapterPage() throws {
        let context = try makeEndCardContext()
        let work = SavedWork(title: "Mid Chapter", author: "A")
        work.readiumLocator = try pageString(href: "ch1.xhtml", progression: 0.1, position: 2, total: 0.05)
        context.insert(work)
        try context.save()
        let sections = spineSections()
        let persistence = ReadiumProgressPersistence()
        defer { persistence.cancelTrailingWrite() }
        let gate = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: nil,
            sections: { sections },
            in: context
        )
        persistence.markPersisted(locatorString: work.readiumLocator, totalProgression: 0.05, at: Date())
        let live = try makePage(href: "ch1.xhtml", progression: 0.42, position: 7, total: 0.18)
        ReadiumReaderPersistence.noteSettledLocator(live, progressPersistence: persistence)
        #expect(parsed(work.readiumLocator)?.position == 2)

        let (resume, reopened) = reloadLikeOpenBook(
            hasPresentedFirstPage: true,
            liveLocator: live,
            gate: gate,
            persistence: persistence,
            work: work,
            sections: sections,
            initialSpineIndex: nil,
            context: context
        )
        #expect(resume.flushLivePosition)
        #expect(resume.openingSpineIndex == nil)
        #expect(resume.fallbackSpineIndex == nil)
        #expect(resume.locator?.locations.progression == 0.42)
        #expect(resume.locator?.locations.position == 7)
        #expect(resume.locator?.locations.totalProgression == 0.18)
        #expect(parsed(work.readiumLocator)?.progression == 0.42)
        #expect(parsed(work.readiumLocator)?.position == 7)
        #expect(parsed(work.readiumLocator)?.total == 0.18)
        #expect(parsed(persistence.latestLocatorString ?? "")?.position == 7)
        #expect(reopened.allowsPersistence)
        #expect(persistence.locatorForFlush() == nil)
    }

    /// Another work's open book must not supply the page. Deleting the file check
    /// in `ReadiumBook.locatorForSameFileReload` makes the other-file case fail.
    /// `ReadiumReaderView.openBook` passes this locator into `resumeForBookReload`.
    @Test func reloadLocatorIsTheOpenFileOnly() throws {
        let book = ReadiumBook()
        let file = URL(fileURLWithPath: "/tmp/kudos-endcard-same.epub")
        let other = URL(fileURLWithPath: "/tmp/kudos-endcard-other.epub")
        let live = try makePage(href: "ch5.xhtml", progression: 0.42, position: 7, total: 0.18)
        book.seedChaptersForTests([[live]], current: live, presentedFileURL: file)
        let kept = try #require(book.locatorForSameFileReload(of: file))
        #expect(kept.locations.progression == 0.42)
        #expect(kept.locations.position == 7)
        #expect(kept.locations.totalProgression == 0.18)
        #expect(book.locatorForSameFileReload(of: other) == nil)
        let unpresented = ReadiumBook()
        unpresented.seedChaptersForTests([[live]], current: live)
        #expect(unpresented.locatorForSameFileReload(of: file) == nil)
    }

    /// The hide rule stays inside the document. Deleting the case-insensitive
    /// insertion point in `injectingHideStyle` (or appending the style) makes this fail.
    @Test func hideStyleStaysInsideTheDocument() throws {
        let upper = """
        <html><HEAD><title>T</title></HEAD><BODY>
        <div id="endnotes"><p>A real closing note.</p></div>
        </BODY></html>
        """
        let served = ReaderChapterEndFacts.servedChapterXHTML(upper, hideTrailingEndNote: true)
        let head = try #require(served.range(of: "</HEAD>"))
        let style = try #require(served.range(of: "id=\"kudos-hide-trailing-endnote\""))
        let htmlClose = try #require(served.range(of: "</html>", options: [.caseInsensitive, .backwards]))
        #expect(style.upperBound <= head.lowerBound)
        #expect(style.upperBound <= htmlClose.lowerBound)
        #expect(served.contains(ReaderChapterEndFacts.ao3EndNoteHideRule))

        let commented = """
        <html><head><!-- </head> decoy --><title>T</title></head><body>
        <div id="endnotes"><p>A real closing note.</p></div>
        </body></html>
        """
        let commentedServed = ReaderChapterEndFacts.servedChapterXHTML(commented, hideTrailingEndNote: true)
        let decoy = try #require(commentedServed.range(of: "<!-- </head> decoy -->"))
        let realHead = try #require(commentedServed.range(of: "</head>", range: decoy.upperBound..<commentedServed.endIndex))
        let commentedStyle = try #require(commentedServed.range(of: "id=\"kudos-hide-trailing-endnote\""))
        #expect(commentedStyle.lowerBound > decoy.upperBound)
        #expect(commentedStyle.upperBound <= realHead.lowerBound)

        let htmlOnly = "<HTML><div id=\"endnotes\"><p>A real closing note.</p></div></HTML>"
        let htmlServed = ReaderChapterEndFacts.servedChapterXHTML(htmlOnly, hideTrailingEndNote: true)
        let htmlEnd = try #require(htmlServed.range(of: "</HTML>"))
        let htmlStyle = try #require(htmlServed.range(of: "id=\"kudos-hide-trailing-endnote\""))
        #expect(htmlStyle.upperBound <= htmlEnd.lowerBound)

        let fragment = "<div id=\"endnotes\"><p>A real closing note.</p></div>"
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: fragment)?.contains("A real closing note.") == true)
        #expect(ReaderChapterEndFacts.servedChapterXHTML(fragment, hideTrailingEndNote: true) == fragment)

        let twice = ReaderChapterEndFacts.servedChapterXHTML(served, hideTrailingEndNote: true)
        #expect(twice == served)
    }

    /// An opening aside in a different parent is not `:last-of-type` of the closing
    /// note's parent, and must stay visible. Deleting the marker in
    /// `servedChapterXHTML` (or restoring `aside.author-note:last-of-type`) makes this fail.
    @Test func openingAsideInAnotherParentStaysOnThePage() async throws {
        let chapter = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
        <header><aside class="author-note"><p>Opening in header.</p></aside></header>
        <section><p>Prose.</p><aside class="author-note"><p>Closing in section.</p></aside></section>
        </body></html>
        """
        let following = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 2</title></head><body><p>Next.</p></body></html>
        """
        let file = try makeTwoChapterFixtureEPUB(ch1XHTML: chapter, ch2XHTML: following)
        defer { try? FileManager.default.removeItem(at: file) }
        let hidden = try await ReadiumPublicationLoader.openEPUB(at: file, hideTrailingEndNotes: true)
        let served = try await resourceString(hidden, spineIndex: 1)
        let marker = "\(ReaderChapterEndFacts.trailingEndNoteMarker)=\"\""
        #expect(served.contains(ReaderChapterEndFacts.convertedTrailingEndNoteHideRule))
        #expect(!served.contains("aside.author-note:last-of-type"))
        #expect(served.components(separatedBy: marker).count == 2)
        let opening = try #require(served.range(of: "Opening in header."))
        let marked = try #require(served.range(of: marker))
        let closing = try #require(served.range(of: "Closing in section."))
        #expect(marked.lowerBound > opening.upperBound)
        #expect(marked.lowerBound < closing.lowerBound)
        let note = try #require(await ReadiumPublicationLoader.endNote(in: hidden, spineIndex: 1))
        #expect(note.contains("Closing in section."))
        #expect(!note.contains("Opening in header."))
        let shown = try await ReadiumPublicationLoader.openEPUB(at: file)
        #expect(try await resourceString(shown, spineIndex: 1) == chapter)
    }

    /// `openBook`'s recreate order: `resumeForBookReload`, then `beginSession`
    /// with `openingSpineIndex`. The flush closure is `flushProgress(shelfStamp: false)`.
    private func reloadLikeOpenBook(
        hasPresentedFirstPage: Bool,
        liveLocator: Locator,
        gate: ReadiumInitialPositionPersistenceGate,
        persistence: ReadiumProgressPersistence,
        work: SavedWork,
        sections: [ReaderSection],
        initialSpineIndex: Int?,
        context: ModelContext
    ) -> (ReadiumReaderPersistence.SessionResume, ReadiumInitialPositionPersistenceGate) {
        let resume = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: hasPresentedFirstPage,
            liveLocator: liveLocator,
            savedLocatorString: work.readiumLocator,
            initialSpineIndex: initialSpineIndex,
            legacySpineIndex: work.lastSpineIndex,
            allowsPersistence: gate.allowsPersistence,
            flushLivePosition: {
                guard persistence.epubWriteGuard != nil else {
                    persistence.cancelTrailingWrite()
                    return
                }
                ReadiumReaderPersistence.flushProgress(
                    liveLocator: liveLocator,
                    work: work,
                    sections: sections,
                    progressPersistence: persistence,
                    allowsPersistence: gate.allowsPersistence,
                    exitCommitted: false,
                    shelfStamp: false,
                    in: context
                )
            }
        )
        let reopened = ReadiumReaderPersistence.beginSession(
            for: work,
            progressPersistence: persistence,
            initialSpineIndex: resume.openingSpineIndex,
            sections: { sections },
            in: context
        )
        return (resume, reopened)
    }

    private func makeEndCardContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self, ReadingSession.self, ReadingFavorite.self,
            FandomReadWatermark.self, TagAlias.self
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return ModelContext(container)
    }

    private func spineSections() -> [ReaderSection] {
        ReaderSectionBuilder.build(
            tocEntries: (0..<5).map { ReaderSectionBuilder.RawTOCEntry(title: "Chapter \($0 + 1)", spineIndex: $0) },
            spineHrefs: (1...5).map { "ch\($0).xhtml" }
        )
    }

    private func makePage(href: String, progression: Double, position: Int, total: Double) throws -> Locator {
        Locator(
            href: try #require(AnyURL(string: href)),
            mediaType: .xhtml,
            locations: .init(progression: progression, totalProgression: total, position: position)
        )
    }

    private func pageString(href: String, progression: Double, position: Int, total: Double) throws -> String {
        try #require(makePage(href: href, progression: progression, position: position, total: total).persistenceString)
    }

    private func parsed(_ locatorString: String) -> (progression: Double?, position: Int?, total: Double?)? {
        guard let locator = Locator(persistenceString: locatorString) else { return nil }
        return (locator.locations.progression, locator.locations.position, locator.locations.totalProgression)
    }

    private func resourceString(_ publication: Publication, spineIndex: Int) async throws -> String {
        let link = try #require(publication.readingOrder.indices.contains(spineIndex)
            ? publication.readingOrder[spineIndex] : nil)
        let resource = try #require(publication.get(link))
        return try await resource.read().asString().get()
    }

    private func makeTwoChapterFixtureEPUB(ch1XHTML: String, ch2XHTML: String) throws -> URL {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">chapter-end-fixture</dc:identifier>
            <dc:title>Tide Table</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="pre" href="preface.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
            <item id="aft" href="afterword.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="pre"/>
            <itemref idref="c1"/>
            <itemref idref="c2"/>
            <itemref idref="aft"/>
          </spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="n1" playOrder="1">
              <navLabel><text>Preface</text></navLabel>
              <content src="preface.xhtml"/>
            </navPoint>
            <navPoint id="n2" playOrder="2">
              <navLabel><text>Low Water</text></navLabel>
              <content src="ch1.xhtml"/>
            </navPoint>
            <navPoint id="n3" playOrder="3">
              <navLabel><text>The Tide Table</text></navLabel>
              <content src="ch2.xhtml"/>
            </navPoint>
            <navPoint id="n4" playOrder="4">
              <navLabel><text>Afterword</text></navLabel>
              <content src="afterword.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        let preface = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Preface</title></head><body><p>Summary.</p></body>
        </html>
        """
        let afterword = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Afterword</title></head><body><p>End.</p></body>
        </html>
        """
        let data = try MiniZip.archiveData([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/toc.ncx", Data(ncx.utf8)),
            ("OEBPS/preface.xhtml", Data(preface.utf8)),
            ("OEBPS/ch1.xhtml", Data(ch1XHTML.utf8)),
            ("OEBPS/ch2.xhtml", Data(ch2XHTML.utf8)),
            ("OEBPS/afterword.xhtml", Data(afterword.utf8)),
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChapterEndFixture-\(UUID().uuidString)")
            .appendingPathExtension("epub")
        try data.write(to: url)
        return url
    }
    #endif
}
