package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.app.Routes
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.AO3Error
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReaderFanMenuTest {
    private val calls = mutableListOf<String>()

    @Test
    fun bookmarkRequiresALiveReadiumPosition() {
        assertFalse(readerHasBookmarkPosition(null))
        assertFalse(readerHasBookmarkPosition(ReaderProgress(0, 0.0)))
        val noPosition = ReaderLocatorCodec.encodeEnvelope(
            """{"href":"one.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1}}"""
        )
        assertFalse(readerHasBookmarkPosition(ReaderProgress(0, 0.1, noPosition)))
        val positioned = ReaderLocatorCodec.encodeEnvelope(
            """{"href":"one.xhtml","type":"application/xhtml+xml","locations":{"position":1}}"""
        )
        assertTrue(readerHasBookmarkPosition(ReaderProgress(0, 0.0, positioned)))
    }

    @Test
    fun restrictedAndMissingWorkKudosFailuresUseIosWords() {
        assertEquals("AO3 refused the request (HTTP 403). Wait a while before trying again.",
            readerKudosErrorMessage(AO3Error.Forbidden))
        assertEquals("That work or page couldn't be found (it may be restricted).",
            readerKudosErrorMessage(AO3Error.NotFound))
    }

    private fun pills(workId: Long? = 123, chapter: Int? = null, searchable: Boolean = true, percent: Int? = null) =
        readerFanPills(
            percent = percent,
            searchable = searchable,
            ao3WorkId = workId,
            commentsChapter = chapter,
            onContents = { calls += "contents:$it" },
            onFind = { calls += "find" },
            onComments = { id, position -> calls += Routes.comments(id, chapterPosition = position) },
            onSettings = { calls += "settings" }
        )

    @Test
    fun iosPillsKeepTheirOrderAndDispatchTheExistingDestinations() {
        val menu = pills(chapter = 2)
        assertEquals(
            listOf("contents", "bookmarks", "find", "comments", "settings"),
            menu.map { it.id }
        )
        assertEquals(
            listOf("Contents", "Bookmarks & Highlights", "Find in Work", "Comments", "Themes & Settings"),
            menu.map { it.title }
        )
        menu.forEach { it.action() }
        assertEquals(listOf("contents:0", "contents:1", "find", Routes.comments(123, chapterPosition = 2),
            "settings"), calls)
        // Mark finished remains on the existing work page, reached through title-tap.
        assertFalse(menu.any { it.id == "markFinished" })
    }

    @Test
    fun aStaleImportsRebuildPillUsesTheExistingFanAndDispatchesItsAction() {
        var rebuilt = false
        val menu = readerFanPills(
            percent = null, searchable = true, ao3WorkId = null, commentsChapter = null,
            onContents = {}, onFind = {}, onComments = { _, _ -> }, onSettings = {},
            onRebuild = { rebuilt = true }
        )
        assertEquals(listOf("contents", "bookmarks", "find", "rebuild", "settings"), menu.map { it.id })
        val rebuild = menu.single { it.id == "rebuild" }
        assertEquals("Rebuild from Original", rebuild.title)
        rebuild.action()
        assertTrue(rebuilt)
    }

    @Test
    fun anImportWithoutAo3IdentityOmitsCommentsAndKudosButKeepsLocalActions() {
        assertEquals(listOf("contents", "bookmarks", "find", "settings"),
            pills(workId = null).map { it.id })
        assertNull(readerKudosAction(null, given = false, working = false) { calls += "kudos" })
        assertTrue(calls.isEmpty())
    }

    @Test
    fun unavailableSearchIsVisibleAndDisabledAndKnownZeroProgressIsLabelled() {
        val menu = pills(searchable = false, percent = 0)
        assertEquals("Contents · 0%", menu.first().title)
        assertFalse(menu.single { it.id == "find" }.isEnabled)
        assertEquals("Contents · 42%", pills(percent = 42).first().title)
    }

    @Test
    fun commentsUsesAllWithoutAPositionAndNormalizesFrontAndBackMatter() {
        val sections = ReaderSectionBuilder.build(
            listOf(ReaderSectionBuilder.RawTOCEntry("Preface", 0),
                ReaderSectionBuilder.RawTOCEntry("Chapter One", 2),
                ReaderSectionBuilder.RawTOCEntry("Chapter Two", 3),
                ReaderSectionBuilder.RawTOCEntry("Afterword", 4)),
            listOf("preface.xhtml", "summary.xhtml", "one.xhtml", "two.xhtml", "afterword.xhtml")
        )
        assertNull(sections.commentsChapter(null))
        // iOS `ao3StoryChapter`: no sections, or a position out of range, is chapter 1 (A58 #8);
        // only a missing position means every chapter's comments.
        assertEquals(1, emptyList<ReaderSection>().commentsChapter(0))
        assertEquals(listOf(1, 1, 1, 2, 2), sections.indices.map { sections.commentsChapter(it) })
        assertEquals(1, sections.commentsChapter(-1))
        assertEquals(1, sections.commentsChapter(99))
        pills(chapter = sections.commentsChapter(4)).single { it.id == "comments" }.action()
        pills(chapter = null).single { it.id == "comments" }.action()
        assertEquals(listOf(Routes.comments(123, chapterPosition = 2), Routes.comments(123)), calls)
    }

    @Test
    fun kudosIsAvailableForAnAo3WorkAndDisabledOnlyWhileWorkingOrAlreadyGiven() {
        val idle = readerKudosAction(123, given = false, working = false) { calls += "kudos" }!!
        assertTrue(idle.isEnabled)
        assertEquals("Give kudos", idle.accessibilityLabel)
        idle.action()
        assertEquals(listOf("kudos"), calls)
        assertFalse(readerKudosAction(123, given = false, working = true) {}!!.isEnabled)
        val given = readerKudosAction(123, given = true, working = false) {}!!
        assertFalse(given.isEnabled)
        assertTrue(given.isEmphasized)
        assertEquals("Kudos given", given.accessibilityLabel)
        // No login/restricted/finished/selection input: iOS does not gate the menu on them.
    }

    @Test
    fun shareLinkUsesStoredAo3IdentityThenSourceLink() {
        val work = SavedWork(title = "Import", author = "Author")
        assertEquals("https://archiveofourown.org/works/789",
            readerShareUrl(work.copy(ao3WorkID = 789, sourceUrl = "https://archiveofourown.org/works/123")))
        assertEquals("https://archiveofourown.org/works/123",
            readerShareUrl(work.copy(sourceUrl = "https://archiveofourown.org/works/123")))
        assertEquals("https://example.org/story", readerShareUrl(work.copy(sourceUrl = "https://example.org/story")))
        assertNull(readerShareUrl(work))
        assertNull(readerShareUrl(work.copy(sourceUrl = "file:///tmp/original.html")))
    }

    /** iOS `bookmarkAtCurrentPosition`: the same Readium position, nothing nearer or farther (A62 F02). */
    @Test
    fun bookmarkStateIsThePagesOwnPosition() {
        fun at(position: Int) = ReaderLocatorCodec.encodeEnvelope(
            """{"href":"two.xhtml","type":"application/xhtml+xml","locations":{"position":$position}}"""
        )!!
        val marks = listOf(ReadingAnnotation(workID = "work", spineIndex = 2, progression = 0.4, locatorString = at(40)))
        assertFalse(readerIsBookmarked(marks, null))
        assertFalse(readerIsBookmarked(marks, ReaderProgress(2, 0.4)))
        assertTrue(readerIsBookmarked(marks, ReaderProgress(2, 0.9, at(40), totalProgression = 0.9)))
        assertFalse("a page away, though within 2% of the work",
            readerIsBookmarked(marks, ReaderProgress(2, 0.4, at(41), totalProgression = 0.401)))
    }

    /** READ-11 (iOS `bookmarksPillTitle`): the pill counts this work's bookmarks and highlights. */
    @Test
    fun theBookmarksPillCountsTheWorksMarks() {
        fun pills(count: Int, percent: Int?) = readerFanPills(
            percent = percent, searchable = true, ao3WorkId = null, commentsChapter = null,
            onContents = {}, onFind = {}, onComments = { _, _ -> }, onSettings = {}, bookmarkCount = count
        )
        assertEquals("Bookmarks & Highlights · 5", pills(5, 22).single { it.id == "bookmarks" }.title)
        assertEquals("Bookmarks & Highlights", pills(0, null).single { it.id == "bookmarks" }.title)
        assertEquals("Contents · 22%", pills(5, 22).single { it.id == "contents" }.title)
    }
}
