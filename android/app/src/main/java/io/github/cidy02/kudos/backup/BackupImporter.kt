package io.github.cidy02.kudos.backup

import android.graphics.Typeface
import io.github.cidy02.kudos.files.CacheStaging
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.util.Locale
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

object BackupImporter {
    fun decodeManifest(bytes: ByteArray): KudosBackupManifest {
        return BackupValidator.decodeManifest(bytes)
    }

    /**
     * A backup whose EPUBs and originals are still in its archive: they are read when asked for, one at a
     * time (iOS `KudosBackupContents.read(from:)`, `BackupLazyReadTests`). Close it once the restore is
     * done with [pack].
     */
    class OpenedBackup internal constructor(
        val pack: KudosBackupPackage,
        private val archive: BackupZipArchive
    ) : Closeable {
        override fun close() = archive.close()
    }

    /** Opens a `.kudosbackup` file in place. Only the manifest and fonts are read now. */
    fun openV2Zip(file: File, cacheDirectory: File? = null): OpenedBackup {
        val archive = BackupZipArchive.open(file)
        return try {
            OpenedBackup(readPackage(archive, cacheDirectory), archive)
        } catch (error: Throwable) {
            runCatching { archive.close() }
            throw error
        }
    }

    /** The same reader over bytes a caller already holds; nothing is staged to disk for it. */
    fun importV2Zip(bytes: ByteArray, cacheDirectory: File? = null): KudosBackupPackage =
        readPackage(BackupZipArchive.open(bytes), cacheDirectory)

    /**
     * The central directory has already refused anything over the `.backup` limits (iOS `MiniZip`). Here
     * each entry is sorted by kind: the manifest and fonts are read and checked now, EPUBs and originals
     * become loaders. An EPUB or original over this device's in-memory budget, or one whose bytes fail
     * their record (iOS checks the CRC and then treats the work as metadata-only), is reported missing
     * rather than failing the whole restore.
     */
    private fun readPackage(archive: BackupZipArchive, cacheDirectory: File?): KudosBackupPackage {
        var manifestBytes: ByteArray? = null
        val epubLoaders = linkedMapOf<String, () -> ByteArray?>()
        val fontFiles = mutableMapOf<String, ByteArray>()
        val originalLoaders = linkedMapOf<String, () -> ByteArray?>()
        val unreadableOriginalIds = mutableSetOf<String>()
        val unreadableDocumentIds = mutableSetOf<String>()
        var totalFontBytes = 0L
        val seenFontFileNames = mutableSetOf<String>()
        val entryBudget = BackupLimits.inMemoryEntryLimit()
        // DATA-16 fix round 1 (review P3-2): a `Works/` name this build does not know, such as
        // iOS v9's `Works/<uuid>.html`. Refused once the manifest is read, so a newer backup says
        // it is a newer version and not that its path is unsafe. Nothing is written either way.
        var unknownWorksEntry: String? = null

        fun lenient(entry: BackupZipEntry): () -> ByteArray? = {
            try {
                archive.readBytes(entry, entryBudget)
            } catch (_: BackupError) {
                null
            } catch (_: IOException) {
                null
            }
        }

        try {
            for (entry in archive.entries) {
                val path = entry.name
                if (entry.isDirectory) continue

                if (path.startsWith("${BackupPaths.ORIGINALS_DIRECTORY}/")) {
                    // The original of a converted import, and the record of its conversion (iOS
                    // `KudosBackupExport`). One that is not named as iOS names them is ignored; one
                    // over this device's budget is left out: neither fails the restore of the rest.
                    val name = path.removePrefix("${BackupPaths.ORIGINALS_DIRECTORY}/")
                    val original = BackupPaths.parseOriginalFileName(name) ?: continue
                    if (entry.uncompressedSize > entryBudget) {
                        unreadableOriginalIds += original.first
                        if (!original.second) unreadableDocumentIds += original.first
                    } else {
                        val load = lenient(entry)
                        originalLoaders[name] = {
                            load() ?: throw IOException("An imported original in this backup could not be read")
                        }
                    }
                    continue
                }

                when {
                    path == BackupPaths.MANIFEST -> {
                        if (entry.uncompressedSize > BackupLimits.manifestReadLimit()) {
                            throw BackupError.EntryTooLarge(path)
                        }
                        manifestBytes = archive.readBytes(entry, BackupLimits.MAX_MANIFEST_BYTES)
                    }
                    path.startsWith("${BackupPaths.FONTS_DIRECTORY}/") -> {
                        val fileName = validateFontEntry(path)
                        if (!seenFontFileNames.add(BackupPaths.fontFileNameKey(fileName))) {
                            throw BackupError.DuplicateEntry(path)
                        }
                        val payload = archive.readBytes(entry, BackupLimits.MAX_FONT_ENTRY_BYTES)
                        totalFontBytes += payload.size.toLong()
                        if (totalFontBytes > BackupLimits.MAX_TOTAL_FONT_BYTES) {
                            throw BackupError.InvalidPackage("Total font size exceeds limit")
                        }
                        fontFiles[fileName] = payload
                    }
                    path.startsWith("${BackupPaths.WORKS_DIRECTORY}/") -> {
                        val workId = try {
                            validateWorkEntry(path)
                        } catch (_: BackupError.UnsafePath) {
                            if (unknownWorksEntry == null) unknownWorksEntry = path
                            continue
                        }
                        if (entry.uncompressedSize <= entryBudget) epubLoaders[workId] = lenient(entry)
                    }
                    else -> Unit
                }
            }
        } catch (error: IOException) {
            throw BackupError.InvalidPackage("The backup ZIP could not be read: ${error.message}")
        }

        val rawManifestBytes = manifestBytes
            ?: throw unknownWorksEntry?.let { BackupError.UnsafePath(it) } ?: BackupError.MissingManifest
        unknownWorksEntry?.let { path ->
            // iOS refuses a newer backup with `KudosBackupError.unsupportedVersion` ("This backup
            // uses unsupported format version 9."); Android's message for that is the same.
            val declared = (parseJsonObjectOrNull(rawManifestBytes)?.get("version") as? JsonPrimitive)?.intOrNull
            if (declared != null && declared > BackupVersion.CURRENT) throw BackupError.UnsupportedVersion(declared)
            throw BackupError.UnsafePath(path)
        }
        val (manifest, rawManifestJson) = BackupValidator.decodeManifestWithRaw(rawManifestBytes)
        // Apple writes ZIP for modern manifests (v2–v8). Accept any supported
        // version so a Flip7 can restore a phone's v8 .kudosbackup.
        if (!BackupVersion.isZipCompatible(manifest.version)) {
            throw BackupError.UnsupportedVersion(manifest.version)
        }
        BackupFontValidator.validate(fontFiles, cacheDirectory)

        return KudosBackupPackage(
            manifest = manifest,
            epubFilesByWorkId = LazyByteMap(epubLoaders),
            fontFilesByFileName = fontFiles,
            originalFilesByName = LazyByteMap(originalLoaders.filterKeys {
                BackupPaths.parseOriginalFileName(it)?.first !in unreadableDocumentIds
            }),
            rawManifestJson = rawManifestJson,
            unreadableOriginalIds = unreadableOriginalIds.intersect(
                manifest.works.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
            )
        )
    }

    fun importV1Directory(root: Path, cacheDirectory: File? = null): KudosBackupPackage {
        val normalizedRoot = root.toAbsolutePath().normalize()
        if (!Files.isDirectory(normalizedRoot)) {
            throw BackupError.InvalidPackage("Apple v1 backups must be directory-backed packages.")
        }

        val manifestPath = resolveInsideRoot(normalizedRoot, BackupPaths.MANIFEST)
        if (!Files.isRegularFile(manifestPath)) throw BackupError.MissingManifest

        val rawManifestBytes = Files.readAllBytes(manifestPath)
        val (manifest, rawManifestJson) = BackupValidator.decodeManifestWithRaw(rawManifestBytes)
        // Directory packages are the legacy Apple shape (typically v1). Still
        // accept any supported version if someone hands us a directory tree.
        if (!BackupVersion.isSupported(manifest.version)) {
            throw BackupError.UnsupportedVersion(manifest.version)
        }

        val worksDirectory = resolveInsideRoot(normalizedRoot, BackupPaths.WORKS_DIRECTORY)
        val epubFiles = mutableMapOf<String, ByteArray>()
        manifest.works.forEach { work ->
            val fileName = "${BackupPaths.canonicalUuid(work.id, "work.id")}.epub"
            val file = findCaseInsensitiveChild(worksDirectory, fileName) ?: return@forEach
            epubFiles[work.id] = readLimitedFile(file, "${BackupPaths.WORKS_DIRECTORY}/$fileName")
        }

        val fontsDirectory = resolveInsideRoot(normalizedRoot, BackupPaths.FONTS_DIRECTORY)
        val fontFiles = mutableMapOf<String, ByteArray>()
        var totalFontBytes = 0L
        manifest.fonts.forEach { font ->
            BackupPaths.requireSafeFontFileName(font.fileName)
            if (!io.github.cidy02.kudos.files.CustomFontRepository.isSupportedFontFileName(font.fileName)) {
                throw BackupError.InvalidPackage("Unsupported font extension")
            }
            val file = findCaseInsensitiveChild(fontsDirectory, font.fileName) ?: return@forEach
            val backupPath = "${BackupPaths.FONTS_DIRECTORY}/${font.fileName}"
            val payload = readLimitedFile(
                file,
                backupPath,
                BackupLimits.MAX_FONT_ENTRY_BYTES
            )
            totalFontBytes += payload.size.toLong()
            if (totalFontBytes > BackupLimits.MAX_TOTAL_FONT_BYTES) {
                throw BackupError.InvalidPackage("Total font size exceeds limit")
            }
            fontFiles[font.fileName] = payload
        }
        BackupFontValidator.validate(fontFiles, cacheDirectory)

        return KudosBackupPackage(
            manifest = manifest,
            epubFilesByWorkId = epubFiles,
            fontFilesByFileName = fontFiles,
            rawManifestJson = rawManifestJson
        )
    }

    private fun validateWorkEntry(path: String): String {
        val parts = path.split("/")
        if (parts.size != 2 || parts[0] != BackupPaths.WORKS_DIRECTORY || !parts[1].endsWith(".epub")) {
            throw BackupError.UnsafePath(path)
        }
        val id = parts[1].removeSuffix(".epub")
        return BackupPaths.canonicalUuid(id, "work file name")
    }

    private fun validateFontEntry(path: String): String {
        val parts = path.split("/")
        if (parts.size != 2 || parts[0] != BackupPaths.FONTS_DIRECTORY) {
            throw BackupError.UnsafePath(path)
        }
        BackupPaths.requireSafeFontFileName(parts[1])
        if (!io.github.cidy02.kudos.files.CustomFontRepository.isSupportedFontFileName(parts[1])) {
            throw BackupError.InvalidPackage("Unsupported font extension")
        }
        return parts[1]
    }

    private fun resolveInsideRoot(root: Path, relativePath: String): Path {
        BackupPaths.requireSafeZipEntryName(relativePath)
        val resolved = root.resolve(relativePath).normalize()
        if (!resolved.startsWith(root)) throw BackupError.UnsafePath(relativePath)
        return resolved
    }

    private fun findCaseInsensitiveChild(directory: Path, fileName: String): Path? {
        if (!Files.isDirectory(directory)) return null
        Files.newDirectoryStream(directory).use { stream ->
            return stream.firstOrNull { child ->
                Files.isRegularFile(child) &&
                    child.fileName.toString().lowercase(Locale.ROOT) == fileName.lowercase(Locale.ROOT)
            }
        }
    }

    private fun readLimitedFile(
        path: Path,
        backupPath: String,
        maxBytes: Long = BackupLimits.MAX_ENTRY_BYTES
    ): ByteArray {
        if (!Files.isRegularFile(path)) throw BackupError.UnsafePath(backupPath)
        val size = Files.size(path)
        if (size > maxBytes) throw BackupError.EntryTooLarge(backupPath)
        return Files.readAllBytes(path)
    }

}

internal object BackupFontValidator {
    fun validate(
        fontFiles: Map<String, ByteArray>,
        cacheDirectory: File? = null,
        temporaryFileFactory: ((String, String) -> Path)? = null
    ) {
        val factory = temporaryFileFactory ?: { prefix, suffix ->
            val directory = cacheDirectory
            if (directory != null) CacheStaging.path(directory.toPath(), prefix, suffix)
            else Files.createTempFile(prefix, suffix)
        }
        var totalBytes = 0L
        fontFiles.forEach { (fileName, bytes) ->
            BackupPaths.requireSafeFontFileName(fileName)
            if (!io.github.cidy02.kudos.files.CustomFontRepository.isSupportedFontFileName(fileName)) {
                throw BackupError.InvalidPackage("Unsupported font extension")
            }
            if (bytes.size.toLong() > BackupLimits.MAX_FONT_ENTRY_BYTES) {
                throw BackupError.EntryTooLarge("${BackupPaths.FONTS_DIRECTORY}/$fileName")
            }
            totalBytes += bytes.size.toLong()
            if (totalBytes > BackupLimits.MAX_TOTAL_FONT_BYTES) {
                throw BackupError.InvalidPackage("Total font size exceeds limit")
            }
            if (!isLoadableFont(fileName, bytes, factory)) {
                throw BackupError.InvalidPackage("Invalid font file")
            }
        }
    }

    private fun isLoadableFont(
        fileName: String,
        bytes: ByteArray,
        temporaryFileFactory: (String, String) -> Path
    ): Boolean {
        if (bytes.size < 4) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        val b2 = bytes[2].toInt() and 0xFF
        val b3 = bytes[3].toInt() and 0xFF

        val hasSupportedSfntSignature =
            (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) ||
                (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) ||
                (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F)
        if (!hasSupportedSfntSignature) return false
        if (!hasValidSfntStructure(bytes)) return false

        val extension = fileName.substringAfterLast('.').lowercase(Locale.ROOT)
        val temporary = try {
            temporaryFileFactory("kudos-font-", ".$extension")
        } catch (error: Exception) {
            throw BackupError.FontValidationUnavailable(error)
        }
        return try {
            try {
                Files.write(temporary, bytes)
            } catch (error: Exception) {
                throw BackupError.FontValidationUnavailable(error)
            }
            try {
                Typeface.Builder(temporary.toFile()).build() != null
            } catch (_: IllegalArgumentException) {
                false
            } catch (error: Exception) {
                throw BackupError.FontValidationUnavailable(error)
            }
        } finally {
            runCatching { Files.deleteIfExists(temporary) }
        }
    }

    private fun hasValidSfntStructure(bytes: ByteArray): Boolean {
        if (bytes.size < 12) return false
        val tableCount = unsignedShort(bytes, 4)
        if (tableCount == 0) return false
        val directoryEnd = 12L + tableCount * 16L
        if (directoryEnd > bytes.size) return false

        val tables = mutableMapOf<String, Pair<Int, Int>>()
        repeat(tableCount) { index ->
            val entry = 12 + index * 16
            val tag = String(bytes, entry, 4, Charsets.US_ASCII)
            val offset = unsignedInt(bytes, entry + 8)
            val length = unsignedInt(bytes, entry + 12)
            if (length == 0L) {
                if (offset > bytes.size.toLong()) return false
            } else if (offset < directoryEnd || offset + length > bytes.size.toLong()) {
                return false
            }
            if (tables.put(tag, offset.toInt() to length.toInt()) != null) return false
        }

        val required = setOf("cmap", "head", "hhea", "hmtx", "maxp", "name")
        if (!required.all { tables[it]?.second?.let { length -> length > 0 } == true }) return false
        val hasTrueTypeOutlines = tables["glyf"]?.second?.let { it > 0 } == true &&
            tables["loca"]?.second?.let { it > 0 } == true
        val hasCffOutlines = tables["CFF "]?.second?.let { it > 0 } == true ||
            tables["CFF2"]?.second?.let { it > 0 } == true
        if (!hasTrueTypeOutlines && !hasCffOutlines) return false

        val (headOffset, headLength) = tables.getValue("head")
        if (headLength < 16 || unsignedInt(bytes, headOffset + 12) != 0x5F0F3CF5L) return false
        val (cmapOffset, cmapLength) = tables.getValue("cmap")
        if (cmapLength < 4 || unsignedShort(bytes, cmapOffset) != 0) return false
        return true
    }

    private fun unsignedShort(bytes: ByteArray, offset: Int): Int {
        return ((bytes[offset].toInt() and 0xFF) shl 8) or
            (bytes[offset + 1].toInt() and 0xFF)
    }

    private fun unsignedInt(bytes: ByteArray, offset: Int): Long {
        return ((bytes[offset].toLong() and 0xFF) shl 24) or
            ((bytes[offset + 1].toLong() and 0xFF) shl 16) or
            ((bytes[offset + 2].toLong() and 0xFF) shl 8) or
            (bytes[offset + 3].toLong() and 0xFF)
    }
}
