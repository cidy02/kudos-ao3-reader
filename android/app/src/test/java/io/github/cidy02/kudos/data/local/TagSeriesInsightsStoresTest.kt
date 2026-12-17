package io.github.cidy02.kudos.data.local

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.backup.TombstoneSigning
import io.github.cidy02.kudos.core.model.OwnAO3ActionKind
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.TagAliasKind
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.toDomain
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-3 stores on Room. iOS mirrors: TagAliasTests.upsertKeepsOneRowPerNameAndKindAndUpdatesTimestamp,
 * SavedSeriesTests.upsertKeepsOneRowAndNeverClaimsAPartialListIsWhole, FollowedTagBackupTests (unfollow
 * tombstone, the 20-tag cap), InsightsActivityEventTests (repeat observations are not new edits).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class TagSeriesInsightsStoresTest {
    private lateinit var database: KudosDatabase
    private var ids = 0
    private val uuid: () -> String = { "%08d-0000-4000-8000-%012d".format(++ids, ids) }
    private val t1 = Instant.ofEpochSecond(1_750_000_000)
    private val t2 = Instant.ofEpochSecond(1_750_000_600)
    private val t3 = Instant.ofEpochSecond(1_750_001_200)

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val key = Ed25519Sign.KeyPair.newKeyPair()
        TombstoneSigning.initializeWithRawKeyPair(key.privateKey, key.publicKey)
    }

    @After
    fun tearDown() {
        database.close()
        TombstoneSigning.resetForTests()
    }

    @Test
    fun aliasUpsertKeepsOneRowPerNameAndKindAndUpdatesTimestamp() = runBlocking {
        // TagAliasTests.upsertKeepsOneRowPerNameAndKindAndUpdatesTimestamp
        val store = TagAliasStore(database.tagAliasDao(), database.syncTombstoneDao(), uuid)
        val first = store.upsert("BNHA", "Boku no Hero Academia", TagAliasKind.FANDOM, now = t1)!!
        assertEquals(t1, first.learnedAt)

        // Re-learning updates canonicalName, learnedAt, and merges parentFandoms in one row.
        val updated = store.upsert(
            "  BNHA ", "Boku no Hero Academia | My Hero Academia", TagAliasKind.FANDOM,
            parentFandoms = listOf("Anime & Manga"), now = t2
        )!!
        assertEquals(first.id, updated.id)
        assertEquals(t2, updated.learnedAt)
        assertEquals(t2, updated.lastModifiedAt)
        assertEquals("Boku no Hero Academia | My Hero Academia", updated.canonicalName)
        assertEquals(listOf("Anime & Manga"), updated.parentFandoms)

        // Re-learning without parentFandoms keeps the ones already learned.
        store.upsert("BNHA", "Boku no Hero Academia | My Hero Academia", TagAliasKind.FANDOM, now = t3)
        val reread = database.tagAliasDao().getById(first.id)!!
        assertEquals(t3, reread.learnedAt)
        assertEquals(listOf("Anime & Manga"), reread.parentFandoms)

        // A different kind keeps its own row; a self-alias is ignored.
        store.upsert("BNHA", "Boku no Hero Academia Characters", TagAliasKind.CHARACTER, now = t3)
        assertNull(store.upsert("Same", "Same", TagAliasKind.FANDOM))
        assertEquals(2, database.tagAliasDao().getAll().size)
    }

    @Test
    fun aliasUpsertFoldsDuplicateRowsAndDeleteLeavesASignedTombstone() = runBlocking {
        val dao = database.tagAliasDao()
        listOf(listOf("A"), listOf("B")).forEach { parents ->
            dao.upsert(TagAliasEntity(id = uuid(), name = "X", canonicalName = "Y", kindRaw = "fandom",
                parentFandoms = parents, learnedAt = t1, lastModifiedAt = t1))
        }
        val store = TagAliasStore(dao, database.syncTombstoneDao(), uuid, clock = { t3 })
        val kept = store.upsert("X", "Y", TagAliasKind.FANDOM, now = t2)!!
        assertEquals(listOf("A", "B"), kept.parentFandoms)
        assertEquals(listOf(kept), dao.getAll())

        store.delete(kept)
        assertTrue(dao.getAll().isEmpty())
        val marker = database.syncTombstoneDao().getAll().single().toDomain()
        assertEquals(SyncTombstoneRecordType.TAG_ALIAS, marker.recordTypeRaw)
        assertEquals(kept.id, marker.recordID)
        assertEquals("tagAliasDeleted", marker.deletionReason)
        assertEquals(t3, marker.createdAt)
        assertTrue(TombstoneSigning.verify(marker))
    }

    @Test
    fun followingStopsAtTwentyAndUnfollowLeavesASignedTombstone() = runBlocking {
        val store = FollowedTagStore(database.followedTagDao(), database.syncTombstoneDao(), uuid, clock = { t2 })
        val tags = (1..20).map { store.followOrUpdate(ao3TagID = it, name = " Tag $it ", now = t1) }
        assertEquals("Tag 1", tags.first().name)
        try {
            store.followOrUpdate(ao3TagID = 21, name = "Tag 21")
            fail("the 21st follow should be refused")
        } catch (error: FollowedTagStore.FollowError.LimitReached) {
            assertEquals(20, error.limit)
        }
        // Editing one already followed is not a new follow.
        val edited = store.followOrUpdate(ao3TagID = 3, name = "Tag 3", tagURLString = "https://example.invalid/tags/3", completeOnly = true)
        assertEquals(tags[2].id, edited.id)
        assertTrue(edited.completeOnly)
        assertTrue(store.canFollow(database.followedTagDao().getAll(), 3))
        assertFalse(store.canFollow(database.followedTagDao().getAll(), 21))

        store.unfollow(edited)
        assertEquals(19, database.followedTagDao().getAll().size)
        val marker = database.syncTombstoneDao().getAll().single().toDomain()
        assertEquals(SyncTombstoneRecordType.FOLLOWED_TAG, marker.recordTypeRaw)
        assertEquals(edited.id, marker.recordID)
        assertEquals("https://example.invalid/tags/3", marker.sourceURL)
        assertEquals("followedTagDeleted", marker.deletionReason)
        assertTrue(TombstoneSigning.verify(marker))
        assertTrue(store.canFollow(database.followedTagDao().getAll(), 21))
    }

    @Test
    fun seriesUpsertKeepsOneRowAndNeverClaimsAPartialListIsWhole() = runBlocking {
        // SavedSeriesTests.upsertKeepsOneRowAndNeverClaimsAPartialListIsWhole
        val store = SavedSeriesStore(database.savedSeriesDao(), uuid)
        store.upsert(ParsedSeries(9, "S", partCount = 2, isComplete = false, wordCount = 10,
            partWorkIDs = listOf(11, 12), hasCompleteWorkList = true), now = t1)
        // The series grew to 3; only page 1 (2 works) was read this time.
        store.upsert(ParsedSeries(9, "", partCount = 3, isComplete = false, wordCount = 15,
            partWorkIDs = listOf(11, 12), hasCompleteWorkList = false), now = t2)
        val row = database.savedSeriesDao().getAll().single()
        assertEquals(3, row.partCount)
        assertTrue(row.partWorkIDs.isEmpty())
        assertEquals("S", row.title)
        assertEquals(t2, row.checkedAt)
    }

    @Test
    fun repeatObservationsAreNotNewEdits() = runBlocking {
        val dao = database.insightsEventDao()
        val store = InsightsEventStore(dao)
        store.recordChapters(ao3WorkID = 7, previous = 1, posted = 2, detectedAt = t1, postedDate = t1.minusSeconds(60))
        store.recordChapters(ao3WorkID = 7, previous = 1, posted = 2, detectedAt = t3, postedDate = null)
        val chapter = dao.getAllChapterUpdates().single()
        assertEquals(t1, chapter.lastModifiedAt)
        assertEquals(t1.minusSeconds(60), chapter.postedDate)

        store.recordAction(OwnAO3ActionKind.KUDOS, 7, " Reader ", at = t1)
        store.recordAction(OwnAO3ActionKind.KUDOS, 7, "reader", at = t3)
        store.recordAction(OwnAO3ActionKind.BOOKMARK, 7, "reader", bookmarkIsPrivate = true, at = t1)
        store.recordAction(OwnAO3ActionKind.BOOKMARK, 7, "reader", bookmarkIsPrivate = true, at = t2, observed = true)
        store.recordAction(OwnAO3ActionKind.BOOKMARK, 7, "AO3 account", at = t3)
        val actions = dao.getAllOwnActions().associateBy { it.kindRaw }
        assertEquals(setOf("kudos", "bookmark"), actions.keys)
        assertEquals(t1, actions.getValue("kudos").lastModifiedAt)
        assertEquals("reader", actions.getValue("kudos").account)
        assertEquals(t1, actions.getValue("bookmark").lastModifiedAt)

        store.recordAction(OwnAO3ActionKind.BOOKMARK, 7, "reader", bookmarkIsPrivate = false, at = t3)
        assertEquals(false, dao.getAllOwnActions().single { it.kindRaw == "bookmark" }.bookmarkIsPrivate)
    }
}
