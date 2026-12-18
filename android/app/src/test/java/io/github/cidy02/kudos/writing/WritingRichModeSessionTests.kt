package io.github.cidy02.kudos.writing

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.writing.rich.RichEditorEvent
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The real HTML field as the session's source (iOS `WritingTextController` as `DraftSourceBridge`), and the session. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WritingRichModeSessionTests {
    @get:Rule val temporary = TemporaryFolder()
    private val context: Application get() = ApplicationProvider.getApplicationContext()

    @Test fun aFrozenFieldRejectsTypingButTakesTheHandoffAndForgetsItsUndoHistory() {
        val field = WritingNativeTextField(context, "<p>One</p>")
        field.view.text.append(" typed")
        assertEquals("<p>One</p> typed", field.text)
        field.isFrozen = true
        assertFalse(field.canUndo)
        field.view.text.append(" blocked")
        field.view.onCreateInputConnection(android.view.inputmethod.EditorInfo())!!.commitText("ime", 1)
        field.insert("strong")
        assertEquals("<p>One</p> typed", field.text)

        field.replaceForModeHandoff("<p>From Rich Text</p>", caretOffset = 3)
        assertEquals("<p>From Rich Text</p>", field.text)
        assertEquals(3, field.caretOffsetUTF16)
        field.isFrozen = false
        field.undo()
        // U2: the hand-off cleared the field's undo history, so undo can't bring the old text back.
        assertEquals("<p>From Rich Text</p>", field.text)
        field.view.text.append("!")
        assertEquals("<p>From Rich Text</p>!", field.text)
    }

    @Test fun focusAfterAHandoffShowsTheHiddenFieldAgain() {
        val field = WritingNativeTextField(context, "text")
        field.showEditing(false)
        assertFalse(field.view.isEnabled)
        field.focus()
        assertTrue(field.view.isEnabled)
        assertEquals(1f, field.view.alpha)
    }

    /** A child scope the session owns: `finish()` cancels its scope, which must not be the test's own. */
    private fun TestScope.ownedScope(): kotlinx.coroutines.CoroutineScope =
        kotlinx.coroutines.CoroutineScope(coroutineContext + kotlinx.coroutines.Job(coroutineContext[kotlinx.coroutines.Job]))

    private fun TestScope.session(transport: FakeRichTransport, writes: MutableList<Pair<String, Int>>,
        changes: MutableList<String>): WritingEditorSession = WritingEditorSession(
        WritingNativeTextField(context, "<p>Form</p>"), "<p>Form</p>", WritingTextRecovery(temporary.newFolder().toPath()),
        "Writer", "work:17", "content", ownedScope(), { testScheduler.currentTime }, onCheckpoint = { changes += it },
        count = { 1 }, write = { text, sequence -> writes += text to sequence },
        richTransportFactory = { transport })

    @Test fun theSessionHandsTheRealFieldToRichTextAndBackAndDoneCommitsThePage() = runTest {
        val transport = FakeRichTransport()
        val writes = mutableListOf<Pair<String, Int>>()
        val changes = mutableListOf<String>()
        val session = session(transport, writes, changes)
        assertNull(session.richTransport)
        session.editor.view.text.append(" edited")

        assertEquals(DraftHandoffOutcome.Switched, session.draft.switchToRich())
        assertSame(transport, session.richTransport)
        assertTrue(session.isRichMode)
        assertTrue(session.editor.isFrozen)
        assertEquals(listOf("<p>Form</p> edited"), changes)
        assertEquals("<p>Form</p> edited", transport.loadCalls.single().html)
        // Preview is off while Rich Text owns the text.
        session.togglePreview()
        assertFalse(session.isPreviewing)

        transport.storedRevision = 2
        transport.storedHTML = "<p>Rich</p>"
        transport.storedWords = 1
        transport.emit(RichEditorEvent.Edited(2))
        assertEquals("<p>Rich</p>", session.commitForDone())
        assertEquals("<p>Rich</p>", changes.last())
        session.awaitWrites()
        assertEquals("<p>Rich</p>", writes.last().first)

        transport.storedRevision = 3
        transport.storedHTML = "<p>Rich again</p>"
        transport.emit(RichEditorEvent.Edited(3))
        assertEquals(DraftHandoffOutcome.Switched, session.draft.switchToSource())
        assertFalse(session.isRichMode)
        assertFalse(session.editor.isFrozen)
        assertEquals("<p>Rich again</p>", session.editor.text)
        assertEquals("<p>Rich again</p>", session.done())
        session.finish()
        runCurrent()
    }

    @Test fun leavingWhileRichOwnsTheTextCommitsThePageBeforeTearingDown() = runTest {
        val ownerJob = kotlinx.coroutines.Job(coroutineContext[kotlinx.coroutines.Job])
        val ownerScope = kotlinx.coroutines.CoroutineScope(coroutineContext + ownerJob)
        val transport = FakeRichTransport()
        val writes = mutableListOf<Pair<String, Int>>()
        val changes = mutableListOf<String>()
        val session = WritingEditorSession(
            WritingNativeTextField(context, "<p>Form</p>"), "<p>Form</p>", WritingTextRecovery(temporary.newFolder().toPath()),
            "Writer", "work:17", "content", ownerScope, { testScheduler.currentTime }, onCheckpoint = { changes += it },
            count = { 1 }, write = { text, sequence -> writes += text to sequence }, richTransportFactory = { transport })
        assertEquals(DraftHandoffOutcome.Switched, session.draft.switchToRich())
        transport.storedRevision = 1
        transport.storedHTML = "<p>Leaving rich</p>"
        transport.emit(RichEditorEvent.Edited(1))
        session.finish()
        ownerJob.join()
        assertEquals("<p>Leaving rich</p>", changes.last())
        assertEquals("<p>Leaving rich</p>", writes.last().first)
        assertTrue(transport.recordedCalls.contains("freeze"))
        assertNull(transport.onEvent)
        assertNull(session.editor.onEdited)
    }

    @Test fun anHtmlOnlyFieldHasNoRichTransport() = runTest {
        val session = WritingEditorSession(
            WritingNativeTextField(context, "Summary"), "Summary", WritingTextRecovery(temporary.newFolder().toPath()),
            "Writer", "work:17", "summary", ownedScope(), { testScheduler.currentTime }, count = { 1 }, write = { _, _ -> })
        assertEquals(DraftHandoffOutcome.Unavailable, session.draft.switchToRich())
        assertFalse(session.editor.isFrozen)
        session.finish()
        runCurrent()
    }
}
