package io.github.cidy02.kudos.browse

import android.app.Application
import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * FIND-4 review round 1, P1-1, driven through the screen's own session effect: AO3 refusing the
 * cookie must show the sign-in-again error, never a page read anonymously by itself.
 *
 * The fake session does what `DefaultAO3AuthenticatedClient.getAuthenticated` and
 * `AO3AuthRepository.sessionDidExpire` do, in their order: the generation moves and the session
 * goes first, then (after the disk and WebView cookie work, held open here by [FakeSession.window])
 * the state turns [AO3AuthState.Expired], then the refusal is returned. Each test read page 1
 * anonymously on the code before this round.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1100dp")
class FandomWorksSessionExpiryTest {
    @get:Rule val compose = createComposeRule()
    private val directory = Files.createTempDirectory("fandom-expiry")
    private val database = Room.inMemoryDatabaseBuilder(ApplicationProvider.getApplicationContext<Context>(), KudosDatabase::class.java)
        .allowMainThreadQueries().setQueryExecutor { it.run() }.setTransactionExecutor { it.run() }.build()
    private val works = WorkRepository(database, WorkFileStore(directory))
    private var visible by mutableStateOf(true)

    @Volatile private var anonymousReads = 0
    private val publicClient = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
            anonymousReads++
            return ok()
        }
    }

    private class FakeSession : AO3AuthenticatedClient {
        val generation = MutableStateFlow(0)
        val auth = MutableStateFlow<AO3AuthState>(AO3AuthState.SignedIn(READER))
        @Volatile var user: String? = READER
        @Volatile var refuseNext = false
        @Volatile var reads = 0
        var window: CompletableDeferred<Unit>? = null

        override val sessionChanges get() = generation
        override fun username(): String? = user
        override fun sessionGeneration(): Int = generation.value

        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
            reads++
            if (!refuseNext) return ok()
            refuseNext = false
            dropSession()
            window?.await()
            auth.value = AO3AuthState.Expired()
            return AO3Result.Failure(AO3Error.AuthenticationRequired)
        }

        /** `clearSessionLocked`: generation first, session gone; the state follows later. */
        fun dropSession() {
            generation.value += 1
            user = null
        }

        fun signIn() {
            generation.value += 1
            user = READER
            auth.value = AO3AuthState.SignedIn(READER)
        }

        override suspend fun postAuthenticated(
            url: String,
            formFields: List<Pair<String, String>>,
            headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> = error("Browse never posts")
    }

    private val session = FakeSession()
    private val repository = AO3BrowseRepository(client = publicClient, authenticatedClient = session)

    @After fun close() {
        compose.runOnIdle { visible = false }
        compose.waitForIdle()
        database.close()
        directory.toFile().deleteRecursively()
    }

    private fun show(waitForPage: Boolean = true) {
        compose.setContent {
            if (visible) KudosTheme(KudosThemeMode.Light) {
                FandomWorksScreen(
                    "A fandom", works, {}, repository = repository,
                    sessionGeneration = session.generation, authState = session.auth
                )
            }
        }
        if (waitForPage) {
            waitForText("Original work")
            assertEquals(1, session.reads)
        }
    }

    private fun waitForText(text: String) =
        compose.waitUntil(5_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    private fun assertSignInErrorShown() {
        waitForText(SIGN_IN_AGAIN)
        compose.onNodeWithText("Try Again").assertExists()
        compose.onNodeWithText("Original work").assertDoesNotExist()
    }

    @Test fun anExpiryWithAPageOnScreenShowsTheSignInErrorWithoutReading() {
        show()
        // Another screen's signed-in read was refused: this page is settled when the session goes.
        compose.runOnIdle { session.dropSession() }
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        compose.runOnIdle { session.auth.value = AO3AuthState.Expired() }
        assertSignInErrorShown()
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        assertEquals(1, session.reads)
        // Reading publicly now takes the reader's tap.
        compose.onNodeWithText("Try Again").performClick()
        waitForText("Original work")
        assertEquals(1, anonymousReads)
    }

    @Test fun anExpiryBeforeTheFirstPageShowsTheSignInErrorWithoutReading() {
        session.refuseNext = true
        val window = CompletableDeferred<Unit>()
        session.window = window
        show(waitForPage = false)
        compose.waitUntil(5_000) { session.reads == 1 }
        // The generation has moved and the session is gone; the state still says signed in.
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        compose.runOnIdle { window.complete(Unit) }
        assertSignInErrorShown()
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        assertEquals(1, session.reads)
    }

    @Test fun anExpiryWithAReadInFlightShowsTheSignInErrorWithoutReading() {
        show()
        session.refuseNext = true
        val window = CompletableDeferred<Unit>()
        session.window = window
        compose.onNodeWithContentDescription("Next Page").performClick()
        compose.waitUntil(5_000) { session.reads == 2 }
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        compose.runOnIdle { window.complete(Unit) }
        assertSignInErrorShown()
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        assertEquals(2, session.reads)
    }

    // FIND-4 review round 2, P2-1: at launch the state reads Restoring with the saved session
    // already back, and the page is read as it. AO3 refusing that cookie clears the session while
    // the state still reads Restoring. Both tests read page 1 anonymously on the round 1 code and
    // then never showed the expiry.
    @Test fun anExpiryOfTheSavedSessionWithAPageOnScreenShowsTheSignInErrorWithoutReading() {
        session.auth.value = AO3AuthState.Restoring
        show()
        // The launch check of the saved cookie is refused: generation moved, session gone, the
        // state still Restoring while the cookies are cleared.
        compose.runOnIdle { session.dropSession() }
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        compose.runOnIdle { session.auth.value = AO3AuthState.Expired() }
        assertSignInErrorShown()
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        assertEquals(1, session.reads)
    }

    @Test fun anExpiryOfTheSavedSessionBeforeTheFirstPageShowsTheSignInErrorWithoutReading() {
        session.auth.value = AO3AuthState.Restoring
        session.refuseNext = true
        val window = CompletableDeferred<Unit>()
        session.window = window
        show(waitForPage = false)
        compose.waitUntil(5_000) { session.reads == 1 }
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        compose.runOnIdle { window.complete(Unit) }
        assertSignInErrorShown()
        compose.waitForIdle()
        assertEquals(0, anonymousReads)
        assertEquals(1, session.reads)
    }

    @Test fun signingInAgainAfterAnExpiryReadsThePageInTheSession() {
        show()
        compose.runOnIdle {
            session.dropSession()
            session.auth.value = AO3AuthState.Expired()
        }
        assertSignInErrorShown()
        compose.runOnIdle { session.signIn() }
        waitForText("Original work")
        assertEquals(2, session.reads)
        assertEquals(0, anonymousReads)
    }

    @Test fun aRealSignOutStillClearsThePageAndReadsItSignedOut() {
        show()
        compose.runOnIdle {
            session.dropSession()
            session.auth.value = AO3AuthState.SignedOut
        }
        compose.waitUntil(5_000) { anonymousReads == 1 }
        waitForText("Original work")
        compose.onAllNodesWithText(SIGN_IN_AGAIN).fetchSemanticsNodes().let { assertEquals(0, it.size) }
        assertEquals(1, session.reads)
    }

    companion object {
        private const val READER = "invented_reader"
        private const val SIGN_IN_AGAIN = "Your AO3 session expired. Please log in again."

        private fun ok(): AO3Result<AO3HttpResponse> = AO3Result.Success(
            AO3HttpResponse("https://archiveofourown.org/works", 200, emptyMap(), PAGE)
        )

        private val PAGE = """<ol class='pagination actions'><li><a href='?page=1'>1</a></li><li><a href='?page=2'>2</a></li></ol>
            <ol class='work index group'><li class='work blurb group' id='work_123'>
            <h4 class='heading'><a href='/works/123'>Original work</a> by <a rel='author'>Writer</a></h4>
            <h5 class='fandoms heading'><a class='tag'>A fandom</a></h5>
            <ul class='required-tags'><li><span class='rating-general-audience'><span class='text'>General Audiences</span></span></li></ul>
            <dl class='stats'><dd class='words'>1,000</dd><dd class='chapters'>1/1</dd></dl>
            <blockquote class='userstuff summary'>A visible summary</blockquote></li></ol>""".trimIndent()
    }
}
