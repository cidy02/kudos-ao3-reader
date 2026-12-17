package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.works.ExternalFileImport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Ports of iOS `KudosTests/T604StatesAndReaderSettingsTests.swift` (States-Empty: Library
 * first-launch empty state) and the menu-entry rule in `InsightsHiddenScopeTests.swift`.
 */
class LibraryEmptyStateTest {

    // iOS emptyLibraryStateShowsOnlyWhenEverythingIsEmpty
    @Test
    fun emptyLibraryStateShowsOnlyWhenEverythingIsEmpty() {
        assertTrue(LibraryEmptyState.shows(false, 0, 0, 0))
        assertFalse(LibraryEmptyState.shows(true, 0, 0, 0))
        assertFalse(LibraryEmptyState.shows(false, 1, 0, 0))
        assertFalse(LibraryEmptyState.shows(false, 0, 1, 0))
        assertFalse(LibraryEmptyState.shows(false, 0, 0, 1))
    }

    // iOS hiddenWorksLeaveTheSameEmptyLibraryAndMoreDestinations
    @Test
    fun hiddenWorksLeaveTheSameEmptyLibraryAndMoreDestinations() {
        val explicit = SavedWork(title = "Hidden work", author = "Author", rating = "Explicit")
        val deleted = SavedWork(title = "Hidden deleted work", author = "Author", rating = "Mature", isDeleted = true)

        fun showsEmpty(live: List<SavedWork>, deleted: List<SavedWork>, mode: MatureContentMode): Boolean {
            val privacy = PrivacySettings(hideMatureContent = true, matureContentMode = mode)
            val visible = { work: SavedWork ->
                LibraryPrivacy.visibility(work, privacy) != LibraryPrivacyVisibility.Hidden
            }
            return LibraryEmptyState.shows(
                hasVisibleWorks = live.any { !it.isQueueOnlyWork && visible(it) },
                collectionCount = 0,
                userQueueCount = 0,
                recentlyDeletedCount = LibraryEmptyState.visibleRecentlyDeletedCount(deleted, 0, 0, visible)
            )
        }

        val empty = showsEmpty(emptyList(), emptyList(), MatureContentMode.Hide)
        val hidden = showsEmpty(listOf(explicit), listOf(deleted), MatureContentMode.Hide)
        assertTrue(empty)
        assertEquals(empty, hidden)
        assertEquals(
            LibraryEmptyState.moreMenuDestinations(showsEmptyState = empty),
            LibraryEmptyState.moreMenuDestinations(showsEmptyState = hidden)
        )
        assertFalse(showsEmpty(listOf(explicit), emptyList(), MatureContentMode.Obscure))
        assertFalse(showsEmpty(emptyList(), listOf(deleted), MatureContentMode.Obscure))

        val generalLive = explicit.copy(rating = "General Audiences")
        val generalDeleted = deleted.copy(rating = "General Audiences")
        assertFalse(showsEmpty(listOf(generalLive), emptyList(), MatureContentMode.Hide))
        assertFalse(showsEmpty(emptyList(), listOf(generalDeleted), MatureContentMode.Hide))
    }

    // iOS emptyLibraryMoreMenuKeepsQueuesAndAO3DestinationsOnlyWhileEmpty
    @Test
    fun emptyLibraryMoreMenuKeepsQueuesAndAO3DestinationsOnlyWhileEmpty() {
        val whenEmpty = LibraryEmptyState.moreMenuDestinations(showsEmptyState = true)
        assertTrue(LibraryEmptyState.MenuDestination.Queues in whenEmpty)
        for (list in listOf(
            AccountListType.MarkedForLater,
            AccountListType.Bookmarks,
            AccountListType.Subscriptions,
            AccountListType.History
        )) {
            assertTrue(LibraryEmptyState.MenuDestination.OnAO3(list) in whenEmpty)
        }
        assertTrue(LibraryEmptyState.moreMenuDestinations(showsEmptyState = false).isEmpty())
    }

    // iOS LibraryAO3Route titles, in `allCases` order.
    @Test
    fun onAO3RoutesUseIOSTitlesAndOrder() {
        assertEquals(
            listOf("Marked for Later", "Bookmarks", "Subscriptions", "AO3 History"),
            LibraryEmptyState.ao3Routes.map { it.second }
        )
    }

    // iOS InsightsHiddenScopeTests: showsReadingInsightsMenuEntry(liveWorkCount:sessionCount:)
    @Test
    fun readingInsightsMenuEntryNeedsAWorkOrASitting() {
        assertTrue(LibraryEmptyState.showsReadingInsightsMenuEntry(liveWorkCount = 1, sessionCount = 0))
        assertTrue(LibraryEmptyState.showsReadingInsightsMenuEntry(liveWorkCount = 0, sessionCount = 1))
        assertFalse(LibraryEmptyState.showsReadingInsightsMenuEntry(liveWorkCount = 0, sessionCount = 0))
    }

    // iOS Library toolbar: `(hideMature && matureMode == .hide) || showsReadingInsightsMenuEntry`.
    @Test
    fun readingInsightsStaysInTheMenuInHideModeEvenWhenEmpty() {
        assertTrue(LibraryEmptyState.showsReadingInsights(hideModeOn = true, liveWorkCount = 0, sessionCount = 0))
        assertFalse(LibraryEmptyState.showsReadingInsights(hideModeOn = false, liveWorkCount = 0, sessionCount = 0))
    }

    // iOS `workFileImporter` progress copy.
    @Test
    fun importProgressCopyMatchesIOS() {
        assertEquals("Checking download dates…", ExternalFileImport.CHECKING_DOWNLOAD_DATES)
        assertEquals("Checking 2 of 5…", ExternalFileImport.checkingProgress(1, 5))
        assertEquals("Importing 1 of 3…", ExternalFileImport.importingProgress(0, 3))
    }
}
