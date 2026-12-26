package io.github.cidy02.kudos.app

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.runtime.CompositionLocalProvider
import io.github.cidy02.kudos.ui.components.LocalSharedTransitionScope
import io.github.cidy02.kudos.ui.components.LocalAnimatedVisibilityScope
import androidx.navigation.NavBackStackEntry
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.map
import androidx.navigation.NavDeepLink
import androidx.navigation.NavGraphBuilder
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.SideEffect
import io.github.cidy02.kudos.account.AO3CollectionsScreen
import io.github.cidy02.kudos.account.AO3DashboardScreen
import io.github.cidy02.kudos.account.AO3PreferencesScreen
import io.github.cidy02.kudos.account.AboutScreen
import io.github.cidy02.kudos.account.AccountWorksListScreen
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.account.AccountScreen
import io.github.cidy02.kudos.account.AccountViewModel
import io.github.cidy02.kudos.account.BugReportScreen
import io.github.cidy02.kudos.account.AO3AccountListCountsCache
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.auth.AO3NativeLoginScreen
import io.github.cidy02.kudos.auth.usernameOrNull
import io.github.cidy02.kudos.author.AuthorProfileScreen
import io.github.cidy02.kudos.author.AuthorWorksScreen
import io.github.cidy02.kudos.backup.BackupScreen
import io.github.cidy02.kudos.browse.BrowseScreen
import io.github.cidy02.kudos.browse.FandomVisits
import io.github.cidy02.kudos.browse.FandomListScreen
import io.github.cidy02.kudos.browse.FandomWorksScreen
import io.github.cidy02.kudos.comments.CommentsScreen
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.home.HomeScreen
import io.github.cidy02.kudos.home.HomeShellChrome
import io.github.cidy02.kudos.network.ao3.browse.AO3MediaCategory
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.web.AO3WebViewFallbackScreen
import io.github.cidy02.kudos.library.CollectionDetailScreen
import io.github.cidy02.kudos.library.CollectionsScreen
import io.github.cidy02.kudos.library.LibraryFilterRequest
import io.github.cidy02.kudos.library.LibraryScreen
import io.github.cidy02.kudos.library.RecentlyDeletedScreen
import io.github.cidy02.kudos.library.QueueDetailScreen
import io.github.cidy02.kudos.library.ReadingQueueBrowserScreen
import io.github.cidy02.kudos.library.ReadingStatisticsScreen
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentTarget
import io.github.cidy02.kudos.reader.ReaderScreen
import io.github.cidy02.kudos.reader.ReaderViewModel
import io.github.cidy02.kudos.search.SearchScreen
import io.github.cidy02.kudos.settings.AvailabilitySweepScreen
import io.github.cidy02.kudos.settings.SettingsScreen
import io.github.cidy02.kudos.works.WorkDetailScreen
import io.github.cidy02.kudos.works.WorkDetailSource

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun AppNavHost(
    container: KudosAppContainer,
    navController: NavHostController,
    modifier: Modifier = Modifier,
    startDestination: String = Routes.Home,
    shellChrome: HomeShellChrome? = null,
    libraryChrome: io.github.cidy02.kudos.library.LibraryShellChrome? = null,
    writingChrome: io.github.cidy02.kudos.writing.WritingShellChrome? = null,
    onOpenAccount: () -> Unit = {},
    accountRoutesOnly: Boolean = false,
    onLeaveAccount: (rootRoute: String, destinationRoute: String?) -> Unit = { _, _ -> },
    showsWritingTab: Boolean = false
) {
    fun NavGraphBuilder.sharedComposable(
        route: String,
        arguments: List<androidx.navigation.NamedNavArgument> = emptyList(),
        deepLinks: List<NavDeepLink> = emptyList(),
        content: @Composable AnimatedVisibilityScope.(NavBackStackEntry) -> Unit
    ) {
        if (!accountRoutesOnly || Routes.belongsOnAccountSheet(route)) {
            registerSharedComposable(route, arguments, deepLinks, content)
        }
    }

    fun leaveAccount(rootRoute: String, destinationRoute: String? = null) {
        // The live answer too: Start Writing reveals the tab before this composition sees it.
        val writingShown = showsWritingTab || container.writingTabController.showsWritingTab
        val effectiveRoot = if (rootRoute == Routes.Writing && !writingShown) Routes.Home else rootRoute
        if (accountRoutesOnly) {
            onLeaveAccount(effectiveRoot, destinationRoute)
        } else {
            navController.navigateShellRoot(effectiveRoot)
            destinationRoute?.let(navController::navigate)
        }
    }

    /**
     * iOS `StudioStartWritingAction.createFirstDocument` from Account or Settings: makes the first manuscript, shows the
     * Writing tab, then opens the editor (on the Writing tab when leaving the Account sheet). Returns the alert's message
     * when the store refuses, else null.
     */
    val startWritingLocally: suspend () -> String? = {
        try {
            val store = container.writingDocumentStore
            val target = io.github.cidy02.kudos.writing.studio.StudioStartWritingAction.createFirstDocument(store) {
                container.writingTabController.noteLocalDocumentCreated()
                WritingTabEvents.notifyLocalDocumentsChanged(store.root)
            }
            if (accountRoutesOnly) leaveAccount(Routes.Writing, target.route()) else navController.navigate(target.route())
            null
        } catch (error: kotlinx.coroutines.CancellationException) {
            throw error
        } catch (error: Exception) {
            io.github.cidy02.kudos.writing.studio.StudioStartWritingAction.errorMessage(error)
        }
    }

    // The app-wide link router (iOS `AppRouter.open` / `openAO3Link`). Every tapped link goes
    // through [AO3LinkRouter]: refused unless http(s), AO3 pages in the app, others in the
    // phone's browser. Rebuilt each composition so it sees the current Writing-tab state.
    val linkContext = androidx.compose.ui.platform.LocalContext.current
    val dispatchLink by androidx.compose.runtime.rememberUpdatedState<(AO3LinkAction) -> Unit>({ action ->
        when (val step = AO3LinkRouter.navigation(action, onAccountSheet = accountRoutesOnly,
            isDemo = io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive)) {
            is AO3LinkRouter.Navigation.Push -> navController.navigate(step.route)
            is AO3LinkRouter.Navigation.LeaveAccount -> leaveAccount(step.rootRoute, step.route)
            is AO3LinkRouter.Navigation.External -> runCatching {
                linkContext.startActivity(
                    android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(step.url))
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }
            AO3LinkRouter.Navigation.None -> Unit
        }
    })
    val linkOpener = remember {
        object : AO3LinkOpener {
            override fun open(url: String) = dispatchLink(AO3LinkRouter.open(url))
            override fun openAO3Link(url: String) = dispatchLink(AO3LinkRouter.openAO3Link(url))
        }
    }

    /** iOS `router.open`: AO3 pages in the app's web view (via Browse from Account), others outside. */
    fun openExternalWeb(url: String) = linkOpener.open(url)

    fun openLibraryFilter(prepare: () -> Unit) {
        prepare()
        leaveAccount(Routes.libraryFilterRoot(), null)
    }
    // The only state left here (T-90): a small id-keyed cache so opening Work
    // Detail from a search/browse/account-list result still shows instantly
    // from the AO3WorkSummary already in hand, without carrying the full
    // object through the route itself. Keyed by AO3 work id, so unlike the
    // single shared vars this replaced, two different works never collide -
    // an older back-stack entry's lookup by its own id is unaffected by a
    // newer entry adding a different id. A miss (evicted, or reached another
    // way) just falls back to the same AO3 fetch WorkDetailSource.Ao3WorkId
    // already does.
    // Kept through the process being killed. In memory only, a work's page came back from a
    // kill by its id alone: "AO3 Work 11", without its title, summary or chapter count.
    val remoteSummaryCache = androidx.compose.runtime.saveable.rememberSaveable(saver = RemoteSummaryCacheSaver) {
        mutableMapOf<Long, AO3WorkSummary>()
    }
    // Browse leaves composition the moment a fandom opens, which cancels the
    // screen's own scope before the visit row is written.
    val visitScope = rememberCoroutineScope()
    fun rememberVisit(name: String) {
        visitScope.launch {
            FandomVisits.markVisited(container.database.readingLogDao(), name)
        }
    }

    fun navigateToWorkDetail(source: WorkDetailSource) {
        if (source is WorkDetailSource.RemoteSummary) {
            remoteSummaryCache[source.summary.id] = source.summary
        }
        navController.navigate(Routes.workDetail(NavArgCodecs.encodeWorkDetailSource(source)))
    }

    fun resolveWorkDetailSource(encoded: String): WorkDetailSource? {
        val decoded = NavArgCodecs.decodeWorkDetailSource(encoded) ?: return null
        if (decoded is WorkDetailSource.Ao3WorkId) {
            remoteSummaryCache[decoded.workId]?.let { return WorkDetailSource.RemoteSummary(it) }
        }
        return decoded
    }

    io.github.cidy02.kudos.ui.components.ProvideWorkRowActions(
        repository = container.workRepository, queues = container.readingQueueRepository,
        downloads = container.downloadQueue, importer = container.workImporter,
        settingsRepository = container.settingsRepository, privacyGate = container.privacyGate,
        openDetails = { navigateToWorkDetail(WorkDetailSource.LocalWork(it)) },
        openReader = { navController.navigate(Routes.reader(it)) },
        openComments = { navController.navigate(Routes.comments(it)) }
    ) {
    SharedTransitionLayout {
        CompositionLocalProvider(LocalSharedTransitionScope provides this, LocalAO3LinkOpener provides linkOpener) {
            NavHost(
                navController = navController,
                startDestination = startDestination,
                modifier = modifier
            ) {
        sharedComposable(Routes.Home) {
            HomeScreen(
                libraryRepository = container.libraryRepository,
                workRepository = container.workRepository,
                metadataRepository = container.metadataRepository,
                authRepository = container.authRepository,
                accountListRepository = container.accountListRepository,
                privacyGate = container.privacyGate,
                queueRepository = container.readingQueueRepository,
                downloadQueue = container.downloadQueue,
                workImporter = container.workImporter,
                authorRepository = container.authorRepository,
                inboxRepository = container.inboxRepository,
                shellChrome = shellChrome,
                readingLogDao = container.database.readingLogDao(),
                onOpenAccount = onOpenAccount,
                onOpenWork = { workId ->
                    navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                },
                onOpenReader = { workId ->
                    navController.navigate(Routes.reader(workId))
                },
                onOpenRemoteWork = { summary ->
                    navigateToWorkDetail(WorkDetailSource.RemoteSummary(summary))
                },
                onOpenFollowing = {
                    navController.navigate(
                        Routes.accountList(
                            NavArgCodecs.encodeAccountListType(AccountListType.Subscriptions)
                        )
                    )
                },
                onOpenLibrary = { navController.navigate(Routes.Library) },
                onOpenBrowse = { navController.navigate(Routes.Browse) },
                onOpenSection = { kind, isSelecting, selection ->
                    if (kind == io.github.cidy02.kudos.home.HomeSectionKind.ReadingNow) {
                        navController.navigateShellRoot(Routes.Library)
                        navController.navigate(Routes.librarySection(kind.id)) { launchSingleTop = true }
                    } else {
                        navController.navigate(Routes.homeSection(kind.id, isSelecting, selection))
                    }
                },
                onOpenComments = { workId ->
                    navController.navigate(Routes.comments(workId))
                },
                onOpenQueue = { queueId ->
                    navController.navigate(Routes.readingQueues(queueId))
                },
                onOpenQueues = {
                    navController.navigate(Routes.readingQueues())
                },
                onOpenCollection = { collectionId ->
                    navController.navigate(Routes.collectionDetail(collectionId))
                },
                onOpenReadingInsights = { navController.navigate(Routes.ReadingStatistics) }
            )
        }
        sharedComposable(Routes.Library) {
            val authState by container.authRepository.state.collectAsState()
            val generation by container.authRepository.generation.collectAsState()
            val accountScope = (authState as? AO3AuthState.SignedIn)?.username?.let {
                AO3AccountListCountsCache.scope(it, generation)
            }
            LibraryScreen(
                repository = container.libraryRepository,
                workRepository = container.workRepository,
                metadataRefresh = io.github.cidy02.kudos.works.WorkMetadataRefresh(
                    container.workRepository, container.metadataRepository
                ),
                workImporter = container.workImporter,
                settingsRepository = container.settingsRepository,
                queueRepository = container.readingQueueRepository,
                downloadQueue = container.downloadQueue,
                readingLogDao = container.database.readingLogDao(),
                privacyGate = container.privacyGate,
                libraryChrome = libraryChrome,
                onOpenWork = { workId ->
                    navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                },
                onOpenReader = { workId ->
                    navController.navigate(Routes.reader(workId))
                },
                onOpenRecentlyDeleted = { navController.navigate(Routes.RecentlyDeleted) },
                onOpenReadingQueues = { navController.navigate(Routes.readingQueues()) },
                onOpenReadingStatistics = { navController.navigate(Routes.ReadingStatistics) },
                onOpenCollections = { navController.navigate(Routes.Collections) },
                onOpenQueue = { queueId ->
                    // Shelf tile → browser pre-selected on that queue (not straight to detail).
                    navController.navigate(Routes.readingQueues(queueId))
                },
                onOpenCollection = { collectionId ->
                    navController.navigate(Routes.collectionDetail(collectionId))
                },
                onOpenComments = { workId ->
                    navController.navigate(Routes.comments(workId))
                },
                onOpenAO3List = { type ->
                    navController.navigate(Routes.accountList(NavArgCodecs.encodeAccountListType(type)))
                },
                onOpenSection = { kind -> navController.navigate(Routes.librarySection(kind.id)) },
                ao3ListCount = { kind ->
                    accountScope?.let { container.accountListCountsCache.get(kind, it)?.displayText }
                },
                onOpenBrowse = { navController.navigateShellRoot(Routes.Browse) }
            )
        }
        sharedComposable(Routes.Collections) {
            CollectionsScreen(
                workRepository = container.workRepository,
                repository = container.libraryRepository,
                privacyGate = container.privacyGate,
                onOpenCollection = { collectionId ->
                    navController.navigate(Routes.collectionDetail(collectionId))
                }
            )
        }
        sharedComposable(
            Routes.CollectionDetail,
            arguments = listOf(Routes.navArgOf("collectionId"))
        ) { backStackEntry ->
            val collectionId = Routes.routeArg(backStackEntry, "collectionId")
            if (collectionId == null) {
                navController.popBackStack()
            } else {
                CollectionDetailScreen(
                    collectionId = collectionId,
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    downloadQueue = container.downloadQueue,
                    queueRepository = container.readingQueueRepository,
                    workImporter = container.workImporter,
                    onOpenComments = { navController.navigate(Routes.comments(it)) },
                    onOpenWork = { workId ->
                        navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                    },
                    onOpenReader = { workId ->
                        navController.navigate(Routes.reader(workId))
                    },
                    onCollectionDeleted = { navController.popBackStack() }
                )
            }
        }
        sharedComposable(
            Routes.ReadingQueues,
            arguments = listOf(
                navArgument("queueId") {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                }
            )
        ) { backStackEntry ->
            val initialQueueId = Routes.routeArg(backStackEntry, "queueId")
            ReadingQueueBrowserScreen(
                repository = container.readingQueueRepository,
                workImporter = container.workImporter,
                onOpenComments = { navController.navigate(Routes.comments(it)) },
                workRepository = container.workRepository,
                initialQueueId = initialQueueId,
                onOpenWork = { workId ->
                    navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                },
                onOpenReader = { workId ->
                    navController.navigate(Routes.reader(workId))
                },
                onManageQueue = { queueId ->
                    navController.navigate(Routes.queueDetail(queueId))
                },
                epubBytes = { workId -> epubByteCount(container, workId) },
                metadataRefresh = io.github.cidy02.kudos.works.WorkMetadataRefresh(
                    container.workRepository,
                    container.metadataRepository
                ),
                settingsRepository = container.settingsRepository,
                privacyGate = container.privacyGate,
                downloadQueue = container.downloadQueue
            )
        }
        sharedComposable(
            Routes.QueueDetail,
            arguments = listOf(Routes.navArgOf("queueId"))
        ) { backStackEntry ->
            val queueId = Routes.routeArg(backStackEntry, "queueId")
            if (queueId == null) {
                navController.popBackStack()
            } else {
                QueueDetailScreen(
                    queueId = queueId,
                    origin = if (runCatching { navController.getBackStackEntry(Routes.Library) }.isSuccess) "Library" else "Home",
                    repository = container.readingQueueRepository,
                    settingsRepository = container.settingsRepository,
                    epubBytes = { workId -> epubByteCount(container, workId) },
                    onOpenWork = { workId ->
                        navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                    },
                    onShowOnlyTag = { name ->
                        io.github.cidy02.kudos.library.QueueShowOnlyTag.name = name
                        navController.popBackStack()
                    }
                )
            }
        }
        sharedComposable(Routes.Writing) {
            io.github.cidy02.kudos.writing.WritingScreen(
                authRepository = container.authRepository,
                draftsRepository = container.writingDraftsRepository,
                authorRepository = container.authorRepository,
                inboxRepository = container.inboxRepository,
                countsCache = container.accountListCountsCache,
                postingPseudStore = container.postingPseudStore,
                settingsRepository = container.settingsRepository,
                documentStore = container.writingDocumentStore,
                dayLog = container.writingDayLog,
                shellChrome = writingChrome,
                tabController = container.writingTabController,
                onNewWork = {
                    navController.navigate(io.github.cidy02.kudos.account.WritingWorkDestination.route())
                },
                onOpenDraft = { workId ->
                    navController.navigate(io.github.cidy02.kudos.account.WritingWorkDestination.route(workId))
                },
                onOpenDrafts = { navController.navigate(Routes.WritingDrafts) },
                onOpenWorks = {
                    navController.navigate(
                        Routes.accountList(NavArgCodecs.encodeAccountListType(AccountListType.MyWorks))
                    )
                },
                onOpenSeries = {
                    container.authRepository.username()?.let { username ->
                        navController.navigate(
                            Routes.authorProfile(username, io.github.cidy02.kudos.author.AuthorTab.Series)
                        )
                    }
                },
                onOpenCollections = { navController.navigate(Routes.AO3Collections) },
                onOpenInbox = { navController.navigate(Routes.AccountInbox) },
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onOpenSettings = { navController.navigate(Routes.Settings) { launchSingleTop = true } },
                onOpenLocalDocument = { target -> navController.navigate(target.route()) },
                onOpenAO3Work = { work -> navigateToWorkDetail(WorkDetailSource.RemoteSummary(work)) },
                onOpenWorkFiles = { itemID -> navController.navigate(Routes.studioWorkFiles(itemID)) },
                onOpenRecentlyDeleted = { navController.navigate(Routes.StudioRecentlyDeleted) },
                onOpenLocalChapter = { workID, chapterID, title ->
                    navController.navigate(Routes.localDocument(workID.uuidStringForRoute(),
                        chapterID?.uuidStringForRoute(), title))
                }
            )
        }
        sharedComposable(Routes.StudioWorkFiles, arguments = listOf(
            navArgument("item") { type = NavType.StringType; defaultValue = "" }
        )) { entry ->
            val itemID = entry.arguments?.getString("item").orEmpty()
            val store = container.writingDocumentStore
            val authState by container.authRepository.state.collectAsState()
            val generation by container.authRepository.generation.collectAsState()
            val isSignedIn = authState is AO3AuthState.SignedIn
            val registry = io.github.cidy02.kudos.writing.studio.documents.StudioWorkItemRegistry
            val initial by androidx.compose.runtime.produceState(registry.item(itemID), itemID) {
                if (value == null) value = registry.fallbackItem(itemID, store)
                if (value == null) navController.popBackStack()
            }
            val item = initial
            if (item != null) {
                val workForms = remember(container) {
                    io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(
                        container.authenticatedClient, container.authRepository)
                }
                // iOS `workPrivacyBoundary(.ownManuscript(ao3ID:rating:))`: a known adult rating, from the listing or a
                // library copy, covers the folder under Hide Mature until it is revealed for the session.
                val privacy by remember(container) {
                    container.settingsRepository.settings.map { it.privacy }
                }.collectAsState(initial = io.github.cidy02.kudos.library.LibraryPrivacy.UNREAD_SETTING)
                val library by remember(container) {
                    container.libraryRepository.observeSavedWorks()
                }.collectAsState(initial = emptyList())
                val reveal by container.privacyGate.state.collectAsState()
                val privacyTarget = io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesPrivacy.target(
                    item.ao3WorkID, item.ao3Rating, library)
                val concealed = io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesPrivacy.isConcealed(
                    privacyTarget, privacy, reveal)
                val concealedNow = androidx.compose.runtime.rememberUpdatedState(concealed)
                val revealActivity = androidx.activity.compose.LocalActivity.current as?
                    androidx.fragment.app.FragmentActivity
                val controller = remember(item.id) {
                    io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesController(
                        initialWork = item,
                        store = store,
                        isSignedIn = { container.authRepository.state.value is AO3AuthState.SignedIn },
                        loadAO3Chapters = { workID -> workForms.loadChapters(workID) },
                        onChanged = { WritingTabEvents.notifyLocalDocumentsChanged(store.root) },
                        sessionKey = {
                            (container.authRepository.state.value as? AO3AuthState.SignedIn)?.username?.let {
                                "${it.lowercase()}|${container.authRepository.generation.value}"
                            }
                        },
                        isConcealed = { concealedNow.value },
                    )
                }
                androidx.compose.runtime.key(generation) {
                    io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesScreen(
                        controller = controller,
                        isSignedIn = isSignedIn,
                        onOpen = { route ->
                            when (route) {
                                is io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesRoute.LocalChapter ->
                                    navController.navigate(Routes.localDocument(route.workID.uuidStringForRoute(),
                                        route.chapterID.uuidStringForRoute(), route.workTitle))
                                is io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesRoute.AO3Work ->
                                    navController.navigate(
                                        io.github.cidy02.kudos.account.WritingWorkDestination.route(route.workID))
                            }
                        },
                        onBack = { navController.popBackStack() },
                        concealed = concealed,
                        onReveal = {
                            privacyTarget?.let {
                                container.privacyGate.reveal(
                                    io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesPrivacy.revealIDs(it),
                                    revealActivity)
                            }
                        }
                    )
                }
            }
        }
        sharedComposable(Routes.StudioRecentlyDeleted) {
            io.github.cidy02.kudos.writing.studio.files.StudioRecentlyDeletedScreen(
                store = container.writingDocumentStore,
                onChanged = { WritingTabEvents.notifyLocalDocumentsChanged(container.writingDocumentStore.root) },
                onBack = { navController.popBackStack() }
            )
        }
        sharedComposable(Routes.Browse) {
            BrowseScreen(
                repository = container.browseRepository,
                workRepository = container.workRepository,
                settingsRepository = container.settingsRepository,
                privacyGate = container.privacyGate,
                readingLogDao = container.database.readingLogDao(),
                onOpenCategory = { category ->
                    navController.navigate(Routes.browseFandoms(category.name, category.fandomsPath))
                },
                onOpenFandom = { fandomName ->
                    rememberVisit(fandomName)
                    navController.navigate(Routes.browseWorks(fandomName))
                },
                onOpenWebFallback = { url ->
                    linkOpener.open(url)
                }
            )
        }
        sharedComposable(
            Routes.BrowseFandoms,
            arguments = listOf(
                Routes.navArgOf("categoryName"),
                Routes.navArgOf("categoryFandomsPath")
            )
        ) { backStackEntry ->
            val name = Routes.routeArg(backStackEntry, "categoryName")
            val fandomsPath = Routes.routeArg(backStackEntry, "categoryFandomsPath")
            if (name == null || fandomsPath == null) {
                navController.popBackStack()
            } else {
                FandomListScreen(
                    category = AO3MediaCategory(name = name, fandomsPath = fandomsPath),
                    repository = container.browseRepository,
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    onOpenFandom = { fandom ->
                        rememberVisit(fandom.name)
                        navController.navigate(Routes.browseWorks(fandom.name))
                    },
                    onOpenFamily = { family ->
                        family.includedFilterNames.forEach { rememberVisit(it) }
                        navController.navigate(Routes.browseWorks(family.parsedTitle, family.includedFilterNames))
                    },
                    onOpenWebFallback = { url ->
                        linkOpener.open(url)
                    }
                )
            }
        }
        sharedComposable(
            Routes.HomeSection,
            arguments = listOf(
                Routes.navArgOf("homeSection"),
                navArgument("selecting") { type = NavType.BoolType; defaultValue = false },
                navArgument("selection") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { backStackEntry ->
            val kind = io.github.cidy02.kudos.home.HomeSectionKind
                .fromId(Routes.routeArg(backStackEntry, "homeSection"))
            val isSelecting = backStackEntry.arguments?.getBoolean("selecting") ?: false
            val selectionStr = backStackEntry.arguments?.getString("selection")
            val selection = if (selectionStr.isNullOrBlank()) emptySet() else selectionStr.split(",").toSet()
            if (kind == null) {
                navController.popBackStack()
            } else {
                io.github.cidy02.kudos.home.HomeSectionListScreen(
                    kind = kind,
                    repository = container.libraryRepository,
                    workRepository = container.workRepository,
                    privacyGate = container.privacyGate,
                    metadataRefresh = io.github.cidy02.kudos.works.WorkMetadataRefresh(
                        container.workRepository,
                        container.metadataRepository
                    ),
                    queueRepository = container.readingQueueRepository,
                    downloadQueue = container.downloadQueue,
                    workImporter = container.workImporter,
                    initialSelecting = isSelecting,
                    initialSelection = selection,
                    onOpenWork = { workId ->
                        navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                    },
                    onOpenReader = { workId -> navController.navigate(Routes.reader(workId)) },
                    onOpenComments = { workId -> navController.navigate(Routes.comments(workId)) },
                    onOpenReadingQueues = { navController.navigate(Routes.readingQueues()) }
                )
            }
        }

        sharedComposable(
            Routes.LibrarySection,
            arguments = listOf(Routes.navArgOf("librarySection"))
        ) { backStackEntry ->
            val kind = io.github.cidy02.kudos.library.LibrarySectionKind
                .fromId(Routes.routeArg(backStackEntry, "librarySection"))
            if (kind == null || kind == io.github.cidy02.kudos.library.LibrarySectionKind.Collections) {
                navController.popBackStack()
            } else {
                LibraryScreen(
                    repository = container.libraryRepository,
                    workRepository = container.workRepository,
                    metadataRefresh = io.github.cidy02.kudos.works.WorkMetadataRefresh(
                        container.workRepository, container.metadataRepository
                    ),
                    workImporter = container.workImporter,
                    settingsRepository = container.settingsRepository,
                    queueRepository = container.readingQueueRepository,
                    downloadQueue = container.downloadQueue,
                    readingLogDao = container.database.readingLogDao(),
                    privacyGate = container.privacyGate,
                    section = kind,
                    onOpenWork = { workId ->
                        navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                    },
                    onOpenReader = { workId -> navController.navigate(Routes.reader(workId)) },
                    onOpenRecentlyDeleted = { navController.navigate(Routes.RecentlyDeleted) },
                    onOpenReadingQueues = { navController.navigate(Routes.readingQueues()) },
                    onOpenReadingStatistics = { navController.navigate(Routes.ReadingStatistics) },
                    onOpenCollections = { navController.navigate(Routes.Collections) },
                    onOpenQueue = { queueId -> navController.navigate(Routes.readingQueues(queueId)) },
                    onOpenCollection = { collectionId -> navController.navigate(Routes.collectionDetail(collectionId)) },
                    onOpenComments = { workId -> navController.navigate(Routes.comments(workId)) },
                    onOpenAuthor = { username -> navController.navigate(Routes.authorProfile(username)) },
                    authorNewestWorks = container.authorNewestWorkStore,
                    onOpenRemoteWork = { work -> navigateToWorkDetail(WorkDetailSource.RemoteSummary(work)) },
                    onFilterLibraryFandom = { name ->
                        openLibraryFilter { LibraryFilterRequest.requestFandom(name) }
                    },
                    onFilterLibraryTag = { name ->
                        openLibraryFilter { LibraryFilterRequest.requestFreeform(name) }
                    }
                )
            }
        }

        sharedComposable(
            Routes.BrowseWorks,
            arguments = listOf(
                Routes.navArgOf("fandomName"),
                navArgument("fandoms") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { backStackEntry ->
            val fandomName = Routes.routeArg(backStackEntry, "fandomName")
            if (fandomName.isNullOrBlank()) {
                navController.popBackStack()
            } else {
                FandomWorksScreen(
                    fandomName = fandomName,
                    includedFandoms = Routes.routeArg(backStackEntry, "fandoms")?.let {
                        kotlinx.serialization.json.Json.decodeFromString<List<String>>(it)
                    } ?: listOf(fandomName),
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    workImporter = container.workImporter,
                    readingQueueRepository = container.readingQueueRepository,
                    repository = container.browseRepository,
                    onOpenSeries = { url -> navController.navigate(Routes.seriesWorks(url)) },
                    sessionGeneration = container.authRepository.generation,
                    authState = container.authRepository.state,
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    }
                )
            }
        }
        sharedComposable(
            Routes.TagWorks,
            arguments = listOf(Routes.navArgOf("tagName"))
        ) { backStackEntry ->
            val tagName = Routes.routeArg(backStackEntry, "tagName")
            if (tagName.isNullOrBlank()) {
                navController.popBackStack()
            } else {
                FandomWorksScreen(
                    fandomName = tagName,
                    isTag = true,
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    workImporter = container.workImporter,
                    readingQueueRepository = container.readingQueueRepository,
                    repository = container.browseRepository,
                    onOpenSeries = { url -> navController.navigate(Routes.seriesWorks(url)) },
                    sessionGeneration = container.authRepository.generation,
                    authState = container.authRepository.state,
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    }
                )
            }
        }
        sharedComposable(
            Routes.WebFallback,
            arguments = listOf(Routes.navArgOf("url"))
        ) { backStackEntry ->
            val url = Routes.routeArg(backStackEntry, "url")
            if (url == null) {
                navController.popBackStack()
            } else {
                val settings by container.settingsRepository.settings.collectAsState(
                    initial = KudosSettings.Defaults
                )
                AO3WebViewFallbackScreen(
                    url = url,
                    appTheme = settings.app.appTheme,
                    workImporter = container.workImporter,
                    onBookmark = { title, pageUrl ->
                        val dao = container.database.bookmarkDao()
                        val existing = dao.getByUrl(pageUrl)
                        dao.upsert(io.github.cidy02.kudos.data.local.entity.BookmarkEntity(
                            id = existing?.id ?: java.util.UUID.randomUUID().toString(),
                            title = title, urlString = pageUrl, dateAdded = existing?.dateAdded ?: java.time.Instant.now()))
                    },
                    onBack = { navController.popBackStack() }
                )
            }
        }
        sharedComposable(Routes.Account) {
            AccountScreen(
                authRepository = container.authRepository,
                workRepository = container.workRepository,
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onOpenList = { type ->
                    leaveAccount(
                        Routes.shellRootForAccountList(type),
                        Routes.accountList(NavArgCodecs.encodeAccountListType(type))
                    )
                },
                onOpenAO3Collections = { leaveAccount(Routes.Writing, Routes.AO3Collections) },
                onOpenDrafts = { leaveAccount(Routes.Writing, Routes.WritingDrafts) },
                settingsRepository = container.settingsRepository,
                onEditShortcuts = { navController.navigate(Routes.AccountShortcuts) },
                onOpenDashboard = { navController.navigate(Routes.AO3Dashboard) },
                onOpenWeb = { url ->
                    when (url) {
                        "native:preferences" -> navController.navigate(Routes.AO3Preferences)
                        "native:more-on-ao3" -> navController.navigate(Routes.AccountMoreOnAO3)
                        "native:profile" -> {
                            val auth = (container.authRepository.state.value as? AO3AuthState.SignedIn)
                            val username = auth?.username
                            if (username != null) {
                                leaveAccount(Routes.Home, Routes.authorProfile(username))
                            }
                        }
                        else -> openExternalWeb(url)
                    }
                },
                onOpenWork = { work ->
                    if (accountRoutesOnly) {
                        leaveAccount(
                            Routes.Home,
                            Routes.workDetail(NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.RemoteSummary(work)))
                        )
                    } else navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                },
                onOpenCollection = { collection ->
                    val type = AccountListType.Collection(
                        name = collection.name,
                        displayTitle = collection.title
                    )
                    leaveAccount(Routes.Writing, Routes.accountList(NavArgCodecs.encodeAccountListType(type)))
                },
                onOpenSeries = { seriesUrl ->
                    val username = Regex("/users/([^/]+)/series").find(seriesUrl)?.groupValues?.get(1)
                    leaveAccount(
                        Routes.Writing,
                        if (username == null) Routes.seriesWorks(seriesUrl) else Routes.authorSeries(username)
                    )
                },
                inboxRepository = container.inboxRepository,
                commentRepository = container.commentRepository,
                authorRepository = container.authorRepository,
                countsCache = container.accountListCountsCache,
                onOpenWorkComments = { workId, focusedId ->
                    leaveAccount(
                        Routes.Home,
                        Routes.comments(workId, focusedId, session = container.authRepository.generation.value)
                    )
                },
                onOpenInbox = { navController.navigate(Routes.AccountInbox) },
                onOpenSettings = { navController.navigate(Routes.Settings) { launchSingleTop = true } },
                onOpenBackup = { navController.navigate(Routes.Backup) },
                onOpenAbout = { navController.navigate(Routes.About) },
                showsWritingTab = showsWritingTab,
                onStartWriting = {
                    leaveAccount(Routes.Home, io.github.cidy02.kudos.account.WritingWorkDestination.route())
                },
                onStartWritingLocally = startWritingLocally,
                onOpenLocalDrafts = { navController.navigate(Routes.LocalDrafts) }
            )
        }
        sharedComposable(Routes.LocalDrafts) {
            io.github.cidy02.kudos.writing.studio.documents.StudioLocalDraftsScreen(
                store = container.writingDocumentStore,
                onNewDraft = startWritingLocally,
                onOpenWork = { workID, title ->
                    val route = Routes.localDocument(workId = workID.uuidStringForRoute(), title = title)
                    if (accountRoutesOnly) leaveAccount(Routes.Writing, route) else navController.navigate(route)
                },
                onBack = { navController.popBackStack() }
            )
        }
        sharedComposable(Routes.AccountInbox) {
            val authState by container.authRepository.state.collectAsState()
            val inboxWorkAuthors = remember(container) {
                io.github.cidy02.kudos.account.AO3InboxWorkAuthors(
                    metadata = container.metadataRepository,
                    session = container.authenticatedClient,
                    localWorks = { container.workRepository.listWorksForIdentity() },
                    profileWorks = {
                        container.authenticatedClient.username()?.takeIf { it.isNotBlank() }?.let { username ->
                            container.authorRepository.cachedDashboard(
                                io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute(username)
                            )?.recentWorks
                        }.orEmpty()
                    }
                )
            }
            io.github.cidy02.kudos.account.AccountInboxPane(
                inboxRepository = container.inboxRepository,
                workAuthors = inboxWorkAuthors,
                currentUsername = (authState as? AO3AuthState.SignedIn)?.username,
                onOpenWorkComments = { workId, focusedId ->
                    leaveAccount(Routes.Home, Routes.comments(workId, focusedId,
                        session = container.authRepository.generation.value))
                },
                onOpenChapterComments = { workId, commentId, position ->
                    leaveAccount(Routes.Home, Routes.comments(workId, focusedCommentId = commentId,
                        chapterPosition = position, session = container.authRepository.generation.value))
                },
                onReply = { workId, commentId ->
                    leaveAccount(Routes.Home, Routes.comments(workId, focusedCommentId = commentId,
                        composes = true, session = container.authRepository.generation.value))
                },
                onOpenWeb = { url -> openExternalWeb(url) },
                onOpenInboxSettings = { navController.navigate(Routes.AO3Preferences) },
                settingsRepository = container.accountListRepository.settingsRepository
            )
        }
        sharedComposable(Routes.AO3Dashboard) {
            val authState by container.authRepository.state.collectAsState(
                initial = AO3AuthState.Restoring
            )
            val username = (authState as? AO3AuthState.SignedIn)?.username
            AO3DashboardScreen(
                onOpenAuthorTab = { author, tab -> leaveAccount(Routes.Home, Routes.authorProfile(author, tab)) },
                onOpenAbout = { leaveAccount(Routes.Home, Routes.authorAbout(it)) },
                authorRepository = container.authorRepository,
                onOpenWork = { work ->
                    if (accountRoutesOnly) leaveAccount(Routes.Home,
                        Routes.workDetail(NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.RemoteSummary(work))))
                    else navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                },
                onOpenSeries = { seriesUrl -> leaveAccount(Routes.Writing, Routes.seriesWorks(seriesUrl)) },
                onOpenSeriesSummary = { leaveAccount(Routes.Writing, Routes.seriesWorks(it)) },
                onOpenWeb = { url -> openExternalWeb(url) },
                username = username,
                onOpenList = { type ->
                    leaveAccount(
                        Routes.shellRootForAccountList(type),
                        Routes.accountList(NavArgCodecs.encodeAccountListType(type))
                    )
                },
                onOpenAO3Collections = { leaveAccount(Routes.Writing, Routes.AO3Collections) },
                authRepository = container.authRepository,
                onNewWork = { leaveAccount(Routes.Writing, io.github.cidy02.kudos.account.WritingWorkDestination.route()) },
                countsCache = container.accountListCountsCache
            )
        }
        sharedComposable(Routes.About) {
            AboutScreen(
                onReportBug = { navController.navigate(Routes.BugReport) },
                onMarkChangelogSeen = { container.settingsRepository.markChangelogSeen() }
            )
        }
        sharedComposable(Routes.BugReport) {
            BugReportScreen()
        }
        sharedComposable(Routes.AccountLogin) {
            AO3NativeLoginScreen(
                authRepository = container.authRepository,
                onLoginComplete = {
                    if (accountRoutesOnly) navController.popBackStack(Routes.Account, inclusive = false)
                    else navController.popBackStack()
                },
                onCancel = { navController.popBackStack() },
                onOpenAO3 = { url -> openExternalWeb(url) }
            )
        }
        if (io.github.cidy02.kudos.BuildConfig.DEBUG) {
            listOf(Routes.WritingWorkNewDemo to null, Routes.WritingWorkDraftDemo to 995001L,
                Routes.WritingWorkPostedDemo to 995006L).forEach { (route, workID) ->
                sharedComposable(route) {
                    // These are fixture-only entrances. Without demo isolation, never construct a live read.
                    if (io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive) {
                        val repository = remember(container) {
                            io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(
                                container.authenticatedClient, container.authRepository)
                        }
                        io.github.cidy02.kudos.writing.WritingWorkFormScreen(workID, repository, container.authRepository,
                            onClose = { navController.popBackStack() }, autocompleteRepository = container.tagAutocompleteRepository,
                            settingsRepository = container.settingsRepository, writeRepository = container.writeRepository,
                            seriesRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository(
                                container.authenticatedClient, container.authRepository) })
                    } else LaunchedEffect(Unit) { navController.popBackStack() }
                }
            }
            listOf(Routes.WritingChapterNewDraftDemo to null, Routes.WritingChapterDraftDemo to 12311L).forEach { (route, chapterID) ->
                sharedComposable(route) {
                    if (io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive) {
                        val repository = remember(container) {
                            io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(container.authenticatedClient, container.authRepository)
                        }
                        io.github.cidy02.kudos.writing.WritingChapterDemoScreen(chapterID, repository,
                            container.authRepository, container.writeRepository, onClose = { navController.popBackStack() })
                    } else LaunchedEffect(Unit) { navController.popBackStack() }
                }
            }
            sharedComposable(Routes.WritingEditorDemo) {
                io.github.cidy02.kudos.writing.WritingEditorDemoScreen(fromFile = false,
                    onClose = { navController.popBackStack() })
            }
            sharedComposable(Routes.WritingEditorFixture) {
                io.github.cidy02.kudos.writing.WritingEditorDemoScreen(fromFile = true,
                    onClose = { navController.popBackStack() })
            }
        }
        sharedComposable(Routes.LocalDocument, arguments = listOf(
            navArgument("workId") { type = NavType.StringType; defaultValue = "" },
            navArgument("chapterId") { type = NavType.StringType; defaultValue = "" },
            navArgument("title") { type = NavType.StringType; defaultValue = "" }
        )) { entry ->
            fun uuid(name: String) = entry.arguments?.getString(name)?.takeIf { it.isNotEmpty() }
                ?.let { runCatching { java.util.UUID.fromString(it) }.getOrNull() }
            val storedGoal by container.settingsRepository.writingStudioDailyWordGoal.collectAsState(
                initial = io.github.cidy02.kudos.writing.studio.StudioWritingGoal.DEFAULT_GOAL
            )
            io.github.cidy02.kudos.writing.editor.LocalChapterEditorScreen(
                workID = uuid("workId"), chapterID = uuid("chapterId"),
                initialWorkTitle = entry.arguments?.getString("title").orEmpty(),
                store = container.writingDocumentStore, onClose = { navController.popBackStack() },
                dayLog = container.writingDayLog,
                dailyGoal = io.github.cidy02.kudos.writing.studio.StudioWritingGoal.resolvedGoal(storedGoal))
        }
        sharedComposable(Routes.WritingWork, arguments = listOf(
            navArgument("workId") { type = NavType.LongType; defaultValue = -1L }
        )) { entry ->
            val workID = entry.arguments?.getLong("workId")?.takeIf { it > 0 }
            val repository = remember(container) {
                io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(
                    container.authenticatedClient, container.authRepository)
            }
            io.github.cidy02.kudos.writing.WritingWorkFormScreen(workID, repository, container.authRepository,
                onClose = { navController.popBackStack() }, autocompleteRepository = container.tagAutocompleteRepository,
                settingsRepository = container.settingsRepository, writeRepository = container.writeRepository,
                seriesRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository(
                    container.authenticatedClient, container.authRepository) },
                onSaved = {
                    navController.previousBackStackEntry?.takeIf { it.destination.route == Routes.WritingDrafts }?.let {
                        val revision = it.savedStateHandle.get<Int>("writingWorkSaved") ?: 0
                        it.savedStateHandle["writingWorkSaved"] = revision + 1
                    }
                    navController.popBackStack()
                })
        }
        sharedComposable(Routes.AccountShortcuts) {
            io.github.cidy02.kudos.account.AccountShortcutsEditor(container.settingsRepository) {
                navController.popBackStack()
            }
        }
        sharedComposable(Routes.WritingDrafts) { entry ->
            val savedRevision by entry.savedStateHandle.getStateFlow("writingWorkSaved", 0).collectAsState()
            io.github.cidy02.kudos.account.WritingDraftsScreen(
                repository = container.writingDraftsRepository,
                onOpenWork = { navController.navigate(it) }, savedRevision = savedRevision
            )
        }
        sharedComposable(Routes.WritingStats) {
            val account by container.authRepository.state.collectAsState()
            val signedIn = (account as? io.github.cidy02.kudos.auth.AO3AuthState.SignedIn)?.username
            val generation by container.authRepository.generation.collectAsState()
            io.github.cidy02.kudos.writing.WritingStatsScreen(
                sessionKey = signedIn to generation,
                restoring = account == io.github.cidy02.kudos.auth.AO3AuthState.Restoring,
                load = { bypassCache ->
                    signedIn?.let {
                        container.authorRepository.loadOwnStats(
                            io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute(it), bypassCache)
                    }
                }
            )
        }
        sharedComposable(Routes.AO3Collections) { entry ->
            val collectionsChanged by entry.savedStateHandle.getStateFlow(COLLECTIONS_CHANGED, 0).collectAsState()
            AO3CollectionsScreen(
                changedRevision = collectionsChanged,
                repository = container.accountListRepository,
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onNewCollection = { navController.navigate(Routes.ao3CollectionForm()) },
                onYourItems = { navController.navigate(Routes.AO3UserCollectionItems) },
                onOpenRowAction = { navController.navigate(it) },
                onOpenCollection = { collection ->
                    navController.navigate(Routes.ao3CollectionDetail(collection.name, collection.title))
                }
            )
        }
        sharedComposable(
            Routes.AO3CollectionForm,
            arguments = listOf(navArgument("collectionSlug") { type = NavType.StringType; nullable = true; defaultValue = null })
        ) { entry ->
            io.github.cidy02.kudos.account.AO3CollectionFormScreen(
                slug = Routes.routeArg(entry, "collectionSlug"),
                repository = container.collectionDetailRepository,
                writes = container.writeRepository,
                onClose = { navController.popBackStack() },
                onDeleted = { navController.popBackStack(Routes.AO3Collections, inclusive = false) },
                onOpenWeb = { linkOpener.open(it) },
                onChanged = { navController.collectionsChanged() }
            )
        }
        sharedComposable(
            Routes.AO3CollectionDetail,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { backStackEntry ->
            val slug = Routes.routeArg(backStackEntry, "collectionSlug")
            val title = Routes.routeArg(backStackEntry, "collectionTitle") ?: slug
            if (slug == null) {
                navController.popBackStack()
            } else {
                io.github.cidy02.kudos.account.AO3CollectionDetailScreen(
                    slug = slug,
                    title = title ?: slug,
                    repository = container.collectionDetailRepository,
                    onOpenModeration = { owner ->
                        navController.navigate(Routes.ao3CollectionModeration(slug, title ?: slug, owner))
                    },
                    onOpenSettings = { navController.navigate(Routes.ao3CollectionForm(slug)) },
                    onOpenMaintainers = { navController.navigate(Routes.ao3CollectionMaintainers(slug, title ?: slug)) },
                    onOpenChallengeSettings = { owner, kind -> navController.navigate(Routes.ao3ChallengeSettings(slug, title ?: slug, owner, kind)) },
                    onOpenPrompts = { owner, kind -> navController.navigate(Routes.ao3PromptMeme(slug, title ?: slug, owner, kind)) },
                    onOpenSignUp = { navController.navigate(Routes.ao3ChallengeSignUp(slug, title ?: slug)) },
                    onOpenAssignments = { owner, kind -> navController.navigate(Routes.ao3ChallengeAssignments(slug, title ?: slug, owner, true, kind = kind)) },
                    onOpenSignUps = { owner, kind -> navController.navigate(Routes.ao3ChallengeSignUps(slug, title ?: slug, owner, true, kind)) },
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    },
                    onOpenWebFallback = { url ->
                        linkOpener.open(url)
                    }
                )
            }
        }
        sharedComposable(
            Routes.AO3ChallengeSettings,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; nullable = true; defaultValue = null },
                navArgument("owner") { type = NavType.BoolType; defaultValue = false },
                navArgument("kind") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            val challengeKind = Routes.challengeKindFromRoute(Routes.routeArg(entry, "kind"))
            var editingSettings by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
            var settingsOpening by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(0) }
            val settingsGeneration by container.authRepository.generation.collectAsState()
            var settingsSignUpTotal by remember(settingsGeneration) { mutableStateOf<Int?>(null) }

            if (slug == null) navController.popBackStack()
            else if (editingSettings) io.github.cidy02.kudos.account.AO3ChallengeSettingsEditScreen(
                slug = slug, title = Routes.routeArg(entry, "collectionTitle") ?: slug,
                viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                repository = container.collectionDetailRepository, writes = container.writeRepository,
                onOpenWeb = { linkOpener.open(it) },
                onOpenTagSet = { id, title -> navController.navigate(Routes.ao3TagSet(id, title, isModerator = true)) },
                onOpenCollection = { navController.navigate(Routes.ao3CollectionForm(slug)) },
                onBack = { editingSettings = false }, openingKey = settingsOpening, kind = challengeKind,
                knownSignUpTotal = settingsSignUpTotal
            )
            else io.github.cidy02.kudos.account.AO3ChallengeSettingsScreen(
                slug = slug, title = Routes.routeArg(entry, "collectionTitle") ?: slug,
                viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                repository = container.collectionDetailRepository,
                challengeKind = challengeKind,
                onOpenEditSettings = { count -> settingsSignUpTotal = count; settingsOpening += 1; editingSettings = true },
                onOpenWeb = { linkOpener.open(it) },
                onOpenTagSet = { id, title -> navController.navigate(Routes.ao3TagSet(id, title, isModerator = true)) },
                onOpenAssignments = { listSlug, listTitle, closed -> navController.navigate(Routes.ao3ChallengeAssignments(listSlug, listTitle,
                    viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                    viewerIsMaintainer = entry.arguments?.getBoolean("owner") == true, knownClosed = closed, kind = challengeKind)) },
                onOpenSignUps = { listSlug, listTitle -> navController.navigate(Routes.ao3ChallengeSignUps(listSlug, listTitle,
                    viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                    viewerIsMaintainer = entry.arguments?.getBoolean("owner") == true, kind = challengeKind)) },
                onOpenPrompts = { slug, title ->
                    navController.navigate(Routes.ao3PromptMeme(slug, title, entry.arguments?.getBoolean("owner") == true, challengeKind))
                },
                // iOS `router.open`: AO3 pages in the app's web view; the router never launches the
                // phone's browser in the fixture-only demo.
                onOpenExternal = { url -> linkOpener.open(url) }
            )
        }
        sharedComposable(
            Routes.AO3ChallengeAssignments,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; defaultValue = "" },
                navArgument("owner") { type = NavType.BoolType; defaultValue = false },
                navArgument("maintainer") { type = NavType.BoolType; defaultValue = false },
                navArgument("closed") { type = NavType.StringType; defaultValue = "unknown" },
                navArgument("kind") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            if (slug == null) navController.popBackStack()
            else io.github.cidy02.kudos.account.AO3ChallengeAssignmentsScreen(slug, Routes.routeArg(entry, "collectionTitle").orEmpty(),
                viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                viewerIsMaintainer = entry.arguments?.getBoolean("maintainer") == true,
                knownClosed = entry.arguments?.getString("closed")?.toBooleanStrictOrNull(),
                repository = container.collectionDetailRepository, writes = container.writeRepository,
                onOpenWeb = { linkOpener.open(it) },
                kind = Routes.challengeKindFromRoute(Routes.routeArg(entry, "kind")))
        }
        sharedComposable(
            Routes.AO3ChallengeSignUps,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; defaultValue = "" },
                navArgument("owner") { type = NavType.BoolType; defaultValue = false },
                navArgument("maintainer") { type = NavType.BoolType; defaultValue = false },
                navArgument("kind") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            val title = Routes.routeArg(entry, "collectionTitle").orEmpty()
            if (slug == null) navController.popBackStack()
            else io.github.cidy02.kudos.account.AO3ChallengeSignUpsScreen(slug, title,
                viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                viewerIsMaintainer = entry.arguments?.getBoolean("maintainer") == true,
                repository = container.collectionDetailRepository,
                onOpenSignUp = { id -> navController.navigate(Routes.ao3ChallengeSignUp(slug, title, id)) },
                kind = Routes.challengeKindFromRoute(Routes.routeArg(entry, "kind")))
        }
        sharedComposable(
            Routes.AO3ChallengeSignUp,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; defaultValue = "" },
                navArgument("signUpId") { type = NavType.IntType; defaultValue = 0 }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            val context = androidx.compose.ui.platform.LocalContext.current
            if (slug == null) navController.popBackStack()
            else io.github.cidy02.kudos.account.AO3ChallengeSignUpScreen(
                slug = slug, title = Routes.routeArg(entry, "collectionTitle").orEmpty(),
                existingID = entry.arguments?.getInt("signUpId")?.takeIf { it > 0 },
                repository = container.collectionDetailRepository, writes = container.writeRepository,
                onWithdrawn = { notice ->
                    navController.popBackStack()
                    android.widget.Toast.makeText(context, notice, android.widget.Toast.LENGTH_LONG).show()
                })
        }
        sharedComposable(
            Routes.AO3PromptMeme,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; defaultValue = "" },
                navArgument("owner") { type = NavType.BoolType; defaultValue = false },
                navArgument("kind") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            if (slug == null) navController.popBackStack()
            else io.github.cidy02.kudos.account.AO3PromptMemeScreen(
                slug = slug, title = Routes.routeArg(entry, "collectionTitle").orEmpty(),
                viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                repository = container.collectionDetailRepository, writes = container.writeRepository,
                onOpenSignUp = { navController.navigate(Routes.ao3ChallengeSignUp(slug, Routes.routeArg(entry, "collectionTitle").orEmpty())) },
                onOpenWeb = { linkOpener.open(it) },
                kind = Routes.challengeKindFromRoute(Routes.routeArg(entry, "kind"))
            )
        }
        sharedComposable(
            Routes.AO3TagSet,
            arguments = listOf(
                navArgument("tagSetId") { type = NavType.IntType },
                navArgument("tagSetTitle") { type = NavType.StringType; defaultValue = "" },
                navArgument("moderator") { type = NavType.BoolType; defaultValue = false }
            )
        ) { entry ->
            io.github.cidy02.kudos.account.AO3TagSetScreen(
                id = entry.arguments?.getInt("tagSetId") ?: return@sharedComposable,
                title = Routes.routeArg(entry, "tagSetTitle").orEmpty(),
                isModerator = entry.arguments?.getBoolean("moderator") == true,
                repository = container.collectionDetailRepository,
                writes = container.writeRepository,
                onOpenWeb = { linkOpener.open(it) }
            )
        }
        sharedComposable(
            Routes.AO3CollectionMaintainers,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            if (slug == null) navController.popBackStack()
            else io.github.cidy02.kudos.account.AO3CollectionMaintainersScreen(
                slug = slug,
                title = Routes.routeArg(entry, "collectionTitle") ?: slug,
                repository = container.collectionDetailRepository,
                writes = container.writeRepository,
                onLeft = { navController.collectionsChanged(); navController.popBackStack() }
            )
        }
        sharedComposable(Routes.AO3UserCollectionItems) {
            io.github.cidy02.kudos.account.AO3CollectionItemsScreen(
                slug = null,
                title = "Your items",
                repository = container.collectionDetailRepository,
                writes = container.writeRepository
            )
        }
        sharedComposable(
            Routes.AO3CollectionModeration,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; nullable = true; defaultValue = null },
                navArgument("owner") { type = NavType.BoolType; defaultValue = false }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            if (slug == null) navController.popBackStack() else {
                val title = Routes.routeArg(entry, "collectionTitle") ?: slug
                io.github.cidy02.kudos.account.AO3CollectionModerationScreen(
                    slug = slug, title = title, viewerIsOwner = entry.arguments?.getBoolean("owner") == true,
                    repository = container.collectionDetailRepository, writes = container.writeRepository,
                    onRecentlyDecided = { navController.navigate(Routes.ao3CollectionItems(slug, title, "approved")) },
                    onMaintainers = { navController.navigate(Routes.ao3CollectionMaintainers(slug, title)) },
                    onMessageCreator = { navController.navigate(Routes.comments(it, composes = true)) }
                )
            }
        }
        sharedComposable(
            Routes.AO3CollectionItems,
            arguments = listOf(
                Routes.navArgOf("collectionSlug"),
                navArgument("collectionTitle") { type = NavType.StringType; nullable = true; defaultValue = null },
                navArgument("tab") { type = NavType.StringType; nullable = true; defaultValue = null }
            )
        ) { entry ->
            val slug = Routes.routeArg(entry, "collectionSlug")
            if (slug == null) {
                navController.popBackStack()
            } else {
                io.github.cidy02.kudos.account.AO3CollectionItemsScreen(
                    slug = slug,
                    title = Routes.routeArg(entry, "collectionTitle") ?: slug,
                    repository = container.collectionDetailRepository,
                    writes = container.writeRepository,
                    initialTab = io.github.cidy02.kudos.network.ao3.account.AO3CollectionItemTab.entries.firstOrNull {
                        it.status == Routes.routeArg(entry, "tab")
                    } ?: io.github.cidy02.kudos.network.ao3.account.AO3CollectionItemTab.Unreviewed
                )
            }
        }
        sharedComposable(
            Routes.AccountList,
            arguments = listOf(Routes.navArgOf("listType"))
        ) { backStackEntry ->
            val type = Routes.routeArg(backStackEntry, "listType")
                ?.let(NavArgCodecs::decodeAccountListType)
            val ownAccount by container.authRepository.state.collectAsState()
            var heldWorksUsername by remember(backStackEntry) { mutableStateOf<String?>(null) }
            val worksUsername = heldWorksUsername ?: (ownAccount as? io.github.cidy02.kudos.auth.AO3AuthState.SignedIn)?.username
            SideEffect { if (heldWorksUsername == null) heldWorksUsername = worksUsername }
            if (type == null) {
                navController.popBackStack()
            } else {
                if (type == AccountListType.MyWorks && worksUsername != null) {
                    AuthorProfileScreen(
                        onLogin = { navController.navigate(Routes.AccountLogin) },
                        onOpenAbout = { navController.navigate(Routes.authorAbout(it)) },
                        onOpenAuthor = { navController.navigate(Routes.authorProfile(it)) },
                        onNewWork = { navController.navigate(io.github.cidy02.kudos.account.WritingWorkDestination.route()) },
                        username = worksUsername,
                        initialTab = io.github.cidy02.kudos.author.AuthorTab.Works,
                        authorRepository = container.authorRepository,
                        authRepository = container.authRepository,
                        seriesFormRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository(
                            container.authenticatedClient, container.authRepository) },
                        seriesWrites = container.writeRepository,
                        workFormRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(
                            container.authenticatedClient, container.authRepository) },
                        autocompleteRepository = container.tagAutocompleteRepository,
                        settingsRepository = container.settingsRepository,
                        workImporter = container.workImporter,
                        readingQueueRepository = container.readingQueueRepository,
                        onOpenWork = { navigateToWorkDetail(WorkDetailSource.RemoteSummary(it)) },
                        onOpenSeries = { navController.navigate(Routes.seriesWorks(it)) },
                        onOpenSeriesSummary = { navController.navigate(Routes.seriesWorks(it)) },
                        onOpenWeb = { linkOpener.open(it) },
                        countsCache = container.accountListCountsCache,
                        onOpenDrafts = { navController.navigate(Routes.WritingDrafts) },
                        onOpenStats = { navController.navigate(Routes.WritingStats) },
                        postingPseudNames = container.postingPseudStore.mapFlow
                    )
                } else AccountWorksListScreen(
                    type = type,
                    repository = container.accountListRepository,
                    writeRepository = container.writeRepository,
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    onLogin = { navController.navigate(Routes.AccountLogin) },
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    },
                    onOpenSeries = { navController.navigate(Routes.seriesWorks(it)) },
                    onOpenAuthor = { navController.navigate(Routes.authorProfile(it)) }
                )
            }
        }
        sharedComposable(Routes.Search) {
            SearchScreen(
                repository = container.searchRepository,
                onOpenWork = { work ->
                    navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                },
                savedSearchRepository = container.savedSearchRepository,
                workRepository = container.workRepository,
                settingsRepository = container.settingsRepository,
                privacyGate = container.privacyGate,
                onOpenUrl = { url -> linkOpener.open(url) },
                onOpenSeries = { url -> navController.navigate(Routes.seriesWorks(url)) },
                sessionGeneration = container.authRepository.generation,
                fandomCatalogCache = container.fandomCatalogCache,
                workImporter = container.workImporter,
                queueRepository = container.readingQueueRepository,
                downloadQueue = container.downloadQueue,
                onOpenCollection = { id -> navController.navigate(Routes.collectionDetail(id)) },
                onFilterLibraryFandom = { name ->
                    LibraryFilterRequest.requestFandom(name)
                    navController.navigateShellRoot(Routes.Library)
                },
                onFilterLibraryTag = { name ->
                    LibraryFilterRequest.requestUserTag(name)
                    navController.navigateShellRoot(Routes.Library)
                }
            )
        }
        sharedComposable(
            Routes.WorkDetail,
            arguments = listOf(
                Routes.navArgOf("workSource"),
                navArgument(Routes.ARG_WORK_LINKED_CHAPTER) { type = NavType.StringType; nullable = true }
            )
        ) { backStackEntry ->
            val source = Routes.routeArg(backStackEntry, "workSource")
                ?.let(::resolveWorkDetailSource)
            WorkDetailScreen(
                source = source,
                linkedChapterId = Routes.workDetailLinkedChapter(backStackEntry),
                authState = container.authRepository.state,
                authGeneration = container.authRepository.generation,
                signedInClient = container.authenticatedClient,
                chapterIndexRepository = container.chapterIndexRepository,
                privacyGate = container.privacyGate,
                onOpenLocalWork = { navigateToWorkDetail(WorkDetailSource.LocalWork(it)) },
                onFilterLibraryTag = { name ->
                    openLibraryFilter { LibraryFilterRequest.requestUserTag(name) }
                },
                onDismiss = { navController.popBackStack() },
                workRepository = container.workRepository,
                workImporter = container.workImporter,
                downloadQueue = container.downloadQueue,
                writeRepository = container.writeRepository,
                readingQueueRepository = container.readingQueueRepository,
                postingPseudStore = container.postingPseudStore,
                metadataRepository = container.metadataRepository,
                settingsRepository = container.settingsRepository,
                seriesRepository = container.seriesRepository,
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onOpenComments = { workId ->
                    navController.navigate(Routes.comments(workId))
                },
                onOpenChapterComments = { workId ->
                    navController.navigate(Routes.comments(workId, chapterPosition = 1))
                },
                onComposeComment = { workId ->
                    navController.navigate(Routes.comments(workId, composes = true))
                },
                onOpenReader = { workId ->
                    navController.openReaderFromWorkDetail(workId)
                },
                onOpenAuthor = { authorName ->
                    navController.navigate(Routes.authorProfile(authorName))
                },
                onOpenSeries = { seriesUrl ->
                    navController.navigate(Routes.seriesWorks(seriesUrl))
                }
            )
        }
        sharedComposable(
            Routes.AuthorWorks,
            arguments = listOf(Routes.navArgOf("authorName"))
        ) { backStackEntry ->
            val authorName = Routes.routeArg(backStackEntry, "authorName")
            if (authorName.isNullOrBlank()) {
                navController.popBackStack()
            } else {
                AuthorWorksScreen(
                    authorName = authorName,
                    workRepository = container.workRepository,
                    settingsRepository = container.settingsRepository,
                    privacyGate = container.privacyGate,
                    workImporter = container.workImporter,
                    readingQueueRepository = container.readingQueueRepository,
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    }
                )
            }
        }
        sharedComposable(
            Routes.Reader,
            arguments = listOf(Routes.navArgOf("workId"))
        ) { backStackEntry ->
            val workId = Routes.routeArg(backStackEntry, "workId")
            if (workId == null) {
                navController.popBackStack()
            } else {
                val readerViewModel: ReaderViewModel = viewModel(
                    key = workId,
                    factory = ReaderViewModel.factory(
                        container.readerRepository,
                        container.readingLogService,
                        container.settingsRepository,
                        container.annotationRepository,
                        workId,
                        container.writeRepository,
                        readerWorkImporter = container.workImporter,
                        readingQueueRepository = container.readingQueueRepository,
                        privacyReveal = { container.privacyGate.state.value },
                        postingPseudStore = container.postingPseudStore
                    )
                )
                ReaderScreen(
                    viewModel = readerViewModel,
                    onBack = { navController.popBackStack() },
                    onOpenComments = { commentsWorkId, chapterPosition ->
                        navController.navigate(
                            Routes.comments(commentsWorkId, chapterPosition = chapterPosition)
                        )
                    },
                    onOpenWorkDetail = { localWorkId ->
                        // Keep Reader under Work Detail so Back returns to reading
                        // (iOS title-tap opens detail over the reader).
                        navController.navigate(
                            Routes.workDetail(
                                NavArgCodecs.encodeWorkDetailSource(
                                    WorkDetailSource.LocalWork(localWorkId)
                                )
                            )
                        )
                    },
                    settingsRepository = container.settingsRepository,
                    customFontRepository = container.customFontRepository,
                    onOpenLink = linkOpener::openAO3Link,
                    // iOS end card's Start: `nextWorkDestination = .reader(next)`, pushed over this reader.
                    onOpenWork = { nextWorkId -> navController.navigate(Routes.reader(nextWorkId)) },
                    privacyReveals = container.privacyGate.state
                )
            }
        }
        sharedComposable(
            Routes.Comments,
            arguments = listOf(
                Routes.navArgOf("commentWorkId"),
                navArgument(Routes.ARG_COMMENT_FOCUSED_ID) { type = NavType.StringType; nullable = true },
                navArgument("chapterPosition") { type = NavType.StringType; nullable = true },
                navArgument("compose") { type = NavType.BoolType; defaultValue = false },
                navArgument("session") { type = NavType.StringType; nullable = true }
            )
        ) { backStackEntry ->
            val workId = Routes.routeArg(backStackEntry, "commentWorkId")?.toLongOrNull()
            val focusedId = Routes.routeArg(backStackEntry, Routes.ARG_COMMENT_FOCUSED_ID)?.toLongOrNull()
            // 1-based story chapter from the reader's Comments button.
            val chapterPosition = Routes.routeArg(backStackEntry, "chapterPosition")?.toIntOrNull()
            // The current value on the first frame, not a placeholder: a "Restoring" first frame
            // made every signed-in reader's comment drafts the guest's (audit A18-2).
            val commentsAuthState by container.authRepository.state.collectAsState()
            val commentsSession by container.authRepository.generation.collectAsState()
            // An Inbox row's comments belong to the session whose Inbox it was: once that session
            // has ended the screen closes and reads nothing, as iOS's `belongsToCurrentSession` (A59).
            val openedFor = Routes.routeArg(backStackEntry, "session")?.toIntOrNull()
            if (openedFor != null && openedFor != commentsSession) {
                LaunchedEffect(backStackEntry) {
                    if (navController.currentBackStackEntry?.id == backStackEntry.id) navController.popBackStack()
                }
            } else CommentsScreen(
                target = workId?.let { AO3CommentTarget.Work(it) },
                repository = container.commentRepository,
                currentUsername = commentsAuthState.usernameOrNull,
                sessionGeneration = commentsSession,
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onOpenWeb = { url -> linkOpener.open(url) },
                onOpenAuthor = { username ->
                    navController.navigate(Routes.authorProfile(username))
                },
                focusedCommentId = focusedId,
                initialChapterPosition = chapterPosition,
                initialComposes = backStackEntry.arguments?.getBoolean("compose") == true,
                chapterIndexRepository = container.chapterIndexRepository,
                writeRepository = container.writeRepository,
                draftStore = container.commentDraftStore,
                settingsRepository = container.settingsRepository
            )
        }

        sharedComposable(Routes.RecentlyDeleted) {
            RecentlyDeletedScreen(
                workRepository = container.workRepository,
                queueRepository = container.readingQueueRepository,
                settingsRepository = container.settingsRepository
            )
        }

        sharedComposable(Routes.ReadingStatistics) {
            ReadingStatisticsScreen(
                libraryRepository = container.libraryRepository,
                readingLogDao = container.database.readingLogDao(),
                settingsRepository = container.settingsRepository,
                privacyGate = container.privacyGate
            )
        }

        sharedComposable(Routes.Settings) {
            SettingsScreen(
                repository = container.settingsRepository,
                customFontRepository = container.customFontRepository,
                authRepository = container.authRepository,
                onLogin = { navController.navigate(Routes.AccountLogin) },
                onOpenAO3Preferences = { navController.navigate(Routes.AO3Preferences) },
                onMarkChangelogSeen = { container.settingsRepository.markChangelogSeen() },
                onOpenBackup = { navController.navigate(Routes.Backup) },
                onOpenQueueStorage = { navController.navigate(Routes.QueueStorage) },
                onReportBug = { navController.navigate(Routes.BugReport) },
                appUpdateRepository = container.appUpdateRepository,
                workImporter = container.workImporter,
                fandomCatalogCache = container.fandomCatalogCache,
                workRepository = container.workRepository,
                footprintScanner = container.localDataFootprintScanner,
                onOpenAvailabilitySweep = { navController.navigate(Routes.AvailabilitySweep) },
                onStartWritingLocally = startWritingLocally
            )
        }
        sharedComposable(Routes.AvailabilitySweep) {
            AvailabilitySweepScreen(
                settingsRepository = container.settingsRepository,
                privacyGate = container.privacyGate,
                workRepository = container.workRepository,
                sweep = remember {
                    io.github.cidy02.kudos.works.WorkAvailabilitySweep(
                        container.workRepository,
                        container.tagsRepository
                    )
                },
                onOpenWork = { workId ->
                    val detail = Routes.workDetail(
                        NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.LocalWork(workId))
                    )
                    if (accountRoutesOnly) leaveAccount(Routes.Home, detail)
                    else navigateToWorkDetail(WorkDetailSource.LocalWork(workId))
                }
            )
        }
        sharedComposable(Routes.QueueStorage) {
            io.github.cidy02.kudos.settings.QueueStorageScreen(
                workRepository = container.workRepository,
                readingQueueRepository = container.readingQueueRepository,
                settingsRepository = container.settingsRepository,
                workFileStore = container.workFileStore
            )
        }
        sharedComposable(Routes.Backup) {
            BackupScreen(
                repository = container.backupRepository,
                settingsRepository = container.settingsRepository,
                database = container.database,
                workRepository = container.workRepository,
                onOpenSyncFolder = { navController.navigate(Routes.SyncFolder) }
            )
        }
        sharedComposable(Routes.SyncFolder) {
            val settings by container.settingsRepository.settings
                .collectAsState(initial = io.github.cidy02.kudos.core.model.KudosSettings.Defaults)
            io.github.cidy02.kudos.settings.SettingsFolderSyncPage(container.settingsRepository, settings)
        }

        listOf(Routes.AuthorProfile, Routes.AuthorSeries, Routes.AuthorAbout).forEach { authorRoute -> sharedComposable(
            authorRoute,
            arguments = listOf(Routes.navArgOf("authorUsername")) + if (authorRoute == Routes.AuthorProfile) {
                listOf(navArgument("tab") { type = NavType.StringType; nullable = true; defaultValue = null },
                    navArgument("view") { type = NavType.StringType; nullable = true; defaultValue = null })
            } else emptyList()
        ) { backStackEntry ->
            val authorUsername = Routes.routeArg(backStackEntry, "authorUsername")
            if (authorUsername.isNullOrBlank()) {
                navController.popBackStack()
            } else {
                // Every way in comes through here, and a work's page passes the byline's words.
                val author = io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute.fromByline(authorUsername)
                AuthorProfileScreen(
                    onLogin = { navController.navigate(Routes.AccountLogin) },
                    onOpenAbout = { navController.navigate(Routes.authorAbout(it)) },
                    onOpenAuthor = { navController.navigate(Routes.authorProfile(it)) },
                    onNewWork = { navController.navigate(io.github.cidy02.kudos.account.WritingWorkDestination.route()) },
                    onSeeAll = { seeAllRoute, target ->
                        navController.navigate(Routes.authorProfile(seeAllRoute, target.tab, target.view))
                    },
                    initialView = io.github.cidy02.kudos.author.AuthorSeeAll.fromView(Routes.routeArg(backStackEntry, "view")),
                    username = author.username,
                    initialPseud = author.pseud,
                    initialTab = when (authorRoute) {
                        Routes.AuthorSeries -> io.github.cidy02.kudos.author.AuthorTab.Series
                        Routes.AuthorAbout -> io.github.cidy02.kudos.author.AuthorTab.About
                        else -> Routes.authorProfileInitialTab(Routes.routeArg(backStackEntry, "tab"))
                    },
                    authorRepository = container.authorRepository,
                    seriesFormRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository(
                        container.authenticatedClient, container.authRepository) },
                    seriesWrites = container.writeRepository,
                    authRepository = container.authRepository,
                    workFormRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3WorkFormRepository(
                        container.authenticatedClient, container.authRepository) },
                    autocompleteRepository = container.tagAutocompleteRepository,
                    settingsRepository = container.settingsRepository,
                    workImporter = container.workImporter,
                    readingQueueRepository = container.readingQueueRepository,
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    },
                    onOpenSeries = { seriesUrl ->
                        navController.navigate(Routes.seriesWorks(seriesUrl))
                    },
                    onOpenSeriesSummary = { navController.navigate(Routes.seriesWorks(it)) },
                    onOpenWeb = { url ->
                        linkOpener.open(url)
                    },
                    countsCache = container.accountListCountsCache,
                    onOpenDrafts = { navController.navigate(Routes.WritingDrafts) },
                    onOpenStats = { navController.navigate(Routes.WritingStats) },
                    postingPseudNames = container.postingPseudStore.mapFlow
                )
            }
        }
        }

        sharedComposable(
            Routes.SeriesWorks,
            arguments = listOf(Routes.navArgOf("seriesUrl"), androidx.navigation.navArgument("facts") {
                type = androidx.navigation.NavType.StringType; defaultValue = ""
            })
        ) { backStackEntry ->
            val seriesUrl = Routes.routeArg(backStackEntry, "seriesUrl")
            if (seriesUrl.isNullOrBlank()) {
                navController.popBackStack()
            } else {
                SeriesWorksScreen(
                    onOpenAuthor = { navController.navigate(Routes.authorProfile(it)) },
                    seriesUrl = seriesUrl,
                    cardFacts = Routes.routeArg(backStackEntry, "facts").orEmpty(),
                    seriesRepository = container.seriesRepository,
                    formRepository = remember(container) { io.github.cidy02.kudos.network.ao3.writing.AO3SeriesFormRepository(
                        container.authenticatedClient, container.authRepository) },
                    writes = container.writeRepository,
                    workImporter = container.workImporter,
                    readingQueueRepository = container.readingQueueRepository,
                    onOpenAo3 = { url -> linkOpener.open(url) },
                    onOpenWork = { work ->
                        navigateToWorkDetail(WorkDetailSource.RemoteSummary(work))
                    }
                )
            }
        }

        sharedComposable(Routes.AO3Preferences) {
            val prefsAuthState by container.authRepository.state.collectAsState(
                initial = AO3AuthState.Restoring
            )
            val prefsUsername = (prefsAuthState as? AO3AuthState.SignedIn)?.username
            if (prefsUsername != null) {
                AO3PreferencesScreen(
                    username = prefsUsername,
                    repository = container.preferencesRepository,
                    onSaved = { navController.popBackStack() },
                    onOpenHelp = { url -> openExternalWeb(url) },
                    onOpenWeb = { url -> openExternalWeb(url) }
                )
            }
        }

        sharedComposable(Routes.AccountMoreOnAO3) {
            val moreOnAo3Auth by container.authRepository.state.collectAsState()
            io.github.cidy02.kudos.account.AccountMoreOnAO3Screen(
                username = moreOnAo3Auth.usernameOrNull,
                onOpenWeb = { url -> openExternalWeb(url) }
            )
        }

        sharedComposable(Routes.NativeLogin) {
            AO3NativeLoginScreen(
                authRepository = container.authRepository,
                onLoginComplete = {
                    if (accountRoutesOnly) navController.popBackStack(Routes.Account, inclusive = false)
                    else navController.popBackStack()
                },
                onCancel = { navController.popBackStack() },
                onOpenAO3 = { url -> openExternalWeb(url) }
            )
        }
    }
        }
    }
    }
}

private fun NavGraphBuilder.registerSharedComposable(
    route: String,
    arguments: List<androidx.navigation.NamedNavArgument> = emptyList(),
    deepLinks: List<NavDeepLink> = emptyList(),
    content: @Composable AnimatedVisibilityScope.(NavBackStackEntry) -> Unit
) {
    composable(route, arguments, deepLinks) { backStackEntry ->
        CompositionLocalProvider(LocalAnimatedVisibilityScope provides this) {
            content(backStackEntry)
        }
    }
}

private fun epubByteCount(container: KudosAppContainer, workId: String): Long {
    return runCatching {
        val path = container.workFileStore.workEpubPath(workId)
        if (java.nio.file.Files.isRegularFile(path)) java.nio.file.Files.size(path) else 0L
    }.getOrDefault(0L)
}

private const val COLLECTIONS_CHANGED = "collectionsChanged"

/**
 * Tells the list of collections, if it is under this screen, that what it shows is stale. It keeps
 * its rows in a view model, so nothing else would make it read again.
 */
private fun androidx.navigation.NavController.collectionsChanged() {
    val list = runCatching { getBackStackEntry(Routes.AO3Collections) }.getOrNull() ?: return
    list.savedStateHandle[COLLECTIONS_CHANGED] = (list.savedStateHandle.get<Int>(COLLECTIONS_CHANGED) ?: 0) + 1
}

/**
 * The works the open pages were given, as saved state. The newest few only: saved state has to
 * stay small, and a page further down the stack falls back to reading AO3 by the work's id.
 */
internal val RemoteSummaryCacheSaver = androidx.compose.runtime.saveable.Saver<MutableMap<Long, AO3WorkSummary>, String>(
    save = { cache -> kotlinx.serialization.json.Json.encodeToString(cache.values.toList().takeLast(8)) },
    restore = { saved ->
        runCatching { kotlinx.serialization.json.Json.decodeFromString<List<AO3WorkSummary>>(saved) }
            .getOrDefault(emptyList()).associateByTo(mutableMapOf()) { it.id }
    }
)

private fun java.util.UUID.uuidStringForRoute(): String = toString().uppercase(java.util.Locale.ROOT)

/** The whole-chapter editor's route for a Studio target. */
internal fun io.github.cidy02.kudos.writing.studio.StudioLocalDocumentTarget.route(): String =
    Routes.localDocument(
        workId = workID.uuidStringForRoute(),
        chapterId = chapterID.uuidStringForRoute(),
        title = title
    )
