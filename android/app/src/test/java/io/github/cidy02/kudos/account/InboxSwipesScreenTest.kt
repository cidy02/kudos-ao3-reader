package io.github.cidy02.kudos.account

import android.app.Application
import android.content.Context
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import org.jsoup.Jsoup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Board 40's Inbox rows on screen: the swipes, the "…" with Inbox Settings on AO3, the
 * screen-reader actions, and the Mail-style time. Built from the debug fixture; nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h900dp")
class InboxSwipesScreenTest {
    @get:Rule val compose = createComposeRule()

    private class Client(private val html: String) : AO3Client, AO3AuthenticatedClient {
        val posts = AtomicInteger()
        override fun username() = "tester"
        override fun sessionGeneration() = 1
        override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
            if (url.contains("/inbox")) AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), html))
            else AO3Result.Failure(AO3Error.NotFound)
        override suspend fun getAuthenticated(url: String) = get(url, emptyMap())
        override suspend fun postAuthenticated(url: String, formFields: List<Pair<String, String>>,
            headers: Map<String, String>): AO3Result<AO3HttpResponse> {
            posts.incrementAndGet()
            return AO3Result.Failure(AO3Error.NotFound)
        }
    }

    private fun showInbox(onOpenInboxSettings: () -> Unit = {}): Client {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val raw = context.assets.open("fixtures/ao3_inbox_manage.html").bufferedReader().use { it.readText() }
        val client = Client(Jsoup.parse(raw).apply { select("img").remove() }.outerHtml())
        val inbox = AO3InboxRepository(client, pageCache = AO3PageCache())
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AccountInboxPane(inbox, InboxWorkAuthorsSource.None, "tester",
                    onOpenWorkComments = { _, _ -> }, onOpenInboxSettings = onOpenInboxSettings)
            }
        }
        compose.waitUntil(10_000) { compose.onAllNodes(rowTag(9001)).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        return client
    }

    private fun rowTag(id: Long) = SemanticsMatcher("Inbox row $id") {
        it.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.TestTag) == "Inbox row $id"
    }

    /** iOS `AccountInboxScreen.toolbarContent`: "…" holds Select and Inbox Settings on AO3. */
    @Test fun theMoreMenuOpensInboxSettingsOnAO3() {
        var opened = 0
        showInbox(onOpenInboxSettings = { opened++ })
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Select").assertExists()
        compose.onNodeWithText("Inbox Settings on AO3").performClick()
        compose.runOnIdle { assertEquals(1, opened) }
    }

    /** iOS: trailing Read beside Delete, and Delete asks first with its own copy; nothing is sent. */
    @Test fun aTrailingSwipeOffersReadAndDeleteAndDeleteAsksFirst() {
        val client = showInbox()
        compose.onNodeWithTag("Inbox row 9001").performTouchInput { swipeLeft() }
        compose.waitForIdle()
        compose.onNodeWithText("Read").assertExists()
        compose.onNodeWithText("Delete").performClick()
        compose.onNodeWithText("Delete this notification from your AO3 Inbox?").assertExists()
        compose.onNodeWithText("This removes the notification from your AO3 Inbox. The comment stays on AO3.")
            .assertExists()
        compose.onNodeWithText("Cancel").performClick()
        compose.waitForIdle()
        assertEquals("a swipe never sends by itself", 0, client.posts.get())
    }

    /** iOS `accessibilityActions`: the swipes' and menu's actions are named for a screen reader. */
    @Test fun aRowCarriesItsActionsForAScreenReader() {
        showInbox()
        // The first row with actions is ReaderOne's: unread, with a Reply link and a checkbox.
        val labels = compose.onAllNodes(SemanticsMatcher("has custom actions") {
            it.config.getOrNull(SemanticsActions.CustomActions)?.any { action -> action.label == "Copy Link" } == true
        }).fetchSemanticsNodes().first().config[SemanticsActions.CustomActions].map { it.label }
        assertTrue(labels.toString(), labels.containsAll(listOf("Reply", "Copy Link", "Mark Read", "Delete From Inbox")))
    }

    /** iOS `AO3InboxTimeLabelTests`: Mail-style times against Sat 24 Oct 2026, 14:00 UTC. */
    @Test fun inboxTimesReadAsMailDoes() {
        val saved = Locale.getDefault()
        Locale.setDefault(Locale.US)
        try {
            val now = ZonedDateTime.of(2026, 10, 24, 14, 0, 0, 0, ZoneOffset.UTC)
            val today = inboxTimeLabel("Sat 24 Oct 2026 9:12AM UTC", now)
            assertTrue(today, today.startsWith("9:12") && today.endsWith("AM"))
            assertEquals("Yesterday", inboxTimeLabel("Fri 23 Oct 2026 9:12AM UTC", now))
            assertEquals("Tue", inboxTimeLabel("Tue 20 Oct 2026 9:12AM UTC", now))
            assertEquals("Oct 12", inboxTimeLabel("Mon 12 Oct 2026 9:12AM UTC", now))
            assertEquals("Sep 20, 2025", inboxTimeLabel("Sat 20 Sep 2025 9:12AM UTC", now))
            assertEquals("Wed", inboxTimeLabel("3 days ago", now))
            assertEquals("Oct 10", inboxTimeLabel("2 weeks ago", now))
            assertEquals("sometime", inboxTimeLabel("sometime", now))
            assertEquals("", inboxTimeLabel("  ", now))
        } finally {
            Locale.setDefault(saved)
        }
    }
}
