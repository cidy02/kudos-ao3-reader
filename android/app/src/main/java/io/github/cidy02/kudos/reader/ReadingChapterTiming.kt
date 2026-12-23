package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.backup.ChapterTiming
import java.math.BigDecimal
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * The recording half of iOS `ChapterTiming` (Insights D7, time on each chapter): the skim
 * judgement, pace samples, the chapter-end and peek rules, and the JSON a sitting stores.
 *
 * Nothing here reads a clock, a store or the reader. [ReadingLogService] gathers seconds in
 * memory from locator changes and calls [skimmedChapters] when it saves the sitting. The
 * restore half (validity checks, list decoding) is [ChapterTiming] in the backup package, and
 * this object uses its limits so a recorded value always passes a restore.
 */
object ReadingChapterTiming {
    /** A chapter shorter than this is never called skimmed: there is too little text to tell. */
    const val SKIM_MINIMUM_WORDS = 300

    /** Skimmed = read in under this share of the time the reader's median pace needs. */
    const val SKIM_TIME_SHARE = 0.5

    /** Chapters of pace history needed before anything is called skimmed. */
    const val MINIMUM_PACE_HISTORY = 20

    /** A sitting that stops this far through a chapter "ended on a chapter". */
    const val CHAPTER_END_FRACTION = 0.95

    /** "Peeked at the Ending": the last chapter was opened before this share of the work. */
    const val PEEK_PROGRESS_LIMIT = 0.5

    /** One chapter read whole in an earlier sitting: its words and the seconds it took. */
    data class PaceSample(val words: Int, val seconds: Double)

    /**
     * Words per second of each usable sample (a sample needs words and time), median of the lot,
     * or null until [MINIMUM_PACE_HISTORY] samples exist.
     */
    fun medianWordsPerSecond(samples: List<PaceSample>): Double? {
        val rates = samples.mapNotNull { sample ->
            if (sample.words > 0 && sample.seconds > 0) sample.words / sample.seconds else null
        }.sorted()
        if (rates.size < MINIMUM_PACE_HISTORY) return null
        val middle = rates.size / 2
        return if (rates.size % 2 == 0) (rates[middle - 1] + rates[middle]) / 2 else rates[middle]
    }

    /**
     * The spine indexes of chapters this sitting read whole that were skimmed: 300 words or more,
     * read in under half the time the median pace needs. A null pace (not enough history) judges
     * nothing, so a new reader's chapters are never called skimmed.
     */
    fun skimmedChapters(seconds: Map<Int, Double>, words: Map<Int, Int>, medianWordsPerSecond: Double?): List<Int> {
        val pace = medianWordsPerSecond ?: return emptyList()
        if (!(pace > 0)) return emptyList()
        return words.keys.sorted().filter { spine ->
            val chapterWords = words[spine] ?: return@filter false
            if (chapterWords < SKIM_MINIMUM_WORDS) return@filter false
            val needed = chapterWords / pace
            (seconds[spine] ?: 0.0) < needed * SKIM_TIME_SHARE
        }
    }

    /**
     * The pace samples one earlier sitting contributes: chapters it read whole, minus the ones it
     * was judged to have skimmed (a skimmed chapter would make the pace look fast).
     */
    fun paceSamples(seconds: Map<Int, Double>, words: Map<Int, Int>, skimmed: List<Int>): List<PaceSample> {
        val skippedSet = skimmed.toSet()
        return words.keys.sorted().mapNotNull { spine ->
            if (spine in skippedSet) return@mapNotNull null
            val chapterWords = words[spine] ?: return@mapNotNull null
            val spent = seconds[spine] ?: return@mapNotNull null
            PaceSample(chapterWords, spent)
        }
    }

    /** Whether the sitting stopped at a chapter's end, from the fraction through that chapter. */
    fun endedAtChapterEnd(chapterFraction: Double?): Boolean? = chapterFraction?.let { it >= CHAPTER_END_FRACTION }

    /**
     * Opening the last chapter from somewhere before the halfway mark, by a jump rather than by
     * reading on. [fromStoryChapter] is the chapter the reader was in (1-based); being in chapter
     * k means at least (k - 1) / total of the work is behind them.
     */
    fun isPeek(toStoryChapter: Int, fromStoryChapter: Int?, totalStoryChapters: Int, startProgress: Double?): Boolean {
        val from = fromStoryChapter ?: return false
        if (totalStoryChapters < 3 || toStoryChapter != totalStoryChapters) return false
        if (from <= 0 || from == toStoryChapter - 1 || from >= toStoryChapter) return false
        val behind = (from - 1).toDouble() / totalStoryChapters
        return maxOf(behind, startProgress ?: 0.0) < PEEK_PROGRESS_LIMIT
    }

    // JSON, in the shape iOS writes: `{"<spineIndex>": value}` with keys sorted as strings.

    /** iOS `encode(_: [Int: Double])`: null for an empty map. */
    fun encodeSeconds(value: Map<Int, Double>): String? {
        if (value.isEmpty()) return null
        return encodeMap(value.mapValues { formatNumber(it.value) })
    }

    /** iOS `encode(_: [Int: Int])`: null for an empty map. */
    fun encodeWords(value: Map<Int, Int>): String? {
        if (value.isEmpty()) return null
        return encodeMap(value.mapValues { it.value.toString() })
    }

    /** iOS `encode(list:)`: an empty list is `[]` ("judged, nothing skimmed"), never null. */
    fun encodeList(values: Collection<Int>): String = ChapterTiming.encodeList(values)

    /** iOS `decodeList`: distinct, in-range spine indexes, sorted. */
    fun decodeList(json: String?): List<Int> = ChapterTiming.decodeList(json)

    /** iOS `decodeDoubles`: one wrongly typed value voids the map; out-of-range entries drop. */
    fun decodeSeconds(json: String?): Map<Int, Double> {
        val raw = parseObject(json) ?: return emptyMap()
        val values = HashMap<String, Double>(raw.size)
        for ((key, element) in raw) values[key] = number(element)?.content?.toDoubleOrNull() ?: return emptyMap()
        return rekey(values) { it.isFinite() && it >= 0 && it <= ChapterTiming.MAXIMUM_CHAPTER_SECONDS }
    }

    /** iOS `decodeInts`: whole numbers only; one wrongly typed value voids the map. */
    fun decodeWords(json: String?): Map<Int, Int> {
        val raw = parseObject(json) ?: return emptyMap()
        val values = HashMap<String, Int>(raw.size)
        for ((key, element) in raw) values[key] = number(element)?.content?.toIntOrNull() ?: return emptyMap()
        return rekey(values) { it in 0..ChapterTiming.MAXIMUM_CHAPTER_WORDS }
    }

    private fun <V> rekey(decoded: Map<String, V>, keep: (V) -> Boolean): Map<Int, V> {
        val result = HashMap<Int, V>()
        for ((key, value) in decoded) {
            val index = key.toIntOrNull() ?: continue
            if (index in 0..ChapterTiming.MAXIMUM_SPINE_INDEX && keep(value)) result[index] = value
        }
        return result
    }

    private fun parseObject(json: String?): JsonObject? {
        if (json.isNullOrEmpty()) return null
        return runCatching { Json.parseToJsonElement(json) }.getOrNull() as? JsonObject
    }

    private fun number(element: JsonElement): JsonPrimitive? =
        (element as? JsonPrimitive)?.takeIf { !it.isString && it !is JsonNull }
            ?.takeIf { it.content != "true" && it.content != "false" }

    private fun encodeMap(values: Map<Int, String>): String =
        values.entries
            .map { it.key.toString() to it.value }
            .sortedBy { it.first }
            .joinToString(",", "{", "}") { (key, value) -> "\"$key\":$value" }

    /** A plain JSON number: `120` for a whole value and `41.5` otherwise, never an exponent. */
    private fun formatNumber(value: Double): String =
        BigDecimal(value.toString()).stripTrailingZeros().toPlainString().let { if (it == "-0") "0" else it }
}
