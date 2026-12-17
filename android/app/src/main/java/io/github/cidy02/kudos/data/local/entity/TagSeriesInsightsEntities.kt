package io.github.cidy02.kudos.data.local.entity

import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import io.github.cidy02.kudos.core.model.FollowedTagRules
import io.github.cidy02.kudos.core.model.SavedSeriesRules
import io.github.cidy02.kudos.core.model.TagAliasKind
import java.time.Instant

/**
 * iOS `FollowedTag` (Models/FollowedTag.swift): a tag followed through AO3's public
 * `/tags/:id/feed.atom`. Synced through backup and folder sync (`followedTags`), at most
 * [FollowedTagRules.MAX_FOLLOWED_COUNT] rows.
 */
@Entity(tableName = "followed_tags", indices = [Index("ao3TagID")])
data class FollowedTagEntity(
    @PrimaryKey val id: String,
    /** AO3's numeric `Tag.id`, used in `/tags/<id>/feed.atom`. */
    val ao3TagID: Int,
    val name: String,
    val tagCategoryRaw: String? = null,
    val tagURLString: String? = null,
    val showOnHome: Boolean = true,
    val completeOnly: Boolean = false,
    val hideExplicit: Boolean = false,
    val followedAt: Instant,
    /** Stamped on every check attempt, failed ones too. */
    val lastCheckedAt: Instant? = null,
    val lastSeenWorkID: Int? = null,
    val lastSeenPublishedAt: Instant? = null,
    /** Plain comma-separated work IDs seen in earlier checks, at most 100 ([FollowedTagRules]). */
    val seenWorkIDsRaw: String? = null,
    val lastModifiedAt: Instant
) {
    val seenWorkIDs: List<Int> get() = FollowedTagRules.decodeSeenWorkIDs(seenWorkIDsRaw)

    fun withSeenWorkIDs(ids: List<Int>): FollowedTagEntity =
        copy(seenWorkIDsRaw = FollowedTagRules.encodeSeenWorkIDs(ids))
}

/**
 * iOS `TagAlias` (Models/TagAlias.swift): a canonical AO3 tag name learned passively from a
 * redirect. One row per (`kindRaw`, `name`); synced as `tagAliases`.
 */
@Entity(tableName = "tag_aliases", indices = [Index(value = ["kindRaw", "name"])])
data class TagAliasEntity(
    @PrimaryKey val id: String,
    val name: String,
    val canonicalName: String,
    val kindRaw: String = TagAliasKind.FREEFORM.rawValue,
    val parentFandoms: List<String> = emptyList(),
    val learnedAt: Instant,
    val lastModifiedAt: Instant
) {
    val kind: TagAliasKind get() = TagAliasKind.fromRaw(kindRaw)
}

/**
 * iOS `SavedSeries` (Models/SavedSeries.swift): cached metadata of an AO3 series page the reader
 * already fetched. Device-local: never in a backup or a sync manifest, as on iOS.
 */
@Entity(tableName = "saved_series", indices = [Index("ao3SeriesID")])
data class SavedSeriesEntity(
    @PrimaryKey val id: String,
    val ao3SeriesID: Int = 0,
    val title: String = "",
    val partCount: Int = 0,
    val isComplete: Boolean = false,
    val wordCount: Int = 0,
    /** AO3's series order, comma separated ([SavedSeriesRules]); empty when the list is not known whole. */
    val partWorkIDsRaw: String = "",
    val checkedAt: Instant,
    val lastModifiedAt: Instant,
    /** How often the reader opened this series or one of its works (T-519b). */
    val viewCount: Int = 0,
    val lastViewedAt: Instant? = null,
    /** The series page's Subscribe button said "Unsubscribe" the last time it was opened. */
    val isSubscribed: Boolean = false,
    /** The newest series notification already applied. */
    val lastNotifiedAt: Instant? = null
) {
    val partWorkIDs: List<Int> get() = SavedSeriesRules.decodePartWorkIDs(partWorkIDsRaw)

    /** iOS `SavedSeriesSnapshot.effectivePartCount`. */
    val effectivePartCount: Int get() = if (partCount > 0) partCount else partWorkIDs.size
}

/** iOS `ChapterUpdateEvent`. The id is derived from the AO3 identity ([io.github.cidy02.kudos.core.model.InsightsEventIdentity]). */
@Entity(tableName = "chapter_update_events")
data class ChapterUpdateEventEntity(
    @PrimaryKey val id: String,
    val workID: String? = null,
    val ao3WorkID: Int,
    val previousChapterCount: Int,
    val chapterCount: Int,
    val detectedAt: Instant,
    val postedDate: Instant? = null,
    val lastModifiedAt: Instant
)

/** iOS `OwnAO3ActionEvent`. The id is derived from the AO3 identity. */
@Entity(tableName = "own_ao3_action_events")
data class OwnAO3ActionEventEntity(
    @PrimaryKey val id: String,
    val ao3WorkID: Int,
    val account: String,
    val kindRaw: String,
    val bookmarkIsPrivate: Boolean? = null,
    val lastModifiedAt: Instant
)

fun ChapterUpdateEventEntity.toObservation() = io.github.cidy02.kudos.core.model.ChapterUpdateObservation(
    workID = workID,
    ao3WorkID = ao3WorkID,
    previousChapterCount = previousChapterCount,
    chapterCount = chapterCount,
    detectedAt = detectedAt,
    postedDate = postedDate,
    lastModifiedAt = lastModifiedAt
)

/** iOS `ChapterUpdateEvent.init(_:)`: the row's id is the observation's derived id. */
fun io.github.cidy02.kudos.core.model.ChapterUpdateObservation.toEntity() = ChapterUpdateEventEntity(
    id = id,
    workID = workID,
    ao3WorkID = ao3WorkID,
    previousChapterCount = previousChapterCount,
    chapterCount = chapterCount,
    detectedAt = detectedAt,
    postedDate = postedDate,
    lastModifiedAt = lastModifiedAt
)

fun OwnAO3ActionEventEntity.toObservation() = io.github.cidy02.kudos.core.model.OwnAO3ActionObservation(
    ao3WorkID = ao3WorkID,
    account = account,
    kindRaw = kindRaw,
    bookmarkIsPrivate = bookmarkIsPrivate,
    lastModifiedAt = lastModifiedAt
)

fun io.github.cidy02.kudos.core.model.OwnAO3ActionObservation.toEntity() = OwnAO3ActionEventEntity(
    id = id,
    ao3WorkID = ao3WorkID,
    account = account,
    kindRaw = kindRaw,
    bookmarkIsPrivate = bookmarkIsPrivate,
    lastModifiedAt = lastModifiedAt
)
