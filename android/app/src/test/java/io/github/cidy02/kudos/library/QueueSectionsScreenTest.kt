package io.github.cidy02.kudos.library

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.testing.IdlingRoomExecutor
import io.github.cidy02.kudos.testing.onExecutor
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * LIB-5: the queue page's four sections, the New banner's two actions and Sort New.
 *
 * TEST-FLAKES round 2: the v2 rule runs the screen's coroutines on the main thread, and the
 * database runs on its own executor that the rule waits for. With the v1 rule and Room's shared
 * pool, Sort New's first card load went on on a Room thread after its first query, and the
 * swipe-hint wait sometimes ran out in CI.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class QueueSectionsScreenTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var database: KudosDatabase
    private lateinit var works: WorkRepository
    private lateinit var queues: ReadingQueueRepository
    private val directory = Files.createTempDirectory("kudos-queue-sections")
    private var queueId = ""
    private val roomExecutor = IdlingRoomExecutor()

    private fun work(n: Int, title: String) = SavedWork(
        id = "${n}f000000-0000-4000-8000-00000000000$n", title = title, author = "Anonymous",
        sourceUrl = "https://archiveofourown.org/works/${700 + n}", isSaved = true, chapters = "1/1", isComplete = true
    )

    @Before fun setUp(): Unit = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries()
            .onExecutor(roomExecutor).build()
        compose.registerIdlingResource(roomExecutor)
        works = WorkRepository(database, WorkFileStore(directory))
        queues = ReadingQueueRepository(database)
        val lined = work(1, "Lined work")
        val second = work(2, "Second lined")
        val fresh = work(3, "Fresh work")
        val waiting = work(4, "Waiting work").copy(
            chapters = "3/?", isComplete = false, knownChapterCount = 3, lastSpineIndex = 2, lastScrollFraction = 1.0
        )
        val done = work(5, "Done work").copy(isFinished = true)
        listOf(lined, second, fresh, waiting, done).forEach { works.upsert(it) }
        val queue = queues.createQueue("Summer", keepsWorksOffline = false)
        queueId = queue.id
        queues.addWork(queue.id, lined.id, enqueueMissingEpub = false)
        queues.addWork(queue.id, second.id, enqueueMissingEpub = false)
        queues.addWork(queue.id, fresh.id, enqueueMissingEpub = false, state = ReadingQueueMembershipStates.NEW,
            origin = QueueMembershipOrigin.manual)
        queues.addWork(queue.id, waiting.id, enqueueMissingEpub = false)
        queues.addWork(queue.id, done.id, enqueueMissingEpub = false)
    }

    @After fun tearDown() {
        // A read the page started finishes before the database closes under it.
        compose.waitForIdle()
        database.close(); roomExecutor.shutdown(); directory.toFile().deleteRecursively()
    }

    /** A wait that, when it runs out, says what the screen showed instead. */
    private fun awaitShown(what: String, timeoutMillis: Long = 5_000, condition: () -> Boolean) {
        try {
            compose.waitUntil(timeoutMillis, condition)
        } catch (timeout: androidx.compose.ui.test.ComposeTimeoutException) {
            throw AssertionError("Not shown: $what. On screen:\n" +
                compose.onAllNodes(isRoot(), useUnmergedTree = true).printToString(maxDepth = Int.MAX_VALUE), timeout)
        }
    }

    private fun show(content: @Composable () -> Unit) {
        val chrome = PushedShellChrome()
        compose.setContent { KudosTheme(themeMode = KudosThemeMode.Light) {
            CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                Column { Row { chrome.trailingContent?.invoke(this) }; content() }
            }
        } }
    }

    private fun showPage() = show {
        QueuePageScreen(queues, queueId, { 0L }, workRepository = works, onOpenWork = {}, onOpenReader = {}, onManageQueue = {})
    }

    private fun stateOf(title: String): String = runBlocking {
        queues.listWorks(queueId).first { it.work?.title == title }.membership.stateRaw
    }

    // iOS ReadingQueueBrowser: New banner, Up next, In line, Waiting with its caption, Finished collapsed.
    @Test fun thePageDrawsTheFourSections() {
        showPage()
        // iOS `newSectionHeader`: the banner is one button, "Sort 1 new work", valued by its subtitle;
        // its drawn title and subtitle are not separate TalkBack elements.
        compose.waitUntil(15_000) { compose.onAllNodesWithContentDescription("Sort 1 new work").fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(
            hasContentDescription("Sort 1 new work") and
                SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "Added today")
        ).assertExists()
        compose.onNodeWithText("In line").assertExists()
        compose.onNodeWithText("Waiting").assertExists()
        compose.onNodeWithText(ReadingQueueSectionKind.WAITING_CAPTION).assertExists()
        compose.onNodeWithContentDescription("Finished, 1 work").assertExists()
        // The page's other works are drawn; Finished stays collapsed until its header is tapped.
        assertTrue(compose.onAllNodesWithContentDescription("Second lined", substring = true, useUnmergedTree = true)
            .fetchSemanticsNodes().isNotEmpty())
        compose.onAllNodesWithContentDescription("Done work", substring = true, useUnmergedTree = true)
            .assertCountEquals(0)
        // The header can sit below the fold of the test window: scroll to it before the tap.
        compose.onNodeWithContentDescription("Finished, 1 work").performScrollTo().performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodesWithContentDescription("Done work", substring = true, useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty()
        }
    }

    // iOS `sortAllIntoLine`: one tap under the banner sorts every New work into line.
    @Test fun sortIntoLineUnderTheBannerSortsTheNewWorks() {
        showPage()
        compose.waitUntil(15_000) { compose.onAllNodesWithContentDescription("Sort all into line").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("Sort all into line").performClick()
        compose.waitUntil(5_000) { stateOf("Fresh work") == ReadingQueueMembershipStates.IN_LINE }
        compose.waitUntil(5_000) { compose.onAllNodesWithContentDescription("Sort 1 new work").fetchSemanticsNodes().isEmpty() }
    }

    // iOS QueueSortNewView: Sort opens one card at a time; Keep, then All sorted.
    @Test fun sortOpensSortNewAndKeepSortsTheWork() {
        showPage()
        compose.waitUntil(15_000) { compose.onAllNodesWithContentDescription("Sort 1 new work").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("Sort 1 new work").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Sort New").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("1 of 1 · Summer").assertExists()
        // iOS `swipeHint` is drawn but hidden from VoiceOver; here it is drawn and hidden from TalkBack.
        // The hint is drawn with the first card, which can land a frame after the subtitle under load.
        awaitShown("the swipe hint") {
            compose.onAllNodesWithTag(QUEUE_SORT_SWIPE_HINT_TAG, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithTag(QUEUE_SORT_SWIPE_HINT_TAG, useUnmergedTree = true).assertExists()
        compose.onAllNodesWithText("Swipe left to drop, right to keep", useUnmergedTree = true).assertCountEquals(0)
        compose.onNodeWithContentDescription("Keep in queue").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("All sorted").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("1 kept · 0 left for later · 0 dropped").assertExists()
        assertEquals(ReadingQueueMembershipStates.IN_LINE, stateOf("Fresh work"))
        compose.onNodeWithText("Undo").performClick()
        compose.waitUntil(5_000) { stateOf("Fresh work") == ReadingQueueMembershipStates.NEW }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("1 of 1 · Summer").fetchSemanticsNodes().isNotEmpty() }
    }
}
