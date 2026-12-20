package io.github.cidy02.kudos.library

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.github.cidy02.kudos.app.PrivacyGate
import io.github.cidy02.kudos.data.local.dao.ReadingLogDao
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.core.model.WorkDownloadAction
import io.github.cidy02.kudos.core.model.WorkDownloadSemantics
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkTags
import java.time.Instant
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class LibraryViewModel(
    private val repository: LibraryRepository,
    private val workRepository: WorkRepository,
    private val settingsRepository: SettingsRepository? = null,
    private val queueRepository: ReadingQueueRepository? = null,
    private val downloadQueue: DownloadQueue? = null,
    private val privacyGate: PrivacyGate = PrivacyGate(),
    readingLogDao: ReadingLogDao? = null
) : ViewModel() {
    private val searchQuery = MutableStateFlow("")
    private val filters = MutableStateFlow(LibraryFilterState())
    private val sort = MutableStateFlow(LibrarySort.Natural)
    private val selectionMode = MutableStateFlow(false)
    /** iOS `showingSelectionList`: Select's "Show Detailed List" instead of the dashboard. */
    private val selectionShowsList = MutableStateFlow(false)
    private val selectedWorkIds = MutableStateFlow<Set<String>>(emptySet())
    private val readingQueues = MutableStateFlow<List<LibraryQueuePreview>>(emptyList())
    private val deletedQueueCount = MutableStateFlow(0)
    /**
     * False until the first queue read finishes: an empty Library that holds only a queue
     * must not flash the empty state while the queues load (iOS reads them with `@Query`).
     */
    private val queuesLoaded = MutableStateFlow(queueRepository == null)
    private val queueRefreshTick = MutableStateFlow(0)
    private val readingSessions = readingLogDao?.observeSessions()
        ?: flowOf(emptyList<ReadingSessionEntity>())
    private val layouts = combine(
        settingsRepository?.historyGrouping ?: flowOf(LibraryHistoryGrouping.Default),
        settingsRepository?.favoritePreferences ?: flowOf(FavoritePreferences())
    ) { history, favorites -> history to favorites }

    // Same rule as Home: only a snapshot that already has works is a finished
    // load. The empty pre-seed emission must not become the first frame.
    private val preloadedLibrary: LibraryUiState? = repository.latestSnapshot()
        ?.takeIf { it.items.isNotEmpty() }
        ?.let { snapshot ->
            LibraryQuery.buildState(
                snapshot = snapshot,
                searchQuery = "",
                filters = LibraryFilterState(),
                sort = LibrarySort.RecentlyAdded
            )
        }

    private val libraryBase: StateFlow<LibraryUiState> = combine(
        repository.observeSnapshot(),
        searchQuery,
        filters,
        sort,
        privacyGate.state
    ) { snapshot, query, filters, sort, revealed ->
        // Reveal has to reach the visibility decision itself, not be re-applied to
        // the result: in Hide mode the hidden works are gone from these lists before
        // any later pass could bring them back.
        LibraryQuery.buildState(snapshot, query, filters, sort, revealed)
    }.catch { throwable ->
        emit(
            LibraryUiState(
                loading = false,
                error = throwable.message ?: "Library could not be loaded."
            )
        )
    }.stateIn(
        scope = viewModelScope,
        started = SharingStarted.WhileSubscribed(5_000),
        initialValue = preloadedLibrary ?: LibraryUiState(loading = true)
    )

    private val dashboardExtras = combine(
        readingQueues,
        repository.observeRecentlyDeletedCount(),
        deletedQueueCount,
        readingSessions,
        layouts
    ) { queues, deletedCount, queueCount, sessions, layout ->
        LibraryDashboardExtras(
            queues = queues,
            recentlyDeletedCount = deletedCount + queueCount,
            readingSessions = sessions,
            readingSummaries = ReadingAffinities.summaries(sessions),
            historyGrouping = layout.first,
            favoritePreferences = layout.second
        )
    }

    /**
     * What iOS's toolbar and empty state read besides the shelves: every live work (privacy
     * aside), whether Hide mode is on, and Recently Deleted's visible rows.
     */
    private val emptyStateFacts = combine(
        repository.observeSnapshot().map { it.items.size to it.privacy }.distinctUntilChanged(),
        workRepository.observeRecentlyDeleted(),
        workRepository.observeRecentlyDeletedCollections(),
        deletedQueueCount
    ) { (liveCount, privacy), deletedWorks, deletedCollections, deletedQueues ->
        LibraryEmptyFacts(liveCount, deletedWorks, deletedCollections.size, deletedQueues, privacy)
    }

    val state: StateFlow<LibraryUiState> = combine(
        libraryBase,
        combine(selectionMode, selectionShowsList) { selecting, list -> selecting to list },
        selectedWorkIds,
        privacyGate.state,
        combine(dashboardExtras, emptyStateFacts, queuesLoaded) { extras, facts, loaded ->
            Triple(extras, facts, loaded)
        }
    ) { base, (selecting, showsList), ids, revealed, (extras, facts, queuesReady) ->
        val visibleDeleted = LibraryEmptyState.visibleRecentlyDeletedCount(
            works = facts.deletedWorks,
            collectionCount = facts.deletedCollectionCount,
            queueCount = facts.deletedQueueCount
        ) { LibraryPrivacy.visibility(it, facts.privacy, revealed) != LibraryPrivacyVisibility.Hidden }
        base.copy(
            showsEmptyLibrary = !base.loading && base.error == null && queuesReady && LibraryEmptyState.shows(
                hasVisibleWorks = base.hasVisibleWorks,
                collectionCount = base.collections.size,
                userQueueCount = extras.queues.count { !it.isSystemQueue },
                recentlyDeletedCount = visibleDeleted
            ),
            showsReadingInsightsEntry = LibraryEmptyState.showsReadingInsights(
                hideModeOn = facts.hideModeOn,
                liveWorkCount = facts.liveWorkCount,
                sessionCount = extras.readingSessions.size
            ),
            selectionMode = selecting,
            selectionShowsList = selecting && showsList,
            selectedWorkIds = if (selecting) ids else emptySet(),
            revealedWorkIds = revealed.revealedIds,
            revealAllActive = revealed.revealAll,
            readingQueues = extras.queues,
            recentlyDeletedCount = extras.recentlyDeletedCount,
            finishCounts = extras.readingSummaries.mapValues { it.value.finishCount },
            readingSummaries = extras.readingSummaries,
            readingSessions = extras.readingSessions,
            favoritePreferences = extras.favoritePreferences,
            historyGrouping = extras.historyGrouping
            // Reveal is already folded into every shelf by LibraryQuery.buildState.
        )
    }.stateIn(
        scope = viewModelScope,
        started = SharingStarted.WhileSubscribed(5_000),
        initialValue = preloadedLibrary ?: LibraryUiState(loading = true)
    )

    init {
        refreshQueues()
        // Re-load queues when an external tick is bumped after create/add.
        viewModelScope.launch {
            queueRefreshTick.collect { refreshQueues() }
        }
    }

    fun updateHistoryGrouping(grouping: LibraryHistoryGrouping) {
        viewModelScope.launch { settingsRepository?.updateHistoryGrouping(grouping) }
    }

    fun updateFavoriteScope(scope: FavoriteScope) {
        viewModelScope.launch { settingsRepository?.updateFavoriteScope(scope) }
    }

    fun updateFavoriteOrder(order: ReadingAffinities.Order) {
        viewModelScope.launch { settingsRepository?.updateFavoriteOrder(order) }
    }

    fun updateTagsUnreadOnly(unread: Boolean) {
        viewModelScope.launch { settingsRepository?.updateTagsUnreadOnly(unread) }
    }

    fun updateFavoriteAuthorFilter(filter: FavoriteAuthorQuickFilter) {
        viewModelScope.launch { settingsRepository?.updateFavoriteAuthorFilter(filter) }
    }

    fun keepInProgress(workId: String) {
        viewModelScope.launch { workRepository.keepInProgress(workId) }
    }

    fun updateSearchQuery(query: String) {
        searchQuery.value = query
    }

    fun updateSort(next: LibrarySort) {
        sort.value = next
    }

    fun updateFilters(next: LibraryFilterState) {
        filters.value = next
    }

    /** Fandom chip bar: empty = All; single fandom = filter to that name. */
    fun setFandomFilter(fandom: String?) {
        filters.update { current ->
            val next = fandom?.trim().orEmpty()
            current.copy(
                fandoms = if (next.isEmpty()) emptySet() else setOf(next)
            )
        }
    }

    /** A name destination replaces the dashboard filters, as iOS pendingLibraryTag does. */
    fun applyAffinityFilter(scope: FavoriteScope, name: String) {
        val applied = when (scope) {
            FavoriteScope.Fandoms -> LibraryFilterState(fandoms = setOf(name))
            FavoriteScope.Tags -> LibraryFilterState(freeforms = setOf(name))
            else -> return
        }
        searchQuery.value = ""
        sort.value = LibrarySort.Natural
        filters.value = applied
    }

    fun toggleFavoriteOnly() {
        filters.update { it.copy(favoriteOnly = !it.favoriteOnly) }
    }

    fun setFinishedFilter(next: LibraryFinishedFilter) {
        filters.update { it.copy(finished = next) }
    }

    fun setDownloadFilter(next: LibraryDownloadFilter) {
        filters.update { it.copy(download = next) }
    }

    fun toggleUserTag(tagId: String) {
        filters.update { it.copy(userTagIds = it.userTagIds.toggle(tagId)) }
    }

    fun toggleCollection(collectionId: String) {
        filters.update { it.copy(collectionIds = it.collectionIds.toggle(collectionId)) }
    }

    fun clearFilters() {
        filters.value = LibraryFilterState()
    }

    // region Multi-select

    fun enterSelectionMode(initialWorkId: String? = null) {
        // iOS `enterSelectMode`: Select always opens on the dashboard.
        selectionShowsList.value = false
        selectionMode.value = true
        selectedWorkIds.value = if (initialWorkId != null) {
            LibrarySelection.selectOnly(initialWorkId)
        } else {
            LibrarySelection.clear()
        }
    }

    fun exitSelectionMode() {
        selectionMode.value = false
        selectionShowsList.value = false
        selectedWorkIds.value = LibrarySelection.clear()
    }

    fun toggleWorkSelection(workId: String) {
        if (!selectionMode.value) {
            enterSelectionMode(workId)
            return
        }
        selectedWorkIds.update { LibrarySelection.toggle(it, workId) }
    }

    /** iOS's "Show Detailed List" / "Show Carousels" toolbar toggle; the selection is kept. */
    fun toggleSelectionList() {
        if (!selectionMode.value) return
        selectionShowsList.update { !it }
    }

    fun setSelection(workIds: Set<String>) {
        selectionMode.value = true
        selectedWorkIds.value = workIds
    }

    fun bulkSetFavorite(favorite: Boolean, ids: Set<String>) {
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                workRepository.setFavorite(id, favorite)
            }
        }
    }

    fun bulkSetSaved(saved: Boolean, ids: Set<String>) {
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                val work = workRepository.getWork(id) ?: continue
                val action = WorkDownloadSemantics.action(
                    work.hasEpub,
                    work.isDownloaded,
                    work.hasAo3WorkId,
                    work.keptOfflineBy
                ) ?: continue
                if (saved) {
                    workRepository.setSaved(id, true)
                    if (work.hasEpub) downloadQueue?.showInstantDownload(work.id) else enqueueDownload(work)
                } else if (action == WorkDownloadAction.RemoveDownload) {
                    workRepository.setSaved(id, false)
                }
            }
        }
    }

    fun bulkSetFinished(finished: Boolean, ids: Set<String>) {
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                workRepository.setFinished(id, finished)
            }
        }
    }

    fun bulkSoftDelete(ids: Set<String>) {
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                workRepository.softDelete(id)
            }
            exitSelectionMode()
        }
    }

    private val bulkWantToReadLock = Mutex()

    fun bulkSetWantToRead(queued: Boolean, ids: Set<String>) {
        val repo = queueRepository ?: return
        if (ids.isEmpty()) return
        viewModelScope.launch {
            bulkWantToReadLock.withLock {
                for (id in ids) {
                    if (!queued) repo.removeFromSavedForLater(id)
                    // iOS bulk Save for Later enters works as New (LIB-5).
                    else if (!repo.isInSavedForLater(id)) repo.addToSavedForLater(id, state = io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates.NEW)
                }
                queueRefreshTick.update { it + 1 }
            }
        }
    }

    fun bulkAddToQueue(queueId: String) {
        val ids = selectedWorkIds.value
        val queues = queueRepository ?: return
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                runCatching { queues.addWork(queueId, id, state = io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates.NEW, origin = QueueMembershipOrigin.manual) }
            }
            queueRefreshTick.update { it + 1 }
            exitSelectionMode()
        }
    }

    fun bulkAddToCollection(collectionName: String) {
        val ids = selectedWorkIds.value
        if (ids.isEmpty()) return
        viewModelScope.launch {
            for (id in ids) {
                runCatching { workRepository.addToCollection(id, collectionName) }
            }
            exitSelectionMode()
        }
    }

    // endregion

    // region Context-menu single-work actions

    fun toggleFavoriteOne(workId: String) {
        viewModelScope.launch {
            val work = workRepository.getWork(workId) ?: return@launch
            workRepository.setFavorite(workId, !work.isFavorite)
        }
    }

    fun toggleFinishedOne(workId: String) {
        viewModelScope.launch {
            workRepository.toggleFinished(workId)
        }
    }

    fun softDeleteOne(workId: String) {
        viewModelScope.launch {
            workRepository.softDelete(workId)
        }
    }

    fun removeFromHistoryOne(workId: String) {
        viewModelScope.launch {
            val work = workRepository.getWork(workId) ?: return@launch
            val now = Instant.now()
            workRepository.upsert(work.copy(hiddenFromHistoryAt = now, lastModifiedAt = now))
        }
    }

    fun removeFromAllQueuesOne(workId: String) {
        val queues = queueRepository ?: return
        viewModelScope.launch {
            queues.removeFromAllQueues(workId)
            queueRefreshTick.update { it + 1 }
        }
    }

    fun deleteCollection(collectionId: String) {
        viewModelScope.launch { workRepository.softDeleteCollection(collectionId) }
    }

    fun performDownloadAction(workId: String, action: WorkDownloadAction) {
        viewModelScope.launch {
            when (action) {
                WorkDownloadAction.RemoveDownload -> workRepository.setSaved(workId, false)
                is WorkDownloadAction.KeptBy -> Unit
                WorkDownloadAction.Download -> {
                    val work = workRepository.setSaved(workId, true) ?: return@launch
                    if (work.hasEpub) downloadQueue?.showInstantDownload(work.id) else enqueueDownload(work)
                }
            }
        }
    }

    private fun enqueueDownload(work: io.github.cidy02.kudos.core.model.SavedWork) {
        val ao3Id = WorkTags.ao3WorkIdFromUrl(work.sourceUrl) ?: return
        downloadQueue?.enqueueLocal(
            ao3WorkId = ao3Id,
            title = work.title,
            sourceUrl = work.sourceUrl,
            force = true
        )
    }

    /**
     * [alreadyQueued] must be the same [SavedWork.isQueuedForLater] the caller's UI
     * already showed (e.g. to decide an "Add"/"Remove" label) — not re-derived here via
     * the precise [ReadingQueueRepository.isInSavedForLater] check, which can disagree
     * with the coarse flag for a work that's only in a *different* queue. Re-deriving
     * here previously let a "Remove from Saved for Later" label add the work instead,
     * because the label used the coarse flag while this function used the precise one.
     */
    fun toggleSavedForLaterOne(workId: String, alreadyQueued: Boolean) {
        val repo = queueRepository ?: return
        viewModelScope.launch {
            if (alreadyQueued) {
                repo.removeFromSavedForLater(workId)
            } else {
                runCatching { repo.addToSavedForLater(workId) }
            }
            queueRefreshTick.update { it + 1 }
        }
    }

    fun addToQueue(workId: String, queueId: String) {
        val queues = queueRepository ?: return
        viewModelScope.launch {
            runCatching { queues.addWork(queueId, workId, origin = QueueMembershipOrigin.manual) }
            queueRefreshTick.update { it + 1 }
        }
    }

    fun addToCollection(workId: String, collectionName: String) {
        viewModelScope.launch {
            runCatching { workRepository.addToCollection(workId, collectionName) }
        }
    }

    /**
     * Toggle a work's membership in an existing collection by id (checklist picker).
     * Prefer this over name-based [addToCollection] so renames/duplicates don't matter.
     */
    fun setCollectionMembership(workId: String, collectionId: String, member: Boolean) {
        viewModelScope.launch {
            runCatching {
                if (member) {
                    workRepository.addWorkToCollection(workId, collectionId)
                } else {
                    workRepository.removeFromCollection(workId, collectionId)
                }
            }
        }
    }

    fun createCollection(name: String, onCreated: (String) -> Unit = {}) {
        viewModelScope.launch {
            val created = runCatching { workRepository.createCollection(name) }.getOrNull()
            if (created != null) onCreated(created.id)
        }
    }

    fun createQueue(name: String, onCreated: (String) -> Unit = {}) {
        val queues = queueRepository ?: return
        viewModelScope.launch {
            val created = runCatching { queues.createQueue(name) }.getOrNull()
            queueRefreshTick.update { it + 1 }
            if (created != null) onCreated(created.id)
        }
    }

    /** Session reveal for an obscured mature card (Apple `PrivacyGate.reveal`). */
    fun revealWork(workId: String, activity: androidx.fragment.app.FragmentActivity? = null) {
        privacyGate.reveal(workId, activity)
    }

    /**
     * Apple `MatureRevealToggle`: session-only show/re-hide of every mature work,
     * shared app-wide via `PrivacyGate` — NOT a change to the persisted "Hide mature
     * content" setting.
     *
     * This used to call `settingsRepository.updateHideMatureContent`, which permanently
     * flipped that app-wide setting (surfaced in Settings, and gating Home/Search/
     * Browse too) from a single toolbar tap meant only to peek at one item for the
     * current session — a real behavioural mismatch from Apple's session-only toggle,
     * found in review and fixed here.
     */
    fun toggleRevealAll(activity: androidx.fragment.app.FragmentActivity? = null) {
        privacyGate.toggleRevealAll(activity)
    }

    // endregion

    /** Re-read queue summaries; LibraryScreen also refreshes the explicitly visible works. */
    suspend fun refresh() {
        val queues = queueRepository ?: return
        runCatching {
            queues.queuePreviews()
        }.onSuccess { readingQueues.value = it }
        deletedQueueCount.value = runCatching { queues.listRecentlyDeletedQueues().size }.getOrDefault(0)
    }

    private fun refreshQueues() {
        val queues = queueRepository ?: return
        viewModelScope.launch {
            runCatching {
                queues.queuePreviews()
            }.onSuccess { readingQueues.value = it }
            deletedQueueCount.value = runCatching {
                queues.listRecentlyDeletedQueues().size
            }.getOrDefault(0)
            queuesLoaded.value = true
        }
    }

    companion object {
        fun factory(
            repository: LibraryRepository,
            workRepository: WorkRepository,
            settingsRepository: SettingsRepository? = null,
            queueRepository: ReadingQueueRepository? = null,
            downloadQueue: DownloadQueue? = null,
            privacyGate: PrivacyGate = PrivacyGate(),
            readingLogDao: ReadingLogDao? = null
        ): ViewModelProvider.Factory =
            viewModelFactory {
                initializer {
                    LibraryViewModel(
                        repository,
                        workRepository,
                        settingsRepository,
                        queueRepository,
                        downloadQueue,
                        privacyGate,
                        readingLogDao
                    )
                }
            }
    }
}

private data class LibraryEmptyFacts(
    val liveWorkCount: Int,
    val deletedWorks: List<io.github.cidy02.kudos.core.model.SavedWork>,
    val deletedCollectionCount: Int,
    val deletedQueueCount: Int,
    val privacy: io.github.cidy02.kudos.core.model.PrivacySettings
) {
    /** iOS `hideMature && matureMode == .hide`. */
    val hideModeOn: Boolean
        get() = privacy.hideMatureContent &&
            privacy.matureContentMode == io.github.cidy02.kudos.core.model.MatureContentMode.Hide
}

private data class LibraryDashboardExtras(
    val queues: List<LibraryQueuePreview>,
    val recentlyDeletedCount: Int,
    val readingSessions: List<ReadingSessionEntity>,
    val readingSummaries: Map<String, WorkReadingSummary>,
    val historyGrouping: LibraryHistoryGrouping,
    val favoritePreferences: FavoritePreferences
)

private fun Set<String>.toggle(value: String): Set<String> {
    return if (value in this) this - value else this + value
}
