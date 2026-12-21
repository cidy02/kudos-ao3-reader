package io.github.cidy02.kudos.settings

import android.app.Application
import android.content.Context
import android.net.Uri
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.core.app.ActivityOptionsCompat
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.Density
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.navigation.compose.rememberNavController
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.LibraryPageSection
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.core.model.ReaderThemeSetting
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.testing.IdlingRoomExecutor
import io.github.cidy02.kudos.testing.onExecutor
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.CustomFontRepository
import io.github.cidy02.kudos.files.FileWriteResult
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.work.WorkTagsRepository
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkAvailabilitySweep
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Path
import java.nio.file.Files
import java.time.Instant
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w320dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsSet1ParityTest {
    private val compose = createComposeRule()
    private val root = Files.createTempDirectory("settings-set1")
    private val context get() = ApplicationProvider.getApplicationContext<Context>()
    private var database: KudosDatabase? = null
    private val roomExecutor = IdlingRoomExecutor()
    private val repository = SettingsRepository(object : DataStore<Preferences> {
        override val data = MutableStateFlow(emptyPreferences())
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(data.value).also { data.value = it }
    })

    @get:Rule val rules: RuleChain = RuleChain.outerRule(object : ExternalResource() {
        override fun after() {
            database?.close()
            roomExecutor.shutdown()
            root.toFile().deleteRecursively()
        }
    }).around(compose)

    // TEST-FLAKES round 2: the database's own Room threads, which the rule waits for; Room's
    // default pool is shared by the whole test JVM (the storage total did not show within 5 s).
    private fun openDatabase() = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
        .onExecutor(roomExecutor).build()
        .also { database = it; compose.registerIdlingResource(roomExecutor) }

    private fun show(scale: Float = 1f, content: @Composable (KudosSettings) -> Unit) {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
                val settings by repository.settings.collectAsState(initial = KudosSettings.Defaults)
                KudosTheme(KudosThemeMode.Light) { content(settings) }
            }
        }
    }

    private fun assertOrder(vararg labels: String) {
        val positions = labels.map { compose.onNodeWithText(it, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top }
        assertTrue("Expected top-to-bottom order for ${labels.toList()}, got $positions",
            positions.zipWithNext().all { (a, b) -> a < b })
    }

    @Test fun hubShowsIosGroupsLiveValuesAndTheBugShortcut() {
        runBlocking {
            repository.updateReaderTheme(ReaderThemeSetting.Dark)
            repository.updateMatchAppReaderTheme(false)
            repository.updateAutoPreserveSmallSeries(true)
            repository.updateAutoPreserveSeriesThreshold(9)
            repository.updateLibraryPageArrangement(LibraryPageArrangement.normalized(
                listOf(LibraryPageSection(LibraryShelf.Downloaded.id)), emptyList()
            ))
        }
        var bugReports = 0
        show { settings ->
            SettingsHubScreen(rememberNavController(), settings, null, "Menlo", onReportBug = { bugReports++ },
                onOpenBackup = {})
        }
        assertOrder(
            "Reading", "Appearance", "Font", "Reader", "Listening",
            "Changes here affect Kudos, not your AO3 account", "Downloads & storage",
            "Downloads", "Preservation", "Reading Queues", "Library & sync", "Library",
            "Backup", "Sync Folder", "Import", "Account & privacy", "AO3 Account", "Privacy",
            "About", "About Kudos", "Report a Bug"
        )
        for (value in listOf("Light, Dark reader", "Menlo", "Auto up to 9 works", "1 shown", "Not signed in")) {
            compose.onNodeWithText(value).assertExists()
        }
        compose.onNodeWithText("Report a Bug").performClick()
        assertEquals(1, bugReports)
        compose.onNode(hasSetTextAction()).performTextInput("typeface")
        compose.onNodeWithText("Font").assertExists()
        compose.onNodeWithText("Library & sync").assertDoesNotExist()
        compose.onNode(hasSetTextAction()).performTextReplacement("storage")
        compose.onNodeWithText("Downloads").assertExists()
        compose.onNodeWithText("Font").assertDoesNotExist()
    }

    @Test fun appearanceShowsSeparateThemeTilesAndTextSizeBeforeTheRemainingSections() {
        runBlocking { repository.updateMatchAppReaderTheme(false) }
        show { SettingsAppearancePage(repository, it) }
        assertOrder("Theme", "App Theme", "System", "Match app and reader theme", "Reader Theme",
            "Reader Text Size", "Accent colour", "Lists", "Work Symbols", "Covers",
            "Use art from the work when there is some", "Customize Theme")
        val tiles = compose.onAllNodesWithContentDescription("OLED theme")
        tiles.assertCountEquals(2)
        tiles[1].performClick()
        compose.waitUntil(5_000) { runBlocking { repository.snapshot().reader.readerTheme == ReaderThemeSetting.Oled } }
        tiles[1].assertIsSelected()
        compose.onNodeWithText("You can choose different themes for Kudos and the reader.").assertExists()
    }

    @Test
    @Config(qualifiers = "en-rUS-w320dp-h640dp")
    fun appearanceCanScrollFromThemeToCustomizeOnAShortPhoneAtLargestText() {
        runBlocking { repository.updateMatchAppReaderTheme(false) }
        show(scale = 2f) { SettingsAppearancePage(repository, it) }
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("Customize Theme"))
        compose.onNodeWithText("Customize Theme").assertIsDisplayed().assertHasClickAction()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("Theme"))
        compose.onNodeWithText("Theme").assertIsDisplayed()
    }

    @Test fun fontRowsHaveTheReaderFaceAndWriteTheExistingFontId() {
        val fonts = CustomFontRepository(openDatabase().customFontDao(), FontFileStore(root), repository)
        show { SettingsFontPage(repository, it, fonts) }
        assertOrder("Font", "Reading fonts", "System", "New York", "Georgia", "Palatino",
            "Times New Roman", "Helvetica Neue", "Avenir", "Menlo", "Add Font…")
        for ((label, family) in listOf("New York" to FontFamily.Serif,
            "Avenir" to FontFamily.SansSerif, "Menlo" to FontFamily.Monospace)) {
            val layouts = mutableListOf<TextLayoutResult>()
            compose.onNodeWithText(label, useUnmergedTree = true)
                .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
            assertEquals(family, layouts.single().layoutInput.style.fontFamily)
        }
        compose.onNodeWithText("Menlo").performClick().assertIsSelected()
        assertEquals("menlo", runBlocking { repository.snapshot().reader.readerFontId })
    }

    @Test fun importedFontPreviewUsesTheInstalledTypeface() {
        val fonts = CustomFontRepository(openDatabase().customFontDao(), FontFileStore(root), repository)
        val bytes = checkNotNull(javaClass.getResourceAsStream(
            "/cross-platform/ios-sync-folder/KudosLibrary/Fonts/kudos-cross-platform-fixture.ttf"
        )).use { it.readBytes() }
        val font = runBlocking {
            val imported = fonts.importFont("Kudos Fixture", "fixture.ttf", bytes).getOrThrow()
            repository.updateReaderFontId("system")
            imported
        }
        show { SettingsFontPage(repository, it, fonts) }
        val row = compose.onNodeWithText("Kudos Fixture", useUnmergedTree = true)
        compose.waitUntil(5_000) {
            if (compose.onAllNodesWithText("Kudos Fixture").fetchSemanticsNodes().isEmpty()) return@waitUntil false
            val layouts = mutableListOf<TextLayoutResult>()
            row.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
            val family = layouts.single().layoutInput.style.fontFamily
            family != null && family != FontFamily.Default
        }
        assertOrder("Menlo", "Kudos Fixture", "Add Font…")
        compose.onNodeWithText("Kudos Fixture").performClick().assertIsSelected()
        assertEquals(font.selectionId, runBlocking { repository.snapshot().reader.readerFontId })
    }

    @Test fun libraryShowsTheActualShelfCountAndEditsTheExistingArrangementAndSymbols() {
        runBlocking {
            repository.updateLibraryPageArrangement(LibraryPageArrangement.normalized(
                listOf(LibraryPageSection(LibraryShelf.Downloaded.id), LibraryPageSection("futureShelf")), emptyList()
            ))
        }
        show { SettingsLibraryPage(repository, it) }
        assertOrder("Shelves", "Edit Shelves", "Work lists", "Symbols", "Recently Deleted",
            "Keep deleted works for", "Confirm before deleting", "Show zero counts")
        compose.onNodeWithText("1 shown").assertExists()
        compose.onNodeWithText("${WorkRepository.RECOVERY_WINDOW.toDays()} days").assertExists()
        compose.onNodeWithText("Row puts the four symbols under the title. Grid keeps them in a square beside it.")
            .assertExists()
        compose.onNodeWithText("Grid").performClick().assertIsSelected()
        assertEquals(WorkSymbolPlacement.Beside, runBlocking { repository.snapshot().app.workSymbolPlacement })
        compose.onNodeWithText("Edit Shelves").performClick()
        compose.onNodeWithContentDescription("Show Favorites on the Library page").performClick()
        // A-LIB-1's Edit Shelves closes with a Material check icon labelled "Done".
        compose.onNodeWithContentDescription("Done").performClick()
        compose.onNodeWithText("2 shown").assertExists()
        assertTrue(runBlocking { repository.snapshot().app.libraryPageArrangement!!.sections.any { it.id == "futureShelf" } })
    }

    @Test fun queueSettingsKeepTheirOrderAtLargestTextAndShareTheStoredSeriesLimit() {
        var opened = false
        show(scale = 2f) { SettingsReadingQueuesPageWrapper({ opened = true }, repository, it) }
        assertOrder("Queue Storage", "Auto-preserve small series", "Series limit: 5",
            "Want to Read keeps a downloaded copy. When you save a work from a series, Kudos asks before downloading the rest of the series unless this option is on and the series is within your limit.")
        compose.onNodeWithContentDescription("Increase series limit").assertIsNotEnabled()
        compose.onNodeWithContentDescription("Auto-preserve small series").performClick()
        compose.onNodeWithContentDescription("Increase series limit").assertIsEnabled().performClick()
        compose.onNodeWithText("Series limit: 6").assertExists()
        assertEquals(6, runBlocking { repository.snapshot().app.autoPreserveSeriesWorkThreshold })
        compose.onNodeWithText("Queue Storage").performClick()
        assertTrue(opened)
    }

    @Test fun queueStorageCountsQueueOnlyWorksWithNoNetwork() {
        val db = openDatabase()
        val files = WorkFileStore(root)
        val works = WorkRepository(db, files)
        val queued = SavedWork(title = "Queued", author = "Author", isQueuedForLater = true, hasEpub = false)
        runBlocking { works.upsert(queued) }
        show { QueueStorageScreen(works, ReadingQueueRepository(db), repository, files) }
        assertOrder("Summary", "Queued Works", "Queue-only Works", "Preserved Storage")
        compose.onNode(hasText("Queue-only Works") and hasText("1")).assertExists()
        compose.onNodeWithText("None of your queued works is downloaded on this device.").assertExists()
        runBlocking {
            check(files.writeWorkEpub(queued.id, ByteArray(8192)) is FileWriteResult.Success)
            works.upsert(queued.copy(hasEpub = true))
        }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Queued").fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(hasText("Preserved Storage") and hasText(LocalStorageFootprint.formatted(8192))).assertExists()
        compose.onNodeWithText("Queue").assertExists()
    }

    @Test fun storageLegendUsesTheSameFootprintAndOnlyOpensAvailabilityOnTap() {
        val db = openDatabase()
        val works = WorkRepository(db, WorkFileStore(root))
        val scanner = LocalDataFootprintScanner(db, works, root, root.resolve("cache"))
        Files.createDirectories(root.resolve("works"))
        Files.write(root.resolve("works/kept.epub"), ByteArray(8192))
        Files.createDirectories(root.resolve("originals"))
        Files.write(root.resolve("originals/kept.html"), ByteArray(4096))
        Files.createDirectories(root.resolve("fonts"))
        Files.write(root.resolve("fonts/kept.otf"), ByteArray(4096))
        val measured = runBlocking { scanner.measure() }
        val whenChecked = Instant.parse("2026-11-23T19:00:00Z")
        var queues = 0
        var sweeps = 0
        show(scale = 2f) {
            SettingsDownloadsPage(repository, it, scanner, whenChecked, { queues++ }, { sweeps++ })
        }
        val total = LocalStorageFootprint.formatted(measured.totalBytes)
        compose.waitUntil(5_000) { compose.onAllNodesWithText(total).fetchSemanticsNodes().isNotEmpty() }
        assertOrder("Kudos on this device", "Downloads", "Download on subscribe", "Keep works you read",
            "Preserve series", "Library", "Show zero counts", "Confirm before deleting", "AO3", "Check Availability")
        val segments = settingsStorageSegments(measured)
        assertEquals(measured.totalBytes, segments.sumOf { it.second })
        assertEquals(listOf("EPUBs", "Original files", "Fonts, cache"), segments.map { it.first })
        segments.forEach { (name, bytes) ->
            val layouts = mutableListOf<TextLayoutResult>()
            compose.onNodeWithText("$name ${LocalStorageFootprint.formatted(bytes)}", useUnmergedTree = true)
                .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
            val layout = layouts.single()
            assertFalse("Legend ${layout.layoutInput.text} overflows ${layout.size}, " +
                "width=${layout.didOverflowWidth}, height=${layout.didOverflowHeight}", layout.hasVisualOverflow)
        }
        compose.onNodeWithText("Last run ${settingsAvailabilityDate(whenChecked)}").assertExists()
        compose.onNodeWithText("When it’s off, finished reading copies can be freed unless they’re kept offline.",
            substring = true).assertExists()
        assertEquals(0, sweeps)
        compose.onNodeWithText("Preserve series").performClick()
        compose.onNodeWithText("Check Availability").performClick()
        assertEquals(1, queues)
        assertEquals(1, sweeps)
    }

    @Test fun preservationUsesLatestRecordAndOpensTheExistingManualCheck() {
        val db = openDatabase()
        val works = WorkRepository(db, WorkFileStore(root))
        val fonts = CustomFontRepository(db.customFontDao(), FontFileStore(root), repository)
        val past = Instant.parse("2025-11-18T19:00:00Z")
        val latest = Instant.parse("2026-11-23T19:00:00Z")
        runBlocking {
            works.upsert(SavedWork(id = "older", title = "Older", author = "Author", hasEpub = false, lastAvailabilityCheck = past))
            works.upsert(SavedWork(id = "latest", title = "Latest", author = "Author",
                hasEpub = false, lastAvailabilityCheck = latest, isDeleted = true, deletedAt = latest))
        }
        var opened = false
        show {
            SettingsScreen(repository = repository, customFontRepository = fonts, onOpenBackup = {},
                workRepository = works, onOpenAvailabilitySweep = { opened = true })
        }
        compose.onNodeWithText("Preservation").performClick()
        val expected = "Last: ${settingsAvailabilityDate(latest)}"
        compose.waitUntil(5_000) { compose.onAllNodesWithText(expected).fetchSemanticsNodes().isNotEmpty() }
        assertOrder("Works that leave AO3", "Check what’s still on AO3", "Kudos never deletes a work because AO3 lost it.")
        compose.onNodeWithText(expected).assertExists()
        assertFalse(opened)
        compose.onNodeWithText("Check what’s still on AO3").performClick()
        assertTrue(opened)
    }

    @Test fun availabilityExplainsTheCheckAndDistinguishesRealCopiesWithoutNetwork() {
        val files = WorkFileStore(root)
        val works = WorkRepository(openDatabase(), files)
        val gone = SavedWork(title = "A story with its own copy", author = "Author", ao3Unavailable = true,
            hasEpub = true, isSaved = true, workFandoms = listOf("A fandom"))
        val missing = gone.copy(id = java.util.UUID.randomUUID().toString(), title = "Missing copy", workFandoms = emptyList())
        val mature = gone.copy(id = java.util.UUID.randomUUID().toString(), title = "Private title", rating = "Explicit")
        runBlocking {
            check(files.writeWorkEpub(gone.id, ByteArray(64)) is FileWriteResult.Success)
            works.upsert(gone)
            works.upsert(missing)
            works.upsert(mature)
            works.upsert(SavedWork(title = "Due", author = "Author", isSaved = true,
                sourceUrl = "https://archiveofourown.org/works/42", ao3WorkID = 42))
        }
        val reads = AtomicInteger()
        val offline = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): Nothing {
                reads.incrementAndGet()
                awaitCancellation()
            }
        }
        var opened: String? = null
        val sweep = WorkAvailabilitySweep(works, WorkTagsRepository(offline))
        show(scale = 2f) { AvailabilitySweepScreen(works, sweep, { opened = it }) }
        val safe = "Deleted or made private · your copy is safe"
        compose.waitUntil(5_000) {
            compose.onAllNodesWithText(safe).fetchSemanticsNodes().isNotEmpty() &&
                compose.onAllNodes(hasText("Check Now") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
        }
        assertOrder("What’s still on AO3", "Before you start", "Gone from AO3 (3)",
            "A fandom", "A story with its own copy", safe, "Missing copy", "Deleted or made private",
            "Hidden mature work", "Check Now")
        compose.onNodeWithText("Private title").assertDoesNotExist()
        compose.onAllNodesWithText(safe).assertCountEquals(1)
        compose.onNodeWithText("A story with its own copy").performClick()
        assertEquals(gone.id, opened)
        assertEquals(0, reads.get())
        compose.onNodeWithText("Check Now").performClick()
        compose.waitUntil(5_000) { reads.get() == 1 }
        assertOrder("0 of 1 · stops if you leave", "Before you start")
        compose.onNodeWithText("Stop").performClick()
        compose.onNodeWithText("Stopped").assertExists()
        assertEquals(1, reads.get())
    }

    @Test fun importShowsTheShippedCopyAndLaunchesTheExistingFilePicker() {
        val files = WorkFileStore(root)
        val importer = settingsTestImporter(WorkRepository(openDatabase(), files), files, root)
        var launchedWith: List<*>? = null
        val owner = object : ActivityResultRegistryOwner {
            override val activityResultRegistry = object : ActivityResultRegistry() {
                override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>,
                    input: I, options: ActivityOptionsCompat?) {
                    launchedWith = (input as Array<*>).toList()
                    dispatchResult(requestCode, emptyList<Uri>())
                }
            }
        }
        show(scale = 2f) {
            CompositionLocalProvider(LocalActivityResultRegistryOwner provides owner) {
                SettingsImportPage(importer)
            }
        }
        compose.onAllNodesWithText("Import").assertCountEquals(2)
        assertOrder("Import Files…", "Add EPUBs and other books from Files. They join your library like any work.")
        compose.onNodeWithText("Import Files…").assertIsEnabled().performClick()
        assertEquals(listOf("*/*"), launchedWith)
    }
}

internal fun settingsTestImporter(works: WorkRepository, files: WorkFileStore, root: Path): WorkImporter {
    val offline = object : AO3Client {
        override suspend fun get(url: String, headers: Map<String, String>) =
            error("Settings import tests only use the local picker")
    }
    return WorkImporter(works, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline), files, root.toFile())
}
