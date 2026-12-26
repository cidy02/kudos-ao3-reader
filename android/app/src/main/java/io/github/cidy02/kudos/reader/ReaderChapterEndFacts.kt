package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.works.detail.WorkDetailDates
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element

/**
 * Pure logic and copy for the reader's end-of-chapter card (iOS `ReaderChapterEndFacts`,
 * Reader-ChapterEnd, T-554) and the caught-up line on the end-of-work card (Reader-CaughtUp).
 */
object ReaderChapterEndFacts {
    /** A chapter whose last page is on screen, and the chapter a swipe turns to. */
    data class ChapterEnd(
        /** The chapter's last spine item: the one whose end is on screen and holds the end note. */
        val spineIndex: Int,
        /** 1-based story-chapter numbers (never raw spine positions). */
        val storyChapter: Int,
        /** Always [spineIndex] + 1: the next story chapter's listed item. */
        val nextSpineIndex: Int,
        val nextStoryChapter: Int
    )

    /**
     * The end-of-chapter state for the spine item whose trailing edge is on screen, or null.
     * Only a real story chapter with another story chapter after it qualifies: Preface,
     * Summary, a lone Afterword, and the publication's final page (the end-of-work card's)
     * never do.
     *
     * READ-18 fix round 1 (differs from iOS, see the review note): a chapter runs from its TOC-listed
     * spine item through every unlisted ([ReaderSectionKind.OTHER]) item after it, so a chapter
     * split across files (Calibre's `_split_` parts, an imported EPUB whose TOC lists only some
     * files) or an unlisted interlude reads as that chapter's text. Its end is the last spine item
     * before the next story chapter's listed item, and the card goes on to that very next item, so
     * going forward from the card never skips a spine item. iOS takes the next chapter anywhere
     * after the item and jumps over what lies between.
     */
    fun chapterEnd(endingSpineIndex: Int?, sections: List<ReaderSection>): ChapterEnd? {
        val index = endingSpineIndex ?: return null
        if (index !in sections.indices) return null
        // The next spine item must itself start a story chapter: an untitled continuation means the
        // chapter goes on, and back matter (or the publication's end) means no chapter follows.
        val next = sections.getOrNull(index + 1) ?: return null
        if (next.kind != ReaderSectionKind.CHAPTER) return null
        val nextStory = next.storyChapterIndex ?: return null
        val owner = (index downTo 0).firstNotNullOfOrNull { i ->
            sections[i].takeIf { it.kind != ReaderSectionKind.OTHER }
        } ?: return null
        if (owner.kind != ReaderSectionKind.CHAPTER) return null
        val story = owner.storyChapterIndex ?: return null
        return ChapterEnd(index, story, next.spineIndex, nextStory)
    }

    fun heading(chapter: Int): String = "End of Chapter $chapter"

    /**
     * "Chapter 8: The Tide Table"; the section's own title when it already says "Chapter",
     * "Chapter 8" when the EPUB gave no title.
     */
    fun nextChapterTitle(number: Int, sectionTitle: String): String {
        val title = sectionTitle.trim()
        if (title.isEmpty()) return "Chapter $number"
        if (title.lowercase(Locale.ROOT).startsWith("chapter")) return title
        return "Chapter $number: $title"
    }

    /**
     * "About 15 min" for the next chapter, from the work's per-chapter word counts. Null when
     * the counts are missing or do not line up with the story chapters (never a guess).
     */
    fun nextChapterTime(chapterWordCounts: List<Int>, storyChapterTotal: Int, nextStoryChapter: Int): String? {
        if (chapterWordCounts.size != storyChapterTotal) return null
        val count = chapterWordCounts.getOrNull(nextStoryChapter - 1) ?: return null
        val estimate = ReaderEndOfWorkFacts.queueReadingTimeEstimate(count) ?: return null
        return estimate.replaceFirstChar { it.uppercaseChar() }
    }

    /**
     * "Chapter 7 of 20 · 12 posted" (iOS T-END1). "Posted" appears only for a work still in
     * progress (total unknown or larger than the posted count).
     */
    fun footer(chapter: Int, totalChapters: Int?, postedChapters: Int): String {
        val parts = mutableListOf(totalChapters?.let { "Chapter $chapter of $it" } ?: "Chapter $chapter")
        if (postedChapters > 0 && (totalChapters == null || postedChapters < totalChapters)) {
            parts += "$postedChapters posted"
        }
        return parts.joinToString(" · ")
    }

    /**
     * "Chapter 15 of 30 is the latest · updated Nov 3, 2026". AO3 gives a date, not a time, so
     * the line says "updated <date>" and never invents "2 h ago". Null with no posted count.
     */
    fun latestChapterLine(
        postedChapters: Int,
        totalChapters: Int?,
        updated: String,
        copyBehind: Boolean = false,
        locale: Locale = Locale.getDefault()
    ): String? {
        if (postedChapters <= 0) return null
        var line = totalChapters?.let { "Chapter $postedChapters of $it is the latest" }
            ?: "Chapter $postedChapters is the latest"
        if (copyBehind) line = "New chapters on AO3 · $line"
        val date = updated.trim()
        if (date.isNotEmpty()) line += " · updated ${WorkDetailDates.displayAbbreviatedDate(date, locale)}"
        return line
    }

    /**
     * True when AO3 has posted more chapters than the downloaded EPUB holds, so the end of
     * the book is the end of this copy, not "caught up". Unknown counts never claim it.
     */
    fun isCopyBehind(postedChapters: Int, epubStoryChapters: Int): Boolean =
        epubStoryChapters > 0 && postedChapters > epubStoryChapters

    /** iOS `SavedWork.chapterWordCounts`: the stored JSON `[Int]`, or empty when absent or malformed. */
    fun chapterWordCounts(json: String): List<Int> {
        if (json.isBlank()) return emptyList()
        val array = runCatching { Json.parseToJsonElement(json) }.getOrNull() as? JsonArray ?: return emptyList()
        val counts = array.map { (it as? JsonPrimitive)?.takeIf { p -> !p.isString }?.intOrNull ?: return emptyList() }
        return counts
    }

    /** Largest chapter source the optional note preview will parse. */
    const val MAX_NOTE_SOURCE_BYTES = 2_000_000

    /** The extracted author's end note plus which markup produced it. */
    data class EndNoteMatch(val text: String, val isConvertedAside: Boolean)

    /**
     * The author's end note from one chapter's XHTML, or null when the chapter has none (the
     * card then leaves the note out). Same AO3 markers the word counter strips as apparatus.
     */
    fun endNote(fromChapterXHTML: String): String? = endNoteMatch(fromChapterXHTML)?.text

    /**
     * Extracts the author's end note and whether it came from a converted work's trailing
     * `<aside class="author-note">` rather than an AO3 end-notes block.
     */
    fun endNoteMatch(xhtml: String): EndNoteMatch? {
        if (xhtml.isEmpty() || xhtml.toByteArray(Charsets.UTF_8).size > MAX_NOTE_SOURCE_BYTES) return null
        val doc = runCatching { Jsoup.parse(xhtml) }.getOrNull() ?: return null
        val ao3 = doc.select(AO3_END_NOTE_SELECTOR).first()
        val container: Element
        val isConvertedAside: Boolean
        if (ao3 != null) {
            container = ao3
            isConvertedAside = false
        } else {
            container = convertedTrailingNote(doc) ?: return null
            isConvertedAside = true
        }
        val quote = container.select("blockquote.userstuff, blockquote").first()
        val cleaned = (quote ?: container).text().trim()
        // A bare "End Notes:" heading with no body is not a note.
        val heading = cleaned.lowercase(Locale.ROOT).trim { it == ':' || it == ' ' }
        if (cleaned.isEmpty() || heading in setOf("notes", "end notes", "endnotes")) return null
        return EndNoteMatch(cleaned, isConvertedAside)
    }

    /**
     * AO3's trailing end-note block. The card's preview and the page's hide rule both use this
     * selector, so they agree on which block it is (iOS `ao3EndNoteSelector`).
     */
    const val AO3_END_NOTE_SELECTOR = "[id^=endnotes], div.end.notes, div.endnotes"

    /** iOS `ao3EndNoteHideRule`. */
    const val AO3_END_NOTE_HIDE_RULE =
        "[id^=\"endnotes\"], div.end.notes, div.endnotes { display: none !important; }"

    /**
     * iOS `trailingEndNoteMarker`: written onto the one trailing `<aside class="author-note">`
     * [endNote] returns, so the hide rule never matches an opening aside in another parent.
     */
    const val TRAILING_END_NOTE_MARKER = "data-kudos-trailing-endnote"

    /** iOS `convertedTrailingEndNoteHideRule`. */
    const val CONVERTED_TRAILING_END_NOTE_HIDE_RULE = "[$TRAILING_END_NOTE_MARKER] { display: none !important; }"

    private const val HIDE_STYLE_ID = "kudos-hide-trailing-endnote"

    /**
     * iOS `servedChapterXHTML` (T-END1): the XHTML the navigator is served for one chapter. When
     * [hideTrailingEndNote] is true and this chapter has the note the card shows, the trailing
     * block is `display: none` and the text stays in the file (Find and Read Aloud still see it).
     * Otherwise the text comes back unchanged.
     */
    fun servedChapterXHTML(xhtml: String, hideTrailingEndNote: Boolean): String {
        if (!hideTrailingEndNote) return xhtml
        val note = endNoteMatch(xhtml) ?: return xhtml
        val marked = if (note.isConvertedAside) markingTrailingAside(xhtml) else xhtml
        val rule = if (note.isConvertedAside) CONVERTED_TRAILING_END_NOTE_HIDE_RULE else AO3_END_NOTE_HIDE_RULE
        return injectingHideStyle(rule, marked)
    }

    /** Writes the marker onto the last `aside.author-note` open tag only; nothing else is re-serialized. */
    private fun markingTrailingAside(xhtml: String): String {
        val tag = lastAuthorNoteAsideOpenTag(xhtml) ?: return xhtml
        if (xhtml.substring(tag.first, tag.last + 1).contains(TRAILING_END_NOTE_MARKER, ignoreCase = true)) return xhtml
        val insertAt = tag.last + 1
        return xhtml.substring(0, insertAt) + " $TRAILING_END_NOTE_MARKER=\"\"" + xhtml.substring(insertAt)
    }

    /**
     * The last `<aside class="…author-note…">` open tag, from `<` up to but not including `>`. An
     * aside inside `<!-- -->` is not an element (Jsoup drops it), so it is never the one marked.
     */
    private fun lastAuthorNoteAsideOpenTag(xhtml: String): IntRange? {
        var search = 0
        var last: IntRange? = null
        while (search < xhtml.length) {
            val comment = xhtml.indexOf("<!--", search)
            val aside = xhtml.indexOf("<aside", search, ignoreCase = true)
            if (comment >= 0 && (aside < 0 || comment < aside)) {
                val end = xhtml.indexOf("-->", comment + 4)
                if (end < 0) break
                search = end + 3
                continue
            }
            if (aside < 0) break
            val nameEnd = aside + "<aside".length
            if (nameEnd < xhtml.length) {
                val next = xhtml[nameEnd]
                if (next != '>' && next != '/' && !next.isWhitespace()) {
                    search = nameEnd
                    continue
                }
            }
            val end = openTagEnd(xhtml, nameEnd) ?: break
            if (tagHasClass(xhtml.substring(aside, end), "author-note")) last = aside until end
            search = end + 1
        }
        return last
    }

    private fun openTagEnd(xhtml: String, from: Int): Int? {
        var quote: Char? = null
        var cursor = from
        while (cursor < xhtml.length) {
            val character = xhtml[cursor]
            val open = quote
            if (open != null) {
                if (character == open) quote = null
            } else if (character == '"' || character == '\'') {
                quote = character
            } else if (character == '>') {
                return cursor
            }
            cursor++
        }
        return null
    }

    /** A quoted `class` attribute holding [token]; `class=foo` inside another attribute is not it. */
    private fun tagHasClass(tag: String, token: String): Boolean {
        var cursor = 0
        while (cursor < tag.length) {
            val key = tag.indexOf("class", cursor, ignoreCase = true)
            if (key < 0) return false
            val keyEnd = key + "class".length
            if (key > 0) {
                val previous = tag[key - 1]
                if (previous.isLetterOrDigit() || previous == '-' || previous == '_') {
                    cursor = keyEnd
                    continue
                }
            }
            var valueStart = keyEnd
            while (valueStart < tag.length && tag[valueStart].isWhitespace()) valueStart++
            if (valueStart >= tag.length || tag[valueStart] != '=') {
                cursor = keyEnd
                continue
            }
            valueStart++
            while (valueStart < tag.length && tag[valueStart].isWhitespace()) valueStart++
            if (valueStart >= tag.length || (tag[valueStart] != '"' && tag[valueStart] != '\'')) {
                cursor = valueStart
                continue
            }
            val quote = tag[valueStart]
            val tokensStart = valueStart + 1
            val tokensEnd = tag.indexOf(quote, tokensStart)
            if (tokensEnd < 0) return false
            val tokens = tag.substring(tokensStart, tokensEnd).split(Regex("\\s+")).filter { it.isNotEmpty() }
            if (tokens.any { it.equals(token, ignoreCase = true) }) return true
            cursor = tokensEnd + 1
        }
        return false
    }

    /**
     * Inserts the hide rule without rewriting the rest of the chapter. Before `</head>` when one sits
     * above `</body>`, otherwise before `</body>` or `</html>`; never after `</html>`. A fragment
     * with no close tag is left alone, and a chapter already served is not served twice.
     */
    private fun injectingHideStyle(css: String, xhtml: String): String {
        if (xhtml.contains("id=\"$HIDE_STYLE_ID\"")) return xhtml
        val anchor = hideStyleInsertionPoint(xhtml) ?: return xhtml
        val style = "<style id=\"$HIDE_STYLE_ID\">$css</style>"
        return xhtml.substring(0, anchor) + style + xhtml.substring(anchor)
    }

    private fun hideStyleInsertionPoint(xhtml: String): Int? {
        val body = xhtml.lastIndexOf("</body>", ignoreCase = true)
        if (body >= 0) {
            val head = xhtml.lastIndexOf("</head>", startIndex = body, ignoreCase = true)
            return if (head >= 0) head else body
        }
        val html = xhtml.lastIndexOf("</html>", ignoreCase = true)
        return if (html >= 0) html else null
    }

    /**
     * A converted (imported) work's author note sits in `<aside class="author-note">`. Only one
     * that trails the text counts as an end note: a leading note is the chapter's opening note.
     */
    private fun convertedTrailingNote(doc: Document): Element? {
        val last = doc.select("aside.author-note").lastOrNull() ?: return null
        val parent = last.parent() ?: return null
        if (parent.children().size <= 1) return null
        return if (last.nextElementSibling() == null) last else null
    }
}
