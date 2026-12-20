package io.github.cidy02.kudos.reader

import android.app.Application
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import io.github.cidy02.kudos.reader.readium.ReadiumTocAdapter
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Brief 3dl: the reader's Contents sheet has what its sibling sheets and iOS's have. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ReaderContentsSheetTest {
    @get:Rule val compose = createComposeRule()

    private val ready = ReaderSection("ch1.xhtml", "Chapter 1: The Arcade", ReaderSectionKind.CHAPTER, 0, 1)
    private val pending = ReaderSection("ch2.xhtml", "Chapter 2: Nine Minutes", ReaderSectionKind.CHAPTER, 1, 2)

    @Test fun chapterActionsAreRevealedBySwipeAndNeedAKnownPosition() {
        val selected = mutableListOf<ReaderSection>()
        val bookmarked = mutableListOf<ReaderSection>()
        val noted = mutableListOf<ReaderSection>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, 2f)) {
                    ReaderContentsSheet(listOf(ready, pending), emptyList(), emptyList(),
                        onSelectSection = { selected += it }, onSelectAnnotation = {}, onDeleteAnnotation = {},
                        onBookmarkSection = { bookmarked += it }, onAddNoteToSection = { noted += it },
                        startPercent = { if (it == ready) 0 else null })
                }
            }
        }
        val readyRow = "1, ${ready.title}"
        val pendingRow = "2, ${pending.title}"
        compose.onNodeWithText("Bookmark").assertDoesNotExist()
        compose.onNodeWithText("Add Note").assertDoesNotExist()
        compose.onNodeWithContentDescription(readyRow).performTouchInput { swipeLeft() }
        compose.onNodeWithText("Bookmark").assertIsDisplayed().performClick()
        assertEquals(listOf(ready), bookmarked)
        compose.onNodeWithContentDescription(readyRow).performTouchInput { swipeLeft() }
        compose.onNodeWithText("Add Note").performClick()
        assertEquals(listOf(ready), noted)
        compose.onNodeWithContentDescription(pendingRow).performTouchInput { swipeLeft() }
        compose.onNodeWithText("Bookmark").assertDoesNotExist()
        compose.onNodeWithText("Add Note").assertDoesNotExist()
        compose.onNodeWithText("Go").performClick()
        assertEquals(listOf(pending), selected)
    }

    /** A86: TalkBack can't swipe a row open, so the row offers the same actions in its menu. */
    @Test fun chapterActionsAreInTalkBacksActionsMenu() {
        val bookmarked = mutableListOf<ReaderSection>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                ReaderContentsSheet(listOf(ready, pending), emptyList(), emptyList(),
                    onSelectSection = {}, onSelectAnnotation = {}, onDeleteAnnotation = {},
                    onBookmarkSection = { bookmarked += it }, onAddNoteToSection = {},
                    startPercent = { if (it == ready) 0 else null })
            }
        }
        fun actions(label: String) = compose.onNodeWithContentDescription(label).fetchSemanticsNode()
            .config.getOrNull(SemanticsActions.CustomActions).orEmpty()
        assertEquals(listOf("Go", "Bookmark", "Add Note"), actions("1, ${ready.title}").map { it.label })
        assertEquals(listOf("Go"), actions("2, ${pending.title}").map { it.label })
        compose.runOnIdle { actions("1, ${ready.title}").first { it.label == "Bookmark" }.action() }
        assertEquals(listOf(ready), bookmarked)
    }

    /**
     * READ-11 (iOS board 28): numbered story chapters, the current one's place, "read" before it
     * and time estimates after it; front matter unnumbered and `.other` not listed. The start
     * percent is only the actions' readiness signal now, as on iOS, and is not drawn.
     */
    @Test fun theSheetHasATitleADoneAndEachChaptersPlace() {
        var done = 0
        var selected: ReaderSection? = null
        val sections = listOf(
            ReaderSection("pre.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null),
            ReaderSection("ch1.xhtml", "Instruments", ReaderSectionKind.CHAPTER, 1, 1),
            ReaderSection("ch2.xhtml", "The Salt Road", ReaderSectionKind.CHAPTER, 2, 2),
            ReaderSection("ch3.xhtml", "White Ground", ReaderSectionKind.CHAPTER, 3, 3),
            ReaderSection("misc.xhtml", "Section 5", ReaderSectionKind.OTHER, 4, null)
        )
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                ReaderContentsSheet(
                    sections = sections,
                    bookmarks = emptyList(), highlights = emptyList(),
                    onSelectSection = { selected = it }, onSelectAnnotation = {}, onDeleteAnnotation = {},
                    onDone = { done++ },
                    startPercent = { 50 },
                    title = "The Lantern Keeper",
                    currentSpineIndex = 2,
                    currentChapterProgression = 0.22,
                    storyChapterWords = listOf(1000, 1000, 3600),
                    progressLabel = ReaderContentsLabels.progress(22, 273)
                )
            }
        }
        compose.onNodeWithText("The Lantern Keeper").assertExists()
        compose.onNodeWithText("22% of the work · about 4 hr 10 min left").assertExists()
        compose.onNodeWithContentDescription("Preface").assertExists()
        compose.onNodeWithContentDescription("1, Instruments, read").assertExists()
        compose.onNodeWithContentDescription("2, The Salt Road, 22% · reading").assertExists()
        compose.onNodeWithContentDescription("3, White Ground, 18 min").assertExists().performClick()
        compose.runOnIdle { assertEquals(sections[3], selected) }
        compose.onNodeWithContentDescription("Section 5", substring = true).assertDoesNotExist()
        compose.onNodeWithText("50%").assertDoesNotExist()
        compose.onNodeWithContentDescription("Done").performClick()
        assertEquals(1, done)
        compose.onNodeWithText("Bookmarks").performClick()
        compose.onNodeWithText("No Bookmarks Yet").assertExists()
    }

    /** iOS `ReaderContentsLabels.segmentTitle`: the mark lists carry their counts. */
    @Test fun segmentTitlesCountTheMarks() {
        val mark = io.github.cidy02.kudos.core.model.ReadingAnnotation(workID = "book", kindRaw = "bookmark",
            chapterTitle = "Chapter", progression = 0.42)
        val highlight = io.github.cidy02.kudos.core.model.ReadingAnnotation(workID = "book", kindRaw = "highlight",
            chapterTitle = "Chapter", selectedText = "Passage")
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                ReaderContentsSheet(listOf(ready), listOf(mark), listOf(highlight, highlight.copy(id = "second")),
                    onSelectSection = {}, onSelectAnnotation = {}, onDeleteAnnotation = {}, title = "A Work")
            }
        }
        compose.onNodeWithText("Contents").assertExists()
        compose.onNodeWithText("Bookmarks · 1").assertExists()
        compose.onNodeWithText("Highlights · 2").performClick()
        compose.onAllNodesWithText("Passage").assertCountEquals(2)
    }

    @Test fun aFileStartsWhereItsFirstPositionDoes() {
        assertEquals(
            mapOf("ch1.xhtml" to 0, "ch2.xhtml" to 50),
            ReadiumTocAdapter.startPercents(listOf(
                "OEBPS/ch1.xhtml" to 0.0, "OEBPS/ch1.xhtml" to 0.25,
                "OEBPS/ch2.xhtml" to 0.496, "OEBPS/ch2.xhtml" to 0.75, "OEBPS/nav.xhtml" to null
            ))
        )
    }
}
