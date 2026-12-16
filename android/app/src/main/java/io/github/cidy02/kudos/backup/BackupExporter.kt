package io.github.cidy02.kudos.backup

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.Path
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

/**
 * One asset streamed into an archive (iOS `KudosBackupExportPlan.Asset`): its size from a stat, its
 * bytes only while it is written. [open] returning null means the file went away: the entry is
 * skipped and reported, and the manifest keeps the record (iOS `writeArchive`).
 */
class BackupExportAsset(
    val size: Long,
    private val probe: () -> Boolean = { true },
    private val opener: () -> InputStream?
) {
    fun open(): InputStream? = opener()

    /** iOS `readableArchiveAssetSize`, re-probed before an entry that depends on this one. */
    fun isAvailable(): Boolean = probe()

    companion object {
        fun of(bytes: ByteArray) = BackupExportAsset(bytes.size.toLong()) { ByteArrayInputStream(bytes) }

        /** A regular, non-empty file; null when there is none to back up. */
        fun of(path: Path): BackupExportAsset? {
            val size = try {
                if (!Files.isRegularFile(path)) return null
                Files.size(path)
            } catch (_: IOException) {
                return null
            }
            if (size <= 0L) return null
            return BackupExportAsset(size, probe = { Files.isRegularFile(path) }) {
                try {
                    if (Files.isRegularFile(path)) Files.newInputStream(path) else null
                } catch (_: IOException) {
                    null
                }
            }
        }
    }
}

object BackupExporter {
    /**
     * In-memory export of a package whose bytes are already held. The streamed [writeV2] does the work.
     * Refuses what [BackupImporter] would refuse (iOS `exportRefusesArchivesTheReaderWouldReject`, A52).
     * [maxArchiveBytes] bounds the archive's total uncompressed size (iOS `maxTotalUncompressedSize`).
     */
    fun exportV2(
        kudosBackup: KudosBackupPackage,
        maxArchiveBytes: Long = BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES,
        baseManifestJson: JsonObject? = null
    ): ByteArray {
        val output = ByteArrayOutputStream()
        writeV2(
            manifest = kudosBackup.manifest,
            epubs = kudosBackup.epubFilesByWorkId.mapValues { (_, bytes) -> BackupExportAsset.of(bytes) },
            fonts = kudosBackup.fontFilesByFileName,
            originals = kudosBackup.originalFilesByName.mapValues { (_, bytes) -> BackupExportAsset.of(bytes) },
            output = output,
            maxTotalBytes = maxArchiveBytes,
            baseManifestJson = baseManifestJson
        )
        return output.toByteArray()
    }

    /**
     * iOS `KudosBackupService.writeArchive`: a stat-only preflight against the reader's `.backup` limits,
     * then every entry streamed into [output], so memory does not grow with the library. Entry order is
     * unchanged: manifest, works by id, fonts by file name, originals by name. Returns the entries that
     * were skipped because their file went away after it was planned. A file that changes size while it
     * is written fails the export (the caller removes the partial file), as on iOS.
     */
    fun writeV2(
        manifest: KudosBackupManifest,
        epubs: Map<String, BackupExportAsset>,
        fonts: Map<String, ByteArray>,
        originals: Map<String, BackupExportAsset>,
        output: OutputStream,
        maxTotalBytes: Long = BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES,
        baseManifestJson: JsonObject? = null
    ): List<String> {
        val validated = BackupValidator.validateManifest(
            manifest.copy(
                // Write current Apple-compatible version so cross-device restore
                // does not bounce on "unsupported version" either direction.
                version = BackupVersion.CURRENT,
                exportedBy = manifest.exportedBy ?: BackupExportedBy(
                    platform = "android",
                    appVersion = "0.1.0",
                    schemaVersion = BackupVersion.CURRENT
                )
            )
        )
        val manifestBytes = if (baseManifestJson != null) {
            val outgoingJson = BackupJson.encodeToJsonElement(
                KudosBackupManifest.serializer(),
                validated
            ).jsonObject
            BackupJson.encodeToString(
                JsonObject.serializer(),
                carryUnknownRecordKeys(outgoingJson, baseManifestJson)
            ).toByteArray(Charsets.UTF_8)
        } else {
            BackupJson.encodeToString(validated).toByteArray(Charsets.UTF_8)
        }

        // Plan, as iOS `makeExportPlan` and the preflight of `writeArchive`.
        val planned = mutableListOf<Pair<String, BackupExportAsset>>()
        validated.works
            .sortedBy { it.id }
            .forEach { work ->
                val id = BackupPaths.canonicalUuid(work.id, "work.id")
                val asset = epubs[id] ?: return@forEach
                planned += BackupPaths.workEntryName(id) to asset
            }
        var totalFontBytes = 0L
        validated.fonts
            .sortedBy { it.fileName }
            .forEach { font ->
                val bytes = fonts[font.fileName] ?: return@forEach
                val path = BackupPaths.fontEntryName(font.fileName)
                if (bytes.size.toLong() > BackupLimits.MAX_FONT_ENTRY_BYTES) throw BackupError.EntryTooLarge(path)
                totalFontBytes += bytes.size
                if (totalFontBytes > BackupLimits.MAX_TOTAL_FONT_BYTES) {
                    throw BackupError.InvalidPackage("Total font size exceeds limit")
                }
                planned += path to BackupExportAsset.of(bytes)
            }
        originals.toSortedMap().forEach { (name, asset) ->
            planned += "${BackupPaths.ORIGINALS_DIRECTORY}/$name" to asset
        }

        if (planned.size + 1 > BackupLimits.MAX_ENTRY_COUNT) throw BackupError.ArchiveTooLarge()
        if (manifestBytes.size.toLong() > BackupLimits.MAX_MANIFEST_BYTES) {
            throw BackupError.EntryTooLarge(BackupPaths.MANIFEST)
        }
        var total = manifestBytes.size.toLong()
        val seenEntries = mutableSetOf<String>()
        planned.forEach { (path, asset) ->
            BackupPaths.requireSafeZipEntryName(path)
            if (!seenEntries.add(path)) throw BackupError.DuplicateEntry(path)
            if (asset.size > BackupLimits.MAX_ENTRY_BYTES) throw BackupError.EntryTooLarge(path)
            total += asset.size
            if (total > maxTotalBytes) throw BackupError.ArchiveTooLarge()
        }
        if (total > maxTotalBytes) throw BackupError.ArchiveTooLarge()

        val skipped = mutableListOf<String>()
        val skippedOriginalIds = mutableSetOf<String>()
        // A record may sort before its document (`.conversion.json` before `.pdf`), so ask the
        // document whether it is still there rather than wait to see it skipped.
        val documentByOriginalId = originals.mapNotNull { (name, asset) ->
            BackupPaths.parseOriginalFileName(name)?.takeIf { !it.second }?.let { it.first to asset }
        }.toMap()
        val zip = ZipOutputStream(NonClosingOutputStream(output))
        try {
            zip.writeEntry(BackupPaths.MANIFEST, ByteArrayInputStream(manifestBytes), manifestBytes.size.toLong())
            planned.forEach { (path, asset) ->
                // iOS skips a conversion record whose original was skipped.
                val original = if (path.startsWith("${BackupPaths.ORIGINALS_DIRECTORY}/")) {
                    BackupPaths.parseOriginalFileName(path.removePrefix("${BackupPaths.ORIGINALS_DIRECTORY}/"))
                } else null
                if (original != null && original.second && (original.first in skippedOriginalIds ||
                        documentByOriginalId[original.first]?.isAvailable() == false)
                ) {
                    skipped += path
                    return@forEach
                }
                val input = asset.open()
                if (input == null) {
                    skipped += path
                    if (original != null && !original.second) skippedOriginalIds += original.first
                    return@forEach
                }
                input.use { zip.writeEntry(path, it, asset.size) }
            }
        } catch (error: Throwable) {
            // Frees the deflater; the caller deletes what was written.
            runCatching { zip.close() }
            throw error
        }
        // Writes the central directory; the caller's stream stays open for the caller to close.
        zip.close()
        return skipped
    }

    private fun ZipOutputStream.writeEntry(path: String, input: InputStream, expectedSize: Long) {
        val entry = ZipEntry(path).apply { time = 0L }
        putNextEntry(entry)
        val buffer = ByteArray(64 * 1024)
        var written = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            written += count
            if (written > expectedSize) break
            write(buffer, 0, count)
        }
        if (written != expectedSize) throw IOException("$path changed while it was being backed up.")
        closeEntry()
    }

    /** Lets [ZipOutputStream.close] release its deflater without closing the caller's stream. */
    private class NonClosingOutputStream(private val output: OutputStream) : OutputStream() {
        override fun write(b: Int) = output.write(b)
        override fun write(b: ByteArray, off: Int, len: Int) = output.write(b, off, len)
        override fun flush() = output.flush()
        override fun close() = output.flush()
    }
}
