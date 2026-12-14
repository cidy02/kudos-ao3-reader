package io.github.cidy02.kudos.works.converters

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import com.tom_roush.pdfbox.pdmodel.font.PDFont
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.works.WorkImporter
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.zip.ZipInputStream

/**
 * PDF → EPUB through PdfBox-Android (READ-1), against PDFs generated in the test so
 * each case states the document shape it depends on — the approach of iOS
 * `PDFWorkConverterTests` (which draws with CoreGraphics). All prose is invented.
 *
 * Robolectric, because PdfBox reads its glyph list and font metrics from the app's
 * assets and uses `android.graphics` for page geometry.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PDFWorkConverterTest {

    @Before
    fun setUp() {
        PdfTextExtractor.installResources(ApplicationProvider.getApplicationContext())
    }

    // MARK: - Fixture building

    private class Run(
        val text: String,
        val x: Float,
        val y: Float,
        val size: Float = 12f,
        val font: PDFont = PDType1Font.HELVETICA
    )

    /** Draws each run as its own text object, in list order, on US Letter pages. */
    private fun drawPdf(
        pages: List<List<Run>>,
        title: String? = null,
        protection: StandardProtectionPolicy? = null
    ): ByteArray = PDDocument().use { doc ->
        for (runs in pages) {
            val page = PDPage(PDRectangle.LETTER)
            doc.addPage(page)
            if (runs.isEmpty()) continue
            PDPageContentStream(doc, page).use { stream ->
                for (run in runs) {
                    stream.beginText()
                    stream.setFont(run.font, run.size)
                    stream.newLineAtOffset(run.x, run.y)
                    stream.showText(run.text)
                    stream.endText()
                }
            }
        }
        title?.let { doc.documentInformation.title = it }
        protection?.let { doc.protect(it) }
        ByteArrayOutputStream().also { doc.save(it) }.toByteArray()
    }

    /**
     * iOS `makePDF`: one line per entry, 16 pt apart from 72 pt below the top, Helvetica
     * 12; an empty entry is a blank line.
     */
    private fun makePdf(pages: List<List<String>>, title: String? = null): ByteArray =
        drawPdf(
            pages.map { lines ->
                lines.mapIndexedNotNull { index, line ->
                    line.takeIf { it.isNotEmpty() }?.let { Run(it, 72f, 792f - 72f - 16f * index) }
                }
            },
            title
        )

    private fun width(text: String, size: Float = 12f, font: PDFont = PDType1Font.HELVETICA) =
        font.getStringWidth(text) / 1000f * size

    private fun content(epub: ByteArray): String {
        ZipInputStream(ByteArrayInputStream(epub)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                if (entry.name == "OEBPS/content.html") return zip.readBytes().toString(Charsets.UTF_8)
            }
        }
        error("no content document")
    }

    private suspend fun body(pdf: ByteArray, title: String = "Fallback Title"): String {
        val outcome = PDFWorkConverter().convertDocument(title, pdf)
        assertTrue("expected a conversion, got $outcome", outcome is PDFWorkConverter.Outcome.Converted)
        return content((outcome as PDFWorkConverter.Outcome.Converted).epub)
    }

    private fun text(pdf: ByteArray): PdfTextExtractor.Result.Text {
        val read = PdfTextExtractor.read(pdf)
        assertTrue("expected text, got $read", read is PdfTextExtractor.Result.Text)
        return read as PdfTextExtractor.Result.Text
    }

    // MARK: - Text layer (iOS PDFWorkConverterTests)

    @Test
    fun extractsProseAndRejoinsHardWrappedLines() = runTest {
        val html = body(makePdf(listOf(listOf(
            "Chapter 1: The Return",
            "",
            "She opened the door and found the room",
            "exactly as she had left it, down to the",
            "half-finished cup on the table.",
            "",
            "Nothing had moved for years."
        ))))
        assertTrue(html.contains("She opened the door and found the room exactly as she had left it"))
        assertTrue(html.contains("<p>Nothing had moved for years.</p>"))
        // "half-finished" is a real hyphen inside a line, not a break: it stays.
        assertTrue(html.contains("down to the half-finished cup on the table."))
    }

    @Test
    fun dropsRunningHeadersAndPageNumbers() = runTest {
        val pages = (1..6).map { listOf("A Rescued Fic", "", "Body text for page $it of the story.", "", "$it") }
        val html = body(makePdf(pages))
        assertTrue(html.contains("Body text for page 1 of the story."))
        assertFalse(html.contains("<p>A Rescued Fic</p>"))
        assertFalse(html.contains("<p>3</p>"))
    }

    // iOS PDFConversionQualityTests.threePagePDFDropsRunningHeaderAndPageNumbers
    @Test
    fun aThreePagePDFDropsItsRunningHeaderAndPageNumbers() = runTest {
        val pages = (1..3).map { listOf("The Night Notebook", "", "Prose on page $it of three.", "", "$it") }
        val html = body(makePdf(pages))
        assertTrue(html.contains("<p>Prose on page 2 of three.</p>"))
        assertFalse(html.contains("The Night Notebook"))
        assertFalse(html.contains("<p>2</p>"))
    }

    @Test
    fun dehyphenatesWordsBrokenAcrossLines() = runTest {
        assertTrue(body(makePdf(listOf(listOf("The corridor was unremark-", "able in every way."))))
            .contains("unremarkable in every way."))
    }

    @Test
    fun aLineSplitIntoSeveralRunsStaysOneParagraph() = runTest {
        // Runs on one baseline are one line, whatever font change split them.
        val first = "Yes I should be working on \"you're in the army now."
        val html = body(drawPdf(listOf(listOf(
            Run(first, 72f, 720f),
            Run("\" I will finish it. I swear.", 72f + width(first), 720f),
            Run("I'm just not feeling it right now, so enjoy this instead of the other thing.", 72f, 704f),
            Run("Cold.", 72f, 656f)
        ))))
        assertTrue(html.contains("army now.\" I will finish it."))
        assertFalse(html.contains("<p>\" I will finish it. I swear.</p>"))
        // Unlike iOS's PDFKit fallback, the blank-line gap is read here, so "Cold."
        // is its own paragraph.
        assertTrue(html.contains("<p>Cold.</p>"))
    }

    @Test
    fun theTitleIsNotRepeatedAsTheFirstParagraph() = runTest {
        val html = body(
            makePdf(listOf(listOf("Traveling Sword", "", "The story itself starts here and runs on.")), "Traveling Sword"),
            title = "Traveling Sword"
        )
        assertFalse(html.contains("<p>Traveling Sword</p>"))
        assertTrue(html.contains("The story itself starts here"))
    }

    /**
     * iOS docs/PDF_ENGINE_MUPDF.md defect 5, "prose silently relocated", as a golden:
     * the content stream draws the page's runs out of reading order — the second
     * paragraph first, and the two runs of one line right to left. The text must come
     * out in printed order, with the clause on its own line and the paragraph boundary
     * where the page puts it. Text invented in the shape of the owner's page 14.
     */
    @Test
    fun runsDrawnOutOfOrderStayInTheirPrintedParagraphs() = runTest {
        val a1 = "\"Ye been takin' good care of it.\" He commented Anna nodded though it wasn't"
        val a2 = "a question. He gave a curt nod. \"Good, ya"
        val a2Rest = " know the nice thing about weapons is...\""
        val b1 = "\"They never betray you.\" She finished with him. He laughed again and Anna grinned."
        val pdf = drawPdf(listOf(listOf(
            Run(b1, 72f, 652f),
            Run(a2Rest, 72f + width(a2), 684f),
            Run(a1, 72f, 700f),
            Run(a2, 72f, 684f)
        )))
        assertEquals(
            listOf(listOf("$a1\n$a2$a2Rest", b1)),
            text(pdf).paragraphsPerPage
        )
        val html = body(pdf)
        assertTrue(html.contains(
            "<p>\"Ye been takin' good care of it.\" He commented Anna nodded though it wasn't a question. " +
                "He gave a curt nod. \"Good, ya know the nice thing about weapons is...\"</p>"
        ))
        assertTrue(html.contains("<p>$b1</p>"))
    }

    @Test
    fun curlyQuotesAndAccentsSurvive() = runTest {
        val line = "“Café,” she said. It’s naïve — isn’t it?"
        assertTrue(body(drawPdf(listOf(listOf(Run(line, 72f, 700f))))).contains("<p>$line</p>"))
    }

    @Test
    fun anEmptyPageKeepsItsPlaceInThePageList() {
        val read = text(drawPdf(listOf(
            listOf(Run("First page.", 72f, 700f)),
            emptyList(),
            listOf(Run("Third page.", 72f, 700f))
        )))
        assertEquals(listOf(listOf("First page."), emptyList(), listOf("Third page.")), read.paragraphsPerPage)
    }

    // MARK: - calibre / FanFicFare label page

    @Test
    fun aCalibreMetadataPageIsReadLineByLine() = runTest {
        // iOS aCalibreMetadataPageFillsInRatingStatusAndFandom: the label rows must reach
        // the parser as lines, or `Storylink:` reads as part of `Story:`'s value.
        val pdf = makePdf(listOf(
            listOf(
                "A Rescued Fic",
                "Story: A Rescued Fic",
                "Storylink: https://www.fanfiction.net/s/12345/1/",
                "Category: Frozen",
                "Genre: Romance/Fantasy",
                "Rating: M",
                "Status: Complete",
                "Words: 112438",
                "Content: Chapter 1 to 31 of 31 chapters",
                "Summary: The only copy left."
            ),
            listOf("Chapter 1: Start", "", "The story itself begins here and runs on for a while.")
        ))
        val outcome = PDFWorkConverter().convertDocument("Fallback", pdf) as PDFWorkConverter.Outcome.Converted
        assertEquals(outcome.metadataLines, PDFWorkConverter().metadataLines(pdf))
        val meta = CalibreMetadata.parse(outcome.metadataLines)
        assertNotNull(meta)
        assertEquals("A Rescued Fic", meta!!.title)
        assertEquals("https://www.fanfiction.net/s/12345/1/", meta.sourceUrl)
        assertEquals(listOf("Frozen"), meta.fandoms)
        assertEquals("M", meta.rating)
        assertEquals(true, meta.isComplete)
        assertEquals("The only copy left.", meta.summary)
    }

    // MARK: - Failure paths

    @Test
    fun anUnopenablePDFFailsAsUnreadable() = runTest {
        // iOS anUnopenablePDFFailsWithItsOwnMessage, plus the old Android refusals: PDF-like
        // bytes whose "text" is a bare literal, document metadata or a fake stream must
        // never be imported as guessed prose.
        val inputs = listOf(
            "%PDF-1.7\nnot actually a pdf".toByteArray(),
            "%PDF-1.4\nBT (Hello there, reader.) Tj ET".toByteArray(Charsets.ISO_8859_1),
            "%PDF-1.4\n<< /Title (Not document prose) /Author (Metadata only) >>".toByteArray(),
            "%PDF-1.4\n<< /Filter /FlateDecode >> stream (x\u009cË) endstream".toByteArray(Charsets.ISO_8859_1)
        )
        for (bytes in inputs) {
            val outcome = PDFWorkConverter().convertDocument("Broken", bytes)
            assertTrue("expected a refusal, got $outcome", outcome is PDFWorkConverter.Outcome.Failed)
            assertNull(PDFWorkConverter().convert("Broken", bytes))
        }
        assertEquals(
            PDFWorkConverter.Outcome.Failed(PDFWorkConverter.Failure.UNREADABLE),
            PDFWorkConverter().convertDocument("Broken", inputs[0])
        )
    }

    @Test
    fun aPasswordProtectedPDFSaysSoAndAnOwnerPasswordAloneStillReads() = runTest {
        val locked = drawPdf(
            listOf(listOf(Run("Secret prose.", 72f, 700f))),
            protection = StandardProtectionPolicy("owner-secret", "reader-secret", AccessPermission())
        )
        assertEquals(
            PDFWorkConverter.Outcome.Failed(PDFWorkConverter.Failure.PASSWORD_PROTECTED),
            PDFWorkConverter().convertDocument("Locked", locked)
        )
        val restricted = drawPdf(
            listOf(listOf(Run("Restricted but readable prose.", 72f, 700f))),
            protection = StandardProtectionPolicy("owner-secret", "", AccessPermission())
        )
        assertTrue(body(restricted).contains("<p>Restricted but readable prose.</p>"))
    }

    @Test
    fun aPDFWithNoTextLayerIsRefusedAsHavingNoText() = runTest {
        // iOS aPDFWithNoTextLayerTakesTheOCRPathAndFailsHonestlyWhenThereIsNothingToRead:
        // a grey rectangle stands in for a scan. Android has no OCR yet, so it stops here.
        val pdf = PDDocument().use { doc ->
            val page = PDPage(PDRectangle(300f, 200f))
            doc.addPage(page)
            PDPageContentStream(doc, page).use { stream ->
                stream.setNonStrokingColor(0.5f)
                stream.addRect(20f, 20f, 260f, 160f)
                stream.fill()
            }
            ByteArrayOutputStream().also { doc.save(it) }.toByteArray()
        }
        assertEquals(
            PDFWorkConverter.Outcome.Failed(PDFWorkConverter.Failure.NO_TEXT),
            PDFWorkConverter().convertDocument("Scan", pdf)
        )
    }

    @Test
    fun failureMessagesNamePDFAndSayWhatToDo() {
        // iOS failureMessagesNamePDFAndSayWhatToDo, with iOS's copy for the two cases
        // Android can tell apart.
        fun message(failure: PDFWorkConverter.Failure) =
            WorkImporter.pdfFailureMessage(PDFWorkConverter.Outcome.Failed(failure)).orEmpty()
        assertEquals(
            "This PDF couldn't be opened. It may be corrupt or incomplete.",
            message(PDFWorkConverter.Failure.UNREADABLE)
        )
        assertEquals(
            "This PDF is password-protected. Remove the password and import it again.",
            message(PDFWorkConverter.Failure.PASSWORD_PROTECTED)
        )
        assertTrue(message(PDFWorkConverter.Failure.NO_TEXT).lowercase().contains("scan"))
        assertEquals(WorkImporter.unsupportedMessage(ImportedFileFormat.PDF), message(PDFWorkConverter.Failure.NO_TEXT))
        assertNull(WorkImporter.pdfFailureMessage(null))
    }
}
