package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import java.time.Duration
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.time.Instant

/**
 * How one queue preservation ended (iOS `ReadingQueueService.PreservationOutcome`, T-684). It
 * exists so a run can say *why* a work wasn't preserved. Android has no "not queued" case:
 * [WorkImporter.preserveQueuedWork] does not check the queue flag itself.
 */
enum class PreservationOutcome {
    Preserved,
    Failed,

    /**
     * AO3 served no EPUB, but the work page loads: the work is still there (AO3 has had
     * downloads switched off since 2026-12-04).
     */
    DownloadUnavailable,

    /** AO3 answered 404 for the work page itself. */
    NoLongerOnAO3;

    companion object {
        const val DOWNLOAD_UNAVAILABLE_MESSAGE = "AO3 didn't provide a download for this work. It's still on AO3."
        const val NO_LONGER_ON_AO3_MESSAGE = "This work is no longer on AO3."
        const val FAILED_MESSAGE = "The EPUB couldn't be preserved right now."

        /**
         * iOS `ReadingQueueService.preservationFailureMessage(for:)`: Work Detail's line when a
         * retried preservation didn't produce a file. Names no work, so it is safe beside a
         * concealed one.
         */
        fun failureMessage(outcome: PreservationOutcome): String = when (outcome) {
            DownloadUnavailable -> DOWNLOAD_UNAVAILABLE_MESSAGE
            NoLongerOnAO3 -> NO_LONGER_ON_AO3_MESSAGE
            Preserved, Failed -> FAILED_MESSAGE
        }
    }
}

/**
 * iOS `WorkAvailability.confirm` / `record` / `wasRecentlyConfirmedPresent` (T-684): one
 * work-page read that says whether a work is still on AO3, and the only answer that may mark a
 * work gone.
 *
 * AO3 turned EPUB downloads off on 2026-12-04, and the download now redirects to `/404`
 * (otwarchive `spec/controllers/downloads_controller_spec.rb` @212662125, lines 9-22). The
 * client follows the redirect and maps the 404 it lands on to [AO3Error.NotFound], so a failed
 * download is no evidence that the work is gone; preservation asks the work page through here
 * before recording anything about availability.
 *
 * [fetchPage] is the work-page read, injectable so tests never reach AO3: anonymous
 * (`AO3WorkMetadataRepository.fetch`, the paced client) when its session is null, else
 * `AO3WorkMetadataRepository.fetchSignedIn` in that session (the same paced client, with the
 * session's cookie).
 */
class WorkAvailabilityCheck(
    private val workRepository: WorkRepository,
    private val fetchPage: suspend (Long, AO3AuthenticatedClient?) -> AO3Result<*>
) {
    /**
     * What one work-page fetch said. [Inconclusive] covers a timeout, a 429, AO3 maintenance, a
     * sign-in wall or a parse failure; [Unchecked] means no request was made (no AO3 identity,
     * or the work went away before the answer came back).
     */
    enum class Verdict { Present, Deleted, Inconclusive, Unchecked }

    /**
     * At most one request. A present page clears a wrongly set flag; only a 404 sets it; any
     * other failure records nothing, not even the check's date, so the work still reads as
     * unchecked. Cancellation propagates (iOS folds it into "inconclusive"; a coroutine must not
     * swallow it, and every caller already handles it).
     *
     * [signedIn] reads the page in the reader's session instead of anonymously: same one
     * request, through the same pacer. Only a page the reader opened passes one (Work Detail's
     * Save for Later, Add to Queue and Retry, as iOS `WorkMetadataRefresh` reads signed in);
     * the series run never does (docs/AO3_NETWORKING_POLICY.md, no authenticated bulk read).
     * Anonymously AO3 sends a restricted work to sign-in, which says nothing, so without a
     * session a restricted work wrongly flagged can never be confirmed present. A sign-in
     * redirect in the session (it expired) is inconclusive too, and a session that changed while
     * AO3 answered ends the check as inconclusive, not as a cancellation of the caller.
     */
    suspend fun confirm(workId: String, signedIn: AO3AuthenticatedClient? = null): Verdict {
        val work = workRepository.getWork(workId)?.takeIf { !it.isDeleted } ?: return Verdict.Unchecked
        val ao3Id = WorkIdentityIndex.ao3WorkId(work) ?: return Verdict.Unchecked
        val recoveredId = ao3Id.takeIf { it in 1..Int.MAX_VALUE.toLong() }?.toInt()
        val result = try {
            fetchPage(ao3Id, signedIn)
        } catch (fenced: CancellationException) {
            // The caller cancelled: propagate. Otherwise the session's own fence (sign-out or
            // another account while the read waited) threw; that answer belongs to no one.
            currentCoroutineContext().ensureActive()
            if (signedIn == null) throw fenced
            null
        }
        val verdict = when {
            result is AO3Result.Success -> Verdict.Present
            result is AO3Result.Failure && result.error == AO3Error.NotFound -> Verdict.Deleted
            else -> Verdict.Inconclusive
        }
        // Read again after the request: a place read or a favourite set while AO3 answered
        // must not be written back over, and a work deleted meanwhile is left alone.
        val current = workRepository.getWork(workId)?.takeIf { !it.isDeleted } ?: return Verdict.Unchecked
        val recordsId = current.ao3WorkID == null && recoveredId != null
        if (verdict == Verdict.Inconclusive && !recordsId) return verdict
        workRepository.rewriteFresh(workId) { fresh ->
            val withId = if (fresh.ao3WorkID == null && recoveredId != null) fresh.copy(ao3WorkID = recoveredId) else fresh
            if (verdict == Verdict.Inconclusive) withId else record(withId, gone = verdict == Verdict.Deleted)
        }
        return verdict
    }

    /**
     * iOS `WorkAvailability.record`: kept separate so the reverse transition is impossible to
     * forget. A work that reappears on AO3 (or was flagged by a download 404 alone) loses the
     * flag, or `needsAO3Refresh` keeps returning false and the work is stuck as "deleted".
     * The record's clock moves only when the flag changes, as iOS `markModified`.
     */
    private fun record(work: io.github.cidy02.kudos.core.model.SavedWork, gone: Boolean) =
        workRepository.currentInstant().let { now ->
            work.copy(
                ao3Unavailable = gone,
                lastAvailabilityCheck = now,
                lastModifiedAt = if (work.ao3Unavailable != gone) now else work.lastModifiedAt
            )
        }

    companion object {
        /**
         * How long a confirmed-present answer stands in for a fresh check. The series run
         * confirms a flagged work and then preserves it; without this the download's 404 would
         * fetch the same page a second time a moment later.
         */
        val RECENT_CHECK_WINDOW: Duration = Duration.ofMinutes(10)

        /** True when this work's page was proven present within [RECENT_CHECK_WINDOW]. */
        fun wasRecentlyConfirmedPresent(work: io.github.cidy02.kudos.core.model.SavedWork, now: Instant): Boolean {
            if (work.ao3Unavailable) return false
            val checked = work.lastAvailabilityCheck ?: return false
            return Duration.between(checked, now) < RECENT_CHECK_WINDOW
        }
    }
}
