package io.github.cidy02.kudos.reader

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.readium.r2.shared.publication.Locator
import org.readium.r2.shared.util.Url
import org.readium.r2.shared.util.mediatype.MediaType
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** READ-11: Find in Work's This Chapter / Whole Work picker (iOS `ReaderSearchView.scopePicker`). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1400dp")
class ReaderSearchScopeTest {
    @get:Rule val compose = createComposeRule()

    private val sections = listOf(
        ReaderSection("ch1.xhtml", "Chapter 1", ReaderSectionKind.CHAPTER, 0, 1),
        ReaderSection("ch2.xhtml", "Chapter 2", ReaderSectionKind.CHAPTER, 1, 2)
    )

    private fun hit(id: Int, href: String, word: String) = ReaderSearchHit(
        id, Locator(href = Url(href)!!, mediaType = MediaType.XHTML,
            text = Locator.Text(before = "the ", highlight = word, after = " glowed"))
    )

    private fun show(state: ReaderSearchState, currentSpineIndex: Int?, loads: MutableList<Int> = mutableListOf()) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                val groups = ReaderSearchGrouping.grouped(
                    state.hits, { ReaderSectionBuilder.hrefKey(it.locator.href.toString()) }, sections, currentSpineIndex
                )
                ReaderSearchContent("lantern", {}, {}, state, groups, currentSpineIndex, LocalKudosTokens.current,
                    {}, {}, {}, { loads += it })
            }
        }
    }

    @Test fun wholeWorkCountsHitsAndHeadersCountEachChapter() {
        val hits = listOf(hit(0, "ch1.xhtml", "lantern"), hit(1, "ch1.xhtml", "lamp"), hit(2, "ch2.xhtml", "light"))
        show(ReaderSearchState(phase = ReaderSearchPhase.Done, hits = hits, hasMore = true), currentSpineIndex = 1)
        compose.onNodeWithText("This Chapter").assertExists()
        compose.onNodeWithText("Whole Work · 3+").assertExists()
        compose.onNodeWithText("This Chapter (Ch. 2) · 1").assertExists()
        compose.onNodeWithText("Chapter 1 · 2").assertExists()

        compose.onNodeWithText("This Chapter").performClick()
        compose.onNodeWithText("This Chapter (Ch. 2) · 1").assertExists()
        compose.onNodeWithText("Chapter 1 · 2").assertDoesNotExist()
    }

    @Test fun anEmptyChapterOffersTheWholeWork() {
        val hits = listOf(hit(0, "ch1.xhtml", "lantern"), hit(1, "ch1.xhtml", "lamp"))
        show(ReaderSearchState(phase = ReaderSearchPhase.Done, hits = hits), currentSpineIndex = 1)
        compose.onNodeWithText("Whole Work · 2").assertExists()
        compose.onNodeWithText("This Chapter").performClick()
        compose.onNodeWithText("No Matches in This Chapter").assertExists()
        compose.onNodeWithText("2 matches in other chapters.").assertExists()
        compose.onNodeWithText("Show Whole Work").performClick()
        compose.onNodeWithText("No Matches in This Chapter").assertDoesNotExist()
        compose.onNodeWithText("Chapter 1 · 2").assertExists()
    }

    @Test fun noLiveChapterHidesThePicker() {
        show(ReaderSearchState(phase = ReaderSearchPhase.Done, hits = listOf(hit(0, "ch1.xhtml", "lantern"))),
            currentSpineIndex = null)
        compose.onNodeWithText("Whole Work · 1").assertDoesNotExist()
        compose.onNodeWithText("Chapter 1 · 1").assertExists()
    }

    /** iOS `continueThisChapterSearchIfNeeded`: This Chapter asks for the next page itself. */
    @Test fun thisChapterKeepsPagingTowardItsHits() {
        val loads = mutableListOf<Int>()
        var state by mutableStateOf(ReaderSearchState(
            phase = ReaderSearchPhase.Done, hits = listOf(hit(0, "ch1.xhtml", "lantern"), hit(1, "ch1.xhtml", "lamp")),
            hasMore = true, isSearchingCurrentChapter = true
        ))
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                val groups = ReaderSearchGrouping.grouped(
                    state.hits, { ReaderSectionBuilder.hrefKey(it.locator.href.toString()) }, sections, 1
                )
                ReaderSearchContent("lantern", {}, {}, state, groups, 1, LocalKudosTokens.current,
                    {}, {}, {}, { loads += it }, initialScope = ReaderSearchCopy.Scope.ThisChapter)
            }
        }
        compose.onNodeWithText("Searching…").assertExists()
        compose.onNodeWithText("No Matches in This Chapter").assertDoesNotExist()
        compose.runOnIdle { assertEquals(listOf(1), loads) }
        compose.runOnIdle { state = state.copy(isLoadingMore = true) }
        compose.runOnIdle { assertEquals(listOf(1), loads) }
        compose.runOnIdle {
            state = state.copy(hits = state.hits + hit(2, "ch2.xhtml", "light"), isLoadingMore = false,
                isSearchingCurrentChapter = false)
        }
        compose.onNodeWithText("This Chapter (Ch. 2) · 1").assertExists()
        // Its own row may now ask, as any row does; the scope never asks again once covered.
        compose.runOnIdle { assertEquals(1, loads.count { it == 1 }) }
    }
}
