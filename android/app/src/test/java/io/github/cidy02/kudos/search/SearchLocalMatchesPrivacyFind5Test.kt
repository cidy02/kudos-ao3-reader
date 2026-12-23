package io.github.cidy02.kudos.search

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3SearchFilters
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * FIND-5: Search's on-device list in Blur. A covered work matches by no field (title, summary,
 * tags) and names no library fandom, so typing cannot spell a covered title out letter by letter.
 * iOS `ConcealedWorkSweepTests` `.localSearch` and `localFandomChipsUseOnlyUncoveredWorks`
 * (T-624, T-634); the rule is `SearchView.canExposeLocalMatch` / `worksExposingMetadata`.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SearchLocalMatchesPrivacyFind5Test {
    private val covered = SavedWork(
        id = "covered-1",
        title = "Lighthouse Keeper",
        author = "Invented Author",
        summary = "A secret harbour",
        rating = "Explicit",
        isSaved = true,
        workFandoms = listOf("Covered Fandom"),
        workFreeforms = listOf("Quaytag")
    )
    private val open = SavedWork(
        id = "open-1",
        title = "Lantern Hours",
        author = "Other Author",
        rating = "General Audiences",
        isSaved = true,
        workFandoms = listOf("Open Fandom")
    )
    private val blur = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
    private val hide = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
    private val off = PrivacySettings(hideMatureContent = false)

    // Main is set for the whole test and reset only after runTest has cancelled its collectors:
    // the view model's sharing resumes on Main when its last collector leaves, so a reset inside
    // runTest's body made that resume throw into the next test class.
    private val main = StandardTestDispatcher()

    @Before fun installMain() = Dispatchers.setMain(main)

    @After fun restoreMain() = Dispatchers.resetMain()

    private val offline = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
            AO3Result.Failure(AO3Error.Forbidden)
    }

    private class Harness(
        val model: SearchViewModel,
        val privacy: MutableStateFlow<PrivacySettings>,
        val reveal: MutableStateFlow<PrivacyRevealState>
    )

    private fun TestScope.harness(works: List<SavedWork>, start: PrivacySettings): Harness {
        val privacy = MutableStateFlow(start)
        val reveal = MutableStateFlow(PrivacyRevealState())
        val model = SearchViewModel(
            AO3SearchRepository(offline),
            concealedWorks = combine(privacy, reveal) { settings, revealed ->
                { work: SavedWork -> LibraryPrivacy.isConcealed(work, settings, revealed) }
            },
            savedWorksSource = MutableStateFlow(works)
        )
        backgroundScope.launch { model.localMatches.collect { } }
        return Harness(model, privacy, reveal)
    }

    private fun TestScope.type(harness: Harness, query: String): SearchLocalMatches {
        harness.model.updateFilters(AO3SearchFilters(query = query))
        advanceUntilIdle()
        return harness.model.localMatches.value
    }

    @Test fun blurMatchesACoveredWorkByNoFieldWhileTyping() = runTest(main) {
        val h = harness(listOf(covered, open), blur)
        // The probe: every prefix of the covered title, then its summary and its tag.
        for (end in 1.."Lighthouse".length) {
            val prefix = "Lighthouse".take(end)
            val matches = type(h, prefix)
            assertTrue("\"$prefix\" matched a covered work", matches.works.none { it.id == covered.id })
        }
        assertTrue(type(h, "harbour").works.isEmpty())
        assertTrue(type(h, "quaytag").works.isEmpty())
        assertTrue(type(h, "invented").works.isEmpty())
        // Its fandom is not offered as one of the Library's own.
        assertTrue(type(h, "covered").libraryFandoms.isEmpty())

        // The uncovered work still matches by its own fields.
        assertEquals(listOf(open.id), type(h, "lan").works.map { it.id })
        assertEquals(listOf("Open Fandom"), type(h, "open").libraryFandoms)
    }

    @Test fun revealRestoresTheMatchAndRelockOrHideDropsItAgain() = runTest(main) {
        val h = harness(listOf(covered, open), blur)
        assertTrue(type(h, "lighthouse").works.isEmpty())

        h.reveal.value = PrivacyRevealState(revealedIds = setOf(covered.id))
        assertEquals(listOf(covered.id), type(h, "lighthouse").works.map { it.id })
        assertEquals(listOf("Covered Fandom"), type(h, "covered").libraryFandoms)

        // Relock: the next pass drops it without a new keystroke.
        h.reveal.value = PrivacyRevealState()
        advanceUntilIdle()
        assertTrue(h.model.localMatches.value.libraryFandoms.isEmpty())
        assertTrue(type(h, "lighthouse").works.isEmpty())

        h.privacy.value = hide
        assertTrue(type(h, "harbour").works.isEmpty())

        h.privacy.value = off
        assertEquals(listOf(covered.id), type(h, "harbour").works.map { it.id })
    }

    /** iOS `SearchView.localWorks` / `localChips`: the snapshot is rechecked against the gate now. */
    @Test fun aSnapshotTakenWhileRevealedIsRecheckedAfterRelock() {
        val revealed = PrivacyRevealState(revealedIds = setOf(covered.id))
        val snapshot = computeSearchLocalMatches(
            query = "o",
            works = LibraryPrivacy.worksExposingMetadata(listOf(covered, open), blur, revealed),
            tags = emptyList(),
            collections = emptyList(),
            catalogFandoms = emptyList()
        )
        assertEquals(setOf(covered.id, open.id), snapshot.works.map { it.id }.toSet())
        assertEquals(setOf("Covered Fandom", "Open Fandom"), snapshot.libraryFandoms.toSet())

        val relocked = PrivacyRevealState()
        val now = snapshot.exposableNow(listOf(covered, open)) { LibraryPrivacy.isConcealed(it, blur, relocked) }
        assertEquals(listOf(open.id), now.works.map { it.id })
        assertEquals(listOf("Open Fandom"), now.libraryFandoms)

        // A fandom an uncovered work also carries stays.
        val sharing = open.copy(workFandoms = listOf("Covered Fandom", "Open Fandom"))
        val shared = snapshot.exposableNow(listOf(covered, sharing)) { LibraryPrivacy.isConcealed(it, blur, relocked) }
        assertEquals(setOf("Covered Fandom", "Open Fandom"), shared.libraryFandoms.toSet())

        // Nothing covered: the same snapshot comes back.
        assertSame(snapshot, snapshot.exposableNow(listOf(covered, open)) { LibraryPrivacy.isConcealed(it, blur, revealed) })
    }

    /** iOS `PrivacyGate.worksExposingMetadata` / `isConcealed`. */
    @Test fun theMetadataRuleCoversBothModesUntilRevealed() {
        val notRated = covered.copy(id = "nr", rating = "Not Rated")
        val teen = open.copy(id = "teen", rating = "Teen And Up Audiences")
        val all = listOf(covered, notRated, teen, open)
        assertEquals(listOf("teen", open.id), LibraryPrivacy.worksExposingMetadata(all, blur, PrivacyRevealState()).map { it.id })
        assertEquals(listOf("teen", open.id), LibraryPrivacy.worksExposingMetadata(all, hide, PrivacyRevealState()).map { it.id })
        assertEquals(all, LibraryPrivacy.worksExposingMetadata(all, off, PrivacyRevealState()))
        assertEquals(
            listOf(covered.id, "teen", open.id),
            LibraryPrivacy.worksExposingMetadata(all, blur, PrivacyRevealState(revealedIds = setOf(covered.id))).map { it.id }
        )
        assertEquals(all, LibraryPrivacy.worksExposingMetadata(all, blur, PrivacyRevealState(revealAll = true)))
    }
}
