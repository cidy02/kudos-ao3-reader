package io.github.cidy02.kudos.works.converters

/**
 * iOS `PlainTextWorkConverter.isChapterHeading` and its helpers, verbatim in
 * behaviour: one definition of "looks like a chapter heading", which iOS shares
 * between the plain-text and PDF converters.
 *
 * Ported for [PDFParagraphRepair] (a running header that is a chapter heading keeps
 * its first copy). Android's plain-text converter still uses its own, older rule;
 * READ-3 (multi-chapter plain text) should switch it to this one rather than port a
 * second copy.
 */
internal object ChapterHeadingRules {

    /** Word-numbered chapters ("Chapter One"). */
    private const val SPELLED_NUMBERS = "one|two|three|four|five|six|seven|eight|nine|ten|" +
        "eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty"

    /**
     * The trailing title is optional but, when present, must follow a separator, so
     * "chapter 5 implied." — prose that merely begins with the word — is no heading.
     */
    private val titledHeadingRegexes = listOf(
        """^chapter\s+(?:\d+|[ivxlcdm]+|$SPELLED_NUMBERS)(?:\s*[:.\-–—]\s*(.{0,80}))?$""",
        """^ch\.?\s*\d+(?:\s*[:.\-–—]\s*(.{0,80}))?$""",
        """^part\s+(?:\d+|[ivxlcdm]+|$SPELLED_NUMBERS)(?:\s*[:.\-–—]\s*(.{0,80}))?$""",
        """^\d{1,3}\s*[.)]\s*(.{0,80})$"""
    ).map { Regex(it, RegexOption.IGNORE_CASE) }

    private val simpleHeadingRegexes = listOf(
        """^\*\s*\*\s*\*$""",
        """^#{1,3}\s+.{1,80}$""" // Markdown headings
    ).map { Regex(it, RegexOption.IGNORE_CASE) }

    /** Abbreviations whose period doesn't end a sentence in a subtitle (`Chapter 3: Mr. Smith`). */
    private val titleAbbreviations = setOf(
        "mr", "mrs", "ms", "miss", "mx", "dr", "prof", "st", "sr", "jr",
        "rev", "fr", "br", "hon", "pres", "gov", "sen", "rep",
        "gen", "col", "maj", "capt", "cpt", "lt", "sgt", "cpl", "pvt", "adm", "cmdr",
        "no", "nos", "vol", "vols", "ch", "pt", "sec", "fig", "ed", "vs", "v",
        "etc", "al", "dept", "mt", "ft", "ave", "blvd", "rd", "ln", "ct", "pl", "sq",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun"
    )

    private val closingChars = setOf('"', '”', '\'', '’', ')', ']', '»', '›')
    private val openingPunctuation = setOf('"', '“', '\'', '‘', '(', '[', '«', '‹')

    /** iOS `PlainTextWorkConverter.isChapterHeading`. */
    fun isChapterHeading(line: String): Boolean {
        val trimmed = line.trim()
        if (trimmed.isEmpty() || trimmed.graphemeLength() > 100 || trimmed.contains('\n')) return false
        if (simpleHeadingRegexes.any { it.containsMatchIn(trimmed) }) return true
        for (regex in titledHeadingRegexes) {
            val match = regex.find(trimmed) ?: continue
            val subtitle = match.groups[1]?.value
            if (subtitle.isNullOrEmpty()) return true
            return !isProseSubtitle(subtitle)
        }
        return false
    }

    /** A short, capitalised subtitle can be a title even when it has several sentences. */
    fun isProseSubtitle(subtitle: String): Boolean {
        val startsLowercase = subtitle.firstOrNull()?.isLowerCase() == true
        val wordCount = subtitle.split(Regex("\\s+")).count { it.isNotEmpty() }
        return (startsLowercase || wordCount > 8) && hasMultipleSentences(subtitle)
    }

    /**
     * True when [text] has an internal sentence boundary (`.`, `!` or `?` followed by
     * whitespace and more words). Periods in abbreviations such as `Mr. Smith` and
     * ellipses don't count.
     */
    fun hasMultipleSentences(text: String): Boolean {
        val chars = text.trim().toCharArray()
        if (chars.isEmpty()) return false
        val count = chars.size
        var index = 0
        while (index < count) {
            val ch = chars[index]
            if (ch != '.' && ch != '!' && ch != '?') {
                index += 1
                continue
            }
            if (ch == '.' && ((index > 0 && chars[index - 1] == '.') || (index + 1 < count && chars[index + 1] == '.'))) {
                index += 1
                continue
            }
            var after = index + 1
            while (after < count && chars[after] in closingChars) after += 1
            if (after >= count || !chars[after].isWhitespace()) {
                index += 1
                continue
            }
            var nextWord = after
            while (nextWord < count && chars[nextWord].isWhitespace()) nextWord += 1
            if ((nextWord until count).none { chars[it].isLetterOrDigit() }) return false
            if (ch == '!' || ch == '?' || !isAbbreviationBeforePeriod(chars, index)) return true
            index = after
        }
        return false
    }

    private fun isAbbreviationBeforePeriod(chars: CharArray, periodIndex: Int): Boolean {
        var start = periodIndex
        while (start > 0 && !chars[start - 1].isWhitespace()) start -= 1
        val token = String(chars, start, periodIndex - start).dropWhile { it in openingPunctuation }
        if (token.isEmpty()) return false
        if (token.contains('.')) return true
        if (token.length == 1 && token[0].isLetter()) return true
        return token.lowercase() in titleAbbreviations
    }
}

/** Swift's `String.count` (grapheme clusters), approximated by code points. */
internal fun String.graphemeLength(): Int = codePointCount(0, length)
