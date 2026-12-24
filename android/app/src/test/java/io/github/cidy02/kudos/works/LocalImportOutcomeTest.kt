package io.github.cidy02.kudos.works

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.app.importExternalFiles
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import java.nio.file.Files
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * SHELL-13: a local import says what it did, as iOS `importUserEPUB` returns `.imported`,
 * `.restored` or `.duplicate` (Services/WorkImporter.swift) and `UserDocumentImport.perform` the
 * format it converted from. The result sheet's title rests on these. Invented content only; the
 * fake client fails any network use.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LocalImportOutcomeTest {
    private lateinit var database: KudosDatabase
    private lateinit var store: WorkFileStore
    private lateinit var works: WorkRepository
    private lateinit var importer: WorkImporter

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries().build()
        store = WorkFileStore(Files.createTempDirectory("local-import-outcome"))
        works = WorkRepository(database, store)
        val offline = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
                error("A local import must not reach the network")
            override suspend fun getBytes(url: String, headers: Map<String, String>): AO3Result<AO3BinaryResponse> =
                error("A local import must not reach the network")
        }
        importer = WorkImporter(works, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline), store, context.cacheDir)
    }

    @Before fun clearImports() { ExternalFileImport.resetForTest() }

    @After fun tearDown() {
        database.close()
        ExternalFileImport.resetForTest()
    }

    private suspend fun import(name: String, bytes: ByteArray): WorkImportResult.Success =
        importer.importLocalEpub(name, bytes) as WorkImportResult.Success

    private fun sampleEpub(): ByteArray =
        javaClass.getResourceAsStream("/epub/sample-source-less.epub").use { requireNotNull(it).readBytes() }

    // Fix round 1, review P3-1: a ZIP that inflates past the converter's total cap is refused with
    // iOS's `MiniZipError.archiveTooLarge` copy and adds nothing. The padding is a member Kudos
    // does not read, so the test never holds it in memory.
    @Test fun aZipThatUnpacksPastTheCapIsRefusedAndAddsNothing() = runBlocking {
        val out = java.io.ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(out).use { zos ->
            zos.putNextEntry(java.util.zip.ZipEntry("chapter1.txt"))
            zos.write("Chapter 1: Start\n\nOpening lines.".toByteArray()); zos.closeEntry()
            zos.putNextEntry(java.util.zip.ZipEntry("padding.bin"))
            val block = ByteArray(1024 * 1024)
            repeat((io.github.cidy02.kudos.works.converters.ArchiveWorkConverter.MAX_TOTAL_BYTES / block.size).toInt() + 1) {
                zos.write(block)
            }
            zos.closeEntry()
        }
        val result = importer.importLocalEpub("bundle.zip", out.toByteArray())
        val failure = result as WorkImportResult.Failure
        assertEquals(
            io.github.cidy02.kudos.network.ao3.AO3Error.Validation(
                "The archive's total uncompressed size exceeds the allowed limit."
            ),
            failure.error
        )
        assertEquals(0, works.listWorksForIdentity().size)
    }

    @Test fun anEpubIsImportedThenADuplicateThenRestoredFromRecentlyDeleted() = runBlocking {
        val bytes = sampleEpub()
        val first = import("first.epub", bytes)
        assertEquals(LocalImportOutcome.Imported, first.localOutcome)
        assertNull(first.convertedFrom)

        val again = import("again.epub", bytes)
        assertEquals(first.work.id, again.work.id)
        assertEquals(LocalImportOutcome.Duplicate, again.localOutcome)

        works.softDelete(first.work.id)
        val revived = import("revived.epub", bytes)
        assertEquals(first.work.id, revived.work.id)
        assertEquals(LocalImportOutcome.Restored, revived.localOutcome)
    }

    @Test fun aConvertedFileReportsItsFormatAndAReimportIsADuplicate() = runBlocking {
        val text = "Chapter 1: Start\n\nOpening lines.\n\nChapter 2: Finish\n\nClosing lines."
        val first = import("Two Tides.txt", text.toByteArray())
        assertEquals(LocalImportOutcome.Imported, first.localOutcome)
        assertEquals(ImportedFileFormat.TEXT, first.convertedFrom)

        val again = import("Two Tides.txt", text.toByteArray())
        assertEquals(first.work.id, again.work.id)
        assertEquals(LocalImportOutcome.Duplicate, again.localOutcome)
        assertEquals(ImportedFileFormat.TEXT, again.convertedFrom)
    }

    // Fix round 2, review N4: a work file that cannot be written (here, a full disk) reads as
    // Foundation's sentence naming the picked file, never the store's raw text or its path.
    @Test fun aFailedWriteNamesTheFileWithoutSystemTextOrAPath() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        var failure: io.github.cidy02.kudos.files.FileWriteResult.Failure? = null
        val failing = object : WorkFileStore(Files.createTempDirectory("local-import-full-disk")) {
            override suspend fun writeWorkEpub(workId: String, bytes: ByteArray) =
                failure ?: super.writeWorkEpub(workId, bytes)
        }
        val failingWorks = WorkRepository(database, failing)
        val offline = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
                error("A local import must not reach the network")
            override suspend fun getBytes(url: String, headers: Map<String, String>): AO3Result<AO3BinaryResponse> =
                error("A local import must not reach the network")
        }
        val failingImporter = WorkImporter(
            failingWorks, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline), failing, context.cacheDir
        )
        val raw = "/data/user/0/${context.packageName}/files/works/x.epub: open failed: ENOSPC (No space left on device)"
        val fullDisk = io.github.cidy02.kudos.files.FileWriteResult.Failure(raw, java.io.IOException(raw))
        val otherFailure = io.github.cidy02.kudos.files.FileWriteResult.Failure(
            "/data/user/0/x: Read-only file system", java.nio.file.AccessDeniedException("/data/user/0/x")
        )

        // A new work.
        failure = fullDisk
        val fresh = failingImporter.importLocalEpub("story.epub", sampleEpub()) as WorkImportResult.Failure
        assertEquals(
            io.github.cidy02.kudos.network.ao3.AO3Error.Validation(
                "The file “story.epub” couldn’t be saved because there isn’t enough space."
            ),
            fresh.error
        )
        failure = otherFailure
        val other = failingImporter.importLocalEpub("story.epub", sampleEpub()) as WorkImportResult.Failure
        assertEquals(
            io.github.cidy02.kudos.network.ao3.AO3Error.Validation("The file “story.epub” couldn’t be saved."),
            other.error
        )
        assertEquals(0, failingWorks.listWorksForIdentity().size)

        // A metadata-only work already in the Library, given its file from the picked copy.
        failure = null
        val first = failingImporter.importLocalEpub("story.epub", sampleEpub()) as WorkImportResult.Success
        failingWorks.upsert(first.work.copy(hasEpub = false))
        failure = fullDisk
        val refiled = failingImporter.importLocalEpub("story again.epub", sampleEpub()) as WorkImportResult.Failure
        assertEquals(first.work.id, refiled.work?.id)
        assertEquals(
            io.github.cidy02.kudos.network.ao3.AO3Error.Validation(
                "The file “story again.epub” couldn’t be saved because there isn’t enough space."
            ),
            refiled.error
        )
    }

    private fun selection(name: String): SelectedDocumentImport {
        val at = java.time.Instant.parse("2026-01-02T03:04:05Z")
        return SelectedDocumentImport(
            PendingDocumentImport(
                android.net.Uri.parse("content://com.example.documents/document/$name"), name,
                DownloadDateDetection(at, DownloadDateSource.File)
            ),
            at
        )
    }

    private suspend fun importStep(name: String, window: Any, read: suspend (android.net.Uri) -> ByteArray) =
        importExternalFiles(listOf(selection(name)), window, read) { displayName, bytes, downloadedAt ->
            importer.importLocalEpub(displayName, bytes, downloadedAt)
        }

    // Fix round 2, review N2, kept in fix round 3: two windows may confirm the same file, but their
    // imports into the library run one at a time (ExternalFileImport.exclusive, now held only
    // around the importer), so the second finds the first: one work, not two.
    @Test fun twoWindowsImportingTheSameFileMakeOneWork() = runBlocking {
        val bytes = sampleEpub()
        val results = listOf("left.epub", "right.epub").map { name ->
            async(kotlinx.coroutines.Dispatchers.IO) { importStep(name, Any()) { bytes } }
        }.map { it.await().single() as io.github.cidy02.kudos.app.ExternalImportFileResult.Imported }
        assertEquals(1, works.listWorksForIdentity().size)
        assertEquals(results[0].workId, results[1].workId)
        assertEquals(
            setOf(LocalImportOutcome.Imported, LocalImportOutcome.Duplicate),
            results.map { it.outcome }.toSet()
        )
    }

    // Fix round 3, review N6: a provider read that never returns (it blocks its thread, as a stalled
    // binder call or pipe does) holds no process-wide lock, so another window's import of an
    // unrelated file goes ahead, and each window shows only its own progress.
    @Test fun aStalledReadBlocksNoOtherWindowsImport() = runBlocking {
        val reading = java.util.concurrent.CountDownLatch(1)
        val unblock = java.util.concurrent.CountDownLatch(1)
        val stalledWindow = Any()
        val otherWindow = Any()
        val stalled = async(kotlinx.coroutines.Dispatchers.IO) {
            importStep("stalled.epub", stalledWindow) { reading.countDown(); unblock.await(); sampleEpub() }
        }
        try {
            assertTrue(kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                reading.await(10, java.util.concurrent.TimeUnit.SECONDS)
            })
            val page = "<!DOCTYPE html><html><head><title>Lantern</title></head><body><p>One two.</p></body></html>"
            val other = kotlinx.coroutines.withTimeout(30_000) {
                importStep("lantern.html", otherWindow) { page.toByteArray() }
            }
            val imported = other.single() as io.github.cidy02.kudos.app.ExternalImportFileResult.Imported
            assertEquals(LocalImportOutcome.Imported, imported.outcome)
            assertEquals("Importing 1 of 1…", ExternalFileImport.windowProgress.value[stalledWindow])
            assertNull(ExternalFileImport.windowProgress.value[otherWindow])
            assertEquals(null, ExternalFileImport.progressFor(otherWindow, ExternalFileImport.windowProgress.value, null))
        } finally {
            unblock.countDown()
        }
        // Once the read returns, the stalled window's import completes as usual.
        val first = stalled.await().single() as io.github.cidy02.kudos.app.ExternalImportFileResult.Imported
        assertEquals(LocalImportOutcome.Imported, first.outcome)
        assertNull(ExternalFileImport.windowProgress.value[stalledWindow])
    }

    // Fix round 3, review N6: a window's progress text is its own; the latest writer's text is the
    // one a screen outside any window sees, and a window that leaves clears its text.
    @Test fun eachWindowHasItsOwnProgressText() {
        val left = Any()
        val right = Any()
        ExternalFileImport.reportProgress(left, ExternalFileImport.checkingProgress(0, 2))
        ExternalFileImport.reportProgress(right, ExternalFileImport.importingProgress(0, 1))
        val all = ExternalFileImport.windowProgress.value
        assertEquals("Checking 1 of 2…", ExternalFileImport.progressFor(left, all, ExternalFileImport.progress.value))
        assertEquals("Importing 1 of 1…", ExternalFileImport.progressFor(right, all, ExternalFileImport.progress.value))
        assertEquals("Importing 1 of 1…", ExternalFileImport.progress.value)
        ExternalFileImport.reportProgress(right, null)
        assertEquals("Checking 1 of 2…", ExternalFileImport.progress.value)
        ExternalFileImport.join(left)
        ExternalFileImport.leave(left)
        assertNull(ExternalFileImport.progress.value)
        assertTrue(ExternalFileImport.windowProgress.value.isEmpty())
    }

    @Test fun anHtmlPageReportsHtml() = runBlocking {
        val page = "<!DOCTYPE html><html><head><title>Lantern</title></head><body><p>One two three.</p></body></html>"
        val result = import("lantern.html", page.toByteArray())
        assertEquals(LocalImportOutcome.Imported, result.localOutcome)
        assertEquals(ImportedFileFormat.HTML, result.convertedFrom)
    }
}
