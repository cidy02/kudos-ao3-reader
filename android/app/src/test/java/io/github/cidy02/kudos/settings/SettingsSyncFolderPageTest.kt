package io.github.cidy02.kudos.settings

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.backup.BackupSyncFolderSummaryRow
import io.github.cidy02.kudos.backup.FolderSyncSnapshot
import io.github.cidy02.kudos.backup.SyncFolderDisplayCopy
import io.github.cidy02.kudos.backup.SyncResult
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** DATA-12: the Sync Folder page's sections as iOS `SettingsSyncFolderPage` draws them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1600dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsSyncFolderPageTest {
    @get:Rule val compose = createComposeRule()

    private val calls = mutableListOf<String>()

    private fun showSection(sync: FolderSyncSnapshot, syncing: Boolean = false) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Box(Modifier.fillMaxSize()) {
                    FolderSyncSettingsSection(
                        folderStatus = sync,
                        isPreparing = false,
                        isSyncing = syncing,
                        onChooseFolder = { calls += "choose" },
                        onSyncNow = { calls += "sync" },
                        onDisconnect = { calls += "disconnect" },
                        onToggleAutoSync = { calls += "auto:$it" },
                        onShowSyncDetails = { calls += "details" }
                    )
                }
            }
        }
    }

    private val connected = FolderSyncSnapshot(
        isConnected = true, folderDisplayName = "Kudos", lastSyncAt = Instant.now().minusSeconds(120),
        isDirty = true, autoSyncEnabled = true
    )

    @Test fun aConnectedFolderShowsItsHeadingStatusAndEveryRowInIosOrder() {
        showSection(connected)
        compose.onNodeWithText("Sync folder").assertExists()
        compose.onNodeWithText("Kudos", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Changes pending · synced 2 min ago", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Pending", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Choose Sync Folder").assertDoesNotExist()
        compose.onNodeWithText(SyncFolderDisplayCopy.footerText).assertExists()
        compose.onNodeWithText("Your library stays on this device; it just stops syncing.").assertExists()

        compose.onNodeWithText("Sync Now").performClick()
        compose.onNodeWithText("Sync Details").performClick()
        compose.onNodeWithText("Change Folder").performClick()
        compose.onNodeWithText("Remove This Device from Sync").performClick()
        compose.runOnIdle { assertEquals(listOf("sync", "details", "choose", "disconnect"), calls) }
    }

    /** iOS: Sync Now and Change Folder wait while a sync runs; Remove waits too. */
    @Test fun syncingDisablesTheActionsAndSaysSo() {
        showSection(connected, syncing = true)
        compose.onNodeWithText("Sync Now").assertIsNotEnabled()
        compose.onNodeWithText("Change Folder").assertIsNotEnabled()
        compose.onNodeWithText("Remove This Device from Sync").assertIsNotEnabled()
        compose.onNodeWithText("Sync Details").assertIsEnabled()
        // Once as the status line and once beside the progress mark.
        compose.onAllNodesWithText("Syncing library…", useUnmergedTree = true).assertCountEquals(2)
    }

    @Test fun noFolderOffersOnlyChooseSyncFolderAndTheFooter() {
        showSection(FolderSyncSnapshot(isConnected = false, folderDisplayName = ""))
        compose.onNodeWithText("Choose Sync Folder").performClick()
        compose.onNodeWithText("Sync Now").assertDoesNotExist()
        compose.onNodeWithText("Remove This Device from Sync").assertDoesNotExist()
        compose.onNodeWithText(SyncFolderDisplayCopy.footerText).assertExists()
        compose.onNodeWithText("Your library stays on this device; it just stops syncing.").assertDoesNotExist()
        compose.runOnIdle { assertEquals(listOf("choose"), calls) }
    }

    /** iOS `FolderSyncDetailsView`: the status, and a note when no sync has run this session. */
    @Test fun syncDetailsShowsTheStatusAndSaysWhenNoSyncHasRun() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FolderSyncDetailsContent(connected.copy(lastError = "No access"), null, onDismiss = {})
            }
        }
        compose.onNodeWithText("Pending Changes").assertExists()
        compose.onNodeWithText("Last Error").assertExists()
        compose.onNodeWithText("No sync has run yet this session.").assertExists()
        compose.onNodeWithText("Last Sync Result").assertDoesNotExist()
    }

    @Test fun syncDetailsListsTheLastResult() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FolderSyncDetailsContent(connected, SyncResult.Success(foldedConflicts = 2, restoredWorks = 3), onDismiss = {})
            }
        }
        compose.onNodeWithText("Last Sync Result").assertExists()
        compose.onNodeWithText("Conflicts Folded").assertExists()
        compose.onNodeWithText("Works Restored").assertExists()
        compose.onNodeWithText("Last Error").assertDoesNotExist()
        compose.onNodeWithText("No sync has run yet this session.").assertDoesNotExist()
    }

    /** iOS `SettingsBackupPage`'s Sync Folder row: the hub's word and the folder's line, and it opens the page. */
    @Test fun theBackupPagesSummaryRowOpensTheSyncFolderPage() {
        var opened = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                BackupSyncFolderSummaryRow(connected.copy(lastSyncAt = null)) { opened++ }
            }
        }
        compose.onNodeWithText("Sync Folder", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("On", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Kudos · Not synced yet", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Sync Folder").performClick()
        compose.runOnIdle { assertEquals(1, opened) }
    }
}
