package io.github.cidy02.kudos.reader.speech

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import io.github.cidy02.kudos.data.preferences.SwiftJsonStringArray
import io.github.cidy02.kudos.data.preferences.SyncedSettings
import io.github.cidy02.kudos.data.preferences.SyncedSettingsClock
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/** Which layer a correction belongs to (iOS `KokoroPronunciationStore.Layer`). */
sealed interface PronunciationLayer {
    data object Global : PronunciationLayer
    data class Fandom(val key: String) : PronunciationLayer
    data class Work(val key: String) : PronunciationLayer
}

/**
 * The manifest carries these three dictionaries verbatim, without the file's version key, plus
 * iOS's `stamps` (T-541): when each correction was last set or removed on the writing device,
 * keyed by [KokoroPronunciationStore.entryID]. A stamp with no entry is a removal. Kept as raw
 * JSON and read entry by entry, so one unreadable stamp drops only itself.
 */
@Serializable
data class PronunciationCorrections(
    val global: Map<String, String> = emptyMap(),
    val fandoms: Map<String, Map<String, String>> = emptyMap(),
    val works: Map<String, Map<String, String>> = emptyMap(),
    val stamps: JsonElement? = null
) {
    /** iOS KudosBackupPronunciations.apply: incoming wins, local-only entries always survive. */
    fun merging(incoming: PronunciationCorrections) = PronunciationCorrections(
        global + incoming.global,
        mergeLayers(fandoms, incoming.fandoms),
        mergeLayers(works, incoming.works),
        stamps
    )

    fun lexicon(fandom: String? = null, workID: String? = null): Map<String, String> =
        global + fandoms[fandom].orEmpty() + works[workID].orEmpty()

    val isEmpty: Boolean get() = global.isEmpty() && fandoms.isEmpty() && works.isEmpty()

    fun value(layer: PronunciationLayer, word: String): String? = when (layer) {
        PronunciationLayer.Global -> global[word]
        is PronunciationLayer.Fandom -> fandoms[layer.key]?.get(word)
        is PronunciationLayer.Work -> works[layer.key]?.get(word)
    }

    private fun mergeLayers(local: Map<String, Map<String, String>>, incoming: Map<String, Map<String, String>>) =
        local + incoming.mapValues { (key, words) -> local[key].orEmpty() + words }
}

/** Hand-made data in filesDir, never in the disposable/downloadable TTS model directory. */
class KokoroPronunciationStore(filesDir: File) {
    val file = File(filesDir, "kokoro-pronunciations.json")

    /**
     * [stamps] and [inferred] are iOS's `File.stamps` and `File.inferred` (T-541): when each
     * correction was last set or removed here, and the export date of a copy that brought one
     * with no stamp of its own. Epoch milliseconds, keyed by [entryID]. Local only.
     */
    @Serializable
    data class Document(
        val version: Int = 1,
        val global: Map<String, String> = emptyMap(),
        val fandoms: Map<String, Map<String, String>> = emptyMap(),
        val works: Map<String, Map<String, String>> = emptyMap(),
        val stamps: Map<String, Long>? = null,
        val inferred: Map<String, Long>? = null
    ) {
        /** What a backup carries: the corrections and the real stamps, as iOS's `capture` does. */
        fun corrections() = PronunciationCorrections(
            global, fandoms, works,
            stamps?.takeIf { it.isNotEmpty() }?.let { held ->
                JsonObject(held.mapValues { JsonPrimitive(formatStamp(Instant.ofEpochMilli(it.value))) })
            }
        )

        fun value(layer: PronunciationLayer, word: String): String? = when (layer) {
            PronunciationLayer.Global -> global[word]
            is PronunciationLayer.Fandom -> fandoms[layer.key]?.get(word)
            is PronunciationLayer.Work -> works[layer.key]?.get(word)
        }

        /** iOS `File.set`: sets or (with null) removes one entry, dropping a layer that empties. */
        fun setting(layer: PronunciationLayer, word: String, ipa: String?): Document {
            fun Map<String, String>.with() = if (ipa == null) this - word else this + (word to ipa)
            fun Map<String, Map<String, String>>.with(key: String): Map<String, Map<String, String>> {
                val words = this[key].orEmpty().with()
                return if (words.isEmpty()) this - key else this + (key to words)
            }
            return when (layer) {
                PronunciationLayer.Global -> copy(global = global.with())
                is PronunciationLayer.Fandom -> copy(fandoms = fandoms.with(layer.key))
                is PronunciationLayer.Work -> copy(works = works.with(layer.key))
            }
        }

        /** iOS `File.stamp`: these words were set or removed here, now. */
        fun stamping(words: Collection<String>, layer: PronunciationLayer, at: Instant): Document {
            val ids = words.map { entryID(layer, it) }
            return copy(
                stamps = stamps.orEmpty() + ids.associateWith { at.toEpochMilli() },
                inferred = inferred?.minus(ids.toSet())
            )
        }
    }

    fun load(): Document = synchronized(lock) {
        // A malformed existing file must not turn into an empty file on the next edit.
        if (file.exists()) json.decodeFromString<Document>(file.readText()) else Document()
    }

    fun save(document: Document) = synchronized(lock) {
        file.parentFile!!.mkdirs()
        val temporary = Files.createTempFile(file.parentFile!!.toPath(), ".pronunciations-", ".json")
        try {
            Files.write(temporary, json.encodeToString(document).toByteArray(Charsets.UTF_8))
            Files.move(temporary, file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            Unit
        } finally {
            Files.deleteIfExists(temporary)
        }
    }

    /**
     * iOS `KudosBackupPronunciations.apply(to:fromSync:archiveDate:)`. Merge, not replace: an
     * explicit restore takes the archive's correction on a conflict and keeps entries only on
     * this device. A sync (T-541) judges each correction on its own: the incoming one replaces
     * the local one only when it was set more recently, and a correction with no stamp of its
     * own is as old as the copy ([archiveDate]). A correction removed elsewhere arrives as its
     * own stamp with no value and is removed here on both, unless a stamp was unreadable.
     */
    fun apply(
        incoming: PronunciationCorrections,
        fromSync: Boolean = false,
        archiveDate: Instant? = null,
        now: Instant = Instant.now()
    ) = synchronized(lock) {
        val (stampDates, stampsIncomplete) = decodeStamps(incoming.stamps, now)
        if (incoming.isEmpty && stampDates.isEmpty()) return@synchronized
        var doc = load()
        fun local(id: String): SyncedSettingsClock.Stamp? =
            doc.stamps?.get(id)?.let { SyncedSettingsClock.Stamp(Instant.ofEpochMilli(it), inferred = false) }
                ?: doc.inferred?.get(id)?.let { SyncedSettingsClock.Stamp(Instant.ofEpochMilli(it), inferred = true) }
        fun own(id: String): SyncedSettingsClock.Stamp? =
            stampDates[id]?.let { SyncedSettingsClock.Stamp(it, inferred = false) }
        fun incomingStamp(id: String): SyncedSettingsClock.Stamp? = own(id)
            ?: if (fromSync) archiveDate?.let { SyncedSettingsClock.Stamp(SyncedSettings.clamped(it, now), inferred = true) } else null
        fun record(id: String, stamp: SyncedSettingsClock.Stamp?) {
            stamp ?: return
            val millis = stamp.date.toEpochMilli()
            doc = if (stamp.inferred) {
                doc.copy(inferred = doc.inferred.orEmpty() + (id to millis), stamps = doc.stamps?.minus(id))
            } else {
                doc.copy(stamps = doc.stamps.orEmpty() + (id to millis), inferred = doc.inferred?.minus(id))
            }
        }
        fun take(ipa: String, layer: PronunciationLayer, word: String) {
            if (doc.value(layer, word) == ipa) return
            val id = entryID(layer, word)
            if (!SyncedSettingsClock.incomingWins(local(id), incomingStamp(id), fromSync)) return
            doc = doc.setting(layer, word, ipa)
            record(id, incomingStamp(id))
        }
        incoming.global.forEach { (word, ipa) -> take(ipa, PronunciationLayer.Global, word) }
        incoming.fandoms.forEach { (key, words) -> words.forEach { (word, ipa) -> take(ipa, PronunciationLayer.Fandom(key), word) } }
        incoming.works.forEach { (key, words) -> words.forEach { (word, ipa) -> take(ipa, PronunciationLayer.Work(key), word) } }
        if (!stampsIncomplete) {
            stampDates.keys.forEach { id ->
                val (layer, word) = entry(id) ?: return@forEach
                if (incoming.value(layer, word) != null) return@forEach
                if (!SyncedSettingsClock.incomingWins(local(id), own(id), fromSync)) return@forEach
                // The stamp is kept even where the word was never here, so this device's next
                // sync-up carries the removal on.
                if (doc.value(layer, word) != null) doc = doc.setting(layer, word, null)
                record(id, own(id))
            }
        }
        save(doc)
    }

    /** Global editor, like iOS. A rename removes the old key and adds the new one atomically. */
    fun setOverride(word: String, ipa: String, previousWord: String? = null, now: Instant = Instant.now()) = synchronized(lock) {
        require(word.isNotBlank() && ipa.isNotBlank())
        val held = load()
        save(
            held.copy(global = (held.global - listOfNotNull(previousWord)) + (word to ipa))
                .stamping(listOfNotNull(previousWord, word), PronunciationLayer.Global, now)
        )
    }

    fun removeOverride(word: String, now: Instant = Instant.now()) = synchronized(lock) {
        val held = load()
        save(held.copy(global = held.global - word).stamping(listOf(word), PronunciationLayer.Global, now))
    }

    /** iOS `updateGlobal`: a paste, rename or multi-delete in one write, each word stamped. */
    fun updateGlobal(
        overrides: Map<String, String> = emptyMap(),
        removing: Collection<String> = emptyList(),
        now: Instant = Instant.now()
    ) = synchronized(lock) {
        val held = load()
        save(
            held.copy(global = held.global - removing.toSet() + overrides)
                .stamping(removing + overrides.keys, PronunciationLayer.Global, now)
        )
    }

    companion object {
        private val lock = Any() // Shared across Settings, reader, backup and sync instances.
        private val json = Json { encodeDefaults = true; ignoreUnknownKeys = true; explicitNulls = false }

        /** The separator the first version of iOS's identifiers used. Still read, never written. */
        private const val LEGACY_SEPARATOR = "\u001F"

        /**
         * iOS `KokoroPronunciationStore.entryID`: one correction's identity across devices, its
         * layer, the layer's key and the word as a JSON array, written as iOS writes it.
         */
        fun entryID(layer: PronunciationLayer, word: String): String = SwiftJsonStringArray.encode(
            when (layer) {
                PronunciationLayer.Global -> listOf("g", word)
                is PronunciationLayer.Fandom -> listOf("f", layer.key, word)
                is PronunciationLayer.Work -> listOf("w", layer.key, word)
            }
        )

        fun entry(id: String): Pair<PronunciationLayer, String>? {
            val parts = if (id.startsWith("[")) SwiftJsonStringArray.decode(id).orEmpty() else id.split(LEGACY_SEPARATOR)
            return when {
                parts.size == 2 && parts[0] == "g" -> PronunciationLayer.Global to parts[1]
                parts.size == 3 && parts[0] == "f" -> PronunciationLayer.Fandom(parts[1]) to parts[2]
                parts.size == 3 && parts[0] == "w" -> PronunciationLayer.Work(parts[1]) to parts[2]
                else -> null
            }
        }

        /** iOS `LossyMap<Date>` for `stamps`: the stamps that read, and whether any did not. */
        internal fun decodeStamps(element: JsonElement?, now: Instant): Pair<Map<String, Instant>, Boolean> {
            if (element == null || element == JsonNull) return emptyMap<String, Instant>() to (element == JsonNull)
            val obj = element as? JsonObject ?: return emptyMap<String, Instant>() to true
            var failed = false
            val dates = linkedMapOf<String, Instant>()
            obj.forEach { (id, value) ->
                val date = (value as? JsonPrimitive)?.takeIf { it.isString }?.content?.let(SyncedSettings::parseDate)
                if (date == null) failed = true else dates[id] = SyncedSettings.clamped(date, now)
            }
            return dates to failed
        }

        private fun formatStamp(instant: Instant): String =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)
                .format(instant.truncatedTo(ChronoUnit.MILLIS))
    }
}

/** iOS beginPronunciationCorrection: first token only; preserve case and ASCII ' and -. */
internal fun pronunciationSelectionWord(selection: String): String {
    val first = selection.trimStart { it.isWhitespace() || Character.isSpaceChar(it) }
        .takeWhile { !it.isWhitespace() && !Character.isSpaceChar(it) }
    val points = first.codePoints().toArray()
    fun kept(point: Int) = Character.isLetterOrDigit(point) || point == '\''.code || point == '-'.code
    val start = points.indexOfFirst(::kept)
    if (start < 0) return ""
    val end = points.indexOfLast(::kept)
    return String(points, start, end - start + 1)
}

/** Paste syntax shared with Misaki and iOS; no JVM-only regex flags (Android ICU). */
internal object KokoroInlinePronunciation {
    private val pattern = Regex("""\[\s*([^\[\]]+?)\s*\]\s*\(\s*/([^/]+)/\s*\)""")
    fun entries(text: String): List<Pair<String, String>> = pattern.findAll(text).mapNotNull {
        val word = it.groupValues[1].trim()
        val ipa = it.groupValues[2].trim()
        if (word.isEmpty() || ipa.isEmpty()) null else word to ipa
    }.toList()
    fun text(entries: Map<String, String>): String = entries.entries.joinToString("\n") { (word, ipa) ->
        "[$word](/$ipa/)"
    }
}
