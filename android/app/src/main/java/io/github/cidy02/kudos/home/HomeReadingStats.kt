package io.github.cidy02.kudos.home

import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.library.ReadingHistoryScope
import io.github.cidy02.kudos.library.ReadingHistoryTimeline
import io.github.cidy02.kudos.library.ReadingSessionFacts
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flow
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.WeekFields
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Figures for Home's stats line above Resume (port of iOS `HomeReadingStats`, T-487):
 * "4 h 10 m this week · 2 finished · 9-day streak".
 */
data class HomeReadingStats(
    val durationSeconds: Double = 0.0,
    val finishedCount: Int = 0,
    val streakDays: Int = 0
) {
    private val totalMinutes: Int get() = (maxOf(0.0, durationSeconds) / 60.0).roundToInt()

    /** "4 h 10 m", "35 m", "2 h", or "0 m". */
    val formattedDuration: String
        get() {
            val total = totalMinutes
            if (total < 60) return "$total m"
            val hours = total / 60
            val minutes = total % 60
            return if (minutes == 0) "$hours h" else "$hours h $minutes m"
        }

    /** "4 hours 10 minutes", for TalkBack. */
    val spokenDuration: String
        get() {
            val total = totalMinutes
            if (total <= 0) return "0 minutes"
            val parts = mutableListOf<String>()
            if (total >= 60) {
                val h = total / 60
                parts += "$h hour${if (h == 1) "" else "s"}"
            }
            val m = total % 60
            if (m > 0) parts += "$m minute${if (m == 1) "" else "s"}"
            return parts.joinToString(" ")
        }

    /** "9-day". */
    val formattedStreak: String get() = "$streakDays-day"

    /** iOS `accessibilityLabel`: the whole line as one spoken sentence. */
    val accessibilityLabel: String
        get() = "$spokenDuration this week, $finishedCount finished, $streakDays-day streak"

    companion object {
        /**
         * iOS `HomeReadingStats.calculate(facts:now:calendar:)`: seconds and distinct finished
         * works for sittings that started in this calendar week, and the current streak.
         *
         * The week is the locale's week containing [now] (iOS `dateInterval(of: .weekOfYear)`),
         * and, like iOS's `DateInterval.contains` and `weeklySessionDescriptor`, its end is
         * inclusive. The streak reads every sitting, as iOS's Home does (no privacy filter).
         */
        fun calculate(
            facts: List<ReadingSessionFacts>,
            now: Instant = Instant.now(),
            zone: ZoneId = ZoneId.systemDefault(),
            weekFields: WeekFields = WeekFields.of(Locale.getDefault())
        ): HomeReadingStats {
            val week = ReadingHistoryTimeline.period(ReadingHistoryScope.Week, now, zone, weekFields)
            val weekFacts = facts.filter { it.startedAt >= week.start && it.startedAt <= week.end }
            return HomeReadingStats(
                durationSeconds = weekFacts.sumOf { it.durationSeconds },
                finishedCount = weekFacts.filter { it.didFinish }.map { it.workID }.toSet().size,
                streakDays = ReadingHistoryTimeline.streak(
                    through = now,
                    isToday = true,
                    facts = facts,
                    zone = zone
                )
            )
        }

        /** iOS `calculate(in:)` reads stored sittings; Android reads `ReadingLogDao.observeSessions()`. */
        fun fromSessions(
            sessions: List<ReadingSessionEntity>,
            now: Instant = Instant.now(),
            zone: ZoneId = ZoneId.systemDefault(),
            weekFields: WeekFields = WeekFields.of(Locale.getDefault())
        ): HomeReadingStats = calculate(sessions.map(::facts), now, zone, weekFields)

        private fun facts(session: ReadingSessionEntity) = ReadingSessionFacts(
            workID = session.workID,
            startedAt = session.startedAt,
            durationSeconds = session.durationSeconds,
            wordCount = session.wordCount,
            didFinish = session.didFinish,
            sessionID = session.id
        )

        /**
         * iOS `revisionKey`: changes when the sittings change or the day turns, so the line
         * never shows yesterday's week or streak after midnight.
         */
        fun revisionKey(
            sessionCount: Int,
            newestModified: Instant?,
            now: Instant = Instant.now(),
            zone: ZoneId = ZoneId.systemDefault()
        ): String {
            val day = now.atZone(zone).toLocalDate().atStartOfDay(zone).toEpochSecond()
            return "$sessionCount|${newestModified?.toEpochMilli() ?: 0}|$day"
        }

        /**
         * Home's live figures: recomputed whenever a sitting is saved or deleted ([sessions],
         * as iOS listens for `ModelContext.didSave` touching sessions) and whenever the day
         * turns. iOS keys this on `.task(id: startOfDay)` and the scene becoming active;
         * Android ticks at the next midnight while observed and re-reads the date on every
         * [resumes] emission, since a sleeping device can miss the timer.
         */
        fun observe(
            sessions: Flow<List<ReadingSessionEntity>>,
            resumes: Flow<Int>,
            clock: () -> Instant = Instant::now,
            zone: () -> ZoneId = ZoneId::systemDefault
        ): Flow<HomeReadingStats> {
            val midnights = flow {
                while (true) {
                    emit(Unit)
                    delay(untilNextDay(clock(), zone()).toMillis() + 1_000)
                }
            }
            val today = combine(midnights, resumes) { _, _ -> clock().atZone(zone()).toLocalDate() }
                .distinctUntilChanged()
            return combine(sessions, today) { rows, _ -> fromSessions(rows, now = clock(), zone = zone()) }
                .distinctUntilChanged()
        }

        /** How long until the next start of day in [zone], so Home can recompute at midnight. */
        fun untilNextDay(now: Instant, zone: ZoneId): Duration {
            val next = now.atZone(zone).toLocalDate().plusDays(1).atStartOfDay(zone).toInstant()
            return Duration.between(now, next)
        }
    }
}
