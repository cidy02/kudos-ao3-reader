package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.BackupSettings as CoreBackupSettings
import io.github.cidy02.kudos.core.model.Bookmark
import io.github.cidy02.kudos.core.model.CustomFont
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.entity.ChapterUpdateEventEntity
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.OwnAO3ActionEventEntity
import io.github.cidy02.kudos.data.local.entity.QueueSourceEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.ReadingFavoriteEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import java.time.Instant
import kotlinx.serialization.json.JsonObject

data class KudosBackupPackage(
    val manifest: KudosBackupManifest,
    val epubFilesByWorkId: Map<String, ByteArray> = emptyMap(),
    val fontFilesByFileName: Map<String, ByteArray> = emptyMap(),
    /** `Originals/` by file name, as iOS names them: `<work>.<ext>` and `<work>.conversion.json`. */
    val originalFilesByName: Map<String, ByteArray> = emptyMap(),
    /** Raw JSON of `manifest.json` from an imported package so re-exports keep unknown fields. */
    val rawManifestJson: JsonObject? = null,
    val unreadableOriginalIds: Set<String> = emptySet()
)

data class BackupLibrarySnapshot(
    val works: List<SavedWork> = emptyList(),
    val userTagsByWorkId: Map<String, List<String>> = emptyMap(),
    val bookmarks: List<Bookmark> = emptyList(),
    val fonts: List<CustomFont> = emptyList(),
    val collections: List<WorkCollection> = emptyList(),
    val savedSearches: List<SavedSearch> = emptyList(),
    val settings: CoreBackupSettings = CoreBackupSettings(),
    val epubWorkIds: Set<String> = works
        .filter { it.hasEpub }
        .map { BackupPaths.normalizeIdForComparison(it.id) }
        .toSet(),
    val fontFilesByFileName: Map<String, ByteArray> = emptyMap(),
    /** Device-local apply context; not serialized. */
    val originalWorkIds: Set<String> = emptySet(),
    val conversionRecordWorkIds: Set<String> = emptySet(),
    val tombstones: List<SyncTombstone> = emptyList(),
    val readingQueues: List<ReadingQueue> = emptyList(),
    val readingQueueMemberships: List<ReadingQueueMembership> = emptyList(),
    val annotations: List<ReadingAnnotation> = emptyList(),
    val readingSessions: List<ReadingSessionEntity> = emptyList(),
    val readingFavorites: List<ReadingFavoriteEntity> = emptyList(),
    val fandomReadWatermarks: List<FandomReadWatermarkEntity> = emptyList(),
    /** DATA-3. Saved series are device-local and never part of a snapshot. */
    val followedTags: List<FollowedTagEntity> = emptyList(),
    val tagAliases: List<TagAliasEntity> = emptyList(),
    val chapterUpdateEvents: List<ChapterUpdateEventEntity> = emptyList(),
    val ownAO3ActionEvents: List<OwnAO3ActionEventEntity> = emptyList(),
    /** DATA-4: every queue's sources (saved-search links and author/series/tag/unknown kinds). */
    val queueSources: List<QueueSourceEntity> = emptyList(),
    val queueTagNamesByQueueId: Map<String, List<String>> = emptyMap(),
    val pronunciations: io.github.cidy02.kudos.reader.speech.PronunciationCorrections =
        io.github.cidy02.kudos.reader.speech.PronunciationCorrections(),
    /** Local capture warning only; never serialized into the manifest. */
    val pronunciationsUnreadable: Boolean = false,
    /** DATA-6: this device's writing recovery copies (iOS `KudosBackupRecoveryCopy.capture`). */
    val writingRecovery: List<BackupRecoveryCopy> = emptyList()
)

enum class BackupImportMode {
    /**
     * Folder-sync / default. LWW-update overlap. Do not adopt unsigned tombstones.
     * Does not delete works omitted from the snapshot.
     */
    RECONCILE,

    /** File Merge: add works not already present. Keep local overlap untouched. */
    MERGE,

    /**
     * This device's library becomes the snapshot. Fonts, appearance, and login stay.
     * Does not persist the file's unsigned tombstones or mint new ones for removals.
     */
    REPLACE_LIBRARY
}

data class BackupImportPreview(
    val localWorkCount: Int,
    val fileWorkCount: Int,
    val willAdd: Int,
    val willRemove: Int,
    val inBoth: Int,
    /**
     * iOS `hasAnythingReplaceWouldRemove`. Saved for Later does not count: that
     * queue always exists, so counting it would offer Replace on an empty library.
     */
    val hasReplaceableRecords: Boolean = false
) {
    val isLibraryEmpty: Boolean get() = localWorkCount == 0

    /** iOS `backupIsMuchSmaller`: a large removal, not merely a smaller file. */
    val isMuchSmallerThanLibrary: Boolean
        get() = willRemove >= 20 && willRemove >= willAdd * 10
}

data class BackupRestoreSummary(
    val worksCreated: Int = 0,
    val worksUpdated: Int = 0,
    val worksSuppressed: Int = 0,
    val worksRemoved: Int = 0,
    val bookmarksCreated: Int = 0,
    val bookmarksUpdated: Int = 0,
    val fontsCreated: Int = 0,
    val fontsUpdated: Int = 0,
    val collectionsCreated: Int = 0,
    val collectionsUpdated: Int = 0,
    val savedSearchesCreated: Int = 0,
    val savedSearchesUpdated: Int = 0,
    val queuesCreated: Int = 0,
    val queuesUpdated: Int = 0,
    val membershipsCreated: Int = 0,
    val membershipsUpdated: Int = 0,
    val membershipsSuppressed: Int = 0,
    val annotationsCreated: Int = 0,
    val annotationsUpdated: Int = 0,
    val annotationsSuppressed: Int = 0,
    /** Apply-time conflicts; not part of the backup manifest. */
    val concurrentRowsChanged: Int = 0,
    /** Clockless, equal-clock or progress conflict: the archive value was deferred. */
    val concurrentRowsDeferred: Int = 0,
    /** Library import succeeded, but the separate corrections file could not be saved. */
    val pronunciationsRestoreFailed: Boolean = false,
    val pronunciationsUnreadable: Boolean = false,
    /** The library committed, but extra iOS data (the opaque manifest overlay) could not be kept. */
    val opaqueDataNotSaved: Boolean = false,
    /**
     * Archived works this restore kept (iOS `restoredWorksByArchivedID.count`).
     * A tombstone that suppressed the work is not included. Created plus updated
     * undercounts a File Merge, which leaves an existing live work's fields alone.
     */
    val worksRestored: Int = 0,
    /**
     * The manifest said `hasEPUB` and no readable bytes arrived, and this device
     * has no file. Unreadable bytes are a different count: they are refused
     * without claiming the promise was absent.
     */
    val worksMissingPromisedEPUB: Int = 0,
    /** New queue snapshots older than a local deletion (iOS `suppressedQueues`). */
    val suppressedQueues: Int = 0,
    /** New queue snapshots newer than a local deletion (iOS `revivedQueues`). */
    val revivedQueues: Int = 0,
    /** Tombstone present, clock missing (iOS `ambiguousQueueConflicts`). */
    val ambiguousQueueConflicts: Int = 0,
    val failedOriginalIds: Set<String> = emptySet()
)

data class BackupMergeResult(
    val snapshot: BackupLibrarySnapshot,
    val summary: BackupRestoreSummary,
    /** In-memory apply context only; never serialized into the backup. */
    val capturedSnapshot: BackupLibrarySnapshot,
    val sourceManifest: KudosBackupManifest,
    val mergedAt: Instant,
    /** Preserve the sync batch's existing final-batch normalization decision. */
    val normalizeQueuePreservationForApply: Boolean = true,
    /** IDs minted by this Replace's omissions, excluding local and adopted archive deletions. */
    val replaceOmissionTombstoneIds: Set<String> = emptySet(),
    /** Deduplicates a held-back row and its assets in the import's item count. */
    val deferredRecordKeysForApply: Set<String> = emptySet(),
    val epubFilesToWriteByWorkId: Map<String, ByteArray> = emptyMap(),
    /** Clock of the archive entry that supplied each planned EPUB; apply context only. */
    val epubIncomingModifiedAtByWorkId: Map<String, Instant?> = emptyMap(),
    val fontFilesToWriteByFileName: Map<String, ByteArray> = emptyMap(),
    val mode: BackupImportMode = BackupImportMode.RECONCILE,
    /** Verified-but-untrusted-signer tombstone ids from this merge — count-only badge source. */
    val unknownSignerTombstoneIds: Set<String> = emptySet(),
    /** Ids adopted this run (signer now trusted) — clears matching pending ids. */
    val adoptedIncomingTombstoneIds: Set<String> = emptySet(),
    /** Captured rows explicitly swept by merge; later-created searches are never candidates. */
    val removedSavedSearches: List<SavedSearch> = emptyList(),
    /** Replace omissions from the captured snapshot, never an apply-time database sweep. */
    val removedBookmarks: List<Bookmark> = emptyList(),
    val removedCollections: List<WorkCollection> = emptyList(),
    val removedReadingQueues: List<ReadingQueue> = emptyList(),
    val removedAnnotations: List<ReadingAnnotation> = emptyList(),
    val removedReadingSessions: List<ReadingSessionEntity> = emptyList(),
    val removedReadingFavorites: List<ReadingFavoriteEntity> = emptyList(),
    val removedFandomReadWatermarks: List<FandomReadWatermarkEntity> = emptyList(),
    val removedFollowedTags: List<FollowedTagEntity> = emptyList(),
    val removedTagAliases: List<TagAliasEntity> = emptyList(),
    val removedChapterUpdateEvents: List<ChapterUpdateEventEntity> = emptyList(),
    val removedOwnAO3ActionEvents: List<OwnAO3ActionEventEntity> = emptyList(),
    /** DATA-4: captured queue sources this merge dropped (removed, swept or tombstoned). */
    val removedQueueSources: List<QueueSourceEntity> = emptyList(),
    /**
     * The archive's work id to the id of the work it became here, for every work this merge
     * brought in or matched (iOS `restoredWorksByArchivedID`). A work a tombstone suppressed is
     * not in it. Both lowercase.
     */
    val workIdRemap: Map<String, String> = emptyMap()
)
