package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentWorkAuthor
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Inbox's work-author lookup and its bounded cache (AO3_NETWORKING_POLICY "Inbox metadata";
 * iOS `AO3InboxModel.storeWorkContext`, `AccountView.knownWorkContext`). Invented works only;
 * nothing here reaches AO3.
 */
class InboxWorkAuthorsTest {
    private val alice = AO3PageCache.Scope("alice", 1)

    /** iOS `AO3InboxParseTests.visibleWorkMetadataDeduplicatesInScreenOrder`. */
    @Test fun visibleWorkIdsAreReadOnceEachInScreenOrder() {
        assertEquals(listOf(123L, 456L, 789L), AccountInboxViewModel.uniqueWorkIds(listOf(123L, 456L, 123L, 789L, 456L)))
        assertTrue(AccountInboxViewModel.uniqueWorkIds(emptyList()).isEmpty())
    }

    /** iOS `storeWorkContext`: at most 128 works, the oldest written forgotten first. */
    @Test fun theCacheKeepsAtMost128WorksAndForgetsTheOldestFirst() {
        val cache = InboxWorkAuthorsCache()
        cache.use(alice)
        for (id in 1L..129L) cache.store(id, listOf(AO3CommentWorkAuthor("Writer $id")))
        assertEquals(128, cache.size)
        assertNull("the first work written is the one forgotten", cache[1L])
        assertEquals("Writer 129", cache[129L]?.single()?.displayName)

        // Writing a work again makes it the newest: the next one out is work 3, not work 2.
        cache.store(2L, listOf(AO3CommentWorkAuthor("Writer 2")))
        cache.store(130L, listOf(AO3CommentWorkAuthor("Writer 130")))
        assertEquals("Writer 2", cache[2L]?.single()?.displayName)
        assertNull(cache[3L])
        assertEquals(InboxWorkAuthorsCache.CAPACITY, cache.size)
    }

    /** A forgotten work may be asked for again in the same page load. */
    @Test fun aForgottenWorkLosesItsAttemptToo() {
        val cache = InboxWorkAuthorsCache(capacity = 2)
        cache.use(alice)
        assertTrue(cache.markAttempted(1L, revision = 1))
        assertFalse("one page asks once", cache.markAttempted(1L, revision = 1))
        assertTrue("the next page may ask again", cache.markAttempted(1L, revision = 2))
        cache.store(1L, emptyList())
        cache.store(2L, emptyList())
        cache.store(3L, emptyList())
        assertTrue(cache.markAttempted(1L, revision = 2))
        cache.forgetAttempt(1L, revision = 2)
        assertTrue("a cancelled read was no answer", cache.markAttempted(1L, revision = 2))
    }

    /**
     * Policy "Inbox metadata": isolated by account and session generation. A same-username login
     * is a new session and starts empty (iOS `sameUsernameNewGenerationForcesAFreshFetch`).
     */
    @Test fun anotherAccountOrANewSessionOfTheSameOneStartsEmpty() {
        val cache = InboxWorkAuthorsCache()
        cache.use(alice)
        cache.store(7L, listOf(AO3CommentWorkAuthor("Alice")))
        cache.use(alice)
        assertEquals("the same session keeps what it learned", 1, cache.size)
        cache.use(AO3PageCache.Scope("alice", 2))
        assertNull(cache[7L])
        cache.store(7L, listOf(AO3CommentWorkAuthor("Alice")))
        cache.use(AO3PageCache.Scope("bob", 3))
        assertNull(cache[7L])
        assertEquals(0, cache.size)
    }

    /** iOS `seedWorkContexts`: what the network already said wins over a local or profile seed. */
    @Test fun aSeedNeverReplacesWhatTheWorkPageSaid() {
        val cache = InboxWorkAuthorsCache()
        cache.use(alice)
        cache.store(7L, listOf(AO3CommentWorkAuthor("From the page", "page")))
        cache.seed(7L, listOf(AO3CommentWorkAuthor("From the library")))
        assertEquals("From the page", cache[7L]?.single()?.displayName)
        cache.seed(8L, listOf(AO3CommentWorkAuthor("From the library")))
        assertEquals("From the library", cache[8L]?.single()?.displayName)
    }

    /** iOS `AO3CommentsWorkContext(savedWork:)`: verified identities, else the byline split at commas. */
    @Test fun aLibraryWorkGivesItsVerifiedAuthorsElseItsBylineSplit() {
        val identities = """[{"username":"quill_a","displayName":"Quill A","kind":"registered"},""" +
            """{"username":"quill_b","pseud":"Ink","displayName":"Ink","kind":"registered"}]"""
        val verified = InboxWorkAuthorList.from(saved(11, "Quill A, Ink", identities))
        assertEquals(listOf("Quill A", "Ink"), verified.map { it.displayName })
        assertEquals(listOf("quill_a", "quill_b"), verified.map { it.username })

        val split = InboxWorkAuthorList.from(saved(12, "First Writer, Second Writer"))
        assertEquals(listOf("First Writer", "Second Writer"), split.map { it.displayName })
        assertTrue(split.all { it.username == null })

        // One bad entry and none are used, as iOS's whole-array decode: the byline speaks instead.
        val broken = """[{"username":"quill_a","displayName":"Quill A","kind":"registered"},{"kind":"unknown"}]"""
        assertEquals(listOf("Quill A"), InboxWorkAuthorList.from(saved(13, "Quill A", broken)).map { it.displayName })
    }

    /** iOS `knownWorkContext`: the library first, then the account's own profile works, never a request. */
    @Test fun knownAuthorsComeFromTheLibraryFirstThenTheProfileWithoutARequest() = runBlocking {
        val session = Session()
        val metadata = Metadata()
        val source = AO3InboxWorkAuthors(
            metadata = metadata,
            session = session,
            localWorks = { listOf(saved(21, "Library Writer"), saved(99, "Not On This Page")) },
            profileWorks = { listOf(summary(21, "Profile Writer"), summary(22, "Profile Writer")) },
            ioDispatcher = Dispatchers.Unconfined
        )
        val known = source.known(listOf(21L, 22L, 23L))
        assertEquals(listOf("Library Writer"), known[21L]?.map { it.displayName })
        assertEquals(listOf("Profile Writer"), known[22L]?.map { it.displayName })
        assertFalse("work 23 is for the network", known.containsKey(23L))
        assertFalse(known.containsKey(99L))
        assertEquals(0, metadata.reads)
        assertEquals(0, session.reads)
    }

    /** Policy "Comments": optional enrichment never retries anonymously. */
    @Test fun aWorkReadIsSignedInOrNotMadeAtAll() = runBlocking {
        val session = Session()
        val metadata = Metadata()
        val source = AO3InboxWorkAuthors(metadata, session, localWorks = { emptyList() })

        session.username = null
        assertEquals(AO3Result.Failure(AO3Error.AuthenticationRequired), source.load(31L))
        assertEquals("no anonymous read", 0, metadata.reads)

        session.username = "alice"
        val loaded = source.load(31L) as AO3Result.Success
        assertEquals(listOf("Page Writer"), loaded.value.map { it.displayName })
        assertEquals(listOf(31L), metadata.signedInReads)
    }

    private fun saved(id: Int, author: String, identities: String = "") = SavedWork(
        id = "local-$id", title = "Invented $id", author = author,
        sourceUrl = "https://archiveofourown.org/works/$id", ao3WorkID = id, authorIdentitiesJSON = identities
    )

    private fun summary(id: Long, author: String) =
        AO3WorkSummary(id, "Invented $id", listOf(author), listOf("Fandom"), "General Audiences", emptyList(), emptyList())

    private class Session : AO3AuthenticatedClient {
        var username: String? = "alice"
        var reads = 0
        override fun username() = username
        override fun sessionGeneration() = 1
        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
            reads++
            return AO3Result.Failure(AO3Error.NotFound)
        }
        override suspend fun postAuthenticated(url: String, formFields: List<Pair<String, String>>,
            headers: Map<String, String>): AO3Result<AO3HttpResponse> = error("No writes")
    }

    private class Metadata : AO3WorkMetadataRepository(client = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
            error("No AO3 in this test")
    }) {
        var reads = 0
        val signedInReads = mutableListOf<Long>()
        override suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> {
            reads++
            error("An anonymous read must never be made")
        }
        override suspend fun fetchSignedIn(workId: Long, session: AO3AuthenticatedClient?): AO3Result<AO3WorkMetadata> {
            reads++
            signedInReads += workId
            return AO3Result.Success(AO3WorkMetadata(title = "Invented $workId", authors = listOf("Page Writer")))
        }
    }
}
