package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.works.WorkRepository
import java.time.Instant
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-7: the merge rules iOS `KudosBackupService.restore` and `apply` follow, where Android
 * differed (docs/SYNC_OPERATION_MATRIX.md X-2, X-2b, X-2d, X-2f, X-3, X-5b, X-6, X-7, X-12).
 * Each test names the iOS code or test it mirrors. The shared fixture cases for X-2f, X-5 and X-6
 * run in [SyncFixtureHarnessTest]; these cover the rest and the edges the fixtures do not.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class MergeRulesAlignmentTest {

    @Before
    fun signingKey() {
        val key = Ed25519Sign.KeyPair.newKeyPair()
        TombstoneSigning.initializeWithRawKeyPair(key.privateKey, key.publicKey)
    }

    @After
    fun resetSigningKey() = TombstoneSigning.resetForTests()

    // MARK: - X-2 text and counters

    /** iOS `apply` with `mergedText` / `mergedPositive`: a newer archive's blanks and zeros are no value. */
    @Test
    fun aWinningArchiveNeverBlanksTextOrZeroesCounts() {
        val local = work().copy(
            summary = "Local summary", rating = "Teen And Up Audiences", language = "English",
            chapters = "3/5", seriesTitle = "Local series", seriesUrl = "https://archiveofourown.org/series/9",
            datePublished = "2025-01-01", wordCount = 12_000, kudos = 40, comments = 7, bookmarks = 3, hits = 900
        )
        val archived = work().copy(
            title = "Newer title", author = "  ", summary = "", rating = "", language = "\n", chapters = "",
            seriesTitle = "", seriesUrl = "", datePublished = "", wordCount = 0, kudos = 0,
            comments = 0, bookmarks = 0, hits = -1, lastModifiedAt = T1
        ).toBackupWork()
        for (mode in listOf(BackupImportMode.RECONCILE, BackupImportMode.REPLACE_LIBRARY)) {
            val merged = mergedWork(local, archived, mode)
            assertEquals(mode.name, "Newer title", merged.title)
            assertEquals(mode.name, "Writer", merged.author)
            assertEquals(mode.name, "Local summary", merged.summary)
            assertEquals(mode.name, "Teen And Up Audiences", merged.rating)
            assertEquals(mode.name, "English", merged.language)
            assertEquals(mode.name, "3/5", merged.chapters)
            assertEquals(mode.name, "Local series", merged.seriesTitle)
            assertEquals(mode.name, "https://archiveofourown.org/series/9", merged.seriesUrl)
            assertEquals(mode.name, "2025-01-01", merged.datePublished)
            assertEquals(mode.name, 12_000, merged.wordCount)
            assertEquals(mode.name, 40, merged.kudos)
            assertEquals(mode.name, 7, merged.comments)
            assertEquals(mode.name, 3, merged.bookmarks)
            assertEquals(mode.name, 900, merged.hits)
        }
    }

    /** iOS `mergedText` / `mergedPositive` when the local copy wins: only an empty or zero local value is filled. */
    @Test
    fun anOlderArchiveFillsOnlyEmptyTextAndZeroCounts() {
        val local = work().copy(summary = "", rating = "", chapters = "2/2", kudos = 0, comments = null, hits = 5, lastModifiedAt = T1)
        val archived = work().copy(
            title = "Older title", summary = "Archived summary", rating = "General Audiences", chapters = "1/2",
            kudos = 12, comments = 4, hits = 50, lastModifiedAt = T0
        ).toBackupWork()
        val merged = mergedWork(local, archived)
        assertEquals("Example Work", merged.title)
        assertEquals("Archived summary", merged.summary)
        assertEquals("General Audiences", merged.rating)
        assertEquals("2/2", merged.chapters)
        assertEquals(12, merged.kudos)
        assertEquals(4, merged.comments)
        assertEquals(5, merged.hits)
    }

    /** iOS `apply`: `seriesPosition` is a guarded max and `knownChapterCount` fills an empty count. */
    @Test
    fun seriesPositionIsAGuardedMaxAndChapterCountFillsWhenEmpty() {
        val newer = work().copy(seriesPosition = 2, knownChapterCount = 0, lastModifiedAt = T1).toBackupWork()
            .copy(knownChapterCount = 6)
        val wins = mergedWork(work().copy(seriesPosition = 4, knownChapterCount = 3), newer)
        assertEquals(4, wins.seriesPosition)
        assertEquals(6, wins.knownChapterCount)

        val older = work().copy(seriesPosition = 2, lastModifiedAt = T0).toBackupWork().copy(knownChapterCount = 6)
        val localWins = mergedWork(work().copy(seriesPosition = 0, knownChapterCount = 0, lastModifiedAt = T1), older)
        assertEquals(2, localWins.seriesPosition)
        assertEquals(6, localWins.knownChapterCount)
        val kept = mergedWork(work().copy(seriesPosition = 5, knownChapterCount = 3, lastModifiedAt = T1), older)
        assertEquals(5, kept.seriesPosition)
        assertEquals(3, kept.knownChapterCount)
    }

    // MARK: - X-2b, X-2d

    /**
     * iOS `apply`: `work.workTagsFetched = work.workTagsFetched || archived.workTagsFetched` and
     * `work.lastUpdateCheck = newest(work.lastUpdateCheck, archived.lastUpdateCheck)`.
     */
    @Test
    fun workTagsFetchedIsNeverClearedAndTheUpdateCheckNeverGoesBack() {
        val archived = work().copy(workTagsFetched = false, lastUpdateCheck = T0, lastModifiedAt = T1).toBackupWork()
        for (mode in listOf(BackupImportMode.RECONCILE, BackupImportMode.REPLACE_LIBRARY)) {
            val merged = mergedWork(work().copy(workTagsFetched = true, lastUpdateCheck = T1), archived, mode)
            assertTrue(mode.name, merged.workTagsFetched)
            assertEquals(mode.name, T1, merged.lastUpdateCheck)
        }
        val older = work().copy(lastUpdateCheck = T1, lastModifiedAt = T0).toBackupWork()
        assertEquals(T1, mergedWork(work().copy(lastUpdateCheck = T0, lastModifiedAt = T1), older).lastUpdateCheck)
    }

    /** iOS `apply`: `work.ao3WorkID ?? archived.ao3WorkID ?? WorkTags.ao3WorkID(from: archived.sourceURL)`. */
    @Test
    fun theAo3IdsStayLocalFirstAndANewRowReadsItsIdFromTheUrl() {
        val archived = work().copy(ao3WorkID = 999, ao3SeriesID = 77, lastModifiedAt = T1).toBackupWork()
        for (mode in listOf(BackupImportMode.RECONCILE, BackupImportMode.REPLACE_LIBRARY)) {
            val merged = mergedWork(work().copy(ao3WorkID = 123, ao3SeriesID = 5), archived, mode)
            assertEquals(mode.name, 123, merged.ao3WorkID)
            assertEquals(mode.name, 5, merged.ao3SeriesID)
            val filled = mergedWork(work().copy(ao3WorkID = null, ao3SeriesID = null), archived, mode)
            assertEquals(mode.name, 999, filled.ao3WorkID)
            assertEquals(mode.name, 77, filled.ao3SeriesID)
        }
        val fresh = merge(null, work().copy(ao3WorkID = null, sourceUrl = "https://archiveofourown.org/works/4242/chapters/7")
            .toBackupWork()).snapshot.works.single()
        assertEquals(4242, fresh.ao3WorkID)
        assertNull(iosAo3WorkIdFromUrl("https://archiveofourown.org/works/12abc"))
        assertNull(iosAo3WorkIdFromUrl(""))
    }

    /** iOS `suppressesResurrection`: an archived record without an AO3 id is matched by the id its URL names. */
    @Test
    fun aTombstoneSuppressesARecordWhoseAo3IdIsOnlyInItsUrl() {
        val tombstone = TombstoneSigning.sign(
            SyncTombstone(
                recordID = OTHER_ID, recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK, ao3WorkID = 123,
                sourceURL = "", createdAt = T1, lastModifiedAt = T1
            )
        )
        val archived = work().copy(ao3WorkID = null, sourceUrl = "https://archiveofourown.org/works/123?view_adult=true")
            .toBackupWork()
        val result = BackupMergeService.merge(
            current = BackupLibrarySnapshot(tombstones = listOf(tombstone)),
            backup = KudosBackupPackage(manifest(listOf(archived))), now = NOW
        )
        assertTrue(result.snapshot.works.isEmpty())
        assertEquals(1, result.summary.worksSuppressed)
    }

    // MARK: - X-2f

    /**
     * iOS `apply`: "`epubDigest` is deliberately NOT restored from the archive"; `replaceEPUB` stamps
     * the digest of the bytes it writes.
     */
    @Test
    fun theDigestNamesOnlyBytesThisDeviceWrote() {
        val archived = work().copy(epubDigest = "digest-from-another-device", lastModifiedAt = T1, hasEpub = true).toBackupWork()
        val kept = mergedWork(work().copy(epubDigest = "local-digest"), archived)
        assertEquals("local-digest", kept.epubDigest)
        assertEquals("local-digest", mergedWork(work().copy(epubDigest = "local-digest"), archived, BackupImportMode.REPLACE_LIBRARY).epubDigest)

        val noBytes = merge(null, archived).snapshot.works.single()
        assertEquals("", noBytes.epubDigest)

        val bytes = SyncFixtureBuilder.fixtureEpub("DATA-7", 0)
        val installed = merge(null, archived, epubs = mapOf(WORK_ID to bytes))
        assertTrue(installed.epubFilesToWriteByWorkId.containsKey(WORK_ID))
        assertEquals(BackupPaths.sha256(bytes), installed.snapshot.works.single().epubDigest)
    }

    // MARK: - X-3, X-5b

    /** iOS `restore`, Merge overlap: "leave local state entirely" (`continue` before `apply`). */
    @Test
    fun fileMergeLeavesAnOverlappingRowsDownloadDateAlone() {
        val archived = work().copy(downloadedAt = T1, lastModifiedAt = T1).toBackupWork()
        val merged = mergedWork(work().copy(downloadedAt = null), archived, BackupImportMode.MERGE)
        assertNull(merged.downloadedAt)
        // Reconcile still fills it, as iOS does.
        assertEquals(T1, mergedWork(work().copy(downloadedAt = null), archived).downloadedAt)
    }

    /** iOS `restore`: the user-tag union, "never infer deletion from absence", runs in Replace too. */
    @Test
    fun replaceUnionsUserTags() {
        val archived = work().toBackupWork().copy(userTags = listOf("Archived"))
        val result = BackupMergeService.merge(
            current = BackupLibrarySnapshot(works = listOf(work()), userTagsByWorkId = mapOf(WORK_ID to listOf("Local"))),
            backup = KudosBackupPackage(manifest(listOf(archived))),
            mode = BackupImportMode.REPLACE_LIBRARY, now = NOW
        )
        assertEquals(listOf("Local", "Archived"), result.snapshot.userTagsByWorkId[WORK_ID])
        val none = BackupMergeService.merge(
            current = BackupLibrarySnapshot(works = listOf(work()), userTagsByWorkId = mapOf(WORK_ID to listOf("Local"))),
            backup = KudosBackupPackage(manifest(listOf(work().toBackupWork()))),
            mode = BackupImportMode.REPLACE_LIBRARY, now = NOW
        )
        assertEquals(listOf("Local"), none.snapshot.userTagsByWorkId[WORK_ID])
    }

    // MARK: - X-6

    /**
     * iOS `CompleteSnapshotSyncTests.recentlyDeletedCollectionsAndQueuesArriveAndPermanentDeletesStayGone`
     * (`TombstoneIndex.isRecentlyDeletedCopy`): a collection and a queue moved to Recently Deleted
     * arrive in Recently Deleted on a new device; one deleted for good does not.
     */
    @Test
    fun recentlyDeletedCollectionsAndQueuesArriveAndPermanentDeletesStayGone() {
        val deletedAt = NOW.minusSeconds(3_600)
        val shelf = WorkCollection(id = COLLECTION_ID, name = "Recoverable shelf", dateAdded = T0, lastModifiedAt = deletedAt,
            isDeleted = true, deletedAt = deletedAt, permanentDeletionScheduledAt = deletedAt.plus(WorkRepository.RECOVERY_WINDOW))
        val gone = shelf.copy(id = OTHER_COLLECTION_ID, name = "Gone shelf")
        val queue = ReadingQueue(id = QUEUE_ID, name = "Recoverable queue", dateCreated = T0, dateUpdated = deletedAt,
            isDeleted = true, deletedAt = deletedAt, permanentDeletionScheduledAt = deletedAt.plus(WorkRepository.RECOVERY_WINDOW))
        val tombstones = listOf(
            signed(COLLECTION_ID, SyncTombstoneRecordType.WORK_COLLECTION, deletedAt, "collectionDeleted"),
            signed(OTHER_COLLECTION_ID, SyncTombstoneRecordType.WORK_COLLECTION, deletedAt.plusSeconds(30), "collectionPermanentlyDeleted"),
            signed(QUEUE_ID, SyncTombstoneRecordType.READING_QUEUE, deletedAt.plusSeconds(30), "queueDeleted")
        )
        val result = BackupMergeService.merge(
            current = BackupLibrarySnapshot(),
            backup = KudosBackupPackage(manifest(
                emptyList(),
                collections = listOf(shelf, gone).map { it.toBackupCollection() },
                queues = listOf(queue.toBackupReadingQueue()),
                tombstones = tombstones
            )),
            now = NOW
        )
        assertEquals(listOf(COLLECTION_ID), result.snapshot.collections.map { it.id })
        assertTrue(result.snapshot.collections.single().isDeleted)
        assertTrue(result.snapshot.readingQueues.single { it.id == QUEUE_ID }.isDeleted)
    }

    /** iOS `suppressesResurrection`: no exception once the window has closed or the tombstone came well after the copy. */
    @Test
    fun aRecentlyDeletedCopyIsSuppressedOutsideItsWindowOrWellBeforeItsTombstone() {
        val deletedAt = NOW.minusSeconds(3_600)
        fun outcome(archived: BackupWork, tombstoneAt: Instant): Boolean = BackupMergeService.merge(
            current = BackupLibrarySnapshot(),
            backup = KudosBackupPackage(manifest(
                listOf(archived),
                tombstones = listOf(signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, tombstoneAt, "workDeleted"))
            )),
            now = NOW
        ).snapshot.works.isNotEmpty()
        val copy = work().copy(lastModifiedAt = deletedAt).toBackupWork()
            .copy(isDeleted = true, deletedAt = BackupValidator.formatInstant(deletedAt))
        assertTrue("in the window, within 120 s", outcome(copy, deletedAt.plusSeconds(120)))
        assertFalse("tombstone 121 s after the copy", outcome(copy, deletedAt.plusSeconds(121)))
        val closed = copy.copy(permanentDeletionScheduledAt = BackupValidator.formatInstant(NOW.minusSeconds(1)))
        assertFalse("window closed", outcome(closed, deletedAt))
        assertFalse("a live copy older than its tombstone", outcome(copy.copy(isDeleted = false, deletedAt = null), deletedAt.plusSeconds(1)))
    }

    // MARK: - X-7

    /**
     * iOS `NewestTombstoneWinsTests.aLaterDeletionReplacesTheEarlierTombstone`: keyed by record, not
     * by row id, so the later deletion lands on the row already on file and one row is left.
     */
    @Test
    fun aLaterDeletionOfTheSameRecordLandsOnTheRowOnFile() {
        val local = signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, T0, "workDeleted", rowId = LOCAL_ROW)
        val later = signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, T1, "workDeleted", rowId = PEER_ROW)
        val tombstones = mergeTombstones(listOf(local), listOf(later))
        val row = tombstones.single()
        assertEquals(LOCAL_ROW, row.id)
        assertEquals(T1, row.lastModifiedAt)
        assertTrue(TombstoneSigning.verify(row))
    }

    /** iOS `SyncTombstones.replaces`: on an equal date, a permanent delete wins, and never the other way. */
    @Test
    fun onAnEqualDateAPermanentDeletionWins() {
        val moved = signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, T1, "workDeleted", rowId = LOCAL_ROW)
        val permanent = signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, T1, "workPermanentlyDeleted", rowId = PEER_ROW)
        assertEquals("workPermanentlyDeleted", mergeTombstones(listOf(moved), listOf(permanent)).single().deletionReason)
        assertEquals("workPermanentlyDeleted", mergeTombstones(listOf(permanent.copy(id = LOCAL_ROW)), listOf(moved.copy(id = PEER_ROW))).single().deletionReason)
        // An incoming row id that names another record's row never overwrites it.
        val other = signed(OTHER_ID, SyncTombstoneRecordType.SAVED_WORK, T1.plusSeconds(60), "workDeleted", rowId = LOCAL_ROW)
        assertEquals(listOf(WORK_ID), mergeTombstones(listOf(moved), listOf(other)).map { it.recordID })
    }

    /**
     * iOS `TombstoneIndex.indexNewest` with `SyncTombstones.replaces`: of two markers for one work with
     * the same date, the permanent one decides, so the archive's Recently Deleted copy stays gone.
     */
    @Test
    fun theSuppressionIndexPrefersAPermanentDeletionOnATie() {
        val deletedAt = NOW.minusSeconds(3_600)
        val local = listOf(
            signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, deletedAt, "workDeleted", rowId = LOCAL_ROW),
            signed(WORK_ID, SyncTombstoneRecordType.SAVED_WORK, deletedAt, "workPermanentlyDeleted", rowId = PEER_ROW)
        )
        val copy = work().copy(lastModifiedAt = deletedAt).toBackupWork()
            .copy(isDeleted = true, deletedAt = BackupValidator.formatInstant(deletedAt))
        val result = BackupMergeService.merge(
            current = BackupLibrarySnapshot(tombstones = local),
            backup = KudosBackupPackage(manifest(listOf(copy))), now = NOW
        )
        assertTrue(result.snapshot.works.isEmpty())
    }

    // MARK: - X-12

    /** iOS `restore`: "Name collisions keep the incoming name (no uniqueName inventing on iOS)". */
    @Test
    fun aNewSavedSearchKeepsTheArchiveNameOnACollision() {
        val local = SavedSearch(id = OTHER_ID, name = "Slow burn", dateAdded = T0)
        val incoming = SavedSearch(id = WORK_ID, name = "Slow burn", dateAdded = T0)
        val result = BackupMergeService.merge(
            current = BackupLibrarySnapshot(savedSearches = listOf(local)),
            backup = KudosBackupPackage(manifest(emptyList(), savedSearches = listOf(incoming.toBackupSavedSearch()))),
            now = NOW
        )
        assertEquals(listOf("Slow burn", "Slow burn"), result.snapshot.savedSearches.map { it.name })
    }

    // MARK: - Helpers

    private fun mergeTombstones(local: List<SyncTombstone>, incoming: List<SyncTombstone>): List<SyncTombstone> =
        BackupMergeService.merge(
            current = BackupLibrarySnapshot(tombstones = local),
            backup = KudosBackupPackage(manifest(emptyList(), tombstones = incoming)),
            now = NOW
        ).snapshot.tombstones

    private fun signed(recordId: String, kind: String, at: Instant, reason: String, rowId: String? = null): SyncTombstone =
        TombstoneSigning.sign(
            SyncTombstone(
                id = rowId ?: java.util.UUID.randomUUID().toString(), recordID = recordId, recordTypeRaw = kind,
                createdAt = at, lastModifiedAt = at, deletionReason = reason
            )
        )

    private fun work(): SavedWork = SavedWork(
        id = WORK_ID,
        title = "Example Work",
        author = "Writer",
        sourceUrl = "https://archiveofourown.org/works/123",
        dateAdded = T0,
        isSaved = true,
        lastModifiedAt = T0
    )

    private fun mergedWork(
        local: SavedWork,
        archived: BackupWork,
        mode: BackupImportMode = BackupImportMode.RECONCILE
    ): SavedWork = merge(local, archived, mode).snapshot.works.single()

    private fun merge(
        local: SavedWork?,
        archived: BackupWork,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        epubs: Map<String, ByteArray> = emptyMap()
    ): BackupMergeResult = BackupMergeService.merge(
        current = BackupLibrarySnapshot(works = listOfNotNull(local)),
        backup = KudosBackupPackage(manifest = manifest(listOf(archived)), epubFilesByWorkId = epubs),
        mode = mode,
        now = NOW
    )

    private fun manifest(
        works: List<BackupWork>,
        collections: List<BackupCollection>? = null,
        queues: List<BackupReadingQueue>? = null,
        savedSearches: List<BackupSavedSearch>? = null,
        tombstones: List<SyncTombstone> = emptyList()
    ) = KudosBackupManifest(
        version = BackupVersion.CURRENT,
        exportedAt = BackupValidator.formatInstant(NOW),
        exportedBy = BackupExportedBy(platform = "ios", appVersion = "test", schemaVersion = BackupVersion.CURRENT),
        works = works,
        collections = collections,
        readingQueues = queues,
        savedSearches = savedSearches,
        tombstones = tombstones.map { it.toBackupTombstone() },
        bookmarks = emptyList(),
        fonts = emptyList(),
        settings = BackupSettingsPayload()
    )

    private companion object {
        const val WORK_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        const val OTHER_ID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        const val COLLECTION_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        const val OTHER_COLLECTION_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        const val QUEUE_ID = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        const val LOCAL_ROW = "11111111-1111-4111-8111-111111111111"
        const val PEER_ROW = "22222222-2222-4222-8222-222222222222"
        val T0: Instant = Instant.parse("2026-05-01T00:00:00Z")
        val T1: Instant = Instant.parse("2026-06-01T00:00:00Z")
        val NOW: Instant = Instant.parse("2026-09-01T00:00:00Z")
    }
}
