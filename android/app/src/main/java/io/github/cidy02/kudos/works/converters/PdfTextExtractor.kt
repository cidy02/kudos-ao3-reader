package io.github.cidy02.kudos.works.converters

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxConfig
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import java.io.File
import java.io.Writer
import kotlin.math.abs

/**
 * Reads a PDF's text layer with PdfBox-Android (Apache-2.0), in the shape
 * [PDFWorkConverter] consumes: per page, the paragraphs in reading order (each
 * keeping its display-line seams as `\n`, so hyphenated words can be rejoined
 * before reflow) and the raw display lines (for the calibre/FanFicFare label page).
 *
 * This replaces the MuPDF JNI shim (AGPL-3.0, READ-1). MuPDF handed over layout
 * *blocks*; PdfBox hands over positioned glyphs grouped into lines, so the block
 * step — which lines belong to one paragraph — is done here by [paragraphs], from
 * line geometry alone. Reading order comes from sorting glyphs by position, which
 * is what fixes the out-of-order runs behind iOS's PDF defect 5 ("prose silently
 * relocated", docs/PDF_ENGINE_MUPDF.md): runs drawn in any order end up on the
 * line, and in the paragraph, they are printed in.
 */
internal object PdfTextExtractor {

    /** Why a PDF gave no text, mapped to iOS `ImportedDocumentConverter.ConversionError`. */
    enum class Failure { UNREADABLE, PASSWORD_PROTECTED }

    sealed interface Result {
        /** One entry per PDF page (empty pages included, so page indexes line up). */
        data class Text(val paragraphsPerPage: List<List<String>>, val linesPerPage: List<List<String>>) : Result
        data class Failed(val failure: Failure) : Result
    }

    /** One printed line and the geometry the paragraph grouping needs. */
    internal data class Line(
        val text: String,
        val left: Float,
        val right: Float,
        /** Baseline, measured down from the top of the page. */
        val baseline: Float,
        /** Printed font size in page units (glyph height when that reads as zero). */
        val size: Float
    )

    /**
     * Points PdfBox at the app's assets (glyph list, standard-14 metrics, CMaps). Without
     * it PdfBox looks for them on the Java classpath, where an APK doesn't have them, and
     * every import fails as unreadable. Safe to call more than once.
     */
    fun installResources(context: Context) {
        // System fonts only matter for drawing glyphs, never for reading text. Scanning
        // them (PdfBox's default) costs time on the first import and makes results depend
        // on the phone.
        PDFBoxConfig.setFontLoadLevel(PDFBoxConfig.FontLoadLevel.NONE)
        PDFBoxResourceLoader.init(context.applicationContext)
    }

    /**
     * Reads every page. Blocking work: callers dispatch to IO. [scratchDir] lets PdfBox
     * spill a large document's buffers to disk rather than hold them all in memory.
     */
    fun read(bytes: ByteArray, scratchDir: File? = null): Result {
        val memory = if (scratchDir != null) {
            MemoryUsageSetting.setupMixed(MAIN_MEMORY_BYTES).setTempDir(scratchDir)
        } else {
            MemoryUsageSetting.setupMainMemoryOnly()
        }
        val document = try {
            PDDocument.load(bytes, "", null, null, memory)
        } catch (_: InvalidPasswordException) {
            // An owner password alone (print/copy restrictions) opens with the empty
            // user password above; only a PDF that needs a password to *read* lands here.
            return Result.Failed(Failure.PASSWORD_PROTECTED)
        } catch (_: Exception) {
            return Result.Failed(Failure.UNREADABLE)
        } catch (_: StackOverflowError) {
            // A hostile or broken object graph; the import fails, the app does not.
            return Result.Failed(Failure.UNREADABLE)
        } catch (_: OutOfMemoryError) {
            return Result.Failed(Failure.UNREADABLE)
        } catch (_: LinkageError) {
            // A certificate-encrypted PDF reaches Bouncy Castle, which the build leaves out.
            return Result.Failed(Failure.UNREADABLE)
        }
        return document.use { doc ->
            try {
                val pages = LineCollector(doc).collect()
                val ratio = typicalLineSpacing(pages)
                Result.Text(
                    paragraphsPerPage = pages.map { paragraphs(it, ratio) },
                    linesPerPage = pages.map { page -> page.map(Line::text) }
                )
            } catch (_: Exception) {
                Result.Failed(Failure.UNREADABLE)
            } catch (_: StackOverflowError) {
                Result.Failed(Failure.UNREADABLE)
            } catch (_: OutOfMemoryError) {
                Result.Failed(Failure.UNREADABLE)
            } catch (_: LinkageError) {
                Result.Failed(Failure.UNREADABLE)
            }
        }
    }

    // MARK: - Line collection

    /**
     * Captures PDFTextStripper's lines instead of writing text. Glyphs are sorted by
     * position (so the content stream's drawing order doesn't matter), and every glyph
     * sharing a baseline is one line — a quote mark in another font, drawn as its own
     * run, stays on its line (iOS `aLineSplitIntoSeveralRunsStaysOneParagraph`).
     */
    private class LineCollector(private val document: PDDocument) : PDFTextStripper() {
        private val pages = MutableList(document.numberOfPages) { mutableListOf<Line>() }
        private var current: MutableList<Line>? = null
        private val text = StringBuilder()
        private var left = Float.MAX_VALUE
        private var right = -Float.MAX_VALUE
        private var baseline = -Float.MAX_VALUE
        private var size = 0f

        init {
            sortByPosition = true
            // Lines only; the paragraph step is ours.
            lineSeparator = "\n"
            wordSeparator = " "
        }

        fun collect(): List<List<Line>> {
            writeText(document, NullWriter)
            return pages
        }

        override fun startPage(page: PDPage) {
            finishLine()
            // Counted for every page, including ones with no content stream (which get
            // no startPage), so an empty page stays an empty entry and indexes line up.
            current = pages.getOrNull(currentPageNo - 1)
        }

        override fun endPage(page: PDPage) {
            finishLine()
            current = null
        }

        override fun writeString(text: String, textPositions: List<TextPosition>) {
            this.text.append(text)
            for (position in textPositions) {
                val x = position.xDirAdj
                left = minOf(left, x)
                right = maxOf(right, x + position.widthDirAdj)
                baseline = maxOf(baseline, position.yDirAdj)
                // The rendering matrix's vertical scale is the font size as printed, CTM
                // included; `fontSizeInPt` ignores the CTM (calibre and Qt scale with it).
                val printed = position.textMatrix.scalingFactorY
                size = maxOf(size, if (printed > 0f) printed else position.heightDir)
            }
        }

        override fun writeWordSeparator() {
            text.append(' ')
        }

        override fun writeLineSeparator() = finishLine()
        override fun writeParagraphStart() = finishLine()
        override fun writeParagraphEnd() = finishLine()
        override fun writePageStart() = Unit
        override fun writePageEnd() = finishLine()

        private fun finishLine() {
            val line = text.toString()
            if (line.isNotBlank() && left <= right) {
                current?.add(Line(line.trimEnd(), left, right, baseline, size))
            }
            text.setLength(0)
            left = Float.MAX_VALUE
            right = -Float.MAX_VALUE
            baseline = -Float.MAX_VALUE
            size = 0f
        }
    }

    private object NullWriter : Writer() {
        override fun write(cbuf: CharArray, off: Int, len: Int) = Unit
        override fun flush() = Unit
        override fun close() = Unit
    }

    // MARK: - Paragraphs from line geometry

    /**
     * The document's usual baseline-to-baseline distance as a multiple of font size,
     * taken from consecutive lines on every page. A median: prose lines inside a
     * paragraph far outnumber paragraph gaps in any real document.
     */
    internal fun typicalLineSpacing(pages: List<List<Line>>): Float {
        val ratios = pages.flatMap { page ->
            page.zipWithNext().mapNotNull { (a, b) ->
                val size = maxOf(a.size, b.size)
                val ratio = (b.baseline - a.baseline) / size
                ratio.takeIf { size > 0f && it in 0.8f..3.0f }
            }
        }.sorted()
        return if (ratios.isEmpty()) DEFAULT_SPACING else ratios[ratios.size / 2]
    }

    /**
     * Groups one page's lines into paragraphs, the job MuPDF's blocks used to do. A new
     * paragraph starts at:
     * - a vertical gap clearly wider than the document's line spacing (a blank line,
     *   or paragraph spacing),
     * - a change of font size (a heading over body text),
     * - a jump in where the line starts (a centred heading, then prose),
     * - a first-line indent after a line that sat at the margin or stopped short.
     *
     * Lines in one paragraph are joined with `\n`, as MuPDF's blocks were, so
     * [PDFWorkConverter.body] rejoins hyphenated words before it reflows them.
     */
    internal fun paragraphs(lines: List<Line>, spacing: Float = DEFAULT_SPACING): List<String> {
        val kept = lines.filter { it.text.isNotBlank() }
        if (kept.isEmpty()) return emptyList()
        val margin = leftMargin(kept)
        val rightEdge = percentile(kept.map(Line::right), 0.9f)
        val measure = (rightEdge - margin).takeIf { it > 1f } ?: (rightEdge.coerceAtLeast(1f))
        // A paragraph gap is measured against the usual line spacing, but never a looser
        // one than 1.6: a document set entirely in one-line paragraphs with blank lines
        // between (a cover page, the header/footer fixture) would otherwise read its gaps
        // as ordinary spacing and glue everything into one block.
        val leading = spacing.coerceIn(1.0f, MAX_LEADING)

        val result = mutableListOf<String>()
        val current = StringBuilder()
        var previous: Line? = null
        for (line in kept) {
            val prev = previous
            if (prev != null && startsNewParagraph(prev, line, margin, rightEdge, measure, leading)) {
                result += current.toString()
                current.setLength(0)
            }
            if (current.isNotEmpty()) current.append('\n')
            current.append(line.text.trim())
            previous = line
        }
        if (current.isNotEmpty()) result += current.toString()
        return result
    }

    private fun startsNewParagraph(
        prev: Line,
        line: Line,
        margin: Float,
        rightEdge: Float,
        measure: Float,
        leading: Float
    ): Boolean {
        val size = maxOf(prev.size, line.size).takeIf { it > 0f } ?: return true
        val drop = line.baseline - prev.baseline
        // Sorted by position, so a line above its predecessor is another column or a
        // stray: never glue it on.
        if (drop <= 0f) return true
        if (drop > leading * size * GAP_FACTOR) return true
        if (abs(line.size - prev.size) > size * SIZE_CHANGE) return true
        if (abs(line.left - prev.left) > measure * ALIGNMENT_JUMP) return true

        val minIndent = maxOf(size * 0.5f, 3f)
        val lineIndent = line.left - margin
        val prevIndent = prev.left - margin
        val indented = lineIndent >= minIndent && lineIndent <= measure * ALIGNMENT_JUMP
        if (!indented) return false
        // A word broken across the lines belongs to one paragraph whatever the layout.
        if (prev.text.trimEnd().let { it.length >= 2 && it.last() == '-' && it[it.length - 2].isLetter() }) {
            return false
        }
        val prevAtMargin = prevIndent < minIndent / 2
        val prevStoppedShort = prev.right < rightEdge - measure * SHORT_LINE
        return prevAtMargin || prevStoppedShort
    }

    /**
     * Where body lines start: the leftmost position shared by at least two lines (to
     * within a point), or the leftmost line on a page with no such pair.
     */
    private fun leftMargin(lines: List<Line>): Float {
        val starts = lines.map(Line::left).sorted()
        for (index in 0 until starts.size - 1) {
            if (starts[index + 1] - starts[index] <= 1f) return starts[index]
        }
        return starts.first()
    }

    private fun percentile(values: List<Float>, fraction: Float): Float {
        val sorted = values.sorted()
        return sorted[((sorted.size - 1) * fraction).toInt()]
    }

    /** PdfBox keeps this much of a document in memory before spilling to [read]'s scratch dir. */
    private const val MAIN_MEMORY_BYTES = 32L * 1024 * 1024
    private const val DEFAULT_SPACING = 1.2f
    private const val MAX_LEADING = 1.6f
    /** Gap over the usual line spacing that reads as a paragraph break. */
    private const val GAP_FACTOR = 1.4f
    /** Font-size change (fraction of the larger size) that starts a new block. */
    private const val SIZE_CHANGE = 0.15f
    /** Start-position jump, as a fraction of the text width, that starts a new block. */
    private const val ALIGNMENT_JUMP = 0.25f
    /** A line ending this far (fraction of the text width) short of the right edge stopped short. */
    private const val SHORT_LINE = 0.15f
}
