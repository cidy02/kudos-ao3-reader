package io.github.cidy02.kudos.reader

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.lifecycle.viewModelScope
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.backup.ChapterTiming
import io.github.cidy02.kudos.backup.toBackupReadingSession
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionMode
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import java.time.Instant
import kotlin.coroutines.ContinuationInterceptor
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * D7 chapter timing and the T-536 snapshot as [ReadingLogService] records them during a sitting.
 * Each test names the iOS test it mirrors (`KudosTests/InsightsP3DataTests.swift` "D7 recording").
 * Invented works and times only.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReadingLogChapterTimingTest {
    private lateinit var database: KudosDatabase
    private lateinit var service: ReadingLogService
    private val t0 = Instant.parse("2026-06-26T12:00:00Z")
    private var now = t0

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        service = ReadingLogService(dao = database.readingLogDao(), clock = { now })
    }

    @After
    fun tearDown() {
        database.close()
    }

    /** iOS `chapter(_:)`: spine 0 is the preface, so story chapter = spine - 1. */
    private fun chapter(spine: Int) = ReadingLogService.ChapterPosition(spineIndex = spine, storyChapter = spine - 1)

    /** iOS `longWork`: 12 chapters of [wordsPerChapter] words, counted in words. */
    private fun longWork(id: String = WORK_ID, wordsPerChapter: Int = 3_000) = SavedWork(
        id = id,
        title = "Long",
        author = "A",
        chapters = "12/12",
        chapterWordCountsJSON = List(12) { wordsPerChapter }.joinToString(",", "[", "]"),
        wordUnitRaw = "words"
    )

    private fun at(seconds: Long) {
        now = t0.plusSeconds(seconds)
    }

    /** iOS `readSitting`: spine items [spines] one after another, [secondsPerChapter] in each. */
    private suspend fun readSitting(work: SavedWork, spines: IntRange, secondsPerChapter: Long, from: Long = 0) {
        at(from)
        service.startSession(work)
        at(from + 1)
        service.noteActivity(work.id, chapter(spines.first))
        var clock = from + 1
        for (spine in spines.drop(1)) {
            clock += secondsPerChapter
            at(clock)
            service.noteActivity(work.id, chapter(spine))
        }
        at(clock + 1)
        service.endSession(work)
    }

    private suspend fun rows() = database.readingLogDao().getAllSessions()

    /** Twenty earlier chapters at 5 words a second (3,000 words in 600 s), iOS `history`. */
    private suspend fun insertPaceHistory(secondsEach: Double = 600.0): ReadingSessionEntity {
        val history = ReadingSessionEntity(
            id = "history", workID = "older-work", startedAt = t0.minusSeconds(90_000),
            endedAt = t0.minusSeconds(80_000), durationSeconds = 12_000.0, modeRaw = "read",
            lastModifiedAt = t0.minusSeconds(80_000),
            chapterSecondsJSON = ReadingChapterTiming.encodeSeconds((1..20).associateWith { secondsEach }),
            chapterWordsJSON = ReadingChapterTiming.encodeWords((1..20).associateWith { 3_000 }),
            skimmedChaptersJSON = "[]"
        )
        database.readingLogDao().upsertSession(history)
        return history
    }

    // iOS aSittingRecordsSecondsInEachChapterAndOnlyInteriorOnesAreMeasuredWhole
    @Test
    fun aSittingRecordsSecondsInEachChapterAndOnlyInteriorOnesAreMeasuredWhole() = runTest {
        readSitting(longWork(), 2..5, secondsPerChapter = 200)
        val session = rows().single()
        val seconds = ReadingChapterTiming.decodeSeconds(session.chapterSecondsJSON)
        // Time before a move belongs to the chapter being left: 2, 3 and 4 get 200 each (the first
        // report's own second goes to spine 2), 5 has the closing second only.
        assertEquals(200.0, seconds[3]!!, 0.0)
        assertEquals(200.0, seconds[4]!!, 0.0)
        assertTrue(seconds[2]!! >= 200.0)
        assertEquals(1.0, seconds[5]!!, 0.0)
        // Spines 3 and 4 were entered from the one before and left for the next.
        val words = ReadingChapterTiming.decodeWords(session.chapterWordsJSON)
        assertEquals(setOf(3, 4), words.keys)
        assertEquals(3_000, words[3])
        // Judgement was stored even though nothing could be skimmed without history.
        assertEquals("[]", session.skimmedChaptersJSON)
        assertEquals("[]", session.skimmedStoryChaptersJSON)
        assertEquals(false, session.peekedAtEnding)
        assertEquals(listOf(1, 2, 3, 4), ReadingChapterTiming.decodeList(session.reachedStoryChaptersJSON))
        // The seconds credited add up to the active time the sitting already recorded.
        assertEquals(session.activeSeconds!!, seconds.values.sum(), 1e-9)
    }

    // iOS aSittingWithNoChapterSignalStoresNothing
    @Test
    fun aSittingWithNoChapterSignalStoresNothing() = runTest {
        val work = longWork()
        service.startSession(work)
        at(60)
        service.noteActivity(work.id)
        at(90)
        service.endSession(work)
        val session = rows().single()
        assertNull(session.chapterSecondsJSON)
        assertNull(session.chapterWordsJSON)
        assertNull(session.skimmedChaptersJSON)
        assertNull(session.skimmedStoryChaptersJSON)
        assertNull(session.reachedStoryChaptersJSON)
        assertNull(session.endedAtChapterEnd)
        assertNull(session.peekedAtEnding)
        // The snapshot is still taken: it does not depend on the reader's chapters.
        assertTrue(session.metadataSnapshotRecorded)
    }

    // iOS skimIsJudgedOnceFromPriorPaceAndStaysWhenPaceChanges
    @Test
    fun skimIsJudgedOnceFromPriorPaceAndStaysWhenPaceChanges() = runTest {
        val history = insertPaceHistory()
        // The new sitting spends 100 s in each of its interior chapters: under half of 600 s.
        readSitting(longWork(), 2..6, secondsPerChapter = 100)
        val fresh = rows().first { it.id != history.id }
        assertEquals(listOf(3, 4, 5), ReadingChapterTiming.decodeList(fresh.skimmedChaptersJSON))
        assertEquals(listOf(2, 3, 4), ReadingChapterTiming.decodeList(fresh.skimmedStoryChaptersJSON))

        // The reader slows down afterwards: a past sitting is never re-judged.
        database.readingLogDao().upsertSession(
            history.copy(chapterSecondsJSON = ReadingChapterTiming.encodeSeconds((1..20).associateWith { 30.0 }))
        )
        assertEquals(fresh.skimmedChaptersJSON, rows().first { it.id == fresh.id }.skimmedChaptersJSON)
    }

    // iOS listenedSittingsAndCharacterWorksAreNeverJudged
    @Test
    fun listenedSittingsAndCharacterWorksAreNeverJudged() = runTest {
        insertPaceHistory()
        val listened = longWork()
        service.startSession(listened)
        service.setMode(ReadingSessionMode.LISTEN, listened.id, playbackRate = 1.0)
        at(1)
        service.noteActivity(listened.id, chapter(2))
        at(200)
        service.noteActivity(listened.id, chapter(3))
        at(400)
        service.noteActivity(listened.id, chapter(4))
        at(401)
        service.endSession(listened)
        val listenRow = rows().single { it.workID == listened.id }
        assertNotNull(listenRow.chapterSecondsJSON)
        assertNull(listenRow.skimmedChaptersJSON)
        assertNull(listenRow.chapterWordsJSON)

        val characters = longWork(id = OTHER_WORK_ID).copy(wordUnitRaw = "characters")
        readSitting(characters, 2..5, secondsPerChapter = 200, from = 1_000)
        val row = rows().single { it.workID == characters.id }
        assertNull(row.skimmedChaptersJSON)
        assertNull(row.chapterWordsJSON)
        assertNotNull(row.chapterSecondsJSON)
    }

    // iOS jumpingToTheLastChapterFromTheStartIsAPeek
    @Test
    fun jumpingToTheLastChapterFromTheStartIsAPeek() = runTest {
        val work = longWork()
        service.startSession(work)
        at(20)
        service.noteActivity(work.id, chapter(2))
        at(80)
        service.noteActivity(work.id, chapter(13))
        at(100)
        service.endSession(work)
        assertEquals(true, rows().single().peekedAtEnding)
    }

    /** A work already finished when the visit opened never peeks (iOS `!wasFinishedAtStart`). */
    @Test
    fun aRereadNeverPeeks() = runTest {
        val work = longWork().copy(isFinished = true)
        service.startSession(work)
        at(20)
        service.noteActivity(work.id, chapter(2))
        at(80)
        service.noteActivity(work.id, chapter(13))
        at(100)
        service.endSession(work)
        assertEquals(false, rows().single().peekedAtEnding)
    }

    // iOS aSittingEndsOnAChapterWhenTheSavedPositionIsAtItsEnd
    @Test
    fun aSittingEndsOnAChapterWhenTheSavedPositionIsAtItsEnd() = runTest {
        val work = longWork().copy(
            readiumLocator = ReaderLocatorCodec.encodeEnvelope(
                """{"href":"c3.xhtml","locations":{"progression":0.97,"totalProgression":0.3}}"""
            )
        )
        readSitting(work, 2..4, secondsPerChapter = 30)
        assertEquals(true, rows().single().endedAtChapterEnd)
    }

    /** iOS `finalChapterFraction`: a locator with no chapter fraction records no ending. */
    @Test
    fun aLocatorWithoutAChapterFractionRecordsNoEnding() = runTest {
        val work = longWork().copy(
            readiumLocator = ReaderLocatorCodec.encodeEnvelope("""{"href":"c3.xhtml","locations":{"totalProgression":0.3}}"""),
            lastScrollFraction = 0.99,
            lastSpineIndex = 3
        )
        readSitting(work, 2..4, secondsPerChapter = 30)
        assertNull(rows().single().endedAtChapterEnd)
    }

    // iOS aPausedAndResumedSittingKeepsTheJudgementItAlreadyMade
    @Test
    fun aPausedAndResumedSittingKeepsTheJudgementItAlreadyMade() = runTest {
        val history = insertPaceHistory()
        val work = longWork()
        service.startSession(work)
        at(1)
        service.noteActivity(work.id, chapter(2))
        at(101)
        service.noteActivity(work.id, chapter(3))
        at(201)
        service.noteActivity(work.id, chapter(4))
        at(301)
        service.noteActivity(work.id, chapter(5))
        at(302)
        service.pauseSession(work)
        val row = rows().first { it.id != history.id }
        assertEquals(listOf(3, 4), ReadingChapterTiming.decodeList(row.skimmedChaptersJSON))

        // The pace moves while the sitting is backgrounded: 3 and 4 would no longer be skimmed.
        database.readingLogDao().upsertSession(
            history.copy(chapterSecondsJSON = ReadingChapterTiming.encodeSeconds((1..20).associateWith { 20.0 }))
        )
        at(400)
        service.resumeSession(work.id)
        at(500)
        service.noteActivity(work.id, chapter(6))
        at(501)
        service.endSession(work)
        val after = ReadingChapterTiming.decodeList(rows().first { it.id == row.id }.skimmedChaptersJSON)
        assertTrue(after.contains(3))
        assertTrue(after.contains(4))
    }

    /**
     * iOS `persist`: the snapshot is taken when the row is first written and kept on every later
     * checkpoint, even after the work is retagged; the reached chapters only grow.
     */
    @Test
    fun theSnapshotIsTakenOnceAndALaterCheckpointKeepsIt() = runTest {
        val work = longWork().copy(workFandoms = listOf("First Fandom"), rating = "General Audiences")
        service.startSession(work)
        at(1)
        service.noteActivity(work.id, chapter(2))
        at(30)
        service.pauseSession(work)
        val first = rows().single()
        assertEquals(listOf("First Fandom"), first.fandoms)

        at(40)
        service.resumeSession(work.id)
        at(70)
        service.noteActivity(work.id, chapter(3))
        at(80)
        service.endSession(work.copy(workFandoms = listOf("Retagged"), rating = "Mature", title = "New title"))
        val row = rows().single()
        assertEquals(listOf("First Fandom"), row.fandoms)
        assertEquals("General Audiences", row.rating)
        // The fields Android always rewrote still follow the work.
        assertEquals("New title", row.workTitle)
        assertEquals(listOf(1, 2), ReadingChapterTiming.decodeList(row.reachedStoryChaptersJSON))
    }

    /** A checkpoint never lowers a finish the row already holds (iOS `existing.didFinish || didFinish`). */
    @Test
    fun aCheckpointKeepsAFinishTheRowAlreadyHolds() = runTest {
        val work = longWork()
        service.startSession(work)
        at(30)
        service.pauseSession(work)
        val row = rows().single()
        database.readingLogDao().upsertSession(row.copy(didFinish = true))
        at(40)
        service.resumeSession(work.id)
        at(60)
        service.endSession(work)
        assertTrue(rows().single().didFinish)
    }

    /**
     * Android marks activity only when the locator moves, so the reader's first place only tells
     * the log where it is: active time is unchanged, and the next move credits the gap to it.
     */
    @Test
    fun locatingTheFirstChapterMarksNoActivity() = runTest {
        val work = longWork()
        service.startSession(work)
        at(10)
        service.locateChapter(work.id, chapter(4))
        at(70)
        service.noteActivity(work.id, chapter(5))
        // A later locate is ignored: moves are counted only with the activity that made them.
        service.locateChapter(work.id, chapter(9))
        at(100)
        service.endSession(work)
        val row = rows().single()
        assertEquals(100.0, row.activeSeconds!!, 0.0)
        val seconds = ReadingChapterTiming.decodeSeconds(row.chapterSecondsJSON)
        assertEquals(mapOf(4 to 70.0, 5 to 30.0), seconds)
        assertNull(seconds[9])
    }

    // iOS InsightsP3BackupTests: a recorded sitting exports its timing and snapshot, and every
    // value is one a restore keeps.
    @Test
    fun aRecordedSittingExportsValuesARestoreKeeps() = runTest {
        insertPaceHistory()
        readSitting(longWork().copy(workFandoms = listOf("Fandom")), 2..6, secondsPerChapter = 100)
        val exported = rows().first { it.workID == WORK_ID }.toBackupReadingSession()
        assertTrue(ChapterTiming.isValidSeconds(exported.chapterSecondsJSON))
        assertTrue(ChapterTiming.isValidWords(exported.chapterWordsJSON))
        assertTrue(ChapterTiming.isValidList(exported.skimmedChaptersJSON))
        assertTrue(ChapterTiming.isValidList(exported.skimmedStoryChaptersJSON))
        assertTrue(ChapterTiming.isValidList(exported.reachedStoryChaptersJSON))
        assertEquals(true, exported.metadataSnapshotRecorded)
        assertEquals(listOf("Fandom"), exported.fandoms)
        assertEquals(false, exported.peekedAtEnding)
    }

    /**
     * The reader's own path: the view model maps each place to its section's story chapter and
     * the sitting records time per chapter, with the first place marking no activity.
     * Same Main-thread pattern as `ReadingLogServiceTest` (READINGLOG-FLAKE).
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun readerViewModelRecordsTimePerChapterFromSections() = runBlocking {
        Dispatchers.setMain(coroutineContext[ContinuationInterceptor] as CoroutineDispatcher)
        val directory = Files.createTempDirectory("kudos-read12-vm-test").toFile()
        var model: ReaderViewModel? = null
        try {
            val files = WorkFileStore(directory.toPath())
            val works = WorkRepository(database, files)
            val seeded = works.upsert(longWork().copy(hasEpub = true))
            files.writeWorkEpub(seeded.id, byteArrayOf(0x50, 0x4B, 0x03, 0x04))
            val store = object : DataStore<Preferences> {
                override val data = MutableStateFlow(emptyPreferences())
                override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
                    transform(data.value).also { data.value = it }
            }
            val vm = ReaderViewModel(
                ReaderRepository(works, files, settingsProvider = { KudosSettings.Defaults }, clock = { now }),
                service,
                SettingsRepository(store),
                AnnotationRepository(database.annotationDao(), database.syncTombstoneDao()),
                seeded.id
            )
            model = vm
            withTimeout(5_000) { vm.state.filterIsInstance<ReaderUiState.Reading>().first() }
            vm.setReadingLogSections(
                listOf(ReaderSection("p.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null)) +
                    (1..13).map { ReaderSection("c$it.xhtml", "Chapter $it", ReaderSectionKind.CHAPTER, it, it) }
            )
            vm.startReadingSession()
            vm.settle()
            vm.onProgress(ReaderProgress(2, 0.0, locator("c2.xhtml", 0.1), 0.1))
            vm.settle()
            at(100)
            vm.onProgress(ReaderProgress(3, 0.0, locator("c3.xhtml", 0.2), 0.2))
            vm.settle()
            at(150)
            vm.close()
            vm.settle()

            val row = database.readingLogDao().getAllSessions().single()
            assertEquals(150.0, row.activeSeconds!!, 0.0)
            assertEquals(mapOf(2 to 100.0, 3 to 50.0), ReadingChapterTiming.decodeSeconds(row.chapterSecondsJSON))
            assertEquals(listOf(2, 3), ReadingChapterTiming.decodeList(row.reachedStoryChaptersJSON))
            assertTrue(row.metadataSnapshotRecorded)
        } finally {
            model?.viewModelScope?.coroutineContext?.get(Job)?.cancelAndJoin()
            directory.deleteRecursively()
            Dispatchers.resetMain()
        }
    }

    private suspend fun ReaderViewModel.settle() = withTimeout(5_000) { awaitSessionLifecycleIdle() }

    private fun locator(href: String, progress: Double): String = requireNotNull(
        ReaderLocatorCodec.encodeEnvelope("""{"href":"$href","locations":{"totalProgression":$progress}}""")
    )

    private companion object {
        const val WORK_ID = "33333333-3333-4333-8333-333333333333"
        const val OTHER_WORK_ID = "44444444-4444-4444-8444-444444444444"
    }
}
