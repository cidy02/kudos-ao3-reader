package io.github.cidy02.kudos.works

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3BinaryResponse
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import java.nio.file.Files
import java.util.zip.ZipFile
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * READ-3 through the importer. Mirrors iOS `KudosTests/UserDocumentImportTests.swift`
 * (`htmlImportCreatesAReadableWorkAndReportsItsFormat`, `anImportedWorkGetsAWordCount`,
 * `plainTextImportSplitsChaptersAndKeepsItsOriginal`, `aConvertedAO3DownloadKeepsItsAO3Identity`).
 * Invented content only; the fake client fails any network use.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ConvertedDocumentImportTest {
    private lateinit var database: KudosDatabase
    private lateinit var store: WorkFileStore
    private lateinit var works: WorkRepository
    private lateinit var importer: WorkImporter

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries().build()
        store = WorkFileStore(Files.createTempDirectory("converted-import"))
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

    private val ao3Html = """
        <!DOCTYPE html><html lang="en"><head><title>Harbour Lights - InventedWriter [Archive of Our Own]</title></head><body>
          <h1 class="title">Harbour Lights</h1>
          <h3 class="byline"><a rel="author" href="/users/InventedWriter">InventedWriter</a></h3>
          <div class="summary"><blockquote>The only copy left.</blockquote></div>
          <dl class="tags"><dd class="freeform tags"><a class="tag">Lighthouses</a></dd></dl>
          <p>Source: https://archiveofourown.org/works/999111</p>
          <div id="chapters">
            <div class="chapter"><h2 class="heading">Chapter 1</h2><p>One two three.</p></div>
            <div class="chapter"><h2 class="heading">Chapter 2</h2><p>Four five.</p></div>
          </div>
        </body></html>
    """.trimIndent()

    private suspend fun importFile(name: String, text: String): SavedWork =
        (importer.importLocalEpub(name, text.toByteArray()) as WorkImportResult.Success).work

    private fun spine(work: SavedWork): List<String> = ZipFile(store.workEpubPath(work.id).toFile()).use { zip ->
        zip.entries().toList().map { it.name }.filter { it.startsWith("OEBPS/chapter-") }.sorted()
    }

    @Test fun htmlImportTakesThePagesOwnMetadataAndChapters() = runBlocking {
        val work = importFile("saved-page.html", ao3Html)
        assertEquals("Harbour Lights", work.title)
        assertEquals("InventedWriter", work.author)
        assertEquals("The only copy left.", work.summary)
        assertEquals("English", work.language)
        assertTrue(work.workTags.contains("Lighthouses"))
        // As on iOS, an AO3 chapter's own heading stays in its body, so it is counted too.
        assertEquals(9, work.wordCount)
        assertEquals("2/2", work.chapters)
        assertEquals(listOf("OEBPS/chapter-1.xhtml", "OEBPS/chapter-2.xhtml"), spine(work))
        val record = WorkConversionRecord.decode(store.readConversionRecord(work.id))!!
        assertEquals("html", record.format)
        assertEquals(WorkConversionRecord.CURRENT_VERSION, record.converterVersion)
        assertFalse(importer.conversionIsStale(work))
    }

    @Test fun aConvertedAO3DownloadKeepsItsAO3Identity() = runBlocking {
        val work = importFile("saved-page.html", ao3Html)
        assertEquals("https://archiveofourown.org/works/999111", work.sourceUrl)
        assertEquals(999_111, work.ao3WorkID)
    }

    @Test fun anImportedWorkGetsAWordCount() = runBlocking {
        val work = importFile("start.txt", "Chapter 1: Start\n\nOne two three four five six seven.")
        // The heading becomes the chapter's <h1>, not body text.
        assertEquals(7, work.wordCount)
    }

    @Test fun plainTextImportSplitsChaptersAndKeepsItsOriginal() = runBlocking {
        val work = importFile("Two Tides.txt", "Chapter 1: Start\n\nOpening lines.\n\nChapter 2: Finish\n\nClosing lines.")
        assertEquals("Two Tides", work.title)
        assertEquals(listOf("OEBPS/chapter-1.xhtml", "OEBPS/chapter-2.xhtml"), spine(work))
        assertEquals("txt", store.readOriginal(work.id)!!.first)
        assertEquals("plainText", WorkConversionRecord.decode(store.readConversionRecord(work.id))!!.format)
    }

    @Test fun reimportingTheSameConvertedFileIsTreatedAsADuplicate() = runBlocking {
        // Each conversion gets a new identifier and date, so this rests on the stored
        // archive's size staying the same for the same text (iOS test of the same name).
        val text = "Chapter 1: Start\n\nOpening lines.\n\nChapter 2: Finish\n\nClosing lines."
        val first = importFile("Two Tides.txt", text)
        val second = importFile("Two Tides.txt", text)
        assertEquals(first.id, second.id)
        assertEquals(1, works.listSavedWorks().size)
    }

    @Test fun aRebuildOfAnOlderConversionSplitsChaptersAndFillsGaps() = runBlocking {
        val work = importFile("Two Tides.txt", "Chapter 1: Start\n\nOpening lines.\n\nChapter 2: Finish\n\nClosing lines.")
        val record = WorkConversionRecord.decode(store.readConversionRecord(work.id))!!
        store.writeConversionRecord(work.id, record.copy(converterVersion = 2).encode())
        works.upsert(works.getWork(work.id)!!.copy(wordCount = 0, chapters = "", summary = "Kept."))
        assertTrue(importer.conversionIsStale(work))

        val rebuilt = (importer.rebuildFromOriginal(work) as WorkImportResult.Success).work
        assertFalse(importer.conversionIsStale(rebuilt))
        assertEquals(4, rebuilt.wordCount)
        assertEquals("2/2", rebuilt.chapters)
        assertEquals("Kept.", rebuilt.summary)
        assertEquals("Two Tides", rebuilt.title)
    }
}
