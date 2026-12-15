package io.github.cidy02.kudos.works

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3AutomatedFeature
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3UserAgent
import io.github.cidy02.kudos.network.ao3.FakeAO3Stack
import io.github.cidy02.kudos.network.ao3.search.AO3WorkUpdateSearchTest
import io.github.cidy02.kudos.network.ao3.search.MemoryKudosStringStore
import io.github.cidy02.kudos.network.ao3.search.WorkUpdateSearchSeenStore
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Mirrors iOS `WorkUpdateCheckerTests` (cap, pacing, tags) and `AO3WorkUpdateSearchTests` (Home batches). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WorkUpdateCheckerBatchTest {
    private lateinit var database: KudosDatabase
    private lateinit var repository: WorkRepository
    private val now = Instant.parse("2026-12-14T12:00:00Z")
    private val oldCheck = Instant.parse("2026-12-01T12:00:00Z")

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        repository = WorkRepository(database, WorkFileStore(Files.createTempDirectory("kudos-update-batch-tests")))
    }

    @After
    fun tearDown() {
        database.close()
    }

    private suspend fun wip(
        id: Long,
        chapters: String = "1/?",
        lastChecked: Instant? = null,
        lastRead: Instant? = null
    ): SavedWork = repository.upsert(
        SavedWork(
            id = "work-$id",
            title = "Work $id",
            author = "Author",
            chapters = chapters,
            knownChapterCount = chapters.substringBefore('/').trim().toIntOrNull(),
            sourceUrl = "https://archiveofourown.org/works/$id",
            lastUpdateCheck = lastChecked,
            lastReadDate = lastRead,
            isSaved = true
        )
    )

    private suspend fun stored(work: SavedWork): SavedWork = repository.getWork(work.id)!!

    /** A stack whose search answers come from [search] and whose work pages come from [workPage]. */
    private fun stack(
        search: () -> Pair<Int, String>,
        workPage: (Long) -> Pair<Int, String> = { 500 to "" }
    ) = FakeAO3Stack { url ->
        val parsed = url.toHttpUrl()
        if (parsed.encodedPath == "/works/search") search()
        else workPage(parsed.pathSegments.last().toLong())
    }

    private fun checker(fake: FakeAO3Stack, seen: WorkUpdateSearchSeenStore): WorkUpdateChecker {
        val metadata = AO3WorkMetadataRepository(fake.client())
        return WorkUpdateChecker(
            repository, metadata, clock = { now },
            searchBatch = { batch, page -> metadata.updateSearchPage(batch, page) },
            seenStore = seen
        )
    }

    private fun FakeAO3Stack.paths(): List<String> = urls.map { it.toHttpUrl().encodedPath }

    private fun FakeAO3Stack.searchQueries(): List<String> = urls.map { it.toHttpUrl() }
        .filter { it.encodedPath == "/works/search" }
        .map { it.queryParameter("work_search[query]").orEmpty() }

    // iOS WorkUpdateCheckerTests.capsPassAtFifteenMostRecentlyReadFirstAndLeavesSixteenthUnstamped
    @Test fun capsPassAtFifteenMostRecentlyReadFirstAndLeavesSixteenthUnstamped() = runTest {
        val base = Instant.parse("2025-06-15T00:00:00Z")
        val unread = wip(16, lastRead = null)
        val read = (1L..15L).map { wip(it, lastRead = base.plusSeconds(it * 60)) }
        val works = listOf(unread) + read
        val fetched = mutableListOf<Long>()
        val metadata = object : AO3WorkMetadataRepository() {
            override suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> {
                fetched += workId
                return AO3Result.Success(AO3WorkMetadata(chapters = "2/?"))
            }
        }

        WorkUpdateChecker(repository, metadata, clock = { now }).checkForUpdates(works)

        assertEquals(15, WorkUpdateChecker.MAX_PER_PASS)
        assertEquals((15L downTo 1L).toList(), fetched)
        for (work in read) assertTrue(stored(work).lastUpdateCheck != null)
        assertNull(stored(unread).lastUpdateCheck)

        // A second pass picks up the 16th without fetching the 15 again.
        fetched.clear()
        WorkUpdateChecker(repository, metadata, clock = { now }).checkForUpdates(works.map { stored(it) })
        assertEquals(listOf(16L), fetched)
        assertTrue(stored(unread).lastUpdateCheck != null)
    }

    // iOS WorkUpdateCheckerTests.productionFetchSendsUpdateChecksUserAgentAndPacesThreeSecondsApart
    @Test fun productionFetchSendsUpdateTagsAndPacesThreeSecondsApart() = runTest {
        val first = wip(201, lastRead = now.minusSeconds(60))
        val second = wip(202, lastRead = now.minusSeconds(120))
        // Every address answers with a work page, so the search fails validation and falls back.
        val fake = FakeAO3Stack { 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(1, "2/?") }

        checker(fake, WorkUpdateSearchSeenStore(MemoryKudosStringStore())).checkForUpdates(listOf(second, first))

        assertEquals(listOf("/works/search", "/works/201", "/works/202"), fake.paths())
        assertEquals(
            listOf(
                AO3UserAgent.value(AO3AutomatedFeature.UpdateSearch),
                AO3UserAgent.value(AO3AutomatedFeature.UpdateChecks),
                AO3UserAgent.value(AO3AutomatedFeature.UpdateChecks)
            ),
            fake.sent.map { it.second }
        )
        assertEquals(listOf(0L, 3_000L, 6_000L), fake.sent.map { it.first })
        assertTrue(stored(first).lastUpdateCheck != null)
        assertTrue(stored(second).lastUpdateCheck != null)
    }

    // iOS WorkUpdateCheckerTests.cancelledPassDuringThreeSecondPaceStopsWithoutStamping
    @Test fun cancelledPassDuringThreeSecondPaceStopsWithoutStamping() = runTest {
        val first = wip(401, lastRead = now.minusSeconds(60))
        val second = wip(402, lastRead = now.minusSeconds(120))
        // Leaving Home cancels the pass while it waits out the 3 s update-check gap.
        val fake = FakeAO3Stack(beforeWait = { millis -> if (millis >= 2_500) throw CancellationException("left Home") }) {
            200 to AO3WorkUpdateSearchTest.minimalWorkHtml(1, "2/?")
        }
        val checker = checker(fake, WorkUpdateSearchSeenStore(MemoryKudosStringStore()))

        launch { checker.checkForUpdates(listOf(first, second)) }.join()

        assertEquals(listOf("/works/search"), fake.paths())
        assertNull(stored(first).lastUpdateCheck)
        assertNull(stored(second).lastUpdateCheck)
    }

    // iOS AO3WorkUpdateSearchTests.homeUpdateCheckUsesOneSearchRequestForBatchAndUpdatesFromFixture
    @Test fun homeUpdateCheckUsesOneSearchRequestForBatchAndUpdatesFromFixture() = runTest {
        val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore())
        seen.record(listOf(1001L, 1002L, 1003L))
        val w1 = wip(1001, "2/?", oldCheck)
        val w2 = wip(1002, "7/8", oldCheck)
        val w3 = wip(1003, "4/?", oldCheck)
        val fake = stack(search = { 200 to AO3WorkUpdateSearchTest.fixture() })

        checker(fake, seen).checkForUpdates(listOf(w1, w2, w3))

        assertEquals(listOf("/works/search"), fake.paths())
        assertTrue(fake.searchQueries().single().contains("revised_at:>=2026-11-30"))
        assertEquals(AO3UserAgent.value(AO3AutomatedFeature.UpdateSearch), fake.sent.single().second)
        assertTrue(fake.sent.single().second.contains("feature=update-search"))
        assertEquals("3/?", stored(w1).chapters)
        assertEquals("8/8", stored(w2).chapters)
        assertEquals("4/?", stored(w3).chapters)
        for (work in listOf(w1, w2, w3)) assertNotEquals(oldCheck, stored(work).lastUpdateCheck)
    }

    // iOS AO3WorkUpdateSearchTests.homeUpgradedBatchRunsUnfilteredOnceSeedsSeenStoreThenFiltersNextPass
    @Test fun upgradedBatchRunsUnfilteredOnceSeedsSeenStoreThenFiltersNextPass() = runTest {
        val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore())
        val w1 = wip(1001, "3/?", oldCheck)
        val w2 = wip(1002, "7/8", oldCheck)
        val first = stack(search = { 200 to AO3WorkUpdateSearchTest.fixture() })

        checker(first, seen).checkForUpdates(listOf(w1, w2))

        assertEquals(listOf("(id:1001 OR id:1002)"), first.searchQueries())
        assertEquals(1, first.urls.size)
        assertEquals(setOf(1001L, 1002L), seen.load())
        assertTrue(seen.loadInvisible().isEmpty())

        // Next pass: 1001 is due again (1002 is complete now). The query is date-filtered and the
        // absent 1001 is stamped unchanged with no per-work read.
        repository.upsert(stored(w1).copy(lastUpdateCheck = oldCheck))
        repository.upsert(stored(w2).copy(isComplete = true))
        val second = stack(search = { 200 to AO3WorkUpdateSearchTest.EMPTY_SEARCH_RESULTS_HTML })

        checker(second, seen).checkForUpdates(listOf(stored(w1), stored(w2)))

        assertEquals(listOf("(id:1001) AND revised_at:>=2026-11-30"), second.searchQueries())
        assertEquals(1, second.urls.size)
        assertEquals("3/?", stored(w1).chapters)
        assertEquals(now, stored(w1).lastUpdateCheck)
    }

    // iOS AO3WorkUpdateSearchTests.homeUpdateCheckFallsBackPerWorkForNeverSeenWorkWithLastUpdateCheck
    @Test fun fallsBackPerWorkForNeverSeenWorkWithLastUpdateCheck() = runTest {
        val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore())
        val w1 = wip(1001, "2/?", oldCheck)
        val w2 = wip(1002, "7/8", oldCheck)
        val restricted = wip(1003, "4/?", oldCheck)
        val first = stack(
            search = { 200 to AO3WorkUpdateSearchTest.fixture() },
            workPage = { id -> 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(id, "5/?", restricted = true) }
        )

        checker(first, seen).checkForUpdates(listOf(w1, w2, restricted))

        assertEquals(listOf("/works/search", "/works/1003"), first.paths())
        assertEquals(listOf("(id:1001 OR id:1002 OR id:1003)"), first.searchQueries())
        assertEquals("3/?", stored(w1).chapters)
        assertEquals("8/8", stored(w2).chapters)
        assertEquals("5/?", stored(restricted).chapters)
        assertEquals(AO3UserAgent.value(AO3AutomatedFeature.UpdateChecks), first.sent[1].second)
        assertEquals(setOf(1001L, 1002L), seen.load())
        assertEquals(setOf(1003L), seen.loadInvisible())

        // Second pass: the batch is date-filtered, 1001 is stamped unchanged, 1002 is complete and
        // skipped, and 1003 still falls back to its own page.
        repository.upsert(stored(w1).copy(lastUpdateCheck = oldCheck))
        repository.upsert(stored(w2).copy(isComplete = true))
        repository.upsert(stored(restricted).copy(lastUpdateCheck = oldCheck))
        val second = stack(
            search = { 200 to AO3WorkUpdateSearchTest.EMPTY_SEARCH_RESULTS_HTML },
            workPage = { id -> 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(id, "6/?", restricted = true) }
        )

        checker(second, seen).checkForUpdates(listOf(stored(w1), stored(w2), stored(restricted)))

        assertEquals(listOf("/works/search", "/works/1003"), second.paths())
        assertEquals(listOf("(id:1001 OR id:1003) AND revised_at:>=2026-11-30"), second.searchQueries())
        assertEquals("3/?", stored(w1).chapters)
        assertEquals(now, stored(w1).lastUpdateCheck)
        assertEquals("6/?", stored(restricted).chapters)
    }

    // iOS AO3WorkUpdateSearchTests.seenStoreCapEvictionFailsTowardPerWorkFallback (Home part)
    @Test fun evictedSeenIdFailsTowardPerWorkFallback() = runTest {
        val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore(), maxStoredIds = 2)
        seen.record(listOf(1003L, 1001L, 1002L))
        val w1 = wip(1001, "2/?", oldCheck)
        val w2 = wip(1002, "7/8", oldCheck)
        val evicted = wip(1003, "4/?", oldCheck)
        val fake = stack(
            search = { 200 to AO3WorkUpdateSearchTest.fixture() },
            workPage = { id -> 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(id, "5/?") }
        )

        checker(fake, seen).checkForUpdates(listOf(w1, w2, evicted))

        assertEquals(listOf("/works/search", "/works/1003"), fake.paths())
        assertEquals(listOf("(id:1001 OR id:1002 OR id:1003)"), fake.searchQueries())
        assertEquals("5/?", stored(evicted).chapters)
        assertNotEquals(oldCheck, stored(w1).lastUpdateCheck)
        assertNotEquals(oldCheck, stored(w2).lastUpdateCheck)
    }

    // iOS AO3WorkUpdateSearchTests.homeUpdateCheckFallsBackToWholeBatchWhenSearchFails
    @Test fun fallsBackToWholeBatchWhenSearchFails() = runTest {
        val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore())
        seen.record(listOf(1001L, 1002L, 1003L))
        val works = listOf(wip(1001, "2/?", oldCheck), wip(1002, "7/8", oldCheck), wip(1003, "4/?", oldCheck))
        val fake = stack(
            search = { 200 to AO3WorkUpdateSearchTest.SYNTAX_ERROR_SEARCH_HTML },
            workPage = { id -> 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(id, "9/?") }
        )

        checker(fake, seen).checkForUpdates(works)

        assertEquals(listOf("/works/search", "/works/1001", "/works/1002", "/works/1003"), fake.paths())
        for (work in works) assertEquals("9/?", stored(work).chapters)
    }

    /** iOS `runSearchBatch`: maintenance and 403 end the pass, with no per-work traffic and nothing stamped. */
    @Test fun maintenanceOrForbiddenSearchStopsThePassWithoutFallback() = runTest {
        for ((code, body) in listOf(418 to "", 403 to "denied")) {
            val seen = WorkUpdateSearchSeenStore(MemoryKudosStringStore())
            val works = listOf(wip(5000L + code, "2/?", oldCheck), wip(6000L + code, "2/?", oldCheck))
            val fake = stack(search = { code to body }, workPage = { id -> 200 to AO3WorkUpdateSearchTest.minimalWorkHtml(id, "3/?") })

            checker(fake, seen).checkForUpdates(works)

            assertEquals(listOf("/works/search"), fake.paths())
            for (work in works) assertEquals(oldCheck, stored(work).lastUpdateCheck)
        }
    }

    /** iOS `checkPerWork`: maintenance ends the pass unstamped; any other failure stamps and goes on. */
    @Test fun perWorkMaintenanceStopsThePassUnstamped() = runTest {
        val works = (1L..3L).map { wip(it, lastRead = now.minusSeconds(it)) }
        val fetched = mutableListOf<Long>()
        val metadata = object : AO3WorkMetadataRepository() {
            override suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> {
                fetched += workId
                return AO3Result.Failure(if (workId == 1L) AO3Error.NotFound else AO3Error.Maintenance)
            }
        }

        WorkUpdateChecker(repository, metadata, clock = { now }).checkForUpdates(works)

        assertEquals(listOf(1L, 2L), fetched)
        assertEquals(now, stored(works[0]).lastUpdateCheck)
        assertNull(stored(works[1]).lastUpdateCheck)
        assertNull(stored(works[2]).lastUpdateCheck)
    }
}
