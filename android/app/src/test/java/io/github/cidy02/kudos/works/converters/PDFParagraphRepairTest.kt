package io.github.cidy02.kudos.works.converters

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The running header/footer and page-number pass of iOS `PDFParagraphRepair`, ported
 * for READ-1. Cases mirror iOS `PDFParagraphRepairTests` and `PDFConversionT579fTests`
 * (named per test). iOS asserts through `repair`, which also rejoins paragraphs split
 * across pages and rewrites separators as `* * *`; those steps come with READ-2, so
 * separators here keep their own spelling. No other expectation differs.
 */
class PDFParagraphRepairTest {

    private fun clean(pages: List<List<String>>) = PDFParagraphRepair.withoutRunningHeadersAndFooters(pages)

    // iOS runningHeaderAtTopOfMostPagesIsRemovedButMidPageOccurrenceSurvives
    @Test
    fun `a running header goes from the page tops but stays mid-page`() {
        val pages = listOf(
            listOf("The Weight of Water", "First page prose.", "1"),
            listOf("The Weight of Water", "Second page prose.", "2"),
            listOf("The Weight of Water", "Intro on page three.", "The Weight of Water", "Still page three.", "3"),
            listOf("The Weight of Water", "Fourth page prose.", "- 4 -"),
            listOf("The Weight of Water", "Fifth page prose.", "5.")
        )
        assertEquals(
            listOf(
                listOf("First page prose."),
                listOf("Second page prose."),
                listOf("Intro on page three.", "The Weight of Water", "Still page three."),
                listOf("Fourth page prose."),
                listOf("Fifth page prose.")
            ),
            clean(pages)
        )
    }

    // iOS runningFooterAbovePageNumberIsRemovedAndSeparatorNeverJoinsProse
    @Test
    fun `a running footer above the page number goes too`() {
        val pages = listOf(
            listOf("She paused", "~~~", "and waited.", "Author Footer", "1"),
            listOf("Second page prose.", "Author Footer", "2"),
            listOf("Third page prose.", "Author Footer", "3"),
            listOf("Fourth page prose.", "Author Footer", "4")
        )
        assertEquals(
            listOf(
                listOf("She paused", "~~~", "and waited."),
                listOf("Second page prose."),
                listOf("Third page prose."),
                listOf("Fourth page prose.")
            ),
            clean(pages)
        )
    }

    // iOS sceneBreakAtPageEdgeOnHalfThePagesSurvivesEverywhere
    @Test
    fun `a scene break on half the page edges survives everywhere`() {
        val pages = listOf(
            listOf("Page one opening.", "* * *"),
            listOf("Page two opening.", "* * *", "Page two closing."),
            listOf("Page three opening.", "* * *"),
            listOf("* * *", "Page four opening."),
            listOf("Page five opening.", "Page five closing."),
            listOf("Page six opening.", "* * *")
        )
        assertEquals(pages, clean(pages))
    }

    // iOS separatorVariantsSurviveHeaderFilterAndNormaliseToAsterisks
    @Test
    fun `separator variants are recognised and survive the header filter`() {
        val variants = listOf("* * *", "~~~", "***", "o0o", "oOo", "xXx", "❦", "-x-x-x-", "✦ ✦ ✦", "⁂", "—", "---")
        for (variant in variants) assertTrue("expected separator: $variant", PDFParagraphRepair.isSeparator(variant))

        val nonSeparators = listOf(
            "000", "- 0 -", "- 12 -", "XX", "Ox", "ox", "O", "O-", "x- x",
            "Xox", "xox", "oxo", "XoX",
            "-", ":-)", "^_^", "o_o", ">_<",
            "“—”", "...", "~Malthazar LOS", "*Chapter 2*: A Queens Gratitude"
        )
        for (text in nonSeparators) assertFalse("unexpected separator: $text", PDFParagraphRepair.isSeparator(text))

        val pages = listOf(
            listOf("Scene one.", "~~~"),
            listOf("Scene two.", "o0o"),
            listOf("Scene three.", "❦"),
            listOf("Scene four.", "-x-x-x-")
        )
        assertEquals(pages, clean(pages))
    }

    // iOS repeatedChapterHeadingKeepsTheFirstCopy
    @Test
    fun `a repeated chapter heading keeps its first copy`() {
        val pages = listOf(
            listOf("Chapter 1", "Once upon a time there was a sword."),
            listOf("Chapter 1", "The road continued past the ridge."),
            listOf("Chapter 1", "Fog sat in the valley below."),
            listOf("Chapter 1", "They did not turn back.")
        )
        assertEquals(
            listOf(
                listOf("Chapter 1", "Once upon a time there was a sword."),
                listOf("The road continued past the ridge."),
                listOf("Fog sat in the valley below."),
                listOf("They did not turn back.")
            ),
            clean(pages)
        )
    }

    // iOS repeatedSentenceAtThePageEdgeIsKept
    @Test
    fun `a sentence repeated at the page edge is a refrain and stays`() {
        val refrain = "And the light remains."
        val pages = listOf(
            listOf("The first stanza ended.", refrain),
            listOf("The second stanza ended.", refrain),
            listOf("The third stanza ended.", refrain),
            listOf("The fourth stanza ended.", refrain)
        )
        assertEquals(pages, clean(pages))
    }

    // iOS midPageYearSurvivesWhileEdgePageNumbersGo
    @Test
    fun `a year mid-page survives while edge page numbers go`() {
        val pages = listOf(
            listOf("The Weight of Water", "1984", "First page prose.", "1"),
            listOf("The Weight of Water", "Second page prose.", "2"),
            listOf("The Weight of Water", "Third page prose.", "3"),
            listOf("The Weight of Water", "Fourth page prose.", "4")
        )
        assertEquals(
            listOf(
                listOf("1984", "First page prose."),
                listOf("Second page prose."),
                listOf("Third page prose."),
                listOf("Fourth page prose.")
            ),
            clean(pages)
        )
    }

    // iOS thousandPagesKeepTheirTextAndTheirPageCount
    @Test
    fun `a thousand pages keep their text and their page count`() {
        val pages = (0 until 1_000).map { listOf("The sentence on page $it keeps going", "until it finishes.") }
        val cleaned = clean(pages)
        assertEquals(1_000, cleaned.size)
        assertEquals(pages, cleaned)
    }

    // iOS singlePageDropsBareEdgePageNumberAndKeepsMidPageNumber
    @Test
    fun `a single page drops an edge page number and keeps a mid-page one`() {
        assertEquals(
            listOf(listOf("The harbor was quiet before dawn.")),
            clean(listOf(listOf("The harbor was quiet before dawn.", "1")))
        )
        assertEquals(
            listOf(listOf("The harbor was quiet before dawn.")),
            clean(listOf(listOf("- 1 -", "The harbor was quiet before dawn.")))
        )
        assertEquals(
            listOf(listOf("Opening line of the story.", "1984", "Closing line of the story.")),
            clean(listOf(listOf("Opening line of the story.", "1984", "Closing line of the story.", "Page 1 of 1")))
        )
    }

    // iOS twoAndThreePageDocumentsDropRepeatedEdgeChromeAndPageNumbers
    @Test
    fun `two and three page documents drop chrome that is on every page`() {
        assertEquals(
            listOf(listOf("Chapter 1: Salt", "Page one prose."), listOf("Page two prose."), listOf("Page three prose.")),
            clean(listOf(
                listOf("The Night Notebook", "Chapter 1: Salt", "Page one prose.", "1"),
                listOf("The Night Notebook", "Page two prose.", "2 / 3"),
                listOf("The Night Notebook", "Page three prose.", "Page 3 of 3")
            ))
        )
        // An edge line on only 2 of 3 pages stays on a 3-page PDF.
        assertEquals(
            listOf(
                listOf("Dear Maren,", "First page prose."),
                listOf("Dear Maren,", "Second page prose."),
                listOf("Yours, Lina", "Third page prose.")
            ),
            clean(listOf(
                listOf("Dear Maren,", "First page prose.", "1"),
                listOf("Dear Maren,", "Second page prose.", "2"),
                listOf("Yours, Lina", "Third page prose.", "3")
            ))
        )
        // On 2 pages an edge line on both goes, while a repeated chapter heading keeps page 1's copy.
        assertEquals(
            listOf(listOf("Chapter 1", "First page prose."), listOf("Second page prose.")),
            clean(listOf(
                listOf("The Night Notebook", "Chapter 1", "First page prose.", "1"),
                listOf("The Night Notebook", "Second page prose.", "2")
            ))
        )
        assertEquals(
            listOf(listOf("Chapter 1", "First page prose."), listOf("Second page prose.")),
            clean(listOf(
                listOf("Chapter 1", "First page prose."),
                listOf("Chapter 1", "Second page prose.")
            ))
        )
    }

    // iOS lineBreakSeparatorNormalizesAndVerseNeverJoinsAcrossPages (the separator half)
    @Test
    fun `Line Break is a separator and survives on every page edge`() {
        assertTrue(PDFParagraphRepair.isSeparator("Line Break"))
        assertTrue(PDFParagraphRepair.isSeparator("  line   break  "))
        assertFalse(PDFParagraphRepair.isSeparator("She added a line break."))
        assertFalse(PDFParagraphRepair.isSeparator("Line Break\nSecond line"))
        val pages = listOf(
            listOf("Scene one ended quietly.", "Line Break"),
            listOf("Scene two began at dusk.", "Line Break"),
            listOf("Scene three ended.", "Line Break"),
            listOf("Scene four.", "Line Break")
        )
        assertEquals(pages, clean(pages))
    }

    // iOS PDFConversionT579fTests.shortCapitalizedMultiSentenceSubtitlesStayHeadings
    @Test
    fun `short capitalised multi-sentence subtitles stay headings`() {
        val notHeadings = listOf(
            "Part one: get in. Part two: get out.",
            "Chapter five: she never came back. Nobody looked.",
            "Chapter 4: She ran from the house. He ran away too."
        )
        for (line in notHeadings) {
            assertFalse("expected prose, not heading: $line", ChapterHeadingRules.isChapterHeading(line))
            assertFalse("expected prose, not heading: $line", PDFParagraphRepair.isExplicitChapterHeading(line))
        }
        val validHeadings = listOf(
            "Chapter 3: Mr. Smith Goes to Town",
            "Part Two — The Return",
            "Chapter 4: Dr. Watson and Mrs. Hudson",
            "Chapter 5: J. R. R. Tolkien",
            "Chapter 6: S.H.I.E.L.D. Protocol",
            "Chapter 7: Pretty please?",
            "Chapter 8: Ten Years Later.",
            "Chapter 9: Mr. Smith Goes to Town With Dr. Watson Again",
            "1. Mr. Darcy's Letter",
            "Chapter 1: \"Stop.\" She didn't.",
            "Chapter 2: Who are you? Tell me.",
            "Chapter 3: Wait! Don't go.",
            "Chapter 4: She ran from the house. He ran too.",
            "Chapter 7: Run. Hide.",
            "1. Get in. Get out."
        )
        for (line in validHeadings) {
            assertTrue("expected valid heading: $line", ChapterHeadingRules.isChapterHeading(line))
            assertTrue("expected valid heading: $line", PDFParagraphRepair.isExplicitChapterHeading(line))
        }
        assertTrue(PDFParagraphRepair.isExplicitChapterHeading("Epilogue: Ten Years Later"))
        assertTrue(PDFParagraphRepair.isExplicitChapterHeading("Epilogue: She left. Nobody followed."))
        assertFalse(ChapterHeadingRules.isChapterHeading("Epilogue: She left. Nobody followed."))
        assertFalse(PDFParagraphRepair.isExplicitChapterHeading("Epilogue: she left. Nobody followed."))
        assertFalse(PDFParagraphRepair.isExplicitChapterHeading("Epilogue: She ran from the house. He ran away too."))
        assertTrue(PDFParagraphRepair.isExplicitChapterHeading("*Chapter 6*: Pretty please?"))
    }
}
