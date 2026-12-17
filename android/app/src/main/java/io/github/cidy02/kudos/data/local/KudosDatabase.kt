package io.github.cidy02.kudos.data.local

import io.github.cidy02.kudos.data.local.dao.ReadingLogDao
import io.github.cidy02.kudos.data.local.dao.FollowedTagDao
import io.github.cidy02.kudos.data.local.dao.InsightsEventDao
import io.github.cidy02.kudos.data.local.dao.SavedSeriesDao
import io.github.cidy02.kudos.data.local.dao.TagAliasDao
import io.github.cidy02.kudos.data.local.entity.ChapterUpdateEventEntity
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.OwnAO3ActionEventEntity
import io.github.cidy02.kudos.data.local.entity.SavedSeriesEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.QueueTagCrossRef
import io.github.cidy02.kudos.data.local.entity.QueueSourceEntity
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.data.local.entity.ReadingFavoriteEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import androidx.room.Database
import androidx.room.RoomDatabase
import androidx.room.TypeConverters
import io.github.cidy02.kudos.data.local.converters.KudosTypeConverters
import io.github.cidy02.kudos.data.local.dao.AnnotationDao
import io.github.cidy02.kudos.data.local.dao.BookmarkDao
import io.github.cidy02.kudos.data.local.dao.CollectionDao
import io.github.cidy02.kudos.data.local.dao.CustomFontDao
import io.github.cidy02.kudos.data.local.dao.ReadingQueueDao
import io.github.cidy02.kudos.data.local.dao.SavedSearchDao
import io.github.cidy02.kudos.data.local.dao.SyncTombstoneDao
import io.github.cidy02.kudos.data.local.dao.TagDao
import io.github.cidy02.kudos.data.local.dao.WorkDao
import io.github.cidy02.kudos.data.local.entity.AnnotationEntity
import io.github.cidy02.kudos.data.local.entity.BookmarkEntity
import io.github.cidy02.kudos.data.local.entity.CollectionEntity
import io.github.cidy02.kudos.data.local.entity.CollectionWorkCrossRef
import io.github.cidy02.kudos.data.local.entity.CustomFontEntity
import io.github.cidy02.kudos.data.local.entity.ReadingQueueEntity
import io.github.cidy02.kudos.data.local.entity.ReadingQueueMembershipEntity
import io.github.cidy02.kudos.data.local.entity.SavedSearchEntity
import io.github.cidy02.kudos.data.local.entity.SyncTombstoneEntity
import io.github.cidy02.kudos.data.local.entity.TagEntity
import io.github.cidy02.kudos.data.local.entity.WorkEntity
import io.github.cidy02.kudos.data.local.entity.WorkTagCrossRef

@Database(
    entities = [
        WorkEntity::class,
        TagEntity::class,
        WorkTagCrossRef::class,
        CollectionEntity::class,
        CollectionWorkCrossRef::class,
        BookmarkEntity::class,
        CustomFontEntity::class,
        SavedSearchEntity::class,
        SyncTombstoneEntity::class,
        ReadingQueueEntity::class,
        ReadingQueueMembershipEntity::class,
        AnnotationEntity::class,
        ReadingSessionEntity::class,
        ReadingFavoriteEntity::class,
        FandomReadWatermarkEntity::class,
        QueueTagCrossRef::class,
        FollowedTagEntity::class,
        TagAliasEntity::class,
        SavedSeriesEntity::class,
        ChapterUpdateEventEntity::class,
        OwnAO3ActionEventEntity::class,
        QueueSourceEntity::class
    ],
    version = 19,
    exportSchema = true
)
@TypeConverters(KudosTypeConverters::class)
abstract class KudosDatabase : RoomDatabase() {
    abstract fun workDao(): WorkDao
    abstract fun tagDao(): TagDao
    abstract fun collectionDao(): CollectionDao
    abstract fun bookmarkDao(): BookmarkDao
    abstract fun customFontDao(): CustomFontDao
    abstract fun savedSearchDao(): SavedSearchDao
    abstract fun syncTombstoneDao(): SyncTombstoneDao
    abstract fun readingQueueDao(): ReadingQueueDao
    abstract fun annotationDao(): AnnotationDao
    abstract fun readingLogDao(): ReadingLogDao
    abstract fun followedTagDao(): FollowedTagDao
    abstract fun tagAliasDao(): TagAliasDao
    abstract fun savedSeriesDao(): SavedSeriesDao
    abstract fun insightsEventDao(): InsightsEventDao

    companion object {
        const val DatabaseName = "kudos.db"
    }
}
