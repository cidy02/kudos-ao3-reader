package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.combinedClickable
import androidx.compose.material.icons.outlined.RemoveCircleOutline
import io.github.cidy02.kudos.ui.subject.SwipeAction
import io.github.cidy02.kudos.ui.subject.SwipeActionRow
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import io.github.cidy02.kudos.ui.components.rememberStoredChoice
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.material.icons.automirrored.outlined.PlaylistAdd
import androidx.compose.material.icons.filled.VerticalAlignTop
import androidx.compose.ui.unit.sp
import androidx.fragment.app.FragmentActivity
import io.github.cidy02.kudos.app.PrivacyGate
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectWorkCoverCard
import io.github.cidy02.kudos.ui.subject.ToolbarAddButton
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.rememberWorkDownloadFraction
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.works.WorkMetadataRefresh
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Set by Queue details → tag manager, then read once when this page resumes. */
object QueueShowOnlyTag {
    var name: String? = null
}

private enum class QueueDisplayMode { Compact, Ledger, Detailed }

@Composable
fun QueuePageScreen(
    repository: ReadingQueueRepository,
    queueId: String,
    epubBytes: (String) -> Long,
    metadataRefresh: WorkMetadataRefresh? = null,
    settingsRepository: SettingsRepository? = null,
    privacyGate: PrivacyGate? = null,
    downloadQueue: DownloadQueue? = null,
    /** With it, Select mode has iOS's bar (brief 3ck); without it, only Remove, as before. */
    workRepository: io.github.cidy02.kudos.works.WorkRepository? = null,
    onOpenWork: (String) -> Unit,
    onOpenReader: (String) -> Unit,
    onManageQueue: (String) -> Unit,
    onBackToOrganizer: (() -> Unit)? = null,
    workImporter: io.github.cidy02.kudos.works.WorkImporter? = null,
    onOpenComments: (Long) -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var queue by remember(queueId) { mutableStateOf<ReadingQueue?>(null) }
    var works by remember(queueId) { mutableStateOf<List<SavedWork>>(emptyList()) }
    // LIB-5: each work with its membership, in the queue's order (iOS `orderedMemberships`).
    var members by remember(queueId) { mutableStateOf<List<Pair<ReadingQueueMembership, SavedWork>>>(emptyList()) }
    var finishedExpanded by rememberSaveable(queueId) { mutableStateOf(false) }
    var sortNewIds by remember(queueId) { mutableStateOf<List<String>?>(null) }
    var tags by remember(queueId) { mutableStateOf<List<String>>(emptyList()) }
    var bytes by remember(queueId) { mutableStateOf<Map<String, Long>>(emptyMap()) }
    var userTags by remember(queueId) { mutableStateOf<Map<String, Set<String>>>(emptyMap()) }
    var reload by remember(queueId) { mutableIntStateOf(0) }
    var quick by rememberSaveable(queueId) { mutableStateOf(QueueQuickFilter.All) }
    var filters by remember(queueId) { mutableStateOf(LibraryFilterState()) }
    var sort by remember(queueId) { mutableStateOf(LibrarySort.Natural) }
    var filterText by remember(queueId) { mutableStateOf("") }
    val index by remember(workRepository) { workRepository?.observeLibraryIndex()
        ?: flowOf(io.github.cidy02.kudos.works.WorkLibraryIndex()) }
        .collectAsState(initial = io.github.cidy02.kudos.works.WorkLibraryIndex())
    var onlyTag by remember(queueId) { mutableStateOf<String?>(null) }
    var displayMode by rememberStoredChoice("library.readingQueueBrowser.displayMode.$queueId", QueueDisplayMode.Compact)
    var expandAll by rememberSaveable { mutableStateOf(false) }
    var selecting by remember(queueId) { mutableStateOf(false) }
    var reordering by remember(queueId) { mutableStateOf(false) }
    var selected by remember(queueId) { mutableStateOf<Set<String>>(emptySet()) }
    var menu by remember { mutableStateOf(false) }
    var showFilters by remember { mutableStateOf(false) }
    var showAdd by remember { mutableStateOf(false) }
    var showEdit by remember { mutableStateOf(false) }
    var showDelete by remember { mutableStateOf(false) }
    var removeOne by remember(queueId) { mutableStateOf<SavedWork?>(null) }
    var showRemove by remember { mutableStateOf(false) }
    var showTag by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    DebugShotEffect("queue-page", ready = queue != null && works.isNotEmpty()) { name ->
        when (name) {
            "editqueue" -> showEdit = true
            "addworks" -> showAdd = true
            "bulktag" -> { selecting = true; selected = works.map { it.id }.toSet(); showTag = true }
            else -> Unit
        }
    }

    LaunchedEffect(queueId, reload) {
        QueueShowOnlyTag.name?.let {
            onlyTag = it
            QueueShowOnlyTag.name = null
        }
        val loaded = runCatching { loadPage(repository, queueId, epubBytes) }.getOrElse {
            error = it.message ?: "Could not load this queue."
            return@LaunchedEffect
        }
        queue = loaded.queue
        works = loaded.works
        members = loaded.members
        tags = loaded.tags
        bytes = loaded.bytes
        userTags = loaded.userTags
        error = if (loaded.queue == null) "This reading queue no longer exists." else null
    }

    BackHandler(enabled = selecting || reordering) {
        selecting = false
        reordering = false
        selected = emptySet()
    }

    BackHandler(enabled = onBackToOrganizer != null && !selecting && !reordering) {
        onBackToOrganizer?.invoke()
    }

    val context = LocalContext.current
    val activity = context as? FragmentActivity
    val shareActions = remember(context) { io.github.cidy02.kudos.reader.ReaderWorkActions(context) }
    val shownSettings by remember(settingsRepository) {
        settingsRepository?.settings ?: flowOf(
            KudosSettings(privacy = PrivacySettings(hideMatureContent = false))
        )
    }.collectAsState(
        initial = if (settingsRepository == null) {
            KudosSettings(privacy = PrivacySettings(hideMatureContent = false))
        } else {
            KudosSettings.Defaults
        }
    )
    val reveal by remember(privacyGate) {
        privacyGate?.state ?: MutableStateFlow(PrivacyRevealState())
    }.collectAsState()
    val current = queue
    val palette = if (current == null) tokens.scopePalette else queuePalette(tokens.theme, current)
    val preservedIds = works.filter { it.hasEpub && (bytes[it.id] ?: 0L) > 0 }.map { it.id }.toSet()
    val hidesMature = works.any { isHiddenMature(it, shownSettings, reveal) }
    val filterItems = remember(works, index, shownSettings.privacy, reveal) {
        LibraryQuery.scopedItems(works, index, shownSettings.privacy, reveal)
    }
    // iOS ReadingQueueBrowser: with Hide Mature on, a selection only covered works supply is
    // dropped, so a relock takes it off the list, the badge and the panel.
    val safeFilters = remember(filters, filterItems, shownSettings.privacy.hideMatureContent) {
        filters.keepingUncoveredWorkFacets(filterItems, shownSettings.privacy.hideMatureContent)
    }
    val filtersActive = safeFilters.hasActiveFilters || filterText.isNotBlank() || sort != LibrarySort.Natural
    val filterBadge = safeFilters.activeCount + (if (filterText.isNotBlank()) 1 else 0)
    val narrowed = quick != QueueQuickFilter.All || filtersActive || onlyTag != null
    val filtered = LibraryQuery.applyScoped(filterItems, filterText, safeFilters, sort).filter { work ->
        quick.matches(work, work.id in preservedIds) &&
            (onlyTag == null || onlyTag in userTags[work.id].orEmpty())
    }
    // LIB-5, iOS ReadingQueueBrowser: the page in four sections. Reorder works on In line only,
    // over the whole queue; Select keeps the filtered sections.
    val memberById = members.associateBy { it.second.id }
    val pageMembers = members.filter { !isHiddenMature(it.second, shownSettings, reveal) }
    val fullPartition = ReadingQueueSections.partition(pageMembers)
    val actionableInLine = fullPartition.inLineAll.map { it.work }.filter { !isObscuredMature(it, shownSettings, reveal) }
    val inLineIds = actionableInLine.map { it.id }
    val positions = ReadingQueueSections.inLinePositions(actionableInLine)
    val canReorder = inLineIds.size > 1 && !narrowed && !hidesMature
    val dragLive = canReorder && ReadingQueueFacts.isDragLive(reordering, selecting, narrowed)
    val showsWholeQueue = reordering && !selecting && !hidesMature
    val partition = if (showsWholeQueue) fullPartition else ReadingQueueSections.partition(filtered.mapNotNull { memberById[it.id] })
    val shown = if (showsWholeQueue) fullPartition.orderedWorks else filtered
    LaunchedEffect(canReorder) { if (reordering && !canReorder) reordering = false }
    // A selection acts on what is on screen (iOS `selectedWorks`, L3 B2 #1): a work the quick
    // filter hides leaves it, so Remove never takes a work unseen (audit A5-6).
    val shownIds = shown.mapTo(linkedSetOf()) { it.id }
    LaunchedEffect(shownIds, selected) {
        val seen = LibrarySelection.visible(selected, shownIds)
        if (seen.size != selected.size) selected = seen
    }
    val preservedBytes = preservedIds.sumOf { bytes[it] ?: 0L }
    val reorderLabel = when {
        narrowed -> "Clear Filters to Reorder"
        hidesMature -> "Show Mature to Reorder"
        else -> "Reorder"
    }

    val workActions = workRepository?.let {
        scopedWorkActions(
            it, repository, downloadQueue, workImporter, shownSettings.app.confirmBeforeDelete,
            onOpenWork, onOpenReader, onOpenComments,
            onSelect = { id -> selecting = true; selected = setOf(id) },
            onReveal = { id -> privacyGate?.reveal(id, activity) },
            onChanged = { reload += 1 }
        )
    }

    fun activate(work: SavedWork) {
        when {
            selecting -> selected = toggleId(selected, work.id)
            isObscuredMature(work, shownSettings, reveal) -> privacyGate?.reveal(work.id, activity)
            else -> openWork(work, onOpenReader, onOpenWork)
        }
    }

    val haptics = io.github.cidy02.kudos.ui.components.rememberKudosHaptics()
    val toasts = io.github.cidy02.kudos.ui.components.LocalActionToastCenter.current
    fun allowsRowActions(work: SavedWork) =
        !isHiddenMature(work, shownSettings, reveal) && !isObscuredMature(work, shownSettings, reveal)

    /** iOS `moveWork(_:toIndex:requireDragLive: false)`: In line works in their own slots. */
    fun moveInLine(work: SavedWork, requestedIndex: Int) {
        val eligible = inLineIds
        val index = eligible.indexOf(work.id)
        val target = ReadingQueueSections.moveTarget(index, requestedIndex, eligible.size) ?: return
        val order = eligible.toMutableList().apply { removeAt(index); add(target, work.id) }
        scope.launch {
            repository.reorderInLine(queueId, order, eligible)
            reload += 1
        }
    }

    /** iOS `sortAllIntoLine`: the actionable New works, to the end of In line. */
    fun sortAllIntoLine(entries: List<ReadingQueueSectionEntry>) {
        scope.launch {
            val targets = repository.sortNew.actionableMemberships(entries.map { it.membership.id }, queueId, ::allowsRowActions)
            if (targets.isEmpty()) return@launch
            haptics.selection()
            repository.sortIntoLine(queueId, targets.map { it.id })
            reload += 1
        }
    }

    /** iOS: the New banner's Sort opens Sort New over the queue page. */
    fun openSortNew(entries: List<ReadingQueueSectionEntry>) {
        scope.launch {
            val targets = repository.sortNew.actionableMemberships(entries.map { it.membership.id }, queueId, ::allowsRowActions)
            if (targets.isNotEmpty()) sortNewIds = targets.map { it.id }
        }
    }

    /** iOS `WorkActionUndo.removeFromQueue` with the toast's Undo (SHELL-3's centre). */
    fun removeWithUndo(ids: Collection<String>) {
        scope.launch {
            val undo = repository.removeWorksWithUndo(queueId, ids.toList())
            reload += 1
            if (undo != null) toasts?.showUndo(undo.message) {
                scope.launch { repository.undoQueueRemoval(undo); reload += 1 }
            }
        }
    }

    /** iOS `queueMenu(for:)`: Sort into line for New, the four moves for In line. */
    fun queueActions(entry: ReadingQueueSectionEntry?, work: SavedWork): QueueItemMenuActions {
        val inLineIndex = if (entry?.section == ReadingQueueSectionKind.InLine) inLineIds.indexOf(work.id).takeIf { it >= 0 } else null
        val (up, down) = ReadingQueueSections.moveStepAvailability(inLineIndex, inLineIds.size)
        val inLine = entry?.section == ReadingQueueSectionKind.InLine
        return QueueItemMenuActions(
            sortIntoLine = if (entry?.section == ReadingQueueSectionKind.New) ({ sortAllIntoLine(listOf(entry)) }) else null,
            moveToTop = if (inLine) ({ moveInLine(work, 0) }) else null,
            moveUp = if (up) ({ moveInLine(work, (inLineIndex ?: 0) - 1) }) else null,
            moveDown = if (down) ({ moveInLine(work, (inLineIndex ?: 0) + 1) }) else null,
            moveToBottom = if (inLine) ({ moveInLine(work, inLineIds.size - 1) }) else null,
            share = if (shareActions.shareIntent(work) != null) ({ shareActions.share(work) }) else null
        )
    }

    /** iOS row swipes: Sort into line on a New work, Read Next on an In line one. */
    @Composable
    fun leadingSwipes(entry: ReadingQueueSectionEntry): List<SwipeAction> = when (entry.section) {
        ReadingQueueSectionKind.New -> listOf(SwipeAction(
            "Sort into line", Icons.AutoMirrored.Outlined.PlaylistAdd, palette.tint
        ) { sortAllIntoLine(listOf(entry)) })
        ReadingQueueSectionKind.InLine -> listOf(SwipeAction(
            "Read Next", Icons.Filled.VerticalAlignTop, palette.tint
        ) { moveInLine(entry.work, 0) })
        else -> emptyList()
    }

    ProvidePushedShellChrome(
        hasSubjectHeader = true,
        hideTabBar = selecting,
        onBack = when {
            selecting || reordering -> {
                {
                    selecting = false
                    reordering = false
                    selected = emptySet()
                }
            }
            onBackToOrganizer != null -> {
                { onBackToOrganizer.invoke() }
            }
            else -> null
        },
        trailingContent = if (current != null) {
            {
                PageToolbarActions(
                    palette = palette,
                    selecting = selecting,
                    selectedCount = selected.size,
                    total = shown.size,
                    filtersActive = filtersActive,
                    badge = filterBadge,
                    custom = current.kindRaw == ReadingQueueKind.CUSTOM,
                    canReorder = canReorder,
                    reorderLabel = reorderLabel,
                    showMatureToggle = shownSettings.privacy.hideMatureContent,
                    matureRevealed = reveal.revealAll,
                    menuOpen = menu,
                    onAdd = { showAdd = true },
                    onFilter = { showFilters = true },
                    onClearFilters = { filters = LibraryFilterState(); sort = LibrarySort.Natural; filterText = ""; quick = QueueQuickFilter.All; onlyTag = null },
                    onMenu = { menu = true },
                    onDismissMenu = { menu = false },
                    onToggleMature = { privacyGate?.toggleRevealAll(activity) },
                    onSelect = { if (works.isNotEmpty()) { selecting = true; reordering = false } },
                    onReorder = { reordering = true; selecting = false; selected = emptySet() },
                    onDisplay = { displayMode = it; menu = false },
                    displayMode = displayMode,
                    expandAll = expandAll, onExpandAll = { expandAll = !expandAll; menu = false },
                    onDetails = { onManageQueue(current.id) },
                    onEdit = { showEdit = true },
                    onDelete = { showDelete = true },
                    onSelectAll = {
                        selected = if (shown.all { it.id in selected } && shown.isNotEmpty()) {
                            emptySet()
                        } else {
                            // iOS `toggleSelectAll` opens Finished so every selected work is seen.
                            if (partition.finished.isNotEmpty()) finishedExpanded = true
                            shown.map { it.id }.toSet()
                        }
                    },
                    onRemove = { showRemove = true },
                    onDone = { selecting = false; reordering = false; selected = emptySet() },
                    showsRemove = workRepository == null
                )
            }
        } else null
    )

    KudosRefreshBox(
        onRefresh = {
            reload += 1
            val refresh = metadataRefresh
            if (refresh != null) {
                works.forEach { work -> runCatching { refresh.refresh(work) } }
                reload += 1
            }
        },
        modifier = Modifier.fillMaxSize()
    ) {
        Column(
            Modifier.fillMaxSize().subjectScreenWash(palette).verticalScroll(rememberScrollState())
                // Room for the selection bar under the last row.
                .padding(bottom = if (selecting && workRepository != null) 88.dp else 0.dp)
        ) {
            Spacer(Modifier.height(WindowInsets.systemBars.asPaddingValues().calculateTopPadding() + 56.dp))
            if (current != null) {
                val visibleHeaderWorks = works.filter {
                    LibraryPrivacy.visibility(it, shownSettings.privacy, reveal) == LibraryPrivacyVisibility.Visible
                }
                val coverStack: @Composable () -> Unit = {
                    io.github.cidy02.kudos.ui.components.CoverStack(
                        kind = io.github.cidy02.kudos.ui.components.CoverStackKind.Queue,
                        name = current.displayName,
                        hue = current.hue,
                        pickedHex = current.colorHex,
                        backs = visibleHeaderWorks.take(io.github.cidy02.kudos.ui.components.CoverStackLayout.maxBacks),
                        width = 96.dp,
                        height = 96.dp,
                        identity = current.id
                    )
                }
                if (io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale()) {
                    Column(
                        Modifier.padding(top = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Box(Modifier.padding(horizontal = SubjectMetrics.headerGutter)) { coverStack() }
                        SubjectHeaderBlock(
                            kicker = ReadingQueueFacts.kicker("Home"),
                            title = if (selecting) "${selected.size} selected" else current.displayName,
                            subtitle = if (selecting) null else ReadingQueueFacts.subtitle(
                                works.size,
                                preservedIds.size,
                                preservedBytes
                            ),
                            palette = palette
                        )
                    }
                } else {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(
                                start = SubjectMetrics.headerGutter,
                                end = SubjectMetrics.headerGutter,
                                top = 4.dp
                            ),
                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        coverStack()
                        SubjectHeaderBlock(
                            kicker = ReadingQueueFacts.kicker("Home"),
                            title = if (selecting) "${selected.size} selected" else current.displayName,
                            subtitle = if (selecting) null else ReadingQueueFacts.subtitle(
                                works.size,
                                preservedIds.size,
                                preservedBytes
                            ),
                            palette = palette,
                            gutter = 0.dp,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                if (!reordering) {
                    QueueHeaderDetails(
                        works = works,
                        preservedIds = preservedIds,
                        tags = tags,
                        palette = palette,
                        quickFilter = quick,
                        onQuickFilter = { quick = it },
                        onAddTag = { showTag = true },
                        modifier = Modifier.padding(top = 12.dp)
                    )
                }
                when {
                    works.isEmpty() -> EmptyCopy(
                        title = "Add works",
                        message = "Works you add show up here, in the order you choose.",
                        action = null,
                        onAction = {}
                    )
                    shown.isEmpty() -> EmptyCopy(
                        title = "No matching works",
                        message = "Your filters don't match any works in this queue.",
                        action = "Clear Filters",
                        onAction = { filters = LibraryFilterState(); sort = LibrarySort.Natural; filterText = ""; quick = QueueQuickFilter.All; onlyTag = null }
                    )
                    else -> {
                        // LIB-5, iOS ReadingQueueBrowser `detailedList` / `compactGrid`: New, Up next,
                        // In line, Waiting, Finished. Only In line is numbered and reorderable.
                        val obscured = { work: SavedWork -> isObscuredMature(work, shownSettings, reveal) }
                        val upNextEntry = if (dragLive) null else partition.inLineAll.firstOrNull { !obscured(it.work) }
                        val inLineEntries = partition.inLineAll.filter { it.id != upNextEntry?.id }
                        val grid = displayMode == QueueDisplayMode.Compact && !dragLive
                        val entryRow: @Composable (ReadingQueueSectionEntry, Boolean) -> Unit = { entry, drag ->
                            val work = entry.work
                            key(work.id) {
                                Column {
                                    WorkRow(
                                        work = work,
                                        downloadQueue = downloadQueue,
                                        actions = workActions,
                                        queueActions = queueActions(entry, work),
                                        detailed = displayMode == QueueDisplayMode.Detailed, expandAll = expandAll,
                                        onRemove = { removeOne = work },
                                        obscured = obscured(work),
                                        selecting = selecting,
                                        selected = work.id in selected,
                                        drag = drag,
                                        onClick = { activate(work) },
                                        onStep = { delta ->
                                            moveInLine(work, inLineIds.indexOf(work.id) + delta)
                                        },
                                        // iOS: Up next swipes only to Remove.
                                        leading = if (entry.id == upNextEntry?.id) emptyList() else leadingSwipes(entry),
                                        position = if (entry.section == ReadingQueueSectionKind.InLine && !obscured(work)) positions[work.id] else null,
                                        onSortIntoLine = if (entry.section == ReadingQueueSectionKind.New && !selecting && !reordering && !obscured(work)) {
                                            { sortAllIntoLine(listOf(entry)) }
                                        } else null
                                    )
                                    if (!obscured(work)) QueueAnnotationLine(
                                        entry.hasNewChapter, entry.originDisplayLine,
                                        Modifier.padding(start = 20.dp, end = 20.dp, bottom = 6.dp)
                                    )
                                }
                            }
                        }
                        val sectionEntries: @Composable (List<ReadingQueueSectionEntry>, Boolean) -> Unit = { entries, drag ->
                            if (grid) {
                                Column(Modifier.padding(horizontal = 12.dp)) {
                                    entries.chunked(2).forEach { row ->
                                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            row.forEach { entry ->
                                                val work = entry.work
                                                key(work.id) {
                                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                                        val downloadFraction = rememberWorkDownloadFraction(work, downloadQueue)
                                                        QueueWorkItem(
                                                            work, workActions, selecting || reordering, obscured(work),
                                                            onClick = { activate(work) }, onRemove = { removeOne = work },
                                                            queueActions = queueActions(entry, work),
                                                            leading = leadingSwipes(entry),
                                                            onSortIntoLine = if (entry.section == ReadingQueueSectionKind.New && !obscured(work)) {
                                                                { sortAllIntoLine(listOf(entry)) }
                                                            } else null
                                                        ) { _ ->
                                                            SubjectWorkCoverCard(
                                                                work = work,
                                                                modifier = Modifier.fillMaxWidth(),
                                                                obscured = obscured(work),
                                                                downloadFraction = downloadFraction,
                                                                isSelecting = selecting,
                                                                isSelected = work.id in selected
                                                            )
                                                        }
                                                        if (!obscured(work)) QueueAnnotationLine(entry.hasNewChapter, entry.originDisplayLine)
                                                    }
                                                }
                                            }
                                            if (row.size == 1) Spacer(Modifier.weight(1f))
                                        }
                                    }
                                }
                            } else {
                                entries.forEach { entryRow(it, drag) }
                            }
                        }
                        if (partition.new.isNotEmpty()) {
                            val actionableNew = partition.new.filter { !obscured(it.work) }
                            QueueNewSectionBanner(
                                entries = actionableNew,
                                palette = palette,
                                canSort = actionableNew.isNotEmpty() && !selecting && !reordering,
                                onSort = { openSortNew(actionableNew) },
                                onSortAllIntoLine = { sortAllIntoLine(actionableNew) },
                                modifier = Modifier.padding(top = 10.dp)
                            )
                            sectionEntries(partition.new, false)
                        }
                        upNextEntry?.let { entry ->
                            SectionRuleHeader("Up Next", modifier = Modifier.padding(top = 16.dp))
                            entryRow(entry, false)
                        }
                        if (inLineEntries.isNotEmpty()) {
                            QueueSectionTitle(ReadingQueueSectionKind.InLine.title, Modifier.padding(top = 6.dp))
                            sectionEntries(inLineEntries, dragLive)
                        }
                        if (partition.waiting.isNotEmpty()) {
                            QueueWaitingHeader(Modifier.padding(top = 6.dp))
                            sectionEntries(partition.waiting, false)
                        }
                        if (partition.finished.isNotEmpty()) {
                            QueueFinishedHeader(
                                count = partition.finished.count { !obscured(it.work) },
                                expanded = finishedExpanded,
                                onToggle = { haptics.selection(); finishedExpanded = !finishedExpanded },
                                modifier = Modifier.padding(top = 6.dp)
                            )
                            if (finishedExpanded) sectionEntries(partition.finished, false)
                        }
                    }
                }
            }
        }
    }

    if (selecting && workRepository != null) {
        // iOS 1bg: "the four things a queue can do to a selection", and the rest under More.
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
            ScopedSelectionBar(
                selectedWorks = works.filter { it.id in selected },
                removeLabel = "Remove from Queue",
                scopeName = "queue",
                workRepository = workRepository,
                workImporter = workImporter,
                queueRepository = repository,
                downloadQueue = downloadQueue,
                palette = palette,
                currentQueueId = queueId,
                // iOS `bulkRemove`: one Undo toast for the whole removal (SHELL-3).
                onRemove = {
                    val undo = repository.removeWorksWithUndo(queueId, selected.toList())
                    if (undo != null) toasts?.showUndo(undo.message) {
                        scope.launch { repository.undoQueueRemoval(undo); reload += 1 }
                    }
                },
                onChanged = { reload += 1 },
                onDone = { selecting = false; selected = emptySet(); reload += 1 }
            )
        }
    }

    val sortingQueue = queue
    val sortIds = sortNewIds
    if (sortIds != null && sortingQueue != null) {
        QueueSortNewScreen(
            repository = repository,
            queue = sortingQueue,
            membershipIds = sortIds,
            palette = palette,
            isVisible = ::allowsRowActions,
            privacyKey = shownSettings.privacy to reveal,
            onDismiss = { sortNewIds = null; reload += 1 }
        )
    }

    if (showFilters) {
        LibraryFilterPanel(
            palette = palette,
            filters = safeFilters, sort = sort, userTags = index.userTags, collections = index.collections,
            searchQuery = filterText, onSearchQueryChange = { filterText = it },
            matchingItems = filterItems,
            onFiltersChange = { filters = it }, onSortChange = { sort = it },
            onClear = { filters = LibraryFilterState(); sort = LibrarySort.Natural; filterText = "";
                quick = QueueQuickFilter.All; onlyTag = null },
            onApply = { showFilters = false }, onDismiss = { showFilters = false }
        )
    }
    if (showAdd && current != null) {
        var candidates by remember(current.id) { mutableStateOf<List<SavedWork>?>(null) }
        LaunchedEffect(current.id) {
            candidates = runCatching { repository.worksAvailableToAdd(current.id) }.getOrDefault(emptyList())
        }
        candidates?.let { available ->
            AddLibraryWorksSheet(
                destinationName = current.displayName,
                scopeName = "queue",
                candidates = available,
                privacy = shownSettings.privacy,
                reveal = reveal,
                onToggleMature = { privacyGate?.toggleRevealAll(activity) },
                onDismiss = { showAdd = false },
                onAdd = { chosen ->
                    showAdd = false
                    // On the end of the queue, in the order the picker showed them (iOS `append`).
                    scope.launch {
                        // iOS `addWorksSheet`: picked works enter as New, by hand (LIB-5).
                        chosen.forEach {
                            repository.addWork(current.id, it.id, state = io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates.NEW, origin = QueueMembershipOrigin.manual)
                        }
                        reload += 1
                    }
                }
            )
        }
    }
    if (showEdit && current != null && current.kindRaw == ReadingQueueKind.CUSTOM) {
        QueueEditorSheet(
            repository = repository,
            existing = current,
            onDismiss = { showEdit = false },
            onSaved = { showEdit = false; reload += 1 },
            privacy = shownSettings.privacy,
            reveal = reveal,
            onToggleMature = { privacyGate?.toggleRevealAll(activity) }
        )
    }
    if (showTag && current != null) {
        if (selecting && workRepository != null) WorkBulkTagSheet(
            workRepository = workRepository,
            workIds = selected.toList(),
            palette = palette,
            onDismiss = { showTag = false; reload += 1 }
        ) else QueueTagSheet(
            repository = repository,
            queues = listOf(current),
            palette = palette,
            onDismiss = { showTag = false; reload += 1 }
        )
    }
    if (showDelete && current != null) {
        AlertDialog(
            onDismissRequest = { showDelete = false },
            title = { Text(ReadingQueueFacts.deleteTitle(listOf(current))) },
            text = { Text(ReadingQueueFacts.deleteMessage(1)) },
            confirmButton = {
                TextButton(onClick = {
                    showDelete = false
                    scope.launch {
                        repository.deleteQueue(current.id)
                        onBackToOrganizer?.invoke()
                    }
                }) { Text("Delete", color = LocalKudosTokens.current.destructive) }
            },
            dismissButton = { TextButton(onClick = { showDelete = false }) { Text("Cancel") } }
        )
    }
    removeOne?.let { work ->
        AlertDialog(
            onDismissRequest = { removeOne = null }, title = { Text("Remove this work?") },
            text = { Text("This work will leave this queue. It will stay in your Library.") },
            confirmButton = { TextButton(onClick = {
                removeOne = null
                removeWithUndo(listOf(work.id))
            }) { Text("Remove", color = LocalKudosTokens.current.destructive) } },
            dismissButton = { TextButton(onClick = { removeOne = null }) { Text("Cancel") } }
        )
    }
    if (showRemove) {
        val count = selected.size
        AlertDialog(
            onDismissRequest = { showRemove = false },
            title = { Text(SelectionActions.removeTitle(count)) },
            text = { Text(SelectionActions.removeMessage("queue")) },
            confirmButton = {
                TextButton(onClick = {
                    val ids = selected
                    showRemove = false
                    removeWithUndo(ids)
                    selected = emptySet()
                    selecting = false
                }) { Text("Remove", color = LocalKudosTokens.current.destructive) }
            },
            dismissButton = { TextButton(onClick = { showRemove = false }) { Text("Cancel") } }
        )
    }
    error?.let { message ->
        AlertDialog(
            onDismissRequest = { error = null },
            title = { Text("Reading queue") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { error = null }) { Text("OK") } }
        )
    }
}

@Composable
private fun PageToolbarActions(
    palette: io.github.cidy02.kudos.ui.subject.SubjectPalette,
    selecting: Boolean,
    selectedCount: Int,
    total: Int,
    filtersActive: Boolean,
    badge: Int,
    custom: Boolean,
    canReorder: Boolean,
    reorderLabel: String,
    showMatureToggle: Boolean,
    matureRevealed: Boolean,
    menuOpen: Boolean,
    onAdd: () -> Unit,
    onFilter: () -> Unit,
    onClearFilters: () -> Unit,
    onMenu: () -> Unit,
    onDismissMenu: () -> Unit,
    onToggleMature: () -> Unit,
    onSelect: () -> Unit,
    onReorder: () -> Unit,
    onDisplay: (QueueDisplayMode) -> Unit,
    displayMode: QueueDisplayMode,
    expandAll: Boolean,
    onExpandAll: () -> Unit,
    onDetails: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
    onSelectAll: () -> Unit,
    onRemove: () -> Unit,
    onDone: () -> Unit,
    showsRemove: Boolean = true
) {
    if (selecting) {
        TextButton(onClick = onSelectAll) {
            Text(if (selectedCount == total && total > 0) "Deselect All" else "Select All", color = palette.controlInk)
        }
        if (showsRemove) TextButton(onClick = onRemove, enabled = selectedCount > 0,
            colors = ButtonDefaults.textButtonColors(contentColor = LocalKudosTokens.current.destructive)) { Text("Remove") }
        TextButton(onClick = onDone) { Text("Done", color = palette.controlInk) }
    } else {
        // iOS 1h: "an accent-filled + for adding works" (.glassProminent).
        ToolbarAddButton(onClick = onAdd, accessibilityName = "Add Works", palette = palette, prominent = true)
        FilterButton(
            filtersActive = filtersActive,
            onClick = onFilter,
            badgeCount = badge,
            onClearFilters = onClearFilters
        )
        Box {
            ToolbarCircleButton(onClick = onMenu, accessibilityName = "More") {
                Icon(Icons.Filled.MoreVert, contentDescription = null)
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = onDismissMenu) {
                if (showMatureToggle) {
                    DropdownMenuItem(
                        text = { Text(if (matureRevealed) "Hide mature" else "Show mature") },
                        leadingIcon = {
                            Icon(
                                if (matureRevealed) Icons.Filled.VisibilityOff else Icons.Filled.Visibility,
                                contentDescription = null
                            )
                        },
                        onClick = { onDismissMenu(); onToggleMature() }
                    )
                }
                DropdownMenuItem(text = { Text("Select") }, onClick = { onDismissMenu(); onSelect() })
                DropdownMenuItem(
                    text = { Text(reorderLabel) },
                    enabled = canReorder,
                    onClick = { onDismissMenu(); if (canReorder) onReorder() }
                )
                QueueDisplayMode.entries.forEach { mode ->
                    DropdownMenuItem(text = { Text("${if (mode == displayMode) "✓ " else ""}Display · ${mode.name}") },
                        onClick = { onDisplay(mode) })
                }
                if (displayMode == QueueDisplayMode.Detailed) DropdownMenuItem(
                    text = { Text(if (expandAll) "Collapse All" else "Expand All") }, onClick = onExpandAll
                )
                DropdownMenuItem(text = { Text("Queue details") }, onClick = { onDismissMenu(); onDetails() })
                if (custom) {
                    DropdownMenuItem(text = { Text("Edit Queue") }, onClick = { onDismissMenu(); onEdit() })
                    DropdownMenuItem(text = { Text("Delete Queue", color = LocalKudosTokens.current.destructive) }, onClick = { onDismissMenu(); onDelete() })
                }
            }
        }
    }
}

@Composable
private fun WorkRow(
    work: SavedWork,
    downloadQueue: DownloadQueue?,
    actions: LibraryCardActions?,
    queueActions: QueueItemMenuActions?,
    detailed: Boolean,
    expandAll: Boolean,
    onRemove: () -> Unit,
    obscured: Boolean,
    selecting: Boolean,
    selected: Boolean,
    drag: Boolean,
    onClick: () -> Unit,
    onStep: (Int) -> Unit,
    leading: List<SwipeAction>? = null,
    /** iOS: an In line row's place, spoken as "Position N". */
    position: Int? = null,
    onSortIntoLine: (() -> Unit)? = null
) {
    QueueWorkItem(
        work, actions, selecting || drag, obscured, onClick, onRemove, queueActions,
        leading = leading, onSortIntoLine = onSortIntoLine,
        modifier = if (position != null) Modifier.semantics { stateDescription = "Position $position" } else Modifier
    ) { openMenu ->
        if (detailed && !drag) io.github.cidy02.kudos.ui.components.SensitiveWorkRow(
            work = work, onOpenWork = { onClick() }, onLongClick = openMenu,
            expandAll = expandAll, selecting = selecting, selected = selected, obscured = obscured,
            onSelect = onClick, onReveal = onClick, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
        ) else QueueLedgerCard(
            work = work,
            downloadFraction = rememberWorkDownloadFraction(work, downloadQueue),
            obscured = obscured,
            selecting = selecting,
            selected = selected,
            drag = drag,
            onStep = onStep,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp)
        )
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun QueueWorkItem(
    work: SavedWork,
    actions: LibraryCardActions?,
    editing: Boolean,
    obscured: Boolean,
    onClick: () -> Unit,
    onRemove: () -> Unit,
    queueActions: QueueItemMenuActions? = null,
    /** LIB-5: the queue's own leading swipes (Sort into line, Read Next); null keeps the Library's. */
    leading: List<SwipeAction>? = null,
    /** iOS `SortIntoLineAccessibilityModifier`: a TalkBack action on a New row. */
    onSortIntoLine: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    content: @Composable (() -> Unit) -> Unit
) {
    var menuOpen by remember(work.id) { mutableStateOf(false) }
    val sortAction = onSortIntoLine?.takeIf { !editing && !obscured }
    val row = @Composable {
        Box(modifier.combinedClickable(onClick = onClick,
            onLongClick = { if (!editing && !obscured) menuOpen = true })
            .then(if (sortAction != null) Modifier.semantics {
                customActions = listOf(CustomAccessibilityAction("Sort into line") { sortAction(); true })
            } else Modifier)) {
            content { if (!editing && !obscured) menuOpen = true }
            if (actions != null) LibraryWorkMenu(
                menuOpen, { menuOpen = false }, work, actions,
                scopedRemovalLabel = "Remove from Queue", onScopedRemove = onRemove,
                queueActions = queueActions
            )
        }
    }
    if (editing || obscured || actions == null) row()
    else SwipeActionRow(
        leading = leading ?: leadingSwipeActions(work, LibrarySectionKind.ReadingNow, actions),
        trailing = listOf(SwipeAction("Remove", Icons.Outlined.RemoveCircleOutline,
            androidx.compose.material3.MaterialTheme.colorScheme.error, onRemove)),
        content = row
    )
}

@Composable
private fun EmptyCopy(title: String, message: String, action: String?, onAction: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.padding(horizontal = 24.dp, vertical = 28.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, color = tokens.primaryInk, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        Text(message, color = tokens.secondaryInk, fontSize = 15.sp)
        if (action != null) TextButton(onClick = onAction) { Text(action) }
    }
}

private fun isHiddenMature(
    work: SavedWork,
    settings: KudosSettings,
    reveal: PrivacyRevealState
): Boolean {
    return LibraryPrivacy.visibility(work, settings.privacy, reveal) == LibraryPrivacyVisibility.Hidden
}

private fun isObscuredMature(
    work: SavedWork,
    settings: KudosSettings,
    reveal: PrivacyRevealState
): Boolean {
    return LibraryPrivacy.visibility(work, settings.privacy, reveal) == LibraryPrivacyVisibility.Obscured
}

private fun openWork(work: SavedWork, onOpenReader: (String) -> Unit, onOpenWork: (String) -> Unit) {
    if (work.hasEpub) onOpenReader(work.id) else onOpenWork(work.id)
}

private fun toggleId(selected: Set<String>, id: String): Set<String> {
    return if (id in selected) selected - id else selected + id
}

internal fun moveWorkToIndex(works: List<SavedWork>, index: Int, target: Int): List<SavedWork>? {
    if (index !in works.indices || target !in works.indices || index == target) return null
    val next = works.toMutableList()
    val item = next.removeAt(index)
    next.add(target, item)
    return next
}

private data class PageLoad(
    val queue: ReadingQueue?,
    val members: List<Pair<ReadingQueueMembership, SavedWork>>,
    val works: List<SavedWork>,
    val tags: List<String>,
    val bytes: Map<String, Long>,
    val userTags: Map<String, Set<String>>
)

private suspend fun loadPage(
    repository: ReadingQueueRepository,
    queueId: String,
    epubBytes: (String) -> Long
): PageLoad {
    val queue = repository.getQueue(queueId)
    val items = if (queue == null) emptyList() else repository.listWorks(queueId)
    val members = ReadingQueueSections.ordered(items.mapNotNull { item -> item.work?.let { item.membership to it } })
    val works = members.map { it.second }
    val sizes = withContext(Dispatchers.IO) {
        works.associate { work -> work.id to runCatching { epubBytes(work.id) }.getOrDefault(0L) }
    }
    return PageLoad(
        queue = queue,
        members = members,
        works = works,
        tags = if (queue == null) emptyList() else repository.tagsForQueue(queueId).map { it.name },
        bytes = sizes,
        userTags = repository.userTagNamesByWork(works.map { it.id })
    )
}
