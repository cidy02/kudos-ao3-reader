package io.github.cidy02.kudos.reader.readium

import io.github.cidy02.kudos.reader.ReaderChapterEndFacts
import io.github.cidy02.kudos.reader.ReaderSection
import io.github.cidy02.kudos.reader.ReaderSectionKind
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-18: which chapters the opener serves with their end note hidden, and how their bytes come
 * back (iOS `ReadiumPublicationLoader.chapterEndResourceKeys` and the loader's `mapAsString`;
 * iOS `trailingEndNoteIsHiddenOnTheServedChapterOnlyWhileTheCardIsOn`,
 * `lastStoryChapterKeepsItsEndNoteOnThePage`).
 */
class ReaderEndNoteServingTest {
    private val sections = listOf(
        ReaderSection("preface.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null),
        ReaderSection("one.xhtml", "One", ReaderSectionKind.CHAPTER, 1, 1),
        ReaderSection("map.xhtml", "Map", ReaderSectionKind.OTHER, 2, null),
        ReaderSection("two.xhtml", "Two", ReaderSectionKind.CHAPTER, 3, 2),
        ReaderSection("after.xhtml", "Afterword", ReaderSectionKind.AFTERWORD, 4, null)
    )

    @Test fun onlyAStoryChapterWithAnotherAfterItHidesItsNote() {
        // Fix round 1: the unlisted map page is chapter one's last item, so it is the one whose
        // trailing note the card shows and the page hides (a split chapter's note is in its last part).
        assertEquals(setOf(2), ReaderEndNoteServing.hiddenNoteSpineIndices(sections, List(5) { true }))
        // A chapter item that is not HTML is never rewritten.
        assertEquals(emptySet<Int>(), ReaderEndNoteServing.hiddenNoteSpineIndices(sections, listOf(true, true, false, true, true)))
    }

    @Test fun servedBytesHideTheNoteAndLeaveOtherBytesAlone() {
        val chapter = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title></head><body>
            <p>Prose — with a dash.</p>
            <div id="endnotes1"><blockquote class="userstuff"><p>Closing note.</p></blockquote></div>
            </body></html>
        """.trimIndent()
        val served = String(ReaderEndNoteServing.servedBytes(chapter.toByteArray()), Charsets.UTF_8)
        assertTrue(served.contains(ReaderChapterEndFacts.AO3_END_NOTE_HIDE_RULE))
        assertTrue(served.contains("Prose — with a dash."))
        assertTrue(served.contains("Closing note."))

        val plain = "<html><body><p>No note here.</p></body></html>".toByteArray()
        assertSame(plain, ReaderEndNoteServing.servedBytes(plain))
        // Not UTF-8: left as it is rather than re-encoded.
        val latin1 = "<html><body><p>Caf\u00e9</p><div id=\"endnotes\"><p>N</p></div></body></html>".toByteArray(Charsets.ISO_8859_1)
        assertArrayEquals(latin1, ReaderEndNoteServing.servedBytes(latin1))
    }
}
