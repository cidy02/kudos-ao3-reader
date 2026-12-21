package io.github.cidy02.kudos.writing.studio.documents

import android.app.Application
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.studio.StudioAuth
import io.github.cidy02.kudos.writing.studio.files.StudioRecentlyDeletedScreen
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.Dispatchers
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
 * Documents as a writer sees it signed out (iOS `Studio-Documents`, `Studio-Files`, Recently Deleted), against a
 * temporary manuscript store with invented content.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StudioDocumentsScreenTest {
    @get:Rule val compose = createComposeRule()

    private lateinit var root: Path
    private lateinit var store: WritingDocumentStore
    private val now = Instant.parse("2026-11-02T09:00:00Z")

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-documents-ui")
        // The store's default lane is `Dispatchers.IO.limitedParallelism(1)`, shared by every store in the test JVM, so a
        // screen's read finished on another thread and raced the 5-second wall-clock waits below (run 50674198523,
        // attempt 2: the bin never listed "Set aside" in time, though it did in attempt 1). Unconfined runs each store
        // call inline on the main looper, inside the coroutine that asked, so idling the UI settles the screen.
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { now },
            dispatcher = Dispatchers.Unconfined)
    }

    @After
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    private fun waitFor(description: String, substring: Boolean = false): SemanticsNodeInteraction {
        val matcher = hasContentDescription(description, substring = substring)
        compose.waitUntil(5_000) { compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        return compose.onAllNodes(matcher, useUnmergedTree = true)[0]
    }

    private fun waitForText(text: String): SemanticsNodeInteraction {
        compose.waitUntil(5_000) { compose.onAllNodes(hasText(text), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        return compose.onAllNodes(hasText(text), useUnmergedTree = true)[0]
    }

    /** A plain condition (not a node lookup): idle the main looper between looks, since that is where the work runs. */
    private fun awaitCondition(condition: () -> Boolean) {
        repeat(50) {
            compose.waitForIdle()
            if (condition()) return
            Thread.sleep(100)
        }
        assertTrue("condition not met", condition())
    }

    private fun showDocuments(model: StudioDocumentsModel, actions: StudioDocumentsActions) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                StudioDocumentsSection(
                    model = model,
                    store = store,
                    drafts = null,
                    draftsError = null,
                    isLoadingDrafts = false,
                    isSignedIn = false,
                    now = now,
                    actions = actions,
                    onRetryAO3 = {},
                    onRefresh = {},
                )
            }
        }
    }

    @Test
    fun pagesShowTheFeaturedManuscriptAndLooseDraftsAndAddAChapterSignedOut() {
        val opened = mutableListOf<Pair<UUID?, UUID?>>()
        var created = 0
        val model = StudioDocumentsModel(store, postedSource = null, auth = { StudioAuth(null, 1) }, clock = { now })
        val manuscript = runBlocking {
            store.createWork("What the Tide Keeps").also {
                store.addChapter(it.id, "Spring Tide")
                store.addChapter(it.id, "Slack Water")
            }
        }
        runBlocking {
            val loose = store.createWork("A Stray Scene")
            store.addChapter(loose.id, "")
            model.reloadLocal()
        }
        showDocuments(model, StudioDocumentsActions(
            onOpenLocal = { workID, chapterID, _ -> opened += workID to chapterID },
            onLocalDocumentCreated = { created += 1 },
        ))

        waitForText("Manuscripts")
        waitForText("Loose Drafts")
        waitFor("What the Tide Keeps, On this device · 2 chapters")
        waitFor("A Stray Scene,", substring = true)

        waitFor("Add chapter to What the Tide Keeps").performClick()
        awaitCondition { opened.isNotEmpty() }
        assertEquals(manuscript.id, opened.single().first)
        assertEquals(1, created)
        assertEquals(3, runBlocking { store.listChapters(manuscript.id) }.size)
    }

    @Test
    fun filesShowImportFoldersRecentlyDeletedAndTheStorageLine() {
        var openedBin = 0
        var openedFolder: String? = null
        val model = StudioDocumentsModel(store, postedSource = null, auth = { StudioAuth(null, 1) }, clock = { now })
        val work = runBlocking {
            store.createWork("What the Tide Keeps").also { store.addChapter(it.id, "Spring Tide") }
        }
        runBlocking {
            val gone = store.createWork("Set aside")
            store.deleteWork(gone.id)
            model.reloadLocal()
        }
        showDocuments(model, StudioDocumentsActions(
            onOpenRecentlyDeleted = { openedBin += 1 },
            onOpenWorkFiles = { openedFolder = it },
        ))

        waitForText("Files").performClick()
        waitFor("Import a Document", substring = true)
        waitForText("Folders")
        waitFor("Recently Deleted, 1 document · kept for 30 days").performClick()
        assertEquals(1, openedBin)
        waitFor("What the Tide Keeps,", substring = true).performClick()
        assertTrue(openedFolder?.startsWith("local:") == true)
        assertEquals(work.id, StudioWorkItemRegistry.localWorkID(openedFolder!!))
    }

    @Test
    fun recentlyDeletedListsTheBinAndRestoresAWork() {
        var changes = 0
        val gone = runBlocking { store.createWork("Set aside").also { store.deleteWork(it.id) } }
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                StudioRecentlyDeletedScreen(store = store, onChanged = { changes += 1 }, onBack = {}, clock = { now })
            }
        }
        waitForText("Set aside")
        compose.onAllNodes(hasContentDescription("Actions for Set aside"), useUnmergedTree = true)[0].performClick()
        waitForText("Restore").performClick()
        waitForText("Recently Deleted Is Empty")
        assertEquals(1, changes)
        assertEquals(listOf(gone.id), runBlocking { store.listWorks() }.map { it.id })
    }

    /** WRITE-8 review P3-2: Delete Now asks first; Cancel keeps the item, Delete Now removes it for good. */
    @Test
    fun recentlyDeletedDeleteNowAsksThenRemovesTheWorkForGood() {
        var changes = 0
        val gone = runBlocking { store.createWork("Set aside").also { store.deleteWork(it.id) } }
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                StudioRecentlyDeletedScreen(store = store, onChanged = { changes += 1 }, onBack = {}, clock = { now })
            }
        }
        waitForText("Set aside")
        compose.onAllNodes(hasContentDescription("Actions for Set aside"), useUnmergedTree = true)[0].performClick()
        waitForText("Delete Now").performClick()
        waitForText("Delete Permanently?")
        waitForText("Cancel").performClick()
        awaitCondition {
            compose.onAllNodes(hasText("Delete Permanently?"), useUnmergedTree = true).fetchSemanticsNodes().isEmpty()
        }
        assertEquals(0, changes)
        assertEquals(listOf(gone.id), runBlocking { store.listRecentlyDeleted() }.map { it.id })

        compose.onAllNodes(hasContentDescription("Actions for Set aside"), useUnmergedTree = true)[0].performClick()
        waitForText("Delete Now").performClick()
        waitForText("Delete Permanently?")
        // The alert's own button, once the closing menu's item has left the tree.
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("Delete Now"), useUnmergedTree = true).fetchSemanticsNodes().size == 1
        }
        compose.onAllNodes(hasText("Delete Now"), useUnmergedTree = true)[0].performClick()
        waitForText("Recently Deleted Is Empty")
        assertEquals(1, changes)
        assertTrue(runBlocking { store.listRecentlyDeleted() }.isEmpty())
        assertTrue(runBlocking { store.listWorks() }.isEmpty())
    }

    /** WRITE-8 review P3-2: a chapter row restores into its work, at its old place. */
    @Test
    fun recentlyDeletedRestoresAChapterIntoItsWork() {
        var changes = 0
        val work = runBlocking {
            store.createWork("What the Tide Keeps").also { work ->
                store.addChapter(work.id, "Spring Tide")
                val slack = store.addChapter(work.id, "Slack Water")
                store.addChapter(work.id, "Neap")
                store.deleteChapter(work.id, slack.id)
            }
        }
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                StudioRecentlyDeletedScreen(store = store, onChanged = { changes += 1 }, onBack = {}, clock = { now })
            }
        }
        waitForText("Slack Water")
        compose.onAllNodes(hasContentDescription("Actions for Slack Water"), useUnmergedTree = true)[0].performClick()
        waitForText("Restore").performClick()
        waitForText("Recently Deleted Is Empty")
        assertEquals(1, changes)
        assertEquals(listOf("Spring Tide", "Slack Water", "Neap"), runBlocking { store.listChapters(work.id) }.map { it.title })
        assertEquals(listOf(work.id), runBlocking { store.listWorks() }.map { it.id })
    }
}
