package io.github.cidy02.kudos.backup

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ImportBackupChoicesTest {
    @get:Rule val compose = createComposeRule()
    private val savedZone = java.util.TimeZone.getDefault()
    private val savedLocale = java.util.Locale.getDefault()

    // The contents card formats the export day in the default zone and locale (iOS does the same);
    // pin both so 12:00Z on Oct 20 is "Oct 20" whatever zone and language the test JVM has.
    @org.junit.Before fun pinZoneAndLocale() {
        java.util.TimeZone.setDefault(java.util.TimeZone.getTimeZone("UTC"))
        java.util.Locale.setDefault(java.util.Locale.US)
    }

    @org.junit.After fun restoreZoneAndLocale() {
        java.util.TimeZone.setDefault(savedZone)
        java.util.Locale.setDefault(savedLocale)
    }

    /** iOS `BackupImportSheet.chooseStep`: the contents card, Merge selected, one Restore button. */
    @Test
    fun chooseStepShowsTheContentsCardTheTwoModesAndOneRestoreButton() {
        show(preview(localWorkCount = 1, hasReplaceableRecords = true), archiveBytes = 31_000_000)
        compose.onNodeWithText("Restore Backup").assertExists()
        compose.onNodeWithText("Kudos backup, Oct 20").assertExists()
        compose.onNodeWithText("1 work · 2 queues · 0 collections · 31 MB").assertExists()
        compose.onNodeWithText("Saved links").assertExists()
        compose.onNodeWithText("Custom fonts").assertExists()
        compose.onNodeWithText(BackupRestoreCopy.mergeTitle).assertIsSelected()
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).assertIsNotSelected()
        compose.onNodeWithText(BackupRestoreCopy.mergeDetail).assertExists()
        compose.onNodeWithText(BackupRestoreCopy.replaceDetail).assertExists()
        compose.onAllNodesWithText("Restore").assertCountEquals(1)
        compose.onNodeWithText(BackupRestoreCopy.replaceNote).assertExists()
    }

    @Test
    fun replaceIsOfferedWhenABookmarkWouldBeRemovedAndNotOnlyWhenThereAreWorks() {
        show(preview(localWorkCount = 0, hasReplaceableRecords = true))
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).assertExists()
    }

    @Test
    fun anEmptyLibraryOffersMergeAloneAndRestoreMerges() {
        show(preview(localWorkCount = 0, hasReplaceableRecords = false))
        compose.onNodeWithText(BackupRestoreCopy.mergeTitle).assertIsSelected()
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).assertDoesNotExist()
        compose.onNodeWithText(BackupRestoreCopy.replaceNote).assertDoesNotExist()
        compose.onNodeWithText("Restore").performClick()
        compose.runOnIdle {
            assertEquals(1, merges)
            assertFalse(reviewing)
        }
    }

    /** iOS: Restore with Merge selected merges at once; nothing asks again. */
    @Test
    fun restoreWithMergeSelectedMerges() {
        show(preview(localWorkCount = 3, hasReplaceableRecords = true))
        compose.onNodeWithText("Restore").performClick()
        compose.runOnIdle {
            assertEquals(1, merges)
            assertFalse(reviewing)
        }
    }

    /** iOS: Restore with Replace selected opens the Replace step in the same sheet; Cancel goes back. */
    @Test
    fun restoreWithReplaceSelectedOpensTheReplaceStepAndCancelReturnsToTheChoice() {
        show(preview(localWorkCount = 3, willRemove = 2, hasReplaceableRecords = true))
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).performClick()
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).assertIsSelected()
        compose.onNodeWithText(BackupRestoreCopy.mergeTitle).assertIsNotSelected()
        compose.onNodeWithText("Restore").performClick()
        compose.runOnIdle {
            assertEquals(0, merges)
            assertTrue(reviewing)
        }
        compose.onNodeWithText("Remove 2 works that are not in this backup").assertExists()
        compose.onNodeWithTag(ReplaceLibraryConfirmTag).assertIsNotEnabled()
        compose.onNodeWithText("Cancel").performClick()
        compose.runOnIdle { assertFalse(reviewing) }
        // The reader's choice is kept: changing their mind about Replace is not about importing.
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).assertIsSelected()
    }

    /** Nothing is replaced until the removal is ticked and the delay has passed (enabled here). */
    @Test
    fun replaceLibraryRunsOnlyFromTheEnabledConfirmButton() {
        replaceEnabled = true
        show(preview(localWorkCount = 3, willRemove = 2, hasReplaceableRecords = true), syncEnabled = true)
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).performClick()
        compose.onNodeWithText("Restore").performClick()
        compose.onNodeWithText("Pause Library Sync on this device").assertExists()
        compose.onNodeWithTag(ReplaceLibraryConfirmTag).assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(listOf(true), replaces) }
    }

    @Test
    fun theReplaceStepsFooterExplainsThatOmittedKindsAreKept() {
        show(preview(localWorkCount = 1, hasReplaceableRecords = true))
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).performClick()
        compose.onNodeWithText("Restore").performClick()
        compose.onNodeWithText(
            "Replace only changes this device. Removed works go to Recently Deleted and " +
                "can return through Merge; saved links, saved searches, reading history, stars, " +
                "and fandom visits the backup does not list are deleted completely and " +
                "remembered as deleted, so Merge will not bring them back; a kind of data an " +
                "older backup leaves out entirely is kept. To restore everything, import the " +
                "saved copy and choose Replace."
        ).assertExists()
    }

    @Test
    fun farFewerWorksShowsOnlyWhileReplaceIsBeingReviewed() {
        show(
            preview(
                localWorkCount = 40,
                fileWorkCount = 30,
                willAdd = 2,
                willRemove = 20,
                inBoth = 28,
                hasReplaceableRecords = true
            )
        )
        compose.onNodeWithText(FAR_FEWER).assertDoesNotExist()
        openReplace()
        compose.onNodeWithText(FAR_FEWER).assertExists()
    }

    @Test
    fun aSmallerFileThatIsNotALargeRemovalDoesNotWarnOnReview() {
        show(
            preview(
                localWorkCount = 100,
                fileWorkCount = 10,
                willAdd = 0,
                willRemove = 19,
                inBoth = 10,
                hasReplaceableRecords = true
            )
        )
        openReplace()
        compose.onNodeWithText(FAR_FEWER).assertDoesNotExist()
    }

    private fun openReplace() {
        compose.onNodeWithText(BackupRestoreCopy.replaceTitle).performClick()
        compose.onNodeWithText("Restore").performClick()
        compose.onNodeWithText("Works in your library").assertExists()
    }

    private var reviewing by mutableStateOf(false)
    private var replaceSelected by mutableStateOf(false)
    private var merges = 0
    private var replaceEnabled = false
    private val replaces = mutableListOf<Boolean>()

    private fun show(preview: BackupImportPreview, archiveBytes: Long? = null, syncEnabled: Boolean = false) {
        reviewing = false
        replaceSelected = false
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Box(Modifier.fillMaxSize()) {
                    ImportBackupChoices(
                        pending = PendingBackupImport(
                            file = null,
                            preview = preview,
                            manifest = KudosBackupManifest(
                                version = BackupVersion.CURRENT,
                                // The zone and locale are pinned before each test, so this reads "Oct 20" anywhere.
                                exportedAt = "2026-10-20T12:00:00Z",
                                works = listOf(BackupWork(id = "00000000-0000-4000-8000-000000000001", title = "W", author = "A")),
                                readingQueues = List(2) { BackupReadingQueue(id = "q$it", name = "Q$it") },
                                collections = emptyList()
                            ),
                            syncEnabled = syncEnabled,
                            archiveByteCount = archiveBytes
                        ),
                        reviewingReplace = reviewing,
                        replaceSelected = replaceSelected,
                        acknowledgeRemoval = false,
                        pauseSync = true,
                        replaceEnabled = replaceEnabled,
                        onReviewingReplace = { reviewing = it },
                        onReplaceSelected = { replaceSelected = it },
                        onAcknowledgeRemoval = {},
                        onPauseSync = {},
                        onDismiss = {},
                        onMerge = { merges++ },
                        onReplace = { replaces += it }
                    )
                }
            }
        }
    }

    private fun preview(
        localWorkCount: Int,
        fileWorkCount: Int = 0,
        willAdd: Int = 0,
        willRemove: Int = 0,
        inBoth: Int = 0,
        hasReplaceableRecords: Boolean
    ) = BackupImportPreview(
        localWorkCount = localWorkCount,
        fileWorkCount = fileWorkCount,
        willAdd = willAdd,
        willRemove = willRemove,
        inBoth = inBoth,
        hasReplaceableRecords = hasReplaceableRecords
    )

    private companion object {
        const val FAR_FEWER = "This backup has far fewer works than your current library."
    }
}
