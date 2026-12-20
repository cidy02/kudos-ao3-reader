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
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { now })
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
        compose.waitUntil(5_000) { opened.isNotEmpty() }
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
}
