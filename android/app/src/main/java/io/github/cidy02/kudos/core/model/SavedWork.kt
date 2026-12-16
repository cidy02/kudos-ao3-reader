package io.github.cidy02.kudos.core.model

import java.time.Instant
import java.util.UUID

data class SavedWork(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val author: String,
    val summary: String = "",
    val sourceUrl: String = "",
    val dateAdded: Instant = Instant.now(),
    /** Captured once when AO3 finishes downloading or when a file is imported. */
    val downloadedAt: Instant? = null,
    /** Apple sync creation clock; nullable for Android rows created before backup parity. */
    val createdAt: Instant? = null,
    val isFavorite: Boolean = false,
    val hasGivenKudos: Boolean = false,
    val isSaved: Boolean = false,
    /**
     * Added to a reading queue without being explicitly saved (iOS
     * `SavedWork.isQueuedForLater`). Kept distinct from [isSaved] so a
     * queue-only work stays out of Home/Library "saved" shelves until the
     * user explicitly saves or favorites it.
     */
    val isQueuedForLater: Boolean = false,
    val isFinished: Boolean = false,
    val hasEpub: Boolean = true,
    /** Device-local promise of an EPUB not yet received; never a manifest key. */
    val remoteEpubPending: Boolean = false,
    val isComplete: Boolean = false,
    val rating: String = "",
    val language: String = "",
    val wordCount: Int = 0,
    val chapters: String = "",
    val kudos: Int = 0,
    val seriesTitle: String = "",
    val seriesPosition: Int = 0,
    val seriesUrl: String = "",
    val lastSpineIndex: Int = 0,
    val lastScrollFraction: Double = 0.0,
    val lastReadDate: Instant? = null,
    val workWarnings: List<String> = emptyList(),
    val workCategories: List<String> = emptyList(),
    val workTags: List<String> = emptyList(),
    val workFandoms: List<String> = emptyList(),
    val workCharacters: List<String> = emptyList(),
    val workRelationships: List<String> = emptyList(),
    val workFreeforms: List<String> = emptyList(),
    val workTagsFetched: Boolean = false,
    val readiumLocator: String? = null,
    val comments: Int? = null,
    val hits: Int? = null,
    val knownChapterCount: Int? = null,
    val lastUpdateCheck: Instant? = null,
    /** Sync LWW metadata (Apple `lastModifiedAt`). Defaults to [dateAdded]. */
    val lastModifiedAt: Instant? = null,
    /** Progress LWW clock (Apple `progressModifiedAt`). Falls back to [lastReadDate]. */
    val progressModifiedAt: Instant? = null,
    val ao3Unavailable: Boolean = false,
    val lastAvailabilityCheck: Instant? = null,
    /** Soft-delete / Recently Deleted (Apple `isPendingDeletion`). */
    val isDeleted: Boolean = false,
    val deletedAt: Instant? = null,
    val permanentDeletionScheduledAt: Instant? = null,
    /**
     * Derived, normalized search blob (title/author/tags/…). Not source of truth —
     * rebuilt from fields via [io.github.cidy02.kudos.works.WorkSearchIndex].
     * Excluded from backup export (rebuilt on restore/launch).
     */
    val searchText: String = "",
    /** Stamp for [io.github.cidy02.kudos.works.WorkSearchIndex.currentVersion]; 0 = never indexed. */
    val searchIndexVersion: Int = 0,
    val lastTagRefreshAttemptAt: Instant? = null,
    /**
     * EPUB preservation state shared with cross-platform backup (iOS
     * `SavedWork.epubPreservationStatusRaw` / `preservedAt` /
     * `lastPreservationAttemptAt`).
     *
     * Queue normalization reconciles these fields against memberships and the local file;
     * explicit preservation attempts also stamp them.
     * Never use a failed/cancelled status to remove an EPUB or a membership.
     */
    val epubPreservationStatusRaw: String? = null,
    val metadataSyncStatusRaw: String? = null,
    val preservedAt: Instant? = null,
    val lastPreservationAttemptAt: Instant? = null,
    // v11 iOS-parity fields (see WorkEntity).
    val keepInProgressOverride: Boolean = false,
    val hiddenFromHistoryAt: Instant? = null,
    val freedAt: Instant? = null,
    val datePublished: String = "",
    val dateUpdated: String = "",
    val bookmarks: Int? = null,
    val ao3SeriesID: Int? = null,
    val ao3WorkID: Int? = null,
    val legacyReaderProgress: Double? = null,
    val authorIdentitiesJSON: String = "",
    val epubDigest: String = "",
    val assetIdentifier: String = "",
    /** Repository-derived; queue nil means on, collection nil means off, matching iOS. */
    val isKeptOffline: Boolean = false,
    /** First active keep-offline queue or collection, for the `.keptBy` action. */
    val keptOfflineBy: String? = null,
    /** Repository-derived from the shared AO3 identity matcher. Local imports have no AO3 id. */
    val hasAo3WorkId: Boolean = sourceUrl.isNotBlank(),
    /**
     * Per-work cover choice (iOS `SavedWork.coverArtPreferenceRaw`): `"embedded"`, `"generated"`,
     * `"follow"` (explicit reset after a choice), or `null` (follow Settings). Unknown strings
     * stay intact and resolve as Follow Settings.
     */
    val coverArtPreferenceRaw: String? = null,
    /**
     * Per-field merge clock for [coverArtPreferenceRaw] (iOS `SavedWork.coverArtPreferenceChangedAt`).
     * Updated on reader cover-choice edits only to `min(max(now, previous + 2 ms), now + maxFutureSkew)`
     * (healing stamps already past the cap) without moving [lastModifiedAt]; reading, refreshing,
     * or favouriting never touches it.
     */
    val coverArtPreferenceChangedAt: Instant? = null,
    // DATA-2: the iOS `SavedWork` fields Android stores and carries through backup and folder sync
    // (`docs/DATA_AND_PERSISTENCE_INVARIANTS.md`, "Insights data snapshots and status",
    // "Insights D3/D4", "Insights D7 to D9"). Feature areas read and write them; the backup merge
    // rules live in [io.github.cidy02.kudos.backup.WorkRecordFieldsMerge].
    /**
     * iOS `SavedWork.readingStatusRaw`: `"reading"`, `"onHold"`, `"stacking"`, `"stopped"`, or
     * empty for a derived status. Unknown values are kept as written.
     */
    val readingStatusRaw: String = "",
    val statusChangedAt: Instant? = null,
    val stoppedAt: Instant? = null,
    val stopReasonRaw: String = "",
    val stopTag: String = "",
    val stopNote: String = "",
    val stackThreshold: Int = DEFAULT_STACK_THRESHOLD,
    val stackBaselineChapterCount: Int = 0,
    /** iOS `statusWasRecorded`: a recorded default status, as opposed to one never recorded. */
    val statusWasRecorded: Boolean = false,
    /**
     * iOS `coverRecipeJSON`: the pinned generated cover, raw JSON with its own `pinnedAt` clock.
     * Stored and carried as written; Android does not draw or rewrite pins yet.
     */
    val coverRecipeJSON: String? = null,
    /** iOS D3 `chapterWordCountsJSON`: a JSON `[Int]` of chapter-prose counts, empty until measured. */
    val chapterWordCountsJSON: String = "",
    /** iOS D3 `wordUnitRaw`: `"words"` or `"characters"`, empty until recorded. */
    val wordUnitRaw: String = "",
    /** iOS D8 `importSourceRaw` (`WorkImportSource`): set once, never replaced by a refresh or restore. */
    val importSourceRaw: String? = null,
    val importSourceSince: Instant? = null,
    /** iOS D9 at-save group: AO3's figures when the work was first saved. Set once. */
    val kudosAtSave: Int? = null,
    val hitsAtSave: Int? = null,
    val bookmarksAtSave: Int? = null,
    val statsSavedAt: Instant? = null,
    val ageDaysAtSave: Int? = null,
    val fandomWorksAtSave: Int? = null
) {
    /**
     * iOS `SavedWork.hasRecordedStatus`: a status was recorded on some device. Only then does the
     * backup carry the status keys (every one of them, defaults and cleared dates included).
     */
    val hasRecordedStatus: Boolean
        get() = statusWasRecorded || readingStatusRaw.isNotEmpty() || statusChangedAt != null ||
            stoppedAt != null || stopReasonRaw.isNotEmpty() || stopTag.isNotEmpty() ||
            stopNote.isNotEmpty() || stackThreshold != DEFAULT_STACK_THRESHOLD || stackBaselineChapterCount != 0

    /** iOS WorkOriginTests: unavailable metadata is not evidence that a local copy exists. */
    val preservationBadge: String?
        get() = if (!ao3Unavailable) null else if (hasEpub) "Last Copy" else "Unavailable"

    /** Non-AO3 imports have no declared unfinished status in the existing format. */
    val knownCompletion: Boolean?
        get() = if (isComplete) true
        else if (io.github.cidy02.kudos.works.WorkIdentityIndex.ao3WorkId(this) != null) false
        else null

    /** iOS `SavedWork.isDownloaded`: a file on-device that the reader chose to keep. */
    val isDownloaded: Boolean
        get() = WorkDownloadSemantics.isDownloaded(
            hasEpub = hasEpub,
            isSaved = isSaved,
            isKeptOffline = isKeptOffline,
            hasAo3WorkId = hasAo3WorkId
        )

    /** Last-copy and local-import protection stays independent of the Downloaded label. */
    val isProtected: Boolean
        get() = isSaved || isFavorite || isKeptOffline || !hasAo3WorkId || ao3Unavailable

    /**
     * iOS `SavedWork.needsAO3Refresh`: whether one AO3 read would still add what the Library's
     * filters and cards use. Never for a work gone from AO3, and not twice in 24 hours (every
     * attempt is stamped, so a locked work does not cost a read each time the Library opens).
     */
    fun needsAO3Refresh(now: Instant): Boolean {
        if (ao3Unavailable) return false
        val attempt = lastTagRefreshAttemptAt
        if (attempt != null && java.time.Duration.between(attempt, now) < java.time.Duration.ofHours(24)) return false
        val hasCategorizedTags = workFandoms.isNotEmpty() || workCharacters.isNotEmpty() ||
            workRelationships.isNotEmpty() || workFreeforms.isNotEmpty()
        val missingCardStats = workWarnings.isEmpty() && workCategories.isEmpty() &&
            language.isEmpty() && wordCount == 0
        val source = sourceUrl.lowercase()
        val hasAo3Source = ao3WorkID != null || source.contains("archiveofourown.org") || source.contains("ao3.org")
        return !workTagsFetched || !hasCategorizedTags || missingCardStats || chapters.isEmpty() ||
            (authorIdentitiesJSON.isEmpty() && hasAo3Source)
    }

    /** iOS `SavedWork.isQueueOnlyWork`: queued but not otherwise protected. */
    val isQueueOnlyWork: Boolean
        get() = isQueuedForLater && !isSaved && !isFavorite

    val hasStartedReading: Boolean
        get() = lastReadDate != null ||
            !readiumLocator.isNullOrBlank() ||
            lastSpineIndex > 0 ||
            lastScrollFraction > 0.0

    val isInProgress: Boolean
        get() = hasEpub && !isFinished && hasStartedReading

    /**
     * Posted-chapter count parsed from the `chapters` stats string ("5/10" → 5, "3" → 3).
     * Mirrors Apple `SavedWork.postedChapterCount`.
     */
    val postedChapterCount: Int
        get() = chapters
            .substringBefore('/')
            .trim()
            .toIntOrNull()
            ?: 0

    /**
     * AO3 has new chapters the user hasn't seen (live posted count exceeds the
     * baseline). Drives Home → Recently Updated. Mirrors Apple `SavedWork.hasUpdate`
     * with nullable Android [knownChapterCount].
     */
    val hasUpdate: Boolean
        get() {
            val known = knownChapterCount ?: return false
            return known > 0 && postedChapterCount > known
        }

    /** Effective record modification time for LWW flag/metadata merge. */
    val effectiveLastModifiedAt: Instant
        get() = lastModifiedAt ?: dateAdded

    /** Effective progress modification time for LWW progress merge. */
    val effectiveProgressModifiedAt: Instant?
        get() = progressModifiedAt ?: lastReadDate

    companion object {
        /** iOS `SavedWork.stackThreshold` default. */
        const val DEFAULT_STACK_THRESHOLD = 3
    }
}
