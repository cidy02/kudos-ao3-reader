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
        val spineIndex: Int,
        /** 1-based story-chapter numbers (never raw spine positions). */
        val storyChapter: Int,
        val nextSpineIndex: Int,
        val nextStoryChapter: Int
    )

    /**
     * The end-of-chapter state for the spine item whose trailing edge is on screen, or null.
     * Only a real story chapter with another story chapter after it qualifies: Preface,
     * Summary, a lone Afterword, and the publication's final page (the end-of-work card's)
     * never do.
     */
    fun chapterEnd(endingSpineIndex: Int?, sections: List<ReaderSection>): ChapterEnd? {
        val index = endingSpineIndex ?: return null
        if (index !in sections.indices) return null
        val section = sections[index]
        if (section.kind != ReaderSectionKind.CHAPTER) return null
        val story = section.storyChapterIndex ?: return null
        val next = sections.drop(index + 1).firstOrNull { it.kind == ReaderSectionKind.CHAPTER } ?: return null
        val nextStory = next.storyChapterIndex ?: return null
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
     * "Chapter 7 of 20 · 12 posted · or keep swiping to read on". "Posted" appears only for
     * a work still in progress (total known and larger than the posted count).
     */
    fun footer(chapter: Int, totalChapters: Int?, postedChapters: Int): String {
        val parts = mutableListOf(totalChapters?.let { "Chapter $chapter of $it" } ?: "Chapter $chapter")
        if (totalChapters != null && postedChapters > 0 && postedChapters < totalChapters) {
            parts += "$postedChapters posted"
        }
        parts += "or keep swiping to read on"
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
        val ao3 = doc.select("[id^=endnotes], div.end.notes, div.endnotes").first()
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
