package io.github.cidy02.kudos.network.ao3.search

import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * Batched AO3 `/works/search` first pass for Home's update check (T-660). Apple
 * `AO3WorkUpdateSearch`: replaces up to 25 per-work page requests with one
 * `(id:N1 OR id:N2 OR …) AND revised_at:>=YYYY-MM-DD` search sorted by `revised_at`.
 *
 * Ground truth, as on iOS (otwcode/otwarchive 212662125): `work_search[query]` goes to
 * Elasticsearch `query_string` with `default_operator: "AND"`, so the positive `OR` group
 * is parenthesised before `revised_at` is AND-ed; `id` and `revised_at` are indexed; AO3
 * runs in UTC; and indexing trails a save, so one UTC day is subtracted from the filter.
 */
object AO3WorkUpdateSearch {
    /** Maximum work ids combined into one `/works/search` query. */
    const val MAX_BATCH_SIZE = 25

    /** UTC days subtracted from the batch's oldest last check (AO3's reindex lag). */
    const val INDEX_LAG_SAFETY_MARGIN_DAYS = 1L

    private const val SECONDS_PER_DAY = 86_400L

    private val utcDayFormatter: DateTimeFormatter = DateTimeFormatter.ISO_LOCAL_DATE

    /**
     * One search request's input: up to [MAX_BATCH_SIZE] unique positive ids and the
     * oldest last check across the batch (null when any work has never been checked or
     * has not yet been probed by search, so the batch runs unfiltered).
     */
    data class Batch(val workIds: List<Long>, val sinceDate: Instant?)

    /** A work and when AO3 was last checked for it (null if never). */
    data class Candidate(val workId: Long, val lastChecked: Instant?)

    data class BatchResolution(
        /** Works returned by search, by id. */
        val matched: Map<Long, AO3WorkSummary>,
        /**
         * Missing ids that must fall back to a per-work page read (in batch order): any id
         * search has never returned, any missing id on an unfiltered batch, or any missing
         * id when pagination was truncated.
         */
        val fallbackWorkIds: List<Long>,
        /** Missing ids search has returned before, confirmed unchanged since the filter date. */
        val unchangedWorkIds: List<Long>
    )

    /**
     * The instant used in `revised_at:>=` after subtracting the safety margin, or null when
     * [sinceDate] is absent or falls before 1970-01-01 once the margin is applied (so the
     * query never carries a negative or short year).
     */
    fun filterDate(sinceDate: Instant?): Instant? {
        if (sinceDate == null) return null
        val margin = INDEX_LAG_SAFETY_MARGIN_DAYS * SECONDS_PER_DAY
        // Compared before subtracting: Instant.MIN minus a day would overflow.
        if (sinceDate.epochSecond < margin) return null
        return sinceDate.minusSeconds(margin)
    }

    /**
     * Ordered, de-duplicated batches of up to [MAX_BATCH_SIZE]. A batch's `sinceDate` is
     * the oldest `lastChecked` among its works, or null if any work has no prior check, is
     * absent from [probedWorkIds] (so an upgraded library runs unfiltered once to learn
     * what search can see), or predates 1970-01-02.
     */
    fun batches(candidates: List<Candidate>, probedWorkIds: Set<Long>? = null): List<Batch> {
        val order = mutableListOf<Long>()
        // A null value means "some candidate for this id was never checked".
        val oldestById = mutableMapOf<Long, Instant?>()
        for (candidate in candidates) {
            if (candidate.workId <= 0) continue
            if (oldestById.containsKey(candidate.workId)) {
                val existing = oldestById[candidate.workId]
                val next = candidate.lastChecked
                oldestById[candidate.workId] = if (existing == null || next == null) null else minOf(existing, next)
            } else {
                order += candidate.workId
                oldestById[candidate.workId] = candidate.lastChecked
            }
        }
        return order.chunked(MAX_BATCH_SIZE).map { slice ->
            Batch(slice, batchSinceDate(slice, oldestById, probedWorkIds))
        }
    }

    /** Convenience when every id shares one `sinceDate` (or none). */
    fun batches(workIds: List<Long>, sinceDate: Instant?): List<Batch> =
        batches(workIds.map { Candidate(it, sinceDate) })

    /**
     * `(id:N1 OR id:N2 OR …) AND revised_at:>=YYYY-MM-DD`, or `(id:N1 OR …)` when
     * [filterDate] is null. Null when no positive id remains.
     */
    fun queryString(workIds: List<Long>, sinceDate: Instant?): String? {
        val unique = workIds.filter { it > 0 }.distinct()
        if (unique.isEmpty()) return null
        val idGroup = unique.joinToString(separator = " OR ", prefix = "(", postfix = ")") { "id:$it" }
        val date = filterDate(sinceDate) ?: return idGroup
        return "$idGroup AND revised_at:>=${utcDayFormatter.format(date.atZone(ZoneOffset.UTC).toLocalDate())}"
    }

    fun queryString(batch: Batch): String? = queryString(batch.workIds, batch.sinceDate)

    /** The `/works/search` address, through the Search tab's own builder, newest revision first. */
    fun searchUrl(
        batch: Batch,
        page: Int = 1,
        urlBuilder: AO3SearchUrlBuilder = AO3SearchUrlBuilder()
    ): String? {
        val query = queryString(batch) ?: return null
        val filters = AO3SearchFilters(
            query = query,
            sort = AO3SearchSort.DATE_UPDATED,
            sortDirection = AO3SortDirection.DESCENDING
        )
        return urlBuilder.buildSearchUrl(filters, page)
    }

    /**
     * Partitions a batch once its search page(s) are parsed. An absent id is called
     * unchanged only when the batch is date-filtered, the results were not truncated, and
     * search has returned that id before ([seenBySearch]); anything else falls back to a
     * per-work read, so restricted, hidden or never-seen works are never silently skipped.
     */
    fun resolve(
        batch: Batch,
        results: List<AO3WorkSummary>,
        seenBySearch: Set<Long> = emptySet(),
        isTruncated: Boolean = false
    ): BatchResolution {
        val requested = batch.workIds.toSet()
        val matched = linkedMapOf<Long, AO3WorkSummary>()
        for (summary in results) {
            if (summary.id in requested && summary.id !in matched) matched[summary.id] = summary
        }
        val unfiltered = filterDate(batch.sinceDate) == null
        val fallback = mutableListOf<Long>()
        val unchanged = mutableListOf<Long>()
        for (id in batch.workIds) {
            if (id in matched) continue
            if (unfiltered || isTruncated || id !in seenBySearch) fallback += id else unchanged += id
        }
        return BatchResolution(matched, fallback, unchanged)
    }

    private fun batchSinceDate(
        ids: List<Long>,
        oldestById: Map<Long, Instant?>,
        probedWorkIds: Set<Long>?
    ): Instant? {
        var oldest: Instant? = null
        for (id in ids) {
            if (probedWorkIds != null && id !in probedWorkIds) return null
            val date = oldestById[id] ?: return null
            if (filterDate(date) == null) return null
            oldest = if (oldest == null || date < oldest) date else oldest
        }
        return oldest
    }
}

/**
 * Apple `WorkUpdateSearchSeenStore`: device-local memory of what anonymous Home search
 * can see. Never in a backup or sync (the app's backup rules exclude all app data).
 * - seen: ids search has returned. Only these may be stamped unchanged when absent from a
 *   later date-filtered batch.
 * - invisible: ids absent from an unfiltered, untruncated search (or a locked page on the
 *   per-work read). They still fall back per work without forcing their batch unfiltered.
 * An id in neither set is unprobed and makes its batch run unfiltered once. Eviction from
 * either cap fails safe toward a re-probe or a per-work read.
 */
class WorkUpdateSearchSeenStore(
    private val store: KudosStringStore = MemoryKudosStringStore(),
    private val maxStoredIds: Int = MAX_STORED_IDS
) {
    companion object {
        const val SEEN_KEY = "workUpdateSearch.seenWorkIDs"
        const val INVISIBLE_KEY = "workUpdateSearch.invisibleWorkIDs"
        const val MAX_STORED_IDS = 500
        const val PREFS_NAME = "work-update-search"
    }

    fun load(): Set<Long> = loadIds(SEEN_KEY).toSet()

    fun loadInvisible(): Set<Long> = loadIds(INVISIBLE_KEY).toSet()

    fun loadProbed(): Set<Long> = load() + loadInvisible()

    fun record(ids: Iterable<Long>) {
        val valid = ids.filter { it > 0 }
        if (valid.isEmpty()) return
        appendLru(valid, SEEN_KEY)
        remove(valid.toSet(), INVISIBLE_KEY)
    }

    fun recordInvisible(ids: Iterable<Long>) {
        val valid = ids.filter { it > 0 }
        if (valid.isEmpty()) return
        appendLru(valid, INVISIBLE_KEY)
        remove(valid.toSet(), SEEN_KEY)
    }

    fun clear(id: Long) {
        remove(setOf(id), SEEN_KEY)
        remove(setOf(id), INVISIBLE_KEY)
    }

    private fun loadIds(key: String): List<Long> =
        store.get(key).orEmpty().split(',').mapNotNull { it.trim().toLongOrNull() }.filter { it > 0 }

    private fun appendLru(newIds: List<Long>, key: String) {
        if (maxStoredIds <= 0) {
            store.set(key, null)
            return
        }
        val newSet = newIds.toSet()
        val ordered = LinkedHashSet<Long>()
        loadIds(key).filterNot { it in newSet }.forEach { ordered += it }
        newIds.forEach { ordered += it }
        val trimmed = ordered.toList().takeLast(maxStoredIds)
        store.set(key, trimmed.joinToString(","))
    }

    private fun remove(ids: Set<Long>, key: String) {
        if (ids.isEmpty() || store.get(key) == null) return
        val current = loadIds(key)
        val filtered = current.filterNot { it in ids }
        if (filtered.size == current.size) return
        store.set(key, filtered.joinToString(","))
    }
}
