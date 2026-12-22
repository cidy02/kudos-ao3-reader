package io.github.cidy02.kudos.data.local.entity

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.PrimaryKey
import java.time.Instant

enum class ReadingSessionMode(val rawValue: String) {
    READ("read"),
    LISTEN("listen");

    companion object {
        fun fromRaw(raw: String?): ReadingSessionMode =
            entries.firstOrNull { it.rawValue == raw } ?: READ
    }
}

/** iOS `ReadingSession`: one stretch of reading, for Reading Insights (1bi). */
@Entity(tableName = "reading_sessions", indices = [Index("workID"), Index("startedAt")])
data class ReadingSessionEntity(
    @PrimaryKey val id: String,
    val workID: String,
    val ao3WorkID: Int? = null,
    val sourceURL: String = "",
    val workTitle: String = "",
    val startedAt: Instant,
    val endedAt: Instant,
    val durationSeconds: Double = 0.0,
    val tzOffsetSeconds: Int? = null,
    val startProgress: Double? = null,
    val startSpineIndex: Int? = null,
    @ColumnInfo(defaultValue = "'read'") val modeRaw: String = "read",
    val playbackRate: Double? = null,
    val activeSeconds: Double? = null,
    @ColumnInfo(defaultValue = "") val deviceID: String = "",
    @ColumnInfo(defaultValue = "0") val rulesVersion: Int = 0,
    val lastSpineIndex: Int = 0,
    val chapterTitle: String = "",
    val endingProgress: Double = 0.0,
    val wordCount: Int = 0,
    val chapterCountAtVisit: Int = 0,
    val didFinish: Boolean = false,
    val lastModifiedAt: Instant,
    // DATA-4, iOS `ReadingSession` metadata snapshot (T-536). The values a sitting saw of its work.
    // Both platforms record them once per sitting (READ-12, `ReadingSessionSnapshot`).
    @ColumnInfo(defaultValue = "'[]'") val fandoms: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "'[]'") val relationships: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "'[]'") val characters: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "'[]'") val freeformTags: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "") val rating: String = "",
    @ColumnInfo(defaultValue = "'[]'") val warnings: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "'[]'") val categories: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "'[]'") val authorAccounts: List<String> = emptyList(),
    @ColumnInfo(defaultValue = "") val language: String = "",
    @ColumnInfo(defaultValue = "0") val isCompleteAtVisit: Boolean = false,
    @ColumnInfo(defaultValue = "0") val metadataSnapshotRecorded: Boolean = false,
    val ao3SeriesID: Int? = null,
    @ColumnInfo(defaultValue = "0") val seriesPosition: Int = 0,
    val publishedYear: Int? = null,
    // DATA-4, iOS D7 chapter timing (T-536), recorded since READ-12. Null = not recorded (older
    // rows, a sitting with no chapter signal).
    val chapterSecondsJSON: String? = null,
    val chapterWordsJSON: String? = null,
    val skimmedChaptersJSON: String? = null,
    val skimmedStoryChaptersJSON: String? = null,
    val reachedStoryChaptersJSON: String? = null,
    val endedAtChapterEnd: Boolean? = null,
    val peekedAtEnding: Boolean? = null
) {
    val mode: ReadingSessionMode get() = ReadingSessionMode.fromRaw(modeRaw)
}

/** iOS `ReadingFavorite`: a favourited work, author, fandom or tag (1aj–1bd). */
@Entity(tableName = "reading_favorites", indices = [Index(value = ["kindRaw", "targetKey"])])
data class ReadingFavoriteEntity(
    @PrimaryKey val id: String,
    val kindRaw: String,
    val targetKey: String,
    val displayName: String = "",
    val createdAt: Instant,
    val lastModifiedAt: Instant
)

/** iOS `FandomReadWatermark`: when a fandom was last visited (Jump Back In, 1bc). */
@Entity(tableName = "fandom_read_watermarks", indices = [Index("fandomName")])
data class FandomReadWatermarkEntity(
    @PrimaryKey val id: String,
    /** The raw AO3 tag name, never a parsed display title. */
    val fandomName: String,
    val lastVisitedAt: Instant,
    val newestWorkIDSeen: Int? = null,
    val newestWorkTitleSeen: String = "",
    val lastModifiedAt: Instant
)

/** iOS `ReadingQueue.tags`: a queue's tags share the `tags` table with works. */
@Entity(
    tableName = "queue_tag_cross_refs",
    primaryKeys = ["queueId", "tagId"],
    foreignKeys = [
        ForeignKey(
            entity = ReadingQueueEntity::class,
            parentColumns = ["id"],
            childColumns = ["queueId"],
            onDelete = ForeignKey.CASCADE
        ),
        ForeignKey(
            entity = TagEntity::class,
            parentColumns = ["id"],
            childColumns = ["tagId"],
            onDelete = ForeignKey.CASCADE
        )
    ],
    indices = [Index("queueId"), Index("tagId")]
)
data class QueueTagCrossRef(
    val queueId: String,
    val tagId: String
)
