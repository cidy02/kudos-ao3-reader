package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.library.LibraryMetadataWorks
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.network.ao3.browse.AO3Fandom
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIND-5: Browse in Blur. A covered work names no fandom in Jump Back In, marks no fandom
 * favourite or familiar, adds to no download count and shows no badge on an AO3 listing until
 * it is revealed; a relock drops it again. iOS `BrowseAndWorkDetailRulesTests`
 * `browseBlurExcludesCoveredWorkFromJumpBackInFavouritesAndCounts` and
 * `browseHideModeKeepsGeneralAndExcludesCoveredWorks` (T-630).
 */
class BrowsePrivacyBlurFind5Test {
    private val blur = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
    private val hide = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
    private val off = PrivacySettings(hideMatureContent = false)

    private fun browseWork(id: String, fandom: String, rating: String, ao3Id: Int?, readAt: Long) = SavedWork(
        id = id,
        title = "$fandom Read",
        author = "Invented Author",
        sourceUrl = ao3Id?.let { "https://archiveofourown.org/works/$it" }.orEmpty(),
        ao3WorkID = ao3Id,
        rating = rating,
        isSaved = true,
        isFavorite = true,
        hasEpub = true,
        lastReadDate = Instant.ofEpochSecond(readAt),
        workFandoms = listOf(fandom)
    )

    private val explicit = browseWork("explicit", "Explicit Fandom", "Explicit", 1001, 9_000)
    private val notRated = browseWork("not-rated", "Not Rated Fandom", "Not Rated", 1003, 7_000)
    private val general = browseWork("general", "General Fandom", "General Audiences", 1004, 6_000)
    private val localUnrated = browseWork("local", "Local Unrated Fandom", "", null, 5_000)
    private val all = listOf(explicit, notRated, general, localUnrated)

    private fun picks(privacy: PrivacySettings, reveal: PrivacyRevealState): List<String> =
        JumpBackIn.fandoms(
            works = LibraryPrivacy.worksExposingMetadata(all, privacy, reveal).map { it.toBrowseSnapshot() },
            categoryFor = { "TV Shows" },
            workCountFor = { 100 },
            limit = 10
        ).map { it.fandom }

    private fun index(privacy: PrivacySettings, reveal: PrivacyRevealState) =
        FandomLibraryIndex.from(LibraryPrivacy.worksExposingMetadata(all, privacy, reveal))

    @Test fun blurExcludesCoveredWorksFromJumpBackInFavouritesAndCounts() {
        val locked = PrivacyRevealState()
        assertEquals(listOf("General Fandom", "Local Unrated Fandom"), picks(blur, locked))
        val coveredIndex = index(blur, locked)
        for (shown in listOf("General Fandom", "Local Unrated Fandom")) {
            assertTrue(coveredIndex.isFavourited(shown))
            assertEquals(1, coveredIndex.downloadCount(shown))
        }
        for (hidden in listOf("Explicit Fandom", "Not Rated Fandom")) {
            assertFalse(coveredIndex.isFavourited(hidden))
            assertEquals(0, coveredIndex.downloadCount(hidden))
        }

        // Revealing the Explicit work restores it; Not Rated stays covered.
        val revealed = PrivacyRevealState(revealedIds = setOf(explicit.id))
        assertEquals(listOf("Explicit Fandom", "General Fandom", "Local Unrated Fandom"), picks(blur, revealed))
        assertTrue(index(blur, revealed).isFavourited("Explicit Fandom"))
        assertEquals(1, index(blur, revealed).downloadCount("Explicit Fandom"))
        assertFalse(index(blur, revealed).isFavourited("Not Rated Fandom"))

        // Relock drops it again; General stays.
        assertEquals(listOf("General Fandom", "Local Unrated Fandom"), picks(blur, PrivacyRevealState()))
        assertFalse(index(blur, PrivacyRevealState()).isFavourited("Explicit Fandom"))

        // Privacy off: every work contributes.
        assertEquals(all.size, picks(off, locked).size)
        assertTrue(index(off, locked).isFavourited("Not Rated Fandom"))
    }

    @Test fun hideModeKeepsGeneralAndExcludesCoveredWorks() {
        assertEquals(listOf("General Fandom", "Local Unrated Fandom"), picks(hide, PrivacyRevealState()))
        val hidden = index(hide, PrivacyRevealState())
        assertFalse(hidden.isFavourited("Explicit Fandom"))
        assertEquals(0, hidden.downloadCount("Explicit Fandom"))
        assertTrue(hidden.isFavourited("General Fandom"))
    }

    /** The category card's downloaded count and familiar chips (iOS `computeStats` over `library`). */
    @Test fun categoryStatsCountOnlyUncoveredWorks() {
        val input = CategoryStatsInput(
            id = "TV Shows",
            fandoms = listOf(AO3Fandom("Explicit Fandom", 10), AO3Fandom("General Fandom", 20)),
            hasFullList = true
        )
        fun stats(reveal: PrivacyRevealState) = CategoryStatsCalculator.computeStats(
            listOf(input),
            LibraryPrivacy.worksExposingMetadata(all, blur, reveal).map { it.toBrowseSnapshot() }
        ).getValue("TV Shows")
        val locked = stats(PrivacyRevealState())
        assertEquals(1, locked.savedCount)
        assertEquals(listOf("General Fandom"), locked.recentFandoms)
        val revealed = stats(PrivacyRevealState(revealAll = true))
        assertEquals(2, revealed.savedCount)
        assertEquals(listOf("Explicit Fandom", "General Fandom"), revealed.recentFandoms)
    }

    /** iOS `MediaBrowserView.visibleStats`: a pass made before a relock is not drawn after it. */
    @Test fun aPassMadeFromANowCoveredWorkWithholdsItsLibraryFigures() {
        val revealedState = PrivacyRevealState(revealAll = true)
        val revealedWorks = LibraryPrivacy.worksExposingMetadata(all, blur, revealedState)
        val derived = BrowseDerived(
            stats = mapOf(
                "TV Shows" to CategoryStats(fandomCount = 2, workCount = 30, savedCount = 2,
                    recentFandoms = listOf("Explicit Fandom", "General Fandom"))
            ),
            jumpBackIn = listOf(JumpBackIn.Pick("Explicit Fandom", "TV Shows", 10)),
            fromWorkIds = revealedWorks.map { it.id }.toSet()
        )
        val stillRevealed = LibraryMetadataWorks(revealedWorks, blur, revealedState)
        assertSame(derived, derived.drawable(stillRevealed))

        val relocked = LibraryMetadataWorks(
            LibraryPrivacy.worksExposingMetadata(all, blur, PrivacyRevealState()), blur, PrivacyRevealState())
        val drawn = derived.drawable(relocked)
        assertTrue(drawn.jumpBackIn.isEmpty())
        val card = drawn.stats.getValue("TV Shows")
        assertEquals(0, card.savedCount)
        assertTrue(card.recentFandoms.isEmpty())
        // AO3's own figures stay.
        assertEquals(2, card.fandomCount)
        assertEquals(30, card.workCount)

        // A newer library (a work added) does not withhold a pass made from works still shown.
        val grown = LibraryMetadataWorks(revealedWorks + general.copy(id = "added"), blur, revealedState)
        assertSame(derived, derived.drawable(grown))
    }

    /** iOS `FandomListView.displayedFamilies`: library-backed filters recheck the live index. */
    @Test fun favouritedOnlyFamiliesAreRecheckedAgainstTheLiveIndex() {
        val families = FandomFamily.grouped(listOf(AO3Fandom("Explicit Fandom", 10), AO3Fandom("General Fandom", 20)))
        val options = FandomListFilterOptions(favouritedOnly = true)
        val whileRevealed = FandomFamilyFilters.apply(families, options, index(blur, PrivacyRevealState(revealAll = true)))
        assertEquals(2, whileRevealed.size)
        val relocked = FandomFamilyFilters.apply(whileRevealed, options, index(blur, PrivacyRevealState()))
        assertEquals(listOf("General Fandom"), relocked.flatMap { it.members }.map { it.originalName })
        val downloads = FandomFamilyFilters.apply(
            whileRevealed, FandomListFilterOptions(downloadsOnly = true), index(blur, PrivacyRevealState()))
        assertEquals(listOf("General Fandom"), downloads.flatMap { it.members }.map { it.originalName })
    }

    private fun summary(id: Long, rating: String) = AO3WorkSummary(
        id = id,
        title = "Listing $id",
        authors = listOf("Invented Author"),
        fandoms = listOf("General Fandom"),
        rating = rating,
        warnings = emptyList(),
        categories = emptyList(),
        isComplete = false
    )

    /** The badge on an AO3 listing you already have names nothing for a covered work. */
    @Test fun localIndicatorsShowNothingForACoveredWorkOrABlurredListing() {
        val savedByUrl = BrowseLocalIndicators.index(LibraryPrivacy.worksExposingMetadata(all, off, PrivacyRevealState()))
        val locked = PrivacyRevealState()

        // A covered local copy: nothing, in Blur and in Hide.
        assertEquals(BrowseLocalIndicator.NONE, BrowseLocalIndicators.forWork(summary(1001, "Explicit"), savedByUrl, blur, locked))
        assertEquals(BrowseLocalIndicator.NONE, BrowseLocalIndicators.forWork(summary(1001, "Explicit"), savedByUrl, hide, locked))
        // Revealed: its state shows.
        val revealed = BrowseLocalIndicators.forWork(
            summary(1001, "Explicit"), savedByUrl, blur, PrivacyRevealState(revealedIds = setOf(explicit.id)))
        assertTrue(revealed.isFavorite)
        assertTrue(revealed.isDownloaded)

        // An uncovered local copy whose listing AO3 now rates adult: the card is blurred, so no badge.
        assertEquals(BrowseLocalIndicator.NONE, BrowseLocalIndicators.forWork(summary(1004, "Mature"), savedByUrl, blur, locked))
        // The same listing with a safe rating: the badge shows.
        val general = BrowseLocalIndicators.forWork(summary(1004, "General Audiences"), savedByUrl, blur, locked)
        assertTrue(general.isFavorite)
        assertTrue(general.isDownloaded)
        // Privacy off: everything shows.
        assertTrue(BrowseLocalIndicators.forWork(summary(1001, "Explicit"), savedByUrl, off, locked).any)
    }
}
