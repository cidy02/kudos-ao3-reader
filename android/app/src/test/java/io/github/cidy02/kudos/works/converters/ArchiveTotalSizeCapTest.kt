package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.works.PickedDocumentReader
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-13 fix round 1, review P3-1: a ZIP opened or shared from another app reaches
 * [ArchiveWorkConverter], which now stops at a total inflated size (iOS bounds the same walk with
 * `MiniZip.Limits.epub.maxTotalUncompressedSize` and `MiniZipError.archiveTooLarge`). Small caps
 * stand in for the real one so the test heap is never at risk.
 */
class ArchiveTotalSizeCapTest {
    private fun zip(vararg members: Pair<String, ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zos ->
            members.forEach { (name, body) ->
                zos.putNextEntry(ZipEntry(name)); zos.write(body); zos.closeEntry()
            }
        }
        return out.toByteArray()
    }

    private fun prose(label: String, size: Int): ByteArray =
        ("$label. " + "The lamp is lit and the tide comes in. ".repeat(size / 39 + 1)).toByteArray().copyOf(size)

    private val chapters = zip(
        "chapter1.txt" to prose("One", 1_000),
        "chapter2.txt" to prose("Two", 1_000),
        "chapter3.txt" to prose("Three", 1_000)
    )

    @Test fun anArchiveWithinTheCapStillConverts() {
        assertNotNull(ArchiveWorkConverter.convert("Tides", chapters, maxTotalBytes = 3_000))
    }

    @Test fun anArchiveThatUnpacksPastTheCapIsRefusedWithIOSCopy() {
        val refusal = assertThrows(ArchiveWorkConverter.TooLargeException::class.java) {
            ArchiveWorkConverter.convert("Tides", chapters, maxTotalBytes = 2_999)
        }
        assertEquals("The archive's total uncompressed size exceeds the allowed limit.", refusal.message)
    }

    @Test fun membersKudosDoesNotReadStillCountTowardTheCap() {
        // An image, or a member too big to be a chapter, is inflated to be skipped; that counts.
        val padded = zip("chapter1.txt" to prose("One", 500), "cover.png" to ByteArray(5_000))
        assertNotNull(ArchiveWorkConverter.convert("Tides", padded, maxTotalBytes = 5_500))
        assertThrows(ArchiveWorkConverter.TooLargeException::class.java) {
            ArchiveWorkConverter.convert("Tides", padded, maxTotalBytes = 5_499)
        }
    }

    // Fix round 2, review N3: a "directory" entry that carries deflated data is inflated too when
    // the walk moves past it, so it counts like any other member.
    @Test fun aDirectoryEntryWithDataCountsTowardTheCap() {
        val padded = zip("chapter1.txt" to prose("One", 500), "padding/" to ByteArray(5_000))
        assertNotNull(ArchiveWorkConverter.convert("Tides", padded, maxTotalBytes = 5_500))
        assertThrows(ArchiveWorkConverter.TooLargeException::class.java) {
            ArchiveWorkConverter.convert("Tides", padded, maxTotalBytes = 5_499)
        }
        // An ordinary, empty directory entry costs nothing and still converts.
        val foldered = zip("book/" to ByteArray(0), "book/chapter1.txt" to prose("One", 500))
        assertNotNull(ArchiveWorkConverter.convert("Tides", foldered, maxTotalBytes = 500))
    }

    @Test fun theCapLeavesRoomForAnyDocumentKudosOpensOnItsOwn() {
        // A work that imports as one HTML or text file (up to 32 MB) still imports zipped.
        assertTrue(ArchiveWorkConverter.MAX_TOTAL_BYTES >= 2 * PickedDocumentReader.MAX_BYTES)
    }
}
