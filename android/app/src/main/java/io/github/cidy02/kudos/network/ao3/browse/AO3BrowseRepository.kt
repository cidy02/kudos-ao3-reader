package io.github.cidy02.kudos.network.ao3.browse

import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Clock
import io.github.cidy02.kudos.network.ao3.AO3Constants
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.DemoNetwork
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import io.github.cidy02.kudos.network.ao3.SystemAO3Clock
import io.github.cidy02.kudos.network.ao3.search.AO3FandomUnion
import io.github.cidy02.kudos.network.ao3.search.AO3SearchUrlBuilder
import io.github.cidy02.kudos.network.ao3.search.AO3SearchFilters
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchSort
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Read-only AO3 Browse data layer. Fetches the media index and per-category fandom
 * lists through the Phase 4 polite client, and delegates fandom work lists to the
 * Phase 5 search repository (a fandom list = a search filtered by `fandom_names`).
 * Never mutates local Library state. When [cache] is given, a category's fandom
 * list is served from disk while fresh (mirrors iOS `FandomCatalogCache`'s
 * stale-while-revalidate intent) instead of re-scraping AO3's `/media/<name>/fandoms`
 * pages — some run to thousands of fandoms — on every Browse open.
 */
class AO3BrowseRepository(
    private val client: AO3Client = OkHttpAO3Client(),
    private val parser: AO3BrowseParser = AO3BrowseParser(),
    private val authenticatedClient: AO3AuthenticatedClient? = null,
    private val searchRepository: AO3SearchRepository = AO3SearchRepository(client, authenticatedClient),
    private val cache: FandomCatalogCache? = null,
    private val clock: AO3Clock = SystemAO3Clock,
    private val demoActive: () -> Boolean = { DemoNetwork.isActive }
) {
    val exactFamilyCounts = io.github.cidy02.kudos.browse.FandomFamilyExactCountCache()

    private val cacheWrites = Mutex()

    /**
     * A pull to refresh is the reader asking AO3 again (iOS `AO3Client.invalidateCachedResponses`):
     * lifts a maintenance hold for one probe, which starts a new hold if AO3 is still down.
     * Android keeps no HTTP cache for Browse, so there are no stored answers to drop; the fandom
     * catalog's own week-long freshness is bypassed by the caller (`fandoms(bypassCache = true)`).
     */
    fun invalidateCachedResponses() {
        client.invalidateCachedResponses()
    }

    /** The account fandom and tag works are read as, or null when read anonymously. */
    fun readingAccount(): String? = searchRepository.readingAccount()

    suspend fun categories(): AO3Result<List<AO3MediaCategory>> {
        return when (val result = client.get(AO3BrowseUrls.mediaIndexUrl())) {
            is AO3Result.Failure -> result
            is AO3Result.Success -> runParse(result.value.statusCode) {
                parser.parseMediaCategories(result.value.body)
            }
        }
    }

    suspend fun fandoms(category: AO3MediaCategory, bypassCache: Boolean = false): AO3Result<List<AO3Fandom>> {
        // Demo pages come from fixtures. A disk cache written by a live session
        // would replay real AO3 lists, and writing the fixture list back would
        // poison the next non-demo Browse open.
        val demo = demoActive()
        val cached = if (demo) null else cache?.load()
        val entry = cached?.get(category.name)
        val now = Instant.ofEpochMilli(clock.nowMillis())
        if (!bypassCache && entry != null && !FandomCatalogCache.isStale(entry, now)) {
            return AO3Result.Success(entry.fandoms)
        }
        val url = AO3BrowseUrls.resolveAo3Url(category.fandomsPath)
            ?: return AO3Result.Failure(
                AO3Error.Validation("This category has no native AO3 fandom index.")
            )
        return when (val result = client.get(url)) {
            is AO3Result.Failure -> result
            is AO3Result.Success -> runParse(result.value.statusCode) {
                parser.parseFandomList(result.value.body)
            }.also { parsed ->
                if (cache != null && !demo && parsed is AO3Result.Success) {
                    val newEntry = FandomCatalogCache.Entry(parsed.value, clock.nowMillis())
                    // Browse reads two categories at once, and a pull adds its own. Each saved the
                    // file as it had read it before its request, so the later save dropped the
                    // other's list and the next open read that category from AO3 again.
                    cacheWrites.withLock {
                        cache.save(cache.load() + (category.name to newEntry))
                    }
                }
            }
        }
    }

    /**
     * A fandom's works, from AO3's own tag listing rather than `/works/search`.
     *
     * Same works and the same filters (see [AO3SearchUrlBuilder.buildFandomWorksUrl]),
     * but the tag page states its own "1 - 20 of N Works in <fandom>" heading, so the
     * results card shows AO3's figures instead of ones derived here.
     *
     * `filters.fandom` is left set rather than cleared as redundant: the path already
     * scopes to this tag, so `fandom_names` can only re-select the same works
     * (verified — the count is unchanged with it present), whereas clearing it would
     * *widen* the results if that field ever held more than this one fandom.
     */
    suspend fun worksForFandom(
        fandomName: String,
        page: Int = 1,
        filters: AO3SearchFilters? = null
    ): AO3Result<AO3SearchPage> {
        val trimmed = fandomName.trim()
        if (trimmed.isEmpty()) {
            return AO3Result.Failure(AO3Error.Validation("No fandom selected."))
        }
        val searchFilters = (filters ?: browseBaseline()).copy(fandom = trimmed)
        return searchRepository.searchTagWorks(trimmed, searchFilters, page)
    }

    private val fandomFilterIDs = java.util.Collections.synchronizedMap(LinkedHashMap<String, Long>())

    /** Resolve siblings sequentially through the paced client, then ask for one union page. */
    suspend fun worksForFandoms(
        fandomNames: List<String>,
        page: Int = 1,
        filters: AO3SearchFilters? = null
    ): AO3Result<AO3SearchPage> {
        val names = fandomNames.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        if (names.isEmpty()) return AO3Result.Failure(AO3Error.Validation("No fandom selected."))
        if (names.size == 1) return worksForFandom(names.single(), page, filters)
        val ids = mutableListOf<Long>()
        for (name in names) {
            val cached = fandomFilterIDs[name]
            if (cached != null) {
                ids += cached
                continue
            }
            val url = AO3SearchUrlBuilder().buildFandomWorksUrl(name, browseBaseline())!!
            when (val result = client.get(url)) {
                is AO3Result.Failure -> return result
                is AO3Result.Success -> {
                    val id = AO3FandomUnion.filterID(result.value.body, name)
                        ?: return searchRepository.search((filters ?: browseBaseline()).copy(fandom = names.joinToString(", ")), page)
                    synchronized(fandomFilterIDs) {
                        if (fandomFilterIDs.size >= 128) fandomFilterIDs.remove(fandomFilterIDs.keys.first())
                        fandomFilterIDs[name] = id
                    }
                    ids += id
                }
            }
        }
        val base = filters ?: browseBaseline()
        // fandom_names ANDs siblings, so it must not intersect the OR group again.
        val result = searchRepository.search(base.copy(
            fandom = "",
            query = listOf(base.query.trim(), AO3FandomUnion.queryClause(ids)!!).filter { it.isNotEmpty() }.joinToString(" ")
        ), page)
        val baseline = browseBaseline()
        if (result is AO3Result.Success && base.copy(sort = baseline.sort, sortDirection = baseline.sortDirection) == baseline) {
            result.value.summary?.total?.let { total ->
                exactFamilyCounts.store(total, io.github.cidy02.kudos.browse.FandomFamily.id(names))
            }
        }
        return result
    }

    /**
     * Any tag's works: the tag is in the address and only the reader's own filters are sent,
     * as iOS's `TagWorksView`. A fandom filter of the tag's name asked AO3 for a fandom called
     * "Fluff" (A49 F12).
     */
    suspend fun worksForTag(
        tagName: String,
        page: Int = 1,
        filters: AO3SearchFilters? = null
    ): AO3Result<AO3SearchPage> {
        val trimmed = tagName.trim()
        if (trimmed.isEmpty()) return AO3Result.Failure(AO3Error.Validation("No tag selected."))
        val tagAddress = if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
            trimmed
        } else {
            val segment = AO3SearchUrlBuilder().tagPathSegment(trimmed)
                ?: return AO3Result.Failure(AO3Error.Validation("No tag selected."))
            "${AO3Constants.BASE_URL}/tags/$segment/works"
        }
        return searchRepository.searchTagWorks(tagAddress, filters ?: browseBaseline(), page)
    }

    companion object {
        /**
         * Browse's starting filters. Date Updated, not the app-wide RELEVANCE
         * default: AO3's tag listing has no relevance ordering at all — its sort menu
         * runs Creator … Bookmarks and it sorts by `revised_at` unless told otherwise
         * (verified live). RELEVANCE sends no `sort_column`, so the screen would show
         * date-ordered results while claiming "Best Match".
         */
        fun browseBaseline(): AO3SearchFilters =
            AO3SearchFilters(sort = AO3SearchSort.DATE_UPDATED)
    }

    private suspend fun <T> runParse(statusCode: Int, block: () -> T): AO3Result<T> {
        return try {
            AO3Result.Success(withContext(Dispatchers.Default) { block() })
        } catch (error: AO3BrowseParseException.Overloaded) {
            AO3Result.Failure(AO3Error.Overloaded(statusCode, retryAfterMillis = null))
        } catch (error: AO3BrowseParseException) {
            AO3Result.Failure(AO3Error.Parse(error.message ?: "AO3 Browse page could not be parsed."))
        }
    }
}
