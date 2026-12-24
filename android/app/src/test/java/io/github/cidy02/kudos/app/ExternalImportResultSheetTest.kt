package io.github.cidy02.kudos.app

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.LocalImportOutcome
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * SHELL-13, iOS `ExternalImportResultView` as `ConcealedWorkSweepTests` drives it for `.importResult`:
 * a covered work is not named and offers no Read Now (`feedbackInHideMode`), a reveal shows it
 * and Read Now opens it (`readNowOpensAnUnratedLocalFileFromContentViewsImportSheet`), and Done
 * closes the sheet.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class ExternalImportResultSheetTest {
    @get:Rule val compose = createComposeRule()

    private val title = "Lanterns Over the Quay"
    private val work = SavedWork(id = "imported-1", title = title, author = "InventedWriter",
        workFandoms = listOf("Invented Fandom"), rating = "Explicit")
    private val notice = ExternalImportNotices.success(work.id, LocalImportOutcome.Imported,
        io.github.cidy02.kudos.files.ImportedFileFormat.HTML)

    private var concealed by mutableStateOf(true)
    private var read: String? = null
    private var done = 0
    private var reveals = 0

    private fun show(shownWork: SavedWork? = work, shownNotice: ExternalImportNotice = notice) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                ExternalImportResultSheet(
                    notice = shownNotice,
                    work = shownWork,
                    concealed = concealed,
                    onReveal = { reveals += 1; concealed = false },
                    onDone = { done += 1 },
                    onRead = { read = it }
                )
            }
        }
        compose.waitUntil(5_000) {
            compose.onAllNodes(androidx.compose.ui.test.hasTestTag(DONE_TAG)).fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test fun aCoveredWorkIsNotNamedAndCannotBeReadUntilRevealed() {
        show()
        compose.onNodeWithText("Added to Your Library").assertExists()
        compose.onNodeWithText("Converted from HTML. Kudos kept the original file.").assertExists()
        compose.onNodeWithTag(CONCEALED_ROW_TAG).assertExists()
        compose.onNodeWithText("Hidden mature work").assertExists()
        assertTrue(nodesWithText(title).isEmpty())
        assertTrue(nodesWithText("Invented Fandom").isEmpty())
        assertTrue(compose.onAllNodes(androidx.compose.ui.test.hasTestTag(READ_NOW_TAG)).fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodes(androidx.compose.ui.test.hasTestTag(WORK_ROW_TAG)).fetchSemanticsNodes().isEmpty())

        compose.onNodeWithTag(CONCEALED_ROW_TAG).performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(androidx.compose.ui.test.hasTestTag(READ_NOW_TAG)).fetchSemanticsNodes().isNotEmpty()
        }
        assertEquals(1, reveals)
        compose.onNodeWithText(title).assertExists()
        compose.onNodeWithTag(READ_NOW_TAG).performClick()
        compose.runOnIdle { assertEquals(work.id, read) }
    }

    @Test fun aVisibleWorkIsShownAndItsRowAlsoReadsIt() {
        concealed = false
        show()
        compose.onNodeWithText(title).assertIsDisplayed()
        compose.onNodeWithText("InventedWriter").assertExists()
        compose.onNodeWithTag(WORK_ROW_TAG).performClick()
        compose.runOnIdle { assertEquals(work.id, read) }
    }

    @Test fun doneClosesWithoutReading() {
        concealed = false
        show()
        compose.onNodeWithTag(DONE_TAG).performClick()
        compose.runOnIdle {
            assertEquals(1, done)
            assertNull(read)
        }
    }

    @Test fun aFailureHasNoWorkAndOnlyDone() {
        show(shownWork = null, shownNotice = ExternalImportNotices.failure("This file isn't a format Kudos can read."))
        compose.onNodeWithText("Couldn't Import This File").assertExists()
        compose.onNodeWithText("This file isn't a format Kudos can read.").assertExists()
        assertTrue(compose.onAllNodes(androidx.compose.ui.test.hasTestTag(READ_NOW_TAG)).fetchSemanticsNodes().isEmpty())
    }

    @Test fun aWorkDeletedSinceTheImportIsNotOffered() {
        concealed = false
        show(shownWork = work.copy(isDeleted = true))
        assertTrue(nodesWithText(title).isEmpty())
        assertTrue(compose.onAllNodes(androidx.compose.ui.test.hasTestTag(READ_NOW_TAG)).fetchSemanticsNodes().isEmpty())
    }

    // Fix round 1, review P3-4: the rule the shell itself uses (ExternalImportResultHost, which
    // KudosApp composes), so a broken covered computation or a dropped tap re-check fails here.
    private val hideOn = io.github.cidy02.kudos.core.model.PrivacySettings(hideMatureContent = true)
    private val off = io.github.cidy02.kudos.core.model.PrivacySettings(hideMatureContent = false)
    private val revealed = PrivacyRevealState(revealedIds = setOf(work.id))
    private var revealedIds: List<String> = emptyList()

    private fun host(
        privacy: io.github.cidy02.kudos.core.model.PrivacySettings,
        reveal: PrivacyRevealState,
        currentWork: () -> SavedWork? = { work },
        currentReveal: () -> PrivacyRevealState = { reveal }
    ) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                ExternalImportResultHost(
                    notice = notice,
                    work = work,
                    privacy = privacy,
                    reveal = reveal,
                    currentWork = currentWork,
                    currentReveal = currentReveal,
                    onReveal = { revealedIds = revealedIds + it },
                    onDone = { done += 1 },
                    onReadNow = { read = it }
                )
            }
        }
        compose.waitUntil(5_000) {
            compose.onAllNodes(androidx.compose.ui.test.hasTestTag(DONE_TAG)).fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun readNowShown() =
        compose.onAllNodes(androidx.compose.ui.test.hasTestTag(READ_NOW_TAG)).fetchSemanticsNodes().isNotEmpty()

    @Test fun theShellCoversAMatureWorkWithHideMatureOnAndRevealsItThroughTheGate() {
        host(hideOn, PrivacyRevealState())
        compose.onNodeWithText("Hidden mature work").assertExists()
        assertTrue(nodesWithText(title).isEmpty())
        assertTrue(!readNowShown())
        compose.onNodeWithTag(CONCEALED_ROW_TAG).performClick()
        compose.runOnIdle { assertEquals(listOf(work.id), revealedIds) }
    }

    @Test fun theShellShowsTheWorkWhenHideMatureIsOff() {
        host(off, PrivacyRevealState())
        compose.onNodeWithText(title).assertExists()
        assertTrue(readNowShown())
    }

    @Test fun theShellShowsARevealedWork() {
        host(hideOn, revealed)
        compose.onNodeWithText(title).assertExists()
        compose.onNodeWithTag(READ_NOW_TAG).performClick()
        compose.runOnIdle { assertEquals(work.id, read) }
    }

    @Test fun readNowChecksTheRevealAgainAtTheTap() {
        // Drawn while revealed; the reveal is gone by the tap (the app went to the background).
        host(hideOn, revealed, currentReveal = { PrivacyRevealState() })
        compose.onNodeWithTag(READ_NOW_TAG).performClick()
        compose.onNodeWithTag(WORK_ROW_TAG).performClick()
        compose.runOnIdle { assertNull(read) }
    }

    @Test fun readNowChecksTheWorkAgainAtTheTap() {
        host(off, PrivacyRevealState(), currentWork = { work.copy(isDeleted = true) })
        compose.onNodeWithTag(READ_NOW_TAG).performClick()
        compose.runOnIdle { assertNull(read) }
    }

    private fun nodesWithText(text: String) = compose.onAllNodes(
        androidx.compose.ui.test.hasText(text, substring = true), useUnmergedTree = true
    ).fetchSemanticsNodes()
}
