package io.github.cidy02.kudos.account

import android.app.Application
import android.content.Context
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentRepository
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.jsoup.Jsoup
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.concurrent.CopyOnWriteArrayList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h900dp")
class InboxStagedFiltersTest {
    @get:Rule val compose = createComposeRule()

    @Test fun cancellingDiscardsEditsAndApplySendsBothFieldsInOneRequest() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val raw = context.assets.open("fixtures/ao3_inbox_manage.html").bufferedReader().use { it.readText() }
        val fixture = Jsoup.parse(raw).apply { select("img").remove() }.outerHtml()
        val client = InboxFilterFixtureClient(fixture)
        val inbox = AO3InboxRepository(client, pageCache = AO3PageCache())
        val comments = AO3CommentRepository(client, client)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                AccountInboxPane(inbox, comments, "tester", onOpenWorkComments = { _, _ -> })
            }
        }
        val filter = compose.onNodeWithContentDescription("Filter, on: Unread")
        fun openSheet() {
            filter.performClick()
            compose.onNodeWithText("More Filters…").performClick()
        }
        fun option(label: String) = compose.onNode(hasText(label) and hasClickAction())
        compose.waitUntil(10_000) {
            compose.onAllNodes(androidx.compose.ui.test.hasContentDescription("Filter, on: Unread"))
                .fetchSemanticsNodes().isNotEmpty()
        }
        openSheet()
        option("Unreplied").performClick().assertIsSelected()
        option("Oldest").performClick().assertIsSelected()
        assertEquals(1, client.inboxRequests.size)
        compose.onNodeWithContentDescription("Cancel").performClick()
        assertEquals(1, client.inboxRequests.size)

        openSheet()
        option("Unread").assertIsSelected()
        option("Newest").assertIsSelected()
        option("Unreplied").assertIsNotSelected()
        compose.onNodeWithText("Apply").performClick()
        compose.waitForIdle()
        assertEquals(1, client.inboxRequests.size)

        openSheet()
        option("Newest").assertIsSelected()
        option("Reset Filters").performClick()
        option("Unread").assertIsNotSelected()
        option("Read").performClick().assertIsSelected()
        option("Unreplied").performClick().assertIsSelected()
        option("Oldest").performClick().assertIsSelected()
        assertEquals(1, client.inboxRequests.size)
        compose.onNodeWithText("Apply").performClick()
        compose.waitUntil(10_000) { client.inboxRequests.size >= 2 }
        compose.waitForIdle()
        assertEquals(2, client.inboxRequests.size)
        val applied = client.inboxRequests.last().toHttpUrl()
        assertEquals("true", applied.queryParameter("filters[read]"))
        assertEquals("false", applied.queryParameter("filters[replied_to]"))
        assertEquals("asc", applied.queryParameter("filters[date]"))
    }
}

private class InboxFilterFixtureClient(private val html: String) : AO3Client, AO3AuthenticatedClient {
    val inboxRequests = CopyOnWriteArrayList<String>()

    override fun username() = "tester"
    override fun sessionGeneration() = 1

    override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
        if (!url.toHttpUrl().encodedPath.endsWith("/inbox")) return AO3Result.Failure(AO3Error.NotFound)
        inboxRequests.add(url)
        return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), html))
    }

    override suspend fun getAuthenticated(url: String) = get(url, emptyMap())

    override suspend fun postAuthenticated(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String>
    ): AO3Result<AO3HttpResponse> = error("Filtering must never write")
}
