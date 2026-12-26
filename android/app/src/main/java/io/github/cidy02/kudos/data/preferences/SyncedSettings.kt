package io.github.cidy02.kudos.data.preferences

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.time.Instant
import java.time.OffsetDateTime
import java.time.temporal.ChronoUnit
import java.util.Base64
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull

/**
 * DATA-5: the settings this build syncs with iOS's per-setting clock (T-541), and how they
 * travel in a manifest's `settings` object.
 *
 * Only the keys Android stores in its settings DataStore under iOS's own name, with iOS's own
 * meaning, are listed. Every other named field and every other `extras` key iOS writes passes
 * through untouched (`SyncManifestPassthrough`): this build neither applies nor resets it.
 * iOS reference: `KudosBackupSettings.recencyKeys`, `privacyGateKeys`, `extraKeys`,
 * `capture(defaults:)` and `apply(to:fromSync:archiveDate:)` in Services/KudosBackup.swift.
 */
object SyncedSettings {
    /** iOS `KudosBackupSettingValue.Kind` (no string maps: Android holds none of them). */
    enum class Kind { BOOL, NUMBER, STRING, DATA }

    /** How this build stores a value in DataStore. */
    enum class Storage { BOOLEAN, DOUBLE, FLOAT, INT, STRING }

    data class Extra(val kind: Kind, val storage: Storage)

    /**
     * iOS `recencyKeys` that this build holds, as `UserDefaults` key -> DataStore type. Named
     * fields travel by name in the manifest; their stamps are keyed by these keys.
     */
    val namedKeys: Map<String, Storage> = linkedMapOf(
        "readerFontID" to Storage.STRING,
        "readerMode" to Storage.STRING,
        "readerTwoPage" to Storage.BOOLEAN,
        "readerCustomize" to Storage.BOOLEAN,
        "readerBoldText" to Storage.BOOLEAN,
        "readerFontPt" to Storage.DOUBLE,
        "readerLineHeight" to Storage.DOUBLE,
        "readerLetterSpacing" to Storage.DOUBLE,
        "readerWordSpacing" to Storage.DOUBLE,
        "readerMargin" to Storage.DOUBLE,
        "readerJustify" to Storage.BOOLEAN,
        "appTheme" to Storage.STRING,
        "readerTheme" to Storage.STRING,
        "matchAppReaderTheme" to Storage.BOOLEAN,
        "accentColorHex" to Storage.STRING,
        "autoPreserveSmallSeriesOnSaveForLater" to Storage.BOOLEAN,
        "autoPreserveSeriesWorkThreshold" to Storage.INT,
        LIBRARY_PAGE_ARRANGEMENT to Storage.STRING,
        "workSymbolPlacement" to Storage.STRING,
        "useEmbeddedCoverArt" to Storage.BOOLEAN,
        // READ-10: iOS `ReaderPageTurnStyle.storageKey`, one of iOS's T-541 named fields.
        READER_PAGE_TURN to Storage.STRING
    )

    /** iOS `privacyGateKeys`: watched and stamped, but a restore may only tighten them. */
    val privacyGateKeys = listOf("confirmBeforeDelete", "hideMatureContent", "requireBiometricToReveal", "matureContentMode")

    /** Named settings a copy may omit; absent with the sender's own stamp is a reset there. */
    val optionalNamedKeys = setOf(
        "accentColorHex", LIBRARY_PAGE_ARRANGEMENT, "workSymbolPlacement", "useEmbeddedCoverArt", READER_PAGE_TURN
    )

    /** iOS `extraKeys` that this build holds in its settings DataStore. */
    val extraKeys: Map<String, Extra> = linkedMapOf(
        "keepScreenAwake" to Extra(Kind.BOOL, Storage.BOOLEAN),
        // READ-18: iOS `ReaderEndState.preferenceKey` ("Card at chapter ends"), an iOS extra.
        io.github.cidy02.kudos.reader.ReaderEndState.PREFERENCE_KEY to Extra(Kind.BOOL, Storage.BOOLEAN),
        "showsZeroStats" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "downloadOnSubscribe" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "keepsWorksYouRead" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "browse.fandoms.groupsVariants" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "readerSpeechRate" to Extra(Kind.NUMBER, Storage.FLOAT),
        "readerSpeechPitch" to Extra(Kind.NUMBER, Storage.FLOAT),
        "readerSpeechReadAuthorNotes" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "readerSpeechEngine" to Extra(Kind.STRING, Storage.STRING),
        "readerCustomPaperHex" to Extra(Kind.STRING, Storage.STRING),
        "library.favorites.order" to Extra(Kind.STRING, Storage.STRING),
        "library.favorites.scope" to Extra(Kind.STRING, Storage.STRING),
        "library.favorites.authorQuickFilter" to Extra(Kind.STRING, Storage.STRING),
        "library.favorites.tagsUnreadOnly" to Extra(Kind.BOOL, Storage.BOOLEAN),
        "account.shortcuts" to Extra(Kind.STRING, Storage.STRING),
        // iOS keeps the JSON as bytes; this build keeps the same JSON as text.
        "writing.recentTags.v1" to Extra(Kind.DATA, Storage.STRING)
    )

    /** Every setting this build watches with the clock. */
    val observedKeys: List<String> = namedKeys.keys.toList() + privacyGateKeys + extraKeys.keys
    private val observedSet = observedKeys.toSet()

    /** Whether this build owns (stamps, exports and applies) the iOS setting [key]. */
    fun isOwned(key: String): Boolean = key in observedSet

    /** iOS's manifest field for a named setting: the key, except the Library layout's. */
    fun namedField(key: String): String = if (key == LIBRARY_PAGE_ARRANGEMENT) "libraryPageArrangement" else key

    const val LIBRARY_PAGE_ARRANGEMENT = "library.page.arrangement"
    const val READER_PAGE_TURN = "readerPageTurn"

    /** iOS `KudosBackupContents.maxFutureTimestampSkew`. */
    private const val MAX_FUTURE_SKEW_HOURS = 24L

    fun clamped(date: Instant, now: Instant): Instant {
        val limit = now.plus(MAX_FUTURE_SKEW_HOURS, ChronoUnit.HOURS)
        return if (date.isAfter(limit)) limit else date
    }

    /** What a capture sends: this device's real stamps and its stored extras (iOS `capture`). */
    data class Captured(val modifiedAt: Map<String, Instant>, val extras: Map<String, JsonElement>)

    fun capture(store: SyncedSettingsStore, now: Instant): Captured {
        SyncedSettingsClock.noteLocalChanges(observedKeys, store, now)
        val stamps = SyncedSettingsClock.stamps(store).filterKeys(::isOwned)
        val extras = linkedMapOf<String, JsonElement>()
        extraKeys.forEach { (key, extra) -> exportValue(store[key], extra)?.let { extras[key] = it } }
        return Captured(stamps, extras)
    }

    /** The parsed incoming copy, as iOS decodes `KudosBackupSettings`. */
    class Incoming(
        /** Named values to write, by key, already in this build's storage type. */
        val named: Map<String, Any>,
        /** Optional named settings the copy left out (absent or null, not unreadable). */
        val absentOptional: Set<String>,
        val confirmBeforeDelete: Boolean,
        val hideMatureContent: Boolean,
        val requireBiometricToReveal: Boolean,
        val matureContentMode: String,
        /** iOS `modifiedAt`, entry by entry: an unreadable stamp is dropped, as `LossyMap` does. */
        val modifiedAt: Map<String, Instant>,
        /** Every `extras` entry that decoded, as iOS's `KudosBackupSettingValue`. */
        val extras: Map<String, Value>,
        /** iOS `extrasIncomplete`: an entry did not decode, so no extra is reset. */
        val extrasIncomplete: Boolean
    )

    /** iOS `KudosBackupSettingValue`; [Value.StringMap] is decoded only to be told apart. */
    sealed class Value(val kind: Kind?) {
        class Bool(val value: Boolean) : Value(Kind.BOOL)
        class Number(val value: Double) : Value(Kind.NUMBER)
        class Text(val value: String) : Value(Kind.STRING)
        class Data(val bytes: ByteArray) : Value(Kind.DATA)
        class StringMap(val value: Map<String, String>) : Value(null)
    }

    /** iOS `KudosBackupSettingValue.init(from:)`; null where iOS would throw. */
    fun decodeValue(element: JsonElement): Value? {
        if (element is JsonObject) {
            (element["data"] as? JsonPrimitive)?.takeIf { it.isString }?.let { data ->
                runCatching { Base64.getDecoder().decode(data.content) }.getOrNull()?.let { return Value.Data(it) }
            }
            (element["map"] as? JsonObject)?.let { map ->
                val entries = map.mapValues { (_, value) ->
                    (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
                }
                return Value.StringMap(entries)
            }
            return null
        }
        val primitive = element as? JsonPrimitive ?: return null
        if (primitive is JsonNull) return null
        if (primitive.isString) return Value.Text(primitive.content)
        primitive.booleanOrNull?.let { return Value.Bool(it) }
        primitive.doubleOrNull?.let { return Value.Number(it) }
        return null
    }

    /** iOS `LossyMap<KudosBackupSettingValue>`: the values that decoded, and whether any did not. */
    fun decodeExtras(element: JsonElement?): Pair<Map<String, Value>, Boolean> {
        if (element == null) return emptyMap<String, Value>() to false
        val obj = element as? JsonObject ?: return emptyMap<String, Value>() to true
        val values = linkedMapOf<String, Value>()
        var failed = false
        obj.forEach { (key, value) ->
            val decoded = decodeValue(value)
            if (decoded == null) failed = true else values[key] = decoded
        }
        return values to failed
    }

    /** iOS `LossyMap<Date>`: each stamp that reads as a date, clamped as every archive date is. */
    fun decodeStamps(element: JsonElement?, now: Instant): Map<String, Instant> {
        val obj = element as? JsonObject ?: return emptyMap()
        return obj.mapNotNull { (id, value) ->
            val text = (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return@mapNotNull null
            parseDate(text)?.let { id to clamped(it, now) }
        }.toMap()
    }

    fun parseDate(text: String): Instant? =
        runCatching { Instant.parse(text) }.getOrNull()
            ?: runCatching { OffsetDateTime.parse(text).toInstant() }.getOrNull()

    /**
     * iOS `KudosBackupSettings.apply(to:fromSync:archiveDate:)` for the settings this build owns.
     * A sync writes a value only when its stamp is newer than this device's; a value with no
     * stamp of its own is as old as the copy ([archiveDate]) and never beats a real edit here.
     * An explicit restore takes the file's values. Resets (absent with the sender's own stamp)
     * apply on both. Privacy gates are only ever tightened.
     */
    fun apply(
        store: SyncedSettingsStore,
        incoming: Incoming,
        fromSync: Boolean,
        archiveDate: Instant?,
        now: Instant
    ) {
        val localStamps = SyncedSettingsClock.noteLocalChanges(observedKeys, store, now)
        fun ownStamp(id: String): SyncedSettingsClock.Stamp? =
            incoming.modifiedAt[id]?.let { SyncedSettingsClock.Stamp(clamped(it, now), inferred = false) }
        fun stamp(id: String): SyncedSettingsClock.Stamp? = ownStamp(id)
            ?: if (fromSync) archiveDate?.let { SyncedSettingsClock.Stamp(clamped(it, now), inferred = true) } else null
        fun wins(id: String, incomingStamp: SyncedSettingsClock.Stamp?) =
            SyncedSettingsClock.incomingWins(localStamps[id], incomingStamp, fromSync)
        fun write(key: String, value: Any) {
            val incomingStamp = stamp(key)
            if (!wins(key, incomingStamp)) return
            store.put(key, value)
            SyncedSettingsClock.adopt(key, incomingStamp, store)
        }

        namedKeys.keys.forEach { key -> incoming.named[key]?.let { write(key, it) } }

        // M3: a restore may tighten a privacy gate, never loosen one, and tightening takes the
        // clock's verdict, so an older copy cannot switch back on a gate turned off here.
        fun tighten(key: String, incomingOn: Boolean, defaultOn: Boolean) {
            val stored = store[key] as? Boolean
            val local = stored ?: defaultOn
            if (incomingOn && !local) {
                val incomingStamp = stamp(key)
                if (!wins(key, incomingStamp)) return
                store.put(key, true)
                SyncedSettingsClock.adopt(key, incomingStamp, store)
            } else if (stored == null) {
                // A gate never set here takes the stricter of its default and the copy's value.
                // That came from the copy, so it is adopted, not stamped as an edit made here
                // (iOS stamps it at its next check; the effective value is the same either way).
                store.put(key, local || incomingOn)
                SyncedSettingsClock.adopt(key, null, store)
            }
        }
        tighten("confirmBeforeDelete", incoming.confirmBeforeDelete, defaultOn = true)
        tighten("hideMatureContent", incoming.hideMatureContent, defaultOn = true)
        tighten("requireBiometricToReveal", incoming.requireBiometricToReveal, defaultOn = false)
        // `hide` is stricter than `obscure`; anything else, unknown strings included, keeps the local mode.
        if (incoming.matureContentMode == MATURE_HIDE) {
            val incomingStamp = stamp(MATURE_MODE_KEY)
            if (store[MATURE_MODE_KEY] != MATURE_HIDE && wins(MATURE_MODE_KEY, incomingStamp)) {
                store.put(MATURE_MODE_KEY, MATURE_HIDE)
                SyncedSettingsClock.adopt(MATURE_MODE_KEY, incomingStamp, store)
            }
        }

        // Only keys this build holds, and only a value of the kind iOS gives the key.
        incoming.extras.forEach { (key, value) ->
            val extra = extraKeys[key] ?: return@forEach
            if (value.kind != extra.kind) return@forEach
            storedValue(value, extra)?.let { write(key, it) }
        }

        // A choice reset on another device arrives as a stamp with no value. It is removed here
        // only on the key's own real stamp, and the stamp is adopted even where the value was
        // never set here, so this device's next export carries the reset on.
        fun reset(key: String) {
            val own = ownStamp(key) ?: return
            if (!wins(key, own)) return
            store.remove(key)
            SyncedSettingsClock.adopt(key, own, store)
        }
        incoming.absentOptional.filter { it in optionalNamedKeys }.forEach(::reset)
        if (incoming.extrasIncomplete) return
        extraKeys.keys.filter { it !in incoming.extras }.forEach(::reset)
    }

    private const val MATURE_MODE_KEY = "matureContentMode"
    private const val MATURE_HIDE = "hide"

    /** An incoming extra in this build's storage type, or null when this build cannot hold it. */
    private fun storedValue(value: Value, extra: Extra): Any? = when (value) {
        is Value.Bool -> value.value.takeIf { extra.storage == Storage.BOOLEAN }
        is Value.Number -> when (extra.storage) {
            Storage.FLOAT -> value.value.toFloat()
            Storage.DOUBLE -> value.value
            Storage.INT -> value.value.toInt()
            else -> null
        }
        is Value.Text -> value.value.takeIf { extra.storage == Storage.STRING }
        // Kept as text only when the bytes are UTF-8, so they export back unchanged.
        is Value.Data -> if (extra.storage == Storage.STRING) strictUtf8(value.bytes) else null
        is Value.StringMap -> null
    }

    /** A stored value as iOS writes it in `extras`, or null when nothing (usable) is stored. */
    private fun exportValue(stored: Any?, extra: Extra): JsonElement? = when (extra.kind) {
        Kind.BOOL -> (stored as? Boolean)?.let(::JsonPrimitive)
        Kind.NUMBER -> when (stored) {
            // A Float exported as the decimal it prints as, so 1.05 goes out as 1.05, not 1.0499999523.
            is Float -> stored.takeIf { it.isFinite() }?.let { numberJson(it.toString().toDouble()) }
            is Double -> stored.takeIf { it.isFinite() }?.let(::numberJson)
            is Int -> JsonPrimitive(stored)
            is Long -> JsonPrimitive(stored)
            else -> null
        }
        Kind.STRING -> (stored as? String)?.let(::JsonPrimitive)
        Kind.DATA -> (stored as? String)?.let {
            JsonObject(mapOf("data" to JsonPrimitive(Base64.getEncoder().encodeToString(it.toByteArray(Charsets.UTF_8)))))
        }
    }

    /** A whole number as iOS's `JSONEncoder` writes a whole `Double` (`1`, not `1.0`). */
    fun numberJson(value: Double): JsonPrimitive =
        if (value == Math.rint(value) && kotlin.math.abs(value) < 1e15) JsonPrimitive(value.toLong()) else JsonPrimitive(value)

    private fun strictUtf8(bytes: ByteArray): String? = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()
    } catch (_: CharacterCodingException) {
        null
    }
}
