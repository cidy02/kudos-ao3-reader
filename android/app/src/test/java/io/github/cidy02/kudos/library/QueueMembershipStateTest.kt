package io.github.cidy02.kudos.library

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.local.entity.toEntity
import java.time.Instant
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.test.runTest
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
 * LIB-5: membership state writes (single In line, bulk New, Sort into line, reorder within In
 * line) and Sort New's Keep / Later / Drop with Undo, against a real Room database.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class QueueMembershipStateTest {
    private lateinit var database: KudosDatabase
    private lateinit var repository: ReadingQueueRepository
    private val ids = AtomicInteger(0)
    private val ao3Ids = AtomicInteger(1000)
    private var now = Instant.parse("2026-11-16T12:00:00Z")

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries().build()
        repository = ReadingQueueRepository(database, clock = { now }, uuidFactory = { "id-${ids.incrementAndGet()}" })
    }

    @After
    fun tearDown() = database.close()

    private suspend fun work(id: String, saved: Boolean = true, chapters: String = "1/1", complete: Boolean = true): SavedWork {
        val work = SavedWork(
            id = id, title = id, author = "Author", chapters = chapters, isComplete = complete, isSaved = saved,
            wordCount = 9_000, dateAdded = now, sourceUrl = "https://archiveofourown.org/works/${ao3Ids.incrementAndGet()}"
        )
        database.workDao().upsert(work.toEntity())
        return work
    }

    private suspend fun membership(queueId: String, workId: String): ReadingQueueMembership? =
        database.readingQueueDao().getMembershipForWork(queueId, workId)?.toDomain()

    private suspend fun titlesInOrder(queueId: String): List<String> = ReadingQueueSections.ordered(
        repository.listWorks(queueId).mapNotNull { item -> item.work?.let { item.membership to it } }
    ).map { it.second.title }

    private suspend fun partition(queueId: String) = ReadingQueueSections.partition(
        ReadingQueueSections.ordered(repository.listWorks(queueId).mapNotNull { item -> item.work?.let { item.membership to it } })
    )

    private fun tick() { now = now.plusSeconds(1) }

    // iOS ReadingQueueSectionsTests.singleAddStartsInLineWhileBulkAppendAndPickerStartNew
    @Test
    fun singleAddStartsInLineWhileBulkAddStartsNewAndARepeatAddNeverDemotes() = runTest {
        val queue = repository.createQueue("Casefic")
        val single = work("single")
        val origin = QueueMembershipOrigin("search", "search-1", " Holmes casefic ")
        repository.addWork(queue.id, single.id, state = ReadingQueueMembershipStates.IN_LINE, origin = origin)
        val singleRow = membership(queue.id, single.id)!!
        assertEquals("inLine", singleRow.stateRaw)
        assertFalse(singleRow.stateWasRecorded)
        assertEquals("search", singleRow.originKindRaw)
        assertEquals("Holmes casefic", singleRow.originLabel)

        tick(); work("bulk1"); work("bulk2")
        listOf("bulk1", "bulk2").forEach {
            repository.addWork(queue.id, it, state = ReadingQueueMembershipStates.NEW, origin = QueueMembershipOrigin.manual)
        }
        val repeat = repository.addWork(queue.id, single.id, state = ReadingQueueMembershipStates.NEW)
        assertEquals(singleRow.id, repeat.id)
        assertEquals("inLine", membership(queue.id, single.id)!!.stateRaw)
        val bulkRow = membership(queue.id, "bulk1")!!
        assertEquals("new", bulkRow.stateRaw)
        assertTrue("a New entry is a recorded state", bulkRow.stateWasRecorded)
        assertEquals("manual", bulkRow.originKindRaw)

        val split = partition(queue.id)
        assertEquals(listOf("bulk1", "bulk2"), split.new.map { it.work.title })
        assertEquals("single", split.upNext?.work?.title)
    }

    // iOS ReadingQueueSectionsTests.bulkRemoteSaveSeriesPreserveCreateQueueSeedAndToggleRecordExpectedStates (seed + toggle)
    @Test
    fun createQueueSeedsPickedWorksAsNewAndCopiesSavedForLaterStates() = runTest {
        work("wanted"); work("picked")
        repository.addToSavedForLater("wanted", state = ReadingQueueMembershipStates.NEW,
            origin = QueueMembershipOrigin("source", label = "Series"))
        val single = work("single-toggle")
        repository.addToSavedForLater(single.id)
        val sfl = repository.ensureSavedForLaterQueue()
        assertEquals("inLine", membership(sfl.id, single.id)!!.stateRaw)
        assertEquals("manual", membership(sfl.id, single.id)!!.originKindRaw)

        val seeded = repository.createQueue("Seeded", seedFromSavedForLater = true, seedWorkIds = listOf("picked"))
        val copied = membership(seeded.id, "wanted")!!
        assertEquals("new", copied.stateRaw)
        assertEquals("source", copied.originKindRaw)
        assertEquals("Series", copied.originLabel)
        assertEquals("inLine", membership(seeded.id, single.id)!!.stateRaw)
        val picked = membership(seeded.id, "picked")!!
        assertEquals("new", picked.stateRaw)
        assertEquals("manual", picked.originKindRaw)
    }

    // iOS ReadingQueueMembershipBatch `move`: state and origin travel unless the caller names them.
    @Test
    fun movingWorksKeepsTheirStateUnlessThePickerNamesOne() = runTest {
        val from = repository.createQueue("From")
        val to = repository.createQueue("To")
        work("a"); work("b")
        repository.addWork(from.id, "a", state = ReadingQueueMembershipStates.NEW, origin = QueueMembershipOrigin("link", label = "Rec"))
        repository.addWork(from.id, "b")
        repository.moveWorks(from.id, to.id, listOf("a", "b"))
        assertEquals("new", membership(to.id, "a")!!.stateRaw)
        assertEquals("Rec", membership(to.id, "a")!!.originLabel)
        assertEquals("inLine", membership(to.id, "b")!!.stateRaw)
        val third = repository.createQueue("Third")
        repository.moveWorks(to.id, third.id, listOf("b"), ReadingQueueMembershipStates.NEW, QueueMembershipOrigin.manual)
        assertEquals("new", membership(third.id, "b")!!.stateRaw)
    }

    // iOS ReadingQueueSectionsTests.sortIntoLineMovesNewToEndOfInLineAndStampsSyncClock
    @Test
    fun sortIntoLineMovesNewToTheEndOfInLineAndStampsOnlyThatMembership() = runTest {
        val queue = repository.createQueue("Queue")
        work("First"); work("Fresh"); work("Second")
        repository.addWork(queue.id, "First")
        repository.addWork(queue.id, "Fresh", state = ReadingQueueMembershipStates.NEW)
        repository.addWork(queue.id, "Second")
        val firstStamp = membership(queue.id, "First")!!.lastModifiedAt
        tick()
        val fresh = membership(queue.id, "Fresh")!!
        val written = repository.sortIntoLine(queue.id, listOf(fresh.id))
        assertEquals(1, written.size)
        val after = membership(queue.id, "Fresh")!!
        assertEquals("inLine", after.stateRaw)
        assertTrue(after.stateWasRecorded)
        assertEquals(now, after.lastModifiedAt)
        assertEquals(firstStamp, membership(queue.id, "First")!!.lastModifiedAt)
        assertEquals(now, repository.getQueue(queue.id)!!.lastMembershipChangedAt)
        val split = partition(queue.id)
        assertTrue(split.new.isEmpty())
        assertEquals(listOf("First", "Second", "Fresh"), split.inLineAll.map { it.work.title })
        // Already In line: nothing written.
        assertTrue(repository.sortIntoLine(queue.id, listOf(fresh.id)).isEmpty())
    }

    // iOS ReadingQueueSectionsTests.homeAndQueueCardUpNextIgnoresNewAndWaitingAndReorderKeepsTrailingSections
    @Test
    fun reorderInLineKeepsNewWorksInTheirSlots() = runTest {
        val queue = repository.createQueue("Mixed")
        work("New Item"); work("In Line First"); work("In Line Second")
        repository.addWork(queue.id, "New Item", state = ReadingQueueMembershipStates.NEW)
        repository.addWork(queue.id, "In Line First")
        repository.addWork(queue.id, "In Line Second")
        val inLine = listOf("In Line First", "In Line Second")
        assertTrue(repository.reorderInLine(queue.id, inLine.reversed(), inLine))
        assertEquals(listOf("New Item", "In Line Second", "In Line First"), titlesInOrder(queue.id))
        assertEquals("new", membership(queue.id, "New Item")!!.stateRaw)
        assertFalse(repository.reorderInLine(queue.id, listOf("In Line First"), inLine))
    }

    @Test
    fun aSmartQueueNeverStoresAMembership() = runTest {
        database.readingQueueDao().upsertQueue(
            ReadingQueue("smart", "Smart", ReadingQueueKind.SMART, dateCreated = now).toEntity()
        )
        work("w")
        val refused = repository.addWork("smart", "w", state = ReadingQueueMembershipStates.NEW)
        assertEquals("new", refused.stateRaw)
        assertNull(membership("smart", "w"))
    }

    @Test
    fun addingAWorkStartsItsChapterBaseline() = runTest {
        val queue = repository.createQueue("WIPs")
        work("wip", chapters = "3/?", complete = false)
        repository.addWork(queue.id, "wip")
        assertEquals(3, database.workDao().getById("wip")!!.knownChapterCount)
    }

    // MARK: - Sort New

    private class Fixture(val queueId: String, val ids: List<String>)

    /** iOS QueueSortNewTests.makeFixture: one In line work, then three New works. */
    private suspend fun fixture(): Fixture {
        val queue = repository.createQueue("Summer Reading")
        work("Lined"); work("Library"); work("Queue only", saved = false); work("Third", saved = false)
        repository.addWork(queue.id, "Lined")
        val origin = QueueMembershipOrigin("search", "s-1", "Holmes casefic")
        repository.addWork(queue.id, "Library", state = ReadingQueueMembershipStates.NEW, origin = origin)
        repository.addWork(queue.id, "Queue only", state = ReadingQueueMembershipStates.NEW, origin = origin)
        repository.addWork(queue.id, "Third", state = ReadingQueueMembershipStates.NEW)
        val library = database.readingQueueDao().getMembershipForWork(queue.id, "Library")!!
        database.readingQueueDao().upsertMembership(library.copy(note = "from the train"))
        tick()
        return Fixture(queue.id, partition(queue.id).new.map { it.membership.id })
    }

    // iOS QueueSortNewTests.keepMovesToEndOfInLineAndUndoRestoresStateOrderAndOrigin
    @Test
    fun keepMovesToTheEndOfInLineAndUndoRestoresStateOrderAndOrigin() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        val before = QueueSortMembershipSnapshot(membership(f.queueId, "Library")!!)
        assertTrue(engine.apply(QueueSortAction.Keep, session, f.queueId))
        assertEquals("inLine", membership(f.queueId, "Library")!!.stateRaw)
        assertEquals(listOf("Lined", "Library"), partition(f.queueId).inLineAll.map { it.work.title })
        assertEquals(f.ids[1], session.currentMembershipID)

        tick()
        val undone = engine.undo(session, f.queueId)
        assertEquals(QueueSortAction.Keep, undone.undoneRecord?.action)
        val restored = membership(f.queueId, "Library")!!
        assertEquals(before, QueueSortMembershipSnapshot(restored))
        assertEquals("Holmes casefic", restored.originLabel)
        assertEquals(listOf("Lined", "Library", "Queue only", "Third"), titlesInOrder(f.queueId))
        assertEquals(f.ids[0], session.currentMembershipID)
    }

    // iOS QueueSortNewTests.undoKeepRefusesWhenMembershipWasReorderedSinceKeep
    @Test
    fun undoKeepRefusesWhenTheMembershipWasReorderedSince() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        assertTrue(engine.apply(QueueSortAction.Keep, session, f.queueId))
        val kept = database.readingQueueDao().getMembershipForWork(f.queueId, "Library")!!
        database.readingQueueDao().upsertMembership(kept.copy(sortOrderInQueue = 999))
        assertTrue(engine.undo(session, f.queueId) is QueueSortUndoResult.Blocked)
        assertEquals("inLine", membership(f.queueId, "Library")!!.stateRaw)
        assertEquals(f.ids[1], session.currentMembershipID)
        assertFalse(session.isFinished)
        assertFalse(session.canUndo)
    }

    // iOS QueueSortNewTests.laterLeavesWorkInNewAndUndoStepsBack
    @Test
    fun laterLeavesTheWorkInNewAndUndoStepsBack() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        val before = QueueSortMembershipSnapshot(membership(f.queueId, "Library")!!)
        assertTrue(engine.apply(QueueSortAction.Later, session, f.queueId))
        assertEquals(before, QueueSortMembershipSnapshot(membership(f.queueId, "Library")!!))
        assertEquals(f.ids[1], session.currentMembershipID)
        assertEquals(QueueSortAction.Later, engine.undo(session, f.queueId).undoneRecord?.action)
        assertEquals(f.ids[0], session.currentMembershipID)
    }

    // iOS QueueSortNewTests.dropOfALibraryWorkKeepsItInTheLibraryAndUndoRestoresTheMembership
    @Test
    fun dropOfALibraryWorkKeepsItAndUndoRestoresTheMembership() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        val before = QueueSortMembershipSnapshot(membership(f.queueId, "Library")!!)
        assertTrue(engine.apply(QueueSortAction.Drop, session, f.queueId))
        val kept = database.workDao().getById("Library")!!.toDomain()
        assertFalse(kept.isDeleted)
        assertTrue(kept.isSaved)
        assertNull(membership(f.queueId, "Library"))
        assertEquals(false, session.history.last().sentWorkToRecentlyDeleted)
        assertEquals(1, database.syncTombstoneDao().getByRecord(before.id, SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP).size)

        tick()
        assertEquals(QueueSortAction.Drop, engine.undo(session, f.queueId).undoneRecord?.action)
        val restored = membership(f.queueId, "Library")!!
        assertEquals(before, QueueSortMembershipSnapshot(restored))
        assertEquals("from the train", restored.note)
        assertTrue(database.workDao().getById("Library")!!.toDomain().isQueuedForLater)
        assertEquals(listOf("Lined", "Library", "Queue only", "Third"), titlesInOrder(f.queueId))
        assertEquals(0, database.syncTombstoneDao().getByRecord(before.id, SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP).size)
        assertEquals(before.id, session.currentMembershipID)
    }

    // iOS QueueSortNewTests.dropOfAQueueOnlyWorkSendsItToRecentlyDeletedAndUndoRestoresWorkAndPreservedAt
    @Test
    fun dropOfAQueueOnlyWorkSendsItToRecentlyDeletedAndUndoBringsItBack() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        assertTrue(engine.apply(QueueSortAction.Later, session, f.queueId))
        assertTrue(engine.apply(QueueSortAction.Drop, session, f.queueId))
        val dropped = database.workDao().getById("Queue only")!!.toDomain()
        assertTrue(dropped.isDeleted)
        assertTrue(session.history.last().sentWorkToRecentlyDeleted)
        assertEquals(1, database.syncTombstoneDao().getByRecord("queue only", SyncTombstoneRecordType.SAVED_WORK).size)

        tick()
        assertEquals(QueueSortAction.Drop, engine.undo(session, f.queueId).undoneRecord?.action)
        val back = database.workDao().getById("Queue only")!!.toDomain()
        assertFalse(back.isDeleted)
        assertNull(back.deletedAt)
        assertTrue(back.isQueuedForLater)
        assertNotNull(membership(f.queueId, "Queue only"))
        assertEquals(0, database.syncTombstoneDao().getByRecord("queue only", SyncTombstoneRecordType.SAVED_WORK).size)
        assertEquals(listOf("Lined", "Library", "Queue only", "Third"), titlesInOrder(f.queueId))
    }

    // iOS QueueSortNewTests.undoAfterExternalRemovalOrReAdd... (the re-add half)
    @Test
    fun undoDropRefusesOnceTheWorkHasJoinedTheQueueAgain() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        assertTrue(engine.apply(QueueSortAction.Drop, session, f.queueId))
        repository.addWork(f.queueId, "Library")
        assertTrue(engine.undo(session, f.queueId) is QueueSortUndoResult.Blocked)
    }

    // iOS QueueSortNewTests.aWorkThatLeftTheQueueMidSessionIsSkipped / membershipMovedOutOfNewIsSkipped
    @Test
    fun aWorkThatLeftTheQueueOrNewMidSessionIsSkipped() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        repository.removeWork(f.queueId, "Library")
        repository.sortIntoLine(f.queueId, listOf(f.ids[1]))
        engine.skipMissing(session, f.queueId)
        assertEquals(f.ids[2], session.currentMembershipID)
        assertEquals(2, session.sortedCount)
        assertEquals(0, session.count(QueueSortAction.Later))
        assertTrue(engine.apply(QueueSortAction.Keep, session, f.queueId))
        assertTrue(session.isFinished)
        assertEquals(1, session.count(QueueSortAction.Keep))
    }

    // iOS QueueSortNewTests.hideMatureVisibilitySkipsHiddenWorksAndAllowsUndoOnceRevealed
    @Test
    fun aHiddenWorkIsSkippedAndItsUndoWaitsUntilItIsShown() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        assertTrue(engine.apply(QueueSortAction.Keep, session, f.queueId))
        var hidden = setOf("Library")
        assertTrue(engine.undo(session, f.queueId) { it.id !in hidden } is QueueSortUndoResult.Hidden)
        hidden = emptySet()
        assertEquals(QueueSortAction.Keep, engine.undo(session, f.queueId) { it.id !in hidden }.undoneRecord?.action)
        hidden = setOf("Library")
        engine.skipMissing(session, f.queueId) { it.id !in hidden }
        assertEquals(f.ids[1], session.currentMembershipID)
    }

    // iOS QueueSortNewTests.applyRejectsMismatchedExpectedWorkOrMembershipID
    @Test
    fun applyRejectsAMismatchedExpectedWorkOrMembership() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        assertFalse(engine.apply(QueueSortAction.Keep, session, f.queueId, expectedMembershipID = f.ids[1]))
        assertFalse(engine.apply(QueueSortAction.Keep, session, f.queueId, expectedWorkID = "Third"))
        assertEquals(0, session.sortedCount)
        assertEquals("new", membership(f.queueId, "Library")!!.stateRaw)
    }

    // iOS QueueSortNewTests.undoEveryDecisionBackToTheStartRestoresTheQueueExactly
    @Test
    fun undoingEveryDecisionRestoresTheQueueExactly() = runTest {
        val f = fixture()
        val engine = repository.sortNew
        val session = QueueSortSession(f.queueId, f.ids)
        val before = f.ids.map { id -> QueueSortMembershipSnapshot(database.readingQueueDao().getMembershipById(id)!!.toDomain()) }
        assertTrue(engine.apply(QueueSortAction.Keep, session, f.queueId))
        assertTrue(engine.apply(QueueSortAction.Drop, session, f.queueId))
        assertTrue(engine.apply(QueueSortAction.Later, session, f.queueId))
        assertTrue(session.isFinished)
        repeat(3) { tick(); assertNotNull(engine.undo(session, f.queueId).undoneRecord) }
        assertEquals(QueueSortUndoResult.NothingToUndo, engine.undo(session, f.queueId))
        val after = f.ids.map { id -> QueueSortMembershipSnapshot(database.readingQueueDao().getMembershipById(id)!!.toDomain()) }
        assertEquals(before, after)
        assertEquals(f.ids[0], session.currentMembershipID)
        assertFalse(database.workDao().getById("Queue only")!!.toDomain().isDeleted)
    }
}
