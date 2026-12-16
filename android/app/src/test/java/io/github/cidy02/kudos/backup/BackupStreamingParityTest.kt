package io.github.cidy02.kudos.backup

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.time.Instant
import java.util.Random
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-8: streamed export, a backup read in place from its file, and iOS's `.backup` limits in place of
 * the old 1 GiB / 128 MiB / 8 MiB caps. Ports of iOS `BackupLazyReadTests`,
 * `IncompleteBackupReportingTests` and the `writeArchive` preflight in `KudosBackupExport.swift`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BackupStreamingParityTest {
    @get:Rule val temporary = TemporaryFolder()

    @After
    fun resetLimits() {
        BackupLimits.manifestReadLimitOverride = null
    }

    // DATA-8 audit: reading sessions grow without bound on iOS, which has no manifest cap. A manifest past
    // the old 8 MiB cap must still import, and its unknown keys must survive for the next export.
    @Test
    fun aManifestOverEightMebibytesImports() {
        val log = "s".repeat(9 * 1024 * 1024)
        val bytes = BackupExporter.exportV2(
            KudosBackupPackage(manifest(work(WORK_A, hasEpub = false))),
            baseManifestJson = JsonObject(mapOf("futureReadingLog" to JsonPrimitive(log)))
        )
        assertTrue(bytes.size < 1024 * 1024) // deflated; the manifest itself is past 9 MiB

        val imported = BackupImporter.importV2Zip(bytes)

        assertEquals(WORK_A, imported.manifest.works.single().id)
        assertEquals(log.length, imported.rawManifestJson!!["futureReadingLog"]!!.jsonPrimitive.content.length)
    }

    @Test
    fun aManifestOverThisDevicesBudgetIsRefusedFromItsRecord() {
        val bytes = BackupExporter.exportV2(
            KudosBackupPackage(manifest(work(WORK_A, hasEpub = false))),
            baseManifestJson = JsonObject(mapOf("pad" to JsonPrimitive("p".repeat(2048))))
        )
        BackupLimits.manifestReadLimitOverride = 1024

        val error = assertThrows(BackupError.EntryTooLarge::class.java) { BackupImporter.importV2Zip(bytes) }
        assertEquals(BackupPaths.MANIFEST, error.path)
    }

    @Test
    fun theDeviceBudgetsStayBetweenTheOldCapsAndIosLimits() {
        assertEquals(BackupLimits.LEGACY_MANIFEST_BYTES, BackupLimits.manifestReadLimit(32L shl 20))
        assertEquals(64L shl 20, BackupLimits.manifestReadLimit(512L shl 20))
        assertEquals(BackupLimits.MAX_MANIFEST_BYTES, BackupLimits.manifestReadLimit(64L shl 30))
        assertEquals(BackupLimits.LEGACY_ENTRY_BYTES, BackupLimits.inMemoryEntryLimit(128L shl 20))
        assertEquals(BackupLimits.MAX_ENTRY_BYTES, BackupLimits.inMemoryEntryLimit(64L shl 30))
        // iOS MiniZip.Limits.backup, and the font limits Android already shared with iOS.
        assertEquals(250_000, BackupLimits.MAX_ENTRY_COUNT)
        assertEquals(1_000_000_000L, BackupLimits.MAX_ENTRY_BYTES)
        assertEquals(64_000_000_000L, BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES)
        assertEquals(4L * 1024 * 1024, BackupLimits.MAX_FONT_ENTRY_BYTES)
        assertEquals(32L * 1024 * 1024, BackupLimits.MAX_TOTAL_FONT_BYTES)
    }

    // iOS BackupLazyReadTests.zipReadDoesNotExtractWorksUntilAccessed: opening reads the manifest only; a
    // work's bytes are read when asked for. The proof here: B is damaged on disk after the open, and only
    // B goes missing.
    @Test
    fun aBackupFileIsReadInPlaceAndAWorkIsReadOnlyWhenAskedFor() {
        val bytesA = "epub-a ".repeat(200).toByteArray()
        val bytesB = "epub-b ".repeat(200).toByteArray()
        val file = writeArchive(
            manifest(work(WORK_A), work(WORK_B)),
            mapOf(WORK_A to BackupExportAsset.of(bytesA), WORK_B to BackupExportAsset.of(bytesB))
        )

        BackupImporter.openV2Zip(file).use { opened ->
            assertEquals(setOf(WORK_A, WORK_B), opened.pack.epubFilesByWorkId.keys)
            damageEntry(file, BackupPaths.workEntryName(WORK_B))

            assertArrayEquals(bytesA, opened.pack.epubFilesByWorkId[WORK_A])
            // iOS: "bytes that fail their checksum are refused, which surfaces as the same absence".
            assertNull(opened.pack.epubFilesByWorkId[WORK_B])
        }
    }

    // iOS IncompleteBackupReportingTests.aWorkWhosePromisedEPUBNeverArrivesIsCounted, for bytes that are
    // in the archive but fail their CRC.
    @Test
    fun aPromisedEpubThatFailsItsChecksumIsCountedAsMissing() {
        val file = writeArchive(
            manifest(work(WORK_B)),
            mapOf(WORK_B to BackupExportAsset.of("epub-b ".repeat(200).toByteArray()))
        )
        damageEntry(file, BackupPaths.workEntryName(WORK_B))

        BackupImporter.openV2Zip(file).use { opened ->
            val result = BackupMergeService.merge(
                current = BackupLibrarySnapshot(),
                backup = opened.pack,
                mode = BackupImportMode.MERGE
            )
            assertEquals(1, result.summary.worksMissingPromisedEPUB)
            assertEquals(1, result.summary.worksRestored)
            assertTrue(result.epubFilesToWriteByWorkId.isEmpty())
        }
    }

    // iOS IncompleteBackupReportingTests.theStreamingExporterNamesWhatItCouldNotInclude, and writeArchive
    // skipping a conversion record whose original could not be opened.
    @Test
    fun theStreamingExporterNamesWhatItCouldNotInclude() {
        val pdf = "$WORK_B.pdf"
        val record = "${WORK_B}${BackupPaths.CONVERSION_RECORD_SUFFIX}"
        val out = temporary.newFile("named.kudosbackup")
        val skipped = out.outputStream().use { stream ->
            BackupExporter.writeV2(
                manifest = manifest(work(WORK_A), work(WORK_B)),
                epubs = mapOf(
                    WORK_A to BackupExportAsset(4, probe = { false }) { null },
                    WORK_B to BackupExportAsset.of("epub-b".toByteArray())
                ),
                fonts = emptyMap(),
                originals = mapOf(
                    pdf to BackupExportAsset(3, probe = { false }) { null },
                    record to BackupExportAsset.of("{}".toByteArray())
                ),
                output = stream
            )
        }

        assertEquals(
            setOf(BackupPaths.workEntryName(WORK_A), "${BackupPaths.ORIGINALS_DIRECTORY}/$pdf",
                "${BackupPaths.ORIGINALS_DIRECTORY}/$record"),
            skipped.toSet()
        )
        // The export still succeeds, with what it could read.
        BackupZipArchive.open(out).use { archive ->
            assertEquals(
                listOf(BackupPaths.MANIFEST, BackupPaths.workEntryName(WORK_B)),
                archive.entries.map { it.name }
            )
        }
    }

    // iOS writeArchive: a file whose size changes while it is copied aborts the export.
    @Test
    fun aFileThatChangesWhileItIsWrittenAbortsTheExport() {
        val error = assertThrows(IOException::class.java) {
            BackupExporter.writeV2(
                manifest = manifest(work(WORK_A)),
                epubs = mapOf(WORK_A to BackupExportAsset(4) { ByteArrayInputStream(ByteArray(6)) }),
                fonts = emptyMap(),
                originals = emptyMap(),
                output = java.io.ByteArrayOutputStream()
            )
        }
        assertTrue(error.message!!.contains("changed"))
    }

    // iOS writeArchive's stat-only preflight: nothing is opened when a file is over the per-entry limit.
    @Test
    fun anEntryOverOneGigabyteIsRefusedBeforeAnythingIsOpened() {
        val error = assertThrows(BackupError.EntryTooLarge::class.java) {
            BackupExporter.writeV2(
                manifest = manifest(work(WORK_A)),
                epubs = mapOf(WORK_A to BackupExportAsset(BackupLimits.MAX_ENTRY_BYTES + 1) { error("opened") }),
                fonts = emptyMap(),
                originals = emptyMap(),
                output = java.io.ByteArrayOutputStream()
            )
        }
        assertEquals(BackupPaths.workEntryName(WORK_A), error.path)
    }

    /**
     * DATA-8 audit: a backup over 2 GiB is written and read back without holding it. Three 800 MB books
     * come from a generator (a 16 KB random block, repeated, so the file deflates to tens of MB), stream
     * through the exporter to a file, and one streams back out through its CRC. Neither side holds more
     * than a buffer, so this passes inside the test JVM's 512 MB heap.
     */
    @Test
    fun aBackupOverTwoGigabytesIsWrittenAndReadWithoutHoldingIt() {
        val big = 800_000_000L
        val large = listOf(WORK_B, WORK_C, WORK_D)
        val small = "a small book".toByteArray()
        val epubs = large.associateWith { BackupExportAsset(big) { RepeatingStream(big) } } +
            (WORK_A to BackupExportAsset.of(small))
        val file = writeArchive(manifest(*(large + WORK_A).map { work(it) }.toTypedArray()), epubs)
        assertTrue("archive is ${file.length()} bytes", file.length() < 200L * 1024 * 1024)

        BackupZipArchive.open(file).use { archive ->
            assertEquals(large.size * big + small.size, archive.entries.filter { it.name.startsWith("Works/") }.sumOf { it.uncompressedSize })
            var total = 0L
            archive.openStream(archive.entry(BackupPaths.workEntryName(WORK_C))!!).use { stream ->
                val buffer = ByteArray(1 shl 16)
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) break
                    total += n
                }
            }
            assertEquals(big, total)
        }
        BackupImporter.openV2Zip(file).use { opened ->
            assertEquals(4, opened.pack.manifest.works.size)
            assertArrayEquals(small, opened.pack.epubFilesByWorkId[WORK_A])
        }
        file.delete()
    }

    @Test
    fun aPickedBackupIsCopiedWithinItsBoundsAndTheSpaceLeft() {
        val destination = File(temporary.root, "copy.kudosbackup")
        BackupStagingFiles.copyBounded(ByteArrayInputStream(ByteArray(10) { it.toByte() }), destination, null, maxBytes = 10)
        assertEquals(10L, destination.length())

        assertThrows(BackupError.InvalidPackage::class.java) {
            BackupStagingFiles.copyBounded(ByteArrayInputStream(ByteArray(11)), destination, null, maxBytes = 10)
        }
        // A size the provider reports is refused before anything is read.
        val untouched = object : InputStream() {
            override fun read(): Int = error("read")
        }
        assertThrows(BackupError.InvalidPackage::class.java) {
            BackupStagingFiles.copyBounded(untouched, destination, knownSize = 11, maxBytes = 10)
        }
        assertThrows(IOException::class.java) {
            BackupStagingFiles.copyBounded(untouched, destination, knownSize = 5, maxBytes = 10, freeSpace = { 4 })
        }
        assertEquals(BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES / 100 * 101, BackupStagingFiles.MAX_ARCHIVE_FILE_BYTES)
    }

    @Test
    fun aStreamedUndoCopyIsPublishedWithoutReplacingAnEarlierOne() {
        val directory = temporary.newFolder("Documents")
        val at = Instant.parse("2026-06-26T12:00:00Z")
        val first = SafetyCopies.newStagedFile(directory).also { it.writeBytes(byteArrayOf(1)) }
        val second = SafetyCopies.newStagedFile(directory).also { it.writeBytes(byteArrayOf(2)) }
        assertTrue(first.name.startsWith(".kudos-safety-"))

        val firstName = SafetyCopies.publish(directory, first, at)
        val secondName = SafetyCopies.publish(directory, second, at)

        assertNotEquals(firstName, secondName)
        assertArrayEquals(byteArrayOf(1), File(directory, firstName).readBytes())
        assertArrayEquals(byteArrayOf(2), File(directory, secondName).readBytes())
        assertFalse(first.exists())
        assertFalse(second.exists())
    }

    // ---- fixtures ----

    private fun writeArchive(manifest: KudosBackupManifest, epubs: Map<String, BackupExportAsset>): File {
        val file = temporary.newFile()
        file.outputStream().buffered().use { stream ->
            val skipped = BackupExporter.writeV2(manifest, epubs, emptyMap(), emptyMap(), stream)
            assertTrue(skipped.isEmpty())
        }
        return file
    }

    /** Flips a byte in the middle of an entry's stored data, in place. */
    private fun damageEntry(file: File, name: String) {
        val entry = BackupZipArchive.open(file).use { it.entry(name)!! }
        RandomAccessFile(file, "rw").use { raf ->
            val header = ByteArray(30)
            raf.seek(entry.localHeaderOffset)
            raf.readFully(header)
            val nameLength = (header[26].toInt() and 255) or ((header[27].toInt() and 255) shl 8)
            val extraLength = (header[28].toInt() and 255) or ((header[29].toInt() and 255) shl 8)
            val at = entry.localHeaderOffset + 30 + nameLength + extraLength + entry.compressedSize / 2
            raf.seek(at)
            val original = raf.read()
            raf.seek(at)
            raf.write(original xor 0x5A)
        }
    }

    /** [length] bytes of one random 16 KB block over and over: compressible, never held. */
    private class RepeatingStream(private val length: Long) : InputStream() {
        private var position = 0L

        override fun read(): Int {
            if (position >= length) return -1
            return BLOCK[(position++ % BLOCK.size).toInt()].toInt() and 255
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (position >= length) return -1
            val at = (position % BLOCK.size).toInt()
            val count = minOf(len.toLong(), length - position, (BLOCK.size - at).toLong()).toInt()
            System.arraycopy(BLOCK, at, b, off, count)
            position += count
            return count
        }

        companion object {
            private val BLOCK = ByteArray(16 * 1024).also { Random(8).nextBytes(it) }
        }
    }

    private fun manifest(vararg works: BackupWork) = KudosBackupManifest(
        version = BackupVersion.CURRENT,
        exportedAt = EXPORTED_AT,
        works = works.toList()
    )

    private fun work(id: String, hasEpub: Boolean = true) = BackupWork(
        id = id,
        title = "Invented Book",
        author = "Invented Author",
        dateAdded = EXPORTED_AT,
        hasEPUB = hasEpub
    )

    private companion object {
        const val EXPORTED_AT = "2026-06-26T12:00:00Z"
        const val WORK_A = "11111111-1111-4111-8111-111111111111"
        const val WORK_B = "22222222-2222-4222-8222-222222222222"
        const val WORK_C = "33333333-3333-4333-8333-333333333333"
        const val WORK_D = "44444444-4444-4444-8444-444444444444"
    }
}
