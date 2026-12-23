package io.github.cidy02.kudos.search

import io.github.cidy02.kudos.app.DebugShotEffect
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.flowOf
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.core.model.PrivacySettings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Label
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.cidy02.kudos.app.LocalSearchExit
import io.github.cidy02.kudos.app.LocalShellOverlayState
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchFilters
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchSort
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.search.LastSeenKudosStore
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanking
import io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment
import io.github.cidy02.kudos.ui.components.SensitiveWorkRow
import io.github.cidy02.kudos.ui.components.withoutHiddenRemote
import io.github.cidy02.kudos.ui.components.GlassFieldBar
import io.github.cidy02.kudos.ui.components.AO3ResultsLayout
import io.github.cidy02.kudos.ui.components.AO3ResultWorkRow
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.components.WorkBulkActionBar
import io.github.cidy02.kudos.ui.components.rememberRemoteWorkSelection
import io.github.cidy02.kudos.ui.components.rememberStoredBool
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.compactCount
import io.github.cidy02.kudos.ui.subject.cardRow
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.works.CanonicalWork
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkTags
import kotlinx.coroutines.launch
import androidx.compose.runtime.rememberCoroutineScope

/** A page of a search as one line of saved state: the page, then the filters as saved searches store them. */
internal object KeptSearch {
    fun write(page: Int, filters: AO3SearchFilters): String = "$page\n${SearchFiltersCodec.encode(filters)}"
    fun read(saved: String): Pair<Int, AO3SearchFilters>? {
        val page = saved.substringBefore('\n').toIntOrNull() ?: return null
        return SearchFiltersCodec.decode(saved.substringAfter('\n', "")).takeIf { it.isSearchable }?.let { page to it }
    }
}

sealed interface SearchUiState {
    data object Idle : SearchUiState
    data object Loading : SearchUiState
    data class Results(
        val page: AO3SearchPage,
        val works: List<CanonicalWork>,
        val sessionGeneration: Int = 0
    ) : SearchUiState
    data class Error(
        val error: AO3Error,
        val page: Int,
        val stale: Results? = null
    ) : SearchUiState
}

@Composable
fun SearchScreen(
    onOpenWork: (AO3WorkSummary) -> Unit,
    repository: AO3SearchRepository = remember { AO3SearchRepository() },
    savedSearchRepository: SavedSearchRepository? = null,
    workRepository: WorkRepository? = null,
    settingsRepository: SettingsRepository? = null,
    privacyGate: io.github.cidy02.kudos.app.PrivacyGate = io.github.cidy02.kudos.app.PrivacyGate(),
    onOpenUrl: ((String) -> Unit)? = null,
    fandomCatalogCache: FandomCatalogCache? = null,
    workImporter: WorkImporter? = null,
    queueRepository: ReadingQueueRepository? = null,
    downloadQueue: DownloadQueue? = null,
    onOpenCollection: (String) -> Unit = {},
    onFilterLibraryFandom: (String) -> Unit = {},
    onFilterLibraryTag: (String) -> Unit = {},
    onOpenSeries: ((String) -> Unit)? = null,
    sessionGeneration: StateFlow<Int>? = null
) {
    val appContext = LocalContext.current.applicationContext
    val kudosStore = remember(appContext) {
        SharedPreferencesKudosStringStore(
            appContext.getSharedPreferences(
                LastSeenKudosStore.PREFS_NAME,
                android.content.Context.MODE_PRIVATE
            )
        )
    }
    val viewModel: SearchViewModel = viewModel(
        factory = SearchViewModel.factory(
            repository, savedSearchRepository, workRepository,
            concealedWorks = combine(
                settingsRepository?.settings?.map { it.privacy } ?: flowOf(PrivacySettings()),
                privacyGate.state
            ) { privacy, reveal ->
                { work: SavedWork -> LibraryPrivacy.isConcealed(work, privacy, reveal) }
            },
            kudosStore = kudosStore,
            sessionGeneration = { sessionGeneration?.value ?: 0 }
        )
    )
    // The Library's blur, for the matches that come from the reader's own library. Until the
    // setting has been read the default applies, which blurs.
    val privacy by remember(settingsRepository) {
        settingsRepository?.settings?.map { it.privacy } ?: flowOf(PrivacySettings())
    }.collectAsState(initial = PrivacySettings())
    val reveal by privacyGate.state.collectAsState()
    val activity = androidx.activity.compose.LocalActivity.current as? androidx.fragment.app.FragmentActivity
    val filters by viewModel.filters.collectAsState()
    val previousKudos by viewModel.previousKudos.collectAsState()
    val state by viewModel.state.collectAsState()
    val savedSearches by viewModel.savedSearches.collectAsState()
    val computedLocalMatches by viewModel.localMatches.collectAsState()
    val isPaging by viewModel.isPaging.collectAsState()

    // The search on screen, through the app's process being killed: Search came back with its
    // field empty and its results gone. Kept as saved state, and read once more on return, as
    // every other page reads its own address again. A search never run is never read.
    var kept by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(viewModel) {
        val saved = kept?.let(KeptSearch::read)
        if (saved != null && viewModel.state.value is SearchUiState.Idle) {
            viewModel.updateFilters(saved.second)
            viewModel.runSearch(saved.first, saved.second)
        }
        var settled = saved == null
        viewModel.state.collect { now ->
            if (now !is SearchUiState.Idle) settled = true
            if (now is SearchUiState.Results) kept = KeptSearch.write(now.page.currentPage, viewModel.resultFilters)
            else if (now is SearchUiState.Idle && settled) kept = null
        }
    }

    val remoteSelection = rememberRemoteWorkSelection()
    var localSelecting by remember { mutableStateOf(false) }
    var localSelection by remember { mutableStateOf<Set<String>>(emptySet()) }
    var showFilterSheet by remember { mutableStateOf(false) }
    var showSaveSheet by remember { mutableStateOf(false) }
    var saveName by remember { mutableStateOf("") }
    DebugShotEffect("search") { name ->
        if (name == "savesearch") {
            val demoFilters = AO3SearchFilters(fandom = "Doctor Who")
            viewModel.updateFilters(demoFilters)
            saveName = defaultSavedSearchName(demoFilters)
            showSaveSheet = true
        }
        showFilterSheet = true
    }
    var pendingDeleteCollection by remember { mutableStateOf<io.github.cidy02.kudos.core.model.WorkCollection?>(null) }
    var localActionError by remember { mutableStateOf<String?>(null) }
    var expandAllCards by remember { mutableStateOf(false) }
    var moreExpanded by remember { mutableStateOf(false) }
    var showsSummaries by rememberStoredBool("search.showSummaries", default = true)
    val scope = rememberCoroutineScope()
    val exitSearch = LocalSearchExit.current
    val overlay = LocalShellOverlayState.current
    val activeFilters = remember(filters) { activeFilterCount(filters) }
    val query = filters.query.trim()
    val showsLocal = state is SearchUiState.Idle && query.isNotEmpty()

    // Search is a destination in the navigation bar, so the bar stays, as on every tab. It
    // hides only while works are being selected, as in the Library.
    val selecting = remoteSelection.isSelecting || localSelecting
    DisposableEffect(selecting) {
        overlay.hidesTabBar = selecting
        onDispose { overlay.hidesTabBar = false }
    }

    LaunchedEffect(fandomCatalogCache) {
        val loaded = fandomCatalogCache?.load().orEmpty()
        viewModel.setCatalogFandoms(loaded.values.flatMap { it.fandoms })
    }
    LaunchedEffect(showsLocal) {
        if (!showsLocal) {
            localSelecting = false
            localSelection = emptySet()
        }
    }

    val savedWorks by (workRepository?.observeSavedWorks()
        ?: kotlinx.coroutines.flow.emptyFlow<List<SavedWork>>())
        .collectAsState(initial = emptyList())
    var userTagNames by remember { mutableStateOf<List<String>>(emptyList()) }
    LaunchedEffect(workRepository) {
        userTagNames = workRepository?.allUserTags()?.map { it.normalizedName }.orEmpty()
    }
    // Not from a work Hide Mature covers, in Blur as in Hide: its tags were offered in the filter
    // (audit A38; iOS `worksExposingMetadata`, T-622/T-624).
    val localTagSuggestions = remember(savedWorks, userTagNames, privacy, reveal) {
        collectLocalTagSuggestions(LibraryPrivacy.worksExposingMetadata(savedWorks, privacy, reveal), userTagNames)
    }
    // The debounced matches, rechecked against the gate on screen now: right after a relock the
    // snapshot still holds what was matched while a work was revealed (iOS `SearchView.localWorks`
    // and `localChips`, T-634).
    val localMatches = remember(computedLocalMatches, savedWorks, privacy, reveal) {
        computedLocalMatches.exposableNow(savedWorks) { LibraryPrivacy.isConcealed(it, privacy, reveal) }
    }
    val selectedLocalCount = localMatches.works.count { it.id in localSelection }

    fun leaveSelection() {
        remoteSelection.exit()
        localSelecting = false
        localSelection = emptySet()
    }

    val tagRequestTick by SearchTagRequests.tick.collectAsState()
    LaunchedEffect(tagRequestTick) {
        SearchTagRequests.take()?.let { request ->
            leaveSelection()
            viewModel.searchTag(request.field, request.value, request.isFreshTabJump)
        }
    }

    fun goBack() {
        if (remoteSelection.isSelecting) {
            remoteSelection.exit()
            return
        }
        if (localSelecting) {
            localSelecting = false
            localSelection = emptySet()
            return
        }
        if (!viewModel.goBack()) exitSearch?.invoke()
    }

    BackHandler(enabled = !showFilterSheet && !showSaveSheet) { goBack() }

    fun submitQuery() {
        val url = SearchUrlEntry.normalize(filters.query)
        if (url != null && onOpenUrl != null) {
            onOpenUrl(url)
            viewModel.updateFilters(filters.copy(query = ""))
            return
        }
        leaveSelection()
        viewModel.runSearch()
    }

    fun commitSavedSearch() {
        val name = saveName.trim()
        if (name.isEmpty()) return
        viewModel.saveCurrentSearch(name)
        showSaveSheet = false
        saveName = ""
    }


    val errorState = state as? SearchUiState.Error
    val resultsState = (state as? SearchUiState.Results) ?: errorState?.stale
    val resultFilters = viewModel.resultFilters
    val resultsPalette = resultsPalette(resultsState, resultFilters)
    val session = sessionGeneration?.collectAsState()?.value ?: 0
    val rankTop = remember(session, resultsState != null, resultFilters.copy(loadedWorksRanking = LoadedWorksRanking())) {
        RankTopSearchPages()
    }
    val currentPage = resultsState?.page
    val canUsePageForRanking = resultsState?.sessionGeneration == session
    val rankablePage = currentPage.takeIf { canUsePageForRanking && errorState == null }
    LaunchedEffect(rankTop, rankablePage) {
        rankablePage?.let(rankTop::record)
    }
    val rankedWorks = rankTop.rankedWorks
    val startRanking: (() -> Unit)? = if (currentPage == null) null else {
        { scope.launch { rankTop.rank(currentPage) } }
    }
    val visibleWorks = rankedWorks?.map { CanonicalWork(local = null, remote = it) } ?: resultsState?.works.orEmpty()
    val selectingRemote = remoteSelection.isSelecting && resultsState != null
    val selectingLocal = localSelecting && showsLocal

    Column(
        modifier = Modifier
            .fillMaxSize()
            .then(
                if (resultsState != null && resultsPalette != null) {
                    Modifier.subjectScreenWash(resultsPalette, 600.dp)
                } else {
                    Modifier
                }
            )
    ) {
        SearchChrome(
            filters = filters,
            activeFilters = activeFilters,
            query = filters.query,
            onQueryChange = { viewModel.updateFilters(filters.copy(query = it)) },
            onClearQuery = { viewModel.clearQuery() },
            onSubmit = ::submitQuery,
            onBack = ::goBack,
            onOpenFilters = { showFilterSheet = true },
            onClearFilters = {
                leaveSelection()
                viewModel.clearFilters()
            },
            showMore = (resultsState != null && resultsState.works.isNotEmpty()) ||
                (showsLocal && localMatches.works.isNotEmpty()),
            moreExpanded = moreExpanded,
            onMoreExpanded = { moreExpanded = it },
            expandAllCards = expandAllCards,
            showExpand = resultsState != null && resultsState.works.isNotEmpty(),
            onToggleExpand = { expandAllCards = !expandAllCards },
            summariesShown = showsSummaries,
            onToggleSummaries = { showsSummaries = !showsSummaries },
            onRankTop = startRanking,
            canRankTop = currentPage != null && currentPage.totalPages > 1 &&
                canUsePageForRanking && !isPaging && errorState == null && !rankTop.isRunning,
            onSelect = {
                if (resultsState != null && resultsState.works.isNotEmpty()) {
                    remoteSelection.enter()
                } else {
                    localSelecting = true
                    localSelection = emptySet()
                }
            },
            selectionTitle = when {
                selectingRemote -> selectionTitle(remoteSelection.count)
                selectingLocal -> selectionTitle(selectedLocalCount)
                else -> null
            },
            allSelected = when {
                selectingRemote -> {
                    val works = visibleWorks
                    works.isNotEmpty() && remoteSelection.count == works.size
                }
                selectingLocal -> localMatches.works.isNotEmpty() &&
                    selectedLocalCount == localMatches.works.size
                else -> false
            },
            onToggleSelectAll = {
                if (selectingRemote && resultsState != null) {
                    remoteSelection.toggleSelectAll(visibleWorks.map { it.remote.id })
                } else if (selectingLocal) {
                    localSelection = if (selectedLocalCount == localMatches.works.size) {
                        emptySet()
                    } else {
                        localMatches.works.mapTo(linkedSetOf()) { it.id }
                    }
                }
            }
        )

        Box(Modifier.weight(1f).fillMaxWidth()) {
            when {
                showsLocal -> LocalMatchesList(
                    query = query,
                    matches = localMatches,
                    isObscured = { work ->
                        LibraryPrivacy.visibility(work, privacy, reveal) == LibraryPrivacyVisibility.Obscured
                    },
                    onReveal = { id -> privacyGate.reveal(id, activity) },
                    selecting = localSelecting,
                    selection = localSelection,
                    onToggle = { id ->
                        localSelection = if (id in localSelection) localSelection - id else localSelection + id
                    },
                    onSelect = { id ->
                        localSelecting = true
                        localSelection = setOf(id)
                    },
                    onOpenWork = { onOpenWork(it.toRemoteSummary()) },
                    onSearchAo3 = {
                        leaveSelection()
                        viewModel.runSearch()
                    },
                    onSearchFandom = { name ->
                        leaveSelection()
                        viewModel.searchFandom(name)
                    },
                    onFilterLibraryFandom = onFilterLibraryFandom,
                    onFilterLibraryTag = onFilterLibraryTag,
                    onOpenCollection = onOpenCollection,
                    onDeleteCollection = { pendingDeleteCollection = it }
                )
                state is SearchUiState.Loading -> SearchSkeletonList()
                resultsState != null -> {
                    val page = resultsState.page
                    val palette = resultsPalette ?: LocalKudosTokens.current.scopePalette
                    AO3ResultsLayout(
                        page = page,
                        palette = palette,
                        pagingEnabled = !isPaging,
                        modifier = Modifier.fillMaxSize(),
                        onPage = {
                            rankTop.leaveRanking()
                            remoteSelection.exit()
                            viewModel.loadPage(it)
                        }
                    ) {
                        SearchResultsList(
                            works = visibleWorks,
                            page = page,
                            filters = resultFilters,
                            rankedCount = rankedWorks?.size,
                            rankStatus = rankTop.status,
                            error = errorState?.error,
                            onRetry = { viewModel.retry() },
                            previousKudos = previousKudos,
                            expandAll = expandAllCards,
                            showsSummaries = showsSummaries,
                            selecting = remoteSelection.isSelecting,
                            isSelected = { remoteSelection.isSelected(it) },
                            onToggleSelection = { remoteSelection.toggle(it) },
                            onOpenWork = onOpenWork,
                            onOpenSeries = onOpenSeries,
                            onTagClick = { field, tag ->
                                remoteSelection.exit()
                                viewModel.searchTag(field, tag)
                            },
                            onEditFilters = { showFilterSheet = true },
                            onSortSelected = { sort ->
                                remoteSelection.exit()
                                val next = filters.withSort(sort)
                                viewModel.updateFilters(next)
                                viewModel.runSearch(searchFilters = next)
                            },
                            onRefresh = {
                                rankTop.leaveRanking()
                                viewModel.refreshCurrentPage()
                            }
                        )
                    }
                }
                errorState != null -> SearchFailed(
                    message = errorState.error.displayMessage(),
                    onRetry = { viewModel.retry() }
                )
                savedSearches.isNotEmpty() -> SavedSearchesList(
                    savedSearches = savedSearches,
                    subtitleFor = { saved ->
                        savedSearchRepository?.filtersOf(saved)?.let(::savedSearchSubtitle)
                    },
                    onRun = {
                        leaveSelection()
                        viewModel.runSavedSearch(it)
                    },
                    onDelete = { viewModel.deleteSavedSearch(it.id) }
                )
                else -> SearchPrompt()
            }
        }

        if (selectingLocal && workRepository != null) {
            val selectedWorks = localMatches.works.filter { it.id in localSelection }
            WorkBulkActionBar(
                selectedWorks = selectedWorks,
                workRepository = workRepository,
                workImporter = workImporter,
                queueRepository = queueRepository,
                downloadQueue = downloadQueue,
                onDeleted = {
                    localSelecting = false
                    localSelection = emptySet()
                },
                onDone = {
                    localSelecting = false
                    localSelection = emptySet()
                }
            )
        }
        if (workImporter != null && resultsState != null) {
            io.github.cidy02.kudos.ui.components.RemoteWorkSelectionActions(
                remoteSelection, visibleWorks.map { it.remote }, workImporter, queueRepository)
        }
    }

    val context = LocalContext.current
    pendingDeleteCollection?.let { collection ->
        io.github.cidy02.kudos.ui.components.DestructiveConfirmation(
            show = true, title = "Delete “${collection.name}”?",
            text = "Kudos will move this collection to Recently Deleted for 90 days. Its works will stay in your Library.",
            confirmText = "Delete", confirmBeforeDelete = true,
            onConfirm = {
                pendingDeleteCollection = null
                scope.launch {
                    try {
                        workRepository?.softDeleteCollection(collection.id)
                        viewModel.refreshLocalCollections()
                    } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
                    catch (failure: Exception) { localActionError = failure.message ?: "The collection couldn't be deleted." }
                }
            }, onDismissRequest = { pendingDeleteCollection = null })
    }
    localActionError?.let { message ->
        androidx.compose.material3.AlertDialog(onDismissRequest = { localActionError = null },
            title = { Text("Action Failed") }, text = { Text(message) },
            confirmButton = { TextButton(onClick = { localActionError = null }) { Text("OK") } })
    }
    val autocompleteRepository = remember {
        (context.applicationContext as? io.github.cidy02.kudos.KudosApplication)
            ?.container?.tagAutocompleteRepository
    }
    if (showFilterSheet) {
        SearchFilterSheet(
            fandomContext = AO3SearchFilters.commaSeparatedValues(filters.fandom),
            localTagSuggestions = localTagSuggestions,
            filters = filters,
            onFiltersChange = { viewModel.updateFilters(it) },
            onApply = {
                showFilterSheet = false
                leaveSelection()
                viewModel.applyFilters()
            },
            ranksLoadedWorks = true,
            onClear = { viewModel.clearFilters() },
            onDismiss = { showFilterSheet = false; viewModel.discardFilterEdits() },
            onSave = if (savedSearchRepository != null) {
                {
                    // Over the filter sheet, which stays open, as on iOS: closing it here
                    // skipped `discardFilterEdits`, so the next page tap ran unapplied edits.
                    saveName = defaultSavedSearchName(filters)
                    showSaveSheet = true
                }
            } else {
                null
            },
            autocompleteRepository = autocompleteRepository,
            opensHalfHeight = true
        )
    }
    if (showSaveSheet) {
        SaveSearchSheet(
            filters = filters,
            name = saveName,
            onNameChange = { saveName = it },
            onSave = ::commitSavedSearch,
            onDismiss = {
                showSaveSheet = false
                saveName = ""
            }
        )
    }
}

private fun selectionTitle(count: Int): String =
    if (count == 0) "Select Works" else "$count Selected"

@Composable
private fun resultsPalette(results: SearchUiState.Results?, filters: AO3SearchFilters): SubjectPalette? {
    if (results == null) return null
    val tokens = LocalKudosTokens.current
    val subject = results.page.summary
        ?.completing(
            subject = filters.searchSubject().text,
            page = results.page.currentPage,
            onPageCount = results.works.size
        )
        ?.subject
    return if (subject.isNullOrBlank()) {
        tokens.scopePalette
    } else {
        SubjectPalette.fromHue(HomeFacts.coverHue(subject), tokens.theme)
    }
}

@Composable
private fun SearchChrome(
    filters: AO3SearchFilters,
    activeFilters: Int,
    query: String,
    onQueryChange: (String) -> Unit,
    onClearQuery: () -> Unit,
    onSubmit: () -> Unit,
    onBack: () -> Unit,
    onOpenFilters: () -> Unit,
    onClearFilters: () -> Unit,
    showMore: Boolean,
    moreExpanded: Boolean,
    onMoreExpanded: (Boolean) -> Unit,
    expandAllCards: Boolean,
    showExpand: Boolean,
    onToggleExpand: () -> Unit,
    summariesShown: Boolean,
    onToggleSummaries: () -> Unit,
    onRankTop: (() -> Unit)?,
    canRankTop: Boolean,
    onSelect: () -> Unit,
    selectionTitle: String?,
    allSelected: Boolean,
    onToggleSelectAll: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        ToolbarCircleButton(onClick = onBack, accessibilityName = "Back") {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null)
        }
        if (selectionTitle != null) {
            Text(
                text = selectionTitle,
                modifier = Modifier
                    .weight(1f)
                    .padding(horizontal = 8.dp),
                color = tokens.primaryInk,
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            TextButton(onClick = onToggleSelectAll) {
                Text(if (allSelected) "Deselect All" else "Select All")
            }
        } else {
            GlassFieldBar(
                text = query,
                onTextChange = onQueryChange,
                placeholder = "Library and AO3",
                onSubmit = onSubmit,
                modifier = Modifier.weight(1f),
                leading = {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = null,
                        tint = tokens.secondaryInk,
                        modifier = Modifier.size(14.dp)
                    )
                },
                trailing = {
                    if (query.isNotEmpty()) {
                        IconButton(onClick = onClearQuery, modifier = Modifier.size(28.dp)) {
                            Icon(
                                imageVector = Icons.Filled.Cancel,
                                contentDescription = "Clear",
                                tint = tokens.secondaryInk,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                    }
                }
            )
            FilterButton(
                filtersActive = filters.hasActiveFilters,
                onClick = onOpenFilters,
                badgeCount = activeFilters,
                onClearFilters = onClearFilters
            )
            if (showMore) {
                Box {
                    IconButton(onClick = { onMoreExpanded(true) }) {
                        Icon(
                            imageVector = Icons.Filled.MoreVert,
                            contentDescription = "More",
                            tint = tokens.primaryInk
                        )
                    }
                    DropdownMenu(expanded = moreExpanded, onDismissRequest = { onMoreExpanded(false) }) {
                        io.github.cidy02.kudos.ui.components.MatureWorkMenuItem { onMoreExpanded(false) }
                        DropdownMenuItem(
                            text = { Text("Select") },
                            onClick = {
                                onMoreExpanded(false)
                                onSelect()
                            }
                        )
                        if (showExpand) {
                            SearchSummariesMenuItem(summariesShown) {
                                onMoreExpanded(false)
                                onToggleSummaries()
                            }
                            DropdownMenuItem(
                                text = { Text(if (expandAllCards) "Collapse All Cards" else "Expand All Cards") },
                                onClick = {
                                    onMoreExpanded(false)
                                    onToggleExpand()
                                }
                            )
                            if (onRankTop != null) {
                                DropdownMenuItem(
                                    text = { Text("Rank Top 100") }, enabled = canRankTop,
                                    onClick = {
                                        onMoreExpanded(false)
                                        onRankTop()
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchPrompt() {
    val tokens = LocalKudosTokens.current
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(
            imageVector = Icons.Outlined.Search,
            contentDescription = null,
            tint = tokens.secondaryInk,
            modifier = Modifier.size(40.dp)
        )
        Text(
            text = "Search Kudos",
            color = tokens.primaryInk,
            fontSize = 20.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(top = 8.dp)
        )
        Text(
            text = "Search your Library or AO3 by title, author, or tag. " +
                "You can browse fandoms and categories in the Browse tab.",
            color = tokens.secondaryInk,
            fontSize = 15.sp,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 6.dp)
        )
    }
}

@Composable
private fun SearchFailed(message: String, onRetry: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(
            text = "Search failed",
            color = tokens.primaryInk,
            fontSize = 20.sp,
            fontWeight = FontWeight.SemiBold
        )
        Text(
            text = message,
            color = tokens.secondaryInk,
            fontSize = 15.sp,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 6.dp)
        )
        TextButton(onClick = onRetry, modifier = Modifier.padding(top = 8.dp)) {
            Text("Try Again")
        }
    }
}

@Composable
private fun SearchEmpty(query: String) {
    val tokens = LocalKudosTokens.current
    val detail = query.trim().let { text ->
        if (text.isEmpty()) "No results." else "No results for “$text”."
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 32.dp, vertical = 48.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("No Results", color = tokens.primaryInk, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        Text(detail, color = tokens.secondaryInk, fontSize = 15.sp, textAlign = TextAlign.Center)
    }
}

@Composable
private fun SearchSkeletonList() {
    io.github.cidy02.kudos.ui.subject.SubjectSkeletonList("Loading search results", count = 7)
}

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
internal fun SavedSearchesList(
    savedSearches: List<SavedSearch>,
    subtitleFor: (SavedSearch) -> String?,
    onRun: (SavedSearch) -> Unit,
    onDelete: (SavedSearch) -> Unit
) {
    val tokens = LocalKudosTokens.current
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        item {
            // iOS: a plain list's section header, in title case (A70).
            Text(
                "Saved Searches",
                color = tokens.secondaryInk,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp).semantics { heading() }
            )
        }
        items(savedSearches, key = { it.id }) { saved ->
            val subtitle = subtitleFor(saved)
            var menu by remember(saved.id) { mutableStateOf(false) }
            val dismissState = androidx.compose.material3.rememberSwipeToDismissBoxState(
                confirmValueChange = { value ->
                    if (value == androidx.compose.material3.SwipeToDismissBoxValue.EndToStart) onDelete(saved)
                    false
                }
            )
            Box(Modifier.padding(horizontal = 16.dp)) {
                androidx.compose.material3.SwipeToDismissBox(
                    state = dismissState,
                    enableDismissFromStartToEnd = false,
                    backgroundContent = {
                        if (dismissState.dismissDirection == androidx.compose.material3.SwipeToDismissBoxValue.EndToStart) {
                            Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.error),
                                contentAlignment = Alignment.CenterEnd) {
                                Icon(Icons.Outlined.Delete, "Delete saved search", tint = MaterialTheme.colorScheme.onError,
                                    modifier = Modifier.padding(16.dp))
                            }
                        }
                    }
                ) {
                    Row(
                        // iOS draws a saved search as a `.cardRow()` (A70: a grey panel here).
                        modifier = Modifier.fillMaxWidth()
                            .cardRow()
                            .combinedClickable(onClick = { onRun(saved) },
                                onLongClickLabel = "Delete saved search", onLongClick = { menu = true })
                            .semantics {
                                customActions = listOf(androidx.compose.ui.semantics.CustomAccessibilityAction("Delete saved search") {
                                    onDelete(saved); true
                                })
                            }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(saved.name, color = tokens.primaryInk, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (!subtitle.isNullOrBlank()) Text(subtitle, color = tokens.secondaryInk, fontSize = 12.sp,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                androidx.compose.material3.DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    androidx.compose.material3.DropdownMenuItem(text = { Text("Delete saved search") },
                        leadingIcon = { Icon(Icons.Outlined.Delete, null) },
                        onClick = { menu = false; onDelete(saved) })
                }
            }
        }
        item {
            Text(
                text = "Search above for works in your Library or on AO3. " +
                    "To explore by fandom, use the Browse tab.",
                color = tokens.secondaryInk,
                fontSize = 12.sp,
                modifier = Modifier.padding(horizontal = SubjectMetrics.gutter, vertical = 8.dp)
            )
        }
    }
}

@Composable
private fun LocalMatchesList(
    query: String,
    matches: SearchLocalMatches,
    isObscured: (SavedWork) -> Boolean,
    onReveal: (String) -> Unit,
    selecting: Boolean,
    selection: Set<String>,
    onToggle: (String) -> Unit,
    onSelect: (String) -> Unit,
    onOpenWork: (SavedWork) -> Unit,
    onSearchAo3: () -> Unit,
    onSearchFandom: (String) -> Unit,
    onFilterLibraryFandom: (String) -> Unit,
    onFilterLibraryTag: (String) -> Unit,
    onOpenCollection: (String) -> Unit,
    onDeleteCollection: (io.github.cidy02.kudos.core.model.WorkCollection) -> Unit
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        item {
            SectionRuleHeader(title = "Archive of Our Own", modifier = Modifier.padding(top = 8.dp))
            MatchRow(
                icon = Icons.Outlined.Search,
                title = "Search AO3 for “$query”",
                onClick = onSearchAo3
            )
        }
        if (matches.works.isNotEmpty()) {
            item { SectionRuleHeader(title = "In Your Library", modifier = Modifier.padding(top = 8.dp)) }
            items(matches.works, key = { it.id }) { work ->
                val selected = work.id in selection
                val environment = io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment.current
                if (!selecting && environment != null) {
                    Box(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                        io.github.cidy02.kudos.ui.components.LocalActionableWorkRow(
                            work, environment, onSelect = onSelect, expandAll = false)
                    }
                } else SensitiveWorkRow(
                    work = work,
                    onOpenWork = { onOpenWork(work) },
                    selected = selecting && selected,
                    selecting = selecting,
                    // A library match is the reader's own library: the Library's blur applies
                    // (audit A18-4; iOS draws these with the row that blurs itself).
                    obscured = isObscured(work),
                    onReveal = { onReveal(work.id) },
                    onSelect = { onToggle(work.id) },
                    onLongClick = { onSelect(work.id) },
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                )
            }
        }
        if (matches.libraryFandoms.isNotEmpty()) {
            item {
                SectionRuleHeader(title = "Fandoms in Your Library", modifier = Modifier.padding(top = 8.dp))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    matches.libraryFandoms.forEach { fandom ->
                        MatchRow(
                            icon = Icons.AutoMirrored.Outlined.MenuBook,
                            title = fandom,
                            onClick = { onFilterLibraryFandom(fandom) }
                        )
                    }
                }
            }
        }
        if (matches.ao3Fandoms.isNotEmpty()) {
            item {
                SectionRuleHeader(title = "Fandoms on AO3", modifier = Modifier.padding(top = 8.dp))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    matches.ao3Fandoms.forEach { fandom ->
                        MatchRow(
                            icon = Icons.AutoMirrored.Outlined.MenuBook,
                            title = fandom.name,
                            trailing = fandom.workCount?.compactCount(),
                            onClick = { onSearchFandom(fandom.name) }
                        )
                    }
                }
            }
        }
        if (matches.tags.isNotEmpty()) {
            item {
                SectionRuleHeader(title = "Your Tags", modifier = Modifier.padding(top = 8.dp))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    matches.tags.forEach { tag ->
                        MatchRow(
                            icon = Icons.Outlined.Label,
                            title = tag.name,
                            onClick = { onFilterLibraryTag(tag.name) }
                        )
                    }
                }
            }
        }
        if (matches.collections.isNotEmpty()) {
            item {
                SectionRuleHeader(title = "Collections", modifier = Modifier.padding(top = 8.dp))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    matches.collections.forEach { collection ->
                        var menu by remember(collection.id) { mutableStateOf(false) }
                        Box {
                            MatchRow(
                                icon = Icons.Outlined.CollectionsBookmark,
                                title = collection.name,
                                onClick = { onOpenCollection(collection.id) },
                                onLongClick = { menu = true }
                            )
                            io.github.cidy02.kudos.library.CollectionCardMenu(menu, { menu = false }) {
                                onDeleteCollection(collection)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun MatchRow(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    onClick: () -> Unit,
    trailing: String? = null,
    onLongClick: (() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier = Modifier
            .padding(horizontal = 16.dp)
            .fillMaxWidth()
            .subjectPanel()
            .combinedClickable(onClick = onClick, onLongClick = onLongClick)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Icon(icon, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(18.dp))
        Text(
            text = title,
            color = tokens.primaryInk,
            fontSize = 16.sp,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (trailing != null) {
            Text(trailing, color = tokens.secondaryInk, fontSize = 12.sp)
        }
    }
}

@Composable
internal fun SearchSummariesMenuItem(showsSummaries: Boolean, onToggle: () -> Unit) {
    DropdownMenuItem(
        text = { Text("Show Summaries") },
        trailingIcon = {
            if (showsSummaries) Icon(Icons.Filled.Check, contentDescription = null)
        },
        modifier = Modifier.semantics { stateDescription = if (showsSummaries) "On" else "Off" },
        onClick = onToggle
    )
}

@Composable
private fun SearchResultsList(
    works: List<CanonicalWork>,
    page: AO3SearchPage,
    filters: AO3SearchFilters,
    rankedCount: Int?,
    rankStatus: String?,
    error: AO3Error?,
    onRetry: () -> Unit,
    previousKudos: Map<Long, Int>,
    expandAll: Boolean,
    showsSummaries: Boolean,
    selecting: Boolean,
    isSelected: (Long) -> Boolean,
    onToggleSelection: (Long) -> Unit,
    onOpenWork: (AO3WorkSummary) -> Unit,
    onOpenSeries: ((String) -> Unit)?,
    onTagClick: (SearchSubjectField, String) -> Unit,
    onEditFilters: () -> Unit,
    onSortSelected: (AO3SearchSort) -> Unit,
    onRefresh: suspend () -> Unit
) {
    val shown = works.withoutHiddenRemote(LocalWorkRowEnvironment.current, selecting)
    // Rank only what is shown: a hidden work must not move the visible ones.
    val ranked = remember(shown, filters.loadedWorksRanking, previousKudos) {
        rankSearchResults(shown, filters.loadedWorksRanking, previousKudos)
    }
    val rows = ranked.rows
    val listState = rememberLazyListState()
    val statusLine = rankStatus ?: (error as? AO3Error.RateLimited)?.displayMessage()
    LaunchedEffect(page.currentPage, rankedCount, statusLine != null) { listState.scrollToItem(0) }
    val subject = filters.searchSubject()
    KudosRefreshBox(onRefresh = onRefresh, modifier = Modifier.fillMaxSize()) {
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 8.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            item {
                SearchResultsHero(
                    presentation = SearchHeroPresentation.SubjectPage,
                    summary = page.summary?.completing(subject.text, page.currentPage, page.works.size),
                    filterLabels = summaryLabels(filters, excluding = subject.text),
                    sort = filters.sort,
                    onSortSelected = onSortSelected,
                    query = filters.query,
                    rankedCount = rankedCount?.let { rows.size },
                    rankStatus = statusLine,
                    onEditFilters = onEditFilters,
                    fallbackSubject = subject.text
                )
            }
            if (works.isEmpty() && error == null) item { SearchEmpty(query = filters.query) }
            ranked.caption?.let { caption -> item(key = "rankedWorksCaption") { RankedWorksCaption(caption) } }
            items(rows, key = { it.work.remote.id }) { row ->
                val id = row.work.remote.id
                AO3ResultWorkRow(
                    work = row.work.remote,
                    onOpenWork = onOpenWork,
                    expandAll = expandAll,
                    showsSummary = showsSummaries,
                    rankingSignal = row.signal,
                    selected = selecting && isSelected(id),
                    onToggleSelection = if (selecting) ({ onToggleSelection(id) }) else null,
                    onTagSearch = onTagClick,
                    onOpenSeries = onOpenSeries
                )
            }
            if (error != null) item {
                if (error is AO3Error.RateLimited) {
                    TextButton(onClick = onRetry, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Try Again") }
                } else {
                    SearchFailed(message = error.displayMessage(), onRetry = onRetry)
                }
            }
        }
    }
}

/** The grey line above ranked results: what the order is, and for Momentum how many works were seen before. */
@Composable
private fun RankedWorksCaption(text: String) {
    Text(
        text = text,
        color = LocalKudosTokens.current.secondaryInk,
        fontSize = 13.sp,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = SubjectMetrics.gutter)
    )
}

private fun SavedWork.toRemoteSummary(): AO3WorkSummary {
    return AO3WorkSummary(
        id = WorkTags.ao3WorkIdFromUrl(sourceUrl) ?: 0,
        title = title,
        authors = author.split(",").map { it.trim() }.filter { it.isNotEmpty() },
        fandoms = workFandoms,
        rating = rating,
        warnings = workWarnings,
        categories = workCategories,
        relationships = workRelationships,
        characters = workCharacters,
        freeforms = workFreeforms,
        language = language,
        wordCount = wordCount,
        chapters = chapters,
        kudos = kudos,
        comments = comments,
        hits = hits
    )
}
