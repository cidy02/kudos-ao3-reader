package io.github.cidy02.kudos.backup

import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.file.StandardOpenOption
import java.util.zip.CRC32
import java.util.zip.DataFormatException
import java.util.zip.Inflater

/** Random access to an archive's bytes: the picked file on disk, or bytes a caller already holds. */
internal interface ZipByteSource : Closeable {
    val size: Long

    /** Reads up to [length] bytes at [position]; fewer only at the end of the source. */
    fun read(position: Long, buffer: ByteArray, offset: Int, length: Int): Int
}

internal class ByteArrayZipSource(private val bytes: ByteArray) : ZipByteSource {
    override val size: Long get() = bytes.size.toLong()

    override fun read(position: Long, buffer: ByteArray, offset: Int, length: Int): Int {
        if (position < 0 || position >= bytes.size) return 0
        val count = minOf(length.toLong(), bytes.size - position).toInt()
        System.arraycopy(bytes, position.toInt(), buffer, offset, count)
        return count
    }

    override fun close() = Unit
}

/** Positional reads leave the channel's own position alone, so entries can be read in any order. */
internal class FileZipSource(file: File) : ZipByteSource {
    private val channel = FileChannel.open(file.toPath(), StandardOpenOption.READ)
    override val size: Long = channel.size()

    override fun read(position: Long, buffer: ByteArray, offset: Int, length: Int): Int {
        var done = 0
        while (done < length) {
            val count = channel.read(ByteBuffer.wrap(buffer, offset + done, length - done), position + done)
            if (count <= 0) break
            done += count
        }
        return done
    }

    override fun close() = channel.close()
}

/**
 * iOS `MiniZip.Limits`: what an archive may claim before anything trusts it. [BACKUP] is `Limits.backup`; a Word
 * document's tighter profile lives with its reader (`writing/docx/DocxReader.kt`).
 */
internal data class ZipArchiveLimits(
    val maxEntryCount: Int,
    val maxEntryBytes: Long,
    val maxTotalUncompressedBytes: Long,
    val maxCompressionRatio: Long,
) {
    companion object {
        val BACKUP = ZipArchiveLimits(
            maxEntryCount = BackupLimits.MAX_ENTRY_COUNT,
            maxEntryBytes = BackupLimits.MAX_ENTRY_BYTES,
            maxTotalUncompressedBytes = BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES,
            maxCompressionRatio = BackupLimits.MAX_COMPRESSION_RATIO,
        )
    }
}

/** One central-directory record, every size resolved through ZIP64 where the classic field was saturated. */
internal class BackupZipEntry(
    val name: String,
    val method: Int,
    val crc: Long,
    val compressedSize: Long,
    val uncompressedSize: Long,
    val localHeaderOffset: Long
) {
    val isDirectory: Boolean get() = name.endsWith("/")
}

/**
 * iOS `MiniZip` with `Limits.backup` (`Reading/MiniZip.swift`), read from a file instead of memory.
 *
 * Every entry is validated while the central directory is parsed (method, encryption flag, declared
 * sizes, compression ratio, the running total, ZIP64 resolution, name safety, duplicates), so an
 * archive is refused whole before any entry is inflated or any byte is trusted. Entries are read on
 * demand, one at a time, against the sizes and CRC-32 their record declares (iOS checks the CRC of a
 * `.kudosbackup` entry the same way). Nothing here holds more than one entry.
 *
 * Android keeps its own error types (an unsafe path is [BackupError.UnsafePath], a repeated name is
 * [BackupError.DuplicateEntry]) and an empty directory still opens, so an empty archive goes on being
 * "missing manifest.json".
 */
internal class BackupZipArchive private constructor(
    private val source: ZipByteSource,
    val entries: List<BackupZipEntry>,
    private val centralDirectoryStart: Long
) : Closeable {
    private val byName: Map<String, BackupZipEntry> = entries.associateBy { it.name }

    fun entry(name: String): BackupZipEntry? = byName[name]

    override fun close() = source.close()

    /** The entry's bytes, refused past [maxBytes] from its record alone, before anything is inflated. */
    fun readBytes(entry: BackupZipEntry, maxBytes: Long = BackupLimits.MAX_ENTRY_BYTES): ByteArray {
        if (entry.uncompressedSize > maxBytes || entry.uncompressedSize > Int.MAX_VALUE - 8) {
            throw BackupError.EntryTooLarge(entry.name)
        }
        val output = ByteArray(entry.uncompressedSize.toInt())
        openStream(entry).use { input ->
            var filled = 0
            while (filled < output.size) {
                val count = input.read(output, filled, output.size - filled)
                if (count < 0) break
                filled += count
            }
            // The stream checks the length and CRC when it reaches the end.
            if (filled != output.size || input.read() != -1) throw BackupError.InvalidPackage(DATA_MISMATCH)
        }
        return output
    }

    /**
     * A stream of the entry's bytes. It ends with [BackupError.InvalidPackage] when the data runs past or
     * stops short of the declared size, or does not match the declared CRC-32.
     */
    fun openStream(entry: BackupZipEntry): InputStream {
        val header = ByteArray(LOCAL_HEADER_BYTES)
        if (source.read(entry.localHeaderOffset, header, 0, 4) < 4 || u32(header, 0) != LOCAL_SIGNATURE) {
            throw BackupError.InvalidPackage(MALFORMED)
        }
        if (source.read(entry.localHeaderOffset + 4, header, 4, LOCAL_HEADER_BYTES - 4) < LOCAL_HEADER_BYTES - 4) {
            throw BackupError.InvalidPackage(TRUNCATED)
        }
        val dataStart = entry.localHeaderOffset + LOCAL_HEADER_BYTES + u16(header, 26) + u16(header, 28)
        val dataEnd = checkedAdd(dataStart, entry.compressedSize) ?: throw BackupError.InvalidPackage(TRUNCATED)
        // A record that runs into the central directory is truncated (MiniZip bounds it by the data).
        if (dataEnd > centralDirectoryStart || dataEnd > source.size) throw BackupError.InvalidPackage(TRUNCATED)
        val raw = SourceRangeStream(source, dataStart, dataEnd)
        return VerifiedEntryStream(
            if (entry.method == METHOD_STORED) raw else InflatingStream(raw),
            entry.uncompressedSize,
            entry.crc
        )
    }

    companion object {
        const val MALFORMED = "The archive's central directory is missing or malformed."
        const val TRUNCATED = "An archive record is truncated or points outside the file."
        const val ARCHIVE_TOO_LARGE = "The archive's total uncompressed size exceeds the allowed limit."
        const val UNSUPPORTED = "The archive contains an unsupported or encrypted entry."
        const val SUSPICIOUS_RATIO = "An entry's compression ratio is implausibly high."
        const val DATA_MISMATCH = "An entry's data does not match its record."
        const val DECOMPRESSION_FAILED = "An entry couldn't be decompressed."

        private const val LOCAL_SIGNATURE = 0x04034b50L
        private const val CENTRAL_SIGNATURE = 0x02014b50L
        private const val EOCD_SIGNATURE = 0x06054b50L
        private const val ZIP64_LOCATOR_SIGNATURE = 0x07064b50L
        private const val ZIP64_EOCD_SIGNATURE = 0x06064b50L
        private const val LOCAL_HEADER_BYTES = 30
        private const val CENTRAL_HEADER_BYTES = 46
        private const val METHOD_STORED = 0
        private const val METHOD_DEFLATED = 8

        fun open(file: File, limits: ZipArchiveLimits = ZipArchiveLimits.BACKUP): BackupZipArchive {
            val source = FileZipSource(file)
            return try {
                open(source, limits)
            } catch (error: Throwable) {
                runCatching { source.close() }
                throw error
            }
        }

        fun open(bytes: ByteArray, limits: ZipArchiveLimits = ZipArchiveLimits.BACKUP): BackupZipArchive =
            open(ByteArrayZipSource(bytes), limits)

        /** Parses and validates the whole central directory. The archive owns [source] once this returns. */
        fun open(source: ZipByteSource, limits: ZipArchiveLimits = ZipArchiveLimits.BACKUP): BackupZipArchive {
            val eocd = findEocd(source) ?: throw BackupError.InvalidPackage(MALFORMED)
            val (count, start) = locate(source, eocd)
            if (count > limits.maxEntryCount) throw BackupError.InvalidPackage(ARCHIVE_TOO_LARGE)
            val entries = ArrayList<BackupZipEntry>(count.toInt())
            val seen = HashSet<String>()
            var total = 0L
            val reader = SourceCursor(source, start)
            repeat(count.toInt()) {
                val entry = readCentralRecord(reader)
                validate(entry, limits)
                total = checkedAdd(total, entry.uncompressedSize)
                    ?.takeIf { it <= limits.maxTotalUncompressedBytes }
                    ?: throw BackupError.ArchiveTooLarge()
                BackupPaths.requireSafeZipEntryName(entry.name)
                if (!seen.add(entry.name)) throw BackupError.DuplicateEntry(entry.name)
                entries += entry
            }
            return BackupZipArchive(source, entries, start)
        }

        /** iOS `validateMethodAndSize`. */
        private fun validate(entry: BackupZipEntry, limits: ZipArchiveLimits) {
            if (entry.method == METHOD_STORED && entry.compressedSize != entry.uncompressedSize) {
                throw BackupError.InvalidPackage(MALFORMED)
            }
            if (entry.method == METHOD_DEFLATED && entry.compressedSize == 0L && entry.uncompressedSize > 0) {
                throw BackupError.InvalidPackage(SUSPICIOUS_RATIO)
            }
            if (entry.uncompressedSize > limits.maxEntryBytes) throw BackupError.EntryTooLarge(entry.name)
            if (entry.compressedSize > 0 &&
                entry.uncompressedSize / entry.compressedSize > limits.maxCompressionRatio
            ) {
                throw BackupError.InvalidPackage(SUSPICIOUS_RATIO)
            }
        }

        private fun readCentralRecord(reader: SourceCursor): BackupZipEntry {
            val header = ByteArray(CENTRAL_HEADER_BYTES)
            if (!reader.readFully(header, 0, 4) || u32(header, 0) != CENTRAL_SIGNATURE) {
                throw BackupError.InvalidPackage(MALFORMED)
            }
            if (!reader.readFully(header, 4, CENTRAL_HEADER_BYTES - 4)) throw BackupError.InvalidPackage(TRUNCATED)
            val flags = u16(header, 8)
            val method = u16(header, 10)
            val crc = u32(header, 16)
            val compressed = u32(header, 20)
            val uncompressed = u32(header, 24)
            val nameLength = u16(header, 28)
            val extraLength = u16(header, 30)
            val commentLength = u16(header, 32)
            val localOffset = u32(header, 42)
            val nameBytes = ByteArray(nameLength)
            val extra = ByteArray(extraLength)
            if (!reader.readFully(nameBytes, 0, nameLength) || !reader.readFully(extra, 0, extraLength) ||
                !reader.skip(commentLength.toLong())
            ) {
                throw BackupError.InvalidPackage(TRUNCATED)
            }
            var compressedSize = compressed
            var uncompressedSize = uncompressed
            var localHeaderOffset = localOffset
            if (compressed == SATURATED || uncompressed == SATURATED || localOffset == SATURATED) {
                val resolved = parseZip64Extra(
                    extra,
                    needsUncompressed = uncompressed == SATURATED,
                    needsCompressed = compressed == SATURATED,
                    needsOffset = localOffset == SATURATED
                )
                uncompressedSize = resolved[0] ?: uncompressedSize
                compressedSize = resolved[1] ?: compressedSize
                localHeaderOffset = resolved[2] ?: localHeaderOffset
            }
            // Bit 0 marks an encrypted entry. Only stored and DEFLATE are read (iOS `unsupportedEntry`).
            if (flags and 0x1 != 0 || (method != METHOD_STORED && method != METHOD_DEFLATED)) {
                throw BackupError.InvalidPackage(UNSUPPORTED)
            }
            val name = decodeName(nameBytes)
            return BackupZipEntry(name, method, crc, compressedSize, uncompressedSize, localHeaderOffset)
        }

        /** Strict UTF-8, as iOS `String(data:encoding:.utf8)`: a name that does not decode is unsafe. */
        private fun decodeName(bytes: ByteArray): String = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: CharacterCodingException) {
            throw BackupError.UnsafePath(String(bytes, Charsets.UTF_8))
        }

        /** Scans back at most 65536 bytes past the record, matching MiniZip.findEOCD. */
        private fun findEocd(source: ZipByteSource): Long? {
            if (source.size < 22) return null
            val tailLength = minOf(source.size, 22L + 65536L).toInt()
            val tailStart = source.size - tailLength
            val tail = ByteArray(tailLength)
            if (source.read(tailStart, tail, 0, tailLength) < tailLength) return null
            var index = tailLength - 22
            while (index >= 0) {
                if (u32(tail, index) == EOCD_SIGNATURE) return tailStart + index
                index -= 1
            }
            return null
        }

        private fun locate(source: ZipByteSource, eocd: Long): Pair<Long, Long> {
            if (eocd >= 20) {
                val locator = ByteArray(20)
                if (source.read(eocd - 20, locator, 0, 20) == 20 && u32(locator, 0) == ZIP64_LOCATOR_SIGNATURE) {
                    val disk = u32(locator, 4)
                    val record = u64(locator, 8) ?: throw BackupError.InvalidPackage(MALFORMED)
                    val totalDisks = u32(locator, 16)
                    val zip64 = ByteArray(56)
                    if (disk != 0L || totalDisks > 1L || source.read(record, zip64, 0, 56) < 56 ||
                        u32(zip64, 0) != ZIP64_EOCD_SIGNATURE
                    ) {
                        throw BackupError.InvalidPackage(MALFORMED)
                    }
                    if (u32(zip64, 16) != 0L || u32(zip64, 20) != 0L) throw BackupError.InvalidPackage(MALFORMED)
                    val count = u64(zip64, 32) ?: throw BackupError.InvalidPackage(MALFORMED)
                    val start = u64(zip64, 48) ?: throw BackupError.InvalidPackage(MALFORMED)
                    if (start > source.size) throw BackupError.InvalidPackage(MALFORMED)
                    return count to start
                }
            }
            val record = ByteArray(22)
            if (source.read(eocd, record, 0, 22) < 22) throw BackupError.InvalidPackage(MALFORMED)
            val count = u16(record, 10)
            val size = u32(record, 12)
            val start = u32(record, 16)
            if (count == 0xFFFF || size == SATURATED || start == SATURATED) throw BackupError.InvalidPackage(MALFORMED)
            if (start > source.size) throw BackupError.InvalidPackage(MALFORMED)
            return count.toLong() to start
        }

        /**
         * Header id 0x0001 carries only the saturated fields, in order: uncompressed size, compressed
         * size, local-header offset. A block that runs past the extra area is truncated. No block, or a
         * block missing a field, is malformed. Returns those three values (null where not needed).
         */
        private fun parseZip64Extra(
            extra: ByteArray,
            needsUncompressed: Boolean,
            needsCompressed: Boolean,
            needsOffset: Boolean
        ): Array<Long?> {
            var cursor = 0
            while (cursor + 4 <= extra.size) {
                val headerId = u16(extra, cursor)
                val blockSize = u16(extra, cursor + 2)
                val fieldsStart = cursor + 4
                val blockEnd = fieldsStart + blockSize
                if (blockEnd > extra.size) throw BackupError.InvalidPackage(TRUNCATED)
                if (headerId == 0x0001) {
                    var field = fieldsStart
                    fun next(): Long {
                        if (field + 8 > blockEnd) throw BackupError.InvalidPackage(MALFORMED)
                        val value = u64(extra, field) ?: throw BackupError.InvalidPackage(MALFORMED)
                        field += 8
                        return value
                    }
                    val uncompressed = if (needsUncompressed) next() else null
                    val compressed = if (needsCompressed) next() else null
                    val offset = if (needsOffset) next() else null
                    return arrayOf(uncompressed, compressed, offset)
                }
                cursor = blockEnd
            }
            throw BackupError.InvalidPackage(MALFORMED)
        }

        private const val SATURATED = 0xFFFFFFFFL

        private fun checkedAdd(a: Long, b: Long): Long? {
            val sum = a + b
            return if (a >= 0 && b >= 0 && sum >= 0) sum else null
        }

        private fun u16(bytes: ByteArray, offset: Int): Int =
            (bytes[offset].toInt() and 0xFF) or ((bytes[offset + 1].toInt() and 0xFF) shl 8)

        private fun u32(bytes: ByteArray, offset: Int): Long =
            (bytes[offset].toLong() and 0xFF) or
                ((bytes[offset + 1].toLong() and 0xFF) shl 8) or
                ((bytes[offset + 2].toLong() and 0xFF) shl 16) or
                ((bytes[offset + 3].toLong() and 0xFF) shl 24)

        /** Unsigned 64-bit that fits a non-negative Long, as MiniZip's `Int(exactly:)` on a 64-bit device. */
        private fun u64(bytes: ByteArray, offset: Int): Long? {
            var value = 0L
            for (index in 0 until 8) value = value or ((bytes[offset + index].toLong() and 0xFF) shl (8 * index))
            return value.takeIf { it >= 0 }
        }
    }

    /** Sequential reads of the central directory through a small buffer. */
    private class SourceCursor(private val source: ZipByteSource, private var position: Long) {
        private val buffer = ByteArray(64 * 1024)
        private var bufferStart = 0L
        private var bufferLength = 0

        fun readFully(into: ByteArray, offset: Int, length: Int): Boolean {
            var done = 0
            while (done < length) {
                if (position < bufferStart || position >= bufferStart + bufferLength) {
                    bufferStart = position
                    bufferLength = source.read(position, buffer, 0, buffer.size)
                    if (bufferLength <= 0) return false
                }
                val available = (bufferStart + bufferLength - position).toInt()
                val count = minOf(available, length - done)
                System.arraycopy(buffer, (position - bufferStart).toInt(), into, offset + done, count)
                position += count
                done += count
            }
            return true
        }

        fun skip(count: Long): Boolean {
            val target = position + count
            if (target > source.size) return false
            position = target
            return true
        }
    }

    private class SourceRangeStream(
        private val source: ZipByteSource,
        private var position: Long,
        private val end: Long
    ) : InputStream() {
        override fun read(): Int {
            val one = ByteArray(1)
            return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (position >= end) return -1
            val count = source.read(position, b, off, minOf(len.toLong(), end - position).toInt())
            if (count <= 0) throw BackupError.InvalidPackage(TRUNCATED)
            position += count
            return count
        }
    }

    /** Raw DEFLATE. Its input is bounded by the record's compressed size; its output by [VerifiedEntryStream]. */
    private class InflatingStream(private val input: InputStream) : InputStream() {
        private val inflater = Inflater(true)
        private val buffer = ByteArray(64 * 1024)
        private var suppliedPad = false

        override fun read(): Int {
            val one = ByteArray(1)
            return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            try {
                while (true) {
                    val count = inflater.inflate(b, off, len)
                    if (count > 0) return count
                    if (inflater.finished()) return -1
                    if (inflater.needsDictionary()) throw BackupError.InvalidPackage(DECOMPRESSION_FAILED)
                    if (inflater.needsInput()) {
                        val read = input.read(buffer, 0, buffer.size)
                        if (read > 0) {
                            inflater.setInput(buffer, 0, read)
                        } else if (!suppliedPad) {
                            // Raw inflate may want one byte past the data to finish (as ZipFile supplies).
                            suppliedPad = true
                            inflater.setInput(ByteArray(1), 0, 1)
                        } else {
                            throw BackupError.InvalidPackage(DECOMPRESSION_FAILED)
                        }
                    }
                }
            } catch (_: DataFormatException) {
                throw BackupError.InvalidPackage(DECOMPRESSION_FAILED)
            }
        }

        override fun close() {
            inflater.end()
            input.close()
        }
    }

    private class VerifiedEntryStream(
        private val input: InputStream,
        private val expectedSize: Long,
        private val expectedCrc: Long
    ) : InputStream() {
        private val crc = CRC32()
        private var total = 0L
        private var verified = false

        override fun read(): Int {
            val one = ByteArray(1)
            return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (verified) return -1
            // Ask for one byte past the declared size at most, enough to see a lie.
            val want = minOf(len.toLong(), expectedSize - total + 1).toInt()
            val count = input.read(b, off, want)
            if (count < 0) {
                if (total != expectedSize || crc.value != expectedCrc) throw BackupError.InvalidPackage(DATA_MISMATCH)
                verified = true
                return -1
            }
            total += count
            if (total > expectedSize) throw BackupError.InvalidPackage(DATA_MISMATCH)
            crc.update(b, off, count)
            return count
        }

        override fun close() = input.close()
    }
}

/**
 * A read-only map whose values are read when asked for, one at a time. [toString] lists keys only, so
 * logging a merge result never reads an archive.
 */
internal class LazyByteMap(private val loaders: Map<String, () -> ByteArray?>) : AbstractMap<String, ByteArray>() {
    override val size: Int get() = loaders.size
    override val keys: Set<String> get() = loaders.keys
    override fun containsKey(key: String): Boolean = key in loaders
    override fun get(key: String): ByteArray? = loaders[key]?.invoke()
    override fun isEmpty(): Boolean = loaders.isEmpty()

    override val entries: Set<Map.Entry<String, ByteArray>>
        get() = object : AbstractSet<Map.Entry<String, ByteArray>>() {
            override val size: Int get() = loaders.size
            override fun iterator(): Iterator<Map.Entry<String, ByteArray>> {
                val keys = loaders.keys.iterator()
                return object : Iterator<Map.Entry<String, ByteArray>> {
                    override fun hasNext() = keys.hasNext()
                    override fun next(): Map.Entry<String, ByteArray> {
                        val key = keys.next()
                        return object : Map.Entry<String, ByteArray> {
                            override val key: String = key
                            override val value: ByteArray
                                get() = get(key) ?: throw IOException("Cannot read $key from the backup")
                        }
                    }
                }
            }
        }

    override fun toString(): String = "LazyByteMap(keys=${loaders.keys})"
}
