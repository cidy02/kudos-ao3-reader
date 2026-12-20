package io.github.cidy02.kudos.account

import androidx.lifecycle.ViewModel
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentWorkAuthor
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxBulkAction
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxBulkForm
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxFilterForm
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import io.github.cidy02.kudos.network.ao3.displayMessage

/**
 * State machine for Account › Activity › Inbox.
 *
 * Mirrors iOS `AO3InboxModel`: page load + filter + selection (current page only)
 * + fail-closed bulk actions that reload from AO3 on success (never local-mutate
 * read/unread). Work-author enrichment for role badges is progressive and never
 * blocks first paint.
 */
data class AccountInboxUiState(
    val phase: Phase = Phase.Idle,
    val items: List<AO3InboxItem> = emptyList(),
    val currentPage: Int = 1,
    val totalPages: Int = 1,
    val totalComments: Int? = null,
    val unreadCount: Int? = null,
    val bulkForm: AO3InboxBulkForm? = null,
    val filterForm: AO3InboxFilterForm? = null,
    val filterValues: Map<String, String> = emptyMap(),
    val isSelecting: Boolean = false,
    val selectedItemIds: Set<Long> = emptySet(),
    val isPerformingBulkAction: Boolean = false,
    val actionError: String? = null,
    val actionNotice: String? = null,
    /**
     * Work id → authors, from the library, the account's profile and then the work's page: at most
     * [InboxWorkAuthorsCache.CAPACITY], and only this account's and this session's.
     */
    val workAuthorsById: Map<Long, List<AO3CommentWorkAuthor>> = emptyMap(),
    val pageUrl: String? = null,
    val isShowingStaleCache: Boolean = false,
    /** A page that could not be read while another was on screen, and why (iOS `paginationFailed`). */
    val failedPage: Int? = null,
    val failedPageMessage: String? = null
) {
    enum class Phase {
        Idle,
        Loading,
        Loaded,
        Failed
    }

    val selectableItemIds: Set<Long>
        get() = items.mapNotNull { item ->
            if (item.bulkSelectionField != null) item.id else null
        }.toSet()

    val selectedItems: List<AO3InboxItem>
        get() = items.filter { it.id in selectedItemIds }

    /**
     * The filters of the page on screen, which light the pill: [filterValues] is what was asked
     * for, and a failed request would light its pill over the old rows (iOS
     * `currentFilterValues`; A59).
     */
    val currentFilterValues: Map<String, String>
        get() = filterForm?.selectedValues.orEmpty()

    val allCurrentPageSelected: Boolean
        get() = selectableItemIds.isNotEmpty() && selectableItemIds.all { it in selectedItemIds }

    val canSelectItems: Boolean
        get() = bulkForm != null && selectableItemIds.isNotEmpty()

    fun canPerformItemAction(action: AO3InboxBulkAction, item: AO3InboxItem): Boolean =
        item.id in selectableItemIds && bulkForm?.parameters(listOf(item), action) != null

    val canFilter: Boolean
        get() = filterForm != null
}

class AccountInboxViewModel(
    private val repository: AO3InboxRepository,
    private val workAuthors: InboxWorkAuthorsSource = InboxWorkAuthorsSource.None
) : ViewModel() {
    private val mutableState = MutableStateFlow(AccountInboxUiState())
    val uiState: StateFlow<AccountInboxUiState> = mutableState.asStateFlow()

    private var loadJob: Job? = null
    private var enrichmentJob: Job? = null
    private var bulkJob: Job? = null
    private val workAuthorsCache = InboxWorkAuthorsCache()
    /**
     * iOS `metadataRevision`: changes on every page that loads, so a pull to refresh or a page turn
     * may ask again for a work whose read failed, while one page asks for each work once.
     */
    private var metadataRevision = 0
    /** iOS `stoppedMetadataRevision`: a systemic failure stops this page's reads until the next page. */
    private var stoppedMetadataRevision: Int? = null

    init {
        load(page = 1, bypassCache = true)
        viewModelScope.launch {
            var first = true
            repository.sessionChanges.collect {
                if (first) { first = false; return@collect }
                loadJob?.cancel(); enrichmentJob?.cancel(); bulkJob?.cancel()
                mutableState.value = AccountInboxUiState()
                resetWorkAuthors()
                load(page = 1, bypassCache = true)
            }
        }
    }

    fun load(page: Int, bypassCache: Boolean = false): Job? {
        if (mutableState.value.isPerformingBulkAction) return null
        loadJob?.cancel()
        enrichmentJob?.cancel()
        val previous = mutableState.value
        loadJob = viewModelScope.launch {
            mutableState.update {
                it.copy(
                    phase = if (it.pageUrl == null) {
                        AccountInboxUiState.Phase.Loading
                    } else {
                        AccountInboxUiState.Phase.Loaded
                    },
                    actionError = null,
                    failedPage = null, failedPageMessage = null
                )
            }
            val filterForm = previous.filterForm
            val filterValues = previous.filterValues
            when (
                val result = repository.load(
                    page = page,
                    filterForm = filterForm,
                    filterValues = filterValues,
                    bypassCache = bypassCache
                )
            ) {
                is AO3Result.Success -> {
                    if (result.isStale && previous.pageUrl != null && bypassCache) {
                        mutableState.update { it.copy(phase = AccountInboxUiState.Phase.Loaded,
                            isShowingStaleCache = true, failedPage = page,
                            failedPageMessage = "Couldn't refresh your inbox. Showing the page already loaded.") }
                        return@launch
                    }
                    val pageData = result.value
                    mutableState.update {
                        it.copy(
                            phase = AccountInboxUiState.Phase.Loaded,
                            items = pageData.items,
                            currentPage = pageData.currentPage,
                            totalPages = pageData.totalPages,
                            totalComments = pageData.totalComments,
                            unreadCount = pageData.unreadCount,
                            bulkForm = pageData.bulkForm,
                            filterForm = pageData.filterForm,
                            filterValues = pageData.filterForm?.selectedValues
                                ?: it.filterValues,
                            isSelecting = false,
                            selectedItemIds = emptySet(),
                            pageUrl = pageData.pageUrl,
                            isShowingStaleCache = result.isStale,
                            actionError = null
                        )
                    }
                    metadataRevision += 1
                    // A kept copy means AO3 could not be reached: what this device knows is still
                    // shown, but no work reads go out to fail one by one.
                    startWorkContextEnrichment(pageData.items, readsWorks = !result.isStale)
                }
                is AO3Result.Failure -> {
                    mutableState.update {
                        // A page that failed while another was on screen does not take that one
                        // away: the reader lost page 1 because page 2 would not load (iOS T91-RF8).
                        // A session that ended still clears everything: nothing of it stays.
                        if (it.pageUrl != null && result.error != AO3Error.AuthenticationRequired) {
                            it.copy(phase = AccountInboxUiState.Phase.Loaded, failedPage = page,
                                failedPageMessage = result.error.displayMessage())
                        } else it.copy(phase = AccountInboxUiState.Phase.Failed,
                            items = emptyList(), bulkForm = null, filterForm = null,
                            isShowingStaleCache = false, actionError = result.error.displayMessage())
                    }
                }
            }
        }
        return loadJob
    }

    fun retry() {
        load(mutableState.value.currentPage, bypassCache = true)
    }

    suspend fun refresh() {
        val job = load(mutableState.value.currentPage, bypassCache = true) ?: return
        try { job.join() } finally { if (job.isActive) job.cancel() }
    }

    fun goToPage(page: Int) {
        load(page)
    }

    fun beginSelection() {
        val state = mutableState.value
        if (!state.canSelectItems || state.isPerformingBulkAction) return
        mutableState.update { it.copy(isSelecting = true) }
    }

    fun endSelection() {
        mutableState.update {
            it.copy(isSelecting = false, selectedItemIds = emptySet())
        }
    }

    fun toggleSelection(item: AO3InboxItem) {
        val state = mutableState.value
        if (state.isPerformingBulkAction) return
        if (item.id !in state.selectableItemIds) return
        mutableState.update {
            val next = it.selectedItemIds.toMutableSet()
            if (item.id in next) next.remove(item.id) else next.add(item.id)
            it.copy(selectedItemIds = next)
        }
    }

    fun toggleSelectAllCurrentPage() {
        val state = mutableState.value
        if (state.isPerformingBulkAction) return
        mutableState.update {
            it.copy(
                selectedItemIds = if (it.allCurrentPageSelected) {
                    emptySet()
                } else {
                    it.selectableItemIds
                }
            )
        }
    }

    fun applyFilter(fieldName: String, value: String) {
        applyFilters(mapOf(fieldName to value))
    }

    /** The sheet can outlive a login change, including a new session with the same username. */
    internal fun applyStagedFilters(values: Map<String, String>, openedIn: AO3PageCache.Scope) {
        if (openedIn == viewerScope()) applyFilters(values)
    }

    fun applyFilters(values: Map<String, String>) {
        val state = mutableState.value
        if (state.isPerformingBulkAction) return
        if (values.isEmpty()) return
        val fields = state.filterForm?.fields ?: return
        if (values.any { (name, value) ->
                fields.firstOrNull { it.name == name }
                    ?.options
                    ?.none { it.value == value } != false
            }
        ) {
            return
        }
        mutableState.update {
            it.copy(
                filterValues = it.filterValues + values,
                isSelecting = false,
                selectedItemIds = emptySet()
            )
        }
        load(page = 1, bypassCache = true)
    }

    fun clearActionError() {
        mutableState.update { it.copy(actionError = null) }
    }

    fun clearActionNotice() {
        mutableState.update { it.copy(actionNotice = null) }
    }

    fun canPerformItemAction(action: AO3InboxBulkAction, item: AO3InboxItem): Boolean =
        mutableState.value.canPerformItemAction(action, item)

    /** The session a confirmation is opened in, so its Confirm can be refused in another. */
    fun viewerScope(): AO3PageCache.Scope = repository.viewerScope()

    /** [openedIn]: the session a confirmation was shown in; a Confirm from another sends nothing (A59 review). */
    fun startItemAction(action: AO3InboxBulkAction, item: AO3InboxItem, openedIn: AO3PageCache.Scope? = null) {
        startAction(action, listOf(item), openedIn)
    }

    fun startBulkAction(
        action: AO3InboxBulkAction,
        openedIn: AO3PageCache.Scope? = null,
        items: List<AO3InboxItem>? = null
    ) {
        // A delete dialog passes the items it showed. Mark read and mark unread
        // pass none, and send whatever is selected now.
        startAction(action, items ?: mutableState.value.selectedItems, openedIn)
    }

    private fun startAction(action: AO3InboxBulkAction, items: List<AO3InboxItem>, openedIn: AO3PageCache.Scope? = null) {
        if (openedIn != null && openedIn != repository.viewerScope()) return
        val state = mutableState.value
        if (state.isPerformingBulkAction) return
        val form = state.bulkForm ?: return
        val referer = state.pageUrl ?: return
        if (items.isEmpty()) return
        if (!items.all { it.id in state.selectableItemIds }) return
        if (form.parameters(items, action) == null) return

        val expectedViewer = repository.viewerScope()
        bulkJob?.cancel()
        bulkJob = viewModelScope.launch {
            mutableState.update {
                it.copy(isPerformingBulkAction = true, actionError = null, actionNotice = null)
            }
            try {
                when (
                    val result = repository.performBulkAction(
                        action = action,
                        form = form,
                        items = items,
                        referer = referer,
                        expectedGeneration = expectedViewer.generation
                    )
                ) {
                    is AO3Result.Success -> {
                        if (repository.viewerScope() != expectedViewer) return@launch
                        mutableState.update {
                            it.copy(
                                isSelecting = false,
                                selectedItemIds = emptySet(),
                                isPerformingBulkAction = false,
                                actionNotice = result.value
                            )
                        }
                        // Reload from AO3 — never locally fake read/unread state.
                        reloadAfterWrite(state.currentPage)
                    }
                    is AO3Result.Failure -> {
                        if (repository.viewerScope() != expectedViewer) return@launch
                        mutableState.update {
                            it.copy(
                                isPerformingBulkAction = false,
                                actionError = result.error.displayMessage()
                            )
                        }
                    }
                }
            } catch (error: CancellationException) {
                if (repository.viewerScope() != expectedViewer) throw error
                // POST may have landed — do not silently retry.
                mutableState.update {
                    it.copy(
                        isPerformingBulkAction = false,
                        actionError =
                            "Couldn't confirm this posted — reload to check AO3's current state."
                    )
                }
                throw error
            } catch (error: Exception) {
                if (repository.viewerScope() != expectedViewer) return@launch
                mutableState.update {
                    it.copy(
                        isPerformingBulkAction = false,
                        actionError = error.message
                            ?: "Couldn't confirm this posted — reload to check AO3's current state."
                    )
                }
            } finally {
                if (repository.viewerScope() == expectedViewer) {
                    mutableState.update { it.copy(isPerformingBulkAction = false) }
                }
            }
        }
    }

    private suspend fun reloadAfterWrite(page: Int) {
        val state = mutableState.value
        when (
            val result = repository.load(
                page = page,
                filterForm = state.filterForm,
                filterValues = state.filterValues,
                bypassCache = true
            )
        ) {
            is AO3Result.Success -> {
                val pageData = result.value
                mutableState.update {
                    it.copy(
                        phase = AccountInboxUiState.Phase.Loaded,
                        items = pageData.items,
                        currentPage = pageData.currentPage,
                        totalPages = pageData.totalPages,
                        totalComments = pageData.totalComments,
                        unreadCount = pageData.unreadCount,
                        bulkForm = pageData.bulkForm,
                        filterForm = pageData.filterForm,
                        filterValues = pageData.filterForm?.selectedValues ?: it.filterValues,
                        pageUrl = pageData.pageUrl,
                        isShowingStaleCache = result.isStale
                    )
                }
                metadataRevision += 1
                startWorkContextEnrichment(pageData.items, readsWorks = !result.isStale)
            }
            is AO3Result.Failure -> {
                mutableState.update {
                    it.copy(phase = AccountInboxUiState.Phase.Failed, items = emptyList(),
                        bulkForm = null, filterForm = null, isShowingStaleCache = false,
                        actionError = result.error.displayMessage())
                }
            }
        }
    }

    private fun resetWorkAuthors() {
        enrichmentJob?.cancel()
        workAuthorsCache.clear()
        metadataRevision = 0
        stoppedMetadataRevision = null
    }

    /**
     * iOS `AO3InboxModel.enrichVisibleWorkContexts`: the distinct works of the page on screen,
     * what this device knows first (library, then the account's cached profile), then the rest
     * one after another. Each read takes one slot of the shared client's coordinator, which
     * paces it; it is not wrapped in a second one. One missing work does not stop the rest; any
     * other failure stops the page, and a session change makes every answer inert.
     */
    private fun startWorkContextEnrichment(items: List<AO3InboxItem>, readsWorks: Boolean = true) {
        enrichmentJob?.cancel()
        val workIds = uniqueWorkIds(items.mapNotNull { it.workId })
        if (workIds.isEmpty()) return
        val expected = repository.viewerScope()
        if (expected.viewer.isNullOrBlank()) return
        workAuthorsCache.use(expected)
        val revision = metadataRevision
        enrichmentJob = viewModelScope.launch {
            val known = try {
                workAuthors.known(workIds)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                emptyMap()
            }
            if (repository.viewerScope() != expected) return@launch
            known.forEach { (workId, authors) ->
                if (workId in workIds && authors.isNotEmpty()) workAuthorsCache.seed(workId, authors)
            }
            publishWorkAuthors()
            if (!readsWorks || stoppedMetadataRevision == revision) return@launch

            for (workId in workIds) {
                if (repository.viewerScope() != expected) return@launch
                if (workAuthorsCache[workId]?.isNotEmpty() == true) continue
                // Remember the attempt before the read; a cancelled one is forgotten again.
                if (!workAuthorsCache.markAttempted(workId, revision)) continue
                val result = try {
                    workAuthors.load(workId)
                } catch (error: CancellationException) {
                    if (repository.viewerScope() == expected) workAuthorsCache.forgetAttempt(workId, revision)
                    throw error
                } catch (_: Exception) {
                    if (repository.viewerScope() == expected) stoppedMetadataRevision = revision
                    return@launch
                }
                if (repository.viewerScope() != expected) return@launch
                when (result) {
                    is AO3Result.Success -> {
                        workAuthorsCache.store(workId, result.value)
                        publishWorkAuthors()
                    }
                    is AO3Result.Failure -> when (result.error) {
                        // A deleted or hidden work must not keep the later ones from their badge.
                        AO3Error.NotFound -> continue
                        // The session ended: its change resets the Inbox and this cache.
                        AO3Error.AuthenticationRequired -> return@launch
                        // Offline, rate limits, the CDN and parser drift hit the whole page.
                        else -> {
                            stoppedMetadataRevision = revision
                            return@launch
                        }
                    }
                }
            }
        }
    }

    private fun publishWorkAuthors() {
        val snapshot = workAuthorsCache.snapshot()
        mutableState.update { it.copy(workAuthorsById = snapshot) }
    }

    fun workAuthorsFor(item: AO3InboxItem): List<AO3CommentWorkAuthor> {
        val workId = item.workId ?: return emptyList()
        return mutableState.value.workAuthorsById[workId].orEmpty()
    }

    companion object {
        /** iOS `AO3InboxModel.uniqueWorkIDs`: each work once, in the order the page shows them. */
        internal fun uniqueWorkIds(workIds: List<Long>): List<Long> = workIds.distinct()

        fun factory(
            repository: AO3InboxRepository,
            workAuthors: InboxWorkAuthorsSource
        ): ViewModelProvider.Factory {
            return object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T {
                    return AccountInboxViewModel(
                        repository = repository,
                        workAuthors = workAuthors
                    ) as T
                }
            }
        }
    }
}
