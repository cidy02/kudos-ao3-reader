package io.github.cidy02.kudos.comments

import android.app.Application
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentAuthor
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The comment menu's "Mute <name>" (iOS `CommentMenuItems`, CommentThreadRow.swift): shown in the
 * section with Edit and Delete for another reader's comment, and a tap hands the screen the account
 * behind the name. Nothing is read or sent from the menu itself.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h1200dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CommentMuteMenuScreenTest {
    @get:Rule val compose = createComposeRule()

    private val avery = AO3Comment(
        id = "comment_42",
        author = AO3CommentAuthor("Avery Writes",
            profileUrl = "https://archiveofourown.org/users/Avery_Archive/pseuds/Avery%20Writes",
            username = "Avery_Archive"),
        date = "",
        body = "Invented comment body.",
        deletePath = "/comments/42"
    )

    private fun show(comment: AO3Comment, username: String?, onMute: ((AO3AuthorRoute) -> Unit)?) {
        val handlers = CommentThreadHandlers({}, {}, {}, {}, {}, {}, {}, isSignedIn = username != null,
            currentUsername = username, onMute = onMute)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CommentActionRowLayout(comment, LocalKudosTokens.current.scopePalette, handlers)
            }
        }
        compose.onNodeWithContentDescription("More actions for ${comment.author.name}'s comment").performClick()
        compose.waitForIdle()
    }

    @Test fun anotherReadersCommentOffersMuteAndHandsOverTheAccount() {
        val muted = mutableListOf<AO3AuthorRoute>()
        show(avery, "WorkOwner") { muted += it }
        compose.onNodeWithText("Delete Comment").assertExists()
        compose.onNodeWithText("Mute Avery Writes").performClick()
        compose.waitForIdle()
        assertEquals(listOf(AO3AuthorRoute("Avery_Archive", "Avery Writes")), muted)
        compose.onAllNodesWithText("Mute Avery Writes").assertCountEquals(0)
    }

    @Test fun ownCommentOffersNoMute() {
        val muted = mutableListOf<AO3AuthorRoute>()
        show(avery.copy(editPath = "/comments/42/edit"), "avery_archive") { muted += it }
        compose.onNodeWithText("Edit Comment").assertExists()
        compose.onAllNodesWithText("Mute Avery Writes").assertCountEquals(0)
        assertTrue(muted.isEmpty())
    }

    @Test fun signedOutOrUnwiredOffersNoMute() {
        show(avery, null) { }
        compose.onNodeWithText("Copy Link").assertExists()
        compose.onAllNodesWithText("Mute Avery Writes").assertCountEquals(0)
    }

    @Test fun aScreenThatCannotSendOffersNoMute() {
        show(avery, "Reader", null)
        compose.onNodeWithText("Copy Link").assertExists()
        compose.onAllNodesWithText("Mute Avery Writes").assertCountEquals(0)
    }
}
