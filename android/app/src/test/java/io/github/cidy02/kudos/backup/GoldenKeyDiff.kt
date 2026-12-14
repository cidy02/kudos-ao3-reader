package io.github.cidy02.kudos.backup

import java.util.Locale
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull

/**
 * DATA-9: walks every key of an iOS manifest and says how the same key reads in a manifest
 * Android wrote after restoring it. Only iOS's keys are walked, so Android-only keys
 * (`exportedBy`, `collectionIDs`, `readiumLocator*`) are not reported.
 *
 * Records are matched by id (fonts by file name, the Saved for Later queue by its kind), never by
 * position. The result maps a path such as `works[].summary` to how it differs:
 * - `dropped`: the key (or for `list[<id>]`, the whole record) is not in Android's manifest.
 * - `changed`: a different JSON value.
 * - `number spelling`: the same number written differently (`33` and `33.0`). Both decoders read
 *   either, but the bytes differ.
 * - `uuid case`: the same UUID in another letter case. `_v8-builder.json` records that both
 *   platforms read either case.
 * - `system queue id`: the Saved for Later queue's id, which each device keeps as its own.
 * Not compared, because the receiving device sets them by rule on both platforms:
 * `exportedAt` and every `permanentDeletionScheduledAt` (a restored deletion starts its countdown
 * on the receiving device; iOS `archivedDeletionState`).
 */
internal object GoldenKeyDiff {
    private val UUID = Regex("[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
    private val NOT_COMPARED_TOP_LEVEL = setOf("exportedAt")
    private val NOT_COMPARED_FIELDS = setOf("permanentDeletionScheduledAt")
    private const val SAVED_FOR_LATER = "savedForLater"

    fun between(ios: JsonObject, android: JsonObject): Map<String, String> {
        val diffs = sortedMapOf<String, MutableSet<String>>()
        fun note(path: String, kind: String) {
            diffs.getOrPut(path) { sortedSetOf() } += kind
        }
        val systemQueues = systemQueueId(ios) to systemQueueId(android)
        ios.forEach { (key, value) ->
            if (key in NOT_COMPARED_TOP_LEVEL) return@forEach
            val theirs = android[key]
            if (theirs == null) {
                note(key, "dropped")
                return@forEach
            }
            if (value is JsonArray && value.all { it is JsonObject } && theirs is JsonArray) {
                compareRecords(key, value, theirs, systemQueues, ::note)
            } else {
                compareValue(key, value, theirs, systemQueues, ::note)
            }
        }
        return diffs.mapValuesTo(sortedMapOf<String, String>()) { it.value.joinToString(" + ") }
    }

    private fun compareRecords(
        list: String,
        ios: JsonArray,
        android: JsonArray,
        systemQueues: Pair<String?, String?>,
        note: (String, String) -> Unit
    ) {
        val theirs = android.map { it as JsonObject }.associateBy { recordKey(list, it) }
        ios.forEach { element ->
            val record = element as JsonObject
            val key = recordKey(list, record)
            val match = theirs[key]
            if (match == null) {
                note("$list[$key]", "dropped")
                return@forEach
            }
            record.forEach { (field, value) ->
                if (field in NOT_COMPARED_FIELDS) return@forEach
                val path = "$list[].$field"
                val other = match[field]
                if (other == null) {
                    note(path, "dropped")
                } else {
                    compareValue(path, value, other, systemQueues, note)
                }
            }
        }
    }

    private fun recordKey(list: String, record: JsonObject): String = when {
        list == "fonts" -> record.string("fileName").orEmpty()
        list == "readingQueues" && record.string("kindRaw") == SAVED_FOR_LATER -> SAVED_FOR_LATER
        else -> record.string("id")?.let(BackupPaths::normalizeIdForComparison)
            ?: record.string("urlString").orEmpty()
    }

    private fun compareValue(
        path: String,
        ios: JsonElement,
        android: JsonElement,
        systemQueues: Pair<String?, String?>,
        note: (String, String) -> Unit
    ) {
        if (ios == android) return
        when {
            ios is JsonObject && android is JsonObject -> ios.forEach { (key, value) ->
                val other = android[key]
                if (other == null) note("$path.$key", "dropped") else compareValue("$path.$key", value, other, systemQueues, note)
            }
            ios is JsonPrimitive && android is JsonPrimitive -> note(path, primitiveDifference(path, ios, android, systemQueues))
            ios is JsonArray && android is JsonArray && ios.size == android.size &&
                ios.zip(android).all { (a, b) -> a == b || (a is JsonPrimitive && b is JsonPrimitive && sameUuids(a, b)) } ->
                note(path, "uuid case")
            else -> note(path, "changed")
        }
    }

    private fun primitiveDifference(
        path: String,
        ios: JsonPrimitive,
        android: JsonPrimitive,
        systemQueues: Pair<String?, String?>
    ): String {
        if (!ios.isString && !android.isString) {
            val a = ios.doubleOrNull
            val b = android.doubleOrNull
            if (a != null && b != null && a == b) return "number spelling"
        }
        if (ios.isString && android.isString) {
            val a = ios.content
            val b = android.content
            val isQueueField = path.endsWith(".queueID") || path == "readingQueues[].id"
            if (isQueueField && systemQueues.first != null &&
                BackupPaths.normalizeIdForComparison(a) == systemQueues.first &&
                BackupPaths.normalizeIdForComparison(b) == systemQueues.second
            ) {
                return "system queue id"
            }
            if (sameUuids(ios, android)) return "uuid case"
        }
        return "changed"
    }

    /** The same UUID, or comma-separated UUIDs (`workOrderRaw`), in another letter case. */
    private fun sameUuids(ios: JsonPrimitive, android: JsonPrimitive): Boolean {
        if (!ios.isString || !android.isString) return false
        val a = ios.content.split(',')
        val b = android.content.split(',')
        return a.size == b.size && a.zip(b).all { (x, y) ->
            UUID.matches(x) && UUID.matches(y) && x.lowercase(Locale.ROOT) == y.lowercase(Locale.ROOT)
        }
    }

    private fun systemQueueId(manifest: JsonObject): String? =
        (manifest["readingQueues"] as? JsonArray)?.mapNotNull { it as? JsonObject }
            ?.firstOrNull { it.string("kindRaw") == SAVED_FOR_LATER }
            ?.string("id")?.let(BackupPaths::normalizeIdForComparison)

    private fun JsonObject.string(key: String): String? =
        (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
}
