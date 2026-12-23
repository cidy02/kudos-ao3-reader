package io.github.cidy02.kudos.reader

import android.app.Application
import android.content.Context
import android.os.Looper
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.lifecycle.viewModelScope
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.WorkManager
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FileWriteResult
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.reader.readium.ReadiumOpenResult
import io.github.cidy02.kudos.reader.speech.SpeechStatus
import io.github.cidy02.kudos.reader.speech.TTSDownloadWorker
import io.github.cidy02.kudos.reader.speech.TTSService
import io.github.cidy02.kudos.reader.speech.TTSVoice
import io.github.cidy02.kudos.testing.IdlingRoomExecutor
import io.github.cidy02.kudos.testing.onExecutor
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipFile
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/**
 * READ-13: the reader's failed-to-open state, iOS `ReadiumReaderView.failedToOpenView` (`States-Error`).
 * The copy itself is pinned in [ReaderBoardCopyTests] (iOS `ReaderBoardCopyTests`); this covers
 * when Rebuild from Original shows, that it rebuilds and opens the book again, that a failed
 * rebuild says why, and that "Details · Report a Bug" opens the bug report. Invented content only;
 * the fake client fails any network use.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h900dp")
class ReaderOpenFailureViewTest {
    @get:Rule val compose = createComposeRule()

    private val roomExecutor = IdlingRoomExecutor()
    private lateinit var tempDir: File
    private lateinit var database: KudosDatabase
    private lateinit var fileStore: WorkFileStore
    private lateinit var workRepository: WorkRepository
    private lateinit var settingsScope: CoroutineScope
    private lateinit var settingsRepository: SettingsRepository
    private lateinit var readerRepository: ReaderRepository
    private lateinit var importer: WorkImporter
    private val viewModels = mutableListOf<ReaderViewModel>()
    private val opens = AtomicInteger(0)
    private val failingOpener: suspend (File) -> ReadiumOpenResult = {
        opens.incrementAndGet()
        ReadiumOpenResult.Failure(ReaderError.OpenFailed("Corrupt EPUB"))
    }

    private val workId = "00000000-0000-4000-8000-000000001301"

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        try {
            WorkManager.getInstance(context)
        } catch (_: IllegalStateException) {
            WorkManager.initialize(context, Configuration.Builder().build())
        }
        TTSDownloadWorker.modelDirectory(context).deleteRecursively()
        compose.registerIdlingResource(roomExecutor)
        tempDir = Files.createTempDirectory("kudos-read13").toFile()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries().onExecutor(roomExecutor).build()
        fileStore = WorkFileStore(File(tempDir, "files").toPath())
        workRepository = WorkRepository(database, fileStore)
        settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        settingsRepository = SettingsRepository(
            PreferenceDataStoreFactory.create(scope = settingsScope) { File(tempDir, "settings.preferences_pb") }
        )
        readerRepository = ReaderRepository(workRepository, fileStore, { KudosSettings.Defaults })
        val offline = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
                error("A rebuild must not reach the network")
            override suspend fun getBytes(url: String, headers: Map<String, String>): AO3Result<AO3BinaryResponse> =
                error("A rebuild must not reach the network")
        }
        importer = WorkImporter(
            workRepository, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline), fileStore,
            File(tempDir, "cache").apply { mkdirs() }
        )
    }

    @After fun tearDown() {
        viewModels.forEach { it.viewModelScope.coroutineContext[Job]?.cancel() }
        val deadline = System.nanoTime() + 5_000_000_000L
        while (viewModels.any { it.viewModelScope.coroutineContext[Job]?.isCompleted == false } &&
            System.nanoTime() < deadline
        ) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        viewModels.clear()
        compose.unregisterIdlingResource(roomExecutor)
        database.close()
        roomExecutor.shutdown()
        runBlocking { settingsScope.coroutineContext[Job]?.cancelAndJoin() }
        tempDir.deleteRecursively()
    }

    @Test fun aBookThatWontOpenShowsIOSCopyAndNoRebuildWithoutAnOriginal() {
        seedWork(epub = true)
        var closed = false
        show(onBack = { closed = true })
        awaitText(ReaderOpenFailureCopy.HEADING)

        compose.onNodeWithText(ReaderOpenFailureCopy.MESSAGE).assertIsDisplayed()
        compose.onNodeWithText(ReaderOpenFailureCopy.DETAILS_AND_REPORT_TITLE).assertIsDisplayed()
        // iOS shows no engine reason, and only the actions with a code path behind them.
        assertTrue(compose.onAllNodesWithText("Corrupt EPUB").fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodesWithText("Retry").fetchSemanticsNodes().isEmpty())
        assertTrue(compose.onAllNodesWithText("Remove offline copy").fetchSemanticsNodes().isEmpty())
        compose.waitForIdle()
        assertTrue(compose.onAllNodesWithTag(ReaderOpenFailureTags.REBUILD).fetchSemanticsNodes().isEmpty())

        compose.onNodeWithContentDescription("Close reader").performClick()
        compose.waitForIdle()
        assertTrue(closed)
    }

    @Test fun detailsAndReportABugOpensTheBugReportOverTheReader() {
        seedWork(epub = true)
        show()
        awaitText(ReaderOpenFailureCopy.HEADING)

        compose.onNodeWithText(ReaderOpenFailureCopy.DETAILS_AND_REPORT_TITLE).performClick()
        awaitText("Report a Bug")
        compose.onNodeWithText("Cancel").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Report a Bug").fetchSemanticsNodes().isEmpty() }
        compose.onNodeWithText(ReaderOpenFailureCopy.HEADING).assertIsDisplayed()
    }

    @Test fun rebuildFromOriginalRewritesTheEpubAndOpensTheBookAgain() {
        seedWork(epub = true)
        writeOriginal("txt", "Chapter 1: Start\n\nOpening lines.\n\nChapter 2: Finish\n\nClosing lines.".toByteArray())
        show()
        awaitTag(ReaderOpenFailureTags.REBUILD)
        assertEquals(1, opens.get())

        compose.onNodeWithTag(ReaderOpenFailureTags.REBUILD).performClick()
        awaitCondition { opens.get() == 2 }
        awaitText(ReaderOpenFailureCopy.HEADING)

        val epub = fileStore.workEpubPath(workId).toFile()
        ZipFile(epub).use { zip -> assertNotNull(zip.getEntry("META-INF/container.xml")) }
        // It opened again and failed again (the fake always fails): no rebuild error is shown.
        assertTrue(compose.onAllNodesWithTag(ReaderOpenFailureTags.RECOVERY_ERROR).fetchSemanticsNodes().isEmpty())
    }

    @Test fun aRebuildThatFailsSaysWhyAndStaysOnTheFailureView() {
        seedWork(epub = true)
        writeOriginal("rar", "Rar!\u001a\u0007\u0000 invented".toByteArray())
        show()
        awaitTag(ReaderOpenFailureTags.REBUILD)

        compose.onNodeWithTag(ReaderOpenFailureTags.REBUILD).performClick()
        awaitTag(ReaderOpenFailureTags.RECOVERY_ERROR)
        compose.onNodeWithText(ReaderOpenFailureCopy.REBUILD_TITLE).assertIsDisplayed()
        assertEquals(1, opens.get())
    }

    @Test fun aMissingEpubWithAnOriginalRebuildsAndKeepsRemoveOfflineCopy() {
        seedWork(epub = false)
        writeOriginal("txt", "Chapter 1: Start\n\nOnly lines.".toByteArray())
        show()
        awaitTag(ReaderOpenFailureTags.REBUILD)
        // Android-only: iOS clears a missing file's flag at launch; here it stays a manual action.
        compose.onNodeWithText("Remove offline copy").assertIsDisplayed()
        assertEquals(0, opens.get())
        assertFalse(fileStore.workEpubPath(workId).toFile().exists())

        compose.onNodeWithTag(ReaderOpenFailureTags.REBUILD).performClick()
        awaitCondition { opens.get() == 1 }
        assertTrue(fileStore.workEpubPath(workId).toFile().isFile)
    }

    private fun show(onBack: () -> Unit = {}) {
        val viewModel = ReaderViewModel(
            repository = readerRepository,
            readingLogService = ReadingLogService(database.readingLogDao()),
            settingsRepository = settingsRepository,
            annotationRepository = AnnotationRepository(database.annotationDao(), database.syncTombstoneDao()),
            workId = workId,
            readerWorkImporter = importer
        ).also { viewModels += it }
        compose.setContent {
            MaterialTheme {
                ReaderScreen(
                    viewModel = viewModel,
                    onBack = onBack,
                    onOpenComments = { _, _ -> },
                    onOpenWorkDetail = {},
                    settingsRepository = settingsRepository,
                    openPublication = failingOpener,
                    ttsService = QuietTTSService()
                )
            }
        }
    }

    private fun seedWork(epub: Boolean) = runBlocking {
        workRepository.upsert(
            SavedWork(id = workId, title = "Harbour Lights", author = "InventedWriter", hasEpub = true, isSaved = true)
        )
        if (epub) {
            val result = fileStore.writeWorkEpub(workId, byteArrayOf(0x50, 0x4B, 0x03, 0x04, 1, 2, 3))
            assertTrue(result is FileWriteResult.Success)
        }
    }

    private fun writeOriginal(extension: String, bytes: ByteArray) = runBlocking {
        assertTrue(fileStore.writeOriginal(workId, extension, bytes) is FileWriteResult.Success)
    }

    /**
     * A condition on work outside Compose (the rebuild runs on IO and resumes on the main
     * looper). Reading the tree each round lets Robolectric run that looper, as
     * `ReaderScreenLaunchTest.awaitCondition` does; a bare `waitUntil` never would.
     */
    private fun awaitCondition(condition: () -> Boolean) {
        compose.waitUntil(10_000) {
            compose.onAllNodes(isRoot()).fetchSemanticsNodes()
            condition()
        }
    }

    private fun awaitText(text: String) {
        compose.waitUntil(10_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
    }

    private fun awaitTag(tag: String) {
        compose.waitUntil(10_000) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() }
    }

    private class QuietTTSService : TTSService {
        override val status = MutableStateFlow(SpeechStatus.STOPPED)
        override val spokenText = MutableStateFlow("")
        override val availableVoices = MutableStateFlow(emptyList<TTSVoice>())
        override suspend fun speak(text: String) = Unit
        override fun pause() = Unit
        override fun resume() = Unit
        override fun stop() = Unit
        override fun setVoice(id: String) = Unit
        override fun setRate(rate: Float) = Unit
        override fun setPitch(pitch: Float) = Unit
    }
}
