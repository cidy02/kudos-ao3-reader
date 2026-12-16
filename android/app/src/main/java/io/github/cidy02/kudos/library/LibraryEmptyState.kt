package io.github.cidy02.kudos.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.LibraryBooks
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.NotificationsNone
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosType

/**
 * iOS `LibraryView`'s first-launch empty state and the toolbar rules that go with it
 * (`showsEmptyLibraryState`, `emptyLibraryMoreMenuDestinations`,
 * `HomeReadingStats.showsReadingInsightsMenuEntry`).
 */
object LibraryEmptyState {
    /**
     * Whether Library shows its first-launch empty state instead of the shelves dashboard.
     * A visible library work, collection, user-created queue, or visible item in Recently
     * Deleted keeps the dashboard, so those shelves and recovery rows stay reachable.
     */
    fun shows(
        hasVisibleWorks: Boolean,
        collectionCount: Int,
        userQueueCount: Int,
        recentlyDeletedCount: Int
    ): Boolean = !hasVisibleWorks && collectionCount == 0 && userQueueCount == 0 && recentlyDeletedCount == 0

    /**
     * iOS `visibleRecentlyDeletedCount`: deleted works that pass privacy, plus every deleted
     * collection and queue. A work Hide mode conceals does not keep the dashboard, so the
     * empty state reveals nothing about hidden works.
     */
    fun visibleRecentlyDeletedCount(
        works: List<SavedWork>,
        collectionCount: Int,
        queueCount: Int,
        visible: (SavedWork) -> Boolean
    ): Int = works.count(visible) + collectionCount + queueCount

    /** A destination kept in Library's ••• while the empty state replaces the dashboard. */
    sealed interface MenuDestination {
        data object Queues : MenuDestination
        data class OnAO3(val list: AccountListType) : MenuDestination
    }

    /** iOS `LibraryAO3Route.allCases`, in order, with their titles. */
    val ao3Routes: List<Pair<AccountListType, String>> = listOf(
        AccountListType.MarkedForLater to "Marked for Later",
        AccountListType.Bookmarks to "Bookmarks",
        AccountListType.Subscriptions to "Subscriptions",
        AccountListType.History to "AO3 History"
    )

    fun ao3Icon(list: AccountListType): ImageVector = when (list) {
        AccountListType.MarkedForLater -> Icons.Outlined.Schedule
        AccountListType.Bookmarks -> Icons.Outlined.BookmarkBorder
        AccountListType.Subscriptions -> Icons.Outlined.NotificationsNone
        else -> Icons.Outlined.History
    }

    /**
     * Destinations kept in Library's ••• while the empty state replaces the dashboard, so
     * Queues and the On AO3 lists stay reachable.
     */
    fun moreMenuDestinations(showsEmptyState: Boolean): List<MenuDestination> {
        if (!showsEmptyState) return emptyList()
        return listOf<MenuDestination>(MenuDestination.Queues) + ao3Routes.map { MenuDestination.OnAO3(it.first) }
    }

    /**
     * iOS `HomeReadingStats.showsReadingInsightsMenuEntry`: whenever there is any live work
     * (saved, queue-only, or mature-only) or any recorded sitting, independent of the privacy
     * gate, so showing mature works neither hides the entry nor leaks what the Library holds.
     */
    fun showsReadingInsightsMenuEntry(liveWorkCount: Int, sessionCount: Int): Boolean =
        liveWorkCount > 0 || sessionCount > 0

    /**
     * iOS Library toolbar: Insights stays reachable in Hide mode, including for an empty
     * Library, so its presence reveals nothing about hidden works or their reading log.
     */
    fun showsReadingInsights(hideModeOn: Boolean, liveWorkCount: Int, sessionCount: Int): Boolean =
        hideModeOn || showsReadingInsightsMenuEntry(liveWorkCount, sessionCount)
}

internal const val LibraryEmptyStateTag = "library-empty-state"

/**
 * iOS `LibraryView.emptyLibraryView` (a `ContentUnavailableView`): "Your library is empty",
 * Browse AO3 (the primary action) and Import Files, which shows the import's progress and
 * keeps the label "Import Files" for TalkBack while it runs.
 */
@Composable
internal fun LibraryEmptyLibraryView(
    importProgress: String?,
    canImport: Boolean,
    onBrowse: () -> Unit,
    onImportFiles: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    val importing = importProgress != null
    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 32.dp, vertical = 24.dp)
            .testTag(LibraryEmptyStateTag),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)
    ) {
        Icon(
            Icons.AutoMirrored.Outlined.LibraryBooks,
            contentDescription = null,
            tint = tokens.secondaryInk,
            modifier = Modifier.size(48.dp)
        )
        Text(
            "Your library is empty",
            style = KudosType.title2,
            fontWeight = FontWeight.Bold,
            color = tokens.primaryInk,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() }
        )
        Text(
            "Works you download from AO3 or import from Files appear here, ready to read offline.",
            style = KudosType.subheadline,
            color = tokens.secondaryInk,
            textAlign = TextAlign.Center
        )
        Column(
            Modifier.padding(top = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            KudosButton(text = "Browse AO3", onClick = onBrowse)
            val enabled = canImport && !importing
            Row(
                Modifier
                    .heightIn(min = 44.dp)
                    .clickable(enabled = enabled, role = Role.Button, onClick = onImportFiles)
                    .semantics(mergeDescendants = true) { contentDescription = "Import Files" }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (importing) {
                    CircularProgressIndicator(
                        color = tokens.accent,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(importProgress ?: "Importing…", style = KudosType.body, color = tokens.accentInk)
                } else {
                    Text(
                        "Import Files",
                        style = KudosType.body,
                        color = if (enabled) tokens.accentInk else tokens.tertiaryInk
                    )
                }
            }
        }
    }
}
