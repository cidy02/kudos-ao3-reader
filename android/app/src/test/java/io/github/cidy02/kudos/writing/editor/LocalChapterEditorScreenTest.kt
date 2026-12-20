package io.github.cidy02.kudos.writing.editor

import android.app.Application
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The editor as a writer sees it (iOS `LocalChapterEditorScreen` over `ChapterEditorScreen`): the work title over the
 * chapter switcher, the chapter heading and notes, the status line, the ••• menu with only what works here, the For AO3
 * sheet with AO3's limits, a new chapter, and Done saving before it closes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h1600dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LocalChapterEditorScreenTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule val temporary = TemporaryFolder()
    private lateinit var store: WritingDocumentStore
    private lateinit var chrome: PushedShellChrome
    private var closes = 0

    private fun show(summary: String = "", chapters: Int = 1, large: Boolean = false): Pair<UUID, UUID> {
        store = WritingDocumentStore(temporary.newFolder().toPath().resolve("Writing"), deviceID = "test-device")
        val (workID, chapterID) = runBlocking {
            val work = store.createWork("What the Tide Keeps")
            val chapter = store.addChapter(work.id, "Slack Water")
            store.saveChapter(work.id, chapter.copy(summary = summary), "<p>The tide had turned.</p>")
            repeat(chapters - 1) { store.addChapter(work.id, "Spring Tide") }
            work.id to chapter.id
        }
        val recovery = WritingTextRecovery(temporary.newFolder().toPath())
        chrome = PushedShellChrome()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                val density = LocalDensity.current
                val owner = remember {
                    object : LifecycleOwner {
                        override val lifecycle = LifecycleRegistry(this).apply { currentState = Lifecycle.State.RESUMED }
                    }
                }
                CompositionLocalProvider(LocalPushedShellChrome provides chrome, LocalLifecycleOwner provides owner,
                    LocalDensity provides Density(density.density, if (large) 2f else density.fontScale)) {
                    Column {
                        Row { chrome.trailingContent?.invoke(this) }
                        LocalChapterEditorScreen(workID, null, "", store, onClose = { closes++ }, recoveryStore = recovery)
                    }
                }
            }
        }
        return workID to chapterID
    }

    private fun awaitText(text: String, substring: Boolean = false) {
        compose.waitUntil(15_000) { compose.onAllNodesWithText(text, substring = substring).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
    }

    /** The save resumes on the main looper, which only idling runs, so idle between looks. */
    private fun awaitCondition(condition: () -> Boolean) {
        repeat(150) {
            compose.waitForIdle()
            if (condition()) return
            Thread.sleep(100)
        }
        assertTrue("condition not met", condition())
    }

    @Test fun theEditorShowsTheWorkChapterNotesAndStatusLine() {
        show()
        awaitText("CHAPTER 1")
        compose.onNodeWithText("What the Tide Keeps").assertExists()
        compose.onNodeWithText("Ch. 1 · Slack Water").assertExists()
        compose.onNodeWithContentDescription("Chapter 1, Slack Water. Switch chapter").assertExists()
        compose.onNodeWithText("Summary").assertExists()
        compose.onNodeWithText("Notes before the chapter").assertExists()
        compose.onNodeWithText("Notes after the chapter").assertExists()
        compose.onNodeWithText("Shown at the end on AO3").assertExists()
        awaitText("Saved on this device")
        compose.onNodeWithText("0 today · 1,000 to your goal").assertExists()
        compose.onNodeWithContentDescription("Notes").assertExists()
        compose.onNodeWithContentDescription("Done").assertExists()
        // The Rich Text beta is off here, so there is nothing to switch to.
        compose.onNodeWithText("Editing HTML").assertDoesNotExist()
        compose.onNodeWithText("AO3 supports only certain formatting. The toolbar adds formatting that AO3 can keep when you post.")
            .assertExists()
    }

    @Test fun theMoreMenuShowsOnlyWhatWorksHereAndOpensForAO3() {
        show(summary = "s".repeat(1_251))
        awaitText("CHAPTER 1")
        // An over-limit summary is flagged where it sits, collapsed.
        compose.onNodeWithText("1,251 / 1,250").assertExists()
        compose.onNodeWithText("AO3 won't accept more than 1,250 characters").assertExists()
        compose.onNodeWithContentDescription("More: Post, AO3 actions, export").performClick()
        awaitText("Copy as AO3 HTML")
        listOf("Post", "Preview", "Share", "Find", "Save as AO3 Draft", "Work Details", "Edit Tags", "Send to a Beta",
            "Print", "Version History", "Writing Tools", "Delete Chapter").forEach {
            compose.onNodeWithText(it).assertDoesNotExist()
        }
        compose.onNodeWithText("Chapter Title, Summary and Notes").performClick()
        awaitText("CHAPTER TITLE")
        compose.onNodeWithText("For AO3").assertExists()
        compose.onNodeWithText("Story Notes").assertExists()
        compose.onNodeWithText("Add a summary for this chapter").assertDoesNotExist() // the summary isn't empty
        compose.onNodeWithText("Add notes shown before the chapter").assertExists()
    }

    @Test fun storyNotesShowTheirEmptyStateAndPromise() {
        show()
        awaitText("CHAPTER 1")
        compose.onNodeWithContentDescription("Notes").performClick()
        awaitText("No Story Notes")
        compose.onNodeWithText("Story notes belong to this work, stay on this device, and never go to AO3.").assertExists()
        compose.onNodeWithText("New Note").performClick()
        awaitText("New Story Note")
        compose.onNodeWithText("Category").assertExists()
        compose.onNodeWithText("Pinned").assertExists()
        compose.onNodeWithText("Cancel").performClick()
        awaitText("No Story Notes")
    }

    @Test fun aNewChapterOpensAfterSavingAndDeleteNeedsASecondChapter() {
        val (workID, _) = show()
        awaitText("CHAPTER 1")
        compose.onNodeWithContentDescription("Chapter 1, Slack Water. Switch chapter").performClick()
        awaitText("New Chapter")
        compose.onNodeWithText("1 · Slack Water").assertExists()
        compose.onNodeWithText("New Chapter").performClick()
        awaitText("CHAPTER 2")
        awaitText("Ch. 2 · Untitled")
        val chapters = runBlocking { store.listChapters(workID) }
        assertEquals(2, chapters.size)
        compose.onNodeWithContentDescription("More: Post, AO3 actions, export").performClick()
        awaitText("Delete Chapter")
        compose.onNodeWithText("Delete Chapter").performClick()
        awaitText("Delete “Untitled”?")
        compose.onNodeWithText("This moves the chapter to Recently Deleted on this device for 30 days.").assertExists()
        compose.onNodeWithText("Cancel").performClick()
    }

    @Test fun doneSavesTheTitleThenCloses() {
        val (workID, chapterID) = show()
        awaitText("CHAPTER 1")
        compose.onNode(SemanticsMatcher.expectValue(androidx.compose.ui.semantics.SemanticsProperties.ContentDescription,
            listOf("Chapter title"))).assertExists()
        compose.onNodeWithContentDescription("Done").performClick()
        awaitCondition { closes == 1 }
        val stored = runBlocking { store.loadChapter(workID, chapterID) }
        assertEquals("<p>The tide had turned.</p>", stored.bodyHTML)
        assertTrue(chrome.hideTabBar)
    }

    @Test fun atAccessibilitySizesTheHeadingAndStatusStayReachable() {
        show(large = true)
        awaitText("CHAPTER 1")
        compose.onNodeWithText("Ch. 1 · Slack Water").assertIsDisplayed()
        compose.onNodeWithContentDescription("Done").assertIsDisplayed()
        awaitText("Saved on this device")
    }
}
