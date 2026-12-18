package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.works.EpubCoverExport
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipInputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Ports the sheet cases of iOS `KudosTests/EPUBCoverExportTests.swift` (`WorkEPUBExportSheet`). */
class WorkEpubExportTest {
    private val directory = Files.createTempDirectory("kudos-work-export").toFile()
    private val sample: ByteArray =
        javaClass.getResourceAsStream("/epub/sample-source-less.epub").use { requireNotNull(it).readBytes() }
    private val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())

    @After fun tearDown() {
        directory.deleteRecursively()
    }

    private inner class FakeSources(works: List<SavedWork>, private val embedded: ByteArray? = null) : WorkEpubExport.Sources {
        private val files = works.associate { work ->
            work.id to File(directory, "source-${work.id}.epub").also { it.writeBytes(sample) }
        }
        var generatedCalls = 0
        override fun epubFile(work: SavedWork): File? = files[work.id]
        override fun wantsEmbeddedArt(work: SavedWork): Boolean = embedded != null
        override fun embeddedJpeg(epub: File, isCancelled: () -> Boolean): ByteArray? = embedded
        override fun generatedJpeg(work: SavedWork): ByteArray? {
            generatedCalls++
            return jpeg
        }
    }

    private fun folder(): File = File(directory, WorkEpubExport.FOLDER_PREFIX + "TEST").also { it.mkdirs() }

    private fun names(file: File): List<String> {
        val result = mutableListOf<String>()
        ZipInputStream(ByteArrayInputStream(file.readBytes())).use { zip ->
            while (true) result += (zip.nextEntry ?: break).name
        }
        return result
    }

    /** iOS `concealedWorkNeverReachesExportInputs`. */
    @Test fun concealedWorkNeverReachesExportInputs() {
        val safe = SavedWork(title = "Safe", author = "Author", rating = "Teen And Up Audiences")
        val mature = SavedWork(title = "Secret", author = "Author", rating = "Explicit")
        val privacy = io.github.cidy02.kudos.core.model.PrivacySettings(hideMatureContent = true)
        val concealed = { work: SavedWork ->
            LibraryPrivacy.visibility(work, privacy) != LibraryPrivacyVisibility.Visible
        }
        assertEquals(listOf(safe.id), WorkEpubExport.exportable(listOf(safe, mature)) { !concealed(it) }.map { it.id })
        assertEquals(2, WorkEpubExport.exportable(listOf(safe, mature)) { true }.size)
        // A work without an EPUB is never offered.
        assertTrue(WorkEpubExport.exportable(listOf(safe.copy(hasEpub = false))) { true }.isEmpty())
    }

    /** iOS `filenameStripsControlCharacters`. */
    @Test fun filenameStripsControlCharacters() {
        val name = WorkEpubExport.safeFilename("bad\u0000/name:\nend\u200B\\x", "id")
        assertFalse(name.contains("\u0000"))
        assertFalse(name.contains("\n"))
        assertFalse(name.contains("/"))
        assertFalse(name.contains(":"))
        assertFalse(name.contains("\\"))
        assertFalse(name.contains("\u200B"))
        assertEquals("bad--name--end--x-id.epub", name)
    }

    /** iOS `safeFilename`: the first 70 characters of the title, then `-<id>.epub`. */
    @Test fun filenameKeepsSeventyCharactersAndStaysUnderTheFileSystemLimit() {
        assertEquals("a".repeat(70) + "-id.epub", WorkEpubExport.safeFilename("a".repeat(90), "id"))
        // Android-only safeguard: three-byte characters stop at 180 bytes, so the name stays writable.
        val name = WorkEpubExport.safeFilename("\u8A9E".repeat(90), "id")
        assertEquals("\u8A9E".repeat(60) + "-id.epub", name)
        assertTrue(name.toByteArray(Charsets.UTF_8).size <= 255)
    }

    /** iOS `staleExportCleanupLeavesFreshAndUnrelatedFolders`. */
    @Test fun staleExportCleanupLeavesFreshAndUnrelatedFolders() {
        val old = File(directory, "KudosWorkExport-old").also { it.mkdirs() }
        val fresh = File(directory, "KudosWorkExport-fresh").also { it.mkdirs() }
        val unrelated = File(directory, "Unrelated-old").also { it.mkdirs() }
        val past = System.currentTimeMillis() - 2 * WorkEpubExport.STALE_AFTER_MILLIS
        assertTrue(old.setLastModified(past))
        assertTrue(unrelated.setLastModified(past))
        WorkEpubExport.removeStaleExports(directory, System.currentTimeMillis() - WorkEpubExport.STALE_AFTER_MILLIS)
        assertFalse(old.exists())
        assertTrue(fresh.exists())
        assertTrue(unrelated.exists())
    }

    /** iOS `workConcealedMidExportIsSkippedAndTempFileRemoved`. */
    @Test fun workConcealedMidExportIsSkippedAndTempFileRemoved() = runBlocking {
        val firstMature = SavedWork(title = "First Secret", author = "Author", rating = "Explicit")
        val secondMature = SavedWork(title = "Second Secret", author = "Author", rating = "Mature")
        val safe = SavedWork(title = "Visible Work", author = "Author", rating = "Teen And Up Audiences")
        val works = listOf(firstMature, secondMature, safe)
        val folder = folder()
        var revealAll = true
        val privacy = io.github.cidy02.kudos.core.model.PrivacySettings(hideMatureContent = true)
        val available = { work: SavedWork ->
            LibraryPrivacy.visibility(work, privacy, io.github.cidy02.kudos.app.PrivacyRevealState(revealAll = revealAll)) ==
                LibraryPrivacyVisibility.Visible
        }
        val outcome = WorkEpubExport.prepareFiles(
            selected = works,
            folder = folder,
            wantsCover = true,
            isAvailable = available,
            sources = FakeSources(works),
            onProgress = { completed -> if (completed == 1) revealAll = false }
        )
        val safeTarget = File(folder, WorkEpubExport.safeFilename(safe.title, safe.id))
        assertTrue(outcome.failures.isEmpty())
        assertEquals(listOf(safeTarget), outcome.files)
        assertFalse(File(folder, WorkEpubExport.safeFilename(firstMature.title, firstMature.id)).exists())
        assertFalse(File(folder, WorkEpubExport.safeFilename(secondMature.title, secondMature.id)).exists())
        assertTrue(safeTarget.exists())
        assertTrue(names(safeTarget).contains("OEBPS/kudos-export-cover.jpg"))
    }

    /** Include Cover off: the exported copy is the stored EPUB, and no cover is drawn. */
    @Test fun withoutCoverTheCopyIsByteForByteAndNoArtIsMade() = runBlocking {
        val work = SavedWork(title = "Plain", author = "Author")
        val sources = FakeSources(listOf(work))
        val outcome = WorkEpubExport.prepareFiles(listOf(work), folder(), wantsCover = false, isAvailable = { true }, sources = sources)
        assertEquals(1, outcome.files.size)
        assertTrue(outcome.files.single().readBytes().contentEquals(sample))
        assertEquals(0, sources.generatedCalls)
    }

    /** The work's own art wins over a generated cover when its Cover choice wants it (iOS T-573). */
    @Test fun embeddedArtIsUsedBeforeTheGeneratedCover() = runBlocking {
        val work = SavedWork(title = "Art", author = "Author")
        val art = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 1, 2, 0xFF.toByte(), 0xD9.toByte())
        val sources = FakeSources(listOf(work), embedded = art)
        val outcome = WorkEpubExport.prepareFiles(listOf(work), folder(), wantsCover = true, isAvailable = { true }, sources = sources)
        assertEquals(0, sources.generatedCalls)
        var cover: ByteArray? = null
        ZipInputStream(ByteArrayInputStream(outcome.files.single().readBytes())).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                if (entry.name == "OEBPS/kudos-export-cover.jpg") cover = zip.readBytes()
            }
        }
        assertTrue(art.contentEquals(cover))
    }

    /** A work whose file is gone gets its numbered line; the others still export. */
    @Test fun aMissingFileIsAPerWorkFailure() = runBlocking {
        val present = SavedWork(title = "Here", author = "Author")
        val missing = SavedWork(title = "Gone", author = "Author")
        val sources = object : WorkEpubExport.Sources by FakeSources(listOf(present)) {}
        val progress = mutableListOf<Int>()
        val outcome = WorkEpubExport.prepareFiles(
            listOf(missing, present), folder(), wantsCover = true, isAvailable = { true }, sources = sources,
            onProgress = { progress += it }
        )
        assertEquals(listOf("Work 1: ${EpubCoverExport.UNREADABLE_FILE}"), outcome.failures)
        assertEquals(1, outcome.files.size)
        assertEquals(listOf(1, 2), progress)
    }

    /** Cancel Export: the work being written leaves no partial file and the cancellation propagates. */
    @Test fun cancelledExportLeavesNoPartialFile() = runBlocking {
        val work = SavedWork(title = "Cancelled", author = "Author")
        val folder = folder()
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val base = FakeSources(listOf(work))
        val sources = object : WorkEpubExport.Sources by base {
            override fun generatedJpeg(work: SavedWork): ByteArray? {
                started.complete(Unit)
                runBlocking { release.await() }
                return jpeg
            }
        }
        val export = async(Dispatchers.Default) {
            WorkEpubExport.prepareFiles(listOf(work), folder, wantsCover = true, isAvailable = { true }, sources = sources)
        }
        started.await()
        export.cancel()
        release.complete(Unit)
        try {
            export.await()
            fail("Expected the export to be cancelled")
        } catch (_: CancellationException) {
            assertTrue(folder.listFiles().orEmpty().isEmpty())
        }
    }

    @Test fun sheetCopyMatchesIOS() {
        assertEquals("Export 1 EPUB to Files or another app.", WorkEpubExport.exportCountLine(1))
        assertEquals("Export 3 EPUBs to Files or another app.", WorkEpubExport.exportCountLine(3))
        assertNull(WorkEpubExport.skippedLine(0))
        assertEquals("1 unavailable or hidden work will be skipped.", WorkEpubExport.skippedLine(1))
        assertEquals("2 unavailable or hidden works will be skipped.", WorkEpubExport.skippedLine(2))
        assertEquals("1 work could not be exported:", WorkEpubExport.failureHeader(1))
        assertEquals("2 works could not be exported:", WorkEpubExport.failureHeader(2))
        assertEquals("Preparing 1 of 3", WorkEpubExport.progressLine(1, 3))
        assertEquals("No works were available to export.", WorkEpubExport.emptyResultMessage(emptyList()))
        assertEquals(
            "No EPUBs could be exported. See the per-work failures below.",
            WorkEpubExport.emptyResultMessage(listOf("Work 1: x"))
        )
    }
}
