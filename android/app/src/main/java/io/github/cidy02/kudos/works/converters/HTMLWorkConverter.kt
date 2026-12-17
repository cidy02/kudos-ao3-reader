package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.files.TextDecoding
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.safety.Cleaner
import org.jsoup.safety.Safelist

/**
 * HTML → EPUB (iOS `HTMLWorkConverter` + `HTMLWorkSanitizer`).
 *
 * Chapters come from the first shape that fits, as on iOS: AO3's own download
 * (`#chapters div.chapter`), a saved fanfiction.net page (`#storytext`), a page with
 * two or more `h1`/`h2` headings, and otherwise the whole body as one chapter. The
 * page's title, author, summary, language, AO3 link and tags become EPUB metadata.
 *
 * Sanitisation is a hard prerequisite, not a nicety: the reader renders this in
 * a WebView, so unsanitised imported HTML is a stored-XSS vector. Everything
 * goes through Jsoup's allowlist, with remote images stripped so opening a work
 * can't phone home.
 *
 * Output uses XML syntax so void elements (`br`, `hr`, `col`) serialise as
 * self-closing tags (`<br />`) and the chapter stays well-formed XHTML for
 * strict EPUB parsers — same rationale as iOS `HTMLWorkSanitizer`.
 *
 * Author's notes: AO3 download markup labels notes as `div.notes` /
 * `div.end.notes` / etc. Those containers are rewritten to
 * `<aside class="author-note">` before cleaning (iOS
 * `HTMLWorkSanitizer.markingAuthorNotes`), so the EPUB ships the same class the
 * stylesheet and reader style. Structural only — no text heuristics here.
 */
class HTMLWorkConverter {

    /** iOS `HTMLWorkConverter.Result`: what a converted document states about itself, and its chapters. */
    data class Result(val metadata: EpubBuilder.Metadata, val chapters: List<EpubBuilder.Chapter>)

    /** [title] is the fallback when the page states no usable title (iOS passes the file name). */
    fun convert(title: String, bytes: ByteArray): ByteArray? {
        val raw = TextDecoding.decode(bytes) ?: return null
        val result = convertHtml(raw, title) ?: return null
        return EpubBuilder.archive(result.metadata, result.chapters)
    }

    /**
     * iOS `HTMLWorkConverter.convert(html:fallbackTitle:)`: metadata plus chapters, or null
     * when nothing readable is left after sanitising (iOS throws `noChapters`).
     */
    fun convertHtml(html: String, fallbackTitle: String): Result? {
        val document = Jsoup.parse(html)
        val metadata = readMetadata(document, fallbackTitle)
        val chapters = readChapters(document, metadata.title)
        return if (chapters.isEmpty()) null else Result(metadata, chapters)
    }

    /**
     * The whole body as one sanitised fragment (iOS `wholeBodyChapter`'s body), with AO3
     * note containers marked as author's notes.
     */
    fun sanitizedBody(rawHtml: String): String = Jsoup.parse(rawHtml).body()?.let(::fragment).orEmpty()

    /** Title from the document, for imports that don't carry a useful file name. */
    fun titleFrom(rawHtml: String): String? {
        val document = Jsoup.parse(rawHtml)
        return sequenceOf(
            document.selectFirst("#workskin .title"),
            document.selectFirst("h1.title"),
            document.selectFirst("title")
        ).firstNotNullOfOrNull { it?.text()?.trim()?.takeIf(String::isNotEmpty) }
    }

    // Metadata (iOS `readMetadata`): the selectors iOS's EPUB metadata scanner uses, so an AO3
    // download is understood the same way whichever door it comes in through.

    private fun readMetadata(document: Document, fallbackTitle: String): EpubBuilder.Metadata {
        val title = firstText(document, "h1.title", "h2.title", ".preface .title", "title", "h1")
        val author = firstText(document, "h3.byline a[rel=author]", "h3.byline a", ".byline a[rel=author]", ".byline")
        val summary = firstText(document, ".summary blockquote", "blockquote.userstuff", "div.summary", "section.summary")
        // AO3 stamps the work URL into its own downloads; it lets a converted file keep its AO3 identity.
        val sourceUrl = AO3_WORK_URL.find(document.html())?.groupValues?.get(1)
            ?.let { "https://archiveofourown.org/works/$it" }
            .orEmpty()
        return EpubBuilder.Metadata(
            title = cleanedTitle(title, fallbackTitle),
            author = author,
            summary = summary,
            language = document.selectFirst("html")?.attr("lang")?.takeIf(String::isNotEmpty) ?: "en",
            sourceUrl = sourceUrl,
            subjects = subjects(document)
        )
    }

    /** Strips the archive's suffix but keeps the rest: guessing where the author starts loses titles. */
    private fun cleanedTitle(raw: String, fallback: String): String {
        var title = raw.trim()
        for (suffix in TITLE_SUFFIXES) {
            if (title.endsWith(suffix)) title = title.dropLast(suffix.length)
        }
        title = title.trim()
        return title.ifEmpty { fallback }
    }

    /** AO3 tag names as flat `dc:subject` entries; the importer re-splits them where it can. */
    private fun subjects(document: Document): List<String> {
        val seen = mutableSetOf<String>()
        return document.select("dd.tags a, dd a.tag, .tags a.tag").mapNotNull { tag ->
            val text = tag.text().trim()
            text.takeIf {
                it.isNotEmpty() && it.graphemeLength() <= 100 && seen.add(it.lowercase())
            }
        }
    }

    // Chapters (iOS `readChapters`): most specific first. Each strategy returns null when the
    // page isn't that shape, so the chain degrades to one chapter rather than to a failure.

    private fun readChapters(document: Document, workTitle: String): List<EpubBuilder.Chapter> =
        ao3Chapters(document)
            ?: fanfictionNetChapter(document, workTitle)
            ?: headingChapters(document)
            ?: wholeBodyChapter(document, workTitle)

    /** AO3's HTML download: `#chapters div.chapter`, each with its own heading. */
    private fun ao3Chapters(document: Document): List<EpubBuilder.Chapter>? {
        val divisions = document.select("#chapters div.chapter")
        val first = divisions.firstOrNull() ?: return null
        if (divisions.size <= 1 && first.text().isEmpty()) return null
        val chapters = divisions.mapIndexedNotNull { index, division ->
            val heading = firstText(division, "h2.heading", "h2", "h3.title", "h3")
            val body = fragment(division)
            if (body.isEmpty()) null
            else EpubBuilder.Chapter(heading.ifEmpty { "Chapter ${index + 1}" }, body)
        }
        return chapters.ifEmpty { null }
    }

    /** A saved fanfiction.net page: one chapter per saved page, named by the chapter picker. */
    private fun fanfictionNetChapter(document: Document, workTitle: String): List<EpubBuilder.Chapter>? {
        val storyText = document.selectFirst("#storytext, #storycontent") ?: return null
        val body = fragment(storyText)
        if (body.isEmpty()) return null
        val selected = firstText(document, "#chap_select option[selected]")
        return listOf(EpubBuilder.Chapter(selected.ifEmpty { workTitle }, body))
    }

    /**
     * One long page with headings (a pasted-together doc, a manual "all chapters" save). Only
     * with at least two `h1`/`h2`, since one heading is just a title. Like iOS, a heading's
     * chapter is its following siblings up to the next heading, and these chapters are not
     * passed through author's-note marking.
     */
    private fun headingChapters(document: Document): List<EpubBuilder.Chapter>? {
        val body = document.body() ?: return null
        val headings = body.select("h1, h2")
        if (headings.size < 2) return null
        val chapters = headings.mapIndexedNotNull { index, heading ->
            val title = heading.text().trim()
            val siblings = mutableListOf<Element>()
            var cursor: Element? = heading.nextElementSibling()
            while (cursor != null) {
                val element: Element = cursor
                if (headings.any { it === element }) break
                siblings.add(element)
                cursor = element.nextElementSibling()
            }
            val fragment = sanitizedFragment(siblings.joinToString("\n") { it.outerHtml() })
            if (fragment.isEmpty()) null
            else EpubBuilder.Chapter(title.ifEmpty { "Chapter ${index + 1}" }, fragment)
        }
        return if (chapters.size >= 2) chapters else null
    }

    private fun wholeBodyChapter(document: Document, workTitle: String): List<EpubBuilder.Chapter> {
        val body = document.body() ?: return emptyList()
        val fragment = fragment(body)
        if (fragment.isEmpty()) return emptyList()
        return listOf(EpubBuilder.Chapter(workTitle.ifEmpty { "Chapter 1" }, fragment))
    }

    private fun firstText(element: Element, vararg selectors: String): String = selectors.firstNotNullOfOrNull {
        element.selectFirst(it)?.text()?.trim()?.takeIf(String::isNotEmpty)
    }.orEmpty()

    /**
     * iOS `HTMLWorkSanitizer.fragment(of:)`: [element]'s children, author's notes marked, sanitised.
     * Marks a copy, so the document the metadata and later strategies read is never changed.
     */
    private fun fragment(element: Element): String {
        val copy = element.clone()
        markAuthorNotes(copy)
        return sanitizedFragment(copy.html())
    }

    /**
     * Allowlist clean, serialised as XHTML so void elements close (`<br />`) and the chapter
     * stays well-formed for strict EPUB parsers. A fragment with no text left (a JS-rendered
     * page, say) comes back empty, which callers treat as "no readable text".
     */
    private fun sanitizedFragment(rawHtml: String): String {
        val clean = Cleaner(bodySafelist()).clean(Jsoup.parseBodyFragment(rawHtml, ""))
        // A fresh OutputSettings per call: it carries a lazily-prepared charset encoder and
        // is not thread-safe.
        clean.outputSettings(
            Document.OutputSettings().syntax(Document.OutputSettings.Syntax.xml).prettyPrint(false)
        )
        val body = clean.body()
        return if (body.text().isBlank()) "" else body.html().trim()
    }

    /**
     * Rewrites AO3 note containers into `<aside class="author-note">` so the
     * reader has one class to style regardless of import path. Mutates [region]
     * in place; callers only read [region.html] afterwards.
     *
     * `.summary` is deliberately absent: a work summary is metadata, not
     * apparatus inside the prose (iOS same omission).
     */
    internal fun markAuthorNotes(region: Element) {
        val notes = AUTHOR_NOTE_SELECTORS
            .flatMap { region.select(it) }
            .distinct()
        for (note in notes) {
            note.tagName("aside")
            note.attr("class", "author-note")
            note.attr("epub:type", "note")
        }
    }

    private companion object {
        val TITLE_SUFFIXES = listOf(" [Archive of Our Own]", " | Archive of Our Own", " | FanFiction")

        val AO3_WORK_URL = Regex("(?i)(?:https?://)?(?:www\\.)?archiveofourown\\.org/(?:works|downloads)/([0-9]+)")

        /** iOS `HTMLWorkSanitizer.authorNoteSelectors` — structural certainty only. */
        val AUTHOR_NOTE_SELECTORS = listOf(
            "div.notes",
            "div.end.notes",
            ".preface .notes",
            ".chapter .notes",
            "#notes"
        )

        fun bodySafelist(): Safelist = Safelist.relaxed()
            .removeTags("img")
            .addTags("aside")
            .addAttributes("aside", "class", "epub:type")
    }
}
