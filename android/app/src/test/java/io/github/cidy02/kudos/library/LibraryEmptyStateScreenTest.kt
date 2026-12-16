package io.github.cidy02.kudos.library

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.ExternalFileImport
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * iOS `LibraryView`'s empty state and toolbar gating, end to end: `emptyLibraryView`,
 * `showsFilters`, `showsStatistics` and `emptyLibraryMoreMenuDestinations`
 * (T604StatesAndReaderSettingsTests, States-Empty).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w390dp-h900dp")
class LibraryEmptyStateScreenTest {
    @get:Rule val compose = createComposeRule()

    private val directory = Files.createTempDirectory("kudos-library-empty")
    private val settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private lateinit var database: KudosDatabase
    private lateinit var works: WorkRepository
    private lateinit var settings: SettingsRepository
    private lateinit var library: LibraryRepository
    private lateinit var queues: ReadingQueueRepository
    private val chrome = LibraryShellChrome()
    private var browse = 0
    private val openedLists = mutableListOf<AccountListType>()
    private var openedQueues = 0

    @Before fun setUp() = runBlocking<Unit> {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.getSharedPreferences("library-dashboard", Context.MODE_PRIVATE).edit().clear().commit()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        works = WorkRepository(database, WorkFileStore(directory))
        settings = SettingsRepository(PreferenceDataStoreFactory.create(scope = settingsScope,
            produceFile = { directory.resolve("settings.preferences_pb").toFile() }))
        queues = ReadingQueueRepository(database)
        library = LibraryRepository(works, settings.settings)
    }

    @After fun tearDown() {
        ExternalFileImport.reportProgress(null)
        settingsScope.cancel()
        database.close()
        directory.toFile().deleteRecursively()
    }

    private fun show() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Column(Modifier.fillMaxSize()) {
                    LibraryToolbarActions(chrome)
                    Box(Modifier.weight(1f)) {
                        LibraryScreen(
                            repository = library, workRepository = works, settingsRepository = settings,
                            queueRepository = queues, libraryChrome = chrome,
                            onOpenWork = {}, onOpenReader = {}, onOpenBrowse = { browse++ },
                            onOpenAO3List = { openedLists += it }, onOpenReadingQueues = { openedQueues++ }
                        )
                    }
                }
            }
        }
    }

    private fun waitFor(text: String) = compose.waitUntil(15_000) {
        compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    }

    private fun waitGone(text: String) = compose.waitUntil(15_000) {
        compose.onAllNodesWithText(text).fetchSemanticsNodes().isEmpty()
    }

    private fun openMore() {
        compose.onNodeWithContentDescription("More").performClick()
        compose.waitForIdle()
    }

    @Test fun emptyLibraryShowsIOSEmptyViewAndKeepsQueuesAndOnAO3InTheMenu() {
        show()
        waitFor("Your library is empty")
        compose.onNodeWithText(
            "Works you download from AO3 or import from Files appear here, ready to read offline."
        ).assertIsDisplayed()
        compose.onNodeWithText("Browse AO3").performClick()
        assertEquals(1, browse)
        // No importer here, so the button is there but cannot start an import.
        compose.onNodeWithContentDescription("Import Files").assertIsNotEnabled()
        // iOS: no Filter without a visible work.
        compose.onNodeWithContentDescription("Filter").assertDoesNotExist()

        openMore()
        compose.onNodeWithText("Edit Shelves").assertIsDisplayed()
        compose.onNodeWithText("Open Queues").assertIsDisplayed()
        compose.onNodeWithText("On AO3").assertIsDisplayed()
        compose.onNodeWithText("Marked for Later").assertIsDisplayed()
        compose.onNodeWithText("Subscriptions").assertIsDisplayed()
        compose.onNodeWithText("AO3 History").assertIsDisplayed()
        // Obscure mode, no work, no sitting: no Reading Insights; nothing to Select.
        compose.onNodeWithText("Reading Insights").assertDoesNotExist()
        compose.onNodeWithText("Select").assertDoesNotExist()
        compose.onNodeWithText("Recently Deleted").assertDoesNotExist()
        compose.onNodeWithText("Bookmarks").performClick()
        assertEquals(listOf<AccountListType>(AccountListType.Bookmarks), openedLists)

        openMore()
        compose.onNodeWithText("Open Queues").performClick()
        assertEquals(1, openedQueues)
    }

    @Test fun aWorkReplacesTheEmptyViewWithTheDashboardAndItsToolbar() {
        show()
        waitFor("Your library is empty")
        runBlocking { works.upsert(SavedWork(title = "First import", author = "A writer", hasEpub = false)) }
        waitGone("Your library is empty")
        compose.onNodeWithContentDescription("Filter").assertIsDisplayed()
        openMore()
        compose.onNodeWithText("Reading Insights").assertIsDisplayed()
        compose.onNodeWithText("Select").assertIsDisplayed()
        // The menu's empty-state entries are gone (the dashboard has its own On AO3 panel).
        compose.onNodeWithText("Open Queues").assertDoesNotExist()
    }

    @Test fun hiddenMatureWorksLeaveTheEmptyViewButKeepInsightsInHideMode() {
        runBlocking {
            settings.updateHideMatureContent(true)
            settings.updateMatureContentMode(MatureContentMode.Hide)
            works.upsert(SavedWork(title = "Hidden work", author = "A writer", rating = "Explicit", hasEpub = false))
        }
        show()
        waitFor("Your library is empty")
        compose.onNodeWithContentDescription("Filter").assertDoesNotExist()
        openMore()
        compose.onNodeWithText("Reading Insights").assertIsDisplayed()
        compose.onNodeWithText("Select").assertDoesNotExist()
    }

    @Test fun importFilesShowsTheSharedImportProgress() {
        show()
        waitFor("Your library is empty")
        ExternalFileImport.reportProgress(ExternalFileImport.importingProgress(0, 2))
        waitFor("Importing 1 of 2…")
        // iOS keeps the label "Import Files" and disables the button while it runs.
        compose.onNodeWithContentDescription("Import Files").assertIsNotEnabled()
        ExternalFileImport.reportProgress(null)
        waitGone("Importing 1 of 2…")
    }
}
