package io.github.cidy02.kudos.writing.editor

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.writing.DraftEditorMode
import io.github.cidy02.kudos.writing.DraftSession
import io.github.cidy02.kudos.writing.store.WritingChapterSaveKind
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.uuidString
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The chapter's editable fields as the screen opened with them (iOS `ChapterEditorScreen.InitialSnapshot`). */
data class ChapterEditorFields(
    val title: String = "",
    val summary: String = "",
    val notesBefore: String = "",
    val notesAfter: String = "",
    val content: String = "",
)

/**
 * The state and actions of iOS `ChapterEditorScreen` and `ChapterEditorScreen+Actions.swift` for a manuscript on this
 * device, kept out of the composables so tests can drive them. One controller per chapter: the host makes a new one
 * when the chapter changes, as iOS's `.id(chapterID)` makes a new screen.
 *
 * Main-confined. [scope] runs the debounced save and the save before leaving; the [bridge] queues the writes.
 */
class ChapterEditorController(
    val workTitle: String,
    private val chapterNumber: Int?,
    initial: ChapterEditorFields,
    /** The recovery copy's key, e.g. `local:<WORK>:chapter:<CHAPTER>`. */
    val recoveryTarget: String,
    val localDocumentTarget: ChapterEditorDocumentTarget.Local,
    val bridge: ChapterEditorDocumentBridge,
    private val scope: CoroutineScope,
    private val onSwitchLocalChapter: ((UUID) -> Unit)? = null,
    private val onNewLocalChapter: (() -> Unit)? = null,
    private val onDeleteLocalChapter: (() -> Unit)? = null,
    /** The daily goal (Studio's setting, WRITE-7); iOS's default when nothing is stored. The host keeps it current. */
    dailyGoal: Int? = EditorWritingGoal.DEFAULT_GOAL,
    /** iOS `writingDayLogHost`: a positive word change to add to today's day log. */
    private val onDayLogDelta: (Int) -> Unit = {},
    /** iOS `scenePhase == .active`: no debounced save starts while the app is in the background. */
    private val isActive: () -> Boolean = { true },
    private val copyToClipboard: (String) -> Unit = {},
    private val dismiss: () -> Unit = {},
) {
    /** iOS `InitialSnapshot`: what "unposted changes" compares with. */
    var initialSnapshot: ChapterEditorFields = initial
        private set

    var chapterTitle: String by mutableStateOf(initial.title)
        private set
    var summary: String by mutableStateOf(initial.summary)
        private set
    var notesBefore: String by mutableStateOf(initial.notesBefore)
        private set
    var notesAfter: String by mutableStateOf(initial.notesAfter)
        private set
    /** The chapter text as last checkpointed by the session (iOS's `content` binding). */
    var content: String by mutableStateOf(initial.content)
        private set

    /** The field's session once the editor surface has made it. */
    var session: DraftSession? by mutableStateOf(null)
    var initialWordCount: Int? by mutableStateOf(null)
        private set
    var fallbackWordCount: Int? by mutableStateOf(null)
        private set
    var transientStatusMessage: String? by mutableStateOf(null)
        private set
    var notesSheetTab: ChapterEditorNotesTab? by mutableStateOf(null)
    var showingDeleteConfirmation: Boolean by mutableStateOf(false)
    var isClosing: Boolean by mutableStateOf(false)
        private set
    var isSavingToLeave: Boolean by mutableStateOf(false)
        private set
    /** Set when the save before leaving failed: what "Leave Anyway" does. */
    var leaveAfterFailedSave: (() -> Unit)? by mutableStateOf(null)
    /** iOS `storedDailyGoal`: the Studio goal, null when off. */
    var dailyGoal: Int? by mutableStateOf(dailyGoal)
    /** iOS `loggedWordsToday`: today's total in the Studio day log, null until read. */
    var loggedWordsToday: Int? by mutableStateOf(null)
    /** The visible paste card (Rich Text only). */
    var pasteReport: PasteLossReport? by mutableStateOf(null)
        private set

    private val pasteTracker = ChapterEditorPasteTracker()
    private val dayLogTracker = io.github.cidy02.kudos.writing.studio.StudioWritingDayLogTracker()
    /** The debounced local save; null once it starts saving, so a live one is still waiting (iOS `metadataSaveTask`). */
    private var metadataSaveTask: Job? = null
    private var statusClearTask: Job? = null

    // region Field edits (iOS `.onChange(of:) { scheduleLocalSave() }`)

    fun updateChapterTitle(value: String) { if (value != chapterTitle) { chapterTitle = value; scheduleLocalSave() } }
    fun updateSummary(value: String) { if (value != summary) { summary = value; scheduleLocalSave() } }
    fun updateNotesBefore(value: String) { if (value != notesBefore) { notesBefore = value; scheduleLocalSave() } }
    fun updateNotesAfter(value: String) { if (value != notesAfter) { notesAfter = value; scheduleLocalSave() } }

    /** The session's checkpoint text (iOS `onCheckpointText` writing the binding). */
    fun updateContent(value: String) { if (value != content) { content = value; scheduleLocalSave() } }

    /** iOS `.onChange(of: session?.wordCount)`. */
    fun noteWordCount(count: Int?) {
        if (count == null) return
        if (initialWordCount == null) initialWordCount = count
        fallbackWordCount = count
    }

    /**
     * iOS `StudioWritingDayLogHost.handleUpdate`: the host calls this whenever the word count or readiness changes.
     * Opening a chapter seeds the baseline, so its existing words are never credited to today.
     */
    fun reportWordsForDayLog() {
        val delta = dayLogTracker.receive(currentWordCount, isReady = initialWordCount != null, sessionKey = recoveryTarget)
        if (delta > 0) onDayLogDelta(delta)
    }

    /** iOS `onSessionReady`. */
    fun attachSession(created: DraftSession) {
        session = created
        val count = created.wordCount
        if (initialWordCount == null && count != null) initialWordCount = count
    }

    /** iOS `.onChange(of: session?.lastPaste)`. */
    fun receivePaste() {
        if (pasteTracker.receive(session?.lastPaste)) pasteReport = pasteTracker.activeReport
    }

    fun dismissPaste() {
        pasteTracker.dismiss()
        pasteReport = null
    }

    /** iOS `onUndoPaste`: undo in the page, then keep the text it replaced as a version. */
    fun undoPaste() {
        session?.undo()
        dismissPaste()
        scope.launch {
            delay(150)
            commitAndPersist(WritingChapterSaveKind.DESTRUCTIVE)
        }
    }

    // endregion

    // region Derived state

    val isRichMode: Boolean get() = session?.owner == DraftEditorMode.Rich

    /** Local manuscripts are never posted; kept for the shared posted-banner logic (iOS `hasUnpostedChanges`). */
    val hasUnpostedChanges: Boolean get() {
        val current = session
        val liveContent = current?.text ?: content
        val uncheckpointed = current?.let { it.revision != it.lastCheckpointedRevision } ?: false
        return uncheckpointed || chapterTitle != initialSnapshot.title || summary != initialSnapshot.summary ||
            notesBefore != initialSnapshot.notesBefore || notesAfter != initialSnapshot.notesAfter ||
            liveContent != initialSnapshot.content
    }

    val resolvedChapterNumber: Int get() {
        if (chapterNumber != null && chapterNumber > 0) return chapterNumber
        val activeID = bridge.chapterID ?: return 1
        val index = bridge.chapters.indexOfFirst { it.id == activeID }
        return if (index >= 0) index + 1 else 1
    }

    val currentWordCount: Int get() = session?.wordCount ?: fallbackWordCount ?: 0

    val chapterDisplayTitle: String get() = WritingText.trimWhitespaceAndNewlines(chapterTitle).ifEmpty { "Untitled" }

    val headerChapterTitle: String get() = "Ch. $resolvedChapterNumber · $chapterDisplayTitle"

    val resolvedWorkTitle: String get() = WritingText.trimWhitespaceAndNewlines(workTitle).ifEmpty { "Untitled" }

    val canDeleteChapter: Boolean get() = onDeleteLocalChapter != null && bridge.chapters.size > 1

    /**
     * What this editor can do (iOS `menuCapabilities` for a local manuscript). Post, Save as AO3 Draft, Work Details
     * and Send to a Beta open sheets that later packages build (WRITE-9 and the beta package); Find, Add Note and
     * Format need the Rich Text page's panels (WRITE-5 follow-up, WRITE-6); Start Sprint needs the sprint timer.
     * Until those exist they stay hidden, as iOS hides what it can't do here.
     */
    val menuCapabilities: ChapterEditorMenuCapabilities get() = ChapterEditorMenuCapabilities(
        isPosted = false,
        hasUnpostedChanges = hasUnpostedChanges,
        canPostOrUpdate = false,
        canSaveAsAO3Draft = false,
        canPreview = false,
        canFind = false,
        canAddNote = false,
        canFormat = false,
        canEditChapterMetadata = true,
        canOpenWorkDetails = false,
        canEditTags = false,
        canCopyAsAO3HTML = true,
        canSendToBeta = false,
        availableExportFormats = emptyList(),
        canDeleteChapter = canDeleteChapter,
        savedVersionCount = bridge.versionCount.takeIf { it > 0 },
        canStartSprint = false,
    )

    val switcherChapters: List<EditorChapterSummary> get() {
        if (bridge.chapters.isNotEmpty()) return bridge.chapterSummaries
        return listOf(EditorChapterSummary(currentSwitcherChapterID, resolvedChapterNumber, chapterTitle, currentWordCount,
            EditorChapterStatus.Writing))
    }

    val currentSwitcherChapterID: String get() = bridge.chapterID?.uuidString ?: recoveryTarget

    val showsNewChapter: Boolean get() = onNewLocalChapter != null

    val statusSummary: EditorStatusSummary get() {
        val baseline = initialWordCount ?: currentWordCount
        val sessionDelta = maxOf(0, currentWordCount - baseline)
        return EditorStatusSummary(
            wordsToday = maxOf(loggedWordsToday ?: 0, sessionDelta),
            dailyGoal = dailyGoal,
            noteCount = bridge.annotationCount,
            tkCount = bridge.tkCount,
            syncState = bridge.syncState,
            ao3DraftDaysLeft = null,
            chapterWordCount = currentWordCount,
        )
    }

    val deleteAlertTitle: String get() = "Delete “$chapterDisplayTitle”?"

    val deleteAlertMessage: String get() =
        "This moves the chapter to Recently Deleted on this $EditorThisDeviceName for 30 days."

    val failedSaveMessage: String get() {
        val consequence = "If you leave now, changes since the last save on this $EditorThisDeviceName may be lost."
        val error = bridge.lastError ?: return consequence
        return "$error $consequence"
    }

    // endregion

    // region Menu and switcher actions

    fun moreMenuActions(): EditorMoreMenuActions = ChapterEditorMoreMenuWiring(
        menuCapabilities,
        ChapterEditorMoreMenuHandlers(
            chapterMetadata = { notesSheetTab = ChapterEditorNotesTab.ForAO3 },
            copyAsAO3HTML = { copyAsAO3HTML() },
            deleteChapter = { showingDeleteConfirmation = true },
        ),
    ).actions()

    /** iOS `onSelectChapter`: save, then open the other chapter. */
    fun selectChapter(id: String) {
        val uuid = runCatching { UUID.fromString(id) }.getOrNull() ?: return
        if (uuid == bridge.chapterID) return
        saveThenLeave { onSwitchLocalChapter?.invoke(uuid) }
    }

    fun newChapter() {
        val add = onNewLocalChapter ?: return
        saveThenLeave { add() }
    }

    fun openStoryNotes() { notesSheetTab = ChapterEditorNotesTab.StoryNotes }

    /** The status line's note and TK count opens the In Chapter tab. */
    fun openChapterNotes() { notesSheetTab = ChapterEditorNotesTab.ChapterNotes }

    fun copyAsAO3HTML() {
        scope.launch {
            val html = commitAndPersist(WritingChapterSaveKind.EDIT)
            copyToClipboard(html)
            showTransientStatus("Copied AO3 HTML")
        }
    }

    fun showTransientStatus(message: String) {
        transientStatusMessage = message
        statusClearTask?.cancel()
        statusClearTask = scope.launch {
            delay(2_000)
            transientStatusMessage = null
        }
    }

    fun confirmDeleteChapter() {
        showingDeleteConfirmation = false
        val delete = onDeleteLocalChapter ?: return
        scope.launch {
            commitAndPersist(WritingChapterSaveKind.EDIT)
            delete()
        }
    }

    // endregion

    // region Local document persistence

    fun currentPayload(): ChapterEditorChapterPayload = ChapterEditorChapterPayload(
        workTitle = workTitle,
        chapterTitle = chapterTitle,
        summary = summary,
        notesBefore = notesBefore,
        notesAfter = notesAfter,
        bodyHTML = content,
        ao3ChapterID = null,
        status = WritingChapterStatus.LOCAL,
    )

    /** iOS `openDocumentBridge`: reuse the host's open when it opened this exact chapter. */
    suspend fun openDocument() {
        val target = localDocumentTarget
        val active = bridge.activeChapter
        if (target.workID != null && bridge.workID == target.workID && bridge.chapterID == target.chapterID && active != null) {
            fallbackWordCount = active.wordCount
            if (initialWordCount == null) initialWordCount = active.wordCount
            return
        }
        val snapshot = bridge.open(target, currentPayload()) ?: return
        fallbackWordCount = snapshot.activeChapter.wordCount
        if (initialWordCount == null) initialWordCount = snapshot.activeChapter.wordCount
    }

    /** 800 ms after the last change, while the app is in the foreground (iOS `scheduleLocalSave`). */
    fun scheduleLocalSave() {
        if (!isActive()) return
        metadataSaveTask?.cancel()
        metadataSaveTask = scope.launch {
            delay(800)
            metadataSaveTask = null
            val checkpoint = sessionOwningBody(content)?.bodyAfterPendingCheckpoint()
            bridge.enqueueSave(currentPayload(), WritingChapterSaveKind.EDIT, ownChapterID, checkpoint)?.await()
        }
    }

    /** iOS `handleLocalSaveScenePhaseChange`: leaving the foreground flushes; coming back schedules. */
    fun handleActiveChange(wasActive: Boolean, isNowActive: Boolean) {
        if (wasActive && !isNowActive) flushPendingLocalSave()
        else if (!wasActive && isNowActive) scheduleLocalSave() // a checkpoint can land after the flush took its body
    }

    /** Takes the fields before the app leaves the foreground or the chapter changes (iOS `flushPendingLocalSave`). */
    fun flushPendingLocalSave(): Deferred<Boolean>? {
        val pending = metadataSaveTask
        val current = session
        if (!(pending?.isActive == true || current != null)) return null
        pending?.cancel()
        metadataSaveTask = null
        val payload = currentPayload()
        val checkpoint = sessionOwningBody(payload.bodyHTML)?.checkpointForInactiveSave()
        return bridge.enqueueSave(payload, WritingChapterSaveKind.EDIT, ownChapterID, checkpoint)
    }

    /** Commits the session's text (composition first) and saves it; the committed HTML. */
    suspend fun commitAndPersist(kind: WritingChapterSaveKind): String = commitAndSave(kind).await().first

    private fun commitAndSave(kind: WritingChapterSaveKind): Deferred<Pair<String, Boolean>> {
        metadataSaveTask?.cancel()
        val payload = currentPayload()
        val checkpoint = sessionOwningBody(payload.bodyHTML)?.enqueueCommit()
        // Reserve the write before awaiting the snapshot. An overlapping lock queues behind it.
        val save = bridge.enqueueSave(payload, kind, ownChapterID, checkpoint)
        return scope.async {
            val html = checkpoint?.await() ?: payload.bodyHTML
            html to (save?.await() ?: false)
        }
    }

    /** An unedited Rich → HTML switch can restore source bytes while [content] still holds the last checkpoint. */
    private fun sessionOwningBody(body: String): DraftSession? {
        val current = session ?: return null
        return if (current.text == body || current.lastCheckpointedText == body) current else null
    }

    /** A local chapter's screen saves only to its own chapter, even while the bridge moves to another. */
    private val ownChapterID: UUID? get() = localDocumentTarget.chapterID

    suspend fun persistLocalCopy(kind: WritingChapterSaveKind): Boolean =
        bridge.save(currentPayload(), kind, ownChapterID)

    /** Done: save, then close (iOS `commitAndClose`). */
    fun commitAndClose(then: (() -> Unit)? = null) {
        saveThenLeave {
            isClosing = true
            dismiss()
            then?.invoke()
        }
    }

    /**
     * Saves this chapter, then leaves it (Done, or another chapter). A failed save stays and asks first: leaving would
     * lose the edit.
     */
    fun saveThenLeave(leave: () -> Unit) {
        if (isSavingToLeave || isClosing) return
        isSavingToLeave = true
        scope.launch {
            try {
                bridge.finishOpening()
                if (bridge.chapterID == null) openDocument()
                val saved = commitAndSave(WritingChapterSaveKind.EDIT).await().second
                isSavingToLeave = false
                if (saved) leave() else leaveAfterFailedSave = leave
            } finally {
                isSavingToLeave = false
            }
        }
    }

    /** "Leave Anyway" on the failed-save alert. */
    fun leaveAnyway() {
        val leave = leaveAfterFailedSave ?: return
        leaveAfterFailedSave = null
        leave()
    }

    /** iOS `.onDisappear`: a waiting save and the status timer stop with the screen. */
    fun cancelPendingWork() {
        metadataSaveTask?.cancel()
        metadataSaveTask = null
        statusClearTask?.cancel()
    }

    // endregion

    companion object {
        /** The recovery copy key of a local chapter, as iOS `LocalChapterEditorScreen` builds it. */
        fun recoveryTarget(workID: UUID, chapterID: UUID): String = "local:${workID.uuidString}:chapter:${chapterID.uuidString}"
    }
}
