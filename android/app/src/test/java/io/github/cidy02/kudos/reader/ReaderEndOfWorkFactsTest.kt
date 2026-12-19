package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import java.text.NumberFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors iOS `ReaderEndOfWorkTests` (KudosTests/ReaderEndOfWorkTests.swift), pure parts. */
class ReaderEndOfWorkFactsTest {
    // iOS `headingMatchesCompletionState`
    @Test
    fun headingMatchesCompletionState() {
        assertEquals("The End", ReaderEndOfWorkFacts.heading(isComplete = true))
        assertEquals("You're caught up", ReaderEndOfWorkFacts.heading(isComplete = false))
    }

    // iOS `reachingTheEndNeverFinishesAWorkInProgress`
    @Test
    fun reachingTheEndNeverFinishesAWorkInProgress() {
        assertTrue(ReaderEndOfWorkFacts.shouldAutoFinish(isComplete = true, isFinished = false))
        assertFalse(ReaderEndOfWorkFacts.shouldAutoFinish(isComplete = true, isFinished = true))
        assertFalse(ReaderEndOfWorkFacts.shouldAutoFinish(isComplete = false, isFinished = false))
    }

    // iOS `durationFormattingHandlesVariousIntervals`
    @Test
    fun durationFormattingHandlesVariousIntervals() {
        assertEquals("1 h 20 min", ReaderEndOfWorkFacts.durationString(4800.0))
        assertEquals("1 h", ReaderEndOfWorkFacts.durationString(3600.0))
        assertEquals("2 h", ReaderEndOfWorkFacts.durationString(7200.0))
        assertEquals("25 min", ReaderEndOfWorkFacts.durationString(1500.0))
        // Logged time under a minute rounds up to 1 min.
        assertEquals("1 min", ReaderEndOfWorkFacts.durationString(45.0))
        // No logged time: nothing is invented.
        assertNull(ReaderEndOfWorkFacts.durationString(0.0))
    }

    // iOS `subtitleOmitsReadInWithoutLoggedTimeAndNeedsFinishedForMoved`
    @Test
    fun subtitleOmitsReadInWithoutLoggedTimeAndNeedsFinishedForMoved() {
        assertEquals("Read in 1 h 20 min · moved to Finished", ReaderEndOfWorkFacts.subtitle(4800.0, isFinished = true))
        assertEquals("Read in 1 h 20 min", ReaderEndOfWorkFacts.subtitle(4800.0, isFinished = false))
        assertEquals("Moved to Finished", ReaderEndOfWorkFacts.subtitle(0.0, isFinished = true))
        assertNull(ReaderEndOfWorkFacts.subtitle(0.0, isFinished = false))
    }

    // iOS `subtitleSaysOverHowManyEveningsOnceTheReadingSpansTwoDays`
    @Test
    fun subtitleSaysOverHowManyEveningsOnceTheReadingSpansTwoDays() {
        assertEquals("Read in 1 h 20 min over 3 evenings · moved to Finished",
            ReaderEndOfWorkFacts.subtitle(4800.0, isFinished = true, readingDays = 3))
        assertEquals("Read in 1 h 20 min over 2 evenings",
            ReaderEndOfWorkFacts.subtitle(4800.0, isFinished = false, readingDays = 2))
        // One day is not "over 1 evening".
        assertEquals("Read in 1 h 20 min", ReaderEndOfWorkFacts.subtitle(4800.0, isFinished = false, readingDays = 1))
        // No logged time: no count of evenings either.
        assertEquals("Moved to Finished", ReaderEndOfWorkFacts.subtitle(0.0, isFinished = true, readingDays = 3))
    }

    // iOS `eveningsAreHabitsReadingDays`: 4:00 to 4:00, in the zone each sitting was read in.
    @Test
    fun eveningsAreHabitsReadingDays() {
        val monday = Instant.parse("2025-12-01T00:00:00Z")
        val utc = ZoneOffset.UTC
        fun day(hours: Double, tz: Int? = null): LocalDate =
            ReaderEndOfWorkFacts.readingDay(monday.plusSeconds((hours * 3600).toLong()), tz, utc)
        // Monday 23:30 and 01:00 that night: one evening.
        assertEquals(day(23.5), day(25.0))
        // 03:59 still belongs to the evening before; 04:01 is a new day.
        assertEquals(day(20.0), day(24 + 3 + 59 / 60.0))
        assertEquals(LocalDate.of(2025, 12, 2), day(24 + 4 + 1 / 60.0))
        // Tuesday 06:00 UTC read at UTC-8 was Monday 22:00 there: the same evening as Monday 20:00.
        assertEquals(day(20.0), day(30.0, tz = -8 * 3600))
    }

    // iOS `readingTimeEstimateCalculatesEstimatedTime`
    @Test
    fun readingTimeEstimateCalculatesEstimatedTime() {
        assertEquals("about 50 min", ReaderEndOfWorkFacts.readingTimeEstimate(10_000))
        assertEquals("about 1 h", ReaderEndOfWorkFacts.readingTimeEstimate(12_400))
        assertEquals("about 1 min", ReaderEndOfWorkFacts.readingTimeEstimate(0))
    }

    // iOS `nextWorkMetaFormatsAuthorAndStats`
    @Test
    fun nextWorkMetaFormatsAuthorAndStats() {
        val format = NumberFormat.getIntegerInstance(Locale.US)
        assertEquals("hearthwitch · 12,400 words · about 1 h",
            ReaderEndOfWorkFacts.nextWorkMeta("hearthwitch", 12_400, format))
        assertEquals("hearthwitch", ReaderEndOfWorkFacts.nextWorkMeta("hearthwitch", 0, format))
        assertEquals("10,000 words · about 50 min", ReaderEndOfWorkFacts.nextWorkMeta("", 10_000, format))
    }

    private fun work(title: String, finished: Boolean = false, deleted: Boolean = false) =
        SavedWork(title = title, author = "Author", isFinished = finished, isDeleted = deleted)

    // iOS `nextWorkInQueueSelectsSubsequentUnfinishedWork`
    @Test
    fun nextWorkInQueueSelectsSubsequentUnfinishedWork() {
        val w1 = work("Work 1", finished = true)
        val w2 = work("Work 2")
        val w3 = work("Work 3")
        val queue = listOf(w1, w2, w3)
        assertEquals(w2.id, ReaderEndOfWorkFacts.nextWorkInQueue(queue, w1.id)?.id)
        assertEquals(w3.id, ReaderEndOfWorkFacts.nextWorkInQueue(queue, w2.id)?.id)
    }

    // iOS `nextWorkInQueueWrapsToEarlierUnfinishedWorkIfSubsequentAllFinished`
    @Test
    fun nextWorkInQueueWrapsToEarlierUnfinishedWork() {
        val w1 = work("Work 1")
        val w2 = work("Work 2", finished = true)
        val w3 = work("Work 3", finished = true)
        assertEquals(w1.id, ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1, w2, w3), w2.id)?.id)
    }

    // iOS `nextWorkInQueueIsNilWhenEveryOtherWorkIsFinished`
    @Test
    fun nextWorkInQueueIsNilWhenEveryOtherWorkIsFinished() {
        val w1 = work("Work 1")
        val w2 = work("Work 2", finished = true)
        assertNull(ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1, w2), w1.id))
    }

    // iOS `nextWorkInQueueReturnsNilWhenSingleWorkOrNotFound`
    @Test
    fun nextWorkInQueueReturnsNilWhenSingleWorkOrNotFound() {
        val w1 = work("Work 1")
        val other = work("Other")
        assertNull(ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1), w1.id))
        assertNull(ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1), other.id))
    }

    // iOS `nextWorkInQueueSkipsPendingDeletionWorks`
    @Test
    fun nextWorkInQueueSkipsPendingDeletionWorks() {
        val w1 = work("Work 1", finished = true)
        val w2 = work("Work 2", deleted = true)
        val w3 = work("Work 3")
        assertEquals(w3.id, ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1, w2, w3), w1.id)?.id)
    }

    // iOS `nextWorkInQueueRespectsEligibilityFilter`
    @Test
    fun nextWorkInQueueRespectsEligibilityFilter() {
        val w1 = work("Work 1", finished = true)
        val w2 = work("Work 2")
        val w3 = work("Work 3")
        val next = ReaderEndOfWorkFacts.nextWorkInQueue(listOf(w1, w2, w3), w1.id) { it.id != w2.id }
        assertEquals(w3.id, next?.id)
    }

    // iOS `findUpNext(for:isEligible:)`: custom queues first, Saved for Later last, deleted skipped.
    @Test
    fun upNextPrefersCustomQueuesAndSkipsDeletedAndSmartOnes() {
        val current = work("Current")
        val laterNext = work("Later next")
        val customNext = work("Custom next")
        val deletedNext = work("Deleted queue next")
        val later = ReadingQueue(name = ReadingQueueKind.SAVED_FOR_LATER_NAME, kindRaw = ReadingQueueKind.SAVED_FOR_LATER)
        val custom = ReadingQueue(name = "Beach reads")
        val gone = ReadingQueue(name = "Gone", isDeleted = true)
        val smart = ReadingQueue(name = "Smart", kindRaw = ReadingQueueKind.SMART)
        val found = ReaderEndOfWorkFacts.findUpNext(current.id, listOf(
            later to listOf(current, laterNext),
            gone to listOf(current, deletedNext),
            smart to listOf(current, deletedNext),
            custom to listOf(customNext, current)
        ))
        assertEquals("Beach reads", found?.queueName)
        assertEquals(customNext.id, found?.nextWork?.id)

        // A custom queue with nothing left falls through to Saved for Later.
        val fallback = ReaderEndOfWorkFacts.findUpNext(current.id, listOf(
            custom to listOf(current, work("Done", finished = true)),
            later to listOf(current, laterNext)
        ))
        assertEquals(laterNext.id, fallback?.nextWork?.id)

        // Not in any queue: nothing is offered.
        assertNull(ReaderEndOfWorkFacts.findUpNext(current.id, listOf(custom to listOf(customNext))))
    }
}
