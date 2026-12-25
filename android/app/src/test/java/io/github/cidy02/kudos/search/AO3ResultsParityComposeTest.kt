package io.github.cidy02.kudos.search

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.CompositionLocalProvider
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.browse.FandomWorksScreen
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.Text
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performFirstLinkClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performSemanticsAction
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3ResultSummary
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchSort
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.ui.components.AO3ResultWorkContent
import io.github.cidy02.kudos.ui.components.AO3ResultsLayout
import io.github.cidy02.kudos.ui.components.WORK_STATUS_TRAY_TAG
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.testing.IdlingRoomExecutor
import io.github.cidy02.kudos.testing.onExecutor
import io.github.cidy02.kudos.works.WorkIdentityIndexInstance
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w390dp-h1000dp")
class AO3ResultsParityComposeTest {
    @get:Rule val compose = createComposeRule()

    @Test fun headerShowsRangeAndRankStatusOnceBelowTitle() {
        val ranked = mutableStateOf(false)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                SearchSubjectPageHeader(
                    summary = AO3ResultSummary(123_456, "in Naruto", 21..40),
                    filterLabels = emptyList(),
                    sort = AO3SearchSort.DATE_UPDATED,
                    sortOptions = AO3SearchSort.entries,
                    onSortSelected = {},
                    query = null,
                    rankedCount = if (ranked.value) 100 else null,
                    rankStatus = if (ranked.value) "Ranking the top 100…" else null,
                    onEditFilters = null
                )
            }
        }

        assertTrue(top("Naruto") < top("21–40 of 123,456 works on AO3"))
        compose.onAllNodesWithText("Ranking the top 100…").assertCountEquals(0)
        compose.runOnIdle { ranked.value = true }
        val range = "1–100 of 123,456 works on AO3"
        assertTrue(top(range) < top("Ranking the top 100…"))
        compose.onAllNodesWithText("Ranking the top 100…").assertCountEquals(1)
    }

    @Test fun pagerRemainsAboveNavigationWhenScrolledAndCapsTheLastPage() {
        val page = AO3SearchPage(emptyList(), currentPage = 17, totalPages = 6_172)
        var requested: Int? = null
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Column(Modifier.fillMaxSize()) {
                    AO3ResultsLayout(
                        page, LocalKudosTokens.current.scopePalette, onPage = { requested = it },
                        modifier = Modifier.weight(1f)
                    ) {
                        LazyColumn(Modifier.fillMaxSize().testTag("results")) {
                            items(100) { Text("Result ${it + 1}") }
                        }
                    }
                    Text("Bottom navigation")
                }
            }
        }
        val pager = compose.onNodeWithContentDescription("Page 17 of 5000").assertIsDisplayed()
        val bounds = pager.fetchSemanticsNode().boundsInRoot
        assertTrue(bounds.bottom <= top("Bottom navigation"))
        compose.onNodeWithTag("results").performScrollToIndex(95)
        assertEquals(bounds, pager.assertIsDisplayed().fetchSemanticsNode().boundsInRoot)
        compose.onNodeWithContentDescription("Next Page").performSemanticsAction(SemanticsActions.OnLongClick)
        compose.runOnIdle { assertEquals(5_000, requested) }
    }

    @Test fun rowPlacesCrossoverAndLocalStatusAboveIdentityThenSymbolsTagsSummarySeriesAndStats() {
        val work = resultWork()
        val local = SavedWork(
            id = "local", title = "Local metadata title", author = "Local author",
            sourceUrl = "https://archiveofourown.org/works/12345/chapters/9",
            isFinished = true, chapters = work.chapters
        )
        val index = WorkIdentityIndexInstance(listOf(local))
        val clickedTags = mutableListOf<Pair<SearchSubjectField, String>>()
        val series = mutableListOf<String>()
        var opened = false
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AO3ResultWorkContent(
                    work = work, local = index.findMatch(work), savedForLater = false,
                    expandAll = false, showsSummary = true,
                    onOpen = { opened = true }, onTagSearch = { field, name -> clickedTags += field to name },
                    onOpenSeries = { series += it }
                )
            }
        }

        val fandom = compose.onNodeWithContentDescription("Fandom: Naruto", useUnmergedTree = true).fetchSemanticsNode()
        val crossover = compose.onNodeWithContentDescription("Crossover with Bleach", useUnmergedTree = true).fetchSemanticsNode()
        val finished = compose.onNodeWithContentDescription("Finished", useUnmergedTree = true).fetchSemanticsNode()
        assertTrue(fandom.boundsInRoot.left < crossover.boundsInRoot.left)
        assertTrue(crossover.boundsInRoot.left < finished.boundsInRoot.left)
        assertTrue(finished.boundsInRoot.top < top(work.title))
        val symbols = compose.onNodeWithTag(WORK_STATUS_TRAY_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertTrue(top("by alice") < symbols.top)
        assertTrue(symbols.top < top("Naruto/Hinata"))
        assertTrue(top(work.summary) < top("Part 2 of Paper Worlds"))
        compose.onNodeWithText("Part 2 of Paper Worlds", useUnmergedTree = true).performClick()
        compose.runOnIdle { assertEquals(listOf(work.seriesUrl), series) }
        assertTrue(top("Part 2 of Paper Worlds") < top("Words 12,345"))
        val wantedCells = listOf("Words 12,345", "Ch 5/10", "Kudos 0", "Hits 0", "Comments 0", "Bookmarks 0", "English", "12/25/2024")
        val positions = wantedCells.map { compose.onNodeWithText(it, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot }
        positions.chunked(4).forEach { row ->
            assertEquals(1, row.map { it.top }.distinct().size)
            assertTrue(row.zipWithNext().all { (a, b) -> a.left < b.left })
        }
        assertTrue(positions[3].top < positions[4].top)
        compose.onNodeWithContentDescription("Show more", useUnmergedTree = true).performClick()
        assertTrue(top("Fandoms") < top("Warnings"))
        assertTrue(top("Warnings") < top("Relationships"))
        assertTrue(top("Relationships") < top("Characters"))
        assertTrue(top("Characters") < top("Additional tags"))
        compose.onNodeWithText("Fluff", useUnmergedTree = true).performFirstLinkClick()
        compose.runOnIdle {
            assertEquals(listOf(SearchSubjectField.FREEFORM to "Fluff"), clickedTags)
            assertTrue(!opened)
        }
        compose.onNodeWithContentDescription("Show less", useUnmergedTree = true).performClick()
        compose.onNodeWithText("Additional tags", useUnmergedTree = true).assertDoesNotExist()
    }

    @Test fun aFullBlurbShowsZeroAndSparseFieldsRemainUnknown() {
        val work = mutableStateOf(resultWork())
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AO3ResultWorkContent(
                    work.value, local = null, savedForLater = false, expandAll = false,
                    showsSummary = false, onOpen = {}, onTagSearch = { _, _ -> }
                )
            }
        }

        compose.onNodeWithText("Kudos 0", useUnmergedTree = true).assertExists()
        compose.onNodeWithContentDescription("0 kudos", useUnmergedTree = true).assertExists()
        compose.onNodeWithContentDescription("Finished", useUnmergedTree = true).assertDoesNotExist()
        compose.runOnIdle { work.value = work.value.copy(wordCount = null, kudos = null) }
        compose.onNodeWithText("Words —", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Kudos —", useUnmergedTree = true).assertExists()
        compose.onNodeWithContentDescription("Kudos unknown", useUnmergedTree = true).assertExists()
    }

    @Test fun searchOverflowRanksAlreadyOpenedPagesAndKeepsPagerOnItsAo3Page() {
        val requests = CopyOnWriteArrayList<Int>()
        val session = MutableStateFlow(1)
        val repository = AO3SearchRepository(fixtureClient(requests))
        openSearch(repository, session)
        waitFor("1–20 of 60 works on AO3")
        compose.onNodeWithText("Rank Top 100").assertDoesNotExist()

        openMore()
        compose.onNodeWithText("Show Summaries").performClick()
        compose.onNodeWithText("A short summary.", useUnmergedTree = true).assertDoesNotExist()
        openMore()
        compose.onNodeWithText("Rank Top 100").performClick()
        val missing = "Open pages 1–3 to rank the top 100."
        compose.onAllNodesWithText(missing).assertCountEquals(1)
        assertTrue(top("1–20 of 60 works on AO3") < top(missing))
        assertEquals(listOf(1), requests.toList())

        compose.onNodeWithContentDescription("Next Page").performClick()
        waitFor("21–40 of 60 works on AO3")
        compose.onNodeWithContentDescription("Next Page").performClick()
        waitFor("41–60 of 60 works on AO3")
        openMore()
        compose.onNodeWithText("Rank Top 100").performClick()
        waitFor("1–60 of 60 works on AO3")
        compose.onNodeWithContentDescription("Page 3 of 3").assertIsDisplayed()
        assertEquals(listOf(1, 2, 3), requests.toList())

        // Changing the account scope must drop the other pages without fetching.
        compose.runOnIdle { session.value = 2 }
        waitFor("41–60 of 60 works on AO3")
        openMore()
        compose.onNodeWithText("Rank Top 100").assertIsNotEnabled()
        assertEquals(listOf(1, 2, 3), requests.toList())
    }

    @Test fun rateLimitedPageShowsOneStatusLineAndKeepsThePreviousRows() {
        val requests = CopyOnWriteArrayList<Int>()
        openSearch(AO3SearchRepository(fixtureClient(requests, throttlePage = 2)))
        waitFor("1–20 of 60 works on AO3")
        compose.onNodeWithContentDescription("Next Page").performClick()
        val throttle = "AO3 is rate-limiting requests. Try again shortly."
        waitFor(throttle)
        compose.onAllNodesWithText(throttle).assertCountEquals(1)
        assertTrue(top("1–20 of 60 works on AO3") < top(throttle))
        compose.onNodeWithText("Work 1-1", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("Page 1 of 3").assertIsDisplayed()
        assertEquals(listOf(1, 2), requests.toList())

        compose.onNodeWithContentDescription("Next Page").performSemanticsAction(SemanticsActions.OnLongClick)
        waitFor("41–60 of 60 works on AO3")
        compose.onNodeWithText(throttle).assertDoesNotExist()
        assertEquals(listOf(1, 2, 3), requests.toList())
    }

    @Test fun fandomUsesTheSharedHeaderRowsAndPagerWithTheExistingBrowseRequest() {
        val requests = CopyOnWriteArrayList<Int>()
        val repository = AO3BrowseRepository(client = fixtureClient(requests, fandom = true))
        val context = ApplicationProvider.getApplicationContext<Context>()
        // TEST-FLAKES-3: the database runs on its own executor, which the Compose rule waits for, so
        // the screen's library reads finish before the database closes under them ("connection
        // pool has been closed", LESSONS.md flaky list).
        val roomExecutor = IdlingRoomExecutor()
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .onExecutor(roomExecutor).build()
        compose.registerIdlingResource(roomExecutor)
        val library = WorkRepository(database, WorkFileStore(context.cacheDir.toPath()))
        val chrome = PushedShellChrome()
        try {
            compose.setContent {
                KudosTheme(KudosThemeMode.Light) {
                    CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                        Box {
                            FandomWorksScreen(
                                fandomName = "Naruto", workRepository = library,
                                onOpenWork = {}, repository = repository
                            )
                            Row { chrome.trailingContent?.invoke(this) }
                        }
                    }
                }
            }

            waitFor("1–20 of 60 works on AO3")
            assertTrue(top("Naruto") < top("1–20 of 60 works on AO3"))
            compose.onNodeWithText("Work 1-1", useUnmergedTree = true).assertIsDisplayed()
            openMore()
            compose.onNodeWithText("Show Summaries").performClick()
            compose.onNodeWithText("A short summary.", useUnmergedTree = true).assertDoesNotExist()
            assertEquals(listOf(1), requests.toList())
            compose.onNodeWithContentDescription("Next Page").performClick()
            waitFor("21–40 of 60 works on AO3")
            assertEquals(listOf(1, 2), requests.toList())
        } finally {
            // Drain the executor before closing: the screen's library flow runs on Dispatchers.IO
            // until its query reaches Room's executor, so waitForIdle can return just before a
            // query starts. After shutdown, running work finishes and later queries are rejected
            // (their coroutine is cancelled), so none can start under close().
            compose.waitForIdle()
            roomExecutor.shutdown()
            database.close()
            compose.unregisterIdlingResource(roomExecutor)
        }
    }

    private fun openSearch(repository: AO3SearchRepository, session: StateFlow<Int>? = null) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                SearchScreen(onOpenWork = {}, repository = repository, sessionGeneration = session)
            }
        }
        compose.runOnIdle { SearchTagRequests.request(SearchSubjectField.FANDOM, "Naruto", true) }
    }

    private fun openMore() = compose.onNodeWithContentDescription("More").performClick()

    private fun waitFor(text: String) {
        compose.waitUntil(timeoutMillis = 10_000) {
            compose.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun top(text: String): Float =
        compose.onNodeWithText(text, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top

    private fun fixtureClient(
        requests: MutableList<Int>, throttlePage: Int? = null, fandom: Boolean = false
    ): AO3Client {
        val fixture = requireNotNull(javaClass.classLoader?.getResource("ao3/search_basic.html")).readText()
        val blurb = fixture.substringAfter("<ol class=\"work index group\">").substringBefore("</ol>")
        return object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                val page = Regex("[?&]page=(\\d+)").find(url)?.groupValues?.get(1)?.toInt() ?: 1
                requests += page
                if (page == throttlePage) return AO3Result.Failure(AO3Error.RateLimited(20_000))
                val works = (1..20).joinToString("") {
                    blurb.replace("12345", (100 * page + it).toString()).replace("A Test Work", "Work $page-$it")
                }
                val heading = if (fandom) "${20 * (page - 1) + 1} - ${20 * page} of 60 Works in Naruto" else "60 Found"
                val html = fixture.replace("<body>", "<body><main id=\"main\"><h3 class=\"heading\">$heading</h3>")
                    .replace(blurb, works).replace("</body>", "</main></body>")
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), html))
            }
        }
    }
}

internal fun resultWork() = AO3WorkSummary(
    id = 12_345, title = "The Cartographer’s Daughter", authors = listOf("alice"),
    fandoms = listOf("Naruto", "Bleach"), rating = "Teen And Up Audiences",
    warnings = listOf("No Archive Warnings Apply"), categories = listOf("Gen"),
    relationships = listOf("Naruto/Hinata"), characters = listOf("Hinata Hyuuga"),
    freeforms = listOf("Fluff"), summary = "A map leads to an old lighthouse, and then to an unexpected meeting.",
    language = "English", wordCount = 12_345, chapters = "5/10", kudos = 0,
    seriesTitle = "Paper Worlds", seriesPosition = 2, seriesUrl = "https://archiveofourown.org/series/9",
    updatedDate = "25 Dec 2024"
)
