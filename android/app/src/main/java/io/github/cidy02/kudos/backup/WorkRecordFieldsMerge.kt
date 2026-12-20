package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.SavedWork
import java.math.BigDecimal
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull

/**
 * DATA-2: the backup and folder-sync rules for the typed work fields iOS carries and Android
 * stored nowhere: the reading-status group, `authorIdentitiesJSON`, `coverRecipeJSON`, the D3
 * chapter counts and unit, and the D8/D9 provenance. Mirrors iOS `KudosBackupService.apply`
 * (`Services/KudosBackup.swift`), `mergeProvenance`, `shouldApplyIncomingCover`,
 * `GeneratedCoverRecipe.pinnedAt` / `supportedPin` / `clampingFuturePinIfSupported` and
 * `SavedWork.validatedChapterWordCountsJSON` / `validatedWordUnitRaw`.
 *
 * Every rule here leaves a local value alone when the archive record omits the key.
 */
object WorkRecordFieldsMerge {

    /**
     * Returns [into] with the DATA-2 fields set from [local] and [archived] under iOS's rules.
     * [into] supplies every other field; its values for these fields are ignored.
     *
     * - [incomingWins]: iOS `isNewRecord || SyncMerge.shouldApplyIncoming(local, archive)`; true
     *   for a new row and for Replace Library.
     * - [replaces]: iOS `mode == .replaceLibrary`.
     */
    fun merge(
        into: SavedWork,
        local: SavedWork,
        archived: BackupWork,
        incomingWins: Boolean,
        replaces: Boolean,
        now: Instant = Instant.now()
    ): SavedWork {
        // iOS: "An archive that carries no opinion cannot overrule one the reader has expressed
        // here, however new that archive is." Each present key is adopted on a winning record; a
        // present null for either date clears it.
        val status = if (incomingWins) {
            local.copy(
                readingStatusRaw = archived.readingStatusRaw ?: local.readingStatusRaw,
                stopReasonRaw = archived.stopReasonRaw ?: local.stopReasonRaw,
                stopTag = archived.stopTag ?: local.stopTag,
                stopNote = archived.stopNote ?: local.stopNote,
                stackThreshold = archived.stackThreshold ?: local.stackThreshold,
                stackBaselineChapterCount = archived.stackBaselineChapterCount
                    ?: local.stackBaselineChapterCount,
                statusWasRecorded = archived.statusWasRecorded ?: local.statusWasRecorded,
                statusChangedAt = adoptedDate(archived.statusChangedAt, local.statusChangedAt, "work.statusChangedAt", now),
                stoppedAt = adoptedDate(archived.stoppedAt, local.stoppedAt, "work.stoppedAt", now)
            )
        } else {
            local
        }

        // X-2c: fill in, or newer wins; an absent or empty value never clears bylines learned here.
        val identities = archived.authorIdentitiesJSON
            ?.takeIf { it.isNotEmpty() && (incomingWins || local.authorIdentitiesJSON.isEmpty()) }
            ?: local.authorIdentitiesJSON

        // The pin has its own clock (`pinnedAt`); the work's clock plays no part.
        val cover = archived.coverRecipeJSON
            ?.takeIf { replaces || shouldApplyIncomingCover(local.coverRecipeJSON, it, now) }
            ?.let { clampingFuturePinIfSupported(it, now) }
            ?: local.coverRecipeJSON

        val counts = validatedChapterWordCountsJSON(archived.chapterWordCountsJSON)
            ?.takeIf { local.chapterWordCountsJSON.isEmpty() || replaces || incomingWins }
            ?: local.chapterWordCountsJSON
        val unit = validatedWordUnitRaw(archived.wordUnitRaw)
            ?.takeIf { local.wordUnitRaw.isEmpty() || replaces || incomingWins }
            ?: local.wordUnitRaw

        val provenance = mergeProvenance(local, archived, replaces, now)

        return into.copy(
            readingStatusRaw = status.readingStatusRaw,
            statusChangedAt = status.statusChangedAt,
            stoppedAt = status.stoppedAt,
            stopReasonRaw = status.stopReasonRaw,
            stopTag = status.stopTag,
            stopNote = status.stopNote,
            stackThreshold = status.stackThreshold,
            stackBaselineChapterCount = status.stackBaselineChapterCount,
            statusWasRecorded = status.statusWasRecorded,
            authorIdentitiesJSON = identities,
            coverRecipeJSON = cover,
            chapterWordCountsJSON = counts,
            wordUnitRaw = unit,
            importSourceRaw = provenance.importSourceRaw,
            importSourceSince = provenance.importSourceSince,
            kudosAtSave = provenance.kudosAtSave,
            hitsAtSave = provenance.hitsAtSave,
            bookmarksAtSave = provenance.bookmarksAtSave,
            statsSavedAt = provenance.statsSavedAt,
            ageDaysAtSave = provenance.ageDaysAtSave,
            fandomWorksAtSave = provenance.fandomWorksAtSave
        )
    }

    /**
     * iOS `mergeProvenance` (T-536 D8, D9): facts about when something first happened, so they
     * merge by their own meaning and never by the work's clock. The import source and the at-save
     * group are set once; Replace Library adopts the archive's when it carries one. Members of the
     * at-save group merge one by one, so a key the record omits never clears.
     */
    private fun mergeProvenance(
        local: SavedWork,
        archived: BackupWork,
        replaces: Boolean,
        now: Instant
    ): SavedWork {
        var work = local
        val raw = archived.importSourceRaw
        if (raw != null && raw.isNotEmpty() && (work.importSourceRaw == null || replaces)) {
            work = work.copy(
                importSourceRaw = raw,
                importSourceSince = parseArchiveDate(archived.importSourceSince, "work.importSourceSince", now)
                    ?: work.importSourceSince
            )
        }
        val savedAt = parseArchiveDate(archived.statsSavedAt, "work.statsSavedAt", now)
        if (savedAt != null && (work.statsSavedAt == null || replaces)) {
            work = work.copy(
                statsSavedAt = savedAt,
                kudosAtSave = archived.kudosAtSave ?: work.kudosAtSave,
                hitsAtSave = archived.hitsAtSave ?: work.hitsAtSave,
                bookmarksAtSave = archived.bookmarksAtSave ?: work.bookmarksAtSave,
                ageDaysAtSave = archived.ageDaysAtSave ?: work.ageDaysAtSave,
                fandomWorksAtSave = archived.fandomWorksAtSave ?: work.fandomWorksAtSave
            )
        }
        return work
    }

    /** The archive's EPUB was installed over this work's (iOS `restore`, after `replaceEPUB`). */
    fun afterEpubInstall(
        work: SavedWork,
        previousDigest: String,
        newDigest: String,
        archived: BackupWork?
    ): SavedWork {
        // iOS `replaceEPUB` stamps the digest of the bytes it wrote (DATA-7, X-2f).
        var result = clearCountsIfBytesChanged(work, previousDigest, newDigest)
            .let { if (newDigest.isEmpty()) it else it.copy(epubDigest = newDigest) }
        if (archived != null) {
            // iOS: "`replaceEPUB` clears derived chapter counts when EPUB bytes change; re-apply
            // any validated D3 fields from the matching incoming record."
            validatedChapterWordCountsJSON(archived.chapterWordCountsJSON)
                ?.let { result = result.copy(chapterWordCountsJSON = it) }
            validatedWordUnitRaw(archived.wordUnitRaw)?.let { result = result.copy(wordUnitRaw = it) }
        }
        return result
    }

    /**
     * iOS `ReadingQueueService.replaceEPUB`: counts measured from other bytes no longer describe
     * the file, so they go when a known digest changes.
     */
    fun clearCountsIfBytesChanged(work: SavedWork, previousDigest: String, newDigest: String): SavedWork =
        if (previousDigest.isNotEmpty() && newDigest.isNotEmpty() && newDigest != previousDigest) {
            work.copy(chapterWordCountsJSON = "", wordUnitRaw = "")
        } else {
            work
        }

    // MARK: - D3 validation

    /**
     * iOS `SavedWork.validatedChapterWordCountsJSON`: a non-empty JSON array of non-negative
     * integers, re-encoded compactly (`[1200,2300]`); anything else is `null`.
     */
    fun validatedChapterWordCountsJSON(json: String?): String? {
        if (json.isNullOrEmpty()) return null
        val array = runCatching { Json.parseToJsonElement(json) }.getOrNull() as? JsonArray ?: return null
        if (array.isEmpty()) return null
        val counts = array.map { element -> integralValue(element)?.takeIf { it >= 0 } ?: return null }
        return counts.joinToString(separator = ",", prefix = "[", postfix = "]")
    }

    /** iOS `SavedWork.validatedWordUnitRaw`: a `WordUnit` raw value, else `null`. */
    fun validatedWordUnitRaw(raw: String?): String? = raw?.takeIf { it in WORD_UNITS }

    private val WORD_UNITS = setOf("words", "characters")

    // MARK: - Cover pin

    /**
     * iOS `shouldApplyIncomingCover`. A newer `pinnedAt` wins. Two automatic pins (epoch 0) that this
     * build can read are ranked by fandom, closed ring, then length tier, and finally by their
     * strings, so every device settles on the same pin whatever the order of arrival.
     */
    fun shouldApplyIncomingCover(localJSON: String?, incomingJSON: String, now: Instant = Instant.now()): Boolean {
        if (localJSON == null) return true
        val localTime = pinnedAt(localJSON, now)
        val incomingTime = pinnedAt(incomingJSON, now)
        if (localTime == Instant.EPOCH && incomingTime == Instant.EPOCH) {
            val local = supportedPin(localJSON)
            val incoming = supportedPin(incomingJSON)
            if (local != null && incoming != null) {
                val rank = compareValuesBy(incoming, local, { if (it.fandom.isEmpty()) 0 else 1 },
                    { if (it.closedRing) 1 else 0 }, { it.tier })
                if (rank != 0) return rank > 0
                return compareByScalars(incomingJSON, localJSON) > 0
            }
        }
        return SyncMerge.shouldApplyIncoming(localTime, incomingTime)
    }

    /**
     * Swift's `String` `>` on the tie-break: Unicode scalar order, not Kotlin's UTF-16 unit order.
     * The two differ when one string has a character above U+FFFF where the other has one in
     * U+E000..U+FFFF, and then the two platforms would keep different pins. (Swift also compares
     * canonically equivalent strings as equal; pins are compared as written, so that is not ported.)
     */
    internal fun compareByScalars(a: String, b: String): Int {
        var i = 0
        var j = 0
        while (i < a.length && j < b.length) {
            val x = a.codePointAt(i)
            val y = b.codePointAt(j)
            if (x != y) return x.compareTo(y)
            i += Character.charCount(x)
            j += Character.charCount(y)
        }
        return (a.length - i).compareTo(b.length - j)
    }

    /**
     * iOS `GeneratedCoverRecipe.pinnedAt(in:)`: the recipe's `pinnedAt` seconds, clamped to
     * `now + 24h`; `null` when the JSON is not an object or the value is absent or not a number.
     */
    fun pinnedAt(json: String?, now: Instant = Instant.now()): Instant? {
        val obj = json?.let(::parseObject) ?: return null
        val seconds = double(obj["pinnedAt"])?.takeIf { it.isFinite() } ?: return null
        val ceiling = now.plus(BackupMergeService.FUTURE_CLOCK_SKEW)
        val time = instantOfSeconds(seconds) ?: return if (seconds > 0) ceiling else Instant.MIN
        return if (time.isAfter(ceiling)) ceiling else time
    }

    /**
     * iOS `GeneratedCoverRecipe.clampingFuturePinIfSupported`: a recipe this build can read whose
     * `pinnedAt` is beyond `now + 24h` has that one number rewritten to the ceiling; every other
     * byte stays. Recipes it cannot read pass through untouched.
     */
    fun clampingFuturePinIfSupported(json: String, now: Instant = Instant.now()): String {
        val pin = supportedPin(json) ?: return json
        val raw = pin.pinnedAt?.takeIf { it.isFinite() } ?: return json
        val ceiling = now.plus(BackupMergeService.FUTURE_CLOCK_SKEW).toEpochMilli() / 1000.0
        if (raw <= ceiling) return json
        val number = jsonNumber(ceiling)
        val match = PINNED_AT_NUMBER.find(json)
        if (match != null) return json.replaceRange(match.range, "\"pinnedAt\":$number")
        // iOS falls back to re-encoding the recipe with sorted keys.
        val obj = parseObject(json) ?: return json
        val clamped = obj.toMutableMap().apply { put("pinnedAt", JsonPrimitive(ceiling)) }
        return JsonObject(clamped.toSortedMap()).toString()
    }

    private val PINNED_AT_NUMBER = Regex("\"pinnedAt\"\\s*:\\s*-?(?:\\d+(?:\\.\\d*)?|\\.\\d+)(?:[eE][+-]?\\d+)?")

    /** The fields of a supported pin that the merge reads. */
    data class Pin(val pinnedAt: Double?, val fandom: String, val closedRing: Boolean, val tier: Int)

    /**
     * iOS `GeneratedCoverRecipe.supportedPin(in:)`: a renderer-1 recipe that decodes in full, is
     * drawable, and has no key this build does not know. Anything else is a newer schema that is
     * not this build's to rank or rewrite.
     */
    fun supportedPin(json: String): Pin? {
        val obj = parseObject(json) ?: return null
        if (!RECIPE_KEYS.containsAll(obj.keys)) return null
        val rendererVersion = int(obj["rendererVersion"]) ?: return null
        val salt = int(obj["salt"]) ?: return null
        val pinnedAtElement = obj["pinnedAt"]
        val pinnedAt = when {
            pinnedAtElement == null || pinnedAtElement is JsonNull -> null
            else -> double(pinnedAtElement) ?: return null
        }
        val hues = (obj["hues"] as? JsonArray)?.map { int(it) ?: return null } ?: return null
        double(obj["lightness"]) ?: return null
        val ground = int(obj["ground"]) ?: return null
        string(obj["motif"]) ?: return null
        val tier = int(obj["tier"]) ?: return null
        val closedRing = bool(obj["closedRing"]) ?: return null
        bool(obj["hasRing"]) ?: return null
        val placement = int(obj["placement"]) ?: return null
        int(obj["titleStyle"]) ?: return null
        listOf("rotation", "scale", "lineWidth", "opacity", "groundChroma").forEach { double(obj[it]) ?: return null }
        val shapeSeed = int(obj["shapeSeed"]) ?: return null
        listOf("title", "subtitle", "author").forEach { string(obj[it]) ?: return null }
        val fandom = string(obj["fandom"]) ?: return null
        int(obj["part"]) ?: return null
        if (ground !in 0L..4L || shapeSeed !in 0L..UInt.MAX_VALUE.toLong()) return null
        val drawable = hues.isNotEmpty() && tier in 0L..3L && placement in 0L..2L &&
            salt in 0L until Long.MAX_VALUE
        if (rendererVersion != 1L || !drawable) return null
        return Pin(pinnedAt = pinnedAt, fandom = fandom, closedRing = closedRing, tier = tier.toInt())
    }

    /** iOS `GeneratedCoverRecipe`'s coding keys. */
    private val RECIPE_KEYS = setOf(
        "rendererVersion", "salt", "pinnedAt", "hues", "lightness", "ground", "motif", "tier",
        "closedRing", "hasRing", "placement", "titleStyle", "rotation", "scale", "lineWidth",
        "opacity", "shapeSeed", "title", "subtitle", "author", "fandom", "part", "groundChroma"
    )

    private fun parseObject(json: String): JsonObject? =
        runCatching { Json.parseToJsonElement(json) }.getOrNull() as? JsonObject

    private fun number(element: JsonElement?): JsonPrimitive? =
        (element as? JsonPrimitive)?.takeUnless { it.isString || it is JsonNull || it.booleanOrNull != null }

    /** Swift `Int` decoding: an integral JSON number. */
    private fun int(element: JsonElement?): Long? = integralValue(element)

    private fun integralValue(element: JsonElement?): Long? {
        val primitive = number(element) ?: return null
        primitive.longOrNull?.let { return it }
        val value = primitive.doubleOrNull ?: return null
        if (!value.isFinite() || value != kotlin.math.floor(value)) return null
        if (value < Long.MIN_VALUE.toDouble() || value >= Long.MAX_VALUE.toDouble()) return null
        return value.toLong()
    }

    private fun double(element: JsonElement?): Double? = number(element)?.doubleOrNull

    private fun bool(element: JsonElement?): Boolean? =
        (element as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull

    private fun string(element: JsonElement?): String? =
        (element as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun instantOfSeconds(seconds: Double): Instant? = try {
        val whole = kotlin.math.floor(seconds)
        Instant.ofEpochSecond(whole.toLong(), ((seconds - whole) * 1_000_000_000).toLong())
    } catch (_: ArithmeticException) {
        null
    } catch (_: java.time.DateTimeException) {
        null
    }

    /** A plain decimal, as `JSONSerialization` writes a double (`1765843200.5`, `1765843200`). */
    private fun jsonNumber(value: Double): String = BigDecimal(value.toString()).stripTrailingZeros().toPlainString()

    // MARK: - Dates

    /**
     * iOS `KudosBackupWork`'s `Date??` keys on a winning record: absent keeps [local], a present
     * null clears, a date string is adopted clamped to `now + 24h`. Anything else fails the
     * import, as iOS's decoder does.
     */
    private fun adoptedDate(element: JsonElement?, local: Instant?, field: String, now: Instant): Instant? =
        when (element) {
            null -> local
            is JsonNull -> null
            is JsonPrimitive -> if (element.isString) {
                parseArchiveDate(element.content, field, now)
            } else {
                throw BackupError.InvalidDate(field, element.toString())
            }
            else -> throw BackupError.InvalidDate(field, element.toString())
        }

    /**
     * iOS's archive date strategy: ISO-8601 with or without fractional seconds, clamped to
     * `now + 24h` (`clampedArchiveDate`). Unparseable text fails the import, as on iOS. Unlike
     * [BackupValidator.parseInstant] a future date is clamped, not rejected, and is not clamped to
     * `exportedAt`: these are facts with their own meaning, not the record's sync clock.
     */
    fun parseArchiveDate(value: String?, field: String, now: Instant = Instant.now()): Instant? {
        value ?: return null
        val parsed = try {
            Instant.parse(value)
        } catch (_: DateTimeParseException) {
            try {
                OffsetDateTime.parse(value).toInstant()
            } catch (_: DateTimeParseException) {
                throw BackupError.InvalidDate(field, value)
            }
        }
        val ceiling = now.plus(BackupMergeService.FUTURE_CLOCK_SKEW)
        return if (parsed.isAfter(ceiling)) ceiling else parsed
    }

    /** Checks the DATA-2 dates of one record, so a bad one fails validation as it does on iOS. */
    fun validateDates(work: BackupWork, index: Int, now: Instant = Instant.now()) {
        listOf("statusChangedAt" to work.statusChangedAt, "stoppedAt" to work.stoppedAt).forEach { (key, element) ->
            when (element) {
                null, is JsonNull -> Unit
                is JsonPrimitive -> if (element.isString) {
                    parseArchiveDate(element.content, "works[$index].$key", now)
                } else {
                    throw BackupError.InvalidDate("works[$index].$key", element.toString())
                }
                else -> throw BackupError.InvalidDate("works[$index].$key", element.toString())
            }
        }
        parseArchiveDate(work.importSourceSince, "works[$index].importSourceSince", now)
        parseArchiveDate(work.statsSavedAt, "works[$index].statsSavedAt", now)
    }
}
