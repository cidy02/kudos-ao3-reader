package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.writing.docx.DocxReader
import io.github.cidy02.kudos.writing.docx.DocxReadingError
import io.github.cidy02.kudos.writing.store.WritingText
import org.xml.sax.Attributes
import org.xml.sax.helpers.DefaultHandler

/**
 * iOS `StudioDocxImport` (`Studio/StudioFilesDocxImport.swift`): a `.docx` becomes the same plain AO3 HTML a pasted
 * document does: `<p>`, `<h1>`–`<h6>`, `<em>`, `<strong>`, `<u>`, `<s>`, `<a>` and `<br>`. The document as it reads
 * now: tracked deletions are dropped, tracked insertions kept, comments never read.
 *
 * The zip, the size limits and the errors are [DocxReader]'s. As on iOS, formatting comes from direct run properties
 * only (not character or paragraph styles), and lists import as plain paragraphs.
 */
object StudioDocxImport {
    data class Converted(val title: String, val bodyHTML: String)

    fun convertToHTML(docxData: ByteArray, fallbackTitle: String): Converted {
        if (docxData.size > DocxReader.MAX_FILE_BYTES) throw DocxReadingError.FileTooLarge(DocxReader.MAX_FILE_BYTES)
        return DocxReader.withArchive(docxData) { archive ->
            val documentXML = archive.entryData("word/document.xml") ?: throw DocxReadingError.MissingDocumentXml
            val linkTargets = archive.entryData("word/_rels/document.xml.rels")?.let { rels ->
                RelationshipsHandler().also { DocxReader.parse(rels, it) }.targets
            }.orEmpty()
            val body = BodyHandler(linkTargets)
            DocxReader.parse(documentXML, body)

            val first = body.blocks.firstOrNull() ?: throw StudioDocumentImportError.EmptyDocument
            // Same rule as Markdown: a leading level-1 heading names the document.
            val headingTitle = if (first.headingLevel == 1) WritingText.trimWhitespaceAndNewlines(first.plainText) else ""
            val trimmedFallback = WritingText.trimWhitespaceAndNewlines(fallbackTitle)
            val title = headingTitle.ifEmpty { trimmedFallback.ifEmpty { "Untitled" } }
            Converted(title, body.blocks.joinToString("\n") { it.html })
        }
    }

    // region XML handlers

    /** `word/_rels/document.xml.rels`: relationship id → external link target. */
    private class RelationshipsHandler : DefaultHandler() {
        val targets = HashMap<String, String>()

        override fun startElement(uri: String?, localName: String?, qName: String?, attributes: Attributes) {
            if (DocxReader.localName(localName, qName) != "Relationship") return
            if (DocxReader.exactAttribute("TargetMode", attributes) != "External") return
            val id = DocxReader.exactAttribute("Id", attributes) ?: return
            val target = DocxReader.exactAttribute("Target", attributes) ?: return
            targets[id] = target
        }
    }

    private class Block(val html: String, val headingLevel: Int?, val plainText: String)

    private data class Format(
        val bold: Boolean = false,
        val italic: Boolean = false,
        val underline: Boolean = false,
        val strike: Boolean = false,
        val href: String? = null,
    )

    private sealed interface Piece {
        class Text(val text: StringBuilder, val format: Format) : Piece
        data object LineBreak : Piece
    }

    /** `word/document.xml`: one block per non-empty paragraph. */
    private class BodyHandler(private val linkTargets: Map<String, String>) : DefaultHandler() {
        val blocks = mutableListOf<Block>()

        private var skipDepth = 0
        private var inParagraph = false
        private var inParagraphProperties = false
        private var inRun = false
        private var inRunProperties = false
        private var headingLevel: Int? = null
        private var pieces = mutableListOf<Piece>()
        private var runFormat = Format()
        private var linkHref: String? = null
        /** Href from a `HYPERLINK` field (`w:fldSimple` or a complex field). `w:hyperlink` wins. */
        private var fieldHref: String? = null
        private var savedFieldHref: String? = null
        private var simpleField = false
        private var complexFieldDepth = 0
        /** Non-null between `fldCharType="begin"` and `"separate"`: instruction text only. */
        private var fieldInstruction: StringBuilder? = null
        private var instructionBuffer: StringBuilder? = null
        /** Set when `w:pPr` holds an empty `w:del` / `w:moveFrom`: the paragraph mark is gone. */
        private var paragraphMarkDeleted = false
        /** Pieces of a paragraph whose mark was deleted, waiting to join the next one. */
        private var carried: Pair<List<Piece>, Int?>? = null
        private var textBuffer: StringBuilder? = null

        override fun startElement(uri: String?, localName: String?, qName: String?, attributes: Attributes) {
            if (skipDepth > 0) {
                skipDepth += 1
                return
            }
            val name = DocxReader.localName(localName, qName)
            if (name in SKIPPED) {
                // Content deletions are skipped whole. An empty `w:del` / `w:moveFrom` inside `w:pPr` is the
                // paragraph mark itself: the next paragraph joins this one.
                if (inParagraphProperties && !inRun && (name == "del" || name == "moveFrom")) paragraphMarkDeleted = true
                skipDepth = 1
                return
            }
            when (name) {
                "p" -> {
                    inParagraph = true
                    headingLevel = null
                    paragraphMarkDeleted = false
                    pieces = mutableListOf()
                }
                "pPr" -> inParagraphProperties = inParagraph
                "pStyle" -> if (inParagraphProperties) {
                    DocxReader.attribute("val", attributes)?.let(::headingLevelForStyle)?.let { headingLevel = it }
                }
                // 0 is heading 1. 9 is body text. A real heading style already won.
                "outlineLvl" -> if (inParagraphProperties && headingLevel == null) {
                    val level = DocxReader.attribute("val", attributes)?.toIntOrNull()
                    if (level != null && level in 0..8) headingLevel = minOf(level + 1, 6)
                }
                "tbl" -> flushCarried()
                "hyperlink" -> linkHref = DocxReader.attribute("id", attributes)?.let { linkTargets[it] }?.let(::safeURL)
                "fldSimple" -> if (!simpleField) {
                    savedFieldHref = fieldHref
                    simpleField = true
                    fieldHref = hyperlinkURL(DocxReader.attribute("instr", attributes).orEmpty())
                }
                "fldChar" -> when (DocxReader.attribute("fldCharType", attributes)) {
                    "begin" -> {
                        complexFieldDepth += 1
                        if (complexFieldDepth == 1) {
                            fieldInstruction = StringBuilder()
                            fieldHref = null
                        }
                    }
                    "separate" -> if (complexFieldDepth == 1) {
                        fieldHref = fieldInstruction?.toString()?.let(::hyperlinkURL)
                        fieldInstruction = null
                        if (inRun) runFormat = runFormat.copy(href = linkHref ?: fieldHref)
                    }
                    "end" -> {
                        if (complexFieldDepth == 1) {
                            fieldInstruction = null
                            fieldHref = null
                        }
                        complexFieldDepth = maxOf(0, complexFieldDepth - 1)
                    }
                }
                "r" -> if (inParagraph) {
                    inRun = true
                    runFormat = Format(href = linkHref ?: fieldHref)
                }
                "rPr" -> inRunProperties = inRun
                "b" -> if (inRunProperties) runFormat = runFormat.copy(bold = isOn(attributes))
                "i" -> if (inRunProperties) runFormat = runFormat.copy(italic = isOn(attributes))
                "u" -> if (inRunProperties) runFormat = runFormat.copy(underline = isOn(attributes))
                "strike", "dstrike" -> if (inRunProperties) runFormat = runFormat.copy(strike = isOn(attributes))
                "t" -> if (inRun) textBuffer = StringBuilder()
                "instrText" -> if (fieldInstruction != null) instructionBuffer = StringBuilder()
                "br", "cr" -> if (inRun) {
                    val breakType = DocxReader.attribute("type", attributes)?.lowercase()
                    if (breakType == "page" || breakType == "column") {
                        // Not a chapter line break. A space stops the two sides gluing; trim still drops a break
                        // parked at the paragraph's edge.
                        appendText(" ")
                    } else {
                        pieces += Piece.LineBreak
                    }
                }
                "tab" -> if (inRun) appendText(" ")
                "noBreakHyphen" -> if (inRun) appendText("-")
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            if (skipDepth != 0) return
            textBuffer?.append(ch, start, length)
            instructionBuffer?.append(ch, start, length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String?) {
            if (skipDepth > 0) {
                skipDepth -= 1
                return
            }
            when (DocxReader.localName(localName, qName)) {
                "t" -> {
                    textBuffer?.let { appendText(it.toString()) }
                    textBuffer = null
                }
                "instrText" -> instructionBuffer?.let { chunk ->
                    fieldInstruction?.append(chunk)
                    instructionBuffer = null
                }
                "rPr" -> inRunProperties = false
                "r" -> {
                    inRun = false
                    inRunProperties = false
                }
                "pPr" -> inParagraphProperties = false
                "hyperlink" -> linkHref = null
                "fldSimple" -> if (simpleField) {
                    simpleField = false
                    fieldHref = savedFieldHref
                    savedFieldHref = null
                }
                "tc", "tr", "tbl" -> flushCarried()
                "p" -> finishParagraph()
            }
        }

        override fun endDocument() = flushCarried()

        private fun appendText(text: String) {
            if (!inParagraph || text.isEmpty()) return
            // Word splits one styled phrase into many runs; merge them back into one element.
            val last = pieces.lastOrNull()
            if (last is Piece.Text && last.format == runFormat) {
                last.text.append(text)
                return
            }
            pieces += Piece.Text(StringBuilder(text), runFormat)
        }

        private fun finishParagraph() {
            val markDeleted = paragraphMarkDeleted
            val currentPieces = pieces
            val currentHeading = headingLevel
            val wasInParagraph = inParagraph
            inParagraph = false
            inParagraphProperties = false
            inRun = false
            inRunProperties = false
            paragraphMarkDeleted = false
            textBuffer = null
            pieces = mutableListOf()
            if (!wasInParagraph) return

            val previous = carried
            carried = null
            var combined: List<Piece> = currentPieces
            var heading = currentHeading
            if (previous != null) {
                combined = previous.first + currentPieces
                // The deleted mark belonged to the first paragraph, so its style wins.
                heading = previous.second
            }
            if (markDeleted) {
                carried = combined to heading
                return
            }
            emit(combined, heading)
        }

        /** A table, cell or row is a hard boundary: a deleted paragraph mark must not pull the next cell in. */
        private fun flushCarried() {
            val pending = carried ?: return
            carried = null
            emit(pending.first, pending.second)
        }

        private fun emit(source: List<Piece>, heading: Int?) {
            val trimmed = source.map { piece ->
                if (piece is Piece.Text) Piece.Text(StringBuilder(piece.text), piece.format) else piece
            }.toMutableList()
            (trimmed.firstOrNull() as? Piece.Text)?.let { first ->
                val text = first.text.toString().dropWhile { it.isWhitespace() }
                trimmed[0] = Piece.Text(StringBuilder(text), first.format)
            }
            (trimmed.lastOrNull() as? Piece.Text)?.let { last ->
                val text = last.text.toString().dropLastWhile { it.isWhitespace() }
                trimmed[trimmed.size - 1] = Piece.Text(StringBuilder(text), last.format)
            }
            val kept = trimmed.filter { it !is Piece.Text || it.text.isNotEmpty() }
            val plainText = kept.joinToString("") { piece ->
                when (piece) {
                    is Piece.Text -> piece.text.toString()
                    Piece.LineBreak -> " "
                }
            }
            // Word's empty paragraphs are spacing, not content.
            if (WritingText.trimWhitespaceAndNewlines(plainText).isEmpty()) return

            val inner = kept.joinToString("") { piece ->
                when (piece) {
                    Piece.LineBreak -> "<br>"
                    is Piece.Text -> markup(piece.text.toString(), piece.format)
                }
            }
            val tag = heading?.let { "h$it" } ?: "p"
            blocks += Block("<$tag>$inner</$tag>", heading, plainText)
        }

        /** `<w:b/>` is on; `<w:b w:val="0"/>` (also false/off/none) turns it off again. */
        private fun isOn(attributes: Attributes): Boolean {
            val value = DocxReader.attribute("val", attributes)?.lowercase() ?: return true
            return value !in OFF_VALUES
        }

        companion object {
            /**
             * Revision and drawing subtrees that never reach the page: tracked deletions (`w:del`, `w:moveFrom`),
             * deleted field code, pictures and text boxes, and the *previous* properties kept inside `w:rPrChange` /
             * `w:pPrChange`. Live field instructions (`w:instrText`) are read so a HYPERLINK field can become a link;
             * they are never copied into the chapter.
             */
            private val SKIPPED = setOf(
                "del", "moveFrom", "delInstrText", "drawing", "pict", "Fallback", "rPrChange", "pPrChange",
            )
            private val OFF_VALUES = setOf("0", "false", "off", "none")
        }
    }

    // endregion

    // region Helpers

    private fun markup(text: String, format: Format): String {
        var html = StudioDocumentImporter.escapeHTML(text)
        if (format.strike) html = "<s>$html</s>"
        if (format.underline) html = "<u>$html</u>"
        if (format.italic) html = "<em>$html</em>"
        if (format.bold) html = "<strong>$html</strong>"
        format.href?.let { html = "<a href=\"${StudioDocumentImporter.escapeHTML(it)}\">$html</a>" }
        return html
    }

    /** Word's built-in style ids are `Heading1`…`Heading9` and `Title`; AO3 has `<h1>`–`<h6>`. */
    private fun headingLevelForStyle(style: String): Int? {
        val id = style.lowercase().replace(" ", "")
        if (id == "title") return 1
        if (!id.startsWith("heading")) return null
        val level = id.removePrefix("heading").toIntOrNull() ?: return null
        return level.coerceIn(1, 6)
    }

    /**
     * Only web and mail links come across; `javascript:` and friends stay plain text. A raw control character or any
     * white space is refused so the URL cannot break out of the href.
     */
    internal fun safeURL(raw: String): String? {
        val url = WritingText.trimWhitespaceAndNewlines(raw)
        if (url.isEmpty()) return null
        val safe = url.codePoints().allMatch { cp ->
            cp >= 32 && cp != 127 && cp != 0x85 && !Character.isWhitespace(cp) && !Character.isSpaceChar(cp)
        }
        if (!safe) return null
        val lower = url.lowercase()
        return if (listOf("http://", "https://", "mailto:").any { lower.startsWith(it) }) url else null
    }

    /**
     * The destination of a `HYPERLINK` field instruction, or null for an internal bookmark (`\l`), a tooltip (`\o`) or
     * a scheme this importer will not write.
     */
    internal fun hyperlinkURL(instruction: String): String? {
        val trimmed = WritingText.trimWhitespaceAndNewlines(instruction)
        if (trimmed.length < 9 || trimmed.take(9).lowercase() != "hyperlink") return null
        val rest = trimmed.substring(9)
        rest.firstOrNull()?.let { first ->
            if (!first.isWhitespace() && first != '\\' && first != '"' && first != '\'') return null
        }
        var pendingSwitch: Char? = null
        var index = 0
        while (index < rest.length) {
            val character = rest[index]
            if (character.isWhitespace()) {
                index += 1
                continue
            }
            if (character == '\\') {
                val next = index + 1
                if (next >= rest.length) return null
                pendingSwitch = rest[next]
                index = next + 1
                continue
            }
            if (character == '"' || character == '\'') {
                val start = index + 1
                val end = rest.indexOf(character, start)
                if (end < 0) return null
                val value = rest.substring(start, end)
                val isDestination = pendingSwitch == null
                pendingSwitch = null
                index = end + 1
                if (isDestination) return safeURL(value)
                continue
            }
            pendingSwitch = null
            while (index < rest.length && !rest[index].isWhitespace() && rest[index] != '\\') index += 1
        }
        return null
    }

    // endregion
}
