package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.writing.docx.DocxReader
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterDocument
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.UUID
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import org.jsoup.Jsoup
import org.jsoup.safety.Cleaner
import org.jsoup.safety.Safelist

/** iOS `StudioImportableFormat`: what Import a Document reads. The older binary `.doc` is not one. */
enum class StudioImportableFormat { PlainText, Markdown, HTML, Docx }

/** iOS `StudioDocumentImportError`, with its messages. */
sealed class StudioDocumentImportError(message: String) : Exception(message) {
    data class UnsupportedFormat(val extension: String) : StudioDocumentImportError(
        if (extension.equals("doc", ignoreCase = true)) {
            "Older .doc files aren't supported. Save it as .docx in Word, then import that."
        } else {
            "Kudos can import Word (.docx), plain text, Markdown, or HTML documents here."
        }
    )
    data object UnreadableText : StudioDocumentImportError("This file couldn't be read as text.")
    data object EmptyDocument : StudioDocumentImportError("This document has no text to import.")
    data class FileTooLarge(val byteCount: Int) :
        StudioDocumentImportError("This file is too large to import as a single chapter.")
}

/** iOS `StudioImportedDocument`: the manuscript an import made, opened next in the editor. */
data class StudioImportedDocument(val work: WritingWork, val chapter: WritingChapter, val format: StudioImportableFormat)

/**
 * iOS `StudioDocumentImporter` (`Studio/StudioFilesImporter.swift`): Word (`.docx`), plain text, Markdown or HTML from
 * the system picker becomes a new manuscript on this device, one chapter long. Every other format is refused, and
 * nothing is created unless the file converts.
 */
object StudioDocumentImporter {
    /** iOS `maxFileBytes`: 20 MB. */
    const val MAX_FILE_BYTES: Int = 20 * 1024 * 1024

    val PLAIN_TEXT_EXTENSIONS = setOf("txt", "text")
    val MARKDOWN_EXTENSIONS = setOf("md", "markdown", "mdown", "mkd")
    val HTML_EXTENSIONS = setOf("html", "htm", "xhtml")
    val DOCX_EXTENSIONS = setOf("docx")

    /**
     * The picker's types (iOS `allowedContentTypes`: plain text, HTML, Word and Markdown). Android providers name
     * Markdown several ways, so each is listed; the extension still decides the format.
     */
    val OPEN_MIME_TYPES: Array<String> = arrayOf(
        "text/plain",
        "text/html",
        "application/xhtml+xml",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "text/markdown",
        "text/x-markdown",
    )

    /**
     * Reads at most one byte past [MAX_FILE_BYTES] from [input] (iOS `readFileData` for Word, and the size check every
     * other format gets), converts it, and saves a new manuscript. [fileName] is the picked file's display name.
     */
    suspend fun importFile(
        fileName: String,
        input: InputStream,
        reportedSize: Long?,
        store: WritingDocumentStore,
    ): StudioImportedDocument = outOfMemoryAsTooLarge(reportedSize) {
        val extension = extension(fileName)
        val data = if (extension in DOCX_EXTENSIONS) {
            DocxReader.readFileData(input, reportedSize, MAX_FILE_BYTES)
        } else {
            if (reportedSize != null && reportedSize > MAX_FILE_BYTES) {
                throw StudioDocumentImportError.FileTooLarge(reportedSize.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
            }
            readCapped(input)
        }
        importData(fileName, data, store)
    }

    /** The conversion and save once the bytes are read. */
    suspend fun importData(fileName: String, data: ByteArray, store: WritingDocumentStore): StudioImportedDocument =
        importData(fileName, data, store) { workID, chapter, body -> store.saveChapter(workID, chapter, body) }

    /** [saveBody] is the last of the three store writes; tests replace it to fail or stall that step. */
    internal suspend fun importData(
        fileName: String,
        data: ByteArray,
        store: WritingDocumentStore,
        saveBody: suspend (UUID, WritingChapter, String) -> WritingChapterDocument,
    ): StudioImportedDocument = outOfMemoryAsTooLarge(data.size.toLong()) {
        val format = detectFormat(fileName, data)
        val fallbackTitle = defaultTitle(fileName)
        val converted = if (format == StudioImportableFormat.Docx) {
            StudioDocxImport.convertToHTML(data, fallbackTitle).let { it.title to it.bodyHTML }
        } else {
            convertToHTML(decodeText(data), format, fallbackTitle)
        }
        saveManuscript(store, converted.first, converted.second, format, saveBody)
    }

    /**
     * The three store writes, as one step. They run to the end even when the caller is cancelled (iOS runs the import
     * in a `Task` that a disappearing view does not cancel), and a failure after the work exists removes it again, so
     * the store never keeps a manuscript with no chapter or an empty one.
     */
    private suspend fun saveManuscript(
        store: WritingDocumentStore,
        title: String,
        bodyHTML: String,
        format: StudioImportableFormat,
        saveBody: suspend (UUID, WritingChapter, String) -> WritingChapterDocument,
    ): StudioImportedDocument = withContext(NonCancellable) {
        val work = store.createWork(title, null)
        try {
            val chapter = store.addChapter(work.id, "")
            val saved = saveBody(work.id, chapter, bodyHTML)
            StudioImportedDocument(work, saved.chapter, format)
        } catch (failure: Throwable) {
            // Into the bin, then out of it: nothing of the half-made manuscript is left behind.
            val binned = runCatching { store.deleteWork(work.id) }.isSuccess
            if (binned) runCatching { store.deleteNow(work.id) }
            throw failure
        }
    }

    /**
     * A hostile or huge document can exhaust a small heap while it is read or parsed. That fails as "too large" with
     * iOS's message instead of crashing the app.
     */
    private inline fun <T> outOfMemoryAsTooLarge(size: Long?, block: () -> T): T = try {
        block()
    } catch (_: OutOfMemoryError) {
        throw StudioDocumentImportError.FileTooLarge((size ?: 0L).coerceIn(0L, Int.MAX_VALUE.toLong()).toInt())
    }

    /**
     * The name the format is decided by. A provider may report a display name without an extension (or a dotted name
     * whose last part is not one); the type the picker matched then supplies it, so a Word file is not refused as an
     * unknown format. iOS always gets a file URL with its extension, so it has no such step.
     */
    fun nameForImport(displayName: String, mimeType: String?): String {
        val ext = extension(displayName)
        if (ext in IMPORTABLE_EXTENSIONS || ext == "doc") return displayName
        val typeExtension = when (mimeType?.substringBefore(';')?.trim()?.lowercase()) {
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
            "text/plain" -> "txt"
            "text/markdown", "text/x-markdown" -> "md"
            "text/html", "application/xhtml+xml" -> "html"
            else -> return displayName
        }
        return "$displayName.$typeExtension"
    }

    private val IMPORTABLE_EXTENSIONS: Set<String> by lazy {
        PLAIN_TEXT_EXTENSIONS + MARKDOWN_EXTENSIONS + HTML_EXTENSIONS + DOCX_EXTENSIONS
    }

    fun detectFormat(fileName: String, data: ByteArray): StudioImportableFormat {
        if (data.isEmpty()) throw StudioDocumentImportError.EmptyDocument
        if (data.size > MAX_FILE_BYTES) throw StudioDocumentImportError.FileTooLarge(data.size)
        val ext = extension(fileName)
        // A .docx is a zip, so it skips the binary sniff; a broken one fails with its own message.
        if (ext in DOCX_EXTENSIONS) return StudioImportableFormat.Docx
        detectBinarySignature(data)?.let { rejected ->
            throw StudioDocumentImportError.UnsupportedFormat(ext.ifEmpty { rejected })
        }
        if (ext in PLAIN_TEXT_EXTENSIONS) return StudioImportableFormat.PlainText
        if (ext in MARKDOWN_EXTENSIONS) return StudioImportableFormat.Markdown
        if (ext in HTML_EXTENSIONS) return StudioImportableFormat.HTML
        throw StudioDocumentImportError.UnsupportedFormat(ext.ifEmpty { "unknown" })
    }

    /**
     * UTF-8 (with or without a BOM), UTF-16 only with a BOM, then Windows-1252 before Latin-1 for single-byte text
     * with no control characters, so bytes 0x91–0x94 read as curly quotes rather than C1 controls.
     */
    fun decodeText(data: ByteArray): String {
        if (data.isEmpty()) throw StudioDocumentImportError.EmptyDocument
        fun startsWith(vararg bytes: Int) = data.size >= bytes.size && bytes.indices.all { data[it] == bytes[it].toByte() }
        if (startsWith(0xEF, 0xBB, 0xBF)) {
            return strictDecode(data.copyOfRange(3, data.size), Charsets.UTF_8)
                ?: throw StudioDocumentImportError.UnreadableText
        }
        if (startsWith(0xFE, 0xFF) || startsWith(0xFF, 0xFE)) {
            return strictDecode(data, Charsets.UTF_16) ?: throw StudioDocumentImportError.UnreadableText
        }
        strictDecode(data, Charsets.UTF_8)?.let { return it }
        if (isLikelySingleByteText(data)) {
            strictDecode(data, WINDOWS_1252)?.takeIf { it.isNotEmpty() }?.let { return it }
            String(data, Charsets.ISO_8859_1).takeIf { it.isNotEmpty() }?.let { return it }
        }
        throw StudioDocumentImportError.UnreadableText
    }

    fun convertToHTML(text: String, format: StudioImportableFormat, fallbackTitle: String): Pair<String, String> {
        val normalized = text.replace("\r\n", "\n").replace("\r", "\n")
        val safeFallback = WritingText.trimWhitespaceAndNewlines(fallbackTitle).ifEmpty { "Untitled" }
        return when (format) {
            StudioImportableFormat.PlainText -> {
                val body = plainTextToHTML(normalized)
                if (body.isEmpty()) throw StudioDocumentImportError.EmptyDocument
                safeFallback to body
            }
            StudioImportableFormat.Markdown -> {
                val result = markdownToHTML(normalized, safeFallback)
                if (result.second.isEmpty()) throw StudioDocumentImportError.EmptyDocument
                result
            }
            StudioImportableFormat.HTML -> sanitizeHTML(normalized, safeFallback)
            // Binary: `importData` routes it to `StudioDocxImport`, never through text.
            StudioImportableFormat.Docx -> throw StudioDocumentImportError.UnsupportedFormat("docx")
        }
    }

    fun escapeHTML(text: String): String = text
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")

    // region Reading and sniffing

    private val WINDOWS_1252: Charset = Charset.forName("windows-1252")

    private fun readCapped(input: InputStream): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            output.write(buffer, 0, count)
            if (output.size() > MAX_FILE_BYTES) throw StudioDocumentImportError.FileTooLarge(output.size())
        }
        return output.toByteArray()
    }

    private fun extension(fileName: String): String {
        val name = fileName.substringAfterLast('/')
        val dot = name.lastIndexOf('.')
        return if (dot <= 0 || dot == name.length - 1) "" else name.substring(dot + 1).lowercase()
    }

    /** iOS `defaultTitle(for:)`: the file name without its extension, underscores as spaces. */
    internal fun defaultTitle(fileName: String): String {
        val name = fileName.substringAfterLast('/')
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        return WritingText.trimWhitespaceAndNewlines(base.replace("_", " ")).ifEmpty { "Untitled" }
    }

    private fun strictDecode(data: ByteArray, charset: Charset): String? = try {
        charset.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(data))
            .toString()
    } catch (_: CharacterCodingException) {
        null
    }

    private fun detectBinarySignature(data: ByteArray): String? {
        fun startsWith(vararg bytes: Int) = data.size >= bytes.size && bytes.indices.all { data[it] == bytes[it].toByte() }
        fun startsWith(text: String) = startsWith(*text.toByteArray(Charsets.US_ASCII).map { it.toInt() and 0xFF }.toIntArray())
        if (startsWith(0x50, 0x4B, 0x03, 0x04)) return "zip"
        if (startsWith("%PDF")) return "pdf"
        if (startsWith("{\\rtf")) return "rtf"
        if (startsWith(0x52, 0x61, 0x72, 0x21)) return "rar"
        if (startsWith(0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C)) return "7z"
        if (startsWith(0x89, 0x50, 0x4E, 0x47)) return "png"
        if (startsWith(0xFF, 0xD8, 0xFF)) return "jpg"
        if (startsWith(0x47, 0x49, 0x46, 0x38)) return "gif"
        if (startsWith(0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1)) return "doc"
        val hasUTF16BOM = startsWith(0xFE, 0xFF) || startsWith(0xFF, 0xFE)
        if (!hasUTF16BOM && data.take(4096).any { it == 0.toByte() }) return "binary"
        return null
    }

    private fun isLikelySingleByteText(data: ByteArray): Boolean = data.take(4096).none { byte ->
        val value = byte.toInt() and 0xFF
        value < 0x09 || (value in 0x0E until 0x20)
    }

    // endregion

    // region Converters

    private fun plainTextToHTML(text: String): String {
        val trimmed = WritingText.trimWhitespaceAndNewlines(text)
        if (trimmed.isEmpty()) return ""
        val blocks = mutableListOf<List<String>>()
        var current = mutableListOf<String>()
        for (line in trimmed.split("\n")) {
            if (trimSpaces(line).isEmpty()) {
                if (current.isNotEmpty()) {
                    blocks += current
                    current = mutableListOf()
                }
            } else {
                current += escapeHTML(line)
            }
        }
        if (current.isNotEmpty()) blocks += current
        return blocks.joinToString("\n") { "<p>${it.joinToString("<br>")}</p>" }
    }

    private fun markdownToHTML(text: String, fallbackTitle: String): Pair<String, String> {
        val lines = text.split("\n")
        var extractedTitle: String? = null
        val htmlBlocks = mutableListOf<String>()
        val paragraphLines = mutableListOf<String>()
        var index = 0

        fun flushParagraph() {
            if (paragraphLines.isEmpty()) return
            htmlBlocks += "<p>${paragraphLines.joinToString("<br>") { renderMarkdownInline(it) }}</p>"
            paragraphLines.clear()
        }

        while (index < lines.size) {
            val line = lines[index]
            val trimmed = trimSpaces(line)
            if (trimmed.isEmpty()) {
                flushParagraph()
                index += 1
            } else if (trimmed.startsWith("```")) {
                flushParagraph()
                val (block, next) = consumeCodeFence(lines, index)
                htmlBlocks += block
                index = next
            } else if (isHorizontalRule(trimmed)) {
                flushParagraph()
                htmlBlocks += "<hr>"
                index += 1
            } else {
                val heading = parseMarkdownHeading(trimmed)
                if (heading != null) {
                    flushParagraph()
                    if (heading.first == 1 && extractedTitle == null && htmlBlocks.isEmpty()) extractedTitle = heading.second
                    htmlBlocks += "<h${heading.first}>${renderMarkdownInline(heading.second)}</h${heading.first}>"
                    index += 1
                } else {
                    val special = consumeSpecialBlock(trimmed, lines, index)
                    if (special != null) {
                        flushParagraph()
                        if (special.first.isNotEmpty()) htmlBlocks += special.first
                        index = special.second
                    } else {
                        paragraphLines += line
                        index += 1
                    }
                }
            }
        }
        flushParagraph()

        val trimmedTitle = WritingText.trimWhitespaceAndNewlines(extractedTitle.orEmpty())
        return trimmedTitle.ifEmpty { fallbackTitle } to htmlBlocks.joinToString("\n")
    }

    /** Swift's `.whitespaces`: horizontal white space, not line breaks. */
    private fun trimSpaces(text: String): String = text.trim { it != '\n' && it != '\r' && (it == '\t' || Character.isSpaceChar(it)) }

    private fun consumeCodeFence(lines: List<String>, start: Int): Pair<String, Int> {
        var index = start + 1
        val codeLines = mutableListOf<String>()
        while (index < lines.size && !trimSpaces(lines[index]).startsWith("```")) {
            codeLines += escapeHTML(lines[index])
            index += 1
        }
        if (index < lines.size) index += 1
        return "<pre><code>${codeLines.joinToString("\n")}</code></pre>" to index
    }

    private fun consumeSpecialBlock(trimmed: String, lines: List<String>, start: Int): Pair<String, Int>? {
        var index = start
        if (trimmed.startsWith(">")) {
            val quoteLines = mutableListOf<String>()
            while (index < lines.size) {
                val candidate = trimSpaces(lines[index])
                if (!candidate.startsWith(">")) break
                val stripped = trimSpaces(candidate.drop(1))
                if (stripped.isNotEmpty()) quoteLines += renderMarkdownInline(stripped)
                index += 1
            }
            val html = if (quoteLines.isEmpty()) "" else "<blockquote><p>${quoteLines.joinToString("<br>")}</p></blockquote>"
            return html to index
        }
        if (isUnorderedListItem(trimmed)) {
            val items = mutableListOf<String>()
            while (index < lines.size) {
                val candidate = trimSpaces(lines[index])
                if (!isUnorderedListItem(candidate)) break
                items += "<li>${renderMarkdownInline(trimSpaces(candidate.drop(2)))}</li>"
                index += 1
            }
            return "<ul>${items.joinToString("")}</ul>" to index
        }
        val firstItem = orderedListItemText(trimmed) ?: return null
        val items = mutableListOf("<li>${renderMarkdownInline(firstItem)}</li>")
        index += 1
        while (index < lines.size) {
            val next = orderedListItemText(trimSpaces(lines[index])) ?: break
            items += "<li>${renderMarkdownInline(next)}</li>"
            index += 1
        }
        return "<ol>${items.joinToString("")}</ol>" to index
    }

    /**
     * iOS `sanitizeHTML`: the title from `<title>`, else the first `<h1>`, else the file name; the body through
     * SwiftSoup's relaxed allowlist without `img`, plus `hr`, `s`, `del`, `ins`, `details` and `summary`. jsoup is the
     * library SwiftSoup ports, with the same relaxed list (`Whitelist` was renamed `Safelist`).
     */
    private fun sanitizeHTML(rawHTML: String, fallbackTitle: String): Pair<String, String> {
        val parsed = Jsoup.parse(rawHTML)
        val docTitle = WritingText.trimWhitespaceAndNewlines(parsed.title())
        val h1Title = WritingText.trimWhitespaceAndNewlines(parsed.selectFirst("h1")?.text().orEmpty())
        val title = docTitle.ifEmpty { h1Title.ifEmpty { fallbackTitle } }

        val safelist = Safelist.relaxed()
            .removeTags("img")
            .addTags("hr", "s", "del", "ins", "details", "summary")
        val clean = Cleaner(safelist).clean(parsed)
        clean.outputSettings().prettyPrint(false)
        val fragment = WritingText.trimWhitespaceAndNewlines(clean.body().html())
        val plainText = Jsoup.parse(fragment).text()
        if (WritingText.trimWhitespaceAndNewlines(plainText).isEmpty()) throw StudioDocumentImportError.EmptyDocument
        return title to fragment
    }

    private fun parseMarkdownHeading(line: String): Pair<Int, String>? {
        val hashes = line.takeWhile { it == '#' }.length
        if (hashes !in 1..6) return null
        val rest = line.drop(hashes)
        if (rest.firstOrNull() != ' ') return null
        val headingText = trimSpaces(rest)
        return if (headingText.isEmpty()) null else hashes to headingText
    }

    private fun isHorizontalRule(line: String): Boolean {
        val stripped = line.replace(" ", "")
        if (stripped.length < 3) return false
        return stripped.all { it == '-' } || stripped.all { it == '*' } || stripped.all { it == '_' }
    }

    private fun isUnorderedListItem(line: String): Boolean =
        line.startsWith("- ") || line.startsWith("* ") || line.startsWith("+ ")

    private fun orderedListItemText(line: String): String? {
        val dot = line.indexOf('.')
        if (dot <= 0) return null
        val prefix = line.substring(0, dot)
        if (!prefix.all { it.isDigit() }) return null
        if (dot + 1 >= line.length || line[dot + 1] != ' ') return null
        return trimSpaces(line.substring(dot + 2))
    }

    private fun renderMarkdownInline(raw: String): String {
        var result = escapeHTML(stripRemoteMarkdownImages(raw))
        result = MARKDOWN_LINK.replace(result, "<a href=\"$2\">$1</a>")
        result = CODE.replace(result, "<code>$1</code>")
        result = BOLD_STARS.replace(result, "<strong>$1</strong>")
        result = BOLD_UNDERSCORES.replace(result, "<strong>$1</strong>")
        result = STRIKE.replace(result, "<s>$1</s>")
        result = ITALIC_STAR.replace(result, "<em>$1</em>")
        result = ITALIC_UNDERSCORE.replace(result, "<em>$1</em>")
        return result
    }

    /** Remote Markdown images become their alt text, so the chapter does not keep the URL. */
    private fun stripRemoteMarkdownImages(text: String): String = REMOTE_IMAGE.replace(text, "$1")

    private val REMOTE_IMAGE = Regex("""!\[([^\]]*)\]\((?:https?:)?//[^)\s]+(?:\s+"[^"]*")?\)""")
    private val MARKDOWN_LINK = Regex("""\[([^\]]+)\]\((https?://[^)\s]+)\)""")
    private val CODE = Regex("`([^`]+)`")
    private val BOLD_STARS = Regex("""\*\*(.+?)\*\*""")
    private val BOLD_UNDERSCORES = Regex("__(.+?)__")
    private val STRIKE = Regex("~~(.+?)~~")
    private val ITALIC_STAR = Regex("""(?<!\*)\*([^*]+?)\*(?!\*)""")
    /** NSRegularExpression's `\w` is Unicode: letters, marks, digits and connector punctuation. */
    private val ITALIC_UNDERSCORE = Regex("""(?<![\p{L}\p{M}\p{Nd}\p{Pc}])_([^_]+?)_(?![\p{L}\p{M}\p{Nd}\p{Pc}])""")

    // endregion
}
