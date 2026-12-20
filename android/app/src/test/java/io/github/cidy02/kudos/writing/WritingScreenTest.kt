package io.github.cidy02.kudos.writing

import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import org.junit.Assert.assertEquals
import org.junit.Test

class WritingScreenTest {
    /** WRITE-7: the More menu in iOS's order, signed in and out; items with no Android screen are left out. */
    @Test
    fun moreMenuFollowsIOSOrder() {
        val actions = WritingShellActions()
        fun titles(signedIn: Boolean, a: WritingShellActions = actions) = writingMenuEntries(signedIn, a).map {
            when (it) {
                WritingMenuEntry.Divider -> "—"
                is WritingMenuEntry.Item -> it.title
            }
        }
        assertEquals(listOf("Writing Goal…", "Sign In to AO3", "—", "Settings"), titles(false))
        assertEquals(
            listOf("Writing Goal…", "New Work on AO3", "—", "Your Works", "AO3 Drafts", "Series",
                "Collections & Challenges", "AO3 Inbox", "—", "Settings"),
            titles(true)
        )
        val full = WritingShellActions(onImportFromURL = {}, onRequests = {}, onGifts = {}, onStatsByWork = {})
        assertEquals(
            listOf("Writing Goal…", "New Work on AO3", "Import from a URL", "—", "Requests", "Your Works", "AO3 Drafts",
                "Series", "Collections & Challenges", "Gifts", "Stats by Work", "AO3 Inbox", "—", "Settings"),
            titles(true, full)
        )
    }

    @Test
    fun hiddenMatureDraftUsesTheLibraryTitle() {
        val mature = draft(title = "Explicit Draft", rating = "Explicit")

        assertEquals(LibraryPrivacy.HIDDEN_WORK_TITLE, writingDraftTitle(mature, hideMature = true))
        assertEquals("Explicit Draft", writingDraftTitle(mature, hideMature = false))
        assertEquals("Quiet", writingDraftTitle(draft(title = "Quiet", rating = "General Audiences"), hideMature = true))
        assertEquals(LibraryPrivacy.HIDDEN_WORK_TITLE, writingDraftTitle(draft(title = "Unrated", rating = "Not Rated"), hideMature = true))
        assertEquals(LibraryPrivacy.HIDDEN_WORK_TITLE, writingDraftTitle(draft(title = "Pending", rating = ""), hideMature = true))
        assertEquals("Pending", writingDraftTitle(draft(title = "Pending", rating = ""), hideMature = false))
    }

    private fun draft(
        id: Long = 1,
        title: String = "Draft title",
        rating: String = "General Audiences"
    ) = AO3WorkSummary(
        id = id,
        title = title,
        authors = listOf("writer"),
        fandoms = emptyList(),
        rating = rating,
        warnings = emptyList(),
        categories = emptyList()
    )
}
