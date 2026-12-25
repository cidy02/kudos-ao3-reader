package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.app.DebugShotEffect
import io.github.cidy02.kudos.ui.components.shouldConfirmDelete
import io.github.cidy02.kudos.ui.components.workDeletionMessage

import io.github.cidy02.kudos.works.finishedActionLabel
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.core.model.LibraryStyleList
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.automirrored.outlined.PlaylistAdd
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Sort
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.DownloadDone
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.NotificationsNone
import androidx.compose.material.icons.outlined.Queue
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material.icons.outlined.RemoveCircleOutline
import androidx.compose.material3.AlertDialog
import io.github.cidy02.kudos.ui.components.DestructiveConfirmation
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.settings.LocalStorageFootprint
import io.github.cidy02.kudos.ui.subject.compactCount
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.core.model.WorkDownloadAction
import io.github.cidy02.kudos.core.model.WorkDownloadSemantics
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.dao.ReadingLogDao
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.app.PrivacyGate
import io.github.cidy02.kudos.app.LocalShellOverlayState
import io.github.cidy02.kudos.ui.components.CoverStack
import io.github.cidy02.kudos.ui.components.CoverStackKind
import io.github.cidy02.kudos.ui.components.CoverStackLayout
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.ErrorStateCard
import io.github.cidy02.kudos.ui.components.LoadingStateCard
import io.github.cidy02.kudos.ui.components.WorkCoverCard
import io.github.cidy02.kudos.ui.components.WorkCoverCardMetrics
import io.github.cidy02.kudos.ui.components.coverCardStats
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkTags
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import androidx.compose.ui.unit.Dp
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectChip
import io.github.cidy02.kudos.ui.subject.SubjectChipStyle
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.SwipeAction
import io.github.cidy02.kudos.ui.subject.SwipeActionRow
import io.github.cidy02.kudos.ui.subject.SubjectWorkCoverCard
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.ui.components.LibraryLedgerChrome
import io.github.cidy02.kudos.ui.components.SensitiveWorkRow
import io.github.cidy02.kudos.ui.subject.WorkSectionLayout
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import java.time.Instant
import kotlin.math.roundToInt
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.map

private const val ShelfLimit = LibraryShelfLimit
private const val LibraryPreferences = "library-dashboard"
private const val FavoriteQuickFilterPreference = "library.favorites.quickFilter"

/**
 * Library dashboard — Material expression of Apple Library:
 * fandom chips · collapsible cover carousels · Reading Queues / Collections create tiles ·
 * Reading History · toolbar pill (privacy / select / overflow) · long-press context menu.
 */
@Composable
fun LibraryScreen(
    repository: LibraryRepository,
    workRepository: WorkRepository,
    workImporter: WorkImporter? = null,
    settingsRepository: SettingsRepository? = null,
    queueRepository: ReadingQueueRepository? = null,
    downloadQueue: DownloadQueue? = null,
    readingLogDao: ReadingLogDao? = null,
    privacyGate: PrivacyGate = PrivacyGate(),
    onOpenWork: (String) -> Unit,
    onOpenReader: (String) -> Unit,
    onOpenRecentlyDeleted: () -> Unit = {},
    onOpenReadingQueues: () -> Unit = {},
    onOpenReadingStatistics: () -> Unit = {},
    onOpenCollections: () -> Unit = {},
    onOpenQueue: (String) -> Unit = {},
    onOpenCollection: (String) -> Unit = {},
    onOpenComments: (Long) -> Unit = {},
    onOpenAO3List: (AccountListType) -> Unit = {},
    section: LibrarySectionKind? = null,
    onOpenSection: (LibrarySectionKind) -> Unit = {},
    libraryChrome: LibraryShellChrome? = null,
    onOpenAuthor: (String) -> Unit = {},
    onFilterLibraryFandom: (String) -> Unit = {},
    onFilterLibraryTag: (String) -> Unit = {},
    authorNewestWorks: AuthorNewestWorkStore? = null,
    onOpenRemoteWork: (io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary) -> Unit = {},
    metadataRefresh: io.github.cidy02.kudos.works.WorkMetadataRefresh? = null,
    ao3ListCount: (AccountListType) -> String? = { null },
    /** iOS empty state's Browse AO3: `router.selection = .browse` (switch to the Browse tab). */
    onOpenBrowse: () -> Unit = {}
) {
    val viewModel: LibraryViewModel = viewModel(
        factory = LibraryViewModel.factory(
            repository,
            workRepository,
            settingsRepository,
            queueRepository,
            downloadQueue,
            privacyGate,
            readingLogDao
        )
    )
    val state by viewModel.state.collectAsState()
    // iOS LibraryView's `.task`: fill in the tags the filters use while the Library is open;
    // leaving it cancels the walk. Not on a section's page, which iOS does not run it from.
    if (section == null) {
        LaunchedEffect(Unit) {
            val readsAO3 = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                io.github.cidy02.kudos.network.ao3.DemoNetwork.awaitLaunchDecision()
                !io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive
            }
            try {
                workRepository.backfillFilterMetadata(readsAO3)
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Best effort, as on iOS: the works keep the tags they have.
            }
        }
    }
    val filterRequestTick by LibraryFilterRequest.tick.collectAsState()
    LaunchedEffect(filterRequestTick, state.loading, state.userTags, section) {
        if (filterRequestTick == 0 || state.loading) return@LaunchedEffect
        if (section != null) return@LaunchedEffect
        LibraryFilterRequest.takeFandom()?.let { viewModel.applyAffinityFilter(FavoriteScope.Fandoms, it) }
        LibraryFilterRequest.takeFreeform()?.let { viewModel.applyAffinityFilter(FavoriteScope.Tags, it) }
        val tagName = LibraryFilterRequest.takeUserTag() ?: return@LaunchedEffect
        val tag = state.userTags.firstOrNull { it.name.equals(tagName, ignoreCase = true) }
            ?: return@LaunchedEffect
        viewModel.toggleUserTag(tag.id)
    }
    val shellOverlay = LocalShellOverlayState.current
    DisposableEffect(state.selectionMode, section) {
        shellOverlay.hidesTabBar = state.selectionMode
        onDispose {
            shellOverlay.hidesTabBar = false
        }
    }
    val localContext = LocalContext.current
    val activity = localContext as? androidx.fragment.app.FragmentActivity
    val scope = rememberCoroutineScope()
    var bulkDeletion by remember { mutableStateOf(emptyList<LibraryDisplayItem>()) }
    var exportWorks by remember { mutableStateOf<List<SavedWork>?>(null) }
    var confirmRemoveOne by remember { mutableStateOf<String?>(null) }
    var createCollectionName by remember { mutableStateOf<String?>(null) }
    var addToQueueWorkId by remember { mutableStateOf<String?>(null) }
    var addToCollectionWorkId by remember { mutableStateOf<String?>(null) }
    var bulkPicker by remember { mutableStateOf<Pair<LibraryBulkPicker, List<SavedWork>>?>(null) }
    var showFilters by remember { mutableStateOf(false) }
    var editShelvesOpen by rememberSaveable { mutableStateOf(false) }
    val onEditShelves = remember(settingsRepository) {
        settingsRepository?.let { { editShelvesOpen = true } }
    }
    DebugShotEffect("library", ready = !state.loading) { showFilters = true }

    var confirmRemoveFromHistory by remember { mutableStateOf<String?>(null) }
    var confirmDeleteCollection by remember { mutableStateOf<String?>(null) }
    var confirmRemoveFromQueues by remember { mutableStateOf<String?>(null) }
    var rebuildWork by remember { mutableStateOf<SavedWork?>(null) }
    if (libraryChrome != null && section == null) {
        // iOS `selectableWorks`: what Hide Mature covers is drawn but never selected.
        val selectableIds = remember(state.items) { LibrarySelection.selectableIds(state.items) }
        val allSelected = selectableIds.isNotEmpty() &&
            state.selectedWorkIds.containsAll(selectableIds)
        // The filter stays reachable during Select: a row it hides leaves the selection, as in
        // the section lists (audits A5-5 and A12-4, the same fault on iOS).
        LaunchedEffect(selectableIds, state.selectedWorkIds, state.selectionMode) {
            val seen = LibrarySelection.visible(state.selectedWorkIds, selectableIds)
            if (state.selectionMode && seen.size != state.selectedWorkIds.size) viewModel.setSelection(seen)
        }
        val selectionTitle = if (state.selectionMode) {
            if (state.selectedCount == 0) "Select Works" else "${state.selectedCount} Selected"
        } else null
        SideEffect {
            libraryChrome.mounted = true
            libraryChrome.hideTabBar = state.selectionMode
            libraryChrome.selectionTitle = selectionTitle
            libraryChrome.allSelected = allSelected
            libraryChrome.selectionShowsList = state.selectionShowsList
            libraryChrome.showPrivacyToggle = state.showPrivacyToggle
            libraryChrome.revealAll = state.revealAllActive
            // iOS: Select while a visible, non-queue-only work exists; Filter while any work
            // passes privacy; Reading Insights by `showsReadingInsightsMenuEntry` (or Hide mode).
            libraryChrome.showsSelect = state.totalSaved - state.hiddenByPrivacyCount > 0
            libraryChrome.showsFilters = state.hasVisibleWorks
            libraryChrome.showsReadingInsights = state.showsReadingInsightsEntry
            libraryChrome.emptyMenuDestinations = LibraryEmptyState.moreMenuDestinations(state.showsEmptyLibrary)
            libraryChrome.filtersActive = state.hasActiveQueryOrFilters
            libraryChrome.filterBadgeCount = state.filters.activeCount + if (state.searchQuery.isBlank()) 0 else 1
            libraryChrome.washHue = state.continueReading.firstOrNull()?.item?.work
                ?.let { io.github.cidy02.kudos.home.HomeFacts.workHue(it.workFandoms, it.title) }
            libraryChrome.actions.onNewCollection = { createCollectionName = "" }
            libraryChrome.actions.onEditShelves = onEditShelves
            libraryChrome.actions.onShowFilters = { showFilters = true }
            libraryChrome.actions.onClearFilters = { viewModel.clearFilters(); viewModel.updateSearchQuery(""); viewModel.updateSort(LibrarySort.Natural) }
            libraryChrome.actions.onSelectAll = {
                viewModel.setSelection(if (allSelected) emptySet() else selectableIds)
            }
            libraryChrome.actions.onEnterSelect = { viewModel.enterSelectionMode() }
            libraryChrome.actions.onToggleSelectionList = viewModel::toggleSelectionList
            libraryChrome.actions.onTogglePrivacy = { viewModel.toggleRevealAll(activity) }
            libraryChrome.actions.onOpenReadingQueues = onOpenReadingQueues
            libraryChrome.actions.onOpenReadingStatistics = onOpenReadingStatistics
            libraryChrome.actions.onOpenRecentlyDeleted = onOpenRecentlyDeleted
            libraryChrome.actions.onOpenAO3List = onOpenAO3List
        }
        DisposableEffect(libraryChrome) {
            onDispose { libraryChrome.reset() }
        }
    }

    rebuildWork?.let { work ->
        workImporter?.let { importer ->
            io.github.cidy02.kudos.works.RebuildOriginalDialog(
                work = work, importer = importer, onDismiss = { rebuildWork = null }
            )
        }
    }

    bulkPicker?.let { (picker, works) ->
        when (picker) {
            LibraryBulkPicker.Tag -> WorkBulkTagSheet(
                workRepository = workRepository,
                workIds = works.map { it.id },
                palette = LocalKudosTokens.current.scopePalette,
                onDismiss = { bulkPicker = null }
            )
            LibraryBulkPicker.Queue -> QueueMembershipDialog(
                works = works,
                repository = queueRepository, importer = workImporter,
                onChanged = { scope.launch { viewModel.refresh() } },
                onDismiss = { bulkPicker = null },
                entryState = io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates.NEW
            )
            LibraryBulkPicker.Collection -> io.github.cidy02.kudos.ui.components.AddSelectionToCollectionDialog(
                selectedWorks = works, workRepository = workRepository,
                onAdded = {}, onDismiss = { bulkPicker = null }
            )
        }
    }

    exportWorks?.let { targets ->
        // iOS `WorkEPUBExportSheet` from the bulk bar: the exact works captured when it opened,
        // rechecked live against the Library and Hide Mature.
        val latest by rememberUpdatedState(state)
        WorkEpubExportSheet(
            works = targets,
            isAvailable = { work -> latest.collectionMembers.any { it.item.work.id == work.id && !it.item.work.isDeleted } },
            isConcealed = { work -> latest.concealsWork(work) },
            onDismiss = { exportWorks = null }
        )
    }
    if (bulkDeletion.isNotEmpty()) {
        val visibility = bulkDeletion.associate { it.item.work.id to it.privacyVisibility }
        DestructiveConfirmation(
            show = true,
            title = if (bulkDeletion.size == 1) "Delete 1 work?" else "Delete ${bulkDeletion.size} works?",
            text = workDeletionMessage(
                bulkDeletion.map { it.item.work },
                fileStore = workRepository.fileStore,
                visibility = { work -> visibility.getValue(work.id) }
            ),
            confirmText = "Delete",
            confirmBeforeDelete = true,
            onConfirm = {
                viewModel.bulkSoftDelete(visibility.keys)
                bulkDeletion = emptyList()
            },
            onDismissRequest = { bulkDeletion = emptyList() }
        )
    }

    DestructiveConfirmation(
        show = confirmRemoveFromQueues != null,
        title = "Remove this work?",
        text = "This work will leave every queue it is in. The work stays on this device.",
        confirmText = "Remove",
        confirmBeforeDelete = true,
        onConfirm = {
            val workId = confirmRemoveFromQueues ?: return@DestructiveConfirmation
            confirmRemoveFromQueues = null
            viewModel.removeFromAllQueuesOne(workId)
        },
        onDismissRequest = { confirmRemoveFromQueues = null }
    )

    DestructiveConfirmation(
        show = confirmRemoveFromHistory != null,
        title = "Remove this work?",
        text = "This work will leave your reading history. Reading it again brings it back.",
        confirmText = "Remove",
        confirmBeforeDelete = true,
        onConfirm = {
            val workId = confirmRemoveFromHistory ?: return@DestructiveConfirmation
            confirmRemoveFromHistory = null
            viewModel.removeFromHistoryOne(workId)
        },
        onDismissRequest = { confirmRemoveFromHistory = null }
    )

    DestructiveConfirmation(
        show = confirmDeleteCollection != null,
        title = "Delete this collection?",
        text = "Kudos will move this collection to Recently Deleted for 90 days. Its works will stay in your Library.",
        confirmText = "Delete",
        confirmBeforeDelete = true,
        onConfirm = {
            val collectionId = confirmDeleteCollection ?: return@DestructiveConfirmation
            confirmDeleteCollection = null
            viewModel.deleteCollection(collectionId)
        },
        onDismissRequest = { confirmDeleteCollection = null }
    )

    val removeOneMember = state.collectionMembers.firstOrNull { it.item.work.id == confirmRemoveOne }
    val removeOneWorks = listOfNotNull(removeOneMember?.item?.work)
    DestructiveConfirmation(
        show = confirmRemoveOne != null,
        title = "Delete this work?",
        text = workDeletionMessage(
            removeOneWorks,
            fileStore = workRepository.fileStore,
            visibility = { removeOneMember?.privacyVisibility ?: LibraryPrivacyVisibility.Visible }
        ),
        confirmText = "Delete",
        confirmBeforeDelete = shouldConfirmDelete(removeOneWorks, state.confirmBeforeDelete, workRepository.fileStore),
        onConfirm = {
            val workId = confirmRemoveOne ?: return@DestructiveConfirmation
            confirmRemoveOne = null
            viewModel.softDeleteOne(workId)
        },
        onDismissRequest = { confirmRemoveOne = null }
    )

    if (createCollectionName != null) {
        CollectionEditorSheet(
            workRepository = workRepository, existing = null, downloadQueue = downloadQueue,
            onDismiss = { createCollectionName = null },
            onSaved = { createCollectionName = null; onOpenCollection(it.id) }
        )
    }

    addToQueueWorkId?.let { workId ->
        QueueMembershipDialog(
            works = state.collectionMembers.filter { it.item.work.id == workId }.map { it.item.work },
            repository = queueRepository, importer = workImporter,
            onChanged = { scope.launch { viewModel.refresh() } },
            onDismiss = { addToQueueWorkId = null }
        )
    }

    addToCollectionWorkId?.let { workId ->
        AddToCollectionDialog(
            workId = workId,
            collections = state.collections,
            workRepository = workRepository,
            scope = scope,
            onSetMembership = { collectionId, member ->
                viewModel.setCollectionMembership(workId, collectionId, member)
            },
            onDismiss = { addToCollectionWorkId = null }
        )
    }

    val arrangementFlow = remember(settingsRepository) {
        settingsRepository?.settings?.map { it.app.libraryPageArrangement }
            ?: kotlinx.coroutines.flow.flowOf(null)
    }
    val arrangement by arrangementFlow.collectAsState(initial = null)
    val effectiveArrangement = arrangement ?: LibraryPageArrangement.Default
    val downloads = remember(state.collectionMembers, section) {
        if (section != null && section != LibrarySectionKind.Downloaded) emptyList()
        else LibrarySectionKind.Downloaded.unfilteredItems(state).map { it.item.work }
    }
    val downloadKeys = remember(downloads) {
        downloads.map { Triple(it.id, it.downloadedAt, it.epubDigest) }
    }
    // Read local file sizes only when the downloaded set or EPUB identity changes.
    val downloadSizes by produceState(emptyMap<String, Long>(), workRepository, downloadKeys) {
        value = downloads.mapNotNull { work ->
            workRepository.fileStore.workEpubSize(work.id)?.let { work.id to it }
        }.toMap()
    }
    val allWorksCount = remember(section, state.collectionMembers) {
        if (section == null) state.libraryAllWorksCount else 0
    }
    val importedShelf = remember(section, state.collectionMembers, state.searchQuery, state.filters) {
        if (section == null) libraryImportedShelf(state) else emptyList()
    }
    val userQueues = remember(state.readingQueues) { state.readingQueues.filterNot { it.isSystemQueue } }
    val shelfCounts = remember(section, state, userQueues.size, importedShelf.size) {
        if (section == null) libraryShelfCounts(state, userQueues.size, importedShelf.size) else emptyMap()
    }
    val headerFacts = LibraryHeaderFacts(
        workCount = allWorksCount,
        downloadedCount = downloads.size,
        byteText = LocalStorageFootprint.formatted(downloads.sumOf { downloadSizes[it.id] ?: 0L })
    )
    if (editShelvesOpen && settingsRepository != null && section == null) {
        LibraryEditShelvesDialog(
            arrangement = effectiveArrangement,
            counts = shelfCounts,
            allWorksCount = headerFacts.workCount,
            onEdit = { transform -> scope.launch { settingsRepository.editLibraryPageArrangement(transform) } },
            onDismiss = { editShelvesOpen = false }
        )
    }

    // Fix round 2, review N2: the picks are shown in this window, whatever another window holds.
    val importWindow = io.github.cidy02.kudos.works.LocalImportWindow.current
    // Fix round 3, review N6: this window's own progress, so a pass stalled in another window
    // neither shows here nor disables Import Files.
    val anyImportProgress by io.github.cidy02.kudos.works.ExternalFileImport.progress.collectAsState()
    val windowImportProgress by io.github.cidy02.kudos.works.ExternalFileImport.windowProgress.collectAsState()
    val importProgress = io.github.cidy02.kudos.works.ExternalFileImport
        .progressFor(importWindow, windowImportProgress, anyImportProgress)
    val importFilesLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<android.net.Uri> ->
        // The app's one import path (as Settings › Import): download-date confirmation,
        // import and the summary notice, as iOS's shared `workFileImporter`.
        io.github.cidy02.kudos.works.ExternalFileImport.offer(uris, importWindow)
    }
    if (section == null && state.showsEmptyLibrary && !state.selectionMode) {
        val tokens = LocalKudosTokens.current
        Box(
            Modifier.fillMaxSize()
                .background(if (tokens.theme == ReaderTheme.Light) tokens.cardFill else tokens.background)
        ) {
            LibraryEmptyLibraryView(
                importProgress = importProgress,
                canImport = workImporter != null,
                onBrowse = onOpenBrowse,
                onImportFiles = { importFilesLauncher.launch(io.github.cidy02.kudos.settings.EpubOpenMimeTypes) }
            )
        }
    } else LibraryContent(
        arrangement = effectiveArrangement,
        onEditShelves = onEditShelves,
        headerFacts = headerFacts,
        shelfCounts = shelfCounts,
        importedShelf = importedShelf,
        userQueues = userQueues,
        downloadSizes = downloadSizes,
        state = state,
        section = section,
        onShowFilters = { showFilters = true },
        onFiltersChange = viewModel::updateFilters,
        onUpdateSearchQuery = viewModel::updateSearchQuery,
        onUpdateSort = viewModel::updateSort,
        onSetFandomFilter = viewModel::setFandomFilter,
        onCompletionFilterChange = { completion ->
            viewModel.updateFilters(state.filters.copy(completion = completion))
        },
        onClearFilters = { viewModel.clearFilters(); viewModel.updateSearchQuery(""); viewModel.updateSort(LibrarySort.Natural) },
        onOpenWork = onOpenWork,
        onOpenReader = onOpenReader,
        onOpenReadingQueues = onOpenReadingQueues,
        onOpenRecentlyDeleted = onOpenRecentlyDeleted,
        onOpenReadingStatistics = onOpenReadingStatistics,
        onOpenCollections = onOpenCollections,
        onOpenQueue = onOpenQueue,
        onOpenCollection = onOpenCollection,
        onOpenSection = onOpenSection,
        onEnterSelection = { viewModel.enterSelectionMode() },
        onExitSelection = viewModel::exitSelectionMode,
        onToggleSelection = viewModel::toggleWorkSelection,
        onSetSelection = viewModel::setSelection,
        bulkActions = LibraryBulkActions(
            onExport = { works -> exportWorks = works },
            onAddToQueue = { bulkPicker = LibraryBulkPicker.Queue to it },
            onAddToCollection = { bulkPicker = LibraryBulkPicker.Collection to it },
            onWantToRead = viewModel::bulkSetWantToRead,
            onTag = { bulkPicker = LibraryBulkPicker.Tag to it },
            onSetFinished = viewModel::bulkSetFinished,
            onSetDownloaded = viewModel::bulkSetSaved,
            onSetFavorite = viewModel::bulkSetFavorite,
            onDelete = { bulkDeletion = it }
        ),
        onToggleFavoriteOne = viewModel::toggleFavoriteOne,
        onToggleFinishedOne = viewModel::toggleFinishedOne,
        onRemoveOne = { confirmRemoveOne = it },
        onRemoveFromHistory = { confirmRemoveFromHistory = it },
        onRemoveFromAllQueues = { confirmRemoveFromQueues = it },
        onDeleteCollection = { confirmDeleteCollection = it },
        onDownloadAction = viewModel::performDownloadAction,
        onToggleSavedForLaterOne = viewModel::toggleSavedForLaterOne,
        onRevealWork = { viewModel.revealWork(it, activity) },
        onAddToQueue = { addToQueueWorkId = it },
        onAddToCollection = { addToCollectionWorkId = it },
        onOpenComments = onOpenComments,
        onOpenAO3List = onOpenAO3List,
        ao3ListCount = ao3ListCount,
        canRebuildFromOriginal = { work ->
            workImporter?.canRebuildFromOriginal(work) == true
        },
        onRebuildFromOriginal = { work -> rebuildWork = work },
        onTogglePrivacy = { viewModel.toggleRevealAll(activity) },
        onFavoriteScopeChange = viewModel::updateFavoriteScope,
        onFavoriteOrderChange = viewModel::updateFavoriteOrder,
        onTagsUnreadChange = viewModel::updateTagsUnreadOnly,
        favoriteAuthors = authorNewestWorks?.let {
            FavoriteAuthorsNewestWork(it, viewModel::updateFavoriteAuthorFilter, onOpenRemoteWork)
        },
        onOpenAffinity = { scope, row ->
            when (scope) {
                FavoriteScope.Authors -> row.username?.let(onOpenAuthor)
                FavoriteScope.Fandoms -> onFilterLibraryFandom(row.name)
                FavoriteScope.Tags -> onFilterLibraryTag(row.name)
                FavoriteScope.Works -> Unit
            }
        },
        onHistoryGroupingChange = viewModel::updateHistoryGrouping,
        onKeepInProgress = viewModel::keepInProgress,
        onRefresh = { visible ->
            viewModel.refresh()
            metadataRefresh?.refresh(visible)
        }
    )

    if (showFilters) {
        val filterItems = remember(section, state.collectionMembers) {
            section?.unfilteredItems(state) ?: state.collectionMembers.filterNot { it.item.work.isQueueOnlyWork }
        }
        LibraryFilterPanel(
            filters = state.filters,
            sort = state.sort,
            userTags = state.userTags,
            collections = state.collections,
            matchingItems = filterItems,
            onFiltersChange = viewModel::updateFilters,
            onSortChange = viewModel::updateSort,
            onApply = { showFilters = false },
            onClear = viewModel::clearFilters,
            onDismiss = { showFilters = false },
            searchQuery = state.searchQuery,
            onSearchQueryChange = viewModel::updateSearchQuery
        )
    }
}

@Composable
private fun LibraryContent(
    state: LibraryUiState,
    section: LibrarySectionKind?,
    onShowFilters: () -> Unit,
    onFiltersChange: (LibraryFilterState) -> Unit,
    onUpdateSearchQuery: (String) -> Unit,
    onUpdateSort: (LibrarySort) -> Unit,
    onSetFandomFilter: (String?) -> Unit,
    onCompletionFilterChange: (LibraryCompletionFilter) -> Unit,
    onClearFilters: () -> Unit,
    onOpenWork: (String) -> Unit,
    onOpenReader: (String) -> Unit,
    onOpenRecentlyDeleted: () -> Unit,
    onOpenReadingQueues: () -> Unit,
    onOpenReadingStatistics: () -> Unit,
    onOpenCollections: () -> Unit,
    onOpenQueue: (String) -> Unit,
    onOpenCollection: (String) -> Unit,
    onOpenSection: (LibrarySectionKind) -> Unit,
    onEnterSelection: () -> Unit,
    onExitSelection: () -> Unit,
    onToggleSelection: (String) -> Unit,
    onSetSelection: (Set<String>) -> Unit,
    bulkActions: LibraryBulkActions,
    onToggleFavoriteOne: (String) -> Unit,
    onToggleFinishedOne: (String) -> Unit,
    onRemoveOne: (String) -> Unit,
    onRemoveFromHistory: (String) -> Unit,
    onRemoveFromAllQueues: (String) -> Unit,
    onDeleteCollection: (String) -> Unit,
    onDownloadAction: (String, WorkDownloadAction) -> Unit,
    onToggleSavedForLaterOne: (String, Boolean) -> Unit = { _, _ -> },
    onRevealWork: (String) -> Unit,
    onAddToQueue: (String) -> Unit,
    onAddToCollection: (String) -> Unit,
    onOpenComments: (Long) -> Unit,
    onOpenAO3List: (AccountListType) -> Unit,
    ao3ListCount: (AccountListType) -> String?,
    canRebuildFromOriginal: suspend (SavedWork) -> Boolean,
    onRebuildFromOriginal: (SavedWork) -> Unit,
    onTogglePrivacy: () -> Unit,
    onFavoriteScopeChange: (FavoriteScope) -> Unit,
    onFavoriteOrderChange: (ReadingAffinities.Order) -> Unit,
    onTagsUnreadChange: (Boolean) -> Unit,
    favoriteAuthors: FavoriteAuthorsNewestWork? = null,
    onOpenAffinity: (FavoriteScope, ReadingAffinities.Row) -> Unit,
    onHistoryGroupingChange: (LibraryHistoryGrouping) -> Unit,
    onKeepInProgress: (String) -> Unit,
    onRefresh: suspend (List<SavedWork>) -> Unit,
    arrangement: LibraryPageArrangement,
    onEditShelves: (() -> Unit)?,
    headerFacts: LibraryHeaderFacts,
    shelfCounts: Map<LibraryShelf, Int>,
    importedShelf: List<LibraryDisplayItem>,
    userQueues: List<LibraryQueuePreview>,
    downloadSizes: Map<String, Long>
) {
    val tokens = LocalKudosTokens.current
    val bottomPad = if (state.selectionMode) 88.dp else 12.dp
    // iOS `allowsSelection`: only an uncovered work can be picked, on the carousels and the list.
    val selectableIds = remember(state.items) { LibrarySelection.selectableIds(state.items) }
    val showsSelectionList = state.selectionMode && state.selectionShowsList
    val cardActions = LibraryCardActions(
        onOpenWork = onOpenWork,
        onOpenReader = onOpenReader,
        onToggleFavorite = onToggleFavoriteOne,
        onToggleFinished = onToggleFinishedOne,
        onRemove = onRemoveOne,
        onDownloadAction = onDownloadAction,
        onToggleSavedForLater = onToggleSavedForLaterOne,
        onSelect = { id ->
            if (section != null || id in selectableIds) {
                if (!state.selectionMode) onEnterSelection()
                onToggleSelection(id)
            }
        },
        onReveal = onRevealWork,
        onAddToQueue = onAddToQueue,
        onAddToCollection = onAddToCollection,
        onOpenComments = onOpenComments,
        canRebuildFromOriginal = canRebuildFromOriginal,
        onRebuildFromOriginal = onRebuildFromOriginal
    )

    if (section != null) {
        LibrarySectionContent(
            kind = section,
            state = state,
            downloadSizes = downloadSizes,
            cardActions = cardActions,
            onShowFilters = onShowFilters,
            onFiltersChange = onFiltersChange,
            onClearFilters = {
                onClearFilters()
                onUpdateSort(LibrarySort.Natural)
            },
            onCompletionFilterChange = onCompletionFilterChange,
            onTogglePrivacy = onTogglePrivacy,
            onEnterSelection = onEnterSelection,
            onExitSelection = onExitSelection,
            onToggleSelection = onToggleSelection,
            onSetSelection = onSetSelection,
            bulkActions = bulkActions,
            onRemoveFromHistory = onRemoveFromHistory,
            onRemoveFromAllQueues = onRemoveFromAllQueues,
            onFavoriteScopeChange = onFavoriteScopeChange,
            onFavoriteOrderChange = onFavoriteOrderChange,
            onTagsUnreadChange = onTagsUnreadChange,
            favoriteAuthors = favoriteAuthors,
            onOpenAffinity = onOpenAffinity,
            onHistoryGroupingChange = onHistoryGroupingChange,
            onKeepInProgress = onKeepInProgress,
            onRefresh = onRefresh
        )
        return
    }

    Box(
        modifier = Modifier.fillMaxSize()
            .background(if (tokens.theme == ReaderTheme.Light) tokens.cardFill else tokens.background)
    ) {
        KudosRefreshBox(onRefresh = {
            val visible = if (showsSelectionList) state.items else
                (state.continueReading.take(ShelfLimit) + state.savedForLater.take(ShelfLimit) +
                    state.finished.take(ShelfLimit) + state.downloaded.take(ShelfLimit))
            onRefresh(visible.map { it.item.work })
        }, modifier = Modifier.fillMaxSize()) {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                top = 8.dp,
                bottom = bottomPad
            ),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            if (state.loading) {
                item {
                    LoadingStateCard(
                        "Loading your Library",
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )
                }
                return@LazyColumn
            }

            state.error?.let { error ->
                item {
                    ErrorStateCard(
                        title = "Library could not load",
                        message = error,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )
                }
                return@LazyColumn
            }

            if (!state.selectionMode) {
                item(key = "all-works-link") {
                    LibraryAllWorksLink(headerFacts) { onOpenSection(LibrarySectionKind.AllWorks) }
                }
            } else if (!showsSelectionList) {
                // iOS libraryHeaderLink in select mode: "N of M selected" over the carousels.
                item(key = "selection-count") {
                    LibrarySelectionCountLine(
                        selected = state.selectedWorkIds.count { it in selectableIds },
                        selectable = selectableIds.size
                    )
                }
            }

            if (!showsSelectionList &&
                (state.topFandoms.isNotEmpty() || state.filters.hasActiveFilters)
            ) {
                item {
                    FandomFilterChips(
                        palette = tokens.scopePalette,
                        topFandoms = state.topFandoms,
                        selectedFandom = state.filters.fandoms.singleOrNull(),
                        hasActiveFilters = state.filters.hasActiveFilters,
                        onSelectAll = { onSetFandomFilter(null) },
                        onSelectFandom = { onSetFandomFilter(it) },
                        onReset = onClearFilters,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )
                }
            }

            if (showsSelectionList) {
                items(state.items, key = { "sel-${it.item.work.id}" }) { display ->
                    LibrarySubjectLedgerRow(
                        display = display,
                        kind = LibrarySectionKind.AllWorks,
                        actions = cardActions,
                        onRemoveFromHistory = onRemoveFromHistory,
                        onRemoveFromAllQueues = onRemoveFromAllQueues,
                        selecting = true,
                        selected = display.item.work.id in selectableIds && display.item.work.id in state.selectedWorkIds,
                        showsZeroStats = state.showsZeroStats,
                        shelfLedger = LibraryLedgerChrome.Plain
                    )
                }
            } else {
                items(arrangement.sections.filter { LibraryShelf.fromId(it.id) != null }, key = { "shelf-${it.id}" }) { section ->
                    val shelf = requireNotNull(LibraryShelf.fromId(section.id))
                    val layout = if (section.style == LibraryStyleList) WorkSectionLayout.Ledger else WorkSectionLayout.Shelves
                    when (shelf) {
                        LibraryShelf.Collections -> CollectionsShelf(
                            collections = state.collections,
                            allItems = state.collectionMembers,
                            layout = layout,
                            onSeeAll = onOpenCollections,
                            onOpenCollection = onOpenCollection,
                            onDeleteCollection = onDeleteCollection
                        )
                        LibraryShelf.Queues -> ReadingQueuesShelf(
                            queues = userQueues,
                            visibleWorkIds = remember(state.collectionMembers) {
                                LibraryPrivacy.nameableWorks(state.collectionMembers).map { it.id }.toSet()
                            },
                            layout = layout,
                            onSeeAll = onOpenReadingQueues,
                            onOpenQueue = onOpenQueue
                        )
                        else -> {
                            val kind = shelfKind(shelf)
                            LibraryDashboardWorkSection(
                                shelf = shelf,
                                kind = kind,
                                items = remember(kind, state.sort, importedShelf, kind.items(state)) {
                                    val items = if (shelf == LibraryShelf.Imported) importedShelf else kind.items(state)
                                    if (state.sort == LibrarySort.Natural) items else LibraryQuery.sortDisplayItems(items, state.sort)
                                },
                                layout = layout,
                                showsZeroStats = state.showsZeroStats,
                                readingSessions = state.readingSessions,
                                downloadSizes = downloadSizes,
                                onSeeAll = { onOpenSection(kind) },
                                actions = cardActions,
                                onRemoveFromHistory = onRemoveFromHistory,
                                onRemoveFromAllQueues = onRemoveFromAllQueues,
                                selecting = state.selectionMode,
                                selectedIds = if (state.selectionMode) {
                                    state.selectedWorkIds.intersect(selectableIds)
                                } else emptySet()
                            )
                        }
                    }
                }
                if (arrangement.buttons.any { LibraryShelf.fromId(it) != null }) item(key = "shelf-buttons") {
                    LibraryShelfButtons(
                        buttons = arrangement.buttons.mapNotNull(LibraryShelf::fromId),
                        counts = shelfCounts,
                        onOpen = { shelf ->
                            when (shelf) {
                                LibraryShelf.Queues -> onOpenReadingQueues()
                                LibraryShelf.Collections -> onOpenCollections()
                                else -> onOpenSection(shelfKind(shelf))
                            }
                        },
                        onEditShelves = onEditShelves
                    )
                }
                item { LibraryOnAO3Panel(ao3ListCount, onOpenAO3List) }
                if (state.recentlyDeletedCount > 0) {
                    item {
                        RecentlyDeletedRow(
                            count = state.recentlyDeletedCount,
                            onClick = onOpenRecentlyDeleted
                        )
                    }
                }
            }
        }
        }

        if (state.selectionMode) {
            LibrarySelectionActionBar(
                selection = state.items.filter { it.item.work.id in state.selectedWorkIds },
                actions = bulkActions,
                onDone = onExitSelection,
                modifier = Modifier.align(Alignment.BottomCenter)
            )
        }
    }
}

@Composable
private fun LibraryOnAO3Panel(countFor: (AccountListType) -> String?, onOpen: (AccountListType) -> Unit) {
    val tokens = LocalKudosTokens.current
    val routes = listOf(
        Triple(AccountListType.MarkedForLater, "Marked for Later", Icons.Outlined.Schedule),
        Triple(AccountListType.Bookmarks, "Bookmarks", Icons.Outlined.BookmarkBorder),
        Triple(AccountListType.Subscriptions, "Subscriptions", Icons.Outlined.NotificationsNone),
        Triple(AccountListType.History, "AO3 History", Icons.Outlined.History)
    )
    val large = isAccessibilityFontScale()
    Column {
        LibraryShelfHeader("On AO3")
        routes.forEachIndexed { index, (route, title, icon) ->
            val count = countFor(route)
            val text: @Composable (Modifier) -> Unit = { modifier ->
                Text(title, modifier, fontSize = 16.sp, color = tokens.primaryInk)
            }
            val figure: @Composable () -> Unit = {
                if (count != null) Text(count, color = tokens.secondaryInk, fontSize = 16.sp,
                    style = androidx.compose.ui.text.TextStyle(fontFeatureSettings = "tnum"))
            }
            val chevron: @Composable () -> Unit = {
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(16.dp), tint = tokens.tertiaryInk)
            }
            val row = Modifier.fillMaxWidth().clickable(role = Role.Button) { onOpen(route) }
                .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 6.dp)
            if (large && count != null) {
                Column(row, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    text(Modifier)
                    figure()
                }
            } else {
                Row(row, horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (!large) Icon(icon, null, Modifier.size(22.dp), tint = tokens.accentInk)
                    text(Modifier.weight(1f))
                    figure()
                    chevron()
                }
            }
            if (index < routes.lastIndex) {
                HorizontalDivider(
                    Modifier.padding(start = if (large) 16.dp else 50.dp, end = 16.dp),
                    thickness = 0.5.dp, color = tokens.separator
                )
            }
        }
    }
}

internal fun shelfKind(shelf: LibraryShelf): LibrarySectionKind = when (shelf) {
    LibraryShelf.Favourites -> LibrarySectionKind.Favorites
    LibraryShelf.Downloaded -> LibrarySectionKind.Downloaded
    LibraryShelf.WantToRead -> LibrarySectionKind.SavedForLater
    LibraryShelf.ReadingNow -> LibrarySectionKind.ReadingNow
    LibraryShelf.Finished -> LibrarySectionKind.Finished
    LibraryShelf.History -> LibrarySectionKind.History
    LibraryShelf.Imported -> LibrarySectionKind.Imported
    LibraryShelf.Collections, LibraryShelf.Queues -> error("Shelf has a dedicated destination")
}

@Composable
private fun LibraryDashboardWorkSection(
    shelf: LibraryShelf,
    kind: LibrarySectionKind,
    items: List<LibraryDisplayItem>,
    layout: WorkSectionLayout,
    showsZeroStats: Boolean,
    readingSessions: List<io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity>,
    downloadSizes: Map<String, Long>,
    onSeeAll: () -> Unit,
    actions: LibraryCardActions,
    onRemoveFromHistory: (String) -> Unit,
    onRemoveFromAllQueues: (String) -> Unit,
    selecting: Boolean = false,
    selectedIds: Set<String> = emptySet()
) {
    val countText = if (shelf == LibraryShelf.Downloaded && items.isNotEmpty()) {
        val bytes = items.sumOf { downloadSizes[it.item.work.id] ?: 0L }
        "${items.size.compactCount()} · ${LocalStorageFootprint.formatted(bytes)}"
    } else java.text.NumberFormat.getIntegerInstance().format(items.size)
    val favouriteFooters = remember(shelf, readingSessions) {
        if (shelf == LibraryShelf.Favourites) libraryFavouriteFooters(readingSessions) else emptyMap()
    }
    LibraryDashboardShelf(shelf.displayTitle, items.size, kind.emptyMessage, onSeeAll, countText, kind.emptyStateIcon) {
        if (layout == WorkSectionLayout.Shelves) {
            LibraryShelfCarousel(shelf.displayTitle, items, key = { it.item.work.id }, onSeeAll = onSeeAll) { display, modifier ->
                val work = display.item.work
                LibrarySubjectWorkCard(
                    display, kind, actions,
                    selected = work.id in selectedIds,
                    selecting = selecting,
                    footerOverride = favouriteFooters[work.id].takeIf { work.isFinished || (work.readingProgressFraction() ?: 0.0) <= 0.0 },
                    modifier = if (isAccessibilityFontScale()) modifier else
                        modifier.width(120.dp * androidx.compose.ui.platform.LocalDensity.current.fontScale),
                    dashboard = true,
                    downloadMetadata = if (shelf == LibraryShelf.Downloaded) libraryDownloadedMetadata(work, downloadSizes) else null
                )
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items.take(ShelfLimit).forEach { display ->
                    LibrarySubjectLedgerRow(
                        display = display,
                        kind = kind,
                        actions = actions,
                        onRemoveFromHistory = onRemoveFromHistory,
                        onRemoveFromAllQueues = onRemoveFromAllQueues,
                        selecting = selecting,
                        selected = display.item.work.id in selectedIds,
                        showsZeroStats = showsZeroStats,
                        shelfLedger = LibraryLedgerChrome.Card
                    )
                }
            }
        }
    }
}

private fun libraryDownloadedMetadata(work: SavedWork, sizes: Map<String, Long>): String =
    listOfNotNull(
        work.downloadedAt?.let(::libraryShortDate),
        sizes[work.id]?.let(LocalStorageFootprint::formatted)
    ).joinToString(" · ")

private fun libraryShortDate(date: Instant): String =
    java.time.format.DateTimeFormatter.ofPattern("MMM d").withZone(java.time.ZoneId.systemDefault()).format(date)

private fun libraryFavouriteFooters(
    sessions: List<io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity>
): Map<String, String> =
    sessions.filter { it.didFinish }.groupBy { it.workID }.mapValues { (_, finishes) ->
        val date = libraryShortDate(finishes.maxOf { it.endedAt })
        if (finishes.size == 1) "Read $date" else "Read ×${finishes.size} · $date"
    }

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun LibrarySubjectWorkCard(
    display: LibraryDisplayItem,
    kind: LibrarySectionKind,
    actions: LibraryCardActions,
    selected: Boolean = false,
    selecting: Boolean = false,
    footerOverride: String? = null,
    modifier: Modifier = Modifier,
    downloadMetadata: String? = null,
    dashboard: Boolean = false
) {
    val work = display.item.work
    val obscured = display.privacyVisibility == LibraryPrivacyVisibility.Obscured
    var menuOpen by remember(work.id) { mutableStateOf(false) }
    val progress = work.readingProgressFraction()
    Box(modifier, propagateMinConstraints = true) {
        Box(
            Modifier.combinedClickable(
                onClick = {
                    when {
                        selecting -> actions.onSelect(work.id)
                        obscured -> actions.onReveal(work.id)
                        work.hasEpub -> actions.onOpenReader(work.id)
                        else -> actions.onOpenWork(work.id)
                    }
                },
                onLongClick = { if (!obscured && !selecting) menuOpen = true }
            ),
            propagateMinConstraints = true
        ) {
            SubjectWorkCoverCard(
                work = work,
                obscured = obscured,
                footer = footerOverride ?: if (dashboard && kind == LibrarySectionKind.Finished) "Finished" else null,
                progress = if (kind == LibrarySectionKind.ReadingNow) progress else null,
                isSelecting = selecting,
                isSelected = selected,
                useChapterLengths = true,
                metadataOverride = downloadMetadata
            )
        }
        LibraryWorkMenu(menuOpen, { menuOpen = false }, work, actions)
    }
}

private enum class LibrarySectionDisplayMode { Detailed, Ledger, Compact }

@Composable
internal fun LibrarySubjectLedgerRow(
    display: LibraryDisplayItem,
    kind: LibrarySectionKind,
    actions: LibraryCardActions,
    onRemoveFromHistory: (String) -> Unit,
    onRemoveFromAllQueues: (String) -> Unit,
    selected: Boolean = false,
    selecting: Boolean = false,
    showsZeroStats: Boolean = true,
    expandAll: Boolean = false,
    abandoned: Boolean = false,
    onKeepInProgress: (String) -> Unit = {},
    ledger: Boolean = kind.defaultsToLedgerRows,
    summary: WorkReadingSummary? = null,
    shelfLedger: LibraryLedgerChrome? = null
) {
    val work = display.item.work
    val obscured = display.privacyVisibility == LibraryPrivacyVisibility.Obscured
    var menuOpen by remember(work.id) { mutableStateOf(false) }
    val progress = work.readingProgressFraction() ?: 0.0
    val row: @Composable () -> Unit = {
        Column {
            if (ledger && shelfLedger == null) {
                val (chapterBarLayout, chapterProgressLabel) = io.github.cidy02.kudos.works.rememberWorkChapterBarState(work)
                io.github.cidy02.kudos.ui.subject.WorkLedgerRow(
                    title = work.title,
                    author = work.author.ifBlank { "Anonymous" },
                    fandoms = work.workFandoms,
                    metadata = HomeFacts.localWorkFigures(work.wordCount, work.chapters).joinToString(" · "),
                    progress = progress,
                    downloadFraction = io.github.cidy02.kudos.ui.subject.rememberWorkDownloadFraction(work),
                    progressState = if (progress <= 0.0) null else if (progress >= 1.0) "Finished" else "Reading",
                    rating = work.rating,
                    categories = work.workCategories,
                    warnings = work.workWarnings,
                    isComplete = work.knownCompletion,
                    obscured = obscured,
                    favorite = work.isFavorite,
                    selected = selected,
                    selecting = selecting,
                    muted = abandoned,
                    onClick = {
                        when {
                            selecting -> actions.onSelect(work.id)
                            obscured -> actions.onReveal(work.id)
                            work.hasEpub -> actions.onOpenReader(work.id)
                            else -> actions.onOpenWork(work.id)
                        }
                    },
                    onLongClick = { if (!obscured && !selecting) menuOpen = true },
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                    chapterBarLayout = chapterBarLayout,
                    chapterProgressLabel = chapterProgressLabel,
                    circularSelection = true
                )
            } else {
                SensitiveWorkRow(
                    work = work,
                    showsZeroStats = showsZeroStats,
                    mutedHistory = abandoned,
                    onOpenWork = {
                        if (work.hasEpub) actions.onOpenReader(work.id) else actions.onOpenWork(work.id)
                    },
                    selecting = selecting,
                    selected = selected,
                    obscured = obscured,
                    expandAll = expandAll,
                    ledger = shelfLedger != null,
                    libraryLedger = shelfLedger,
                    circularSelection = true,
                    onSelect = { actions.onSelect(work.id) },
                    onReveal = { actions.onReveal(work.id) },
                    onLongClick = { if (!obscured && !selecting) menuOpen = true },
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                )
            }
            if (shelfLedger == LibraryLedgerChrome.Plain) {
                HorizontalDivider(Modifier.padding(horizontal = 16.dp), thickness = 0.5.dp,
                    color = LocalKudosTokens.current.separator)
            }
            ReadingHistoryFactsStrip(summary, kind, work.postedChapterCount)
            if (abandoned && !selecting) {
                MoveBackToInProgressButton { onKeepInProgress(work.id) }
            }
        }
    }
    if (selecting || obscured) {
        row()
    } else {
        SwipeActionRow(
            leading = leadingSwipeActions(work, kind, actions),
            trailing = trailingSwipeActions(work, kind, actions, onRemoveFromHistory, onRemoveFromAllQueues),
            content = row
        )
    }
    LibraryWorkMenu(menuOpen, { menuOpen = false }, work, actions)
}

@Composable
internal fun leadingSwipeActions(
    work: SavedWork,
    kind: LibrarySectionKind,
    actions: LibraryCardActions
): List<SwipeAction> {
    val tokens = LocalKudosTokens.current
    return buildList {
        if (kind == LibrarySectionKind.History || kind == LibrarySectionKind.Favorites) {
            add(
                SwipeAction(
                    if (work.isQueuedForLater) "Remove from Saved for Later" else "Save for Later",
                    Icons.Outlined.Schedule,
                    tokens.accent
                ) { actions.onToggleSavedForLater(work.id, work.isQueuedForLater) }
            )
        }
        WorkDownloadSemantics.action(
            work.hasEpub,
            work.isDownloaded,
            work.hasAo3WorkId,
            work.keptOfflineBy
        )?.takeIf { it !is WorkDownloadAction.KeptBy }?.let { action ->
            add(
                SwipeAction(
                    if (action == WorkDownloadAction.RemoveDownload) "Remove Download" else "Download",
                    Icons.Outlined.CloudDownload,
                    Color(0xFF2E7D32)
                ) { actions.onDownloadAction(work.id, action) }
            )
        }
        if (kind != LibrarySectionKind.Favorites) {
            add(
                SwipeAction(
                    if (work.isFavorite) "Unfavorite" else "Favorite",
                    Icons.Outlined.Star,
                    Color(0xFFF9A825)
                ) { actions.onToggleFavorite(work.id) }
            )
        }
    }
}

@Composable
internal fun trailingSwipeActions(
    work: SavedWork,
    kind: LibrarySectionKind,
    actions: LibraryCardActions,
    onRemoveFromHistory: (String) -> Unit,
    onRemoveFromAllQueues: (String) -> Unit
): List<SwipeAction> = when {
    kind == LibrarySectionKind.Favorites -> listOf(
        SwipeAction("Unfavorite", Icons.Outlined.Star, Color(0xFFF9A825)) {
            actions.onToggleFavorite(work.id)
        }
    )
    kind == LibrarySectionKind.History -> listOf(
        SwipeAction("Remove", Icons.Outlined.RemoveCircleOutline, MaterialTheme.colorScheme.error) {
            onRemoveFromHistory(work.id)
        }
    )
    work.isQueueOnlyWork -> listOf(
        SwipeAction("Remove", Icons.Outlined.RemoveCircleOutline, MaterialTheme.colorScheme.error) {
            onRemoveFromAllQueues(work.id)
        }
    )
    else -> listOf(
        SwipeAction("Delete", Icons.Outlined.Delete, MaterialTheme.colorScheme.error) {
            actions.onRemove(work.id)
        }
    )
}

@Composable
internal fun LibraryWorkMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    work: SavedWork,
    actions: LibraryCardActions,
    scopedRemovalLabel: String? = null,
    onScopedRemove: () -> Unit = {},
    showSelect: Boolean = true,
    remote: Boolean = false,
    showDelete: Boolean = true,
    queueActions: QueueItemMenuActions? = null
) {
    val ao3Id = io.github.cidy02.kudos.works.WorkIdentityIndex.ao3WorkId(work)
    var inSavedForLater by remember(work.id, work.isQueuedForLater) { mutableStateOf(work.isQueuedForLater) }
    var canRebuild by remember(work.id) { mutableStateOf(false) }
    LaunchedEffect(expanded, work.id) {
        canRebuild = expanded && actions.canRebuildFromOriginal(work)
        if (expanded) actions.isInSavedForLater?.let { inSavedForLater = it(work.id) }
    }
    val menuContext = LocalContext.current
    val canShare by workMenuCanShare(expanded && queueActions == null, work)
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        if (work.hasEpub || (actions.canReadWithoutCopy && work.hasAo3WorkId)) {
            ContextMenuItem(Icons.AutoMirrored.Outlined.MenuBook, "Read", {
                onDismiss(); actions.onOpenReader(work.id)
            })
        }
        // iOS WorkCardActions: a work menu's top row ends with Share (WorkShareLink: the AO3
        // page, an http(s) source, then the EPUB on disk). A queue row has its own below.
        if (queueActions == null && canShare) {
            ContextMenuItem(Icons.Outlined.Share, "Share", {
                onDismiss(); shareWorkFromMenu(menuContext, work)
            })
        }
        queueActions?.sortIntoLine?.let { sort ->
            ContextMenuItem(Icons.AutoMirrored.Outlined.PlaylistAdd, "Sort into line", {
                onDismiss(); sort()
            })
        }
        queueActions?.moveToTop?.let { move ->
            ContextMenuItem(Icons.Filled.KeyboardArrowUp, "To Top", {
                onDismiss(); move()
            })
        }
        queueActions?.moveToBottom?.let { move ->
            ContextMenuItem(Icons.Filled.KeyboardArrowDown, "To Bottom", {
                onDismiss(); move()
            })
        }
        queueActions?.share?.let { share ->
            ContextMenuItem(Icons.Outlined.Share, "Share", {
                onDismiss(); share()
            })
        }
        if (queueActions != null) HorizontalDivider()
        // iOS: Move Up / Move Down in their own section after the top row.
        if (queueActions?.moveUp != null || queueActions?.moveDown != null) {
            queueActions.moveUp?.let { move ->
                ContextMenuItem(Icons.Filled.ArrowUpward, "Move Up", { onDismiss(); move() })
            }
            queueActions.moveDown?.let { move ->
                ContextMenuItem(Icons.Filled.ArrowDownward, "Move Down", { onDismiss(); move() })
            }
            HorizontalDivider()
        }
        if (ao3Id != null) {
            ContextMenuItem(Icons.Outlined.Info, "Comments", {
                onDismiss(); actions.onOpenComments(ao3Id)
            })
        }
        if (showSelect) ContextMenuItem(Icons.Outlined.Checklist, "Select", {
            onDismiss(); actions.onSelect(work.id)
        })
        WorkDownloadSemantics.action(
            work.hasEpub,
            work.isDownloaded,
            work.hasAo3WorkId,
            work.keptOfflineBy
        )?.let { action ->
            ContextMenuItem(
                if (action == WorkDownloadAction.RemoveDownload) Icons.Outlined.DownloadDone else Icons.Outlined.Download,
                when (action) {
                    WorkDownloadAction.Download -> "Download"
                    WorkDownloadAction.RemoveDownload -> "Remove Download"
                    is WorkDownloadAction.KeptBy -> "Kept Offline by ${action.name}"
                },
                { onDismiss(); actions.onDownloadAction(work.id, action) },
                enabled = action !is WorkDownloadAction.KeptBy
            )
        }
        if (!remote) ContextMenuItem(
            if (work.isFavorite) Icons.Outlined.Star else Icons.Outlined.StarBorder,
            if (work.isFavorite) "Unfavorite" else "Favorite",
            { onDismiss(); actions.onToggleFavorite(work.id) }
        )
        ContextMenuItem(Icons.Outlined.Schedule, if (inSavedForLater) "Remove from Saved for Later" else "Save for Later", {
            onDismiss(); actions.onToggleSavedForLater(work.id, work.isQueuedForLater)
        })
        ContextMenuItem(Icons.AutoMirrored.Outlined.List, "Add to Queue", {
            onDismiss(); actions.onAddToQueue(work.id)
        })
        ContextMenuItem(Icons.Outlined.CheckCircle, finishedActionLabel(work.isFinished), {
            onDismiss(); actions.onToggleFinished(work.id)
        })
        ContextMenuItem(Icons.Outlined.Folder, "Add to Collection", {
            onDismiss(); actions.onAddToCollection(work.id)
        })
        if (canRebuild && !remote) {
            ContextMenuItem(Icons.Outlined.Build, "Rebuild from Original", {
                onDismiss(); actions.onRebuildFromOriginal(work)
            })
        }
        ContextMenuItem(Icons.Outlined.Info, "Work Details", {
            onDismiss(); actions.onOpenWork(work.id)
        })
        if (scopedRemovalLabel != null) {
            ContextMenuItem(Icons.Outlined.RemoveCircleOutline, scopedRemovalLabel, {
                onDismiss(); onScopedRemove()
            }, destructive = true)
        }
        if (showDelete) ContextMenuItem(Icons.Outlined.Delete, "Delete", {
            onDismiss(); actions.onRemove(work.id)
        }, destructive = true)
    }
}

/**
 * Whether a work menu offers Share: iOS `WorkShareLink.url(for:) != nil`. The link checks are
 * immediate; the readable-EPUB fallback is read off the main thread when the menu opens.
 */
@Composable
internal fun workMenuCanShare(active: Boolean, work: SavedWork): androidx.compose.runtime.State<Boolean> {
    val context = LocalContext.current
    return produceState(
        initialValue = !work.isDeleted && io.github.cidy02.kudos.reader.readerShareUrl(work) != null,
        active, work.id, work.isDeleted, work.hasEpub, work.sourceUrl, work.ao3WorkID
    ) {
        value = !work.isDeleted && io.github.cidy02.kudos.reader.readerShareUrl(work) != null
        if (!active || value || work.isDeleted) return@produceState
        value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            io.github.cidy02.kudos.reader.ReaderWorkActions(context).shareIntent(work) != null
        }
    }
}

/** Opens the share sheet for [work]; a failure is said in a short toast, as iOS's ShareLink cannot fail. */
internal fun shareWorkFromMenu(context: android.content.Context, work: SavedWork) {
    io.github.cidy02.kudos.reader.ReaderWorkActions(context).share(work)?.let { message ->
        android.widget.Toast.makeText(context, message, android.widget.Toast.LENGTH_SHORT).show()
    }
}

/** iOS `QueueItemMenuActions`: a queue row's own menu entries (LIB-5 adds Sort into line, Move Up/Down). */
internal data class QueueItemMenuActions(
    val moveToTop: (() -> Unit)?,
    val moveToBottom: (() -> Unit)?,
    val share: (() -> Unit)?,
    val sortIntoLine: (() -> Unit)? = null,
    val moveUp: (() -> Unit)? = null,
    val moveDown: (() -> Unit)? = null
)

private val LibrarySectionKind.emptyStateIcon: ImageVector
    get() = when (this) {
        LibrarySectionKind.ReadingNow -> Icons.AutoMirrored.Outlined.MenuBook
        LibrarySectionKind.SavedForLater -> Icons.Outlined.Schedule
        LibrarySectionKind.Finished -> Icons.Outlined.CheckCircle
        LibrarySectionKind.Collections -> Icons.Outlined.CollectionsBookmark
        LibrarySectionKind.Downloaded -> Icons.Outlined.Download
        LibrarySectionKind.History -> Icons.Outlined.History
        LibrarySectionKind.Favorites -> Icons.Outlined.Star
        LibrarySectionKind.AllWorks -> Icons.AutoMirrored.Outlined.List
        LibrarySectionKind.Imported -> Icons.Filled.Description
    }

@Composable
private fun LibrarySectionContent(
    kind: LibrarySectionKind,
    state: LibraryUiState,
    downloadSizes: Map<String, Long>,
    cardActions: LibraryCardActions,
    onShowFilters: () -> Unit,
    onFiltersChange: (LibraryFilterState) -> Unit,
    onClearFilters: () -> Unit,
    onCompletionFilterChange: (LibraryCompletionFilter) -> Unit,
    onTogglePrivacy: () -> Unit,
    onEnterSelection: () -> Unit,
    onExitSelection: () -> Unit,
    onToggleSelection: (String) -> Unit,
    onSetSelection: (Set<String>) -> Unit,
    bulkActions: LibraryBulkActions,
    onRemoveFromHistory: (String) -> Unit,
    onRemoveFromAllQueues: (String) -> Unit,
    onRefresh: suspend (List<SavedWork>) -> Unit,
    onFavoriteScopeChange: (FavoriteScope) -> Unit,
    onFavoriteOrderChange: (ReadingAffinities.Order) -> Unit,
    onTagsUnreadChange: (Boolean) -> Unit,
    favoriteAuthors: FavoriteAuthorsNewestWork? = null,
    onOpenAffinity: (FavoriteScope, ReadingAffinities.Row) -> Unit,
    onHistoryGroupingChange: (LibraryHistoryGrouping) -> Unit = {},
    onKeepInProgress: (String) -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val showsFavoriteScopes = kind == LibrarySectionKind.Favorites
    val showsAffinityList = showsFavoriteScopes && state.favoritePreferences.scope != FavoriteScope.Works
    val baseItems = if (kind.isCatalogue) remember(kind, state.collectionMembers) {
        kind.items(state)
    } else kind.items(state)
    val unfilteredItems = if (kind.isCatalogue) baseItems else kind.unfilteredItems(state)
    val filtered = !kind.isCatalogue && state.hasActiveQueryOrFilters
    val hasWorkContent = unfilteredItems.isNotEmpty()
    val hasPrivacyMenu = if (showsFavoriteScopes) state.hideMatureContent else state.showPrivacyToggle
    // Search is an Android-only control. Hold it fixed when offering predicate drops.
    val collisionItems = LibraryQuery.filterOnly(unfilteredItems, state.searchQuery)
    val quickFilters = kind.quickFilters()
    val context = LocalContext.current
    val preferences = remember(context) {
        context.getSharedPreferences(LibraryPreferences, android.content.Context.MODE_PRIVATE)
    }
    var favoriteQuickFilter by remember(kind) {
        mutableStateOf(
            if (kind == LibrarySectionKind.Favorites) {
                LibrarySectionQuickFilter.fromId(
                    preferences.getString(FavoriteQuickFilterPreference, null)
                ) ?: LibrarySectionQuickFilter.All
            } else {
                LibrarySectionQuickFilter.All
            }
        )
    }
    val countSource = when (kind) {
        LibrarySectionKind.ReadingNow -> LibraryQuery.continueReading(
            LibraryQuery.filterOnly(
                state.collectionMembers,
                state.searchQuery,
                state.filters.copy(completion = LibraryCompletionFilter.Any)
            )
        )
        LibrarySectionKind.Favorites -> state.collectionMembers.filter { it.item.work.isFavorite }
        else -> baseItems
    }
    val selectedQuickFilter = when (kind) {
        LibrarySectionKind.ReadingNow -> when (state.filters.completion) {
            LibraryCompletionFilter.Any -> LibrarySectionQuickFilter.All
            LibraryCompletionFilter.InProgress -> LibrarySectionQuickFilter.Wip
            LibraryCompletionFilter.Complete -> null
        }
        LibrarySectionKind.Favorites -> favoriteQuickFilter
        else -> null
    }
    val quickFilteredItems = when {
        kind == LibrarySectionKind.ReadingNow && selectedQuickFilter != null -> {
            filterLibrarySectionItems(kind, selectedQuickFilter, countSource)
        }
        kind == LibrarySectionKind.Favorites -> filterLibrarySectionItems(
            kind,
            favoriteQuickFilter,
            baseItems,
            state.finishCounts
        )
        else -> baseItems
    }
    val sectionItems = quickFilteredItems.let {
        if (kind.isCatalogue || state.sort == LibrarySort.Natural) it else LibraryQuery.sortDisplayItems(it, state.sort)
    }
    val now = Instant.now()
    val groupedItems = if (kind == LibrarySectionKind.History || sectionItems.isEmpty()) {
        emptyList()
    } else listOf(
        LibraryHistoryGrouping.Bucket(kind.groupTitle, sectionItems.map { it.item.work.id })
    )
    val itemsById = sectionItems.associateBy { it.item.work.id }
    var historyScope by rememberSaveable(kind) { mutableStateOf(ReadingHistoryScope.Week) }
    var historyPeriodOffset by rememberSaveable(kind) { mutableStateOf(0) }
    val zone = java.time.ZoneId.systemDefault()
    val locale = io.github.cidy02.kudos.ui.components.observableLocale()
    val weekFields = java.time.temporal.WeekFields.of(locale)
    val historyReference = remember(now, historyScope, historyPeriodOffset, zone) {
        val zdt = now.atZone(zone)
        when (historyScope) {
            ReadingHistoryScope.Week -> zdt.plusWeeks(historyPeriodOffset.toLong())
            ReadingHistoryScope.Month -> zdt.plusMonths(historyPeriodOffset.toLong())
            ReadingHistoryScope.Year -> zdt.plusYears(historyPeriodOffset.toLong())
        }.toInstant()
    }
    val historyTimeline = if (kind == LibrarySectionKind.History) {
        val visibleWorks = sectionItems.map { it.item.work }
        val visibleIds = visibleWorks.mapTo(hashSetOf()) { it.id }
        val visibleSessions = state.readingSessions.filter { it.workID in visibleIds }
        val facts = ReadingInsights.facts(visibleSessions, visibleWorks)
        ReadingHistoryTimeline.make(
            scope = historyScope,
            reference = historyReference,
            facts = facts,
            shelfWorkIDs = visibleWorks.map { it.id },
            now = now,
            zone = zone,
            weekFields = weekFields
        )
    } else null
    val unrecordedDisplays = historyTimeline?.unrecordedWorkIDs
        ?.mapNotNull { itemsById[it] }
        .orEmpty()
    val abandonedHistoryDisplays = unrecordedDisplays.filter {
        ReadingAbandonment.isAbandoned(it.item.work, now)
    }
    val untimedHistoryDisplays = unrecordedDisplays.filter {
        !ReadingAbandonment.isAbandoned(it.item.work, now)
    }
    val ids = when {
        showsAffinityList -> emptySet()
        historyTimeline != null -> buildSet {
            addAll(historyTimeline.unrecordedWorkIDs.filter { it in itemsById })
            for (day in historyTimeline.days) {
                day.sittings.mapNotNullTo(this) { it.workID.takeIf(itemsById::containsKey) }
            }
        }
        else -> sectionItems.mapTo(linkedSetOf()) { it.item.work.id }
    }
    val allSelected = ids.isNotEmpty() && state.selectedWorkIds.containsAll(ids)
    // A selection acts on what is on screen (iOS `selectedWorks`). A row a quick filter hides
    // leaves the selection: Delete used to count and take works the reader could no longer
    // see (audit A5-5).
    LaunchedEffect(ids, state.selectedWorkIds, state.selectionMode) {
        val seen = LibrarySelection.visible(state.selectedWorkIds, ids)
        if (state.selectionMode && seen.size != state.selectedWorkIds.size) onSetSelection(seen)
    }

    BackHandler(enabled = state.selectionMode) { onExitSelection() }

    val gridKey = "library.${kind.id}.arrangement"
    var displayMode by rememberSaveable(kind) {
        mutableStateOf(when {
            kind.usesListGrid && preferences.getString(gridKey, null) == "grid" -> LibrarySectionDisplayMode.Compact
            kind.usesListGrid || kind.defaultsToLedgerRows -> LibrarySectionDisplayMode.Ledger
            else -> LibrarySectionDisplayMode.Detailed
        })
    }
    val stackedHeader = kind.usesListGrid && isAccessibilityFontScale()
    val large = isAccessibilityFontScale()
    val minCoverWidth = if (kind.usesListGrid) {
        112 * androidx.compose.ui.platform.LocalDensity.current.fontScale
    } else io.github.cidy02.kudos.ui.subject.HomeCardMetrics.width.value *
        io.github.cidy02.kudos.ui.subject.carouselCardScale()
    var showLayoutMenu by remember { mutableStateOf(false) }
    val allowedModes = when {
        kind.usesListGrid -> listOf(LibrarySectionDisplayMode.Ledger, LibrarySectionDisplayMode.Compact)
        kind == LibrarySectionKind.Favorites -> LibrarySectionDisplayMode.entries
        else -> listOf(LibrarySectionDisplayMode.Detailed, LibrarySectionDisplayMode.Ledger)
    }
    var expandAll by rememberSaveable(kind) { mutableStateOf(false) }
    var showMenu by remember { mutableStateOf(false) }

    val heading = if (state.selectionMode) {
        val selectedCount = state.selectedWorkIds.count { it in ids }
        if (selectedCount == 0) "Select Works" else "$selectedCount Selected"
    } else kind.title
    ProvidePushedShellChrome(
        hasSubjectHeader = !kind.usesListGrid || stackedHeader,
        customTitle = if (kind.usesListGrid && !stackedHeader) heading else null,
        hideTabBar = state.selectionMode,
        onBack = if (state.selectionMode) {
            { onExitSelection() }
        } else null,
        trailingContent = {
            if (state.selectionMode) {
                TextButton(onClick = { onSetSelection(if (allSelected) emptySet() else ids) }) {
                    Text(if (allSelected) "Deselect All" else "Select All", color = tokens.scopePalette.controlInk)
                }
            } else {
                if (!kind.isCatalogue && (!showsFavoriteScopes || hasWorkContent)) FilterButton(
                    filtersActive = state.hasActiveQueryOrFilters,
                    badgeCount = state.filters.activeCount + if (state.searchQuery.isBlank()) 0 else 1,
                    onClick = onShowFilters,
                    onClearFilters = onClearFilters,
                    filterHelp = "Filter the works in this section"
                )
                if (!showsFavoriteScopes || hasWorkContent || hasPrivacyMenu) Box {
                    ToolbarCircleButton(
                        onClick = { showMenu = true },
                        accessibilityName = "More"
                    ) {
                        Icon(Icons.Filled.MoreVert, contentDescription = null)
                    }
                    DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                        if (hasPrivacyMenu) {
                            DropdownMenuItem(
                                text = { Text(if (state.revealAllActive) "Hide mature" else "Show mature") },
                                onClick = { showMenu = false; onTogglePrivacy() }
                            )
                        }
                        if (!showsAffinityList) {
                            DropdownMenuItem(text = { Text("Layout") },
                                onClick = { showMenu = false; showLayoutMenu = true })
                            if (displayMode == LibrarySectionDisplayMode.Detailed) DropdownMenuItem(
                                text = { Text(if (expandAll) "Collapse All Cards" else "Expand All Cards") },
                                onClick = { expandAll = !expandAll; showMenu = false })
                        }
                        if (!showsFavoriteScopes || hasWorkContent) DropdownMenuItem(
                            text = { Text("Select") },
                            onClick = { showMenu = false; onEnterSelection() },
                            enabled = if (showsFavoriteScopes) hasWorkContent else baseItems.isNotEmpty()
                        )
                    }
                    DropdownMenu(expanded = showLayoutMenu, onDismissRequest = { showLayoutMenu = false }) {
                        allowedModes.forEach { mode ->
                            val label = when {
                                !kind.usesListGrid -> mode.name
                                mode == LibrarySectionDisplayMode.Compact -> "Grid"
                                else -> "List"
                            }
                            DropdownMenuItem(text = { Text(label) },
                                trailingIcon = { if (displayMode == mode) Text("✓", color = tokens.scopePalette.controlInk) },
                                onClick = {
                                    displayMode = mode
                                    if (kind.usesListGrid) {
                                        preferences.edit().putString(gridKey, label.lowercase(java.util.Locale.ROOT)).apply()
                                    }
                                    showLayoutMenu = false
                                })
                        }
                    }
                }
            }
        }
    )

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .subjectScreenWash(tokens.scopePalette)
    ) {
        val coverColumns = if (large) 1 else ((maxWidth.value - 20) / (minCoverWidth + 12)).toInt().coerceAtLeast(1)
        if (showsAffinityList) {
            FavoriteAffinityList(state, onFavoriteScopeChange, onFavoriteOrderChange, onTagsUnreadChange, onOpenAffinity,
                favoriteAuthors)
        } else LibraryShelfRefreshContainer(kind.isCatalogue, onRefresh = { onRefresh(sectionItems.map { it.item.work }) }) {
            val topInset = WindowInsets.systemBars.asPaddingValues().calculateTopPadding()
            LazyColumn(
                contentPadding = PaddingValues(
                    top = if (kind.usesListGrid && !stackedHeader) 12.dp else topInset + 56.dp,
                    bottom = if (state.selectionMode) 94.dp else 18.dp
                ),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                val tally = libraryShelfTally(
                    visibleCount = sectionItems.size,
                    totalCount = unfilteredItems.size,
                    order = kind.orderDescription,
                    grid = displayMode == LibrarySectionDisplayMode.Compact,
                    filtered = filtered,
                    selectedCount = if (state.selectionMode) state.selectedWorkIds.count { it in ids } else null
                )
                if (kind.usesListGrid) {
                    if (stackedHeader) item {
                        SubjectHeaderBlock(kicker = "", title = heading, palette = tokens.scopePalette)
                    }
                    if (!state.loading && state.error == null && hasWorkContent) item {
                        Text(tally, color = tokens.secondaryInk, fontSize = 15.sp, modifier = Modifier.padding(horizontal = 16.dp))
                    }
                } else {
                    item {
                        SubjectHeaderBlock(kicker = "Library", title = heading, subtitle = tally, palette = tokens.scopePalette)
                    }
                }
                if (showsFavoriteScopes && hasWorkContent) {
                    item(key = "favorites-scope") {
                        FavoriteScopesStrip(state.favoritePreferences, onFavoriteScopeChange, onFavoriteOrderChange, onTagsUnreadChange)
                    }
                }
                if (quickFilters.isNotEmpty() && (!showsFavoriteScopes || hasWorkContent)) {
                    item {
                        LazyRow(
                            contentPadding = PaddingValues(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            items(quickFilters, key = { it.name }) { filter ->
                                SubjectChip(
                                    text = librarySectionQuickFilterLabel(kind, filter, countSource),
                                    style = SubjectChipStyle.Pill(filter == selectedQuickFilter),
                                    palette = tokens.scopePalette,
                                    modifier = Modifier.heightIn(min = 48.dp).clickable {
                                        when (kind) {
                                            LibrarySectionKind.ReadingNow -> onCompletionFilterChange(
                                                if (filter == LibrarySectionQuickFilter.Wip) {
                                                    LibraryCompletionFilter.InProgress
                                                } else {
                                                    LibraryCompletionFilter.Any
                                                }
                                            )
                                            LibrarySectionKind.Favorites -> {
                                                favoriteQuickFilter = filter
                                                preferences.edit()
                                                    .putString(FavoriteQuickFilterPreference, filter.name)
                                                    .apply()
                                            }
                                            else -> Unit
                                        }
                                    }
                                )
                            }
                        }
                    }
                }
                if (showsFavoriteScopes && hasWorkContent) {
                    item {
                        SectionRuleHeader(kind.groupTitle, count = sectionItems.size, modifier = Modifier.padding(top = 8.dp))
                    }
                }
                when {
                    state.loading -> item { LoadingStateCard("Loading ${kind.title}", Modifier.padding(horizontal = 16.dp)) }
                    state.error != null -> item {
                        ErrorStateCard(kind.title, state.error, Modifier.padding(horizontal = 16.dp))
                    }
                    unfilteredItems.isEmpty() -> item {
                        LibraryPlainEmptyState(
                            kind.title, kind.emptyMessage, Modifier.padding(horizontal = 16.dp),
                            icon = kind.emptyStateIcon
                        )
                    }
                    sectionItems.isEmpty() && (state.filters.hasActiveFilters || state.sort != LibrarySort.Natural) && collisionItems.isNotEmpty() -> item {
                        LibraryFilterCollisionCard(
                            sectionTitle = kind.title,
                            works = collisionItems,
                            filters = state.filters,
                            onFiltersChange = onFiltersChange,
                            onClear = onClearFilters,
                            onEdit = onShowFilters,
                            userTagNames = state.userTags.associate { it.id to it.name },
                            collectionNames = state.collections.associate { it.id to it.name },
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                    }
                    sectionItems.isEmpty() && state.searchQuery.isNotBlank() -> item {
                        LibraryPlainEmptyState(
                            kind.title, kind.emptyMessage, Modifier.padding(horizontal = 16.dp),
                            icon = kind.emptyStateIcon
                        )
                    }
                    kind == LibrarySectionKind.History && historyTimeline != null -> {
                        readingHistoryTimelineItems(
                            timeline = historyTimeline,
                            scope = historyScope,
                            onScopeChange = { next ->
                                historyScope = next
                                historyPeriodOffset = 0
                            },
                            onStepPeriod = { delta ->
                                historyPeriodOffset += delta
                            },
                            itemsById = itemsById,
                            abandonedWorks = abandonedHistoryDisplays,
                            untimedWorks = untimedHistoryDisplays,
                            state = state,
                            ledger = displayMode == LibrarySectionDisplayMode.Ledger,
                            expandAll = expandAll,
                            cardActions = cardActions,
                            onRemoveFromHistory = onRemoveFromHistory,
                            onRemoveFromAllQueues = onRemoveFromAllQueues,
                            onKeepInProgress = onKeepInProgress,
                            now = now,
                            zone = zone,
                            locale = locale,
                            weekFields = weekFields
                        )
                    }
                    else -> groupedItems.forEach { group ->
                        if (displayMode == LibrarySectionDisplayMode.Compact) {
                            items(group.workIds.chunked(coverColumns), key = { "covers-${it.first()}" }) { rowIds ->
                                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    rowIds.forEach { id ->
                                        val display = itemsById.getValue(id)
                                        LibrarySubjectWorkCard(
                                            display = display, kind = kind, actions = cardActions,
                                            selecting = state.selectionMode, selected = id in state.selectedWorkIds,
                                            modifier = if (kind.usesListGrid) Modifier.weight(1f) else Modifier,
                                            downloadMetadata = if (kind == LibrarySectionKind.Downloaded) {
                                                libraryDownloadedMetadata(display.item.work, downloadSizes)
                                            } else null
                                        )
                                    }
                                    if (kind.usesListGrid) {
                                        repeat(coverColumns - rowIds.size) { Spacer(Modifier.weight(1f)) }
                                    }
                                }
                            }
                        } else items(group.workIds, key = { "${kind.id}-$it" }) { id ->
                            val display = itemsById.getValue(id)
                            LibrarySubjectLedgerRow(
                                display = display,
                                kind = kind,
                                actions = cardActions,
                                onRemoveFromHistory = onRemoveFromHistory,
                                onRemoveFromAllQueues = onRemoveFromAllQueues,
                                selected = id in state.selectedWorkIds,
                                selecting = state.selectionMode,
                                showsZeroStats = state.showsZeroStats,
                                ledger = displayMode == LibrarySectionDisplayMode.Ledger, expandAll = expandAll,
                                summary = state.readingSummaries[id],
                                abandoned = false,
                                onKeepInProgress = onKeepInProgress,
                                shelfLedger = when {
                                    kind.isCatalogue -> LibraryLedgerChrome.Card
                                    kind.usesListGrid -> LibraryLedgerChrome.Plain
                                    else -> null
                                }
                            )
                        }
                    }
                }
            }
        }
        if (state.selectionMode) {
            LibrarySelectionActionBar(
                selection = sectionItems.filter { it.item.work.id in ids && it.item.work.id in state.selectedWorkIds },
                actions = bulkActions,
                onDone = onExitSelection,
                modifier = Modifier.align(Alignment.BottomCenter)
            )
        }
    }
}

@Composable
private fun LibraryShelfRefreshContainer(
    catalogue: Boolean,
    onRefresh: suspend () -> Unit,
    content: @Composable () -> Unit
) {
    if (catalogue) content()
    else KudosRefreshBox(onRefresh, Modifier.fillMaxSize()) { content() }
}

@Composable
private fun MoveBackToInProgressButton(onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.padding(horizontal = 16.dp).padding(bottom = 4.dp)
            .heightIn(min = 48.dp).subjectPanel(cornerRadius = 9.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(Icons.AutoMirrored.Outlined.Undo, contentDescription = null,
            tint = tokens.scopePalette.controlInk, modifier = Modifier.size(16.dp))
        Text("Move back to In progress", color = tokens.scopePalette.controlInk,
            modifier = Modifier.weight(1f, fill = false), fontSize = 12.5.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun RecentlyDeletedRow(count: Int, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .subjectPanel()
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 48.dp)
            .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Icon(Icons.Outlined.Delete, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(18.dp))
        Text("Recently Deleted", Modifier.weight(1f), color = tokens.primaryInk, fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold)
        Text(count.compactCount(), color = tokens.secondaryInk,
            style = androidx.compose.ui.text.TextStyle(fontFeatureSettings = "tnum"), fontSize = 13.sp)
        Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, contentDescription = null, tint = tokens.tertiaryInk)
    }
}

private fun compactWords(count: Int): String = when {
    count >= 1_000_000 -> "${count / 1_000_000}.${(count % 1_000_000) / 100_000}M words"
    count >= 1_000 -> "${count / 1_000}K words"
    else -> "$count words"
}

data class LibraryCardActions(
    val onOpenWork: (String) -> Unit,
    val onOpenReader: (String) -> Unit,
    val onToggleFavorite: (String) -> Unit,
    val onToggleFinished: (String) -> Unit,
    val onRemove: (String) -> Unit,
    val onDownloadAction: (String, WorkDownloadAction) -> Unit,
    /** Toggle Saved for Later queue membership (not isSaved / Download). */
    val onToggleSavedForLater: (String, Boolean) -> Unit = { _, _ -> },
    val onSelect: (String) -> Unit,
    val onReveal: (String) -> Unit,
    val onAddToQueue: (String) -> Unit,
    val onAddToCollection: (String) -> Unit,
    val onOpenComments: (Long) -> Unit,
    val canRebuildFromOriginal: suspend (SavedWork) -> Boolean = { false },
    val onRebuildFromOriginal: (SavedWork) -> Unit = {},
    val canReadWithoutCopy: Boolean = false,
    val isInSavedForLater: (suspend (String) -> Boolean)? = null
)

/** Compact trailing pill: privacy eye · select · overflow (Insights / Select). */
@Composable
private fun LibraryToolbarPill(
    state: LibraryUiState,
    onOpenReadingStatistics: () -> Unit,
    onEnterSelection: () -> Unit,
    onExitSelection: () -> Unit,
    onTogglePrivacy: () -> Unit,
    onOpenRecentlyDeleted: () -> Unit,
    onBulkRemoveFromSaveForLater: () -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        val hidden = state.hiddenByPrivacyCount.takeIf { it > 0 }?.let {
            " · $it hidden"
        }.orEmpty()
        Text(
            text = if (state.selectionMode) {
                if (state.hasSelection) "${state.selectedCount} selected" else "Select works"
            } else {
                "${state.totalSaved} works$hidden"
            },
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier
                .weight(1f)
                .padding(end = 8.dp)
        )

        if (state.selectionMode) {
            TextButton(onClick = onExitSelection) { Text("Done") }
        } else {
            Surface(
                shape = RoundedCornerShape(50),
                color = MaterialTheme.colorScheme.surfaceContainerHighest,
                tonalElevation = 1.dp,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(horizontal = 2.dp)
                ) {
                    if (state.showPrivacyToggle) {
                        IconButton(onClick = onTogglePrivacy) {
                            Icon(
                                // Reflects the session-only reveal-all state, not the
                                // persisted "Hide mature content" setting — tapping this
                                // never touches that setting. See LibraryUiState.revealAllActive.
                                imageVector = if (state.revealAllActive) {
                                    Icons.Filled.Visibility
                                } else {
                                    Icons.Filled.VisibilityOff
                                },
                                contentDescription = if (state.revealAllActive) {
                                    "Hide mature works"
                                } else {
                                    "Show mature works"
                                },
                                tint = MaterialTheme.colorScheme.primary
                            )
                        }
                    }
                    if (state.hasSavedWorks) {
                        IconButton(onClick = onEnterSelection) {
                            Icon(
                                imageVector = Icons.Outlined.Checklist,
                                contentDescription = "Select",
                                tint = MaterialTheme.colorScheme.primary
                            )
                        }
                        var overflowOpen by remember { mutableStateOf(false) }
                        var selectionMoreOpen by remember { mutableStateOf(false) }
                        Box {
                            IconButton(onClick = { overflowOpen = true }) {
                                Icon(
                                    imageVector = Icons.Filled.MoreVert,
                                    contentDescription = "More",
                                    tint = MaterialTheme.colorScheme.primary
                                )
                            }
                            DropdownMenu(
                                expanded = overflowOpen,
                                onDismissRequest = { overflowOpen = false }
                            ) {
                                DropdownMenuItem(
                                    text = { Text("Remove from Save for Later") },
                                    onClick = {
                                        overflowOpen = false
                                        onBulkRemoveFromSaveForLater()
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("Reading Insights") },
                                    leadingIcon = {
                                        Icon(Icons.Outlined.BarChart, contentDescription = null)
                                    },
                                    onClick = {
                                        overflowOpen = false
                                        onOpenReadingStatistics()
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("Select") },
                                    leadingIcon = {
                                        Icon(Icons.Outlined.Checklist, contentDescription = null)
                                    },
                                    onClick = {
                                        overflowOpen = false
                                        onEnterSelection()
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("Recently Deleted") },
                                    leadingIcon = {
                                        Icon(Icons.Outlined.Delete, contentDescription = null)
                                    },
                                    onClick = {
                                        overflowOpen = false
                                        onOpenRecentlyDeleted()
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
private fun FandomFilterChips(
    palette: io.github.cidy02.kudos.ui.subject.SubjectPalette,
    topFandoms: List<String>,
    selectedFandom: String?,
    hasActiveFilters: Boolean,
    onSelectAll: () -> Unit,
    onSelectFandom: (String) -> Unit,
    onReset: () -> Unit,
    modifier: Modifier = Modifier
) {
    // iOS `LibraryView.filterChip`: pills in the page wash's palette, and a quieter Reset pill
    // with an xmark (A70: Android drew Material's square-cornered filter chips).
    @Composable
    fun Pill(text: String, selected: Boolean, onClick: () -> Unit) = SubjectChip(
        text = text,
        style = SubjectChipStyle.Pill(selected),
        palette = palette,
        modifier = Modifier
            .heightIn(min = 48.dp)
            .semantics { this.selected = selected }
            .clickable(onClick = onClick)
    )
    Row(
        modifier = modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (topFandoms.isNotEmpty()) {
            Pill("All", selectedFandom == null, onSelectAll)
            topFandoms.forEach { fandom ->
                Pill(fandom, selectedFandom == fandom) {
                    if (selectedFandom == fandom) onSelectAll() else onSelectFandom(fandom)
                }
            }
        }
        if (hasActiveFilters) {
            SubjectChip(
                text = "Reset",
                style = SubjectChipStyle.Pill(false),
                leadingIcon = Icons.Default.Close,
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .alpha(0.7f)
                    .semantics { contentDescription = "Reset filters" }
                    .clickable(onClick = onReset)
            )
        }
    }
}

@Composable
private fun CollapsibleSectionHeader(
    title: String,
    collapsed: Boolean,
    onToggleCollapsed: () -> Unit,
    onSeeAll: (() -> Unit)? = null,
    showSeeAll: Boolean = false,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        TextButton(
            onClick = onToggleCollapsed,
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(0.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleLarge,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Icon(
                    imageVector = if (collapsed) {
                        Icons.Filled.KeyboardArrowDown
                    } else {
                        Icons.Filled.KeyboardArrowUp
                    },
                    contentDescription = if (collapsed) "Expand $title" else "Collapse $title",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        if (showSeeAll && onSeeAll != null) {
            IconButton(onClick = onSeeAll) {
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                    contentDescription = "See all $title",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun LibraryCarousel(
    sectionKey: String,
    title: String,
    items: List<LibraryDisplayItem>,
    emptyMessage: String,
    showProgress: Boolean,
    collapsed: Boolean,
    onToggleCollapsed: () -> Unit,
    actions: LibraryCardActions,
    footerFor: ((SavedWork) -> String?)? = null,
    onSeeAll: (() -> Unit)? = null
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        CollapsibleSectionHeader(
            title = title,
            collapsed = collapsed,
            onToggleCollapsed = onToggleCollapsed,
            onSeeAll = onSeeAll,
            showSeeAll = items.isNotEmpty() && onSeeAll != null
        )
        AnimatedVisibility(visible = !collapsed) {
            if (items.isEmpty()) {
                EmptyStateCard(
                    title = "Nothing here yet",
                    message = emptyMessage,
                    modifier = Modifier.padding(horizontal = 16.dp)
                )
            } else {
                LazyRow(
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(WorkCoverCardMetrics.shelfSpacing),
                    verticalAlignment = Alignment.Top,
                    modifier = Modifier.height(WorkCoverCardMetrics.height)
                ) {
                    items(items, key = { "$sectionKey-${it.item.work.id}" }) { display ->
                        LibraryCarouselCard(
                            display = display,
                            showProgress = showProgress,
                            footerOverride = footerFor?.invoke(display.item.work),
                            actions = actions
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun LibraryCarouselCard(
    display: LibraryDisplayItem,
    showProgress: Boolean,
    footerOverride: String?,
    actions: LibraryCardActions,
    modifier: Modifier = Modifier,
    isSelecting: Boolean = false,
    isSelected: Boolean = false,
    onToggleSelection: (() -> Unit)? = null
) {
    val work = display.item.work
    val obscured = display.privacyVisibility == LibraryPrivacyVisibility.Obscured
    val canRead = work.hasEpub && !obscured
    var menuOpen by remember(work.id) { mutableStateOf(false) }
    val ao3Id = WorkTags.ao3WorkIdFromUrl(work.sourceUrl)

    val progress = if (showProgress && !obscured && footerOverride == null) {
        work.readingProgressFraction()?.toFloat()
    } else {
        null
    }
    val progressLabel = progress?.let { value ->
        when {
            value >= 0.999f || work.isFinished -> "Finished"
            else -> "Reading  ${(value * 100).roundToInt()}%"
        }
    }

    val coverArt = io.github.cidy02.kudos.works.rememberWorkEmbeddedCoverArt(work, enabled = !obscured)

    Box(modifier = modifier) {
        WorkCoverCard(
            workId = io.github.cidy02.kudos.works.WorkTags.ao3WorkIdFromUrl(work.sourceUrl),
            title = work.title,
            author = work.author.ifBlank { "Anonymous" },
            fandom = work.workFandoms.firstOrNull { it.isNotBlank() },
            stats = if (obscured) {
                emptyList()
            } else {
                coverCardStats(
                    rating = work.rating,
                    chapters = work.chapters,
                    isComplete = work.knownCompletion,
                    wordCount = work.wordCount.takeIf { it > 0 },
                    kudos = null
                )
            },
            onOpen = {
                if (obscured) {
                    actions.onReveal(work.id)
                } else if (canRead) {
                    actions.onOpenReader(work.id)
                } else {
                    actions.onOpenWork(work.id)
                }
            },
            onOpenDetails = { actions.onOpenWork(work.id) },
            progress = progress,
            progressLabel = progressLabel,
            statusChips = if (obscured) {
                emptyList()
            } else {
                listOfNotNull(
                    footerOverride,
                    if (!work.isDownloaded) "Not downloaded" else null,
                    if (work.isFavorite) "Favorite" else null
                )
            },
            obscured = obscured,
            contentDescription = if (obscured) {
                "Hidden mature work. Activate to reveal."
            } else {
                "${if (canRead) "Read" else "Open"} ${work.title}"
            },
            onLongClick = { if (!obscured) menuOpen = true },
            isSelecting = isSelecting,
            isSelected = isSelected,
            onToggleSelection = onToggleSelection,
            coverArt = coverArt
        )
        DropdownMenu(
            expanded = menuOpen,
            onDismissRequest = { menuOpen = false }
        ) {
            if (canRead) {
                ContextMenuItem(
                    icon = Icons.AutoMirrored.Outlined.MenuBook,
                    label = "Read",
                    onClick = {
                        menuOpen = false
                        actions.onOpenReader(work.id)
                    }
                )
            }
            if (ao3Id != null) {
                ContextMenuItem(
                    icon = Icons.Outlined.Info,
                    label = "Comments",
                    onClick = {
                        menuOpen = false
                        actions.onOpenComments(ao3Id)
                    }
                )
            }
            ContextMenuItem(
                icon = Icons.Outlined.Checklist,
                label = "Select",
                onClick = {
                    menuOpen = false
                    actions.onSelect(work.id)
                }
            )
            WorkDownloadSemantics.action(
                hasEpub = work.hasEpub,
                isDownloaded = work.isDownloaded,
                hasAo3WorkId = work.hasAo3WorkId,
                keptBy = work.keptOfflineBy
            )?.let { action ->
                ContextMenuItem(
                    icon = if (action == WorkDownloadAction.RemoveDownload) {
                        Icons.Outlined.DownloadDone
                    } else {
                        Icons.Outlined.Download
                    },
                    label = when (action) {
                        WorkDownloadAction.Download -> "Download"
                        WorkDownloadAction.RemoveDownload -> "Remove Download"
                        is WorkDownloadAction.KeptBy -> "Kept Offline by ${action.name}"
                    },
                    enabled = action !is WorkDownloadAction.KeptBy,
                    onClick = {
                        menuOpen = false
                        actions.onDownloadAction(work.id, action)
                    }
                )
            }
            ContextMenuItem(
                icon = Icons.Outlined.Schedule,
                label = if (work.isQueuedForLater) "Remove from Saved for Later" else "Save for Later",
                onClick = {
                    menuOpen = false
                    actions.onToggleSavedForLater(work.id, work.isQueuedForLater)
                }
            )
            ContextMenuItem(
                icon = if (work.isFavorite) Icons.Outlined.Star else Icons.Outlined.StarBorder,
                label = if (work.isFavorite) "Unfavorite" else "Favorite",
                onClick = {
                    menuOpen = false
                    actions.onToggleFavorite(work.id)
                }
            )
            ContextMenuItem(
                icon = Icons.AutoMirrored.Outlined.List,
                label = "Add to Queue",
                onClick = {
                    menuOpen = false
                    actions.onAddToQueue(work.id)
                }
            )
            ContextMenuItem(
                icon = Icons.Outlined.CheckCircle,
                label = finishedActionLabel(work.isFinished),
                onClick = {
                    menuOpen = false
                    actions.onToggleFinished(work.id)
                }
            )
            ContextMenuItem(
                icon = Icons.Outlined.Folder,
                label = "Add to Collection",
                onClick = {
                    menuOpen = false
                    actions.onAddToCollection(work.id)
                }
            )
            ContextMenuItem(
                icon = Icons.Outlined.Info,
                label = "Work Details",
                onClick = {
                    menuOpen = false
                    actions.onOpenWork(work.id)
                }
            )
            ContextMenuItem(
                icon = Icons.Outlined.Delete,
                label = "Remove",
                onClick = {
                    menuOpen = false
                    actions.onRemove(work.id)
                },
                destructive = true
            )
        }
    }
}

@Composable
private fun ContextMenuItem(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    destructive: Boolean = false,
    enabled: Boolean = true
) {
    DropdownMenuItem(
        text = {
            Text(
                label,
                color = if (destructive) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.onSurface
                }
            )
        },
        leadingIcon = {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (destructive) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.primary
                }
            )
        },
        onClick = onClick,
        enabled = enabled
    )
}

@Composable
private fun ReadingQueuesShelf(
    queues: List<LibraryQueuePreview>,
    visibleWorkIds: Set<String>,
    layout: WorkSectionLayout,
    onSeeAll: () -> Unit,
    onOpenQueue: (String) -> Unit
) {
    val title = LibraryShelf.Queues.title
    LibraryDashboardShelf(
        title, queues.size, "You have no queues yet. Open Queues to add one.",
        onSeeAll, emptyAction = "Open Queues"
    ) {
        if (layout == WorkSectionLayout.Shelves) {
            LibraryShelfCarousel(title, queues, key = { it.id }, spacing = 16.dp, onSeeAll = onSeeAll) { queue, modifier ->
                BoxWithConstraints(modifier) {
                    val large = isAccessibilityFontScale()
                    val width = if (large) maxWidth else 150.dp
                    QueueShelfTile(
                        queue = queue,
                        visibleBacks = queueBacks(queue.previewWorks, visibleWorkIds),
                        width = width,
                        tileHeight = width * (140f / 150f),
                        accessibility = large,
                        onClick = { onOpenQueue(queue.id) }
                    )
                }
            }
        } else {
            Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                queues.take(ShelfLimit).forEach { queue ->
                    LibraryQueueShelfRow(queue, onClick = { onOpenQueue(queue.id) })
                }
            }
        }
    }
}

@Composable
private fun LibraryQueueShelfRow(queue: LibraryQueuePreview, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val progress = ReadingQueueFacts.progress(queue.previewWorks)
    val identity = queue.colorHex?.let { hex -> runCatching { Color(android.graphics.Color.parseColor(hex)) }.getOrNull() }
        ?: Color.hsv(((queue.hue ?: 0.0) * 360).toFloat().coerceIn(0f, 360f), 0.55f, 0.72f)
    Column(
        Modifier.fillMaxWidth().background(tokens.cardFill, RoundedCornerShape(14.dp))
            .clickable(role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        val large = isAccessibilityFontScale()
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(10.dp).background(identity, CircleShape))
            Text(queue.name, Modifier.weight(1f), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = tokens.primaryInk)
            if (!large) LibraryShelfCount(queue.workCount, compact = true)
        }
        if (large) LibraryShelfCount(queue.workCount, compact = true)
        Text(HomeFacts.queueCardFooter(queue.previewWorks), fontSize = 13.sp, color = tokens.secondaryInk)
        Text(ReadingQueueFacts.legend(progress, queue.previewWorks.count { it.hasEpub }), fontSize = 13.sp, color = tokens.secondaryInk)
        if (queue.tags.isNotEmpty()) {
            Text(queue.tags.joinToString(" · "), fontSize = 13.sp, color = tokens.secondaryInk)
        }
        queue.notes?.trim()?.takeIf { it.isNotEmpty() }?.let { Text(it, fontSize = 13.sp, color = tokens.secondaryInk) }
    }
}

@Composable
private fun CollectionsShelf(
    collections: List<WorkCollection>,
    allItems: List<LibraryDisplayItem>,
    layout: WorkSectionLayout,
    onSeeAll: () -> Unit,
    onOpenCollection: (String) -> Unit,
    onDeleteCollection: (String) -> Unit
) {
    val title = LibraryShelf.Collections.title
    LibraryDashboardShelf(
        title, collections.size, "Use + above to create a collection for works you want to group together.", onSeeAll
    ) {
        if (layout == WorkSectionLayout.Shelves) {
            LibraryShelfCarousel(
                title, collections, key = { it.id }, onSeeAll = onSeeAll,
                spacing = 16.dp
            ) { collection, modifier ->
                CollectionDashboardCard(
                    collection, allItems, onOpenCollection, onDeleteCollection,
                    if (isAccessibilityFontScale()) modifier else modifier.width(150.dp)
                )
            }
        } else {
            Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                collections.take(ShelfLimit).forEach { collection ->
                    CollectionDashboardCard(collection, allItems, onOpenCollection, onDeleteCollection, ledger = true)
                }
            }
        }
    }
}

@Composable
private fun CollectionDashboardCard(
    collection: WorkCollection,
    allItems: List<LibraryDisplayItem>,
    onOpenCollection: (String) -> Unit,
    onDeleteCollection: (String) -> Unit,
    modifier: Modifier = Modifier,
    ledger: Boolean = false
) {
    var menuOpen by remember(collection.id) { mutableStateOf(false) }
    val previews = LibraryPrivacy
        .nameableWorks(allItems.filter { display -> display.item.collections.any { it.id == collection.id } })
        .sortedByDescending { it.dateAdded }
    if (ledger) {
        CollectionLedgerRow(
            collection = collection,
            previewWorks = previews,
            onClick = { onOpenCollection(collection.id) },
            onLongClick = { menuOpen = true }
        )
    } else {
        CollectionCard(
            collection = collection,
            previewWorks = previews,
            onClick = { onOpenCollection(collection.id) },
            onLongClick = { menuOpen = true },
            modifier = modifier
        )
    }
    CollectionCardMenu(menuOpen, { menuOpen = false }) { onDeleteCollection(collection.id) }
}

@Composable
internal fun CollectionCardMenu(expanded: Boolean, onDismiss: () -> Unit, onDelete: () -> Unit) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        DropdownMenuItem(
            text = { Text("Delete Collection", color = MaterialTheme.colorScheme.error) },
            leadingIcon = {
                Icon(Icons.Outlined.Delete, contentDescription = null, tint = MaterialTheme.colorScheme.error)
            },
            onClick = { onDismiss(); onDelete() }
        )
    }
}

/** Back covers for a queue tile: the visible works in Home's order, Up Next first (iOS ReadingQueues.swift). */
internal fun queueBacks(works: List<SavedWork>, visibleWorkIds: Set<String>): List<SavedWork> {
    val (upNext, inLine) = ReadingQueueFacts.upNext(works.filter { it.id in visibleWorkIds })
    return (listOfNotNull(upNext) + inLine).take(CoverStackLayout.maxBacks)
}

@Composable
private fun QueueShelfTile(
    queue: LibraryQueuePreview,
    visibleBacks: List<SavedWork>,
    width: Dp,
    tileHeight: Dp,
    accessibility: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    val cardWidth = width
    val subtitle = when (queue.workCount) {
        0 -> "Empty"
        else -> HomeFacts.queueCardFooter(queue.previewWorks)
    }
    Column(
        modifier = modifier
            .width(cardWidth)
            .clickable(onClick = onClick)
            .semantics { contentDescription = "${queue.name}, $subtitle" },
        verticalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        CoverStack(
            kind = CoverStackKind.Queue,
            name = queue.name,
            hue = queue.hue,
            pickedHex = queue.colorHex,
            backs = visibleBacks,
            width = cardWidth,
            height = tileHeight,
            identity = queue.id
        )
        Text(
            text = queue.name,
            color = tokens.primaryInk,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            lineHeight = if (accessibility) 21.sp else androidx.compose.ui.unit.TextUnit.Unspecified,
            maxLines = if (accessibility) Int.MAX_VALUE else 2,
            overflow = TextOverflow.Ellipsis
        )
        Text(
            text = subtitle,
            color = tokens.secondaryInk,
            fontSize = 12.sp,
            lineHeight = if (accessibility) 17.sp else androidx.compose.ui.unit.TextUnit.Unspecified,
            maxLines = if (accessibility) Int.MAX_VALUE else 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

/** Whether Hide Mature covers [work] now, in either mode, unless it is revealed (iOS `gate.isConcealed`). */
internal fun LibraryUiState.concealsWork(work: SavedWork): Boolean =
    LibraryPrivacy.visibility(
        work,
        io.github.cidy02.kudos.core.model.PrivacySettings(hideMatureContent = hideMatureContent),
        io.github.cidy02.kudos.app.PrivacyRevealState(revealAll = revealAllActive, revealedIds = revealedWorkIds)
    ) != LibraryPrivacyVisibility.Visible
