package io.github.cidy02.kudos.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.cidy02.kudos.account.AccountListRepository
import io.github.cidy02.kudos.app.PrivacyGate
import io.github.cidy02.kudos.app.ReaderLaunchRequest
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.LibraryRepository
import io.github.cidy02.kudos.library.QueueEditorSheet
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.search.WorkUpdateSearchSeenStore
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectWorkCoverCard
import io.github.cidy02.kudos.ui.subject.rememberWorkDownloadFraction
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    libraryRepository: LibraryRepository,
    workRepository: WorkRepository,
    metadataRepository: AO3WorkMetadataRepository,
    authRepository: AO3AuthRepository,
    accountListRepository: AccountListRepository,
    privacyGate: PrivacyGate = PrivacyGate(),
    queueRepository: ReadingQueueRepository? = null,
    downloadQueue: DownloadQueue? = null,
    workImporter: WorkImporter? = null,
    authorRepository: io.github.cidy02.kudos.network.ao3.author.AO3AuthorRepository? = null,
    inboxRepository: io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository? = null,
    shellChrome: HomeShellChrome? = null,
    readingLogDao: io.github.cidy02.kudos.data.local.dao.ReadingLogDao? = null,
    onOpenAccount: () -> Unit = {},
    onOpenWork: (String) -> Unit,
    onOpenReader: (String) -> Unit,
    onOpenRemoteWork: (AO3WorkSummary) -> Unit,
    onOpenFollowing: () -> Unit,
    onOpenLibrary: () -> Unit,
    onOpenBrowse: () -> Unit,
    onOpenSection: (HomeSectionKind, Boolean, Set<String>) -> Unit,
    onOpenComments: (Long) -> Unit = {},
    onOpenQueue: (String) -> Unit = {},
    onOpenQueues: () -> Unit = {},
    onOpenCollection: (String) -> Unit = {},
    onOpenReadingInsights: () -> Unit = {}
) {
    val appContext = LocalContext.current.applicationContext
    val updateSearchSeenStore = remember(appContext) {
        WorkUpdateSearchSeenStore(
            io.github.cidy02.kudos.search.SharedPreferencesKudosStringStore(
                appContext.getSharedPreferences(WorkUpdateSearchSeenStore.PREFS_NAME, android.content.Context.MODE_PRIVATE)
            )
        )
    }
    val viewModel: HomeViewModel = viewModel(
        factory = HomeViewModel.factory(
            libraryRepository = libraryRepository,
            workRepository = workRepository,
            metadataRepository = metadataRepository,
            authRepository = authRepository,
            accountListRepository = accountListRepository,
            privacyGate = privacyGate,
            updateSearchSeenStore = updateSearchSeenStore,
            readingLogDao = readingLogDao
        )
    )
    val state by viewModel.state.collectAsState()
    val readingStats by viewModel.readingStats.collectAsState()
    androidx.lifecycle.compose.LifecycleEventEffect(androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
        viewModel.onResumed()
    }
    val authState by authRepository.state.collectAsState()
    val signedInUsername = (authState as? io.github.cidy02.kudos.auth.AO3AuthState.SignedIn)?.username
    val pageCacheChanges by io.github.cidy02.kudos.network.ao3.AO3PageCache.shared.changes.collectAsState()
    val cachedAvatarUrl = remember(signedInUsername, pageCacheChanges, authorRepository) {
        signedInUsername?.let {
            authorRepository?.cachedDashboardAvatarUrl(
                io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute(it)
            )
        }
    }
    val cachedUnreadCount = remember(signedInUsername, pageCacheChanges, inboxRepository) {
        if (signedInUsername != null) inboxRepository?.cachedUnreadCount() else null
    }
    val privacyState by privacyGate.state.collectAsState()
    val activity = androidx.activity.compose.LocalActivity.current as? androidx.fragment.app.FragmentActivity
    val scope = rememberCoroutineScope()
    val controller = remember { HomeWorkController() }

    var isSelecting by remember { mutableStateOf(false) }
    var selection by remember { mutableStateOf<Set<String>>(emptySet()) }
    var showNewQueue by remember { mutableStateOf(false) }
    var editingQueue by remember { mutableStateOf<ReadingQueue?>(null) }
    var queues by remember { mutableStateOf(HomeQueuePreview()) }
    var queueReload by remember { mutableIntStateOf(0) }

    val readingShelf = remember(state.visibleItems) { HomeReadingShelf(state.visibleItems) }
    val recentlyUpdated = state.recentlyUpdated
    val selectable = remember(readingShelf, recentlyUpdated) {
        (readingShelf.ordered + recentlyUpdated).map { it.item.work }.distinctBy { it.id }
    }
    val selectedWorks = selectable.filter { it.id in selection }
    val allSelected = selectable.isNotEmpty() && selectable.all { it.id in selection }
    val hideMature = state.hideMatureContent

    suspend fun reloadQueues() {
        val repo = queueRepository ?: return
        try {
            queues = HomeQueuePreview.load(
                repo.listQueues(),
                membershipsFor = { queueId -> repo.listWorks(queueId).map { it.membership } }
            ) { queueId ->
                repo.listWorks(queueId).mapNotNull { it.work }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Keep any previously loaded queues.
        }
    }

    LaunchedEffect(queueRepository, queueReload, state.totalSaved) { reloadQueues() }

    SideEffect { controller.onChanged = { reloadQueues() } }

    if (shellChrome != null) {
        SideEffect {
            shellChrome.mounted = true
            shellChrome.hideTabBar = isSelecting
            shellChrome.selectionTitle = if (isSelecting) HomeSelectionTitle.text(selection.size) else null
            shellChrome.allSelected = allSelected
            shellChrome.showOverflow = selectable.isNotEmpty() || hideMature
            shellChrome.showPrivacy = hideMature
            shellChrome.revealAll = privacyState.revealAll
            shellChrome.showSelect = selectable.isNotEmpty()
            shellChrome.bindAccount(signedInUsername, cachedAvatarUrl, cachedUnreadCount, onOpenAccount)
            shellChrome.washHue = readingShelf.hero?.item?.work?.let { HomeFacts.workHue(it.workFandoms, it.title) }
            shellChrome.actions.onNewQueue = { showNewQueue = true }
            shellChrome.actions.onSelectAll = {
                selection = if (allSelected) emptySet() else selectable.map { it.id }.toSet()
            }
            shellChrome.actions.onEnterSelect = { isSelecting = true }
            shellChrome.actions.onTogglePrivacy = { privacyGate.toggleRevealAll(activity) }
        }
        DisposableEffect(shellChrome) {
            onDispose { shellChrome.reset() }
        }
    }

    fun openLocal(work: SavedWork, startReadAloud: Boolean = false) {
        if (work.hasEpub) {
            viewModel.onOpenLocalWork(work.id)
            ReaderLaunchRequest.request(work.id, startReadAloud = startReadAloud)
            val token = ReaderLaunchRequest.tokenFor(work.id)
            try {
                onOpenReader(work.id)
            } catch (failure: Exception) {
                if (token != null) ReaderLaunchRequest.clearIfMatches(work.id, token)
                throw failure
            }
        } else {
            onOpenWork(work.id)
        }
    }

    val queueRepo = queueRepository
    if (queueRepo != null && (showNewQueue || editingQueue != null)) {
        QueueEditorSheet(
            repository = queueRepo,
            existing = editingQueue,
            onDismiss = {
                showNewQueue = false
                editingQueue = null
            },
            onSaved = {
                showNewQueue = false
                editingQueue = null
                queueReload += 1
            },
            privacy = state.privacy,
            reveal = privacyState,
            onToggleMature = { privacyGate.toggleRevealAll(activity) }
        )
    }

    HomeWorkDialogs(
        controller = controller,
        workRepository = workRepository,
        queueRepository = queueRepository,
        confirmBeforeDelete = state.confirmBeforeDelete,
        workImporter = workImporter,
        onDeleted = {
            isSelecting = false
            selection = emptySet()
        }
    )

    val chapterRow: @Composable (LibraryDisplayItem, Boolean, Boolean) -> Unit = { item, obscured, isNewChapter ->
        val work = item.item.work
        LocalFrame(
            work = work,
            obscured = obscured,
            allowSelect = isNewChapter,
            isSelecting = isSelecting,
            controller = controller,
            workRepository = workRepository,
            queueRepository = queueRepository,
            downloadQueue = downloadQueue,
            workImporter = workImporter,
            onOpen = { openLocal(it) },
            onDetails = { onOpenWork(it.id) },
            onComments = onOpenComments,
            onReveal = { viewModel.revealWork(it.id, activity) },
            onToggleSelected = {
                if (isNewChapter) selection = if (it.id in selection) selection - it.id else selection + it.id
            },
            onEnterSelect = {
                selection = selection + it.id
                isSelecting = true
            }
        ) {
            HomeChapterWorkRow(
                work = work,
                obscured = obscured,
                downloadQueue = downloadQueue,
                isSelecting = isNewChapter && isSelecting,
                isSelected = work.id in selection,
                isNewChapter = isNewChapter
            )
        }
    }

    KudosRefreshBox(
        onRefresh = {
            viewModel.refreshNow()
            reloadQueues()
        },
        modifier = Modifier.fillMaxSize()
    ) {
        if (state.loading && state.visibleItems.isEmpty()) {
            Text(
                text = "Loading your library…",
                color = LocalKudosTokens.current.secondaryInk,
                fontSize = 15.sp,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 24.dp)
            )
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    top = 12.dp,
                    bottom = 12.dp + if (isSelecting) 72.dp else 0.dp
                ),
                verticalArrangement = Arrangement.spacedBy(22.dp)
            ) {
                item(key = "stats") {
                    HomeStatsLine(stats = readingStats, onOpen = onOpenReadingInsights)
                }
                item {
                    ContinueReadingBlock(
                        shelf = readingShelf,
                        isSelecting = isSelecting,
                        selection = selection,
                        downloadQueue = downloadQueue,
                        controller = controller,
                        workRepository = workRepository,
                        queueRepository = queueRepository,
                        workImporter = workImporter,
                        onOpen = { openLocal(it) },
                        onReadAloud = { openLocal(it, startReadAloud = true) },
                        onDetails = { onOpenWork(it.id) },
                        onComments = onOpenComments,
                        onReveal = { viewModel.revealWork(it.id, activity) },
                        onToggleSelected = { work ->
                            selection = if (work.id in selection) selection - work.id else selection + work.id
                        },
                        onEnterSelect = { work ->
                            selection = selection + work.id
                            isSelecting = true
                        },
                        onSeeAll = {
                            onOpenSection(HomeSectionKind.ReadingNow, isSelecting, selection)
                        },
                        onOpenBrowse = onOpenBrowse,
                        onOpenLibrary = onOpenLibrary
                    )
                }
                homeBelowReading(
                    collections = state.homeCollections,
                    subscriptions = {
                        HomeSubscriptionsSection(
                            state = state,
                            reveal = privacyState,
                            downloadQueue = downloadQueue,
                            onOpenRemote = onOpenRemoteWork,
                            onRevealRemote = { privacyGate.reveal(it.id.toString(), activity) },
                            onOpenFollowing = onOpenFollowing,
                            localRow = { item, obscured -> chapterRow(item, obscured, false) }
                        )
                    },
                    newChapters = {
                        HomeNewChaptersSection(
                            works = recentlyUpdated,
                            onSeeAll = { onOpenSection(HomeSectionKind.RecentlyUpdated, isSelecting, selection) }
                        ) { item ->
                            chapterRow(item, item.privacyVisibility == LibraryPrivacyVisibility.Obscured, true)
                        }
                    },
                    queues = {
                        HomeQueuesSection(
                            preview = queues,
                            visibility = { LibraryPrivacy.visibility(it, state.privacy, privacyState) },
                            onOrganise = onOpenQueues,
                            onOpenQueue = onOpenQueue,
                            onStart = { openLocal(it) },
                            onEdit = { editingQueue = it },
                            onPin = { queue ->
                                scope.launch {
                                    queueRepo?.setQueuesPinned(listOf(queue.id), !queue.isPinned)
                                    queueReload += 1
                                }
                            },
                            onDelete = { queue ->
                                scope.launch {
                                    queueRepo?.deleteQueue(queue.id)
                                    queueReload += 1
                                }
                            }
                        )
                    },
                    pinnedShelf = { shelf ->
                        HomePinnedShelf(shelf, { onOpenCollection(shelf.id) }) { item, width ->
                            val work = item.item.work
                            LocalCard(
                                item = item,
                                allowSelect = false,
                                progress = work.readingProgressFraction().takeUnless { work.isFinished },
                                isSelecting = isSelecting,
                                isSelected = work.id in selection,
                                downloadQueue = downloadQueue,
                                controller = controller,
                                workRepository = workRepository,
                                queueRepository = queueRepository,
                                workImporter = workImporter,
                                onOpen = { openLocal(it) },
                                onDetails = { onOpenWork(it.id) },
                                onComments = onOpenComments,
                                onReveal = { viewModel.revealWork(it.id, activity) },
                                onToggleSelected = {},
                                onEnterSelect = {},
                                coverWidth = width
                            )
                        }
                    }
                )
            }
        }
        if (isSelecting) {
            HomeBulkBar(
                selectedWorks = selectedWorks,
                controller = controller,
                workRepository = workRepository,
                queueRepository = queueRepository,
                downloadQueue = downloadQueue,
                onDone = {
                    isSelecting = false
                    selection = emptySet()
                },
                modifier = Modifier.align(androidx.compose.ui.Alignment.BottomCenter)
            )
        }
    }
}

@Composable
private fun ContinueReadingBlock(
    shelf: HomeReadingShelf,
    isSelecting: Boolean,
    selection: Set<String>,
    downloadQueue: DownloadQueue?,
    controller: HomeWorkController,
    workRepository: WorkRepository,
    queueRepository: ReadingQueueRepository?,
    workImporter: WorkImporter?,
    onOpen: (SavedWork) -> Unit,
    onReadAloud: (SavedWork) -> Unit,
    onDetails: (SavedWork) -> Unit,
    onComments: (Long) -> Unit,
    onReveal: (SavedWork) -> Unit,
    onToggleSelected: (SavedWork) -> Unit,
    onEnterSelect: (SavedWork) -> Unit,
    onSeeAll: () -> Unit,
    onOpenBrowse: () -> Unit,
    onOpenLibrary: () -> Unit
) {
    val heroItem = shelf.hero
    if (heroItem == null) {
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(11.dp)) {
            HomeReadingHeader(title = "Continue Reading")
            HomeSectionEmpty(
                message = HomeSectionKind.ReadingNow.emptyMessage,
                icon = HomeEmptyIcons.reading
            )
            ContinueReadingActions(onOpenBrowse = onOpenBrowse, onOpenLibrary = onOpenLibrary)
        }
        return
    }

    val hero = heroItem.item.work
    val obscured = heroItem.privacyVisibility == LibraryPrivacyVisibility.Obscured
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        LocalFrame(
            work = hero,
            obscured = obscured,
            allowSelect = true,
            isSelecting = isSelecting,
            controller = controller,
            workRepository = workRepository,
            queueRepository = queueRepository,
            downloadQueue = downloadQueue,
            workImporter = workImporter,
            onOpen = onOpen,
            onDetails = onDetails,
            onComments = onComments,
            onReveal = onReveal,
            onToggleSelected = onToggleSelected,
            onEnterSelect = onEnterSelect
        ) {
            HomeResumeHero(
                work = hero,
                downloadFraction = rememberWorkDownloadFraction(hero, downloadQueue),
                obscured = obscured,
                isSelecting = isSelecting,
                isSelected = hero.id in selection,
                onResume = { onOpen(hero) },
                onReadAloud = { onReadAloud(hero) }
            )
        }
        HomeReadingStrip(shelf, onSeeAll) { item, width ->
            val work = item.item.work
            LocalCard(
                item = item,
                allowSelect = true,
                progress = work.readingProgressFraction(),
                isSelecting = isSelecting,
                isSelected = work.id in selection,
                downloadQueue = downloadQueue,
                controller = controller,
                workRepository = workRepository,
                queueRepository = queueRepository,
                workImporter = workImporter,
                onOpen = onOpen,
                onDetails = onDetails,
                onComments = onComments,
                onReveal = onReveal,
                onToggleSelected = onToggleSelected,
                onEnterSelect = onEnterSelect,
                coverWidth = width
            )
        }
    }
}

@Composable
private fun LocalCard(
    item: LibraryDisplayItem,
    allowSelect: Boolean,
    progress: Double?,
    isSelecting: Boolean,
    isSelected: Boolean,
    downloadQueue: DownloadQueue?,
    controller: HomeWorkController,
    workRepository: WorkRepository,
    queueRepository: ReadingQueueRepository?,
    workImporter: WorkImporter?,
    onOpen: (SavedWork) -> Unit,
    onDetails: (SavedWork) -> Unit,
    onComments: (Long) -> Unit,
    onReveal: (SavedWork) -> Unit,
    onToggleSelected: (SavedWork) -> Unit,
    onEnterSelect: (SavedWork) -> Unit,
    coverWidth: Dp? = null
) {
    val work = item.item.work
    val obscured = item.privacyVisibility == LibraryPrivacyVisibility.Obscured
    LocalFrame(
        work = work,
        obscured = obscured,
        allowSelect = allowSelect,
        isSelecting = isSelecting,
        controller = controller,
        workRepository = workRepository,
        queueRepository = queueRepository,
        downloadQueue = downloadQueue,
        workImporter = workImporter,
        onOpen = onOpen,
        onDetails = onDetails,
        onComments = onComments,
        onReveal = onReveal,
        onToggleSelected = onToggleSelected,
        onEnterSelect = onEnterSelect
    ) {
        SubjectWorkCoverCard(
            work = work,
            obscured = obscured,
            modifier = if (coverWidth != null) Modifier.width(coverWidth) else Modifier,
            downloadFraction = rememberWorkDownloadFraction(work, downloadQueue),
            progress = progress,
            isSelecting = isSelecting,
            isSelected = isSelected,
            useChapterLengths = coverWidth != null
        )
    }
}

@Composable
private fun LocalFrame(
    work: SavedWork,
    obscured: Boolean,
    allowSelect: Boolean,
    isSelecting: Boolean,
    controller: HomeWorkController,
    workRepository: WorkRepository,
    queueRepository: ReadingQueueRepository?,
    downloadQueue: DownloadQueue?,
    workImporter: WorkImporter?,
    onOpen: (SavedWork) -> Unit,
    onDetails: (SavedWork) -> Unit,
    onComments: (Long) -> Unit,
    onReveal: (SavedWork) -> Unit,
    onToggleSelected: (SavedWork) -> Unit,
    onEnterSelect: (SavedWork) -> Unit,
    content: @Composable () -> Unit
) {
    HomeLocalWorkFrame(
        work = work,
        obscured = obscured,
        allowSelect = allowSelect,
        isSelecting = isSelecting,
        controller = controller,
        workRepository = workRepository,
        queueRepository = queueRepository,
        downloadQueue = downloadQueue,
        workImporter = workImporter,
        onOpen = onOpen,
        onDetails = onDetails,
        onComments = onComments,
        onReveal = onReveal,
        onToggleSelected = onToggleSelected,
        onEnterSelect = onEnterSelect,
        content = content
    )
}
