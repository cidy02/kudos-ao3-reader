package io.github.cidy02.kudos.works

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.testing.IdlingRoomExecutor
import io.github.cidy02.kudos.testing.onExecutor
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import java.nio.file.Paths
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * PRES-1 review P3-3: Work Detail's own preservation actions on a work flagged by a download 404
 * alone (iOS `addToSavedForLater`, `addAndPreserve`, `retryPreservation`, T-684). Before PRES-1
 * Save for Later and Add to Queue skipped a flagged work and Retry refused it; now each tries it,
 * the download's 404 asks the work page once, and a page that loads clears the flag. Every AO3
 * answer is a fake; nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class WorkDetailFlaggedPreservationTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule val folder = TemporaryFolder()
    private lateinit var database: KudosDatabase
    private lateinit var queues: ReadingQueueRepository
    private lateinit var works: WorkRepository
    private lateinit var flagged: SavedWork
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val chrome = PushedShellChrome()
    private val pageReads = CopyOnWriteArrayList<String>()
    private val signedInReads = CopyOnWriteArrayList<String>()
    private val downloads = CopyOnWriteArrayList<String>()
    private val roomExecutor = IdlingRoomExecutor()
    private var showing by mutableStateOf(true)

    private val page = "<html><body><h2 class=\"title heading\">Still Here</h2></body></html>"

    /** The reader's session: a work page read in it loads. */
    private inner class Session : AO3AuthenticatedClient {
        override fun username(): String = "Reader"
        override fun sessionGeneration(): Int = 1
        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
            signedInReads += url
            return if (url.contains("/works/")) AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), page))
            else AO3Result.Failure(AO3Error.NotFound)
        }
        override suspend fun postAuthenticated(
            url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> = throw AssertionError("Work Detail wrote to AO3: $url")
    }

    private fun open(id: Long, queued: Boolean = false, signedIn: Boolean = false) = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries()
            .onExecutor(roomExecutor).build()
        compose.registerIdlingResource(roomExecutor)
        val files = WorkFileStore(Paths.get(folder.root.absolutePath, "works"))
        works = WorkRepository(database, files)
        queues = ReadingQueueRepository(database, epubOnDisk = files::workEpubExists,
            enqueueDownloads = { throw AssertionError("Preservation used the background queue") })
        // Flagged by an older build's download 404; no file yet, so preservation goes to the download.
        flagged = works.upsert(SavedWork(title = "Flagged $id", author = "Writer", isSaved = true,
            sourceUrl = "https://archiveofourown.org/works/$id", ao3WorkID = id.toInt(), ao3Unavailable = true,
            isQueuedForLater = queued, epubPreservationStatusRaw = if (queued) "failed" else null,
            dateAdded = java.time.Instant.ofEpochMilli(1000)))
        if (queued) queues.addToSavedForLater(flagged.id, enqueueMissingEpub = false)
        val client = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                pageReads += url
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), page))
            }
            // AO3 has had downloads off since 2026-12-04: the EPUB redirects to /404.
            override suspend fun getBytes(url: String, headers: Map<String, String>): AO3Result<AO3BinaryResponse> {
                downloads += url
                return AO3Result.Failure(AO3Error.NotFound)
            }
        }
        val series = AO3SeriesRepository(client)
        val metadata = AO3WorkMetadataRepository(client)
        val importer = WorkImporter(works, metadata, AO3EpubDownloader(client), files, context.cacheDir)
        val downloadQueue = DownloadQueue(importer, works, series, scope)
        val auth = MutableStateFlow<AO3AuthState>(if (signedIn) AO3AuthState.SignedIn("Reader") else AO3AuthState.SignedOut)
        val session = Session()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                    if (showing) Column {
                        Row { chrome.trailingContent?.invoke(this) }
                        WorkDetailScreen(WorkDetailSource.LocalWork(flagged.id), works, importer, downloadQueue,
                            AO3WriteRepository(session), queues, metadataRepository = metadata,
                            seriesRepository = series, onLogin = { throw AssertionError("Opened login") },
                            onOpenComments = {}, onOpenReader = { true }, authState = auth,
                            signedInClient = session)
                    }
                }
            }
        }
    }

    private fun workPage(id: Long) = "/works/$id?"
    private fun stored() = runBlocking { works.getWork(flagged.id)!! }
    private fun awaitHealed() {
        compose.waitUntil(15_000) { !stored().ao3Unavailable }
        compose.waitForIdle()
    }
    private fun openMenu() {
        compose.waitUntil(15_000) { compose.onAllNodesWithContentDescription("More actions").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("More actions").performClick()
    }

    @After fun close() {
        // The screen goes first, and every read it started finishes, before the database closes.
        if (::database.isInitialized) {
            compose.runOnIdle { showing = false }
            compose.waitForIdle()
        }
        scope.cancel()
        if (::database.isInitialized) database.close()
        roomExecutor.shutdown()
    }

    /** iOS `addToSavedForLater` has no flag guard; Android's skipped the flagged work. */
    @Test fun saveForLaterTriesAFlaggedWorkAndItsLivePageClearsTheFlag() {
        open(7_001)
        openMenu()
        compose.onNodeWithText("Save for Later").performClick()

        awaitHealed()
        assertEquals(1, downloads.count { it.contains("/downloads/7001/") })
        assertEquals(1, pageReads.count { it.contains(workPage(7_001)) })
        assertEquals("failed", stored().epubPreservationStatusRaw)
    }

    /** iOS `addAndPreserve` has no flag guard either. */
    @Test fun addToQueueTriesAFlaggedWorkAndItsLivePageClearsTheFlag() {
        open(7_002)
        runBlocking { queues.createQueue("Parity queue") }
        openMenu()
        compose.onNode(hasText("Add to Queue") or hasText("In 1 Queue")).performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Parity queue").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Parity queue").performClick()

        awaitHealed()
        assertEquals(1, downloads.count { it.contains("/downloads/7002/") })
        assertEquals(1, pageReads.count { it.contains(workPage(7_002)) })
    }

    /**
     * Fix round 1: Retry reads the row as it is now and, signed in, asks the work page in the
     * reader's session (iOS reads signed in for Refresh Metadata; a restricted work flagged
     * wrongly can heal only that way on Android). The download itself stays anonymous.
     */
    @Test fun retrySignedInReadsTheWorkPageInTheSessionAndHeals() {
        open(7_003, queued = true, signedIn = true)
        compose.waitUntil(15_000) { compose.onAllNodesWithContentDescription("More actions").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("My copy, Private to this device").performScrollTo().performClick()
        compose.onNode(hasText("Storage and History") or
            androidx.compose.ui.test.hasContentDescription("Storage and History", substring = true))
            .performScrollTo().performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText("Retry Queue Preservation").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        // Signed in, opening the page already read it once for Subscribe/Bookmark (unchanged).
        val before = signedInReads.count { it.contains(workPage(7_003)) }
        compose.onNodeWithText("Retry Queue Preservation").performScrollTo().performClick()

        awaitHealed()
        assertEquals(1, downloads.count { it.contains("/downloads/7003/") })
        assertEquals(before + 1, signedInReads.count { it.contains(workPage(7_003)) })
        assertTrue(pageReads.none { it.contains(workPage(7_003)) })
    }
}
