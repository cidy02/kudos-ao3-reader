package io.github.cidy02.kudos.writing.studio.files

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.studio.documents.StudioAddChapterOutcome
import io.github.cidy02.kudos.writing.studio.documents.StudioAddChapterPlanner
import io.github.cidy02.kudos.writing.studio.documents.StudioWorkItem
import io.github.cidy02.kudos.writing.studio.StudioAO3Load
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive

/**
 * iOS `StudioAO3LoadCache`'s chapter half: a posted work's chapter index per account scope, process-wide, so opening
 * Work Files again inside 15 minutes reads AO3 once. A failure keeps the chapters that were listed.
 */
object StudioWorkChaptersCache {
    data class Entry(val chapters: List<AO3ChapterRef>, val error: String?, val loadedAt: Instant)

    private val entries = java.util.concurrent.ConcurrentHashMap<String, Entry>()

    fun get(key: String): Entry? = entries[key]

    fun put(key: String, entry: Entry) {
        entries[key] = entry
    }

    fun clear() = entries.clear()
}

/** Where an action in Work Files sends the writer. */
sealed interface StudioWorkFilesRoute {
    data class LocalChapter(val workID: UUID, val chapterID: UUID, val workTitle: String) : StudioWorkFilesRoute

    /** The work on AO3: its edit screen (an AO3 chapter, Add Chapter on a posted work, Work details). */
    data class AO3Work(val workID: Long) : StudioWorkFilesRoute
}

/**
 * The state and actions of iOS `StudioWorkFilesView` (`Studio-Work-Files`): the manuscript's chapters and story notes
 * from the store, the posted work's chapter index from AO3, and rename, duplicate, move, delete, Add Chapter and the
 * story-note edits. Every local change tells Documents ([onChanged]) and then reloads the store's copy, so leaving the
 * screen during the reload does not lose the notice.
 *
 * Main-confined Compose state; the screen runs the suspending actions in its own scope.
 */
class StudioWorkFilesController(
    initialWork: StudioWorkItem,
    private val store: WritingDocumentStore,
    private val isSignedIn: () -> Boolean,
    private val loadAO3Chapters: (suspend (Long) -> AO3Result<List<AO3ChapterRef>>)?,
    private val onChanged: () -> Unit = {},
    /** The signed-in account's scope (username and session), keying [StudioWorkChaptersCache]; null skips the cache. */
    private val sessionKey: () -> String? = { null },
    private val clock: () -> Instant = { Instant.now() },
    /**
     * iOS `privacy.allows(privacyTarget)`: true while Hide Mature covers this work. Every change is refused then, as
     * iOS's actions return early once the screen has relocked.
     */
    private val isConcealed: () -> Boolean = { false },
) {
    private val initial = initialWork

    var localWork by mutableStateOf(initialWork.localWork)
        private set
    var localChapters by mutableStateOf(initialWork.localChapters)
        private set
    var storyNotes by mutableStateOf(initialWork.storyNotes)
        private set
    var ao3Chapters by mutableStateOf<List<AO3ChapterRef>>(emptyList())
        private set
    var isLoadingAO3Chapters by mutableStateOf(false)
        private set
    var ao3ChaptersError by mutableStateOf<String?>(null)
        private set
    private var ao3LoadID by mutableIntStateOf(0)

    /** The alert iOS shows as "Couldn't Update Work" (or "Couldn't Add Chapter"). */
    var errorMessage by mutableStateOf<String?>(null)

    val currentWork: StudioWorkItem
        get() = initial.copy(localWork = localWork, localChapters = localChapters, storyNotes = storyNotes)

    val mergedChapters: List<StudioWorkChapterItem>
        get() {
            val work = currentWork
            return StudioWorkFilesLogic.mergeChapters(
                localWorkID = localWork?.id,
                localChapters = localChapters,
                ao3WorkID = work.ao3WorkID,
                ao3Chapters = ao3Chapters,
                isAO3DraftWork = work.isAO3Draft && !work.isPostedOnAO3,
                ao3DraftWordCount = work.ao3DraftWork?.wordCount,
                ao3DraftDateText = work.ao3DraftWork?.updatedDate,
            )
        }

    fun canMove(chapter: StudioWorkChapterItem, direction: StudioWorkFilesLogic.MoveDirection): Boolean =
        chapter.localChapterID?.let { StudioWorkFilesLogic.canMove(it, direction, localChapters) } ?: false

    /**
     * iOS `reloadLocal`: a failed read keeps what is on screen.
     *
     * An AO3-only folder adopts the manuscript linked to its work (the newest, as Add Chapter and a story note pick it).
     * iOS keeps the one it made in `@State` across pushes; here the controller is rebuilt from Documents' last listing
     * when the screen comes back, and that listing may predate the manuscript.
     */
    suspend fun reloadLocal() {
        val workID = localWork?.id ?: adoptLinkedLocalWork() ?: return
        try {
            val work = store.openWork(workID)
            val chapters = store.listChapters(workID)
            val notes = store.listStoryNotes(workID)
            if (!currentCoroutineContext().isActive) return
            localWork = work
            localChapters = chapters
            storyNotes = notes
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            // Keep the prior snapshot on a transient disk error.
        }
    }

    private suspend fun adoptLinkedLocalWork(): UUID? {
        val ao3WorkID = initial.ao3WorkID ?: return null
        return try {
            val linked = StudioAddChapterPlanner.existingLocalWorkID(ao3WorkID, store.listWorks()) ?: return null
            val work = store.openWork(linked)
            if (!currentCoroutineContext().isActive || localWork != null) return localWork?.id
            localWork = work
            linked
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }
    }

    /**
     * iOS `loadAO3Chapters`: a posted work's chapter index, signed in. A failure with nothing listed shows its message;
     * a failure with chapters on screen keeps them.
     */
    suspend fun loadAO3Chapters(force: Boolean = false) {
        val work = currentWork
        val ao3WorkID = work.ao3WorkID
        val load = loadAO3Chapters
        if (ao3WorkID == null || !work.isPostedOnAO3 || !isSignedIn() || load == null) {
            ao3Chapters = emptyList()
            ao3ChaptersError = null
            isLoadingAO3Chapters = false
            return
        }
        ao3LoadID += 1
        val loadID = ao3LoadID
        val cacheKey = sessionKey()?.let { "$it|$ao3WorkID" }
        // iOS `StudioAO3LoadCache.chapters`: show the last read at once; read AO3 again only when forced or stale.
        cacheKey?.let(StudioWorkChaptersCache::get)?.let { cached ->
            ao3Chapters = cached.chapters
            ao3ChaptersError = if (cached.chapters.isEmpty()) cached.error else null
            if (!force && Duration.between(cached.loadedAt, clock()) < StudioAO3Load.FRESHNESS_WINDOW &&
                !cached.loadedAt.isAfter(clock())) {
                isLoadingAO3Chapters = false
                return
            }
        }
        isLoadingAO3Chapters = ao3Chapters.isEmpty()
        try {
            val result = load(ao3WorkID)
            if (loadID != ao3LoadID || !currentCoroutineContext().isActive) return
            when (result) {
                is AO3Result.Success -> {
                    ao3Chapters = result.value
                    ao3ChaptersError = null
                }
                is AO3Result.Failure -> if (ao3Chapters.isEmpty()) ao3ChaptersError = result.error.displayMessage()
            }
            if (cacheKey != null) {
                StudioWorkChaptersCache.put(cacheKey, StudioWorkChaptersCache.Entry(ao3Chapters,
                    (result as? AO3Result.Failure)?.error?.displayMessage(), clock()))
            }
        } finally {
            if (loadID == ao3LoadID) isLoadingAO3Chapters = false
        }
    }

    /** iOS `openChapter`: the manuscript's chapter in the editor, else the AO3 work signed in, else nothing. */
    fun routeFor(chapter: StudioWorkChapterItem): StudioWorkFilesRoute? {
        val workID = chapter.localWorkID
        val chapterID = chapter.localChapterID
        if (workID != null && chapterID != null) return StudioWorkFilesRoute.LocalChapter(workID, chapterID, currentWork.title)
        val ao3WorkID = chapter.ao3WorkID
        if (ao3WorkID != null && isSignedIn()) return StudioWorkFilesRoute.AO3Work(ao3WorkID)
        return null
    }

    /** iOS `addChapter`. */
    suspend fun addChapter(): StudioWorkFilesRoute? = if (isConcealed()) null else attempt {
        when (val outcome = StudioAddChapterPlanner.perform(currentWork, isSignedIn(), store, mergedChapters.size)) {
            is StudioAddChapterOutcome.OpenedLocal -> {
                if (localWork?.id != outcome.workID) localWork = store.openWork(outcome.workID)
                onChanged()
                reloadLocal()
                StudioWorkFilesRoute.LocalChapter(outcome.workID, outcome.chapterID, outcome.workTitle)
            }
            is StudioAddChapterOutcome.OpenAO3 -> StudioWorkFilesRoute.AO3Work(outcome.workID)
        }
    }

    suspend fun renameChapter(chapter: StudioWorkChapterItem, title: String) = localEdit(chapter) { workID, chapterID ->
        StudioWorkFilesLogic.renameChapter(store, workID, chapterID, title)
    }

    suspend fun duplicateChapter(chapter: StudioWorkChapterItem) = localEdit(chapter) { workID, chapterID ->
        StudioWorkFilesLogic.duplicateChapter(store, workID, chapterID)
    }

    suspend fun moveChapter(chapter: StudioWorkChapterItem, direction: StudioWorkFilesLogic.MoveDirection) =
        localEdit(chapter) { workID, chapterID -> StudioWorkFilesLogic.moveChapter(store, workID, chapterID, direction) }

    suspend fun deleteChapter(chapter: StudioWorkChapterItem) = localEdit(chapter) { workID, chapterID ->
        StudioWorkFilesLogic.deleteChapter(store, workID, chapterID)
    }

    /** iOS `performRenameWork`: a blank title is ignored. */
    suspend fun renameWork(title: String) {
        if (isConcealed()) return
        val workID = localWork?.id ?: return
        val trimmed = WritingText.trimWhitespaceAndNewlines(title)
        if (trimmed.isEmpty()) return
        attempt {
            localWork = store.renameWork(workID, trimmed)
            onChanged()
        }
    }

    /** iOS `saveStoryNote`: an AO3-only work first gets a manuscript of its own (the newest linked one, else a new one). */
    suspend fun saveStoryNote(kind: WritingStoryNoteKind, name: String, detail: String, pinned: Boolean, existing: WritingStoryNote?) {
        if (isConcealed()) return
        attempt {
            val workID = localWork?.id ?: companionLocalWork()
            if (existing != null) {
                store.updateStoryNote(workID, existing.copy(kind = kind, name = name, detail = detail, pinned = pinned))
            } else {
                store.addStoryNote(workID, kind, name, detail, pinned)
            }
            onChanged()
            reloadLocal()
        }
    }

    suspend fun togglePin(note: WritingStoryNote) {
        if (isConcealed()) return
        val workID = localWork?.id ?: return
        attempt {
            store.updateStoryNote(workID, note.copy(pinned = !note.pinned))
            onChanged()
            reloadLocal()
        }
    }

    suspend fun deleteNote(note: WritingStoryNote) {
        if (isConcealed()) return
        val workID = localWork?.id ?: return
        attempt {
            store.deleteStoryNote(workID, note.id)
            onChanged()
            reloadLocal()
        }
    }

    private suspend fun companionLocalWork(): UUID {
        StudioAddChapterPlanner.existingLocalWorkID(currentWork.ao3WorkID, store.listWorks())?.let { existing ->
            localWork = store.openWork(existing)
            return existing
        }
        val created: WritingWork = store.createWork(currentWork.title, currentWork.ao3WorkID?.toInt())
        localWork = created
        return created.id
    }

    private suspend fun localEdit(chapter: StudioWorkChapterItem, block: suspend (UUID, UUID) -> Any?) {
        if (isConcealed()) return
        val workID = chapter.localWorkID ?: return
        val chapterID = chapter.localChapterID ?: return
        attempt {
            block(workID, chapterID)
            onChanged()
            reloadLocal()
        }
    }

    private suspend fun <T> attempt(block: suspend () -> T): T? = try {
        block()
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        errorMessage = error.message ?: "The work couldn't be updated."
        null
    }
}
