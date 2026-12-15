package io.github.cidy02.kudos.writing.store

import java.text.BreakIterator
import java.text.Normalizer
import kotlin.math.abs

/**
 * Finds a private note again after the chapter HTML changes (iOS
 * Models/WritingAnnotationReanchor.swift).
 *
 * Exact quote first. Prefix and suffix (32 characters) separate repeated quotes, and the UTF-16
 * offset breaks a remaining tie by nearness. If the quote itself changed, a passage within
 * [MAX_EDIT_DISTANCE] edits counts only when its own context is that close too, and only beside
 * the old offset or an exact prefix or suffix. A tie the offset cannot separate is lost: the note
 * stays stored and is reported, never pinned to a guess.
 *
 * Offsets are UTF-16 code units, which is what Kotlin string indices already are. "Characters"
 * are Swift `Character`s, that is extended grapheme clusters, found with [BreakIterator] (ICU on
 * Android; JDK 20 and later follow the same Unicode rules). A UTF-16 range that splits a cluster
 * is not a passage, as on iOS.
 */
object WritingAnnotationReanchor {
    const val CONTEXT_LIMIT = 32

    /** Insertions, deletions and substitutions that still count as the same passage. */
    const val MAX_EDIT_DISTANCE = 2

    /** A shorter prefix or suffix is too common to search the whole chapter for. */
    private const val MINIMUM_CONTEXT_SEARCH = 8

    /** iOS `capture(in:utf16Range:)`: the anchor for `body[start, endExclusive)`, or null. */
    fun capture(body: String, start: Int, endExclusive: Int): WritingAnnotationAnchor? {
        val text = ClusteredText(body)
        val span = text.span(start, endExclusive) ?: return null
        if (span.isEmpty) return null
        return anchor(span, text, context = null)
    }

    fun reanchor(anchor: WritingAnnotationAnchor, body: String): WritingReanchorOutcome {
        val sought = clamped(anchor)
        val text = ClusteredText(body)
        exactMatch(sought, text)?.let { return WritingReanchorOutcome.Placed(anchor(it, text, sought)) }
        // One or two edits of a one-character quote match almost anything.
        if (sought.quote.length <= MAX_EDIT_DISTANCE + 1) return WritingReanchorOutcome.Lost
        val span = fuzzyMatch(sought, text) ?: return WritingReanchorOutcome.Lost
        return WritingReanchorOutcome.Placed(anchor(span, text, sought))
    }

    /** The store's `clampedAnchor`: context cut to [CONTEXT_LIMIT] characters, hint not negative. */
    internal fun clamped(anchor: WritingAnnotationAnchor): WritingAnnotationAnchor = WritingAnnotationAnchor(
        quote = anchor.quote,
        prefix = Clusters.prefix(anchor.prefix, CONTEXT_LIMIT),
        suffix = Clusters.prefix(anchor.suffix, CONTEXT_LIMIT),
        utf16Offset = maxOf(0, anchor.utf16Offset),
    )

    /**
     * `context` keeps the stored prefix and suffix widths. A longer chapter must not grow them:
     * the doubled-paragraph case still has the original anchor.
     */
    private fun anchor(span: Span, text: ClusteredText, context: WritingAnnotationAnchor?): WritingAnnotationAnchor {
        val prefixCount = minOf(CONTEXT_LIMIT, context?.let { Clusters.count(it.prefix) } ?: CONTEXT_LIMIT)
        val suffixCount = minOf(CONTEXT_LIMIT, context?.let { Clusters.count(it.suffix) } ?: CONTEXT_LIMIT)
        return WritingAnnotationAnchor(
            quote = text.string.substring(span.start, span.end),
            prefix = text.clustersBefore(span.start, prefixCount),
            suffix = text.clustersAfter(span.end, suffixCount),
            utf16Offset = span.start,
        )
    }

    private data class Match(
        val span: Span,
        val quoteDistance: Int,
        val contextDistance: Int,
        val hintDistance: Int,
    )

    /** One exact quote is the passage. Several need a context that agrees, then the hint. */
    private fun exactMatch(anchor: WritingAnnotationAnchor, text: ClusteredText): Span? {
        val matches = literalSpans(anchor.quote, text.string).map { score(it, anchor, text, quoteDistance = 0) }
        val first = matches.firstOrNull() ?: return null
        if (matches.size == 1) return first.span
        val bestContext = matches.minOf { it.contextDistance }
        if (bestContext > MAX_EDIT_DISTANCE) return null
        return choose(matches.filter { it.contextDistance == bestContext })?.span
    }

    private fun fuzzyMatch(anchor: WritingAnnotationAnchor, text: ClusteredText): Span? {
        val quote = Clusters.split(anchor.quote)
        val scored = mutableListOf<Match>()
        for (span in fuzzySpans(anchor, text)) {
            val candidate = Clusters.split(text.string.substring(span.start, span.end))
            val distance = editDistance(quote, candidate, MAX_EDIT_DISTANCE) ?: continue
            if (distance < 1) continue
            val match = score(span, anchor, text, distance)
            if (match.contextDistance > MAX_EDIT_DISTANCE) continue
            scored += match
        }
        val bestQuote = scored.minOfOrNull { it.quoteDistance } ?: return null
        val quoteTier = scored.filter { it.quoteDistance == bestQuote }
        val bestContext = quoteTier.minOf { it.contextDistance }
        return choose(quoteTier.filter { it.contextDistance == bestContext })?.span
    }

    /**
     * Two different spans the hint cannot separate are not a placement. One span can arrive from
     * the hint window and again from the prefix and suffix searches; those copies are one match.
     */
    private fun choose(matches: List<Match>): Match? {
        val nearest = matches.minByOrNull { it.hintDistance } ?: return null
        val spans = matches.filter { it.hintDistance == nearest.hintDistance }.map { it.span }.toSet()
        return if (spans.size == 1) nearest else null
    }

    private fun score(span: Span, anchor: WritingAnnotationAnchor, text: ClusteredText, quoteDistance: Int) = Match(
        span = span,
        quoteDistance = quoteDistance,
        contextDistance = contextDistance(anchor, span, text),
        hintDistance = abs(span.start - anchor.utf16Offset),
    )

    private fun contextDistance(anchor: WritingAnnotationAnchor, span: Span, text: ClusteredText): Int {
        val wanted = Clusters.split(anchor.prefix)
        val wantedAfter = Clusters.split(anchor.suffix)
        val actualPrefix = Clusters.split(text.clustersBefore(span.start, wanted.size))
        val actualSuffix = Clusters.split(text.clustersAfter(span.end, wantedAfter.size))
        val prefixDistance = editDistance(wanted, actualPrefix, MAX_EDIT_DISTANCE) ?: (MAX_EDIT_DISTANCE + 1)
        val suffixDistance = editDistance(wantedAfter, actualSuffix, MAX_EDIT_DISTANCE) ?: (MAX_EDIT_DISTANCE + 1)
        return maxOf(prefixDistance, suffixDistance)
    }

    private fun fuzzySpans(anchor: WritingAnnotationAnchor, text: ClusteredText): List<Span> {
        val quoteLength = anchor.quote.length
        val minimum = maxOf(1, quoteLength - MAX_EDIT_DISTANCE)
        val maximum = quoteLength + MAX_EDIT_DISTANCE
        val results = mutableListOf<Span>()
        val hint = maxOf(0, anchor.utf16Offset)
        for (start in maxOf(0, hint - MAX_EDIT_DISTANCE)..(hint + MAX_EDIT_DISTANCE)) {
            appendFixed(start, minimum..maximum, text, results)
        }
        if (Clusters.count(anchor.prefix) >= MINIMUM_CONTEXT_SEARCH) {
            for (prefix in literalSpans(anchor.prefix, text.string)) {
                appendFixed(prefix.end, minimum..maximum, text, results)
            }
        }
        if (Clusters.count(anchor.suffix) >= MINIMUM_CONTEXT_SEARCH) {
            for (suffix in literalSpans(anchor.suffix, text.string)) {
                val end = suffix.start
                for (length in minimum..maximum) {
                    if (end - length < 0) continue
                    text.span(end - length, end)?.let(results::add)
                }
            }
        }
        return results
    }

    private fun appendFixed(start: Int, lengths: IntRange, text: ClusteredText, results: MutableList<Span>) {
        for (length in lengths) {
            text.span(start, start + length)?.let(results::add)
        }
    }

    /** Non-overlapping literal (UTF-16) matches, left to right, as Foundation's `.literal` search. */
    private fun literalSpans(needle: String, haystack: String): List<Span> {
        if (needle.isEmpty()) return emptyList()
        val found = mutableListOf<Span>()
        var from = 0
        while (true) {
            val index = haystack.indexOf(needle, from)
            if (index < 0) break
            val span = Span(index, index + needle.length)
            found += span
            if (span.end >= haystack.length) break
            from = span.end
        }
        return found
    }

    /**
     * Levenshtein distance over characters, or null when it would pass `limit`. iOS traps on an
     * empty right side with a non-empty left side (`1...0`); here that is simply the left length.
     */
    private fun editDistance(left: List<String>, right: List<String>, limit: Int): Int? {
        if (abs(left.size - right.size) > limit) return null
        if (left.isEmpty()) return right.size
        if (right.isEmpty()) return left.size
        var previous = IntArray(right.size + 1) { it }
        for (row in 1..left.size) {
            val current = IntArray(right.size + 1)
            current[0] = row
            var rowMinimum = row
            for (column in 1..right.size) {
                val substitution = if (left[row - 1] == right[column - 1]) 0 else 1
                val value = minOf(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + substitution)
                current[column] = value
                rowMinimum = minOf(rowMinimum, value)
            }
            if (rowMinimum > limit) return null
            previous = current
        }
        return previous[right.size].takeIf { it <= limit }
    }
}

/** A half-open UTF-16 range, `[start, end)`. */
internal data class Span(val start: Int, val end: Int) {
    val isEmpty: Boolean get() = start == end
}

/** A string with its grapheme-cluster boundaries, for Swift's `Character` arithmetic. */
internal class ClusteredText(val string: String) {
    private val breaks: BreakIterator = BreakIterator.getCharacterInstance().also { it.setText(string) }

    fun isBoundary(offset: Int): Boolean = when {
        offset < 0 || offset > string.length -> false
        offset == 0 || offset == string.length -> true
        else -> breaks.isBoundary(offset)
    }

    /** Swift `writingRange(utf16:)`: null unless both ends are in bounds and on character boundaries. */
    fun span(start: Int, end: Int): Span? {
        if (start < 0 || end < start || end > string.length) return null
        if (!isBoundary(start) || !isBoundary(end)) return null
        return Span(start, end)
    }

    /** `string[..<end].suffix(count)`. */
    fun clustersBefore(end: Int, count: Int): String {
        var start = end
        repeat(count) {
            if (start <= 0) return string.substring(0, end)
            val previous = breaks.preceding(start)
            start = if (previous == BreakIterator.DONE) 0 else previous
        }
        return string.substring(start, end)
    }

    /** `string[start...].prefix(count)`. */
    fun clustersAfter(start: Int, count: Int): String {
        var end = start
        repeat(count) {
            if (end >= string.length) return string.substring(start)
            val next = breaks.following(end)
            end = if (next == BreakIterator.DONE) string.length else next
        }
        return string.substring(start, end)
    }
}

/** Swift `Character` counting and comparison for short strings. */
internal object Clusters {
    fun split(text: String): List<String> {
        if (text.isEmpty()) return emptyList()
        val breaks = BreakIterator.getCharacterInstance().also { it.setText(text) }
        val clusters = ArrayList<String>(text.length)
        var start = breaks.first()
        var end = breaks.next()
        while (end != BreakIterator.DONE) {
            // Swift compares Characters by canonical equivalence; NFC makes é and e + U+0301 equal.
            clusters += Normalizer.normalize(text.substring(start, end), Normalizer.Form.NFC)
            start = end
            end = breaks.next()
        }
        return clusters
    }

    fun count(text: String): Int {
        if (text.isEmpty()) return 0
        val breaks = BreakIterator.getCharacterInstance().also { it.setText(text) }
        var count = 0
        breaks.first()
        while (breaks.next() != BreakIterator.DONE) count++
        return count
    }

    /** `String(text.prefix(count))`. */
    fun prefix(text: String, count: Int): String = ClusteredText(text).clustersAfter(0, count)
}
