package io.github.cidy02.kudos.writing.studio.documents

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRepository
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.network.ao3.writing.DraftExpiry
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.studio.StudioAO3Load
import io.github.cidy02.kudos.writing.studio.StudioAuth
import io.github.cidy02.kudos.writing.studio.files.StudioDocumentImportError
import io.github.cidy02.kudos.writing.studio.files.StudioImportedDocument
import io.github.cidy02.kudos.writing.studio.files.StudioStorageSummary
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What Documents reads from this device: the manuscripts, the bin's size and the storage line. */
data class StudioDocumentsLocalState(
    val snapshots: List<StudioLocalWorkSnapshot> = emptyList(),
    val deletedCount: Int = 0,
    val storage: StudioStorageSummary = StudioStorageSummary.EMPTY,
)

/** iOS `StudioDocumentsView.reloadLocalStore`, off the main thread (the store's own lane, then IO for the measure). */
object StudioDocumentsLoader {
    suspend fun load(store: WritingDocumentStore): StudioDocumentsLocalState {
        // iOS sweeps the bin first, so an expired entry never shows.
        runCatchingNonCancel { store.emptyRecentlyDeleted() }
        val works = store.listWorks()
        val snapshots = works.map { work ->
            val chapters = runCatchingNonCancel { store.listChapters(work.id) }.orEmpty()
            val notes = runCatchingNonCancel { store.listStoryNotes(work.id) }.orEmpty()
            // iOS `max(by:)` keeps the first of equal maxima.
            val latest = chapters.reduceOrNull { best, next -> if (next.updatedAt > best.updatedAt) next else best }
            val excerpts = latest?.let { chapter ->
                runCatchingNonCancel { store.loadChapter(work.id, chapter.id) }
                    ?.let { mapOf(chapter.id to StudioDocumentsCatalog.excerpt(it.bodyHTML)) }
            }.orEmpty()
            StudioLocalWorkSnapshot(work, chapters, notes, excerpts)
        }
        val deleted = runCatchingNonCancel { store.listRecentlyDeleted() }.orEmpty()
        val documentCount = snapshots.sumOf { maxOf(1, it.chapters.size) + it.storyNotes.size }
        val storage = withContext(Dispatchers.IO) { StudioStorageSummary.measure(store.root, documentCount) }
        return StudioDocumentsLocalState(snapshots, deleted.size, storage)
    }
}

/** What Documents reads beyond the store. The app wires the author repository; tests pass a fake. */
fun interface StudioPostedWorksSource {
    /** The account's posted works (the profile's first works page). */
    suspend fun load(username: String, bypassCache: Boolean): AO3Result<List<AO3WorkSummary>>
}

/**
 * The app's [StudioPostedWorksSource]: the first page of the account's works (iOS `AO3AuthorProfileModel.works`), read
 * through the page cache. iOS reads the profile header first; Android reads only the works page it lists.
 */
class AppStudioPostedWorksSource(private val authorRepository: AO3AuthorRepository) : StudioPostedWorksSource {
    override suspend fun load(username: String, bypassCache: Boolean): AO3Result<List<AO3WorkSummary>> =
        when (val result = authorRepository.loadWorks(AO3AuthorRoute(username), bypassCache = bypassCache)) {
            is AO3Result.Success -> AO3Result.Success(result.value.works)
            is AO3Result.Failure -> result
        }
}

/**
 * The state of iOS `StudioDocumentsView`: the Pages | Files choice, the chip, the search, the sort, what the store holds,
 * and the account's posted works under [StudioAO3Load]'s 15-minute rule. A failed AO3 read keeps the works on screen
 * (iOS `StudioAO3LoadCache.storeDocuments`). The account's AO3 drafts are Writing Studio's own (the same page and the same
 * rule), passed in by the shell, so Documents never reads the drafts page twice.
 *
 * Main-confined Compose state; it lives on the Writing tab's back stack entry, so a pushed screen and back keep it.
 */
class StudioDocumentsModel(
    private val store: WritingDocumentStore,
    private val postedSource: StudioPostedWorksSource?,
    private val auth: () -> StudioAuth,
    private val clock: () -> Instant = { Instant.now() },
    private val loadLocal: suspend (WritingDocumentStore) -> StudioDocumentsLocalState = StudioDocumentsLoader::load,
) {
    var mode by mutableStateOf(StudioDocumentsMode.Pages)
    var chip by mutableStateOf(StudioDocumentsFilterChip.All)
    var query by mutableStateOf("")
    var sort by mutableStateOf(StudioFilesSort.Edited)

    var local by mutableStateOf(StudioDocumentsLocalState())
        private set
    var hasLoadedLocal by mutableStateOf(false)
        private set
    var localReload by mutableIntStateOf(0)
        private set

    var postedWorks by mutableStateOf<List<AO3WorkSummary>>(emptyList())
        private set
    var isLoadingPosted by mutableStateOf(false)
        private set
    var postedReload by mutableIntStateOf(0)
        private set
    var postedStamp = StudioAO3Load.Stamp()
        private set

    fun noteLocalChange() { localReload += 1 }

    // region Import a Document

    /** True while a picked document is read, converted and saved. */
    var isImporting by mutableStateOf(false)
        private set

    /** The "Couldn't Import Document" alert. */
    var importError by mutableStateOf<String?>(null)

    /**
     * The manuscript an import just made, waiting for Documents to open it in the editor (iOS `importedRoute`, which
     * `StudioDocumentsView`'s `navigationDestination` presents while Documents is on screen).
     */
    var importedToOpen by mutableStateOf<StudioImportedDocument?>(null)
        private set

    private var workScope: CoroutineScope? = null

    /** The scope of whatever holds this model (the Writing tab entry's ViewModel), which outlives the Files list. */
    fun attachWorkScope(scope: CoroutineScope) {
        workScope = scope
    }

    /**
     * iOS `handleFileImport`: runs [import] in the holder's scope, so leaving Files, switching tabs or rotating does
     * not cancel it half-way (iOS's unstructured `Task`). [fallbackScope] serves only a model with no holder (tests).
     * [onCreated] hears of the new manuscript (the Writing tab rule). Returns false while an import is running.
     */
    fun startImport(
        fallbackScope: CoroutineScope,
        onCreated: () -> Unit = {},
        import: suspend () -> StudioImportedDocument,
    ): Boolean {
        if (isImporting) return false
        isImporting = true
        (workScope ?: fallbackScope).launch {
            try {
                val imported = import()
                noteLocalChange()
                onCreated()
                importedToOpen = imported
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                importError = error.message ?: "This file couldn't be imported."
            } catch (_: OutOfMemoryError) {
                importError = StudioDocumentImportError.FileTooLarge(0).message
            } finally {
                isImporting = false
            }
        }
        return true
    }

    /** Hands the imported manuscript to Documents once, to open in the editor. */
    fun takeImportedToOpen(): StudioImportedDocument? = importedToOpen.also { importedToOpen = null }

    // endregion

    /** A write on AO3 (or Try Again): read the posted works again behind what is shown. */
    fun noteAO3Write() { postedReload += 1 }

    /** iOS `reloadLocalStore`: a failed read keeps what is on screen. */
    suspend fun reloadLocal() {
        val loaded = runCatchingNonCancel { loadLocal(store) } ?: return
        if (!currentCoroutineContext().isActive) return
        local = loaded
        hasLoadedLocal = true
    }

    /** iOS `clearAO3Presentation` on sign-out. */
    fun resetIfSignedOut() {
        if (auth().isSignedIn) return
        postedWorks = emptyList()
        isLoadingPosted = false
        postedStamp = StudioAO3Load.Stamp()
    }

    /** iOS `loadAO3(force:)`'s posted half: once, then on pull to refresh, a write, an account change or the window. */
    suspend fun loadPostedWorks(force: Boolean = false) {
        val account = auth()
        val username = account.username
        val source = postedSource
        if (username == null || source == null) {
            postedWorks = emptyList()
            isLoadingPosted = false
            postedStamp = StudioAO3Load.Stamp()
            return
        }
        val token = postedReload
        if (!StudioAO3Load.shouldLoad(postedStamp, clock(), account.generation, username, token, force)) {
            isLoadingPosted = false
            return
        }
        if (postedStamp.sessionGeneration != account.generation || postedStamp.username != username) {
            postedWorks = emptyList()
        }
        isLoadingPosted = postedWorks.isEmpty()
        try {
            val result = try {
                source.load(username, bypassCache = force || token != postedStamp.reloadToken)
            } catch (error: CancellationException) {
                return
            }
            if (!currentCoroutineContext().isActive || auth() != account) return
            if (result is AO3Result.Success) postedWorks = result.value
            postedStamp = StudioAO3Load.Stamp(clock(), account.generation, username, token)
        } finally {
            isLoadingPosted = false
        }
    }

    /** iOS `snapshot`: the catalog of everything on this device and, signed in, on AO3. */
    fun snapshot(
        drafts: AO3DraftsPage?,
        isSignedIn: Boolean,
        deviceName: String,
        deviceBadge: String,
        now: Instant = clock(),
        zone: ZoneId = ZoneId.systemDefault(),
    ): StudioDocumentsSnapshot {
        val draftWorks = if (isSignedIn) drafts?.page?.works.orEmpty() else emptyList()
        val today = LocalDate.ofInstant(now, zone)
        val daysLeft = if (isSignedIn) {
            drafts?.deletionDates.orEmpty().mapValues { (_, date) -> DraftExpiry.daysLeft(date, today) }
        } else {
            emptyMap()
        }
        return StudioDocumentsCatalog.build(
            localWorks = local.snapshots,
            ao3PostedWorks = if (isSignedIn) postedWorks else emptyList(),
            ao3DraftWorks = draftWorks,
            ao3DraftDaysLeft = daysLeft,
            deviceName = deviceName,
            deviceBadge = deviceBadge,
            now = now,
            zone = zone,
        )
    }
}

/**
 * The works Documents last listed, by item id, so Work Files (a pushed route) opens with the merged item, as iOS passes
 * the `StudioWorkItem` itself. Process-wide, like iOS's `StudioAO3LoadCache`; a miss falls back to the store alone.
 */
object StudioWorkItemRegistry {
    @Volatile
    private var items: Map<String, StudioWorkItem> = emptyMap()

    fun publish(works: List<StudioWorkItem>) {
        items = works.associateBy { it.id }
    }

    fun item(id: String): StudioWorkItem? = items[id]

    fun clear() {
        items = emptyMap()
    }

    /** After process death the registry is empty: a manuscript's folder is read back from the store alone. */
    suspend fun fallbackItem(itemID: String, store: WritingDocumentStore): StudioWorkItem? {
        val workID = localWorkID(itemID) ?: return null
        return runCatchingNonCancel {
            StudioWorkItem(
                id = itemID,
                localWork = store.openWork(workID),
                localChapters = store.listChapters(workID),
                storyNotes = store.listStoryNotes(workID),
            )
        }
    }

    /** The id of a manuscript's row (`local:<UUID>`), or null for an AO3-only row. */
    fun localWorkID(itemID: String): UUID? =
        itemID.removePrefix("local:").takeIf { itemID.startsWith("local:") }?.let { runCatching { UUID.fromString(it) }.getOrNull() }
}

private suspend fun <T> runCatchingNonCancel(block: suspend () -> T): T? = try {
    block()
} catch (error: CancellationException) {
    throw error
} catch (_: Exception) {
    null
}
