package io.github.cidy02.kudos.backup

import android.app.Application
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import java.io.FileNotFoundException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowContentResolver

/**
 * DATA-12 review P2-1: the Backup page's Sync Folder row is disabled while an export, prepare or
 * import runs, because opening the Sync Folder page disposes the Backup page and cancels the run
 * in its scope. iOS has no such hazard (its `NavigationLink` does not cancel the task), so there is
 * no iOS test to mirror.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h2400dp")
class BackupSyncFolderRowBusyTest {
    @get:Rule val compose = createComposeRule()
    private val root = Files.createTempDirectory("backup-row-busy-test")
    private val settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private lateinit var database: KudosDatabase
    private lateinit var settings: SettingsRepository
    private lateinit var repository: BackupRepository
    private lateinit var works: WorkRepository
    private val provider = BlockingBackupProvider()

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        val files = WorkFileStore(root.resolve("library"))
        settings = SettingsRepository(PreferenceDataStoreFactory.create(scope = settingsScope,
            produceFile = { root.resolve("settings.preferences_pb").toFile() }))
        repository = BackupRepository(database, files, FontFileStore(root.resolve("library")), settings, PersistenceGate())
        works = WorkRepository(database, files)
        provider.attachInfo(context, ProviderInfo().apply { authority = Authority; exported = true })
        ShadowContentResolver.registerProviderInternal(Authority, provider)
    }

    @After fun tearDown() {
        provider.release.countDown()
        settingsScope.cancel()
        database.close()
        root.toFile().deleteRecursively()
    }

    @Test
    fun syncFolderRowIsDisabledWhileABackupIsPreparedAndEnabledAfter() {
        var opened = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                BackupScreen(
                    repository, settings, database, works,
                    incomingUri = Uri.parse("content://$Authority/picked.kudosbackup"),
                    onOpenSyncFolder = { opened++ }
                )
            }
        }
        // The picked file is being copied (the provider holds the read), so the page is busy.
        compose.waitUntil(10_000) { provider.opened.count == 0L }
        compose.waitUntil(10_000) {
            compose.onAllNodes(hasContentDescription("Preparing backup")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Sync Folder").assertIsNotEnabled()
        compose.onNodeWithText("Export Backup…").assertIsNotEnabled()
        compose.onNodeWithText("Sync Folder").performClick()
        compose.runOnIdle { assertEquals(0, opened) }

        // The read then fails: the alert shows and the row works again.
        provider.release.countDown()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("OK").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Couldn't Read Backup").assertExists()
        compose.onNodeWithText("OK").performClick()
        compose.waitUntil(10_000) {
            compose.onAllNodesWithText("Sync Folder").fetchSemanticsNodes().singleOrNull()
                ?.config?.contains(SemanticsProperties.Disabled) == false
        }
        compose.onNodeWithText("Sync Folder").assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(1, opened) }
    }

    /** Holds every read until [release], then refuses it, so the prepare step stays busy. */
    class BlockingBackupProvider : ContentProvider() {
        val opened = CountDownLatch(1)
        val release = CountDownLatch(1)
        override fun onCreate(): Boolean = true
        override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                           selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
        override fun getType(uri: Uri): String = "application/zip"
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
            opened.countDown()
            release.await(30, TimeUnit.SECONDS)
            throw FileNotFoundException("Invented test file is not readable.")
        }
    }

    private companion object {
        const val Authority = "io.github.cidy02.kudos.test.blockingbackup"
    }
}
