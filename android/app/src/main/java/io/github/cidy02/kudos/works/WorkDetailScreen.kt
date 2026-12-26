package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.app.DebugShotEffect
import io.github.cidy02.kudos.ui.components.shouldConfirmDelete
import io.github.cidy02.kudos.ui.components.workDeletionMessage

import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.selection.toggleable
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.app.ReaderLaunchRequest
import io.github.cidy02.kudos.core.model.CoverArtPreference
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.Tag
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.core.model.WorkDownloadAction
import io.github.cidy02.kudos.core.model.WorkDownloadSemantics
import io.github.cidy02.kudos.core.model.readingProgress
import io.github.cidy02.kudos.core.strippingHtml
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.library.ReadingQueueFacts
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.library.SeriesPreservationPrompt
import io.github.cidy02.kudos.library.SeriesPreservationResult
import io.github.cidy02.kudos.library.completionText
import io.github.cidy02.kudos.library.progressText
import io.github.cidy02.kudos.works.detail.WorkDetailBookmarkForm
import io.github.cidy02.kudos.works.detail.WorkDetailSeriesForm
import io.github.cidy02.kudos.works.detail.WorkDetailQueueForm
import io.github.cidy02.kudos.works.detail.WorkDetailSeriesStatus
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3URLResolver
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput
import io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkSaveResult
import io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkState
import io.github.cidy02.kudos.network.ao3.writes.AO3ExistingBookmark
import io.github.cidy02.kudos.network.ao3.writes.existingBookmark
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteActionKind
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteOutcome
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.ui.components.DestructiveConfirmation
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.components.generatedCoverRecipe
import io.github.cidy02.kudos.ui.subject.LoadingHandoff
import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase
import io.github.cidy02.kudos.ui.subject.LocalLoadingHandoffArrival
import io.github.cidy02.kudos.ui.subject.loadingHandoffArrival
import io.github.cidy02.kudos.works.detail.WorkDetailSkeleton
import io.github.cidy02.kudos.ui.components.rememberStoredBool
import io.github.cidy02.kudos.ui.components.rememberKudosHaptics
import io.github.cidy02.kudos.ui.components.workCardZoomDestination
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.works.detail.DownloadedDateEditorDialog
import io.github.cidy02.kudos.works.detail.ResumeCardModel
import io.github.cidy02.kudos.works.detail.WorkDetailCommentsSection
import io.github.cidy02.kudos.works.detail.WorkDetailCoverSection
import io.github.cidy02.kudos.works.detail.WorkDetailFigures
import io.github.cidy02.kudos.works.detail.WorkDetailIdentityHeader
import io.github.cidy02.kudos.works.detail.WorkDetailMyCopySection
import io.github.cidy02.kudos.works.detail.WorkDetailMyCopySheet
import io.github.cidy02.kudos.works.detail.WorkDetailPresentation
import io.github.cidy02.kudos.works.detail.WorkDetailResumeCard
import io.github.cidy02.kudos.works.detail.WorkDetailSeriesSection
import io.github.cidy02.kudos.works.detail.WorkDetailStats
import io.github.cidy02.kudos.works.detail.WorkDetailStatsCard
import io.github.cidy02.kudos.works.detail.WorkDetailSummarySection
import io.github.cidy02.kudos.works.detail.WorkDetailTagSections
import io.github.cidy02.kudos.works.detail.WorkQueueLine
import java.io.File
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun WorkDetailScreen(
    source: WorkDetailSource?,
    workRepository: WorkRepository,
    workImporter: WorkImporter,
    downloadQueue: DownloadQueue,
    writeRepository: AO3WriteRepository,
    readingQueueRepository: ReadingQueueRepository,
    postingPseudStore: io.github.cidy02.kudos.auth.AO3PostingPseudStore? = null,
    metadataRepository: AO3WorkMetadataRepository? = null,
    settingsRepository: SettingsRepository? = null,
    seriesRepository: AO3SeriesRepository = AO3SeriesRepository(),
    onLogin: () -> Unit,
    onOpenComments: (Long) -> Unit,
    onOpenReader: (String) -> Boolean,
    onOpenAuthor: (String) -> Unit = {},
    onOpenSeries: (String) -> Unit = {},
    onDismiss: () -> Unit = {},
    onOpenChapterComments: (Long) -> Unit = onOpenComments,
    onComposeComment: (Long) -> Unit = onOpenComments,
    onFilterLibraryTag: (String) -> Unit = {},
    onOpenLocalWork: (String) -> Unit = {},
    privacyGate: io.github.cidy02.kudos.app.PrivacyGate = io.github.cidy02.kudos.app.PrivacyGate(),
    /** AO3 chapter id of the chapter link that opened this page (iOS `linkedChapterID`). */
    linkedChapterId: Long? = null,
    authState: kotlinx.coroutines.flow.StateFlow<io.github.cidy02.kudos.auth.AO3AuthState>? = null,
    authGeneration: kotlinx.coroutines.flow.StateFlow<Int>? = null,
    /** The signed-in session, for reading a work page that only registered users may see. */
    signedInClient: io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient? = null,
    chapterIndexRepository: io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterIndexRepository? = null
) {
    // Loading from the first frame, so the skeleton handoff starts its clock with the screen
    // (iOS's landing opens loading); a saved work resolves before the show delay and passes through.
    var state by remember(source) { mutableStateOf(WorkDetailUiState(loading = true)) }
    // iOS `LinkedWorkLandingView.pacingWait`: this page's own AO3 read, for "Waiting on AO3…".
    val pacingWait = remember(source) { io.github.cidy02.kudos.network.ao3.AO3PacingWaitToken() }
    var waitingOnAO3 by remember(source) { mutableStateOf(false) }
    val context = LocalContext.current
    val currentAuth = authState?.collectAsState()?.value
    val currentGeneration = authGeneration?.collectAsState()?.value
    val isSignedIn = currentAuth is io.github.cidy02.kudos.auth.AO3AuthState.SignedIn
    // A page opened from an AO3 id alone (a link, or a listing's work after the process was
    // killed): iOS `LinkedWorkLandingView`'s loading, login and error states apply to it.
    val opensById = source is WorkDetailSource.Ao3WorkId || source is WorkDetailSource.RemoteUrl
    var newTagName by remember { mutableStateOf("") }
    var confirmRemove by remember { mutableStateOf(false) }
    var showingMyCopy by remember { mutableStateOf(false) }
    var showingPageDateEditor by remember { mutableStateOf(false) }
    var showingPageAddTag by remember { mutableStateOf(false) }
    var pageNewTagName by remember { mutableStateOf("") }
    var bookmarkDialog by remember { mutableStateOf(false) }
    var bookmarkIsEdit by remember { mutableStateOf(false) }
    var bookmarkNotes by remember { mutableStateOf("") }
    var bookmarkTags by remember { mutableStateOf("") }
    var bookmarkPrivate by remember { mutableStateOf(false) }
    var bookmarkRecommendation by remember { mutableStateOf(false) }
    var kudosGivenWorkId by remember(source) { mutableStateOf<Long?>(null) }
    var advisoryBookmark by remember(source) { mutableStateOf<AO3BookmarkState?>(null) }
    var bookmarkPseudId by remember { mutableStateOf<String?>(null) }
    // The saved bookmark the open composer shows (null: it shows none). A save sends nothing
    // unless AO3 still shows exactly this one (iOS `bookmarkExisting` / `AO3BookmarkChanged`).
    var bookmarkExpected by remember { mutableStateOf<AO3ExistingBookmark?>(null) }
    var queuePickerOpen by remember { mutableStateOf(false) }
    var createQueueDraft by remember { mutableStateOf("") }
    var availableQueues by remember { mutableStateOf<List<ReadingQueue>>(emptyList()) }
    var includeSeriesInQueue by remember { mutableStateOf(false) }
    var checkingSeriesPreview by remember { mutableStateOf(false) }
    var seriesPrompt by remember { mutableStateOf<io.github.cidy02.kudos.library.SeriesPreservationPrompt?>(null) }
    var preservingSeries by remember { mutableStateOf(false) }
    var seriesResult by remember { mutableStateOf<io.github.cidy02.kudos.library.SeriesPreservationResult?>(null) }
    var seriesTask by remember(source) { mutableStateOf<Job?>(null) }
    var showingSeriesPrompt by remember(source) { mutableStateOf(false) }
    var laterSeriesPrompt by remember(source) { mutableStateOf<SeriesPreservationPrompt?>(null) }
    var laterSeriesProgress by remember(source) { mutableStateOf<SeriesPreservationResult?>(null) }
    var laterSeriesRunning by remember(source) { mutableStateOf(false) }
    var laterSeriesNotice by remember(source) { mutableStateOf<String?>(null) }
    var laterSeriesTask by remember(source) { mutableStateOf<Job?>(null) }
    var bookmarkError by remember { mutableStateOf<String?>(null) }
    var workingQueueId by remember(source) { mutableStateOf<String?>(null) }
    var selectedQueueIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var queuePreviewAttempted by remember(source) { mutableStateOf(false) }
    var collectionDialogOpen by remember { mutableStateOf(false) }
    var allCollections by remember { mutableStateOf<List<WorkCollection>>(emptyList()) }
    var collectionMemberIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var newCollectionName by remember { mutableStateOf("") }
    var collectionDialogWorking by remember { mutableStateOf(false) }
    var chapterIndexSheetOpen by remember { mutableStateOf(false) }
    var canRebuild by remember { mutableStateOf(false) }
    var conversionIsStale by remember { mutableStateOf(false) }
    var missingOriginal by remember(state.local?.id, showingMyCopy) { mutableStateOf(false) }
    var rebuildWork by remember { mutableStateOf<SavedWork?>(null) }
    val scope = rememberCoroutineScope()
    // iOS T-582: the favourite star ticks; kudos, subscribe, Mark for Later and bookmark writes
    // buzz success or error (WorkDetailView favoriteToggles, AO3WorkActionsModel write counters).
    val haptics = rememberKudosHaptics()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // iOS `router.open`: AO3 pages in the app's web view, any other address in the browser.
    val linkOpener = io.github.cidy02.kudos.app.LocalAO3LinkOpener.current
    var downloadWatchJob by remember { mutableStateOf<Job?>(null) }
    val settingsState = settingsRepository?.settings?.collectAsState(initial = KudosSettings.Defaults)
    val settings = settingsState?.value ?: KudosSettings.Defaults

    val allLocalWorks by remember(workRepository) { workRepository.observeLibraryWorks() }.collectAsState(initial = emptyList())
    var exportingEpub by remember { mutableStateOf(false) }
    val reveal by privacyGate.state.collectAsState()
    val activity = androidx.activity.compose.LocalActivity.current as? androidx.fragment.app.FragmentActivity
    val seriesWorks = localSeriesWorks(state.local, allLocalWorks, settings.privacy, reveal)
    val downloadFraction = io.github.cidy02.kudos.ui.subject.rememberDownloadFraction(
        state.local?.id, state.ao3WorkId, downloadQueue)

    /**
     * Fills the composer from a work-page read (iOS `prepareBookmark`): the values AO3 shows for
     * the user's bookmark, or blank ones, and the bookmark the save must still find on AO3. The
     * pseud is left to the save, which uses the stored "Posting As" choice or the form's default
     * as iOS does; the composer offers no pseud picker.
     */
    fun showBookmarkComposer(from: AO3BookmarkState?) {
        val existing = from?.existingBookmark
        bookmarkNotes = existing?.notes.orEmpty()
        bookmarkTags = existing?.tags.orEmpty()
        bookmarkPrivate = existing?.isPrivate == true
        bookmarkRecommendation = existing?.isRecommendation == true
        bookmarkPseudId = null
        bookmarkExpected = existing
        bookmarkIsEdit = existing != null
    }

    suspend fun refreshLocal(workId: String, remote: AO3WorkSummary? = state.remote) {
        val local = workRepository.getWork(workId)
        canRebuild = local?.let { workImporter.canRebuildFromOriginal(it) } ?: false
        conversionIsStale = local?.let { workImporter.conversionIsStale(it) } ?: false
        val liveQueues = runCatching {
            readingQueueRepository.listQueues().filter { it.kindRaw != ReadingQueueKind.SAVED_FOR_LATER }
        }.getOrDefault(emptyList())
        val queueLines = liveQueues.mapNotNull { q ->
            val items = readingQueueRepository.listWorks(q.id)
            val idx = items.indexOfFirst { it.membership.workID == workId }
            if (idx >= 0) {
                WorkQueueLine(
                    queueId = q.id,
                    name = q.displayName,
                    position = "#${idx + 1} of ${items.size}"
                )
            } else null
        }.sortedBy { it.name }

        state = state.copy(
            local = local,
            remote = remote,
            userTags = local?.let { workRepository.userTagsForWork(it.id) }.orEmpty(),
            collections = local?.let { workRepository.collectionsForWork(it.id) }.orEmpty(),
            queueMemberships = queueLines,
            inSavedForLater = readingQueueRepository.isInSavedForLater(workId),
            loading = false,
            error = null
        )
    }

    suspend fun applyRemoval(work: SavedWork, updated: SavedWork?, notice: String? = null) {
        val remote = state.remote ?: WorkDetailPresentation.summaryFromLocal(work)
        when (WorkDetailPresentation.postRemovalAction(updated == null || updated.isDeleted, remote != null)) {
            WorkDetailPresentation.PostRemovalAction.KeepLocal -> {
                refreshLocal(work.id, state.remote)
                state = state.copy(ao3Message = notice)
            }
            WorkDetailPresentation.PostRemovalAction.ShowRemote -> {
                state = WorkDetailUiState(remote = remote, ao3Message = notice)
            }
            WorkDetailPresentation.PostRemovalAction.Dismiss -> {
                showingMyCopy = false
                onDismiss()
            }
        }
    }

    suspend fun removeFromLater(work: SavedWork) {
        readingQueueRepository.removeFromSavedForLater(work.id)
        applyRemoval(work, workRepository.getWork(work.id), "Removed from Saved for Later.")
    }

    suspend fun hydrateFromAo3WorkId(workId: Long) {
        val canonical = AO3URLResolver.canonicalWorkUrl(workId)
        val existing = WorkIdentityIndex.findExisting(
            candidateSourceUrl = canonical,
            loadWorks = workRepository::listWorksForIdentity
        )
        if (existing != null) {
            refreshLocal(existing.id, remote = null)
            return
        }

        val repo = metadataRepository
        if (repo == null) {
            state = WorkDetailUiState(
                loading = false,
                error = "Couldn't open AO3 work #$workId. Open it from Search, Browse, or Library " +
                    "instead, or open it on AO3 from a listing that includes full blurb metadata."
            )
            return
        }

        // iOS `LinkedWorkLandingView.canFetchRemote`: a saved session still being restored is
        // waited for, so a restricted work is read in it rather than refused as signed out.
        authState?.first { LinkedWorkLanding.canFetchRemote(it) }
        val signedIn = authState?.value is io.github.cidy02.kudos.auth.AO3AuthState.SignedIn
        val fetched = pacingWait.scoped { repo.fetchSignedIn(workId, signedInClient?.takeIf { signedIn }) }
        when (val result = fetched) {
            is AO3Result.Success -> {
                val remote = result.value.toRemoteSummary(workId)
                // The page's own heading, byline and summary are read now. This said "Title and
                // summary need a full work page parse." to the reader, under "AO3 Work 11".
                state = WorkDetailUiState(remote = remote, loading = false)
            }
            is AO3Result.Failure -> {
                // iOS: "Log In to AO3" when AO3 wants a session, otherwise the error with Retry.
                state = WorkDetailUiState(
                    loading = false,
                    opensById = true,
                    landing = LinkedWorkLanding.stateFor(result.error, signedIn, result.error.displayMessage())
                )
            }
        }
    }

    /** The AO3 id this page was opened with, when it was opened from an id alone. */
    val sourceAo3Id: Long? = when (source) {
        is WorkDetailSource.Ao3WorkId -> source.workId
        is WorkDetailSource.RemoteUrl -> WorkTags.ao3WorkIdFromUrl(source.url)
        else -> null
    }

    /** iOS landing `load()` again (Retry, or a sign-in that may now see the work). */
    fun reloadLanding() {
        val workId = sourceAo3Id ?: return
        scope.launch {
            state = WorkDetailUiState(loading = true, opensById = true)
            hydrateFromAo3WorkId(workId)
        }
    }

    LaunchedEffect(source) {
        state = WorkDetailUiState(loading = true, opensById = opensById)
        when (source) {
            is WorkDetailSource.LocalWork -> refreshLocal(source.workId, remote = null)
            is WorkDetailSource.RemoteSummary -> {
                val existing = workRepository.findBySourceUrl(source.summary.workUrl)
                if (existing != null) {
                    refreshLocal(existing.id, remote = source.summary)
                } else {
                    state = WorkDetailUiState(remote = source.summary, loading = false)
                }
            }
            is WorkDetailSource.Ao3WorkId -> hydrateFromAo3WorkId(source.workId)
            is WorkDetailSource.RemoteUrl -> {
                val workId = WorkTags.ao3WorkIdFromUrl(source.url)
                if (workId != null) {
                    hydrateFromAo3WorkId(workId)
                } else {
                    state = WorkDetailUiState(
                        loading = false,
                        error = "This AO3 link isn't a work URL Kudos can open yet. " +
                            "Try opening the work from Search, Browse, or Library."
                    )
                }
            }
            null -> state = WorkDetailUiState(
                loading = false,
                error = "Open a work from Search or Library."
            )
        }
    }

    // iOS: `onChange(of: auth.sessionGeneration) { if needsLogin && auth.isLoggedIn { load() } }`.
    LaunchedEffect(currentGeneration, isSignedIn) {
        if (isSignedIn && state.landing == LinkedWorkLanding.State.NeedsLogin) reloadLanding()
    }

    DebugShotEffect("work-detail", ready = !state.loading && state.local != null) { name ->
        when (name) {
            "downloaddate" -> showingMyCopy = true
            "addtocollection" -> collectionDialogOpen = true
            "addtoqueue" -> {
                readingQueueRepository.ensureSavedForLaterQueue()
                availableQueues = readingQueueRepository.listQueues()
                selectedQueueIds = availableQueues.filter { queue ->
                    readingQueueRepository.listWorks(queue.id).any { it.work?.id == state.local?.id }
                }.map { it.id }.toSet()
                queuePickerOpen = true
            }
            "seriespreserve" -> {
                val page = (seriesRepository.seriesPage(state.seriesUrl) as? AO3Result.Success)?.value
                laterSeriesPrompt = SeriesPreservationPrompt(page, settings.app.autoPreserveSeriesWorkThreshold, page == null)
                showingSeriesPrompt = true
            }
            "bookmarkform" -> {
                showBookmarkComposer(advisoryBookmark)
                bookmarkDialog = true
            }
            else -> Unit
        }
    }

    // Prefetch live Subscribe/Unsubscribe and Bookmark states so the actions match AO3.
    LaunchedEffect(state.ao3WorkId, state.loading) {
        val workId = state.ao3WorkId
        if (state.loading || workId == null) return@LaunchedEffect
        // AO3WriteActions.swift:342–351; AO3WorkActionsModel.swift:41–65.
        // A refused/failed advisory attempt is not retried by recomposition or by opening the sheet.
        when (val result = writeRepository.fetchWorkActionStates(workId)) {
            is AO3Result.Success -> if (state.ao3WorkId == workId) {
                state = state.copy(isSubscribed = result.value.first.isSubscribed)
                advisoryBookmark = result.value.second
                bookmarkIsEdit = result.value.second.exists
            }
            is AO3Result.Failure -> Unit
        }
    }

    fun runWorkAction(block: suspend () -> Unit) {
        scope.launch {
            state = state.copy(working = true, error = null, ao3Message = null)
            // A write whose session moved ends by cancelling itself; the screen must not stay busy.
            try {
                block()
            } finally {
                state = state.copy(working = false)
            }
        }
    }

    fun download() {
        val remote = state.remote
        val local = state.local
        val ao3Id = remote?.id
            ?: local?.let { WorkTags.ao3WorkIdFromUrl(it.sourceUrl) }
            ?: state.ao3WorkId
        if (ao3Id == null) {
            state = state.copy(error = "No work selected.")
            return
        }

        val force = local?.hasEpub == true
        if (remote != null) {
            downloadQueue.enqueue(remote, force = force)
        } else if (local != null) {
            downloadQueue.enqueueLocal(
                ao3WorkId = ao3Id,
                title = local.title,
                sourceUrl = local.sourceUrl,
                force = force
            )
        } else {
            state = state.copy(error = "No work selected.")
            return
        }

        state = state.copy(
            error = null,
            ao3Message = if (force) "Queued redownload." else "Queued for download."
        )

        downloadWatchJob?.cancel()
        downloadWatchJob = scope.launch {
            val terminal = downloadQueue.items
                .mapNotNull { list -> list.firstOrNull { it.ao3WorkId == ao3Id } }
                .first {
                    it.status == DownloadQueueStatus.Done ||
                        it.status == DownloadQueueStatus.Skipped ||
                        it.status == DownloadQueueStatus.Failed
                }
            when (terminal.status) {
                DownloadQueueStatus.Done,
                DownloadQueueStatus.Skipped -> {
                    val sourceUrl = remote?.workUrl ?: local?.sourceUrl
                    val refreshed = if (sourceUrl != null) {
                        WorkIdentityIndex.findExisting(
                            candidateSourceUrl = sourceUrl,
                            loadWorks = workRepository::listWorksForIdentity
                        )
                    } else null
                    if (refreshed != null) {
                        refreshLocal(refreshed.id, remote)
                    } else if (terminal.status == DownloadQueueStatus.Skipped) {
                        state = state.copy(ao3Message = "Already downloaded.")
                    }
                }
                DownloadQueueStatus.Failed -> {
                    state = state.copy(
                        ao3Message = null,
                        error = "Download failed for \"${terminal.title}\"."
                    )
                }
                DownloadQueueStatus.Queued,
                DownloadQueueStatus.Downloading -> Unit
            }
        }
    }

    fun downloadSeries() {
        val seriesUrl = state.seriesUrl
        if (seriesUrl.isBlank()) {
            state = state.copy(error = "No series URL for this work.")
            return
        }
        scope.launch {
            state = state.copy(queuingSeries = true, error = null, ao3Message = null)
            when (val result = downloadQueue.enqueueSeries(seriesUrl)) {
                is AO3Result.Failure -> {
                    state = state.copy(
                        queuingSeries = false,
                        error = "Couldn't load the series from AO3: ${result.error.displayMessage()}"
                    )
                }
                is AO3Result.Success -> {
                    val count = result.value
                    state = state.copy(
                        queuingSeries = false,
                        ao3Message = if (count == 0) {
                            "No works found on that series page."
                        } else {
                            "Queued $count series work${if (count == 1) "" else "s"} for download."
                        }
                    )
                }
            }
        }
    }

    fun ensureLocalThen(queueOnly: Boolean = false, action: suspend (SavedWork) -> Unit) {
        val local = state.local
        if (local != null) {
            runWorkAction {
                val resolved = workRepository.resolveLocalWork(local.id) ?: return@runWorkAction
                if (queueOnly && !resolved.isQueuedForLater) {
                    val updated = resolved.copy(isQueuedForLater = true, lastModifiedAt = Instant.now())
                    action(workRepository.upsert(updated))
                } else {
                    action(resolved)
                }
            }
            return
        }
        val remote = state.remote ?: return
        runWorkAction {
            when (
                val result = workImporter.saveMetadataOnly(
                    remote,
                    markSaved = !queueOnly,
                    isQueuedForLater = queueOnly,
                    enrichMetadata = !queueOnly
                )
            ) {
                is WorkImportResult.Failure -> state = state.copy(error = result.error.displayMessage())
                is WorkImportResult.Success -> action(result.work)
            }
        }
    }

    fun preserveEpubForQueue(work: SavedWork) {
        if (work.hasEpub) return
        val ao3Id = WorkTags.ao3WorkIdFromUrl(work.sourceUrl) ?: return
        downloadQueue.enqueueLocal(
            ao3WorkId = ao3Id,
            title = work.title,
            sourceUrl = work.sourceUrl,
            force = false
        )
    }

    /**
     * The reader's session for this page's own preservation check (PRES-1 fix round 1): the
     * work page is read signed in, so a restricted work wrongly flagged can heal, as iOS's
     * signed-in reads do. Read at the tap, not at composition. Null when signed out.
     */
    fun preservationSession(): io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient? =
        signedInClient?.takeIf { authState?.value is io.github.cidy02.kudos.auth.AO3AuthState.SignedIn }

    // ReadingQueueService.swift:405–420; ReadingQueues.swift:653–664,683–700.
    // Await the anchor too: a queued background EPUB must not race the series batch.
    suspend fun addToQueue(work: SavedWork, queue: ReadingQueue) {
        workingQueueId = queue.id
        try {
            readingQueueRepository.addWork(
                queue.id, work.id, enqueueMissingEpub = false,
                origin = io.github.cidy02.kudos.library.QueueMembershipOrigin.manual
            )
            selectedQueueIds = selectedQueueIds + queue.id
            // T-684: a flagged work is tried too (iOS `addAndPreserve`): its download's 404 asks the
            // work page, which clears a flag set by a download 404 alone.
            if (queue.keepsWorksOffline != false) {
                workImporter.preserveQueuedWork(workRepository.getWork(work.id) ?: work,
                    allowDownload = state.remote?.isRestricted != true, signedIn = preservationSession())
            }
            refreshLocal(work.id, state.remote)
        } finally {
            workingQueueId = null
        }
    }

    // WorkDetailView.swift:980–1014. One owned, cancellable sequential batch.
    fun startLaterSeries(prompt: SeriesPreservationPrompt) {
        if (laterSeriesTask != null) return
        showingSeriesPrompt = false
        laterSeriesRunning = true
        laterSeriesProgress = null
        laterSeriesNotice = "Preserving series…"
        laterSeriesTask = scope.launch {
            val progress: (SeriesPreservationResult) -> Unit = {
                laterSeriesProgress = it
                laterSeriesNotice = it.progressText()
            }
            val result = if (prompt.canUsePreviewForPreservation) {
                readingQueueRepository.preserveSeries(prompt.preview!!.works, null, workImporter, progress = progress)
            } else {
                readingQueueRepository.preserveSeries(state.seriesUrl, null, seriesRepository, workImporter, progress = progress)
            }
            laterSeriesRunning = false
            laterSeriesTask = null
            laterSeriesProgress = null
            laterSeriesNotice = result.completionText()
        }
    }

    // WorkDetailView.swift:836–872,926–972. Check only after saving the anchor; never crawl ahead.
    suspend fun saveForLater(work: SavedWork) {
        readingQueueRepository.addToSavedForLater(work.id, enqueueMissingEpub = false)
        // T-684: as iOS `addToSavedForLater`, a flagged work is tried too (see addToQueue).
        workImporter.preserveQueuedWork(workRepository.getWork(work.id) ?: work,
            allowDownload = state.remote?.isRestricted != true, signedIn = preservationSession())
        refreshLocal(work.id, state.remote)
        state = state.copy(ao3Message = "Saved for Later.")
        if (state.seriesUrl.isBlank()) return
        state = state.copy(ao3Message = null)
        showingMyCopy = false
        laterSeriesNotice = "Checking series size…"
        val preview = try {
            when (val result = seriesRepository.seriesPage(state.seriesUrl)) {
                is AO3Result.Success -> result.value
                is AO3Result.Failure -> null
            }
        } catch (error: kotlinx.coroutines.CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }
        val prompt = SeriesPreservationPrompt(preview, settings.app.autoPreserveSeriesWorkThreshold, preview == null)
        laterSeriesPrompt = prompt
        if (prompt.shouldAutoPreserve(settings.app.autoPreserveSmallSeriesOnSaveForLater)) startLaterSeries(prompt)
        else {
            laterSeriesNotice = "Saved for Later."
            showingSeriesPrompt = true
        }
    }

    fun handleWriteResult(result: AO3Result<AO3WriteOutcome>) {
        // AO3WorkActionsModel: `.sensoryFeedback(.success, trigger: writeSuccesses)` and `.error`.
        if (result is AO3Result.Success) haptics.success() else haptics.error()
        state = when (result) {
            is AO3Result.Success -> {
                val subscribedAfter = when (result.value.kind) {
                    AO3WriteActionKind.Subscribe -> true
                    AO3WriteActionKind.Unsubscribe -> false
                    else -> state.isSubscribed
                }
                // iOS downloadIfSubscribedWithoutEPUB: only a work already in the Library, and
                // only with the setting on; preserveEpubForQueue skips one that has its file.
                if (result.value.kind == AO3WriteActionKind.Subscribe && settings.app.downloadOnSubscribe) {
                    state.local?.let(::preserveEpubForQueue)
                }
                state.copy(
                    ao3Message = result.value.message,
                    isSubscribed = subscribedAfter
                )
            }
            is AO3Result.Failure -> state.copy(error = result.error.displayMessage())
        }
    }

    fun runAo3Write(action: suspend (Long, Int?) -> AO3Result<AO3WriteOutcome>) {
        val workId = state.ao3WorkId ?: run {
            state = state.copy(error = "This action needs a canonical AO3 work URL.")
            return
        }
        // iOS `AO3WorkActionsModel.run`: the session at the tap; an answer that arrives in
        // another session is not shown.
        val generation = writeRepository.sessionGeneration()
        runWorkAction {
            val result = action(workId, generation)
            if (writeRepository.sessionGeneration() == generation) handleWriteResult(result)
        }
    }

    fun toggleSaved() {
        val local = state.local
        if (local != null) {
            runWorkAction {
                if (local.isDeleted) {
                    workRepository.restoreFromRecentlyDeleted(local.id)
                }
                val active = workRepository.getWork(local.id) ?: local
                when (
                    WorkDownloadSemantics.action(
                        active.hasEpub,
                        active.isDownloaded,
                        active.hasAo3WorkId,
                        active.keptOfflineBy
                    )
                ) {
                    WorkDownloadAction.RemoveDownload -> {
                        workRepository.setSaved(active.id, false)?.let {
                            refreshLocal(it.id, state.remote)
                        }
                    }
                    WorkDownloadAction.Download -> {
                        val kept = workRepository.setSaved(active.id, true) ?: active
                        if (kept.hasEpub) downloadQueue.showInstantDownload(kept.id)
                        refreshLocal(kept.id, state.remote)
                        if (!kept.hasEpub) download()
                    }
                    is WorkDownloadAction.KeptBy, null -> Unit
                }
            }
            return
        }
        download()
    }

    val localDeleteWorks = listOfNotNull(state.local)
    DestructiveConfirmation(
        show = confirmRemove,
        title = "Remove from Library",
        text = workDeletionMessage(
            localDeleteWorks,
            fileStore = workRepository.fileStore,
            visibility = { io.github.cidy02.kudos.library.LibraryPrivacy.visibility(it, settings.privacy, reveal) }
        ),
        confirmText = "Remove",
        confirmBeforeDelete = shouldConfirmDelete(
            localDeleteWorks,
            settings.app.confirmBeforeDelete,
            workRepository.fileStore
        ),
        onConfirm = {
            val work = state.local ?: return@DestructiveConfirmation
            confirmRemove = false
            runWorkAction {
                applyRemoval(work, workRepository.softDelete(work.id))
            }
        },
        onDismissRequest = { confirmRemove = false }
    )

    // ReadingQueues.swift:605–617. One bounded attempt per sheet, including failures.
    LaunchedEffect(includeSeriesInQueue, queuePickerOpen) {
        if (queuePickerOpen && includeSeriesInQueue && !queuePreviewAttempted && state.seriesUrl.isNotBlank()) {
            queuePreviewAttempted = true
            checkingSeriesPreview = true
            try {
                val page = when (val result = seriesRepository.seriesPage(state.seriesUrl)) {
                    is AO3Result.Success -> result.value
                    is AO3Result.Failure -> null
                }
                // Swift's queue preview intentionally uses 5; only the Later sheet auto-preserves.
                seriesPrompt = SeriesPreservationPrompt(page, threshold = 5, previewFailed = page == null)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (_: Exception) {
                seriesPrompt = SeriesPreservationPrompt(null, threshold = 5, previewFailed = true)
            } finally {
                checkingSeriesPreview = false
            }
        }
    }

    LaunchedEffect(collectionDialogOpen) {
        if (!collectionDialogOpen) return@LaunchedEffect
        newCollectionName = ""
        collectionDialogWorking = false
        try {
            allCollections = workRepository.allCollections().sortedBy { it.name.lowercase() }
            val localId = state.local?.id
            collectionMemberIds = if (localId != null) {
                workRepository.collectionsForWork(localId).map { it.id }.toSet()
            } else {
                state.collections.map { it.id }.toSet()
            }
        } catch (_: Exception) {
            allCollections = emptyList()
            collectionMemberIds = state.collections.map { it.id }.toSet()
        }
    }

    if (collectionDialogOpen) {
        AlertDialog(
            onDismissRequest = {
                if (!collectionDialogWorking) {
                    collectionDialogOpen = false
                    val localId = state.local?.id
                    if (localId != null) {
                        scope.launch {
                            state = state.copy(
                                collections = workRepository.collectionsForWork(localId)
                            )
                        }
                    }
                }
            },
            title = { Text("Add to Collection") },
            text = {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 420.dp)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        OutlinedTextField(
                            value = newCollectionName,
                            onValueChange = { newCollectionName = it },
                            label = { Text("New collection") },
                            singleLine = true,
                            enabled = !collectionDialogWorking && !state.working,
                            modifier = Modifier.weight(1f)
                        )
                        TextButton(
                            enabled = newCollectionName.trim().isNotEmpty() &&
                                !collectionDialogWorking &&
                                !state.working,
                            onClick = {
                                val name = newCollectionName.trim()
                                if (name.isEmpty()) return@TextButton
                                ensureLocalThen { work ->
                                    collectionDialogWorking = true
                                    try {
                                        val collections = workRepository.addToCollection(work.id, name)
                                        newCollectionName = ""
                                        collectionMemberIds = collections.map { it.id }.toSet()
                                        allCollections = workRepository.allCollections().sortedBy { it.name.lowercase() }
                                        state = state.copy(
                                            local = workRepository.getWork(work.id),
                                            collections = collections,
                                            ao3Message = "Added to collection."
                                        )
                                    } finally {
                                        collectionDialogWorking = false
                                    }
                                }
                            }
                        ) {
                            Text("Add")
                        }
                    }

                    if (allCollections.isEmpty()) {
                        Text(
                            text = "No collections yet. Create one above to start grouping works.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    } else {
                        Text(
                            text = "Collections",
                            style = MaterialTheme.typography.labelLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        allCollections.forEach { collection ->
                            val isMember = collection.id in collectionMemberIds
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable(enabled = !collectionDialogWorking && !state.working) {
                                        ensureLocalThen { work ->
                                            collectionDialogWorking = true
                                            try {
                                                val collections = if (isMember) {
                                                    workRepository.removeFromCollection(work.id, collection.id)
                                                } else {
                                                    workRepository.addWorkToCollection(work.id, collection.id)
                                                }
                                                collectionMemberIds = collections.map { it.id }.toSet()
                                                allCollections = workRepository.allCollections().sortedBy { it.name.lowercase() }
                                                state = state.copy(
                                                    local = workRepository.getWork(work.id),
                                                    collections = collections
                                                )
                                            } finally {
                                                collectionDialogWorking = false
                                            }
                                        }
                                    }
                                    .padding(vertical = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                val accent = io.github.cidy02.kudos.ui.subject.LocalKudosTokens.current.accent
                                Checkbox(
                                    checked = isMember,
                                    onCheckedChange = null,
                                    enabled = !collectionDialogWorking && !state.working,
                                    colors = androidx.compose.material3.CheckboxDefaults.colors(
                                        checkedColor = accent,
                                        checkmarkColor = io.github.cidy02.kudos.ui.subject.SubjectPalette.label(accent)
                                    )
                                )
                                Text(
                                    text = collection.name,
                                    style = MaterialTheme.typography.bodyLarge,
                                    modifier = Modifier.weight(1f)
                                )
                                Text(
                                    text = when (val count = collection.workIds.size) {
                                        0 -> "0"
                                        else -> count.toString()
                                    },
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    enabled = !collectionDialogWorking,
                    onClick = {
                        collectionDialogOpen = false
                        val localId = state.local?.id
                        if (localId != null) {
                            scope.launch {
                                state = state.copy(
                                    collections = workRepository.collectionsForWork(localId)
                                )
                            }
                        }
                    }
                ) {
                    Text("Done")
                }
            }
        )
    }

    @OptIn(ExperimentalMaterial3Api::class)
    if (chapterIndexSheetOpen) {
        ModalBottomSheet(
            onDismissRequest = { chapterIndexSheetOpen = false }
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(24.dp)
                    .navigationBarsPadding(),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                Text("Chapter Index", style = MaterialTheme.typography.titleLarge)
                if (state.ao3WorkId != null) {
                    val tokens = LocalKudosTokens.current
                    val navigateUrl = "https://archiveofourown.org/works/${state.ao3WorkId}/navigate"
                    Button(
                        onClick = {
                            chapterIndexSheetOpen = false
                            linkOpener.open(navigateUrl)
                        },
                        modifier = Modifier.fillMaxWidth(),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = tokens.accent,
                            contentColor = SubjectPalette.label(tokens.accent)
                        )
                    ) {
                        Text("Open Chapter Index on AO3")
                    }
                } else {
                    Text("Chapter Index is not available for local-only works.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Spacer(modifier = Modifier.height(32.dp))
            }
        }
    }

    if (bookmarkDialog) {
        WorkDetailBookmarkForm(
            input = AO3BookmarkInput(bookmarkNotes, bookmarkTags, bookmarkPrivate, bookmarkRecommendation, bookmarkPseudId),
            isEdit = bookmarkIsEdit, working = state.working, error = bookmarkError,
            onChange = {
                bookmarkNotes = it.notes; bookmarkTags = it.tags
                bookmarkPrivate = it.isPrivate; bookmarkRecommendation = it.isRecommendation
            },
            onSave = {
                val workId = state.ao3WorkId
                if (workId != null && !state.working) {
                    val input = AO3BookmarkInput(bookmarkNotes, bookmarkTags, bookmarkPrivate, bookmarkRecommendation, bookmarkPseudId)
                    val expected = bookmarkExpected
                    // iOS `submitBookmark`: the session at the tap; a save that finishes in
                    // another session changes nothing here.
                    val generation = writeRepository.sessionGeneration()
                    scope.launch {
                        state = state.copy(working = true)
                        bookmarkError = null
                        try {
                            // AO3WorkActionsModel.swift `submitBookmark`: refusal keeps the draft and sheet.
                            val result = writeRepository.saveBookmark(workId, input, expected, postingPseudStore, generation)
                            if (writeRepository.sessionGeneration() != generation) return@launch
                            when (result) {
                                is AO3BookmarkSaveResult.Failed -> {
                                    bookmarkError =
                                        if (result.error == AO3Error.AuthenticationRequired) {
                                            "Your AO3 session expired. Log in again to continue."
                                        } else result.error.displayMessage()
                                    haptics.error() // AO3WorkActionsModel.submitBookmark: writeFailures += 1
                                }
                                is AO3BookmarkSaveResult.Changed -> {
                                    // Nothing was sent. Show what AO3 has now, for review.
                                    advisoryBookmark = result.current
                                    showBookmarkComposer(result.current)
                                    bookmarkError = "The bookmark changed on AO3. Review the current values before saving."
                                }
                                is AO3BookmarkSaveResult.Saved -> {
                                    bookmarkDialog = false
                                    bookmarkIsEdit = true
                                    handleWriteResult(AO3Result.Success(result.outcome))
                                    when (val refreshed = writeRepository.fetchWorkActionStates(workId)) {
                                        is AO3Result.Success -> if (writeRepository.sessionGeneration() == generation) {
                                            advisoryBookmark = refreshed.value.second
                                            state = state.copy(isSubscribed = refreshed.value.first.isSubscribed)
                                        }
                                        is AO3Result.Failure -> Unit
                                    }
                                }
                            }
                        } finally {
                            state = state.copy(working = false)
                        }
                    }
                }
            },
            onClose = { bookmarkDialog = false }
        )
        return
    }
    if (showingSeriesPrompt) {
        laterSeriesPrompt?.let { prompt ->
            WorkDetailSeriesForm(prompt.copy(threshold = settings.app.autoPreserveSeriesWorkThreshold),
                settings.app.autoPreserveSmallSeriesOnSaveForLater,
                onAutoPreserveChange = { enabled -> scope.launch { settingsRepository?.updateAutoPreserveSmallSeries(enabled) } },
                onOnlyThisWork = { showingSeriesPrompt = false }, onPreserve = { startLaterSeries(prompt) })
        }
        return
    }
    if (queuePickerOpen) {
        WorkDetailQueueForm(availableQueues, selectedQueueIds, createQueueDraft, state.working,
            state.seriesUrl.isNotBlank(), includeSeriesInQueue, checkingSeriesPreview, seriesPrompt,
            preservingSeries, seriesResult,
            onName = { createQueueDraft = it },
            onCreate = {
                val name = createQueueDraft.trim()
                if (name.isNotEmpty()) ensureLocalThen(queueOnly = true) { work ->
                    val queue = readingQueueRepository.createQueue(name)
                    availableQueues = readingQueueRepository.listQueues()
                    createQueueDraft = ""
                    addToQueue(work, queue)
                }
            },
            onAdd = { queue ->
                ensureLocalThen(queueOnly = true) { work ->
                    if (queue.id in selectedQueueIds) {
                        readingQueueRepository.removeWork(queue.id, work.id)
                        selectedQueueIds = selectedQueueIds - queue.id
                        refreshLocal(work.id, state.remote)
                    } else addToQueue(work, queue)
                }
            },
            onIncludeSeries = { includeSeriesInQueue = it },
            onPreserve = {
                val queues = availableQueues.filter { it.id in selectedQueueIds }
                if (seriesTask == null && !preservingSeries && !state.working && queues.isNotEmpty()) {
                    preservingSeries = true
                    seriesResult = null
                    seriesTask = scope.launch {
                        val progress: (SeriesPreservationResult) -> Unit = { seriesResult = it }
                        val prompt = seriesPrompt
                        val result = if (prompt?.canUsePreviewForPreservation == true) {
                            readingQueueRepository.preserveSeries(prompt.preview!!.works, queues, workImporter, progress = progress)
                        } else {
                            readingQueueRepository.preserveSeries(state.seriesUrl, queues, seriesRepository, workImporter, progress = progress)
                        }
                        seriesResult = result
                        preservingSeries = false
                        seriesTask = null
                    }
                }
            },
            onCancel = {
                // ReadingQueues.swift:647–650 hides Cancel immediately; saved work stays.
                seriesTask?.cancel()
                preservingSeries = false
            },
            onClose = { queuePickerOpen = false },
            workingQueueId = workingQueueId
        )
        return
    }

    LaunchedEffect(showingMyCopy, state.local?.id, state.local?.hasEpub, canRebuild) {
        if (showingMyCopy) {
            missingOriginal = state.local?.let { !canRebuild && workImporter.shouldShowMissingOriginal(it) } ?: false
        }
    }
    if (showingMyCopy) {
        val tokens = LocalKudosTokens.current
        val workHue = remember(state.fandoms, state.title) {
            HomeFacts.workHue(state.fandoms, state.title)
        }
        val palette = remember(workHue, tokens.theme) {
            SubjectPalette.fromHue(workHue, tokens.theme)
        }

        WorkDetailMyCopySheet(
            work = state.local,
            remote = state.remote,
            onFilterTag = { showingMyCopy = false; onFilterLibraryTag(it) },
            onRetryPreservation = {
                val work = state.local
                if (work != null && !state.working) runWorkAction {
                    // As Add to Queue and Save for Later: no known refusal for a restricted work,
                    // and the row as it is now, not this sheet's snapshot, whose flag a series
                    // run may have cleared since (PRES-1 fix round 1).
                    val current = workRepository.getWork(work.id) ?: work
                    when (val result = workImporter.preserveQueuedWork(current,
                        allowDownload = state.remote?.isRestricted != true, signedIn = preservationSession())) {
                        is WorkImportResult.Success -> refreshLocal(result.work.id, state.remote)
                        is WorkImportResult.Failure -> {
                            refreshLocal(work.id, state.remote)
                            // iOS `retryPreservation` (T-684): why no file came, naming no work.
                            state = state.copy(error = PreservationOutcome.failureMessage(result.preservation))
                        }
                    }
                }
            },
            userTags = state.userTags,
            collections = state.collections,
            queueMemberships = state.queueMemberships,
            inSavedForLater = state.inSavedForLater,
            isWorking = state.working || state.queuingSeries,
            canRebuildFromOriginal = canRebuild,
            conversionIsStale = conversionIsStale,
            missingOriginal = missingOriginal,
            palette = palette,
            newTagName = newTagName,
            onNewTagName = { newTagName = it },
            onAddTag = {
                ensureLocalThen { work ->
                    if (newTagName.isNotBlank()) {
                        val tags = workRepository.addUserTag(work.id, newTagName)
                        newTagName = ""
                        state = state.copy(local = workRepository.getWork(work.id), userTags = tags)
                    }
                }
            },
            onRemoveTag = { tag ->
                val work = state.local ?: return@WorkDetailMyCopySheet
                runWorkAction {
                    val tags = workRepository.removeUserTag(work.id, tag.id)
                    state = state.copy(userTags = tags)
                }
            },
            onSuggestTag = { suggestion ->
                ensureLocalThen { work ->
                    val tags = workRepository.addUserTag(work.id, suggestion)
                    state = state.copy(local = workRepository.getWork(work.id), userTags = tags)
                }
            },
            onToggleSaved = ::toggleSaved,
            onToggleSavedForLater = {
                ensureLocalThen(queueOnly = true) { work ->
                    if (state.inSavedForLater) {
                        removeFromLater(work)
                    } else {
                        saveForLater(work)
                    }
                }
            },
            onToggleFinished = {
                ensureLocalThen { work ->
                    val updated = workRepository.toggleFinished(work.id)
                    if (updated != null) refreshLocal(updated.id, state.remote)
                }
            },
            onAddToQueue = {
                showingMyCopy = false
                queuePickerOpen = true
                queuePreviewAttempted = false
                includeSeriesInQueue = false
                seriesPrompt = null
                seriesResult = null
                scope.launch {
                    readingQueueRepository.ensureSavedForLaterQueue()
                    availableQueues = readingQueueRepository.listQueues()
                    selectedQueueIds = availableQueues.filter { queue ->
                        readingQueueRepository.listWorks(queue.id).any { it.work?.id == state.local?.id }
                    }.map { it.id }.toSet()
                }
            },
            onAddToCollection = { collectionDialogOpen = true },
            onSetDownloadedAt = { downloadedAt ->
                val work = state.local ?: return@WorkDetailMyCopySheet
                runWorkAction {
                    val updated = workRepository.updateDownloadedAt(work.id, downloadedAt)
                    if (updated != null) refreshLocal(updated.id, state.remote)
                }
            },
            onRebuildFromOriginal = { rebuildWork = state.local },
            onDismiss = { showingMyCopy = false }
        )
    }

    rebuildWork?.let { work ->
        RebuildOriginalDialog(
            work = work,
            importer = workImporter,
            onRebuilt = { rebuilt -> scope.launch { refreshLocal(rebuilt.id, state.remote) } },
            onDismiss = { rebuildWork = null }
        )
    }

    if (showingPageDateEditor) {
        val localWork = state.local
        if (localWork != null) {
            val tokens = LocalKudosTokens.current
            val workHue = remember(state.fandoms, state.title) {
                HomeFacts.workHue(state.fandoms, state.title)
            }
            val pagePalette = remember(workHue, tokens.theme) {
                SubjectPalette.fromHue(workHue, tokens.theme)
            }
            DownloadedDateEditorDialog(
                initialDate = localWork.downloadedAt ?: localWork.dateAdded,
                palette = pagePalette,
                onDismiss = { showingPageDateEditor = false },
                onSave = { downloadedAt ->
                    showingPageDateEditor = false
                    runWorkAction {
                        val updated = workRepository.updateDownloadedAt(localWork.id, downloadedAt)
                        if (updated != null) refreshLocal(updated.id, state.remote)
                    }
                }
            )
        }
    }

    if (showingPageAddTag) {
        AlertDialog(
            onDismissRequest = {
                showingPageAddTag = false
                pageNewTagName = ""
            },
            title = { Text("Add a tag") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Tags are private to this device.")
                    OutlinedTextField(
                        value = pageNewTagName,
                        onValueChange = { pageNewTagName = it },
                        label = { Text("Tag name") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                TextButton(
                    enabled = pageNewTagName.isNotBlank() && !state.working,
                    onClick = {
                        val trimmed = pageNewTagName.trim()
                        showingPageAddTag = false
                        pageNewTagName = ""
                        ensureLocalThen { work ->
                            val tags = workRepository.addUserTag(work.id, trimmed)
                            state = state.copy(local = workRepository.getWork(work.id), userTags = tags)
                        }
                    }
                ) {
                    Text("Add")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        showingPageAddTag = false
                        pageNewTagName = ""
                    }
                ) {
                    Text("Cancel")
                }
            }
        )
    }

    /**
     * iOS `openLinkedChapter(in:openingContents:)`: the linked chapter's story position, read
     * from the work's `/navigate` index (in the session when signed in), and checked against
     * the downloaded copy. Null when there is no link or no index to read; [LinkedChapterStop]
     * when the read failed, the session changed, or the copy lacks the chapter.
     */
    suspend fun linkedStoryChapter(work: SavedWork): Int? {
        val chapterId = linkedChapterId ?: return null
        val repository = chapterIndexRepository ?: return null
        val workId = WorkIdentityIndex.ao3WorkId(work) ?: state.ao3WorkId ?: return null
        val generation = authGeneration?.value
        val chapters = when (val result = repository.chapters(workId)) {
            is AO3Result.Success -> result.value
            is AO3Result.Failure -> throw LinkedChapterStop(result.error.displayMessage())
        }
        // iOS: a sign-in or sign-out during the read ends it quietly.
        if (authGeneration?.value != generation) throw LinkedChapterStop()
        val position = LinkedChapterTarget.storyChapter(chapterId, chapters)
        val storyChapterCount = if (position == null) null else withContext(Dispatchers.IO) {
            runCatching {
                ChapterLengthCache.lengths(work.id, workRepository.fileStore.workEpubPath(work.id).toFile(),
                    context.cacheDir)?.positions?.size
            }.getOrNull()
        }
        currentCoroutineContext().ensureActive()
        if (position == null || !LinkedChapterTarget.isInDownload(position, storyChapterCount)) {
            throw LinkedChapterStop(LinkedChapterTarget.NOT_IN_DOWNLOAD_MESSAGE)
        }
        return position
    }

    fun launchReading(openContents: Boolean = false, startReadAloud: Boolean = false) {
        if (state.working) return
        scope.launch {
            state = state.copy(working = true, error = null)
            try {
                val result = state.local?.let { workImporter.prepareForReading(it) }
                    ?: state.remote?.let { workImporter.prepareForReading(it) }
                when (result) {
                    is WorkImportResult.Success -> {
                        val storyChapter = try {
                            linkedStoryChapter(result.work)
                        } catch (stop: LinkedChapterStop) {
                            // The copy is ready and the page shows it; the reader stays closed.
                            refreshLocal(result.work.id, state.remote)
                            stop.notice?.let { state = state.copy(error = it) }
                            return@launch
                        }
                        launchReaderAfterRefresh(
                            result.work.id,
                            openContents,
                            startReadAloud,
                            refresh = { refreshLocal(result.work.id, state.remote) },
                            canLaunch = { lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) },
                            onOpenReader = onOpenReader,
                            storyChapter = storyChapter
                        )
                    }
                    is WorkImportResult.Failure -> state = state.copy(error = result.error.displayMessage())
                    null -> state = state.copy(error = "No work selected.")
                }
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                state = state.copy(error = failure.message ?: "Couldn't open this work.")
            } finally {
                state = state.copy(working = false)
            }
        }
    }

    WorkDetailContent(
        state = state,
        downloadFraction = downloadFraction,
        seriesRunning = laterSeriesRunning,
        seriesProgress = laterSeriesProgress,
        seriesNotice = laterSeriesNotice,
        onCancelSeries = {
            laterSeriesTask?.cancel()
            laterSeriesNotice = "Cancelling series preservation…"
        },
        isBookmarked = bookmarkIsEdit,
        kudosGiven = state.local?.hasGivenKudos == true ||
            (state.ao3WorkId != null && kudosGivenWorkId == state.ao3WorkId),
        onToggleFavorite = {
            ensureLocalThen { work ->
                val updated = workRepository.toggleFavorite(work.id)
                // WorkDetailView: favoriteToggles += 1 with the toggle, `.sensoryFeedback(.selection)`.
                if (updated != null) {
                    haptics.selection()
                    refreshLocal(updated.id, state.remote)
                }
            }
        },
        onToggleSaved = ::toggleSaved,
        onToggleFinished = {
            ensureLocalThen { work ->
                val updated = workRepository.toggleFinished(work.id)
                if (updated != null) refreshLocal(updated.id, state.remote)
            }
        },
        onDownload = ::download,
        onDownloadSeries = ::downloadSeries,
        onDeleteEpub = {
            val work = state.local ?: return@WorkDetailContent
            runWorkAction {
                val updated = workRepository.deleteLocalEpub(work.id)
                if (updated != null) refreshLocal(updated.id, state.remote)
            }
        },
        onRemoveFromLibrary = { confirmRemove = true },
        onOpenAo3 = {
            state.sourceUrl.takeIf { it.isNotBlank() }?.let(linkOpener::open)
        },
        onLogin = onLogin,
        onRebuildFromOriginal = { rebuildWork = state.local },
        canRebuildFromOriginal = canRebuild,
        onRefreshMetadata = {
            val repo = metadataRepository
            if (repo != null) scope.launch {
                state = state.copy(working = true)
                try {
                    val work = state.local
                    // iOS `WorkMetadataRefresh.refresh` / `remoteMetadata` read signed in.
                    val session = preservationSession()
                    if (work != null) {
                        WorkMetadataRefresh(workRepository, repo, session).refresh(work)
                        refreshLocal(work.id, state.remote)
                    } else state.ao3WorkId?.let { id ->
                        when (val result = repo.fetchSignedIn(id, session)) {
                            is AO3Result.Success -> {
                                val prior = state.remote
                                state = state.copy(remote = result.value.toRemoteSummary(id).copy(
                                    seriesTitle = prior?.seriesTitle, seriesPosition = prior?.seriesPosition,
                                    seriesUrl = prior?.seriesUrl, isRestricted = prior?.isRestricted ?: false,
                                    bookmarks = prior?.bookmarks
                                ), error = null)
                            }
                            is AO3Result.Failure -> state = state.copy(error = result.error.displayMessage())
                        }
                    }
                } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled } catch (failure: Exception) { state = state.copy(error = failure.message ?: "Could not refresh this work.") } finally { state = state.copy(working = false) }
            }
        },
        onKudos = {
            val ao3Id = state.ao3WorkId ?: return@WorkDetailContent
            // iOS disables Kudos once given: a second tap must never post again.
            if (state.local?.hasGivenKudos == true || kudosGivenWorkId == ao3Id) return@WorkDetailContent
            val generation = writeRepository.sessionGeneration()
            runWorkAction {
                val result = writeRepository.giveKudos(ao3Id, generation)
                if (writeRepository.sessionGeneration() != generation) return@runWorkAction
                handleWriteResult(result)
                if (result is AO3Result.Success) {
                    kudosGivenWorkId = ao3Id
                    // The stored work as it is now, not the screen's copy: a page read since
                    // this screen loaded must not be written back over.
                    val local = state.local?.let { workRepository.getWork(it.id) }
                    if (local != null) {
                        val updated = workRepository.upsert(
                            local.copy(hasGivenKudos = true, lastModifiedAt = Instant.now())
                        )
                        refreshLocal(updated.id, state.remote)
                    }
                }
            }
        },
        onSubscribe = {
            // iOS sends the state the reader asked for, so a stale label cannot send the opposite write.
            val want = state.isSubscribed != true
            runAo3Write { id, generation -> writeRepository.toggleSubscribe(id, want, generation) }
        },
        onMarkForLater = { runAo3Write { id, _ -> writeRepository.markForLater(id) } },
        onAddToSavedForLater = {
            ensureLocalThen(queueOnly = true) { work ->
                if (state.inSavedForLater) {
                    removeFromLater(work)
                } else {
                    saveForLater(work)
                }
            }
        },
        onAddToQueue = {
            queuePickerOpen = true
            queuePreviewAttempted = false
            includeSeriesInQueue = false
            seriesPrompt = null
            seriesResult = null
            scope.launch {
                readingQueueRepository.ensureSavedForLaterQueue()
                availableQueues = readingQueueRepository.listQueues()
                selectedQueueIds = availableQueues.filter { queue ->
                    readingQueueRepository.listWorks(queue.id).any { it.work?.id == state.local?.id }
                }.map { it.id }.toSet()
            }
        },
        onAddToCollection = { collectionDialogOpen = true },
        onBookmark = {
            val workId = state.ao3WorkId
            if (workId == null) {
                state = state.copy(error = "This action needs a canonical AO3 work URL.")
                return@WorkDetailContent
            }
            // AO3WorkActionsModel.swift:130–140 uses advisory values; opening adds no GET.
            showingMyCopy = false
            bookmarkError = null
            showBookmarkComposer(advisoryBookmark)
            bookmarkDialog = true
        },
        onComments = {
            state.ao3WorkId?.let(onOpenComments)
                ?: run { state = state.copy(error = "This action needs a canonical AO3 work URL.") }
        },
        onResumeClick = { launchReading() },
        onContentsClick = { launchReading(openContents = true) },
        onReadAloudClick = { launchReading(startReadAloud = true) },
        onOpenAuthor = onOpenAuthor,
        onOpenSeries = onOpenSeries,
        seriesWorks = seriesWorks,
        seriesObscured = { io.github.cidy02.kudos.library.LibraryPrivacy.visibility(it, settings.privacy, reveal) ==
            io.github.cidy02.kudos.library.LibraryPrivacyVisibility.Obscured },
        onOpenLocalWork = onOpenLocalWork,
        onRevealSeriesWork = { privacyGate.reveal(it.id, activity) },
        onOpenMyCopy = { showingMyCopy = true },
        onEditDownloadedDate = { showingPageDateEditor = true },
        onAddPageTag = { showingPageAddTag = true },
        globalUseEmbeddedCoverArt = settings.app.useEmbeddedCoverArt,
        onSetCoverArtPreference = { preference ->
            val work = state.local ?: return@WorkDetailContent
            runWorkAction {
                val updated = workRepository.updateCoverArtPreference(work.id, preference)
                if (updated != null) refreshLocal(updated.id, state.remote)
            }
        },
        onRetryLanding = { reloadLanding() },
        onClose = onDismiss,
        waitingOnAO3 = waitingOnAO3,
        refreshWaiting = { waitingOnAO3 = pacingWait.refresh() },
        onExportEpub = { if (state.local?.hasEpub == true) exportingEpub = true }
    )

    val exportTarget = state.local
    if (exportingEpub && exportTarget != null) {
        // iOS `WorkEPUBExportSheet(works: [work])`, rechecked live against the Library and Hide Mature.
        val latestWorks by rememberUpdatedState(allLocalWorks)
        val latestPrivacy by rememberUpdatedState(settings.privacy)
        val latestReveal by rememberUpdatedState(reveal)
        io.github.cidy02.kudos.library.WorkEpubExportSheet(
            works = listOf(exportTarget),
            isAvailable = { work -> latestWorks.any { it.id == work.id && !it.isDeleted } },
            isConcealed = { work ->
                io.github.cidy02.kudos.library.LibraryPrivacy.visibility(work, latestPrivacy, latestReveal) !=
                    io.github.cidy02.kudos.library.LibraryPrivacyVisibility.Visible
            },
            onDismiss = { exportingEpub = false }
        )
    }
}

/** Ends a linked-chapter Read without opening the reader (iOS `openLinkedChapter`'s early returns). */
private class LinkedChapterStop(val notice: String? = null) : Exception()

internal suspend fun launchReaderAfterRefresh(
    workId: String,
    openContents: Boolean,
    startReadAloud: Boolean,
    refresh: suspend () -> Unit,
    canLaunch: () -> Boolean = { true },
    onOpenReader: (String) -> Boolean,
    storyChapter: Int? = null
) {
    refresh()
    currentCoroutineContext().ensureActive()
    if (!canLaunch()) return
    ReaderLaunchRequest.request(workId, openContents, startReadAloud, storyChapter)
    val token = ReaderLaunchRequest.tokenFor(workId)
    val opened = try {
        onOpenReader(workId)
    } catch (error: Exception) {
        if (token != null) ReaderLaunchRequest.clearIfMatches(workId, token)
        throw error
    }
    if (!opened && token != null) ReaderLaunchRequest.clearIfMatches(workId, token)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun WorkDetailContent(
    state: WorkDetailUiState,
    downloadFraction: Double?,
    seriesRunning: Boolean,
    seriesProgress: SeriesPreservationResult?,
    seriesNotice: String?,
    onCancelSeries: () -> Unit,
    isBookmarked: Boolean,
    kudosGiven: Boolean,
    onToggleFavorite: () -> Unit,
    onToggleSaved: () -> Unit,
    onToggleFinished: () -> Unit,
    onDownload: () -> Unit,
    onDownloadSeries: () -> Unit,
    onDeleteEpub: () -> Unit,
    onRemoveFromLibrary: () -> Unit,
    onOpenAo3: () -> Unit,
    onLogin: () -> Unit,
    onRebuildFromOriginal: () -> Unit,
    canRebuildFromOriginal: Boolean,
    onRefreshMetadata: () -> Unit,
    onKudos: () -> Unit,
    onSubscribe: () -> Unit,
    onMarkForLater: () -> Unit,
    onAddToSavedForLater: () -> Unit,
    onAddToQueue: () -> Unit,
    onAddToCollection: () -> Unit,
    onBookmark: () -> Unit,
    onComments: () -> Unit,
    onResumeClick: () -> Unit,
    onContentsClick: () -> Unit,
    onReadAloudClick: () -> Unit,
    onOpenAuthor: (String) -> Unit,
    onOpenSeries: (String) -> Unit,
    onOpenMyCopy: () -> Unit,
    onEditDownloadedDate: () -> Unit,
    onAddPageTag: () -> Unit,
    seriesWorks: List<SavedWork>,
    seriesObscured: (SavedWork) -> Boolean,
    onOpenLocalWork: (String) -> Unit,
    onRevealSeriesWork: (SavedWork) -> Unit,
    globalUseEmbeddedCoverArt: Boolean,
    onSetCoverArtPreference: (CoverArtPreference) -> Unit,
    onRetryLanding: () -> Unit = {},
    onClose: () -> Unit = {},
    onExportEpub: () -> Unit = {},
    /** True while this page's AO3 read waits its turn in the pacer (iOS `AO3PacingWaitToken`). */
    waitingOnAO3: Boolean = false,
    refreshWaiting: () -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val context = LocalContext.current
    val workHue = remember(state.fandoms, state.title) {
        HomeFacts.workHue(state.fandoms, state.title)
    }
    val palette = remember(workHue, tokens.theme) {
        SubjectPalette.fromHue(workHue, tokens.theme)
    }

    // The landing (iOS `LinkedWorkLandingView`'s failure) brings its own chrome with Close.
    val landing = state.landing

    val busy = state.working || state.queuingSeries
    val local = state.local
    val isFavorite = local?.isFavorite == true
    var menuExpanded by remember { mutableStateOf(false) }
    var showingCover by remember(local?.id) { mutableStateOf(false) }
    val hasEmbeddedCoverArt = rememberWorkHasEmbeddedCoverArt(local)
    var tagsExpanded by rememberStoredBool("workDetailTagsExpanded", false)
    var seriesExpanded by rememberStoredBool("workDetailSeriesExpanded", false)
    var myCopyExpanded by rememberStoredBool("workDetailMyCopyExpanded", false)

    if (landing == null) {
        ProvidePushedShellChrome(
            hasSubjectHeader = true,
            trailingContent = {
                ToolbarCircleButton(
                    onClick = onToggleFavorite,
                    accessibilityName = if (isFavorite) "Unfavorite" else "Favorite",
                    palette = palette
                ) {
                    Icon(
                        imageVector = if (isFavorite) Icons.Filled.Star else Icons.Outlined.StarBorder,
                        contentDescription = null,
                        tint = if (isFavorite) Color(0xFFFFCC00) else tokens.secondaryInk // iOS: .yellow
                    )
                }

                Box {
                    ToolbarCircleButton(
                        onClick = { menuExpanded = true },
                        accessibilityName = "More actions",
                        palette = palette
                    ) {
                        Icon(
                            imageVector = Icons.Filled.MoreVert,
                            contentDescription = null,
                            tint = tokens.secondaryInk
                        )
                    }

                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false }
                    ) {
                        DropdownMenuItem(
                            text = { Text(finishedActionLabel(local?.isFinished == true)) },
                            enabled = !busy,
                            onClick = {
                                menuExpanded = false
                                onToggleFinished()
                            }
                        )
                        DropdownMenuItem(
                            text = { Text(WorkDetailPresentation.queueLabel(state.queueMemberships.size + if (state.inSavedForLater) 1 else 0)) },
                            enabled = !busy,
                            onClick = {
                                menuExpanded = false
                                onAddToQueue()
                            }
                        )
                        DropdownMenuItem(
                            text = { Text(WorkDetailPresentation.collectionLabel(state.collections.size)) },
                            enabled = !busy,
                            onClick = {
                                menuExpanded = false
                                onAddToCollection()
                            }
                        )
                        DropdownMenuItem(
                            text = {
                                Text(if (state.inSavedForLater) "Remove from Later" else "Save for Later")
                            },
                            enabled = !busy,
                            onClick = {
                                menuExpanded = false
                                onAddToSavedForLater()
                            }
                        )

                        val downloadAction = local?.let {
                            WorkDownloadSemantics.action(
                                it.hasEpub,
                                it.isDownloaded,
                                it.hasAo3WorkId,
                                it.keptOfflineBy
                            )
                        } ?: state.remote?.let { WorkDownloadAction.Download }

                        val downloadLabel = downloadActionLabel(downloadAction, local?.isDownloaded == true)
                        DropdownMenuItem(
                            text = { Text(downloadLabel) },
                            enabled = !busy && downloadAction !is WorkDownloadAction.KeptBy,
                            onClick = {
                                menuExpanded = false
                                onToggleSaved()
                            }
                        )
                        // iOS WorkDetailView's Library section: "Export EPUB…" for a saved work with
                        // an EPUB, disabled while working; it opens the shared export sheet.
                        if (local?.hasEpub == true) {
                            DropdownMenuItem(
                                text = { Text("Export EPUB…") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onExportEpub()
                                }
                            )
                        }

                        if (state.sourceUrl.isNotBlank()) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("Share") },
                                onClick = {
                                    menuExpanded = false
                                    shareWork(context, state.title, state.sourceUrl)
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Open on AO3") },
                                onClick = {
                                    menuExpanded = false
                                    onOpenAo3()
                                }
                            )
                        }

                        if (state.ao3WorkId != null) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                // iOS `AO3WorkActionsMenu`: "Kudos Given" and disabled once given.
                                text = { Text(if (kudosGiven) "Kudos Given" else "Give Kudos") },
                                enabled = !busy && !kudosGiven,
                                onClick = {
                                    menuExpanded = false
                                    onKudos()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Comments") },
                                onClick = {
                                    menuExpanded = false
                                    onComments()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(if (isBookmarked) "Edit Bookmark on AO3" else "Bookmark on AO3") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onBookmark()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Mark for Later (AO3)") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onMarkForLater()
                                }
                            )
                            DropdownMenuItem(
                                text = {
                                    Text(if (state.isSubscribed == true) "Unsubscribe" else "Subscribe")
                                },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onSubscribe()
                                }
                            )
                        }

                        if (hasEmbeddedCoverArt) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("Cover") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    showingCover = true
                                }
                            )
                        }

                        if (canRebuildFromOriginal) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("Rebuild from Original") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onRebuildFromOriginal()
                                }
                            )
                        }

                        if (local != null && state.ao3WorkId != null) {
                            DropdownMenuItem(
                                text = { Text("Refresh Metadata") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onRefreshMetadata()
                                }
                            )
                        }

                        DropdownMenuItem(
                            text = { Text("Log in to AO3") },
                            onClick = {
                                menuExpanded = false
                                onLogin()
                            }
                        )

                        if (local?.hasEpub == true && state.ao3WorkId != null) {
                            DropdownMenuItem(
                                text = { Text("Redownload EPUB") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onDownload()
                                }
                            )
                        }

                        if (state.seriesUrl.isNotBlank()) {
                            DropdownMenuItem(
                                text = {
                                    Text(if (state.queuingSeries) "Fetching series…" else "Download series")
                                },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onDownloadSeries()
                                }
                            )
                        }

                        // Only a copy AO3 can give back: an import's EPUB may be the only one there is,
                        // and iOS offers no download action for it at all (`WorkDownload.action`; A62 F01).
                        if (local?.hasEpub == true &&
                            io.github.cidy02.kudos.works.WorkIdentityIndex.ao3WorkId(local) != null) {
                            DropdownMenuItem(
                                text = { Text("Delete EPUB") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onDeleteEpub()
                                }
                            )
                        }

                        if (local != null) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("Remove from Library") },
                                enabled = !busy,
                                onClick = {
                                    menuExpanded = false
                                    onRemoveFromLibrary()
                                }
                            )
                        }
                    }
                }
            }
        )
    }

    // iOS T-SKEL / T-689: Work Detail's skeleton cross-fades into the page or the landing. A saved
    // or already-fetched work is ready before the 150 ms show delay and is drawn directly.
    LoadingHandoff(
        phase = WorkDetailHandoff.phase(loading = state.loading, failed = landing != null),
        sectionName = WorkDetailHandoff.SECTION_NAME,
        waitingOnAO3 = waitingOnAO3,
        refreshWaiting = refreshWaiting,
        skeleton = { WorkDetailSkeleton() },
        failure = {
            if (landing != null) {
                io.github.cidy02.kudos.works.detail.LinkedWorkLandingView(
                    landing = landing,
                    palette = palette,
                    onLogin = onLogin,
                    onRetry = onRetryLanding,
                    onClose = onClose,
                    modifier = Modifier.loadingHandoffArrival(LocalLoadingHandoffArrival.current)
                )
            }
        }
    ) {
        if (showingCover && local != null && hasEmbeddedCoverArt) {
            ModalBottomSheet(
                onDismissRequest = { showingCover = false },
                containerColor = tokens.background
            ) {
                Column(
                    Modifier.fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState())
                ) {
                    WorkDetailCoverSection(
                        selected = CoverArtPreference.fromStorage(local.coverArtPreferenceRaw),
                        globalUseEmbeddedCoverArt = globalUseEmbeddedCoverArt,
                        onSelect = { preference ->
                            onSetCoverArtPreference(preference)
                            showingCover = false
                        },
                        modifier = Modifier.padding(bottom = 16.dp)
                    )
                }
            }
        }

        val epubFile = remember(context, local?.id, local?.hasEpub) {
            local?.takeIf { it.hasEpub }?.let { File(File(context.filesDir, "works"), "${it.id}.epub") }
        }

        val pageLeading: @Composable () -> Unit = {
            // 1. Identity Header: Kicker (fandom), 32sp title, tappable author byline
            WorkDetailIdentityHeader(
                title = state.title,
                author = state.author,
                authorNames = state.tappableAuthorNames,
                fandoms = state.fandoms,
                palette = palette,
                // Where TalkBack lands if it was on the skeleton (iOS `contentFocused`).
                modifier = Modifier.loadingHandoffArrival(LocalLoadingHandoffArrival.current),
                isLinked = state::hasAccount,
                onOpenAuthor = { name -> onOpenAuthor(state.accountByline(name)) }
            )

            Spacer(Modifier.height(14.dp))

            // 2. Tight four-symbol strip (Rating, Category, Warnings, Complete)
            val knownCompletion = WorkDetailPresentation.completion(local, state.remote)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = SubjectMetrics.gutter)
            ) {
                HomeStatusTray(
                    rating = state.rating,
                    categories = state.categories,
                    warnings = state.warnings,
                    isComplete = knownCompletion,
                    arrangement = HomeStatusArrangement.Row,
                    tileSize = 22.dp,
                    announces = true,
                    backed = false
                )
            }

            Spacer(Modifier.height(14.dp))

            // 3. Version E Short Reading Card
            val chapterLengths = rememberChapterLengths(local)
            val startedReading = local?.hasStartedReading == true
            val readingProgress = if (startedReading) {
                if (local?.isFinished == true) 1.0 else (local?.readingProgress ?: 0.0)
            } else null
            val newChapterCount = if (local?.hasUpdate == true) {
                maxOf(0, local.postedChapterCount - (local.knownChapterCount ?: local.postedChapterCount))
            } else 0
            val canUpdateDownload = local?.hasUpdate == true && epubFile?.exists() == true
            val resumeModel = ResumeCardModel(
                title = state.title,
                fandoms = state.fandoms,
                chapters = state.chapters,
                rawProgress = readingProgress,
                rawChapterProgress = if (startedReading) WorkReadingPosition.chapterProgress(local?.readiumLocator) else null,
                chapterName = WorkReadingPosition.title(local?.readiumLocator),
                newChapterCount = newChapterCount,
                lastReadLabel = local?.lastReadDate?.let { HomeFacts.relativeNamed(it, Instant.now()) },
                chapterPositions = chapterLengths?.positions,
                isFinished = local?.isFinished == true
            )
            val fallbackActionTitle = when {
                busy -> "Opening…"
                startedReading && !(local?.isFinished == true) -> "Continue Reading"
                else -> "Read"
            }
            val resumeCoverArt = rememberWorkEmbeddedCoverArt(
                work = state.local,
                globalUseEmbeddedCoverArt = globalUseEmbeddedCoverArt
            )

            val coverRecipe = remember(local, state.remote) {
                local?.generatedCoverRecipe() ?: state.remote?.generatedCoverRecipe()
            }
            WorkDetailResumeCard(
                actionTitle = fallbackActionTitle,
                model = resumeModel,
                chapterLengths = chapterLengths,
                isBusy = state.working,
                downloadFraction = downloadFraction,
                canUpdateDownload = canUpdateDownload,
                onPrimaryClick = onResumeClick,
                onContentsClick = onContentsClick,
                onReadAloudClick = onReadAloudClick,
                onUpdateDownloadClick = if (canUpdateDownload) onDownload else null,
                coverArt = resumeCoverArt,
                coverRecipe = coverRecipe
            )

            // WorkDetailView.swift:328–356: progress, result and Cancel stay in Detail.
            if (seriesRunning || seriesNotice != null) {
                WorkDetailSeriesStatus(seriesProgress, seriesNotice, seriesRunning, onCancelSeries)
            }

            val availability = local?.takeIf { it.ao3Unavailable }?.let { it.preservationBadge ?: "Unavailable" }
            if (state.error != null || state.ao3Message != null || availability != null) {
                Spacer(Modifier.height(12.dp))
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = SubjectMetrics.gutter)
                        .subjectPanel()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    state.error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
                    state.ao3Message?.let { Text(it, color = tokens.secondaryInk, fontSize = 13.sp) }
                    availability?.let { Text(it, color = tokens.secondaryInk, fontSize = 13.sp) }
                }
            }

            // 5. 3x3 Stats Card directly under Resume Card / Status
            Spacer(Modifier.height(14.dp))
            WorkDetailStatsCard(
                cells = WorkDetailStats.cells(
                    words = WorkDetailFigures.preferred(local?.wordCount, state.remote?.wordCount),
                    chapters = state.chapters,
                    kudos = state.kudosCount,
                    kudosGiven = kudosGiven,
                    hits = state.hitsCount,
                    comments = state.commentsCount,
                    bookmarks = WorkDetailFigures.preferred(local?.bookmarks, state.remote?.bookmarks),
                    published = state.publishedDate,
                    updated = state.updatedDate,
                    language = state.language
                )
            )
        }
        val pageTrailing: @Composable (Boolean) -> Unit = { twoPanes ->
            // 6. Summary Section
            if (state.summary.isNotBlank()) Spacer(Modifier.height(if (twoPanes) 20.dp else 14.dp))
            WorkDetailSummarySection(
                summary = state.summary,
                palette = palette,
                ao3WorkId = state.ao3WorkId
            )

            // 7. Categorized Tags (collapsible, persisted app-wide)
            Spacer(Modifier.height(14.dp))
            WorkDetailTagSections(
                warnings = state.warnings,
                fandoms = state.fandoms,
                relationships = state.relationships,
                characters = state.characters,
                freeforms = state.freeforms,
                hasAo3WorkId = state.ao3WorkId != null,
                flatTags = local?.workTags.orEmpty(),
                expanded = tagsExpanded,
                onToggleExpanded = { tagsExpanded = !tagsExpanded },
                palette = palette
            )

            // 8. Series Section (collapsible, persisted app-wide)
            val hasSeries = state.seriesUrl.isNotBlank() ||
                (state.local?.seriesTitle?.isNotBlank() == true) ||
                (state.remote?.seriesTitle?.isNotBlank() == true)
            if (hasSeries) {
                WorkDetailSeriesSection(
                    seriesTitle = state.local?.seriesTitle?.takeIf { it.isNotBlank() } ?: state.remote?.seriesTitle.orEmpty(),
                    seriesPosition = state.local?.seriesPosition?.takeIf { it > 0 } ?: state.remote?.seriesPosition ?: 0,
                    seriesUrl = state.seriesUrl,
                    queuingSeries = state.queuingSeries,
                    currentWorkTitle = state.title,
                    hasLocalWork = local != null,
                    expanded = seriesExpanded,
                    onToggleExpanded = { seriesExpanded = !seriesExpanded },
                    onDownloadSeries = onDownloadSeries,
                    onOpenSeries = onOpenSeries,
                    localWorks = seriesWorks, isObscured = seriesObscured,
                    onOpenLocalWork = onOpenLocalWork, onReveal = onRevealSeriesWork
                )
            }

            // 9. My Copy (collapsible, persisted app-wide, shown only for local copies)
            if (local != null) {
                val fileSize = epubFile?.takeIf { it.exists() && it.length() > 0 }?.let {
                    ReadingQueueFacts.byteCountString(it.length())
                }
                val myCopyRows = WorkDetailPresentation.myCopyRows(
                    progress = null,
                    chapterNumber = null,
                    downloadedAt = local.downloadedAt,
                    tags = state.userTags.map { it.name }.sorted(),
                    collections = state.collections.map { it.name }.sorted(),
                    queues = (state.queueMemberships.map { it.name } +
                        if (state.inSavedForLater) listOf("Saved for Later") else emptyList()).sorted(),
                    hasFile = epubFile?.exists() == true,
                    fileSize = fileSize
                )
                WorkDetailMyCopySection(
                    cells = WorkDetailPresentation.myCopyCells(myCopyRows),
                    summary = state.myCopySummary,
                    palette = palette,
                    expanded = myCopyExpanded,
                    onToggleExpanded = { myCopyExpanded = !myCopyExpanded },
                    onCellAction = { kind ->
                        when (kind) {
                            WorkDetailPresentation.MyCopyKind.Downloaded -> onEditDownloadedDate()
                            WorkDetailPresentation.MyCopyKind.Tags -> onAddPageTag()
                            WorkDetailPresentation.MyCopyKind.Collections -> onAddToCollection()
                            WorkDetailPresentation.MyCopyKind.Queues -> onAddToQueue()
                            WorkDetailPresentation.MyCopyKind.Progress,
                            WorkDetailPresentation.MyCopyKind.File -> Unit
                        }
                    },
                    onOpenSheet = onOpenMyCopy
                )
            }

            // 10. Comments Row
            if (state.ao3WorkId != null) {
                Spacer(Modifier.height(14.dp))
                WorkDetailCommentsSection(
                    commentsCount = state.commentsCount,
                    onComments = onComments
                )
            }
        }

        KudosRefreshBox(
            onRefresh = {
                if (state.ao3WorkId != null) {
                    onRefreshMetadata()
                }
            },
            modifier = Modifier.fillMaxSize()
        ) {
            WorkDetailPageLayout(
                modifier = Modifier
                    .fillMaxSize()
                    .subjectScreenWash(palette, washHeight = 620.dp)
                    .let { if (state.ao3WorkId != null) it.workCardZoomDestination(state.ao3WorkId) else it },
                leading = pageLeading,
                trailing = pageTrailing
            )
        }
    }
}

/** Work Detail's load as the phase the skeleton handoff draws (iOS `LinkedWorkLandingLoad`). */
internal object WorkDetailHandoff {
    const val SECTION_NAME = "Work"

    /** A page that arrived wins over a late failure flag; the landing is the failure. */
    fun phase(loading: Boolean, failed: Boolean): LoadingHandoffPhase = when {
        loading -> LoadingHandoffPhase.Loading
        failed -> LoadingHandoffPhase.Failed
        else -> LoadingHandoffPhase.Loaded
    }
}

internal fun workDetailUsesTwoPanes(width: Dp, height: Dp, accessibilitySize: Boolean): Boolean {
    val paneMinimum = if (accessibilitySize) 480.dp else 340.dp
    return width >= paneMinimum * 2 + 24.dp && height >= 480.dp
}

@Composable
private fun WorkDetailPageLayout(
    modifier: Modifier,
    leading: @Composable () -> Unit,
    trailing: @Composable (twoPanes: Boolean) -> Unit
) {
    val topInset = WindowInsets.systemBars.asPaddingValues().calculateTopPadding() + 56.dp
    BoxWithConstraints(modifier, contentAlignment = Alignment.TopCenter) {
        if (workDetailUsesTwoPanes(maxWidth, maxHeight, isAccessibilityFontScale())) {
            Row(
                modifier = Modifier.widthIn(max = 1464.dp).fillMaxSize(),
                horizontalArrangement = Arrangement.spacedBy(24.dp)
            ) {
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                    Spacer(Modifier.height(topInset + 20.dp))
                    leading()
                    Spacer(Modifier.height(36.dp))
                }
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                    Spacer(Modifier.height(topInset))
                    trailing(true)
                    Spacer(Modifier.height(36.dp))
                }
            }
        } else {
            Column(Modifier.widthIn(max = 720.dp).fillMaxSize().verticalScroll(rememberScrollState())) {
                Spacer(Modifier.height(topInset + 20.dp))
                leading()
                trailing(false)
                Spacer(Modifier.height(36.dp))
            }
        }
    }
}

private fun downloadActionLabel(action: WorkDownloadAction?, downloaded: Boolean): String = when (action) {
    WorkDownloadAction.Download -> "Download"
    WorkDownloadAction.RemoveDownload -> "Remove Download"
    is WorkDownloadAction.KeptBy -> "Kept Offline by ${action.name}"
    null -> if (downloaded) "Downloaded" else "Download"
}

internal fun shareWork(context: Context, title: String, url: String) {
    val sendIntent = Intent().apply {
        this.action = Intent.ACTION_SEND
        putExtra(Intent.EXTRA_SUBJECT, title)
        putExtra(Intent.EXTRA_TEXT, "$title\n$url")
        type = "text/plain"
    }
    val shareIntent = Intent.createChooser(sendIntent, "Share Work")
    context.startActivity(shareIntent)
}

/**
 * Prefer discrete remote author list; fall back to splitting a local "A, B" string.
 * Anonymous / blank names are not tappable.
 */
internal fun localSeriesWorks(
    local: SavedWork?,
    works: List<SavedWork>,
    privacy: io.github.cidy02.kudos.core.model.PrivacySettings,
    reveal: io.github.cidy02.kudos.app.PrivacyRevealState
): List<SavedWork> {
    if (local == null || local.seriesTitle.isBlank()) return emptyList()
    return works.filter { !it.isDeleted && it.id != local.id && it.seriesTitle == local.seriesTitle }
        .filter { io.github.cidy02.kudos.library.LibraryPrivacy.visibility(it, privacy, reveal) !=
            io.github.cidy02.kudos.library.LibraryPrivacyVisibility.Hidden }.sortedBy { it.seriesPosition }
}

internal fun resolveTappableAuthorNames(
    remoteAuthors: List<String>?,
    localAuthor: String?
): List<String> {
    val fromRemote = remoteAuthors.orEmpty()
        .map { it.trim() }
        .filter { it.isNotEmpty() && !it.equals("Anonymous", ignoreCase = true) }
    if (fromRemote.isNotEmpty()) return fromRemote

    val local = localAuthor?.trim().orEmpty()
    if (local.isEmpty() || local.equals("Anonymous", ignoreCase = true)) return emptyList()
    return local.split(",")
        .map { it.trim() }
        .filter { it.isNotEmpty() && !it.equals("Anonymous", ignoreCase = true) }
}

private data class WorkDetailUiState(
    val local: SavedWork? = null,
    val remote: AO3WorkSummary? = null,
    val userTags: List<Tag> = emptyList(),
    val collections: List<WorkCollection> = emptyList(),
    val queueMemberships: List<WorkQueueLine> = emptyList(),
    val inSavedForLater: Boolean = false,
    val loading: Boolean = false,
    val working: Boolean = false,
    val queuingSeries: Boolean = false,
    val error: String? = null,
    val ao3Message: String? = null,
    val isSubscribed: Boolean? = null,
    /** Opened from an AO3 id alone: loading reads "Opening work…" as iOS's link landing does. */
    val opensById: Boolean = false,
    /** iOS `LinkedWorkLandingView`'s login or error state, shown in place of the work. */
    val landing: LinkedWorkLanding.State? = null
) {
    val title: String = local?.title ?: remote?.title ?: "Work"
    val author: String = local?.author ?: remote?.authorText ?: ""
    val tappableAuthorNames: List<String> =
        resolveTappableAuthorNames(remote?.authors, local?.author)
    /**
     * A tapped name as its account (iOS opens the link's account, never the words). A pseud's
     * page was asked for as an account of that name, and came back as "AO3 user" with none of
     * the account's pseuds.
     */
    fun accountByline(name: String): String = accountOf(name) ?: name

    /** Only a name AO3 linked to an account opens a page (iOS: never a guessed address). */
    fun hasAccount(name: String): Boolean = accountOf(name) != null

    private fun accountOf(name: String): String? =
        listOfNotNull(remote?.authorIdentitiesJSON, local?.authorIdentitiesJSON).firstNotNullOfOrNull {
            io.github.cidy02.kudos.network.ao3.author.AO3AuthorIdentities.byline(it, name)
        }
    // iOS shows the library copy's summary when it has one, stripped of the EPUB's HTML.
    val summary: String = local?.summary?.takeIf { it.isNotEmpty() }?.strippingHtml() ?: remote?.summary ?: ""
    val sourceUrl: String = local?.sourceUrl ?: remote?.workUrl ?: ""
    val ao3WorkId: Long? = WorkTags.ao3WorkIdFromUrl(sourceUrl)
    val fandoms: List<String> = local?.workFandoms?.takeIf { it.isNotEmpty() }
        ?: remote?.fandoms.orEmpty()
    val rating: String = local?.rating ?: remote?.rating ?: ""
    val warnings: List<String> = local?.workWarnings?.takeIf { it.isNotEmpty() }
        ?: remote?.warnings.orEmpty()
    val categories: List<String> = local?.workCategories?.takeIf { it.isNotEmpty() }
        ?: remote?.categories.orEmpty()
    val relationships: List<String> = local?.workRelationships?.takeIf { it.isNotEmpty() }
        ?: remote?.relationships.orEmpty()
    val characters: List<String> = local?.workCharacters?.takeIf { it.isNotEmpty() }
        ?: remote?.characters.orEmpty()
    val freeforms: List<String> = local?.workFreeforms?.takeIf { it.isNotEmpty() }
        ?: remote?.freeforms.orEmpty()
    val language: String = local?.language ?: remote?.language ?: ""
    val wordCount: Int = WorkDetailFigures.preferred(local?.wordCount, remote?.wordCount) ?: 0
    val chapters: String = local?.chapters?.takeIf { it.isNotBlank() } ?: remote?.chapters ?: ""
    val commentsCount: Int? = WorkDetailFigures.preferred(local?.comments, remote?.comments)
    val kudosCount: Int? = WorkDetailFigures.preferred(local?.kudos, remote?.kudos)
    val hitsCount: Int? = WorkDetailFigures.preferred(local?.hits, remote?.hits)
    val publishedDate: String = local?.datePublished?.takeIf { it.isNotBlank() } ?: remote?.publishedDate.orEmpty()
    val updatedDate: String = local?.dateUpdated?.takeIf { it.isNotBlank() } ?: remote?.updatedDate.orEmpty()
    val seriesUrl: String = local?.seriesUrl?.takeIf { it.isNotBlank() }
        ?: remote?.seriesUrl?.takeIf { !it.isNullOrBlank() }
        ?: ""

    val myCopySummary: String
        get() = io.github.cidy02.kudos.works.detail.myCopySummary(
            isDownloaded = local?.isDownloaded == true,
            queueCount = queueMemberships.size + if (inSavedForLater) 1 else 0,
            collectionCount = collections.size,
            tagCount = userTags.size
        )
}

internal fun AO3WorkMetadata.toRemoteSummary(workId: Long): AO3WorkSummary {
    return AO3WorkSummary(
        id = workId,
        title = title.ifBlank { "AO3 Work $workId" },
        authors = authors,
        authorIdentitiesJSON = authorIdentitiesJSON,
        fandoms = fandoms,
        rating = rating,
        summary = summary,
        warnings = warnings,
        categories = categories,
        relationships = relationships,
        characters = characters,
        freeforms = freeforms,
        language = language,
        wordCount = words,
        chapters = chapters,
        kudos = kudos,
        comments = comments,
        hits = hits,
        publishedDate = datePublished,
        updatedDate = dateUpdated,
        isComplete = isComplete
    )
}
