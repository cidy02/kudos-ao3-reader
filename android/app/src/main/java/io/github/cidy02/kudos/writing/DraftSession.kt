package io.github.cidy02.kudos.writing

import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.writing.WritingWordCount
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingCheckpointPolicy
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingCheckpointScheduler
import io.github.cidy02.kudos.writing.rich.DraftFieldVariant
import io.github.cidy02.kudos.writing.rich.RichEditorActivateArgs
import io.github.cidy02.kudos.writing.rich.RichEditorAssets
import io.github.cidy02.kudos.writing.rich.RichEditorBridgeError
import io.github.cidy02.kudos.writing.rich.RichEditorBridgeTransport
import io.github.cidy02.kudos.writing.rich.RichEditorCommandArgs
import io.github.cidy02.kudos.writing.rich.RichEditorConfigureArgs
import io.github.cidy02.kudos.writing.rich.RichEditorEvent
import io.github.cidy02.kudos.writing.rich.RichEditorLoadArgs
import io.github.cidy02.kudos.writing.rich.RichEditorLossReport
import io.github.cidy02.kudos.writing.rich.RichEditorPasteEvent
import io.github.cidy02.kudos.writing.rich.RichEditorSnapshotArgs
import io.github.cidy02.kudos.writing.rich.RichEditorSnapshotResult
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckArgs
import io.github.cidy02.kudos.writing.rich.RichEditorSwitchCheckDirection
import io.github.cidy02.kudos.writing.rich.RichEditorTheme
import io.github.cidy02.kudos.writing.rich.RichEditorToolbarState
import java.nio.file.Path
import java.text.Normalizer
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Which view owns the editable text (docs/WRITING_EDITOR_ARCHITECTURE.md §1, D3). iOS `DraftEditorMode`. */
enum class DraftEditorMode(val title: String) { Source("HTML"), Rich("Rich Text") }

/** The hand-off state machine's states (§7.1). iOS `DraftSessionState`. */
enum class DraftSessionState { SourceOwned, HandingOffToRich, RichOwned, HandingOffToSource }

/** What `switchToRich()` / `switchToSource()` did. iOS `DraftHandoffOutcome`. */
sealed class DraftHandoffOutcome {
    object Switched : DraftHandoffOutcome()
    data class AwaitingLossConfirmation(val loss: RichEditorLossReport) : DraftHandoffOutcome()
    object SwitchCheckFailed : DraftHandoffOutcome()
    object Failed : DraftHandoffOutcome()
    object Aborted : DraftHandoffOutcome()
    object Unavailable : DraftHandoffOutcome()
    object Ignored : DraftHandoffOutcome()

    override fun toString(): String = this::class.simpleName ?: "DraftHandoffOutcome"
}

/** Shown when loading HTML into Rich Text would drop what AO3 removes (§6.9). iOS `DraftLossConfirmation`. */
data class DraftLossConfirmation(val loss: RichEditorLossReport) {
    val message: String get() = loss.droppedConfirmationMessage
}

/** One paste into Rich Text and what AO3's cleaning did to it, numbered so a report shows once per paste. */
data class DraftPasteReport(val sequence: Int, val event: RichEditorPasteEvent)

/**
 * The native HTML field as the session sees it, so the session is tested without a view. iOS `DraftSourceBridge`
 * (implemented by `WritingTextController`); here [WritingNativeTextField] implements it.
 */
interface DraftSourceBridge {
    val text: String
    /** While true the field accepts no edits (§7.3 step 1); the keyboard stays up. */
    var isFrozen: Boolean
    val caretOffsetUTF16: Int
    val canUndo: Boolean
    val canRedo: Boolean
    var onEdit: (() -> Unit)?

    fun commitComposition()
    fun setCaretOffsetUTF16(offset: Int)
    /** Replaces the text for a hand-off and clears the field's undo history (U2). */
    fun replaceForModeHandoff(value: String, caretOffset: Int?)
    /** Replaces the text as one undoable edit (Restore, §8.5). */
    fun restore(value: String)
    fun focus()
    fun undo()
    fun redo()
}

/** The session's recovery writes (§8): one per checkpoint, ordered by sequence, and the §7.11 mismatch pair. */
interface DraftRecoveryWriter {
    suspend fun write(text: String, sequence: Int): Boolean
    suspend fun writeSwitchCheckMismatch(leavingText: String, candidateText: String): Pair<Path, Path>
}

/**
 * The per-field native source of truth for the writing editor (§5.1, §7, §8): the HTML string of record, the
 * monotonic revision, the owner, the E1 checkpoint scheduler with its off-main recovery writes, and the
 * source ↔ rich hand-off state machine (R1, U1–U3, the two-failure rule, process-death fallback and the §7.11 switch
 * check). A port of iOS `DraftSession.swift`, `DraftSession+Handoff.swift` and `DraftSession+Checkpoints.swift`.
 *
 * Main-thread confined, like iOS's `@MainActor` class: every call is made on the main thread and [scope] dispatches
 * on it. Disk work runs in [recoveryWriter] (serial IO dispatcher) and word counts in [count].
 */
class DraftSession(
    initialText: String,
    val fieldVariant: DraftFieldVariant,
    val source: DraftSourceBridge,
    private val scope: CoroutineScope,
    /** Monotonic milliseconds; tests pass the test scheduler's virtual time. */
    private val clock: () -> Long,
    private val recoveryWriter: DraftRecoveryWriter? = null,
    policy: WritingCheckpointPolicy = WritingCheckpointPolicy(),
    richTransport: RichEditorBridgeTransport? = null,
    private val makeRichTransport: (() -> RichEditorBridgeTransport)? = null,
    var themeProvider: () -> RichEditorTheme = { DEFAULT_THEME },
    private val localeIdentifier: String = Locale.getDefault().toLanguageTag(),
    var isRichPreloadEnabled: Boolean = false,
    var onCheckpointText: ((String) -> Unit)? = null,
    var onRecoveryError: ((String) -> Unit)? = null,
    private val count: suspend (String) -> Int = { withContext(Dispatchers.Default) { WritingWordCount.count(it) } },
    private val errorText: (Throwable) -> String = { it.localizedMessage ?: "The operation could not be completed." },
) {
    // region Observable state

    /** Native authoritative text, updated at checkpoints and hand-offs (I2). */
    var text: String by mutableStateOf(initialText)
        internal set
    /** Text the form loaded when the editor opened (§5.1). */
    val baseText: String = initialText
    /** Monotonic edit counter; loading text into a mode does not increment it (§1). */
    var revision: Int = 0
        internal set
    var state: DraftSessionState by mutableStateOf(DraftSessionState.SourceOwned)
        internal set
    /** Word count as of open or the last checkpoint (counted off the main thread, §8.2). */
    var wordCount: Int? by mutableStateOf(null)
        internal set
    var toolbarState: RichEditorToolbarState by mutableStateOf(RichEditorToolbarState.Empty)
        internal set
    var failureCount: Int by mutableIntStateOf(0)
        internal set
    var isRichPermanentlyDisabled: Boolean by mutableStateOf(false)
        internal set
    var richCooldownUntil: Long? by mutableStateOf(null)
        internal set
    /** Non-null while the writer confirms or cancels §6.9 dropped items. */
    var pendingLossConfirmation: DraftLossConfirmation? by mutableStateOf(null)
        internal set
    /** Non-blocking changes from the last switch into Rich Text ("What changed", §6.9). */
    var lastSwitchChanges: RichEditorLossReport? by mutableStateOf(null)
        internal set
    /** Shown after 100 ms on a cold HTML → Rich Text `load` (§7.3 step 4). */
    var isShowingSwitchTransition: Boolean by mutableStateOf(false)
        internal set
    /** The recovery copies written on the last §7.11 switch-check mismatch (leaving, candidate). */
    var lastMismatchRecoveryPaths: Pair<Path, Path>? = null
        internal set
    /** The last paste into Rich Text (the paste report, §6.8, §6.9). */
    var lastPaste: DraftPasteReport? by mutableStateOf(null)
        internal set
    /** A switch failure, a switch-check mismatch or process death, for the writer. */
    var noticeMessage: String? by mutableStateOf(null)
    /** A recovery I/O failure, for the writer. */
    var errorMessage: String? by mutableStateOf(null)

    /** Bumped when a cooldown ends, so a screen reading [isRichAvailable] draws again (iOS has no such tick). */
    private var cooldownTick by mutableIntStateOf(0)

    /** The mode that owns the text (I1). */
    val owner: DraftEditorMode get() = when (state) {
        DraftSessionState.SourceOwned, DraftSessionState.HandingOffToRich -> DraftEditorMode.Source
        DraftSessionState.RichOwned, DraftSessionState.HandingOffToSource -> DraftEditorMode.Rich
    }

    val isHandingOff: Boolean get() =
        state == DraftSessionState.HandingOffToRich || state == DraftSessionState.HandingOffToSource

    /** The mode the Rich Text / HTML switch shows while idle or switching. */
    val displayedMode: DraftEditorMode get() = when (state) {
        DraftSessionState.SourceOwned, DraftSessionState.HandingOffToSource -> DraftEditorMode.Source
        DraftSessionState.RichOwned, DraftSessionState.HandingOffToRich -> DraftEditorMode.Rich
    }

    /** Whether Rich Text can be entered now: version mismatch, the two-failure rule and the 60 s cooldown. */
    val isRichAvailable: Boolean get() {
        @Suppress("UNUSED_VARIABLE") val observed = cooldownTick
        if (isRichPermanentlyDisabled) return false
        val cooldown = richCooldownUntil ?: return true
        return clock() >= cooldown
    }

    val canUndo: Boolean get() = when (state) {
        DraftSessionState.SourceOwned -> source.canUndo
        DraftSessionState.RichOwned -> toolbarState.canUndo
        else -> false
    }

    val canRedo: Boolean get() = when (state) {
        DraftSessionState.SourceOwned -> source.canRedo
        DraftSessionState.RichOwned -> toolbarState.canRedo
        else -> false
    }

    // endregion

    // region Bookkeeping (iOS @ObservationIgnored)

    internal var lastCheckpointedRevision = 0
    internal var lastCheckpointedText: String = initialText
    var scheduler: WritingCheckpointScheduler? = null
        private set
    var richTransport: RichEditorBridgeTransport? = richTransport
        private set
    var onToolbarStateSync: ((RichEditorToolbarState) -> Unit)? = null
    var onRichOwnershipChanged: ((Boolean) -> Unit)? = null

    private var isAppInForeground = true
    private var lastMemoryWarningAt: Long? = null
    private var latestPreloadRevision = -1
    private var isConfigured = false
    private var richEntryRevision = 0
    private var richSourceTextAtEntry = ""
    private var lastRichEditedRevision = 0
    var preloadedRichRevision: Int? = null
        private set
    private var preloadedRichLoss: RichEditorLossReport? = null
    private var pendingRichHandoff: PendingRichHandoff? = null
    private var handoffToken = 0
    private var countedCheckpoint = 0
    private var wordCountJob: Job? = null
    private var pendingRecoveryWrite: Pair<Int, Deferred<String>>? = null
    private var recoveryWriteSequence = 0

    private data class PendingRichHandoff(
        val token: Int,
        val caretOffset: Int,
        val revision: Int,
        val sourceText: String,
        val loss: RichEditorLossReport,
    )

    // endregion

    init {
        scheduler = WritingCheckpointScheduler(scope, clock, policy) { handleScheduledCheckpoint() }
        source.onEdit = { noteSourceEdit() }
        richTransport?.let(::attachTransportCallbacks)
        recountOffMain(initialText, 0)
    }

    // region Keystroke path (O(1), D8 / I3)

    /** Records an HTML-mode edit: O(1), never copies text, writes, counts or touches the bridge. */
    fun noteSourceEdit() {
        if (state != DraftSessionState.SourceOwned) return
        revision += 1
        preloadedRichRevision = null
        preloadedRichLoss = null
        scheduler?.noteEdit()
    }

    // endregion

    // region Undo, redo, formatting, theme (U1–U3, §7.2)

    /** Undo goes to the owner: the field's own undo in HTML, `prosemirror-history` in Rich Text (U1). */
    fun undo() {
        when (state) {
            DraftSessionState.SourceOwned -> source.undo()
            DraftSessionState.RichOwned -> sendRichCommand("undo")
            else -> Unit
        }
    }

    fun redo() {
        when (state) {
            DraftSessionState.SourceOwned -> source.redo()
            DraftSessionState.RichOwned -> sendRichCommand("redo")
            else -> Unit
        }
    }

    /** Sends a formatting command to the page while Rich Text owns the text. */
    fun applyRichCommand(command: RichEditorCommandArgs) {
        if (state != DraftSessionState.RichOwned) return
        sendRichCommand(command.name, command)
    }

    /** Pushes a new theme to the page once it is configured (§7.2 `setTheme`). */
    fun updateTheme(theme: RichEditorTheme) {
        themeProvider = { theme }
        val transport = richTransport
        if (!isConfigured || transport == null) return
        scope.launch {
            try {
                transport.setTheme(theme)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                logNonFatal("setTheme failed: ${error.message}")
            }
        }
    }

    // endregion

    // region Incoming events, process death, teardown (§7.2, §7.8)

    /** Handles the page's informational events (§7.2). */
    fun handleBridgeEvent(event: RichEditorEvent) {
        when (event) {
            is RichEditorEvent.Ready -> Unit
            is RichEditorEvent.Edited -> {
                if (state != DraftSessionState.RichOwned) return
                revision = maxOf(revision, event.revision)
                lastRichEditedRevision = maxOf(lastRichEditedRevision, event.revision)
                scheduler?.noteEdit()
            }
            is RichEditorEvent.ToolbarState -> {
                if (state != DraftSessionState.RichOwned) return
                toolbarState = event.state
                onToolbarStateSync?.invoke(event.state)
            }
            // E4 persists the journal; until then the event is accepted and dropped, as on iOS.
            is RichEditorEvent.Journal -> Unit
            // The WebView scrolls its own document on Android; the §7.10 mirror is not built here (one view on a phone).
            is RichEditorEvent.CaretRect, is RichEditorEvent.MirrorBlocks -> Unit
            is RichEditorEvent.Paste -> {
                if (state != DraftSessionState.RichOwned) return
                lastPaste = DraftPasteReport((lastPaste?.sequence ?: 0) + 1, event.event)
            }
            // Notes, TK markers and name chips are WRITE-6's.
            is RichEditorEvent.AnnotationTapped, is RichEditorEvent.TkTyped, is RichEditorEvent.WordAtCaret -> Unit
            is RichEditorEvent.Error -> runCatching { Log.e(TAG, "Rich editor JS error [${event.code}]: ${event.message}") }
        }
    }

    /** The WebView's renderer died (§7.8). */
    fun handleWebContentProcessTerminated() {
        isConfigured = false
        preloadedRichRevision = null
        preloadedRichLoss = null
        isShowingSwitchTransition = false

        when (state) {
            DraftSessionState.SourceOwned -> richTransport?.resetAfterTermination()

            DraftSessionState.HandingOffToRich -> {
                // §7.8: the process died during the hand-off. Abort; the source was only frozen.
                handoffToken += 1
                pendingRichHandoff = null
                pendingLossConfirmation = null
                source.isFrozen = false
                state = DraftSessionState.SourceOwned
                richTransport?.resetAfterTermination()
                noticeMessage = RICH_OPEN_FAILED_MESSAGE
            }

            DraftSessionState.RichOwned, DraftSessionState.HandingOffToSource -> {
                // §7.8: HTML takes ownership with the last checkpoint; Rich Text is off for 60 s.
                handoffToken += 1
                pendingRichHandoff = null
                pendingLossConfirmation = null
                val hadUncheckpointedEdits = lastRichEditedRevision > lastCheckpointedRevision
                if (!canonicallyEqual(source.text, lastCheckpointedText)) {
                    source.replaceForModeHandoff(lastCheckpointedText, null)
                }
                text = lastCheckpointedText
                source.isFrozen = false
                source.focus()
                state = DraftSessionState.SourceOwned
                toolbarState = RichEditorToolbarState.Empty
                notifyRichOwnership(false)
                startCooldown()
                richTransport?.resetAfterTermination()
                noticeMessage = if (hadUncheckpointedEdits) PROCESS_DEATH_LOSS_WARNING else PROCESS_DEATH_CLEAN_FALLBACK_MESSAGE
            }
        }
    }

    /** Stops timers and breaks callbacks when the editor screen leaves. */
    fun teardown() {
        handoffToken += 1
        scheduler?.cancel()
        scheduler = null
        wordCountJob?.cancel()
        wordCountJob = null
        pendingRichHandoff = null
        pendingLossConfirmation = null
        isShowingSwitchTransition = false
        source.isFrozen = false
        source.onEdit = null
        richTransport?.onEvent = null
        richTransport?.onProcessTerminated = null
        onCheckpointText = null
        onRecoveryError = null
        onToolbarStateSync = null
        onRichOwnershipChanged = null
    }

    private fun notifyRichOwnership(ownsRich: Boolean) {
        onRichOwnershipChanged?.invoke(ownsRich)
    }

    private fun attachTransportCallbacks(transport: RichEditorBridgeTransport) {
        transport.onEvent = { handleBridgeEvent(it) }
        transport.onProcessTerminated = { handleWebContentProcessTerminated() }
    }

    private fun startCooldown() {
        val until = clock() + PROCESS_DEATH_COOLDOWN_MILLIS
        richCooldownUntil = until
        scope.launch {
            delay(PROCESS_DEATH_COOLDOWN_MILLIS)
            cooldownTick += 1
        }
    }

    // endregion

    // region Hand-off (§7.3, §7.4, §6.9, §7.8, §7.11)

    /** Hands the text from HTML to Rich Text (§7.3). */
    suspend fun switchToRich(): DraftHandoffOutcome {
        if (state != DraftSessionState.SourceOwned) return DraftHandoffOutcome.Ignored
        richCooldownUntil?.let { if (clock() >= it) richCooldownUntil = null }
        if (!isRichAvailable) return DraftHandoffOutcome.Unavailable
        val transport = resolveTransport() ?: return DraftHandoffOutcome.Unavailable

        handoffToken += 1
        val token = handoffToken
        state = DraftSessionState.HandingOffToRich
        noticeMessage = null

        // Step 1: freeze the source without dropping focus; commit the IME composition.
        source.isFrozen = true
        source.commitComposition()

        // Step 2 (I4): snapshot and checkpoint before the new owner accepts input.
        val sourceText = source.text
        val caretOffset = source.caretOffsetUTF16
        val currentRevision = revision
        val sequence = scheduler?.consumeSequenceForManualCheckpoint() ?: 0
        checkpointSourceIfNeeded(sourceText, currentRevision, sequence)

        if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return DraftHandoffOutcome.Aborted

        // `configure` must have succeeded with matching versions (§7.2).
        if (!isConfigured) {
            val configured = configureTransport(transport, token)
            if (configured != DraftHandoffOutcome.Switched) return configured
        }

        // Steps 3–4: the warm preload, or a cold `load` and the §7.11 check.
        val cachedLoss = preloadedRichLoss
        val loss: RichEditorLossReport = if (preloadedRichRevision == currentRevision && cachedLoss != null) {
            cachedLoss
        } else {
            when (val cold = loadAndVerifyColdRich(transport, sourceText, currentRevision, token)) {
                is ColdLoad.Success -> cold.loss
                is ColdLoad.Failure -> return cold.outcome
            }
        }

        if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return DraftHandoffOutcome.Aborted

        // Step 5 (§6.9): dropped items are confirmed before activating.
        if (loss.hasDropped) {
            pendingRichHandoff = PendingRichHandoff(token, caretOffset, currentRevision, sourceText, loss)
            pendingLossConfirmation = DraftLossConfirmation(loss)
            return DraftHandoffOutcome.AwaitingLossConfirmation(loss)
        }

        return completeSwitchToRich(transport, caretOffset, currentRevision, sourceText, loss, token)
    }

    /** The writer confirmed the §6.9 report: activate Rich Text and hand it the text. */
    suspend fun confirmLossAndCompleteSwitchToRich(): DraftHandoffOutcome {
        val pending = pendingRichHandoff
        val transport = richTransport
        if (pending == null || state != DraftSessionState.HandingOffToRich || pending.token != handoffToken || transport == null) {
            return DraftHandoffOutcome.Ignored
        }
        pendingRichHandoff = null
        pendingLossConfirmation = null
        return completeSwitchToRich(transport, pending.caretOffset, pending.revision, pending.sourceText, pending.loss, pending.token)
    }

    /** The writer cancelled the §6.9 report: HTML is unfrozen and nothing changes. Not a failure. */
    fun cancelPendingRichSwitch() {
        if (state != DraftSessionState.HandingOffToRich || pendingRichHandoff == null) return
        pendingRichHandoff = null
        pendingLossConfirmation = null
        isShowingSwitchTransition = false
        source.isFrozen = false
        state = DraftSessionState.SourceOwned
    }

    /**
     * Hands the text from Rich Text back to HTML (§7.4). [overrideCaretOffset] places the HTML caret where the writer
     * tapped (the §7.10 mirror).
     */
    suspend fun switchToSource(overrideCaretOffset: Int? = null): DraftHandoffOutcome {
        val transport = richTransport
        if (state != DraftSessionState.RichOwned || transport == null) return DraftHandoffOutcome.Ignored

        handoffToken += 1
        val token = handoffToken
        state = DraftSessionState.HandingOffToSource
        noticeMessage = null

        // Step 1: freeze the page (blur, read-only, wait for the composition to end).
        try {
            val frozen = transport.freeze()
            if (handoffToken != token || state != DraftSessionState.HandingOffToSource) return DraftHandoffOutcome.Aborted
            revision = maxOf(revision, frozen.revision)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return abortSwitchToSource(transport, token, error)
        }

        // Step 2: the snapshot with its caret.
        val snapshot: RichEditorSnapshotResult
        try {
            snapshot = transport.snapshot(RichEditorSnapshotArgs(caret = true))
            if (handoffToken != token || state != DraftSessionState.HandingOffToSource) return DraftHandoffOutcome.Aborted
            revision = maxOf(revision, snapshot.revision)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return abortSwitchToSource(transport, token, error)
        }

        // Step 3 (R1, I9): no edit in Rich Text puts the source bytes back untouched.
        val wasEditedInRich = snapshot.revision != richEntryRevision || lastRichEditedRevision != richEntryRevision
        if (!wasEditedInRich) return restoreUneditedSourceAfterRich(snapshot, overrideCaretOffset)

        // §7.11 before an edited Rich Text output commits.
        verifyEditedRichSwitch(transport, snapshot, token)?.let { return it }

        // Step 4 (I4, U2): checkpoint, replace the field's text and clear its undo history.
        val sequence = scheduler?.consumeSequenceForManualCheckpoint() ?: 0
        commitCheckpointPayload(snapshot.html, snapshot.revision, sequence, snapshot.words)
        source.replaceForModeHandoff(snapshot.html, overrideCaretOffset ?: snapshot.caretOffset)

        // Step 5 (W5): unfreeze and focus the field; the page stays loaded as the warm preload.
        source.isFrozen = false
        source.focus()
        state = DraftSessionState.SourceOwned
        notifyRichOwnership(false)
        preloadedRichRevision = snapshot.revision
        preloadedRichLoss = RichEditorLossReport.Empty
        lastSwitchChanges = null
        return DraftHandoffOutcome.Switched
    }

    private fun resolveTransport(): RichEditorBridgeTransport? {
        richTransport?.let { return it }
        val created = makeRichTransport?.invoke() ?: return null
        richTransport = created
        attachTransportCallbacks(created)
        return created
    }

    private fun sendRichCommand(name: String, command: RichEditorCommandArgs = RichEditorCommandArgs(name)) {
        val transport = richTransport ?: return
        scope.launch {
            try {
                transport.command(command)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                logNonFatal("Rich command '$name' failed: ${error.message}")
            }
        }
    }

    private fun restoreUneditedSourceAfterRich(snapshot: RichEditorSnapshotResult, overrideCaretOffset: Int?): DraftHandoffOutcome {
        (overrideCaretOffset ?: snapshot.caretOffset)?.let { source.setCaretOffsetUTF16(it) }
        text = richSourceTextAtEntry
        source.isFrozen = false
        source.focus()
        state = DraftSessionState.SourceOwned
        notifyRichOwnership(false)
        preloadedRichRevision = snapshot.revision
        preloadedRichLoss = preloadedRichLoss ?: RichEditorLossReport.Empty
        return DraftHandoffOutcome.Switched
    }

    private suspend fun verifyEditedRichSwitch(
        transport: RichEditorBridgeTransport,
        snapshot: RichEditorSnapshotResult,
        token: Int,
    ): DraftHandoffOutcome? {
        try {
            val check = transport.verifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.RichToSource, snapshot.html))
            if (handoffToken != token || state != DraftSessionState.HandingOffToSource) return DraftHandoffOutcome.Aborted
            if (!check.ok) {
                handleSwitchCheckMismatch(DraftEditorMode.Rich, snapshot.html, check.candidateHtml, check.reason)
                runCatchingNonCancel { transport.activate(RichEditorActivateArgs(caret = null, focus = true)) }
                if (handoffToken != token) return DraftHandoffOutcome.Aborted
                transport.focusWebView()
                state = DraftSessionState.RichOwned
                return DraftHandoffOutcome.SwitchCheckFailed
            }
            return null
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return abortSwitchToSource(transport, token, error)
        }
    }

    private suspend fun configureTransport(transport: RichEditorBridgeTransport, token: Int): DraftHandoffOutcome {
        val args = RichEditorConfigureArgs(variant = fieldVariant, theme = themeProvider(), locale = localeIdentifier)
        try {
            val reply = transport.configure(args)
            if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return DraftHandoffOutcome.Aborted
            if (reply.bridgeVersion != RichEditorAssets.BRIDGE_VERSION || reply.schemaVersion != RichEditorAssets.SCHEMA_VERSION) {
                source.isFrozen = false
                state = DraftSessionState.SourceOwned
                failureCount += 1
                isRichPermanentlyDisabled = true
                noticeMessage = RICH_OPEN_FAILED_MESSAGE
                runCatching { Log.e(TAG, "Rich editor version mismatch: bridge=${reply.bridgeVersion} schema=${reply.schemaVersion}") }
                return DraftHandoffOutcome.Failed
            }
            isConfigured = true
            return DraftHandoffOutcome.Switched
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return failSwitchToRich(token, error)
        }
    }

    private sealed class ColdLoad {
        data class Success(val loss: RichEditorLossReport) : ColdLoad()
        data class Failure(val outcome: DraftHandoffOutcome) : ColdLoad()
    }

    private suspend fun loadAndVerifyColdRich(
        transport: RichEditorBridgeTransport,
        sourceText: String,
        currentRevision: Int,
        token: Int,
    ): ColdLoad {
        val transition = scope.launch {
            delay(SWITCH_TRANSITION_DELAY_MILLIS)
            if (handoffToken == token && state == DraftSessionState.HandingOffToRich) isShowingSwitchTransition = true
        }
        try {
            val loaded = try {
                transport.load(RichEditorLoadArgs(sourceText, currentRevision)).also {
                    if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return ColdLoad.Failure(DraftHandoffOutcome.Aborted)
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                return ColdLoad.Failure(failSwitchToRich(token, error))
            }

            // §7.11 before the drops are confirmed or ownership moves.
            try {
                val check = transport.verifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.SourceToRich, sourceText))
                if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return ColdLoad.Failure(DraftHandoffOutcome.Aborted)
                if (!check.ok) {
                    preloadedRichRevision = null
                    preloadedRichLoss = null
                    source.isFrozen = false
                    state = DraftSessionState.SourceOwned
                    handleSwitchCheckMismatch(DraftEditorMode.Source, sourceText, check.candidateHtml, check.reason)
                    return ColdLoad.Failure(DraftHandoffOutcome.SwitchCheckFailed)
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                return ColdLoad.Failure(failSwitchToRich(token, error))
            }

            preloadedRichRevision = loaded.revision
            preloadedRichLoss = loaded.loss
            return ColdLoad.Success(loaded.loss)
        } finally {
            transition.cancel()
            isShowingSwitchTransition = false
        }
    }

    private suspend fun completeSwitchToRich(
        transport: RichEditorBridgeTransport,
        caretOffset: Int,
        currentRevision: Int,
        sourceText: String,
        loss: RichEditorLossReport,
        token: Int,
    ): DraftHandoffOutcome {
        try {
            transport.activate(RichEditorActivateArgs(caret = caretOffset, focus = true))
            if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return DraftHandoffOutcome.Aborted
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return failSwitchToRich(token, error)
        }

        transport.focusWebView()
        richEntryRevision = currentRevision
        richSourceTextAtEntry = sourceText
        lastRichEditedRevision = currentRevision
        preloadedRichRevision = currentRevision
        preloadedRichLoss = loss
        lastSwitchChanges = if (loss.hasNonBlockingChanges) loss else null
        toolbarState = RichEditorToolbarState.Empty
        state = DraftSessionState.RichOwned
        notifyRichOwnership(true)
        return DraftHandoffOutcome.Switched
    }

    private fun failSwitchToRich(token: Int, error: Throwable): DraftHandoffOutcome {
        if (handoffToken != token || state != DraftSessionState.HandingOffToRich) return DraftHandoffOutcome.Aborted
        if (error == RichEditorBridgeError.ProcessTerminated) {
            handleWebContentProcessTerminated()
            return DraftHandoffOutcome.Aborted
        }
        source.isFrozen = false
        state = DraftSessionState.SourceOwned
        recordFailure(RICH_OPEN_FAILED_MESSAGE)
        return DraftHandoffOutcome.Failed
    }

    private suspend fun abortSwitchToSource(
        transport: RichEditorBridgeTransport,
        token: Int,
        error: Throwable,
    ): DraftHandoffOutcome {
        if (handoffToken != token || state != DraftSessionState.HandingOffToSource) return DraftHandoffOutcome.Aborted
        if (error == RichEditorBridgeError.ProcessTerminated) {
            handleWebContentProcessTerminated()
            return DraftHandoffOutcome.Aborted
        }
        logNonFatal("Switch Rich → HTML failed: ${error.message}")
        runCatchingNonCancel { transport.activate(RichEditorActivateArgs(caret = null, focus = true)) }
        if (handoffToken != token) return DraftHandoffOutcome.Aborted
        transport.focusWebView()
        state = DraftSessionState.RichOwned
        recordFailure(SWITCH_CHECK_STAYED_IN_RICH_MESSAGE)
        return DraftHandoffOutcome.Failed
    }

    private suspend fun handleSwitchCheckMismatch(
        leavingMode: DraftEditorMode,
        leavingText: String,
        candidateText: String,
        reason: String?,
    ) {
        recoveryWriter?.let { writer ->
            try {
                lastMismatchRecoveryPaths = writer.writeSwitchCheckMismatch(leavingText, candidateText)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                val message = "Local recovery could not be saved: ${errorText(error)}"
                errorMessage = message
                onRecoveryError?.invoke(message)
            }
        }
        recordFailure(if (leavingMode == DraftEditorMode.Rich) SWITCH_CHECK_STAYED_IN_RICH_MESSAGE else SWITCH_CHECK_STAYED_IN_HTML_MESSAGE)
        runCatching {
            Log.e(TAG, "Switch check mismatch leaving ${leavingMode.name} (leavingChars=${leavingText.length}, " +
                "candidateChars=${candidateText.length}, reason=${reason ?: "none"})")
        }
    }

    private fun recordFailure(message: String) {
        failureCount += 1
        if (failureCount >= MAX_FAILURES_BEFORE_DISABLE) isRichPermanentlyDisabled = true
        noticeMessage = message
    }

    // endregion

    // region Checkpoints, recovery, lifecycle (§8)

    /** The explicit commit for Save, Post and Done (§8.7): commits the composition first. */
    suspend fun commit(): String = checkpointNow(commitComposition = true)

    /** Reserves the explicit checkpoint before a later lifecycle flush can queue its own. */
    fun enqueueCommit(): Deferred<String> = enqueueCheckpoint(commitComposition = true)

    /** Synchronous commit while HTML owns the text (E1's instant Done path). */
    fun commitSynchronouslyIfSource() {
        if (state != DraftSessionState.SourceOwned) return
        source.commitComposition()
        scheduler?.fireNow()
    }

    /** An immediate checkpoint for the current owner. */
    suspend fun checkpointNow(commitComposition: Boolean): String = enqueueCheckpoint(commitComposition).await()

    private fun enqueueCheckpoint(commitComposition: Boolean): Deferred<String> = when (state) {
        DraftSessionState.SourceOwned -> {
            if (commitComposition) source.commitComposition()
            val sequence = scheduler?.consumeSequenceForManualCheckpoint() ?: 0
            publishSourceCheckpoint(sequence)
            val body = text
            val write = pendingRecoveryWrite?.second
            if (write == null) CompletableDeferred(body) else scope.async { write.await(); body }
        }
        DraftSessionState.RichOwned -> {
            val sequence = scheduler?.consumeSequenceForManualCheckpoint() ?: 0
            enqueueRichCheckpoint(commitComposition, sequence)
        }
        else -> CompletableDeferred(text)
    }

    /** Waits for every queued recovery write. */
    suspend fun waitForPendingRecoveryWrites() {
        while (true) {
            val pending = pendingRecoveryWrite ?: return
            pending.second.await()
            if (pendingRecoveryWrite?.first == pending.first) pendingRecoveryWrite = null
        }
    }

    /** The app is in the foreground again (§9.3 W2). */
    fun handleSceneActive() {
        isAppInForeground = true
    }

    /** Pause or stop (§8.1, §9.3 W4): checkpoint without committing the composition, and drop an idle preload. */
    fun handleSceneInactiveOrBackground() {
        isAppInForeground = false
        scheduler?.fireNow()
        disposeIdlePreloadIfNeeded()
    }

    /**
     * iOS `checkpointForInactiveSave` (the chapter editor's flush as the app leaves the foreground): checkpoints
     * without committing the composition; in Rich Text the queued snapshot is the body, otherwise the text once any
     * write in flight has finished.
     */
    fun checkpointForInactiveSave(): Deferred<String> {
        handleSceneInactiveOrBackground()
        val checkpoint = pendingRecoveryWrite?.second
        if (state == DraftSessionState.RichOwned && scheduler != null && checkpoint != null) return checkpoint
        return bodyAfterPendingCheckpoint()
    }

    /** iOS `bodyAfterPendingCheckpoint`: the text once the checkpoint in flight (if any) has finished. */
    fun bodyAfterPendingCheckpoint(): Deferred<String> {
        val checkpoint = pendingRecoveryWrite?.second ?: return CompletableDeferred(text)
        return scope.async {
            runCatchingNonCancel { checkpoint.await() }
            text
        }
    }

    /** A memory warning (§8.1, W4): checkpoint without committing, start the 60 s preload cooldown, drop the preload. */
    fun handleMemoryWarning() {
        lastMemoryWarningAt = clock()
        scheduler?.fireNow()
        disposeIdlePreloadIfNeeded()
    }

    private fun disposeIdlePreloadIfNeeded() {
        val transport = richTransport
        if (state == DraftSessionState.SourceOwned && preloadedRichRevision != null && transport != null) {
            preloadedRichRevision = null
            preloadedRichLoss = null
            scope.launch { runCatchingNonCancel { transport.dispose() } }
        }
    }

    /** Restores a recovery copy in HTML mode as one undoable edit, then checkpoints at once (D7, §8.5). */
    fun restoreRecoveryCopy(recoveredText: String) {
        if (state != DraftSessionState.SourceOwned) {
            handoffToken += 1
            pendingRichHandoff = null
            pendingLossConfirmation = null
            isShowingSwitchTransition = false
            source.isFrozen = false
            state = DraftSessionState.SourceOwned
        }
        preloadedRichRevision = null
        preloadedRichLoss = null
        source.restore(recoveredText)
        scheduler?.fireNow()
    }

    private fun handleScheduledCheckpoint() {
        val sequence = scheduler?.checkpointCount ?: 0
        when (state) {
            DraftSessionState.SourceOwned -> publishSourceCheckpoint(sequence)?.let {
                scheduleBackgroundPreloadIfEligible(it, revision)
            }
            DraftSessionState.RichOwned -> enqueueRichCheckpoint(commitComposition = false, sequence = sequence)
            else -> Unit
        }
    }

    /** One string copy and one comparison on the main thread; the write and the count go elsewhere (§8.2, B3). */
    private fun publishSourceCheckpoint(sequence: Int): String? {
        if (revision == lastCheckpointedRevision) return null
        val value = source.text
        lastCheckpointedRevision = revision
        text = value
        if (canonicallyEqual(value, lastCheckpointedText)) return null
        lastCheckpointedText = value
        onCheckpointText?.invoke(value)
        queueRecoveryWrite(value, sequence)
        recountOffMain(value, sequence)
        return value
    }

    /** Orders idle snapshots behind explicit checkpoints, including the one at teardown. */
    private fun enqueueRichCheckpoint(commitComposition: Boolean, sequence: Int): Deferred<String> {
        recoveryWriteSequence += 1
        val id = recoveryWriteSequence
        val previous = pendingRecoveryWrite?.second
        val task = scope.async {
            previous?.await()
            checkpointRich(commitComposition, sequence)
            text
        }
        pendingRecoveryWrite = id to task
        return task
    }

    private suspend fun checkpointSourceIfNeeded(value: String, currentRevision: Int, sequence: Int) {
        if (currentRevision == lastCheckpointedRevision) return
        lastCheckpointedRevision = currentRevision
        if (canonicallyEqual(value, lastCheckpointedText)) return
        commitCheckpointPayload(value, currentRevision, sequence, knownWordCount = null)
    }

    private suspend fun commitCheckpointPayload(value: String, currentRevision: Int, sequence: Int, knownWordCount: Int?) {
        lastCheckpointedRevision = maxOf(lastCheckpointedRevision, currentRevision)
        lastCheckpointedText = value
        text = value
        onCheckpointText?.invoke(value)
        if (knownWordCount != null) {
            countedCheckpoint = sequence
            wordCountJob?.cancel()
            wordCount = knownWordCount
        } else {
            recountOffMain(value, sequence)
        }
        writeRecoveryAndWait(value, sequence)
    }

    private fun recountOffMain(value: String, checkpoint: Int) {
        countedCheckpoint = checkpoint
        wordCountJob?.cancel()
        wordCountJob = scope.launch {
            val counted = count(value)
            if (countedCheckpoint == checkpoint) wordCount = counted
        }
    }

    /** §9.3 W2–W3: preload the checkpointed HTML into the hidden page; a newer revision supersedes an older one. */
    private fun scheduleBackgroundPreloadIfEligible(html: String, targetRevision: Int) {
        if (state != DraftSessionState.SourceOwned) return
        if (!shouldPreload(
                isRichEnabled = isRichPreloadEnabled,
                isRichAvailable = isRichAvailable,
                isInForeground = isAppInForeground,
                now = clock(),
                lastMemoryWarningAt = lastMemoryWarningAt,
                revision = targetRevision,
                lastPreloadedRevision = preloadedRichRevision,
                characterCount = html.length,
                maxCharacters = fieldVariant.maxCharacters,
            )
        ) return
        val transport = resolveTransport() ?: return
        latestPreloadRevision = targetRevision
        scope.launch {
            try {
                if (!isConfigured) {
                    val reply = transport.configure(RichEditorConfigureArgs(fieldVariant, themeProvider(), localeIdentifier))
                    if (reply.bridgeVersion != RichEditorAssets.BRIDGE_VERSION || reply.schemaVersion != RichEditorAssets.SCHEMA_VERSION) return@launch
                    isConfigured = true
                }
                val result = transport.load(RichEditorLoadArgs(html, targetRevision))
                // W3: a superseded result, or one after a switch, is discarded.
                if (state != DraftSessionState.SourceOwned || latestPreloadRevision != targetRevision ||
                    revision != targetRevision || result.revision != targetRevision
                ) return@launch
                // §7.11 for the warm path, off the switch path; a preload that fails it isn't kept warm.
                val check = transport.verifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.SourceToRich, html))
                if (!check.ok || state != DraftSessionState.SourceOwned || latestPreloadRevision != targetRevision ||
                    revision != targetRevision
                ) return@launch
                preloadedRichRevision = result.revision
                preloadedRichLoss = result.loss
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                logNonFatal("Background preload skipped: ${error.message}")
            }
        }
    }

    private suspend fun checkpointRich(commitComposition: Boolean, sequence: Int) {
        val transport = richTransport
        if (state != DraftSessionState.RichOwned || transport == null) return
        if (!commitComposition && revision == lastCheckpointedRevision) return
        try {
            if (commitComposition) {
                val frozen = transport.freeze()
                revision = maxOf(revision, frozen.revision)
            }
            val snap = transport.snapshot(RichEditorSnapshotArgs(caret = false))
            if (commitComposition && state == DraftSessionState.RichOwned) {
                runCatchingNonCancel { transport.activate(RichEditorActivateArgs(caret = null, focus = false)) }
            }
            if (state != DraftSessionState.RichOwned) return
            revision = maxOf(revision, snap.revision)
            if (snap.html == lastCheckpointedText) {
                lastCheckpointedRevision = maxOf(lastCheckpointedRevision, snap.revision)
                return
            }
            commitCheckpointPayload(snap.html, snap.revision, sequence, snap.words)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (commitComposition && state == DraftSessionState.RichOwned) {
                runCatchingNonCancel { transport.activate(RichEditorActivateArgs(caret = null, focus = false)) }
            }
            logNonFatal("Rich checkpoint failed: ${error.message}")
        }
    }

    private fun queueRecoveryWrite(value: String, sequence: Int) {
        if (recoveryWriter == null) return
        recoveryWriteSequence += 1
        val id = recoveryWriteSequence
        val previous = pendingRecoveryWrite?.second
        val task = scope.async {
            previous?.await()
            writeRecoveryAndWait(value, sequence)
            value
        }
        pendingRecoveryWrite = id to task
    }

    private suspend fun writeRecoveryAndWait(value: String, sequence: Int) {
        val writer = recoveryWriter ?: return
        try {
            writer.write(value, sequence)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            val message = "Local recovery could not be saved: ${errorText(error)}"
            errorMessage = message
            onRecoveryError?.invoke(message)
        }
    }

    private fun logNonFatal(message: String) {
        runCatching { Log.i(TAG, message) }
    }

    // endregion

    companion object {
        private const val TAG = "KudosWriting"

        const val MAX_FAILURES_BEFORE_DISABLE = 2
        const val PROCESS_DEATH_COOLDOWN_MILLIS = 60_000L
        const val SWITCH_TRANSITION_DELAY_MILLIS = 100L

        const val RICH_OPEN_FAILED_MESSAGE = "Rich Text couldn't open this text"
        const val PROCESS_DEATH_LOSS_WARNING = "The last few seconds in Rich Text couldn't be recovered"
        const val PROCESS_DEATH_CLEAN_FALLBACK_MESSAGE = "Rich Text closed unexpectedly. Switched to HTML mode."
        const val SWITCH_CHECK_STAYED_IN_RICH_MESSAGE =
            "Kudos couldn't switch views without changing your text, so it stayed in Rich Text."
        const val SWITCH_CHECK_STAYED_IN_HTML_MESSAGE =
            "Kudos couldn't switch views without changing your text, so it stayed in HTML."

        /** iOS's default `themeProvider` (the light theme's colours). */
        val DEFAULT_THEME = RichEditorTheme(
            background = "#FFFFFF", text = "#1E1E1E", accent = "#821019", link = "#0B66C2",
            fontFamily = RichEditorTheme.DEFAULT_FONT_FAMILY, fontSizePx = 15.5, lineHeight = RichEditorTheme.DEFAULT_LINE_HEIGHT,
        )

        /** The pure W2 preload gate (§9.3): preload only when every condition holds. Times in milliseconds. */
        fun shouldPreload(
            isRichEnabled: Boolean,
            isRichAvailable: Boolean,
            isInForeground: Boolean,
            now: Long,
            lastMemoryWarningAt: Long?,
            revision: Int,
            lastPreloadedRevision: Int?,
            characterCount: Int,
            maxCharacters: Int,
        ): Boolean {
            if (!isRichEnabled || !isRichAvailable || !isInForeground) return false
            if (lastMemoryWarningAt != null && now < lastMemoryWarningAt + PROCESS_DEATH_COOLDOWN_MILLIS) return false
            if (lastPreloadedRevision == revision) return false
            return characterCount <= maxCharacters
        }

        /** Swift's `String ==` is canonical equivalence; NFC on both sides is the same test. */
        internal fun canonicallyEqual(a: String, b: String): Boolean =
            a == b || Normalizer.normalize(a, Normalizer.Form.NFC) == Normalizer.normalize(b, Normalizer.Form.NFC)
    }
}

/** Runs a page call whose failure the session ignores (iOS `_ = try? await`), never swallowing cancellation. */
private suspend inline fun runCatchingNonCancel(block: () -> Unit) {
    try {
        block()
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        // Ignored, as iOS's `try?` does.
    }
}
