package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.files.TextDecoding

/**
 * Plain text / Markdown → EPUB (iOS `PlainTextWorkConverter`).
 *
 * The only real decisions are where chapters break and where paragraphs do. A line that
 * [ChapterHeadingRules.isChapterHeading] accepts as a whole ("Chapter 3", "Chapter Two -
 * Rising", "Part IV", "12.", `## Heading`, `***`) starts a new chapter; everything else
 * is prose. Hard-wrapped lines are joined into paragraphs, because archives from the
 * mailing-list era wrap at ~70 columns.
 *
 * Author's notes are recognised with [AuthorNoteDetector] (iOS port) and wrapped as
 * `<aside class="author-note">`, matching HTML imports and
 * [EpubBuilder.AUTHOR_NOTE_STYLESHEET].
 */
class PlainTextWorkConverter {

    /** [title] names the work and its first chapter when that chapter has no heading. */
    fun convert(title: String, bytes: ByteArray): ByteArray? {
        val text = TextDecoding.decode(bytes) ?: return null
        val result = convertText(text, title) ?: return null
        return EpubBuilder.archive(result.metadata, result.chapters)
    }

    /** iOS `PlainTextWorkConverter.convert(text:fallbackTitle:)`; null when there is no text. */
    fun convertText(text: String, fallbackTitle: String): HTMLWorkConverter.Result? {
        val normalized = text
            .replace("\r\n", "\n")
            .replace('\r', '\n')
            // Some exports use a form feed as the page/chapter break.
            .replace('\u000C', '\n')
        val chapters = chapters(normalized, fallbackTitle)
        if (chapters.isEmpty()) return null
        return HTMLWorkConverter.Result(EpubBuilder.Metadata(title = fallbackTitle), chapters)
    }

    /**
     * One chapter's body for [text] with no chapter splitting: blank-line-separated
     * paragraphs, author's notes wrapped (iOS `HTMLWorkSanitizer.paragraphs(from:)`).
     */
    fun paragraphs(text: String): String =
        paragraphsWithAuthorNotes(paragraphs(text.replace("\r\n", "\n").replace('\r', '\n').split("\n")))

    private fun chapters(text: String, fallbackTitle: String): List<EpubBuilder.Chapter> {
        val chapters = mutableListOf<EpubBuilder.Chapter>()
        var currentTitle = ""
        val currentLines = mutableListOf<String>()

        fun flush() {
            val blocks = paragraphs(currentLines)
            currentLines.clear()
            if (blocks.isEmpty()) return
            val title = currentTitle.ifEmpty {
                if (chapters.isEmpty()) fallbackTitle else "Chapter ${chapters.size + 1}"
            }
            chapters += EpubBuilder.Chapter(title, paragraphsWithAuthorNotes(blocks))
        }

        for (line in text.split("\n")) {
            if (ChapterHeadingRules.isChapterHeading(line)) {
                flush()
                currentTitle = headingTitle(line)
            } else {
                currentLines += line
            }
        }
        flush()
        return chapters
    }

    /** A `***` scene break carries no title, and Markdown `#` marks are noise in Contents. */
    private fun headingTitle(line: String): String {
        val trimmed = line.trim()
        if (trimmed.all { it == '*' || it == ' ' }) return ""
        return trimmed.trim('#', ' ').trim()
    }

    /**
     * iOS `PlainTextWorkConverter.paragraphs(of:)`: blank-line-separated blocks become
     * paragraphs, and single newlines inside a block are joined with a space.
     */
    internal fun paragraphs(lines: List<String>): List<String> {
        val paragraphs = mutableListOf<String>()
        val current = mutableListOf<String>()
        fun flush() {
            val joined = current.joinToString(" ") { it.trim() }.trim()
            if (joined.isNotEmpty()) paragraphs += joined
            current.clear()
        }
        for (line in lines) {
            if (line.isBlank()) flush() else current += line
        }
        flush()
        return paragraphs
    }
}
