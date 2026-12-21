package io.github.cidy02.kudos.writing.studio.documents

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.StudioAuth
import java.nio.file.Files
import java.nio.file.Path
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * iOS `StudioDocumentsView`'s loading rules (`loadAO3(force:)`, `reloadLocalStore`, `clearAO3Presentation`) as Android's
 * [StudioDocumentsModel] keeps them, against a temporary store and a fake works page; and iOS `LocalDraftsViewTests`.
 */
class StudioDocumentsModelTests {
    private lateinit var root: Path
    private lateinit var store: WritingDocumentStore
    private var clock: Instant = Instant.parse("2026-11-02T09:00:00Z")
    private var auth = StudioAuth("saltwindow", 1)

    private inner class FakePosted : StudioPostedWorksSource {
        val calls = mutableListOf<Pair<String, Boolean>>()
        var next: AO3Result<List<AO3WorkSummary>> = AO3Result.Success(listOf(makeAO3Work(41, "Harbour Lights")))

        override suspend fun load(username: String, bypassCache: Boolean): AO3Result<List<AO3WorkSummary>> {
            calls += username to bypassCache
            return next
        }
    }

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-documents")
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { clock })
    }

    @After
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    private fun model(source: StudioPostedWorksSource? = FakePosted()) =
        StudioDocumentsModel(store, source, auth = { auth }, clock = { clock })

    @Test
    fun postedWorksLoadOnceThenOnlyOnForceAWriteOrTheWindow() = runBlocking {
        val source = FakePosted()
        val model = model(source)

        model.loadPostedWorks()
        assertEquals(listOf("saltwindow" to false), source.calls)
        assertEquals(listOf(41L), model.postedWorks.map { it.id })
        assertFalse(model.isLoadingPosted)

        // Showing the section again inside the window reads nothing.
        clock = clock.plus(Duration.ofMinutes(14))
        model.loadPostedWorks()
        assertEquals(1, source.calls.size)

        // A write on AO3 (or Try Again) reads again past the page cache.
        model.noteAO3Write()
        model.loadPostedWorks()
        assertEquals("saltwindow" to true, source.calls.last())

        // Fifteen minutes after the last read.
        clock = clock.plus(Duration.ofMinutes(15))
        model.loadPostedWorks()
        assertEquals(3, source.calls.size)
        assertEquals("saltwindow" to false, source.calls.last())

        // Pull to refresh.
        model.loadPostedWorks(force = true)
        assertEquals("saltwindow" to true, source.calls.last())
    }

    @Test
    fun aFailedReadKeepsThePostedWorksAndAnAccountSwitchClearsThem() = runBlocking {
        val source = FakePosted()
        val model = model(source)
        model.loadPostedWorks()
        source.next = AO3Result.Failure(AO3Error.Validation("AO3 is down."))
        model.loadPostedWorks(force = true)
        assertEquals(listOf(41L), model.postedWorks.map { it.id })

        auth = StudioAuth("otheraccount", 2)
        model.loadPostedWorks()
        assertEquals("otheraccount" to false, source.calls.last())
        assertTrue(model.postedWorks.isEmpty())
    }

    @Test
    fun signingOutClearsAO3AndTheSnapshotKeepsOnlyThisDevice() = runBlocking {
        val model = model()
        val work = store.createWork("Low Tide")
        model.reloadLocal()
        model.loadPostedWorks()
        val drafts = AO3DraftsPage(AO3SearchPage(listOf(makeAO3Work(77, "Draft on AO3")), 1, 1),
            mapOf(77L to LocalDate.parse("2026-11-20")))

        val signedIn = model.snapshot(drafts, isSignedIn = true, deviceName = "device", deviceBadge = "Device", now = clock,
            zone = ZoneOffset.UTC)
        assertEquals(setOf("local:${work.id.uuidString}", "ao3:41", "ao3:77"),
            signedIn.allWorks.map { it.id }.toSet())
        assertEquals(18, signedIn.allWorks.first { it.id == "ao3:77" }.ao3DraftDaysLeft)

        auth = StudioAuth(null, 2)
        model.resetIfSignedOut()
        assertTrue(model.postedWorks.isEmpty())
        val signedOut = model.snapshot(drafts, isSignedIn = false, deviceName = "device", deviceBadge = "Device", now = clock,
            zone = ZoneOffset.UTC)
        assertEquals(listOf("local:${work.id.uuidString}"), signedOut.allWorks.map { it.id })

        // Signed out, the AO3 read does nothing at all.
        val source = FakePosted()
        val offline = model(source)
        offline.loadPostedWorks()
        assertTrue(source.calls.isEmpty())
        assertTrue(offline.postedWorks.isEmpty())
    }

    @Test
    fun localReloadReadsChaptersNotesTheNewestExcerptAndTheBin() = runBlocking {
        val model = model(source = null)
        val work = store.createWork("What the Tide Keeps")
        val first = store.addChapter(work.id, "Spring Tide")
        store.saveChapter(work.id, first, "<p>The first chapter.</p>")
        clock = clock.plusSeconds(60)
        val second = store.addChapter(work.id, "Slack Water")
        store.saveChapter(work.id, second, "<p>The <em>tide</em> had turned.</p>")
        store.addStoryNote(work.id, WritingStoryNoteKind.PLACE, "The harbour", "Grey stone.", pinned = true)
        val gone = store.createWork("Set aside")
        store.deleteWork(gone.id)

        model.reloadLocal()

        assertTrue(model.hasLoadedLocal)
        val snapshot = model.local.snapshots.single()
        assertEquals(work.id, snapshot.work.id)
        assertEquals(2, snapshot.chapters.size)
        assertEquals(listOf("The harbour"), snapshot.storyNotes.map { it.name })
        assertEquals(mapOf(second.id to "The tide had turned."), snapshot.chapterExcerpts)
        assertEquals(1, model.local.deletedCount)
        // Two chapters and one note.
        assertEquals(3, model.local.storage.documentCount)
        assertTrue(model.local.storage.byteCount > 0)
    }

    @Test
    fun aFailedLocalReadKeepsWhatIsShown() = runBlocking {
        var fail = false
        val model = StudioDocumentsModel(store, null, auth = { auth }, clock = { clock }, loadLocal = {
            if (fail) error("disk") else StudioDocumentsLoader.load(it)
        })
        store.createWork("Kept")
        model.reloadLocal()
        fail = true
        model.reloadLocal()
        assertEquals(listOf("Kept"), model.local.snapshots.map { it.work.title })
    }

    @Test
    fun workFilesRegistryFallsBackToTheStoreForAManuscript() = runBlocking {
        val work = store.createWork("After a restart")
        store.addChapter(work.id, "One")
        StudioWorkItemRegistry.clear()
        val id = "local:${work.id.uuidString}"
        assertNull(StudioWorkItemRegistry.item(id))
        val item = StudioWorkItemRegistry.fallbackItem(id, store)
        assertEquals("After a restart", item?.title)
        assertEquals(1, item?.localChapters?.size)
        assertNull(StudioWorkItemRegistry.fallbackItem("ao3:41", store))
        assertNull(StudioWorkItemRegistry.fallbackItem("local:${UUID.randomUUID()}", store))
    }

    // iOS LocalDraftsViewTests.rowDetailCountsChaptersAndSaysWhenItWasEdited
    @Test
    fun localDraftsRowDetailCountsChaptersAndSaysWhenItWasEdited() {
        fun work(title: String, chapters: Int, updatedAt: Instant) = WritingWork(UUID.randomUUID(), title, null, updatedAt,
            updatedAt, "test-device", List(chapters) { UUID.randomUUID() })
        val two = work("Slack Water", 2, clock.minus(Duration.ofHours(3)))
        assertTrue(StudioLocalDraftsCopy.detail(two, clock).startsWith("2 chapters · edited "))
        assertEquals("2 chapters · edited 3 hours ago", StudioLocalDraftsCopy.detail(two, clock))
        val one = work("", 1, clock)
        assertTrue(StudioLocalDraftsCopy.detail(one, clock).startsWith("1 chapter · "))
        assertEquals("Untitled", StudioLocalDraftsCopy.displayTitle(one))
        assertEquals("Slack Water", StudioLocalDraftsCopy.displayTitle(two))
        assertEquals(listOf(one.id, two.id), StudioLocalDraftsCopy.sorted(listOf(two, one)).map { it.id })
    }

    // iOS LocalDraftsViewTests.aWorkCreatedInTheStoreIsListed
    @Test
    fun localDraftsListAWorkCreatedInTheStore() = runBlocking {
        val created = store.createWork("No account needed")
        assertTrue(store.listWorks().map { it.id }.contains(created.id))
    }
}
