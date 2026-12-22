package io.github.cidy02.kudos.library

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.assertWidthIsEqualTo
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasParent
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.settings.SettingsLibraryPage
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.detail.WorkDetailDates
import java.nio.file.Files
import java.time.Instant
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w320dp-h1100dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LibraryDashboardParityTest {
    @get:Rule val compose = createComposeRule()

    private val directory = Files.createTempDirectory("kudos-library-dashboard")
    private val settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private lateinit var database: KudosDatabase
    private lateinit var works: WorkRepository
    private lateinit var settings: SettingsRepository
    private lateinit var library: LibraryRepository
    private lateinit var queues: ReadingQueueRepository
    private val opened = mutableListOf<LibrarySectionKind>()
    private val theme = mutableStateOf(KudosThemeMode.Light)
    private val fontScale = mutableStateOf(1f)
    private val now = Instant.parse("2026-11-29T12:00:00Z")

    @Before fun setUp() = runBlocking<Unit> {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.getSharedPreferences("library-dashboard", Context.MODE_PRIVATE).edit().clear().commit()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        val files = WorkFileStore(directory)
        // A repository without a tag/metadata client cannot make AO3 requests.
        works = WorkRepository(database, files)
        settings = SettingsRepository(PreferenceDataStoreFactory.create(scope = settingsScope,
            produceFile = { directory.resolve("settings.preferences_pb").toFile() }))
        settings.updateHideMatureContent(false)
        queues = ReadingQueueRepository(database)
        queues.createQueue("Short Reads")
        library = LibraryRepository(works, settings.settings)
        val local = SavedWork(
            title = "Local Edition", author = "A writer", dateAdded = now, downloadedAt = now,
            chapters = "2/2", isFinished = true, hasAo3WorkId = false, lastReadDate = now,
            workFandoms = listOf("Original Work"), wordCount = 2450
        )
        files.writeWorkEpub(local.id, ByteArray(2000))
        works.upsert(local)
        works.upsert(SavedWork(
            title = "Second in the catalogue", author = "B writer", dateAdded = now.minusSeconds(10),
            sourceUrl = "https://www.fanfiction.net/s/123/1/example", isSaved = true, hasEpub = false,
            summary = "A summary for scanning.", wordCount = 1500, chapters = "2/3", kudos = 14,
            dateUpdated = "15 Nov 2026",
            workFreeforms = listOf("Long summary disclosure would be incorrect in this layout")
        ))
        works.upsert(SavedWork(
            title = "Favourite from AO3", author = "C writer", dateAdded = now.minusSeconds(20),
            sourceUrl = "https://archiveofourown.org/works/42", isFavorite = true, hasEpub = false,
            workFandoms = listOf("Doctor Who"), chapters = "1/1"
        ))
        works.upsert(SavedWork(
            title = "Queue-only work", author = "D writer", dateAdded = now.plusSeconds(10),
            sourceUrl = "https://ao3.org/works/43", isQueuedForLater = true, hasEpub = false
        ))
    }

    @After fun tearDown() {
        // TEST-FLAKES round 2: DataStore 1.2 updates the value it serves (so the page shows it)
        // before it renames its temp file into place; deleting the directory in that window
        // failed the test ("Unable to rename … settings.preferences_pb.tmp"). The store's scope is
        // cancelled and waited for first.
        compose.waitForIdle()
        settingsScope.cancel()
        runBlocking { withTimeoutOrNull(5_000) { settingsScope.coroutineContext[Job]?.join() } }
        database.close()
        directory.toFile().deleteRecursively()
    }

    private fun show(section: LibrarySectionKind? = null, libraryChrome: LibraryShellChrome? = null) {
        val chrome = PushedShellChrome()
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(
                LocalDensity provides Density(density.density, fontScale.value),
                LocalPushedShellChrome provides chrome
            ) {
                KudosTheme(theme.value) {
                    Column(Modifier.fillMaxSize().testTag("library-frame")) {
                        Row {
                            val title = chrome.customTitle
                            if (title == null) Spacer(Modifier.weight(1f)) else Text(title, Modifier.weight(1f))
                            chrome.trailingContent?.invoke(this)
                            if (libraryChrome != null) LibraryToolbarActions(libraryChrome)
                        }
                        Box(Modifier.weight(1f)) {
                            LibraryScreen(
                                repository = library, workRepository = works, settingsRepository = settings,
                                queueRepository = queues, section = section, libraryChrome = libraryChrome,
                                onOpenWork = {}, onOpenReader = {},
                                onOpenSection = { opened += it }, ao3ListCount = { if (it.listKey == "Bookmarks") "27" else null }
                            )
                        }
                    }
                }
            }
        }
    }

    private fun waitFor(text: String) = compose.waitUntil(15_000) {
        compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    }

    private fun reach(matcher: SemanticsMatcher, inEditor: Boolean = false) {
        val scroll = if (inEditor) hasScrollAction() and hasAnyAncestor(isDialog()) else hasScrollAction()
        compose.onAllNodes(scroll).onFirst().performScrollToNode(matcher)
    }

    private fun top(text: String, inEditor: Boolean = false): Float {
        val matcher = if (inEditor) hasText(text) and hasAnyAncestor(isDialog()) else hasText(text)
        return compose.onNode(matcher).fetchSemanticsNode().boundsInRoot.top
    }

    @Test fun dashboardUsesTheStoredOrderAndTallyThenOpensTheSelectedShelf() {
        show()
        waitFor("3 works · 1 downloaded · 2 KB")
        assertTrue(top("3 works · 1 downloaded · 2 KB") < top("Favorites"))
        assertTrue(top("Favorites") < top("Collections"))
        assertTrue(top("Collections") < top("Downloaded"))
        compose.onNodeWithText("1 · 2 KB").assertIsDisplayed()
        compose.onNodeWithContentDescription("See All Collections").assertDoesNotExist()
        compose.onNodeWithContentDescription("All Works, 3 works · 1 downloaded · 2 KB")
            .assertHeightIsAtLeast(48.dp).performClick()
        compose.onNodeWithContentDescription("See All Favorites")
            .assertHeightIsAtLeast(48.dp).performClick()
        reach(hasContentDescription("Imported, 2"))
        compose.onNodeWithContentDescription("Queues, 1").assertIsDisplayed()
        compose.onNodeWithContentDescription("Imported, 2").performClick()
        assertEquals(listOf(LibrarySectionKind.AllWorks, LibrarySectionKind.Favorites, LibrarySectionKind.Imported), opened)
        reach(hasText("AO3 History"))
        compose.onNodeWithText("27").assertIsDisplayed()
    }

    @Test fun allWorksUsesNewestFirstLedgerThenSwitchesToGrid() {
        show(LibrarySectionKind.AllWorks)
        waitFor("3 works · newest first")
        assertTrue(top("Local Edition") < top("Second in the catalogue"))
        compose.onNodeWithText("A summary for scanning.").assertIsDisplayed()
        compose.onNodeWithText("♥ 14", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("14 kudos", substring = true).assertExists()
        val expectedDate = WorkDetailDates.displayAbbreviatedDate("15 Nov 2026", Locale.getDefault())
        compose.onNodeWithContentDescription("Updated $expectedDate", substring = true).assertExists()
        compose.onNodeWithContentDescription("Show more").assertDoesNotExist()
        compose.onNodeWithText("Queue-only work").assertDoesNotExist()
        compose.onNodeWithContentDescription("Filter").assertDoesNotExist()
        chooseGrid()
        waitFor("3 works · Grid")
        val first = compose.onNodeWithContentDescription("Local Edition, A writer, Original Work")
        val second = compose.onNodeWithContentDescription("Second in the catalogue, B writer", substring = true)
        val third = compose.onNodeWithContentDescription("Favourite from AO3, C writer, Doctor Who")
        first.assertWidthIsEqualTo(138.dp)
        second.assertWidthIsEqualTo(138.dp)
        third.assertWidthIsEqualTo(138.dp)
        assertEquals(first.fetchSemanticsNode().boundsInRoot.top, second.fetchSemanticsNode().boundsInRoot.top, 0f)
    }

    @Test fun importedCatalogueExcludesAO3AndReportsItsOwnCount() {
        runBlocking {
            works.upsert(SavedWork(
                title = "Saved with an AO3 ID", author = "Another writer", dateAdded = now,
                sourceUrl = "", ao3WorkID = 512, isSaved = true, hasEpub = false
            ))
            works.upsert(SavedWork(
                title = "AO3 short host", author = "Another writer", dateAdded = now,
                sourceUrl = "https://ao3.org/works/513", isSaved = true, hasEpub = false
            ))
        }
        show(LibrarySectionKind.Imported)
        waitFor("2 works · newest first")
        assertTrue(top("Local Edition") < top("Second in the catalogue"))
        compose.onNodeWithText("Favourite from AO3").assertDoesNotExist()
        compose.onNodeWithText("Queue-only work").assertDoesNotExist()
        compose.onNodeWithText("Saved with an AO3 ID").assertDoesNotExist()
        compose.onNodeWithText("AO3 short host").assertDoesNotExist()
    }

    @Test fun shelfSortTalliesFollowTheFilterAndGridState() {
        show(LibrarySectionKind.SavedForLater)
        waitFor("1 work · most recently read or added first")
        compose.onNodeWithContentDescription("Filter").performClick()
        compose.onNodeWithText("Default").performClick()
        compose.onNodeWithText("Title", useUnmergedTree = true).performClick()
        compose.onNodeWithText("Show 1 Work").performClick()
        waitFor("1 work")
        compose.onNodeWithText("1 work · most recently read or added first").assertDoesNotExist()
        chooseGrid()
        waitFor("1 work · Grid")
    }

    @Test fun fandomFilterNarrowsDownloadedWithoutChangingTheAllWorksLink() {
        show()
        waitFor("3 works · 1 downloaded · 2 KB")
        compose.onNodeWithText("Doctor Who").performClick()
        waitFor("Download a work to read it without an internet connection.")
        compose.onNodeWithText("3 works · 1 downloaded · 2 KB").assertIsDisplayed()
        compose.onNodeWithContentDescription("See All Downloaded").assertDoesNotExist()
    }

    @Test fun largestTextKeepsOneShelfTitleAndStacksGridCards() {
        show(LibrarySectionKind.AllWorks)
        waitFor("3 works · newest first")
        chooseGrid()
        compose.runOnIdle { fontScale.value = 2f }
        compose.onAllNodesWithText("All Works").assertCountEquals(1)
        val first = compose.onNodeWithContentDescription("Local Edition, A writer, Original Work")
        val second = compose.onNodeWithContentDescription("Second in the catalogue, B writer", substring = true)
        first.assertWidthIsEqualTo(288.dp)
        assertTrue(first.fetchSemanticsNode().boundsInRoot.bottom <= second.fetchSemanticsNode().boundsInRoot.top)
    }

    private fun chooseGrid() {
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Layout").performClick()
        compose.onNodeWithText("Grid").performClick()
    }

    @Test fun largestTextStacksShelfTilesAndKeepsTargetsReachableInEveryTheme() {
        val buttonsOnly = LibraryPageArrangement.normalized(emptyList(), LibraryPageArrangement.Default.buttons)
        runBlocking { settings.updateLibraryPageArrangement(buttonsOnly) }
        show()
        for (mode in listOf(KudosThemeMode.Light, KudosThemeMode.Dark, KudosThemeMode.Oled, KudosThemeMode.Sepia)) {
            compose.runOnIdle { theme.value = mode; fontScale.value = 2f }
            waitFor("Shelves")
            val wantToRead = compose.onNodeWithContentDescription("Want to Read, 1")
            val readingNow = compose.onNodeWithContentDescription("Reading Now, 0")
            wantToRead.assertWidthIsEqualTo(288.dp).assertHeightIsAtLeast(48.dp).assertIsDisplayed()
            readingNow.assertWidthIsEqualTo(288.dp).assertIsDisplayed()
            assertTrue(wantToRead.fetchSemanticsNode().boundsInRoot.bottom <= readingNow.fetchSemanticsNode().boundsInRoot.top)
            compose.onNodeWithContentDescription("Edit Shelves").assertHeightIsAtLeast(48.dp).assertWidthIsAtLeast(48.dp)
        }
    }

    @Test fun carouselEndsAtTwelveAndMoreOpensTheSameShelfAsSeeAll() {
        var opens = 0
        val tiles = (1..14).toList()
        val open = { opens += 1 }
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.Light) {
                    LibraryDashboardShelf("Finished", tiles.size, "", open) {
                        LibraryShelfCarousel("Finished", tiles, key = { it }, onSeeAll = open) { tile, modifier ->
                            Text("Work $tile", modifier)
                        }
                    }
                }
            }
        }
        compose.onNodeWithText("Work 12").assertExists()
        compose.onNodeWithText("Work 13").assertDoesNotExist()
        compose.onNodeWithContentDescription("See All Finished").performClick()
        compose.onNodeWithContentDescription("2 more in Finished").assertHeightIsAtLeast(48.dp).performClick()
        assertEquals(2, opens)
    }

    @Test fun editShelvesShowsButtonAndAllWorksCountsAndPersistsReorderAndLayout() {
        show()
        waitFor("Favorites")
        reach(hasContentDescription("Edit Shelves"))
        compose.onNodeWithContentDescription("Edit Shelves").performClick()
        compose.onNodeWithText("On the Library page").assertIsDisplayed()
        assertTrue(top("Favorites", inEditor = true) < top("Collections", inEditor = true))
        compose.onNodeWithContentDescription("Move Collections up").performClick()
        compose.waitUntil(15_000) { top("Collections", inEditor = true) < top("Favorites", inEditor = true) }
        compose.onNodeWithContentDescription("Remove Favorites from the Library page").performClick()
        reach(hasContentDescription("Show Imported on the Library page"), inEditor = true)
        compose.onNodeWithText("As shelf buttons").assertExists()
        compose.onNode(hasText("2") and hasAnyAncestor(isDialog())).assertIsDisplayed()
        compose.onNodeWithContentDescription("Show Imported on the Library page").performClick()
        val removeImported = hasContentDescription("Remove Imported from the Library page") and hasAnyAncestor(isDialog())
        compose.waitUntil(15_000) { compose.onAllNodes(removeImported).fetchSemanticsNodes().isNotEmpty() }
        val importedList = hasContentDescription("List") and hasAnyAncestor(hasContentDescription("Imported layout"))
        compose.onNode(importedList).performClick()
        // TEST-FLAKES round 2: each edit is stored by a coroutine; the editor shows List chosen
        // once the stored arrangement has it, so Done does not close over a half-stored edit.
        compose.waitUntil(15_000) {
            compose.onAllNodes(importedList and SemanticsMatcher.expectValue(SemanticsProperties.Selected, true))
                .fetchSemanticsNodes().isNotEmpty()
        }
        reach(hasText("Always in the Library header"), inEditor = true)
        compose.onNodeWithText("Always in the Library header").assertIsDisplayed()
        compose.onNodeWithText("3").assertIsDisplayed()
        compose.onNodeWithContentDescription("Done").performClick()
        waitFor("Collections")
        reach(hasContentDescription("See All Imported"))
        // Scrolling to the shelf's header stops as soon as the header is on screen, which left the
        // header at the bottom edge and its rows below it whenever the page was scrolled down
        // before (where the edits left it varied). The row is scrolled to on its own, and must be
        // a row of the Imported shelf: below that shelf's header.
        reach(hasText("Local Edition"))
        compose.onNodeWithText("Local Edition").assertIsDisplayed()
        val importedHeader = compose.onNodeWithContentDescription("See All Imported").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Local Edition is listed under the Imported header",
            compose.onNodeWithText("Local Edition").fetchSemanticsNode().boundsInRoot.top >= importedHeader.top
        )
        val saved = runBlocking { settings.settings.first().app.libraryPageArrangement }
        assertEquals(listOf("collections", "downloaded", "imported"), saved?.sections?.map { it.id })
        assertEquals("list", saved?.styleOf(LibraryShelf.Imported.id))
    }

    @Test fun selectionKeepsFullRowsAndPutsOrganizingActionsFirst() {
        show(LibrarySectionKind.AllWorks)
        waitFor("3 works · newest first")
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Select").performClick()
        compose.onNodeWithText("Actions").assertIsNotEnabled()
        val row = compose.onNodeWithContentDescription("Favourite from AO3, by C writer")
        row.performClick().assertIsSelected()
        waitFor("1 Selected")
        compose.onNodeWithText("1 of 3 selected · newest first").assertIsDisplayed()
        compose.onNodeWithText("Actions").performClick()
        val order = listOf(
            "Add to Queue", "Add to Collection", "Want to Read", "Tag",
            "Mark as Finished", "Download All", "Favorited"
        )
        assertTrue(order.zipWithNext().all { (first, second) -> top(first) < top(second) })
        compose.onNodeWithText("Want to Read").performClick()
        waitFor("1 Selected")
        compose.onNodeWithText("Actions").performClick()
        waitFor("Remove from Want to Read")
        compose.onNodeWithText("Remove from Want to Read").assertIsDisplayed().performClick()
        compose.onNodeWithText("1 Selected").assertIsDisplayed()
        compose.onNodeWithText("Actions").performClick()
        compose.onNodeWithText("Mark as Finished").performClick()
        waitFor("1 Selected")
        compose.onNodeWithText("Actions").performClick()
        waitFor("Mark as Still Reading")
        compose.onNodeWithText("Mark as Still Reading").assertIsDisplayed().performClick()
        compose.onNodeWithContentDescription("Done").performClick()
        waitFor("All Works")
    }

    @Test fun settingsEditorUsesRealCountsAndFavoritesKeepsItsArrangementIdentity() {
        val arrangement = LibraryPageArrangement.normalized(emptyList(), LibraryPageArrangement.Default.buttons)
        runBlocking { settings.updateLibraryPageArrangement(arrangement) }
        val current = runBlocking { settings.snapshot() }
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                SettingsLibraryPage(settings, current, library, queues, reveal = null)
            }
        }
        compose.onNodeWithText("Edit Shelves").performClick()
        reach(hasContentDescription("Show Favorites on the Library page"), inEditor = true)
        val editor = hasAnyAncestor(isDialog())
        compose.onNode(hasText("Favorites") and editor).assertIsDisplayed()
        compose.onNodeWithText("Favourites").assertDoesNotExist()
        assertEquals("favourites", LibraryShelf.Favourites.id)
        assertEquals("Favourites", LibraryShelf.Favourites.title)

        reach(hasContentDescription("Show Queues on the Library page"), inEditor = true)
        compose.onNode(
            hasText("1") and hasParent(hasAnyDescendant(hasContentDescription("Show Queues on the Library page"))) and editor
        ).assertIsDisplayed()
        reach(hasContentDescription("Show Imported on the Library page"), inEditor = true)
        compose.onNode(
            hasText("2") and hasParent(hasAnyDescendant(hasContentDescription("Show Imported on the Library page"))) and editor
        ).assertIsDisplayed()
        reach(hasText("Always in the Library header"), inEditor = true)
        compose.onNode(hasText("3") and editor).assertIsDisplayed()
    }

    @Test fun selectAllAndBulkDeleteUseTheSelectedCountAndRecentlyDeleted() {
        show(LibrarySectionKind.AllWorks)
        waitFor("3 works · newest first")
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Select").performClick()
        compose.onNodeWithText("Select All").performClick()
        waitFor("3 Selected")
        compose.onNodeWithText("Deselect All").performClick()
        waitFor("Select Works")

        compose.onNodeWithContentDescription("Local Edition, by A writer").performClick().assertIsSelected()
        compose.onNodeWithText("Actions").performClick()
        assertTrue(top("Export EPUBs…") < top("Add to Queue"))
        compose.onNodeWithText("Add to Queue").performClick()
        waitFor("Short Reads")
        compose.onNode(hasText("Done") and hasAnyAncestor(isDialog())).performClick()

        compose.onNodeWithText("Delete").performClick()
        compose.onNodeWithText("Delete 1 work?").assertIsDisplayed()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("1 Selected").assertIsDisplayed()
        compose.onNodeWithText("Delete").performClick()
        compose.onNode(hasText("Delete") and hasAnyAncestor(isDialog())).performClick()
        waitFor("2 works · newest first")
        assertEquals(listOf("Local Edition"), runBlocking { works.listRecentlyDeleted().map { it.title } })
    }

    /**
     * LIB-4, iOS `LibraryView` select mode: the dashboard keeps its carousels with "N of M selected"
     * over them, and "Show Detailed List" / "Show Carousels" switch views without losing the selection.
     */
    @Test fun selectModeKeepsTheDashboardAndTheListToggleKeepsTheSelection() {
        val libraryChrome = LibraryShellChrome()
        show(libraryChrome = libraryChrome)
        waitFor("3 works · 1 downloaded · 2 KB")
        compose.runOnIdle { libraryChrome.actions.onEnterSelect() }
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("0 of 3 selected")).fetchSemanticsNodes().isNotEmpty()
        }
        // Still the dashboard: the shelves are there, the All Works link is not.
        compose.onNodeWithText("Favorites").assertExists()
        compose.onNodeWithText("3 works · 1 downloaded · 2 KB").assertDoesNotExist()
        compose.onAllNodes(hasContentDescription("Favourite from AO3", substring = true)).onFirst().performClick()
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("1 of 3 selected")).fetchSemanticsNodes().isNotEmpty()
        }

        compose.onNodeWithContentDescription("Show Detailed List").performClick()
        compose.onNodeWithContentDescription("Favourite from AO3, by C writer").assertIsSelected()
        compose.onNodeWithContentDescription("1 of 3 selected").assertDoesNotExist()
        compose.onNodeWithText("Favorites").assertDoesNotExist()

        compose.onNodeWithContentDescription("Show Carousels").performClick()
        compose.onNodeWithContentDescription("1 of 3 selected").assertExists()
        compose.onNodeWithText("Favorites").assertExists()
        compose.runOnIdle { assertEquals(false, libraryChrome.selectionShowsList) }

        // Leaving Select and coming back opens on the carousels again (iOS enterSelectMode).
        compose.onNodeWithContentDescription("Show Detailed List").performClick()
        compose.onNodeWithContentDescription("Done").performClick()
        waitFor("3 works · 1 downloaded · 2 KB")
        compose.runOnIdle { libraryChrome.actions.onEnterSelect() }
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("0 of 3 selected")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription("Show Detailed List").assertExists()
    }
}
