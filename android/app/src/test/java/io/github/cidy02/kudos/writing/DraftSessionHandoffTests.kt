package io.github.cidy02.kudos.writing

import io.github.cidy02.kudos.writing.rich.DraftFieldVariant
import io.github.cidy02.kudos.writing.rich.RichEditorActivateArgs
import io.github.cidy02.kudos.writing.rich.RichEditorBridgeError
import io.github.cidy02.kudos.writing.rich.RichEditorConfigureResult
import io.github.cidy02.kudos.writing.rich.RichEditorEvent
import io.github.cidy02.kudos.writing.rich.RichEditorLoadResult
import io.github.cidy02.kudos.writing.rich.RichEditorLossReport
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckDirection
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckResult
import io.github.cidy02.kudos.writing.rich.RichEditorToolbarState
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Builds a session the way the iOS tests do: virtual time, a fake count, and optional writer and transport. */
@OptIn(ExperimentalCoroutinesApi::class)
internal fun TestScope.draftSession(
    initialText: String,
    source: FakeSourceEditor,
    transport: FakeRichTransport? = null,
    writer: DraftRecoveryWriter? = null,
    isRichPreloadEnabled: Boolean = false,
    onCheckpointText: ((String) -> Unit)? = null,
) = DraftSession(
    initialText = initialText,
    fieldVariant = DraftFieldVariant.Content,
    source = source,
    scope = this,
    clock = { testScheduler.currentTime },
    recoveryWriter = writer,
    richTransport = transport,
    isRichPreloadEnabled = isRichPreloadEnabled,
    onCheckpointText = onCheckpointText,
    count = { 0 },
)

/** Mirrors iOS `KudosTests/DraftSessionHandoffTests.swift` (`DraftSessionHandoffTests`). */
@OptIn(ExperimentalCoroutinesApi::class)
class DraftSessionHandoffTests {
    // iOS: sourceToRichColdPathFreezesCheckpointsLoadsVerifiesActivatesAndFocuses
    @Test fun sourceToRichColdPathFreezesCheckpointsLoadsVerifiesActivatesAndFocuses() = runTest {
        val recovery = TestRecoveryStore("draft-handoff", "initial", "work:99")
        try {
            val source = FakeSourceEditor("<p>Initial</p>").apply { caretOffsetUTF16 = 6 }
            val transport = FakeRichTransport()
            val checkpointedToForm = mutableListOf<String>()
            val session = draftSession("<p>Initial</p>", source, transport, recovery.sessionWriter,
                onCheckpointText = { checkpointedToForm += it })
            source.simulateUserEdit("<p>Edited in HTML</p>")

            assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
            assertEquals(DraftSessionState.RichOwned, session.state)
            assertEquals(DraftEditorMode.Rich, session.owner)
            assertTrue(source.isFrozen)
            assertEquals(1, source.commitCompositionCount)
            assertEquals(listOf("<p>Edited in HTML</p>"), checkpointedToForm)
            assertEquals("<p>Edited in HTML</p>", recovery.copies().first().entry.text)
            assertEquals(listOf("configure", "load", "verifySwitch:sourceToRich", "activate"), transport.recordedCalls)
            assertEquals(RichEditorActivateArgs(caret = 6, focus = true), transport.activateCalls.first())
            assertEquals(1, transport.focusCount)
            assertEquals("<p>Edited in HTML</p>", source.text)
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: sourceToRichShowsSwitchTransitionAfter100msOnSlowColdLoad
    @Test fun sourceToRichShowsSwitchTransitionAfter100msOnSlowColdLoad() = runTest {
        val source = FakeSourceEditor("<p>Chapter</p>")
        val transport = FakeRichTransport()
        val load = CompletableDeferred<RichEditorLoadResult>()
        transport.loadHandler = { load.await() }
        val session = draftSession("<p>Chapter</p>", source, transport)

        val switch = async { session.switchToRich() }
        runCurrent()
        advanceTimeBy(99); runCurrent()
        assertFalse(session.isShowingSwitchTransition)
        advanceTimeBy(1); runCurrent()
        assertTrue(session.isShowingSwitchTransition)
        load.complete(RichEditorLoadResult(0, RichEditorLossReport.Empty))
        assertEquals(DraftHandoffOutcome.Switched, switch.await())
        assertFalse(session.isShowingSwitchTransition)
        session.teardown()
    }

    // iOS: droppedItemsRequireConfirmationAndCommitWhenConfirmed
    @Test fun droppedItemsRequireConfirmationAndCommitWhenConfirmed() = runTest {
        val source = FakeSourceEditor("<font>hi</font>")
        val transport = FakeRichTransport()
        val report = RichEditorLossReport(
            dropped = RichEditorLossReport.Dropped(elements = mapOf("font" to 3), attributes = mapOf("style" to 42)),
            unwrapped = mapOf("span" to 2), normalized = 4, preserved = 1,
        )
        transport.loadHandler = { RichEditorLoadResult(it.revision, report) }
        val session = draftSession("<font>hi</font>", source, transport)

        assertEquals(DraftHandoffOutcome.AwaitingLossConfirmation(report), session.switchToRich())
        assertEquals(DraftSessionState.HandingOffToRich, session.state)
        assertEquals(DraftEditorMode.Source, session.owner)
        assertTrue(source.isFrozen)
        assertEquals("AO3 would remove these when you save: <font> ×3, style ×42", session.pendingLossConfirmation?.message)
        assertTrue(transport.activateCalls.isEmpty())

        assertEquals(DraftHandoffOutcome.Switched, session.confirmLossAndCompleteSwitchToRich())
        assertEquals(DraftSessionState.RichOwned, session.state)
        assertNull(session.pendingLossConfirmation)
        assertEquals(report, session.lastSwitchChanges)
        assertEquals(1, transport.activateCalls.size)
        session.teardown()
    }

    // iOS: cancellingLossConfirmationUnfreezesSourceAndCountsNoFailure
    @Test fun cancellingLossConfirmationUnfreezesSourceAndCountsNoFailure() = runTest {
        val source = FakeSourceEditor("<font>hi</font>")
        val transport = FakeRichTransport()
        val report = RichEditorLossReport(dropped = RichEditorLossReport.Dropped(elements = mapOf("font" to 1)))
        transport.loadHandler = { RichEditorLoadResult(it.revision, report) }
        val session = draftSession("<font>hi</font>", source, transport)

        assertEquals(DraftHandoffOutcome.AwaitingLossConfirmation(report), session.switchToRich())
        session.cancelPendingRichSwitch()
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertEquals(DraftEditorMode.Source, session.owner)
        assertFalse(source.isFrozen)
        assertNull(session.pendingLossConfirmation)
        assertEquals(0, session.failureCount)
        assertTrue(session.isRichAvailable)
        assertEquals("<font>hi</font>", source.text)
        session.teardown()
    }

    // iOS: noOpRoundTripRestoresOriginalSourceBytesVerbatimAndKeepsWarmPreload (R1, §7.4 step 3)
    @Test fun noOpRoundTripRestoresOriginalSourceBytesVerbatimAndKeepsWarmPreload() = runTest {
        val rawSource = "<B>Hello</B>\n\n<span >world</span>"
        val source = FakeSourceEditor(rawSource)
        val transport = FakeRichTransport()
        transport.loadHandler = { args ->
            // Rich mode normalizes internally; if R1 is broken this string would leak back.
            transport.storedHTML = "<p><b>Hello</b></p>\n<p>world</p>"
            transport.storedRevision = args.revision
            RichEditorLoadResult(args.revision, RichEditorLossReport.Empty)
        }
        transport.storedCaretOffset = 7
        transport.storedWords = 2
        val session = draftSession(rawSource, source, transport)

        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        assertEquals(DraftSessionState.RichOwned, session.state)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToSource())
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertFalse(source.isFrozen)
        assertEquals(rawSource, source.text)
        assertEquals(rawSource, session.text)
        assertTrue(source.replaceForHandoffCalls.isEmpty())
        assertEquals(listOf(7), source.setCaretCalls)
        assertEquals(1, source.focusCount)
        // The Rich → HTML switch check is skipped on an unedited round trip.
        assertEquals(listOf(RichEditorSwitchCheckDirection.SourceToRich), transport.verifySwitchCalls.map { it.direction })
        // Switching straight back takes the warm path (no cold `load`).
        val loadsBefore = transport.loadCalls.size
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        assertEquals(loadsBefore, transport.loadCalls.size)
        assertEquals(1, transport.verifySwitchCalls.size)
        session.teardown()
    }

    // iOS: editedRichToSourceVerifiesCheckpointsReplacesBufferAndClearsUndoHistory
    @Test fun editedRichToSourceVerifiesCheckpointsReplacesBufferAndClearsUndoHistory() = runTest {
        val recovery = TestRecoveryStore("draft-handoff", "initial", "work:99")
        try {
            val source = FakeSourceEditor("<p>Before</p>")
            val transport = FakeRichTransport()
            val session = draftSession("<p>Before</p>", source, transport, recovery.sessionWriter)
            assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
            transport.storedRevision = 1
            transport.storedHTML = "<p>After rich edit</p>"
            transport.storedCaretOffset = 11
            transport.storedWords = 3
            transport.emit(RichEditorEvent.Edited(1))

            assertEquals(DraftHandoffOutcome.Switched, session.switchToSource())
            assertEquals(DraftSessionState.SourceOwned, session.state)
            assertEquals("<p>After rich edit</p>", session.text)
            assertEquals(3, session.wordCount)
            assertEquals("<p>After rich edit</p>", source.text)
            assertEquals(11, source.caretOffsetUTF16)
            assertEquals(1, source.clearedUndoHistoryCount)
            assertFalse(source.isFrozen)
            assertEquals(1, source.focusCount)
            assertEquals(RichEditorSwitchCheckDirection.RichToSource, transport.verifySwitchCalls.last().direction)
            assertEquals("<p>After rich edit</p>", recovery.copies().first().entry.text)
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: undoAndRedoRouteToOwningModeOnly (U1–U3, §7.9)
    @Test fun undoAndRedoRouteToOwningModeOnly() = runTest {
        val source = FakeSourceEditor("<p>Start</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>Start</p>", source, transport)
        session.undo()
        session.redo()
        assertEquals(1, source.undoCount)
        assertEquals(1, source.redoCount)
        assertTrue(transport.commandCalls.isEmpty())

        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        transport.emit(RichEditorEvent.ToolbarState(RichEditorToolbarState(
            marks = listOf("strong"), block = "paragraph", canUndo = true, canRedo = true,
        )))
        assertTrue(session.canUndo)
        assertTrue(session.canRedo)
        session.undo()
        session.redo()
        runCurrent()
        assertEquals(1, source.undoCount)
        assertEquals(1, source.redoCount)
        assertEquals(listOf("undo", "redo"), transport.commandCalls.map { it.name })
        session.teardown()
    }

    /** Android: the tag bar's rich commands reach the page only while Rich Text owns the text. */
    @Test fun richCommandsGoToThePageOnlyWhileRichOwnsTheText() = runTest {
        val source = FakeSourceEditor("<p>Start</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>Start</p>", source, transport)
        session.applyRichCommand(WritingMarkup.richCommand("strong")!!)
        runCurrent()
        assertTrue(transport.commandCalls.isEmpty())
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        session.applyRichCommand(WritingMarkup.richCommand("strong")!!)
        session.applyRichCommand(WritingMarkup.linkCommand("https://example.com"))
        runCurrent()
        assertEquals(listOf("toggleMark", "setLink"), transport.commandCalls.map { it.name })
        assertEquals("\"bold\"", transport.commandCalls[0].attrs["mark"].toString())
        assertEquals("\"https://example.com\"", transport.commandCalls[1].attrs["url"].toString())
        session.teardown()
    }
}

/** Mirrors iOS `KudosTests/DraftSessionHandoffTests.swift` (`DraftSessionFailureAndSwitchCheckTests`). */
@OptIn(ExperimentalCoroutinesApi::class)
class DraftSessionFailureAndSwitchCheckTests {
    // iOS: loadTimeoutCountsFailureAndTwoFailuresDisableRichUntilReopen
    @Test fun loadTimeoutCountsFailureAndTwoFailuresDisableRichUntilReopen() = runTest {
        val source = FakeSourceEditor("<p>Text</p>")
        val transport = FakeRichTransport()
        transport.loadHandler = { throw RichEditorBridgeError.Timeout("load", 5_000) }
        val session = draftSession("<p>Text</p>", source, transport)

        assertEquals(DraftHandoffOutcome.Failed, session.switchToRich())
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertFalse(source.isFrozen)
        assertEquals(1, session.failureCount)
        assertTrue(session.isRichAvailable)
        assertEquals(DraftSession.RICH_OPEN_FAILED_MESSAGE, session.noticeMessage)

        assertEquals(DraftHandoffOutcome.Failed, session.switchToRich())
        assertEquals(2, session.failureCount)
        assertTrue(session.isRichPermanentlyDisabled)
        assertFalse(session.isRichAvailable)
        val loadsAfterSecond = transport.loadCalls.size
        assertEquals(DraftHandoffOutcome.Unavailable, session.switchToRich())
        assertEquals(loadsAfterSecond, transport.loadCalls.size)
        session.teardown()
    }

    // iOS: configureVersionMismatchDisablesRichForSessionAndKeepsHTMLWorking
    @Test fun configureVersionMismatchDisablesRichForSessionAndKeepsHTMLWorking() = runTest {
        val source = FakeSourceEditor("<p>Safe</p>")
        val transport = FakeRichTransport()
        transport.configureHandler = { RichEditorConfigureResult(99, 1, "9.9.9") }
        val session = draftSession("<p>Safe</p>", source, transport)

        assertEquals(DraftHandoffOutcome.Failed, session.switchToRich())
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertFalse(source.isFrozen)
        assertTrue(session.isRichPermanentlyDisabled)
        assertFalse(session.isRichAvailable)
        source.simulateUserEdit("<p>Still editable</p>")
        assertEquals("<p>Still editable</p>", source.text)
        assertEquals(1, session.revision)
        session.teardown()
    }

    // iOS: processDeathWhileRichOwnedRestoresCheckpointWarnsAndEnforces60sCooldown
    @Test fun processDeathWhileRichOwnedRestoresCheckpointWarnsAndEnforces60sCooldown() = runTest {
        val source = FakeSourceEditor("<p>Start</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>Start</p>", source, transport)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        // Checkpoint revision 1, then leave revision 2 uncheckpointed.
        transport.storedRevision = 1
        transport.storedHTML = "<p>Checkpointed</p>"
        transport.storedWords = 1
        transport.emit(RichEditorEvent.Edited(1))
        session.checkpointNow(commitComposition = false)
        assertEquals("<p>Checkpointed</p>", session.text)
        transport.storedRevision = 2
        transport.storedHTML = "<p>Lost seconds</p>"
        transport.emit(RichEditorEvent.Edited(2))
        transport.simulateProcessDeath()

        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertEquals(DraftEditorMode.Source, session.owner)
        assertFalse(source.isFrozen)
        assertEquals("<p>Checkpointed</p>", source.text)
        assertEquals("<p>Checkpointed</p>", session.text)
        assertEquals(DraftSession.PROCESS_DEATH_LOSS_WARNING, session.noticeMessage)
        assertEquals(1, transport.resetCount)
        assertFalse(session.isRichAvailable)
        // Still locked out at 59 s.
        advanceTimeBy(59_000); runCurrent()
        assertFalse(session.isRichAvailable)
        assertEquals(DraftHandoffOutcome.Unavailable, session.switchToRich())
        // Re-enabled at 60 s and re-configured on demand.
        advanceTimeBy(1_000); runCurrent()
        assertTrue(session.isRichAvailable)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        assertEquals(2, transport.configureCalls.size)
        session.teardown()
    }

    // iOS: processDeathWhileRichOwnedWithoutUncheckpointedEditsSkipsLossWarning
    @Test fun processDeathWhileRichOwnedWithoutUncheckpointedEditsSkipsLossWarning() = runTest {
        val source = FakeSourceEditor("<p>Clean</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>Clean</p>", source, transport)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        transport.simulateProcessDeath()
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertEquals(DraftSession.PROCESS_DEATH_CLEAN_FALLBACK_MESSAGE, session.noticeMessage)
        session.teardown()
    }

    // iOS: processDeathDuringHandoffToRichAbortsAndUnfreezesSource
    @Test fun processDeathDuringHandoffToRichAbortsAndUnfreezesSource() = runTest {
        val source = FakeSourceEditor("<p>Chapter</p>")
        val transport = FakeRichTransport()
        val load = CompletableDeferred<RichEditorLoadResult>()
        transport.loadHandler = { load.await() }
        val session = draftSession("<p>Chapter</p>", source, transport)

        val task = async { session.switchToRich() }
        runCurrent()
        assertEquals(DraftSessionState.HandingOffToRich, session.state)
        assertTrue(source.isFrozen)
        transport.simulateProcessDeath()
        load.completeExceptionally(RichEditorBridgeError.ProcessTerminated)
        assertEquals(DraftHandoffOutcome.Aborted, task.await())
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertFalse(source.isFrozen)
        assertNull(session.pendingLossConfirmation)
        session.teardown()
    }

    // iOS: processDeathDuringHandoffToSourceRestoresCheckpointAndStartsCooldown
    @Test fun processDeathDuringHandoffToSourceRestoresCheckpointAndStartsCooldown() = runTest {
        val source = FakeSourceEditor("<p>Base</p>")
        val transport = FakeRichTransport()
        val session = draftSession("<p>Base</p>", source, transport)
        assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
        transport.storedRevision = 1
        transport.storedHTML = "<p>Uncheckpointed</p>"
        transport.emit(RichEditorEvent.Edited(1))
        transport.freezeHandler = { throw RichEditorBridgeError.ProcessTerminated }

        assertEquals(DraftHandoffOutcome.Aborted, session.switchToSource())
        assertEquals(DraftSessionState.SourceOwned, session.state)
        assertEquals("<p>Base</p>", source.text)
        assertFalse(source.isFrozen)
        assertFalse(session.isRichAvailable)
        assertEquals(DraftSession.PROCESS_DEATH_LOSS_WARNING, session.noticeMessage)
        session.teardown()
    }

    // iOS: switchCheckFailureLeavingRichKeepsOwnershipSavesBothRecoveryCopiesAndShowsMessage (§7.11)
    @Test fun switchCheckFailureLeavingRichKeepsOwnershipSavesBothRecoveryCopiesAndShowsMessage() = runTest {
        val recovery = TestRecoveryStore("draft-mismatch-rich", "initial", "work:99")
        try {
            val source = FakeSourceEditor("<p>Original</p>")
            val transport = FakeRichTransport()
            val session = draftSession("<p>Original</p>", source, transport, recovery.sessionWriter)
            assertEquals(DraftHandoffOutcome.Switched, session.switchToRich())
            transport.storedRevision = 1
            transport.storedHTML = "<p>Rich version</p>"
            transport.emit(RichEditorEvent.Edited(1))
            transport.verifySwitchHandler = { args ->
                assertEquals(RichEditorSwitchCheckDirection.RichToSource, args.direction)
                RichEditorSwitchCheckResult(false, "<p>Round-tripped mismatch</p>", "node-mismatch")
            }

            assertEquals(DraftHandoffOutcome.SwitchCheckFailed, session.switchToSource())
            assertEquals(DraftSessionState.RichOwned, session.state)
            assertEquals(DraftEditorMode.Rich, session.owner)
            assertEquals("<p>Original</p>", source.text)
            assertTrue(source.replaceForHandoffCalls.isEmpty())
            assertEquals(1, session.failureCount)
            assertEquals(DraftSession.SWITCH_CHECK_STAYED_IN_RICH_MESSAGE, session.noticeMessage)
            val paths = session.lastMismatchRecoveryPaths!!
            assertEquals("<p>Rich version</p>", recovery.store.load(paths.first)?.text)
            assertEquals("<p>Round-tripped mismatch</p>", recovery.store.load(paths.second)?.text)
            val allTexts = recovery.copies().map { it.entry.text }.toSet()
            assertTrue(allTexts.containsAll(listOf("<p>Rich version</p>", "<p>Round-tripped mismatch</p>")))
            session.teardown()
        } finally {
            recovery.delete()
        }
    }

    // iOS: switchCheckFailureLeavingHTMLKeepsOwnershipSavesBothRecoveryCopiesAndShowsMessage (§7.11)
    @Test fun switchCheckFailureLeavingHTMLKeepsOwnershipSavesBothRecoveryCopiesAndShowsMessage() = runTest {
        val recovery = TestRecoveryStore("draft-mismatch-html", "initial", "work:99")
        try {
            val source = FakeSourceEditor("<p>Before</p>")
            val transport = FakeRichTransport()
            transport.verifySwitchHandler = { args ->
                assertEquals(RichEditorSwitchCheckDirection.SourceToRich, args.direction)
                RichEditorSwitchCheckResult(false, "<p>Changed by parse</p>", "unexpected-diff")
            }
            val session = draftSession("<p>Before</p>", source, transport, recovery.sessionWriter)
            source.simulateUserEdit("<p>Edited HTML</p>")

            assertEquals(DraftHandoffOutcome.SwitchCheckFailed, session.switchToRich())
            assertEquals(DraftSessionState.SourceOwned, session.state)
            assertEquals(DraftEditorMode.Source, session.owner)
            assertFalse(source.isFrozen)
            assertEquals(1, session.failureCount)
            assertEquals(DraftSession.SWITCH_CHECK_STAYED_IN_HTML_MESSAGE, session.noticeMessage)
            val paths = session.lastMismatchRecoveryPaths!!
            assertEquals("<p>Edited HTML</p>", recovery.store.load(paths.first)?.text)
            assertEquals("<p>Changed by parse</p>", recovery.store.load(paths.second)?.text)
            val allTexts = recovery.copies().map { it.entry.text }.toSet()
            assertTrue(allTexts.containsAll(listOf("<p>Edited HTML</p>", "<p>Changed by parse</p>")))
            session.teardown()
        } finally {
            recovery.delete()
        }
    }
}
