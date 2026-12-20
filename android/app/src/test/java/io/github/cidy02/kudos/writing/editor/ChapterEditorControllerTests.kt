package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.writing.DraftSession
import io.github.cidy02.kudos.writing.FakeSourceEditor
import io.github.cidy02.kudos.writing.rich.DraftFieldVariant
import io.github.cidy02.kudos.writing.store.WritingChapterSaveKind
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.nio.file.Files
import java.nio.file.Path
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The screen-side actions of iOS `ChapterEditorScreen+Actions.swift` for a local manuscript: Done and chapter changes
 * save first and stay on a failed save, the debounced save, the inactive flush, Copy as AO3 HTML, Delete Chapter and
 * the ••• menu this editor shows. On [runBlocking]'s one thread, as iOS's main actor.
 */
class ChapterEditorControllerTests {
    private class Harness(val root: Path, val store: WritingDocumentStore, val scope: CoroutineScope) {
        lateinit var bridge: ChapterEditorDocumentBridge
        lateinit var workID: UUID
        lateinit var chapterID: UUID
        val clipboard = mutableListOf<String>()
        var dismissed = 0
        var active = true
        val switched = mutableListOf<UUID>()
        var added = 0
        var deleted = 0
        val dayLogDeltas = mutableListOf<Int>()

        suspend fun open(title: String = "One", body: String = "<p>First.</p>", chapters: Int = 1): ChapterEditorController {
            bridge = ChapterEditorDocumentBridge(store, scope)
            val work = store.createWork("Harbour Notes")
            val first = store.addChapter(work.id, title)
            store.saveChapter(work.id, first, body)
            repeat(chapters - 1) { store.addChapter(work.id, "Chapter ${it + 2}") }
            val snapshot = bridge.open(ChapterEditorDocumentTarget.Local(work.id, first.id),
                ChapterEditorChapterPayload("Harbour Notes", "", "", "", "", "", null,
                    io.github.cidy02.kudos.writing.store.WritingChapterStatus.LOCAL))!!
            workID = work.id
            chapterID = first.id
            return ChapterEditorController(
                workTitle = snapshot.work.title,
                chapterNumber = 1,
                initial = ChapterEditorFields(title, "", "", "", snapshot.activeBodyHTML),
                recoveryTarget = ChapterEditorController.recoveryTarget(work.id, first.id),
                localDocumentTarget = ChapterEditorDocumentTarget.Local(work.id, first.id),
                bridge = bridge,
                scope = scope,
                onSwitchLocalChapter = { switched += it },
                onNewLocalChapter = { added++ },
                onDeleteLocalChapter = { deleted++ },
                isActive = { active },
                copyToClipboard = { clipboard += it },
                dismiss = { dismissed++ },
                onDayLogDelta = { dayLogDeltas += it },
            )
        }

        suspend fun storedChapter() = store.loadChapter(workID, chapterID)
    }

    private fun withHarness(body: suspend CoroutineScope.(Harness) -> Unit) {
        val parent = Files.createTempDirectory("chapter-editor-controller-")
        try {
            val root = parent.resolve("Writing")
            runBlocking { body(Harness(root, WritingDocumentStore(root, deviceID = "test-device"), this)) }
        } finally {
            parent.toFile().deleteRecursively()
        }
    }

    private fun CoroutineScope.session(text: String, source: FakeSourceEditor = FakeSourceEditor(text)) = DraftSession(
        initialText = text, fieldVariant = DraftFieldVariant.Content, source = source, scope = this,
        clock = System::currentTimeMillis,
    )

    /** Waits for the controller's launched work (it runs on this one thread). */
    private suspend fun settle(controller: ChapterEditorController) {
        repeat(200) {
            if (!controller.isSavingToLeave) return
            delay(10)
        }
    }

    /** iOS `saveThenLeave` and `commitAndClose`: Done saves every field and the text, then leaves. */
    @Test fun doneSavesTheChapterThenCloses() = withHarness { harness ->
        val controller = harness.open()
        val source = FakeSourceEditor("<p>First.</p>")
        val draft = session("<p>First.</p>", source)
        controller.attachSession(draft)
        controller.updateChapterTitle("One, retitled")
        controller.updateSummary("A short summary.")
        controller.updateNotesBefore("Before.")
        controller.updateNotesAfter("After.")
        source.simulateUserEdit("<p>First, typed.</p>")

        controller.commitAndClose()
        assertTrue(controller.isSavingToLeave)
        controller.commitAndClose() // a second tap while it saves does nothing
        settle(controller)

        assertEquals(1, harness.dismissed)
        assertTrue(controller.isClosing)
        val stored = harness.storedChapter()
        assertEquals("<p>First, typed.</p>", stored.bodyHTML)
        assertEquals("One, retitled", stored.chapter.title)
        assertEquals("A short summary.", stored.chapter.summary)
        assertEquals("Before.", stored.chapter.notesBefore)
        assertEquals("After.", stored.chapter.notesAfter)
        assertEquals(EditorSyncState.LocalOnly, harness.bridge.syncState)
        // Closed: nothing more leaves.
        controller.commitAndClose()
        assertEquals(1, harness.dismissed)
        draft.teardown()
    }

    /** iOS `ChapterEditorFailedSaveAlert`: a failed save stays, names the error and what leaving costs. */
    @Test fun aFailedSaveBeforeLeavingAsksFirst() = withHarness { harness ->
        val controller = harness.open()
        controller.updateSummary("Unsaved summary.")
        val away = harness.root.resolveSibling("Writing.away")
        Files.move(harness.root, away)

        controller.commitAndClose()
        settle(controller)
        assertEquals(0, harness.dismissed)
        assertNotNull(controller.leaveAfterFailedSave)
        assertEquals(EditorSyncState.Unsaved, harness.bridge.syncState)
        val error = harness.bridge.lastError!!
        assertEquals("$error If you leave now, changes since the last save on this device may be lost.", controller.failedSaveMessage)

        // Keep Editing: stay, and Done tries again once the folder is back.
        controller.leaveAfterFailedSave = null
        Files.move(away, harness.root)
        controller.commitAndClose()
        settle(controller)
        assertEquals(1, harness.dismissed)
        assertEquals("Unsaved summary.", harness.storedChapter().chapter.summary)
    }

    @Test fun leaveAnywayLeavesWithoutSaving() = withHarness { harness ->
        val controller = harness.open()
        Files.move(harness.root, harness.root.resolveSibling("Writing.away"))
        controller.selectChapter(UUID.randomUUID().toString())
        settle(controller)
        assertTrue(harness.switched.isEmpty())
        controller.leaveAnyway()
        assertEquals(1, harness.switched.size)
        assertNull(controller.leaveAfterFailedSave)
        assertEquals("If you leave now, changes since the last save on this device may be lost.",
            controller.failedSaveMessage.substringAfter(harness.bridge.lastError!!).trim())
    }

    /** iOS `onSelectChapter` and `onNewChapter`: the chapter on screen is saved first; the same chapter is ignored. */
    @Test fun switchingAndAddingChaptersSaveFirst() = withHarness { harness ->
        val controller = harness.open(chapters = 2)
        controller.updateNotesAfter("Saved before the switch.")
        controller.selectChapter(harness.chapterID.toString().uppercase())
        settle(controller)
        assertTrue(harness.switched.isEmpty())

        val other = harness.bridge.chapters.last().id
        controller.selectChapter(other.toString().uppercase())
        settle(controller)
        assertEquals(listOf(other), harness.switched)
        assertEquals("Saved before the switch.", harness.storedChapter().chapter.notesAfter)

        controller.newChapter()
        settle(controller)
        assertEquals(1, harness.added)
        assertTrue(controller.showsNewChapter)
        controller.selectChapter("not an id")
        settle(controller)
        assertEquals(1, harness.switched.size)
    }

    /** iOS `scheduleLocalSave`: 800 ms after the last change, only while the app is in the foreground. */
    @Test fun fieldChangesSaveAfterAPause() = withHarness { harness ->
        val controller = harness.open()
        controller.updateSummary("First draft of a summary.")
        delay(400)
        controller.updateSummary("Second draft of a summary.")
        delay(500)
        assertEquals("", harness.storedChapter().chapter.summary) // the second edit restarted the wait
        delay(700)
        assertEquals("Second draft of a summary.", harness.storedChapter().chapter.summary)

        harness.active = false
        controller.updateSummary("Typed in the background.")
        delay(1_000)
        assertEquals("Second draft of a summary.", harness.storedChapter().chapter.summary)
        // Coming back schedules the save the background skipped.
        harness.active = true
        controller.handleActiveChange(wasActive = false, isNowActive = true)
        delay(1_000)
        assertEquals("Typed in the background.", harness.storedChapter().chapter.summary)
    }

    /** iOS `flushPendingLocalSave`: leaving the foreground saves the fields and the session's text at once. */
    @Test fun leavingTheForegroundFlushesTheSessionBody() = withHarness { harness ->
        val controller = harness.open()
        assertNull(controller.flushPendingLocalSave()) // nothing waiting and no session: nothing to flush
        val source = FakeSourceEditor("<p>First.</p>")
        val draft = session("<p>First.</p>", source)
        controller.attachSession(draft)
        controller.updateChapterTitle("Flushed title")
        source.simulateUserEdit("<p>Typed before the app left.</p>")
        controller.handleActiveChange(wasActive = true, isNowActive = false)
        harness.bridge.save(controller.currentPayload().copy(bodyHTML = "<p>Typed before the app left.</p>"),
            WritingChapterSaveKind.EDIT, harness.chapterID) // queues behind the flush
        val stored = harness.storedChapter()
        assertEquals("Flushed title", stored.chapter.title)
        assertEquals("<p>Typed before the app left.</p>", stored.bodyHTML)
        draft.teardown()
    }

    /** iOS `copyAsAO3HTML`: the committed text goes to the clipboard and is saved; "Copied AO3 HTML" shows briefly. */
    @Test fun copyAsAO3HTMLCopiesTheCommittedText() = withHarness { harness ->
        val controller = harness.open()
        val source = FakeSourceEditor("<p>First.</p>")
        val draft = session("<p>First.</p>", source)
        controller.attachSession(draft)
        source.simulateUserEdit("<p>First, <em>copied</em>.</p>")

        val actions = controller.moreMenuActions()
        actions.dispatch(EditorMoreMenuActionID.CopyAsAO3HTML)
        repeat(100) { if (harness.clipboard.isEmpty()) delay(10) }
        assertEquals(listOf("<p>First, <em>copied</em>.</p>"), harness.clipboard)
        assertEquals("Copied AO3 HTML", controller.transientStatusMessage)
        assertEquals("<p>First, <em>copied</em>.</p>", harness.storedChapter().bodyHTML)
        assertEquals(1, source.commitCompositionCount)
        delay(2_100)
        assertNull(controller.transientStatusMessage)
        draft.teardown()
    }

    /** iOS local `menuCapabilities` and `deleteAlert…`: Delete Chapter appears with a second chapter. */
    @Test fun theMenuAndDeleteFollowTheChapterCount() = withHarness { harness ->
        val single = harness.open()
        val singleModel = single.menuCapabilities.menuModel()
        assertFalse(singleModel.showsDeleteItem)
        assertEquals(listOf("Chapter Title, Summary and Notes"), singleModel.ao3Items.map { it.title })
        assertEquals(listOf("Copy as AO3 HTML"), singleModel.exportItems.map { it.title })
        assertTrue(singleModel.topRow.isEmpty())

        val controller = harness.open(title = "", chapters = 2)
        val model = controller.menuCapabilities.menuModel()
        assertTrue(model.showsDeleteItem)
        val actions = controller.moreMenuActions()
        actions.dispatch(EditorMoreMenuActionID.ChapterMetadata)
        assertEquals(ChapterEditorNotesTab.ForAO3, controller.notesSheetTab)
        actions.dispatch(EditorMoreMenuActionID.Find) // hidden here: inert
        actions.dispatch(EditorMoreMenuActionID.DeleteChapter)
        assertTrue(controller.showingDeleteConfirmation)
        assertEquals("Delete “Untitled”?", controller.deleteAlertTitle)
        assertEquals("This moves the chapter to Recently Deleted on this device for 30 days.", controller.deleteAlertMessage)

        controller.updateNotesBefore("Kept with the deleted chapter.")
        controller.confirmDeleteChapter()
        assertFalse(controller.showingDeleteConfirmation)
        repeat(100) { if (harness.deleted == 0) delay(10) }
        assertEquals(1, harness.deleted)
        assertEquals("Kept with the deleted chapter.", harness.storedChapter().chapter.notesBefore)
    }

    /** iOS `statusSummary`, `headerChapterTitle` and the switcher rows of a local manuscript. */
    @Test fun theStatusLineCountsTodaysWordsFromTheSessionStart() = withHarness { harness ->
        val controller = harness.open(title = "Slack Water", body = "<p>one two three</p>")
        controller.openDocument() // reuses the open
        assertEquals(3, controller.initialWordCount)
        controller.noteWordCount(10)
        val summary = controller.statusSummary
        assertEquals(7, summary.wordsToday)
        assertEquals("7 today · 993 to your goal", summary.goalLineText)
        assertEquals("Saved on this device", summary.trailingStatusText)
        assertEquals("10 words", summary.chapterWordCountText)
        assertEquals("Ch. 1 · Slack Water", controller.headerChapterTitle)
        assertEquals("Harbour Notes", controller.resolvedWorkTitle)
        assertEquals(listOf("1 · Slack Water"), controller.switcherChapters.map { it.menuTitle })
        assertEquals(controller.switcherChapters.single().id, controller.currentSwitcherChapterID)
        controller.openChapterNotes()
        assertEquals(ChapterEditorNotesTab.ChapterNotes, controller.notesSheetTab)
        controller.openStoryNotes()
        assertEquals(ChapterEditorNotesTab.StoryNotes, controller.notesSheetTab)
        assertEquals("local:${harness.workID.toString().uppercase()}:chapter:${harness.chapterID.toString().uppercase()}",
            controller.recoveryTarget)
    }

    /**
     * WRITE-7: iOS `writingDayLogHost` and `statusSummary`. Opening seeds the baseline (the chapter's words are not
     * today's), each later increase goes to the day log, a deletion adds nothing, and the status line shows the larger of
     * the day log's total and the words since opening, against the Studio goal.
     */
    @Test fun theDayLogGetsOnlyNewWordsAndTheStatusLineReadsItsTotal() = withHarness { harness ->
        val controller = harness.open(title = "Slack Water", body = "<p>one two three</p>")
        controller.openDocument()
        controller.reportWordsForDayLog()
        assertEquals(emptyList<Int>(), harness.dayLogDeltas)
        controller.noteWordCount(10)
        controller.reportWordsForDayLog()
        controller.noteWordCount(8)
        controller.reportWordsForDayLog()
        controller.noteWordCount(12)
        controller.reportWordsForDayLog()
        assertEquals(listOf(7, 4), harness.dayLogDeltas)

        assertEquals(9, controller.statusSummary.wordsToday)
        controller.loggedWordsToday = 640
        assertEquals(640, controller.statusSummary.wordsToday)
        controller.dailyGoal = 500
        assertEquals("640 today · Goal reached", controller.statusSummary.goalLineText)
        controller.dailyGoal = null
        assertEquals(null, controller.statusSummary.dailyGoal)
    }
}
