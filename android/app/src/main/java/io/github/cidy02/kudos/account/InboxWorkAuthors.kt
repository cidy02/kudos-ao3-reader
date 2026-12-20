package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorIdentities
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentWorkAuthor
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.works.WorkIdentityIndex
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * Where the Inbox learns who wrote the works its comments are on, for the Author badge.
 *
 * iOS: `AccountView.knownWorkContext` seeds each visible work from the library on this device
 * and then from the account's own profile works, and `AO3InboxModel.loadWorkContext` reads the
 * work's page for the rest (AO3_NETWORKING_POLICY "Inbox metadata").
 */
interface InboxWorkAuthorsSource {
    /** What this device already knows, library first, then the account's profile. Never a request. */
    suspend fun known(workIds: List<Long>): Map<Long, List<AO3CommentWorkAuthor>> = emptyMap()

    /**
     * One read of the work's own page, signed in. The read is paced by the shared client's own
     * coordinator slot: the caller must not wrap it in another one.
     */
    suspend fun load(workId: Long): AO3Result<List<AO3CommentWorkAuthor>>

    /** No work reads (previews and tests that are not about enrichment). */
    object None : InboxWorkAuthorsSource {
        override suspend fun load(workId: Long): AO3Result<List<AO3CommentWorkAuthor>> =
            AO3Result.Failure(AO3Error.Validation("This Inbox does not read works."))
    }
}

/** The app's source: local works, the account's cached dashboard, then the work page signed in. */
class AO3InboxWorkAuthors(
    private val metadata: AO3WorkMetadataRepository,
    private val session: AO3AuthenticatedClient,
    /** Every library work, Recently Deleted too, as iOS's unfiltered `@Query`. */
    private val localWorks: suspend () -> List<SavedWork>,
    /** The signed-in account's works from its dashboard, only if that page is already cached. */
    private val profileWorks: () -> List<AO3WorkSummary> = { emptyList() },
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : InboxWorkAuthorsSource {
    override suspend fun known(workIds: List<Long>): Map<Long, List<AO3CommentWorkAuthor>> {
        val wanted = workIds.toSet()
        if (wanted.isEmpty()) return emptyMap()
        // The library read and the cached dashboard's parse stay off the main thread.
        return withContext(ioDispatcher) { knownIn(wanted) }
    }

    private suspend fun knownIn(wanted: Set<Long>): Map<Long, List<AO3CommentWorkAuthor>> {
        val found = LinkedHashMap<Long, List<AO3CommentWorkAuthor>>()
        for (work in localWorks()) {
            val id = WorkIdentityIndex.ao3WorkId(work) ?: continue
            if (id !in wanted || found.containsKey(id)) continue
            InboxWorkAuthorList.from(work).takeIf { it.isNotEmpty() }?.let { found[id] = it }
        }
        for (work in profileWorks()) {
            if (work.id !in wanted || found.containsKey(work.id)) continue
            InboxWorkAuthorList.from(work.authorIdentitiesJSON, work.authors)
                .takeIf { it.isNotEmpty() }?.let { found[work.id] = it }
        }
        return found
    }

    override suspend fun load(workId: Long): AO3Result<List<AO3CommentWorkAuthor>> {
        // Signed in or not at all: optional enrichment never retries anonymously (policy "Comments").
        if (session.username().isNullOrBlank()) return AO3Result.Failure(AO3Error.AuthenticationRequired)
        return when (val result = metadata.fetchSignedIn(workId, session)) {
            is AO3Result.Failure -> result
            is AO3Result.Success ->
                AO3Result.Success(InboxWorkAuthorList.from(result.value.authorIdentitiesJSON, result.value.authors))
        }
    }
}

/** A work's byline as the Inbox's badge needs it (iOS `AO3CommentsWorkContext` authors + identities). */
internal object InboxWorkAuthorList {
    /** iOS `AO3CommentsWorkContext(savedWork:)`: verified identities, else the comma-joined byline split. */
    fun from(work: SavedWork): List<AO3CommentWorkAuthor> =
        from(work.authorIdentitiesJSON, work.author.split(','))

    fun from(authorIdentitiesJSON: String, authors: List<String>): List<AO3CommentWorkAuthor> {
        identities(authorIdentitiesJSON).takeIf { it.isNotEmpty() }?.let { return it }
        return authors.map(String::trim).filter(String::isNotEmpty).map { AO3CommentWorkAuthor(displayName = it) }
    }

    private fun identities(json: String): List<AO3CommentWorkAuthor> {
        // The same whole-array check iOS's codec makes: one bad entry and none are used.
        val names = AO3AuthorIdentities.displayNames(json)
        if (names.isEmpty()) return emptyList()
        val array = runCatching { Json.parseToJsonElement(json) as? JsonArray }.getOrNull() ?: return emptyList()
        return array.mapIndexedNotNull { index, element ->
            val identity = element as? JsonObject ?: return@mapIndexedNotNull null
            val username = (identity["username"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
                ?.takeIf { it.isNotBlank() }
            AO3CommentWorkAuthor(displayName = names.getOrElse(index) { username ?: "" }, username = username)
        }.filter { it.displayName.isNotBlank() }
    }
}

/**
 * iOS `AO3InboxModel.workContextsByID` + `workContextCacheOrder`: at most [capacity] works, the
 * oldest written forgotten first, and only ever one account's and one session's (a same-name
 * login is a new session and starts empty: policy "Inbox metadata").
 */
internal class InboxWorkAuthorsCache(private val capacity: Int = CAPACITY) {
    private var scope: AO3PageCache.Scope? = null
    private val entries = LinkedHashMap<Long, List<AO3CommentWorkAuthor>>()
    private val attemptedRevision = HashMap<Long, Int>()

    /** Keeps what is held only if it belongs to [current]; anything else is dropped first. */
    fun use(current: AO3PageCache.Scope) {
        if (scope != current) {
            clear()
            scope = current
        }
    }

    fun clear() {
        entries.clear()
        attemptedRevision.clear()
        scope = null
    }

    operator fun get(workId: Long): List<AO3CommentWorkAuthor>? = entries[workId]

    val size: Int get() = entries.size

    fun snapshot(): Map<Long, List<AO3CommentWorkAuthor>> = LinkedHashMap(entries)

    /** A local or profile seed. What the network or an opened screen already said wins. */
    fun seed(workId: Long, authors: List<AO3CommentWorkAuthor>) {
        store(workId, entries[workId]?.takeIf { it.isNotEmpty() } ?: authors)
    }

    fun store(workId: Long, authors: List<AO3CommentWorkAuthor>) {
        entries.remove(workId)
        entries[workId] = authors
        while (entries.size > capacity) {
            val evicted = entries.keys.first()
            entries.remove(evicted)
            attemptedRevision.remove(evicted)
        }
    }

    /** False when this work was already asked for in this page load ([revision]). */
    fun markAttempted(workId: Long, revision: Int): Boolean {
        if (attemptedRevision[workId] == revision) return false
        attemptedRevision[workId] = revision
        return true
    }

    /** A cancelled read was not an answer: the next pass may ask again. */
    fun forgetAttempt(workId: Long, revision: Int) {
        if (attemptedRevision[workId] == revision) attemptedRevision.remove(workId)
    }

    companion object {
        const val CAPACITY = 128
    }
}
