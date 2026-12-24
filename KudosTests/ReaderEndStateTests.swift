import Foundation
import Testing
#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
#endif
@testable import Kudos

@MainActor
struct ReaderEndStateTests {
    private var sections: [ReaderSection] {
        [
            ReaderSection(href: "intro.xhtml", title: "Preface", kind: .preface, spineIndex: 0, storyChapterIndex: nil),
            ReaderSection(href: "one.xhtml", title: "Dawn", kind: .chapter, spineIndex: 1, storyChapterIndex: 1),
            ReaderSection(href: "map.xhtml", title: "Map", kind: .other, spineIndex: 2, storyChapterIndex: nil),
            ReaderSection(href: "two.xhtml", title: "Dusk", kind: .chapter, spineIndex: 3, storyChapterIndex: 2)
        ]
    }

    private func firstChapter() throws -> ReaderEndState.Boundary {
        try #require(ReaderEndState.Boundary.resolve(
            atPublicationEnd: false, endingSpineIndex: 1, sections: sections
        ))
    }

    @Test func onlyAnExtraForwardSwipeOpensTheChapterThenAnotherContinues() throws {
        var state = ReaderEndState()
        let arrived = try firstChapter()
        #expect(ReaderEndState.defaultEnabled)
        #expect(ReaderEndState.Boundary.resolve(
            atPublicationEnd: false, endingSpineIndex: 0, sections: sections
        ) == nil)
        let ordinary = state.handle(.forward, chapterCards: true)
        #expect(ordinary == nil && state.presented == nil)
        state.arrive(at: arrived)
        #expect(state.boundary == arrived && state.presented == nil)
        let first = state.handle(.forward, chapterCards: ReaderEndState.defaultEnabled)
        #expect(first == nil && state.presented == arrived)
        let kind = arrived.kind(isComplete: true, copyBehind: false)
        #expect(kind.heading == "End of Chapter 1")
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: false) == .nextChapter(3))
        let second = state.handle(.forward, chapterCards: true)
        #expect(second == 3 && state.presented == nil)
    }

    @Test func settingOffSkipsTheChapterCardButItsTabStillWorks() throws {
        var state = ReaderEndState()
        let chapter = try firstChapter()
        state.arrive(at: chapter)
        let index = state.handle(.forward, chapterCards: false)
        #expect(index == 3 && state.presented == nil)
        let tapped = state.handle(.tab, chapterCards: false)
        #expect(tapped == nil && state.presented == chapter)
        state.dismiss()
        #expect(state.presented == nil && state.boundary == chapter)
    }

    @Test(arguments: [true, false])
    func publicationEndAlwaysOpensAndNeverAdvancesOnASwipe(isComplete: Bool) throws {
        var state = ReaderEndState()
        let last = try #require(ReaderEndState.Boundary.resolve(
            atPublicationEnd: true, endingSpineIndex: 3, sections: sections
        ))
        state.arrive(at: last)
        #expect(state.presented == nil)
        let first = state.handle(.forward, chapterCards: false)
        let second = state.handle(.forward, chapterCards: false)
        #expect(first == nil && second == nil && state.presented == .publication)
        let kind = last.kind(isComplete: isComplete, copyBehind: false)
        #expect(kind.heading == (isComplete ? "The End" : "You're caught up"))
        let target: ReaderEndState.Kind.Target = isComplete ? .queue : .subscribe
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: false) == target)
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: true) == .queue)
        #expect(kind.target(hasQueue: false, canSubscribe: true, subscribed: true) == nil)
        #expect(kind.target(hasQueue: false, canSubscribe: false, subscribed: false) == nil)
        state.arrive(at: nil)
        #expect(state.presented == nil && state.boundary == nil)
    }

    @Test func scrubKeepsThePanelAliveUntilRelease() throws {
        var state = ReaderEndState()
        let chapter = try firstChapter()
        state.arrive(at: chapter)
        _ = state.handle(.tab, chapterCards: true)
        state.arrive(at: nil, scrubbing: true)
        #expect(state.presented == chapter)
        state.settle()
        #expect(state.presented == nil)
    }

    /// The swipe must not claim a chapter end while the card setting is off, and
    /// must still claim The End. A key continues a chapter card the tab already
    /// opened with the setting off. Deleting the `presented` / `chapterCards` /
    /// `.publication` check in `consumesForwardTurn` makes one of these fail.
    /// `endSwipe` calls this with `requireUnpresented: true`; the edge-tap path
    /// calls it with false.
    @Test func settingOffLeavesTheChapterTurnAndTheEndStillTakesIt() throws {
        let chapter = try firstChapter()
        let off = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: nil, chapterCards: false, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        )
        let on = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: nil, chapterCards: true, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        )
        let end = ReaderEndState.consumesForwardTurn(
            boundary: .publication, presented: nil, chapterCards: false, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        )
        let swipeWhileUp = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: chapter, chapterCards: true, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        )
        let keyWhileUp = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: chapter, chapterCards: true, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: false
        )
        let keyWhileUpSettingOff = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: chapter, chapterCards: false, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: false
        )
        let swipeWhileUpSettingOff = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: chapter, chapterCards: false, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        )
        let locked = ReaderEndState.consumesForwardTurn(
            boundary: chapter, presented: nil, chapterCards: true, allowsCard: false,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: false
        )
        #expect(!off && on && end && !swipeWhileUp && keyWhileUp && keyWhileUpSettingOff)
        #expect(!swipeWhileUpSettingOff && !locked)
        #expect(!ReaderEndState.consumesForwardTurn(
            boundary: nil, presented: nil, chapterCards: true, allowsCard: true,
            hasPresentedFirstPage: true, chromeBlocks: false, editingSlider: false,
            requireUnpresented: true
        ))
    }

    /// Relock drops a presented card. Deleting `applyAllowsCard`'s dismiss leaves
    /// it up. The reader's `onChange(of: allowsEndCard)` calls this.
    @Test func relockDismissesAPresentedCard() throws {
        var state = ReaderEndState()
        let chapter = try firstChapter()
        state.arrive(at: chapter)
        _ = state.handle(.tab, chapterCards: true)
        #expect(state.presented == chapter)
        state.applyAllowsCard(true)
        #expect(state.presented == chapter)
        state.applyAllowsCard(false)
        #expect(state.presented == nil)
        #expect(state.boundary == chapter)
    }

    @Test func forwardFollowsBookDirectionAndUpOnlyCountsInScrollMode() {
        let left = CGSize(width: -100, height: 5)
        let up = CGSize(width: 5, height: -100)
        #expect(ReaderEndState.isForward(left, rightToLeft: false, scrolling: false))
        #expect(!ReaderEndState.isForward(left, rightToLeft: true, scrolling: false))
        #expect(!ReaderEndState.isForward(up, rightToLeft: false, scrolling: false))
        #expect(ReaderEndState.isForward(up, rightToLeft: false, scrolling: true))
        #expect(!ReaderEndState.isForward(.zero, rightToLeft: true, scrolling: true))
    }

    /// A local file with no AO3 id and a blank rating is not concealed. An AO3-backed
    /// blank rating, Not Rated, and an unrevealed adult rating stay covered, including Up next.
    @Test func anUnratedLocalImportKeepsTheEndCardAndUpNext() {
        let key = "requireBiometricToReveal"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        let gate = PrivacyGate()

        let local = SavedWork(title: "Notebook", author: "Reader")
        local.rating = " \n\t "
        local.sourceURL = "file:///tmp/notebook.epub"
        #expect(local.ao3WorkID == nil)
        #expect(ReaderEndState.allowsCard(work: local, remote: nil, gate: gate, hideMature: true))
        #expect(ReaderEndState.allowsQueuedWork(local, gate: gate, hideMature: true))

        let fromURL = SavedWork(
            title: "Linked", author: "Writer", sourceURL: "https://archiveofourown.org/works/441"
        )
        fromURL.rating = "  "
        #expect(fromURL.ao3WorkID == nil)
        #expect(!ReaderEndState.allowsCard(work: fromURL, remote: nil, gate: gate, hideMature: true))
        #expect(!ReaderEndState.allowsQueuedWork(fromURL, gate: gate, hideMature: true))

        let ao3 = SavedWork(
            title: "Serial", author: "Writer", sourceURL: "https://archiveofourown.org/works/440"
        )
        ao3.ao3WorkID = 440
        ao3.rating = ""
        #expect(!ReaderEndState.allowsCard(work: ao3, remote: nil, gate: gate, hideMature: true))
        ao3.rating = "Not Rated"
        #expect(!ReaderEndState.allowsQueuedWork(ao3, gate: gate, hideMature: true))
        #expect(ReaderEndState.allowsCard(work: ao3, remote: nil, gate: gate, hideMature: false))

        var safeRemote = AO3WorkSummary.subscription(id: 440, title: "Serial", authors: ["Writer"])
        safeRemote.rating = "General Audiences"
        ao3.rating = ""
        #expect(ReaderEndState.allowsCard(work: ao3, remote: safeRemote, gate: gate, hideMature: true))

        var adultRemote = AO3WorkSummary.subscription(id: 442, title: "Other", authors: ["Writer"])
        adultRemote.rating = "Explicit"
        #expect(!ReaderEndState.allowsCard(work: local, remote: adultRemote, gate: gate, hideMature: true))

        local.rating = "Explicit"
        #expect(!ReaderEndState.allowsCard(work: local, remote: nil, gate: gate, hideMature: true))
        #expect(!ReaderEndState.allowsQueuedWork(local, gate: gate, hideMature: true))
        gate.reveal(local)
        #expect(ReaderEndState.allowsCard(work: local, remote: nil, gate: gate, hideMature: true))
        #expect(ReaderEndState.allowsQueuedWork(local, gate: gate, hideMature: true))
        #expect(ReaderEndState.allowsQueuedWork(local, gate: gate, hideMature: false))
    }

    #if os(iOS)
    /// A scroll that takes the panel drag never delivers `onEnded`. A cancel in the
    /// same touch event also never renders `panelDragLive`, so the next drag's first
    /// `changed` has `continuing: false` and samples the top again. Deleting the
    /// `!continuing` resample in `ReaderEndPanelDrag.changed` leaves the cancelled
    /// latch, and the downward drag below still closes. `panelDrag`'s `onChanged`
    /// passes `continuing: panelDragLive`. This test does not host the gesture, so
    /// passing a constant there stays green. Deleting `startedAtTop = nil` in
    /// `stopped()` fails the clear after `onEnded`.
    @Test func aScrollThatCancelsThePanelDragClearsTheTopLatch() {
        var drag = ReaderEndPanelDrag()
        let down = CGSize(width: 0, height: 80)

        drag.changed(atTop: true, continuing: false)
        drag.stopped()
        #expect(drag.startedAtTop == nil)
        drag.changed(atTop: false, continuing: false)
        #expect(drag.stopped(
            translation: down, rightToLeft: false, scrolling: true
        ) == nil)

        drag.changed(atTop: false, continuing: false)
        drag.stopped()
        drag.changed(atTop: true, continuing: false)
        #expect(drag.stopped(
            translation: down, rightToLeft: false, scrolling: false
        ) == .close)
        #expect(drag.startedAtTop == nil)

        // A later sample of the same drag must not replace the latched top.
        drag.changed(atTop: true, continuing: false)
        drag.changed(atTop: false, continuing: true)
        #expect(drag.stopped(
            translation: down, rightToLeft: false, scrolling: false
        ) == .close)

        drag.changed(atTop: false, continuing: false)
        #expect(drag.stopped(
            translation: CGSize(width: -80, height: 10), rightToLeft: false, scrolling: false
        ) == .forward)

        // Same-event cancel: no `stopped()`, and the next drag is not continuing.
        drag.changed(atTop: true, continuing: false)
        drag.changed(atTop: false, continuing: false)
        #expect(drag.stopped(
            translation: down, rightToLeft: false, scrolling: false
        ) == nil)
    }

    /// A forward key at The End follows privacy changed after the closure was built.
    /// Deleting the `book.endCardAllowed` read in `ReaderEndCardKey.claim` leaves
    /// the key on the value from `install`. `openBook` calls `install`.
    /// `onChange(of: allowsEndCard)` writes `endCardAllowed`. This test does not
    /// host the view, so removing only that write stays green.
    @Test func forwardKeyAtTheEndFollowsPrivacyAfterTheClosureIsBuilt() async {
        let book = ReadiumBook()
        book.seedChaptersForTests(
            [[Locator]](), current: nil,
            presentedFileURL: URL(fileURLWithPath: "/tmp/kudos-endcard-privacy.epub")
        )
        book.endCard.arrive(at: .publication)
        let gate = PrivacyGate()
        let work = SavedWork(
            title: "Serial", author: "Writer",
            sourceURL: "https://archiveofourown.org/works/440"
        )
        work.ao3WorkID = 440
        work.rating = ""
        var covered = AO3WorkSummary.subscription(id: 440, title: "Serial", authors: ["Writer"])
        covered.rating = "Explicit"
        var revealed = AO3WorkSummary.subscription(id: 440, title: "Serial", authors: ["Writer"])
        revealed.rating = "General Audiences"
        let coveredNow = ReaderEndState.allowsCard(
            work: work, remote: covered, gate: gate, hideMature: true
        )
        let revealedNow = ReaderEndState.allowsCard(
            work: work, remote: revealed, gate: gate, hideMature: true
        )
        #expect(!coveredNow && revealedNow)

        book.endCardAllowed = coveredNow
        let navigator = EndCardKeySpyNavigator(progression: .ltr)
        ReaderEndCardKey.install(
            on: book,
            chapterCards: { false },
            chromeBlocks: { false },
            editingSlider: { false },
            onAdvance: {}
        )
        book.bindPageTurns(to: navigator)

        book.endCardAllowed = revealedNow
        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(book.endCard.presented == .publication)
        #expect(navigator.forwardCalls == 0)

        book.endCard.dismiss()
        book.endCardAllowed = coveredNow
        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(book.endCard.presented == nil)
        #expect(navigator.forwardCalls == 1)
    }

    /// The end tab can open a chapter card while "Card at chapter ends" is off.
    /// A forward key then continues that card instead of turning the page.
    /// The next key, with the card down, turns: the setting still skips an
    /// unpresented chapter. Deleting the `presented != nil` return in
    /// `consumesForwardTurn` lets the first key reach `goForward`. `openBook`
    /// calls `ReaderEndCardKey.install`; the tab calls `handle(.tab)`.
    @Test func forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff() async throws {
        let book = ReadiumBook()
        book.seedChaptersForTests(
            [[Locator]](), current: nil,
            presentedFileURL: URL(fileURLWithPath: "/tmp/kudos-endcard-tab.epub")
        )
        let chapter = try firstChapter()
        book.endCard.arrive(at: chapter)
        let opened = book.endCard.handle(.tab, chapterCards: false)
        #expect(opened == nil && book.endCard.presented == chapter)

        let navigator = EndCardKeySpyNavigator(progression: .ltr)
        ReaderEndCardKey.install(
            on: book,
            chapterCards: { false },
            chromeBlocks: { false },
            editingSlider: { false },
            onAdvance: {}
        )
        book.bindPageTurns(to: navigator)
        book.endCardAllowed = true

        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(book.endCard.presented == nil)
        #expect(navigator.forwardCalls == 0)

        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(book.endCard.presented == nil)
        #expect(navigator.forwardCalls == 1)
    }

    /// The positions, sections and page-turn binding from a superseded open must
    /// not replace a newer open that already published. Deleting the
    /// `stopOpenIfSupersededOrCancelled` call before `publishOpenedOutline` in
    /// `ReadiumBook.open` lets the stale outline land on top.
    @Test func supersededOpenDoesNotReplaceTheNewerOutline() async throws {
        let book = ReadiumBook()
        let file = URL(fileURLWithPath: "/tmp/kudos-open-supersede.epub")
        let seed = try outlineLocator("seed.xhtml", position: 7)
        book.seedChaptersForTests([[seed]], current: seed, presentedFileURL: file)
        book.endCard.arrive(at: .publication)
        let kept = EndCardKeySpyNavigator(progression: .ltr)
        book.bindPageTurns(to: kept)
        defer { book.cancelPageBoxRemeasure() }

        let freshPage = try outlineLocator("fresh.xhtml", position: 22)
        let stalePage = try outlineLocator("stale.xhtml", position: 11)
        let fresh = EndCardKeySpyNavigator(progression: .ltr)
        let stale = EndCardKeySpyNavigator(progression: .ltr)
        let freshOutline = ReadiumBook.ScriptedOpen(
            readingOrder: [ReadiumShared.Link(href: "fresh.xhtml", title: "Fresh")],
            tocLinks: [ReadiumShared.Link(href: "fresh.xhtml", title: "Fresh")],
            positions: [[freshPage]],
            pageTurnNavigator: fresh
        )
        let staleOutline = ReadiumBook.ScriptedOpen(
            readingOrder: [ReadiumShared.Link(href: "stale.xhtml", title: "Stale")],
            tocLinks: [ReadiumShared.Link(href: "stale.xhtml", title: "Stale")],
            positions: [[stalePage]],
            pageTurnNavigator: stale
        )
        let hold = OpenOutlineHold()
        book.scriptedOpenForTests = { _ in
            if !hold.entered {
                hold.entered = true
                let publish = await withCheckedContinuation { hold.release = $0 }
                return publish ? hold.pending : nil
            }
            return freshOutline
        }
        defer {
            book.scriptedOpenForTests = nil
            hold.release?.resume(returning: false)
            hold.release = nil
        }

        let staleConfig = EPUBNavigatorViewController.Configuration(
            preferences: EPUBPreferences(fontSize: 1.0, scroll: false)
        )
        let freshConfig = EPUBNavigatorViewController.Configuration(
            preferences: EPUBPreferences(fontSize: 1.25, scroll: false)
        )
        let task = Task { @MainActor in
            await book.open(fileURL: file, initialLocator: stalePage, config: staleConfig)
        }
        for _ in 0..<100 where !hold.entered {
            await Task.yield()
        }
        try #require(hold.entered)
        await book.open(fileURL: file, initialLocator: freshPage, config: freshConfig)
        let release = try #require(hold.release)
        hold.release = nil
        hold.pending = staleOutline
        release.resume(returning: true)
        await task.value

        #expect(book.positionsByReadingOrder.first?.first?.locations.position == 22)
        #expect(book.sections.map(\.title) == ["Fresh"])
        #expect(book.readingOrder.first?.title == "Fresh")
        #expect(book.currentLocator?.locations.position == 22)
        #expect(!book.hasPresentedFirstPage)
        #expect(book.phase == .ready)
        #expect(book.endCard.boundary == nil)
        #expect(!book.submit(freshConfig.preferences))
        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(fresh.forwardCalls == 1)
        #expect(stale.forwardCalls == 0)
        #expect(kept.forwardCalls == 0)
    }

    /// A cancelled open must leave the outline, page turns and presented page as
    /// they were. Deleting the `stopOpenIfSupersededOrCancelled` call before
    /// `publishOpenedOutline` publishes the discarded positions and binds page
    /// turns to the navigator this open will not keep.
    @Test func cancelledOpenPublishesNothing() async throws {
        let book = ReadiumBook()
        let file = URL(fileURLWithPath: "/tmp/kudos-open-cancel.epub")
        let seed = try outlineLocator("seed.xhtml", position: 7)
        book.seedChaptersForTests([[seed]], current: seed, presentedFileURL: file)
        book.endCard.arrive(at: .publication)
        let kept = EndCardKeySpyNavigator(progression: .ltr)
        book.bindPageTurns(to: kept)
        defer { book.cancelPageBoxRemeasure() }

        let stalePage = try outlineLocator("stale.xhtml", position: 11)
        let stale = EndCardKeySpyNavigator(progression: .ltr)
        let staleOutline = ReadiumBook.ScriptedOpen(
            readingOrder: [ReadiumShared.Link(href: "stale.xhtml", title: "Stale")],
            tocLinks: [ReadiumShared.Link(href: "stale.xhtml", title: "Stale")],
            positions: [[stalePage]],
            pageTurnNavigator: stale
        )
        let hold = OpenOutlineHold()
        book.scriptedOpenForTests = { _ in
            hold.entered = true
            let publish = await withCheckedContinuation { hold.release = $0 }
            return publish ? hold.pending : nil
        }
        defer {
            book.scriptedOpenForTests = nil
            hold.release?.resume(returning: false)
            hold.release = nil
        }

        let staleConfig = EPUBNavigatorViewController.Configuration(
            preferences: EPUBPreferences(fontSize: 1.0, scroll: false)
        )
        let task = Task { @MainActor in
            await book.open(fileURL: file, initialLocator: stalePage, config: staleConfig)
        }
        for _ in 0..<100 where !hold.entered {
            await Task.yield()
        }
        try #require(hold.entered)
        task.cancel()
        let release = try #require(hold.release)
        hold.release = nil
        hold.pending = staleOutline
        release.resume(returning: true)
        await task.value

        #expect(book.positionsByReadingOrder.first?.first?.locations.position == 7)
        #expect(book.sections.isEmpty)
        #expect(book.readingOrder.isEmpty)
        #expect(book.currentLocator?.locations.position == 7)
        #expect(book.hasPresentedFirstPage)
        #expect(book.phase == .loading)
        #expect(book.endCard.boundary == .publication)
        #expect(book.submit(staleConfig.preferences))
        #expect(await book.pageTurns.dispatchKeyEventForTesting(KeyEvent(phase: .down, key: .arrowRight)))
        #expect(kept.forwardCalls == 1)
        #expect(stale.forwardCalls == 0)
    }

    /// A scripted open that returns nil must put back the page `open` cleared.
    /// Deleting the `stopOpenIfSupersededOrCancelled` call in the nil branch of
    /// `ReadiumBook.open` leaves the locator cleared and the end card reset.
    @Test func abortedScriptedOpenRestoresThePresentedPage() async throws {
        let book = ReadiumBook()
        let file = URL(fileURLWithPath: "/tmp/kudos-open-abort.epub")
        let seed = try outlineLocator("seed.xhtml", position: 7)
        book.seedChaptersForTests([[seed]], current: seed, presentedFileURL: file)
        book.endCard.arrive(at: .publication)
        book.scriptedOpenForTests = { _ in nil }
        defer { book.scriptedOpenForTests = nil }

        let config = EPUBNavigatorViewController.Configuration(
            preferences: EPUBPreferences(fontSize: 1.0, scroll: false)
        )
        await book.open(fileURL: file, initialLocator: seed, config: config)

        #expect(book.positionsByReadingOrder.first?.first?.locations.position == 7)
        #expect(book.sections.isEmpty)
        #expect(book.currentLocator?.locations.position == 7)
        #expect(book.hasPresentedFirstPage)
        #expect(book.phase == .loading)
        #expect(book.endCard.boundary == .publication)
        #expect(book.submit(config.preferences))
    }

    private func outlineLocator(_ href: String, position: Int) throws -> Locator {
        Locator(
            href: try #require(AnyURL(string: href)),
            mediaType: .xhtml,
            locations: Locator.Locations(progression: 0.2, position: position)
        )
    }
    #endif
}

#if os(iOS)
private final class OpenOutlineHold {
    var entered = false
    var pending: ReadiumBook.ScriptedOpen?
    var release: CheckedContinuation<Bool, Never>?
}

private final class EndCardKeySpyNavigator: @preconcurrency VisualNavigator {
    let publication = Publication(manifest: Manifest())
    let view: UIView! = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    var presentation: VisualNavigatorPresentation
    var currentLocation: Locator?
    var forwardCalls = 0
    var backwardCalls = 0

    init(progression: ReadiumNavigator.ReadingProgression) {
        presentation = VisualNavigatorPresentation(
            readingProgression: progression, scroll: false, axis: .horizontal
        )
    }

    func addObserver(_ observer: any InputObserving) -> InputObservableToken { InputObservableToken() }
    func removeObserver(_ token: InputObservableToken) {}
    func go(to locator: Locator, options: NavigatorGoOptions) async -> Bool { false }
    func go(to link: ReadiumShared.Link, options: NavigatorGoOptions) async -> Bool { false }
    func goForward(options: NavigatorGoOptions) async -> Bool {
        forwardCalls += 1
        return true
    }
    func goBackward(options: NavigatorGoOptions) async -> Bool {
        backwardCalls += 1
        return true
    }
}
#endif
