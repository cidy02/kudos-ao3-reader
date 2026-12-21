package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WRITE-8 review P2-3: iOS `WorkPrivacyTarget.ownManuscript(ao3ID:rating:in:)` and `PrivacyGate.isConcealed(CanonicalWork)`
 * as Work Files uses them (`StudioWorkFilesView.workPrivacyBoundary`). Mirrors the owner decision in
 * `MatureContent.swift`: no known rating, no cover; a known rating decides as everywhere else.
 */
class StudioWorkFilesPrivacyTests {
    private val hide = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
    private val obscure = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
    private val off = PrivacySettings(hideMatureContent = false)
    private val none = PrivacyRevealState()

    private fun copy(id: String, ao3: Int, rating: String, deleted: Boolean = false) = SavedWork(
        id = id, title = "Harbour Lights", author = "saltwindow",
        sourceUrl = "https://archiveofourown.org/works/$ao3", rating = rating, isDeleted = deleted,
    )

    private fun concealed(ao3: Long?, rating: String?, library: List<SavedWork> = emptyList(),
                          privacy: PrivacySettings = hide, reveal: PrivacyRevealState = none) =
        StudioWorkFilesPrivacy.isConcealed(StudioWorkFilesPrivacy.target(ao3, rating, library), privacy, reveal)

    @Test
    fun aManuscriptWithNoKnownRatingIsNotCovered() {
        assertNull(StudioWorkFilesPrivacy.target(null, "Explicit", emptyList()))
        assertFalse(concealed(null, "Explicit"))
        assertNull(StudioWorkFilesPrivacy.target(42, null, emptyList()))
        assertFalse(concealed(42, "  "))
        assertFalse(concealed(42, "", listOf(copy("lib-1", 42, ""))))
    }

    @Test
    fun aKnownAdultRatingCoversInEitherModeUntilRevealed() {
        assertTrue(concealed(42, "Explicit"))
        assertTrue(concealed(42, "Mature", privacy = obscure))
        assertTrue(concealed(42, "Not Rated"))
        assertFalse(concealed(42, "Explicit", privacy = off))
        assertFalse(concealed(42, "General Audiences"))
        assertFalse(concealed(42, "Teen And Up Audiences"))
        assertFalse(concealed(42, "Explicit", reveal = PrivacyRevealState(revealedIds = setOf("42"))))
        assertFalse(concealed(42, "Explicit", reveal = PrivacyRevealState(revealAll = true)))
        assertTrue(concealed(42, "Explicit", reveal = PrivacyRevealState(revealedIds = setOf("43"))))
    }

    @Test
    fun aLibraryCopySpeaksWhenTheListingHasNoRating() {
        val mature = copy("lib-1", 42, "Mature")
        assertTrue(concealed(42, null, listOf(mature)))
        assertFalse(concealed(42, null, listOf(mature), reveal = PrivacyRevealState(revealedIds = setOf("lib-1"))))
        // A copy in Recently Deleted does not speak for the work.
        assertFalse(concealed(42, null, listOf(copy("lib-2", 42, "Mature", deleted = true))))
        // Another work's copy does not either.
        assertFalse(concealed(42, null, listOf(copy("lib-3", 77, "Explicit"))))
    }

    @Test
    fun eachSideYieldsToAKnownRatingOnTheOther() {
        // A blank copy defers to a safe listing; a safe copy does not hide an adult listing.
        assertFalse(concealed(42, "General Audiences", listOf(copy("lib-1", 42, ""))))
        assertTrue(concealed(42, "Explicit", listOf(copy("lib-1", 42, "General Audiences"))))
        // An adult copy covers a safe listing (iOS checks both when both are rated).
        assertTrue(concealed(42, "General Audiences", listOf(copy("lib-1", 42, "Explicit"))))
    }

    @Test
    fun revealCoversTheCopyAndTheAO3IDTogether() {
        val target = StudioWorkFilesPrivacy.target(42, "Explicit", listOf(copy("lib-1", 42, "Explicit")))!!
        assertEquals(setOf("lib-1", "42"), StudioWorkFilesPrivacy.revealIDs(target))
        assertFalse(StudioWorkFilesPrivacy.isConcealed(target, hide, PrivacyRevealState(revealedIds = setOf("lib-1", "42"))))
        val bare = StudioWorkFilesPrivacy.target(42, "Explicit", emptyList())!!
        assertEquals(setOf("42"), StudioWorkFilesPrivacy.revealIDs(bare))
    }
}
