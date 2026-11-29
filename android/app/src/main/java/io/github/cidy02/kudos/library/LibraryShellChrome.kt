package io.github.cidy02.kudos.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Queue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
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
    /** The top Reading Now work's hue (owner, 2026-10-03): Library's wash takes its colour. */
    var washHue by mutableStateOf<Double?>(null)
    var hasSavedWorks by mutableStateOf(false)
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
        hasSavedWorks = false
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
        actions.onOpenReadingQueues = {}
        actions.onOpenReadingStatistics = {}
        actions.onOpenRecentlyDeleted = {}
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
    var onOpenReadingQueues: () -> Unit = {}
    var onOpenReadingStatistics: () -> Unit = {}
    var onOpenRecentlyDeleted: () -> Unit = {}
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
            FilterButton(filtersActive = chrome.filtersActive, badgeCount = chrome.filterBadgeCount,
                onClick = { chrome.actions.onShowFilters() }, onClearFilters = { chrome.actions.onClearFilters() })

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
                    if (chrome.hasSavedWorks) {
                        DropdownMenuItem(
                            text = { Text("Select") },
                            leadingIcon = { Icon(Icons.Outlined.Checklist, contentDescription = null) },
                            onClick = {
                                open = false
                                chrome.actions.onEnterSelect()
                            }
                        )
                    }
                    DropdownMenuItem(
                        text = { Text("Reading Queues") },
                        leadingIcon = { Icon(Icons.Outlined.Queue, contentDescription = null) },
                        onClick = {
                            open = false
                            chrome.actions.onOpenReadingQueues()
                        }
                    )
                    if (chrome.hasSavedWorks) {
                        DropdownMenuItem(
                            text = { Text("Reading Insights") },
                            leadingIcon = { Icon(Icons.Outlined.BarChart, contentDescription = null) },
                            onClick = {
                                open = false
                                chrome.actions.onOpenReadingStatistics()
                            }
                        )
                    }
                    DropdownMenuItem(
                        text = { Text("Recently Deleted") },
                        leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null) },
                        onClick = {
                            open = false
                            chrome.actions.onOpenRecentlyDeleted()
                        }
                    )
                }
            }
        }
    }
}
