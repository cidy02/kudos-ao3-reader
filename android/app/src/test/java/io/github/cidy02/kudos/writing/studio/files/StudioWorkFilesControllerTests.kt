package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.documents.StudioWorkItem
import java.nio.file.Files
import java.nio.file.Path
import java.time.Duration
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * iOS `StudioWorkFilesView`'s actions (`reloadLocal`, `loadAO3Chapters(force:)`, the chapter menu, `performRenameWork`,
 * `saveStoryNote` with `createCompanionLocalWork`) as [StudioWorkFilesController] runs them, against a temporary store
 * and a fake chapter index.
 */
class StudioWorkFilesControllerTests {
    private lateinit var root: Path
    private lateinit var store: WritingDocumentStore
    private var clock: Instant = Instant.parse("2026-11-02T09:00:00Z")
    private var signedIn = true
    private var changes = 0
    private val chapterCalls = mutableListOf<Long>()
    private var nextChapters: AO3Result<List<AO3ChapterRef>> = AO3Result.Success(listOf(
        AO3ChapterRef(9001, 1, "Spring Tide", "2026-10-01"),
        AO3ChapterRef(9002, 2, "Chapter 2", "2026-10-08"),
    ))

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-work-files")
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { clock })
        StudioWorkChaptersCache.clear()
    }

    @After
    fun tearDown() {
        StudioWorkChaptersCache.clear()
        root.toFile().deleteRecursively()
    }

    private fun posted(id: Long, title: String) = AO3WorkSummary(
        id = id, title = title, authors = listOf("saltwindow"), fandoms = listOf("Original Work"),
        rating = "General Audiences", warnings = emptyList(), categories = emptyList(), summary = "", language = "English",
        wordCount = 4_000, chapters = "2/2", isComplete = true, updatedDate = "2026-10-08",
    )

    private fun controller(
        item: StudioWorkItem,
        session: String? = "saltwindow|1",
        concealed: () -> Boolean = { false },
    ) = StudioWorkFilesController(
        initialWork = item,
        store = store,
        isSignedIn = { signedIn },
        loadAO3Chapters = { workID ->
            chapterCalls += workID
            nextChapters
        },
        onChanged = { changes += 1 },
        sessionKey = { session },
        clock = { clock },
        isConcealed = concealed,
    )

    private suspend fun localItem(title: String, chapters: List<String>): StudioWorkItem {
        val work = store.createWork(title)
        chapters.forEach { store.addChapter(work.id, it) }
        return StudioWorkItem(id = "local:${work.id.uuidString}", localWork = store.openWork(work.id),
            localChapters = store.listChapters(work.id))
    }

    @Test
    fun chapterEditsReloadTheFolderAndTellDocuments() = runBlocking {
        val controller = controller(localItem("Low Tide", listOf("One", "Two")))
        val first = controller.mergedChapters.first()
        assertTrue(first.canEditLocally)
        assertFalse(controller.canMove(first, StudioWorkFilesLogic.MoveDirection.Up))
        assertTrue(controller.canMove(first, StudioWorkFilesLogic.MoveDirection.Down))

        controller.renameChapter(first, "Ebb")
        assertEquals(listOf("1. Ebb", "2. Two"), controller.mergedChapters.map { it.displayTitle })

        controller.moveChapter(controller.mergedChapters.first(), StudioWorkFilesLogic.MoveDirection.Down)
        assertEquals(listOf("Two", "Ebb"), controller.localChapters.map { it.title })

        controller.duplicateChapter(controller.mergedChapters.first())
        assertEquals(3, controller.localChapters.size)

        controller.deleteChapter(controller.mergedChapters.last())
        assertEquals(2, controller.localChapters.size)
        assertEquals(1, store.listRecentlyDeleted().size)
        assertEquals(4, changes)
        assertNull(controller.errorMessage)
    }

    @Test
    fun aBlankFolderNameIsIgnoredAndARealOneIsTrimmed() = runBlocking {
        val controller = controller(localItem("Low Tide", listOf("One")))
        controller.renameWork("   ")
        assertEquals("Low Tide", controller.currentWork.title)
        assertEquals(0, changes)
        controller.renameWork("  High Water ")
        assertEquals("High Water", controller.currentWork.title)
        assertEquals("High Water", store.listWorks().single().title)
        assertEquals(1, changes)
    }

    @Test
    fun aPostedWorksChaptersAreReadOnceInsideTheWindowUnlessForced() = runBlocking {
        val item = StudioWorkItem(id = "ao3:77", ao3PostedWork = posted(77, "Harbour Lights"))
        controller(item).loadAO3Chapters()
        assertEquals(listOf(77L), chapterCalls)

        // Opening Work Files again inside 15 minutes shows the last read without asking AO3.
        val again = controller(item)
        again.loadAO3Chapters()
        assertEquals(1, chapterCalls.size)
        // AO3's default "Chapter 2" title reads as untitled.
        assertEquals(listOf("1. Spring Tide", "2. Untitled"), again.mergedChapters.map { it.displayTitle })

        again.loadAO3Chapters(force = true)
        assertEquals(2, chapterCalls.size)

        clock = clock.plus(Duration.ofMinutes(15))
        controller(item).loadAO3Chapters()
        assertEquals(3, chapterCalls.size)

        // Another account (or session) never sees this one's read.
        controller(item, session = "otheraccount|2").loadAO3Chapters()
        assertEquals(4, chapterCalls.size)
    }

    @Test
    fun aFailedChapterReadShowsItsMessageOnlyWithNothingListed() = runBlocking {
        val item = StudioWorkItem(id = "ao3:77", ao3PostedWork = posted(77, "Harbour Lights"))
        val controller = controller(item, session = null)
        controller.loadAO3Chapters()
        nextChapters = AO3Result.Failure(AO3Error.Validation("AO3 is down."))
        controller.loadAO3Chapters(force = true)
        assertEquals(2, controller.ao3Chapters.size)
        assertNull(controller.ao3ChaptersError)

        val empty = controller(item, session = null)
        empty.loadAO3Chapters()
        assertEquals("AO3 is down.", empty.ao3ChaptersError)
        assertFalse(empty.isLoadingAO3Chapters)

        // Signed out, nothing is read and nothing is listed.
        signedIn = false
        val calls = chapterCalls.size
        controller.loadAO3Chapters()
        assertEquals(calls, chapterCalls.size)
        assertTrue(controller.ao3Chapters.isEmpty())
        assertTrue(controller.mergedChapters.isEmpty())
    }

    @Test
    fun aPostedChapterOpensOnAO3AndAManuscriptChapterInTheEditor() = runBlocking {
        val ao3 = controller(StudioWorkItem(id = "ao3:77", ao3PostedWork = posted(77, "Harbour Lights")))
        ao3.loadAO3Chapters()
        assertEquals(StudioWorkFilesRoute.AO3Work(77), ao3.routeFor(ao3.mergedChapters.first()))

        val local = controller(localItem("Low Tide", listOf("One")))
        val chapter = local.mergedChapters.single()
        assertEquals(StudioWorkFilesRoute.LocalChapter(chapter.localWorkID!!, chapter.localChapterID!!, "Low Tide"),
            local.routeFor(chapter))
    }

    @Test
    fun aStoryNoteOnAnAO3OnlyWorkMakesOneCompanionManuscript() = runBlocking {
        val controller = controller(StudioWorkItem(id = "ao3:77", ao3PostedWork = posted(77, "Harbour Lights")))
        controller.saveStoryNote(WritingStoryNoteKind.CHARACTER, "Mara", "The lighthouse keeper.", pinned = false,
            existing = null)
        val works = store.listWorks()
        assertEquals(1, works.size)
        assertEquals("Harbour Lights", works.single().title)
        assertEquals(77, works.single().ao3WorkID)
        assertEquals(listOf("Mara"), controller.storyNotes.map { it.name })

        // A second note goes into the same manuscript; a fresh screen finds it too.
        controller.saveStoryNote(WritingStoryNoteKind.PLACE, "The harbour", "", pinned = true, existing = null)
        controller(StudioWorkItem(id = "ao3:77", ao3PostedWork = posted(77, "Harbour Lights")))
            .saveStoryNote(WritingStoryNoteKind.OTHER, "Weather", "", pinned = false, existing = null)
        assertEquals(1, store.listWorks().size)
        assertEquals(3, store.listStoryNotes(works.single().id).size)

        val note = controller.storyNotes.first { it.name == "Mara" }
        controller.togglePin(note)
        assertTrue(controller.storyNotes.first { it.name == "Mara" }.pinned)
        controller.deleteNote(controller.storyNotes.first { it.name == "Mara" })
        assertFalse(controller.storyNotes.any { it.name == "Mara" })
    }

    @Test
    fun storyNoteSheetTrimsAndNeedsAName() {
        val create = StudioStoryNoteDraft(StudioStoryNoteSheetMode.Create)
        assertEquals("New Story Note", create.title)
        assertEquals(WritingStoryNoteKind.CHARACTER, create.kind)
        assertFalse(create.canSave)
        create.name = "   "
        assertFalse(create.canSave)
        create.name = "  Mara  "
        create.detail = "\nKeeper. "
        assertTrue(create.canSave)
        assertEquals("Mara", create.trimmedName)
        assertEquals("Keeper.", create.trimmedDetail)
        assertEquals(
            listOf("Character", "Place", "Canon", "Timeline", "Note"),
            StudioStoryNoteDraft.KINDS.map(StudioWorkFilesLogic::storyNoteKindTitle),
        )
        assertEquals("Story notes stay on this device and never go to AO3.", StudioStoryNoteDraft.FOOTER)
    }

    /**
     * WRITE-8 review P2-2: the screen rebuilds its controller from Documents' last listing after a round trip, which
     * predates the manuscript a story note made. iOS keeps it in `@State localWork`; here reloadLocal adopts it.
     */
    @Test
    fun anAO3OnlyFolderRebuiltAfterARoundTripKeepsTheManuscriptItMade() = runBlocking {
        val item = StudioWorkItem(id = "ao3:42", ao3PostedWork = posted(42, "Harbour Lights"))
        val first = controller(item)
        first.saveStoryNote(WritingStoryNoteKind.CHARACTER, "Mara", "Keeper.", false, null)
        val made = first.localWork!!
        assertEquals(42, made.ao3WorkID)

        val rebuilt = controller(item)
        assertNull(rebuilt.localWork)
        rebuilt.reloadLocal()
        assertEquals(made.id, rebuilt.localWork?.id)
        assertEquals(listOf("Mara"), rebuilt.storyNotes.map { it.name })

        // Another note reuses it: nothing is duplicated.
        rebuilt.saveStoryNote(WritingStoryNoteKind.PLACE, "The Breakwater", "", false, null)
        assertEquals(1, store.listWorks().size)
    }

    /** iOS `guard privacy.allows(privacyTarget) else { return }` on every Work Files action. */
    @Test
    fun aConcealedFolderRefusesEveryChange() = runBlocking {
        var concealed = false
        val controller = controller(localItem("Low Tide", listOf("One", "Two")), concealed = { concealed })
        controller.saveStoryNote(WritingStoryNoteKind.CHARACTER, "Mara", "", false, null)
        val workID = controller.localWork!!.id
        val changesBefore = changes
        concealed = true

        val first = controller.mergedChapters.first()
        controller.renameChapter(first, "Ebb")
        controller.duplicateChapter(first)
        controller.moveChapter(first, StudioWorkFilesLogic.MoveDirection.Down)
        controller.deleteChapter(first)
        controller.renameWork("High Tide")
        controller.saveStoryNote(WritingStoryNoteKind.PLACE, "The Breakwater", "", false, null)
        val note = controller.storyNotes.single()
        controller.togglePin(note)
        controller.deleteNote(note)
        assertNull(controller.addChapter())

        assertEquals(changesBefore, changes)
        assertEquals("Low Tide", store.openWork(workID).title)
        assertEquals(listOf("One", "Two"), store.listChapters(workID).map { it.title })
        assertEquals(listOf("Mara" to false), store.listStoryNotes(workID).map { it.name to it.pinned })
    }
}
