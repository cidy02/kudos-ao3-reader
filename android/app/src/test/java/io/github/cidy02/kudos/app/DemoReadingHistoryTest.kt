package io.github.cidy02.kudos.app

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.reader.ReadingLogService
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.time.YearMonth
import java.time.ZoneId
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Port of iOS `KudosTests/DemoReadingHistoryTests.swift` (SHELL-14). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class DemoReadingHistoryTest {
    private lateinit var database: KudosDatabase
    private lateinit var workRepository: WorkRepository
    private lateinit var queueRepository: ReadingQueueRepository
    private lateinit var tempDir: Path
    private val fixedNow = Instant.parse("2026-07-31T12:00:00Z")
    private val zone = ZoneId.of("UTC")

    @Before
    fun setUp() {
        val context: Context = ApplicationProvider.getApplicationContext()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        tempDir = Files.createTempDirectory("kudos-demo-history-test")
        workRepository = WorkRepository(database = database, fileStore = WorkFileStore(tempDir), clock = { fixedNow })
        queueRepository = ReadingQueueRepository(database = database, clock = { fixedNow })
    }

    @After
    fun tearDown() {
        database.close()
        tempDir.toFile().deleteRecursively()
    }

    // iOS DemoReadingHistoryTests.seedsReadingHistoryAcrossMultipleMonthsWhenDemoIsOn
    @Test
    fun seedsReadingHistoryAcrossMultipleMonthsWhenDemoIsOn() = runTest {
        DemoLibrary.seed(database, workRepository, queueRepository, clock = { fixedNow }, zone = zone)

        val sessions = database.readingLogDao().getAllSessions()
        assertFalse("Demo library should seed reading sessions", sessions.isEmpty())

        val distinctMonths = sessions.map { YearMonth.from(it.startedAt.atZone(zone)) }.toSet()
        assertTrue("Reading sessions must span across more than one month", distinctMonths.size > 1)

        val workIDs = database.workDao().getAll().map { it.id }.toSet()
        for (session in sessions) {
            assertTrue("Session should map to a seeded demo work", session.workID in workIDs)
            assertTrue(
                "Session duration should meet minimum persistable duration",
                session.durationSeconds >= ReadingLogService.MINIMUM_PERSISTABLE_SECONDS
            )
            assertTrue("Session must have a denormalised work title", session.workTitle.isNotEmpty())
        }
    }
}
