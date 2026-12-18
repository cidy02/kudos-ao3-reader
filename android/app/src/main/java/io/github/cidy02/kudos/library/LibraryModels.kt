package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.Tag
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity

data class LibraryWorkListItem(
    val work: SavedWork,
    val userTags: List<Tag> = emptyList(),
    val collections: List<WorkCollection> = emptyList(),
    val inSavedForLater: Boolean = false
)

data class LibrarySnapshot(
    val items: List<LibraryWorkListItem>,
    val userTags: List<Tag>,
    val collections: List<WorkCollection>,
    val privacy: PrivacySettings,
    val confirmBeforeDelete: Boolean = true,
    val showsZeroStats: Boolean = true
)

enum class LibraryPrivacyVisibility { Visible, Obscured, Hidden }

data class LibraryDisplayItem(
    val item: LibraryWorkListItem,
    val privacyVisibility: LibraryPrivacyVisibility = LibraryPrivacyVisibility.Visible
)

data class LibrarySection(
    val title: String,
    val items: List<LibraryDisplayItem>,
    val emptyMessage: String
)

/** Compact queue row for the Library dashboard shelf. */
data class LibraryQueuePreview(
    val id: String,
    val name: String,
    val workCount: Int,
    val hue: Double? = null,
    val colorHex: String? = null,
    val previewWorks: List<SavedWork> = emptyList(),
    val isSystemQueue: Boolean = false,
    val notes: String? = null,
    val tags: List<String> = emptyList()
)

data class LibraryUiState(
    val loading: Boolean = true,
    val error: String? = null,
    val searchQuery: String = "",
    val filters: LibraryFilterState = LibraryFilterState(),
    val sort: LibrarySort = LibrarySort.Natural,
    val totalSaved: Int = 0,
    val hiddenByPrivacyCount: Int = 0,
    val items: List<LibraryDisplayItem> = emptyList(),
    /** Collection previews: every active, not-hidden work, queue-only ones too (iOS CollectionCard). */
    val collectionMembers: List<LibraryDisplayItem> = emptyList(),
    val continueReading: List<LibraryDisplayItem> = emptyList(),
    val readingHistory: List<LibraryDisplayItem> = emptyList(),
    val historyGrouping: LibraryHistoryGrouping = LibraryHistoryGrouping.Default,
    val recentlyAdded: List<LibraryDisplayItem> = emptyList(),
    val favorites: List<LibraryDisplayItem> = emptyList(),
    /** Finishing-session count per work, for Favorites → Rereads. */
    val finishCounts: Map<String, Int> = emptyMap(),
    val readingSummaries: Map<String, WorkReadingSummary> = emptyMap(),
    val readingSessions: List<ReadingSessionEntity> = emptyList(),
    val favoritePreferences: FavoritePreferences = FavoritePreferences(),
    /** iOS Library dashboard shelves (Reading Now / Saved for Later / Finished / Downloaded). */
    val savedForLater: List<LibraryDisplayItem> = emptyList(),
    val finished: List<LibraryDisplayItem> = emptyList(),
    val downloaded: List<LibraryDisplayItem> = emptyList(),
    /** Top fandom labels for the quick-filter chip bar (most frequent first). */
    val topFandoms: List<String> = emptyList(),
    val userTags: List<Tag> = emptyList(),
    val collections: List<WorkCollection> = emptyList(),
    /** Local reading queues for the Library “Reading Queues” shelf. */
    val readingQueues: List<LibraryQueuePreview> = emptyList(),
    /** True while multi-select is active (Select toolbar). */
    val selectionMode: Boolean = false,
    /**
     * iOS `showingSelectionList`: in Select, the flat detailed list instead of the dashboard
     * (toolbar "Show Detailed List" / "Show Carousels"). Always false outside Select.
     */
    val selectionShowsList: Boolean = false,
    /** Selected work ids while [selectionMode] is true. */
    val selectedWorkIds: Set<String> = emptySet(),
    /** Session-only mature reveals (Tap to reveal). */
    val revealedWorkIds: Set<String> = emptySet(),
    val confirmBeforeDelete: Boolean = true,
    val showsZeroStats: Boolean = true,
    /**
     * Persisted "Hide mature content" setting — what actually drives Obscure/Hide for
     * every item above (`LibraryQuery.buildState` reads it from `snapshot.privacy`).
     * NOT what the toolbar reveal icon reflects; see [revealAllActive] for that.
     */
    val hideMatureContent: Boolean = true,
    /**
     * `PrivacyGate.revealAll` — session-only, what the toolbar eye icon actually
     * reflects and what tapping it flips. Deliberately separate from
     * [hideMatureContent]: the persisted setting still defaults back on at next
     * launch even while this is true for the rest of the current session (Apple
     * `MatureRevealToggle` / `gate.revealAll`).
     */
    val revealAllActive: Boolean = false,
    val matureWorkCount: Int = 0,
    val recentlyDeletedCount: Int = 0,
    /** iOS `showsEmptyLibrary`: the first-launch empty state replaces the dashboard. */
    val showsEmptyLibrary: Boolean = false,
    /** iOS Library ••• "Reading Insights" ([LibraryEmptyState.showsReadingInsights]). */
    val showsReadingInsightsEntry: Boolean = false
) {
    val hasSavedWorks: Boolean
        get() = totalSaved > 0

    /**
     * iOS `works.contains(where: passesPrivacy)`: any live work the privacy gate does not hide,
     * queue-only (Saved for Later) ones included. Gates the Filter button and the empty state.
     */
    val hasVisibleWorks: Boolean
        get() = collectionMembers.isNotEmpty()

    /** iOS counts a non-default sort as an active filter (LibraryFilters.hasActiveFilters). */
    val hasActiveQueryOrFilters: Boolean
        get() = searchQuery.isNotBlank() || filters.hasActiveFilters || sort != LibrarySort.Natural

    val selectedCount: Int
        get() = selectedWorkIds.size

    val hasSelection: Boolean
        get() = selectedWorkIds.isNotEmpty()

    /** Show privacy toolbar affordance when mature works exist. */
    val showPrivacyToggle: Boolean
        get() = matureWorkCount > 0
}
