package io.github.cidy02.kudos.writing

import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingRecoveryWriter
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.writing.rich.RichEditorActivateArgs
import io.github.cidy02.kudos.writing.rich.RichEditorActivateResult
import io.github.cidy02.kudos.writing.rich.RichEditorAppearance
import io.github.cidy02.kudos.writing.rich.RichEditorAssets
import io.github.cidy02.kudos.writing.rich.RichEditorBridgeTransport
import io.github.cidy02.kudos.writing.rich.RichEditorCommandArgs
import io.github.cidy02.kudos.writing.rich.RichEditorCommandResult
import io.github.cidy02.kudos.writing.rich.RichEditorConfigureArgs
import io.github.cidy02.kudos.writing.rich.RichEditorConfigureResult
import io.github.cidy02.kudos.writing.rich.RichEditorEvent
import io.github.cidy02.kudos.writing.rich.RichEditorFreezeResult
import io.github.cidy02.kudos.writing.rich.RichEditorLintArgs
import io.github.cidy02.kudos.writing.rich.RichEditorLintResult
import io.github.cidy02.kudos.writing.rich.RichEditorLoadArgs
import io.github.cidy02.kudos.writing.rich.RichEditorLoadResult
import io.github.cidy02.kudos.writing.rich.RichEditorLossReport
import io.github.cidy02.kudos.writing.rich.RichEditorMirrorArgs
import io.github.cidy02.kudos.writing.rich.RichEditorSnapshotArgs
import io.github.cidy02.kudos.writing.rich.RichEditorSnapshotResult
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckArgs
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckResult
import io.github.cidy02.kudos.writing.rich.RichEditorTheme
import java.nio.file.Files
import java.nio.file.Path

/** iOS `FakeSourceEditor` (KudosTests/WritingEditorTestDoubles.swift). */
class FakeSourceEditor(override var text: String) : DraftSourceBridge {
    override var isFrozen = false
    /** The caret; a plain var would clash with [setCaretOffsetUTF16] on the JVM. */
    var caret = 0
    override val caretOffsetUTF16: Int get() = caret
    override var canUndo = false
    override var canRedo = false
    override var onEdit: (() -> Unit)? = null
    var commitCompositionCount = 0; private set
    var focusCount = 0; private set
    var undoCount = 0; private set
    var redoCount = 0; private set
    val replaceForHandoffCalls = mutableListOf<Pair<String, Int?>>()
    val setCaretCalls = mutableListOf<Int>()
    var clearedUndoHistoryCount = 0; private set

    fun simulateUserEdit(newText: String) {
        if (isFrozen) return
        text = newText
        canUndo = true
        onEdit?.invoke()
    }

    override fun commitComposition() { commitCompositionCount += 1 }

    override fun setCaretOffsetUTF16(offset: Int) {
        caret = offset
        setCaretCalls += offset
    }

    override fun replaceForModeHandoff(value: String, caretOffset: Int?) {
        text = value
        canUndo = false
        canRedo = false
        clearedUndoHistoryCount += 1
        replaceForHandoffCalls += value to caretOffset
        if (caretOffset != null) caret = caretOffset
    }

    override fun restore(value: String) {
        if (isFrozen) return
        commitComposition()
        text = value
        canUndo = true
        onEdit?.invoke()
    }

    override fun focus() { focusCount += 1 }
    override fun undo() { if (!isFrozen) undoCount += 1 }
    override fun redo() { if (!isFrozen) redoCount += 1 }
}

/** iOS `FakeRichTransport` (KudosTests/WritingEditorTestDoubles.swift). */
class FakeRichTransport : RichEditorBridgeTransport {
    override var onEvent: ((RichEditorEvent) -> Unit)? = null
    override var onProcessTerminated: (() -> Unit)? = null
    val recordedCalls = mutableListOf<String>()
    val configureCalls = mutableListOf<RichEditorConfigureArgs>()
    val loadCalls = mutableListOf<RichEditorLoadArgs>()
    val activateCalls = mutableListOf<RichEditorActivateArgs>()
    val commandCalls = mutableListOf<RichEditorCommandArgs>()
    val verifySwitchCalls = mutableListOf<RichEditorSwitchCheckArgs>()
    val setThemeCalls = mutableListOf<RichEditorTheme>()
    val setAppearanceCalls = mutableListOf<RichEditorAppearance>()
    var disposeCount = 0; private set
    var focusCount = 0; private set
    var resetCount = 0; private set

    var configureHandler: (suspend (RichEditorConfigureArgs) -> RichEditorConfigureResult)? = null
    var loadHandler: (suspend (RichEditorLoadArgs) -> RichEditorLoadResult)? = null
    var activateHandler: (suspend (RichEditorActivateArgs) -> RichEditorActivateResult)? = null
    var freezeHandler: (suspend () -> RichEditorFreezeResult)? = null
    var snapshotHandler: (suspend (RichEditorSnapshotArgs) -> RichEditorSnapshotResult)? = null
    var commandHandler: (suspend (RichEditorCommandArgs) -> RichEditorCommandResult)? = null
    var verifySwitchHandler: (suspend (RichEditorSwitchCheckArgs) -> RichEditorSwitchCheckResult)? = null

    var storedHTML = ""
    var storedRevision = 0
    var storedCaretOffset: Int? = 0
    var storedWords = 0

    override suspend fun configure(args: RichEditorConfigureArgs): RichEditorConfigureResult {
        recordedCalls += "configure"
        configureCalls += args
        configureHandler?.let { return it(args) }
        return RichEditorConfigureResult(RichEditorAssets.BRIDGE_VERSION, RichEditorAssets.SCHEMA_VERSION, "1.0.0-fake")
    }

    override suspend fun load(args: RichEditorLoadArgs): RichEditorLoadResult {
        recordedCalls += "load"
        loadCalls += args
        loadHandler?.let { return it(args) }
        storedHTML = args.html
        storedRevision = args.revision
        return RichEditorLoadResult(args.revision, RichEditorLossReport.Empty)
    }

    override suspend fun activate(args: RichEditorActivateArgs): RichEditorActivateResult {
        recordedCalls += "activate"
        activateCalls += args
        activateHandler?.let { return it(args) }
        return RichEditorActivateResult(caretFound = args.caret != null)
    }

    override suspend fun freeze(): RichEditorFreezeResult {
        recordedCalls += "freeze"
        freezeHandler?.let { return it() }
        return RichEditorFreezeResult(storedRevision)
    }

    override suspend fun snapshot(args: RichEditorSnapshotArgs): RichEditorSnapshotResult {
        recordedCalls += "snapshot"
        snapshotHandler?.let { return it(args) }
        return RichEditorSnapshotResult(
            revision = storedRevision, html = storedHTML,
            caretOffset = if (args.caret) storedCaretOffset else null, words = storedWords,
        )
    }

    override suspend fun command(args: RichEditorCommandArgs): RichEditorCommandResult {
        recordedCalls += "command:${args.name}"
        commandCalls += args
        commandHandler?.let { return it(args) }
        return RichEditorCommandResult(applied = true)
    }

    override suspend fun lint(args: RichEditorLintArgs): RichEditorLintResult {
        recordedCalls += "lint"
        return RichEditorLintResult(RichEditorLossReport.Empty)
    }

    override suspend fun setTheme(theme: RichEditorTheme) {
        recordedCalls += "setTheme"
        setThemeCalls += theme
    }

    override suspend fun setAppearance(appearance: RichEditorAppearance) {
        recordedCalls += "setAppearance"
        setAppearanceCalls += appearance
    }

    override suspend fun setMirror(args: RichEditorMirrorArgs) {
        recordedCalls += "setMirror"
    }

    override suspend fun dispose() {
        recordedCalls += "dispose"
        disposeCount += 1
    }

    override suspend fun verifySwitch(args: RichEditorSwitchCheckArgs): RichEditorSwitchCheckResult {
        recordedCalls += "verifySwitch:${args.direction.wire}"
        verifySwitchCalls += args
        verifySwitchHandler?.let { return it(args) }
        return RichEditorSwitchCheckResult(ok = true, candidateHtml = args.html)
    }

    override fun focusWebView() { focusCount += 1 }
    override fun resetAfterTermination() { resetCount += 1 }

    fun emit(event: RichEditorEvent) { onEvent?.invoke(event) }
    fun simulateProcessDeath() { onProcessTerminated?.invoke() }
}

/** iOS `makeDraftRecoveryStore`: a temporary E1 store, its key and a session writer adapted to the session. */
class TestRecoveryStore(prefix: String, original: String, target: String) {
    val directory: Path = Files.createTempDirectory(prefix)
    val store = WritingTextRecovery(directory)
    val key: Path = store.fileURL("writer", target, "content")
    private val writer = WritingRecoveryWriter(store, store.sessionURL(key), original)

    val sessionWriter = object : DraftRecoveryWriter {
        override suspend fun write(text: String, sequence: Int): Boolean = writer.write(text, sequence)
        override suspend fun writeSwitchCheckMismatch(leavingText: String, candidateText: String) =
            writer.writeSwitchCheckMismatch(leavingText, candidateText)
    }

    fun copies(): List<WritingTextRecovery.Copy> = store.copies(key)

    fun delete() { directory.toFile().deleteRecursively() }
}
