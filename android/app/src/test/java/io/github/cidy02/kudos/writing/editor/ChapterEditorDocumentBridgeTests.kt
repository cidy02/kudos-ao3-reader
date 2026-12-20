package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.writing.store.WritingChapterSaveKind
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingDocumentPaths
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingVersionCause
import io.github.cidy02.kudos.writing.store.uuidString
import java.nio.file.Files
import java.nio.file.Path
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The device-local half of iOS `ChapterEditorScreenTests` (`documentBridge…`, `aFailedChapterSwitch…`,
 * `openingAnUnsavedAO3WorkTwice…`). The bridge runs on [runBlocking]'s one thread, as iOS's runs on the main actor.
 */
class ChapterEditorDocumentBridgeTests {
    private fun withBridge(body: suspend CoroutineScope.(root: Path, store: WritingDocumentStore) -> Unit) {
        val parent = Files.createTempDirectory("chapter-editor-")
        try {
            val root = parent.resolve("Writing")
            runBlocking { body(root, WritingDocumentStore(root, deviceID = "test-device")) }
        } finally {
            parent.toFile().setWritable(true)
            parent.toFile().walkTopDown().forEach { it.setReadable(true); it.setExecutable(true); it.setWritable(true) }
            parent.toFile().deleteRecursively()
        }
    }

    private fun payload(
        title: String,
        body: String,
        workTitle: String = "Harbour Notes",
        ao3ChapterID: Int? = null,
        status: WritingChapterStatus = WritingChapterStatus.LOCAL,
    ) = ChapterEditorChapterPayload(workTitle, title, "", "", "", body, ao3ChapterID, status)

    /** iOS `documentBridgeReportsAFailedSaveAndRecovers`: a failed save must never read as saved. */
    @Test fun documentBridgeReportsAFailedSaveAndRecovers() = withBridge { root, store ->
        val bridge = ChapterEditorDocumentBridge(store, this)
        var current = payload("One", "<p>First chapter.</p>")
        assertNotNull(bridge.open(ChapterEditorDocumentTarget.Local(null, null), current))

        // The folder is gone, so the save has nowhere to go.
        val away = root.resolveSibling("Writing.away")
        Files.move(root, away)
        current = current.copy(chapterTitle = "One, retitled")
        assertFalse(bridge.save(current))
        assertEquals(EditorSyncState.Unsaved, bridge.syncState)
        assertNotNull(bridge.lastError)

        root.toFile().deleteRecursively()
        Files.move(away, root)
        assertTrue(bridge.save(current))
        assertEquals(EditorSyncState.LocalOnly, bridge.syncState)
        assertEquals("One, retitled", bridge.activeChapter?.title)
    }

    /** iOS `documentBridgeSavesAfterAnOpenInFlightAndAfterARetriedOpen`. */
    @Test fun documentBridgeSavesAfterAnOpenInFlightAndAfterARetriedOpen() = withBridge { root, store ->
        val bridge = ChapterEditorDocumentBridge(store, this)
        val target = ChapterEditorDocumentTarget.AO3Mirror(ao3WorkID = 42, ao3ChapterID = 901, isChapterOne = true)
        var current = payload("Slack Water", "<p>The tide had turned.</p>", workTitle = "What the Tide Keeps",
            ao3ChapterID = 901, status = WritingChapterStatus.AO3_DRAFT)

        // A file where the store's folder should be: the open fails, and a save has nowhere to go.
        Files.createDirectories(root.parent)
        Files.write(root, ByteArray(0))
        assertNull(bridge.open(target, current))
        assertFalse(bridge.save(current))

        Files.delete(root)
        val opening = current
        val retry = async { bridge.open(target, opening) }
        yield()
        current = current.copy(chapterTitle = "Slack Water, retitled")
        bridge.finishOpening()
        assertTrue(bridge.save(current))
        assertNotNull(retry.await())
        assertEquals("Slack Water, retitled", bridge.activeChapter?.title)
    }

    /** iOS `aFailedChapterSwitchKeepsSavingIntoTheChapterOnScreen`. */
    @Test fun aFailedChapterSwitchKeepsSavingIntoTheChapterOnScreen() = withBridge { root, store ->
        val bridge = ChapterEditorDocumentBridge(store, this)
        val opened = bridge.open(ChapterEditorDocumentTarget.Local(null, null), payload("One", "<p>First.</p>"))!!
        val one = opened.activeChapter.id
        val two = bridge.addChapter(savingCurrent = payload("One", "<p>First.</p>"), title = "Two")!!.chapter.id
        bridge.save(payload("Two", "<p>Second.</p>"))
        assertNotNull(bridge.switchChapter(one, savingCurrent = payload("Two", "<p>Second.</p>")))

        // Chapter two's text loads; its version list doesn't.
        val versions = WritingDocumentPaths.versions(chapterDirectory(two.uuidString, root))
        // iOS takes the folder's permissions away; a file in its place fails the listing for root too.
        versions.toFile().deleteRecursively()
        Files.write(versions, ByteArray(0))
        val switched = bridge.switchChapter(two, savingCurrent = payload("One", "<p>First.</p>"))
        Files.delete(versions)
        Files.createDirectories(versions)
        assertNull(switched)
        assertEquals(one, bridge.chapterID)

        bridge.save(payload("One", "<p>First, edited.</p>"))
        assertEquals("<p>Second.</p>", store.loadChapter(opened.work.id, two).bodyHTML)
        assertEquals("<p>First, edited.</p>", store.loadChapter(opened.work.id, one).bodyHTML)

        // Done tapped while a slow switch to chapter two ends: chapter one's screen still saves to chapter one.
        assertNotNull(bridge.switchChapter(two, savingCurrent = payload("One", "<p>First, edited.</p>")))
        bridge.save(payload("One", "<p>First, late.</p>"), chapterID = one)
        assertEquals("<p>First, late.</p>", store.loadChapter(opened.work.id, one).bodyHTML)
        assertEquals("<p>Second.</p>", store.loadChapter(opened.work.id, two).bodyHTML)
        assertEquals(two, bridge.activeChapter?.id)
    }

    private fun chapterDirectory(id: String, root: Path): Path =
        Files.walk(root).use { paths -> paths.filter { it.fileName.toString() == id }.findFirst().get() }

    /** iOS `openingAnUnsavedAO3WorkTwiceMakesOneManuscript`. */
    @Test fun openingAnUnsavedAO3WorkTwiceMakesOneManuscript() = withBridge { _, store ->
        val bridge = ChapterEditorDocumentBridge(store, this)
        val target = ChapterEditorDocumentTarget.AO3Mirror(ao3WorkID = null, ao3ChapterID = null, isChapterOne = false)
        val start = payload("One", "<p>Start.</p>", workTitle = "New Work")
        listOf(async { bridge.open(target, start) }, async { bridge.open(target, start) }).awaitAll()
        bridge.open(target, start) // and once more after they ended

        val works = store.listWorks()
        assertEquals(1, works.size)
        assertEquals(1, store.listChapters(works.single().id).size)
    }

    /** iOS `documentBridgeMirrorsAO3ChapterAndSupportsAccountFreeManuscripts`. */
    @Test fun documentBridgeMirrorsAO3ChapterAndSupportsAccountFreeManuscripts() = withBridge { _, store ->
        // 1. Mirror an AO3 chapter onto this device and check reopening updates the same copy.
        val ao3Bridge = ChapterEditorDocumentBridge(store, this)
        val initialAO3 = ChapterEditorChapterPayload("What the Tide Keeps", "Slack Water", "A brief summary.",
            "Opening note.", "Closing note.", "<p>The tide had turned.</p>", 901, WritingChapterStatus.AO3_DRAFT)
        val target = ChapterEditorDocumentTarget.AO3Mirror(ao3WorkID = 42, ao3ChapterID = 901, isChapterOne = false)
        val opened = ao3Bridge.open(target, initialAO3)!!
        assertEquals(42, opened.work.ao3WorkID)
        assertEquals(901, opened.activeChapter.ao3ChapterID)
        assertEquals("<p>The tide had turned.</p>", opened.activeBodyHTML)
        assertEquals(EditorSyncState.LocalOnly, ao3Bridge.syncState)

        val editedAO3 = initialAO3.copy(bodyHTML = "<p>The tide had turned and the boat sat still.</p>")
        ao3Bridge.save(editedAO3, WritingChapterSaveKind.DESTRUCTIVE)

        // A destructive save (Undo Paste) keeps the previous body as a version.
        val versions = store.listVersions(opened.work.id, opened.activeChapter.id)
        assertEquals(1, versions.size)
        assertEquals(WritingVersionCause.DESTRUCTIVE, versions.first().cause)
        assertEquals(1, ao3Bridge.versionCount)

        // Reopening the same AO3 work and chapter reuses the local folder.
        val reopened = ChapterEditorDocumentBridge(store, this).open(target, editedAO3)!!
        assertEquals(opened.work.id, reopened.work.id)
        assertEquals(opened.activeChapter.id, reopened.activeChapter.id)
        assertEquals(1, store.listChapters(opened.work.id).size)

        // 2. Account-free local work: create, add a chapter, story notes, and a chapter to Recently Deleted.
        val localBridge = ChapterEditorDocumentBridge(store, this)
        val localPayload = payload("One", "<p>First chapter.</p>")
        val localOpened = localBridge.open(ChapterEditorDocumentTarget.Local(null, null), localPayload)!!
        assertNull(localOpened.work.ao3WorkID)

        localBridge.addStoryNote(WritingStoryNoteKind.CHARACTER, "Ines", "Hasn't swum since the accident", pinned = true)
        assertEquals(1, localBridge.storyNotes.size)
        assertTrue(localBridge.storyNotes.first().pinned)
        assertEquals(listOf("Ines"), localBridge.storyNoteNames)

        val second = localBridge.addChapter(savingCurrent = localPayload, title = "Two")!!
        assertEquals(2, localBridge.chapters.size)
        assertEquals(second.chapter.id, localBridge.chapterID)
        assertEquals(listOf("1 · One", "2 · Two"), localBridge.chapterSummaries.map { it.menuTitle })
        assertEquals(EditorChapterStatus.Writing, localBridge.chapterSummaries.first().status)

        val afterDelete = localBridge.deleteActiveChapter()!!
        assertEquals(1, localBridge.chapters.size)
        assertEquals(localOpened.activeChapter.id, afterDelete.chapter.id)
        assertEquals(1, store.listRecentlyDeleted().size)
        // The last chapter can't go.
        assertNull(localBridge.deleteActiveChapter())
    }

    /** A new local manuscript with a title opens chapter one; reopening by id finds the same chapter. */
    @Test fun aLocalTargetOpensItsOwnChapterAndANamedOne() = withBridge { _, store ->
        val work = store.createWork("Lantern")
        val first = store.addChapter(work.id, "First")
        val second = store.addChapter(work.id, "Second")
        val bridge = ChapterEditorDocumentBridge(store, this)
        assertEquals(first.id, bridge.open(ChapterEditorDocumentTarget.Local(work.id, null), payload("", ""))!!.activeChapter.id)
        val named = ChapterEditorDocumentBridge(store, this)
            .open(ChapterEditorDocumentTarget.Local(work.id, second.id), payload("", ""))!!
        assertEquals(second.id, named.activeChapter.id)
        assertEquals(2, named.chapters.size)
        // An empty title in a new manuscript is "Untitled".
        val untitled = ChapterEditorDocumentBridge(store, this)
            .open(ChapterEditorDocumentTarget.Local(null, null), payload("", "", workTitle = ""))!!
        assertEquals("Untitled", untitled.work.title)
    }

    @Test fun switcherStatusFollowsTheChapterStatus() {
        assertEquals(EditorChapterStatus.Writing, ChapterEditorDocumentBridge.switcherStatus(WritingChapterStatus.LOCAL))
        assertEquals(EditorChapterStatus.AO3Draft, ChapterEditorDocumentBridge.switcherStatus(WritingChapterStatus.AO3_DRAFT))
        assertEquals(EditorChapterStatus.Posted, ChapterEditorDocumentBridge.switcherStatus(WritingChapterStatus.POSTED))
    }
}
