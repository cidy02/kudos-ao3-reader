package io.github.cidy02.kudos.author

import android.app.Application
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import io.github.cidy02.kudos.account.AO3AccountListCountsCache
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.network.ao3.*
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import androidx.compose.ui.semantics.getOrNull
import io.github.cidy02.kudos.network.ao3.writing.workFixture
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.writing.WorkFormTestSetup
import io.github.cidy02.kudos.writing.workFormSetup
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * WORK-14 (iOS `AuthorProfileView.accountHeader`, `YourWorksSegmentControl`, the menu's Stats): your own
 * Works and Series carry "Posting as", the Works / Series / Drafts segments and, on Works, Stats. Bundled
 * demo pages only; nothing leaves the test.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2600dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class YourWorksSegmentScreenTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var setup: WorkFormTestSetup
    private val requests = mutableListOf<String>()
    private val source = FixtureSource { name -> workFixture(name).encodeToByteArray() }
    private val demo = DemoWorkSaves()
    private val counts = AO3AccountListCountsCache()
    private val postingChoices = MutableStateFlow(mapOf("ao3_reader" to "Night Ink"))
    private var draftsOpened = 0
    private var statsOpened = 0
    private val worksTitle = "The Cartographer’s \"Second\" Tide & 星"

    // Review round 1: other tests keep pages in the shared cache, which hid a second read and let
    // test order decide what was asked for. The screen's repository below keeps nothing.
    @Before fun clearSharedPageCache() { AO3PageCache.shared.clear() }

    private fun show(username: String = "AO3_Reader", initialTab: AuthorTab = AuthorTab.Works, pseud: String? = null,
        initialView: AuthorSeeAll? = null) {
        setup = runBlocking { workFormSetup(signedIn = true) }
        counts.put(AO3AccountListCountsCache.DRAFTS, AO3AccountListCountsCache.scope("AO3_Reader", setup.auth.generation.value),
            AO3AccountListCountsCache.Count(exact = 1204))
        val client = object : AO3Client, AO3AuthenticatedClient {
            override fun username() = setup.auth.username()
            override fun sessionGeneration() = setup.auth.generation.value
            override suspend fun getAuthenticated(url: String) = get(url)
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                synchronized(requests) { requests += url }
                val html = demo.answer(Request.Builder().url(url).build(), source, null)?.second
                    ?: DemoNetwork.webFixture(url.toHttpUrl(), source)?.decodeToString() ?: error("Unbundled address $url")
                val doc = org.jsoup.Jsoup.parse(html).apply { select("img").remove() }
                // The demo dashboard's two pseuds belong to its other reader; here they are yours.
                if (url.toHttpUrl().encodedPath.trimEnd('/') == "/users/AO3_Reader") {
                    doc.select("#dashboard a[href*=/pseuds/]").forEach {
                        it.attr("href", it.attr("href").replace("/users/Avery_Archive/", "/users/AO3_Reader/"))
                    }
                }
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), doc.outerHtml()))
            }
            override suspend fun postAuthenticated(url: String, formFields: List<Pair<String, String>>,
                headers: Map<String, String>): AO3Result<AO3HttpResponse> = error("No writes expected")
        }
        // No kept pages: every list the screen asks for again is a request the test counts.
        val repo = AO3AuthorRepository(client, client, parseDispatcher = Dispatchers.Unconfined,
            pageCache = AO3PageCache(ttlMillis = 0, staleMillis = 0))
        val chrome = PushedShellChrome()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                    Column {
                        Row { chrome.trailingContent?.invoke(this) }
                        AuthorProfileScreen(username, initialPseud = pseud, initialTab = initialTab, initialView = initialView,
                            onOpenAbout = {},
                            authorRepository = repo, authRepository = setup.auth, onOpenWork = {}, countsCache = counts,
                            onOpenDrafts = { draftsOpened++ }, onOpenStats = { statsOpened++ },
                            postingPseudNames = postingChoices)
                    }
                }
            }
        }
        val expected = when {
            initialTab == AuthorTab.Series -> "The Dawn Cycle"
            initialView == AuthorSeeAll.Gifts -> "Two Voices at Dawn"
            username == "AO3_Reader" -> worksTitle
            else -> "Two Voices at Dawn"
        }
        compose.waitUntil(15_000) { compose.onAllNodesWithText(expected).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
    }

    /** A segment of the control, by the start of its title ("Works · 3" for "Works · "). */
    private fun segment(prefix: String) = compose.onNode(
        hasAnyAncestor(hasContentDescription("Your Works Sections")) and hasClickAction() and
            SemanticsMatcher("title starts with $prefix") { node ->
                node.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text).orEmpty()
                    .any { it.text.startsWith(prefix) }
            })
    private fun requestCount(pathSuffix: String) = synchronized(requests) {
        requests.count { it.toHttpUrl().encodedPath.endsWith(pathSuffix) }
    }

    @Test fun ownWorksShowsThePostingPseudOverTheCountsAndThreeSegments() {
        show()
        compose.onNodeWithText("Posting as Night Ink").assertExists()
        compose.onNodeWithContentDescription("Your Works Sections").assertExists()
        segment("Works · ").assertIsSelected()
        segment("Series").assertIsNotSelected()
        // The count cache gives Drafts; AO3's figure is grouped as iOS's `formatted()`.
        segment("Drafts · 1,204").assertIsNotSelected()
    }

    @Test fun withNoPostingChoiceTheLineNamesTheAccount() {
        postingChoices.value = emptyMap()
        show()
        compose.onNodeWithText("Posting as AO3_Reader").assertExists()
    }

    @Test fun seriesSwitchesInPlaceAndWorksComesBackWithoutAnotherRead() {
        show()
        val worksReads = requestCount("/works")
        assertTrue("the works list was read to open the page", worksReads >= 1)
        assertEquals(0, requestCount("/series"))
        segment("Series").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText("The Dawn Cycle").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        segment("Series").assertIsSelected()
        segment("Works · ").assertIsNotSelected()
        compose.onNodeWithText("Posting as Night Ink").assertExists()
        assertEquals(1, requestCount("/series"))
        segment("Works · ").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText(worksTitle).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        segment("Works · ").assertIsSelected()
        assertEquals("the works list already read is shown again", worksReads, requestCount("/works"))
        // And back to Series: also kept.
        segment("Series").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText("The Dawn Cycle").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        segment("Series").assertIsSelected()
        assertEquals(1, requestCount("/series"))
        assertEquals(worksReads, requestCount("/works"))
    }

    // Review round 1 (iOS `selectScope` keeps `selectedTab`): a pseud picked on Series stays on Series and
    // reads that pseud's series, not its works. Before, the page fell back to its opening tab, Works.
    @Test fun aPseudPickedAfterSwitchingToSeriesStaysOnSeries() {
        show()
        segment("Series").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText("The Dawn Cycle").fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        compose.onNodeWithContentDescription("Author scope").performClick()
        compose.onNode(hasText("NightShift") and hasClickAction()).performClick()
        compose.waitForIdle()
        compose.waitUntil(15_000) { requestCount("/pseuds/NightShift/series") == 1 }
        compose.waitUntil(15_000) {
            compose.onAllNodesWithText("The Dawn Cycle").fetchSemanticsNodes().isNotEmpty() &&
                compose.onAllNodesWithContentDescription("Your Works Sections").fetchSemanticsNodes().isNotEmpty()
        }
        compose.waitForIdle()
        segment("Series").assertIsSelected()
        segment("Works · ").assertIsNotSelected()
        assertEquals("the pseud's works list is not read while Series shows", 0, requestCount("/pseuds/NightShift/works"))
    }

    @Test fun draftsOpensTheDraftsScreenAndIsNeverSelected() {
        show()
        segment("Drafts").performClick()
        compose.waitForIdle()
        assertEquals(1, draftsOpened)
        segment("Drafts").assertIsNotSelected()
        segment("Works · ").assertIsSelected()
    }

    @Test fun ownSeriesOpensOnTheSeriesSegment() {
        show(initialTab = AuthorTab.Series)
        segment("Series").assertIsSelected()
        compose.onNodeWithText("Posting as Night Ink").assertExists()
    }

    @Test fun statsOnYourOwnWorksMenuOpensTheStatsScreen() {
        show()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Stats").performClick()
        compose.waitForIdle()
        assertEquals(1, statsOpened)
    }

    // Review round 1: iOS offers Stats on the Works tab only, and the Gifts list is its own tab there.
    @Test fun statsIsLeftOutOnTheGiftsList() {
        show(initialView = AuthorSeeAll.Gifts)
        segment("Works").assertIsNotSelected()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onAllNodesWithText("Stats").assertCountEquals(0)
    }

    @Test fun leavingTheGiftsListForWorksOffersStatsAgain() {
        show(initialView = AuthorSeeAll.Gifts)
        segment("Works").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithText(worksTitle).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        segment("Works").assertIsSelected()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Stats").assertExists()
    }

    @Test fun statsIsLeftOutOnSeries() {
        show(initialTab = AuthorTab.Series)
        compose.onNodeWithContentDescription("More").performClick()
        compose.onAllNodesWithText("Stats").assertCountEquals(0)
    }

    @Test fun anotherAuthorHasNoPostingLineSegmentsOrStats() {
        show("Avery_Archive")
        compose.onAllNodesWithText("Posting as", substring = true).assertCountEquals(0)
        compose.onAllNodesWithContentDescription("Your Works Sections").assertCountEquals(0)
        compose.onAllNodesWithText("Drafts", substring = true).assertCountEquals(0)
        compose.onNodeWithContentDescription("More").performClick()
        compose.onAllNodesWithText("Stats").assertCountEquals(0)
    }
}
