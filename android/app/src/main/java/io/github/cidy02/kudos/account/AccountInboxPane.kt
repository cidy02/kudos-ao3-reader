package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.app.DebugShotEffect
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.MarkEmailRead
import androidx.compose.material.icons.outlined.MarkEmailUnread
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.comments.AO3CommentTimestamp
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentParticipantRole
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentWorkAuthor
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxBulkAction
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxFilterField
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxFilterForm
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxFilterOption
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.ui.components.CommentAvatar
import io.github.cidy02.kudos.ui.components.CommentParticipantBadge
import io.github.cidy02.kudos.ui.components.DestructiveConfirmation
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.ErrorStateCard
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.LocalSubjectPalette
import io.github.cidy02.kudos.ui.subject.SubjectFieldLabel
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.SwipeAction
import io.github.cidy02.kudos.ui.subject.SwipeActionRow
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.WorkSelectionBubble
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import java.text.NumberFormat
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale

/** Account › Activity › Inbox, drawn with the shared subject-page language. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AccountInboxPane(
    inboxRepository: AO3InboxRepository,
    /** Who wrote each work on the page, for the Author badge: local first, then the work's page. */
    workAuthors: InboxWorkAuthorsSource,
    currentUsername: String?,
    onOpenWorkComments: (workId: Long, focusedId: Long?) -> Unit,
    /** iOS's "Chapter Comments": the comments of the chapter an inbox comment was left on. */
    onOpenChapterComments: (workId: Long, commentId: Long, chapterPosition: Int) -> Unit = { _, _, _ -> },
    /** iOS's Reply: the comment's thread with the reply composer open for it. */
    onReply: (workId: Long, commentId: Long) -> Unit = { _, _ -> },
    /** A comment whose work the Inbox did not name has no thread here: its page on AO3. */
    onOpenWeb: (String) -> Unit = {},
    /** iOS "…" › "Inbox Settings on AO3": the account's AO3 preferences, where the Inbox's own are. */
    onOpenInboxSettings: () -> Unit = {},
    /**
     * iOS `AccountInboxRows.onSeeAll`: a trailing "See All Comments" row. Null in the full feed,
     * as on iOS, where only a capped preview would pass it.
     */
    onSeeAll: (() -> Unit)? = null,
    settingsRepository: SettingsRepository? = null,
    modifier: Modifier = Modifier,
    viewModel: AccountInboxViewModel = viewModel(
        key = "account-inbox",
        factory = AccountInboxViewModel.factory(inboxRepository, workAuthors)
    )
) {
    val state by viewModel.uiState.collectAsState()
    val settingsFlow = settingsRepository?.settings
        ?: kotlinx.coroutines.flow.flowOf(KudosSettings.Defaults)
    val settings by settingsFlow.collectAsState(initial = KudosSettings.Defaults)
    val palette = LocalSubjectPalette.current
    var filtersOpenedIn by remember { mutableStateOf<AO3PageCache.Scope?>(null) }
    val viewerScope = viewModel.viewerScope()
    DebugShotEffect("inbox", ready = state.filterForm != null) { filtersOpenedIn = viewerScope }

    var pendingDelete by remember { mutableStateOf<PendingInboxDelete?>(null) }
    // A confirmation belongs to the session that showed it: the Inbox resets when the session
    // changes, and the dialog goes with it (Codex's A59 review).
    LaunchedEffect(state) {
        if (pendingDelete?.let { it.openedIn != viewModel.viewerScope() } == true) pendingDelete = null
        if (filtersOpenedIn?.let { it != viewModel.viewerScope() } == true) filtersOpenedIn = null
    }

    ProvidePushedShellChrome(
        hasSubjectHeader = true,
        hideTabBar = state.isSelecting
    )

    DestructiveConfirmation(
        show = pendingDelete != null,
        title = if (pendingDelete?.items?.size == 1) {
            "Delete this notification from your AO3 Inbox?"
        } else {
            "Delete ${pendingDelete?.items?.size ?: 0} notifications from your AO3 Inbox?"
        },
        text = if (pendingDelete?.items?.size == 1) {
            "This removes the notification from your AO3 Inbox. The comment stays on AO3."
        } else {
            "This removes the selected notifications from your AO3 Inbox. " +
                "Your works in Kudos aren't deleted."
        },
        confirmText = "Delete From Inbox",
        // Always asked, as iOS: a notification deleted from AO3's Inbox has no undo (A63 F16).
        confirmBeforeDelete = true,
        onConfirm = {
            val pending = pendingDelete ?: return@DestructiveConfirmation
            pendingDelete = null
            viewModel.startBulkAction(AO3InboxBulkAction.Delete, pending.openedIn, pending.items)
        },
        onDismissRequest = { pendingDelete = null }
    )

    val openedIn = filtersOpenedIn
    val filterForm = state.filterForm
    if (openedIn != null && openedIn == viewerScope && filterForm != null) {
        AccountInboxFilterSheet(
            fields = filterForm.fields,
            selectedValues = state.currentFilterValues + state.filterValues,
            palette = palette,
            canApply = !state.isPerformingBulkAction,
            onApply = { values ->
                viewModel.applyStagedFilters(values, openedIn)
            },
            onDismiss = { filtersOpenedIn = null }
        )
    }

    if (state.actionError != null &&
        !(state.phase == AccountInboxUiState.Phase.Failed && state.items.isEmpty())
    ) {
        AlertDialog(
            onDismissRequest = viewModel::clearActionError,
            title = { Text("Couldn't update Inbox") },
            text = { Text(state.actionError ?: "AO3 couldn't update your Inbox.") },
            confirmButton = {
                TextButton(onClick = viewModel::clearActionError) { Text("OK") }
            }
        )
    }

    io.github.cidy02.kudos.ui.components.KudosRefreshBox(onRefresh = { viewModel.refresh() }) {
    Box(
        modifier = modifier
            .fillMaxSize()
            .subjectScreenWash(palette)
    ) {
        // The Inbox is its own route now, with nothing above it: start below the status bar, so
        // the toolbar row sits level with the shell's back button and the header below both.
        val topInset = androidx.compose.foundation.layout.WindowInsets.statusBars
            .asPaddingValues().calculateTopPadding()
        LazyColumn(
            contentPadding = PaddingValues(
                start = SubjectMetrics.accountGutter,
                end = SubjectMetrics.accountGutter,
                top = topInset,
                bottom = if (state.isSelecting) 92.dp else 24.dp
            ),
            modifier = Modifier.fillMaxSize()
        ) {
            item {
                InboxToolbar(
                    state = state,
                    palette = palette,
                    onBeginSelection = viewModel::beginSelection,
                    onToggleSelectAll = viewModel::toggleSelectAllCurrentPage,
                    onShowFilters = { filtersOpenedIn = viewerScope },
                    onApplyQuickFilter = viewModel::applyFilters,
                    onOpenInboxSettings = onOpenInboxSettings
                )
            }

            item {
                SubjectHeaderBlock(
                    kicker = "AO3 Account",
                    title = "Inbox",
                    palette = palette,
                    gutter = 0.dp,
                    modifier = Modifier.padding(top = 12.dp, bottom = 4.dp)
                )
            }

            inboxTally(state)?.let { tally ->
                item { InboxTallyLine(tally, state.currentFilterValues, palette) }
            }

            state.actionNotice?.let { message ->
                item {
                    Surface(
                        color = LocalKudosTokens.current.glassFill(0.09),
                        shape = RoundedCornerShape(SubjectMetrics.panelRadius),
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 12.dp)
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = message,
                                color = LocalKudosTokens.current.primaryInk,
                                fontSize = 14.sp,
                                modifier = Modifier.weight(1f)
                            )
                            TextButton(onClick = viewModel::clearActionNotice) { Text("OK") }
                        }
                    }
                }
            }

            if (state.isShowingStaleCache && state.items.isEmpty()) item {
                io.github.cidy02.kudos.ui.components.CachedAO3DataRow(Modifier.padding(top = 12.dp))
            }

            when {
                state.phase == AccountInboxUiState.Phase.Loading && state.items.isEmpty() -> {
                    item {
                        Box(Modifier.padding(top = 16.dp)) {
                            SubjectSkeletonList(
                                "Loading Inbox", count = 3,
                                shape = io.github.cidy02.kudos.ui.subject.SubjectSkeletonShape.Inbox,
                                scrollable = false
                            )
                        }
                    }
                }
                state.phase == AccountInboxUiState.Phase.Failed && state.items.isEmpty() -> {
                    item {
                        Box(Modifier.padding(top = 16.dp)) {
                            ErrorStateCard(
                                title = "Couldn't load your inbox",
                                message = state.actionError ?: "Something went wrong.",
                                primaryActionLabel = "Try Again",
                                onPrimaryAction = viewModel::retry
                            )
                        }
                    }
                }
                state.phase == AccountInboxUiState.Phase.Loaded && state.items.isEmpty() -> {
                    item {
                        Box(Modifier.padding(top = 16.dp)) {
                            EmptyStateCard(
                                title = "No comments yet",
                                message = "Comments on your works and replies to your comments " +
                                    "appear here from your AO3 inbox."
                            )
                        }
                    }
                }
                else -> {
                    item { Spacer(Modifier.height(12.dp)) }
                    if (state.isShowingStaleCache) item {
                        val tokens = LocalKudosTokens.current
                        val shape = RoundedCornerShape(topStart = SubjectMetrics.panelRadius,
                            topEnd = SubjectMetrics.panelRadius)
                        io.github.cidy02.kudos.ui.components.CachedAO3DataRow(
                            Modifier.background(tokens.glassFill(0.09), shape), inPanel = false)
                    }
                    itemsIndexed(state.items, key = { _, item -> item.id }) { index, item ->
                        val authors = state.workAuthorsById[item.workId].orEmpty()
                        val isFirst = index == 0 && !state.isShowingStaleCache
                        val isLast = index == state.items.lastIndex
                        val readAction = if (item.isUnread) AO3InboxBulkAction.MarkRead else AO3InboxBulkAction.MarkUnread
                        val swipes = inboxSwipeActions(
                            item = item,
                            isSelecting = state.isSelecting,
                            isPerformingAction = state.isPerformingBulkAction,
                            canToggleReadState = state.canPerformItemAction(readAction, item),
                            canDelete = state.canPerformItemAction(AO3InboxBulkAction.Delete, item)
                        )
                        val accent = LocalSubjectPalette.current.accent
                        val destructive = LocalKudosTokens.current.destructive
                        val reply = {
                            item.workId?.let { onReply(it, item.id) } ?: onOpenWeb(commentThreadUrl(item.id))
                        }
                        val toggleRead = { viewModel.startItemAction(readAction, item) }
                        val askDelete = {
                            pendingDelete = PendingInboxDelete(listOf(item), viewModel.viewerScope())
                        }
                        SwipeActionRow(
                            leading = swipes.leading.map { it.toSwipeAction(accent, destructive, reply, toggleRead, askDelete) },
                            trailing = swipes.trailing.map { it.toSwipeAction(accent, destructive, reply, toggleRead, askDelete) },
                            modifier = Modifier.testTag("Inbox row ${item.id}"),
                            shape = inboxSegmentShape(isFirst, isLast)
                        ) {
                        InboxItemCard(
                            item = item,
                            workAuthors = authors,
                            currentUsername = currentUsername,
                            isSelecting = state.isSelecting,
                            isSelected = item.id in state.selectedItemIds,
                            isSelectable = item.id in state.selectableItemIds,
                            isFirst = isFirst,
                            isLast = isLast,
                            isPerformingAction = state.isPerformingBulkAction,
                            canMarkRead = state.canPerformItemAction(
                                AO3InboxBulkAction.MarkRead,
                                item
                            ),
                            canMarkUnread = state.canPerformItemAction(
                                AO3InboxBulkAction.MarkUnread,
                                item
                            ),
                            canDelete = state.canPerformItemAction(
                                AO3InboxBulkAction.Delete,
                                item
                            ),
                            onOpen = {
                                item.workId?.let { onOpenWorkComments(it, item.id) }
                                    ?: onOpenWeb(commentThreadUrl(item.id))
                            },
                            onReply = reply,
                            onOpenChapter = inboxChapterCommentsAction(
                                item = item,
                                onOpenChapterComments = onOpenChapterComments,
                                onOpenWeb = onOpenWeb
                            ),
                            onToggleSelection = { viewModel.toggleSelection(item) },
                            onMarkRead = {
                                viewModel.startItemAction(AO3InboxBulkAction.MarkRead, item)
                            },
                            onMarkUnread = {
                                viewModel.startItemAction(AO3InboxBulkAction.MarkUnread, item)
                            },
                            onDelete = askDelete
                        )
                        }
                    }
                    // iOS: only under comments (`onSeeAll`, `!model.items.isEmpty`).
                    if (onSeeAll != null && state.items.isNotEmpty()) item {
                        AccountInboxSeeAllRow(unreadCount = state.unreadCount, onClick = onSeeAll)
                    }
                    item { Spacer(Modifier.height(12.dp)) }

                    if (state.totalPages > 1) {
                        item {
                            InboxPaginationControls(
                                page = state.currentPage,
                                totalPages = state.totalPages,
                                enabled = !state.isPerformingBulkAction,
                                onLoadPage = viewModel::goToPage
                            )
                        }
                    }
                }
            }
            state.failedPage?.let { failed ->
                item {
                    ErrorStateCard(
                        title = if (failed == state.currentPage) "Couldn't refresh your inbox" else "Couldn't load page $failed",
                        message = state.failedPageMessage ?: "Something went wrong.",
                        modifier = Modifier.padding(top = 12.dp, bottom = 12.dp),
                        primaryActionLabel = "Try Again",
                        onPrimaryAction = { viewModel.load(failed, bypassCache = true) }
                    )
                }
            }

        }

        if (state.isSelecting) {
            InboxBulkActionBar(
                enabled = state.selectedItems.isNotEmpty() && !state.isPerformingBulkAction,
                onEndSelection = viewModel::endSelection,
                onBulkMarkRead = {
                    viewModel.startBulkAction(AO3InboxBulkAction.MarkRead)
                },
                onBulkMarkUnread = {
                    viewModel.startBulkAction(AO3InboxBulkAction.MarkUnread)
                },
                onBulkDelete = {
                    if (state.selectedItems.isNotEmpty()) {
                        pendingDelete = PendingInboxDelete(state.selectedItems, viewModel.viewerScope())
                    }
                },
                modifier = Modifier.align(Alignment.BottomCenter)
            )
        }
    }
    }
}

/** One swipe button of an Inbox row (iOS `AccountInboxCommentListRow.swipeActions`). */
internal enum class InboxSwipeKind { Reply, Read, Unread, Delete }

internal data class InboxSwipes(val leading: List<InboxSwipeKind>, val trailing: List<InboxSwipeKind>)

/**
 * iOS `AccountInboxCommentListRow`: leading Reply; trailing Read or Unread beside the row, and
 * Delete at the outer edge. Neither side runs on a full swipe, and Delete still asks first. None
 * while selecting, and Read/Unread and Delete not while a write is running or when the page's
 * AO3 form cannot send them for this row.
 */
internal fun inboxSwipeActions(
    item: AO3InboxItem,
    isSelecting: Boolean,
    isPerformingAction: Boolean,
    canToggleReadState: Boolean,
    canDelete: Boolean
): InboxSwipes {
    if (isSelecting) return InboxSwipes(emptyList(), emptyList())
    val leading = if (item.canReply && !item.isUnavailable) listOf(InboxSwipeKind.Reply) else emptyList()
    val trailing = buildList {
        if (canToggleReadState && !isPerformingAction) {
            add(if (item.isUnread) InboxSwipeKind.Read else InboxSwipeKind.Unread)
        }
        if (canDelete && !isPerformingAction) add(InboxSwipeKind.Delete)
    }
    return InboxSwipes(leading, trailing)
}

/** iOS `readSwipeTitle(isUnread:)`: the short labels of the narrow swipe buttons. */
internal val InboxSwipeKind.title: String
    get() = when (this) {
        InboxSwipeKind.Reply -> "Reply"
        InboxSwipeKind.Read -> "Read"
        InboxSwipeKind.Unread -> "Unread"
        InboxSwipeKind.Delete -> "Delete"
    }

private fun InboxSwipeKind.toSwipeAction(
    tint: androidx.compose.ui.graphics.Color,
    destructive: androidx.compose.ui.graphics.Color,
    onReply: () -> Unit,
    onToggleRead: () -> Unit,
    onDelete: () -> Unit
): SwipeAction = when (this) {
    InboxSwipeKind.Reply -> SwipeAction(title, Icons.AutoMirrored.Filled.Reply, tint, onReply)
    InboxSwipeKind.Read -> SwipeAction(title, Icons.Outlined.MarkEmailRead, tint, onToggleRead)
    InboxSwipeKind.Unread -> SwipeAction(title, Icons.Outlined.MarkEmailUnread, tint, onToggleRead)
    InboxSwipeKind.Delete -> SwipeAction(title, Icons.Outlined.Delete, destructive, onDelete)
}

/** The comments are one panel: only its first row has top corners and only its last, bottom ones. */
private fun inboxSegmentShape(isFirst: Boolean, isLast: Boolean) = RoundedCornerShape(
    topStart = if (isFirst) SubjectMetrics.panelRadius else 0.dp,
    topEnd = if (isFirst) SubjectMetrics.panelRadius else 0.dp,
    bottomEnd = if (isLast) SubjectMetrics.panelRadius else 0.dp,
    bottomStart = if (isLast) SubjectMetrics.panelRadius else 0.dp
)

/**
 * iOS `AccountInboxItemRow`'s "Chapter Comments" (menu) and "Open Chapter Comments" (TalkBack):
 * offered whenever the subject names a chapter. iOS's `openInboxItem(_, focus: .chapter)` opens
 * the chapter's comments when the Inbox named the work, else the comment's page on AO3.
 */
internal fun inboxChapterCommentsAction(
    item: AO3InboxItem,
    onOpenChapterComments: (workId: Long, commentId: Long, chapterPosition: Int) -> Unit,
    onOpenWeb: (String) -> Unit
): (() -> Unit)? {
    val position = item.chapterPosition ?: return null
    val workId = item.workId
    return if (workId != null) {
        { onOpenChapterComments(workId, item.id, position) }
    } else {
        { onOpenWeb(commentThreadUrl(item.id)) }
    }
}

/** iOS `AccountInboxSeeAllRow`: "See All Comments", then "N unread" when there are any. */
@Composable
internal fun AccountInboxSeeAllRow(unreadCount: Int?, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier = Modifier
            .padding(top = 12.dp)
            .fillMaxWidth()
            .subjectPanel()
            .combinedClickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 44.dp)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text("See All Comments", color = tokens.primaryInk, fontSize = 16.sp, modifier = Modifier.weight(1f))
        if (unreadCount != null && unreadCount > 0) {
            Text(
                "${NumberFormat.getIntegerInstance().format(unreadCount)} unread",
                color = tokens.secondaryInk,
                fontSize = 14.sp
            )
            Spacer(Modifier.width(6.dp))
        }
        Icon(Icons.Outlined.ChevronRight, contentDescription = null, tint = tokens.tertiaryInk,
            modifier = Modifier.size(16.dp))
    }
}

private data class PendingInboxDelete(
    val items: List<AO3InboxItem>,
    val openedIn: io.github.cidy02.kudos.network.ao3.AO3PageCache.Scope
)

private enum class InboxQuickFilter(
    val title: String,
    val values: Map<String, String>
) {
    All(
        "All",
        mapOf("filters[read]" to "all", "filters[replied_to]" to "all")
    ),
    Unread(
        "Unread",
        mapOf("filters[read]" to "false", "filters[replied_to]" to "all")
    ),
    AwaitingReply(
        "Awaiting reply",
        mapOf("filters[read]" to "all", "filters[replied_to]" to "false")
    ),
    Replied(
        "Replied",
        mapOf("filters[read]" to "all", "filters[replied_to]" to "true")
    );

    companion object {
        fun available(form: AO3InboxFilterForm?): List<InboxQuickFilter> {
            if (form == null) return emptyList()
            return entries.filter { pill ->
                pill.values.all { (name, value) ->
                    form.fields.firstOrNull { it.name == name }
                        ?.options
                        ?.any { it.value == value } == true
                }
            }
        }

        fun selected(values: Map<String, String>): InboxQuickFilter? =
            entries.firstOrNull { pill ->
                pill.values.all { (name, value) -> values[name] == value }
            }
    }
}

@Composable
internal fun InboxToolbar(
    state: AccountInboxUiState,
    palette: SubjectPalette,
    onBeginSelection: () -> Unit,
    onToggleSelectAll: () -> Unit,
    onShowFilters: () -> Unit,
    onApplyQuickFilter: (Map<String, String>) -> Unit,
    onOpenInboxSettings: () -> Unit = {}
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 6.dp)
            // Its buttons' height even before they appear: an empty row let the header ride up
            // under the shell's back button while the first page loaded.
            .heightIn(min = 48.dp),
        horizontalArrangement = Arrangement.End,
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (state.isSelecting) {
            TextButton(
                onClick = onToggleSelectAll,
                enabled = !state.isPerformingBulkAction && state.selectableItemIds.isNotEmpty()
            ) {
                Text(if (state.allCurrentPageSelected) "Deselect All" else "Select All")
            }
            Spacer(Modifier.weight(1f))
            Text(
                text = "${state.selectedItems.size} selected",
                color = LocalKudosTokens.current.secondaryInk,
                fontSize = 13.sp
            )
        } else {
            if (state.canFilter) {
                InboxFilterMenu(state, onShowFilters, onApplyQuickFilter)
            }
            // Board 40: the "…" is always there. Select is in it when the page can be selected;
            // "Inbox Settings on AO3" always is (iOS `AccountInboxScreen.toolbarContent`).
            Spacer(Modifier.width(4.dp))
            InboxMoreMenu(
                canSelect = state.canSelectItems,
                selectEnabled = !state.isPerformingBulkAction,
                palette = palette,
                onBeginSelection = onBeginSelection,
                onOpenInboxSettings = onOpenInboxSettings
            )
        }
    }
}

@Composable
private fun InboxMoreMenu(
    canSelect: Boolean,
    selectEnabled: Boolean,
    palette: SubjectPalette,
    onBeginSelection: () -> Unit,
    onOpenInboxSettings: () -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        ToolbarCircleButton(
            onClick = { expanded = true },
            accessibilityName = "More",
            palette = palette
        ) {
            Icon(Icons.Outlined.MoreVert, contentDescription = null)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            if (canSelect) DropdownMenuItem(
                text = { Text("Select") },
                leadingIcon = { Icon(Icons.Outlined.Checklist, contentDescription = null) },
                enabled = selectEnabled,
                onClick = {
                    expanded = false
                    onBeginSelection()
                }
            )
            DropdownMenuItem(
                text = { Text("Inbox Settings on AO3") },
                leadingIcon = { Icon(Icons.Outlined.Settings, contentDescription = null) },
                onClick = {
                    expanded = false
                    onOpenInboxSettings()
                }
            )
        }
    }
}

@Composable
private fun InboxFilterMenu(
    state: AccountInboxUiState,
    onShowFilters: () -> Unit,
    onApplyQuickFilter: (Map<String, String>) -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    val current = state.currentFilterValues
    val selected = InboxQuickFilter.selected(current)
    val active = state.filterForm?.fields.orEmpty().any { field ->
        val default = inboxFilterDefault(field.name)
        default != null && current[field.name]?.let { it != default } == true
    }
    val label = when {
        selected != null && selected != InboxQuickFilter.All -> "Filter, on: ${selected.title}"
        active -> "Filter, active"
        else -> "Filter"
    }
    Box {
        FilterButton(
            filtersActive = active,
            onClick = { if (!state.isPerformingBulkAction) expanded = true },
            accessibilityName = label
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            InboxQuickFilter.available(state.filterForm).forEach { filter ->
                DropdownMenuItem(
                    text = { Text(filter.title) },
                    enabled = state.phase != AccountInboxUiState.Phase.Loading && !state.isPerformingBulkAction,
                    trailingIcon = if (selected == filter) {
                        { Icon(Icons.Outlined.Check, contentDescription = null) }
                    } else null,
                    modifier = Modifier.semantics { this.selected = selected == filter },
                    onClick = {
                        expanded = false
                        onApplyQuickFilter(filter.values)
                    }
                )
            }
            DropdownMenuItem(
                text = { Text("More Filters…") },
                onClick = {
                    expanded = false
                    onShowFilters()
                }
            )
        }
    }
}

@Composable
private fun InboxBulkActionBar(
    enabled: Boolean,
    onEndSelection: () -> Unit,
    onBulkMarkRead: () -> Unit,
    onBulkMarkUnread: () -> Unit,
    onBulkDelete: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    Surface(
        color = tokens.theme.cardBackdrop,
        shadowElevation = 8.dp,
        modifier = modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            TextButton(onClick = onBulkDelete, enabled = enabled,
                colors = ButtonDefaults.textButtonColors(contentColor = tokens.destructive)) {
                Icon(Icons.Outlined.Delete, contentDescription = null)
                Spacer(Modifier.width(6.dp))
                Text("Delete")
            }
            Spacer(Modifier.weight(1f))
            Surface(
                color = tokens.glassFill(),
                shape = CircleShape
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onBulkMarkRead, enabled = enabled) {
                        Icon(Icons.Outlined.MarkEmailRead, contentDescription = "Mark Read")
                    }
                    Box(
                        Modifier
                            .width(0.5.dp)
                            .height(22.dp)
                            .background(tokens.separator)
                    )
                    IconButton(onClick = onBulkMarkUnread, enabled = enabled) {
                        Icon(Icons.Outlined.MarkEmailUnread, contentDescription = "Mark Unread")
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            IconButton(onClick = onEndSelection) {
                Icon(Icons.Outlined.Check, contentDescription = "Done")
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AccountInboxFilterSheet(
    fields: List<AO3InboxFilterField>,
    selectedValues: Map<String, String>,
    palette: SubjectPalette,
    canApply: Boolean,
    onApply: (Map<String, String>) -> Unit,
    onDismiss: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val initialValues = remember { selectedValues }
    var draft by remember { mutableStateOf(initialValues) }
    val accessibility = isAccessibilityFontScale()
    val (segmented, listed) = fields.partition { !accessibility && it.options.size in 2..3 }
    val defaults = remember(fields) {
        fields.mapNotNull { field ->
            val preferred = inboxFilterDefault(field.name)
            field.options.firstOrNull { it.value == preferred }?.value
                ?.let { field.name to it }
                ?: field.options.firstOrNull()?.let { field.name to it.value }
        }.toMap()
    }
    val canReset = defaults.any { (name, value) -> draft[name] != value }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.background
    ) {
        Column(Modifier.fillMaxWidth().subjectScreenWash(palette)) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Outlined.Close, contentDescription = "Cancel")
                }
                Text(
                    text = "Filter Inbox",
                    color = tokens.primaryInk,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f)
                )
                TextButton(
                    enabled = canApply,
                    onClick = {
                        if (draft.isNotEmpty() && draft != initialValues) onApply(draft)
                        onDismiss()
                    }
                ) { Text("Apply", fontWeight = FontWeight.SemiBold) }
            }

            LazyColumn(
                contentPadding = PaddingValues(
                    start = SubjectMetrics.accountGutter,
                    top = 16.dp,
                    end = SubjectMetrics.accountGutter,
                    bottom = 32.dp
                ),
                verticalArrangement = Arrangement.spacedBy(20.dp)
            ) {
                if (segmented.isNotEmpty()) item {
                    Column(Modifier.fillMaxWidth().subjectPanel()) {
                        segmented.forEachIndexed { index, field ->
                            if (index > 0) SubjectRowSeparator()
                            val label = inboxFilterFieldLabel(field)
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(12.dp),
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(label, color = tokens.primaryInk, modifier = Modifier.weight(1f))
                                SubjectSegmentedControl(
                                    options = field.options,
                                    selected = field.options.firstOrNull {
                                        it.value == (draft[field.name] ?: field.selectedValue)
                                    } ?: field.options.first(),
                                    onSelect = { draft = draft + (field.name to it.value) },
                                    title = { inboxFilterOptionLabel(field.name, it) },
                                    modifier = Modifier.weight(3f),
                                    contentDescription = label
                                )
                            }
                        }
                    }
                }
                itemsIndexed(listed, key = { _, field -> field.name }) { _, field ->
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        SubjectFieldLabel(inboxFilterFieldLabel(field))
                        Column(Modifier.fillMaxWidth().subjectPanel()) {
                            field.options.forEachIndexed { index, option ->
                                if (index > 0) SubjectRowSeparator()
                                val isSelected = (draft[field.name] ?: field.selectedValue) == option.value
                                SubjectFormRow(
                                    label = inboxFilterOptionLabel(field.name, option),
                                    onClick = { draft = draft + (field.name to option.value) },
                                    modifier = Modifier.semantics { selected = isSelected }
                                ) {
                                    if (isSelected) Icon(
                                        Icons.Outlined.Check,
                                        contentDescription = null,
                                        tint = palette.controlInk,
                                        modifier = Modifier.size(18.dp)
                                    )
                                }
                            }
                        }
                    }
                }
                item {
                    TextButton(
                        enabled = canReset,
                        onClick = { draft = defaults },
                        modifier = Modifier.fillMaxWidth().subjectPanel()
                    ) { Text("Reset Filters") }
                }
            }
        }
    }
}

private fun inboxFilterDefault(field: String): String? = when (field) {
    "filters[read]", "filters[replied_to]" -> "all"
    "filters[date]" -> "desc"
    else -> null
}

private fun inboxFilterFieldLabel(field: AO3InboxFilterField): String = when (field.name) {
    "filters[read]" -> "Read"
    "filters[replied_to]" -> "Replied"
    "filters[date]" -> "Sort"
    else -> field.title
}

private fun inboxFilterOptionLabel(field: String, option: AO3InboxFilterOption): String =
    when (field to option.value) {
        "filters[read]" to "all", "filters[replied_to]" to "all" -> "All"
        "filters[read]" to "false" -> "Unread"
        "filters[read]" to "true" -> "Read"
        "filters[replied_to]" to "false" -> "Unreplied"
        "filters[replied_to]" to "true" -> "Replied"
        "filters[date]" to "desc" -> "Newest"
        "filters[date]" to "asc" -> "Oldest"
        else -> option.label
    }

@Composable
internal fun InboxItemCard(
    item: AO3InboxItem,
    workAuthors: List<AO3CommentWorkAuthor>,
    currentUsername: String?,
    isSelecting: Boolean,
    isSelected: Boolean,
    isSelectable: Boolean,
    isFirst: Boolean,
    isLast: Boolean,
    isPerformingAction: Boolean,
    canMarkRead: Boolean,
    canMarkUnread: Boolean,
    canDelete: Boolean,
    onOpen: () -> Unit,
    onOpenChapter: (() -> Unit)? = null,
    onReply: () -> Unit = {},
    onToggleSelection: () -> Unit,
    onMarkRead: () -> Unit,
    onMarkUnread: () -> Unit,
    onDelete: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val role = item.participantRole(
        workAuthors = workAuthors.map { it.displayName },
        workAuthorUsernames = workAuthors.mapNotNull { it.username },
        currentUsername = currentUsername
    )
    val shape = inboxSegmentShape(isFirst, isLast)
    var menuOpen by remember(item.id) { mutableStateOf(false) }
    val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
    val clickModifier = when {
        // Selected or not is said, not only drawn.
        isSelecting -> Modifier.selectable(
            selected = isSelected,
            enabled = isSelectable && !isPerformingAction,
            onClick = onToggleSelection
        )
        !item.isUnavailable -> Modifier.combinedClickable(
            role = Role.Button,
            onClickLabel = if (item.workId == null) "Open Comment" else "Open Thread",
            onClick = onOpen,
            onLongClickLabel = "Show comment actions",
            onLongClick = { if (!isPerformingAction) menuOpen = true }
        ).semantics {
            // iOS `accessibilityActions`: what the swipes and the long-press menu hold, named for
            // a screen reader, so neither gesture is needed.
            customActions = buildList {
                if (onOpenChapter != null) add(CustomAccessibilityAction("Open Chapter Comments") { onOpenChapter(); true })
                if (item.canReply) add(CustomAccessibilityAction("Reply") { onReply(); true })
                add(CustomAccessibilityAction("Copy Link") {
                    clipboard.setText(androidx.compose.ui.text.AnnotatedString(commentThreadUrl(item.id))); true
                })
                if (!isPerformingAction) {
                    if (item.isUnread && canMarkRead) add(CustomAccessibilityAction("Mark Read") { onMarkRead(); true })
                    if (!item.isUnread && canMarkUnread) add(CustomAccessibilityAction("Mark Unread") { onMarkUnread(); true })
                    if (canDelete) add(CustomAccessibilityAction("Delete From Inbox") { onDelete(); true })
                }
            }
        }
        else -> Modifier
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .background(tokens.glassFill(0.09), shape)
            .then(clickModifier)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.Top
        ) {
            if (isSelecting) {
                WorkSelectionBubble(
                    isSelected = isSelected,
                    modifier = Modifier.padding(top = 6.dp)
                )
            }

            if (item.isUnavailable) {
                Box(
                    modifier = Modifier.size(40.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        Icons.Outlined.VisibilityOff,
                        contentDescription = null,
                        tint = tokens.secondaryInk
                    )
                }
                Text(
                    text = "A comment here is unavailable",
                    color = tokens.secondaryInk,
                    fontSize = 14.sp,
                    modifier = Modifier
                        .weight(1f)
                        .align(Alignment.CenterVertically)
                )
            } else {
                Box(
                    Modifier.padding(top = 6.dp).size(10.dp).clip(CircleShape)
                        .then(if (item.isUnread) Modifier
                            .background(LocalSubjectPalette.current.accent)
                            .semantics { contentDescription = "Unread" } else Modifier)
                )
                // Keep loading custom icons already carried by AO3's Inbox response.
                if (!item.isGuest && item.avatarUrl != null) {
                    CommentAvatar(item.avatarUrl, isGuest = false, name = item.commenterName)
                }
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    InboxByline(item = item, role = role)
                    if (item.subjectTitle.isNotEmpty()) InboxSubjectLine(item)
                    if (item.excerpt.isNotEmpty()) {
                        Text(
                            text = item.excerpt,
                            color = tokens.secondaryInk,
                            fontSize = 14.sp,
                            lineHeight = 19.sp,
                            maxLines = if (accessibility) Int.MAX_VALUE else 2,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                if (!isSelecting && !isPerformingAction) {
                    InboxItemMenu(
                        item = item,
                        expanded = menuOpen,
                        onDismiss = { menuOpen = false },
                        canMarkRead = canMarkRead,
                        canMarkUnread = canMarkUnread,
                        canDelete = canDelete,
                        onOpen = onOpen,
                        onReply = onReply,
                        onOpenChapter = onOpenChapter,
                        onMarkRead = onMarkRead,
                        onMarkUnread = onMarkUnread,
                        onDelete = onDelete
                    )
                }
            }
        }

        if (!isLast) {
            Box(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(0.5.dp)
                    .background(tokens.glassStroke(0.09))
            )
        }
    }
}

@Composable
private fun InboxByline(
    item: AO3InboxItem,
    role: AO3CommentParticipantRole
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val timestamp = remember(item.postedAgo) { inboxTimeLabel(item.postedAgo) }
    val who: @Composable () -> Unit = {
        Text(
            text = item.commenterName,
            color = tokens.primaryInk,
            fontSize = 16.sp,
            lineHeight = 21.sp,
            fontWeight = if (item.isUnread) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = if (accessibility) Int.MAX_VALUE else 1,
            overflow = TextOverflow.Ellipsis
        )
    }
    val whenPosted: @Composable () -> Unit = {
        if (item.isReplied) Icon(
            Icons.AutoMirrored.Filled.Reply,
            contentDescription = "Replied",
            tint = tokens.secondaryInk,
            modifier = Modifier.size(14.dp)
        )
        if (timestamp.isNotEmpty()) {
            Text(
                text = timestamp,
                color = tokens.secondaryInk,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                maxLines = if (accessibility) Int.MAX_VALUE else 1,
                modifier = if (timestamp != item.postedAgo) {
                    Modifier.semantics { contentDescription = item.postedAgo }
                } else Modifier
            )
        }
    }
    if (accessibility) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            who()
            CommentParticipantBadge(role = role)
            Row(verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) { whenPosted() }
        }
    } else {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.weight(1f),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Box(Modifier.weight(1f, fill = false)) { who() }
                CommentParticipantBadge(role = role)
            }
            // AO3 can serve text outside the supported date formats. Keep it from taking the byline.
            Row(
                modifier = Modifier.widthIn(max = 120.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) { whenPosted() }
        }
    }
}

@Composable
private fun InboxSubjectLine(item: AO3InboxItem) {
    val tokens = LocalKudosTokens.current
    val subject = item.chapterIndicatorTitle?.let { "${item.workTitle} · $it" } ?: item.subjectTitle
    Text(
        text = "on $subject",
        color = tokens.primaryInk.copy(alpha = 0.8f),
        fontSize = 14.sp,
        lineHeight = 19.sp,
        maxLines = if (isAccessibilityFontScale()) Int.MAX_VALUE else 1,
        overflow = TextOverflow.Ellipsis
    )
}

private val inboxRelativeTime = Regex("""(\d+|a|an) (minute|hour|day|week|month|year)s? ago""", RegexOption.IGNORE_CASE)

internal fun inboxTimeLabel(raw: String, now: ZonedDateTime = ZonedDateTime.now()): String {
    val text = raw.trim()
    val date = AO3CommentTimestamp.parse(text)?.toInstant()?.atZone(now.zone)
        ?: inboxRelativeTime.matchEntire(text)?.let { match ->
            val number = match.groupValues[1]
            val amount = if (number.equals("a", true) || number.equals("an", true)) 1L
                else number.toLongOrNull() ?: return text
            val unit = ChronoUnit.valueOf(match.groupValues[2].uppercase(Locale.ROOT) + "S")
            runCatching { now.minus(amount, unit) }.getOrNull()
        }
        ?: return text
    val days = ChronoUnit.DAYS.between(date.toLocalDate(), now.toLocalDate())
    val format = when {
        days < 1 -> "jm"
        days == 1L -> return "Yesterday"
        days < 7 -> "EEE"
        date.year == now.year -> "MMMd"
        else -> "yMMMd"
    }
    val locale = Locale.getDefault()
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(locale, format)
    return date.format(DateTimeFormatter.ofPattern(pattern, locale))
}

@Composable
private fun InboxItemMenu(
    item: AO3InboxItem,
    expanded: Boolean,
    onDismiss: () -> Unit,
    canMarkRead: Boolean,
    canMarkUnread: Boolean,
    canDelete: Boolean,
    onOpen: () -> Unit,
    onReply: () -> Unit,
    onOpenChapter: (() -> Unit)?,
    onMarkRead: () -> Unit,
    onMarkUnread: () -> Unit,
    onDelete: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        if (item.canReply) DropdownMenuItem(
            text = { Text("Reply") },
            onClick = {
                onDismiss()
                onReply()
            }
        )
        DropdownMenuItem(
            text = { Text(if (item.workId != null) "Open Thread" else "Open Comment") },
            onClick = {
                onDismiss()
                onOpen()
            }
        )
        if (onOpenChapter != null) DropdownMenuItem(
            text = { Text("Chapter Comments") },
            onClick = {
                onDismiss()
                onOpenChapter()
            }
        )
        DropdownMenuItem(
            text = { Text("Copy Link") },
            onClick = {
                onDismiss()
                clipboard.setText(androidx.compose.ui.text.AnnotatedString(commentThreadUrl(item.id)))
            }
        )
        if (item.isUnread && canMarkRead) DropdownMenuItem(
            text = { Text("Mark Read") },
            onClick = {
                onDismiss()
                onMarkRead()
            }
        )
        if (!item.isUnread && canMarkUnread) DropdownMenuItem(
            text = { Text("Mark Unread") },
            onClick = {
                onDismiss()
                onMarkUnread()
            }
        )
        if (canDelete) DropdownMenuItem(
            text = { Text("Delete From Inbox", color = tokens.destructive) },
            onClick = {
                onDismiss()
                onDelete()
            }
        )
    }
}

@Composable
private fun InboxPaginationControls(
    page: Int,
    totalPages: Int,
    enabled: Boolean,
    onLoadPage: (Int) -> Unit
) {
    // The shared pager, with its page picker and exact page field, as iOS's Inbox uses the
    // shared `SearchPaginationBar` (A63 F21); Previous and Next alone were all the Inbox had.
    io.github.cidy02.kudos.ui.components.KudosPaginationBar(
        currentPage = page,
        totalPages = totalPages,
        onPageChange = onLoadPage,
        enabled = enabled
    )
}

private fun inboxTally(state: AccountInboxUiState): String? {
    val total = state.totalComments ?: return null
    return InboxTally.headerLine(
        total = total,
        unread = state.unreadCount,
        awaitingOnPage = InboxTally.awaitingReplyCount(state.items),
        totalPages = state.totalPages
    )
}

/** iOS `AO3InboxTally` (Models/AO3InboxModels.swift): the Inbox's "N comments · N unread" line. */
internal object InboxTally {
    /** A comment AO3 offers a Reply for and has not marked replied. Unread does not matter. */
    fun awaitingReplyCount(items: List<AO3InboxItem>): Int = items.count { it.canReply && !it.isReplied }

    /**
     * "1,204 comments · 12 unread · 3 awaiting your reply". The first two are AO3's whole-inbox
     * heading totals; awaiting reply counts the loaded page, and a paged Inbox says so.
     */
    fun headerLine(
        total: Int,
        unread: Int?,
        awaitingOnPage: Int,
        totalPages: Int,
        locale: Locale = Locale.getDefault()
    ): String {
        val formatter = NumberFormat.getIntegerInstance(locale)
        var line = if (total == 1) "1 comment" else "${formatter.format(total)} comments"
        if (unread != null && unread > 0) line += " · ${formatter.format(unread)} unread"
        if (awaitingOnPage > 0) {
            line += " · ${formatter.format(awaitingOnPage)} awaiting your reply"
            if (totalPages > 1) line += " on this page"
        }
        return line
    }

    /** Board 40's summary: the header line and which filter is showing; All adds nothing. */
    fun summaryLine(
        total: Int,
        unread: Int?,
        awaitingOnPage: Int,
        totalPages: Int,
        showingTitle: String?,
        locale: Locale = Locale.getDefault()
    ): String {
        var line = headerLine(total, unread, awaitingOnPage, totalPages, locale)
        if (showingTitle != null && showingTitle != "All") line += " · showing $showingTitle"
        return line
    }
}

@Composable
private fun InboxTallyLine(tally: String, values: Map<String, String>, palette: SubjectPalette) {
    val active = InboxQuickFilter.selected(values)?.takeUnless { it == InboxQuickFilter.All }
    Text(
        text = buildAnnotatedString {
            append(tally)
            if (active != null) {
                append(" · showing ")
                withStyle(SpanStyle(color = palette.controlInk)) { append(active.title) }
            }
        },
        color = LocalKudosTokens.current.secondaryInk,
        fontSize = 14.sp,
        modifier = Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 4.dp)
    )
}

/** A comment's own page on AO3, which is its thread (iOS `AO3Client.commentThreadURL`). */
internal fun commentThreadUrl(commentId: Long): String = "https://archiveofourown.org/comments/$commentId"
