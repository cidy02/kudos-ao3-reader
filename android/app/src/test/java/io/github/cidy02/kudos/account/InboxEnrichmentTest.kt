package io.github.cidy02.kudos.account

import androidx.lifecycle.viewModelScope
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentWorkAuthor
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Inbox work-author enrichment (AO3_NETWORKING_POLICY "Inbox metadata"; iOS
 * `AO3InboxModel.enrichVisibleWorkContexts`): the page's distinct works, what the device knows
 * first, then one read per work in order, once per page load; a missing work does not stop the
 * rest, any other failure does, and an old session's answer never lands. Invented pages only.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class InboxEnrichmentTest {
    private class Client : AO3Client, AO3AuthenticatedClient {
        val generation = MutableStateFlow(1)
        var username = "tester"
        var offline = false
        override val sessionChanges get() = generation
        override fun username() = username
        override fun sessionGeneration() = generation.value
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
            if (offline) return AO3Result.Failure(AO3Error.Network("offline", offline = true))
            check(url.contains("/inbox")) { "The Inbox test reads only the Inbox page" }
            return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), INBOX))
        }
        override suspend fun getAuthenticated(url: String) = get(url, emptyMap())
        override suspend fun postAuthenticated(url: String, formFields: List<Pair<String, String>>,
            headers: Map<String, String>): AO3Result<AO3HttpResponse> = error("No writes")
    }

    private class Source(
        val known: Map<Long, List<AO3CommentWorkAuthor>> = emptyMap(),
        val answers: MutableMap<Long, AO3Result<List<AO3CommentWorkAuthor>>> = java.util.concurrent.ConcurrentHashMap(),
        /** The session each read is made in, for the answer it gives. */
        val session: () -> Int = { 1 }
    ) : InboxWorkAuthorsSource {
        val reads: MutableList<Long> = java.util.Collections.synchronizedList(mutableListOf())
        /** Held reads finish even if their screen is cancelled, as a request already sent would. */
        var gate: CompletableDeferred<Unit>? = null
        override suspend fun known(workIds: List<Long>) = known.filterKeys { it in workIds }
        override suspend fun load(workId: Long): AO3Result<List<AO3CommentWorkAuthor>> {
            reads += workId
            val madeIn = session()
            gate?.let { withContext(NonCancellable) { it.await() } }
            return answers[workId] ?: AO3Result.Success(listOf(AO3CommentWorkAuthor("Writer $workId (session $madeIn)")))
        }
    }

    private val models = mutableListOf<AccountInboxViewModel>()
    @Before fun main() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun reset() {
        runBlocking { models.forEach { it.viewModelScope.coroutineContext[Job]?.cancelAndJoin() } }
        Dispatchers.resetMain()
    }

    private fun model(client: Client, source: Source, cache: AO3PageCache = AO3PageCache()) =
        AccountInboxViewModel(AO3InboxRepository(client, pageCache = cache), source).also { models += it }

    /** The Inbox page is parsed off the main thread, so its reads are waited for, not assumed. */
    private fun eventually(what: String, check: () -> Boolean) {
        val end = System.currentTimeMillis() + 10_000
        while (!check()) {
            check(System.currentTimeMillis() < end) { "Timed out waiting for $what" }
            Thread.sleep(5)
        }
    }

    /** Long enough for a read that should not happen to have happened. */
    private fun settle() = Thread.sleep(200)

    @Test fun localAuthorsWinAndEachOtherWorkIsReadOnceInOrder() {
        val source = Source(known = mapOf(22L to listOf(AO3CommentWorkAuthor("Library Writer"))))
        val model = model(Client(), source)
        eventually("three works") { model.uiState.value.workAuthorsById.size == 3 }
        settle()
        assertEquals("work 11 appears twice but is read once; 22 is known", listOf(11L, 33L), source.reads.toList())
        val authors = model.uiState.value.workAuthorsById
        assertEquals("Library Writer", authors[22L]?.single()?.displayName)
        assertEquals("Writer 11 (session 1)", authors[11L]?.single()?.displayName)
        assertEquals("Writer 33 (session 1)", authors[33L]?.single()?.displayName)

        // The page loaded again reads nothing it already has.
        runBlocking { model.load(1, bypassCache = true)!!.join() }
        settle()
        assertEquals(listOf(11L, 33L), source.reads.toList())
    }

    /** iOS: one deleted or restricted work must not keep later rows from their badge. */
    @Test fun aMissingWorkDoesNotStopTheRest() {
        val source = Source(answers = mutableMapOf(11L to AO3Result.Failure(AO3Error.NotFound)))
        val model = model(Client(), source)
        eventually("work 33") { model.uiState.value.workAuthorsById.containsKey(33L) }
        assertEquals(listOf(11L, 22L, 33L), source.reads.toList())
        assertNull(model.uiState.value.workAuthorsById[11L])
        assertEquals("Writer 33 (session 1)", model.uiState.value.workAuthorsById[33L]?.single()?.displayName)
    }

    /** iOS: offline, rate limits, the CDN and parser drift stop the batch; the next page load may retry. */
    @Test fun aSystemicFailureStopsThePageAndAPullToRefreshMayTryAgain() {
        val source = Source(answers = mutableMapOf(11L to AO3Result.Failure(AO3Error.Server(503))))
        val model = model(Client(), source)
        eventually("the first read") { source.reads.isNotEmpty() }
        settle()
        assertEquals("nothing after the failure", listOf(11L), source.reads.toList())

        source.answers.clear()
        runBlocking { model.refresh() }
        settle()
        assertEquals(listOf(11L, 11L, 22L, 33L), source.reads.toList())
        assertEquals(3, model.uiState.value.workAuthorsById.size)
    }

    /** A kept copy means AO3 could not be reached: local authors still show, no work is read. */
    @Test fun aCachedPageShowsLocalAuthorsAndReadsNoWork() {
        val cache = AO3PageCache()
        val client = Client()
        val first = model(client, Source(), cache)
        eventually("the first visit") { first.uiState.value.workAuthorsById.size == 3 }
        client.offline = true
        val source = Source(known = mapOf(11L to listOf(AO3CommentWorkAuthor("Library Writer"))))
        val model = model(client, source, cache)
        eventually("the kept copy") {
            model.uiState.value.isShowingStaleCache && model.uiState.value.workAuthorsById.containsKey(11L)
        }
        settle()
        assertEquals("Library Writer", model.uiState.value.workAuthorsById[11L]?.single()?.displayName)
        assertTrue(source.reads.isEmpty())
    }

    /** iOS `AO3InboxAccountTransitionTests.oldScopeMetadataEnrichmentCannotReachANewSession`. */
    @Test fun anOldSessionsAnswerNeverReachesTheNewSession() {
        val client = Client()
        val gate = CompletableDeferred<Unit>()
        val source = Source(session = { client.generation.value }).apply { this.gate = gate }
        val model = model(client, source)
        eventually("the old session's read") { source.reads.size == 1 }

        // A same-username login: a new session. Its Inbox reads again, and the old read's answer
        // arrives only afterwards.
        client.generation.value = 2
        eventually("the new session's read") { source.reads.size == 2 }
        gate.complete(Unit)
        eventually("the new session's works") { source.reads.size == 4 }
        settle()

        val authors = model.uiState.value.workAuthorsById
        assertEquals("Writer 11 (session 2)", authors[11L]?.single()?.displayName)
        assertTrue(authors.values.flatten().none { it.displayName.endsWith("(session 1)") })
        assertEquals(listOf(11L, 11L, 22L, 33L), source.reads.toList())
    }

    companion object {
        private fun row(id: Int, work: Int?) = """
            <li class="unread comment group" role="article" id="feedback_comment_$id">
              <h4 class="heading byline">
                <a href="/users/reader$id/pseuds/Reader$id">Reader$id</a> on
                <a href="${if (work == null) "/tags/Invented%20Tag/comments/$id" else "/works/$work/comments/$id"}">Invented $work</a>
                <span class="posted datetime">3 days ago</span>
              </h4>
              <blockquote class="userstuff"><p>An invented comment.</p></blockquote>
            </li>
        """.trimIndent()

        private val INBOX = """
            <html><body class="logged-in">
            <h2 class="heading">My Inbox (5 comments, 5 unread)</h2>
            <form id="inbox-form" class="inbox manage" action="/users/tester/inbox" method="post">
              <ol class="comment index group">
                ${row(1, 11)}
                ${row(2, 22)}
                ${row(3, 11)}
                ${row(4, 33)}
                ${row(5, null)}
              </ol>
            </form>
            </body></html>
        """.trimIndent()
    }
}
