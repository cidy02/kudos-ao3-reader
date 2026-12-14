package io.github.cidy02.kudos.works.converters

/**
 * Cleans per-page PDF paragraph blocks before they become the work's body (iOS
 * `PDFParagraphRepair`, string blocks only).
 *
 * READ-1 ports the running header/footer and page-number pass, which the PDF
 * engine swap must keep. iOS's cross-page paragraph joining, separator
 * normalisation and styled blocks come with READ-2.
 *
 * Every function here is pure and keeps the page count, so a later outline-based
 * chapter split can still slice by PDF page index.
 */
internal object PDFParagraphRepair {

    private const val MAX_SEPARATOR_LENGTH = 30
    private const val MAX_PURE_ORNAMENT_LENGTH = 12

    /** Core symbols that mark a scene break on a short symbol-only line. */
    private val separatorSymbols = "*~#•·=_-–—❦❧✦✧★☆◆◇❖○●+§⁂".toSet()
    private val ornamentCharacters = "oO0xX".toSet()
    private val ornamentLetters = "oOxX".toSet()

    private val closingDelimiters = "\"”'’)]»›".toSet()
    private val closingQuotes = "\"”'’»›".toSet()
    private val terminalPunctuation = ".!?…".toSet()

    /** Whole-line headings the `chapter` / `part` patterns miss. */
    private val standaloneHeadings = setOf("prologue", "epilogue", "interlude", "preface", "afterword")

    private val barePageNumber = Regex("""^[\-–—\s]*\d{1,4}[.\-–—\s]*$""")
    private val pageOfPages = Regex(
        """^(?:page\s+)?\d{1,4}\s*(?:/|of)\s*\d{1,4}$|^page\s+\d{1,4}$""",
        RegexOption.IGNORE_CASE
    )

    // MARK: - Running headers & footers

    /**
     * Drops bare page numbers and lines that repeat at the top or bottom of pages
     * (iOS `withoutRunningHeadersAndFooters`).
     *
     * A repeated header or footer is removed only where it is the first or last
     * non-empty block of a page, never mid-page, and scene-break separators are never
     * removed however often they land on a page edge. A sentence that repeats there is
     * a refrain, not a footer. The first copy of a repeated chapter heading stays;
     * later copies are the running header.
     */
    fun withoutRunningHeadersAndFooters(pages: List<List<String>>): List<List<String>> {
        if (pages.isEmpty()) return pages

        // Bare page numbers at the edges go first, at any document length, so a running
        // footer directly above a page number still sits at the edge when lines are
        // counted. A year or list number in the body is not a page number.
        val withoutPageNumbers = pages.map { page ->
            val edges = edgeIndices(page) ?: return@map page
            page.filterIndexed { index, block ->
                if (index != edges.first && index != edges.second) return@filterIndexed true
                val trimmed = block.trim()
                trimmed.isEmpty() || !isBarePageNumber(trimmed)
            }
        }

        if (pages.size < 2) return withoutPageNumbers

        // Up to two passes, so stacked chrome (a print header directly above a footer)
        // comes off while repeated story sentences ending in punctuation stay.
        var current = withoutPageNumbers
        val keptHeading = mutableSetOf<String>()
        repeat(2) {
            // One count per page: a line that is both header and footer counts once.
            val edgeCounts = mutableMapOf<String, Int>()
            var nonEmptyPageCount = 0
            for (page in current) {
                val edges = edgeIndices(page) ?: continue
                nonEmptyPageCount += 1
                val candidates = mutableSetOf<String>()
                val firstText = page[edges.first].trim()
                val lastText = page[edges.second].trim()
                if (isRepeatedEdgeCandidate(firstText)) candidates += firstText
                if (isRepeatedEdgeCandidate(lastText)) candidates += lastText
                for (candidate in candidates) edgeCounts[candidate] = (edgeCounts[candidate] ?: 0) + 1
            }

            if (nonEmptyPageCount < 2) return current

            // On 2–3 page PDFs the edge line must be on every non-empty page; from 4
            // pages, a third of the pages (at least 3) is enough.
            val threshold = if (pages.size >= 4) maxOf(3, pages.size / 3) else nonEmptyPageCount
            val repeated = edgeCounts.filterValues { it >= threshold }.keys
            if (repeated.isEmpty()) return current

            current = removingRepeatedEdgeBlocks(repeated, current, keptHeading)
        }
        return current
    }

    private fun removingRepeatedEdgeBlocks(
        repeated: Set<String>,
        pages: List<List<String>>,
        keptHeading: MutableSet<String>
    ): List<List<String>> = pages.map { page ->
        val edges = edgeIndices(page) ?: return@map page
        page.filterIndexed { index, block ->
            if (index != edges.first && index != edges.second) return@filterIndexed true
            val trimmed = block.trim()
            if (trimmed.isEmpty() || isSeparator(trimmed) || trimmed !in repeated) return@filterIndexed true
            isExplicitChapterHeading(trimmed) && keptHeading.add(trimmed)
        }
    }

    // MARK: - Classification

    /** Whether [text] is a scene-break divider (`* * *`, `~~~`, `o0o`, `❦`, `-x-x-x-`, `Line Break`, …). */
    fun isSeparator(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || trimmed.graphemeLength() > MAX_SEPARATOR_LENGTH || trimmed.contains('\n')) {
            return false
        }
        val collapsed = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
        if (collapsed.lowercase() == "line break") return true
        return isSymbolSeparator(trimmed) || isOrnamentSeparator(trimmed)
    }

    fun isExplicitChapterHeading(text: String): Boolean {
        if (text.contains('\n')) return false
        if (isStandaloneHeading(text)) return true
        if (ChapterHeadingRules.isChapterHeading(text)) return true
        val stripped = text.replace("*", "").replace("_", "").trim()
        if (stripped.isEmpty() || stripped.graphemeLength() > 100) return false
        return isStandaloneHeading(stripped) || ChapterHeadingRules.isChapterHeading(stripped)
    }

    // MARK: - Helpers

    /** Indexes of the first and last non-empty blocks, or null for a page with none. */
    private fun edgeIndices(page: List<String>): Pair<Int, Int>? {
        val first = page.indexOfFirst { it.isNotBlank() }
        if (first < 0) return null
        return first to page.indexOfLast { it.isNotBlank() }
    }

    private fun isBarePageNumber(trimmed: String): Boolean {
        if (trimmed.graphemeLength() > 24 || trimmed.contains('\n')) return false
        return barePageNumber.matches(trimmed) || pageOfPages.containsMatchIn(trimmed)
    }

    /**
     * A repeated edge line is a header or footer; a sentence that happens to end the
     * page is a refrain. Chapter headings count, so the first copy can be kept.
     */
    private fun isRepeatedEdgeCandidate(trimmed: String): Boolean {
        if (trimmed.isEmpty() || isSeparator(trimmed)) return false
        if (endsWithTerminalPunctuation(trimmed) && !isExplicitChapterHeading(trimmed)) return false
        return true
    }

    private fun isSymbolSeparator(trimmed: String): Boolean {
        var coreCount = 0
        var hyphenOnly = true
        for (character in trimmed) {
            if (character.isWhitespace()) continue
            // A face (`:-)`, `^_^`) or any other prose made of symbols is not a break.
            if (character !in separatorSymbols) return false
            if (character != '-') hyphenOnly = false
            coreCount += 1
        }
        // A lone "-" is a bullet, a pause or a stutter, not a scene break.
        if (hyphenOnly && coreCount < 2) return false
        return coreCount > 0
    }

    private fun isOrnamentSeparator(trimmed: String): Boolean {
        val ornamentChars = mutableListOf<Char>()
        val letters = mutableSetOf<Char>()
        var symbolCount = 0
        for (character in trimmed) {
            if (character.isWhitespace()) continue
            when (character) {
                in ornamentCharacters -> {
                    ornamentChars += character
                    if (character in ornamentLetters) letters += character.lowercaseChar()
                }
                in separatorSymbols -> symbolCount += 1
                else -> return false
            }
        }
        // One letter only: `xXx` / `o0o` / `oOo` are breaks; `Xox`, `oxo` and `ox` are names.
        if (letters.size != 1) return false
        val hasRepeatingOrnament = ornamentChars.map { it.lowercaseChar() }.toSet().size < ornamentChars.size

        if (symbolCount == 0) {
            return trimmed.graphemeLength() <= MAX_PURE_ORNAMENT_LENGTH &&
                ornamentChars.size >= 3 && hasRepeatingOrnament
        }
        // Combined ornament like `-x-x-x-` or `~o0o~`: stutters like `O-` stay prose.
        if (ornamentChars.size > MAX_PURE_ORNAMENT_LENGTH || !hasRepeatingOrnament) return false
        return ornamentChars.size >= 3 || (ornamentChars.size >= 2 && symbolCount >= 2)
    }

    private fun endsWithTerminalPunctuation(text: String): Boolean {
        var end = text.length
        var strippedClosingQuote = false
        while (end > 0 && text[end - 1] in closingDelimiters) {
            if (text[end - 1] in closingQuotes) strippedClosingQuote = true
            end -= 1
        }
        if (end == 0) return false
        val coreLast = text[end - 1]
        if (coreLast in terminalPunctuation) return true
        // Interrupted dialogue ending with a dash inside closing quotes (`—”`, `—"`).
        return strippedClosingQuote && (coreLast == '—' || coreLast == '–')
    }

    private fun isStandaloneHeading(text: String): Boolean {
        if (text.graphemeLength() > 100) return false
        if (text.lowercase() in standaloneHeadings) return true
        val colon = text.indexOf(':')
        if (colon < 0) return false
        val word = text.substring(0, colon).trim().lowercase()
        if (word !in standaloneHeadings) return false
        val subtitle = text.substring(colon + 1).trim()
        return !ChapterHeadingRules.isProseSubtitle(subtitle)
    }
}
