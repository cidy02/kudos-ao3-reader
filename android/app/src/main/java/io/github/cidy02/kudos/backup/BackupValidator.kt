package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.AppThemeSetting
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.ReaderFontCatalog
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.core.model.ReaderThemeSetting
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import java.time.temporal.ChronoUnit
import kotlinx.serialization.SerializationException
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

object BackupValidator {
    // Derived from the enums / catalog so allowlists cannot drift from storage
    // strings (the previous hand-maintained appThemes set omitted "oled").
    private val readerModes = ReaderMode.entries.map { it.storageValue }.toSet()
    private val readerThemes = ReaderThemeSetting.entries.map { it.storageValue }.toSet()
    private val appThemes = AppThemeSetting.entries.map { it.storageValue }.toSet()
    private val matureModes = MatureContentMode.entries.map { it.storageValue }.toSet()
    private val builtInFontIds = ReaderFontCatalog.builtInIds

    fun decodeManifest(bytes: ByteArray): KudosBackupManifest = decodeManifestWithRaw(bytes).first

    /**
     * The validated manifest and the raw JSON object it came from (null when the bytes are not an
     * object). One parse feeds both: a second parse is a second tree and a second String of the
     * whole file.
     */
    fun decodeManifestWithRaw(bytes: ByteArray): Pair<KudosBackupManifest, JsonObject?> {
        if (bytes.size > BackupLimits.manifestReadLimit()) {
            throw BackupError.EntryTooLarge(BackupPaths.MANIFEST)
        }

        // DATA-8 second review: a manifest under the device budget can still exhaust the heap once it is a
        // tree. Running out is reported as "too large", never as a crash, and never as a silently dropped
        // raw tree (which would lose the unknown keys the next export carries forward).
        return try {
            decodeManifestWithRawUnbounded(bytes)
        } catch (_: OutOfMemoryError) {
            throw BackupError.EntryTooLarge(BackupPaths.MANIFEST)
        }
    }

    private fun decodeManifestWithRawUnbounded(bytes: ByteArray): Pair<KudosBackupManifest, JsonObject?> {
        val raw = parseJsonObjectOrNull(bytes, rethrowOutOfMemory = true)
        val manifest = try {
            if (raw != null) {
                BackupJson.decodeFromJsonElement(
                    KudosBackupManifest.serializer(),
                    sanitizeCoverChoiceForDecode(raw)
                )
            } else {
                BackupJson.decodeFromString<KudosBackupManifest>(bytes.toString(Charsets.UTF_8))
            }
        } catch (error: SerializationException) {
            throw BackupError.InvalidJson(error)
        } catch (error: IllegalArgumentException) {
            throw BackupError.InvalidJson(error)
        }

        return validateManifest(manifest) to raw
    }

    /**
     * Malformed `works[*].coverArtPreference` (non-string JSON such as `42`, `true`, `{}` or `[]`),
     * `works[*].coverArtPreferenceChangedAt` (non-string or unparseable date), and
     * `settings.useEmbeddedCoverArt` (non-boolean JSON, including `"true"`/`"false"` strings,
     * numbers, objects, or arrays) decode as absent (`null`) instead of coercing primitives under
     * `isLenient` or rejecting the whole manifest.
     * Mirrors iOS `try? container.decodeIfPresent(...)` in `KudosBackupWork` / `KudosBackupSettings`.
     */
    private fun sanitizeCoverChoiceForDecode(raw: JsonObject): JsonObject {
        var sanitized = raw

        val works = raw["works"] as? JsonArray
        if (works != null) {
            var worksChanged = false
            val cleaned = works.map { element ->
                val obj = element as? JsonObject ?: return@map element
                val pref = obj["coverArtPreference"]
                val stamp = obj["coverArtPreferenceChangedAt"]
                val badPref = pref != null && (pref !is JsonPrimitive || !pref.isString)
                val badStamp = stamp != null && (
                    stamp !is JsonPrimitive ||
                        !stamp.isString ||
                        parseClampedOptionalInstant(stamp.content) == null
                    )
                if (!badPref && !badStamp) {
                    element
                } else {
                    worksChanged = true
                    JsonObject(
                        obj.filterKeys { key ->
                            !(key == "coverArtPreference" && badPref) &&
                                !(key == "coverArtPreferenceChangedAt" && badStamp)
                        }
                    )
                }
            }
            if (worksChanged) {
                sanitized = JsonObject(sanitized + ("works" to JsonArray(cleaned)))
            }
        }

        val settings = sanitized["settings"] as? JsonObject
        val useEmbedded = settings?.get("useEmbeddedCoverArt")
        val badUseEmbedded = useEmbedded != null && (
            useEmbedded !is JsonPrimitive ||
                useEmbedded.isString ||
                useEmbedded.booleanOrNull == null
            )
        if (settings != null && badUseEmbedded) {
            val cleanedSettings = JsonObject(settings.filterKeys { it != "useEmbeddedCoverArt" })
            sanitized = JsonObject(sanitized + ("settings" to cleanedSettings))
        }

        return sanitized
    }

    fun validateManifest(
        manifest: KudosBackupManifest,
        now: Instant = Instant.now()
    ): KudosBackupManifest {
        if (!BackupVersion.isSupported(manifest.version)) {
            throw BackupError.UnsupportedVersion(manifest.version)
        }
        // Some Apple archives use fractional-second ISO8601; tolerate empty only
        // for unit fixtures that skip the field (coerceInputValues).
        // Parse exportedAt first so every other archive clock can be clamped
        // to it (a forged "just now" / future lastModifiedAt cannot outrank
        // later genuine backups).
        val exportedAt = if (manifest.exportedAt.isNotBlank()) {
            parseInstant(manifest.exportedAt, "exportedAt", now = now)
        } else {
            null
        }

        val workIds = mutableSetOf<String>()
        val works = manifest.works.mapIndexed { index, work ->
            // Soft-deleted Apple works still decode; skip applying hard-deleted ones
            // is handled at merge time. Keep them in the validated list for EPUB map.
            val id = BackupPaths.canonicalUuid(work.id, "works[$index].id")
            if (!workIds.add(id)) throw BackupError.InvalidPackage("Duplicate work id: $id")
            if (work.dateAdded.isNotBlank()) {
                parseInstant(work.dateAdded, "works[$index].dateAdded", exportedAt, now)
            }
            work.lastModifiedAt?.takeIf { it.isNotBlank() }
                ?.let { parseInstant(it, "works[$index].lastModifiedAt", exportedAt, now) }
            work.lastReadDate?.takeIf { it.isNotBlank() }
                ?.let { parseInstant(it, "works[$index].lastReadDate", exportedAt, now) }
            work.lastUpdateCheck?.takeIf { it.isNotBlank() }
                ?.let { parseInstant(it, "works[$index].lastUpdateCheck", exportedAt, now) }
            work.progressModifiedAt?.takeIf { it.isNotBlank() }
                ?.let { parseInstant(it, "works[$index].progressModifiedAt", exportedAt, now) }
            WorkRecordFieldsMerge.validateDates(work, index, now)
            if (work.lastSpineIndex < 0) {
                throw BackupError.InvalidPackage("lastSpineIndex must be non-negative for work $id.")
            }
            if (work.lastScrollFraction !in 0.0..1.0) {
                throw BackupError.InvalidPackage("lastScrollFraction must be between 0 and 1 for work $id.")
            }
            if (work.wordCount < 0 || work.kudos < 0 || work.seriesPosition < 0) {
                throw BackupError.InvalidPackage("Work counters must be non-negative for work $id.")
            }
            if ((work.comments ?: 0) < 0 || (work.hits ?: 0) < 0 || (work.knownChapterCount ?: 0) < 0) {
                throw BackupError.InvalidPackage("v2 work counters must be non-negative for work $id.")
            }

            work.copy(
                id = id,
                collectionIDs = work.collectionIDs.mapIndexed { collectionIndex, collectionId ->
                    BackupPaths.canonicalUuid(collectionId, "works[$index].collectionIDs[$collectionIndex]")
                }
            )
        }

        val bookmarks = manifest.bookmarks.mapIndexed { index, bookmark ->
            if (bookmark.urlString.isBlank()) {
                throw BackupError.InvalidPackage("Bookmark urlString must not be blank.")
            }
            parseInstant(bookmark.dateAdded, "bookmarks[$index].dateAdded", exportedAt, now)
            bookmark
        }

        val fontNames = mutableSetOf<String>()
        val fonts = manifest.fonts.mapIndexed { index, font ->
            BackupPaths.requireSafeFontFileName(font.fileName)
            if (!fontNames.add(BackupPaths.fontFileNameKey(font.fileName))) {
                throw BackupError.InvalidPackage("Duplicate font file name: ${font.fileName}")
            }
            parseInstant(font.dateAdded, "fonts[$index].dateAdded", exportedAt, now)
            font
        }

        val collectionIds = mutableSetOf<String>()
        val collections = manifest.collections?.mapIndexed { index, collection ->
            val id = BackupPaths.canonicalUuid(collection.id, "collections[$index].id")
            if (!collectionIds.add(id)) {
                throw BackupError.InvalidPackage("Duplicate collection id: $id")
            }
            parseInstant(collection.dateAdded, "collections[$index].dateAdded", exportedAt, now)
            collection.lastModifiedAt?.takeIf { it.isNotBlank() }
                ?.let { parseInstant(it, "collections[$index].lastModifiedAt", exportedAt, now) }
            collection.copy(
                id = id,
                workIDs = collection.workIDs.mapIndexed { workIndex, workId ->
                    BackupPaths.canonicalUuid(workId, "collections[$index].workIDs[$workIndex]")
                }
            )
        }

        val savedSearchIds = mutableSetOf<String>()
        val savedSearches = manifest.savedSearches?.mapIndexed { index, savedSearch ->
            val id = BackupPaths.canonicalUuid(savedSearch.id, "savedSearches[$index].id")
            if (!savedSearchIds.add(id)) {
                throw BackupError.InvalidPackage("Duplicate saved search id: $id")
            }
            parseInstant(savedSearch.dateAdded, "savedSearches[$index].dateAdded", exportedAt, now)
            savedSearch.copy(id = id)
        }

        // Queues/annotations/tombstones are applied by BackupMergeService; carry
        // them through here unchanged so re-export doesn't drop anything.
        // DATA-3: followed tags, tag aliases and insights events are checked as iOS decodes them.
        // DATA-4: so are the queue sources, membership origins and the other new record dates.
        return QueueAndSessionRecords.validate(
            TagAndInsightsRecords.validate(
                manifest.copy(
                    works = works,
                    bookmarks = bookmarks,
                    fonts = fonts,
                    collections = collections,
                    savedSearches = savedSearches
                ),
                now
            ),
            now
        )
    }

    /**
     * Parse an archive timestamp.
     *
     * A value more than 24h in the future is **rejected** (not clamped to
     * `now + 24h`). Clamping would let a 2099 clock become "just now + 24h"
     * and win every later LWW comparison. Clock skew between the user's own
     * devices is the only reason a future date is allowed at all.
     *
     * When [exportedAt] is present, the result is also `min(parsed, exportedAt)`
     * so a forged "just now" timestamp inside an older snapshot cannot outrank
     * a later genuine backup.
     */
    fun parseInstant(
        value: String,
        field: String,
        exportedAt: Instant? = null,
        now: Instant = Instant.now()
    ): Instant {
        val parsed = try {
            Instant.parse(value)
        } catch (_: DateTimeParseException) {
            try {
                OffsetDateTime.parse(value).toInstant()
            } catch (_: DateTimeParseException) {
                throw BackupError.InvalidDate(field, value)
            }
        }
        val maxAllowed = now.plus(24, ChronoUnit.HOURS)
        if (parsed.isAfter(maxAllowed)) {
            throw BackupError.InvalidDate(field, value)
        }
        return if (exportedAt != null && parsed.isAfter(exportedAt)) exportedAt else parsed
    }

    fun parseNullableInstant(
        value: String?,
        field: String,
        exportedAt: Instant? = null,
        now: Instant = Instant.now()
    ): Instant? {
        return value?.let { parseInstant(it, field, exportedAt, now) }
    }

    /**
     * Lenient ISO-8601 parse clamped to `now + BackupMergeService.FUTURE_CLOCK_SKEW` (matching iOS
     * `clampedArchiveDate` + `try? decodeIfPresent` for `coverArtPreferenceChangedAt`). Does not
     * clamp down to `exportedAt`, so a monotonic per-field stamp written under small clock skew
     * survives export/re-export; blank or malformed values yield `null` without rejecting the manifest.
     */
    fun parseClampedOptionalInstant(
        value: String?,
        now: Instant = Instant.now()
    ): Instant? {
        val trimmed = value?.takeIf { it.isNotBlank() } ?: return null
        val parsed = try {
            Instant.parse(trimmed)
        } catch (_: DateTimeParseException) {
            try {
                OffsetDateTime.parse(trimmed).toInstant()
            } catch (_: DateTimeParseException) {
                return null
            }
        }
        val maxAllowed = now.plus(BackupMergeService.FUTURE_CLOCK_SKEW)
        return if (parsed.isAfter(maxAllowed)) maxAllowed else parsed
    }

    /**
     * Lead L-2. `Instant.now()` can carry sub-millisecond precision, and
     * `Instant.toString()` then emits six or nine fractional digits. Apple's
     * ISO-8601 decoder accepts at most three, and a single unparseable date
     * aborts the **entire** import — so one microsecond-precision clock would
     * make every Android-written archive unreadable on iOS.
     *
     * Truncating here is one call and costs nothing: millisecond precision is
     * already all the merge rules compare on (`KudosTypeConverters` stores
     * epoch-millis), so no conflict resolution changes.
     */
    /**
     * Always three fractional digits, as iOS writes them ("2023-11-14T22:13:20.000Z").
     * `Instant.toString()` drops a zero fraction, so the same instant read the same
     * but did not round-trip byte-for-byte between the apps.
     */
    fun formatInstant(instant: Instant): String = BACKUP_INSTANT_FORMAT.format(instant.truncatedTo(ChronoUnit.MILLIS))

    private val BACKUP_INSTANT_FORMAT: java.time.format.DateTimeFormatter =
        java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(java.time.ZoneOffset.UTC)
    private val accentPattern = Regex("^#[0-9A-Fa-f]{6}$")

    fun normalizeSettings(
        settings: BackupSettingsPayload,
        availableFontFileNames: Set<String>
    ): BackupSettingsPayload {
        val defaults = BackupSettingsPayload()
        return settings.copy(
            readerFontID = normalizeReaderFontId(settings.readerFontID, availableFontFileNames),
            readerMode = settings.readerMode.takeIf { it in readerModes } ?: defaults.readerMode,
            readerFontPt = settings.readerFontPt.takeIfFiniteIn(12.0, 34.0) ?: defaults.readerFontPt,
            readerLineHeight = settings.readerLineHeight.takeIfFiniteIn(1.2, 2.4)
                ?: defaults.readerLineHeight,
            readerLetterSpacing = settings.readerLetterSpacing.takeIfFiniteIn(-0.03, 0.12)
                ?: defaults.readerLetterSpacing,
            readerWordSpacing = settings.readerWordSpacing.takeIfFiniteIn(0.0, 0.6)
                ?: defaults.readerWordSpacing,
            readerMargin = settings.readerMargin.takeIfFiniteIn(8.0, 64.0) ?: defaults.readerMargin,
            matureContentMode = settings.matureContentMode.takeIf { it in matureModes }
                ?: defaults.matureContentMode,
            appTheme = settings.appTheme.takeIf { it in appThemes } ?: defaults.appTheme,
            readerTheme = settings.readerTheme.takeIf { it in readerThemes } ?: defaults.readerTheme,
            accentColorHex = settings.accentColorHex?.trim()?.takeIf { accentPattern.matches(it) }
        )
    }

    private fun normalizeReaderFontId(
        readerFontId: String,
        availableFontFileNames: Set<String>
    ): String {
        if (readerFontId in builtInFontIds) return readerFontId
        if (!readerFontId.startsWith("custom:")) return "system"

        val fileName = readerFontId.removePrefix("custom:")
        return if (
            BackupPaths.isSafeFontFileName(fileName) &&
            fileName in availableFontFileNames
        ) {
            readerFontId
        } else {
            "system"
        }
    }

    private fun Double.takeIfFiniteIn(start: Double, endInclusive: Double): Double? {
        return takeIf { it.isFinite() && it >= start && it <= endInclusive }
    }
}
