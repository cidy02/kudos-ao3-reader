package io.github.cidy02.kudos.works.converters

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * PDF → EPUB.
 *
 * Text comes from [PdfTextExtractor] (PdfBox-Android, Apache-2.0), which replaced
 * the MuPDF shim (AGPL-3.0) in READ-1. It hands over paragraphs per page in reading
 * order, built from line geometry rather than from the text API's run order — the
 * lesson of iOS's docs/PDF_ENGINE_MUPDF.md, whose worst defect was prose silently
 * relocated into the wrong paragraph.
 *
 * A PDF with no text layer is refused honestly: OCR for scans is not yet available
 * on Android (READ-2).
 *
 * [AuthorNoteDetector] marks author's notes the same way as plain-text import
 * (iOS's PDF path uses the same detector via `HTMLWorkSanitizer.paragraphs`).
 *
 * [scratchDir] is where PdfBox may spill a large document's buffers.
 */
class PDFWorkConverter(private val scratchDir: File? = null) {

    /** Why a PDF didn't convert; `WorkImporter` turns each into iOS's message. */
    enum class Failure { UNREADABLE, PASSWORD_PROTECTED, NO_TEXT }

    sealed interface Outcome {
        /** [metadataLines] are the first page's raw display lines (see [metadataLines]). */
        class Converted(val epub: ByteArray, val metadataLines: List<String>) : Outcome
        data class Failed(val failure: Failure) : Outcome
    }

    // PdfBox's parse and text walk are blocking — real PDFs run to the hundreds of
    // pages, and every caller reaches this through a suspend function, so dispatching
    // here once covers all of them.
    suspend fun convertDocument(title: String, bytes: ByteArray): Outcome = withContext(Dispatchers.IO) {
        when (val read = PdfTextExtractor.read(bytes, scratchDir)) {
            is PdfTextExtractor.Result.Failed -> Outcome.Failed(
                when (read.failure) {
                    PdfTextExtractor.Failure.PASSWORD_PROTECTED -> Failure.PASSWORD_PROTECTED
                    PdfTextExtractor.Failure.UNREADABLE -> Failure.UNREADABLE
                }
            )
            is PdfTextExtractor.Result.Text -> {
                val body = body(title, read.paragraphsPerPage)
                if (body.isBlank()) {
                    Outcome.Failed(Failure.NO_TEXT)
                } else {
                    Outcome.Converted(
                        EpubBuilder.buildEpub(title, body),
                        read.linesPerPage.firstOrNull().orEmpty()
                    )
                }
            }
        }
    }

    /** The EPUB, or null when the PDF can't be read or has no text. */
    suspend fun convert(title: String, bytes: ByteArray): ByteArray? =
        (convertDocument(title, bytes) as? Outcome.Converted)?.epub

    /**
     * iOS `withoutRunningHeadersAndFooters` / `withoutEchoedTitle` / line reflow.
     *
     * [pages] holds each page's paragraphs, each keeping its display-line seams as
     * `\n`: a word hyphenated across a seam is rejoined, then the lines are reflowed
     * into one.
     */
    internal fun body(title: String, pages: List<List<String>>): String {
        val normalized = pages.map { page -> page.map { block ->
            block.replace(Regex("([\\p{L}])-\\s*\\n\\s*(?=[\\p{L}])"), "$1")
                .replace(Regex("[ \\t]*\\n[ \\t]*"), " ").trim()
        }.filter { it.isNotEmpty() } }
        val paragraphs = PDFParagraphRepair.withoutRunningHeadersAndFooters(normalized)
            .flatten()
            .toMutableList()
        if (paragraphs.firstOrNull() == title) paragraphs.removeAt(0)
        return paragraphsWithAuthorNotes(paragraphs)
    }

    /**
     * The first page's text as *lines*, for the calibre/FanFicFare label block.
     *
     * Deliberately not paragraphs: assembling a paragraph joins its lines, which
     * merges `Label: value` rows into one blob and makes the parser read
     * `Storylink:` as part of `Story:`'s value.
     */
    suspend fun metadataLines(bytes: ByteArray): List<String> = withContext(Dispatchers.IO) {
        (PdfTextExtractor.read(bytes, scratchDir) as? PdfTextExtractor.Result.Text)
            ?.linesPerPage?.firstOrNull().orEmpty()
    }
}
