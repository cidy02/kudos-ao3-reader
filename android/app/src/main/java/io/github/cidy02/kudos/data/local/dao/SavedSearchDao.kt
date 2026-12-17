package io.github.cidy02.kudos.data.local.dao

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Upsert
import io.github.cidy02.kudos.data.local.entity.SavedSearchEntity

@Dao
interface SavedSearchDao {
    // DATA-4: an update in place. REPLACE deleted the row first, and `queue_sources` rows that
    // point at the search cascade on delete, so every save would have unlinked it from its queues.
    @Upsert
    suspend fun upsert(savedSearch: SavedSearchEntity)

    @Query("SELECT * FROM saved_searches WHERE id = :id")
    suspend fun getById(id: String): SavedSearchEntity?

    @Query("SELECT * FROM saved_searches ORDER BY dateAdded DESC")
    suspend fun getAll(): List<SavedSearchEntity>

    @Query("DELETE FROM saved_searches WHERE id = :id")
    suspend fun deleteById(id: String)
}
