package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.data.preferences.SyncedSettings
import io.github.cidy02.kudos.data.preferences.SyncedSettingsClock
import io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore
import io.github.cidy02.kudos.reader.speech.PronunciationLayer
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull

/**
 * DATA-5: how a sync-up carries the folder's `settings.modifiedAt`, `settings.extras` and
 * `pronunciations.stamps` into the manifest this device writes.
 *
 * This device's own capture is the truth for what it holds: the settings it owns
 * ([SyncedSettings.isOwned]) and their stamps, and its own corrections' stamps. Everything else
 * the folder's copy carries is passed on unchanged, byte for byte where iOS wrote it: the extras
 * and stamps of settings this build does not hold, and stamps it cannot read. A folder stamp
 * for an owned setting this device did not stamp is kept only while the value it dates is still
 * the value going out; a stamp never travels on with a value it does not belong to.
 */
internal object SyncedSettingsOverlay {
    fun settings(outgoing: JsonObject, replaced: JsonObject, knownKeys: Set<String>): JsonObject {
        val merged = LinkedHashMap<String, JsonElement>(outgoing)
        val outgoingStamps = outgoing["modifiedAt"] as? JsonObject
        val outgoingExtras = outgoing["extras"] as? JsonObject
        when (val folderExtras = replaced["extras"]) {
            null -> Unit
            is JsonObject -> {
                val extras = LinkedHashMap<String, JsonElement>()
                folderExtras.forEach { (key, value) ->
                    // An owned key this device neither holds nor reset (a value it could not
                    // read) passes on as the folder had it.
                    val keep = !SyncedSettings.isOwned(key) || outgoingStamps?.containsKey(key) != true
                    if (keep) extras[key] = value
                }
                outgoingExtras?.let(extras::putAll)
                merged.setOrRemove("extras", extras)
            }
            // Unreadable here: passed on whole unless this device writes its own.
            else -> if (outgoingExtras == null) merged["extras"] = folderExtras
        }
        val withExtras = JsonObject(merged)
        when (val folderStamps = replaced["modifiedAt"]) {
            null -> Unit
            is JsonObject -> {
                val stamps = LinkedHashMap<String, JsonElement>()
                folderStamps.forEach { (id, value) ->
                    val owner = SyncedSettingsClock.entry(id)?.first ?: id
                    val keep = !SyncedSettings.isOwned(owner) ||
                        (outgoingStamps?.containsKey(id) != true && sameSetting(owner, withExtras, replaced))
                    if (keep) stamps[id] = value
                }
                outgoingStamps?.let(stamps::putAll)
                merged.setOrRemove("modifiedAt", stamps)
            }
            else -> if (outgoingStamps == null) merged["modifiedAt"] = folderStamps
        }
        replaced.forEach { (key, value) -> if (key !in knownKeys && key !in merged) merged[key] = value }
        return JsonObject(merged)
    }

    fun pronunciations(outgoing: JsonObject, replaced: JsonObject, knownKeys: Set<String>): JsonObject {
        val merged = LinkedHashMap<String, JsonElement>(outgoing)
        val outgoingStamps = outgoing["stamps"] as? JsonObject
        when (val folderStamps = replaced["stamps"]) {
            null -> Unit
            is JsonObject -> {
                val stamps = LinkedHashMap<String, JsonElement>()
                folderStamps.forEach { (id, value) ->
                    if (outgoingStamps?.containsKey(id) == true) return@forEach
                    val entry = KokoroPronunciationStore.entry(id)
                    if (entry == null || correction(outgoing, entry) == correction(replaced, entry)) stamps[id] = value
                }
                outgoingStamps?.let(stamps::putAll)
                merged.setOrRemove("stamps", stamps)
            }
            else -> if (outgoingStamps == null) merged["stamps"] = folderStamps
        }
        replaced.forEach { (key, value) -> if (key !in knownKeys && key !in merged) merged[key] = value }
        return JsonObject(merged)
    }

    private fun MutableMap<String, JsonElement>.setOrRemove(key: String, value: Map<String, JsonElement>) {
        if (value.isEmpty()) remove(key) else this[key] = JsonObject(value)
    }

    /** Whether both copies hold the same value for an owned setting (both absent included). */
    private fun sameSetting(key: String, a: JsonObject, b: JsonObject): Boolean {
        fun valueIn(settings: JsonObject): JsonElement? = if (key in SyncedSettings.extraKeys) {
            (settings["extras"] as? JsonObject)?.get(key)
        } else {
            settings[SyncedSettings.namedField(key)]
        }
        return sameJson(valueIn(a), valueIn(b))
    }

    /** Equal as values: a number written `18` by iOS and `18.0` here is the same setting. */
    private fun sameJson(a: JsonElement?, b: JsonElement?): Boolean {
        val left = a?.takeIf { it != JsonNull }
        val right = b?.takeIf { it != JsonNull }
        if (left == null || right == null) return left == null && right == null
        if (left is JsonPrimitive && right is JsonPrimitive && !left.isString && !right.isString) {
            val x = left.doubleOrNull
            val y = right.doubleOrNull
            if (x != null && y != null) return x == y
        }
        return left == right
    }

    private fun correction(pronunciations: JsonObject, entry: Pair<PronunciationLayer, String>): JsonElement? {
        val (layer, word) = entry
        val words = when (layer) {
            PronunciationLayer.Global -> pronunciations["global"] as? JsonObject
            is PronunciationLayer.Fandom -> (pronunciations["fandoms"] as? JsonObject)?.get(layer.key) as? JsonObject
            is PronunciationLayer.Work -> (pronunciations["works"] as? JsonObject)?.get(layer.key) as? JsonObject
        }
        return words?.get(word)?.takeIf { it != JsonNull }
    }
}
