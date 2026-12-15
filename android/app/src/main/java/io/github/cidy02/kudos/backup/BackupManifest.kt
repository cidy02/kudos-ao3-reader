package io.github.cidy02.kudos.backup

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.nullable
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject

@Serializable
data class KudosBackupManifest(
    val version: Int,
    val exportedAt: String,
    val works: List<BackupWork> = emptyList(),
    val bookmarks: List<BackupBookmark> = emptyList(),
    val fonts: List<BackupFont> = emptyList(),
    val settings: BackupSettingsPayload = BackupSettingsPayload(),
    val exportedBy: BackupExportedBy? = null,
    // For Replace, null leaves this kind alone and an empty array clears it.
    // BackupLibrarySnapshot.toV2Manifest supplies an array for every kind on export.
    val collections: List<BackupCollection>? = null,
    val savedSearches: List<BackupSavedSearch>? = null,
    /** Apple v3+ reading queues — decoded and applied by [io.github.cidy02.kudos.backup.BackupMergeService]. */
    val readingQueues: List<BackupReadingQueue>? = null,
    val readingQueueMemberships: List<BackupReadingQueueMembership>? = null,
    /** Apple v8+ in-book annotations — decoded and applied by [io.github.cidy02.kudos.backup.BackupMergeService]. */
    val annotations: List<BackupAnnotation>? = null,
    val readingSessions: List<BackupReadingSession>? = null,
    val readingFavorites: List<BackupReadingFavorite>? = null,
    val fandomReadWatermarks: List<BackupFandomReadWatermark>? = null,
    /** Apple sync tombstones — decoded so we do not fail on v5+ archives. */
    val tombstones: List<BackupTombstone> = emptyList(),
    /**
     * Apple `insightsEventTombstones`: deletion markers for `chapterUpdateEvent` and
     * `ownAO3ActionEvent`, kept out of [tombstones] so older importers never meet those
     * kinds. Omitted when empty, as iOS writes it. Kept and re-emitted, never applied (DATA-1).
     */
    val insightsEventTombstones: List<BackupTombstone>? = null,
    val pronunciations: io.github.cidy02.kudos.reader.speech.PronunciationCorrections =
        io.github.cidy02.kudos.reader.speech.PronunciationCorrections()
)

@Serializable
data class BackupExportedBy(
    val app: String = "Kudos",
    val platform: String,
    val appVersion: String,
    val schemaVersion: Int = 1
)

@Serializable
data class BackupWork(
    val id: String,
    val title: String = "",
    val author: String = "",
    val summary: String = "",
    @SerialName("sourceURL") val sourceURL: String = "",
    val dateAdded: String = "",
    val downloadedAt: String? = null,
    val isFavorite: Boolean = false,
    val hasGivenKudos: Boolean = false,
    val isSaved: Boolean = false,
    val isFinished: Boolean = false,
    @SerialName("hasEPUB") val hasEPUB: Boolean = false,
    val isComplete: Boolean = false,
    val rating: String = "",
    val language: String = "",
    val wordCount: Int = 0,
    val chapters: String = "",
    val kudos: Int = 0,
    val workWarnings: List<String> = emptyList(),
    val workCategories: List<String> = emptyList(),
    val seriesTitle: String = "",
    val seriesPosition: Int = 0,
    @SerialName("seriesURL") val seriesURL: String = "",
    val lastSpineIndex: Int = 0,
    val lastScrollFraction: Double = 0.0,
    val workTags: List<String> = emptyList(),
    val workFandoms: List<String> = emptyList(),
    val workCharacters: List<String> = emptyList(),
    val workRelationships: List<String> = emptyList(),
    val workFreeforms: List<String> = emptyList(),
    val workTagsFetched: Boolean = false,
    val userTags: List<String> = emptyList(),
    val lastReadDate: String? = null,
    val readiumLocator: String? = null,
    val readiumLocatorPlatform: String? = null,
    val readiumLocatorEngine: String? = null,
    val readiumLocatorVersion: String? = null,
    val comments: Int? = null,
    val hits: Int? = null,
    val knownChapterCount: Int? = null,
    val lastUpdateCheck: String? = null,
    @SerialName("collectionIDs") val collectionIDs: List<String> = emptyList(),
    // Apple v5–v8 optional work fields (ignored for local model until ported).
    val createdAt: String? = null,
    val lastModifiedAt: String? = null,
    val deletedAt: String? = null,
    val isDeleted: Boolean? = null,
    val permanentDeletionScheduledAt: String? = null,
    val assetIdentifier: String? = null,
    val datePublished: String? = null,
    val dateUpdated: String? = null,
    val ao3SeriesID: Int? = null,
    val progressModifiedAt: String? = null,
    val ao3Unavailable: Boolean? = null,
    val isQueuedForLater: Boolean? = null,
    val epubPreservationStatusRaw: String? = null,
    val metadataSyncStatusRaw: String? = null,
    val preservedAt: String? = null,
    val lastPreservationAttemptAt: String? = null,
    val lastAvailabilityCheck: String? = null,
    val ao3WorkID: Int? = null,
    val keepInProgressOverride: Boolean? = null,
    val bookmarks: Int? = null,
    val epubDigest: String? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val legacyReaderProgress: JsonElement? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val hiddenFromHistoryAt: JsonElement? = null,
    /** Additive v8 per-work cover preference (`"embedded"`, `"generated"`, `"follow"`, or unknown passthrough). Absent = nil. */
    val coverArtPreference: String? = null,
    /** Additive v8 ISO-8601 merge stamp for [coverArtPreference]. Absent = nil. */
    val coverArtPreferenceChangedAt: String? = null
)

@Serializable
data class BackupBookmark(
    val title: String,
    val urlString: String,
    val dateAdded: String,
    val id: String? = null
)

@Serializable
data class BackupFont(
    val name: String,
    val fileName: String,
    val dateAdded: String
)

@Serializable
data class BackupCollection(
    val id: String,
    val name: String,
    val dateAdded: String,
    @SerialName("workIDs") val workIDs: List<String> = emptyList(),
    val description: String? = null,
    val sortOrder: Int? = null,
    val createdAt: String? = null,
    val lastModifiedAt: String? = null,
    val deletedAt: String? = null,
    val isDeleted: Boolean? = null,
    val permanentDeletionScheduledAt: String? = null,
    val syncStatusRaw: String? = null,
    val hue: Double? = null,
    val colorHex: String? = null,
    val keepsWorksOffline: Boolean? = null,
    val showsOnHome: Boolean? = null,
    val workOrderRaw: String? = null
)

@Serializable
data class BackupSavedSearch(
    val id: String,
    val name: String,
    val dateAdded: String,
    val filters: JsonObject = buildJsonObject {}
)

@Serializable
data class BackupReadingQueue(
    val id: String,
    val name: String = "",
    val kindRaw: String = "",
    val sortOrder: Int = 0,
    val dateCreated: String = "",
    val dateUpdated: String = "",
    val lastMembershipChangedAt: String? = null,
    val deletedAt: String? = null,
    val isDeleted: Boolean? = null,
    val permanentDeletionScheduledAt: String? = null,
    val hue: Double? = null,
    val colorHex: String? = null,
    val tagNames: List<String>? = null,
    val isPinned: Boolean? = null,
    val keepsWorksOffline: Boolean? = null,
    val notes: String? = null
)

@Serializable
data class BackupReadingSession(
    val id: String,
    @SerialName("workID") val workID: String = "",
    @SerialName("ao3WorkID") val ao3WorkID: Int? = null,
    @SerialName("sourceURL") val sourceURL: String = "",
    val workTitle: String = "",
    val startedAt: String = "",
    val endedAt: String = "",
    val durationSeconds: Double = 0.0,
    val tzOffsetSeconds: Int? = null,
    val startProgress: Double? = null,
    val startSpineIndex: Int? = null,
    val modeRaw: String? = null,
    val playbackRate: Double? = null,
    val activeSeconds: Double? = null,
    @SerialName("deviceID") val deviceID: String? = null,
    val rulesVersion: Int? = null,
    val lastSpineIndex: Int = 0,
    val chapterTitle: String = "",
    val endingProgress: Double = 0.0,
    val wordCount: Int = 0,
    val chapterCountAtVisit: Int = 0,
    val didFinish: Boolean = false,
    val lastModifiedAt: String = ""
)

@Serializable
data class BackupReadingFavorite(
    val id: String,
    val kindRaw: String = "work",
    val targetKey: String = "",
    val displayName: String = "",
    val createdAt: String = "",
    val lastModifiedAt: String = ""
)

@Serializable
data class BackupFandomReadWatermark(
    val id: String,
    val fandomName: String = "",
    val lastVisitedAt: String = "",
    @SerialName("newestWorkIDSeen") val newestWorkIDSeen: Int? = null,
    val newestWorkTitleSeen: String = "",
    val lastModifiedAt: String = ""
)

@Serializable
data class BackupReadingQueueMembership(
    val id: String,
    val queueID: String,
    val workID: String,
    val queuedAt: String = "",
    val lastModifiedAt: String? = null,
    val sortOrderInQueue: Int = 0,
    val note: String = ""
)

/** Apple v8 in-book annotation transport. */
@Serializable
data class BackupAnnotation(
    val id: String,
    val workID: String,
    val kindRaw: String = "bookmark",
    val colorRaw: String = "",
    val locatorString: String = "",
    val selectedText: String = "",
    val note: String = "",
    val progression: Double = 0.0,
    val spineIndex: Int = 0,
    val chapterTitle: String = "",
    val createdAt: String = "",
    val lastModifiedAt: String? = null,
    val deletedAt: String? = null,
    val isPendingDeletion: Boolean = false
)

@Serializable
data class BackupTombstone(
    val id: String,
    val recordID: String,
    val recordTypeRaw: String = "",
    val createdAt: String = "",
    val lastModifiedAt: String = "",
    val sourceURL: String = "",
    val ao3WorkID: Int? = null,
    val deletedOnDeviceID: String = "",
    val deletionReason: String = "",
    val signerPublicKey: String = "",
    val signature: String = ""
)

@Serializable
data class BackupSettingsPayload(
    val readerFontID: String = "system",
    val readerMode: String = "scroll",
    val readerTwoPage: Boolean = false,
    val readerCustomize: Boolean = false,
    val readerBoldText: Boolean = false,
    val readerFontPt: Double = 18.0,
    val readerLineHeight: Double = 1.65,
    val readerLetterSpacing: Double = 0.0,
    val readerWordSpacing: Double = 0.0,
    val readerMargin: Double = 28.0,
    val readerJustify: Boolean = false,
    val confirmBeforeDelete: Boolean = true,
    val hideMatureContent: Boolean = true,
    val matureContentMode: String = "obscure",
    val requireBiometricToReveal: Boolean = false,
    val appTheme: String = "light",
    val readerTheme: String = "light",
    val matchAppReaderTheme: Boolean = true,
    val accentColorHex: String? = null,
    val workSymbolPlacement: String? = null,
    val autoPreserveSmallSeriesOnSaveForLater: Boolean = false,
    val autoPreserveSeriesWorkThreshold: Int = 5,
    /** iOS `libraryPageArrangement`: kept as raw JSON so an unknown shelf id survives a round trip. */
    val libraryPageArrangement: JsonElement? = null,
    /** iOS `useEmbeddedCoverArt`: absent in older archives so restore leaves local preference untouched. */
    val useEmbeddedCoverArt: Boolean? = null,
    /**
     * iOS `modifiedAt` (T-541): when each setting last changed on the writing device, by key
     * (or `["key","entry"]` for one entry of a map setting). Raw JSON: read entry by entry
     * (`SyncedSettings.decodeStamps`), so one unreadable stamp drops only itself.
     */
    val modifiedAt: JsonElement? = null,
    /**
     * iOS `extras` (T-541): every other setting, by its `UserDefaults` key. Raw JSON, read entry
     * by entry; an explicit `null` is kept apart from an absent key because iOS then resets nothing.
     */
    @Serializable(with = PresentNullJsonSerializer::class) val extras: JsonElement? = null
)

/**
 * iOS's `Double??` / `Date??` keys: a missing key leaves the local value, an
 * explicit `null` clears it. A plain `JsonElement?` decodes both as Kotlin null;
 * a nullable descriptor hands the null to this serializer instead, which keeps
 * it as [JsonNull]. Kotlin null (missing) is still omitted on export.
 */
internal object PresentNullJsonSerializer : KSerializer<JsonElement?> {
    override val descriptor: SerialDescriptor = JsonElement.serializer().descriptor.nullable

    override fun deserialize(decoder: Decoder): JsonElement? = (decoder as JsonDecoder).decodeJsonElement()

    override fun serialize(encoder: Encoder, value: JsonElement?) {
        (encoder as JsonEncoder).encodeJsonElement(value ?: JsonNull)
    }
}
