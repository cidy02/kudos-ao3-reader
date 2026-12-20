package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The loading rules of iOS `WritingStudioView` (`activateAO3State`, `loadDrafts`, `loadStats`, `reloadStaleAO3IfNeeded`,
 * `refreshAll`) and Overview's derivations (`continueTarget`, `recentEntries`), against a fake AO3.
 */
class WritingStudioModelTests {
    private class FakeSource : StudioDataSource {
        var draftCalls = 0
        var statsCalls = 0
        var inboxCalls = 0
        var inboxBypassed = 0
        var drafts: AO3Result<AO3DraftsPage> = AO3Result.Success(page())
        var stats: AO3Result<AO3UserStats>? = AO3Result.Success(AO3UserStats(kudos = 380, hits = 2_000))
        var documents = listOf<StudioLocalDocumentSummary>()
        override suspend fun daySnapshot(now: Instant) = StudioDayLogSnapshot(12, 1, emptyList())
        override suspend fun localDocuments() = documents
        override suspend fun loadDrafts(): AO3Result<AO3DraftsPage> { draftCalls += 1; return drafts }
        override suspend fun loadStats(username: String, bypassCache: Boolean): AO3Result<AO3UserStats>? {
            statsCalls += 1
            return stats
        }
        override suspend fun loadInbox(bypassCache: Boolean): AO3Result<AO3InboxPage> {
            inboxCalls += 1
            if (bypassCache) inboxBypassed += 1
            return AO3Result.Success(AO3InboxPage(emptyList(), 1, 1, unreadCount = 2))
        }
    }

    private var now = Instant.ofEpochSecond(1_800_000_000)
    private var account = StudioAuth("writer", 1)
    private val source = FakeSource()
    private val model = WritingStudioModel(source, auth = { account }, clock = { now })

    @Test
    fun openingTheTabAgainInsideTheWindowReadsNothing() = runBlocking {
        model.activateAO3State()
        model.loadStats()
        assertEquals(1, source.draftCalls)
        assertEquals(1, source.statsCalls)
        assertEquals(1, source.inboxCalls)
        assertTrue(model.inboxPhase is StudioInboxPhase.Loaded)

        now += Duration.ofMinutes(5)
        model.activateAO3State()
        model.loadStats()
        assertEquals(1, source.draftCalls)
        assertEquals(1, source.statsCalls)
        assertEquals(1, source.inboxCalls)

        // Becoming active inside the window bumps nothing.
        model.reloadStaleAO3IfNeeded()
        assertEquals(0, model.draftsReload)
        assertEquals(0, model.statsReload)
    }

    @Test
    fun theWindowPassingReloadsDraftsStatsAndRefreshesTheInbox() = runBlocking {
        model.activateAO3State()
        model.loadStats()
        now += StudioAO3Load.FRESHNESS_WINDOW
        model.reloadStaleAO3IfNeeded()
        assertEquals(1, model.draftsReload)
        assertEquals(1, model.statsReload)
        model.activateAO3State()
        model.loadStats()
        assertEquals(2, source.draftCalls)
        assertEquals(2, source.statsCalls)
        // Same account and the window passed: iOS refreshes the inbox (keeping its rows), not `activate`.
        assertEquals(2, source.inboxCalls)
        assertEquals(1, source.inboxBypassed)

        // The next window passing does the same, with no reload token bumped.
        now += StudioAO3Load.FRESHNESS_WINDOW
        model.activateAO3State()
        assertEquals(3, source.inboxCalls)
        assertEquals(2, source.inboxBypassed)
        assertEquals(3, source.draftCalls)
    }

    @Test
    fun retryAndPullToRefreshReadAgain() = runBlocking {
        model.activateAO3State()
        model.retryDrafts()
        model.activateAO3State()
        assertEquals(2, source.draftCalls)
        // A retry inside the window is `activate`, which leaves a loaded inbox alone.
        assertEquals(1, source.inboxCalls)

        model.refreshAll()
        assertEquals(3, source.draftCalls)
        assertEquals(1, source.statsCalls)
        assertEquals(2, source.inboxCalls)
        assertEquals(1, source.inboxBypassed)
    }

    @Test
    fun aFailureShowsItsMessageAndCountsAsLoaded() = runBlocking {
        source.drafts = AO3Result.Failure(AO3Error.Maintenance)
        model.activateAO3State()
        assertNull(model.drafts)
        assertTrue(model.draftsError!!.startsWith("AO3 is down for maintenance."))
        assertEquals(false, model.isLoadingDrafts)
        // iOS stamps a failure too: switching back does not hammer AO3.
        model.activateAO3State()
        assertEquals(1, source.draftCalls)
    }

    @Test
    fun signingOutForgetsTheAccountAndAnotherAccountReadsAfresh() = runBlocking {
        model.activateAO3State()
        model.loadStats()
        assertTrue(model.drafts != null)

        account = StudioAuth(null, 2)
        model.resetIfSignedOut()
        model.activateAO3State()
        model.loadStats()
        assertNull(model.drafts)
        assertNull(model.stats)
        assertEquals(StudioInboxPhase.Idle, model.inboxPhase)
        assertEquals(1, source.draftCalls)

        account = StudioAuth("other", 3)
        model.activateAO3State()
        model.loadStats()
        assertEquals(2, source.draftCalls)
        assertEquals(2, source.statsCalls)
        assertEquals(2, source.inboxCalls)
    }

    @Test
    fun statsLeftAloneWhileWritingIsNotTheSelectedTab() = runBlocking {
        model.loadStats(isWritingSelected = false)
        assertEquals(0, source.statsCalls)
        source.stats = null
        model.loadStats()
        assertNull(model.stats)
        assertNull(model.statsError)
    }

    @Test
    fun continuePicksTheNewerOfTheManuscriptAndTheDraft() = runBlocking {
        val doc = document(updatedAt = Instant.parse("2026-10-21T09:00:00Z"))
        source.documents = listOf(doc)
        source.drafts = AO3Result.Success(page(work(5, "Draft", updated = "2026-10-20")))
        model.reloadLocalState()
        model.activateAO3State()
        assertEquals(StudioContinueItem.Local(doc), model.continueTarget(isSignedIn = true))
        assertEquals(12, model.daySnapshot.wordsToday)

        source.documents = listOf(doc.copy(updatedAt = Instant.parse("2026-10-19T09:00:00Z")))
        model.reloadLocalState()
        assertEquals(5L, (model.continueTarget(isSignedIn = true) as StudioContinueItem.AO3Draft).work.id)
        // Signed out, only the manuscript counts.
        assertTrue(model.continueTarget(isSignedIn = false) is StudioContinueItem.Local)
    }

    @Test
    fun recentMergesManuscriptsDraftsAndPostedWorksWithoutRepeats() = runBlocking {
        val linked = document(updatedAt = Instant.parse("2026-10-25T09:00:00Z"), ao3WorkID = 9, totalChapters = 2,
            chapterNumber = 2, totalWords = 0)
        source.documents = listOf(linked)
        source.drafts = AO3Result.Success(page(work(9, "Same as manuscript", updated = "2026-10-24"),
            work(10, "", words = 1, updated = "2026-10-23")))
        model.reloadLocalState()
        model.activateAO3State()
        val posted = listOf(work(10, "Already a draft", updated = "2026-10-01"), work(11, "Posted", words = null, updated = ""))

        val entries = model.recentEntries(isSignedIn = true, postedWorks = posted)
        assertEquals(listOf("local:${linked.workID.toString().uppercase()}", "draft:10", "work:11"), entries.map { it.id })
        assertEquals("Untitled · Ch. 2", entries[0].title)
        assertEquals("Draft", entries[0].subtitle)
        assertEquals("Untitled", entries[1].title)
        assertEquals("1 word", entries[1].subtitle)
        assertEquals("Posted", entries[2].subtitle)
        assertNull(entries[2].editedAt)

        assertEquals(1, model.recentEntries(isSignedIn = false, postedWorks = posted).size)
        assertEquals(listOf(0.72, 0.45), StudioRecentEntry.lineWidths(null))
        assertEquals(3, StudioRecentEntry.lineWidths(499).size)
        assertEquals(6, StudioRecentEntry.lineWidths(500).size)
        assertEquals(7, StudioRecentEntry.lineWidths(2_000).size)
    }

    private fun document(
        updatedAt: Instant,
        ao3WorkID: Int? = null,
        totalChapters: Int = 1,
        chapterNumber: Int = 1,
        totalWords: Int = 120,
    ) = StudioLocalDocumentSummary(
        workID = UUID.randomUUID(), chapterID = UUID.randomUUID(), workTitle = "", chapterTitle = "",
        chapterNumber = chapterNumber, totalChapters = totalChapters, wordCount = 120, totalWordCount = totalWords,
        updatedAt = updatedAt, excerpt = "", ao3WorkID = ao3WorkID,
    )

    companion object {
        fun work(id: Long, title: String, words: Int? = 2_000, updated: String = "2026-10-20") = AO3WorkSummary(
            id = id, title = title, authors = listOf("writer"), fandoms = emptyList(), rating = "General Audiences",
            warnings = emptyList(), categories = emptyList(), wordCount = words, updatedDate = updated,
        )

        fun page(vararg works: AO3WorkSummary) =
            AO3DraftsPage(AO3SearchPage(works.toList(), currentPage = 1, totalPages = 1), emptyMap())
    }
}
