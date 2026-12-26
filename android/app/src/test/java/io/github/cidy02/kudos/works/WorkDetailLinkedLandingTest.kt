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
import androidx.compose.ui.test.filterToOne
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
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
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import java.util.Collections
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * WORK-4: a work link that can't be read lands on iOS `LinkedWorkLandingView`'s states
 * (Log In to AO3, Retry, Close). Every AO3 answer is a fake; nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1200dp")
class WorkDetailLinkedLandingTest {
    @get:Rule val compose = createComposeRule()

    private val offline = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
            error("Unexpected network request: $url")
    }

    /** Answers each read with the next queued error, and records whether it had a session. */
    private inner class FakeMetadata(vararg answers: AO3Error) : AO3WorkMetadataRepository(offline) {
        private val queue = ArrayDeque(answers.toList())
        val sessions: MutableList<Boolean> = Collections.synchronizedList(mutableListOf())
        override suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> = fetchSignedIn(workId, null)
        override suspend fun fetchSignedIn(workId: Long, session: AO3AuthenticatedClient?): AO3Result<AO3WorkMetadata> {
            sessions += session != null
            return AO3Result.Failure(queue.removeFirstOrNull() ?: AO3Error.NotFound)
        }
    }

    private class Session : AO3AuthenticatedClient {
        override fun username(): String = "Reader"
        override fun sessionGeneration(): Int = 1
        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> = error("Unexpected read: $url")
        override suspend fun postAuthenticated(
            url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> = error("Unexpected write: $url")
    }

    private class Calls {
        var logins = 0
        var closes = 0
    }

    private fun withLanding(
        metadata: FakeMetadata,
        auth: MutableStateFlow<AO3AuthState>,
        generation: MutableStateFlow<Int> = MutableStateFlow(0),
        block: (Calls) -> Unit
    ) {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries().build()
        val store = WorkFileStore(java.nio.file.Files.createTempDirectory("kudos-landing").toFile().toPath())
        val repository = WorkRepository(database, store)
        val importer = WorkImporter(repository, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline),
            store, context.cacheDir)
        val series = AO3SeriesRepository(offline)
        val chrome = PushedShellChrome()
        val calls = Calls()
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
                                writeRepository = AO3WriteRepository(Session()),
                                readingQueueRepository = ReadingQueueRepository(database),
                                metadataRepository = metadata,
                                seriesRepository = series,
                                onLogin = { calls.logins++ },
                                onOpenComments = {},
                                onOpenReader = { true },
                                onDismiss = { calls.closes++ },
                                linkedChapterId = 77,
                                authState = auth,
                                authGeneration = generation,
                                signedInClient = Session()
                            )
                        }
                    }
                }
            }
            block(calls)
        } finally {
            compose.runOnIdle { showing = false }
            compose.waitForIdle()
            database.close()
        }
    }

    private fun awaitText(text: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
    }

    private fun awaitLoading(label: String) {
        compose.waitUntil(5_000) {
            compose.onAllNodesWithContentDescription(label).fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test fun aRestrictedLinkSignedOutOffersLogInAndCloses() {
        val metadata = FakeMetadata(AO3Error.Parse("login wall"))
        withLanding(metadata, MutableStateFlow(AO3AuthState.SignedOut)) { calls ->
            awaitText("This work may be available only to logged-in AO3 readers.")
            compose.onAllNodesWithText("Log In to AO3").filterToOne(hasClickAction()).performClick()
            compose.runOnIdle { assertEquals(1, calls.logins) }
            compose.onNodeWithContentDescription("Close").performClick()
            compose.runOnIdle { assertEquals(1, calls.closes) }
            // Signed out, the work page is read without a session.
            assertEquals(listOf(false), metadata.sessions.toList())
        }
    }

    @Test fun aMissingWorkSaysSoAndRetryReadsAgain() {
        val metadata = FakeMetadata(AO3Error.NotFound, AO3Error.Overloaded(503, null))
        withLanding(metadata, MutableStateFlow(AO3AuthState.SignedOut)) {
            awaitText("Work Not Found")
            compose.onNodeWithText("AO3 could not find that page.").assertExists()
            compose.onNodeWithText("Retry").performClick()
            awaitText("Couldn't Open Work")
            assertEquals(2, metadata.sessions.size)
        }
    }

    @Test fun theLandingWaitsForARestoringSessionAndReadsInIt() {
        val metadata = FakeMetadata(AO3Error.NotFound)
        val auth = MutableStateFlow<AO3AuthState>(AO3AuthState.Restoring)
        withLanding(metadata, auth) {
            // T-SKEL: the landing's spinner is Work Detail's skeleton, heard as "Loading Work".
            awaitLoading("Loading Work")
            compose.waitForIdle()
            assertTrue(metadata.sessions.isEmpty())
            compose.runOnIdle { auth.value = AO3AuthState.SignedIn("Reader") }
            awaitText("Work Not Found")
            assertEquals(listOf(true), metadata.sessions.toList())
        }
    }

    @Test fun signingInFromTheLoginLandingReadsTheWorkAgain() {
        val metadata = FakeMetadata(AO3Error.AuthenticationRequired, AO3Error.NotFound)
        val auth = MutableStateFlow<AO3AuthState>(AO3AuthState.SignedOut)
        val generation = MutableStateFlow(0)
        withLanding(metadata, auth, generation) {
            awaitText("This work may be available only to logged-in AO3 readers.")
            compose.runOnIdle {
                auth.value = AO3AuthState.SignedIn("Reader")
                generation.value = 1
            }
            awaitText("Work Not Found")
            assertEquals(listOf(false, true), metadata.sessions.toList())
        }
    }
}
