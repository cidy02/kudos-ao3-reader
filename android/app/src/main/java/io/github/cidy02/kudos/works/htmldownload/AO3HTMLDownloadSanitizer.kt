package io.github.cidy02.kudos.works.htmldownload

import org.jsoup.Jsoup
import org.jsoup.nodes.Attributes
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.parser.Tag

/**
 * iOS `AO3HTMLDownloadSanitizer` (T-676, `Services/AO3HTMLDownloadSanitizer.swift`): sanitises an AO3 HTML download
 * one region at a time without parsing the full file into a single DOM (`docs/html-library/DESIGN.md`, "Sanitiser and
 * chapter index").
 *
 * Template contract: otwcode/otwarchive @ 212662125 `app/views/layouts/barebones.html.erb`,
 * `app/views/downloads/show.html.erb`, `_download_preface.html.erb`, `_download_chapter.html.erb`,
 * `_download_afterword.html.erb`, and `config/initializers/gem-plugin_config/sanitizer_config.rb`.
 *
 * Where iOS hands each balanced fragment to SwiftSoup, Android hands the same fragment to Jsoup (SwiftSoup is a port
 * of Jsoup). The strict tokenizer in front of both leaves the HTML5 tree builder nothing to repair, and the output is
 * written by this file's own serialiser, not either library's, so the bytes match iOS's on the shared fixtures
 * (`AO3HTMLDownloadParserTest.realDownloadBytesAndIndexesMatchBeforeRebuild`).
 *
 * Pure logic. Not wired into any download, reader or store (iOS T-674, T-677, T-678).
 */
internal object AO3HTMLDownloadSanitizer {
    const val MAX_DOCUMENT_BYTES = 64 * 1024 * 1024
    // Limit DOM allocations independently of the byte and nesting limits.
    const val MAX_REGION_NODES = 262_144
    const val MAX_REGION_BYTES = 16 * 1024 * 1024
    /**
     * A region under the byte cap can still be tens of thousands of nested tags. Reject before the DOM is built; real
     * chapters are far shallower than this.
     */
    const val MAX_MARKUP_DEPTH = 64
    const val NEUTRAL_DOCUMENT_TITLE = "Kudos"
    const val MISSING_IMAGE_CLASS = "kudos-missing-image"
    const val CONTENT_SECURITY_POLICY =
        "default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; " +
            "font-src data:; img-src 'none'; media-src 'none'; frame-src 'none'; " +
            "connect-src 'none'; script-src 'none'"

    /** iOS `SanitizeError`, with the same cases and the same messages. */
    sealed class SanitizeError(message: String) : Exception(message) {
        data object EmptyDocument : SanitizeError("The HTML download is empty.") {
            private fun readResolve(): Any = EmptyDocument
        }

        data class DocumentTooLarge(val byteCount: Int, val limit: Int) :
            SanitizeError("The HTML download exceeds the 64 MiB limit.")

        data class RegionTooLarge(val byteCount: Int, val limit: Int) :
            SanitizeError("A chapter or section in the HTML download exceeds the 16 MiB limit.")

        data class TooManyNodes(val limit: Int) :
            SanitizeError("A chapter or section in the HTML download exceeds $limit nodes.")

        data class MarkupTooDeep(val depthLimit: Int) : SanitizeError("The HTML download nests markup too deeply.")

        data object InvalidUTF8 : SanitizeError("The HTML download is not valid UTF-8 text.") {
            private fun readResolve(): Any = InvalidUTF8
        }

        data object InvalidDocumentShape :
            SanitizeError("The file does not have the structure of an AO3 HTML download.") {
            private fun readResolve(): Any = InvalidDocumentShape
        }

        data object InvalidMarkup : SanitizeError("The download contains malformed or unsupported HTML markup.") {
            private fun readResolve(): Any = InvalidMarkup
        }
    }

    fun sanitize(rawHTML: String): String = sanitize(rawHTML.encodeToByteArray()).decodeToString()

    fun sanitize(rawData: ByteArray): ByteArray {
        if (rawData.isEmpty()) throw SanitizeError.EmptyDocument
        if (rawData.size > MAX_DOCUMENT_BYTES) throw SanitizeError.DocumentTooLarge(rawData.size, MAX_DOCUMENT_BYTES)
        if (AO3DownloadURL.strictUtf8(rawData) == null) throw SanitizeError.InvalidUTF8

        val layout = AO3HTMLDownloadRegionScanner.scanDocument(rawData)
        val preface = sanitizeSingleSlice(rawData, layout.prefaceRange, reservedRootID = "preface")
        val chapters = sanitizeChapterRegions(rawData, layout.chapterRegions)
        val afterword = sanitizeSingleSlice(rawData, layout.afterwordRange, reservedRootID = "afterword")
        return assembleDocument(sanitizeLanguageTag(layout.documentLanguage), preface, chapters, afterword)
            .encodeToByteArray()
    }

    // MARK: - Region sanitising

    private fun sanitizeChapterRegions(
        bytes: ByteArray,
        regions: List<AO3HTMLDownloadChapterRegion>
    ): List<String> {
        val chunks = ArrayList<String>(regions.size * 2)
        for (region in regions) {
            val regionByteCount = region.totalByteCount
            if (regionByteCount > MAX_REGION_BYTES) throw SanitizeError.RegionTooLarge(regionByteCount, MAX_REGION_BYTES)
            when (region) {
                is AO3HTMLDownloadChapterRegion.PostedChapter -> {
                    val header = sanitizeFragmentSlice(bytes, region.header.range, reservedRootID = null)
                    val body = sanitizeFragmentSlice(bytes, region.body.range, reservedRootID = null)
                    if (header.isNotEmpty()) chunks.add(header)
                    if (body.isNotEmpty()) chunks.add(body)
                }
                is AO3HTMLDownloadChapterRegion.SingleChapter -> {
                    val heading = sanitizeFragmentSlice(bytes, region.heading.range, reservedRootID = null)
                    val body = sanitizeFragmentSlice(bytes, region.body.range, reservedRootID = null)
                    if (heading.isNotEmpty()) chunks.add(heading)
                    if (body.isNotEmpty()) chunks.add(body)
                }
                is AO3HTMLDownloadChapterRegion.Auxiliary -> {
                    val auxiliary = sanitizeFragmentSlice(bytes, region.child.range, reservedRootID = null)
                    if (auxiliary.isNotEmpty()) chunks.add(auxiliary)
                }
            }
        }
        return chunks
    }

    private fun sanitizeSingleSlice(
        bytes: ByteArray,
        range: AO3HTMLDownloadTokenizer.Span,
        reservedRootID: String?
    ): String {
        if (range.count > MAX_REGION_BYTES) throw SanitizeError.RegionTooLarge(range.count, MAX_REGION_BYTES)
        return sanitizeFragmentSlice(bytes, range, reservedRootID)
    }

    private fun sanitizeFragmentSlice(
        bytes: ByteArray,
        range: AO3HTMLDownloadTokenizer.Span,
        reservedRootID: String?
    ): String {
        val fragment = AO3HTMLDownloadTokenizer.fragment(bytes, range)
        val dirtyBody = Jsoup.parseBodyFragment(fragment).body()
        val cleanBody = Document.createShell("").body()
        copyAllowlistedTree(dirtyBody, cleanBody, reservedRootID)
        return SwiftText.trimWhitespaceAndNewlines(serializedFragment(cleanBody))
    }

    private fun assembleDocument(
        language: String?,
        prefaceXHTML: String,
        chapterRegionsXHTML: List<String>,
        afterwordXHTML: String
    ): String {
        val langAttributes = language?.let { " lang=\"$it\" xml:lang=\"$it\"" } ?: ""
        val chaptersBody = chapterRegionsXHTML.joinToString("\n")
        val chaptersBlock = if (chaptersBody.isEmpty()) {
            "<div class=\"userstuff\" id=\"chapters\"></div>"
        } else {
            "<div class=\"userstuff\" id=\"chapters\">\n$chaptersBody\n</div>"
        }
        return "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Strict//EN\" " +
            "\"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\">\n" +
            "<html xmlns=\"http://www.w3.org/1999/xhtml\"$langAttributes>\n" +
            "<head>\n" +
            "<meta charset=\"utf-8\" />\n" +
            "<meta http-equiv=\"Content-Security-Policy\" content=\"$CONTENT_SECURITY_POLICY\" />\n" +
            "<title>$NEUTRAL_DOCUMENT_TITLE</title>\n" +
            "</head>\n" +
            "<body>\n" +
            "$prefaceXHTML\n" +
            "$chaptersBlock\n" +
            "$afterwordXHTML\n" +
            "</body>\n" +
            "</html>"
    }

    /** Iterative XHTML, so a deep but in-cap region cannot recurse through the library's serialiser. */
    private fun serializedFragment(root: Element): String {
        class Frame(val node: Node?, val close: Element?)

        val output = StringBuilder()
        val stack = ArrayList<Frame>()
        for (child in root.childNodes().asReversed()) stack.add(Frame(child, null))
        while (stack.isNotEmpty()) {
            val frame = stack.removeAt(stack.size - 1)
            val close = frame.close
            if (close != null) {
                output.append("</").append(close.normalName()).append('>')
                continue
            }
            val node = frame.node
            if (node is TextNode) {
                appendEscaped(node.wholeText, output, attribute = false)
                continue
            }
            if (node !is Element) continue
            val tag = node.normalName()
            output.append('<').append(tag)
            val pairs = node.attributes().asList().map { it.key to it.value }.sortedBy { it.first }
            for ((key, value) in pairs) {
                output.append(' ').append(key).append("=\"")
                appendEscaped(value, output, attribute = true)
                output.append('"')
            }
            val children = node.childNodes()
            if (children.isEmpty() && tag in VOID_TAGS) {
                output.append(" />")
                continue
            }
            output.append('>')
            stack.add(Frame(null, node))
            for (child in children.asReversed()) stack.add(Frame(child, null))
        }
        return output.toString()
    }

    private val VOID_TAGS = setOf("br", "col", "hr")

    private fun appendEscaped(value: String, output: StringBuilder, attribute: Boolean) {
        var index = 0
        while (index < value.length) {
            val scalar = value.codePointAt(index)
            index += Character.charCount(scalar)
            // Filter after entity decoding, so raw C0 bytes and numeric references follow the same rule. Keep HTML
            // whitespace.
            if (scalar < 32 && !AO3HTMLDownloadTokenizer.isSpace(scalar.toByte())) continue
            when {
                scalar == '&'.code -> output.append("&amp;")
                scalar == '<'.code -> output.append("&lt;")
                scalar == '>'.code -> output.append("&gt;")
                scalar == '"'.code && attribute -> output.append("&quot;")
                scalar == 0xA0 -> output.append("&#xa0;")
                else -> output.appendCodePoint(scalar)
            }
        }
    }

    // MARK: - Iterative allowlist walk

    private class WalkFrame(
        val sourceChildren: List<Node>,
        var nextIndex: Int,
        val destination: Element,
        val isTopLevelSlice: Boolean,
        /** Depth of `destination` in the cleaned tree. The slice root is 0. */
        val depth: Int
    )

    private fun copyAllowlistedTree(dirtyRoot: Element, cleanRoot: Element, reservedRootID: String?) {
        val stack = arrayListOf(WalkFrame(dirtyRoot.childNodes(), 0, cleanRoot, isTopLevelSlice = true, depth = 0))
        while (stack.isNotEmpty()) {
            val top = stack.last()
            if (top.nextIndex >= top.sourceChildren.size) {
                stack.removeAt(stack.size - 1)
                continue
            }
            val node = top.sourceChildren[top.nextIndex]
            top.nextIndex += 1
            val destination = top.destination
            val isTopLevel = top.isTopLevelSlice

            if (node is TextNode) {
                destination.appendChild(TextNode(node.wholeText))
                continue
            }
            if (node !is Element) continue
            val tag = node.normalName()

            if (tag in DROPPED_SUBTREE_TAGS) continue
            if (tag == "img") {
                appendReplacementForImage(node, destination)
                continue
            }
            if (tag in ALLOWED_TAGS) {
                val childDepth = top.depth + 1
                if (childDepth > MAX_MARKUP_DEPTH) throw SanitizeError.MarkupTooDeep(MAX_MARKUP_DEPTH)
                val allowedRootID = if (isTopLevel) reservedRootID else null
                val cleanAttributes = buildSortedAttributes(node, tag, allowedRootID)
                val cleanElement = Element(Tag.valueOf(tag), "", cleanAttributes)
                destination.appendChild(cleanElement)
                val children = node.childNodes()
                if (children.isNotEmpty()) {
                    stack.add(WalkFrame(children, 0, cleanElement, isTopLevelSlice = false, depth = childDepth))
                }
            } else if (!isTopLevel) {
                // Unknown tags inside an allowlisted parent unwrap so `<font>` keeps its text. At the slice root,
                // unwrapping would hoist a nested `div.meta.group` + `div.userstuff` into `#chapters` and let `decide`
                // replace a previous copy.
                val children = node.childNodes()
                if (children.isNotEmpty()) {
                    stack.add(WalkFrame(children, 0, destination, isTopLevelSlice = false, depth = top.depth))
                }
            }
        }
    }

    private fun appendReplacementForImage(image: Element, destination: Element) {
        val trimmedAlt = SwiftText.trimWhitespaceAndNewlines(image.attr("alt"))
        if (trimmedAlt.isEmpty()) return
        val attributes = Attributes().put("class", MISSING_IMAGE_CLASS)
        val span = Element(Tag.valueOf("span"), "", attributes)
        span.text(trimmedAlt)
        destination.appendChild(span)
    }

    // MARK: - Element and attribute allowlists

    /** `Sanitize::Config::ARCHIVE[:elements]` minus `img` (`sanitizer_config.rb:6-11` @ 212662125). */
    val ALLOWED_TAGS: Set<String> = setOf(
        "a", "abbr", "acronym", "address", "b", "big", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn",
        "div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5",
        "h6", "hr", "i", "ins", "kbd", "li", "ol", "p", "pre", "q", "rp", "rt", "ruby",
        "s", "samp", "small", "span", "strike", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var"
    )

    /** Non-prose, active, form, media and foreign-content elements, dropped with all their children. */
    val DROPPED_SUBTREE_TAGS: Set<String> = setOf(
        "applet", "audio", "base", "button", "canvas", "datalist", "embed", "form",
        "frame", "frameset", "head", "iframe", "input", "link", "marquee", "math",
        "meta", "noembed", "noframes", "noscript", "object", "optgroup", "option",
        "output", "param", "plaintext", "portal", "script", "select", "source", "style", "svg",
        "template", "textarea", "title", "track", "video", "xmp"
    )

    private val GLOBAL_ATTRIBUTES = setOf("align", "class", "dir", "id", "lang", "title")

    private val TAG_ATTRIBUTES: Map<String, Set<String>> = mapOf(
        "a" to setOf("href", "name", "rel"),
        "blockquote" to setOf("cite"),
        "col" to setOf("span", "width"),
        "colgroup" to setOf("span", "width"),
        "details" to setOf("open"),
        "hr" to setOf("align", "width"),
        "ol" to setOf("start", "type"),
        "q" to setOf("cite"),
        "table" to setOf("border", "summary", "width"),
        "td" to setOf("abbr", "axis", "colspan", "height", "rowspan", "width"),
        "th" to setOf("abbr", "axis", "colspan", "height", "rowspan", "scope", "width"),
        "ul" to setOf("type")
    )

    private val RESERVED_TOP_LEVEL_IDS = setOf("preface", "chapters", "afterword")

    private val ARCHIVE_ROUTE_PREFIXES = setOf(
        "admin_posts", "bookmarks", "chapters", "collections", "comments",
        "external_works", "fandoms", "gifts", "languages", "media", "people",
        "series", "skins", "tag_sets", "tags", "users", "works"
    )

    // MARK: - Attribute and link policy

    private fun buildSortedAttributes(element: Element, tag: String, allowedReservedID: String?): Attributes {
        val perTag = TAG_ATTRIBUTES[tag] ?: emptySet()
        val accepted = ArrayList<Pair<String, String>>()
        for (attribute in element.attributes()) {
            val key = attribute.key.lowercase(java.util.Locale.ROOT)
            if (key.startsWith("on") || key == "style" || key.startsWith("data-") ||
                !(key in GLOBAL_ATTRIBUTES || key in perTag)
            ) continue
            sanitizeAttributeValue(key, attribute.value, allowedReservedID)?.let { accepted.add(key to it) }
        }
        accepted.sortBy { it.first }
        val destination = Attributes()
        for ((key, value) in accepted) destination.put(key, value)
        return destination
    }

    private fun sanitizeAttributeValue(key: String, rawValue: String, allowedReservedID: String?): String? =
        when (key) {
            "class" -> sanitizeClassList(rawValue)
            "id" -> {
                // Never turn a padded identifier into a structural endnotes marker.
                if (!isValidIdentifier(rawValue)) {
                    null
                } else if (rawValue.lowercase(java.util.Locale.ROOT) in RESERVED_TOP_LEVEL_IDS &&
                    rawValue != allowedReservedID
                ) {
                    null
                } else {
                    rawValue
                }
            }
            "name" -> SwiftText.trimWhitespaceAndNewlines(rawValue).takeIf(::isValidIdentifier)
            "href", "cite" -> sanitizeLinkTarget(rawValue)
            "open" -> "open"
            "rel" -> sanitizeRelTokens(rawValue)
            "lang" -> sanitizeLanguageTag(rawValue)
            else -> stripControlCharacters(rawValue)
        }

    /**
     * `UserClassSanitizer#valid_class?` (`user_class_sanitizer.rb:30-38` @ 212662125). `kudos-missing-image` is a
     * legal author class, and class selectors match it without regard to case. Keeping any casing would drop that
     * prose from the chapter hash. [appendReplacementForImage] is the only writer of the token.
     */
    private fun sanitizeClassList(rawValue: String): String? {
        val result = StringBuilder()
        val bytes = rawValue.encodeToByteArray()
        var start = 0
        while (start < bytes.size) {
            var end = start
            while (end < bytes.size && !AO3HTMLDownloadTokenizer.isSpace(bytes[end])) end += 1
            val token = bytes.decodeToString(start, end)
            if (isValidIdentifier(token) && token.lowercase(java.util.Locale.ROOT) != MISSING_IMAGE_CLASS) {
                if (result.isNotEmpty()) result.append(' ')
                result.append(token)
            }
            if (end == bytes.size) break
            start = end + 1
        }
        return result.takeIf { it.isNotEmpty() }?.toString()
    }

    private fun sanitizeRelTokens(rawValue: String): String? {
        val tokens = SwiftText.splitOnWhitespace(rawValue)
            .map { it.lowercase(java.util.Locale.ROOT) }
            .filter { token -> token.isNotEmpty() && token.all { it in 'a'..'z' || it == '-' } }
        return if (tokens.isEmpty()) null else tokens.joinToString(" ")
    }

    fun sanitizeLanguageTag(rawValue: String?): String? {
        if (rawValue == null) return null
        val trimmed = SwiftText.trimWhitespaceAndNewlines(rawValue)
        if (trimmed.isEmpty() || SwiftText.characterCount(trimmed) > 35) return null
        val parts = trimmed.split('-')
        val first = parts.first()
        if (SwiftText.characterCount(first) !in 2..8 || !first.all { it in 'A'..'Z' || it in 'a'..'z' }) return null
        for (subtag in parts.drop(1)) {
            if (SwiftText.characterCount(subtag) !in 1..8 ||
                !subtag.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' }
            ) return null
        }
        return trimmed
    }

    private fun isValidIdentifier(value: String): Boolean {
        if (value.isEmpty()) return false
        val first = value[0]
        if (!(first in 'A'..'Z' || first in 'a'..'z')) return false
        for (index in 1 until value.length) {
            val char = value[index]
            val allowed = char in 'A'..'Z' || char in 'a'..'z' || char in '0'..'9' || char == '_' || char == '-'
            if (!allowed) return false
        }
        return true
    }

    private fun stripControlCharacters(rawValue: String): String {
        val output = StringBuilder(rawValue.length)
        var index = 0
        while (index < rawValue.length) {
            val scalar = rawValue.codePointAt(index)
            index += Character.charCount(scalar)
            if (scalar >= 0x20 && scalar != 0x7F) output.appendCodePoint(scalar)
        }
        return output.toString()
    }

    fun sanitizeLinkTarget(rawValue: String): String? {
        val trimmed = SwiftText.trimWhitespaceAndNewlines(rawValue)
        if (trimmed.isEmpty()) return null
        var index = 0
        while (index < trimmed.length) {
            val scalar = trimmed.codePointAt(index)
            if (scalar <= 0x20 || scalar == 0x7F) return null
            index += Character.charCount(scalar)
        }

        if (trimmed.startsWith("#")) {
            return if (SwiftText.characterCount(trimmed) >= 2) trimmed else null
        }

        val scheme = extractURIScheme(trimmed)
        if (scheme != null) {
            if (scheme != "http" && scheme != "https") return null
            val host = AO3DownloadURL.parse(trimmed)?.host
            return if (host.isNullOrEmpty()) null else trimmed
        }

        return if (isAllowedArchivePath(trimmed)) trimmed else null
    }

    private fun extractURIScheme(value: String): String? {
        val scheme = StringBuilder()
        for (byte in value.encodeToByteArray()) {
            val code = byte.toInt() and 0xFF
            if (code == 0x3A) { // ':'
                return if (scheme.isEmpty()) null else scheme.toString().lowercase(java.util.Locale.ROOT)
            }
            if (code == 0x2F || code == 0x3F || code == 0x23) return null
            val isAlpha = code in 0x41..0x5A || code in 0x61..0x7A
            val isContinuation = isAlpha || code in 0x30..0x39 || code == 0x2B || code == 0x2D || code == 0x2E
            if (if (scheme.isEmpty()) !isAlpha else !isContinuation) return null
            scheme.append(code.toChar())
        }
        return null
    }

    private fun isAllowedArchivePath(value: String): Boolean {
        if (!value.startsWith("/") || value.startsWith("//") || '\\' in value) return false
        val components = AO3DownloadURL.parse(value) ?: return false
        if (components.scheme != null || components.host != null) return false

        val rawSegments = components.path.split('/').drop(1)
        val nonEmptySegments = ArrayList<String>()
        for (rawSegment in rawSegments) {
            if (rawSegment == "." || rawSegment == "..") return false
            val decoded = AO3DownloadURL.percentDecoded(rawSegment) ?: rawSegment
            if (decoded == "." || decoded == ".." || '/' in decoded || '\\' in decoded) return false
            if (rawSegment.isNotEmpty()) nonEmptySegments.add(rawSegment)
        }
        val first = nonEmptySegments.firstOrNull() ?: return false
        if (first !in ARCHIVE_ROUTE_PREFIXES) return false
        return nonEmptySegments.size >= 2 || components.encodedQuery != null
    }
}
