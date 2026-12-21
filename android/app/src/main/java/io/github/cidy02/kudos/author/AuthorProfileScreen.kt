package io.github.cidy02.kudos.author

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.app.DebugShotEffect
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import io.github.cidy02.kudos.ui.components.rememberStoredChoice
import io.github.cidy02.kudos.ui.components.rememberKudosHaptics
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.Checklist
import io.github.cidy02.kudos.ui.components.rememberRemoteWorkSelection
import io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository
import io.github.cidy02.kudos.writing.*
import androidx.compose.material.icons.outlined.FilterList
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.search.SearchFilterSheet
import io.github.cidy02.kudos.search.matchesSummary
import io.github.cidy02.kudos.search.refineMatchText
import io.github.cidy02.kudos.search.LocalTagSuggestions
import io.github.cidy02.kudos.network.ao3.search.AO3SearchFilters
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.material3.*
import io.github.cidy02.kudos.ui.components.navigationEntryState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.author.*
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment
import io.github.cidy02.kudos.ui.components.keptForPrivacy
import io.github.cidy02.kudos.ui.components.withoutHiddenRemote
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.ErrorStateCard
import io.github.cidy02.kudos.ui.subject.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.joinAll

import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton

enum class AuthorTab(val label: String) {
    Works("Works"),
    Series("Series"),
    Bookmarks("Bookmarks"),
    About("About")
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
/** iOS's grouped section: a plain heading over one panel of rows. */
@Composable
private fun AuthorAboutSection(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column {
        Text(title, color = LocalKudosTokens.current.secondaryInk, fontSize = 15.sp, lineHeight = 21.sp,
            modifier = Modifier.padding(start = 4.dp, bottom = 8.dp).semantics { heading() })
        Column(Modifier.fillMaxWidth().subjectPanel(), content = content)
    }
}

@Composable
fun AuthorProfileScreen(
    username: String,
    initialPseud: String? = null,
    initialTab: AuthorTab? = AuthorTab.Works,
    authorRepository: AO3AuthorRepository,
    onOpenWork: (AO3WorkSummary) -> Unit,
    onOpenAbout: (AO3AuthorRoute) -> Unit,
    onOpenSeries: (String) -> Unit = {},
    onOpenSeriesSummary: (AO3AuthorSeriesSummary) -> Unit = { onOpenSeries(it.url) },
    onOpenWeb: (String) -> Unit = {},
    isDashboard: Boolean = false,
    onOpenDashboardList: ((AccountListType) -> Unit)? = null,
    onOpenAO3Collections: (() -> Unit)? = null,
    seriesFormRepository: io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository? = null,
    seriesWrites: io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository? = null,
    modifier: Modifier = Modifier,
    authRepository: AO3AuthRepository? = null,
    workFormRepository: AO3WorkFormRepository? = null,
    autocompleteRepository: io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository? = null,
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository? = null,
    workImporter: io.github.cidy02.kudos.works.WorkImporter? = null,
    readingQueueRepository: io.github.cidy02.kudos.library.ReadingQueueRepository? = null,
    /** Opens the new-work form. Offered on the reader's own Works and Dashboard, as iOS's "+". */
    onNewWork: (() -> Unit)? = null,
    onOpenAuthor: (AO3AuthorRoute) -> Unit = {},
    onLogin: () -> Unit = {},
    onOpenAuthorTab: (AO3AuthorRoute, AuthorTab) -> Unit = { _, _ -> },
    /** The overview's See All and count strip (iOS `dashboardDestination`). Defaults to the plain tab. */
    onSeeAll: (AO3AuthorRoute, AuthorSeeAll) -> Unit = { r, target -> onOpenAuthorTab(r, target.tab) },
    /** Works opened as Gifts or Most Kudos from the overview's See All. */
    initialView: AuthorSeeAll? = null,
    countsCache: io.github.cidy02.kudos.account.AO3AccountListCountsCache? = null,
    /** Your own Works and Series: the Drafts segment (iOS `isShowingDrafts`). Without it the segment is left out. */
    onOpenDrafts: (() -> Unit)? = null,
    /** Your own Works: the menu's Stats (iOS `isShowingStats`). Without it the item is left out. */
    onOpenStats: (() -> Unit)? = null,
    /** The "Posting As" choice per account (`AO3PostingPseudStore.mapFlow`), for iOS's "Posting as" line. */
    postingPseudNames: kotlinx.coroutines.flow.Flow<Map<String, String>>? = null
) {
    val account by ((authRepository ?: seriesFormRepository?.auth)?.state?.collectAsState() ?: remember {
        mutableStateOf<io.github.cidy02.kudos.auth.AO3AuthState>(io.github.cidy02.kudos.auth.AO3AuthState.SignedOut) })
    val signedInUsername = (account as? io.github.cidy02.kudos.auth.AO3AuthState.SignedIn)?.username
    val ownAccount = isOwnWorks(signedInUsername, username)
    val isContentDestination = initialTab != null
    val usesAccountHeader = isDashboard || (ownAccount && isContentDestination)
    // iOS T-468: with no tab named, the page is one overview of sections (no segmented switch).
    val overview = !isDashboard && initialTab == null
    var editingSeries by remember(username) { mutableStateOf<Pair<AO3AuthorSeriesSummary, Boolean>?>(null) }
    var route by navigationEntryState("profile-route:$username:$initialPseud") {
        AO3AuthorRoute(username.trim(), initialPseud?.trim()?.takeIf { it.isNotBlank() })
    }

    val sessionGeneration by (authRepository?.generation ?: authorRepository.sessionChanges).collectAsState()
    var header by navigationEntryState<AO3AuthorHeader?>("profile:$username:${route.id}:$sessionGeneration:header") { null }
    // The account's own totals, for the line under "Works" (iOS 1u). Asked once per opening.
    var stats by navigationEntryState<io.github.cidy02.kudos.network.ao3.author.AO3UserStats?>("profile:$username:${route.id}:$sessionGeneration:stats") { null }
    var statsAsked by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:statsAsked") { false }
    var headerError by navigationEntryState<AO3Error?>("profile:$username:${route.id}:$sessionGeneration:headerError") { null }
    var headerStale by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:headerStale") { false }
    var tabStale by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:tabStale") { false }
    var headerLoading by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:headerLoading") { true }
    
    var expandAll by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:expandAll") { false }
    var expandsFandoms by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:expandsFandoms") { false }
    // iOS `selectScope` and an account change keep `selectedTab`: the tab belongs to the page, not to
    // one pseud or session, so a pseud picked after switching to Series stays on Series.
    var tab by navigationEntryState("profile-tab:$username:$initialPseud") { initialTab ?: AuthorTab.Works }
    // The Gifts list opened from See All, once left for Works or Series, is not come back to by a
    // pseud or account change (iOS `resetWorksScoping` keeps Gifts only while the Gifts tab shows).
    var leftGifts by navigationEntryState("profile-left-gifts:$username:$initialPseud") { false }
    var page by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:page") { 1 }
    
    var works by navigationEntryState<AO3SearchPage?>("profile:$username:${route.id}:$sessionGeneration:works") { null }
    var series by navigationEntryState<AO3AuthorSeriesPage?>("profile:$username:${route.id}:$sessionGeneration:series") { null }
    var bookmarks by navigationEntryState<AO3AuthorBookmarksPage?>("profile:$username:${route.id}:$sessionGeneration:bookmarks") { null }
    var about by navigationEntryState<AO3AuthorAbout?>("profile:$username:${route.id}:$sessionGeneration:about") { null }
    
    var tabLoading by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:tabLoading") { false }
    var tabError by navigationEntryState<String?>("profile:$username:${route.id}:$sessionGeneration:tabError") { null }
    
    var scopeState by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:scopeState") {
        if (leftGifts) AO3AuthorWorksScope.Works else initialView?.scope ?: AO3AuthorWorksScope.Works }
    // iOS `AO3AuthorFandomFilterSection`: one of the author's fandoms, from the list AO3 prints
    // beside the plain works list. Android read that list and never offered it.
    var selectedFandom by navigationEntryState<io.github.cidy02.kudos.network.ao3.author.AO3AuthorFandom?>("profile:$username:${route.id}:$sessionGeneration:selectedFandom") { null }
    // iOS `authorProfile.displayMode`: the ledger first, and the choice kept. It opened on
    // the detailed card and forgot.
    var displayMode by rememberStoredChoice("authorProfile.displayMode", AuthorDisplayMode.Ledger)
    
    var worksSort by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:worksSort") { initialView?.sort ?: AO3AuthorWorksSort() }
    var popular by navigationEntryState<AO3SearchPage?>("profile:$username:${route.id}:$sessionGeneration:popular") { null }
    var overviewLoads by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:overviewLoads") {
        emptyMap<AuthorOverviewSection, AuthorSectionLoad>() }
    var worksFilters by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:worksFilters") { AO3SearchFilters() }
    var showingWorksFilters by remember(route.id, sessionGeneration) { mutableStateOf(false) }
    // Same generation fence as AuthorWorksScreen, shared by tab/page/scope/sort changes.
    var loadGeneration by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:loadGeneration") { 0 }
    var headerGeneration by navigationEntryState("profile:$username:${route.id}:$sessionGeneration:headerGeneration") { 0 }
    var refreshingProfile by remember { mutableStateOf(false) }
    var tabTask by remember { mutableStateOf<Job?>(null) }
    var headerTask by remember { mutableStateOf<Job?>(null) }
    val scope = rememberCoroutineScope()
    val haptics = rememberKudosHaptics()
    val tokens = LocalKudosTokens.current

    val selection = rememberRemoteWorkSelection()
    val ownWorks = !overview && isOwnWorks(signedInUsername, route.username) && tab == AuthorTab.Works && !isDashboard &&
        scopeState != AO3AuthorWorksScope.Gifts
    // iOS `isOwnWorksOrSeries`: your own Works (in any scope) or Series, opened as a list. The page
    // that carries the "Posting as" line and the Works / Series / Drafts segments (board 41).
    val ownWorksOrSeries = ownAccount && !isDashboard && !overview && (tab == AuthorTab.Works || tab == AuthorTab.Series)
    // iOS's Gifts tab selects no segment; Android opens it as the Works list in the Gifts scope.
    val showsGiftsDestination = initialView == AuthorSeeAll.Gifts && scopeState == AO3AuthorWorksScope.Gifts
    val postingPseudChoices by remember(postingPseudNames) {
        postingPseudNames ?: kotlinx.coroutines.flow.flowOf(emptyMap())
    }.collectAsState(initial = emptyMap())
    var rowAction by remember(username) { mutableStateOf<Pair<AO3WorkSummary, String>?>(null) }
    var bulkModel by remember(username) { mutableStateOf<WritingBulkEditState?>(null) }
    var bulkFocus by remember(username) { mutableStateOf<String?>(null) }
    var heldDelete by remember(username) { mutableStateOf<OwnWorksDeleteState?>(null) }
    val currentDelete = remember(seriesWrites, username, sessionGeneration) { seriesWrites?.let { OwnWorksDeleteState(it, sessionGeneration) } }
    val deletes = heldDelete ?: currentDelete
    val deleteState by (deletes?.state ?: kotlinx.coroutines.flow.flowOf(OwnWorksDeleteUi())).collectAsState(initial = OwnWorksDeleteUi())
    // Subscribe and Unsubscribe on an author's page (iOS `toggleSubscription`). The button opened
    // the form's submit address in the web view, where it does nothing.
    var subscriptionBusy by remember { mutableStateOf(false) }
    var showingSubscriptionLogin by remember(route.id, sessionGeneration) { mutableStateOf(false) }
    var confirmingUnsubscribe by remember(route.id, sessionGeneration) {
        mutableStateOf<io.github.cidy02.kudos.network.ao3.author.AO3AuthorSubscriptionForm?>(null) }
    var profileMessage by remember(route.id, sessionGeneration) { mutableStateOf<String?>(null) }
    // Mute and Block (iOS `beginModeration`, `confirmPendingModeration`): AO3's own confirm page,
    // read on the tap and shown as a dialog. The buttons used to open that page in the web view.
    var moderationBusy by remember { mutableStateOf(false) }
    var pendingModeration by remember(route.id, sessionGeneration) {
        mutableStateOf<io.github.cidy02.kudos.network.ao3.author.AO3AuthorModerationForm?>(null) }

    fun loadHeader(bypassCache: Boolean = false, afterLoad: (() -> Unit)? = null) {
        val expectedRoute = route
        val expectedSession = sessionGeneration
        val generation = ++headerGeneration
        headerTask?.cancel()
        headerLoading = true
        headerError = null
        headerTask = scope.launch {
            try {
                val result = authorRepository.loadDashboard(expectedRoute, bypassCache)
                currentCoroutineContext().ensureActive()
                if (generation != headerGeneration || route != expectedRoute || sessionGeneration != expectedSession) return@launch
                when (result) {
                    is AO3Result.Success -> {
                        header = result.value; headerError = null; headerStale = result.isStale; tabStale = false
                        if (expectedRoute.pseud == null &&
                            signedInUsername != null &&
                            expectedRoute.username.equals(signedInUsername, ignoreCase = true)
                        ) {
                            // Listeners scan the drafts directory: never on Main.
                            val actions = result.value.actions
                            val scopeKey = io.github.cidy02.kudos.account.AO3AccountListCountsCache.scope(
                                signedInUsername,
                                expectedSession
                            )
                            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                countsCache?.recordDashboard(actions, expectedRoute.username, scopeKey)
                            }
                        }
                        afterLoad?.invoke()
                    }
                    is AO3Result.Failure -> { header = null; headerError = result.error; headerStale = false }
                }
            } finally {
                if (generation == headerGeneration && route == expectedRoute && sessionGeneration == expectedSession) {
                    headerLoading = false
                }
            }
        }
    }

    fun loadTab(target: AuthorTab, pageNum: Int = 1, bypassCache: Boolean = false, keepContent: Boolean = false) {
        val expectedRoute = route
        val expectedScope = scopeState
        val expectedSort = worksSort
        val expectedFandom = selectedFandom.takeIf { expectedScope == AO3AuthorWorksScope.Works }
        val expectedSession = sessionGeneration
        val generation = ++loadGeneration
        tabTask?.cancel()
        tabLoading = true
        tabError = null
        page = pageNum
        if (target == AuthorTab.Works && pageNum == 1 && !keepContent) works = null
        tabTask = scope.launch {
            fun current(): Boolean = generation == loadGeneration && route == expectedRoute &&
                sessionGeneration == expectedSession && tab == target && page == pageNum &&
                (target != AuthorTab.Works || (scopeState == expectedScope && worksSort == expectedSort &&
                    selectedFandom.takeIf { expectedScope == AO3AuthorWorksScope.Works } == expectedFandom))
            try {
                when (target) {
                    AuthorTab.Works -> {
                        val r = if (expectedFandom != null)
                            authorRepository.loadFandomWorks(expectedFandom, pageNum, expectedSort, bypassCache)
                        else authorRepository.loadWorks(expectedRoute, pageNum, expectedScope, expectedSort, bypassCache)
                        currentCoroutineContext().ensureActive()
                        if (!current()) return@launch
                        when (r) {
                            is AO3Result.Success -> {
                                val rows = if (pageNum > 1) works?.works.orEmpty() + r.value.works else r.value.works
                                works = r.value.copy(works = rows.distinctBy { it.id })
                                tabStale = tabStale || r.isStale
                                if (pageNum == 1 && expectedFandom == null &&
                                    expectedScope == AO3AuthorWorksScope.Works &&
                                    expectedRoute.pseud == null &&
                                    signedInUsername != null &&
                                    expectedRoute.username.equals(signedInUsername, ignoreCase = true)
                                ) {
                                    countsCache?.put(
                                        AccountListType.MyWorks,
                                        io.github.cidy02.kudos.account.AO3AccountListCountsCache.scope(
                                            signedInUsername,
                                            expectedSession
                                        ),
                                        io.github.cidy02.kudos.account.AO3AccountListCountsCache.Count(
                                            itemsOnPage = r.value.works.size,
                                            totalPages = r.value.totalPages
                                        )
                                    )
                                }
                            }
                            is AO3Result.Failure -> tabError = r.error.displayMessage()
                        }
                    }
                    AuthorTab.Series -> {
                        val r = authorRepository.loadSeries(expectedRoute, pageNum, bypassCache)
                        currentCoroutineContext().ensureActive()
                        if (!current()) return@launch
                        when (r) {
                            is AO3Result.Success -> {
                                val rows = if (pageNum > 1) series?.series.orEmpty() + r.value.series else r.value.series
                                series = r.value.copy(series = rows.distinctBy { it.id })
                                tabStale = tabStale || r.isStale
                                if (pageNum == 1 &&
                                    expectedRoute.pseud == null &&
                                    signedInUsername != null &&
                                    expectedRoute.username.equals(signedInUsername, ignoreCase = true)
                                ) {
                                    countsCache?.put(
                                        io.github.cidy02.kudos.account.AO3AccountListCountsCache.SERIES,
                                        io.github.cidy02.kudos.account.AO3AccountListCountsCache.scope(
                                            signedInUsername,
                                            expectedSession
                                        ),
                                        io.github.cidy02.kudos.account.AO3AccountListCountsCache.Count(
                                            itemsOnPage = r.value.series.size,
                                            totalPages = r.value.totalPages
                                        )
                                    )
                                }
                            }
                            is AO3Result.Failure -> tabError = r.error.displayMessage()
                        }
                    }
                    AuthorTab.Bookmarks -> {
                        val r = authorRepository.loadBookmarks(expectedRoute, pageNum, bypassCache)
                        currentCoroutineContext().ensureActive()
                        if (!current()) return@launch
                        when (r) {
                            is AO3Result.Success -> {
                                val rows = if (pageNum > 1) bookmarks?.bookmarks.orEmpty() + r.value.bookmarks else r.value.bookmarks
                                bookmarks = r.value.copy(bookmarks = rows.distinctBy { it.id })
                                tabStale = tabStale || r.isStale
                            }
                            is AO3Result.Failure -> tabError = r.error.displayMessage()
                        }
                    }
                    AuthorTab.About -> {
                        val r = authorRepository.loadAbout(expectedRoute, bypassCache)
                        currentCoroutineContext().ensureActive()
                        if (!current()) return@launch
                        when (r) {
                            is AO3Result.Success -> { about = r.value; tabStale = tabStale || r.isStale }
                            is AO3Result.Failure -> tabError = r.error.displayMessage()
                        }
                    }
                }
            } finally { if (current()) tabLoading = false }
        }
    }

    // iOS overview: the profile page on open; Most Kudos, and Series and Bookmarks when the
    // dashboard did not carry them, only when their section first scrolls into view.
    fun loadOverview(section: AuthorOverviewSection, bypassCache: Boolean = false): Job {
        val expectedRoute = route
        val expectedSession = sessionGeneration
        fun setLoad(load: AuthorSectionLoad) { overviewLoads = overviewLoads + (section to load) }
        setLoad(AuthorSectionLoad.Loading)
        return scope.launch {
            try {
                val failure: String? = when (section) {
                    AuthorOverviewSection.About -> when (val r = authorRepository.loadAbout(expectedRoute, bypassCache)) {
                        is AO3Result.Success -> { about = r.value; tabStale = tabStale || r.isStale; null }
                        is AO3Result.Failure -> r.error.displayMessage()
                    }
                    AuthorOverviewSection.Popular -> when (val r = authorRepository.loadWorks(
                        expectedRoute, 1, AO3AuthorWorksScope.Works, AuthorMostKudosSort, bypassCache)) {
                        is AO3Result.Success -> { popular = r.value; tabStale = tabStale || r.isStale; null }
                        is AO3Result.Failure -> r.error.displayMessage()
                    }
                    AuthorOverviewSection.Series -> when (val r = authorRepository.loadSeries(expectedRoute, 1, bypassCache)) {
                        is AO3Result.Success -> { series = r.value; tabStale = tabStale || r.isStale; null }
                        is AO3Result.Failure -> r.error.displayMessage()
                    }
                    AuthorOverviewSection.Bookmarks -> when (val r = authorRepository.loadBookmarks(expectedRoute, 1, bypassCache)) {
                        is AO3Result.Success -> { bookmarks = r.value; tabStale = tabStale || r.isStale; null }
                        is AO3Result.Failure -> r.error.displayMessage()
                    }
                }
                currentCoroutineContext().ensureActive()
                setLoad(failure?.let { AuthorSectionLoad.Failed(it) } ?: AuthorSectionLoad.Loaded)
            } finally {
                // Left while the screen went: do not stay "Loading" for the next visit.
                if (overviewLoads[section] == AuthorSectionLoad.Loading) setLoad(AuthorSectionLoad.Idle)
            }
        }
    }
    fun ensureOverviewSection(section: AuthorOverviewSection) {
        if ((overviewLoads[section] ?: AuthorSectionLoad.Idle) != AuthorSectionLoad.Idle) return
        val h = header ?: return
        when (section) {
            AuthorOverviewSection.About -> if (about != null) return
            AuthorOverviewSection.Popular -> {}
            AuthorOverviewSection.Series -> if (h.recentSeries != null || series != null) return
            AuthorOverviewSection.Bookmarks -> if (h.recentBookmarks != null || bookmarks != null) return
        }
        loadOverview(section)
    }

    LaunchedEffect(route.id, sessionGeneration) {
        if (header == null && headerError == null) loadHeader()
    }
    DisposableEffect(route.id, sessionGeneration) {
        onDispose { headerLoading = false; tabLoading = false }
    }

    fun submitSubscription(form: io.github.cidy02.kudos.network.ao3.author.AO3AuthorSubscriptionForm) {
        if (signedInUsername == null) { showingSubscriptionLogin = true; return }
        val writes = seriesWrites ?: return
        if (subscriptionBusy || headerLoading) return
        val expectedRoute = route
        val expectedSession = sessionGeneration
        subscriptionBusy = true
        scope.launch {
            val result = try {
                writes.submitAuthorSubscription(form, expectedSession)
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                // The session changed before anything was sent, or the screen went: nothing to say.
                currentCoroutineContext().ensureActive()
                null
            } finally {
                subscriptionBusy = false
            }
            if (result == null || route != expectedRoute || sessionGeneration != expectedSession) return@launch
            when (result) {
                is AO3Result.Success -> {
                    profileMessage = result.value.message
                    // Every kept page of this account shows the old button, the pseuds' too.
                    io.github.cidy02.kudos.network.ao3.AO3PageCache.shared.removeAuthorDashboards(expectedRoute.username,
                        io.github.cidy02.kudos.network.ao3.AO3PageCache.Scope(signedInUsername, expectedSession))
                    // iOS toggleSubscription: buzz success when the reloaded header shows the
                    // flipped state, error when it does not (AuthorProfileView subscription counters).
                    loadHeader(bypassCache = true) {
                        if (header?.subscriptionForm?.isSubscribed == !form.isSubscribed) haptics.success()
                        else haptics.error()
                    }
                }
                is AO3Result.Failure -> {
                    profileMessage = result.error.displayMessage()
                    haptics.error()
                }
            }
        }
    }

    // One fence for the two steps of a mute or a block: the session and the page they began on.
    fun moderation(step: suspend (io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository, Int) -> Unit) {
        val writes = seriesWrites ?: return
        if (moderationBusy) return
        val expectedSession = sessionGeneration
        moderationBusy = true
        scope.launch {
            try {
                step(writes, expectedSession)
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                // The session changed before anything was sent, or the screen went: nothing to say.
                currentCoroutineContext().ensureActive()
            } finally {
                moderationBusy = false
            }
        }
    }

    fun beginModeration(action: io.github.cidy02.kudos.network.ao3.author.AO3AuthorWebAction) {
        val expectedRoute = route
        moderation { writes, session ->
            val result = writes.loadAuthorModerationForm(action, expectedRoute.username, session)
            if (route != expectedRoute || sessionGeneration != session) return@moderation
            when (result) {
                is AO3Result.Success -> pendingModeration = result.value
                is AO3Result.Failure -> profileMessage = result.error.displayMessage()
            }
        }
    }

    fun confirmModeration(form: io.github.cidy02.kudos.network.ao3.author.AO3AuthorModerationForm) {
        val expectedRoute = route
        moderation { writes, session ->
            val result = writes.submitAuthorModeration(form, session)
            if (route != expectedRoute || sessionGeneration != session) return@moderation
            when (result) {
                is AO3Result.Success -> {
                    profileMessage = result.value.message
                    // Every kept page of this account shows the old buttons, the pseuds' too.
                    io.github.cidy02.kudos.network.ao3.AO3PageCache.shared.removeAuthorDashboards(expectedRoute.username,
                        io.github.cidy02.kudos.network.ao3.AO3PageCache.Scope(signedInUsername, session))
                    loadHeader(bypassCache = true)
                }
                is AO3Result.Failure -> profileMessage = result.error.displayMessage()
            }
        }
    }

    // iOS `loadOwnStats`: silent when it fails (the line keeps what it had), and nothing is
    // shown from a reader or a page that has changed since it was asked for.
    suspend fun loadOwnStats(bypassCache: Boolean = false) {
        val expectedRoute = route
        val expectedSession = sessionGeneration
        val loaded = (authorRepository.loadOwnStats(expectedRoute, bypassCache) as? AO3Result.Success)?.value ?: return
        if (route == expectedRoute && sessionGeneration == expectedSession && !loaded.isEmpty) stats = loaded
    }
    // A confirmed write to the writer's own works: the header and the list are read past the
    // cache, and then the totals, which a deleted or edited work is no longer in as it was.
    fun reloadAfterWorksWrite() = loadHeader(bypassCache = true) {
        loadTab(tab, 1, bypassCache = true)
        scope.launch { tabTask?.join(); loadOwnStats(bypassCache = true) }
    }
    // iOS `selectTab` from the segments: Works and Series switch in place, a list already read is
    // shown again without a request, and leaving the Gifts list goes back to the plain works.
    fun selectOwnTab(target: AuthorTab) {
        if (showsGiftsDestination && (target == AuthorTab.Works || target == AuthorTab.Series)) {
            // iOS: leaving the Gifts tab puts the works list back on the plain works and drops the
            // gifts already read, so neither the Works segment nor its count shows them.
            selection.exit()
            selectedFandom = null
            scopeState = AO3AuthorWorksScope.Works
            works = null
            leftGifts = true
            if (target == AuthorTab.Works) {
                tab = AuthorTab.Works
                loadTab(AuthorTab.Works, 1)
                return
            }
        }
        if (tab == target) return
        tab = target
        val loadedPage = when (target) {
            AuthorTab.Works -> works?.currentPage
            AuthorTab.Series -> series?.currentPage
            AuthorTab.Bookmarks -> bookmarks?.currentPage
            AuthorTab.About -> about?.let { 1 }
        }
        if (loadedPage != null) {
            loadGeneration++
            tabTask?.cancel()
            tabLoading = false
            tabError = null
            page = loadedPage
        } else {
            loadTab(target, 1)
        }
    }

    // After the header and the list, as iOS: the figures are no reason to hold either up.
    LaunchedEffect(route, sessionGeneration, header != null && works != null) {
        if (header != null && works != null && !statsAsked) { statsAsked = true; loadOwnStats() }
    }

    // iOS activation waits for a usable header before reading the selected index.
    // A missing/refused author must not trigger another read known to be unusable.
    LaunchedEffect(header, route.id, sessionGeneration) {
        val loaded = when (tab) {
            AuthorTab.Works -> works; AuthorTab.Series -> series
            AuthorTab.Bookmarks -> bookmarks; AuthorTab.About -> about
        } != null
        if (overview) { if (header != null && !refreshingProfile) ensureOverviewSection(AuthorOverviewSection.About) }
        else if (!refreshingProfile && header != null && !isDashboard && !loaded && !tabLoading && tabError == null) loadTab(tab, 1)
    }

    val shareContext = androidx.compose.ui.platform.LocalContext.current
    var showMenu by remember { mutableStateOf(false) }

    // iOS: an author's overview is washed in the author's own colour.
    val palette = if (overview) io.github.cidy02.kudos.ui.subject.SubjectPalette.fromHue(
        io.github.cidy02.kudos.home.HomeFacts.coverHue(route.username), tokens.theme) else tokens.scopePalette

    LaunchedEffect(route.id, sessionGeneration, tab, scopeState) { selection.exit() }
    LaunchedEffect(deleteState.confirmed) {
        if (deleteState.confirmed > 0) { selection.exit(); heldDelete = null; reloadAfterWorksWrite() }
    }
    DisposableEffect(deletes) { onDispose { deletes?.close() } }
    val bulk = bulkModel
    DebugShotEffect("author", ready = (overview && header != null) || !works?.works.isNullOrEmpty()) { name ->
        if (name == "authorworksfilter") showingWorksFilters = true
        else if (ownWorks && seriesWrites != null) {
            bulkModel = WritingBulkEditState(works!!.works.take(2).map { it.id }, seriesWrites, sessionGeneration)
        }
    }

    if (bulk != null) {
        // After a saved bulk edit the list is read again from AO3, as after a row's edit and a
        // delete: the rows still showed the rating and tags from before the Save, and the kept
        // page would have gone on saying so for five minutes.
        WritingBulkEditScreen(bulk, bulkFocus, onBack = { bulkModel = null },
            onSaved = { bulkModel = null; reloadAfterWorksWrite() },
            autocomplete = autocompleteRepository, settings = settingsRepository, saveScope = scope)
        return
    }
    val row = rowAction
    if (row != null && workFormRepository != null && authRepository != null && seriesWrites != null) {
        WritingOwnWorkScreen(row.first, row.second, workFormRepository, authRepository, seriesWrites,
            autocompleteRepository, settingsRepository, onBack = { rowAction = null },
            onChanged = { reloadAfterWorksWrite() }, seriesRepository = seriesFormRepository, loadedWorks = works?.works.orEmpty())
        return
    }

    val edit = editingSeries
    if (edit != null && seriesFormRepository != null && seriesWrites != null) {
        val series = edit.first
        val subtitle = listOfNotNull(series.title, series.workCount?.let { "$it ${if (it == 1) "work" else "works"}" },
            series.words?.takeIf { it > 0 }?.let { "%,d words".format(it) }).joinToString(" · ")
        io.github.cidy02.kudos.writing.WritingSeriesScreen(series.id, series.title, seriesFormRepository, seriesWrites,
            onBack = { editingSeries = null }, onOpenAo3 = onOpenWeb, reorderOnly = edit.second, subtitle = subtitle,
            onChanged = { loadHeader(bypassCache = true) { loadTab(tab, 1, bypassCache = true) } })
        return
    }

    deleteState.pending?.let { pending ->
        AlertDialog(onDismissRequest = { deletes?.cancel(); heldDelete = null }, containerColor = tokens.cardFill,
            title = { Text(ownWorksDeleteTitle(pending), color = tokens.primaryInk, lineHeight = 28.sp) },
            text = { Text(ownWorksDeleteMessage(pending), color = tokens.secondaryInk, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = { scope.launch { deletes?.confirm() } }) {
                Text("Delete on AO3", color = tokens.destructive, lineHeight = 20.sp) } },
            dismissButton = { TextButton(onClick = { deletes?.cancel(); heldDelete = null }) { Text("Cancel", color = tokens.scopePalette.controlInk, lineHeight = 20.sp) } })
    }
    deleteState.error?.let { message ->
        AlertDialog(onDismissRequest = { deletes?.dismissError(); heldDelete = null }, containerColor = tokens.cardFill,
            title = { Text("Couldn’t delete", color = tokens.primaryInk, lineHeight = 28.sp) },
            text = { Text(message, color = tokens.secondaryInk, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = { deletes?.dismissError(); heldDelete = null }) { Text("OK", color = tokens.scopePalette.controlInk, lineHeight = 20.sp) } })
    }
    ProvidePushedShellChrome(
        hasSubjectHeader = true,
        customTitle = if (selection.isSelecting) "${selection.selectedIn(works?.works.orEmpty()).size} selected" else null,
        trailingContent = {
            if (!selection.isSelecting && !overview && onNewWork != null && isOwnWorks(signedInUsername, route.username) &&
                (isDashboard || tab == AuthorTab.Works)) {
                io.github.cidy02.kudos.ui.subject.ToolbarAddButton(onClick = onNewWork, accessibilityName = "New Work",
                    palette = tokens.scopePalette)
            }
            if (selection.isSelecting) {
                val loaded = works?.works.orEmpty()
                TextButton(onClick = { selection.toggleSelectAll(loaded.map { it.id }) }, enabled = loaded.isNotEmpty()) {
                    Text(if (loaded.isNotEmpty() && loaded.all { selection.isSelected(it.id) }) "Deselect All" else "Select All",
                        color = tokens.scopePalette.controlInk, lineHeight = 20.sp)
                }
                IconButton(onClick = selection::exit) { Icon(Icons.Default.Check, "Done", tint = tokens.scopePalette.controlInk) }
            } else if (!isDashboard && !overview && tab == AuthorTab.Works) {
                val activeCount = worksSort.activeCount + worksFilters.activeCountForRefine
                ToolbarCircleButton(onClick = { showingWorksFilters = true }, accessibilityName = "Sort and filter",
                    palette = tokens.scopePalette, isAccented = activeCount > 0,
                    modifier = Modifier.semantics {
                        if (activeCount > 0) stateDescription = "$activeCount active"
                        onClick(label = "Sort and filter the works on this page") { showingWorksFilters = true; true }
                    },
                    badge = activeCount.takeIf { it > 0 }?.toString()) {
                    Icon(Icons.Outlined.FilterList, null)
                }
            }
            if (!selection.isSelecting && ownWorks && !works?.works.isNullOrEmpty()) {
                ToolbarCircleButton(onClick = { selection.enter() }, accessibilityName = "Select Works", palette = tokens.scopePalette) {
                    Icon(Icons.Outlined.Checklist, null)
                }
            }
            if (!selection.isSelecting) Box {
                ToolbarCircleButton(
                    onClick = { showMenu = true },
                    accessibilityName = "More",
                    palette = palette
                ) {
                    Icon(Icons.Default.MoreVert, contentDescription = null)
                }
                DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false },
                    // The app's card colour and ink, as its other menus: Material's own fell through
                    // in OLED (A37 F12).
                    containerColor = tokens.cardFill) {
                    io.github.cidy02.kudos.ui.components.MatureWorkMenuItem { showMenu = false }
                    if (!isDashboard && !ownWorks && tab == AuthorTab.Works && !works?.works.isNullOrEmpty()) {
                        DropdownMenuItem(text = { Text("Select Works", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; selection.enter() })
                    }
                    if (isDashboard) {
                        DropdownMenuItem(text = { Text("About", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenAbout(route) })
                        DropdownMenuItem(
                            text = { Text("My Works", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenDashboardList?.invoke(AccountListType.MyWorks) }
                        )
                        DropdownMenuItem(
                            text = { Text("My Collections", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenAO3Collections?.invoke() }
                        )
                        DropdownMenuItem(
                            text = { Text("My Bookmarks", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenDashboardList?.invoke(AccountListType.Bookmarks) }
                        )
                        DropdownMenuItem(
                            text = { Text("My Subscriptions", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenDashboardList?.invoke(AccountListType.Subscriptions) }
                        )
                        DropdownMenuItem(
                            text = { Text("Marked for Later", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenDashboardList?.invoke(AccountListType.MarkedForLater) }
                        )
                        DropdownMenuItem(
                            text = { Text("My History", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenDashboardList?.invoke(AccountListType.History) }
                        )
                        HorizontalDivider()
                    }
                    if (!overview) {
                        DropdownMenuItem(
                            text = { Text("Ledger Mode", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { displayMode = AuthorDisplayMode.Ledger; showMenu = false }
                        )
                        DropdownMenuItem(
                            text = { Text("Detailed Mode", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { displayMode = AuthorDisplayMode.Detailed; showMenu = false }
                        )
                        if (isDashboard || tab != AuthorTab.About) DropdownMenuItem(
                            text = { Text(if (expandAll) "Collapse All" else "Expand All", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; expandAll = !expandAll }
                        )
                        HorizontalDivider()
                    }
                    // iOS: your own account's page (not a pseud's), on Works (not the Gifts tab), and not the dashboard.
                    if (onOpenStats != null && ownAccount && route.pseud == null && !isDashboard && tab == AuthorTab.Works &&
                        !showsGiftsDestination) {
                        DropdownMenuItem(
                            text = { Text("Stats", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { showMenu = false; onOpenStats() }
                        )
                    }
                    DropdownMenuItem(
                        text = { Text("Open on AO3", color = tokens.primaryInk, lineHeight = 22.sp) },
                        onClick = { showMenu = false; onOpenWeb(AO3AuthorUrls.userDashboardUrl(route.username, route.pseud) ?: "") }
                    )
                    // iOS `ShareLink(item: route.dashboardURL)`: the pseud's page when one is chosen.
                    AO3AuthorUrls.userDashboardUrl(route.username, route.pseud)?.let { profileUrl ->
                        DropdownMenuItem(
                            text = { Text("Share Profile", color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = {
                                showMenu = false
                                val send = android.content.Intent(android.content.Intent.ACTION_SEND)
                                    .setType("text/plain")
                                    .putExtra(android.content.Intent.EXTRA_TEXT, profileUrl)
                                shareContext.startActivity(android.content.Intent.createChooser(send, null))
                            }
                        )
                    }
                }
            }
        }
    )

    if (showingWorksFilters && tab == AuthorTab.Works && !isDashboard) {
        val source = works?.works.orEmpty()
        val visible = source.count { worksFilters.matchesSummary(it) }
        SearchFilterSheet(fandomContext = AO3SearchFilters.commaSeparatedValues(worksFilters.fandom),
            filters = worksFilters, onFiltersChange = { worksFilters = it },
            onApply = { showingWorksFilters = false }, onDismiss = { showingWorksFilters = false },
            onClear = { worksFilters = AO3SearchFilters() }, refine = true,
            canReset = worksFilters.activeCountForRefine > 0,
            refineMatchText = if (source.isEmpty()) null else refineMatchText(source.size, visible, 0),
            localTagSuggestions = LocalTagSuggestions(
                fandoms = source.flatMap { it.fandoms }.distinct(),
                characters = source.flatMap { it.characters }.distinct(),
                relationships = source.flatMap { it.relationships }.distinct(),
                freeforms = source.flatMap { it.freeforms }.distinct()),
            worksSort = worksSort, onApplyWorksSort = { next ->
                if (next != worksSort) { worksSort = next; loadTab(AuthorTab.Works, 1) }
            })
    }

    if (showingSubscriptionLogin) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { showingSubscriptionLogin = false },
            title = { Text("Log in to AO3") },
            text = { Text("Log in to your AO3 account to do this.") },
            confirmButton = {
                androidx.compose.material3.TextButton(onClick = { showingSubscriptionLogin = false; onLogin() }) { Text("Log In") }
            },
            dismissButton = {
                androidx.compose.material3.TextButton(onClick = { showingSubscriptionLogin = false }) { Text("Cancel") }
            }
        )
    }

    confirmingUnsubscribe?.let { form ->
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { confirmingUnsubscribe = null },
            title = { Text("Unsubscribe from ${route.username}?") },
            text = { Text("Unsubscribing here applies to the whole AO3 account, not only this pseud.") },
            confirmButton = {
                androidx.compose.material3.TextButton(onClick = { confirmingUnsubscribe = null; submitSubscription(form) }) {
                    Text("Unsubscribe", color = androidx.compose.material3.MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                androidx.compose.material3.TextButton(onClick = { confirmingUnsubscribe = null }) { Text("Cancel") }
            }
        )
    }
    pendingModeration?.let { form ->
        // AO3's own words: its heading, its notice, and what its two buttons say.
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { pendingModeration = null },
            title = { Text(form.title) },
            text = {
                androidx.compose.foundation.layout.Column(
                    Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState())
                ) { Text(form.message) }
            },
            confirmButton = {
                androidx.compose.material3.TextButton(onClick = { pendingModeration = null; confirmModeration(form) }) {
                    Text(form.submitLabel, color = if (form.kind.isUndo) androidx.compose.ui.graphics.Color.Unspecified
                        else androidx.compose.material3.MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                androidx.compose.material3.TextButton(onClick = { pendingModeration = null }) { Text(form.cancelLabel) }
            }
        )
    }
    profileMessage?.let { message ->
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { profileMessage = null },
            title = { Text("AO3 Profile") },
            text = { Text(message) },
            confirmButton = {
                androidx.compose.material3.TextButton(onClick = { profileMessage = null }) { Text("OK") }
            }
        )
    }

    Column(modifier.fillMaxSize()) {
    io.github.cidy02.kudos.ui.components.KudosRefreshBox(onRefresh = {
        refreshingProfile = true
        try {
            loadHeader(bypassCache = true)
            headerTask?.join()
            if (headerError == null && header != null && overview) {
                (overviewLoads.filterValues { it != AuthorSectionLoad.Idle }.keys + AuthorOverviewSection.About)
                    .map { loadOverview(it, bypassCache = true) }.joinAll()
            } else if (headerError == null && header != null && !isDashboard) {
                loadTab(tab, 1, bypassCache = true, keepContent = true)
                tabTask?.join()
                loadOwnStats(bypassCache = true)
            }
        } finally {
            if (headerTask?.isActive == true) headerTask?.cancel()
            if (tabTask?.isActive == true) tabTask?.cancel()
            refreshingProfile = false
        }
    }, modifier = Modifier.weight(1f)) {
    val rowEnv = LocalWorkRowEnvironment.current
    LazyColumn(
        modifier = Modifier
            .testTag("Author profile")
            .fillMaxSize()
            .subjectScreenWash(palette)
            .padding(horizontal = 16.dp),
        contentPadding = PaddingValues(top = 24.dp, bottom = 48.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        if (headerLoading && header == null) {
            item {
                // Below the bar like every other state of this page: it sat under the back button.
                Spacer(Modifier.height(WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 56.dp))
                io.github.cidy02.kudos.ui.subject.SubjectAuthorProfileSkeleton()
            }
        } else if (headerError != null && header == null) {
            if (headerError == AO3Error.NotFound) {
                item {
                    Spacer(Modifier.height(WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 56.dp))
                    EmptyStateCard(
                        title = "Author unavailable",
                        message = "AO3 could not find this user or pseud. It may have been renamed or deleted.",
                        primaryActionLabel = "Open on AO3",
                        onPrimaryAction = { onOpenWeb(route.dashboardUrl) }
                    )
                }
            } else {
                item {
                    Spacer(Modifier.height(WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 56.dp))
                    SubjectHeaderBlock(
                        kicker = if (isDashboard) "AO3 Account" else "AO3 Author",
                        title = route.displayName,
                        subtitle = route.pseud?.let { "Pseud of ${route.username}" },
                        palette = palette,
                        gutter = 0.dp
                    )
                }
                item {
                    ErrorStateCard(
                        title = "Couldn't load author",
                        message = headerError!!.displayMessage(),
                        primaryActionLabel = "Try Again",
                        onPrimaryAction = { loadHeader(bypassCache = true) }
                    )
                }
            }
        } else {
            val h = header
            if (h != null) {
                item {
                    Column(modifier = Modifier.padding(top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 56.dp)) {
                        if (usesAccountHeader) {
                            val subtitle = when {
                                isDashboard -> null
                                // The plain list only: under "In collections", or narrowed to
                                // complete works, AO3's count is of a different list.
                                tab == AuthorTab.Works && scopeState == AO3AuthorWorksScope.Works && route.pseud == null &&
                                    selectedFandom == null &&
                                    worksSort.completion == io.github.cidy02.kudos.network.ao3.author.AO3AuthorWorksCompletion.Any ->
                                    ownWorksLine(route.displayName, works?.summary?.total, stats)
                                else -> route.displayName
                            }
                            // Board 41's "Posting as" sits above the counts line, which keeps its
                            // works · words · kudos facts (iOS `accountHeader`).
                            val postingLine = if (ownWorksOrSeries) YourWorksFacts.postingPseud(route.pseud,
                                signedInUsername?.let { postingPseudChoices[it.trim().lowercase()] }, signedInUsername) else null
                            SubjectHeaderBlock(
                                kicker = "AO3 Account",
                                title = if (isDashboard) route.displayName else tab.label,
                                subtitle = subtitle.takeIf { postingLine == null },
                                palette = palette,
                                gutter = 0.dp,
                                trailing = postingLine?.let { line ->
                                    val below = YourWorksFacts.subtitleBelowPostingLine(subtitle, line)
                                    val lines: @Composable () -> Unit = { YourWorksPostingLines(line, below) }
                                    lines
                                }
                            )
                            if (h.pseuds.size > 1) {
                                Spacer(Modifier.size(8.dp))
                                AuthorPseudSelector(h.pseuds, route) { route = it }
                            }
                            if (ownWorksOrSeries) {
                                val countsScope = signedInUsername?.let {
                                    io.github.cidy02.kudos.account.AO3AccountListCountsCache.scope(it, sessionGeneration)
                                }
                                fun cached(key: String) = countsScope?.let { countsCache?.get(key, it) }
                                Spacer(Modifier.size(10.dp))
                                YourWorksSegmentControl(
                                    worksSelected = tab == AuthorTab.Works && !showsGiftsDestination,
                                    seriesSelected = tab == AuthorTab.Series,
                                    // The rows already read count only while they are the plain works list.
                                    worksCount = YourWorksFacts.works(h, route, cached(AccountListType.MyWorks.listKey),
                                        works?.takeIf { scopeState == AO3AuthorWorksScope.Works && selectedFandom == null }
                                            ?.works?.size ?: 0),
                                    seriesCount = YourWorksFacts.series(h, route,
                                        cached(io.github.cidy02.kudos.account.AO3AccountListCountsCache.SERIES),
                                        series?.series?.size ?: 0),
                                    draftsCount = YourWorksFacts.drafts(h,
                                        cached(io.github.cidy02.kudos.account.AO3AccountListCountsCache.DRAFTS)),
                                    onSelectWorks = { selectOwnTab(AuthorTab.Works) },
                                    onSelectSeries = { selectOwnTab(AuthorTab.Series) },
                                    onSelectDrafts = onOpenDrafts
                                )
                            }
                        } else if (overview) {
                            AuthorOverviewHeader(
                                header = h,
                                route = route,
                                about = about,
                                aboutLoad = overviewLoads[AuthorOverviewSection.About] ?: AuthorSectionLoad.Idle,
                                isOwnProfile = signedInUsername?.equals(route.username, ignoreCase = true) == true,
                                subscriptionBusy = subscriptionBusy || headerLoading,
                                moderationBusy = moderationBusy,
                                onSubscription = { form ->
                                    when {
                                        signedInUsername == null -> showingSubscriptionLogin = true
                                        seriesWrites == null -> onOpenWeb(form.actionUrl)
                                        // Leaving is asked first; joining is done at once (iOS).
                                        form.isSubscribed -> confirmingUnsubscribe = form
                                        else -> submitSubscription(form)
                                    }
                                },
                                // Block and Mute only open AO3's own confirm page as a dialog; nothing is sent until its button.
                                onModeration = { action ->
                                    if (seriesWrites == null) onOpenWeb(action.url) else beginModeration(action)
                                },
                                onSelectScope = { route = it },
                                onOpenWeb = onOpenWeb,
                                onRetryAbout = { loadOverview(AuthorOverviewSection.About, bypassCache = true) }
                            )
                        } else {
                            AO3AuthorHero(
                                header = h,
                                route = route,
                                profileTitle = about?.profileTitle ?: "",
                                // iOS `isOwnProfile`. It was always false, so your own page, reached from
                                // a byline, offered to subscribe to, mute and block yourself.
                                isOwnProfile = signedInUsername?.equals(route.username, ignoreCase = true) == true,
                                onSubscription = { form ->
                                    when {
                                        signedInUsername == null -> showingSubscriptionLogin = true
                                        seriesWrites == null -> onOpenWeb(form.actionUrl)
                                        // Leaving is asked first; joining is done at once (iOS).
                                        form.isSubscribed -> confirmingUnsubscribe = form
                                        else -> submitSubscription(form)
                                    }
                                },
                                // And while the page reloads after one: the button still holds the
                                // old form, and a tap resent it (A50 F2).
                                subscriptionBusy = subscriptionBusy || headerLoading,
                                moderationBusy = moderationBusy,
                                onModeration = { action ->
                                    if (seriesWrites == null) onOpenWeb(action.url) else beginModeration(action)
                                },
                                // iOS: AO3AuthorHero(...).cardRow(), 16 pt inside (AuthorProfileView.swift:231).
                                modifier = Modifier.cardRow().padding(16.dp)
                            )
                        }
                    }
                }

                if (!usesAccountHeader && !overview && h.pseuds.size > 1) {
                    item { AuthorPseudSelector(h.pseuds, route, card = true) { route = it } }
                }

            }
            
            if (h != null && (headerStale || tabStale)) item {
                io.github.cidy02.kudos.ui.components.CachedAO3DataRow()
            }

            if (isDashboard && h != null) {
                // Dashboard view
                item {
                    SectionRuleHeader(title = "Fandoms")
                    if (h.fandoms.isEmpty()) {
                        Text("No fandoms listed on AO3.", color = tokens.secondaryInk)
                    } else {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            (if (expandsFandoms) h.fandoms else h.fandoms.take(5)).forEach { fandom ->
                                val name = io.github.cidy02.kudos.browse.FandomDisplayName.bareTitle(fandom.name)
                                val count = fandom.workCount?.let { " (${it.compactCount()})" }.orEmpty()
                                SubjectChip(text = name + count, style = SubjectChipStyle.Pill(false),
                                    modifier = Modifier.heightIn(min = 44.dp).clickable(enabled = fandom.url.isNotBlank()) {
                                        onOpenWeb(fandom.url)
                                    })
                            }
                            if (h.fandoms.size > 5) SubjectChip(
                                text = if (expandsFandoms) "Collapse" else "Expand",
                                modifier = Modifier.heightIn(min = 44.dp).clickable { expandsFandoms = !expandsFandoms })
                        }
                    }
                }
                
                item {
                    SectionRuleHeader(title = "Recent works")
                    if (h.recentWorks == null) {
                        Text("Couldn't read recent works. Open the full list to try again.", color = tokens.secondaryInk)
                    } else if (h.recentWorks.isEmpty()) {
                        Text("No recent works visible on AO3.", color = tokens.secondaryInk)
                    } else {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            h.recentWorks.withoutHiddenRemote(rowEnv).forEach { work ->
                                AO3AuthorWorkCard(
                                    work = work,
                                    displayMode = displayMode,
                                    expandAll = expandAll,
                                    // iOS: the account's own dashboard carries them too.
                                    showsPerformance = isOwnWorks(signedInUsername, route.username),
                                    onOpenWork = onOpenWork
                                )
                            }
                        }
                    }
                    // iOS 1y: each section's "See all" sits below its cards, and stays when
                    // there are none or they could not be read.
                    onOpenDashboardList?.let { open -> DashboardSeeAll("works") { open(AccountListType.MyWorks) } }
                }
                
                item {
                    SectionRuleHeader(title = "Recent series")
                    if (h.recentSeries == null) {
                        Text("Couldn't read recent series. Open the full list to try again.", color = tokens.secondaryInk)
                    } else if (h.recentSeries.isEmpty()) {
                        Text("No recent series visible on AO3.", color = tokens.secondaryInk)
                    } else {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            h.recentSeries.forEach { s ->
                                AO3DashboardCompactCard(
                                    fandoms = s.fandoms,
                                    title = s.title,
                                    meta = seriesTallyParts(listOf(s), isPartial = false).joinToString(" · "),
                                    onClick = { onOpenSeriesSummary(s) }
                                )
                            }
                        }
                    }
                    DashboardSeeAll("series") {
                        onOpenSeries("https://archiveofourown.org/users/${route.username}/series")
                    }
                }
                
                item {
                    SectionRuleHeader(title = "Recent bookmarks")
                    if (h.recentBookmarks == null) {
                        Text("Couldn't read recent bookmarks. Open the full list to try again.", color = tokens.secondaryInk)
                    } else if (h.recentBookmarks.isEmpty()) {
                        Text("No recent bookmarks visible on AO3.", color = tokens.secondaryInk)
                    } else {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            // This card prints the title and cannot blur, so a concealed rating is left out.
                            h.recentBookmarks.filter { bookmark ->
                                val work = bookmark.work ?: return@filter true
                                val env = rowEnv
                                // Before settings load, judge with the default (Hide): never fail open.
                                val loaded = env != null && env.loaded
                                LibraryPrivacy.remoteRowVisibility(
                                    work.id.toString(), work.rating,
                                    if (loaded) env!!.index.findMatch(work) else null,
                                    if (loaded) env!!.privacy else LibraryPrivacy.UNREAD_SETTING,
                                    if (loaded) env!!.revealState else PrivacyRevealState()
                                ) == LibraryPrivacyVisibility.Visible
                            }.forEach { b ->
                                AO3DashboardCompactCard(
                                    fandoms = b.work?.fandoms ?: emptyList(),
                                    title = b.work?.title ?: "Bookmark",
                                    meta = "Bookmark",
                                    onClick = { b.work?.let(onOpenWork) }
                                )
                            }
                        }
                    }
                    DashboardSeeAll("bookmarks") { onOpenAuthorTab(route, AuthorTab.Bookmarks) }
                }
            } else if (overview && h != null) {
                authorOverviewItems(
                    header = h, route = route, popular = popular, series = series, bookmarks = bookmarks,
                    loads = overviewLoads, env = rowEnv,
                    onSeeAll = { target -> onSeeAll(route, target) },
                    onOpenWork = onOpenWork,
                    onOpenSeries = { onOpenSeriesSummary(it) },
                    onOpenFandom = { fandom -> onOpenWeb(fandom.url) },
                    onVisible = ::ensureOverviewSection,
                    onRetry = { loadOverview(it, bypassCache = true) }
                )
            } else if (!isDashboard) {
                val tabHasContent = when (tab) {
                    AuthorTab.Works -> works != null
                    AuthorTab.Series -> series != null
                    AuthorTab.Bookmarks -> bookmarks != null
                    AuthorTab.About -> about != null
                }
                if (tabLoading && page == 1 && !tabHasContent) {
                    item {
                        SubjectSkeletonList("Loading ${tab.label}", count = 4, scrollable = false)
                    }
                } else if (tabError != null && page == 1) {
                    item {
                        ErrorStateCard(
                            title = "Couldn't load ${tab.label.lowercase()}",
                            message = tabError!!,
                            primaryActionLabel = if (tab == AuthorTab.About) "Try Again" else "Retry",
                            onPrimaryAction = { loadTab(tab, page) }
                        )
                    }
                } else {
                    when (tab) {
                        AuthorTab.Works -> {
                            if (ownAccount) item {
                                LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    items(AO3AuthorWorksScope.entries.filter { it.acceptsWorkSearch || it == AO3AuthorWorksScope.Gifts }) { scopeVal ->
                                        // iOS `WorksScopeAndSort`: the screen's palette, whose accent is
                                        // lifted on dark themes (A70c: the raw red read as a different chip).
                                        SubjectChip(
                                            text = scopeVal.label,
                                            style = SubjectChipStyle.Pill(scopeState == scopeVal),
                                            palette = LocalKudosTokens.current.scopePalette,
                                            modifier = Modifier.clickable {
                                                if (scopeState != scopeVal) { scopeState = scopeVal; loadTab(tab, 1) }
                                            }
                                        )
                                    }
                                }
                            }
                            // Only over the plain list: AO3 offers the facet there alone, and "In
                            // collections" and Gifts would show fandoms that do not describe them.
                            val fandoms = header?.fandoms.orEmpty()
                            if (scopeState == AO3AuthorWorksScope.Works && fandoms.isNotEmpty()) item {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    SectionRuleHeader("Fandom")
                                    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        item {
                                            SubjectChip(text = "All", style = SubjectChipStyle.Pill(selectedFandom == null),
                                                palette = LocalKudosTokens.current.scopePalette,
                                                modifier = Modifier.clickable {
                                                    if (selectedFandom != null) { selection.exit(); selectedFandom = null; loadTab(tab, 1) }
                                                })
                                        }
                                        items(fandoms, key = { it.url }) { fandom ->
                                            val count = fandom.workCount?.let { " (${it.compactCount()})" }.orEmpty()
                                            SubjectChip(text = io.github.cidy02.kudos.browse.FandomDisplayName.bareTitle(fandom.name) + count,
                                                style = SubjectChipStyle.Pill(selectedFandom == fandom),
                                                palette = LocalKudosTokens.current.scopePalette,
                                                modifier = Modifier.clickable {
                                                    if (selectedFandom != fandom) { selection.exit(); selectedFandom = fandom; loadTab(tab, 1) }
                                                })
                                        }
                                    }
                                }
                            }
                            
                            val pageData = works
                            val visibleWorks = pageData?.works.orEmpty()
                                .filter { worksFilters.matchesSummary(it) }
                                .withoutHiddenRemote(rowEnv, selection.isSelecting)
                            item {
                                SectionRuleHeader(
                                    if (selection.isSelecting && ownWorks) "Your works" else if (scopeState == AO3AuthorWorksScope.Gifts) "Gifts" else "Works",
                                    count = visibleWorks.size.takeIf { !selection.isSelecting && it > 0 },
                                    countText = if (selection.isSelecting) "${selection.selectedIn(pageData?.works.orEmpty()).size} / ${pageData?.works.orEmpty().size}" else null
                                )
                            }
                            if (pageData == null || visibleWorks.isEmpty()) {
                                item { EmptyStateCard("No works", "No works by this author are visible to you on AO3.") }
                            } else {
                                items(visibleWorks, key = { it.id }) { work ->
                                    if (selection.isSelecting) {
                                        AO3AuthorWorkCard(work, displayMode, expandAll, ownWorks,
                                            onOpenWork = { selection.toggle(work.id) },
                                            selecting = true, selected = selection.isSelected(work.id))
                                    } else if (ownWorks && workFormRepository != null && seriesWrites != null) {
                                        OwnWorkRow(work, onAction = { action ->
                                            if (action == "delete") { heldDelete = deletes; deletes?.ask(listOf(work), multiple = false) }
                                            else rowAction = work to action
                                        }) { actions -> AO3AuthorWorkCard(work, displayMode, expandAll, true, onOpenWork, actions = actions) }
                                    } else AO3AuthorWorkCard(work, displayMode, expandAll, false, onOpenWork)
                                }
                                item {
                                    AuthorLoadMoreRow(
                                        page = pageData.currentPage,
                                        total = pageData.totalPages,
                                        loading = tabLoading,
                                        onNext = { loadTab(AuthorTab.Works, pageData.currentPage + 1) },
                                        loadMoreError = tabError?.takeIf { page > 1 },
                                        onRetry = { loadTab(tab, page) }
                                    )
                                }
                            }
                        }
                        AuthorTab.Series -> {
                            val pageData = series
                            if (pageData == null || pageData.series.isEmpty()) {
                                if (pageData != null && ownAccount) item {
                                    EmptyStateCard("You have not made a series.",
                                        "A series groups your works in reading order. Create one on AO3, then refresh this page to see it here.")
                                    SubjectFormRow("New series on AO3", showsDisclosure = true,
                                        onClick = { onOpenWeb("https://archiveofourown.org/series/new") })
                                    Text("This opens AO3 in Browse, where you can create the series.", color = tokens.secondaryInk,
                                        fontSize = 11.5.sp, lineHeight = 17.sp)
                                } else item { EmptyStateCard("No series", "No series by this author are visible to you on AO3.") }
                            } else {
                                // iOS: a List section header, at the cards' edge (AuthorProfileContentSections.swift:560).
                                item { SectionRuleHeader(title = "Series", count = pageData.series.size, gutter = 0.dp) }
                                val tally = seriesTallyParts(pageData.series, pageData.totalPages > 1)
                                if (tally.isNotEmpty()) item {
                                    Text(tally.joinToString(" · "), color = tokens.secondaryInk,
                                        fontSize = 12.sp, lineHeight = 18.sp)
                                }
                                items(pageData.series, key = { it.id }) { s ->
                                    val canEdit = io.github.cidy02.kudos.network.ao3.author.isSeriesCreator(s.creatorUsernames, signedInUsername) &&
                                        seriesFormRepository != null && seriesWrites != null
                                    var menu by remember(s.id) { mutableStateOf(false) }
                                    val actions: (@Composable () -> Unit)? = if (!canEdit) null else {
                                        {
                                            Box {
                                                ToolbarCircleButton(onClick = { menu = true }, accessibilityName = "Actions for ${s.title}",
                                                    palette = palette) { Icon(Icons.Default.MoreVert, null) }
                                                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = tokens.cardFill) {
                                                    DropdownMenuItem(text = { Text("Edit", color = tokens.primaryInk, lineHeight = 20.sp) },
                                                        onClick = { menu = false; editingSeries = s to false })
                                                    DropdownMenuItem(text = { Text("Reorder", color = tokens.primaryInk, lineHeight = 20.sp) },
                                                        onClick = { menu = false; editingSeries = s to true })
                                                }
                                            }
                                        }
                                    }
                                    AO3SeriesRow(series = s, displayMode = displayMode, onOpenSeries = { onOpenSeriesSummary(s) },
                                        onOpenAuthor = onOpenAuthor,
                                        trailingContent = actions)
                                }
                                item {
                                    AuthorLoadMoreRow(
                                        page = pageData.currentPage,
                                        total = pageData.totalPages,
                                        loading = tabLoading,
                                        onNext = { loadTab(AuthorTab.Series, pageData.currentPage + 1) },
                                        loadMoreError = tabError?.takeIf { page > 1 },
                                        onRetry = { loadTab(tab, page) },
                                        showsCard = true
                                    )
                                }
                            }
                        }
                        AuthorTab.Bookmarks -> {
                            item {
                                Text("Bookmarks", color = tokens.secondaryInk, fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp,
                                    modifier = Modifier.padding(horizontal = SubjectMetrics.gutter).semantics { heading() })
                            }
                            val pageData = bookmarks
                            if (pageData == null || pageData.bookmarks.isEmpty()) {
                                item { EmptyStateCard("No visible bookmarks", "No bookmarks by this author are visible to you on AO3.") }
                            } else {
                                items(pageData.bookmarks.filter { it.work?.keptForPrivacy(rowEnv, selection.isSelecting) != false }, key = { it.id }) { bm ->
                                    // iOS: the note, the tags, Rec and the day are in the work's
                                    // card, as on the reader's own Bookmarks. They sat loose
                                    // under it here.
                                    bm.work?.let { work ->
                                        AO3AuthorWorkCard(
                                            work = work,
                                            displayMode = displayMode,
                                            expandAll = expandAll,
                                            showsPerformance = false,
                                            onOpenWork = onOpenWork,
                                            bookmark = bm.asLedgerBookmark()
                                        )
                                    } ?: AO3BookmarkFootnote(bookmark = bm)
                                }
                                item {
                                    AuthorLoadMoreRow(
                                        page = pageData.currentPage,
                                        total = pageData.totalPages,
                                        loading = tabLoading,
                                        onNext = { loadTab(AuthorTab.Bookmarks, pageData.currentPage + 1) },
                                        loadMoreError = tabError?.takeIf { page > 1 },
                                        onRetry = { loadTab(tab, page) },
                                        showsCard = true
                                    )
                                }
                            }
                        }
                        AuthorTab.About -> {
                            val a = about
                            if (a == null) {
                                item { EmptyStateCard("Profile details unavailable", "Kudos could not read this AO3 profile page.") }
                            } else {
                                // iOS's three sections, each a heading over a panel. They were loose
                                // lines under a second copy of the profile's title, which the header
                                // already shows, and the bio was one grey paragraph without its links.
                                item {
                                    AuthorAboutSection("Bio") {
                                        if (a.bioHtml.isBlank()) {
                                            Text("This user has not added a bio.", color = tokens.secondaryInk,
                                                fontSize = 15.sp, modifier = Modifier.padding(14.dp))
                                        } else {
                                            io.github.cidy02.kudos.ui.components.AO3RichText(
                                                a.bioHtml, modifier = Modifier.padding(14.dp))
                                        }
                                    }
                                }
                                if (a.pseuds.isNotEmpty()) item {
                                    AuthorAboutSection("Pseuds") {
                                        a.pseuds.forEachIndexed { index, p ->
                                            if (index > 0) SubjectRowSeparator()
                                            val current = route.pseud.equals(p.route.pseud, true)
                                            SubjectFormRow(
                                                p.name,
                                                leadingIcon = Icons.Outlined.Person,
                                                onClick = { if (!current) route = p.route },
                                                trailing = if (current) { {
                                                    Icon(Icons.Filled.Check, "Selected", tint = LocalSubjectPalette.current.controlInk,
                                                        modifier = Modifier.size(18.dp))
                                                } } else null
                                            )
                                        }
                                    }
                                }
                                val facts = listOfNotNull(
                                    route.pseud?.let { "Selected Pseud" to it },
                                    a.joinedDate.takeIf { it.isNotBlank() }?.let { "Joined" to it },
                                    a.userId?.let { "User ID" to "%,d".format(it) }
                                )
                                if (facts.isNotEmpty()) item {
                                    AuthorAboutSection("Account") {
                                        facts.forEachIndexed { index, (label, value) ->
                                            if (index > 0) SubjectRowSeparator()
                                            SubjectFormRow(label, value = value)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    }
    if (selection.isSelecting) {
        val picked = selection.selectedIn(works?.works.orEmpty())
        if (ownWorks && seriesWrites != null) OwnWorksBulkBar(picked.size, deleteState.busy,
            onEdit = { focus ->
                bulkFocus = focus
                bulkModel = WritingBulkEditState(picked.map { it.id }, seriesWrites, sessionGeneration)
            }, onDelete = { heldDelete = deletes; deletes?.ask(picked) }, modifier = Modifier.padding(16.dp).navigationBarsPadding())
    }
    if (!ownWorks && workImporter != null) {
        io.github.cidy02.kudos.ui.components.RemoteWorkSelectionActions(
            selection, works?.works.orEmpty(), workImporter, readingQueueRepository)
    }

    }

}

@Composable
internal fun AuthorLoadMoreRow(
    page: Int, total: Int, loading: Boolean, onNext: () -> Unit,
    loadMoreError: String? = null, onRetry: () -> Unit = onNext,
    showsCard: Boolean = false
) {
    if (loadMoreError != null) {
        val tokens = LocalKudosTokens.current
        Column(if (showsCard) Modifier.cardRow() else Modifier.subjectPanel()) {
            Text(loadMoreError, color = tokens.secondaryInk, fontSize = 14.sp,
                lineHeight = 20.sp, modifier = Modifier.padding(16.dp))
            TextButton(onClick = onRetry, enabled = !loading) { Text("Try Loading More") }
        }
    } else if (page < total || loading) {
        TextButton(onClick = onNext, enabled = !loading,
            modifier = Modifier.fillMaxWidth().then(if (showsCard) Modifier.cardRow() else Modifier)) {
            Text(if (loading) "Loading…" else "Load More", color = LocalKudosTokens.current.primaryInk)
            Spacer(Modifier.weight(1f))
            Text("Page $page of $total", color = LocalKudosTokens.current.secondaryInk, fontSize = 13.sp)
        }
    }
}

/**
 * iOS 1u's line under the writer's own Works: "12 works · 248,400 words · 3,812 kudos". The
 * count is AO3's own heading for the list; without it the line is the name alone, and without
 * the totals it is the count and the name, as it was before they were read.
 */
internal fun ownWorksLine(name: String, count: Int?, stats: io.github.cidy02.kudos.network.ao3.author.AO3UserStats?): String {
    if (count == null) return name
    fun figure(value: Int) = java.text.NumberFormat.getIntegerInstance().format(value)
    val parts = listOfNotNull("${figure(count)} ${if (count == 1) "work" else "works"}",
        stats?.wordCount?.let { "${figure(it)} words" }, stats?.kudos?.let { "${figure(it)} kudos" })
    return if (parts.size > 1) parts.joinToString(" · ") else "${parts[0]} · $name"
}

/** iOS `AuthorDashboardSections.seeAll`: the way from a dashboard section to its whole list. */
@Composable
private fun DashboardSeeAll(what: String, onClick: () -> Unit) {
    TextButton(onClick = onClick) {
        Text("See all $what", color = LocalKudosTokens.current.scopePalette.controlInk, fontWeight = FontWeight.Medium)
    }
}

/** iOS AuthorProfileView.seriesTallyParts; sums apply only to the displayed series page. */
internal fun seriesTallyParts(
    series: List<io.github.cidy02.kudos.network.ao3.author.AO3AuthorSeriesSummary>, isPartial: Boolean
): List<String> {
    fun count(value: Long) = String.format(java.util.Locale.US, "%,d", value)
    val parts = buildList {
        val works = series.mapNotNull { it.workCount }
        if (works.isNotEmpty()) {
            val total = works.sumOf { it.toLong() }
            add("${count(total)} ${if (total == 1L) "work" else "works"}")
        }
        val words = series.mapNotNull { it.words }
        if (words.isNotEmpty()) add("${count(words.sumOf { it.toLong() })} words")
    }
    return if (isPartial && parts.isNotEmpty())
        listOf("${parts.joinToString(", ")} in the ${count(series.size.toLong())} loaded series") else parts
}
