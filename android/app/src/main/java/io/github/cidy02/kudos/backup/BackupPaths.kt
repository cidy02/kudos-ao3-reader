package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.works.WorkConversionRecord
import java.security.MessageDigest
import java.text.Normalizer
import java.util.Locale
import java.util.UUID

object BackupPaths {
    const val MANIFEST = "manifest.json"

    /**
     * The previous manifest, kept beside the live one. SAF offers no atomic
     * replace, so this is the recovery half of [MANIFEST]'s write: sync-down
     * falls back to it when the primary is missing, empty or unparseable.
     */
    const val MANIFEST_BACKUP = "manifest.json.bak"

    /**
     * Staging name for a manifest being written. Never authoritative — a temp
     * left behind by an interrupted run is deleted, not folded in as a conflict
     * copy. `createDocument` may append its own extension for the MIME type, so
     * this is only ever matched as a *prefix*.
     */
    const val MANIFEST_TEMP = "manifest.json.tmp"

    const val WORKS_DIRECTORY = "Works"
    const val FONTS_DIRECTORY = "Fonts"

    /**
     * iOS `Originals/`: the file a converted import was made from (`<work>.<ext>`) and the
     * record of its conversion (`<work>.conversion.json`). In a backup archive and in the
     * sync folder alike.
     */
    const val ORIGINALS_DIRECTORY = "Originals"
    const val CONVERSION_RECORD_SUFFIX = ".conversion.json"

    /** iOS `Storage.originalDocumentURL`: the work's UUID in capitals, then the extension. */
    fun iosOriginalFileName(workId: String, extension: String): String =
        "${canonicalUuid(workId, "work.id").uppercase(Locale.ROOT)}.$extension"

    /** iOS `WorkConversionRecord.url`. */
    fun iosConversionRecordFileName(workId: String): String =
        "${canonicalUuid(workId, "work.id").uppercase(Locale.ROOT)}$CONVERSION_RECORD_SUFFIX"

    /**
     * The work an `Originals/` file belongs to (its id, lowercase), and whether the file is the
     * conversion record. Null for a name iOS would not have written; such a file is ignored,
     * as iOS's restore ignores it.
     */
    fun parseOriginalFileName(fileName: String): Pair<String, Boolean>? {
        if (!isSafeFontFileName(fileName) || fileName.length <= 36) return null
        val id = fileName.take(36)
        val suffix = fileName.drop(36)
        val isRecord = suffix == CONVERSION_RECORD_SUFFIX
        if (!isRecord && (!(suffix.startsWith('.') || suffix.startsWith('-')) ||
                suffix.substringAfterLast('.', "").isEmpty())) return null
        // iOS `FolderSyncService.removeOrphanedOriginals` uses UUID(uuidString:).
        // Java also accepts short components ("1-1-1-1-1"); those are not our files.
        return runCatching { UUID.fromString(id).toString() }.getOrNull()
            ?.takeIf { it.equals(id, ignoreCase = true) }?.let { it to isRecord }
    }

    internal fun groupOriginalFiles(names: Set<String>): Map<String, OriginalEntries> =
        names.sorted().mapNotNull { name ->
            parseOriginalFileName(name)?.let { (id, record) -> Triple(id, record, name) }
        }.groupBy { it.first }.mapValues { (_, files) ->
            OriginalEntries(
                documents = files.filterNot { it.second }.map { it.third },
                record = files.firstOrNull { it.second }?.third
            )
        }

    internal data class OriginalEntries(val documents: List<String>, val record: String?) {
        fun documentName(workId: String, conversion: WorkConversionRecord?): String? {
            if (documents.size == 1) return documents.single()
            val extension = conversion?.originalPathExtension ?: return null
            return documents.firstOrNull { it.equals(iosOriginalFileName(workId, extension), ignoreCase = true) }
        }
    }

    fun canonicalUuid(value: String, field: String = "id"): String {
        return try {
            UUID.fromString(value).toString()
        } catch (_: IllegalArgumentException) {
            throw BackupError.InvalidUuid(field, value)
        }
    }

    fun normalizeIdForComparison(value: String): String {
        return try {
            UUID.fromString(value).toString()
        } catch (_: IllegalArgumentException) {
            value.trim().lowercase(Locale.ROOT)
        }
    }

    fun workEntryName(workId: String): String {
        return "$WORKS_DIRECTORY/${canonicalUuid(workId, "work.id")}.epub"
    }

    /**
     * Apple `Storage.defaultEPUBAssetIdentifier` / `UUID.uuidString`: uppercase
     * UUID plus `.epub`. A new restore row on iOS is born with this name, and
     * `apply` will not replace a non-empty local identifier, so a custom
     * archived name does not survive a restore onto an empty library.
     */
    fun iosEpubAssetIdentifier(workId: String): String {
        return "${canonicalUuid(workId, "work.id").uppercase(Locale.ROOT)}.epub"
    }

    /**
     * DATA-16 (iOS T-685): whether a `Works/` file in the sync folder is named as this app names
     * a work's EPUB there: the work's UUID, in capitals (iOS, and Android since it took iOS's
     * name) or in lowercase (older Android builds), then `.epub`. Only such a file is ever pruned.
     * An HTML copy (`<uuid>.html`, iOS's planned v9 format, `docs/html-library/DESIGN.md`), any
     * other format, a provider's `name (1).epub` copy or a stranger's file is not.
     */
    fun isSyncEpubFileName(fileName: String): Boolean {
        if (!fileName.endsWith(".epub")) return false
        val id = fileName.removeSuffix(".epub")
        if (id.length != 36 || (id != id.uppercase(Locale.ROOT) && id != id.lowercase(Locale.ROOT))) return false
        return runCatching { UUID.fromString(id).toString() }.getOrNull()?.equals(id, ignoreCase = true) == true
    }

    /**
     * DATA-16: whether a `Fonts/` file in the sync folder could be one this app or iOS wrote there:
     * a name a backup may carry, ending in `.ttf` or `.otf`, the only fonts either app backs up
     * (iOS `KudosBackupContents.fontRejectionReason`, Android `CustomFontRepository`). Only such
     * a file is ever pruned.
     */
    fun isSyncFontFileName(fileName: String): Boolean {
        if (!isSafeFontFileName(fileName) || fileName.startsWith(".")) return false
        val extension = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        return extension == "ttf" || extension == "otf"
    }

    fun fontEntryName(fileName: String): String {
        requireSafeFontFileName(fileName)
        return "$FONTS_DIRECTORY/$fileName"
    }

    fun requireSafeZipEntryName(path: String) {
        if (!isSafeZipEntryName(path)) {
            throw BackupError.UnsafePath(path)
        }
    }

    fun isSafeZipEntryName(path: String): Boolean {
        val normalized = path.removeSuffix("/")
        if (normalized.isBlank()) return false
        if (normalized.startsWith("/") || normalized.contains("\\") || normalized.contains('\u0000')) {
            return false
        }
        // iOS `validatedRelativePath`: a colon in the first three characters is a drive or scheme
        // prefix (`C:/`, `c:x`), never a Kudos entry.
        val colon = path.indexOf(':')
        if (colon in 0..2) return false

        val segments = normalized.split("/")
        return segments.all { segment ->
            segment.isNotBlank() && segment != "." && segment != ".."
        }
    }

    const val MAX_FONT_FILE_NAME_LENGTH = 128

    fun requireSafeFontFileName(fileName: String) {
        if (!isSafeFontFileName(fileName)) {
            throw BackupError.UnsafePath("$FONTS_DIRECTORY/$fileName")
        }
    }

    fun isSafeFontFileName(fileName: String): Boolean {
        if (fileName.isBlank() || fileName.length > MAX_FONT_FILE_NAME_LENGTH) return false
        if (fileName == "." || fileName == "..") return false
        if (fileName.contains("/") || fileName.contains("\\") || fileName.contains('\u0000')) return false
        return true
    }

    fun sanitizeFontFileName(rawName: String): String {
        val lastComponent = rawName.substringAfterLast('/').substringAfterLast('\\')
        val sanitized = lastComponent
            .map { char ->
                when {
                    char.isLetterOrDigit() -> char
                    char == '.' || char == '_' || char == '-' || char == ' ' -> char
                    else -> '_'
                }
            }
            .joinToString("")
            .trim()
            .take(MAX_FONT_FILE_NAME_LENGTH)
            .trim('.', ' ')

        return if (isSafeFontFileName(sanitized)) sanitized else "font.ttf"
    }

    fun uniqueSuffixedFontFileName(fileName: String, existingNames: Set<String>): String {
        val safeName = sanitizeFontFileName(fileName)
        val foldedExistingNames = existingNames.mapTo(mutableSetOf()) { fontFileNameKey(it) }
        if (fontFileNameKey(safeName) !in foldedExistingNames) return safeName

        var index = 1
        while (true) {
            val candidate = restoredFontFileName(safeName, index)
            if (fontFileNameKey(candidate) !in foldedExistingNames && isSafeFontFileName(candidate)) {
                return candidate
            }
            index += 1
        }
    }

    private fun restoredFontFileName(fileName: String, index: Int): String {
        val dotIndex = fileName.lastIndexOf('.').takeIf { it > 0 }
        val base = dotIndex?.let { fileName.substring(0, it) } ?: fileName
        val extension = dotIndex?.let { fileName.substring(it) }.orEmpty()
        val suffix = "-restored-$index"
        val budget = (MAX_FONT_FILE_NAME_LENGTH - suffix.length).coerceAtLeast(0)
        val extensionToUse = extension.take(budget)
        return "${base.take(budget - extensionToUse.length)}$suffix$extensionToUse"
    }

    /** Includes only copies named by our collision path, including its 128-character cap. */
    fun isRestoredFontFileName(candidate: String, original: String): Boolean {
        val index = Regex("-restored-([1-9][0-9]*)").findAll(candidate).lastOrNull()
            ?.groupValues?.get(1)?.toIntOrNull() ?: return false
        return fontFileNameKey(candidate) == fontFileNameKey(restoredFontFileName(sanitizeFontFileName(original), index))
    }

    // iOS `KudosBackupService.restore` uses Swift String equality, which treats
    // composed/decomposed Unicode as the same name. Fold only keys, never wire names.
    fun fontFileNameKey(fileName: String): String =
        Normalizer.normalize(fileName, Normalizer.Form.NFC).lowercase(Locale.ROOT)

    fun sha256(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { byte -> "%02x".format(byte) }
    }

    /**
     * iOS `Storage.fileDigest`: SHA-256 in 1 MiB chunks so a large book is not
     * one resident array. Lowercase hex. Null when the file cannot be read.
     */
    fun sha256(file: java.io.File): String? {
        if (!file.isFile) return null
        return try {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(1 shl 20)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    if (read > 0) digest.update(buffer, 0, read)
                }
            }
            digest.digest().joinToString("") { byte -> "%02x".format(byte) }
        } catch (_: java.io.IOException) {
            null
        }
    }
}
