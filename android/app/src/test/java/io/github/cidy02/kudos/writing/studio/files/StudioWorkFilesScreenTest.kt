package io.github.cidy02.kudos.writing.studio.files

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.documents.StudioWorkItem
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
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
 * WRITE-8 review P2-3: Work Files behind iOS's `workPrivacyBoundary(.ownManuscript)`. A covered folder names nothing of
 * the work, offers Reveal and Close, and a relock closes the prompt that was open (iOS `onConceal`).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StudioWorkFilesScreenTest {
    @get:Rule val compose = createComposeRule()

    private lateinit var root: Path
    private lateinit var store: WritingDocumentStore
    private val now = Instant.parse("2026-11-02T09:00:00Z")

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-work-files-ui")
        // Inline store calls, as StudioDocumentsScreenTest explains: idling the UI then settles every read.
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { now },
            dispatcher = Dispatchers.Unconfined)
    }

    @After
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    private fun waitFor(matcher: androidx.compose.ui.test.SemanticsMatcher): SemanticsNodeInteraction {
        compose.waitUntil(5_000) { compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        return compose.onAllNodes(matcher, useUnmergedTree = true)[0]
    }

    private fun waitForGone(matcher: androidx.compose.ui.test.SemanticsMatcher) {
        compose.waitUntil(5_000) { compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isEmpty() }
    }

    private fun count(matcher: androidx.compose.ui.test.SemanticsMatcher) =
        compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().size

    @Test
    fun aCoveredFolderNamesNothingAndARelockClosesTheOpenPrompt() {
        val item = runBlocking {
            val work = store.createWork("Harbour Lights")
            store.addChapter(work.id, "Spring Tide")
            store.addChapter(work.id, "Slack Water")
            StudioWorkItem(id = "local:${work.id.uuidString}", localWork = store.openWork(work.id),
                localChapters = store.listChapters(work.id))
        }
        var concealed by mutableStateOf(false)
        var reveals = 0
        var closes = 0
        val controller = StudioWorkFilesController(
            initialWork = item,
            store = store,
            isSignedIn = { false },
            loadAO3Chapters = null,
            isConcealed = { concealed },
        )
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                StudioWorkFilesScreen(
                    controller = controller,
                    isSignedIn = false,
                    onOpen = {},
                    onBack = { closes += 1 },
                    concealed = concealed,
                    onReveal = { reveals += 1 },
                )
            }
        }

        waitFor(hasContentDescription("Actions for 1. Spring Tide")).performClick()
        waitFor(hasText("Delete")).performClick()
        waitFor(hasText("Delete Chapter?"))

        // Hide Mature covers the work: the prompt closes and nothing names the work or its chapters.
        concealed = true
        waitFor(hasText("Hidden mature work"))
        assertEquals(0, count(hasText("Delete Chapter?")))
        assertEquals(0, count(hasText("Harbour Lights")))
        assertEquals(0, count(hasText("Spring Tide", substring = true)))

        waitFor(hasText("Reveal")).performClick()
        waitFor(hasText("Close")).performClick()
        assertEquals(1, reveals)
        assertEquals(1, closes)

        // Revealed again: the folder is back, and the closed prompt stays closed.
        concealed = false
        waitFor(hasText("Harbour Lights"))
        waitForGone(hasText("Hidden mature work"))
        assertEquals(0, count(hasText("Delete Chapter?")))
        assertTrue(runBlocking { store.listChapters(item.localWork!!.id) }.size == 2)
    }
}
