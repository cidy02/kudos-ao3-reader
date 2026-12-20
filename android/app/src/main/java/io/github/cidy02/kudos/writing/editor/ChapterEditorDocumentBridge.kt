package io.github.cidy02.kudos.writing.editor

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.writing.store.WritingAnnotation
import io.github.cidy02.kudos.writing.store.WritingAnnotationAnchor
import io.github.cidy02.kudos.writing.store.WritingAnnotationKind
import io.github.cidy02.kudos.writing.store.WritingAnnotationReanchorReport
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterDocument
import io.github.cidy02.kudos.writing.store.WritingChapterSaveKind
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import java.time.Instant
import java.util.UUID

/** iOS `ChapterEditorDocumentTarget`: which local work and chapter the editor mirrors or owns. */
sealed interface ChapterEditorDocumentTarget {
    /** An AO3 chapter or work draft, mirrored into a copy on this device. */
    data class AO3Mirror(val ao3WorkID: Int?, val ao3ChapterID: Int?, val isChapterOne: Boolean) : ChapterEditorDocumentTarget

    /** A manuscript kept only on this device (no AO3 account needed). Null ids open or create one. */
    data class Local(val workID: UUID?, val chapterID: UUID?) : ChapterEditorDocumentTarget
}

/** iOS `ChapterEditorChapterPayload`: the editable fields written to the store. */
data class ChapterEditorChapterPayload(
    val workTitle: String,
    val chapterTitle: String,
    val summary: String,
    val notesBefore: String,
    val notesAfter: String,
    val bodyHTML: String,
    val ao3ChapterID: Int?,
    val status: WritingChapterStatus,
)

/** iOS `ChapterEditorDocumentSnapshot`. */
data class ChapterEditorDocumentSnapshot(
    val work: WritingWork,
    val activeChapter: WritingChapter,
    val activeBodyHTML: String,
    val chapters: List<WritingChapter>,
    val storyNotes: List<WritingStoryNote>,
    val storyNoteNames: List<String> = emptyList(),
    val annotations: List<WritingAnnotation> = emptyList(),
    val annotationCount: Int,
    val tkCount: Int,
    val versionCount: Int,
)

/**
 * iOS `ChapterEditorDocumentBridge`: the editor screen's link to the [WritingDocumentStore]. Every chapter written in
 * the editor is kept as a copy on this device; local manuscripts, story notes and chapter switching need no account.
 *
 * Main-confined and Compose-observable, as iOS's `@MainActor @Observable`. [scope] runs the queued saves; the store
 * does its disk work on its own serial dispatcher.
 */
class ChapterEditorDocumentBridge(
    val store: WritingDocumentStore,
    private val scope: CoroutineScope,
    private val now: () -> Instant = { Instant.now() },
) {
    var workID: UUID? by mutableStateOf(null)
        private set
    var ao3WorkID: Int? by mutableStateOf(null)
        private set
    var chapterID: UUID? by mutableStateOf(null)
        private set
    var activeChapter: WritingChapter? by mutableStateOf(null)
        private set
    var chapters: List<WritingChapter> by mutableStateOf(emptyList())
        private set
    var storyNotes: List<WritingStoryNote> by mutableStateOf(emptyList())
        private set
    var storyNoteNames: List<String> by mutableStateOf(emptyList())
        private set
    var annotations: List<WritingAnnotation> by mutableStateOf(emptyList())
        private set
    var lostAnnotationIDs: Set<UUID> by mutableStateOf(emptySet())
        private set
    var annotationCount: Int by mutableIntStateOf(0)
        private set
    var tkCount: Int by mutableIntStateOf(0)
        private set
    var versionCount: Int by mutableIntStateOf(0)
        private set
    var syncState: EditorSyncState by mutableStateOf(EditorSyncState.Saved)
        private set
    var lastError: String? by mutableStateOf(null)
        private set

    private var pendingSave: Pair<UUID, Deferred<Boolean>>? = null
    private var opening: Pair<ChapterEditorDocumentTarget, Deferred<ChapterEditorDocumentSnapshot?>>? = null

    /** The stored chapters as switcher rows, in work order. */
    val chapterSummaries: List<EditorChapterSummary> get() = chapters.mapIndexed { index, chapter ->
        EditorChapterSummary(
            id = chapter.id.uuidString,
            number = index + 1,
            title = chapter.title,
            wordCount = chapter.wordCount,
            status = switcherStatus(chapter.status),
        )
    }

    /**
     * Resolves or creates the local work and chapter for [target]. An AO3 mirror writes [initialPayload] at once, so
     * this device has a copy; a local target loads the chapter from disk or starts a new one.
     */
    suspend fun open(target: ChapterEditorDocumentTarget, initialPayload: ChapterEditorChapterPayload): ChapterEditorDocumentSnapshot? {
        // The appearance task and Done can both ask: share one open, or an unsaved AO3 work gets two manuscripts.
        opening?.let { (openingTarget, task) -> if (openingTarget == target) return task.await() }
        val task = scope.async(start = CoroutineStart.LAZY) { performOpen(target, initialPayload) }
        opening = target to task
        val snapshot = try {
            task.await()
        } finally {
            if (opening?.second === task) opening = null
        }
        return snapshot
    }

    /** Waits for an open in flight: until it ends there is no chapter to save into. */
    suspend fun finishOpening() {
        opening?.second?.await()
    }

    private suspend fun performOpen(
        target: ChapterEditorDocumentTarget,
        initialPayload: ChapterEditorChapterPayload,
    ): ChapterEditorDocumentSnapshot? {
        syncState = EditorSyncState.Saving
        lastError = null
        return try {
            val work = resolveWork(target, initialPayload.workTitle)
            if (workID == null) workID = work.id // kept if the rest fails, so a retry finds it
            val document = resolveChapter(work, target, initialPayload)
            workID = work.id
            chapterID = document.chapter.id
            activeChapter = document.chapter
            val snapshot = refreshSnapshot(work, document)
            syncState = EditorSyncState.LocalOnly
            snapshot
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            syncState = EditorSyncState.Unsaved
            null
        }
    }

    /** Saves the chapter fields and body; queued, so back-to-back checkpoints reach disk in order. */
    suspend fun save(
        payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind = WritingChapterSaveKind.EDIT,
        chapterID: UUID? = null,
    ): Boolean = enqueueSave(payload, kind, chapterID)?.await() ?: false

    /**
     * Reserves the save's place while the screen still owns these fields and this chapter. [bodyCheckpoint], when
     * given, supplies the body once the session has committed it.
     */
    fun enqueueSave(
        payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind,
        chapterID: UUID?,
        bodyCheckpoint: Deferred<String>? = null,
    ): Deferred<Boolean>? {
        // The chapter this text came from (the screen's own, when it has one): a switch may finish first.
        val workID = workID ?: return null
        val ownChapterID = chapterID ?: this.chapterID ?: return null
        val id = UUID.randomUUID()
        val previous = pendingSave?.second
        val task = scope.async(start = CoroutineStart.LAZY) {
            try {
                previous?.await()
                val body = bodyCheckpoint?.await() ?: payload.bodyHTML
                performSave(payload.copy(bodyHTML = body), kind, workID, ownChapterID)
            } finally {
                if (pendingSave?.first == id) pendingSave = null
            }
        }
        pendingSave = id to task
        task.start()
        return task
    }

    /** A lock can queue another save while Done or the chapter switch waits on Rich Text. */
    private suspend fun finishSaving() {
        while (true) {
            val pending = pendingSave ?: return
            pending.second.await()
            if (pendingSave === pending) pendingSave = null
        }
    }

    /** Saves the chapter on screen, then loads [nextChapterID]. */
    suspend fun switchChapter(nextChapterID: UUID, savingCurrent: ChapterEditorChapterPayload? = null): WritingChapterDocument? {
        if (savingCurrent != null) save(savingCurrent)
        finishSaving()
        val workID = workID ?: return null
        lastError = null
        return try {
            val work = store.openWork(workID)
            val loaded = store.loadChapter(workID, nextChapterID)
            // Current only once all of it loaded: until then the screen shows the old chapter, and its next save
            // must not land in the new one.
            refreshSnapshot(work, loaded)
            chapterID = loaded.chapter.id
            activeChapter = loaded.chapter
            syncState = EditorSyncState.LocalOnly
            loaded
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            null
        }
    }

    /** Saves the chapter on screen, adds a new local chapter and makes it current. */
    suspend fun addChapter(savingCurrent: ChapterEditorChapterPayload? = null, title: String = ""): WritingChapterDocument? {
        if (savingCurrent != null) save(savingCurrent)
        finishSaving()
        val workID = workID ?: return null
        lastError = null
        return try {
            val created = store.addChapter(workID, title)
            val work = store.openWork(workID)
            val loaded = WritingChapterDocument(created, "")
            refreshSnapshot(work, loaded)
            chapterID = created.id
            activeChapter = created
            syncState = EditorSyncState.LocalOnly
            loaded
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            null
        }
    }

    /** Moves the current chapter to Recently Deleted and opens a sibling. Null with no other chapter, or on failure. */
    suspend fun deleteActiveChapter(): WritingChapterDocument? {
        val workID = workID ?: return null
        val chapterID = chapterID ?: return null
        if (chapters.size <= 1) return null
        lastError = null
        return try {
            val remaining = chapters.map { it.id }.filter { it != chapterID }
            store.deleteChapter(workID, chapterID)
            val fallback = remaining.firstOrNull() ?: return null
            val work = store.openWork(workID)
            val loaded = store.loadChapter(workID, fallback)
            refreshSnapshot(work, loaded)
            this.chapterID = loaded.chapter.id
            activeChapter = loaded.chapter
            syncState = EditorSyncState.LocalOnly
            loaded
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            null
        }
    }

    private suspend fun performSave(
        payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind,
        workID: UUID,
        chapterID: UUID,
    ): Boolean {
        syncState = EditorSyncState.Saving
        lastError = null
        return try {
            val trimmedTitle = WritingText.trimWhitespaceAndNewlines(payload.workTitle)
            if (trimmedTitle.isNotEmpty()) store.renameWork(workID, trimmedTitle)
            val current = store.loadChapter(workID, chapterID).chapter
            val updated = current.copy(
                title = payload.chapterTitle,
                summary = payload.summary,
                notesBefore = payload.notesBefore,
                notesAfter = payload.notesAfter,
                ao3ChapterID = payload.ao3ChapterID ?: current.ao3ChapterID,
                status = payload.status,
            )
            val saved = store.saveChapter(workID, updated, payload.bodyHTML, kind)
            chapters = store.listChapters(workID)
            val versions = store.listVersions(workID, chapterID).size
            if (this.chapterID == chapterID) {
                activeChapter = saved.chapter
                versionCount = versions
            }
            syncState = EditorSyncState.LocalOnly
            true
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            syncState = EditorSyncState.Unsaved
            false
        }
    }

    private suspend fun resolveWork(target: ChapterEditorDocumentTarget, title: String): WritingWork {
        val trimmed = WritingText.trimWhitespaceAndNewlines(title)
        val resolvedTitle = trimmed.ifEmpty { "Untitled" }
        return when (target) {
            is ChapterEditorDocumentTarget.AO3Mirror -> {
                val ao3WorkID = target.ao3WorkID
                if (ao3WorkID != null) {
                    val existing = store.listWorks().firstOrNull { it.ao3WorkID == ao3WorkID }
                    if (existing != null) {
                        return if (trimmed.isNotEmpty() && existing.title != title) store.renameWork(existing.id, title)
                        else existing
                    }
                }
                // Not on AO3 yet, so only this bridge knows which manuscript is its own.
                val ownID = workID
                if (ao3WorkID == null && ownID != null) {
                    runCatching { store.openWork(ownID) }.getOrNull()?.let { return it }
                }
                store.createWork(resolvedTitle, ao3WorkID)
            }
            is ChapterEditorDocumentTarget.Local -> {
                target.workID?.let { return store.openWork(it) }
                store.createWork(resolvedTitle, null)
            }
        }
    }

    private suspend fun resolveChapter(
        work: WritingWork,
        target: ChapterEditorDocumentTarget,
        initialPayload: ChapterEditorChapterPayload,
    ): WritingChapterDocument {
        val existing = store.listChapters(work.id)
        when (target) {
            is ChapterEditorDocumentTarget.AO3Mirror -> {
                val matched = when {
                    target.ao3ChapterID != null -> existing.firstOrNull { it.ao3ChapterID == target.ao3ChapterID }
                    target.isChapterOne -> existing.firstOrNull()
                    else -> existing.firstOrNull { it.id == chapterID }
                }
                val base = matched ?: store.addChapter(work.id, initialPayload.chapterTitle).also { created ->
                    if (chapterID == null) chapterID = created.id // kept if the first write fails, as `workID` is
                }
                val chapter = base.copy(
                    title = initialPayload.chapterTitle,
                    summary = initialPayload.summary,
                    notesBefore = initialPayload.notesBefore,
                    notesAfter = initialPayload.notesAfter,
                    ao3ChapterID = target.ao3ChapterID ?: base.ao3ChapterID,
                    status = initialPayload.status,
                )
                return store.saveChapter(work.id, chapter, initialPayload.bodyHTML, WritingChapterSaveKind.EDIT)
            }
            is ChapterEditorDocumentTarget.Local -> {
                target.chapterID?.let { return store.loadChapter(work.id, it) }
                existing.firstOrNull()?.let { return store.loadChapter(work.id, it.id) }
                val created = store.addChapter(work.id, initialPayload.chapterTitle)
                if (initialPayload.bodyHTML.isEmpty() && initialPayload.summary.isEmpty() &&
                    initialPayload.notesBefore.isEmpty() && initialPayload.notesAfter.isEmpty()
                ) {
                    return WritingChapterDocument(created, "")
                }
                val updated = created.copy(
                    summary = initialPayload.summary,
                    notesBefore = initialPayload.notesBefore,
                    notesAfter = initialPayload.notesAfter,
                    status = WritingChapterStatus.LOCAL,
                )
                return store.saveChapter(work.id, updated, initialPayload.bodyHTML, WritingChapterSaveKind.EDIT)
            }
        }
    }

    private suspend fun refreshAnnotations(workID: UUID, chapterID: UUID) {
        val loaded = store.listAnnotations(workID, chapterID)
        val counts = ChapterEditorAnnotationCounts.count(loaded)
        annotations = loaded
        annotationCount = counts.openNoteCount
        tkCount = counts.openTKCount
    }

    private suspend fun refreshSnapshot(work: WritingWork, active: WritingChapterDocument): ChapterEditorDocumentSnapshot {
        val listed = store.listChapters(work.id)
        val notes = store.listStoryNotes(work.id)
        val names = store.storyNoteNames(work.id)
        val loadedAnnotations = store.listAnnotations(work.id, active.chapter.id)
        val versions = store.listVersions(work.id, active.chapter.id)
        val counts = ChapterEditorAnnotationCounts.count(loadedAnnotations)

        ao3WorkID = work.ao3WorkID
        chapters = listed
        storyNotes = notes
        storyNoteNames = names
        annotations = loadedAnnotations
        lostAnnotationIDs = emptySet()
        annotationCount = counts.openNoteCount
        tkCount = counts.openTKCount
        versionCount = versions.size

        return ChapterEditorDocumentSnapshot(
            work = work,
            activeChapter = active.chapter,
            activeBodyHTML = active.bodyHTML,
            chapters = listed,
            storyNotes = notes,
            storyNoteNames = names,
            annotations = loadedAnnotations,
            annotationCount = counts.openNoteCount,
            tkCount = counts.openTKCount,
            versionCount = versions.size,
        )
    }

    // region Story notes and chapter notes (on this device only, never sent to AO3)

    suspend fun addStoryNote(kind: WritingStoryNoteKind, name: String, detail: String, pinned: Boolean) {
        val workID = workID ?: return
        val trimmedName = WritingText.trimWhitespaceAndNewlines(name)
        if (trimmedName.isEmpty()) return
        storyNoteChange(workID) {
            store.addStoryNote(workID, kind, trimmedName, WritingText.trimWhitespaceAndNewlines(detail), pinned)
        }
    }

    suspend fun togglePinStoryNote(note: WritingStoryNote) {
        val workID = workID ?: return
        storyNoteChange(workID) { store.updateStoryNote(workID, note.copy(pinned = !note.pinned)) }
    }

    suspend fun deleteStoryNote(noteID: UUID) {
        val workID = workID ?: return
        storyNoteChange(workID) { store.deleteStoryNote(workID, noteID) }
    }

    private suspend fun storyNoteChange(workID: UUID, change: suspend () -> Unit) {
        lastError = null
        try {
            change()
            storyNotes = store.listStoryNotes(workID)
            storyNoteNames = store.storyNoteNames(workID)
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
        }
    }

    suspend fun addAnnotation(anchor: WritingAnnotationAnchor, text: String, kind: WritingAnnotationKind): WritingAnnotation? =
        annotationChange { workID, chapterID ->
            store.addAnnotation(workID, chapterID, anchor, text, kind).also { lostAnnotationIDs = lostAnnotationIDs - it.id }
        }

    suspend fun updateAnnotation(annotation: WritingAnnotation): WritingAnnotation? =
        annotationChange { workID, _ -> store.updateAnnotation(workID, annotation) }

    suspend fun setAnnotationResolved(annotation: WritingAnnotation, resolved: Boolean): WritingAnnotation? =
        updateAnnotation(annotation.copy(resolvedAt = if (resolved) now() else null))

    suspend fun deleteAnnotation(annotationID: UUID): Boolean = annotationChange { workID, _ ->
        store.deleteAnnotation(workID, annotationID)
        lostAnnotationIDs = lostAnnotationIDs - annotationID
        true
    } ?: false

    suspend fun reanchorAnnotations(bodyHTML: String): WritingAnnotationReanchorReport? =
        annotationChange { workID, chapterID ->
            store.reanchorAnnotations(workID, chapterID, bodyHTML).also { report ->
                lostAnnotationIDs = report.lost.map { it.id }.toSet()
            }
        }

    private suspend fun <T> annotationChange(change: suspend (UUID, UUID) -> T): T? {
        val workID = workID ?: return null
        val chapterID = chapterID ?: return null
        lastError = null
        return try {
            val result = change(workID, chapterID)
            refreshAnnotations(workID, chapterID)
            result
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            lastError = message(error)
            null
        }
    }

    // endregion

    companion object {
        fun switcherStatus(status: WritingChapterStatus): EditorChapterStatus = when (status) {
            WritingChapterStatus.LOCAL -> EditorChapterStatus.Writing
            WritingChapterStatus.AO3_DRAFT -> EditorChapterStatus.AO3Draft
            WritingChapterStatus.POSTED -> EditorChapterStatus.Posted
        }

        /** The error's own text, or WRITE-4's fallback (iOS shows `localizedDescription`). */
        fun message(error: Throwable): String = error.localizedMessage ?: "The operation could not be completed."
    }
}
