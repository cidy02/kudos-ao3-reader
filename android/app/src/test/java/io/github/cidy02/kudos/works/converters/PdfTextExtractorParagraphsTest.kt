package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.works.converters.PdfTextExtractor.Line
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The paragraph step that MuPDF's blocks used to do (READ-1), on invented line
 * geometry: 12 pt text, 72 pt margins, a 468 pt measure, baselines growing down
 * the page.
 */
class PdfTextExtractorParagraphsTest {

    private fun line(text: String, baseline: Float, left: Float = 72f, right: Float = 540f, size: Float = 12f) =
        Line(text, left, right, baseline, size)

    @Test
    fun `a blank line between lines starts a paragraph and wrapped lines stay together`() {
        // iOS PDFWorkConverterTests.extractsProseAndRejoinsHardWrappedLines: 16 pt lines,
        // an empty line (32 pt) between paragraphs.
        val lines = listOf(
            line("Chapter 1: The Return", 100f, right = 220f),
            line("She opened the door and found the room", 132f),
            line("exactly as she had left it, down to the", 148f),
            line("half-finished cup on the table.", 164f, right = 300f),
            line("Nothing had moved for years.", 196f, right = 260f)
        )
        assertEquals(
            listOf(
                "Chapter 1: The Return",
                "She opened the door and found the room\nexactly as she had left it, down to the\nhalf-finished cup on the table.",
                "Nothing had moved for years."
            ),
            PdfTextExtractor.paragraphs(lines, PdfTextExtractor.typicalLineSpacing(listOf(lines)))
        )
    }

    @Test
    fun `a page of one-line blocks with blank lines between keeps them apart`() {
        // The running-header fixture: every gap is a blank line, so the median spacing is
        // the gap itself. It must not read as ordinary line spacing.
        val lines = listOf(
            line("A Rescued Fic", 100f, right = 160f),
            line("Body text for page 1 of the story.", 132f, right = 280f),
            line("1", 164f, right = 78f)
        )
        assertEquals(
            listOf("A Rescued Fic", "Body text for page 1 of the story.", "1"),
            PdfTextExtractor.paragraphs(lines, PdfTextExtractor.typicalLineSpacing(listOf(lines)))
        )
    }

    @Test
    fun `first-line indents split paragraphs set without spacing`() {
        val lines = listOf(
            line("She walked into the kitchen and put the kettle on, then stood by the", 100f, left = 90f),
            line("window for a long while, watching the rain come down over the hills.", 114f),
            line("\"Tea?\" he asked.", 128f, left = 90f, right = 180f),
            line("\"Please.\"", 142f, left = 90f, right = 140f),
            line("They drank it in silence while the storm rolled on past the house and", 156f, left = 90f),
            line("out over the sea.", 170f, right = 170f)
        )
        assertEquals(
            listOf(
                "She walked into the kitchen and put the kettle on, then stood by the\n" +
                    "window for a long while, watching the rain come down over the hills.",
                "\"Tea?\" he asked.",
                "\"Please.\"",
                "They drank it in silence while the storm rolled on past the house and\nout over the sea."
            ),
            PdfTextExtractor.paragraphs(lines, 14f / 12f)
        )
    }

    @Test
    fun `an indented block quote stays one paragraph`() {
        val lines = listOf(
            line("He read the letter aloud.", 100f, right = 220f),
            line("Dear Maren, the harbour is quiet and the boats are all in for", 128f, left = 108f, right = 504f),
            line("the winter; write when the ice goes out.", 142f, left = 108f, right = 330f)
        )
        assertEquals(
            listOf(
                "He read the letter aloud.",
                "Dear Maren, the harbour is quiet and the boats are all in for\nthe winter; write when the ice goes out."
            ),
            PdfTextExtractor.paragraphs(lines, 14f / 12f)
        )
    }

    @Test
    fun `a larger heading and a centred line start their own blocks without a gap`() {
        val lines = listOf(
            line("Chapter 2", 100f, left = 250f, right = 340f, size = 18f),
            line("The morning came grey and slow over the harbour, and nobody was awake", 118f),
            line("to see it arrive except the gulls.", 132f, right = 260f),
            line("* * *", 146f, left = 290f, right = 320f),
            line("By noon the fog had lifted.", 160f, right = 230f)
        )
        assertEquals(
            listOf(
                "Chapter 2",
                "The morning came grey and slow over the harbour, and nobody was awake\nto see it arrive except the gulls.",
                "* * *",
                "By noon the fog had lifted."
            ),
            PdfTextExtractor.paragraphs(lines, 14f / 12f)
        )
    }

    @Test
    fun `a hyphenated word keeps its lines together even before an indent`() {
        val lines = listOf(
            line("The corridor was unremark-", 100f, right = 230f),
            line("able in every way.", 114f, left = 90f, right = 200f)
        )
        assertEquals(
            listOf("The corridor was unremark-\nable in every way."),
            PdfTextExtractor.paragraphs(lines, 14f / 12f)
        )
    }

    @Test
    fun `blank lines are dropped and an empty page has no paragraphs`() {
        assertEquals(emptyList<String>(), PdfTextExtractor.paragraphs(emptyList()))
        assertEquals(emptyList<String>(), PdfTextExtractor.paragraphs(listOf(line("   ", 100f))))
    }
}
