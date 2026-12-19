package io.github.cidy02.kudos.writing

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.writing.WritingWordCount
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingRecoveryWriter
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.writing.rich.DraftFieldVariant
import io.github.cidy02.kudos.writing.rich.RichEditorBridgeTransport
import io.github.cidy02.kudos.writing.rich.RichEditorPrewarmableHost
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * One field session, confined to main. No auth, repository or network client.
 *
 * The checkpoint, revision and Rich Text hand-off logic is [draft] (a port of iOS `DraftSession`); this class keeps
 * the E1 recovery sheet, Preview and the API the writing screens and their tests already use.
 */
class WritingEditorSession(
    val editor: WritingNativeTextField,
    private val original: String,
    private val store: WritingTextRecovery,
    account: String,
    target: String,
    field: String,
    private val scope: CoroutineScope,
    clock: () -> Long,
    onCheckpoint: (String) -> Unit = {},
    // Test seams exercise the actual scheduling/count fencing without disk/thread timing.
    count: suspend (String) -> Int = { withContext(Dispatchers.Default) { WritingWordCount.count(it) } },
    write: (suspend (String, Int) -> Unit)? = null,
    /** Makes the Rich Text page host on first use (§9.3: the screen claims a pre-warmed one). Null: HTML only. */
    richTransportFactory: (() -> RichEditorBridgeTransport)? = null,
    isRichPreloadEnabled: Boolean = false,
) {
    val key = store.fileURL(account, target, field)
    val recoveryURL = store.sessionURL(key)
    private val writer = WritingRecoveryWriter(store, recoveryURL, original)
    private val save: suspend (String, Int) -> Unit = write ?: { value, sequence -> writer.write(value, sequence); Unit }
    private var previewGeneration = 0
    private var finished = false
    var error: String? by mutableStateOf(null)
    var recoveries: List<WritingTextRecovery.Copy> by mutableStateOf(emptyList())
        private set
    var selectedRecovery: WritingTextRecovery.Copy? by mutableStateOf(null)
        private set
    var recoveryFormChanged: Boolean by mutableStateOf(false)
        private set
    var isPreviewing by mutableStateOf(false)
        private set
    var previewState: WritingBufferPreview.State? by mutableStateOf(null)
        private set
    /** The Rich Text page host once the session has made it, for the screen to show. */
    var richTransport: RichEditorBridgeTransport? by mutableStateOf(null)
        private set

    val draft = DraftSession(
        initialText = original,
        fieldVariant = DraftFieldVariant.from(field),
        source = editor,
        scope = scope,
        clock = clock,
        recoveryWriter = object : DraftRecoveryWriter {
            override suspend fun write(text: String, sequence: Int): Boolean { save(text, sequence); return true }
            override suspend fun writeSwitchCheckMismatch(leavingText: String, candidateText: String) =
                writer.writeSwitchCheckMismatch(leavingText, candidateText)
        },
        makeRichTransport = richTransportFactory?.let { factory -> { factory().also { richTransport = it } } },
        isRichPreloadEnabled = isRichPreloadEnabled,
        onCheckpointText = onCheckpoint,
        count = count,
        errorText = { message(it) },
    )

    val scheduler = requireNotNull(draft.scheduler)
    val wordCount: Int? get() = draft.wordCount
    val checkpointText: String get() = draft.text
    val isRichMode: Boolean get() = draft.owner == DraftEditorMode.Rich

    internal val opening: Job

    init {
        draft.onRecoveryError = { error = it }
        opening = scope.launch {
            try {
                recoveries = store.copiesOnOpen(key, recoveryURL, original)
                selectRecovery(recoveries.firstOrNull())
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                this@WritingEditorSession.error = "The local recovery copy could not be read: ${message(error)}"
            }
        }
    }

    internal suspend fun awaitWrites() { draft.waitForPendingRecoveryWrites() }

    fun selectRecovery(copy: WritingTextRecovery.Copy?): Job {
        selectedRecovery = copy
        return scope.launch {
            val changed = copy != null && withContext(Dispatchers.Default) {
                copy.entry.originalDigest != WritingTextRecovery.digest(original)
            }
            if (selectedRecovery == copy) recoveryFormChanged = changed
        }
    }

    /** Restore is always in HTML mode, as one undoable edit, then an immediate checkpoint (D7, §8.5). */
    fun restore() {
        val copy = selectedRecovery ?: return
        draft.restoreRecoveryCopy(copy.entry.text)
        keepFormText()
    }

    fun keepFormText() { recoveries = emptyList(); selectedRecovery = null }

    fun deleteSelectedCopy(): Job? {
        val copy = selectedRecovery ?: return null
        return scope.launch {
            try {
                store.deleteCopy(copy)
                recoveries = recoveries.filter { it.url != copy.url }
                selectRecovery(recoveries.firstOrNull())
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                this@WritingEditorSession.error = message(error)
            }
        }
    }

    /** Preview renders the HTML buffer; it is off in Rich Text and during a hand-off, as on iOS. */
    fun togglePreview() {
        previewGeneration++
        if (isPreviewing) { isPreviewing = false; return }
        if (draft.state != DraftSessionState.SourceOwned) return
        editor.commitComposition()
        editor.endEditing()
        val value = editor.takeText()
        val generation = previewGeneration
        previewState = null
        isPreviewing = true
        scope.launch {
            val result = withContext(Dispatchers.Default) { WritingBufferPreview.state(value) }
            if (WritingBufferPreview.publishes(generation, previewGeneration, isPreviewing)) previewState = result
        }
    }

    /** Done in HTML mode: the instant synchronous checkpoint (E1). */
    fun done(): String {
        draft.commitSynchronouslyIfSource()
        editor.endEditing() // The keyboard leaves with the editor; it stayed up over the form.
        return checkpointText
    }

    /**
     * Done for either mode (iOS `closeEditor`): Rich Text commits its composition and snapshots the page first;
     * HTML takes the synchronous path.
     */
    suspend fun commitForDone(): String {
        if (draft.owner == DraftEditorMode.Rich) {
            val value = draft.commit()
            editor.endEditing()
            return value
        }
        return done()
    }

    /** Departure flushes before detaching, and queued writes outlive Compose disposal (iOS `teardownEditor`). */
    fun finish() {
        if (finished) return
        finished = true
        previewGeneration++
        val host = richTransport as? RichEditorPrewarmableHost
        if (draft.owner == DraftEditorMode.Rich) {
            scope.launch {
                draft.commit()
                draft.waitForPendingRecoveryWrites()
                draft.teardown()
                host?.teardown()
                scope.cancel()
            }
        } else {
            draft.commitSynchronouslyIfSource()
            draft.teardown()
            host?.teardown()
            scope.launch { draft.waitForPendingRecoveryWrites(); scope.cancel() }
        }
    }

    private fun message(error: Throwable): String = error.localizedMessage ?: "The operation could not be completed."
}
