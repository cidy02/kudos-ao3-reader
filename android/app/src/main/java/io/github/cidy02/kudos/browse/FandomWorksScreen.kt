package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.UnfoldLess
import androidx.compose.material.icons.outlined.UnfoldMore
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import io.github.cidy02.kudos.ui.components.navigationEntryState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchFilters
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.search.AO3SearchSort
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanker
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanking
import io.github.cidy02.kudos.search.RankTopSearchPages
import io.github.cidy02.kudos.search.SearchHeroPresentation
import io.github.cidy02.kudos.search.SearchResultsHero
import io.github.cidy02.kudos.search.SearchSummariesMenuItem
import io.github.cidy02.kudos.search.SearchFilterSheet
import io.github.cidy02.kudos.search.collectLocalTagSuggestions
import io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment
import io.github.cidy02.kudos.ui.components.AO3ResultWorkRow
import io.github.cidy02.kudos.ui.components.withoutHiddenRemote
import io.github.cidy02.kudos.ui.components.AO3ResultsLayout
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.ui.components.rememberRemoteWorkSelection
import io.github.cidy02.kudos.ui.components.rememberStoredBool
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import io.github.cidy02.kudos.search.summaryLabels
import io.github.cidy02.kudos.network.ao3.displayMessage

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun FandomWorksScreen(
    fandomName: String,
    workRepository: WorkRepository,
    onOpenWork: (AO3WorkSummary) -> Unit,
    workImporter: WorkImporter? = null,
    readingQueueRepository: ReadingQueueRepository? = null,
    repository: AO3BrowseRepository = remember { AO3BrowseRepository() },
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository? = null,
    privacyGate: io.github.cidy02.kudos.app.PrivacyGate? = null,
    /** Any tag's works (a tag tapped in a work's text), worded for a tag: iOS's `TagWorksView`
     *  is this page too. It had a page of its own of the old design (3eb). */
    isTag: Boolean = false,
    includedFandoms: List<String> = listOf(fandomName),
    onOpenSeries: ((String) -> Unit)? = null,
    sessionGeneration: StateFlow<Int>? = null,
    /** Sign-in, sign-out and account changes: the page is read in the reader's session (FIND-4). */
    authState: StateFlow<io.github.cidy02.kudos.auth.AO3AuthState>? = null
) {
    var state by navigationEntryState<FandomWorksState>("tag:$fandomName:state") { FandomWorksState.Loading }
    // The *browse* baseline, not a bare AO3SearchFilters(): AO3's tag listing has no
    // relevance ordering, so RELEVANCE would send no sort_column, AO3 would sort by
    // revised_at, and the sheet would sit there claiming "Best Match".
    var filters by navigationEntryState("tag:$fandomName:filters") { AO3BrowseRepository.browseBaseline() }
    // The filters the page on screen was asked for. The sheet edits `filters` itself, so closing
    // it without Apply left edits that the next page then sent: page 7 of a filter nobody
    // applied (audit A20-3, the same on iOS).
    var loadedFilters by navigationEntryState("tag:$fandomName:loadedFilters") { filters }
    var showFilterSheet by remember { mutableStateOf(false) }
    var showMenu by remember { mutableStateOf(false) }
    var expandAllCards by navigationEntryState("tag:$fandomName:expandAllCards") { false }
    val summaryKey = if (isTag) "browse.tagWorks.showSummaries" else "browse.fandomWorks.showSummaries"
    var showsSummaries by rememberStoredBool(summaryKey, default = true)
    val selection = rememberRemoteWorkSelection()
    
    // Guards a fast Previous/Next double-tap from letting the first (older) page's
    // response land after the second (newer) one and overwrite it.
    var loadGeneration by navigationEntryState("tag:$fandomName:loadGeneration") { 0 }
    val scope = rememberCoroutineScope()
    // The filter suggestions omit works Hide Mature covers, in Blur as in Hide: a covered work's
    // tags would name it (iOS `worksExposingMetadata`, T-622/T-624).
    val allSavedWorks by workRepository.observeSavedWorks().collectAsState(initial = emptyList())
    val savedWorks = io.github.cidy02.kudos.library.rememberShownWorks(allSavedWorks, settingsRepository, privacyGate)
    var userTagNames by remember { mutableStateOf<List<String>>(emptyList()) }
    LaunchedEffect(workRepository) {
        userTagNames = workRepository.allUserTags().map { it.normalizedName }
    }
    val localTagSuggestions = remember(savedWorks, userTagNames) {
        collectLocalTagSuggestions(savedWorks, userTagNames)
    }
    val browseDefault = remember { AO3BrowseRepository.browseBaseline() }
    val loaded = state as? FandomWorksState.Loaded
    val loadedPage = loaded?.page
    val session = sessionGeneration?.collectAsState()?.value ?: 0
    val rankTop = remember(session, fandomName, includedFandoms, loadedFilters.copy(loadedWorksRanking = LoadedWorksRanking())) {
        RankTopSearchPages()
    }
    val canUsePageForRanking = loaded?.sessionGeneration == session
    val rankablePage = loaded?.takeIf { canUsePageForRanking && !it.loading && it.error == null }?.page
    LaunchedEffect(rankTop, rankablePage) {
        rankablePage?.let(rankTop::record)
    }
    val rankedWorks = rankTop.rankedWorks
    val results = rankedWorks ?: loadedPage?.works.orEmpty()
    val heroSummary = loadedPage?.summary?.completing(fandomName, loadedPage.currentPage, loadedPage.works.size)
    // The fixed fandoms narrow this page even though the repository supplies them separately.
    val displayedFilters = if (isTag) filters else filters.copy(fandom = includedFandoms.joinToString(", "))
    val filterLabels = summaryLabels(
        displayedFilters, excluding = heroSummary?.subject ?: fandomName, includesSort = false
    )
    val narrowed = filters != browseDefault
    val palette = io.github.cidy02.kudos.ui.subject.SubjectPalette.fromHue(
        io.github.cidy02.kudos.home.HomeFacts.coverHue(heroSummary?.subject ?: fandomName), LocalKudosTokens.current.theme)
    
    val context = LocalContext.current
    val autocompleteRepository = remember {
        (context.applicationContext as? io.github.cidy02.kudos.KudosApplication)?.container?.tagAutocompleteRepository
    }

    suspend fun fetch(page: Int, with: AO3SearchFilters) =
        if (isTag) repository.worksForTag(fandomName, page, with) else repository.worksForFandoms(includedFandoms, page, with)

    // The read in flight: its page, so a session change can ask for it again, and the account
    // it was read as. Null page: none started on this screen since it was last shown.
    var requestedPage by remember { mutableStateOf<Int?>(null) }
    var requestedAccount by remember { mutableStateOf<String?>(null) }

    /**
     * One read, or null when the session changed under it: a signed-in read is fenced to the
     * session it started in (`DefaultAO3AuthenticatedClient.getAuthenticated`), and its answer is
     * not this session's. The session effect below asks again.
     */
    suspend fun fetchInSession(page: Int, with: AO3SearchFilters): AO3Result<AO3SearchPage>? = try {
        fetch(page, with)
    } catch (fenced: CancellationException) {
        currentCoroutineContext().ensureActive()
        null
    }

    fun load(page: Int = 1, with: AO3SearchFilters = filters) {
        rankTop.leaveRanking()
        loadedFilters = with
        val previous = state as? FandomWorksState.Loaded
        if (selection.isSelecting) selection.enter()
        state = previous?.copy(loading = true, error = null) ?: FandomWorksState.Loading
        val generation = ++loadGeneration
        val pageSession = sessionGeneration?.value ?: 0
        val pageAccount = repository.readingAccount()
        requestedPage = page
        requestedAccount = pageAccount
        scope.launch {
            val fetched = fetchInSession(page, with) ?: return@launch
            val result = when (fetched) {
                is AO3Result.Success -> FandomWorksState.Loaded(
                    fetched.value, sessionGeneration = pageSession, account = pageAccount
                )
                is AO3Result.Failure -> previous?.copy(loading = false, error = fetched.error, failedPage = page)
                    ?: FandomWorksState.Error.of(fetched.error, page, account = repository.readingAccount())
            }
            if (generation == loadGeneration) {
                state = result
                requestedPage = null
            }
        }
    }

    /**
     * Pull to refresh: the page on screen again, with the filters it was asked for, and it stays
     * there until the answer is in. iOS's list of a fandom's works can be pulled; this could not.
     */
    suspend fun refresh() {
        val previous = state as? FandomWorksState.Loaded ?: return
        val page = previous.page.currentPage
        // iOS `.refreshable { invalidateCachedResponses(); load(page: 1) }`: the reader asking
        // AO3 again lifts a maintenance hold for one probe.
        repository.invalidateCachedResponses()
        rankTop.leaveRanking()
        if (selection.isSelecting) selection.enter()
        state = previous.copy(loading = true, error = null)
        val generation = ++loadGeneration
        val pageSession = sessionGeneration?.value ?: 0
        val pageAccount = repository.readingAccount()
        requestedPage = page
        requestedAccount = pageAccount
        val fetched = fetchInSession(page, loadedFilters) ?: return
        val result = when (fetched) {
            is AO3Result.Success -> FandomWorksState.Loaded(
                fetched.value, sessionGeneration = pageSession, account = pageAccount
            )
            is AO3Result.Failure -> previous.copy(loading = false, error = fetched.error, failedPage = page)
        }
        if (generation == loadGeneration) {
            state = result
            requestedPage = null
        }
    }

    // The first load, a load the screen was left in the middle of, and AGENTS rule 10: read
    // again after a sign-in or sign-out, never because the page was shown. The page is read in
    // the reader's session, so one account's page (restricted works included) must not stay on
    // screen under another account, or signed out.
    val authNow = authState?.collectAsState()?.value
    var shownBefore by remember { mutableStateOf(false) }
    LaunchedEffect(fandomName, session, authNow) {
        val firstRun = !shownBefore
        shownBefore = true
        val current = state
        val loadedNow = current as? FandomWorksState.Loaded
        val errorNow = current as? FandomWorksState.Error
        val action = FandomWorksSessionChange.decide(
            hasPage = loadedNow != null,
            pageAccount = loadedNow?.account,
            readInFlight = current == FandomWorksState.Loading || loadedNow?.loading == true,
            inFlightAccount = requestedAccount.takeIf { requestedPage != null },
            inFlightKnown = requestedPage != null,
            accountNow = repository.readingAccount(),
            firstRun = firstRun,
            authNow = authNow,
            // Shown signed out (the session had gone), so a sign-in since is a reason to read.
            showsSignInError = errorNow != null && errorNow.signInError && errorNow.account == null
        )
        when (action) {
            FandomWorksSessionChange.Action.None -> Unit
            FandomWorksSessionChange.Action.AskAgain ->
                load(requestedPage ?: errorNow?.page ?: loadedNow?.page?.currentPage ?: 1, loadedFilters)
            FandomWorksSessionChange.Action.ShowSignInError -> {
                // AO3 refused the session: the page read as the account leaves the screen, the
                // answer of any read in flight is dropped, and nothing is read anonymously until
                // the reader taps Try Again or signs in again (FIND-4 review P1-1).
                val page = requestedPage ?: loadedNow?.failedPage ?: loadedNow?.page?.currentPage ?: 1
                ++loadGeneration
                requestedPage = null
                rankTop.leaveRanking()
                state = FandomWorksState.Error(
                    (authNow as? io.github.cidy02.kudos.auth.AO3AuthState.Expired)?.message
                        ?: FandomWorksState.Error.SIGN_IN_AGAIN,
                    page,
                    signInError = true
                )
            }
            FandomWorksSessionChange.Action.ReloadKeepingPage ->
                load(loadedNow?.page?.currentPage ?: 1, loadedFilters)
            FandomWorksSessionChange.Action.ClearAndReload -> {
                state = FandomWorksState.Loading
                load(1, loadedFilters)
            }
        }
    }

    ProvidePushedShellChrome(
        hasSubjectHeader = true,
        trailingContent = {
            FilterButton(
                filtersActive = narrowed,
                onClick = { showFilterSheet = true },
                badgeCount = filterLabels.size,
                onClearFilters = { filters = browseDefault; load() },
                accessibilityName = "${filterLabels.size} Filters"
            )
            Box {
                ToolbarCircleButton(
                    onClick = { showMenu = true },
                    accessibilityName = "More",
                    palette = palette
                ) {
                    Icon(Icons.Default.MoreVert, contentDescription = null)
                }
                DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                    io.github.cidy02.kudos.ui.components.MatureWorkMenuItem { showMenu = false }
                    if (workImporter != null) {
                        DropdownMenuItem(
                            text = { Text(if (selection.isSelecting) "Exit selection" else "Select") },
                            leadingIcon = { Icon(Icons.Outlined.Checklist, contentDescription = null) },
                            onClick = {
                                showMenu = false
                                if (selection.isSelecting) selection.exit() else selection.enter()
                            }
                        )
                    }
                    if (results.isNotEmpty()) {
                        SearchSummariesMenuItem(showsSummaries) {
                            showMenu = false
                            showsSummaries = !showsSummaries
                        }
                    }
                    DropdownMenuItem(
                        text = { Text(if (expandAllCards) "Collapse All" else "Expand All") },
                        leadingIcon = {
                            Icon(
                                if (expandAllCards) Icons.Outlined.UnfoldLess else Icons.Outlined.UnfoldMore,
                                contentDescription = null
                            )
                        },
                        onClick = {
                            showMenu = false
                            expandAllCards = !expandAllCards
                        }
                    )
                    if (loadedPage != null && results.isNotEmpty()) {
                        DropdownMenuItem(
                            text = { Text("Rank Top 100") },
                            enabled = loadedPage.totalPages > 1 && canUsePageForRanking && !loaded.loading &&
                                loaded.error == null && !rankTop.isRunning,
                            onClick = {
                                showMenu = false
                                scope.launch { rankTop.rank(loadedPage) }
                            }
                        )
                    }
                }
            }
        }
    )

    Column(
        modifier = Modifier
            .fillMaxSize()
            .subjectScreenWash(palette)
    ) {
        Spacer(Modifier.windowInsetsTopHeight(WindowInsets.statusBars))
        Spacer(Modifier.height(56.dp))
        // Until the works are in, the fandom names the page. Then the results' own head does,
        // as iOS's Browse page (spec 1k): there were two heads, this one over the old card.
        if (loadedPage == null) {
            SubjectHeaderBlock(
                kicker = "Browse",
                title = fandomName,
                palette = palette
            )
        }

        when (val current = state) {
            FandomWorksState.Loading -> SubjectSkeletonList("Loading fandom works")
            is FandomWorksState.Error -> BrowseErrorBlock(
                message = current.message,
                // iOS `load(page:)` reads with `loadedFilters`: never a sheet edit nobody applied.
                onRetry = { load(current.page, loadedFilters) },
                title = "Couldn't load works",
                // iOS `FandomWorksView` `.failed`: "Try Again".
                retryLabel = "Try Again",
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
            )
            is FandomWorksState.Loaded -> {
                val listed = results.withoutHiddenRemote(LocalWorkRowEnvironment.current, selection.isSelecting)
                val ranking = loadedFilters.loadedWorksRanking
                val rows = remember(listed, rankedWorks, ranking) {
                    LoadedWorksRanker.rank(listed, if (rankedWorks == null) LoadedWorksRanking() else ranking)
                }
                val listState = rememberLazyListState()
                val rankStatus = rankTop.status ?: (current.error as? AO3Error.RateLimited)?.displayMessage()
                LaunchedEffect(current.page.currentPage, rankedWorks != null, rankStatus != null) { listState.scrollToItem(0) }
                AO3ResultsLayout(
                    page = current.page,
                    palette = palette,
                    onPage = { load(it) },
                    pagingEnabled = !current.loading,
                    modifier = Modifier.weight(1f)
                ) {
                    io.github.cidy02.kudos.ui.components.KudosRefreshBox(
                        onRefresh = { refresh() }, modifier = Modifier.fillMaxSize()
                    ) {
                        LazyColumn(
                            state = listState,
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            contentPadding = PaddingValues(bottom = 8.dp),
                            modifier = Modifier.fillMaxSize()
                        ) {
                            item {
                                SearchResultsHero(
                                    presentation = SearchHeroPresentation.SubjectPage,
                                    summary = heroSummary,
                                    filterLabels = filterLabels,
                                    sort = filters.sort,
                                    sortOptions = AO3SearchSort.entries.filter { it != AO3SearchSort.RELEVANCE },
                                    onSortSelected = { sort -> filters = filters.withSort(sort); load() },
                                    query = null,
                                    rankedCount = rankedWorks?.let { rows.size },
                                    rankStatus = rankStatus,
                                    onEditFilters = { showFilterSheet = true },
                                    fallbackSubject = fandomName
                                )
                            }
                            if (current.page.works.isEmpty() && current.error == null) item {
                                EmptyStateCard(
                                    title = if (narrowed) "No matching works" else "No works found",
                                    message = when {
                                        narrowed && isTag -> "No works with this tag match your filters."
                                        narrowed -> "No works in this fandom match your filters."
                                        isTag -> "AO3 has no works for this tag right now."
                                        else -> "AO3 has no works for this fandom right now."
                                    },
                                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                                    primaryActionLabel = if (narrowed) "Clear Filters" else null,
                                    onPrimaryAction = if (narrowed) ({ filters = browseDefault; load() }) else null
                                )
                            }
                            items(rows, key = { it.work.id }) { row ->
                                val work = row.work
                                AO3ResultWorkRow(
                                    work = work,
                                    onOpenWork = onOpenWork,
                                    expandAll = expandAllCards,
                                    showsSummary = showsSummaries,
                                    rankingSignal = row.signal.takeIf { ranking.showsSignal },
                                    selected = selection.isSelecting && selection.isSelected(work.id),
                                    onToggleSelection = if (selection.isSelecting) ({ selection.toggle(work.id) }) else null,
                                    onOpenSeries = onOpenSeries
                                )
                            }
                            current.error?.let { error ->
                                item {
                                    val retry = { load(current.failedPage ?: current.page.currentPage) }
                                    if (error is AO3Error.RateLimited) {
                                        TextButton(onClick = retry, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Try Again") }
                                    } else {
                                        BrowseErrorBlock(
                                            message = error.displayMessage(),
                                            onRetry = retry,
                                            title = "Couldn't load works",
                                            retryLabel = "Try Again",
                                            modifier = Modifier.padding(horizontal = 16.dp)
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if (workImporter != null) {
            io.github.cidy02.kudos.ui.components.RemoteWorkSelectionActions(
                selection, results, workImporter, readingQueueRepository)
        }
    }


    if (showFilterSheet) {
        SearchFilterSheet(
            fandomContext = if (isTag) AO3SearchFilters.commaSeparatedValues(filters.fandom) else includedFandoms,
            filters = filters,
            allowsRelevanceSort = false,
            showFandomPicker = isTag,
            canReset = narrowed,
            onFiltersChange = { filters = it },
            onApply = { showFilterSheet = false; load() },
            onClear = { filters = AO3BrowseRepository.browseBaseline(); load() },
            onDismiss = { showFilterSheet = false; filters = loadedFilters },
            localTagSuggestions = localTagSuggestions,
            autocompleteRepository = autocompleteRepository,
            opensHalfHeight = true
        )
    }
}

private sealed interface FandomWorksState {
    data object Loading : FandomWorksState
    data class Loaded(
        val page: AO3SearchPage,
        val loading: Boolean = false,
        val error: AO3Error? = null,
        val failedPage: Int? = null,
        val sessionGeneration: Int = 0,
        /** The account the page was read as; null when read signed out. */
        val account: String? = null
    ) : FandomWorksState
    /**
     * [signInError]: AO3 asked for a sign-in; when that was shown signed out ([account] null), a
     * later sign-in reads [page] again.
     */
    data class Error(
        val message: String,
        val page: Int,
        val signInError: Boolean = false,
        val account: String? = null
    ) : FandomWorksState {
        companion object {
            /** iOS `AO3Error.authenticationRequired.errorDescription`. */
            const val SIGN_IN_AGAIN = "Your AO3 session expired. Please log in again."

            fun of(error: AO3Error, page: Int, account: String?): Error =
                if (error == AO3Error.AuthenticationRequired) Error(SIGN_IN_AGAIN, page, signInError = true, account = account)
                else Error(error.displayMessage(), page, account = account)
        }
    }
}
