package io.github.cidy02.kudos.writing

import io.github.cidy02.kudos.writing.rich.RichEditorActivateArgs
import io.github.cidy02.kudos.writing.rich.RichEditorEvent
import io.github.cidy02.kudos.writing.rich.RichEditorLoadResult
import io.github.cidy02.kudos.writing.rich.RichEditorLossReport
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckDirection
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors the first seven tests of iOS `KudosTests/DraftSessionCheckpointTests.swift` (§8.1, §8.2, §7.6); the rest
 * drive the chapter editor screen and the manuscript store, which aren't built on Android yet. Also the preload test
 * of iOS `RichEditorPrewarmAndMirrorTests.swift` (`draftSessionPreloadPolicyFollowsW2W3AndW4`).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class DraftSessionCheckpointTests {
    // iOS: sourceIdleCheckpointFiresAt1500msWithoutCommittingComposition
    @Test fun sourceIdleCheckpointFiresAt1500msWithoutCommittingComposition() = runTest {
        val recovery = TestRecoveryStore("draft-checkpoint", "start", "work:42")
        try {
            val source = FakeSourceEditor("start")
            val formValues = mutableListOf<String>()
            val session = draftSession("start", source, writer = recovery.sessionWriter, onCheckpointText = { formValues += it })
            source.simulateUserEdit("start plus typing")
            advanceTimeBy(1_499); runCurrent()
            assertTrue(formValues.isEmpty())
            assertEquals("start", session.text)
            advanceTimeBy(1); runCurrent()
            assertEquals(listOf("start plus typing"), formValues)
            assertEquals("start plus typing", session.text)
            assertEquals(0, source.commitCompositionCount)
            session.waitForPendingRecoveryWrites()
            assertEquals("start plus typing", recovery.copies().first().entry.text)
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: continuousTypingStillCheckpointsAtThe20SecondCeiling
    @Test fun continuousTypingStillCheckpointsAtThe20SecondCeiling() = runTest {
        val source = FakeSourceEditor("base")
        val formValues = mutableListOf<String>()
        val session = draftSession("base", source, onCheckpointText = { formValues += it })
        // One edit every 1 s keeps pushing the 1.5 s idle delay out.
        for (step in 1..19) {
            source.simulateUserEdit("edit $step")
            advanceTimeBy(1_000); runCurrent()
        }
        assertTrue(formValues.isEmpty())
        source.simulateUserEdit("edit 20")
        advanceTimeBy(1_000); runCurrent()
        assertEquals(listOf("edit 20"), formValues)
        assertEquals("edit 20", session.text)
        assertEquals(0, source.commitCompositionCount)
        session.teardown()
    }

    // iOS: typingAndRevertingWithinOneWindowWritesNothing
    @Test fun typingAndRevertingWithinOneWindowWritesNothing() = runTest {
        val recovery = TestRecoveryStore("draft-checkpoint", "start", "work:42")
        try {
            val source = FakeSourceEditor("same")
            val formValues = mutableListOf<String>()
            val session = draftSession("same", source, writer = recovery.sessionWriter, onCheckpointText = { formValues += it })
            source.simulateUserEdit("same typo")
            source.simulateUserEdit("same")
            advanceTimeBy(1_500); runCurrent()
            assertTrue(formValues.isEmpty())
            assertEquals(session.revision, session.lastCheckpointedRevision)
            session.waitForPendingRecoveryWrites()
            assertTrue(recovery.copies().isEmpty())
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: explicitCommitCommitsCompositionAndFlushesToDisk
    @Test fun explicitCommitCommitsCompositionAndFlushesToDisk() = runTest {
        val recovery = TestRecoveryStore("draft-checkpoint", "start", "work:42")
        try {
            val source = FakeSourceEditor("draft")
            val formValues = mutableListOf<String>()
            val session = draftSession("draft", source, writer = recovery.sessionWriter, onCheckpointText = { formValues += it })
            source.simulateUserEdit("draft final")
            assertEquals("draft final", session.commit())
            assertEquals(1, source.commitCompositionCount)
            assertEquals(listOf("draft final"), formValues)
            assertEquals("draft final", recovery.copies().first().entry.text)
            // The pending timer was cleared, so passing the idle delay does not fire again.
            advanceTimeBy(2_000); runCurrent()
            assertEquals(1, formValues.size)
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: sceneBackgroundAndMemoryWarningCheckpointWithoutCommittingAndDisposePreload
    @Test fun sceneBackgroundAndMemoryWarningCheckpointWithoutCommittingAndDisposePreload() = runTest {
        val source = FakeSourceEditor("<p>One</p>")
        val transport = FakeRichTransport()
        val formValues = mutableListOf<String>()
        val session = draftSession("<p>One</p>", source, transport, onCheckpointText = { formValues += it })
        // A warm preload: visit Rich Text and come back without edits.
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        assertEquals(DraftHandoffOutcome.Switched, session.switchToSource())
        session.handleMemoryWarning()
        runCurrent()
        assertEquals(1, transport.disposeCount)
        source.simulateUserEdit("<p>Two</p>")
        val commitsBefore = source.commitCompositionCount
        session.handleSceneInactiveOrBackground()
        assertEquals(listOf("<p>Two</p>"), formValues)
        assertEquals(commitsBefore, source.commitCompositionCount)
        session.teardown()
    }

    // iOS: richModeIdleCheckpointSnapshotsWithoutFreezingAndUsesReportedWordCount
    @Test fun richModeIdleCheckpointSnapshotsWithoutFreezingAndUsesReportedWordCount() = runTest {
        val recovery = TestRecoveryStore("draft-checkpoint", "start", "work:42")
        try {
            val source = FakeSourceEditor("<p>One</p>")
            val transport = FakeRichTransport()
            val session = draftSession("<p>One</p>", source, transport, recovery.sessionWriter)
            assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
            val freezesBefore = transport.recordedCalls.count { it == "freeze" }
            transport.storedRevision = 1
            transport.storedHTML = "<p>One two three four</p>"
            transport.storedWords = 4
            transport.emit(RichEditorEvent.Edited(1))
            advanceTimeBy(1_500); runCurrent()
            session.waitForPendingRecoveryWrites()
            assertEquals(freezesBefore, transport.recordedCalls.count { it == "freeze" })
            assertEquals("<p>One two three four</p>", session.text)
            assertEquals(4, session.wordCount)
            assertEquals("<p>One two three four</p>", recovery.copies().first().entry.text)
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: richModeExplicitCommitFreezesSnapshotsAndReEnablesEditing
    @Test fun richModeExplicitCommitFreezesSnapshotsAndReEnablesEditing() = runTest {
        val source = FakeSourceEditor("<p>One</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>One</p>", source, transport)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        val activatesBefore = transport.activateCalls.size
        transport.storedRevision = 1
        transport.storedHTML = "<p>Committed rich</p>"
        transport.storedWords = 2
        transport.emit(RichEditorEvent.Edited(1))
        assertEquals("<p>Committed rich</p>", session.commit())
        assertTrue(transport.recordedCalls.contains("freeze"))
        assertEquals(activatesBefore + 1, transport.activateCalls.size)
        assertEquals(RichEditorActivateArgs(caret = null, focus = false), transport.activateCalls.last())
        session.teardown()
    }

    // iOS RichEditorPrewarmAndMirrorTests: draftSessionPreloadPolicyFollowsW2W3AndW4
    @Test fun draftSessionPreloadPolicyFollowsW2W3AndW4() = runTest {
        fun gate(
            enabled: Boolean = true, foreground: Boolean = true, now: Long = 100_000, warning: Long? = null,
            lastPreloaded: Int? = 1, characters: Int = 1_000,
        ) = DraftSession.shouldPreload(enabled, true, foreground, now, warning, 2, lastPreloaded, characters, 510_000)
        // W2: every condition.
        assertTrue(gate())
        assertFalse(gate(enabled = false))
        assertFalse(gate(foreground = false))
        assertFalse(gate(now = 120_000, warning = 80_000))
        assertFalse(gate(lastPreloaded = 2))
        assertFalse(gate(characters = 510_001))

        // W3: a superseded preload result is discarded; the latest revision wins; then W4 disposes it.
        val source = FakeSourceEditor("<p>Initial</p>")
        val transport = FakeRichTransport()
        val firstLoad = CompletableDeferred<RichEditorLoadResult>()
        var loadCallIndex = 0
        transport.loadHandler = { args ->
            loadCallIndex += 1
            if (loadCallIndex == 1) firstLoad.await() else RichEditorLoadResult(args.revision, RichEditorLossReport.Empty)
        }
        val session = draftSession("<p>Initial</p>", source, transport, isRichPreloadEnabled = true)

        source.simulateUserEdit("<p>First</p>")
        advanceTimeBy(1_500); runCurrent()
        assertEquals(1, transport.loadCalls.size)

        // A newer edit supersedes revision 1 before revision 1 finishes loading.
        source.simulateUserEdit("<p>Second</p>")
        advanceTimeBy(1_500); runCurrent()
        assertEquals(2, transport.loadCalls.size)
        assertEquals(RichEditorSwitchCheckDirection.SourceToRich, transport.verifySwitchCalls.last().direction)
        assertEquals(2, session.preloadedRichRevision)

        // The late revision 1 must not overwrite revision 2.
        firstLoad.complete(RichEditorLoadResult(1, RichEditorLossReport.Empty))
        runCurrent()
        assertEquals(2, session.preloadedRichRevision)

        // W4: backgrounding disposes the idle preload.
        session.handleSceneInactiveOrBackground()
        runCurrent()
        assertNull(session.preloadedRichRevision)
        assertEquals(1, transport.disposeCount)
        session.teardown()
    }

    /** Android: Restore leaves Rich Text for HTML and checkpoints the copy at once (D7, §8.5). */
    @Test fun restoringACopyWhileRichOwnsTheTextReturnsToHtmlAndCheckpoints() = runTest {
        val source = FakeSourceEditor("<p>One</p>")
        val transport = FakeRichTransport()
        val formValues = mutableListOf<String>()
        val session = draftSession("<p>One</p>", source, transport, onCheckpointText = { formValues += it })
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        session.restoreRecoveryCopy("<p>Recovered</p>")
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertFalse(source.isFrozen)
        assertEquals("<p>Recovered</p>", source.text)
        assertEquals(listOf("<p>Recovered</p>"), formValues)
        session.teardown()
    }
}
