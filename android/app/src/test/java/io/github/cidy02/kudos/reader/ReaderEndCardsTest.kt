package io.github.cidy02.kudos.reader

import android.app.Application
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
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

/** READ-9: the two end cards' copy and actions (iOS `ReaderEndCard`, Reader-ChapterEnd board). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h891dp")
class ReaderEndCardsTest {
    @get:Rule val compose = createComposeRule()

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
                    onSubscribe = { taps += 1; subscribed = !subscribed },
                    onBookmark = {},
                    onStartNextWork = { started += it }
                )
            }
        }
        compose.onNodeWithText("You're caught up").assertExists()
        compose.onNodeWithText("Read in 1 h 20 min over 3 evenings").assertExists()
        compose.onNodeWithText("Chapter 15 of 30 is the latest").assertExists()
        compose.onNodeWithText(ReaderEndCopy.SUBSCRIBE_NOTE).assertExists()
        compose.onNodeWithContentDescription("Subscribe").performClick()
        assertEquals(1, taps)

        // Subscribed: the large button gives way to Kudos, and the row says Subscribed.
        compose.onNodeWithContentDescription("Subscribe").assertDoesNotExist()
        compose.onNodeWithText(ReaderEndCopy.SUBSCRIBE_NOTE).assertDoesNotExist()
        compose.onNodeWithContentDescription("Give Kudos").assertExists()
        compose.onNodeWithContentDescription("Subscribed. Double tap to unsubscribe").assertExists()
        compose.onNodeWithContentDescription("Bookmark on AO3").assertExists()

        compose.onNodeWithText("Up next in Beach reads").assertExists()
        compose.onNodeWithContentDescription("Start reading Harbour Lights").performClick()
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

    @Test
    fun theChapterCardGoesOnAndOffersCommentAndKudosForThatChapter() {
        var nexts = 0
        var comments = 0
        compose.setContent {
            CompositionLocalProvider(LocalKudosTokens provides KudosTokens.of(ReaderTheme.Sepia, Color.Red)) {
                ReaderChapterEndCard(
                    chapter = 7,
                    nextChapterTitle = "Chapter 8: The Tide Table",
                    nextChapterTime = "About 15 min",
                    endNote = "Thank you for every comment.",
                    footer = ReaderChapterEndFacts.footer(7, 20, 12),
                    kudosGiven = true,
                    onNextChapter = { nexts += 1 },
                    onComment = { comments += 1 }
                )
            }
        }
        compose.onNodeWithContentDescription("End of Chapter 7").assertExists()
        compose.onNodeWithText("Thank you for every comment.").assertExists()
        compose.onNodeWithText("Chapter 7 of 20 · 12 posted · or keep swiping to read on").assertExists()
        compose.onNodeWithContentDescription("Chapter 8: The Tide Table, About 15 min").performClick()
        assertEquals(1, nexts)
        compose.onNodeWithContentDescription("Comment on chapter 7").performClick()
        assertEquals(1, comments)
        compose.onNodeWithContentDescription("Kudos Given").assertIsNotEnabled()
    }
}
