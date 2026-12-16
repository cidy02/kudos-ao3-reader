package io.github.cidy02.kudos.backup

import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * DATA-8: the `.kudosbackup` reader that replaced the in-memory ZIP walk. Ports of iOS
 * `MiniZipHostileTests` (with `HostileZipFixture`), `MiniZipCRCTests` and `MiniZipZip64Tests`, against
 * `MiniZip.Limits.backup`. Large archives are synthetic: a central directory that only claims sizes, or a
 * source whose data regions are zeros made on demand, so no test holds or writes more than a few MB.
 */
class BackupZipArchiveTest {
    @get:Rule val temporary = TemporaryFolder()

    // iOS MiniZipCRCTests / MiniZipZip64Tests: stored and deflated round trips, from bytes and from a file.
    @Test
    fun readsStoredAndDeflatedEntriesFromBytesAndFromAFile() {
        val text = "hello".repeat(1000).toByteArray()
        val noise = ByteArray(70_000) { (it * 31).toByte() }
        for (stored in listOf(false, true)) {
            val bytes = zip(stored, "manifest.json" to text, "Works/x.epub" to noise, "empty" to ByteArray(0))
            BackupZipArchive.open(bytes).use { archive ->
                assertArrayEquals(text, archive.readBytes(archive.entry("manifest.json")!!))
                assertArrayEquals(noise, archive.readBytes(archive.entry("Works/x.epub")!!))
                assertArrayEquals(ByteArray(0), archive.readBytes(archive.entry("empty")!!))
            }
            val file = temporary.newFile()
            file.writeBytes(bytes)
            BackupZipArchive.open(file).use { archive ->
                assertArrayEquals(noise, archive.readBytes(archive.entry("Works/x.epub")!!))
            }
        }
    }

    // iOS MiniZipCRCTests: bytes that do not match their CRC are refused when read.
    @Test
    fun bytesThatFailTheirChecksumAreRefusedWhenRead() {
        val bytes = zip(true, "a" to ByteArray(1000) { it.toByte() })
        val dataStart = 30 + 1 // local header + the one-byte name; ZipOutputStream adds no extra for stored
        bytes[dataStart + 10] = (bytes[dataStart + 10] + 1).toByte()
        BackupZipArchive.open(bytes).use { archive ->
            val error = assertThrows(BackupError.InvalidPackage::class.java) {
                archive.readBytes(archive.entry("a")!!)
            }
            assertEquals(BackupZipArchive.DATA_MISMATCH, error.message)
        }
    }

    // iOS MiniZipHostileTests: ratio bomb, encrypted flag, unknown method, the empty-deflate claim,
    // a stored size mismatch, an entry over 1 GB, traversal, and a drive prefix.
    @Test
    fun hostileRecordsAreRefusedAtOpen() {
        val base = zip(false, "a" to "x".repeat(5000).toByteArray())
        fun patched(change: (ByteArray, Int) -> Unit) = base.copyOf().also { change(it, centralRecord(it)) }

        assertEquals(BackupZipArchive.SUSPICIOUS_RATIO, invalid { patched { b, r -> w32(b, r + 24, u32(b, r + 20) * 1200) } })
        assertEquals(BackupZipArchive.UNSUPPORTED, invalid { patched { b, r -> w16(b, r + 8, u16(b, r + 8) or 1) } })
        assertEquals(BackupZipArchive.UNSUPPORTED, invalid { patched { b, r -> w16(b, r + 10, 12) } })
        assertEquals(BackupZipArchive.SUSPICIOUS_RATIO, invalid { patched { b, r -> w32(b, r + 20, 0) } })
        val stored = zip(true, "a" to ByteArray(10))
        assertEquals(BackupZipArchive.MALFORMED, invalid { stored.copyOf().also { w32(it, centralRecord(it) + 24, 11) } })

        val overOneGigabyte = patched { b, r -> w32(b, r + 20, 2_000_000L); w32(b, r + 24, 1_000_000_001L) }
        assertEquals("a", assertThrows(BackupError.EntryTooLarge::class.java) { BackupZipArchive.open(overOneGigabyte) }.path)

        assertThrows(BackupError.UnsafePath::class.java) { BackupZipArchive.open(zip(false, "../evil" to ByteArray(1))) }
        assertThrows(BackupError.UnsafePath::class.java) { BackupZipArchive.open(zip(false, "/evil" to ByteArray(1))) }
        assertThrows(BackupError.UnsafePath::class.java) { BackupZipArchive.open(zip(false, "C:/evil" to ByteArray(1))) }
    }

    @Test
    fun anUnderstatedSizeIsCaughtByTheDataNotTrusted() {
        val base = zip(false, "a" to "x".repeat(5000).toByteArray())
        val lie = base.copyOf().also { w32(it, centralRecord(it) + 24, 4999) }
        BackupZipArchive.open(lie).use { archive ->
            assertThrows(BackupError.InvalidPackage::class.java) { archive.readBytes(archive.entry("a")!!) }
        }
    }

    @Test
    fun aDuplicateNameIsRefused() {
        val bytes = zip(true, "Works/a.epub" to ByteArray(3), "Works/b.epub" to ByteArray(3))
        // Rename the second record in the central directory to the first's name.
        val second = centralRecord(bytes, 1)
        bytes[second + 46 + "Works/".length] = 'a'.code.toByte()
        assertThrows(BackupError.DuplicateEntry::class.java) { BackupZipArchive.open(bytes) }
    }

    // iOS Limits.backup.maxTotalUncompressedSize: 64 GB, judged from the records alone.
    @Test
    fun aTotalOverSixtyFourGigabytesIsRefusedFromItsRecords() {
        assertThrows(BackupError.ArchiveTooLarge::class.java) {
            BackupZipArchive.open(claimsOnly(count = 65, size = 999_999_999L))
        }
        BackupZipArchive.open(claimsOnly(count = 64, size = 999_999_999L)).use { assertEquals(64, it.entries.size) }
    }

    // iOS Limits.backup.maxEntryCount: 250,000, read from a ZIP64 end record before any entry.
    @Test
    fun moreThanTheEntryLimitIsRefusedBeforeAnyRecordIsRead() {
        val out = ByteArrayOutputStream()
        out.le(0x06064b50, 4); out.le(44, 8); out.le(45, 2); out.le(45, 2); out.le(0, 4); out.le(0, 4)
        out.le(250_001, 8); out.le(250_001, 8); out.le(0, 8); out.le(0, 8)
        out.le(0x07064b50, 4); out.le(0, 4); out.le(0, 8); out.le(1, 4)
        out.le(0x06054b50, 4); out.le(0, 2); out.le(0, 2); out.le(0xFFFF, 2); out.le(0xFFFF, 2)
        out.le(0xFFFFFFFFL, 4); out.le(0xFFFFFFFFL, 4); out.le(0, 2)
        assertEquals(BackupZipArchive.ARCHIVE_TOO_LARGE, invalid { out.toByteArray() })
    }

    /**
     * DATA-8 audit: a backup far past the old 1 GiB cap reads without holding it. Five 900 MB entries
     * (4.5 GB, so every later offset needs ZIP64) over a source that makes their zeros on demand: nothing
     * is on disk and the heap holds one 64 KB buffer while an entry past 2^31 streams through its CRC.
     */
    @Test
    fun anArchivePastFourGigabytesReadsThroughZip64Offsets() {
        val hole = 900_000_000L
        val tail = "the last book".toByteArray()
        val zeroCrc = CRC32().also { crc ->
            val zeros = ByteArray(1 shl 20)
            var left = hole
            while (left > 0) {
                val n = minOf(left, zeros.size.toLong()).toInt()
                crc.update(zeros, 0, n)
                left -= n
            }
        }.value
        val source = SyntheticSource()
        val central = ByteArrayOutputStream()
        fun add(name: String, size: Long, crc: Long, data: ByteArray?) {
            val at = source.end
            source.append(localZip64Header(name, size, crc))
            if (data != null) source.append(data) else source.skip(size)
            central.write(centralZip64Record(name, size, crc, at))
        }
        add("manifest.json", 2, crcOf("{}".toByteArray()), "{}".toByteArray())
        for (index in 0 until 5) add("Works/$index.epub", hole, zeroCrc, null)
        add("Works/tail.epub", tail.size.toLong(), crcOf(tail), tail)
        val directoryStart = source.end
        source.append(central.toByteArray())
        val zip64End = source.end
        val end = ByteArrayOutputStream()
        end.le(0x06064b50, 4); end.le(44, 8); end.le(45, 2); end.le(45, 2); end.le(0, 4); end.le(0, 4)
        end.le(7, 8); end.le(7, 8); end.le(central.size().toLong(), 8); end.le(directoryStart, 8)
        end.le(0x07064b50, 4); end.le(0, 4); end.le(zip64End, 8); end.le(1, 4)
        end.le(0x06054b50, 4); end.le(0, 2); end.le(0, 2); end.le(0xFFFF, 2); end.le(0xFFFF, 2)
        end.le(0xFFFFFFFFL, 4); end.le(0xFFFFFFFFL, 4); end.le(0, 2)
        source.append(end.toByteArray())
        assertTrue(source.size > 4L * 1024 * 1024 * 1024)

        BackupZipArchive.open(source).use { archive ->
            assertEquals(7, archive.entries.size)
            assertArrayEquals(tail, archive.readBytes(archive.entry("Works/tail.epub")!!))
            assertTrue(archive.entry("Works/tail.epub")!!.localHeaderOffset > 0xFFFFFFFFL)
            var total = 0L
            archive.openStream(archive.entry("Works/4.epub")!!).use { stream ->
                val buffer = ByteArray(1 shl 16)
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) break
                    total += n
                }
            }
            assertEquals(hole, total)
            // readBytes refuses from the record, before allocating.
            assertThrows(BackupError.EntryTooLarge::class.java) {
                archive.readBytes(archive.entry("Works/0.epub")!!, maxBytes = 1024)
            }
        }
    }

    @Test
    fun lazyByteMapReadsAValueOnlyWhenItIsAskedFor() {
        val reads = mutableListOf<String>()
        val map = LazyByteMap(linkedMapOf<String, () -> ByteArray?>(
            "a" to { reads += "a"; byteArrayOf(1) },
            "b" to { reads += "b"; null }
        ))
        assertEquals(setOf("a", "b"), map.keys)
        assertTrue(map.containsKey("b"))
        assertTrue(map.toString().contains("a"))
        assertTrue(reads.isEmpty())
        assertArrayEquals(byteArrayOf(1), map["a"])
        assertEquals(listOf("a"), reads)
        assertEquals(null, map["b"])
        assertThrows(java.io.IOException::class.java) { map.entries.last().value }
    }

    // ---- fixtures (iOS HostileZipFixture builds the same records by hand) ----

    private fun invalid(bytes: () -> ByteArray): String? =
        assertThrows(BackupError.InvalidPackage::class.java) { BackupZipArchive.open(bytes()) }.message

    private fun zip(stored: Boolean, vararg members: Pair<String, ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            members.forEach { (name, bytes) ->
                val entry = ZipEntry(name)
                if (stored) {
                    entry.method = ZipEntry.STORED
                    entry.size = bytes.size.toLong()
                    entry.compressedSize = bytes.size.toLong()
                    entry.crc = crcOf(bytes)
                }
                zip.putNextEntry(entry)
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }

    private fun claimsOnly(count: Int, size: Long): ByteArray {
        val out = ByteArrayOutputStream()
        repeat(count) { index ->
            val name = "Works/$index.epub".toByteArray()
            out.le(0x02014b50, 4); out.le(20, 2); out.le(20, 2); out.le(0, 2); out.le(0, 2); out.le(0, 4); out.le(0, 4)
            out.le(size, 4); out.le(size, 4); out.le(name.size.toLong(), 2); out.le(0, 2); out.le(0, 2); out.le(0, 2)
            out.le(0, 2); out.le(0, 4); out.le(0, 4)
            out.write(name)
        }
        val directorySize = out.size().toLong()
        out.le(0x06054b50, 4); out.le(0, 2); out.le(0, 2); out.le(count.toLong(), 2); out.le(count.toLong(), 2)
        out.le(directorySize, 4); out.le(0, 4); out.le(0, 2)
        return out.toByteArray()
    }

    private fun localZip64Header(name: String, size: Long, crc: Long): ByteArray {
        val out = ByteArrayOutputStream()
        val nameBytes = name.toByteArray()
        out.le(0x04034b50, 4); out.le(45, 2); out.le(0, 2); out.le(0, 2); out.le(0, 2); out.le(0, 2); out.le(crc, 4)
        out.le(0xFFFFFFFFL, 4); out.le(0xFFFFFFFFL, 4); out.le(nameBytes.size.toLong(), 2); out.le(20, 2)
        out.write(nameBytes)
        out.le(1, 2); out.le(16, 2); out.le(size, 8); out.le(size, 8)
        return out.toByteArray()
    }

    private fun centralZip64Record(name: String, size: Long, crc: Long, offset: Long): ByteArray {
        val out = ByteArrayOutputStream()
        val nameBytes = name.toByteArray()
        out.le(0x02014b50, 4); out.le(45, 2); out.le(45, 2); out.le(0, 2); out.le(0, 2); out.le(0, 4); out.le(crc, 4)
        out.le(0xFFFFFFFFL, 4); out.le(0xFFFFFFFFL, 4); out.le(nameBytes.size.toLong(), 2); out.le(28, 2)
        out.le(0, 2); out.le(0, 2); out.le(0, 2); out.le(0, 4); out.le(0xFFFFFFFFL, 4)
        out.write(nameBytes)
        out.le(1, 2); out.le(24, 2); out.le(size, 8); out.le(size, 8); out.le(offset, 8)
        return out.toByteArray()
    }

    /** Written regions in a sea of zeros: a multi-gigabyte archive that costs only its headers. */
    private class SyntheticSource : ZipByteSource {
        private val regions = mutableListOf<Pair<Long, ByteArray>>()
        var end = 0L
            private set

        fun append(bytes: ByteArray) {
            regions += end to bytes
            end += bytes.size
        }

        fun skip(count: Long) {
            end += count
        }

        override val size: Long get() = end

        override fun read(position: Long, buffer: ByteArray, offset: Int, length: Int): Int {
            if (position < 0 || position >= end) return 0
            val count = minOf(length.toLong(), end - position).toInt()
            java.util.Arrays.fill(buffer, offset, offset + count, 0)
            for ((start, bytes) in regions) {
                val from = maxOf(start, position)
                val to = minOf(start + bytes.size, position + count)
                if (from < to) {
                    System.arraycopy(bytes, (from - start).toInt(), buffer, offset + (from - position).toInt(), (to - from).toInt())
                }
            }
            return count
        }

        override fun close() = Unit
    }

    private fun centralRecord(bytes: ByteArray, index: Int = 0): Int {
        var eocd = bytes.size - 22
        while (u32(bytes, eocd) != 0x06054b50L) eocd--
        var offset = u32(bytes, eocd + 16).toInt()
        repeat(index) { offset += 46 + u16(bytes, offset + 28) + u16(bytes, offset + 30) + u16(bytes, offset + 32) }
        return offset
    }

    private fun crcOf(bytes: ByteArray) = CRC32().apply { update(bytes) }.value
    private fun u16(b: ByteArray, o: Int) = (b[o].toInt() and 255) or ((b[o + 1].toInt() and 255) shl 8)
    private fun u32(b: ByteArray, o: Int) =
        (b[o].toLong() and 255) or ((b[o + 1].toLong() and 255) shl 8) or
            ((b[o + 2].toLong() and 255) shl 16) or ((b[o + 3].toLong() and 255) shl 24)
    private fun w16(b: ByteArray, o: Int, v: Int) { b[o] = v.toByte(); b[o + 1] = (v shr 8).toByte() }
    private fun w32(b: ByteArray, o: Int, v: Long) { for (i in 0 until 4) b[o + i] = (v shr (8 * i)).toByte() }
    private fun OutputStream.le(value: Long, bytes: Int) { for (i in 0 until bytes) write((value shr (8 * i)).toInt() and 255) }
    private fun OutputStream.le(value: Int, bytes: Int) = le(value.toLong(), bytes)
}
