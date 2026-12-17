package io.github.cidy02.kudos.data.local.entity

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.PrimaryKey
import java.time.Instant

@Entity(
    tableName = "reading_queues",
    indices = [Index("name"), Index("kindRaw")]
)
data class ReadingQueueEntity(
    @PrimaryKey val id: String,
    val name: String,
    val kindRaw: String,
    val sortOrder: Int,
    val dateCreated: Instant,
    val dateUpdated: Instant,
    val lastMembershipChangedAt: Instant? = null,
    val deletedAt: Instant? = null,
    val isDeleted: Boolean = false,
    val permanentDeletionScheduledAt: Instant? = null,
    // v11 iOS parity (T-335/T-336/T-338): colour, pin, keep downloads
    // (nil = never asked = on for queues) and notes.
    val hue: Double? = null,
    val colorHex: String? = null,
    @ColumnInfo(defaultValue = "0") val isPinned: Boolean = false,
    val keepsWorksOffline: Boolean? = null,
    val notes: String? = null,
    // DATA-4 (iOS T-533 / T-530): smart-queue rules (one JSON document) and the clocks of the
    // queue's two source lists, which tell an emptied list from one an older archive omitted.
    val smartRulesJSON: String? = null,
    val searchSourcesModifiedAt: Instant? = null,
    val sourcesModifiedAt: Instant? = null
)

@Entity(
    tableName = "reading_queue_memberships",
    indices = [
        Index("queueID"),
        Index("workID"),
        Index(value = ["queueID", "workID"])
    ],
    foreignKeys = [
        ForeignKey(
            entity = ReadingQueueEntity::class,
            parentColumns = ["id"],
            childColumns = ["queueID"],
            onDelete = ForeignKey.CASCADE
        )
        // workID is not a hard FK: memberships may restore before/without work
        // if a work was tombstoned; merge applies only when work is present.
    ]
)
data class ReadingQueueMembershipEntity(
    @PrimaryKey val id: String,
    val queueID: String,
    val workID: String,
    val queuedAt: Instant,
    val lastModifiedAt: Instant? = null,
    val sortOrderInQueue: Int = 0,
    val note: String = "",
    // DATA-4, iOS `ReadingQueueMembership.stateRaw` / `stateWasRecorded` / origin (T-528).
    @ColumnInfo(defaultValue = "'inLine'") val stateRaw: String = "inLine",
    @ColumnInfo(defaultValue = "0") val stateWasRecorded: Boolean = false,
    val originKindRaw: String? = null,
    val originSearchID: String? = null,
    val originLabel: String? = null
)

/**
 * DATA-4, iOS `QueueSavedSearchLink`: one source of a queue. A saved search ([searchID] set,
 * [sourceKindRaw] null or `savedSearch`), or an author, series or tag source, or a kind from a
 * newer build kept verbatim with its extra keys in [unknownPayloadJSON]. Deleting the queue or
 * the saved search removes the row (iOS cascade rules).
 */
@Entity(
    tableName = "queue_sources",
    indices = [Index("queueID"), Index("searchID")],
    foreignKeys = [
        ForeignKey(
            entity = ReadingQueueEntity::class,
            parentColumns = ["id"],
            childColumns = ["queueID"],
            onDelete = ForeignKey.CASCADE
        ),
        ForeignKey(
            entity = SavedSearchEntity::class,
            parentColumns = ["id"],
            childColumns = ["searchID"],
            onDelete = ForeignKey.CASCADE
        )
    ]
)
data class QueueSourceEntity(
    @PrimaryKey val id: String,
    val queueID: String,
    val searchID: String? = null,
    val sourceKindRaw: String? = null,
    val targetKey: String? = null,
    val displayName: String? = null,
    val subtitle: String? = null,
    val authorUsername: String? = null,
    val authorPseud: String? = null,
    val ao3SeriesID: Int? = null,
    val tagName: String? = null,
    val tagCategoryRaw: String? = null,
    val urlString: String? = null,
    val lastOpenedAt: Instant? = null,
    val lastCheckedAt: Instant? = null,
    val newResultCount: Int? = null,
    val dateAdded: Instant? = null,
    val unknownPayloadJSON: String? = null
)
