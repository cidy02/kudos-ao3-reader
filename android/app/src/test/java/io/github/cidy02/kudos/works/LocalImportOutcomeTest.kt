package io.github.cidy02.kudos.works

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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

    @After fun tearDown() { database.close() }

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

    @Test fun anHtmlPageReportsHtml() = runBlocking {
        val page = "<!DOCTYPE html><html><head><title>Lantern</title></head><body><p>One two three.</p></body></html>"
        val result = import("lantern.html", page.toByteArray())
        assertEquals(LocalImportOutcome.Imported, result.localOutcome)
        assertEquals(ImportedFileFormat.HTML, result.convertedFrom)
    }
}
