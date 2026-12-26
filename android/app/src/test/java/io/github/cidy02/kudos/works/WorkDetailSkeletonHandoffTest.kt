package io.github.cidy02.kudos.works

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3PacingWaitHub
import io.github.cidy02.kudos.network.ao3.AO3PacingWaitScope
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.ui.subject.LoadingHandoffPhase
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * WORK-16 (iOS T-SKEL, T-689): a work link's read shows Work Detail's skeleton, and the
 * "Waiting on AO3…" line only while that read itself waits in the pacer. The pacer wait is played
 * by the fake through the shared hub, scoped to the token the screen gave the read; nothing
 * reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1200dp")
class WorkDetailSkeletonHandoffTest {
    @get:Rule val compose = createComposeRule()

    private val offline = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
            error("Unexpected network request: $url")
    }

    /** Holds each read until [release]; while [pacing], the read's own token is held as a pacer wait. */
    private inner class GatedMetadata(private val pacing: Boolean) : AO3WorkMetadataRepository(offline) {
        val release = CompletableDeferred<Unit>()
        var token: Long? = null
        override suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> = fetchSignedIn(workId, null)
        override suspend fun fetchSignedIn(workId: Long, session: AO3AuthenticatedClient?): AO3Result<AO3WorkMetadata> {
            val scoped = currentCoroutineContext()[AO3PacingWaitScope]?.token
            token = scoped
            if (pacing) AO3PacingWaitHub.shared.beginWait(scoped, null)
            try {
                release.await()
            } finally {
                if (pacing) AO3PacingWaitHub.shared.endWait(scoped, null)
            }
            return AO3Result.Failure(AO3Error.NotFound)
        }
    }

    private fun withLanding(metadata: GatedMetadata, block: () -> Unit) {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries().build()
        val store = WorkFileStore(java.nio.file.Files.createTempDirectory("kudos-skeleton").toFile().toPath())
        val repository = WorkRepository(database, store)
        val importer = WorkImporter(repository, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline),
            store, context.cacheDir)
        val series = AO3SeriesRepository(offline)
        val chrome = PushedShellChrome()
        var showing by mutableStateOf(true)
        try {
            compose.setContent {
                MaterialTheme {
                    CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                        if (showing) Column {
                            Row { chrome.trailingContent?.invoke(this) }
                            WorkDetailScreen(
                                source = WorkDetailSource.Ao3WorkId(4242),
                                workRepository = repository,
                                workImporter = importer,
                                downloadQueue = DownloadQueue(importer, repository, series),
                                writeRepository = AO3WriteRepository(NoSession),
                                readingQueueRepository = ReadingQueueRepository(database),
                                metadataRepository = metadata,
                                seriesRepository = series,
                                onLogin = {},
                                onOpenComments = {},
                                onOpenReader = { true },
                                authState = MutableStateFlow(AO3AuthState.SignedOut),
                                authGeneration = MutableStateFlow(0)
                            )
                        }
                    }
                }
            }
            block()
        } finally {
            if (!metadata.release.isCompleted) metadata.release.complete(Unit)
            compose.runOnIdle { showing = false }
            compose.waitForIdle()
            database.close()
        }
    }

    private object NoSession : AO3AuthenticatedClient {
        override fun username(): String? = null
        override fun sessionGeneration(): Int = 0
        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> = error("Unexpected read: $url")
        override suspend fun postAuthenticated(
            url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> = error("Unexpected write: $url")
    }

    private fun described(label: String) =
        compose.onAllNodesWithContentDescription(label).fetchSemanticsNodes().isNotEmpty()

    private fun awaitDescribed(label: String) = compose.waitUntil(5_000) { described(label) }

    /** iOS pacingHoldShowsTheWaitingLineAndASlowLocalLoadDoesNot, on the screen. */
    @Test fun aReadWaitingInThePacerSaysSoAndTheErrorArrivesThroughTheFade() {
        val metadata = GatedMetadata(pacing = true)
        withLanding(metadata) {
            awaitDescribed("Loading Work. Waiting on AO3.")
            // The read was scoped to this screen's own token.
            assertNotNull(metadata.token)
            compose.runOnIdle { metadata.release.complete(Unit) }
            compose.waitUntil(5_000) {
                compose.onAllNodesWithText("Work Not Found").fetchSemanticsNodes().isNotEmpty()
            }
            // The skeleton leaves once the fade has drawn the error.
            compose.waitUntil(5_000) { !described("Loading Work. Waiting on AO3.") && !described("Loading Work") }
        }
    }

    @Test fun aSlowReadThatIsNotPacedShowsTheSkeletonWithoutTheLine() {
        val metadata = GatedMetadata(pacing = false)
        withLanding(metadata) {
            awaitDescribed("Loading Work")
            compose.mainClock.advanceTimeBy(500)
            assertEquals(false, described("Loading Work. Waiting on AO3."))
            compose.runOnIdle { metadata.release.complete(Unit) }
            compose.waitUntil(5_000) {
                compose.onAllNodesWithText("Work Not Found").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }

    /** iOS linkedLandingPhaseMatchesWhatTheScreenPasses. */
    @Test fun thePhaseIsWhatTheScreenHasInHand() {
        assertEquals(LoadingHandoffPhase.Loading, WorkDetailHandoff.phase(loading = true, failed = false))
        assertEquals(LoadingHandoffPhase.Loading, WorkDetailHandoff.phase(loading = true, failed = true))
        assertEquals(LoadingHandoffPhase.Failed, WorkDetailHandoff.phase(loading = false, failed = true))
        assertEquals(LoadingHandoffPhase.Loaded, WorkDetailHandoff.phase(loading = false, failed = false))
        assertEquals("Work", WorkDetailHandoff.SECTION_NAME)
    }
}
