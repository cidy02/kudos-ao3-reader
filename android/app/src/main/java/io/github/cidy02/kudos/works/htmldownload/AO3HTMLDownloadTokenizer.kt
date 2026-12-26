package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError

/**
 * iOS `AO3HTMLDownloadTokenizer` (T-676, `Services/AO3HTMLDownloadTokenizer.swift`), ported line for line.
 *
 * The download dialect is deliberately smaller than HTML. Both passes consume the same balanced events, including
 * explicit events for omitted end tags. Offsets refer to the source bytes, so the document pass never builds a full
 * DOM. [fragment] is the only input Jsoup ever sees (where iOS hands the same string to SwiftSoup): missing optional
 * ends are emitted explicitly, and comments, raw text and whole discarded subtrees are removed first, so Jsoup's HTML5
 * tree builder has nothing left to reparent, foster or reconstruct.
 *
 * Pure logic. Not wired into any download (iOS T-674 and T-677 do that).
 */
internal class AO3HTMLDownloadTokenizer private constructor(
    private val bytes: ByteArray,
    start: Int,
    private val limit: Int,
    private val document: Boolean
) {
    /** A byte range `[start, end)` of the source, Swift's `Range<Int>`. */
    data class Span(val start: Int, val end: Int) {
        val count: Int get() = end - start
    }

    class Tag(val name: String) {
        var id: Span? = null
        var classes: Span? = null
        var language: Span? = null
        var xmlLanguage: Span? = null
    }

    sealed interface Event {
        data class Start(val tag: Tag, val source: Span) : Event
        data class End(val name: String, val end: Int) : Event
        data class Text(val source: Span) : Event
    }

    // Each level inherits the active scope. A pop (including an implied end) restores all counters and boundaries
    // without walking the stack.
    private class Level(
        var name: String = "",
        var openLinks: Int = 0,
        var openHeadings: Int = 0,
        var visibleName: String = "",
        var paragraphOpen: Boolean = false,
        var rubyInScope: Boolean = false,
        var item: String? = null,
        var unwrapAnnotation: Boolean = false
    ) {
        fun copy() = Level(name, openLinks, openHeadings, visibleName, paragraphOpen, rubyInScope, item, unwrapAnnotation)

        fun enter(tag: String) {
            name = tag
            when (tag) {
                "a" -> openLinks += 1
                "p" -> paragraphOpen = true
                "ruby" -> rubyInScope = true
                "applet", "caption", "html", "table", "td", "th", "marquee", "object" -> rubyInScope = false
            }
            // SwiftSoup 2.13.5 ignores stray annotation starts. Remove both tokens ourselves, preserving the contents
            // and the effective parent (iOS comment; the same tokens never reach Jsoup either).
            unwrapAnnotation = (tag == "rt" || tag == "rp") && !rubyInScope
            if (!unwrapAnnotation && tag != "font" && tag != "article") {
                visibleName = tag
            }

            // InBody scans back to the nearest special element except address, div and p. Only count boundaries that
            // survive sanitization.
            when (tag) {
                "li", "dt", "dd" -> item = tag
                "h1", "h2", "h3", "h4", "h5", "h6" -> {
                    openHeadings += 1
                    item = null
                }
                "blockquote", "caption", "center", "details", "dl", "figcaption", "figure",
                "ol", "pre", "summary", "table", "td", "th", "ul" -> item = null
            }
        }
    }

    /** iOS `NodeBudget`: limits DOM allocations independently of the byte and nesting limits. */
    class NodeBudget {
        private var remaining = AO3HTMLDownloadSanitizer.MAX_REGION_NODES

        fun consume() {
            if (remaining <= 0) {
                throw SanitizeError.TooManyNodes(AO3HTMLDownloadSanitizer.MAX_REGION_NODES)
            }
            remaining -= 1
        }
    }

    private var cursor: Int = start
    private val stack = ArrayList<Level>()
    private var sawRoot = false
    private var sawHead = false
    private var sawBody = false

    private fun walk(visit: (Event, Int) -> Unit) {
        if (document) {
            skipSpace()
            if (!take(DOCTYPE)) throw SanitizeError.InvalidDocumentShape
        }
        // Charge source starts (including void and discarded tags) and text runs before emitting the fragment. End
        // tags do not allocate nodes.
        val budget = NodeBudget()
        var paramEnd: Int? = null
        while (cursor < limit) {
            val start = cursor
            if (!consume(LT)) {
                while (cursor < limit && bytes[cursor] != LT) cursor += 1
                if ((stack.isEmpty() && document) || (stack.lastOrNull()?.name ?: "") in RESTRICTED_TEXT) {
                    for (index in start until cursor) {
                        if (!isSpace(bytes[index])) throw SanitizeError.InvalidMarkup
                    }
                }
                if (!document) budget.consume()
                visit(Event.Text(Span(start, cursor)), stack.size)
            } else if (take(COMMENT_OPEN_TAIL)) { // !--
                comment()
            } else if (consume(SLASH)) {
                val name = endName()
                // Some legacy object embeds spell the void tag <param></param>.
                if (name == "param" && paramEnd == start) continue
                while (true) {
                    val top = stack.lastOrNull()?.name ?: break
                    if (top == name || !canOmitBeforeEnd(top, name)) break
                    pop(start, visit)
                }
                if (stack.lastOrNull()?.name != name) throw SanitizeError.InvalidMarkup
                pop(cursor, visit)
            } else {
                val tag = openingTag()
                if (!document) budget.consume()
                val name = tag.name
                while (true) {
                    val top = stack.lastOrNull()?.name ?: break
                    if (!canOmitBeforeStart(top, name)) break
                    pop(start, visit)
                }
                validateParent(name)
                // The document includes html, body and landmark wrappers. Each actual region is checked independently
                // at exactly 64.
                val maximum = AO3HTMLDownloadSanitizer.MAX_MARKUP_DEPTH
                if (stack.size >= maximum + (if (document) 8 else 0)) {
                    throw SanitizeError.MarkupTooDeep(maximum)
                }
                val level = stack.lastOrNull()?.copy() ?: Level()
                level.enter(name)
                stack.add(level)
                if (document || !level.unwrapAnnotation) {
                    visit(Event.Start(tag, Span(start, cursor)), stack.size)
                }
                if (name == "param") paramEnd = cursor
                if (name in RAW) {
                    consumeRawEnd(name)
                    pop(cursor, visit)
                } else if (name in VOID) {
                    pop(cursor, visit)
                }
            }
        }
        if (stack.isNotEmpty()) throw SanitizeError.InvalidMarkup
        if (document && !(sawRoot && sawHead && sawBody)) throw SanitizeError.InvalidDocumentShape
    }

    private fun pop(end: Int, visit: (Event, Int) -> Unit) {
        val depth = stack.size
        val level = stack.removeAt(stack.size - 1)
        if (document || !level.unwrapAnnotation) {
            visit(Event.End(level.name, end), depth)
        }
    }

    private fun validateParent(name: String) {
        val scope = stack.lastOrNull() ?: Level()
        val parent = stack.lastOrNull()?.name
        when (name) {
            "html" -> {
                if (!(document && parent == null && !sawRoot)) throw SanitizeError.InvalidDocumentShape
                sawRoot = true
                return
            }
            "head" -> {
                if (!(document && parent == "html" && !sawHead && !sawBody)) throw SanitizeError.InvalidDocumentShape
                sawHead = true
                return
            }
            "body" -> {
                if (!(document && parent == "html" && sawHead && !sawBody)) throw SanitizeError.InvalidDocumentShape
                sawBody = true
                return
            }
        }
        if (name in FORBIDDEN ||
            !(name in AO3HTMLDownloadSanitizer.ALLOWED_TAGS ||
                name in AO3HTMLDownloadSanitizer.DROPPED_SUBTREE_TAGS ||
                name == "img" || name == "font" || name == "article")
        ) throw SanitizeError.InvalidMarkup
        if (document && (parent == null || parent == "html")) throw SanitizeError.InvalidDocumentShape
        if (parent == "head" && name !in HEAD_CHILDREN) throw SanitizeError.InvalidMarkup
        if (parent == "body" && name != "div") throw SanitizeError.InvalidDocumentShape

        // Never let HTML table foster parenting move an element out of a slice. Check both directions, including col
        // and its otherwise implied group.
        when (parent) {
            "table" -> if (!(name in GROUPS || name == "caption" || name == "colgroup")) throw SanitizeError.InvalidMarkup
            "colgroup" -> if (name != "col") throw SanitizeError.InvalidMarkup
            "thead", "tbody", "tfoot" -> if (name != "tr") throw SanitizeError.InvalidMarkup
            "tr" -> if (name !in CELLS) throw SanitizeError.InvalidMarkup
        }
        val valid = when (name) {
            "caption", "colgroup", "thead", "tbody", "tfoot" -> parent == "table"
            "col" -> parent == "colgroup"
            "tr" -> (parent ?: "") in GROUPS
            "td", "th" -> parent == "tr"
            "li" -> scope.item != "li"
            "dt", "dd" -> scope.item != "dt" && scope.item != "dd"
            "option" -> parent == "datalist"
            "rp", "rt" -> !scope.rubyInScope || parent == "ruby"
            "a" -> scope.openLinks == 0
            "h1", "h2", "h3", "h4", "h5", "h6" -> scope.openHeadings == 0 || scope.visibleName !in HEADING_TAGS
            else -> true
        }
        if (!valid) throw SanitizeError.InvalidMarkup
        // A block cannot implicitly unwind formatting inside a paragraph.
        if (name in CLOSES_PARAGRAPH && scope.paragraphOpen) throw SanitizeError.InvalidMarkup
    }

    // MARK: - Strict byte grammar

    private fun skipSpace() {
        while (cursor < limit && isSpace(bytes[cursor])) cursor += 1
    }

    private fun consume(byte: Byte): Boolean {
        if (cursor >= limit || bytes[cursor] != byte) return false
        cursor += 1
        return true
    }

    private fun take(pattern: ByteArray): Boolean {
        if (pattern.size > limit - cursor) return false
        for (index in pattern.indices) {
            if (bytes[cursor + index] != pattern[index]) return false
        }
        cursor += pattern.size
        return true
    }

    private fun comment() {
        // A comment cannot start with > or ->, or contain an internal --.
        if (consume(GT) || take(DASH_GT)) throw SanitizeError.InvalidMarkup
        while (cursor < limit) {
            if (bytes[cursor] == DASH && take(DASH_DASH)) {
                if (!consume(GT)) throw SanitizeError.InvalidMarkup
                return
            }
            cursor += 1
        }
        throw SanitizeError.InvalidMarkup
    }

    private fun readName(attribute: Boolean = false): String {
        val start = cursor
        if (cursor >= limit || !isLetter(bytes[cursor])) throw SanitizeError.InvalidMarkup
        while (cursor < limit) {
            val byte = bytes[cursor]
            val accepted = isLetter(byte) || byte in DIGIT_0..DIGIT_9 ||
                (attribute && (byte == DASH || byte == COLON || byte == UNDERSCORE))
            if (!accepted) break
            cursor += 1
        }
        // Bound every tag held on the stack and every attribute lookup.
        if (cursor - start > 64) throw SanitizeError.InvalidMarkup
        return asciiLowercase(bytes, start, cursor)
    }

    private fun endName(): String {
        val name = readName()
        skipSpace()
        if (!consume(GT)) throw SanitizeError.InvalidMarkup
        return name
    }

    private fun consumeRawEnd(name: String) {
        // AO3 escapes literal < in the title. Reject nested markup and ambiguous raw text rather than passing it to
        // the parser's context-dependent lexer.
        while (cursor < limit && bytes[cursor] != LT) cursor += 1
        if (!take(END_TAG_OPEN) || endName() != name) throw SanitizeError.InvalidMarkup
    }

    private fun openingTag(): Tag {
        val tag = Tag(readName())
        val seen = HashSet<String>()
        while (cursor < limit) {
            val separator = cursor
            skipSpace()
            if (consume(GT)) return tag
            if (consume(SLASH)) {
                if (tag.name !in VOID || !consume(GT)) throw SanitizeError.InvalidMarkup
                return tag
            }
            if (cursor <= separator) throw SanitizeError.InvalidMarkup
            val key = readName(attribute = true)
            if (seen.size >= 64 || !seen.add(key)) throw SanitizeError.InvalidMarkup
            skipSpace()
            if (!consume(EQUALS)) throw SanitizeError.InvalidMarkup
            skipSpace()
            if (cursor >= limit || (bytes[cursor] != DOUBLE_QUOTE && bytes[cursor] != SINGLE_QUOTE)) {
                throw SanitizeError.InvalidMarkup
            }
            val quote = bytes[cursor]
            cursor += 1
            val start = cursor
            while (cursor < limit && bytes[cursor] != quote) {
                if (bytes[cursor] == NUL) throw SanitizeError.InvalidMarkup
                cursor += 1
            }
            val range = Span(start, cursor)
            if (!consume(quote)) throw SanitizeError.InvalidMarkup
            when (key) {
                "id" -> tag.id = range
                "class" -> tag.classes = range
                "lang" -> tag.language = range
                "xml:lang" -> tag.xmlLanguage = range
            }
        }
        throw SanitizeError.InvalidMarkup
    }

    companion object {
        private val DOCTYPE =
            """<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">"""
                .encodeToByteArray()
        private val VOID = setOf(
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
        )
        private val RAW = setOf(
            "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"
        )
        private val FORBIDDEN = setOf(
            "select", "svg", "math", "template", "form", "frameset", "frame", "plaintext"
        )
        val CLOSES_PARAGRAPH = setOf(
            "address", "article", "blockquote", "center", "dd", "details", "div", "dl", "dt",
            "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "li", "ol",
            "p", "pre", "summary", "table", "ul"
        )
        private val HEADING_TAGS = setOf("h1", "h2", "h3", "h4", "h5", "h6")
        private val GROUPS = setOf("tbody", "thead", "tfoot")
        private val CELLS = setOf("td", "th")
        private val RESTRICTED_TEXT = setOf(
            "html", "head", "body", "table", "colgroup", "thead", "tbody", "tfoot", "tr"
        )
        private val HEAD_CHILDREN = setOf("title", "style", "meta", "script", "link", "base")

        private const val NUL: Byte = 0
        private const val DOUBLE_QUOTE: Byte = 34
        private const val SINGLE_QUOTE: Byte = 39
        private const val DASH: Byte = 45
        private const val SLASH: Byte = 47
        private const val DIGIT_0: Byte = 48
        private const val DIGIT_9: Byte = 57
        private const val COLON: Byte = 58
        private const val LT: Byte = 60
        private const val EQUALS: Byte = 61
        private const val GT: Byte = 62
        private const val UNDERSCORE: Byte = 95
        private val COMMENT_OPEN_TAIL = byteArrayOf(33, 45, 45)
        private val DASH_GT = byteArrayOf(45, 62)
        private val DASH_DASH = byteArrayOf(45, 45)
        private val END_TAG_OPEN = byteArrayOf(60, 47)

        fun scanDocument(bytes: ByteArray, visit: (Event, Int) -> Unit) {
            AO3HTMLDownloadTokenizer(bytes, 0, bytes.size, document = true).walk(visit)
        }

        /**
         * The only input to the HTML parser. Emit missing optional ends explicitly and remove comments, raw text and
         * whole discarded subtrees before parsing.
         */
        fun fragment(bytes: ByteArray, range: Span): String {
            val scanner = AO3HTMLDownloadTokenizer(bytes, range.start, range.end, document = false)
            val output = java.io.ByteArrayOutputStream(range.count)
            var skipDepth: Int? = null
            scanner.walk { event, depth ->
                val skipped = skipDepth
                if (skipped != null) {
                    if (event is Event.End && depth == skipped) skipDepth = null
                    return@walk
                }
                when (event) {
                    is Event.Start -> {
                        if (event.tag.name in AO3HTMLDownloadSanitizer.DROPPED_SUBTREE_TAGS) {
                            skipDepth = depth
                        } else {
                            output.write(bytes, event.source.start, event.source.count)
                        }
                    }
                    is Event.End -> {
                        if (event.name !in VOID) {
                            output.write("</${event.name}>".encodeToByteArray())
                        }
                    }
                    is Event.Text -> output.write(bytes, event.source.start, event.source.count)
                }
            }
            return output.toByteArray().decodeToString()
        }

        fun fragment(bytes: ByteArray): String = fragment(bytes, Span(0, bytes.size))

        private fun canOmitBeforeStart(top: String, name: String): Boolean = when (top) {
            "p" -> name in CLOSES_PARAGRAPH
            "li", "tr", "option" -> top == name
            "dt", "dd" -> name == "dt" || name == "dd"
            "td", "th" -> name in CELLS || name == "tr"
            else -> false
        }

        private fun canOmitBeforeEnd(top: String, name: String): Boolean = when (top) {
            "p" -> true
            "li" -> name == "ul" || name == "ol"
            "dt", "dd" -> name == "dl"
            "option" -> name == "datalist"
            "td", "th" -> name == "tr" || name in GROUPS
            "tr" -> name in GROUPS
            else -> false
        }

        private fun isLetter(byte: Byte): Boolean = byte in 65..90 || byte in 97..122

        /** HTML whitespace: space, tab, LF, CR, form feed. */
        fun isSpace(byte: Byte): Boolean =
            byte == 32.toByte() || byte == 9.toByte() || byte == 10.toByte() || byte == 13.toByte() || byte == 12.toByte()

        private fun asciiLowercase(bytes: ByteArray, start: Int, end: Int): String {
            val chars = CharArray(end - start)
            for (index in start until end) {
                val byte = bytes[index].toInt()
                chars[index - start] = (if (byte in 65..90) byte + 32 else byte).toChar()
            }
            return String(chars)
        }
    }
}
