package io.github.cidy02.kudos.writing

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.cidy02.kudos.account.AO3AccountListCountsCache
import io.github.cidy02.kudos.account.WritingDraftsRepository
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.app.WritingTabController
import io.github.cidy02.kudos.app.WritingTabEvents
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.auth.AO3PostingPseudStore
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRepository
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxPage
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.editor.grouped
import io.github.cidy02.kudos.writing.studio.StudioAuth
import io.github.cidy02.kudos.writing.studio.StudioDataSource
import io.github.cidy02.kudos.writing.studio.StudioDayLogSnapshot
import io.github.cidy02.kudos.writing.studio.StudioInboxPhase
import io.github.cidy02.kudos.writing.studio.StudioLocalDocumentSummary
import io.github.cidy02.kudos.writing.studio.StudioLocalDocumentTarget
import io.github.cidy02.kudos.writing.studio.StudioLocalLibraryLoader
import io.github.cidy02.kudos.writing.studio.StudioOfflineLine
import io.github.cidy02.kudos.writing.studio.StudioOverview
import io.github.cidy02.kudos.writing.studio.StudioOverviewActions
import io.github.cidy02.kudos.writing.studio.StudioPseudMenu
import io.github.cidy02.kudos.writing.studio.StudioSection
import io.github.cidy02.kudos.writing.studio.StudioSectionBar
import io.github.cidy02.kudos.writing.studio.StudioSignedOutSectionPanel
import io.github.cidy02.kudos.writing.studio.StudioStartWritingAction
import io.github.cidy02.kudos.writing.studio.StudioStartWritingCopy
import io.github.cidy02.kudos.writing.studio.StudioWritingDayLog
import io.github.cidy02.kudos.writing.studio.StudioWritingGoal
import io.github.cidy02.kudos.writing.studio.StudioWritingGoalSheet
import io.github.cidy02.kudos.writing.studio.WritingStudioModel
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

internal fun writingDraftTitle(draft: AO3WorkSummary, hideMature: Boolean): String = when {
    // Studio names the work. A known-adult rating, or a rating AO3 has not supplied yet, is
    // concealed in either mode. The card itself stays.
    hideMature && LibraryPrivacy.remoteVisibility(
        draft.id.toString(),
        draft.rating,
        PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure),
        PrivacyRevealState()
    ) != LibraryPrivacyVisibility.Visible -> LibraryPrivacy.HIDDEN_WORK_TITLE
    draft.title.isBlank() -> "Untitled"
    else -> draft.title
}

/** The Writing More menu's actions in iOS's order. A null action is an item Android has no screen for yet: hidden. */
class WritingShellActions(
    val onWritingGoal: () -> Unit = {},
    val onSignIn: () -> Unit = {},
    val onNewWork: () -> Unit = {},
    val onImportFromURL: (() -> Unit)? = null,
    val onRequests: (() -> Unit)? = null,
    val onYourWorks: () -> Unit = {},
    val onAO3Drafts: () -> Unit = {},
    val onSeries: () -> Unit = {},
    val onCollections: () -> Unit = {},
    val onGifts: (() -> Unit)? = null,
    val onStatsByWork: (() -> Unit)? = null,
    val onInbox: () -> Unit = {},
    val onSettings: () -> Unit = {},
)

/** iOS `studioToolbar`'s items as the shell's top bar draws them, written by the mounted Studio. */
class WritingShellChrome {
    var mounted by mutableStateOf(false)
    var isSignedIn by mutableStateOf(false)
    var isCreatingDocument by mutableStateOf(false)
    var onNewDocument: () -> Unit = {}
    var actions: WritingShellActions = WritingShellActions()

    fun reset() {
        mounted = false
        isSignedIn = false
        isCreatingDocument = false
        onNewDocument = {}
        actions = WritingShellActions()
    }
}

/** One item of the More menu, or a divider. */
internal sealed interface WritingMenuEntry {
    data class Item(val title: String, val action: () -> Unit) : WritingMenuEntry
    data object Divider : WritingMenuEntry
}

/** iOS's More menu: Writing Goal…, the signed-in items (or Sign In to AO3), then Settings. */
internal fun writingMenuEntries(isSignedIn: Boolean, actions: WritingShellActions): List<WritingMenuEntry> = buildList {
    add(WritingMenuEntry.Item("Writing Goal…", actions.onWritingGoal))
    if (isSignedIn) {
        add(WritingMenuEntry.Item("New Work on AO3", actions.onNewWork))
        actions.onImportFromURL?.let { add(WritingMenuEntry.Item("Import from a URL", it)) }
        add(WritingMenuEntry.Divider)
        actions.onRequests?.let { add(WritingMenuEntry.Item("Requests", it)) }
        add(WritingMenuEntry.Item("Your Works", actions.onYourWorks))
        add(WritingMenuEntry.Item("AO3 Drafts", actions.onAO3Drafts))
        add(WritingMenuEntry.Item("Series", actions.onSeries))
        add(WritingMenuEntry.Item("Collections & Challenges", actions.onCollections))
        actions.onGifts?.let { add(WritingMenuEntry.Item("Gifts", it)) }
        actions.onStatsByWork?.let { add(WritingMenuEntry.Item("Stats by Work", it)) }
        add(WritingMenuEntry.Item("AO3 Inbox", actions.onInbox))
    } else {
        add(WritingMenuEntry.Item("Sign In to AO3", actions.onSignIn))
    }
    add(WritingMenuEntry.Divider)
    add(WritingMenuEntry.Item("Settings", actions.onSettings))
}

/** iOS `studioToolbar`: New Document, then More. */
@Composable
fun WritingToolbarActions(chrome: WritingShellChrome) {
    var open by remember { mutableStateOf(false) }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        ToolbarCircleButton(
            onClick = { if (!chrome.isCreatingDocument) chrome.onNewDocument() },
            accessibilityName = "New Document",
            isAccented = true,
        ) {
            Icon(Icons.Outlined.EditNote, contentDescription = null)
        }
        Box {
            ToolbarCircleButton(onClick = { open = true }, accessibilityName = "More writing actions") {
                Icon(Icons.Filled.MoreVert, contentDescription = null)
            }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                writingMenuEntries(chrome.isSignedIn, chrome.actions).forEach { entry ->
                    when (entry) {
                        WritingMenuEntry.Divider -> HorizontalDivider()
                        is WritingMenuEntry.Item -> DropdownMenuItem(
                            text = { Text(entry.title) },
                            onClick = { open = false; entry.action() },
                        )
                    }
                }
            }
        }
    }
}

/** The app's [StudioDataSource]: the manuscript store, the day log and the AO3 repositories. */
class AppStudioDataSource(
    private val store: WritingDocumentStore,
    private val dayLog: StudioWritingDayLog,
    private val draftsRepository: WritingDraftsRepository,
    private val authorRepository: AO3AuthorRepository,
    private val inboxRepository: AO3InboxRepository,
) : StudioDataSource {
    override suspend fun daySnapshot(now: Instant): StudioDayLogSnapshot = dayLog.snapshot(now)
    override suspend fun localDocuments(): List<StudioLocalDocumentSummary> = StudioLocalLibraryLoader.loadRecent(store)
    override suspend fun loadDrafts(): AO3Result<AO3DraftsPage> = draftsRepository.load(1)
    override suspend fun loadStats(username: String, bypassCache: Boolean): AO3Result<AO3UserStats>? =
        authorRepository.loadOwnStats(AO3AuthorRoute(username), bypassCache)
    override suspend fun loadInbox(bypassCache: Boolean): AO3Result<AO3InboxPage> =
        inboxRepository.load(page = 1, bypassCache = bypassCache)
}

/** Keeps the Studio's state for as long as the Writing tab's entry lives, as iOS's `@State` does. */
class WritingStudioHolder(
    val model: WritingStudioModel,
    val documents: io.github.cidy02.kudos.writing.studio.documents.StudioDocumentsModel,
) : ViewModel() {
    init {
        // An import started in Files outlives the Files list (iOS runs it in an unstructured Task).
        documents.attachWorkScope(viewModelScope)
    }
}

/**
 * iOS `WritingStudioView` (T-574): "Writing" with the pseud switcher or the offline line, the four-part section bar,
 * and the selected section. Overview and Documents work without an AO3 account; signed out, Comments and Stats show an
 * account-required panel.
 */
@Composable
fun WritingScreen(
    authRepository: AO3AuthRepository,
    draftsRepository: WritingDraftsRepository,
    authorRepository: AO3AuthorRepository,
    inboxRepository: AO3InboxRepository,
    countsCache: AO3AccountListCountsCache,
    postingPseudStore: AO3PostingPseudStore,
    settingsRepository: SettingsRepository,
    documentStore: WritingDocumentStore,
    dayLog: StudioWritingDayLog,
    shellChrome: WritingShellChrome? = null,
    tabController: WritingTabController? = null,
    dataSource: StudioDataSource? = null,
    onNewWork: () -> Unit,
    onOpenDraft: (Long) -> Unit,
    onOpenDrafts: () -> Unit,
    onOpenWorks: () -> Unit,
    onOpenSeries: () -> Unit,
    onOpenCollections: () -> Unit,
    onOpenInbox: () -> Unit,
    onLogin: () -> Unit,
    onOpenSettings: () -> Unit = {},
    onOpenLocalDocument: (StudioLocalDocumentTarget) -> Unit = {},
    onOpenAO3Work: (AO3WorkSummary) -> Unit = {},
    /** Documents (WRITE-8): a work's folder (Work Files, by its catalog id) and the manuscript bin. */
    onOpenWorkFiles: (itemID: String) -> Unit = {},
    onOpenRecentlyDeleted: () -> Unit = {},
    /** A manuscript chapter by id, without a [StudioLocalDocumentTarget] (Documents' rows). */
    onOpenLocalChapter: (workID: java.util.UUID, chapterID: java.util.UUID?, title: String) -> Unit = { _, _, _ -> },
) {
    val auth by authRepository.state.collectAsState()
    val generation by authRepository.generation.collectAsState()
    val cacheRevision by io.github.cidy02.kudos.network.ao3.AO3PageCache.shared.changes.collectAsState()
    val pseudNames by postingPseudStore.mapFlow.collectAsState(initial = emptyMap())
    val settings by settingsRepository.settings.collectAsState(initial = KudosSettings.Defaults)
    val storedGoal by settingsRepository.writingStudioDailyWordGoal.collectAsState(initial = StudioWritingGoal.DEFAULT_GOAL)
    val section by settingsRepository.writingStudioSelectedSection.collectAsState(initial = StudioSection.Overview)
    val username = (auth as? AO3AuthState.SignedIn)?.username
    val isSignedIn = username != null
    val studioAuth = StudioAuth(username, generation)
    val scope = rememberCoroutineScope()
    val holder: WritingStudioHolder = viewModel(factory = object : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            val currentAuth = {
                StudioAuth((authRepository.state.value as? AO3AuthState.SignedIn)?.username,
                    authRepository.generation.value)
            }
            return WritingStudioHolder(
                WritingStudioModel(
                    source = dataSource ?: AppStudioDataSource(documentStore, dayLog, draftsRepository, authorRepository,
                        inboxRepository),
                    auth = currentAuth,
                ),
                io.github.cidy02.kudos.writing.studio.documents.StudioDocumentsModel(
                    store = documentStore,
                    postedSource = io.github.cidy02.kudos.writing.studio.documents.AppStudioPostedWorksSource(
                        authorRepository),
                    auth = currentAuth,
                ),
            ) as T
        }
    })
    val model = holder.model
    val documentsModel = holder.documents
    val dailyGoal = StudioWritingGoal.resolvedGoal(storedGoal)
    val header = remember(username, cacheRevision, authorRepository) {
        username?.let { authorRepository.cachedDashboard(AO3AuthorRoute(it)) }
    }
    val countsScope = AO3AccountListCountsCache.scope(username.orEmpty(), generation)
    var showingGoalSheet by remember { mutableStateOf(false) }
    var startWritingError by remember { mutableStateOf<String?>(null) }
    var isCreatingDocument by remember { mutableStateOf(false) }
    val openDocument by rememberUpdatedState(onOpenLocalDocument)

    fun selectSection(next: StudioSection) {
        scope.launch { settingsRepository.setWritingStudioSelectedSection(next) }
    }

    fun startNewLocalDocument() {
        if (isCreatingDocument) return
        isCreatingDocument = true
        scope.launch {
            try {
                val target = StudioStartWritingAction.createFirstDocument(documentStore) {
                    tabController?.noteLocalDocumentCreated()
                    WritingTabEvents.notifyLocalDocumentsChanged(documentStore.root)
                }
                model.noteLocalChange()
                openDocument(target)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                startWritingError = StudioStartWritingAction.errorMessage(error)
            } finally {
                isCreatingDocument = false
            }
        }
    }

    val shellActions = WritingShellActions(
        onWritingGoal = { showingGoalSheet = true },
        onSignIn = onLogin,
        onNewWork = onNewWork,
        onYourWorks = onOpenWorks,
        onAO3Drafts = onOpenDrafts,
        onSeries = onOpenSeries,
        onCollections = onOpenCollections,
        onInbox = onOpenInbox,
        onSettings = onOpenSettings,
    )
    if (shellChrome != null) {
        SideEffect {
            shellChrome.mounted = true
            shellChrome.isSignedIn = isSignedIn
            shellChrome.isCreatingDocument = isCreatingDocument
            shellChrome.onNewDocument = ::startNewLocalDocument
            shellChrome.actions = shellActions
        }
        DisposableEffect(shellChrome) { onDispose { shellChrome.reset() } }
    }

    // iOS's `.task(id:)` keys: local state, AO3 drafts and the inbox, stats.
    LaunchedEffect(studioAuth) { model.resetIfSignedOut() }
    LaunchedEffect(section, model.localReload, studioAuth) { model.reloadLocalState() }
    LaunchedEffect(studioAuth, model.draftsReload) { model.activateAO3State() }
    LaunchedEffect(studioAuth, model.statsReload) { model.loadStats() }
    // iOS `didChangeNotification`: a recorded change re-reads Today (the first value is the one already read).
    LaunchedEffect(dayLog) { dayLog.revision.drop(1).collect { model.noteLocalChange() } }
    StudioForegroundEffect(model)
    // Work Files and Recently Deleted are pushed screens: a change there (or anywhere under this store) re-reads both.
    DisposableEffect(documentStore) {
        val unregister = WritingTabEvents.register { payload ->
            if (payload is WritingTabEvents.Payload.LocalDocumentsChanged && payload.root == documentStore.root) {
                scope.launch {
                    model.noteLocalChange()
                    documentsModel.noteLocalChange()
                }
            }
        }
        onDispose { unregister() }
    }
    if (section == StudioSection.Documents) {
        LaunchedEffect(studioAuth) { documentsModel.resetIfSignedOut() }
        LaunchedEffect(documentsModel.localReload, model.localReload) { documentsModel.reloadLocal() }
        LaunchedEffect(studioAuth, documentsModel.postedReload) { documentsModel.loadPostedWorks() }
    }

    Column(Modifier.fillMaxSize()) {
        Column(
            Modifier.fillMaxWidth().padding(start = SubjectMetrics.accountGutter, end = SubjectMetrics.accountGutter,
                bottom = 6.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            if (username != null) {
                StudioPseudMenu(
                    username = username,
                    postingPseudName = pseudNames[username.trim().lowercase()],
                    pseuds = header?.pseuds.orEmpty().map { it.name },
                    onSelect = { name -> scope.launch { postingPseudStore.setPseudName(name, username) } },
                )
            } else {
                StudioOfflineLine()
            }
            // Scope-checked and cache-only, as Home's badge: the bar never asks AO3.
            val cachedUnread = remember(username, generation, cacheRevision, inboxRepository) {
                if (username != null) inboxRepository.cachedUnreadCount() else null
            }
            val unread = (model.inboxPhase as? StudioInboxPhase.Loaded)?.unreadCount ?: cachedUnread ?: 0
            StudioSectionBar(
                selection = section,
                onSelect = ::selectSection,
                isSignedIn = isSignedIn,
                unreadCommentCount = if (isSignedIn) unread else 0,
            )
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (section) {
                StudioSection.Overview -> StudioOverview(
                    model = model,
                    isSignedIn = isSignedIn,
                    dailyGoal = dailyGoal,
                    postedWorks = header?.recentWorks.orEmpty(),
                    seriesCount = countsCache.get(AO3AccountListCountsCache.SERIES, countsScope)?.displayText,
                    collectionsCount = countsCache.get(AO3AccountListCountsCache.COLLECTIONS, countsScope)?.displayText,
                    draftTitle = { writingDraftTitle(it, settings.privacy.hideMatureContent) },
                    actions = StudioOverviewActions(
                        onTapGoal = { showingGoalSheet = true },
                        onStartNewDocument = ::startNewLocalDocument,
                        onOpenLocalDocument = onOpenLocalDocument,
                        onOpenAO3Draft = onOpenDraft,
                        onOpenAO3Work = onOpenAO3Work,
                        onSelectSection = ::selectSection,
                        onOpenSeries = onOpenSeries,
                        onOpenCollections = onOpenCollections,
                        onSignIn = onLogin,
                    ),
                )
                StudioSection.Documents -> io.github.cidy02.kudos.writing.studio.documents.StudioDocumentsSection(
                    model = documentsModel,
                    store = documentStore,
                    drafts = model.drafts,
                    draftsError = model.draftsError,
                    isLoadingDrafts = model.isLoadingDrafts,
                    isSignedIn = isSignedIn,
                    now = model.now,
                    actions = io.github.cidy02.kudos.writing.studio.documents.StudioDocumentsActions(
                        onOpenLocal = { workID, chapterID, title ->
                            if (workID == null) startNewLocalDocument() else onOpenLocalChapter(workID, chapterID, title)
                        },
                        onOpenAO3Work = onOpenDraft,
                        onOpenWorkFiles = onOpenWorkFiles,
                        onOpenRecentlyDeleted = onOpenRecentlyDeleted,
                        onLocalDocumentCreated = {
                            tabController?.noteLocalDocumentCreated()
                            WritingTabEvents.notifyLocalDocumentsChanged(documentStore.root)
                        },
                    ),
                    onRetryAO3 = {
                        model.retryDrafts()
                        documentsModel.noteAO3Write()
                    },
                    onRefresh = {
                        model.refreshAll()
                        documentsModel.reloadLocal()
                        documentsModel.loadPostedWorks(force = true)
                    },
                )
                StudioSection.Comments -> if (isSignedIn) {
                    StudioSignedInInterimPanel(
                        title = "Comments",
                        body = "Read and answer comments on your works in your AO3 Inbox.",
                        actionTitle = "Open AO3 Inbox",
                        onAction = onOpenInbox,
                    )
                } else {
                    StudioSignedOutSectionPanel(StudioSection.Comments, onSignIn = onLogin,
                        onBackToOverview = { selectSection(StudioSection.Overview) })
                }
                StudioSection.Stats -> if (isSignedIn) {
                    StudioStatsInterim(model.stats, model.isLoadingStats, model.statsError, model::retryStats)
                } else {
                    StudioSignedOutSectionPanel(StudioSection.Stats, onSignIn = onLogin,
                        onBackToOverview = { selectSection(StudioSection.Overview) })
                }
            }
        }
    }

    if (showingGoalSheet) {
        StudioWritingGoalSheet(
            storedGoal = storedGoal,
            onSave = { value -> scope.launch { settingsRepository.setWritingStudioDailyWordGoal(value) } },
            onDismiss = { showingGoalSheet = false },
        )
    }
    startWritingError?.let { message ->
        AlertDialog(
            onDismissRequest = { startWritingError = null },
            title = { Text(StudioStartWritingCopy.ERROR_TITLE) },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { startWritingError = null }) { Text("OK") } },
        )
    }
}

/**
 * iOS `scenePhase == .active` and `.NSCalendarDayChanged`: coming back re-reads local progress and reloads stale AO3
 * reads (a fresh stamp does nothing); a new day, a clock change or a time-zone change redraws the day strip.
 */
@Composable
private fun StudioForegroundEffect(model: WritingStudioModel) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, model) {
        var seenFirstResume = false
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                if (seenFirstResume) {
                    model.touchNow()
                    model.noteLocalChange()
                    model.reloadStaleAO3IfNeeded()
                }
                seenFirstResume = true
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val context = LocalContext.current
    DisposableEffect(context, model) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                model.touchNow()
                model.noteLocalChange()
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_DATE_CHANGED)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
        }
        val registered = runCatching {
            androidx.core.content.ContextCompat.registerReceiver(context, receiver, filter,
                androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
        }.isSuccess
        onDispose { if (registered) runCatching { context.unregisterReceiver(receiver) } }
    }
}

/** A signed-in section whose Studio screen has not landed yet (Comments: WRITE-10). */
@Composable
private fun StudioSignedInInterimPanel(title: String, body: String, actionTitle: String, onAction: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxWidth().padding(start = SubjectMetrics.accountGutter, end = SubjectMetrics.accountGutter, top = 24.dp)
            .subjectPanel().padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(title, color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp, fontWeight = FontWeight.Bold,
            modifier = Modifier.semantics { heading() })
        Text(body, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
        KudosButton(actionTitle, onClick = onAction)
    }
}

/** Until Studio Stats lands (WRITE-11), the account totals AO3's stats page gives, read under the same rule. */
@Composable
private fun StudioStatsInterim(stats: AO3UserStats?, isLoading: Boolean, error: String?, onRetry: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxWidth().padding(start = SubjectMetrics.accountGutter, end = SubjectMetrics.accountGutter, top = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("All Years", color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp, fontWeight = FontWeight.Bold,
            modifier = Modifier.semantics { heading() })
        when {
            stats != null && !stats.isEmpty -> Column(Modifier.fillMaxWidth().subjectPanel()) {
                val rows = listOfNotNull(
                    stats.wordCount?.let { "Words" to it }, stats.kudos?.let { "Kudos" to it },
                    stats.hits?.let { "Hits" to it }, stats.bookmarks?.let { "Bookmarks" to it },
                    stats.commentThreads?.let { "Comment Threads" to it },
                    stats.subscriptions?.let { "Subscriptions" to it },
                    stats.userSubscriptions?.let { "User Subscriptions" to it },
                )
                rows.forEachIndexed { index, (label, value) ->
                    if (index > 0) SubjectRowSeparator()
                    SubjectFormRow(label, value = value.grouped())
                }
            }
            isLoading -> Text("Loading stats…", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
            error != null -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(error, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
                KudosButton("Try Again", onClick = onRetry)
            }
            else -> Text("AO3 has no posted-work statistics yet.", color = tokens.secondaryInk, fontSize = 15.sp,
                lineHeight = 20.sp)
        }
    }
}
