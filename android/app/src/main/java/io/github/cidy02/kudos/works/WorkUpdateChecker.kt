package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.AO3AutomatedFeature
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.search.AO3WorkUpdateSearch
import io.github.cidy02.kudos.network.ao3.search.WorkUpdateSearchSeenStore
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.withAO3Feature
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.time.Duration
import java.time.Instant

/**
 * Polls AO3 for new chapters on the user's in-progress works, feeding Home's
 * "Recently Updated". Polite by design (Apple `WorkUpdateChecker`): only **WIP** works
 * (complete works can't gain chapters), serial, capped at [MAX_PER_PASS] works per Home
 * visit (most recently read first), batched into one `/works/search` request per 25
 * works (`feature=update-search`, falling back to per-work `feature=update-checks` reads
 * only for works search cannot see or batches whose search failed), spaced at least 3 s
 * apart by the client, and throttled per work every 6 hours.
 *
 * [searchBatch] is iOS's `searchBatch` seam: null reads every due work on its own (iOS
 * does the same when only `fetchTags` is injected). Production passes
 * [AO3WorkMetadataRepository.updateSearchPage].
 */
class WorkUpdateChecker(
    private val workRepository: WorkRepository,
    private val metadataRepository: AO3WorkMetadataRepository,
    private val clock: () -> Instant = { Instant.now() },
    private val searchBatch: (suspend (AO3WorkUpdateSearch.Batch, Int) -> AO3Result<AO3SearchPage>)? = null,
    private val seenStore: WorkUpdateSearchSeenStore = WorkUpdateSearchSeenStore()
) {
    /**
     * Re-checks the live AO3 chapter count for each eligible work, updating its stored
     * `chapters` (so `hasUpdate` reflects reality) and baselining `knownChapterCount` on
     * first sight. Failures are kept silent and retried after [MinInterval].
     */
    suspend fun checkForUpdates(among: List<SavedWork> = emptyList()) {
        val works = among.ifEmpty { workRepository.listSavedWorks() }
        val due = dueWorks(works, clock())
        if (due.isEmpty()) return

        val search = searchBatch
        if (search == null) {
            checkPerWork(due)
            return
        }

        val worksById = LinkedHashMap<Long, MutableList<SavedWork>>()
        for (work in due) {
            val id = ao3WorkId(work) ?: continue
            worksById.getOrPut(id) { mutableListOf() } += work
        }
        val candidates = due.mapNotNull { work ->
            ao3WorkId(work)?.let { AO3WorkUpdateSearch.Candidate(it, work.lastUpdateCheck) }
        }
        for (batch in AO3WorkUpdateSearch.batches(candidates, seenStore.loadProbed())) {
            if (!currentCoroutineContext().isActive) break
            if (processBatch(batch, worksById, search)) return
        }
    }

    /** True when the pass must stop (maintenance, 403, cancellation). */
    private suspend fun processBatch(
        batch: AO3WorkUpdateSearch.Batch,
        worksById: Map<Long, List<SavedWork>>,
        search: suspend (AO3WorkUpdateSearch.Batch, Int) -> AO3Result<AO3SearchPage>
    ): Boolean {
        // As iOS: the batch is re-formed with what search has learned in earlier batches.
        val candidates = batch.workIds.flatMap { id ->
            worksById[id].orEmpty().map { AO3WorkUpdateSearch.Candidate(id, it.lastUpdateCheck) }
        }
        val activeBatch = AO3WorkUpdateSearch.batches(candidates, seenStore.loadProbed()).firstOrNull()
            ?: return false

        return when (val outcome = runSearchBatch(activeBatch, search)) {
            SearchBatchOutcome.Stop -> true
            SearchBatchOutcome.Failed -> checkPerWork(activeBatch.workIds.flatMap { worksById[it].orEmpty() })
            is SearchBatchOutcome.Completed -> {
                val fallbackIds = applyBatchSearchResults(outcome.results, activeBatch, outcome.isTruncated, worksById)
                if (fallbackIds.isEmpty()) false
                else checkPerWork(fallbackIds.flatMap { worksById[it].orEmpty() })
            }
        }
    }

    private suspend fun applyBatchSearchResults(
        results: List<AO3WorkSummary>,
        batch: AO3WorkUpdateSearch.Batch,
        isTruncated: Boolean,
        worksById: Map<Long, List<SavedWork>>
    ): List<Long> {
        val resolution = AO3WorkUpdateSearch.resolve(batch, results, seenStore.load(), isTruncated)
        val fallbackSet = resolution.fallbackWorkIds.toSet()
        val unfiltered = AO3WorkUpdateSearch.filterDate(batch.sinceDate) == null
        val matchedSeenIds = mutableListOf<Long>()
        val invisibleIds = mutableListOf<Long>()
        val fallbackIds = mutableListOf<Long>()
        for (id in batch.workIds) {
            val summary = resolution.matched[id]
            if (summary != null) {
                if (summary.chapters.isBlank()) {
                    if (unfiltered && !isTruncated) invisibleIds += id
                    fallbackIds += id
                } else {
                    matchedSeenIds += id
                    for (work in worksById[id].orEmpty()) {
                        write(work) { current -> applyChapterUpdate(current, summary.chapters, clock()) }
                    }
                }
            } else if (id in fallbackSet) {
                if (unfiltered && !isTruncated) invisibleIds += id
                fallbackIds += id
            } else {
                // Search has returned this work before and says it has not changed since the filter date.
                for (work in worksById[id].orEmpty()) {
                    write(work) { current -> current.copy(lastUpdateCheck = clock()) }
                }
            }
        }
        if (matchedSeenIds.isNotEmpty()) seenStore.record(matchedSeenIds)
        if (invisibleIds.isNotEmpty()) seenStore.recordInvisible(invisibleIds)
        return fallbackIds
    }

    private sealed interface SearchBatchOutcome {
        data class Completed(val results: List<AO3WorkSummary>, val isTruncated: Boolean) : SearchBatchOutcome
        data object Failed : SearchBatchOutcome
        data object Stop : SearchBatchOutcome
    }

    private suspend fun runSearchBatch(
        batch: AO3WorkUpdateSearch.Batch,
        search: suspend (AO3WorkUpdateSearch.Batch, Int) -> AO3Result<AO3SearchPage>
    ): SearchBatchOutcome {
        val page1 = when (val result = search(batch, 1)) {
            is AO3Result.Failure ->
                return if (stopsThePass(result.error)) SearchBatchOutcome.Stop else SearchBatchOutcome.Failed
            is AO3Result.Success -> result.value
        }
        if (!currentCoroutineContext().isActive) return SearchBatchOutcome.Stop
        val results = page1.works.toMutableList()
        var isTruncated = false
        // AO3 serves 20 works a page while a batch holds up to 25 ids: read page 2 only
        // when more than one page matched and ids are still unseen.
        val matchedOnPage1 = page1.works.map { it.id }.toSet().intersect(batch.workIds.toSet())
        if (page1.totalPages > 1 && matchedOnPage1.size < batch.workIds.size) {
            when (val page2 = search(batch, 2)) {
                is AO3Result.Failure -> {
                    if (stopsThePass(page2.error)) return SearchBatchOutcome.Stop
                    isTruncated = true
                }
                is AO3Result.Success -> {
                    if (!currentCoroutineContext().isActive) return SearchBatchOutcome.Stop
                    results += page2.value.works
                    isTruncated = page1.totalPages > 2
                }
            }
        }
        return SearchBatchOutcome.Completed(results, isTruncated)
    }

    /** True when the pass must stop. Cancellation propagates, as before. */
    private suspend fun checkPerWork(works: List<SavedWork>): Boolean {
        for (work in works) {
            // Home's check is cancelled on leaving it: stop rather than stamp every remaining work.
            if (!currentCoroutineContext().isActive) return true
            val workId = ao3WorkId(work) ?: continue
            // Cancellation propagates: the sweep is not finished, and its caller must know it.
            val result = withAO3Feature(AO3AutomatedFeature.UpdateChecks) { metadataRepository.fetch(workId) }
            // As iOS: maintenance and 403 end the pass with nothing stamped, so the works are
            // checked again once AO3 is back instead of waiting out six hours.
            if (result is AO3Result.Failure && stopsThePass(result.error)) return true
            // iOS records a page with no tag groups at all (a locked work) as search-invisible.
            if (result is AO3Result.Success && result.value.isEmpty) seenStore.recordInvisible(listOf(workId))
            // A fetch that completed despite cancellation still owns this one result,
            // as on iOS. Never stamp a work the loop has not fetched.
            write(work) { current ->
                when (result) {
                    is AO3Result.Failure -> current.copy(lastUpdateCheck = clock())
                    is AO3Result.Success ->
                        if (result.value.chapters.isBlank()) current.copy(lastUpdateCheck = clock())
                        else applyChapterUpdate(current, result.value.chapters, clock())
                }
            }
        }
        return false
    }

    /**
     * Onto the work as it is now, not as the list had it when the check began: a reader
     * who opened it from Home meanwhile would lose their place (iOS edits the live record).
     */
    private suspend fun write(work: SavedWork, change: (SavedWork) -> SavedWork) {
        withContext(NonCancellable) {
            val current = workRepository.getWork(work.id)?.takeIf { !it.isDeleted } ?: return@withContext
            workRepository.upsert(change(current))
        }
    }

    companion object {
        /** Don't re-poll a work more often than this (Apple: 6 hours). */
        val MinInterval: Duration = Duration.ofHours(6)

        /**
         * Apple `WorkUpdateChecker.maxPerPass`: due works read on one Home pass; the rest
         * stay unstamped and are picked up on later passes.
         */
        const val MAX_PER_PASS = 15

        private fun stopsThePass(error: AO3Error): Boolean =
            error == AO3Error.Maintenance || error == AO3Error.Forbidden

        /** Apple `ao3WorkID(for:)`: the stored AO3 id, else the one in the source address. */
        fun ao3WorkId(work: SavedWork): Long? =
            work.ao3WorkID?.toLong()?.takeIf { it > 0 } ?: WorkTags.ao3WorkIdFromUrl(work.sourceUrl)

        fun shouldCheck(work: SavedWork, now: Instant = Instant.now()): Boolean {
            if (work.isComplete) return false
            if (work.sourceUrl.isBlank()) return false
            val last = work.lastUpdateCheck ?: return true
            return Duration.between(last, now) >= MinInterval
        }

        /**
         * Apple `WorkUpdateChecker.dueWorks`: works due a check that have an AO3 id, most
         * recently read first (never-read last, as Library's Last Read sort), at most
         * [MAX_PER_PASS].
         */
        fun dueWorks(works: List<SavedWork>, now: Instant = Instant.now()): List<SavedWork> =
            works.asSequence()
                .filter { shouldCheck(it, now) && ao3WorkId(it) != null }
                .sortedWith(compareBy(nullsLast(reverseOrder())) { it.lastReadDate })
                .take(MAX_PER_PASS)
                .toList()

        /**
         * Apply a freshly scraped chapters string: update `chapters`, baseline
         * `knownChapterCount` when null/0, stamp `lastUpdateCheck`.
         */
        fun applyChapterUpdate(
            work: SavedWork,
            chapters: String,
            now: Instant
        ): SavedWork {
            val withChapters = work.copy(chapters = chapters)
            val known = work.knownChapterCount
            val baselinedKnown = if (known == null || known == 0) {
                withChapters.postedChapterCount
            } else {
                known
            }
            return withChapters.copy(
                knownChapterCount = baselinedKnown,
                lastUpdateCheck = now
            )
        }
    }
}
