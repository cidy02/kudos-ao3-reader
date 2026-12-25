package io.github.cidy02.kudos.library

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.works.PreservationOutcome
import io.github.cidy02.kudos.works.WorkAvailabilityCheck
import io.github.cidy02.kudos.works.WorkImportResult
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.converters.EpubBuilder
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * iOS `PreservationAvailabilityTests` (T-684). AO3 has had EPUB downloads switched off since
 * 2026-12-04, and the download redirects to `/404`, which the client maps to
 * [AO3Error.NotFound]. Preservation used to read that as "the work is gone" and flag live works
 * with the Last Copy badge. These go through [WorkImporter.preserveQueuedWork] and
 * [ReadingQueueRepository.preserveSeries] with the download and the work page answered by a
 * fake, so nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class PreservationAvailabilityTest {
    private lateinit var database: KudosDatabase
    private lateinit var files: WorkFileStore
    private lateinit var works: WorkRepository
    private lateinit var queues: ReadingQueueRepository
    private val now = Instant.parse("2026-12-25T12:00:00Z")

    /** Answers the work page and the EPUB download per work id, and counts each. */
    private class Client : AO3Client {
        val pageAnswers = mutableMapOf<Long, AO3Error?>()
        val downloadAnswers = mutableMapOf<Long, AO3Error?>()
        val pageFetches = mutableListOf<Long>()
        val downloads = mutableListOf<Long>()
        /** When set, the anonymous page read starts and then waits here (cancellation tests). */
        var pageGate: CompletableDeferred<Unit>? = null
        val pageStarted = CompletableDeferred<Unit>()

        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
            val id = url.substringAfter("/works/").substringBefore('?').substringBefore('/').toLong()
            pageFetches += id
            pageStarted.complete(Unit)
            pageGate?.await()
            pageAnswers[id]?.let { return AO3Result.Failure(it) }
            return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(),
                "<html><body><h2 class=\"title heading\">Still Here</h2></body></html>"))
        }

        override suspend fun getBytes(url: String, headers: Map<String, String>): AO3Result<AO3BinaryResponse> {
            val id = url.substringAfter("/downloads/").substringBefore('/').toLong()
            downloads += id
            downloadAnswers[id]?.let { return AO3Result.Failure(it) }
            return AO3Result.Success(AO3BinaryResponse(url, 200,
                mapOf("Content-Type" to listOf("application/epub+zip")),
                EpubBuilder.buildEpub("Queued $id", "<p>A complete invented chapter.</p>")))
        }
    }

    private val client = Client()

    /** The reader's session: answers the work page read in it, per work id, and counts each. */
    private class Session : AO3AuthenticatedClient {
        val pageAnswers = mutableMapOf<Long, AO3Error?>()
        val pageFetches = mutableListOf<Long>()
        var fenced = false

        override fun username(): String = "Reader"
        override fun sessionGeneration(): Int = 1

        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
            val id = url.substringAfter("/works/").substringBefore('?').substringBefore('/').toLong()
            pageFetches += id
            // The session's own fence: signed out (or another account) while the read waited.
            if (fenced) throw CancellationException("The session changed")
            pageAnswers[id]?.let { return AO3Result.Failure(it) }
            return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(),
                "<html><body><h2 class=\"title heading\">Only For Members</h2></body></html>"))
        }

        override suspend fun postAuthenticated(
            url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> = throw AssertionError("Preservation wrote to AO3: $url")
    }

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries().build()
        files = WorkFileStore(Files.createTempDirectory("kudos-preservation-availability"))
        works = WorkRepository(database, files, clock = { now })
        queues = ReadingQueueRepository(database, epubOnDisk = files::workEpubExists)
    }

    @After fun tearDown() { database.close() }

    private fun importer(): WorkImporter = WorkImporter(
        works, AO3WorkMetadataRepository(client), AO3EpubDownloader(client), files,
        Files.createTempDirectory("kudos-preservation-cache").toFile()
    )

    private fun summary(id: Long, restricted: Boolean = false) = AO3WorkSummary(id, "Queued $id", listOf("Writer"),
        listOf("A Fandom"), "", emptyList(), emptyList(), isRestricted = restricted)

    /** A queued work with no file yet, so preservation goes to the download. */
    private suspend fun queuedWork(id: Long, flagged: Boolean = false): SavedWork {
        val work = works.upsert(SavedWork(title = "Queued $id", author = "Writer",
            sourceUrl = "https://archiveofourown.org/works/$id", ao3WorkID = id.toInt(),
            ao3Unavailable = flagged, lastModifiedAt = now.minusSeconds(3600)))
        queues.addToSavedForLater(work.id, enqueueMissingEpub = false)
        return works.getWork(work.id)!!
    }

    // A failed download is not a missing work

    /** iOS `downloadNotFoundWithALivePageKeepsTheWorkAvailable`. */
    @Test fun downloadNotFoundWithALivePageKeepsTheWorkAvailable() = runTest {
        val work = queuedWork(68_401)
        client.downloadAnswers[68_401] = AO3Error.NotFound

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.preservationBadge)
        assertEquals("failed", stored.epubPreservationStatusRaw)
        assertEquals(PreservationOutcome.DownloadUnavailable, result.preservation)
        assertEquals(listOf(68_401L), client.pageFetches)
        // The record's clock moves only when the flag changes.
        assertEquals(work.lastModifiedAt, stored.lastModifiedAt)
        assertEquals(now, stored.lastAvailabilityCheck)
        // Privacy: the line Work Detail shows names no work, so it is safe beside a concealed one.
        val message = PreservationOutcome.failureMessage(result.preservation)
        assertTrue(message.contains("still on AO3"))
        assertFalse(message.contains(work.title))
        assertEquals("AO3 didn't provide a download for this work. It's still on AO3.", message)
    }

    /** iOS `downloadNotFoundWithAMissingPageMarksTheWorkUnavailable`. */
    @Test fun downloadNotFoundWithAMissingPageMarksTheWorkUnavailable() = runTest {
        val work = queuedWork(68_402)
        client.downloadAnswers[68_402] = AO3Error.NotFound
        client.pageAnswers[68_402] = AO3Error.NotFound

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertTrue(stored.ao3Unavailable)
        assertEquals("failed", stored.epubPreservationStatusRaw)
        assertEquals(now, stored.lastAvailabilityCheck)
        assertEquals(now, stored.lastModifiedAt)
        assertFalse(stored.isDeleted)
        assertEquals(PreservationOutcome.NoLongerOnAO3, result.preservation)
        assertEquals("This work is no longer on AO3.", PreservationOutcome.failureMessage(result.preservation))
    }

    /** iOS `downloadNotFoundWithARateLimitedPageRecordsNothingAboutAvailability`. */
    @Test fun downloadNotFoundWithARateLimitedPageRecordsNothingAboutAvailability() = runTest {
        val work = queuedWork(68_403)
        client.downloadAnswers[68_403] = AO3Error.NotFound
        client.pageAnswers[68_403] = AO3Error.RateLimited(60_000)

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.lastAvailabilityCheck)
        assertEquals("failed", stored.epubPreservationStatusRaw)
        assertEquals(PreservationOutcome.Failed, result.preservation)
        assertEquals("The EPUB couldn't be preserved right now.", PreservationOutcome.failureMessage(result.preservation))
    }

    // Repairing works already flagged

    /** iOS `aFlaggedWorkWhosePageLoadsIsUnflaggedAndPreservedInTheSeriesRun`. */
    @Test fun aFlaggedWorkWhosePageLoadsIsUnflaggedAndPreservedInTheSeriesRun() = runTest {
        val work = works.upsert(SavedWork(title = "Queued 68404", author = "Writer",
            sourceUrl = "https://archiveofourown.org/works/68404", ao3WorkID = 68_404, ao3Unavailable = true))

        val result = queues.preserveSeries(listOf(summary(68_404)), null, importer(), pauseMillis = 0)

        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertEquals("preserved", stored.epubPreservationStatusRaw)
        assertTrue(stored.hasEpub)
        assertTrue(files.workEpubExists(work.id))
        assertEquals(1, result.preserved)
        assertEquals(0, result.unavailable)
        assertEquals(listOf(68_404L), client.pageFetches)
        assertEquals(listOf(68_404L), client.downloads)
    }

    /** iOS `aFlaggedWorkWhosePage404sStaysSkippedForOneRequest`. */
    @Test fun aFlaggedWorkWhosePage404sStaysSkippedForOneRequest() = runTest {
        val work = queuedWork(68_405, flagged = true)
        client.downloadAnswers[68_405] = AO3Error.NotFound
        client.pageAnswers[68_405] = AO3Error.NotFound

        val result = queues.preserveSeries(listOf(summary(68_405)), null, importer(), pauseMillis = 0)

        assertTrue(works.getWork(work.id)!!.ao3Unavailable)
        assertEquals(1, result.unavailable)
        assertEquals(1, result.completed)
        assertEquals(1, client.pageFetches.size + client.downloads.size)
        assertEquals(1, client.pageFetches.size)
    }

    /**
     * iOS `aDownloadThatFailsRightAfterTheRepairCheckDoesNotFetchThePageAgain`: the repaired
     * work's download still 404s (downloads are off): it counts as "not downloadable", stays
     * available, and costs one page fetch, not two.
     */
    @Test fun aDownloadThatFailsRightAfterTheRepairCheckDoesNotFetchThePageAgain() = runTest {
        val work = queuedWork(68_406, flagged = true)
        client.downloadAnswers[68_406] = AO3Error.NotFound

        val result = queues.preserveSeries(listOf(summary(68_406)), null, importer(), pauseMillis = 0)

        assertFalse(works.getWork(work.id)!!.ao3Unavailable)
        assertEquals(1, result.downloadUnavailable)
        assertEquals(0, result.unavailable)
        assertEquals(listOf("1 not downloadable from AO3"), result.summaryParts("preserved"))
        assertEquals(listOf(68_406L), client.pageFetches)
    }

    // Android's own readers of the flag

    /** Work Detail's Retry on a flagged work used to be refused at once; now the work heals. */
    @Test fun retryingAFlaggedWorkWhosePageLoadsClearsTheFlag() = runTest {
        val work = queuedWork(68_407, flagged = true)
        client.downloadAnswers[68_407] = AO3Error.NotFound

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.preservationBadge)
        assertEquals(now, stored.lastAvailabilityCheck)
        assertEquals(now, stored.lastModifiedAt)
        assertEquals(PreservationOutcome.DownloadUnavailable, result.preservation)
        assertEquals(PreservationOutcome.DOWNLOAD_UNAVAILABLE_MESSAGE, (result.error as AO3Error.Validation).message)
        assertEquals(listOf(68_407L), client.downloads)
        assertEquals(listOf(68_407L), client.pageFetches)
    }

    /** iOS `WorkAvailability.wasRecentlyConfirmedPresent`: a page proven present minutes ago stands in. */
    @Test fun aPageConfirmedPresentMinutesAgoIsNotFetchedAgain() = runTest {
        val queued = queuedWork(68_408)
        val work = works.upsert(queued.copy(lastAvailabilityCheck = now.minusSeconds(5 * 60)))
        client.downloadAnswers[68_408] = AO3Error.NotFound

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        assertEquals(PreservationOutcome.DownloadUnavailable, result.preservation)
        assertTrue(client.pageFetches.isEmpty())
        assertFalse(works.getWork(work.id)!!.ao3Unavailable)

        // Outside the ten-minute window the page is asked again.
        works.upsert(works.getWork(work.id)!!.copy(lastAvailabilityCheck = now.minusSeconds(11 * 60)))
        importer().preserveQueuedWork(works.getWork(work.id)!!)
        assertEquals(listOf(68_408L), client.pageFetches)
    }

    /** iOS downloads (WorkDownload, DownloadQueue) never set the flag; Android's did on any 404. */
    @Test fun anOrdinaryDownload404NeitherFlagsTheWorkNorReadsItsPage() = runTest {
        val work = works.upsert(SavedWork(title = "Kept", author = "Writer", isSaved = true,
            sourceUrl = "https://archiveofourown.org/works/68409", ao3WorkID = 68_409))
        client.downloadAnswers[68_409] = AO3Error.NotFound

        val result = importer().downloadExisting(work) as WorkImportResult.Failure

        assertEquals(AO3Error.NotFound, result.error)
        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.lastAvailabilityCheck)
        assertTrue(client.pageFetches.isEmpty())
    }

    /** A successful preservation stamps the check, as iOS `preserve` does. */
    @Test fun aPreservedDownloadStampsTheAvailabilityCheck() = runTest {
        val work = queuedWork(68_410)

        val result = importer().preserveQueuedWork(work)

        assertTrue(result is WorkImportResult.Success)
        val stored = works.getWork(work.id)!!
        assertEquals("preserved", stored.epubPreservationStatusRaw)
        assertEquals(now, stored.lastAvailabilityCheck)
        assertTrue(client.pageFetches.isEmpty())
    }

    /** iOS `WorkAvailability.confirm`: no request for a work in Recently Deleted or without an AO3 id. */
    @Test fun confirmMakesNoRequestForADeletedOrUnidentifiedWork() = runTest {
        val deleted = works.upsert(SavedWork(title = "Gone here", author = "Writer",
            sourceUrl = "https://archiveofourown.org/works/68411", ao3WorkID = 68_411))
        works.softDelete(deleted.id)
        val local = works.upsert(SavedWork(title = "Imported", author = "Writer", sourceUrl = ""))
        val check = importer().availability

        assertEquals(WorkAvailabilityCheck.Verdict.Unchecked, check.confirm(deleted.id))
        assertEquals(WorkAvailabilityCheck.Verdict.Unchecked, check.confirm(local.id))
        assertTrue(client.pageFetches.isEmpty())
    }

    /** iOS `confirm` sets `ao3WorkID` from the source address; Android writes it with the answer. */
    @Test fun confirmRecordsTheIdReadFromTheSourceAddress() = runTest {
        val work = works.upsert(SavedWork(title = "Address only", author = "Writer",
            sourceUrl = "https://archiveofourown.org/works/68412", ao3Unavailable = true))

        assertEquals(WorkAvailabilityCheck.Verdict.Present, importer().availability.confirm(work.id))

        val stored = works.getWork(work.id)!!
        assertEquals(68_412, stored.ao3WorkID)
        assertFalse(stored.ao3Unavailable)
        assertNotNull(stored.lastAvailabilityCheck)
    }

    // Fix round 1: restricted works, the signed-in check, and cancellation

    /** Anonymously AO3 sends a restricted work's page to sign-in: that says nothing either way. */
    @Test fun aSignInRedirectForTheWorkPageIsInconclusiveAndRecordsNothing() = runTest {
        val work = queuedWork(68_413, flagged = true)
        client.downloadAnswers[68_413] = AO3Error.NotFound
        client.pageAnswers[68_413] = AO3Error.AuthenticationRequired

        val result = importer().preserveQueuedWork(work) as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertTrue(stored.ao3Unavailable)
        assertNull(stored.lastAvailabilityCheck)
        assertEquals(work.lastModifiedAt, stored.lastModifiedAt)
        assertEquals("failed", stored.epubPreservationStatusRaw)
        assertEquals(PreservationOutcome.Failed, result.preservation)
        assertEquals(AO3Error.NotFound, result.error)
        assertEquals(listOf(68_413L), client.pageFetches)
    }

    /**
     * Review P2-1: a flagged restricted work in a series run used to cost one anonymous page read
     * per run (certain to bounce to sign-in) and a pause. Now it is counted with no request.
     */
    @Test fun aFlaggedRestrictedWorkInASeriesRunMakesNoAnonymousRead() = runTest {
        val restricted = queuedWork(68_414, flagged = true)
        val open = works.upsert(SavedWork(title = "Queued 68415", author = "Writer",
            sourceUrl = "https://archiveofourown.org/works/68415", ao3WorkID = 68_415, ao3Unavailable = true))

        val result = queues.preserveSeries(listOf(summary(68_414, restricted = true), summary(68_415)), null,
            importer(), pauseMillis = 0)

        assertTrue(works.getWork(restricted.id)!!.ao3Unavailable)
        assertNull(works.getWork(restricted.id)!!.lastAvailabilityCheck)
        assertEquals(1, result.unavailable)
        assertEquals(1, result.preserved)
        assertEquals(2, result.completed)
        // Only the public work's page and download; nothing at all for the restricted one.
        assertEquals(listOf(68_415L), client.pageFetches)
        assertEquals(listOf(68_415L), client.downloads)
        assertFalse(works.getWork(open.id)!!.ao3Unavailable)
    }

    /**
     * iOS heals a restricted work wrongly flagged (its anonymous read lands on a 200 sign-in page,
     * and Refresh Metadata reads signed in). Android reads the page in the reader's session, from
     * a page the reader opened: one request, no download (the anonymous download can't serve it).
     */
    @Test fun aSignedInCheckHealsAFlaggedRestrictedWorkWithOneRead() = runTest {
        val work = queuedWork(68_416, flagged = true)
        val session = Session()

        val result = importer().preserveQueuedWork(work, allowDownload = false, signedIn = session)
            as WorkImportResult.Failure

        val stored = works.getWork(work.id)!!
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.preservationBadge)
        assertEquals(now, stored.lastAvailabilityCheck)
        assertEquals(now, stored.lastModifiedAt)
        assertEquals("failed", stored.epubPreservationStatusRaw)
        assertEquals(PreservationOutcome.DownloadUnavailable, result.preservation)
        assertEquals(PreservationOutcome.DOWNLOAD_UNAVAILABLE_MESSAGE, (result.error as AO3Error.Validation).message)
        assertEquals(listOf(68_416L), session.pageFetches)
        assertTrue(client.pageFetches.isEmpty())
        assertTrue(client.downloads.isEmpty())
    }

    /** In the session a 404 is still a missing work, and a sign-in redirect (expired) says nothing. */
    @Test fun aSignedInCheckKeepsTheRulesFor404AndSignIn() = runTest {
        val gone = queuedWork(68_417, flagged = true)
        val expired = queuedWork(68_418, flagged = true)
        val session = Session().apply {
            pageAnswers[68_417] = AO3Error.NotFound
            pageAnswers[68_418] = AO3Error.AuthenticationRequired
        }

        val deleted = importer().preserveQueuedWork(gone, allowDownload = false, signedIn = session)
            as WorkImportResult.Failure
        val unknown = importer().preserveQueuedWork(expired, allowDownload = false, signedIn = session)
            as WorkImportResult.Failure

        assertEquals(PreservationOutcome.NoLongerOnAO3, deleted.preservation)
        assertTrue(works.getWork(gone.id)!!.ao3Unavailable)
        assertEquals(now, works.getWork(gone.id)!!.lastAvailabilityCheck)
        assertEquals(PreservationOutcome.Failed, unknown.preservation)
        assertEquals(AO3Error.AuthenticationRequired, unknown.error)
        assertTrue(works.getWork(expired.id)!!.ao3Unavailable)
        assertNull(works.getWork(expired.id)!!.lastAvailabilityCheck)
        assertEquals(listOf(68_417L, 68_418L), session.pageFetches)
        assertTrue(client.pageFetches.isEmpty() && client.downloads.isEmpty())
    }

    /** Signed out nothing changes: a restricted work's known refusal is not attempted. */
    @Test fun aRestrictedWorkMakesNoRequestSignedOutOrWhenNotFlagged() = runTest {
        val flagged = queuedWork(68_419, flagged = true)
        val clear = queuedWork(68_420)
        val session = Session()

        val signedOut = importer().preserveQueuedWork(flagged, allowDownload = false) as WorkImportResult.Failure
        val notFlagged = importer().preserveQueuedWork(clear, allowDownload = false, signedIn = session)
            as WorkImportResult.Failure

        assertEquals(PreservationOutcome.Failed, signedOut.preservation)
        assertEquals(AO3Error.AuthenticationRequired, signedOut.error)
        assertTrue(works.getWork(flagged.id)!!.ao3Unavailable)
        assertEquals(PreservationOutcome.Failed, notFlagged.preservation)
        assertTrue(session.pageFetches.isEmpty())
        assertTrue(client.pageFetches.isEmpty() && client.downloads.isEmpty())
    }

    /** Retry from Work Detail, signed in: the download stays anonymous, the page is read in the session. */
    @Test fun aSignedInRetryReadsTheWorkPageInTheSession() = runTest {
        val work = queuedWork(68_421, flagged = true)
        client.downloadAnswers[68_421] = AO3Error.NotFound
        val session = Session()

        val result = importer().preserveQueuedWork(work, signedIn = session) as WorkImportResult.Failure

        assertEquals(PreservationOutcome.DownloadUnavailable, result.preservation)
        assertFalse(works.getWork(work.id)!!.ao3Unavailable)
        assertEquals(listOf(68_421L), client.downloads)
        assertEquals(listOf(68_421L), session.pageFetches)
        assertTrue(client.pageFetches.isEmpty())
    }

    /** A session that changed while AO3 answered: inconclusive, nothing recorded, the caller goes on. */
    @Test fun aSessionChangeDuringTheSignedInCheckIsInconclusive() = runTest {
        val work = queuedWork(68_422, flagged = true)
        val session = Session().apply { fenced = true }

        val result = importer().preserveQueuedWork(work, allowDownload = false, signedIn = session)
            as WorkImportResult.Failure

        assertEquals(PreservationOutcome.Failed, result.preservation)
        val stored = works.getWork(work.id)!!
        assertTrue(stored.ao3Unavailable)
        assertNull(stored.lastAvailabilityCheck)
        assertEquals(listOf(68_422L), session.pageFetches)
    }

    /** Decision 2: cancelling during the check propagates; the work is left queued, its flag untouched. */
    @Test fun cancellationDuringTheCheckPropagates() = runTest {
        val work = queuedWork(68_423)
        client.downloadAnswers[68_423] = AO3Error.NotFound
        client.pageGate = CompletableDeferred()
        var finished = false

        val job = launch {
            importer().preserveQueuedWork(work)
            finished = true
        }
        client.pageStarted.await()
        job.cancel()
        job.join()

        assertTrue(job.isCancelled)
        assertFalse(finished)
        val stored = works.getWork(work.id)!!
        assertEquals("queued", stored.epubPreservationStatusRaw)
        assertFalse(stored.ao3Unavailable)
        assertNull(stored.lastAvailabilityCheck)
        assertEquals(listOf(68_423L), client.pageFetches)
    }

    /** A series run cancelled during a flagged work's check counts the rest cancelled, not failed. */
    @Test fun cancellationDuringTheSeriesCheckCountsTheRunCancelled() = runTest {
        val work = queuedWork(68_424, flagged = true)
        client.pageGate = CompletableDeferred()
        var last: SeriesPreservationResult? = null

        val job = launch {
            queues.preserveSeries(listOf(summary(68_424), summary(68_425)), null, importer(), pauseMillis = 0,
                progress = { last = it })
        }
        client.pageStarted.await()
        job.cancel()
        job.join()

        val counted = last!!
        assertEquals(2, counted.cancelled)
        assertEquals(0, counted.failed)
        assertEquals(0, counted.unavailable)
        assertTrue(works.getWork(work.id)!!.ao3Unavailable)
        assertNull(works.getWork(work.id)!!.lastAvailabilityCheck)
        assertTrue(client.downloads.isEmpty())
    }
}
