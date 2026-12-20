package io.github.cidy02.kudos.backup

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.nullable
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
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
    /**
     * DATA-3, iOS `followedTags` / `tagAliases`: omitted when empty, as iOS writes them, so an
     * absent key is "an older writer" and leaves local rows alone.
     */
    val followedTags: List<BackupFollowedTag>? = null,
    val tagAliases: List<BackupTagAlias>? = null,
    /**
     * DATA-3, iOS `chapterUpdateEvents` / `ownAO3ActionEvents`: always written, `[]` included.
     * Absent means an older writer; an explicit empty array is a snapshot with none (Replace).
     */
    val chapterUpdateEvents: List<BackupChapterUpdateEvent>? = null,
    val ownAO3ActionEvents: List<BackupOwnAO3ActionEvent>? = null,
    /** Apple sync tombstones — decoded so we do not fail on v5+ archives. */
    val tombstones: List<BackupTombstone> = emptyList(),
    /**
     * Apple `insightsEventTombstones`: deletion markers for `chapterUpdateEvent` and
     * `ownAO3ActionEvent`, kept out of [tombstones] so older importers never meet those
     * kinds. Omitted when empty, as iOS writes it. Applied to the insights events (DATA-3).
     */
    val insightsEventTombstones: List<BackupTombstone>? = null,
    val pronunciations: io.github.cidy02.kudos.reader.speech.PronunciationCorrections =
        io.github.cidy02.kudos.reader.speech.PronunciationCorrections(),
    /**
     * DATA-6, iOS `writingRecovery`: the editor's recovery copies, omitted when there are none.
     * Applied in every mode, adding or replacing only with a newer save of the same session, never
     * removing by absence ([BackupRecoveryCopies]). iOS's `documents` stays an unknown key here: it
     * rides the pass-through, folded by newer file ([foldNamedFiles]).
     */
    @Serializable(with = BackupRecoveryCopyListSerializer::class)
    val writingRecovery: List<BackupRecoveryCopy>? = null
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
    val coverArtPreferenceChangedAt: String? = null,
    // DATA-2: iOS `KudosBackupWork` keys (additive on v8). Every one is optional and an absent key
    // never clears a local value; [WorkRecordFieldsMerge] holds the per-field rules.
    /**
     * iOS T-534 reading status. Written only for a work whose status was recorded
     * ([io.github.cidy02.kudos.core.model.SavedWork.hasRecordedStatus]), and then every key,
     * defaults included. [statusChangedAt] and [stoppedAt] are then always present, a cleared date
     * as JSON null (iOS `Date??`), which clears the value on a winning record.
     */
    val readingStatusRaw: String? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val statusChangedAt: JsonElement? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val stoppedAt: JsonElement? = null,
    val stopReasonRaw: String? = null,
    val stopTag: String? = null,
    val stopNote: String? = null,
    val stackThreshold: Int? = null,
    val stackBaselineChapterCount: Int? = null,
    val statusWasRecorded: Boolean? = null,
    /** iOS T-541 AO3 byline identities; omitted when empty. A malformed value decodes as absent (iOS `try?`). */
    @Serializable(with = LenientOptionalStringSerializer::class) val authorIdentitiesJSON: String? = null,
    /** iOS pinned cover recipe (raw JSON, own `pinnedAt` clock); omitted when the work has none. */
    val coverRecipeJSON: String? = null,
    /** iOS D3 chapter counts (a JSON `[Int]`) and their unit; omitted when empty. */
    val chapterWordCountsJSON: String? = null,
    val wordUnitRaw: String? = null,
    /** iOS D8/D9 provenance; each key written only when recorded. */
    val importSourceRaw: String? = null,
    val importSourceSince: String? = null,
    val kudosAtSave: Int? = null,
    val hitsAtSave: Int? = null,
    val bookmarksAtSave: Int? = null,
    val statsSavedAt: String? = null,
    val ageDaysAtSave: Int? = null,
    val fandomWorksAtSave: Int? = null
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
    val workOrderRaw: String? = null,
    /** DATA-4, iOS T-541: when a work last joined or left the shelf. Nil from an older archive. */
    val lastMembershipChangedAt: String? = null
)

@Serializable
data class BackupSavedSearch(
    val id: String,
    val name: String,
    val dateAdded: String,
    val filters: JsonObject = buildJsonObject {},
    /** DATA-4, iOS `KudosBackupSavedSearch.lastOpenedAt`; omitted when never opened. */
    val lastOpenedAt: String? = null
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
    val notes: String? = null,
    /**
     * DATA-4, iOS T-533 smart-queue rules: one JSON string, omitted when the queue has none or
     * its kind does not use rules. An absent key never clears stored rules.
     */
    val smartRulesJSON: String? = null,
    /** DATA-4, iOS saved-search sources and their clock; omitted when never recorded. */
    val searchSources: List<BackupQueueSearchLink>? = null,
    val searchSourcesModifiedAt: String? = null,
    /** DATA-4, iOS T-530 author/series/tag sources (and unknown kinds, verbatim) and their clock. */
    val sources: List<BackupQueueSource>? = null,
    val sourcesModifiedAt: String? = null
)

/** iOS `KudosBackupQueueSearchLink` (synthesized `Codable`: `searchID` required). */
@Serializable
data class BackupQueueSearchLink(
    @SerialName("searchID") val searchID: String,
    val lastCheckedAt: String? = null,
    val newResultCount: Int? = null
)

/**
 * iOS `KudosBackupQueueSource`. Every key this build does not know is kept in [unknownFields]
 * and written back after the known ones, sorted, as iOS does, so a newer build's source kind
 * survives a round trip through Android.
 */
@Serializable(with = BackupQueueSourceSerializer::class)
data class BackupQueueSource(
    val id: String,
    val kindRaw: String = "",
    val targetKey: String = "",
    val displayName: String? = null,
    val subtitle: String? = null,
    val authorUsername: String? = null,
    val authorPseud: String? = null,
    val ao3SeriesID: Int? = null,
    val tagName: String? = null,
    val tagCategoryRaw: String? = null,
    val urlString: String? = null,
    val dateAdded: String? = null,
    val lastOpenedAt: String? = null,
    val lastCheckedAt: String? = null,
    val newResultCount: Int? = null,
    val unknownFields: JsonObject? = null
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
    val lastModifiedAt: String = "",
    /**
     * DATA-4, iOS metadata snapshot (T-536): every key written only when the sitting recorded a
     * snapshot (`metadataSnapshotRecorded`). [ao3SeriesID] and [publishedYear] are iOS `Int??`:
     * then always present, a missing value as JSON null.
     */
    val fandoms: List<String>? = null,
    val relationships: List<String>? = null,
    val characters: List<String>? = null,
    val freeformTags: List<String>? = null,
    val rating: String? = null,
    val warnings: List<String>? = null,
    val categories: List<String>? = null,
    val authorAccounts: List<String>? = null,
    val language: String? = null,
    val isCompleteAtVisit: Boolean? = null,
    val metadataSnapshotRecorded: Boolean? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val ao3SeriesID: JsonElement? = null,
    val seriesPosition: Int? = null,
    @Serializable(with = PresentNullJsonSerializer::class) val publishedYear: JsonElement? = null,
    /** DATA-4, iOS D7 chapter timing: omitted when the sitting recorded no chapter signal. */
    val chapterSecondsJSON: String? = null,
    val chapterWordsJSON: String? = null,
    val skimmedChaptersJSON: String? = null,
    val skimmedStoryChaptersJSON: String? = null,
    val reachedStoryChaptersJSON: String? = null,
    val endedAtChapterEnd: Boolean? = null,
    val peekedAtEnding: Boolean? = null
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

/**
 * iOS `KudosBackupFollowedTag`. Optional values are omitted until a feed check or an edit sets
 * them; a missing switch reads as iOS's default. Dates use iOS's archive strategy
 * ([WorkRecordFieldsMerge.parseArchiveDate]).
 */
@Serializable
data class BackupFollowedTag(
    val id: String,
    @SerialName("ao3TagID") val ao3TagID: Int = 0,
    val name: String = "",
    val tagCategoryRaw: String? = null,
    @SerialName("tagURLString") val tagURLString: String? = null,
    val showOnHome: Boolean = true,
    val completeOnly: Boolean = false,
    val hideExplicit: Boolean = false,
    val followedAt: String? = null,
    val lastCheckedAt: String? = null,
    @SerialName("lastSeenWorkID") val lastSeenWorkID: Int? = null,
    val lastSeenPublishedAt: String? = null,
    @SerialName("seenWorkIDs") val seenWorkIDs: List<Int>? = null,
    val lastModifiedAt: String? = null
)

/** iOS `KudosBackupTagAlias`. `parentFandoms` is omitted when there are none. */
@Serializable
data class BackupTagAlias(
    val id: String,
    val name: String = "",
    val canonicalName: String = "",
    val kindRaw: String = "freeform",
    val parentFandoms: List<String>? = null,
    val learnedAt: String? = null,
    val lastModifiedAt: String? = null
)

/**
 * iOS `ChapterUpdateObservation` as Swift's synthesized `Codable` writes it: no `id` (it is
 * derived), every non-optional member required, `workID` and `postedDate` omitted when nil.
 */
@Serializable
data class BackupChapterUpdateEvent(
    @SerialName("workID") val workID: String? = null,
    @SerialName("ao3WorkID") val ao3WorkID: Int,
    val previousChapterCount: Int,
    val chapterCount: Int,
    val detectedAt: String,
    val postedDate: String? = null,
    val lastModifiedAt: String
)

/** iOS `OwnAO3ActionObservation` (synthesized `Codable`, no `id`). */
@Serializable
data class BackupOwnAO3ActionEvent(
    @SerialName("ao3WorkID") val ao3WorkID: Int,
    val account: String,
    val kindRaw: String,
    val bookmarkIsPrivate: Boolean? = null,
    val lastModifiedAt: String
)

@Serializable
data class BackupReadingQueueMembership(
    val id: String,
    val queueID: String,
    val workID: String,
    val queuedAt: String = "",
    val lastModifiedAt: String? = null,
    val sortOrderInQueue: Int = 0,
    val note: String = "",
    /**
     * DATA-4, iOS: omitted for an unrecorded `inLine` membership, so older archives stay
     * byte-identical; `stateWasRecorded` tells an explicit sort into `inLine` from a writer
     * that dropped the key.
     */
    val stateRaw: String? = null,
    val stateWasRecorded: Boolean? = null,
    val originKindRaw: String? = null,
    @SerialName("originSearchID") val originSearchID: String? = null,
    val originLabel: String? = null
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
     * iOS `readerPageTurn` (T-541, READ-10): the raw stored page-turn string, absent when never
     * chosen. Raw JSON because iOS decodes it with `try?`: a value that is not a string reads as
     * absent there instead of failing the whole settings object.
     */
    val readerPageTurn: JsonElement? = null,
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

/**
 * An optional string that decodes as absent when the JSON holds anything but a string (iOS
 * `try? container.decodeIfPresent(String.self, ...)`), so one malformed value does not reject the
 * archive. Encodes as a plain string.
 */
internal object LenientOptionalStringSerializer : KSerializer<String?> {
    override val descriptor: SerialDescriptor = String.serializer().descriptor.nullable

    override fun deserialize(decoder: Decoder): String? =
        ((decoder as JsonDecoder).decodeJsonElement() as? JsonPrimitive)?.takeIf { it.isString }?.content

    override fun serialize(encoder: Encoder, value: String?) {
        (encoder as JsonEncoder).encodeJsonElement(value?.let { JsonPrimitive(it) } ?: JsonNull)
    }
}
