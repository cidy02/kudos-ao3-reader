package io.github.cidy02.kudos.data.local.entity

import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.ColumnInfo
import java.time.Instant

@Entity(
    tableName = "works",
    indices = [
        Index("sourceUrl"),
        Index("title"),
        Index("author")
    ]
)
data class WorkEntity(
    @PrimaryKey val id: String,
    val title: String,
    val author: String,
    val summary: String,
    val sourceUrl: String,
    val dateAdded: Instant,
    val downloadedAt: Instant? = null,
    val createdAt: Instant? = null,
    val isFavorite: Boolean = false,
    @ColumnInfo(name = "hasGivenKudos", defaultValue = "0") val hasGivenKudos: Boolean = false,
    val isSaved: Boolean = false,
    val isFinished: Boolean,
    val hasEpub: Boolean,
    @ColumnInfo(defaultValue = "0") val remoteEpubPending: Boolean = false,
    val isComplete: Boolean,
    val rating: String,
    val language: String,
    val wordCount: Int,
    val chapters: String,
    val kudos: Int,
    val seriesTitle: String,
    val seriesPosition: Int,
    val seriesUrl: String,
    val lastSpineIndex: Int,
    val lastScrollFraction: Double,
    val lastReadDate: Instant?,
    val workWarnings: List<String>,
    val workCategories: List<String>,
    val workTags: List<String>,
    val workFandoms: List<String>,
    val workCharacters: List<String>,
    val workRelationships: List<String>,
    val workFreeforms: List<String>,
    val workTagsFetched: Boolean,
    val readiumLocator: String?,
    val comments: Int?,
    val hits: Int?,
    val knownChapterCount: Int?,
    val lastUpdateCheck: Instant?,
    val lastModifiedAt: Instant? = null,
    val progressModifiedAt: Instant? = null,
    val ao3Unavailable: Boolean = false,
    val lastAvailabilityCheck: Instant? = null,
    val isDeleted: Boolean = false,
    val deletedAt: Instant? = null,
    val permanentDeletionScheduledAt: Instant? = null,
    val isQueuedForLater: Boolean = false,
    val searchText: String = "",
    val searchIndexVersion: Int = 0,

    val lastTagRefreshAttemptAt: Instant? = null,
    /**
     * Queue preservation state and cross-platform backup (see [io.github.cidy02.kudos.core.model.SavedWork]).
     * Nullable with no backfill — existing rows simply have no preservation history.
     * Statuses never authorize removing files or memberships.
     */
    val epubPreservationStatusRaw: String? = null,
    val metadataSyncStatusRaw: String? = null,
    val preservedAt: Instant? = null,
    val lastPreservationAttemptAt: Instant? = null,
    // v11 (Phase 2, iOS parity). Device-local or pass-through until each
    // behaviour is ported; see docs/android-port/LIVING-PROMPT.md §4 Phase 2.
    @ColumnInfo(defaultValue = "0") val keepInProgressOverride: Boolean = false,
    val hiddenFromHistoryAt: Instant? = null,
    /** T-347: when finishing freed this un-kept copy into Recently Deleted (60 days). */
    val freedAt: Instant? = null,
    @ColumnInfo(defaultValue = "") val datePublished: String = "",
    @ColumnInfo(defaultValue = "") val dateUpdated: String = "",
    val bookmarks: Int? = null,
    val ao3SeriesID: Int? = null,
    val ao3WorkID: Int? = null,
    val legacyReaderProgress: Double? = null,
    @ColumnInfo(defaultValue = "") val authorIdentitiesJSON: String = "",
    @ColumnInfo(defaultValue = "") val epubDigest: String = "",
    @ColumnInfo(defaultValue = "") val assetIdentifier: String = "",
    /** A-573 / T-573 per-work cover choice: `"embedded"`, `"generated"`, `"follow"`, or null (follow Settings). */
    val coverArtPreferenceRaw: String? = null,
    /** A-573 / T-573 per-field merge clock for [coverArtPreferenceRaw] (nullable INTEGER epoch millis). */
    val coverArtPreferenceChangedAt: Instant? = null,
    // v17 (DATA-2): iOS work fields carried through backup and folder sync. Additive with
    // defaults that match iOS's (`stackThreshold` 3); no backfill.
    @ColumnInfo(defaultValue = "") val readingStatusRaw: String = "",
    val statusChangedAt: Instant? = null,
    val stoppedAt: Instant? = null,
    @ColumnInfo(defaultValue = "") val stopReasonRaw: String = "",
    @ColumnInfo(defaultValue = "") val stopTag: String = "",
    @ColumnInfo(defaultValue = "") val stopNote: String = "",
    @ColumnInfo(defaultValue = "3") val stackThreshold: Int = 3,
    @ColumnInfo(defaultValue = "0") val stackBaselineChapterCount: Int = 0,
    @ColumnInfo(defaultValue = "0") val statusWasRecorded: Boolean = false,
    val coverRecipeJSON: String? = null,
    @ColumnInfo(defaultValue = "") val chapterWordCountsJSON: String = "",
    @ColumnInfo(defaultValue = "") val wordUnitRaw: String = "",
    val importSourceRaw: String? = null,
    val importSourceSince: Instant? = null,
    val kudosAtSave: Int? = null,
    val hitsAtSave: Int? = null,
    val bookmarksAtSave: Int? = null,
    val statsSavedAt: Instant? = null,
    val ageDaysAtSave: Int? = null,
    val fandomWorksAtSave: Int? = null
)
