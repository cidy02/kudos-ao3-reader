package io.github.cidy02.kudos.writing.studio

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.writing.editor.grouped
import io.github.cidy02.kudos.writing.store.WritingDocumentIO
import io.github.cidy02.kudos.writing.store.WritingDocumentPaths
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.TextStyle
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

/** iOS `StudioDayWords`: one local calendar day's recorded words for the Today card. */
data class StudioDayWords(
    val dayKey: String,
    val weekdayInitial: String,
    val words: Int,
    val isToday: Boolean,
)

/** iOS `StudioDayLogSnapshot`: the Today card's words, streak and last seven days. */
data class StudioDayLogSnapshot(
    val wordsToday: Int,
    val streak: Int,
    val recentDays: List<StudioDayWords>,
) {
    companion object {
        val EMPTY = StudioDayLogSnapshot(wordsToday = 0, streak = 0, recentDays = emptyList())
    }
}

/** iOS `StudioDayLogFile`: `{"days": {"yyyy-MM-dd": words}}`. */
@Serializable
internal data class StudioDayLogFile(val days: Map<String, Int>)

/**
 * iOS `StudioWritingDayLogMath`: date keys, positive deltas, streak and the seven-day strip. A "day" is a local
 * calendar day in [ZoneId] (iOS `Calendar.current`).
 */
object StudioWritingDayLogMath {
    /** Local calendar day as `yyyy-MM-dd`. */
    fun dayKey(instant: Instant, zone: ZoneId): String = dayKey(instant.atZone(zone).toLocalDate())

    fun dayKey(date: LocalDate): String = "%04d-%02d-%02d".format(Locale.ROOT, date.year, date.monthValue, date.dayOfMonth)

    /** Only increases count: deletions and no change are 0. */
    fun positiveDelta(previous: Int, current: Int): Int = maxOf(0, current - previous)

    /**
     * Consecutive local days with words (`> 0`). Today counts once it has words; while today is still at 0, an unbroken
     * run ending yesterday stays alive until the day rolls over.
     */
    fun streak(counts: Map<String, Int>, asOf: Instant, zone: ZoneId): Int {
        val today = asOf.atZone(zone).toLocalDate()
        var offset = if ((counts[dayKey(today)] ?: 0) > 0) 0L else -1L
        var run = 0
        while (true) {
            val key = dayKey(today.plusDays(offset))
            if ((counts[key] ?: 0) <= 0) break
            run += 1
            offset -= 1
        }
        return run
    }

    /** [count] consecutive local days ending on [endingOn]'s day, oldest first. */
    fun recentDays(
        counts: Map<String, Int>,
        count: Int = 7,
        endingOn: Instant,
        zone: ZoneId,
        locale: Locale = Locale.getDefault(),
    ): List<StudioDayWords> {
        if (count <= 0) return emptyList()
        val today = endingOn.atZone(zone).toLocalDate()
        return (0 until count).map { index ->
            val offset = (index - (count - 1)).toLong()
            val day = today.plusDays(offset)
            val key = dayKey(day)
            StudioDayWords(
                dayKey = key,
                weekdayInitial = weekdayInitial(day, locale),
                words = maxOf(0, counts[key] ?: 0),
                isToday = offset == 0L,
            )
        }
    }

    /** iOS `veryShortStandaloneWeekdaySymbols` ("M", "T", …). */
    fun weekdayInitial(day: LocalDate, locale: Locale): String = day.dayOfWeek.getDisplayName(TextStyle.NARROW, locale)

    fun snapshot(
        counts: Map<String, Int>,
        asOf: Instant,
        zone: ZoneId,
        recentDayCount: Int = 7,
        locale: Locale = Locale.getDefault(),
    ): StudioDayLogSnapshot = StudioDayLogSnapshot(
        wordsToday = maxOf(0, counts[dayKey(asOf, zone)] ?: 0),
        streak = streak(counts, asOf, zone),
        recentDays = recentDays(counts, recentDayCount, asOf, zone, locale),
    )
}

/**
 * iOS `StudioWritingDayLog`: the device-local log of words written per day, `Writing/day-log.json` beside the
 * manuscripts. Only positive word-count changes while a chapter is open in the editor are recorded. Never sent to AO3,
 * not in backups or Folder Sync (as iOS), and a corrupt file throws instead of being overwritten.
 *
 * iOS runs this as an actor behind a lock. Here every call runs on the manuscript store's one serial disk lane, so a
 * read and its write never interleave with another call.
 */
class StudioWritingDayLog(
    val path: Path,
    private val zone: () -> ZoneId = { ZoneId.systemDefault() },
    private val now: () -> Instant = { Instant.now() },
    private val dispatcher: CoroutineDispatcher = WritingDocumentStore.diskDispatcher,
) {
    private val mutableRevision = MutableStateFlow(0)

    /** Bumps after each recorded change (iOS `didChangeNotification`). */
    val revision: StateFlow<Int> = mutableRevision.asStateFlow()

    suspend fun counts(): Map<String, Int> = io { read() }

    suspend fun words(on: Instant? = null): Int {
        val key = StudioWritingDayLogMath.dayKey(on ?: now(), zone())
        return maxOf(0, counts()[key] ?: 0)
    }

    suspend fun snapshot(asOf: Instant? = null, recentDayCount: Int = 7): StudioDayLogSnapshot {
        val target = asOf ?: now()
        val all = counts()
        return StudioWritingDayLogMath.snapshot(all, target, zone(), recentDayCount)
    }

    /** Adds a positive delta to [at]'s local day (default now). A delta of 0 or less writes nothing. */
    suspend fun record(delta: Int, at: Instant? = null): Int {
        val key = StudioWritingDayLogMath.dayKey(at ?: now(), zone())
        val updated = io {
            val all = read().toMutableMap()
            val existing = maxOf(0, all[key] ?: 0)
            if (delta <= 0) return@io existing
            val next = existing + delta
            all[key] = next
            WritingDocumentIO.writeJSON(StudioDayLogFile.serializer(), StudioDayLogFile(all), path)
            next
        }
        if (delta > 0) mutableRevision.value += 1
        return updated
    }

    /** Records the increase from [previous] to [current], if any. */
    suspend fun recordChange(previous: Int, current: Int, at: Instant? = null): Int =
        record(StudioWritingDayLogMath.positiveDelta(previous, current), at)

    private fun read(): Map<String, Int> {
        if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS)) return emptyMap()
        return WritingDocumentIO.readJSON(StudioDayLogFile.serializer(), path).days
    }

    private suspend fun <T> io(block: () -> T): T = withContext(dispatcher) { block() }

    companion object {
        const val FILE_NAME = "day-log.json"

        /** `filesDir/Writing/day-log.json`, as iOS's Application Support `Writing/day-log.json`. */
        fun defaultPath(filesDir: Path): Path =
            filesDir.resolve(WritingDocumentPaths.DIRECTORY_NAME).resolve(FILE_NAME)
    }
}

/**
 * iOS `StudioWritingGoal`: the device-local daily goal (default 1,000 words; 0 means off), stored under
 * `writingStudioDailyWordGoal`.
 */
object StudioWritingGoal {
    const val STORAGE_KEY = "writingStudioDailyWordGoal"
    const val DEFAULT_GOAL = 1_000
    val PRESETS: List<Int> = listOf(250, 500, 1_000, 1_500, 2_000)
    const val MAXIMUM = 100_000

    /** iOS `storedValue(in:)`: nothing stored reads as the default; a stored value never goes below 0. */
    fun storedValue(raw: Int?): Int = if (raw == null) DEFAULT_GOAL else maxOf(0, raw)

    fun resolvedGoal(fromStored: Int): Int? = fromStored.takeIf { it > 0 }

    /** iOS `setGoal`: the value written for a goal (0 for off). */
    fun valueToStore(words: Int?): Int = if (words != null && words > 0) words else 0

    fun progress(wordsToday: Int, goal: Int?): Double {
        if (goal == null || goal <= 0) return 0.0
        return (maxOf(0, wordsToday).toDouble() / goal.toDouble()).coerceIn(0.0, 1.0)
    }

    fun percent(wordsToday: Int, goal: Int?): Int = (progress(wordsToday, goal) * 100).roundToInt()

    fun summaryText(goal: Int?): String = if (goal == null || goal <= 0) "Off" else "${goal.grouped()} words"
}

/**
 * iOS `StudioWritingDayLogTracker`: the last word count an open editor reported, so opening a chapter seeds a baseline
 * instead of crediting its existing words to today.
 */
class StudioWritingDayLogTracker {
    var sessionKey: String? = null
        private set
    var lastObservedWords: Int? = null
        private set

    /** Takes an editor word count and returns the positive delta to record, if any. */
    fun receive(words: Int, isReady: Boolean, sessionKey: String): Int {
        val clamped = maxOf(0, words)
        if (!isReady) {
            if (this.sessionKey != sessionKey) {
                this.sessionKey = sessionKey
                lastObservedWords = null
            }
            return 0
        }
        val previous = lastObservedWords
        if (this.sessionKey != sessionKey || previous == null) {
            this.sessionKey = sessionKey
            lastObservedWords = clamped
            return 0
        }
        lastObservedWords = clamped
        return StudioWritingDayLogMath.positiveDelta(previous, clamped)
    }
}

/** The goal sheet's unsaved choice (iOS `StudioWritingGoalSheet`'s state), kept out of the view for tests. */
class StudioWritingGoalDraft(storedGoal: Int) {
    // iOS `loadCurrentGoal`.
    private val current = StudioWritingGoal.resolvedGoal(storedGoal)
    var isEnabled: Boolean by mutableStateOf(current != null)
        private set
    var targetWords: Int by mutableStateOf(current ?: StudioWritingGoal.DEFAULT_GOAL)
        private set
    var customText: String by mutableStateOf((current ?: StudioWritingGoal.DEFAULT_GOAL).toString())
        private set

    fun setGoalEnabled(enabled: Boolean) { isEnabled = enabled }

    fun selectPreset(preset: Int) {
        targetWords = preset
        customText = preset.toString()
    }

    /** iOS `customText.onChange`: digits only; a positive number becomes the target, capped at 100,000. */
    fun updateCustomText(raw: String) {
        val digits = raw.filter(Char::isDigit)
        customText = digits
        digits.toIntOrNull()?.takeIf { it > 0 }?.let { targetWords = minOf(it, StudioWritingGoal.MAXIMUM) }
    }

    /** iOS `resolvedDraftGoal`: the custom number when it is positive, else the target. */
    val resolvedDraftGoal: Int?
        get() {
            customText.filter(Char::isDigit).toIntOrNull()?.takeIf { it > 0 }?.let { return minOf(it, StudioWritingGoal.MAXIMUM) }
            return targetWords.takeIf { it > 0 }
        }

    /** iOS disables Save while the goal is on with no number. */
    val canSave: Boolean get() = !isEnabled || resolvedDraftGoal != null

    /** iOS `saveGoal`: the value to store (0 for off). */
    fun valueToStore(): Int = if (isEnabled) resolvedDraftGoal ?: 0 else 0
}
