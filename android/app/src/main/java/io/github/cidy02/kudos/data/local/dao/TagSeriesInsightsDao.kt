package io.github.cidy02.kudos.data.local.dao

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Upsert
import io.github.cidy02.kudos.data.local.entity.ChapterUpdateEventEntity
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.OwnAO3ActionEventEntity
import io.github.cidy02.kudos.data.local.entity.SavedSeriesEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import kotlinx.coroutines.flow.Flow

/** iOS `FollowedTag` rows (DATA-3). */
@Dao
interface FollowedTagDao {
    @Upsert
    suspend fun upsert(tag: FollowedTagEntity)

    @Query("SELECT * FROM followed_tags ORDER BY followedAt, id")
    suspend fun getAll(): List<FollowedTagEntity>

    @Query("SELECT * FROM followed_tags ORDER BY followedAt, id")
    fun observeAll(): Flow<List<FollowedTagEntity>>

    @Query("SELECT * FROM followed_tags WHERE id = :id")
    suspend fun getById(id: String): FollowedTagEntity?

    @Query("DELETE FROM followed_tags WHERE id = :id")
    suspend fun deleteById(id: String)
}

/** iOS `TagAlias` rows (DATA-3). */
@Dao
interface TagAliasDao {
    @Upsert
    suspend fun upsert(alias: TagAliasEntity)

    @Query("SELECT * FROM tag_aliases ORDER BY kindRaw, name, id")
    suspend fun getAll(): List<TagAliasEntity>

    @Query("SELECT * FROM tag_aliases WHERE kindRaw = :kindRaw AND name = :name ORDER BY id")
    suspend fun getByKindAndName(kindRaw: String, name: String): List<TagAliasEntity>

    @Query("SELECT * FROM tag_aliases WHERE id = :id")
    suspend fun getById(id: String): TagAliasEntity?

    @Query("DELETE FROM tag_aliases WHERE id = :id")
    suspend fun deleteById(id: String)
}

/** iOS `SavedSeries` rows (DATA-3). Device-local: no backup or sync reads them. */
@Dao
interface SavedSeriesDao {
    @Upsert
    suspend fun upsert(series: SavedSeriesEntity)

    @Query("SELECT * FROM saved_series ORDER BY ao3SeriesID, id")
    suspend fun getAll(): List<SavedSeriesEntity>

    @Query("SELECT * FROM saved_series WHERE ao3SeriesID = :ao3SeriesID ORDER BY id")
    suspend fun getByAo3SeriesId(ao3SeriesID: Int): List<SavedSeriesEntity>

    @Query("DELETE FROM saved_series WHERE id = :id")
    suspend fun deleteById(id: String)
}

/** iOS `ChapterUpdateEvent` and `OwnAO3ActionEvent` rows (DATA-3). */
@Dao
interface InsightsEventDao {
    @Upsert
    suspend fun upsertChapterUpdate(event: ChapterUpdateEventEntity)

    @Query("SELECT * FROM chapter_update_events ORDER BY id")
    suspend fun getAllChapterUpdates(): List<ChapterUpdateEventEntity>

    @Query("SELECT * FROM chapter_update_events WHERE id = :id")
    suspend fun getChapterUpdate(id: String): ChapterUpdateEventEntity?

    @Query("DELETE FROM chapter_update_events WHERE id = :id")
    suspend fun deleteChapterUpdate(id: String)

    @Upsert
    suspend fun upsertOwnAction(event: OwnAO3ActionEventEntity)

    @Query("SELECT * FROM own_ao3_action_events ORDER BY id")
    suspend fun getAllOwnActions(): List<OwnAO3ActionEventEntity>

    @Query("SELECT * FROM own_ao3_action_events WHERE id = :id")
    suspend fun getOwnAction(id: String): OwnAO3ActionEventEntity?

    @Query("DELETE FROM own_ao3_action_events WHERE id = :id")
    suspend fun deleteOwnAction(id: String)
}
