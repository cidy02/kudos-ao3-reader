package io.github.cidy02.kudos.comments

import android.app.Application
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentAuthor
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h1200dp")
class CommentThreadScreenTest {
    @get:Rule val compose = createComposeRule()

    /** The header starts below the floating back circle, as Comments' does (A80: it sat under it). */
    @Test fun theThreadHeaderStartsBelowTheBackButton() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Dark) {
                CommentThreadScreen(
                    root = null, workTitle = "A Test Work", workAuthors = emptyList(), workAuthorUsernames = emptyList(),
                    palette = LocalKudosTokens.current.scopePalette,
                    handlers = CommentThreadHandlers({}, {}, {}, {}, {}, {}, {}), onBack = {}
                )
            }
        }
        // The kicker is the header's first line; it sat at 18dp, under the back circle.
        val top = compose.onNodeWithText("A Test Work", ignoreCase = true).fetchSemanticsNode().boundsInRoot.top
        val belowBackButton = with(compose.density) { 56.dp.toPx() }
        assertTrue("header top $top", top >= belowBackButton)
    }

    @Test fun aThreadShowsTheRootsChapterAndKeepsRepliesExpanded() {
        val reply = AO3Comment(id = "comment_2", author = AO3CommentAuthor("Calytrix"), date = "Jul 8, 2026",
            body = "That moment was so tender to write.", depth = 1, chapterLabel = "Chapter 3")
        val root = AO3Comment(id = "comment_1", author = AO3CommentAuthor("StarrySky"), date = "Jul 8, 2026",
            body = "That quiet thank you said everything.", chapterLabel = "Chapter 3 · A new day",
            replies = listOf(reply))
        compose.setContent {
            KudosTheme(KudosThemeMode.Dark) {
                CommentThreadScreen(
                    root = root, workTitle = "A Test Work", workAuthors = emptyList(), workAuthorUsernames = emptyList(),
                    palette = LocalKudosTokens.current.scopePalette,
                    handlers = CommentThreadHandlers({}, {}, {}, {}, {}, {}, {}), onBack = {}
                )
            }
        }
        compose.onAllNodesWithText("That moment was so tender to write.").assertCountEquals(1)
        compose.onAllNodesWithText("Ch 3", useUnmergedTree = true).assertCountEquals(1)
        compose.onNodeWithContentDescription("Chapter 3 · A new day", useUnmergedTree = true).assertExists()
        compose.onAllNodesWithText("Hide").assertCountEquals(0)
    }

    @Test fun repliesIndentWithinTheLargeTextBudgetAndTheMenuCountsDescendants() {
        val cutoff = AO3Comment(id = "cutoff", author = AO3CommentAuthor(""), date = "",
            body = "", depth = 3, isThreadCutoff = true, cutoffCount = 4)
        val deeper = AO3Comment(id = "comment_3", author = AO3CommentAuthor("Ada"), date = "",
            body = "Nested reply body", depth = 2, replies = listOf(cutoff))
        val reply = AO3Comment(id = "comment_2", author = AO3CommentAuthor("Calytrix"), date = "",
            body = "First reply body", depth = 1, replies = listOf(deeper))
        val root = AO3Comment(id = "comment_1", author = AO3CommentAuthor("StarrySky"), date = "",
            body = "Root body", replies = listOf(reply), threadPath = "/comments/1",
            parentCommentId = 42, canReply = true, editPath = "/comments/1/edit", deletePath = "/comments/1/delete")
        var focusedId: Long? = null
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.Dark) {
                    CommentThreadScreen(root, "A Test Work", emptyList(), emptyList(),
                        LocalKudosTokens.current.scopePalette,
                        CommentThreadHandlers({}, {}, {}, {}, { focusedId = it }, {}, {}), {})
                }
            }
        }
        fun left(body: String) = compose.onNodeWithText(body).fetchSemanticsNode().boundsInRoot.left
        assertTrue(left("First reply body") > left("Root body"))
        assertTrue(left("Nested reply body") > left("First reply body"))
        val largeTextBudget = with(compose.density) { 280.dp.toPx() }
        val pageWidth = with(compose.density) { 411.dp.toPx() }
        assertTrue(pageWidth - left("Nested reply body") >= largeTextBudget)
        compose.onNodeWithContentDescription("More actions for StarrySky's comment").performClick()
        val labels = listOf("Reply", "Copy Link", "Share", "Show Thread", "Parent Thread", "Edit Comment", "Delete Comment")
        val positions = labels.map {
            compose.onNodeWithText(it, useUnmergedTree = true).fetchSemanticsNode().positionInRoot.y
        }
        assertTrue(positions.zipWithNext().all { (above, below) -> above < below })
        compose.onNodeWithText("6 replies", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Parent Thread").performClick()
        compose.runOnIdle { org.junit.Assert.assertEquals(42L, focusedId) }
    }
}
