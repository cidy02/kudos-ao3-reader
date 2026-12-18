package io.github.cidy02.kudos.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.ViewAgenda
import androidx.compose.material.icons.automirrored.filled.ViewList
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.Queue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.subject.ToolbarAddButton
import io.github.cidy02.kudos.ui.subject.FilterButton
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton

/**
 * Library's top-right chrome, drawn by MainScaffold on the large title's row so it matches iOS and Home.
 */
class LibraryShellChrome {
    var mounted by mutableStateOf(false)
    var hideTabBar by mutableStateOf(false)
    var selectionTitle by mutableStateOf<String?>(null)
    var allSelected by mutableStateOf(false)
    var showPrivacyToggle by mutableStateOf(false)
    var revealAll by mutableStateOf(false)
    /** iOS `showingSelectionList`: select mode shows the detailed list instead of the carousels. */
    var selectionShowsList by mutableStateOf(false)
    /** The top Reading Now work's hue (owner, 2026-10-03): Library's wash takes its colour. */
    var washHue by mutableStateOf<Double?>(null)
    /** iOS `showsSelect`: a visible, non-queue-only work exists. */
    var showsSelect by mutableStateOf(false)
    /** iOS `showsFilters`: a work passes privacy (queue-only included). */
    var showsFilters by mutableStateOf(false)
    /** iOS `showsStatistics` ([LibraryEmptyState.showsReadingInsights]). */
    var showsReadingInsights by mutableStateOf(false)
    /** iOS `emptyLibraryMoreMenuDestinations`: only while the empty state shows. */
    var emptyMenuDestinations by mutableStateOf<List<LibraryEmptyState.MenuDestination>>(emptyList())
    var filtersActive by mutableStateOf(false)
    var filterBadgeCount by mutableStateOf(0)
    val actions = LibraryShellActions()

    fun reset() {
        mounted = false
        hideTabBar = false
        selectionTitle = null
        allSelected = false
        showPrivacyToggle = false
        revealAll = false
        selectionShowsList = false
        showsSelect = false
        showsFilters = false
        showsReadingInsights = false
        emptyMenuDestinations = emptyList()
        filtersActive = false
        filterBadgeCount = 0
        washHue = null
        actions.onNewCollection = {}
        actions.onEditShelves = null
        actions.onShowFilters = {}
        actions.onClearFilters = {}
        actions.onSelectAll = {}
        actions.onEnterSelect = {}
        actions.onTogglePrivacy = {}
        actions.onToggleSelectionList = {}
        actions.onOpenReadingQueues = {}
        actions.onOpenReadingStatistics = {}
        actions.onOpenRecentlyDeleted = {}
        actions.onOpenAO3List = {}
    }
}

class LibraryShellActions {
    var onNewCollection: () -> Unit = {}
    var onEditShelves: (() -> Unit)? by mutableStateOf(null)
    var onShowFilters: () -> Unit = {}
    var onClearFilters: () -> Unit = {}
    var onSelectAll: () -> Unit = {}
    var onEnterSelect: () -> Unit = {}
    var onTogglePrivacy: () -> Unit = {}
    var onToggleSelectionList: () -> Unit = {}
    var onOpenReadingQueues: () -> Unit = {}
    var onOpenReadingStatistics: () -> Unit = {}
    var onOpenRecentlyDeleted: () -> Unit = {}
    var onOpenAO3List: (AccountListType) -> Unit = {}
}

@Composable
fun LibraryToolbarActions(chrome: LibraryShellChrome) {
    val tokens = LocalKudosTokens.current
    if (chrome.hideTabBar) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = if (chrome.allSelected) "Deselect All" else "Select All",
                color = tokens.accentInk,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier
                    .clickable(onClick = { chrome.actions.onSelectAll() })
                    .padding(horizontal = 8.dp, vertical = 8.dp)
            )
            if (chrome.showPrivacyToggle) {
                ToolbarCircleButton(
                    onClick = { chrome.actions.onTogglePrivacy() },
                    accessibilityName = if (chrome.revealAll) "Hide mature" else "Show mature"
                ) {
                    Icon(
                        imageVector = if (chrome.revealAll) Icons.Filled.Visibility else Icons.Filled.VisibilityOff,
                        contentDescription = null
                    )
                }
            }
            // iOS LibraryView toolbar: "Show Detailed List" / "Show Carousels" after the
            // mature toggle (rectangle.grid.1x2 / list.bullet.rectangle).
            ToolbarCircleButton(
                onClick = { chrome.actions.onToggleSelectionList() },
                accessibilityName = LibrarySelection.listToggleTitle(chrome.selectionShowsList)
            ) {
                Icon(
                    imageVector = if (chrome.selectionShowsList) Icons.Filled.ViewAgenda
                    else Icons.AutoMirrored.Filled.ViewList,
                    contentDescription = null
                )
            }
        }
    } else {
        Row(
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            ToolbarAddButton(
                onClick = { chrome.actions.onNewCollection() },
                accessibilityName = "New Collection"
            )
            if (chrome.showsFilters) {
                FilterButton(filtersActive = chrome.filtersActive, badgeCount = chrome.filterBadgeCount,
                    onClick = { chrome.actions.onShowFilters() }, onClearFilters = { chrome.actions.onClearFilters() })
            }

            var open by remember { mutableStateOf(false) }
            Box {
                ToolbarCircleButton(onClick = { open = true }, accessibilityName = "More") {
                    Icon(Icons.Filled.MoreVert, contentDescription = null)
                }
                DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                    chrome.actions.onEditShelves?.let { edit ->
                        DropdownMenuItem(
                            text = { Text("Edit Shelves") },
                            leadingIcon = { Icon(Icons.Filled.GridView, contentDescription = null) },
                            onClick = { open = false; edit() }
                        )
                    }
                    if (chrome.showPrivacyToggle) {
                        DropdownMenuItem(
                            text = { Text(if (chrome.revealAll) "Hide mature works" else "Show mature works") },
                            leadingIcon = {
                                Icon(
                                    if (chrome.revealAll) Icons.Filled.Visibility else Icons.Filled.VisibilityOff,
                                    contentDescription = null
                                )
                            },
                            onClick = {
                                open = false
                                chrome.actions.onTogglePrivacy()
                            }
                        )
                    }
                    if (chrome.showsSelect) {
                        DropdownMenuItem(
                            text = { Text("Select") },
                            leadingIcon = { Icon(Icons.Outlined.Checklist, contentDescription = null) },
                            onClick = {
                                open = false
                                chrome.actions.onEnterSelect()
                            }
                        )
                    }
                    // A page item, so after the shelf controls (iOS pass2-2).
                    if (chrome.showsReadingInsights) {
                        DropdownMenuItem(
                            text = { Text("Reading Insights") },
                            leadingIcon = { Icon(Icons.Outlined.BarChart, contentDescription = null) },
                            onClick = {
                                open = false
                                chrome.actions.onOpenReadingStatistics()
                            }
                        )
                    }
                    LibraryEmptyMenuItems(chrome.emptyMenuDestinations) { destination ->
                        open = false
                        when (destination) {
                            LibraryEmptyState.MenuDestination.Queues -> chrome.actions.onOpenReadingQueues()
                            is LibraryEmptyState.MenuDestination.OnAO3 -> chrome.actions.onOpenAO3List(destination.list)
                        }
                    }
                }
            }
        }
    }
}

/**
 * iOS `libraryMoreMenu`'s empty-Library sections: "Open Queues", then an "On AO3" section
 * with Marked for Later, Bookmarks, Subscriptions and AO3 History.
 */
@Composable
internal fun LibraryEmptyMenuItems(
    destinations: List<LibraryEmptyState.MenuDestination>,
    onOpen: (LibraryEmptyState.MenuDestination) -> Unit
) {
    if (destinations.isEmpty()) return
    val tokens = LocalKudosTokens.current
    if (LibraryEmptyState.MenuDestination.Queues in destinations) {
        HorizontalDivider()
        DropdownMenuItem(
            text = { Text("Open Queues") },
            leadingIcon = { Icon(Icons.Outlined.Queue, contentDescription = null) },
            onClick = { onOpen(LibraryEmptyState.MenuDestination.Queues) }
        )
    }
    val routes = destinations.filterIsInstance<LibraryEmptyState.MenuDestination.OnAO3>()
    if (routes.isNotEmpty()) {
        HorizontalDivider()
        Text(
            "On AO3",
            color = tokens.secondaryInk,
            style = KudosType.footnote,
            modifier = Modifier
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .semantics { heading() }
        )
        routes.forEach { route ->
            val title = LibraryEmptyState.ao3Routes.first { it.first == route.list }.second
            DropdownMenuItem(
                text = { Text(title) },
                leadingIcon = { Icon(LibraryEmptyState.ao3Icon(route.list), contentDescription = null) },
                onClick = { onOpen(route) }
            )
        }
    }
}
