package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-18: mirrors iOS `KudosTests/ReaderEndStateTests.swift` (T-END1, T-END3, T-687, T-688) case by
 * case. Each test names the iOS test it follows.
 */
class ReaderEndStateTest {
    private val sections = listOf(
        ReaderSection("intro.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null),
        ReaderSection("one.xhtml", "Dawn", ReaderSectionKind.CHAPTER, 1, 1),
        ReaderSection("map.xhtml", "Map", ReaderSectionKind.OTHER, 2, null),
        ReaderSection("two.xhtml", "Dusk", ReaderSectionKind.CHAPTER, 3, 2)
    )

    // Fix round 1: the unlisted map page is part of chapter one, so chapter one ends after it.
    private fun firstChapter(): ReaderEndState.Boundary =
        ReaderEndState.Boundary.resolve(atPublicationEnd = false, endingSpineIndex = 2, sections = sections)!!

    // iOS onlyAnExtraForwardSwipeOpensTheChapterThenAnotherContinues
    @Test fun onlyAnExtraForwardSwipeOpensTheChapterThenAnotherContinues() {
        val state = ReaderEndState()
        val arrived = firstChapter()
        assertTrue(ReaderEndState.DEFAULT_ENABLED)
        assertNull(ReaderEndState.Boundary.resolve(false, 0, sections))
        assertNull(ReaderEndState.Boundary.resolve(false, 1, sections))
        assertNull(state.handle(ReaderEndState.Input.FORWARD, chapterCards = true))
        assertNull(state.presented)
        state.arrive(arrived)
        assertEquals(arrived, state.boundary)
        assertNull(state.presented)
        assertNull(state.handle(ReaderEndState.Input.FORWARD, ReaderEndState.DEFAULT_ENABLED))
        assertEquals(arrived, state.presented)
        val kind = arrived.kind(isComplete = true, copyBehind = false)
        assertEquals("End of Chapter 1", kind.heading)
        assertEquals(
            ReaderEndState.Kind.Target.NextChapter(3),
            kind.target(hasQueue = true, canSubscribe = true, subscribed = false)
        )
        assertEquals(3, state.handle(ReaderEndState.Input.FORWARD, chapterCards = true))
        assertNull(state.presented)
    }

    // iOS settingOffSkipsTheChapterCardButItsTabStillWorks
    @Test fun settingOffSkipsTheChapterCardButItsTabStillWorks() {
        val state = ReaderEndState()
        val chapter = firstChapter()
        state.arrive(chapter)
        assertEquals(3, state.handle(ReaderEndState.Input.FORWARD, chapterCards = false))
        assertNull(state.presented)
        assertNull(state.handle(ReaderEndState.Input.TAB, chapterCards = false))
        assertEquals(chapter, state.presented)
        state.dismiss()
        assertNull(state.presented)
        assertEquals(chapter, state.boundary)
    }

    // iOS publicationEndAlwaysOpensAndNeverAdvancesOnASwipe (both arguments)
    @Test fun publicationEndAlwaysOpensAndNeverAdvancesOnASwipe() {
        for (isComplete in listOf(true, false)) {
            val state = ReaderEndState()
            val last = ReaderEndState.Boundary.resolve(atPublicationEnd = true, endingSpineIndex = 3, sections = sections)!!
            state.arrive(last)
            assertNull(state.presented)
            assertNull(state.handle(ReaderEndState.Input.FORWARD, chapterCards = false))
            assertNull(state.handle(ReaderEndState.Input.FORWARD, chapterCards = false))
            assertEquals(ReaderEndState.Boundary.Publication, state.presented)
            val kind = last.kind(isComplete, copyBehind = false)
            assertEquals(if (isComplete) "The End" else "You're caught up", kind.heading)
            val target = if (isComplete) ReaderEndState.Kind.Target.Queue else ReaderEndState.Kind.Target.Subscribe
            assertEquals(target, kind.target(hasQueue = true, canSubscribe = true, subscribed = false))
            assertEquals(ReaderEndState.Kind.Target.Queue, kind.target(hasQueue = true, canSubscribe = true, subscribed = true))
            assertNull(kind.target(hasQueue = false, canSubscribe = true, subscribed = true))
            assertNull(kind.target(hasQueue = false, canSubscribe = false, subscribed = false))
            state.arrive(null)
            assertNull(state.presented)
            assertNull(state.boundary)
        }
        assertEquals("End of this copy", ReaderEndState.Kind.CaughtUp(copyBehind = true).heading)
    }

    // iOS scrubKeepsThePanelAliveUntilRelease
    @Test fun scrubKeepsThePanelAliveUntilRelease() {
        val state = ReaderEndState()
        val chapter = firstChapter()
        state.arrive(chapter)
        state.handle(ReaderEndState.Input.TAB, chapterCards = true)
        state.arrive(null, scrubbing = true)
        assertEquals(chapter, state.presented)
        state.settle()
        assertNull(state.presented)
    }

    private fun consumes(
        boundary: ReaderEndState.Boundary?,
        presented: ReaderEndState.Boundary?,
        chapterCards: Boolean,
        allowsCard: Boolean = true,
        requireUnpresented: Boolean
    ) = ReaderEndState.consumesForwardTurn(
        boundary = boundary, presented = presented, chapterCards = chapterCards, allowsCard = allowsCard,
        hasPresentedFirstPage = true, chromeBlocks = false, editingSlider = false,
        requireUnpresented = requireUnpresented
    )

    // iOS settingOffLeavesTheChapterTurnAndTheEndStillTakesIt (with T-688's key-while-up case)
    @Test fun settingOffLeavesTheChapterTurnAndTheEndStillTakesIt() {
        val chapter = firstChapter()
        val off = consumes(chapter, null, chapterCards = false, requireUnpresented = true)
        val on = consumes(chapter, null, chapterCards = true, requireUnpresented = true)
        val end = consumes(ReaderEndState.Boundary.Publication, null, chapterCards = false, requireUnpresented = true)
        val swipeWhileUp = consumes(chapter, chapter, chapterCards = true, requireUnpresented = true)
        val keyWhileUp = consumes(chapter, chapter, chapterCards = true, requireUnpresented = false)
        val keyWhileUpSettingOff = consumes(chapter, chapter, chapterCards = false, requireUnpresented = false)
        val swipeWhileUpSettingOff = consumes(chapter, chapter, chapterCards = false, requireUnpresented = true)
        val locked = consumes(chapter, null, chapterCards = true, allowsCard = false, requireUnpresented = false)
        assertTrue(!off && on && end && !swipeWhileUp && keyWhileUp && keyWhileUpSettingOff)
        assertTrue(!swipeWhileUpSettingOff && !locked)
        assertFalse(consumes(null, null, chapterCards = true, requireUnpresented = true))
        // Not before the first page, nor with something open over the page, nor while scrubbing.
        assertFalse(ReaderEndState.consumesForwardTurn(chapter, null, true, true, false, false, false, false))
        assertFalse(ReaderEndState.consumesForwardTurn(chapter, null, true, true, true, true, false, false))
        assertFalse(ReaderEndState.consumesForwardTurn(chapter, null, true, true, true, false, true, false))
    }

    // iOS relockDismissesAPresentedCard
    @Test fun relockDismissesAPresentedCard() {
        val state = ReaderEndState()
        val chapter = firstChapter()
        state.arrive(chapter)
        state.handle(ReaderEndState.Input.TAB, chapterCards = true)
        assertEquals(chapter, state.presented)
        state.applyAllowsCard(true)
        assertEquals(chapter, state.presented)
        state.applyAllowsCard(false)
        assertNull(state.presented)
        assertEquals(chapter, state.boundary)
    }

    // iOS forwardFollowsBookDirectionAndUpOnlyCountsInScrollMode
    @Test fun forwardFollowsBookDirectionAndUpOnlyCountsInScrollMode() {
        assertTrue(ReaderEndState.isForward(-100f, 5f, rightToLeft = false, scrolling = false))
        assertFalse(ReaderEndState.isForward(-100f, 5f, rightToLeft = true, scrolling = false))
        assertFalse(ReaderEndState.isForward(5f, -100f, rightToLeft = false, scrolling = false))
        assertTrue(ReaderEndState.isForward(5f, -100f, rightToLeft = false, scrolling = true))
        assertFalse(ReaderEndState.isForward(0f, 0f, rightToLeft = true, scrolling = true))
    }

    // iOS anUnratedLocalImportKeepsTheEndCardAndUpNext (Android's reader has no AO3 listing beside the
    // copy, so the `remote` cases are left out; the local rule is iOS's `isConcealed(SavedWork)`).
    @Test fun anUnratedLocalImportKeepsTheEndCardAndUpNext() {
        val on = PrivacySettings(hideMatureContent = true)
        val off = PrivacySettings(hideMatureContent = false)
        val none = PrivacyRevealState()

        val local = SavedWork(title = "Notebook", author = "Reader", rating = " \n\t ", sourceUrl = "file:///tmp/notebook.epub")
        assertNull(local.ao3WorkID)
        assertTrue(ReaderEndState.allowsCard(local, on, none))
        assertTrue(ReaderEndState.allowsQueuedWork(local, on, none))

        val fromUrl = SavedWork(title = "Linked", author = "Writer", rating = "  ", sourceUrl = "https://archiveofourown.org/works/441")
        assertNull(fromUrl.ao3WorkID)
        assertFalse(ReaderEndState.allowsCard(fromUrl, on, none))
        assertFalse(ReaderEndState.allowsQueuedWork(fromUrl, on, none))

        val ao3 = SavedWork(title = "Serial", author = "Writer", rating = "", sourceUrl = "https://archiveofourown.org/works/440", ao3WorkID = 440)
        assertFalse(ReaderEndState.allowsCard(ao3, on, none))
        assertFalse(ReaderEndState.allowsQueuedWork(ao3.copy(rating = "Not Rated"), on, none))
        assertTrue(ReaderEndState.allowsCard(ao3, off, none))
        assertTrue(ReaderEndState.allowsCard(ao3.copy(rating = "General Audiences"), on, none))

        val explicit = local.copy(rating = "Explicit")
        assertFalse(ReaderEndState.allowsCard(explicit, on, none))
        assertFalse(ReaderEndState.allowsQueuedWork(explicit, on, none))
        val revealed = PrivacyRevealState(revealedIds = setOf(explicit.id))
        assertTrue(ReaderEndState.allowsCard(explicit, on, revealed))
        assertTrue(ReaderEndState.allowsQueuedWork(explicit, on, revealed))
        assertTrue(ReaderEndState.allowsQueuedWork(explicit, off, none))
    }

    // iOS aScrollThatCancelsThePanelDragClearsTheTopLatch (T-687)
    @Test fun aScrollThatCancelsThePanelDragClearsTheTopLatch() {
        val drag = ReaderEndPanelDrag()

        drag.changed(atTop = true, continuing = false)
        drag.stopped()
        assertNull(drag.startedAtTop)
        drag.changed(atTop = false, continuing = false)
        assertNull(drag.stopped(0f, 80f, rightToLeft = false, scrolling = true))

        drag.changed(atTop = false, continuing = false)
        drag.stopped()
        drag.changed(atTop = true, continuing = false)
        assertEquals(ReaderEndPanelDrag.Action.CLOSE, drag.stopped(0f, 80f, rightToLeft = false, scrolling = false))
        assertNull(drag.startedAtTop)

        // A later sample of the same drag must not replace the latched top.
        drag.changed(atTop = true, continuing = false)
        drag.changed(atTop = false, continuing = true)
        assertEquals(ReaderEndPanelDrag.Action.CLOSE, drag.stopped(0f, 80f, rightToLeft = false, scrolling = false))

        drag.changed(atTop = false, continuing = false)
        assertEquals(ReaderEndPanelDrag.Action.FORWARD, drag.stopped(-80f, 10f, rightToLeft = false, scrolling = false))

        // Same-event cancel: no `stopped()`, and the next drag is not continuing.
        drag.changed(atTop = true, continuing = false)
        drag.changed(atTop = false, continuing = false)
        assertNull(drag.stopped(0f, 80f, rightToLeft = false, scrolling = false))
    }

    // iOS forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff (T-688), on the pure claim.
    @Test fun forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff() {
        val state = ReaderEndState()
        val chapter = firstChapter()
        state.arrive(chapter)
        assertNull(state.handle(ReaderEndState.Input.TAB, chapterCards = false))
        assertEquals(chapter, state.presented)
        fun claim() = ReaderEndCardKey.claim(
            state, allowsCard = true, hasPresentedFirstPage = true, chapterCards = false,
            chromeBlocks = false, editingSlider = false, ingestionBlocked = false
        )
        assertEquals(ReaderEndCardKey.Result.Advanced(3), claim())
        assertNull(state.presented)
        // With the card down the setting still skips an unpresented chapter: the page turns.
        assertEquals(ReaderEndCardKey.Result.Passed, claim())
    }

    // The claim takes the key while the dismiss drag holds the page, and moves nowhere.
    @Test fun aKeyDuringTheCloseDragIsTakenAndGoesNowhere() {
        val state = ReaderEndState()
        state.arrive(ReaderEndState.Boundary.Publication)
        val result = ReaderEndCardKey.claim(
            state, allowsCard = true, hasPresentedFirstPage = true, chapterCards = true,
            chromeBlocks = false, editingSlider = false, ingestionBlocked = true
        )
        assertEquals(ReaderEndCardKey.Result.Consumed, result)
        assertNull(state.presented)
    }

    // Fix round 1 (review P2-2, P3-1, P3-5): the hide follows the setting, Hide Mature and the
    // rating, never this session's reveals, so a reveal or relock never reopens the book.
    @Test fun theHiddenNoteFollowsTheSettingAndTheRatingButNotAReveal() {
        val on = PrivacySettings(hideMatureContent = true)
        val off = PrivacySettings(hideMatureContent = false)
        val general = SavedWork(title = "Tide", author = "Writer", rating = "General Audiences",
            sourceUrl = "https://archiveofourown.org/works/442", ao3WorkID = 442)
        assertTrue(ReaderEndState.hidesTrailingEndNotes(chapterCards = true, work = general, privacy = on))
        assertFalse(ReaderEndState.hidesTrailingEndNotes(chapterCards = false, work = general, privacy = on))
        assertFalse(ReaderEndState.hidesTrailingEndNotes(chapterCards = false, work = general, privacy = off))

        val explicit = general.copy(rating = "Explicit")
        assertTrue(ReaderEndState.hidesTrailingEndNotes(chapterCards = true, work = explicit, privacy = off))
        // Covered: the notes stay on the page, revealed or not (the card may show the note again).
        assertFalse(ReaderEndState.hidesTrailingEndNotes(chapterCards = true, work = explicit, privacy = on))
        assertTrue(ReaderEndState.allowsCard(explicit, on, PrivacyRevealState(revealedIds = setOf(explicit.id))))
        // A blank rating covers an AO3 copy and leaves a local file uncovered, as the card's gate does.
        assertFalse(ReaderEndState.hidesTrailingEndNotes(true, general.copy(rating = ""), on))
        val local = SavedWork(title = "Notebook", author = "Reader", rating = "", sourceUrl = "file:///tmp/notebook.epub")
        assertTrue(ReaderEndState.hidesTrailingEndNotes(true, local, on))
    }

    // Fix round 1 (review P3-5): the tab's rules (iOS `bottomChromeLayer`) and what Back closes.
    @Test fun theTabShowsOnlyAtABoundaryWithNoCardUpAndBackClosesOnlyADrawnCard() {
        val chapter = firstChapter()
        assertTrue(ReaderEndState.showsTab(chapter, null, hasPresentedFirstPage = true, allowsCard = true))
        assertTrue(ReaderEndState.showsTab(ReaderEndState.Boundary.Publication, null, true, true))
        assertFalse(ReaderEndState.showsTab(null, null, true, true))
        assertFalse(ReaderEndState.showsTab(chapter, chapter, true, true))
        assertFalse(ReaderEndState.showsTab(chapter, null, hasPresentedFirstPage = false, allowsCard = true))
        assertFalse(ReaderEndState.showsTab(chapter, null, hasPresentedFirstPage = true, allowsCard = false))

        val state = ReaderEndState()
        state.arrive(chapter)
        assertNull(ReaderEndState.presentedOnScreen(state.presented, allowsCard = true))
        state.handle(ReaderEndState.Input.TAB, chapterCards = true)
        assertEquals(chapter, ReaderEndState.presentedOnScreen(state.presented, allowsCard = true))
        // Covered by privacy, the card is not drawn and Back is the reader's again.
        assertNull(ReaderEndState.presentedOnScreen(state.presented, allowsCard = false))
        // Back's action is a dismiss: the tab comes back, at the same boundary.
        state.dismiss()
        assertTrue(ReaderEndState.showsTab(state.boundary, ReaderEndState.presentedOnScreen(state.presented, true), true, true))
    }
}

/** READ-18: the merged controls' line (iOS `compactPositionLine` with `.merged`). */
class ReaderMergedPositionLineTest {
    private val chapter = ReaderEndState.Kind.Chapter(ReaderChapterEndFacts.ChapterEnd(2, 1, 3, 2))

    @Test fun aChapterKeepsItsPageAndTheEndSaysLastPage() {
        assertEquals("Page 4 of 4 · End of Chapter 1", ReaderProgressDisplay.mergedLine(4, 4, chapter))
        assertEquals("Page … · End of Chapter 1", ReaderProgressDisplay.mergedLine(0, 0, chapter))
        assertEquals("Last page · The End", ReaderProgressDisplay.mergedLine(9, 9, ReaderEndState.Kind.Complete))
        assertEquals(
            "Last page · You're caught up",
            ReaderProgressDisplay.mergedLine(9, 9, ReaderEndState.Kind.CaughtUp(copyBehind = false))
        )
        // A scrub that shows another page brings the usual line back.
        assertEquals("Page 2 of 4 · 3 min left", ReaderProgressDisplay.mergedLine(2, 4, chapter, 3, emphasized = true))
        assertEquals("Page 2 of 4", ReaderProgressDisplay.mergedLine(2, 4, chapter, null, emphasized = true))
    }
}
