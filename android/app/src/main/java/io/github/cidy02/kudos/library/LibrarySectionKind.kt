package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.network.ao3.AO3URLResolver
import java.net.URI

enum class LibrarySectionKind(
    val id: String,
    val title: String,
    val emptyMessage: String
) {
    ReadingNow(
        "readingNow",
        "Reading Now",
        "You aren't reading anything yet. Open a work from your Library or find one in Browse."
    ),
    SavedForLater(
        "savedForLater",
        "Want to Read",
        "You haven't added any works to Want to Read. Add a work to Want to Read to see it here."
    ),
    Finished("finished", "Finished", "Works you mark as finished will appear here."),
    Collections(
        "collections",
        "Collections",
        "You have no collections yet. Create one from your Library to group works together."
    ),
    Downloaded(
        "downloaded",
        "Downloaded",
        "Download a work to read it without an internet connection."
    ),
    History(
        "history",
        "Reading History",
        "Works you open appear here with your reading time, reread count, and any new chapters."
    ),
    Favorites(
        "favorites",
        "Favorites",
        "To add a favorite, swipe a work in your Library or tap the star on its page."
    ),
    AllWorks("allWorks", "All Works", "Works you save appear here."),
    Imported("imported", "Imported", "Works you import, or bring in from another site, appear here.");

    /** Labels for legacy section groups. */
    val groupTitle: String
        get() = if (this == ReadingNow) "In progress" else title

    val defaultsToLedgerRows: Boolean
        get() = this == History || this == Favorites

    internal val isCatalogue: Boolean
        get() = this == AllWorks || this == Imported

    internal val usesListGrid: Boolean
        get() = this != History && this != Favorites && this != Collections

    internal val orderDescription: String
        get() = when (this) {
            ReadingNow, Finished, History -> "most recently read first"
            SavedForLater -> "most recently read or added first"
            Collections -> ""
            else -> "newest first"
        }

    fun items(state: LibraryUiState): List<LibraryDisplayItem> = when (this) {
        ReadingNow -> state.continueReading
        SavedForLater -> state.savedForLater
        Finished -> state.finished
        Collections -> emptyList()
        Downloaded -> state.downloaded
        History -> state.readingHistory
        Favorites -> state.favorites
        AllWorks, Imported -> catalogueItems(state.collectionMembers)
    }

    /** iOS `items`: section membership after privacy, before the filter panel. */
    fun unfilteredItems(state: LibraryUiState): List<LibraryDisplayItem> = when (this) {
        ReadingNow -> LibraryQuery.continueReading(state.collectionMembers)
        SavedForLater -> LibraryQuery.savedForLater(state.collectionMembers)
        Finished -> LibraryQuery.finished(state.collectionMembers)
        Downloaded -> LibraryQuery.downloaded(state.collectionMembers)
        History -> LibraryQuery.readingHistory(state.collectionMembers)
        Favorites -> state.collectionMembers.filter { it.item.work.isFavorite }
        Collections -> emptyList()
        AllWorks, Imported -> catalogueItems(state.collectionMembers)
    }

    private fun catalogueItems(visible: List<LibraryDisplayItem>): List<LibraryDisplayItem> =
        LibraryQuery.sortDisplayItems(
            visible.filter { display ->
                val work = display.item.work
                !work.isDeleted && !work.isQueueOnlyWork &&
                    (this != Imported || !isLibraryAo3Source(work.sourceUrl))
            },
            LibrarySort.RecentlyAdded
        )

    companion object {
        fun fromId(id: String?): LibrarySectionKind? = entries.firstOrNull { it.id == id }
    }
}

// iOS WorkOrigin includes AO3's short host and treats mirrors and other sites as imports.
private fun isLibraryAo3Source(sourceUrl: String): Boolean {
    val url = sourceUrl.trim()
    if (AO3URLResolver.isTrustedAo3Host(url)) return true
    val host = runCatching { URI(url).host?.lowercase() }.getOrNull() ?: return false
    return host == "ao3.org" || host.endsWith(".ao3.org")
}
