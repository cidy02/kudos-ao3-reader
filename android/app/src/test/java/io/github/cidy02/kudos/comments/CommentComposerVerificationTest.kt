package io.github.cidy02.kudos.comments

import android.app.Application
import android.view.View
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentAuthor
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h1600dp")
class CommentComposerVerificationTest {
    @get:Rule val compose = createComposeRule()

    /** iOS raises the keyboard as the composer opens: its text field takes focus. */
    @Test fun theTextFieldIsFocusedWhenTheComposerOpens() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CommentComposerSheet(null, null, "", {}, submitting = false, currentUsername = "Reader",
                    isScopeByChapter = true, palette = LocalKudosTokens.current.scopePalette,
                    onDismiss = {}, onSubmit = {}, onOpenAuthor = {})
            }
        }
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasContentDescription("Comment text") and isFocused(), useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test fun checkingSentenceIsInTheComposerOnlyWhileVerifying() {
        var checking by mutableStateOf(false)
        val sentence = "We're checking whether this posted before trying again…"
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CommentComposerSheet(null, null, "Draft", {}, submitting = checking, currentUsername = "Reader",
                    isScopeByChapter = true, palette = LocalKudosTokens.current.scopePalette,
                    onDismiss = {}, onSubmit = {}, onOpenAuthor = {}, verifying = checking)
            }
        }
        compose.onNodeWithText(sentence).assertDoesNotExist()
        compose.runOnIdle { checking = true }
        compose.onNodeWithText(sentence).assertExists()
        compose.onNodeWithText("Cancel").assertIsNotEnabled()
        compose.runOnIdle { checking = false }
        compose.onNodeWithText(sentence).assertDoesNotExist()
    }

    @Test fun theReplyEditorAndActionsAreReachableWithImeInsetsAtLargestText() {
        lateinit var view: View
        var submissions = 0
        val reply = AO3Comment(id = "comment_1", author = AO3CommentAuthor("Long Commenter Name"),
            date = "", body = "A long parent comment to quote. ".repeat(8), chapterLabel = "Chapter 8")
        compose.setContent {
            view = LocalView.current
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.Sepia) {
                    Box(Modifier.size(320.dp, 500.dp)) {
                        var draft by remember { mutableStateOf("") }
                        CommentComposerContent(reply, null, draft, { draft = it }, submitting = false,
                            currentUsername = "Reader", isScopeByChapter = true,
                            palette = LocalKudosTokens.current.scopePalette,
                            onDismiss = {}, onSubmit = { submissions++ }, onOpenAuthor = {})
                    }
                }
            }
        }
        val imeHeight = with(compose.density) { 250.dp.roundToPx() }
        compose.runOnIdle {
            val inset = WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, imeHeight))
                .setVisible(WindowInsetsCompat.Type.ime(), true)
                .build()
            ViewCompat.dispatchApplyWindowInsets(view, inset)
        }
        val field = compose.onNodeWithContentDescription("Comment text", useUnmergedTree = true)
        field.performScrollTo().assertIsDisplayed().performTextInput("A reply above the keyboard.")
        val tools = compose.onNodeWithContentDescription("More formatting options")
        tools.performScrollTo().assertIsDisplayed()
        val imeTop = with(compose.density) { 250.dp.toPx() }
        org.junit.Assert.assertTrue(tools.fetchSemanticsNode().boundsInRoot.bottom <= imeTop)
        compose.onNodeWithText("Cancel").assertIsDisplayed()
        compose.onNodeWithText("Post").assertIsDisplayed().assertIsEnabled().performClick()
        compose.runOnIdle { org.junit.Assert.assertEquals(1, submissions) }
    }
}
