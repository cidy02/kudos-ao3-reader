package io.github.cidy02.kudos.account

import android.app.Application
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.ui.subject.LocalSubjectPalette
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

/** DATA-14: the Account hub's On AO3 and Kudos groups, and More on AO3 signed out, as iOS draws them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AccountHubCopyScreenTest {
    @get:Rule val compose = createComposeRule()

    private fun top(text: String) = compose.onNodeWithText(text, useUnmergedTree = true)
        .fetchSemanticsNode().boundsInRoot.top

    /** iOS `accountAO3Section` and `accountKudosSection`, rows top to bottom. */
    @Test fun onAO3AndKudosGroupsFollowIos() {
        val opened = mutableListOf<String>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                val palette = LocalSubjectPalette.current
                Column {
                    AccountAO3Section(
                        palette = palette,
                        onOpenPreferences = { opened += "preferences" },
                        onOpenDashboard = { opened += "dashboard" },
                        onOpenMoreOnAO3 = { opened += "more" },
                        onOpenAO3 = { opened += "ao3" }
                    )
                    AccountKudosSection(
                        palette = palette,
                        onOpenLocalDrafts = { opened += "local drafts" },
                        backupDetail = "Paused",
                        aboutDetail = "0.2.1",
                        onOpenSettings = { opened += "settings" },
                        onOpenBackup = { opened += "backup" },
                        onOpenAbout = { opened += "about" }
                    )
                }
            }
        }
        compose.waitForIdle()

        // The Inbox is its own card above these groups, not a row in On AO3.
        compose.onAllNodesWithText("Inbox").assertCountEquals(0)
        val rows = listOf(
            "ON AO3", "AO3 Preferences", "My Dashboard", "More on AO3", "Open AO3 in Kudos",
            "KUDOS", "Drafts on This Device", "Settings", "Backup & Sync", "About Kudos"
        )
        val tops = rows.map(::top)
        assertEquals(rows.toString(), tops.sorted(), tops)
        compose.onNodeWithText("Paused").assertExists()
        compose.onNodeWithText("0.2.1").assertExists()

        listOf("Open AO3 in Kudos", "Drafts on This Device", "Backup & Sync", "About Kudos").forEach {
            compose.onNodeWithText(it).performClick()
        }
        assertEquals(listOf("ao3", "local drafts", "backup", "about"), opened)
    }

    /** With the Rich Text beta off there is no Drafts on This Device row and no detail drawn. */
    @Test fun kudosGroupWithoutLocalDraftsOrDetails() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AccountKudosSection(
                    palette = LocalSubjectPalette.current,
                    onOpenSettings = {},
                    onOpenBackup = {},
                    onOpenAbout = {}
                )
            }
        }
        compose.waitForIdle()
        compose.onAllNodesWithText("Drafts on This Device").assertCountEquals(0)
        assertTrue(top("Settings") < top("Backup & Sync"))
        assertTrue(top("Backup & Sync") < top("About Kudos"))
    }

    /** iOS `AccountExternalNavCard.isDisabled` and `nativeUserRow`: signed out, own pages do nothing. */
    @Test fun moreOnAO3SignedOutDimsAccountRowsAndKeepsArchivePages() {
        val opened = mutableListOf<String>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AccountMoreOnAO3Screen(username = null, onOpenWeb = { opened += it })
            }
        }
        compose.waitForIdle()

        compose.onNodeWithText("Open AO3").assertExists()
        compose.onNodeWithText("Gifts").assertHasNoClickAction()
        compose.onNodeWithText("Import works").assertHasNoClickAction()
        val disabled = compose.onNodeWithText("Import works").fetchSemanticsNode()
            .config.contains(SemanticsProperties.Disabled)
        assertTrue("Import works is said to be unavailable", disabled)
        compose.onNodeWithText("Gifts").performClick()
        compose.onNodeWithText("FAQ").performClick()
        assertEquals(listOf("https://archiveofourown.org/faq"), opened)
    }
}
