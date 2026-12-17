package io.github.cidy02.kudos.home

import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.library.ReadingSessionFacts
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.WeekFields
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/** Port of iOS `KudosTests/HomeReadingStatsTests.swift` (Home's stats line, T-487). */
class HomeReadingStatsTest {
    private val gmt: ZoneId = ZoneOffset.UTC
    private val monday: WeekFields = WeekFields.of(DayOfWeek.MONDAY, 1)

    private fun at(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0, second: Int = 0): Instant =
        LocalDateTime.of(year, month, day, hour, minute, second).atZone(gmt).toInstant()

    // iOS defaultStatsProduceCleanZeroStrings
    @Test
    fun defaultStatsProduceCleanZeroStrings() {
        val stats = HomeReadingStats()
        assertEquals(0.0, stats.durationSeconds, 0.0)
        assertEquals(0, stats.finishedCount)
        assertEquals(0, stats.streakDays)
        assertEquals("0 m", stats.formattedDuration)
        assertEquals("0 minutes", stats.spokenDuration)
        assertEquals("0-day", stats.formattedStreak)
        assertEquals("0 minutes this week, 0 finished, 0-day streak", stats.accessibilityLabel)
    }

    // iOS formattedDurationRoundsToMinutesAndFormatsHours
    @Test
    fun formattedDurationRoundsToMinutesAndFormatsHours() {
        val thirtyFiveM = HomeReadingStats(durationSeconds = 2100.0)
        assertEquals("35 m", thirtyFiveM.formattedDuration)
        assertEquals("35 minutes", thirtyFiveM.spokenDuration)

        val oneH = HomeReadingStats(durationSeconds = 3600.0)
        assertEquals("1 h", oneH.formattedDuration)
        assertEquals("1 hour", oneH.spokenDuration)

        val twoH = HomeReadingStats(durationSeconds = 7200.0)
        assertEquals("2 h", twoH.formattedDuration)
        assertEquals("2 hours", twoH.spokenDuration)

        val fourHTenM = HomeReadingStats(durationSeconds = 15000.0)
        assertEquals("4 h 10 m", fourHTenM.formattedDuration)
        assertEquals("4 hours 10 minutes", fourHTenM.spokenDuration)
    }

    // Android extra: singular minute, and Swift's `.rounded()` (half away from zero) at 30 s.
    @Test
    fun spokenDurationUsesSingularMinuteAndRoundsHalfUp() {
        assertEquals("1 minute", HomeReadingStats(durationSeconds = 30.0).spokenDuration)
        assertEquals("1 m", HomeReadingStats(durationSeconds = 89.0).formattedDuration)
        assertEquals("1 hour 1 minute", HomeReadingStats(durationSeconds = 3660.0).spokenDuration)
        assertEquals("0 m", HomeReadingStats(durationSeconds = -50.0).formattedDuration)
    }

    // iOS formattedStreakAddsDaySuffix
    @Test
    fun formattedStreakAddsDaySuffix() {
        assertEquals("1-day", HomeReadingStats(streakDays = 1).formattedStreak)
        assertEquals("9-day", HomeReadingStats(streakDays = 9).formattedStreak)
    }

    // iOS accessibilityLabelCombinesSpokenFacts
    @Test
    fun accessibilityLabelCombinesSpokenFacts() {
        val stats = HomeReadingStats(durationSeconds = 15000.0, finishedCount = 2, streakDays = 9)
        assertEquals("4 hours 10 minutes this week, 2 finished, 9-day streak", stats.accessibilityLabel)
    }

    // iOS calculateSumsWeekDurationAndDeduplicatesFinishedWorks
    @Test
    fun calculateSumsWeekDurationAndDeduplicatesFinishedWorks() {
        // Wednesday, Oct 28, 2026, 12:00:00 GMT; weeks start on Monday.
        val now = at(2026, 10, 28, 12)
        val day = 86_400L
        val facts = listOf(
            // Oct 27 (Tuesday, this week): 2 hours, finished work1
            ReadingSessionFacts("work1", now.minusSeconds(day), 7200.0, 15000, didFinish = true),
            // Oct 28 (Wednesday, today): 2 hours 10 min, finished work2
            ReadingSessionFacts("work2", now, 7800.0, 20000, didFinish = true),
            // Oct 28: 10 min on work2, already counted finished
            ReadingSessionFacts("work2", now.plusSeconds(1800), 600.0, 20000, didFinish = true),
            // Oct 10 (over two weeks ago): 3 hours, finished workOld
            ReadingSessionFacts("workOld", now.minusSeconds(18 * day), 10800.0, 30000, didFinish = true)
        )

        val stats = HomeReadingStats.calculate(facts, now = now, zone = gmt, weekFields = monday)

        assertEquals(15600.0, stats.durationSeconds, 0.0)
        assertEquals("4 h 20 m", stats.formattedDuration)
        assertEquals(2, stats.finishedCount)
        assertEquals(2, stats.streakDays)
        assertEquals("2-day", stats.formattedStreak)
    }

    // iOS ReadingLogTests.homeStatsMatchFullLogAfterSessionSaves (stored sittings, edited in place).
    @Test
    fun homeStatsFromStoredSittingsFollowEditsAndDeletes() {
        val now = at(2026, 8, 4, 12) // a Tuesday
        val weekStart = at(2026, 8, 3, 0)
        val current = session("current", "w", weekStart, 120.0)
        val previous = session("previous", "w", weekStart.minusSeconds(600), 600.0)

        val initial = HomeReadingStats.fromSessions(listOf(current, previous), now = now, zone = gmt, weekFields = monday)
        assertEquals(HomeReadingStats(durationSeconds = 120.0, finishedCount = 0, streakDays = 2), initial)

        val edited = current.copy(durationSeconds = 600.0, didFinish = true)
        val refreshed = HomeReadingStats.fromSessions(listOf(edited), now = now, zone = gmt, weekFields = monday)
        assertEquals(HomeReadingStats(durationSeconds = 600.0, finishedCount = 1, streakDays = 1), refreshed)
    }

    // iOS `weeklySessionDescriptor` and `DateInterval.contains` include the week's end instant.
    @Test
    fun weekWindowFollowsTheLocaleFirstDayAndIncludesItsEnd() {
        val now = at(2026, 8, 4, 12)
        val sundayStart = WeekFields.of(DayOfWeek.SUNDAY, 1)
        val sundayNight = session("sun", "a", at(2026, 8, 2, 22), 60.0)
        val nextWeekStart = session("end", "b", at(2026, 8, 10, 0), 120.0)

        val mondayWeek = HomeReadingStats.fromSessions(listOf(sundayNight, nextWeekStart), now = now, zone = gmt, weekFields = monday)
        assertEquals(120.0, mondayWeek.durationSeconds, 0.0)

        val sundayWeek = HomeReadingStats.fromSessions(listOf(sundayNight), now = now, zone = gmt, weekFields = sundayStart)
        assertEquals(60.0, sundayWeek.durationSeconds, 0.0)
    }

    // iOS statsRevisionKeyChangesAcrossDayBoundary
    @Test
    fun statsRevisionKeyChangesAcrossDayBoundary() {
        val lateNight = at(2026, 10, 31, 23, 59, 50)
        val justAfterMidnight = at(2026, 11, 1, 0, 0, 10)
        val sameDayEarlier = lateNight.minusSeconds(600)
        val newestModified = Instant.ofEpochSecond(1_730_419_190)

        val lateNightKey = HomeReadingStats.revisionKey(5, newestModified, lateNight, gmt)
        val midnightKey = HomeReadingStats.revisionKey(5, newestModified, justAfterMidnight, gmt)
        val sameDayKey = HomeReadingStats.revisionKey(5, newestModified, sameDayEarlier, gmt)

        assertNotEquals(lateNightKey, midnightKey)
        assertEquals(lateNightKey, sameDayKey)
    }

    // Android: the live line recomputes on a saved sitting and at midnight (iOS `.task(id: startOfDay)`).
    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun observedStatsUpdateOnSaveAndAtMidnight() = runTest {
        val start = at(2026, 10, 31, 23, 0) // Saturday 23:00
        val clock = { start.plusMillis(testScheduler.currentTime) }
        val sessions = MutableStateFlow(listOf(session("a", "w", at(2026, 10, 31, 9), 600.0)))
        val resumes = MutableStateFlow(0)
        val seen = mutableListOf<HomeReadingStats>()
        val job = launch {
            HomeReadingStats.observe(sessions, resumes, clock = clock, zone = { gmt }).toList(seen)
        }
        runCurrent()
        assertEquals(HomeReadingStats(600.0, 0, 1), seen.last())

        sessions.value = sessions.value + session("b", "w", at(2026, 10, 31, 22), 300.0, didFinish = true)
        runCurrent()
        assertEquals(HomeReadingStats(900.0, 1, 1), seen.last())

        // Monday 01:00, two midnights later: a new week in any locale, and with no reading
        // on Sunday or Monday the streak has ended. Nothing was saved, so only the day ticks did this.
        advanceTimeBy(26 * 3_600_000L)
        runCurrent()
        assertEquals(HomeReadingStats(0.0, 0, 0), seen.last())

        // A sitting saved now starts a new streak.
        sessions.value = sessions.value + session("c", "w", clock(), 60.0)
        runCurrent()
        assertEquals(HomeReadingStats(60.0, 0, 1), seen.last())
        job.cancel()
    }

    private fun session(
        id: String,
        workID: String,
        startedAt: Instant,
        seconds: Double,
        didFinish: Boolean = false
    ) = ReadingSessionEntity(
        id = id,
        workID = workID,
        startedAt = startedAt,
        endedAt = startedAt.plusSeconds(seconds.toLong()),
        durationSeconds = seconds,
        didFinish = didFinish,
        lastModifiedAt = startedAt
    )
}
