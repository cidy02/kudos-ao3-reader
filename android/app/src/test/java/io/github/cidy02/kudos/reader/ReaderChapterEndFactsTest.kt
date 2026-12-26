package io.github.cidy02.kudos.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors iOS `ReaderChapterEndFactsTests` (KudosTests/ReaderChapterEndFactsTests.swift). */
class ReaderChapterEndFactsTest {
    private fun section(index: Int, kind: ReaderSectionKind, story: Int? = null) = ReaderSection(
        href = "s$index.xhtml", title = "T$index", kind = kind, spineIndex = index, storyChapterIndex = story
    )

    private val sections = listOf(
        section(0, ReaderSectionKind.PREFACE),
        section(1, ReaderSectionKind.CHAPTER, story = 1),
        section(2, ReaderSectionKind.CHAPTER, story = 2),
        section(3, ReaderSectionKind.AFTERWORD)
    )

    // iOS `chapterEndNeedsAStoryChapterWithAnotherAfterIt`
    @Test
    fun chapterEndNeedsAStoryChapterWithAnotherAfterIt() {
        assertEquals(
            ReaderChapterEndFacts.ChapterEnd(spineIndex = 1, storyChapter = 1, nextSpineIndex = 2, nextStoryChapter = 2),
            ReaderChapterEndFacts.chapterEnd(1, sections)
        )
        // The last story chapter, front matter and back matter never get the card.
        assertNull(ReaderChapterEndFacts.chapterEnd(2, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(0, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(3, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(null, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(9, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(-1, sections))
    }

    // Fix round 1 (review P2-1), replacing iOS `chapterEndSkipsNonChapterSectionsBetweenChapters`:
    // an unlisted item between two chapters is the first chapter's text, so its end is after that
    // item and going on lands on the very next item. iOS jumps from item 0 to item 2.
    @Test
    fun anUnlistedItemBetweenChaptersIsTheFirstChaptersTextAndIsNeverSkipped() {
        val spine = listOf(
            section(0, ReaderSectionKind.CHAPTER, story = 1),
            section(1, ReaderSectionKind.OTHER),
            section(2, ReaderSectionKind.CHAPTER, story = 2)
        )
        assertNull(ReaderChapterEndFacts.chapterEnd(0, spine))
        assertEquals(
            ReaderChapterEndFacts.ChapterEnd(spineIndex = 1, storyChapter = 1, nextSpineIndex = 2, nextStoryChapter = 2),
            ReaderChapterEndFacts.chapterEnd(1, spine)
        )
        // The second forward from the card goes to the next spine item, never past one.
        val state = ReaderEndState()
        state.arrive(ReaderEndState.Boundary.resolve(false, 1, spine))
        assertNull(state.handle(ReaderEndState.Input.FORWARD, chapterCards = true))
        assertEquals(2, state.handle(ReaderEndState.Input.FORWARD, chapterCards = true))
    }

    /** An invented AO3-shaped EPUB run through the real TOC reconciliation, as the reader builds it. */
    private fun built(toc: List<Pair<String, Int>>, files: List<String>) =
        ReaderSectionBuilder.build(toc.map { ReaderSectionBuilder.RawTOCEntry(it.first, it.second) }, files)

    // Fix round 1: a chapter Calibre split across files ends after its last part, not mid-chapter.
    @Test
    fun aSplitChapterEndsOnlyAfterItsLastPart() {
        val files = listOf(
            "preface.xhtml", "summary.xhtml",
            "ch1_split_000.xhtml", "ch1_split_001.xhtml", "ch1_split_002.xhtml",
            "ch2_split_000.xhtml", "ch2_split_001.xhtml",
            "afterword.xhtml"
        )
        val sections = built(listOf("Preface" to 0, "Chapter 1" to 2, "Chapter 2" to 5, "Afterword" to 7), files)
        val ends = files.indices.mapNotNull { ReaderChapterEndFacts.chapterEnd(it, sections) }
        assertEquals(listOf(ReaderChapterEndFacts.ChapterEnd(4, 1, 5, 2)), ends)
        // Every chapter end goes on to the item right after it.
        ends.forEach { assertEquals(it.spineIndex + 1, it.nextSpineIndex) }
        // The last chapter's own parts and the back matter never get the chapter card.
        assertNull(ReaderChapterEndFacts.chapterEnd(6, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(1, sections))
    }

    // Fix round 1: a TOC that lists only some files, with an interlude and an unlisted map.
    @Test
    fun aTocListingOnlySomeFilesEndsEachChapterBeforeTheNextListedOne() {
        val files = listOf("c1.xhtml", "interlude.xhtml", "c2.xhtml", "c2b.xhtml", "map.xhtml", "c3.xhtml", "c3b.xhtml")
        val sections = built(listOf("One" to 0, "Two" to 2, "Three" to 5), files)
        assertEquals(
            listOf(
                ReaderChapterEndFacts.ChapterEnd(1, 1, 2, 2),
                ReaderChapterEndFacts.ChapterEnd(4, 2, 5, 3)
            ),
            files.indices.mapNotNull { ReaderChapterEndFacts.chapterEnd(it, sections) }
        )
        // The last chapter runs to the publication's end, which is the end-of-work card's.
        assertNull(ReaderChapterEndFacts.chapterEnd(5, sections))
        assertNull(ReaderChapterEndFacts.chapterEnd(6, sections))
        assertEquals(
            ReaderEndState.Boundary.Publication,
            ReaderEndState.Boundary.of(ReaderViewport(spineIndex = 6, page = 3, pageCount = 3), files.size, sections)
        )
    }

    // Fix round 1: listed back matter between chapters is not a story chapter, so no card skips it.
    @Test
    fun listedBackMatterBetweenChaptersTakesTheOrdinaryTurn() {
        val spine = listOf(
            section(0, ReaderSectionKind.CHAPTER, story = 1),
            section(1, ReaderSectionKind.AFTERWORD),
            section(2, ReaderSectionKind.OTHER),
            section(3, ReaderSectionKind.CHAPTER, story = 2)
        )
        assertNull(ReaderChapterEndFacts.chapterEnd(0, spine))
        assertNull(ReaderChapterEndFacts.chapterEnd(1, spine))
        // The unlisted item after the afterword belongs to it, not to chapter one.
        assertNull(ReaderChapterEndFacts.chapterEnd(2, spine))
    }

    // iOS `nextChapterTitleKeepsAnExistingChapterPrefix`
    @Test
    fun nextChapterTitleKeepsAnExistingChapterPrefix() {
        assertEquals("Chapter 8: The Tide Table", ReaderChapterEndFacts.nextChapterTitle(8, "The Tide Table"))
        assertEquals("Chapter 8: The Tide Table", ReaderChapterEndFacts.nextChapterTitle(8, "Chapter 8: The Tide Table"))
        assertEquals("Chapter 8", ReaderChapterEndFacts.nextChapterTitle(8, "  "))
    }

    // iOS `nextChapterTimeNeedsCountsThatLineUpWithTheChapters`
    @Test
    fun nextChapterTimeNeedsCountsThatLineUpWithTheChapters() {
        assertEquals("About 15 min", ReaderChapterEndFacts.nextChapterTime(listOf(1000, 3000, 3000), 3, 2))
        // Counts for a different number of chapters are never guessed from.
        assertNull(ReaderChapterEndFacts.nextChapterTime(listOf(1000, 3000), 3, 2))
        assertNull(ReaderChapterEndFacts.nextChapterTime(emptyList(), 0, 1))
    }

    @Test
    fun chapterWordCountsReadOnlyAWholeIntegerArray() {
        assertEquals(listOf(1000, 3000), ReaderChapterEndFacts.chapterWordCounts("[1000,3000]"))
        assertEquals(emptyList<Int>(), ReaderChapterEndFacts.chapterWordCounts(""))
        assertEquals(emptyList<Int>(), ReaderChapterEndFacts.chapterWordCounts("not json"))
        assertEquals(emptyList<Int>(), ReaderChapterEndFacts.chapterWordCounts("[1000,\"3000\"]"))
        assertEquals(emptyList<Int>(), ReaderChapterEndFacts.chapterWordCounts("{\"a\":1}"))
    }

    // iOS `footerShowsPostedOnlyForAWorkInProgress`
    @Test
    fun footerShowsPostedOnlyForAWorkInProgress() {
        // T-END1: the swipe hint is gone, and an unknown total still shows the posted count.
        assertEquals("Chapter 7 of 20 · 12 posted", ReaderChapterEndFacts.footer(7, 20, 12))
        assertEquals("Chapter 7 of 12", ReaderChapterEndFacts.footer(7, 12, 12))
        assertEquals("Chapter 7", ReaderChapterEndFacts.footer(7, null, 0))
        assertEquals("Chapter 7 · 12 posted", ReaderChapterEndFacts.footer(7, null, 12))
    }

    // iOS `latestChapterLineNeverInventsATime`
    @Test
    fun latestChapterLineNeverInventsATime() {
        assertEquals("Chapter 15 of 30 is the latest", ReaderChapterEndFacts.latestChapterLine(15, 30, ""))
        assertEquals("Chapter 15 is the latest", ReaderChapterEndFacts.latestChapterLine(15, null, ""))
        assertNull(ReaderChapterEndFacts.latestChapterLine(0, 30, "2026-11-03"))
        val dated = ReaderChapterEndFacts.latestChapterLine(15, 30, "2026-11-03")
        assertTrue(dated!!.startsWith("Chapter 15 of 30 is the latest · updated "))
        assertFalse(dated.contains(" ago"))
    }

    // iOS `endNoteIsReadFromAO3EndNotesMarkup`
    @Test
    fun endNoteIsReadFromAO3EndNotesMarkup() {
        val xhtml = """
            <html><body><div class="userstuff"><p>Story text.</p></div>
            <div class="end notes module" id="endnotes"><h3 class="heading">End Notes:</h3>
            <blockquote class="userstuff"><p>Thank you for every comment.</p></blockquote></div></body></html>
        """.trimIndent()
        assertEquals("Thank you for every comment.", ReaderChapterEndFacts.endNote(xhtml))
        assertNull(ReaderChapterEndFacts.endNote("<html><body><p>Story</p></body></html>"))
        assertNull(ReaderChapterEndFacts.endNote(""))
        assertNull(ReaderChapterEndFacts.endNote("<div id=\"endnotes\"><h3>End Notes:</h3></div>"))
    }

    // iOS `caughtUpIsNeverClaimedByACopyThatIsBehindAO3`
    @Test
    fun caughtUpIsNeverClaimedByACopyThatIsBehindAO3() {
        assertTrue(ReaderChapterEndFacts.isCopyBehind(13, 12))
        assertFalse(ReaderChapterEndFacts.isCopyBehind(12, 12))
        // Unknown counts never claim a gap.
        assertFalse(ReaderChapterEndFacts.isCopyBehind(13, 0))
        assertFalse(ReaderChapterEndFacts.isCopyBehind(0, 12))
        assertEquals("End of this copy", ReaderEndOfWorkFacts.heading(isComplete = false, copyBehind = true))
        assertEquals("You're caught up", ReaderEndOfWorkFacts.heading(isComplete = false, copyBehind = false))
        assertEquals("The End", ReaderEndOfWorkFacts.heading(isComplete = true, copyBehind = true))
        assertEquals("New chapters on AO3 · Chapter 13 of 20 is the latest",
            ReaderChapterEndFacts.latestChapterLine(13, 20, "", copyBehind = true))
    }

    // iOS `convertedEndNotesCountOnlyWhenTheyTrailTheText`
    @Test
    fun convertedEndNotesCountOnlyWhenTheyTrailTheText() {
        val trailing = "<html><body><p>Story.</p><aside class=\"author-note\"><p>Thanks all.</p></aside></body></html>"
        assertEquals("Thanks all.", ReaderChapterEndFacts.endNote(trailing))
        assertEquals(true, ReaderChapterEndFacts.endNoteMatch(trailing)?.isConvertedAside)
        val leading = "<html><body><aside class=\"author-note\"><p>Opening note.</p></aside><p>Story.</p></body></html>"
        assertNull(ReaderChapterEndFacts.endNote(leading))
        val alone = "<html><body><aside class=\"author-note\"><p>Only.</p></aside></body></html>"
        assertNull(ReaderChapterEndFacts.endNote(alone))
    }

    // iOS `anOversizedChapterIsNotParsedForANote`
    @Test
    fun anOversizedChapterIsNotParsedForANote() {
        val big = "<div id=\"endnotes\"><p>Note</p></div>" + "x".repeat(ReaderChapterEndFacts.MAX_NOTE_SOURCE_BYTES)
        assertNull(ReaderChapterEndFacts.endNote(big))
    }

    @Test
    fun headingNamesTheStoryChapter() {
        assertEquals("End of Chapter 7", ReaderChapterEndFacts.heading(7))
    }

    // iOS `ReaderBoardCopyTests.endCardCopyAndChapterEndStylesheetMatchBoards` (the copy half)
    @Test
    fun endCardCopyMatchesBoards() {
        assertEquals("Author’s note", ReaderEndCopy.AUTHOR_NOTE_HEADING)
        assertEquals("Give Kudos", ReaderEndCopy.kudosButtonTitle(given = false))
        assertEquals("Kudos Given", ReaderEndCopy.kudosButtonTitle(given = true))
        assertEquals("Bookmark", ReaderEndCopy.bookmarkButtonTitle(isAO3 = true, isBookmarked = false))
        assertEquals("Bookmarked", ReaderEndCopy.bookmarkButtonTitle(isAO3 = true, isBookmarked = true))
        assertEquals("Bookmark Page", ReaderEndCopy.bookmarkButtonTitle(isAO3 = false, isBookmarked = false))
        assertEquals("Bookmarked", ReaderEndCopy.bookmarkButtonTitle(isAO3 = false, isBookmarked = true))
        assertEquals("Bookmark on AO3", ReaderEndCopy.bookmarkAccessibilityLabel(isAO3 = true, isBookmarked = false))
        assertEquals("Edit AO3 bookmark", ReaderEndCopy.bookmarkAccessibilityLabel(isAO3 = true, isBookmarked = true))
        assertEquals("Bookmark this page", ReaderEndCopy.bookmarkAccessibilityLabel(isAO3 = false, isBookmarked = false))
        assertEquals("Remove page bookmark", ReaderEndCopy.bookmarkAccessibilityLabel(isAO3 = false, isBookmarked = true))
    }

    // iOS `ReaderChapterEndViewportTests`: the trigger, from the viewport to a spine index.
    @Test
    fun aTrailingEdgeJustUnderTheEndStillCountsAsTheChapterEnd() {
        // 0.999667 of the resource: what a fractional scroll offset against whole pixels leaves.
        val almost = ReaderViewport.scrolled(spineIndex = 0, offset = 2199.0, extent = 800.0, range = 3000.0)
        assertEquals(0, EndOfWorkActions.endingSpineIndex(almost))
        val exact = ReaderViewport.scrolled(spineIndex = 1, offset = 2200.0, extent = 800.0, range = 3000.0)
        assertEquals(1, EndOfWorkActions.endingSpineIndex(exact))
        // The publication's auto-finish keeps the exact rule.
        assertFalse(EndOfWorkActions.isAtEndOfPublication(almost, spineCount = 1))
        assertTrue(EndOfWorkActions.isAtEndOfPublication(exact!!.copy(spineIndex = 0), spineCount = 1))
    }

    @Test
    fun contentStillBelowTheViewportIsNotTheChapterEnd() {
        val above = ReaderViewport.scrolled(spineIndex = 0, offset = 2170.0, extent = 800.0, range = 3000.0)
        assertNull(EndOfWorkActions.endingSpineIndex(above))
        assertNull(EndOfWorkActions.endingSpineIndex(null))
        assertNull(EndOfWorkActions.endingSpineIndex(ReaderViewport(spineIndex = 2, page = 3, pageCount = 4)))
        assertEquals(2, EndOfWorkActions.endingSpineIndex(ReaderViewport(spineIndex = 2, page = 4, pageCount = 4)))
        // No measured pages yet: never a chapter end.
        assertNull(EndOfWorkActions.endingSpineIndex(ReaderViewport(spineIndex = 2, page = 0, pageCount = 0)))
    }

    @Test
    fun theEndOfTheWorkWinsOverItsLastChapterAndSkipsChapterCards() {
        val last = ReaderViewport(spineIndex = 3, page = 2, pageCount = 2)
        assertEquals(ReaderEndState.Boundary.Publication, ReaderEndState.Boundary.of(last, spineCount = 4, sections = sections))
        val firstChapterEnd = ReaderViewport(spineIndex = 1, page = 5, pageCount = 5)
        assertEquals(
            ReaderEndState.Boundary.Chapter(ReaderChapterEndFacts.ChapterEnd(1, 1, 2, 2)),
            ReaderEndState.Boundary.of(firstChapterEnd, spineCount = 4, sections = sections)
        )
        // The last story chapter's end with back matter after it: no card at all.
        assertNull(ReaderEndState.Boundary.of(ReaderViewport(spineIndex = 2, page = 5, pageCount = 5), 4, sections))
        assertNull(ReaderEndState.Boundary.of(ReaderViewport(spineIndex = 1, page = 4, pageCount = 5), 4, sections))
    }
}
