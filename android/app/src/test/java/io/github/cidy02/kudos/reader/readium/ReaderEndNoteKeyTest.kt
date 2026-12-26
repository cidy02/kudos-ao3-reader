package io.github.cidy02.kudos.reader.readium

import io.github.cidy02.kudos.reader.ReaderChapterEndFacts
import io.github.cidy02.kudos.reader.ReaderSection
import io.github.cidy02.kudos.reader.ReaderSectionKind
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.readium.r2.shared.publication.Href
import org.readium.r2.shared.publication.Link
import org.readium.r2.shared.util.Url
import org.readium.r2.shared.util.mediatype.MediaType
import org.readium.r2.shared.util.resource.InMemoryResource
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * READ-18 fix round 1 (review P3-5): the opener's match between the container's entries and the
 * reading order (iOS `chapterEndResourceKeys` and `normalizedResourceKey`), and the transform it
 * installs, so a key that never matches cannot pass unnoticed.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReaderEndNoteKeyTest {
    private fun link(href: String) = Link(href = Href(href)!!, mediaType = MediaType.XHTML)

    private val readingOrder = listOf(
        link("OEBPS/Text/preface.xhtml"),
        link("OEBPS/Text/Part%20One/chapter.xhtml"),
        link("OEBPS/Text/Part%20Two/chapter.xhtml")
    )
    private val sections = listOf(
        ReaderSection("preface.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null),
        ReaderSection("chapter.xhtml", "One", ReaderSectionKind.CHAPTER, 1, 1),
        ReaderSection("chapter.xhtml", "Two", ReaderSectionKind.CHAPTER, 2, 2)
    )
    private val chapter = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title></head><body>
        <p>Prose.</p>
        <div id="endnotes1"><blockquote class="userstuff"><p>Closing note.</p></blockquote></div>
        </body></html>
    """.trimIndent().toByteArray()

    @Test fun theKeyIsTheWholeNormalizedPathHoweverItIsSpelled() {
        val keys = ReaderEndNoteServing.hiddenNoteKeys(sections, readingOrder)
        assertEquals(setOf("OEBPS/Text/Part One/chapter.xhtml"), keys)
        for (spelling in listOf(
            Url("OEBPS/Text/Part%20One/chapter.xhtml")!!,
            Url.fromDecodedPath("OEBPS/Text/Part One/chapter.xhtml")!!,
            Url("OEBPS/Text/Part%20One/chapter.xhtml#endnotes1")!!,
            Url("OEBPS/Text/Part%20One/chapter.xhtml?x=1")!!,
            Url("/OEBPS/Text/Part%20One/chapter.xhtml")!!,
            Url("OEBPS/Text/../Text/Part%20One/chapter.xhtml")!!
        )) {
            assertTrue(spelling.toString(), ReaderEndNoteServing.resourceKey(spelling) in keys)
        }
        // The last chapter has the same file name in another folder: it is not matched.
        assertFalse(ReaderEndNoteServing.resourceKey(Url("OEBPS/Text/Part%20Two/chapter.xhtml")!!) in keys)
    }

    @Test fun theTransformHidesTheNoteOnlyInAKeyedChapter() = runBlocking {
        val transform = ReaderEndNoteServing.transformer(ReaderEndNoteServing.hiddenNoteKeys(sections, readingOrder))
        val keyed = transform(Url("OEBPS/Text/Part%20One/chapter.xhtml")!!, InMemoryResource(chapter))
        val served = String(keyed.read().getOrNull()!!, Charsets.UTF_8)
        assertTrue(served.contains(ReaderChapterEndFacts.AO3_END_NOTE_HIDE_RULE))
        assertTrue(served.contains("Closing note."))

        val last = InMemoryResource(chapter)
        assertSame(last, transform(Url("OEBPS/Text/Part%20Two/chapter.xhtml")!!, last))
    }
}
