package io.github.cidy02.kudos.ui.components

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import kotlinx.coroutines.test.TestScope
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The shell's toast host and the shared pill (iOS `UndoToastOverlay`, `ActionToast`,
 * `QueueAddedToast`). Mirrors KudosTests/QueueQuickAddTests.toastActionsStackAtAX5WithTwoFullHitTargets.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h900dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ActionToastHostTest {
    @get:Rule val compose = createComposeRule()

    private lateinit var center: ActionToastCenter

    // Never advanced: the auto-dismiss timers are ActionToastCenterTest's; here a toast stays up.
    private val timers = TestScope()

    @Composable
    private fun Host(fontScale: Float = 1f) {
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale)) {
            KudosTheme(KudosThemeMode.Light) {
                center = androidx.compose.runtime.remember { ActionToastCenter(timers) }
                Box(Modifier.fillMaxSize()) {
                    ActionToastHost(center, Modifier.align(Alignment.BottomCenter))
                }
            }
        }
    }

    @Test fun undoToastShowsAndUndoRunsOnce() {
        compose.setContent { Host() }
        var undone = 0
        compose.runOnIdle { center.showUndo("Moved to Recently Deleted.") { undone += 1 } }
        compose.onNodeWithText("Moved to Recently Deleted.").assertExists()
        compose.onNodeWithText("Undo").assertHeightIsAtLeast(44.dp).assertWidthIsAtLeast(44.dp).performClick()
        compose.waitForIdle()
        assertEquals(1, undone)
        compose.onNodeWithText("Moved to Recently Deleted.").assertDoesNotExist()
    }

    @Test fun undoToastOffersDismissToTalkBack() {
        compose.setContent { Host() }
        compose.runOnIdle { center.showUndo("Removed from Offline.") {} }
        val actions = compose.onNodeWithText("Removed from Offline.", useUnmergedTree = true)
            .fetchAncestorsCustomActions()
        assertTrue(actions.contains("Dismiss"))
    }

    @Test fun queueToastShowsUndoThenChangeAndChangeDispatches() {
        compose.setContent { Host() }
        var changed = 0
        compose.runOnIdle { center.showQueueAdded(ReadingQueue(name = "Offline"), change = { changed += 1 }) {} }
        compose.onNodeWithText("Added to Offline").assertExists()
        val undo = compose.onNodeWithText("Undo").getBoundsInRoot()
        val change = compose.onNodeWithText("Change").getBoundsInRoot()
        assertTrue("Undo comes before Change, side by side.", undo.right <= change.left)
        assertEquals(undo.top, change.top)
        compose.onNodeWithText("Change").performClick()
        compose.waitForIdle()
        assertEquals(1, changed)
        compose.runOnIdle { assertNull(center.current) }
    }

    // iOS QueueQuickAddTests.toastActionsStackAtAX5WithTwoFullHitTargets
    @Test fun actionsStackAtAccessibilityTextSizesWithFullHitTargets() {
        compose.setContent { Host(fontScale = 2f) }
        compose.runOnIdle { center.showQueueAdded(ReadingQueue(name = "Offline"), change = {}) {} }
        val message = compose.onNodeWithText("Added to Offline").getBoundsInRoot()
        val undo = compose.onNodeWithText("Undo").getBoundsInRoot()
        val change = compose.onNodeWithText("Change").getBoundsInRoot()
        assertTrue("The message sits above the buttons.", message.bottom <= undo.top)
        assertTrue("Change stacks below Undo.", undo.bottom <= change.top)
        compose.onNodeWithText("Undo").assertHeightIsAtLeast(44.dp)
        compose.onNodeWithText("Change").assertHeightIsAtLeast(44.dp)
    }

    private fun androidx.compose.ui.test.SemanticsNodeInteraction.fetchAncestorsCustomActions(): List<String> {
        var node: androidx.compose.ui.semantics.SemanticsNode? = fetchSemanticsNode()
        val labels = mutableListOf<String>()
        while (node != null) {
            node.config.getOrNull(androidx.compose.ui.semantics.SemanticsActions.CustomActions)
                ?.forEach { labels += it.label }
            node = node.parent
        }
        return labels
    }
}
