package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import java.security.MessageDigest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.TextNode

/**
 * iOS `AO3HTMLDownloadParser` (T-676, `Services/AO3HTMLDownloadParser.swift`): builds the posted-chapter index of an
 * AO3 HTML download by walking only the direct children of `#chapters`, one region at a time
 * (`docs/html-library/DESIGN.md`, "Sanitiser and chapter index").
 *
 * Template contract: otwcode/otwarchive @ 212662125 `app/views/downloads/show.html.erb` and
 * `app/views/downloads/_download_chapter.html.erb`.
 *
 * Pure logic. Nothing stores the index yet (iOS T-677 adds `htmlChapterIndexJSON`).
 */
internal object AO3HTMLDownloadParser {
    /** Persisted chapter-index entry (`htmlChapterIndexJSON`). Does not store the chapter plain text a second time. */
    data class ChapterIndexEntry(val position: Int, val title: String, val contentHash: String)

    /** In-memory parsed chapter for commit checks, index construction, and reading. */
    data class Chapter(
        val position: Int,
        val title: String,
        val contentHash: String,
        val proseText: String,
        val missingImageAltTexts: List<String>
    ) {
        val indexEntry: ChapterIndexEntry get() = ChapterIndexEntry(position, title, contentHash)

        val isReadable: Boolean
            get() {
                if (SwiftText.trimWhitespaceAndNewlines(proseText).isNotEmpty()) return true
                return missingImageAltTexts.any { SwiftText.trimWhitespaceAndNewlines(it).isNotEmpty() }
            }
    }

    /**
     * Only use the reserved placeholder class in trusted, already sanitised bytes. Raw imports must pass through the
     * sanitiser exactly once before indexing.
     */
    fun chaptersInRawDownload(data: ByteArray): List<Chapter> = chapters(AO3HTMLDownloadSanitizer.sanitize(data))

    fun chapters(html: String): List<Chapter> = chapters(html.encodeToByteArray())

    fun chapters(htmlData: ByteArray): List<Chapter> {
        if (htmlData.isEmpty()) throw SanitizeError.EmptyDocument
        if (htmlData.size > AO3HTMLDownloadSanitizer.MAX_DOCUMENT_BYTES) {
            throw SanitizeError.DocumentTooLarge(htmlData.size, AO3HTMLDownloadSanitizer.MAX_DOCUMENT_BYTES)
        }
        if (AO3DownloadURL.strictUtf8(htmlData) == null) throw SanitizeError.InvalidUTF8

        val layout = AO3HTMLDownloadRegionScanner.scanDocument(htmlData)
        val parsed = ArrayList<Chapter>()
        for (region in layout.chapterRegions) {
            val regionByteCount = region.totalByteCount
            if (regionByteCount > AO3HTMLDownloadSanitizer.MAX_REGION_BYTES) {
                throw SanitizeError.RegionTooLarge(regionByteCount, AO3HTMLDownloadSanitizer.MAX_REGION_BYTES)
            }
            when (region) {
                is AO3HTMLDownloadChapterRegion.PostedChapter -> {
                    val position = parsed.size + 1
                    val title = parsePostedChapterTitle(htmlData, region.header.range, position)
                    val body = parseChapterBody(htmlData, region.body.range)
                    parsed.add(Chapter(position, title, sha256Hex(body.proseText), body.proseText, body.missingImageAltTexts))
                }
                is AO3HTMLDownloadChapterRegion.SingleChapter -> {
                    val position = parsed.size + 1
                    val title = parseSingleChapterTitle(htmlData, region.heading.range, position)
                    val body = parseChapterBody(htmlData, region.body.range)
                    parsed.add(Chapter(position, title, sha256Hex(body.proseText), body.proseText, body.missingImageAltTexts))
                }
                is AO3HTMLDownloadChapterRegion.Auxiliary -> continue
            }
        }
        return parsed
    }

    fun chapterIndex(html: String): List<ChapterIndexEntry> = chapters(html).map { it.indexEntry }

    fun chapterIndex(htmlData: ByteArray): List<ChapterIndexEntry> = chapters(htmlData).map { it.indexEntry }

    /**
     * The JSON Foundation's `JSONEncoder` writes with `.sortedKeys`: keys in order, no spaces, `/` written as `\/`,
     * non-ASCII text as UTF-8.
     */
    fun encodeChapterIndex(entries: List<ChapterIndexEntry>): String {
        val output = StringBuilder("[")
        entries.forEachIndexed { index, entry ->
            if (index > 0) output.append(',')
            output.append("{\"contentHash\":")
            appendJSONString(entry.contentHash, output)
            output.append(",\"position\":").append(entry.position)
            output.append(",\"title\":")
            appendJSONString(entry.title, output)
            output.append('}')
        }
        return output.append(']').toString()
    }

    /** `JSONDecoder` of `[ChapterIndexEntry]`. An empty string is an empty index; anything malformed throws. */
    fun decodeChapterIndex(json: String): List<ChapterIndexEntry> {
        if (json.isEmpty()) return emptyList()
        val array = Json.parseToJsonElement(json) as? JsonArray
            ?: throw IllegalArgumentException("The chapter index is not a JSON array.")
        return array.map { element ->
            val entry = element as? JsonObject ?: throw IllegalArgumentException("A chapter index entry is not an object.")
            fun string(key: String): String {
                val value = entry[key] as? JsonPrimitive
                if (value == null || !value.isString) throw IllegalArgumentException("Chapter index entry has no $key.")
                return value.content
            }
            val position = (entry["position"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
                ?: throw IllegalArgumentException("Chapter index entry has no position.")
            ChapterIndexEntry(position = position, title = string("title"), contentHash = string("contentHash"))
        }
    }

    fun sha256Hex(plainText: String): String =
        MessageDigest.getInstance("SHA-256").digest(plainText.encodeToByteArray())
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    private fun appendJSONString(value: String, output: StringBuilder) {
        output.append('"')
        for (char in value) {
            when (char) {
                '"' -> output.append("\\\"")
                '\\' -> output.append("\\\\")
                '/' -> output.append("\\/")
                '\b' -> output.append("\\b")
                '\u000C' -> output.append("\\f")
                '\n' -> output.append("\\n")
                '\r' -> output.append("\\r")
                '\t' -> output.append("\\t")
                else -> if (char.code < 0x20) {
                    output.append("\\u").append("%04x".format(char.code))
                } else {
                    output.append(char)
                }
            }
        }
        output.append('"')
    }

    // MARK: - Per-region parsing

    private fun parsePostedChapterTitle(bytes: ByteArray, range: AO3HTMLDownloadTokenizer.Span, position: Int): String {
        val doc = parseRegionFragment(bytes, range)
        val metaGroup = doc.body().children().firstOrNull() ?: return "Chapter $position"
        val directHeading = metaGroup.children().firstOrNull { it.normalName() == "h2" && it.hasClass("heading") }
        val text = SwiftText.trimWhitespaceAndNewlines(directHeading?.text() ?: "")
        return text.ifEmpty { "Chapter $position" }
    }

    private fun parseSingleChapterTitle(bytes: ByteArray, range: AO3HTMLDownloadTokenizer.Span, position: Int): String {
        val doc = parseRegionFragment(bytes, range)
        val heading = doc.body().children().firstOrNull()
        val text = SwiftText.trimWhitespaceAndNewlines(heading?.text() ?: "")
        return text.ifEmpty { "Chapter $position" }
    }

    private class BodyExtraction(val proseText: String, val missingImageAltTexts: List<String>)

    private fun parseChapterBody(bytes: ByteArray, range: AO3HTMLDownloadTokenizer.Span): BodyExtraction {
        val doc = parseRegionFragment(bytes, range)
        val userstuff = doc.body().children().firstOrNull() ?: return BodyExtraction("", emptyList())

        // Only the text-only span the sanitiser emits for an image alt. An authored `p.kudos-missing-image` (or a span
        // that wraps elements) is prose.
        val missingImageSpans = userstuff.select("span.${AO3HTMLDownloadSanitizer.MISSING_IMAGE_CLASS}")
            .filter { span -> span.childNodes().all { it is TextNode } }
        val altTexts = ArrayList<String>()
        for (span in missingImageSpans) {
            val text = SwiftText.trimWhitespaceAndNewlines(span.text())
            if (text.isNotEmpty()) altTexts.add(text)
            // Empty inline elements contribute no text.
            span.empty()
        }
        for (image in userstuff.select("img[alt]")) {
            val alt = SwiftText.trimWhitespaceAndNewlines(image.attr("alt"))
            if (alt.isNotEmpty()) altTexts.add(alt)
        }

        val proseText = SwiftText.trimWhitespaceAndNewlines(userstuff.text())
        return BodyExtraction(proseText, altTexts)
    }

    private fun parseRegionFragment(bytes: ByteArray, range: AO3HTMLDownloadTokenizer.Span): Document =
        Jsoup.parseBodyFragment(AO3HTMLDownloadTokenizer.fragment(bytes, range))
}

// MARK: - Direct download children

/** iOS `AO3HTMLDownloadChildSlice`. */
internal data class AO3HTMLDownloadChildSlice(val role: Role, val range: AO3HTMLDownloadTokenizer.Span) {
    enum class Role { POSTED_HEADING, SINGLE_HEADING, BODY, AUXILIARY }
}

/** iOS `AO3HTMLDownloadChapterRegion`. */
internal sealed interface AO3HTMLDownloadChapterRegion {
    val totalByteCount: Int

    data class PostedChapter(val header: AO3HTMLDownloadChildSlice, val body: AO3HTMLDownloadChildSlice) :
        AO3HTMLDownloadChapterRegion {
        override val totalByteCount: Int get() = header.range.count + body.range.count
    }

    data class SingleChapter(val heading: AO3HTMLDownloadChildSlice, val body: AO3HTMLDownloadChildSlice) :
        AO3HTMLDownloadChapterRegion {
        override val totalByteCount: Int get() = heading.range.count + body.range.count
    }

    data class Auxiliary(val child: AO3HTMLDownloadChildSlice) : AO3HTMLDownloadChapterRegion {
        override val totalByteCount: Int get() = child.range.count
    }
}

/** iOS `AO3HTMLDownloadDocumentLayout`. */
internal data class AO3HTMLDownloadDocumentLayout(
    val documentLanguage: String?,
    val prefaceRange: AO3HTMLDownloadTokenizer.Span,
    val chaptersRange: AO3HTMLDownloadTokenizer.Span,
    val chapterRegions: List<AO3HTMLDownloadChapterRegion>,
    val afterwordRange: AO3HTMLDownloadTokenizer.Span
)

/** iOS `AO3HTMLDownloadRegionScanner`. */
internal object AO3HTMLDownloadRegionScanner {
    private val LANDMARKS = listOf("preface", "chapters", "afterword").map { it.encodeToByteArray() }

    /**
     * Only three body landmarks, in template order. Keep one pending heading rather than building a second array of
     * children and splitting every class.
     */
    fun scanDocument(bytes: ByteArray): AO3HTMLDownloadDocumentLayout {
        val ranges = ArrayList<AO3HTMLDownloadTokenizer.Span>()
        var language: String? = null
        var landmarkStart = 0
        var childStart = 0
        var role = AO3HTMLDownloadChildSlice.Role.AUXILIARY
        var pending: AO3HTMLDownloadChildSlice? = null
        var chapterBudget = AO3HTMLDownloadTokenizer.NodeBudget()
        val regions = ArrayList<AO3HTMLDownloadChapterRegion>()

        AO3HTMLDownloadTokenizer.scanDocument(bytes) visit@{ event, depth ->
            when {
                event is AO3HTMLDownloadTokenizer.Event.Start && depth == 1 -> {
                    val lang = event.tag.language ?: event.tag.xmlLanguage
                    if (lang != null) language = bytes.decodeToString(lang.start, lang.end)
                }
                event is AO3HTMLDownloadTokenizer.Event.Start && depth == 3 && event.tag.name == "div" -> {
                    val id = event.tag.id
                    if (ranges.size >= LANDMARKS.size || id == null || !bytesEqual(bytes, id, LANDMARKS[ranges.size])) {
                        throw SanitizeError.InvalidDocumentShape
                    }
                    landmarkStart = event.source.start
                }
                event is AO3HTMLDownloadTokenizer.Event.End && event.name == "div" && depth == 3 -> {
                    pending?.let { regions.add(AO3HTMLDownloadChapterRegion.Auxiliary(it)) }
                    pending = null
                    ranges.add(AO3HTMLDownloadTokenizer.Span(landmarkStart, event.end))
                }
                event is AO3HTMLDownloadTokenizer.Event.Text && depth == 3 && ranges.size == 1 -> {
                    for (index in event.source.start until event.source.end) {
                        if (!AO3HTMLDownloadTokenizer.isSpace(bytes[index])) throw SanitizeError.InvalidDocumentShape
                    }
                }
                event is AO3HTMLDownloadTokenizer.Event.Start && depth == 4 && ranges.size == 1 -> {
                    if (event.tag.name != "div" && event.tag.name != "h2") throw SanitizeError.InvalidDocumentShape
                    childStart = event.source.start
                    role = childRole(event.tag, bytes)
                    // A paired heading and body are separate DOMs but share the chapter's allowance. Whitespace between
                    // slices is never parsed.
                    if (pending == null || role != AO3HTMLDownloadChildSlice.Role.BODY) {
                        chapterBudget = AO3HTMLDownloadTokenizer.NodeBudget()
                    }
                    chapterBudget.consume()
                }
                (event is AO3HTMLDownloadTokenizer.Event.Start && depth > 4 && ranges.size == 1) ||
                    (event is AO3HTMLDownloadTokenizer.Event.Text && depth >= 4 && ranges.size == 1) -> {
                    chapterBudget.consume()
                }
                event is AO3HTMLDownloadTokenizer.Event.End && depth == 4 && ranges.size == 1 -> {
                    // Bound retained metadata even when each individual region is tiny.
                    if (regions.size >= 65_536) throw SanitizeError.InvalidMarkup
                    val child = AO3HTMLDownloadChildSlice(role, AO3HTMLDownloadTokenizer.Span(childStart, event.end))
                    val header = pending
                    if (header != null) {
                        pending = null
                        if (role == AO3HTMLDownloadChildSlice.Role.BODY) {
                            regions.add(
                                if (header.role == AO3HTMLDownloadChildSlice.Role.POSTED_HEADING) {
                                    AO3HTMLDownloadChapterRegion.PostedChapter(header, child)
                                } else {
                                    AO3HTMLDownloadChapterRegion.SingleChapter(header, child)
                                }
                            )
                            return@visit
                        }
                        regions.add(AO3HTMLDownloadChapterRegion.Auxiliary(header))
                        if (regions.size >= 65_536) throw SanitizeError.InvalidMarkup
                    }
                    if (role == AO3HTMLDownloadChildSlice.Role.SINGLE_HEADING ||
                        role == AO3HTMLDownloadChildSlice.Role.POSTED_HEADING
                    ) {
                        pending = child
                    } else {
                        regions.add(AO3HTMLDownloadChapterRegion.Auxiliary(child))
                    }
                }
            }
        }
        if (ranges.size != 3) throw SanitizeError.InvalidDocumentShape
        return AO3HTMLDownloadDocumentLayout(
            documentLanguage = language,
            prefaceRange = ranges[0],
            chaptersRange = ranges[1],
            chapterRegions = regions,
            afterwordRange = ranges[2]
        )
    }

    private fun bytesEqual(bytes: ByteArray, span: AO3HTMLDownloadTokenizer.Span, expected: ByteArray): Boolean {
        if (span.count != expected.size) return false
        for (index in expected.indices) if (bytes[span.start + index] != expected[index]) return false
        return true
    }

    private fun childRole(tag: AO3HTMLDownloadTokenizer.Tag, bytes: ByteArray): AO3HTMLDownloadChildSlice.Role {
        // Structural attributes are literal in the download templates. Do not let entity decoding or Unicode
        // whitespace turn a different token into a marker.
        val id = tag.id
        if (id != null) {
            for (index in id.start until id.end) if (bytes[index] == AMPERSAND) throw SanitizeError.InvalidMarkup
            if (id.count >= ENDNOTES.size && bytesEqual(bytes, AO3HTMLDownloadTokenizer.Span(id.start, id.start + ENDNOTES.size), ENDNOTES) &&
                (id.start + ENDNOTES.size until id.end).all { bytes[it] in 48..57 }
            ) {
                return AO3HTMLDownloadChildSlice.Role.AUXILIARY
            }
        }
        val classes = tag.classes ?: return AO3HTMLDownloadChildSlice.Role.AUXILIARY
        var meta = false
        var group = false
        var body = false
        var heading = false
        var cursor = classes.start
        while (cursor < classes.end) {
            val start = cursor
            while (cursor < classes.end && !AO3HTMLDownloadTokenizer.isSpace(bytes[cursor])) {
                val byte = bytes[cursor].toInt() and 0xFF
                if (byte >= 128 || byte == 38) throw SanitizeError.InvalidMarkup
                cursor += 1
            }
            val token = AO3HTMLDownloadTokenizer.Span(start, cursor)
            if (bytesEqual(bytes, token, META)) meta = true
            if (bytesEqual(bytes, token, GROUP)) group = true
            if (bytesEqual(bytes, token, USERSTUFF)) body = true
            if (bytesEqual(bytes, token, TOC_HEADING)) heading = true
            cursor += 1
        }
        if (tag.name == "h2") {
            return if (heading) AO3HTMLDownloadChildSlice.Role.SINGLE_HEADING else AO3HTMLDownloadChildSlice.Role.AUXILIARY
        }
        if (meta && group) return AO3HTMLDownloadChildSlice.Role.POSTED_HEADING
        return if (body && !meta) AO3HTMLDownloadChildSlice.Role.BODY else AO3HTMLDownloadChildSlice.Role.AUXILIARY
    }

    private const val AMPERSAND: Byte = 38
    private val ENDNOTES = "endnotes".encodeToByteArray()
    private val META = "meta".encodeToByteArray()
    private val GROUP = "group".encodeToByteArray()
    private val USERSTUFF = "userstuff".encodeToByteArray()
    private val TOC_HEADING = "toc-heading".encodeToByteArray()
}
