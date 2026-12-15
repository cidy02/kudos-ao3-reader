package io.github.cidy02.kudos.data.preferences

import java.time.Instant
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull

/**
 * A plain key-value view of the settings store, so [SyncedSettingsClock] and [SyncedSettings]
 * run on DataStore's `MutablePreferences` in the app and on a map in tests.
 * [put] takes a Boolean, Int, Long, Float, Double or String.
 */
interface SyncedSettingsStore {
    operator fun get(key: String): Any?
    fun put(key: String, value: Any)
    fun remove(key: String)
}

/**
 * A JSON array of strings written exactly as iOS's `JSONEncoder` writes `[String]`: compact,
 * `/` escaped as `\/`, control characters as `\b \f \n \r \t` or `\u00xx`, everything else
 * verbatim. iOS keys a map entry's stamp (`SyncedSettingsClock.entryID`) and a pronunciation
 * correction's stamp (`KokoroPronunciationStore.entryID`) by this text, so it must match byte for byte.
 */
object SwiftJsonStringArray {
    fun encode(parts: List<String>): String = buildString {
        append('[')
        parts.forEachIndexed { index, part ->
            if (index > 0) append(',')
            append('"')
            part.forEach { c ->
                when (c) {
                    '"' -> append("\\\"")
                    '\\' -> append("\\\\")
                    '/' -> append("\\/")
                    '\b' -> append("\\b")
                    '\u000C' -> append("\\f")
                    '\n' -> append("\\n")
                    '\r' -> append("\\r")
                    '\t' -> append("\\t")
                    else -> if (c.code < 0x20) {
                        append("\\u00")
                        append(Character.forDigit(c.code shr 4, 16))
                        append(Character.forDigit(c.code and 0xF, 16))
                    } else {
                        append(c)
                    }
                }
            }
            append('"')
        }
        append(']')
    }

    /** The strings of an id that starts with `[`, or null when it is not an array of strings. */
    fun decode(id: String): List<String>? {
        if (!id.startsWith("[")) return null
        val array = runCatching { Json.parseToJsonElement(id) }.getOrNull() as? JsonArray ?: return null
        return array.map { element ->
            val primitive = element as? JsonPrimitive ?: return null
            if (!primitive.isString) return null
            primitive.content
        }
    }
}

/**
 * iOS `SyncedSettingsClock` (T-541): when each synced setting last changed on this device.
 *
 * DataStore keeps no change dates, so this keeps the last value it saw for each setting (the
 * baseline) and stamps the setting when the value moves. [SettingsRepository] checks before and
 * after every edit, so a stamp is the moment of the change; capture and restore check too.
 * The three records live in the settings store under iOS's own names, as JSON text. They are
 * this device's wiring and never travel.
 */
object SyncedSettingsClock {
    /** When a value was set, and whether that date is real (iOS `Stamp`). */
    data class Stamp(val date: Instant, val inferred: Boolean)

    const val STAMPS_KEY = "sync.settings.stamps"
    const val INFERRED_KEY = "sync.settings.inferred"
    const val BASELINE_KEY = "sync.settings.baseline"
    val stateKeys = setOf(STAMPS_KEY, INFERRED_KEY, BASELINE_KEY)

    private const val UNSET = "\u0000unset"
    /** Present in the baseline once this device has looked at its settings at least once. */
    private const val WATCHING_MARKER = "\u0000watching"

    /** The stamps this device sends: real edit times only (iOS `stamps(in:)`). */
    fun stamps(store: SyncedSettingsStore): Map<String, Instant> = dates(store, STAMPS_KEY)

    fun localStamps(store: SyncedSettingsStore): Map<String, Stamp> {
        val all = dates(store, INFERRED_KEY).mapValuesTo(LinkedHashMap()) { Stamp(it.value, inferred = true) }
        dates(store, STAMPS_KEY).forEach { (id, date) -> all[id] = Stamp(date, inferred = false) }
        return all
    }

    /** iOS `entryID`: one entry of a map-valued setting, as `["key","entry"]`. */
    fun entryID(key: String, entry: String): String = SwiftJsonStringArray.encode(listOf(key, entry))

    fun entry(id: String): Pair<String, String>? =
        SwiftJsonStringArray.decode(id)?.takeIf { it.size == 2 }?.let { it[0] to it[1] }

    /**
     * iOS `noteLocalChanges`: stamps every setting whose value differs from the one last seen,
     * and returns all local stamps. On the very first look nothing is stamped; from then on a
     * setting that was absent and now has a value is an edit like any other. Writes nothing when
     * nothing moved.
     */
    fun noteLocalChanges(keys: Collection<String>, store: SyncedSettingsStore, now: Instant): Map<String, Stamp> {
        val baseline = stringMap(store, BASELINE_KEY).toMutableMap()
        val stamps = millisMap(store, STAMPS_KEY).toMutableMap()
        val inferred = millisMap(store, INFERRED_KEY).toMutableMap()
        val watching = baseline[WATCHING_MARKER] != null
        var baselineMoved = false
        var stamped = false
        keys.forEach { id ->
            val current = fingerprint(store[id])
            if (baseline[id] == current) return@forEach
            val known = baseline[id] != null
            // Absent before and absent now is no change, only a baseline worth keeping.
            if (known || (watching && current != UNSET)) {
                stamps[id] = now.toEpochMilli()
                inferred.remove(id)
                stamped = true
            }
            baseline[id] = current
            baselineMoved = true
        }
        if (!watching) {
            baseline[WATCHING_MARKER] = "1"
            baselineMoved = true
        }
        if (baselineMoved) store.put(BASELINE_KEY, encodeStrings(baseline))
        if (stamped) {
            store.put(STAMPS_KEY, encodeMillis(stamps))
            store.put(INFERRED_KEY, encodeMillis(inferred))
        }
        return localStamps(store)
    }

    /**
     * iOS `incomingWins`: a restore the reader asked for takes the file's value. A sync takes it
     * only when it is newer, and a date inferred from an export never beats a real edit here.
     */
    fun incomingWins(local: Stamp?, incoming: Stamp?, fromSync: Boolean): Boolean {
        if (!fromSync) return true
        if (incoming == null) return local == null
        if (local == null) return true
        if (local.inferred != incoming.inferred) return local.inferred
        return incoming.date.isAfter(local.date)
    }

    /**
     * iOS `adopt`: records that a setting now holds a value that came from elsewhere, so the next
     * check does not mistake it for a change made here.
     */
    fun adopt(key: String, stamp: Stamp?, store: SyncedSettingsStore) {
        val baseline = stringMap(store, BASELINE_KEY).toMutableMap()
        baseline[key] = fingerprint(store[key])
        store.put(BASELINE_KEY, encodeStrings(baseline))
        if (stamp == null) return
        val stamps = millisMap(store, STAMPS_KEY).toMutableMap()
        val inferred = millisMap(store, INFERRED_KEY).toMutableMap()
        if (stamp.inferred) {
            inferred[key] = stamp.date.toEpochMilli()
            stamps.remove(key)
        } else {
            stamps[key] = stamp.date.toEpochMilli()
            inferred.remove(key)
        }
        store.put(STAMPS_KEY, encodeMillis(stamps))
        store.put(INFERRED_KEY, encodeMillis(inferred))
    }

    /** Stable and exact; local only, so its shape is this build's own. */
    private fun fingerprint(value: Any?): String = when (value) {
        null -> UNSET
        is Boolean -> "b:$value"
        is Int -> "i:$value"
        is Long -> "l:$value"
        is Float -> "f:$value"
        is Double -> "d:$value"
        is String -> "s:$value"
        is Set<*> -> "t:" + value.map { it.toString() }.sorted().joinToString("\u0000")
        else -> "o:$value"
    }

    private fun dates(store: SyncedSettingsStore, key: String): Map<String, Instant> =
        millisMap(store, key).mapValues { Instant.ofEpochMilli(it.value) }

    private fun millisMap(store: SyncedSettingsStore, key: String): Map<String, Long> {
        val raw = store[key] as? String ?: return emptyMap()
        val obj = runCatching { Json.parseToJsonElement(raw) }.getOrNull() as? JsonObject ?: return emptyMap()
        return obj.mapNotNull { (id, value) -> (value as? JsonPrimitive)?.longOrNull?.let { id to it } }.toMap()
    }

    private fun stringMap(store: SyncedSettingsStore, key: String): Map<String, String> {
        val raw = store[key] as? String ?: return emptyMap()
        val obj = runCatching { Json.parseToJsonElement(raw) }.getOrNull() as? JsonObject ?: return emptyMap()
        return obj.mapNotNull { (id, value) ->
            (value as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull?.let { id to it }
        }.toMap()
    }

    private fun encodeMillis(map: Map<String, Long>): String =
        JsonObject(map.mapValues { JsonPrimitive(it.value) }).toString()

    private fun encodeStrings(map: Map<String, String>): String =
        JsonObject(map.mapValues { JsonPrimitive(it.value) }).toString()
}
