package io.github.cidy02.kudos.writing.studio

import android.app.Application
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Writing Studio as a writer sees it (iOS `StudioOverviewView`, `StudioShellChrome`, `StudioSignedOutStartWritingCard`,
 * `StudioWritingGoalSheet`), signed out and signed in, against a fake AO3 and invented content.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StudioOverviewScreenTest {
    @get:Rule val compose = createComposeRule()

    private val now = Instant.parse("2026-10-31T10:30:00Z")
    private val document = StudioLocalDocumentSummary(
        workID = UUID.randomUUID(), chapterID = UUID.randomUUID(), workTitle = "What the Tide Keeps",
        chapterTitle = "Slack Water", chapterNumber = 1, totalChapters = 2, wordCount = 640, totalWordCount = 1_200,
        updatedAt = now.minusSeconds(20 * 60), excerpt = "The tide had turned.", ao3WorkID = null,
    )

    private inner class Source : StudioDataSource {
        override suspend fun daySnapshot(now: Instant) = StudioDayLogSnapshot(
            380, 6, (1..7).map { StudioDayWords("2026-10-2$it", "M", it * 50, it == 7) })
        override suspend fun localDocuments() = listOf(document)
        override suspend fun loadDrafts(): AO3Result<AO3DraftsPage> =
            AO3Result.Success(AO3DraftsPage(AO3SearchPage(emptyList(), 1, 1), emptyMap()))
        override suspend fun loadStats(username: String, bypassCache: Boolean): AO3Result<AO3UserStats> =
            AO3Result.Success(AO3UserStats(kudos = 380, hits = 2_170))
        override suspend fun loadInbox(bypassCache: Boolean): AO3Result<AO3InboxPage> = AO3Result.Success(AO3InboxPage(
            listOf(AO3InboxItem(id = 1, commenterName = "quietharbor", subjectTitle = "Chapter 3 of What the Tide Keeps",
                workId = 10, excerpt = "Thank you for this chapter.", postedAgo = "yesterday", isUnread = true,
                isReplied = false, canReply = true)),
            currentPage = 1, totalPages = 1, unreadCount = 1))
    }

    private fun model(signedIn: Boolean): WritingStudioModel {
        val auth = StudioAuth(if (signedIn) "saltwindow" else null, 1)
        return WritingStudioModel(Source(), auth = { auth }, clock = { now }).also { model ->
            runBlocking {
                model.reloadLocalState()
                model.activateAO3State()
                model.loadStats()
            }
        }
    }

    private fun content(large: Boolean = false, body: @Composable () -> Unit) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                val density = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides Density(density.density, if (large) 2f else 1f)) {
                    body()
                }
            }
        }
    }

    @Test
    fun signedOutOverviewWorksOnThisDeviceAndOffersSignIn() {
        val model = model(signedIn = false)
        var goalTaps = 0
        var opened: StudioLocalDocumentTarget? = null
        var signIns = 0
        content {
            StudioOverview(
                model = model, isSignedIn = false, dailyGoal = 500, postedWorks = emptyList(), seriesCount = null,
                collectionsCount = null, draftTitle = { it.title },
                actions = StudioOverviewActions(onTapGoal = { goalTaps++ }, onOpenLocalDocument = { opened = it },
                    onSignIn = { signIns++ }),
            )
        }
        // The Today card speaks as one element (iOS `.accessibilityElement(children: .ignore)`).
        compose.onNodeWithContentDescription("Today: 380 words, of your 500-word goal, 76 percent, 6-day streak")
            .assertIsDisplayed().performClick()
        assertEquals(1, goalTaps)
        compose.onNodeWithText("640 words · edited 20 min ago").assertExists()
        compose.onNodeWithContentDescription("Continue writing What the Tide Keeps").performClick()
        assertEquals(document.chapterID, opened?.chapterID)
        // Signed out, Recent is "Documents" with its count and the New Document tile.
        compose.onNodeWithText("Documents").assertExists()
        compose.onNodeWithContentDescription("New Document").assertExists()
        compose.onNodeWithText("Ready to share it?").assertExists()
        compose.onNodeWithText("Sign In to AO3").performClick()
        assertEquals(1, signIns)
        // No AO3 glances signed out.
        assertTrue(compose.onAllNodesWithText("Comments").fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodesWithText("Kudos").fetchSemanticsNodes().isEmpty())
    }

    @Test
    fun signedInOverviewShowsGlancesAndManageWithoutScreensAndroidLacks() {
        val model = model(signedIn = true)
        var section: StudioSection? = null
        content {
            StudioOverview(
                model = model, isSignedIn = true, dailyGoal = null, postedWorks = emptyList(), seriesCount = "4",
                collectionsCount = null, draftTitle = { it.title },
                actions = StudioOverviewActions(onSelectSection = { section = it }),
            )
        }
        compose.onNodeWithContentDescription("Today: 380 words, daily goal off, 6-day streak").assertExists()
        compose.onNodeWithText("1 needs a reply").assertExists()
        compose.onNodeWithContentDescription(
            "Comment from quietharbor, on What the Tide Keeps, yesterday, Thank you for this chapter.").assertExists()
        compose.onNodeWithContentDescription("Stats, All Years, 380 Kudos, 2,170 Hits").assertExists()
        compose.onNodeWithText("Recent").assertExists()
        compose.onNodeWithContentDescription("Series, 4").assertExists()
        compose.onNodeWithContentDescription("Collections & Challenges").assertExists()
        assertTrue(compose.onAllNodesWithText("Requests").fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodesWithText("Gifts").fetchSemanticsNodes().isEmpty())
        compose.onNodeWithContentDescription("Open Comments").performClick()
        assertEquals(StudioSection.Comments, section)
        compose.onNodeWithContentDescription("Open all documents").performClick()
        assertEquals(StudioSection.Documents, section)
    }

    @Test
    fun sectionBarAtLargeTextNamesLockedSectionsAndSignedOutPanelsOfferLogIn() {
        var selected by mutableStateOf(StudioSection.Overview)
        var logIns = 0
        content(large = true) {
            Column {
                StudioSectionBar(selection = selected, onSelect = { selected = it }, isSignedIn = false, unreadCommentCount = 3)
                if (selected.requiresAccount) {
                    StudioSignedOutSectionPanel(selected, onSignIn = { logIns++ },
                        onBackToOverview = { selected = StudioSection.Overview })
                }
            }
        }
        compose.onNodeWithContentDescription("Comments, needs an AO3 account").performClick()
        compose.onNodeWithText("Comments need an AO3 account").assertExists()
        compose.onNodeWithText("Log In to AO3").performClick()
        assertEquals(1, logIns)
        compose.onNodeWithContentDescription("Stats, needs an AO3 account").performClick()
        compose.onNodeWithText("Stats need an AO3 account").assertExists()
        compose.onNodeWithText("Back to Overview").performClick()
        assertEquals(StudioSection.Overview, selected)
        assertEquals("Comments, 3 unread", studioSectionSpokenLabel(StudioSection.Comments, true, 3))
        assertEquals("Documents", studioSectionSpokenLabel(StudioSection.Documents, false, 3))
    }

    @Test
    fun startWritingCardAndGoalSheet() {
        var starts = 0
        var saved: Int? = null
        var showingSheet by mutableStateOf(false)
        content {
            Column {
                StudioSignedOutStartWritingCard(isCreating = false, onStartWriting = { starts++ })
                if (showingSheet) {
                    StudioWritingGoalSheet(storedGoal = 500, onSave = { saved = it }, onDismiss = { showingSheet = false })
                }
            }
        }
        compose.onNodeWithText("Write without an account").assertExists()
        compose.onNodeWithContentDescription("Start Writing").performClick()
        assertEquals(1, starts)

        compose.runOnIdle { showingSheet = true }
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Writing Goal").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("1,500 words per day").performClick()
        compose.onNodeWithText("Save").performClick()
        compose.waitForIdle()
        assertEquals(1_500, saved)
    }
}
