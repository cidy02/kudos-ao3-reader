package io.github.cidy02.kudos.reader

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import java.time.Instant
import java.time.ZoneOffset
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The end card's reading log (iOS `ReaderEndOfWorkFacts.readingLog` / `readingDayCount`), read
 * from the stored sittings plus the reader's open one. Invented works and times only.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReaderEndOfWorkLogTest {
    private lateinit var database: KudosDatabase
    private lateinit var service: ReadingLogService
    private val monday = Instant.parse("2025-12-01T00:00:00Z")
    private var now = monday.plusSeconds(7 * DAY)

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        service = ReadingLogService(
            dao = database.readingLogDao(),
            clock = { now },
            zoneIdProvider = { ZoneOffset.UTC }
        )
    }

    @After
    fun tearDown() {
        database.close()
    }

    /** A half-hour sitting [startHours] after Monday 00:00 UTC. */
    private suspend fun sitting(workId: String, startHours: Double, tz: Int? = null, id: String = "s$startHours") {
        val start = monday.plusSeconds((startHours * HOUR).toLong())
        database.readingLogDao().upsertSession(ReadingSessionEntity(
            id = "$workId-$id", workID = workId, startedAt = start, endedAt = start.plusSeconds(1800),
            durationSeconds = 1800.0, tzOffsetSeconds = tz, lastModifiedAt = start.plusSeconds(1800)
        ))
    }

    // iOS `theEndCardSaysOverTwoEveningsFromTheReadingLog`
    @Test
    fun theEndCardSaysOverTwoEveningsFromTheReadingLog() = runTest {
        sitting(WORK, 20.0)
        sitting(WORK, 24 + 21.0)
        sitting("other-work", 50.0)
        val log = service.endOfWorkLog(WORK)
        assertEquals(ReaderEndOfWorkFacts.ReadingLog(durationSeconds = 3600.0, readingDays = 2), log)
        assertEquals("Read in 1 h over 2 evenings · moved to Finished",
            ReaderEndOfWorkFacts.subtitle(log.durationSeconds, isFinished = true, readingDays = log.readingDays))
    }

    // iOS `eveningsAreHabitsReadingDays`, through the stored sittings
    @Test
    fun eveningsUseEachSittingsOwnZone() = runTest {
        sitting(WORK, 20.0)
        // Tuesday 06:00 UTC read at UTC-8 is Monday 22:00 there.
        sitting(WORK, 30.0, tz = -8 * 3600)
        assertEquals(1, service.endOfWorkLog(WORK).readingDays)
    }

    // iOS `theOpenSittingCountsOnceTheReadingLogWouldKeepIt`
    @Test
    fun theOpenSittingCountsOnceTheReadingLogWouldKeepIt() = runTest {
        sitting(WORK, 20.0)
        val work = SavedWork(id = WORK, title = "Reopened", author = "a")
        now = monday.plusSeconds(2 * DAY + 20 * HOUR)
        service.startSession(work)

        now = now.plusSeconds(ReadingLogService.MINIMUM_PERSISTABLE_SECONDS.toLong() - 1)
        val brief = service.endOfWorkLog(WORK)
        assertEquals(1, brief.readingDays)
        // The open sitting's time still counts toward "Read in", as on iOS.
        assertEquals(1800.0 + ReadingLogService.MINIMUM_PERSISTABLE_SECONDS - 1, brief.durationSeconds, 0.001)

        now = now.plusSeconds(1)
        assertEquals(2, service.endOfWorkLog(WORK).readingDays)
        service.endSession(work)
    }

    @Test
    fun aWorkWithNoSittingsHasNoLog() = runTest {
        assertEquals(ReaderEndOfWorkFacts.ReadingLog(), service.endOfWorkLog(WORK))
    }

    private companion object {
        const val WORK = "33333333-3333-4333-8333-333333333333"
        const val HOUR = 3600L
        const val DAY = 86_400L
    }
}
