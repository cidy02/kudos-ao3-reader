package io.github.cidy02.kudos.reader

import android.app.Application
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** READ-18: the one end card's copy and actions (iOS `ReaderEndCard`, T-END1), and the end tab. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h891dp")
class ReaderEndCardsTest {
    @get:Rule val compose = createComposeRule()

    // iOS ReaderEndCard (T-END1): caught up offers Subscribe as the one filled button; once
    // subscribed, Up next takes its place.
    @Test
    fun aWorkInProgressOffersSubscribeUntilSubscribedAndThenUpNext() {
        var subscribed by mutableStateOf(false)
        var taps = 0
        val next = SavedWork(title = "Harbour Lights", author = "Wren", wordCount = 10_000)
        val started = mutableListOf<SavedWork>()
        compose.setContent {
            CompositionLocalProvider(LocalKudosTokens provides KudosTokens.of(ReaderTheme.Sepia, Color.Red)) {
                ReaderEndCard(
                    title = "The Tide Table",
                    isComplete = false,
                    log = ReaderEndOfWorkFacts.ReadingLog(durationSeconds = 4800.0, readingDays = 3),
                    offersSubscribe = true,
                    isSubscribed = subscribed,
                    latestChapterLine = "Chapter 15 of 30 is the latest",
                    upNext = ReaderEndOfWorkFacts.UpNext("Beach reads", next),
                    onSubscribe = { taps += 1; subscribed = true },
                    onBookmark = {},
                    onStartNextWork = { started += it }
                )
            }
        }
        compose.onNodeWithText("You're caught up").assertExists()
        compose.onNodeWithText("The Tide Table").assertExists()
        // One facts line: the latest-chapter line wins over the reading log.
        compose.onNodeWithText("Chapter 15 of 30 is the latest").assertExists()
        compose.onNodeWithText("Read in 1 h 20 min over 3 evenings").assertDoesNotExist()
        compose.onNodeWithContentDescription("Subscribe, New chapters appear on Home.").performClick()
        assertEquals(1, taps)

        compose.onNodeWithContentDescription("Subscribe, New chapters appear on Home.").assertDoesNotExist()
        compose.onNodeWithContentDescription("Give Kudos").assertExists()
        compose.onNodeWithContentDescription("Comment").assertExists()
        compose.onNodeWithContentDescription("Bookmark on AO3").assertExists()
        compose.onNodeWithContentDescription("Up next in Beach reads, Harbour Lights, Wren · 10,000 words", substring = true)
            .performClick()
        assertEquals(listOf(next.id), started.map { it.id })
    }

    @Test
    fun aCompleteLocalWorkHasOnlyThePageBookmark() {
        compose.setContent {
            CompositionLocalProvider(LocalKudosTokens provides KudosTokens.of(ReaderTheme.Light, Color.Red)) {
                ReaderEndCard(
                    title = "Imported Story",
                    isComplete = true,
                    log = ReaderEndOfWorkFacts.ReadingLog(),
                    isFinished = true,
                    showsAO3Actions = false,
                    onBookmark = {}
                )
            }
        }
        compose.onNodeWithText("The End").assertExists()
        compose.onNodeWithText("Moved to Finished").assertExists()
        compose.onNodeWithContentDescription("Bookmark this page").assertExists()
        compose.onNodeWithContentDescription("Give Kudos").assertDoesNotExist()
        compose.onNodeWithContentDescription("Comment").assertDoesNotExist()
        compose.onNodeWithText("Up next", substring = true).assertDoesNotExist()
    }

    // iOS ReaderEndCard with `chapter`: the chapter's footer, its note, Comment for that chapter,
    // and the next chapter as the one filled button. No work title at a chapter's end.
    @Test
    fun theChapterCardGoesOnAndOffersCommentAndKudosForThatChapter() {
        val nexts = mutableListOf<Int>()
        var comments = 0
        compose.setContent {
            CompositionLocalProvider(LocalKudosTokens provides KudosTokens.of(ReaderTheme.Sepia, Color.Red)) {
                ReaderEndCard(
                    title = "The Tide Table",
                    log = ReaderEndOfWorkFacts.ReadingLog(),
                    kudosGiven = true,
                    onComment = { comments += 1 },
                    onBookmark = {},
                    chapter = ReaderEndCardChapter(
                        end = ReaderChapterEndFacts.ChapterEnd(spineIndex = 7, storyChapter = 7, nextSpineIndex = 8, nextStoryChapter = 8),
                        facts = ReaderChapterEndFacts.footer(7, 20, 12),
                        nextTitle = "Chapter 8: The Tide Table",
                        nextTime = "About 15 min",
                        note = "Thank you for every comment."
                    ),
                    onNextChapter = { nexts += it }
                )
            }
        }
        compose.onNodeWithText("End of Chapter 7").assertExists()
        compose.onNodeWithText("The Tide Table").assertDoesNotExist()
        compose.onNodeWithText("Thank you for every comment.").assertExists()
        compose.onNodeWithText("Chapter 7 of 20 · 12 posted").assertExists()
        compose.onNodeWithContentDescription("Chapter 8: The Tide Table, About 15 min").performClick()
        assertEquals(listOf(8), nexts)
        compose.onNodeWithContentDescription("Comment on chapter 7").performClick()
        assertEquals(1, comments)
        compose.onNodeWithContentDescription("Kudos Given").assertIsNotEnabled()
        compose.onNodeWithContentDescription("Bookmark on AO3").assertExists()
    }

    // The tab opens the card on a tap (iOS `ReaderEndTab`).
    @Test
    fun theEndTabOpensTheCard() {
        var opened = 0
        compose.setContent {
            CompositionLocalProvider(LocalKudosTokens provides KudosTokens.of(ReaderTheme.Light, Color.Red)) {
                ReaderEndTab(heading = "End of Chapter 1", onOpen = { opened += 1 })
            }
        }
        compose.onNodeWithContentDescription("End of Chapter 1").performClick()
        assertEquals(1, opened)
    }
}
