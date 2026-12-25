package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.backup.BackupLimits
import io.github.cidy02.kudos.backup.BackupPaths
import io.github.cidy02.kudos.files.ImportedFileFormat
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.time.Instant
import java.util.zip.ZipFile
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/**
 * The converters need heap bytes; refuse oversized input before allocating them. A backup is not
 * converted: it is copied to the cache and read in place, so it is bound by the backup format instead.
 */
internal object PickedDocumentReader {
    const val MAX_BYTES = 32L * 1024 * 1024
    const val PREFIX_BYTES = 4096
    private const val TooLarge = "This file is too large to import on this device (limit: 32 MB)."

    data class Inspection(val format: ImportedFileFormat, val isBackup: Boolean, val generatedAt: Instant?)

    fun inspect(input: InputStream, size: Long?, name: String?, cacheDirectory: File): Inspection {
        // Only a file named as a backup or a ZIP may pass 32 MB; anything else is refused unread.
        if (!mayBeBackup(name)) checkSize(size)
        val prefix = readPrefix(input)
        refuseUnless(prefix.isNotEmpty()) { "The selected file was empty." }
        val format = ImportedFileFormat.sniffPrefix(prefix, name)
        // A ZIP may be a backup, which is read in place and may be as large as the backup format
        // allows (DATA-8); only a document to convert is held in memory and bound to MAX_BYTES.
        if (format != ImportedFileFormat.ZIP) checkSize(size)
        refuseUnless(format.isConvertible) { WorkImporter.unsupportedMessage(format, name) }
        if (format != ImportedFileFormat.ZIP) {
            // A provider may omit or lie about size. Count the rest without retaining it.
            copyBounded(input, null, prefix.size.toLong())
            return Inspection(format, false, null)
        }

        // ZIP's central directory allows inspection without inflating unrelated entries.
        val temporary = File.createTempFile("picked-document-", ".zip", cacheDirectory)
        try {
            var copied = 0L
            temporary.outputStream().use { out ->
                out.write(prefix)
                copied = copyBounded(input, out, prefix.size.toLong(), if (mayBeBackup(name)) MAX_BACKUP_BYTES else MAX_BYTES)
            }
            return ZipFile(temporary).use { zip ->
                val manifest = zip.getEntry(BackupPaths.MANIFEST)
                val manifestLimit = BackupLimits.manifestReadLimit()
                val backup = manifest?.let { entry ->
                    refuseUnless(entry.size <= manifestLimit) { "The backup manifest is too large." }
                    zip.getInputStream(entry).use { stream ->
                        isBackupManifest(readLimited(stream, manifestLimit))
                    }
                } == true
                if (backup) return@use Inspection(ImportedFileFormat.ZIP, true, null)
                refuseUnless(copied <= MAX_BYTES) { TooLarge }
                val actual = ImportedFileFormat.sniffZip(zip, name)
                refuseUnless(actual.isConvertible) { WorkImporter.unsupportedMessage(actual, name) }
                Inspection(actual, false, if (actual == ImportedFileFormat.EPUB) DownloadDateDetector.epubGeneratedAt(zip) else null)
            }
        } finally {
            temporary.delete()
        }
    }

    /** Recheck size on confirmation; never trust stale provider metadata. */
    fun readBytes(input: InputStream, size: Long?): ByteArray {
        checkSize(size)
        return readLimited(input, MAX_BYTES)
    }

    fun isBackupManifest(bytes: ByteArray): Boolean = runCatching {
        val json = Json.parseToJsonElement(bytes.decodeToString()) as? JsonObject
        json != null && (json["version"] as? JsonPrimitive)?.intOrNull != null && json["works"] is JsonArray
    }.getOrDefault(false)

    private fun mayBeBackup(name: String?): Boolean {
        val lower = name?.lowercase() ?: return false
        return lower.endsWith(".kudosbackup") || lower.endsWith(".zip")
    }

    private fun checkSize(size: Long?) {
        refuseUnless(size == null || size <= MAX_BYTES) { TooLarge }
    }

    private fun readPrefix(input: InputStream): ByteArray {
        val buffer = ByteArray(PREFIX_BYTES)
        var count = 0
        while (count < buffer.size) {
            val read = input.read(buffer, count, buffer.size - count)
            if (read < 0) break
            count += read
        }
        return buffer.copyOf(count)
    }

    private fun readLimited(input: InputStream, limit: Long): ByteArray {
        val output = ByteArrayOutputStream()
        copyBounded(input, output, 0, limit)
        return output.toByteArray()
    }

    private fun copyBounded(input: InputStream, output: OutputStream?, alreadyRead: Long, limit: Long = MAX_BYTES): Long {
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        var total = alreadyRead
        while (true) {
            // At the limit read only one byte, sufficient to reject a lying/unknown length.
            val count = input.read(buffer, 0, minOf(buffer.size.toLong(), limit - total + 1).toInt())
            if (count < 0) return total
            total += count
            refuseUnless(total <= limit) {
                if (limit == MAX_BYTES || limit == MAX_BACKUP_BYTES) TooLarge else "An archive metadata entry is too large."
            }
            output?.write(buffer, 0, count)
        }
    }

    /** A ZIP that turns out to be a backup is bounded by the backup format instead (DATA-8). */
    private val MAX_BACKUP_BYTES: Long = io.github.cidy02.kudos.backup.BackupStagingFiles.MAX_ARCHIVE_FILE_BYTES
}
