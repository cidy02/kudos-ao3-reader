package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import java.text.NumberFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import kotlin.math.roundToInt

/** Pure logic and formatting for the reader's End of Work card (iOS `ReaderEndOfWorkFacts`, board 34, T-496). */
object ReaderEndOfWorkFacts {
    /** Heading: "The End" for completed works, "You're caught up" for WIPs, "End of this copy" behind AO3. */
    fun heading(isComplete: Boolean, copyBehind: Boolean = false): String {
        if (isComplete) return "The End"
        return if (copyBehind) "End of this copy" else "You're caught up"
    }

    /**
     * Reaching the end of the book finishes only a completed work. A work in progress stays
     * Reading (caught up) until the reader moves it themselves.
     */
    fun shouldAutoFinish(isComplete: Boolean, isFinished: Boolean): Boolean = isComplete && !isFinished

    /**
     * Logged reading time in minutes or hours and minutes: "1 h 20 min", "45 min". Null when
     * nothing was logged: the end card never invents a time.
     */
    fun durationString(seconds: Double): String? {
        if (!(seconds > 0)) return null
        // Swift's `.rounded()` rounds half away from zero, as Kotlin's roundToInt does for positives.
        val totalMinutes = if (seconds >= 60) (seconds / 60).roundToInt() else 1
        val hours = totalMinutes / 60
        val minutes = totalMinutes % 60
        if (hours > 0) return if (minutes > 0) "$hours h $minutes min" else "$hours h"
        return "$totalMinutes min"
    }

    /**
     * Subtitle under the title, or null when there is nothing to say.
     * Logged time and finished: "Read in 1 h 20 min over 3 evenings · moved to Finished";
     * logged time only: "Read in 1 h 20 min" ("over N evenings" needs two days or more);
     * finished with no logged time: "Moved to Finished".
     */
    fun subtitle(durationSeconds: Double, isFinished: Boolean, readingDays: Int = 0): String? {
        val over = if (readingDays > 1) " over $readingDays evenings" else ""
        val read = durationString(durationSeconds)?.let { "Read in $it$over" }
        return when {
            read != null && isFinished -> "$read · moved to Finished"
            read != null -> read
            isFinished -> "Moved to Finished"
            else -> null
        }
    }

    /**
     * What the end card says about the reading, read once on arrival at the end (never while
     * the card renders): logged time, and the reading days it spans ("over 3 evenings").
     */
    data class ReadingLog(val durationSeconds: Double = 0.0, val readingDays: Int = 0)

    /** iOS `ReadingInsights.dayBoundaryHour`: a reading day runs from 4:00 to 4:00. */
    const val DAY_BOUNDARY_HOUR = 4

    /**
     * iOS `ReadingInsights.sittingTime(...).day`: the sitting's 4:00-to-4:00 reading day in the
     * zone it was read in ([tzOffsetSeconds]), or in [zone] when no offset was recorded.
     */
    fun readingDay(startedAt: Instant, tzOffsetSeconds: Int?, zone: ZoneId): LocalDate {
        val sittingZone: ZoneId = tzOffsetSeconds
            ?.let { runCatching { ZoneOffset.ofTotalSeconds(it) }.getOrNull() }
            ?: zone
        val local = startedAt.atZone(sittingZone)
        val date = local.toLocalDate()
        return if (local.hour < DAY_BOUNDARY_HOUR) date.minusDays(1) else date
    }

    /** iOS `ReadingQueueFacts.wordsPerMinute`. */
    private const val WORDS_PER_MINUTE = 200.0

    /**
     * iOS `ReadingQueueFacts.readingTimeEstimate(wordCount:)`: rounded to five minutes, at least
     * five; "about 50 min", "about 1 h 5 min". Null without a word count.
     */
    fun queueReadingTimeEstimate(wordCount: Int): String? {
        if (wordCount <= 0) return null
        val raw = wordCount / WORDS_PER_MINUTE
        val minutes = maxOf(5, (raw / 5).roundToInt() * 5)
        val hours = minutes / 60
        val remainder = minutes % 60
        if (hours > 0) return "about $hours h" + if (remainder > 0) " $remainder min" else ""
        return "about $minutes min"
    }

    /** Reading time estimate for a work: "about 50 min" or "about 1 h 20 min". */
    fun readingTimeEstimate(wordCount: Int): String = queueReadingTimeEstimate(wordCount) ?: "about 1 min"

    /** Next work metadata line: "author · 12,400 words · about 50 min". */
    fun nextWorkMeta(author: String, wordCount: Int, numberFormat: NumberFormat = NumberFormat.getIntegerInstance()): String {
        val parts = mutableListOf<String>()
        val trimmed = author.trim()
        if (trimmed.isNotEmpty()) parts += trimmed
        if (wordCount > 0) {
            parts += "${numberFormat.format(wordCount)} words"
            parts += readingTimeEstimate(wordCount)
        }
        return parts.joinToString(" · ")
    }

    /**
     * Next work in the queue relative to the current work. Skips finished works, works pending
     * deletion, and works ineligible under privacy; null when nothing unfinished remains.
     */
    fun nextWorkInQueue(
        orderedWorks: List<SavedWork>,
        currentWorkId: String,
        isEligible: (SavedWork) -> Boolean = { true }
    ): SavedWork? {
        val currentIndex = orderedWorks.indexOfFirst { it.id == currentWorkId }
        if (currentIndex < 0) return null
        // Unfinished works after the current one first, then wrap to the earlier ones.
        val wrapped = orderedWorks.drop(currentIndex + 1) + orderedWorks.take(currentIndex)
        return wrapped.firstOrNull { candidate ->
            candidate.id != currentWorkId && !candidate.isDeleted && !candidate.isFinished && isEligible(candidate)
        }
    }

    /** "Up next in <queue>" and the work it offers. */
    data class UpNext(val queueName: String, val nextWork: SavedWork)

    /**
     * iOS `findUpNext(for:isEligible:)`: the next work from the active (not deleted, not smart)
     * queues that hold the current work, custom queues before Saved for Later. [queues] pairs
     * each queue with its works in queue order.
     */
    fun findUpNext(
        currentWorkId: String,
        queues: List<Pair<ReadingQueue, List<SavedWork>>>,
        isEligible: (SavedWork) -> Boolean = { true }
    ): UpNext? {
        val memberships = queues
            .filter { (queue, works) ->
                !queue.isDeleted && queue.kindRaw != ReadingQueueKind.SMART && works.any { it.id == currentWorkId }
            }
            // Stable: custom queues keep their order, Saved for Later goes last.
            .sortedBy { (queue, _) -> if (queue.kindRaw == ReadingQueueKind.SAVED_FOR_LATER) 1 else 0 }
        for ((queue, works) in memberships) {
            val next = nextWorkInQueue(works, currentWorkId, isEligible) ?: continue
            return UpNext(queue.displayName, next)
        }
        return null
    }
}

/** Shared copy for the end-of-chapter and end-of-work cards (iOS `ReaderEndCopy`). */
object ReaderEndCopy {
    const val AUTHOR_NOTE_HEADING = "Author\u2019s note"

    fun kudosButtonTitle(given: Boolean): String = if (given) "Kudos Given" else "Give Kudos"

    fun bookmarkButtonTitle(isAO3: Boolean, isBookmarked: Boolean): String {
        if (isBookmarked) return "Bookmarked"
        return if (isAO3) "Bookmark" else "Bookmark Page"
    }

    fun bookmarkAccessibilityLabel(isAO3: Boolean, isBookmarked: Boolean): String {
        if (isAO3) return if (isBookmarked) "Edit AO3 bookmark" else "Bookmark on AO3"
        return if (isBookmarked) "Remove page bookmark" else "Bookmark this page"
    }

    const val SUBSCRIBE_NOTE = "Subscribed works show new chapters on Home."
}
