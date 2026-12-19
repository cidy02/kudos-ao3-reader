package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.network.ao3.writing.recovery.writingRecoveryIO
import java.time.Instant
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.nullable
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * DATA-6, iOS `KudosBackupRecoveryCopy` (`Services/BackupAppState.swift`): unpublished writing the
 * editor saved for crash recovery, carried in `manifest.writingRecovery` by a backup and through
 * the sync folder (T-541: backups and the sync folder are a complete snapshot, "writing drafts
 * too").
 *
 * Each copy keeps the file name `WritingTextRecovery` gave it: a digest of account, target and
 * field, then the editing session. Names carry no account name, and a name that is not that shape
 * is refused, so an archive cannot write outside the recovery folder.
 *
 * In the manifest the entry's `savedAt` is an ISO-8601 date, as every manifest date is; on disk it
 * stays Foundation's number of seconds since 2001 ([WritingTextRecovery.Entry.savedAt]).
 */
data class BackupRecoveryCopy(
    val fileName: String,
    val entry: WritingTextRecovery.Entry
)

internal object BackupRecoveryCopies {
    /**
     * iOS `capture(directory:)`: every readable copy whose name is the recovery shape, sorted by
     * name. A copy that does not decode is left out on its own.
     */
    suspend fun capture(store: WritingTextRecovery): List<BackupRecoveryCopy> = withContext(writingRecoveryIO) {
        store.allCopyURLs()
            .filter { isValidName(it.fileName.toString()) }
            .mapNotNull { path ->
                runCatching { store.load(path) }.getOrNull()
                    ?.takeIf { it.savedAt.isFinite() }
                    ?.let { BackupRecoveryCopy(path.fileName.toString(), it) }
            }
            .sortedBy { it.fileName }
    }

    /**
     * iOS `apply(_:directory:)`: adds every copy this device does not have and replaces one only
     * with a newer save of the same session. Nothing is ever removed: losing typed text is the
     * worse outcome, and the editor's own pruning keeps the folder small. Runs on the editor's
     * serial recovery executor, so it never interleaves with a checkpoint write. A copy that
     * cannot be written is skipped; the rest still land.
     */
    suspend fun apply(
        copies: List<BackupRecoveryCopy>,
        store: WritingTextRecovery,
        now: Instant = Instant.now()
    ): Int = withContext(writingRecoveryIO) {
        var written = 0
        for (copy in copies) {
            if (!isValidName(copy.fileName)) continue
            val incoming = clampedSavedAt(copy.entry.savedAt, now) ?: continue
            val path = store.directory.resolve(copy.fileName)
            // iOS `(try? store.load(from:)) ?? nil`: an unreadable local copy counts as none.
            val local = runCatching { store.load(path) }.getOrNull()
            if (local != null && local.savedAt.isFinite() &&
                WritingTextRecovery.savedAtInstant(local.savedAt) >= incoming
            ) continue
            try {
                store.writeRestoredCopy(copy.fileName, copy.entry.copy(savedAt = WritingTextRecovery.savedAtValue(incoming)))
                written++
            } catch (_: Exception) {
                // Plain JVM tests have no android.util.Log.
                runCatching {
                    android.util.Log.i("BackupRecoveryCopies", "A writing recovery copy from the backup could not be written.")
                }
            }
        }
        written
    }

    /** iOS `KudosBackupContents.clampedArchiveDate`: at most a day ahead of now. */
    private fun clampedSavedAt(savedAt: Double, now: Instant): Instant? {
        if (!savedAt.isFinite()) return null
        val date = WritingTextRecovery.savedAtInstant(savedAt)
        val limit = now.plus(BackupMergeService.FUTURE_CLOCK_SKEW)
        return if (date.isAfter(limit)) limit else date
    }

    /**
     * iOS `isValidName`: `<64 hex>.json` or `<64 hex>.<session>.json`, the digest in lower case,
     * the session 1 to 80 ASCII letters, digits, `-` or `_`.
     */
    fun isValidName(name: String): Boolean {
        val parts = name.split('.')
        if (parts.last() != "json" || (parts.size != 2 && parts.size != 3)) return false
        val digest = parts[0]
        if (digest.length != 64 || !digest.all { it in '0'..'9' || it in 'a'..'f' }) return false
        if (parts.size == 2) return true
        val session = parts[1]
        return session.length in 1..80 &&
            session.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }
    }

    /**
     * One copy as iOS's manifest encoder writes it (sorted keys, the date as ISO-8601 with
     * milliseconds, a nil `accountDigest` left out).
     */
    fun toJson(copy: BackupRecoveryCopy): JsonObject = buildJsonObject {
        put("entry", buildJsonObject {
            copy.entry.accountDigest?.let { put("accountDigest", it) }
            put("originalDigest", copy.entry.originalDigest)
            put("savedAt", BackupValidator.formatInstant(WritingTextRecovery.savedAtInstant(copy.entry.savedAt)))
            put("text", copy.entry.text)
        })
        put("fileName", copy.fileName)
    }

    /**
     * One copy as iOS decodes it: `fileName` and the entry's `text`, `originalDigest` and
     * `savedAt` required and of their types, `accountDigest` optional (null reads as absent).
     * Anything else is null, and only that entry is lost (iOS `LossyArray`). The date is clamped
     * to a day ahead, as iOS's manifest decoder clamps every date.
     */
    fun fromJson(element: JsonElement, now: Instant = Instant.now()): BackupRecoveryCopy? {
        val record = element as? JsonObject ?: return null
        val fileName = record.string("fileName") ?: return null
        val entry = record["entry"] as? JsonObject ?: return null
        val text = entry.string("text") ?: return null
        val originalDigest = entry.string("originalDigest") ?: return null
        val savedAtText = entry.string("savedAt") ?: return null
        val savedAt = BackupValidator.parseClampedOptionalInstant(savedAtText, now) ?: return null
        val accountDigest = when (val value = entry["accountDigest"]) {
            null, JsonNull -> null
            else -> (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        }
        return BackupRecoveryCopy(
            fileName,
            WritingTextRecovery.Entry(text, originalDigest, WritingTextRecovery.savedAtValue(savedAt), accountDigest)
        )
    }

    private fun JsonObject.string(key: String): String? =
        (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content
}

/**
 * `manifest.writingRecovery`, decoded as iOS does: `try? decodeIfPresent(LossyArray<...>)`, so a
 * value that is not an array reads as absent and one malformed entry drops only itself. Neither
 * may stop the library from restoring.
 */
internal object BackupRecoveryCopyListSerializer : KSerializer<List<BackupRecoveryCopy>?> {
    override val descriptor: SerialDescriptor = ListSerializer(JsonElement.serializer()).descriptor.nullable

    override fun deserialize(decoder: Decoder): List<BackupRecoveryCopy>? {
        val array = (decoder as JsonDecoder).decodeJsonElement() as? JsonArray ?: return null
        return array.mapNotNull { BackupRecoveryCopies.fromJson(it) }
    }

    override fun serialize(encoder: Encoder, value: List<BackupRecoveryCopy>?) {
        (encoder as JsonEncoder).encodeJsonElement(
            value?.let { copies -> JsonArray(copies.map(BackupRecoveryCopies::toJson)) } ?: JsonNull
        )
    }
}
