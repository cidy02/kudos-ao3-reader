package io.github.cidy02.kudos.backup

import android.content.Context
import android.net.Uri
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.documentfile.provider.DocumentFile
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.Bookmark
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.TagEntity
import io.github.cidy02.kudos.data.local.entity.WorkTagCrossRef
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.search.SavedSearchRepository
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.converters.EpubBuilder
import java.io.File
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A real EPUB: a restore only writes bytes that are a readable package. */
private val INCOMING_EPUB = EpubBuilder.buildEpub("Incoming", "<p>Text.</p>")

/**
 * Production-entry-point coverage for Phase 1 backup trust:
 * [BackupRepository.importPackage] and folder-sync ingest via [SyncRepository].
 *
 * Mutation A: restore unconditional tombstone adopt in merge →
 * [importPackageDoesNotAdoptIncomingTombstones] goes red.
 * Mutation B: drop tombstones on file import but still adopt on folder sync →
 * [folderSyncIngestDoesNotAdoptIncomingTombstones] goes red.
 * File Merge add-only vs folder-sync LWW: [importPackageMergeDoesNotOverwriteExistingOverlap]
 * vs [importPackageReconcileStillLwwUpdatesOverlap] / [folderSyncIngestStillLwwUpdatesOverlap].
 */

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BackupTrustPhase1Test {
    private lateinit var context: Context
    private lateinit var database: KudosDatabase
    private lateinit var settingsScope: CoroutineScope
    private lateinit var settingsRepository: SettingsRepository
    private lateinit var workFileStore: WorkFileStore
    private lateinit var fontFileStore: FontFileStore
    private lateinit var backupRepository: BackupRepository
    private lateinit var persistenceGate: PersistenceGate
    private lateinit var syncRepository: SyncRepository
    private lateinit var safRoot: File
    private lateinit var treeUri: Uri
    private lateinit var provider: FakeTempDocumentsProvider
    private var clockInstant: Instant = FIXED_CLOCK

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()

        settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val settingsDir = Files.createTempDirectory("kudos-trust-settings").toFile()
        settingsRepository = SettingsRepository(
            PreferenceDataStoreFactory.create(
                scope = settingsScope,
                produceFile = { File(settingsDir, "settings.preferences_pb") }
            )
        )

        val filesRoot = Files.createTempDirectory("kudos-trust-files")
        workFileStore = WorkFileStore(filesRoot)
        fontFileStore = FontFileStore(filesRoot)
        persistenceGate = PersistenceGate()
        backupRepository = BackupRepository(
            database = database,
            workFileStore = workFileStore,
            fontFileStore = fontFileStore,
            settingsRepository = settingsRepository,
            persistenceGate = persistenceGate,
            clock = { clockInstant },
            uuidFactory = { "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" },
            appVersion = "test"
        )

        safRoot = Files.createTempDirectory("kudos-trust-saf").toFile()
        provider = FakeTempDocumentsProvider()
        treeUri = provider.install(context, safRoot)
        syncRepository = SyncRepository(
            context = context,
            settingsRepository = settingsRepository,
            backupRepository = backupRepository,
            workFileStore = workFileStore,
            fontFileStore = fontFileStore,
            persistenceGate = persistenceGate,
            clock = { clockInstant }
        )
        runBlocking {
            settingsRepository.updateSyncFolderUri(treeUri.toString())
            settingsRepository.updateSyncIsEnabled(true)
        }
    }

    @After
    fun tearDown() {
        database.close()
        settingsScope.cancel()
        safRoot.deleteRecursively()
    }

    @Test
    fun importPackageDoesNotAdoptIncomingTombstones() = runTest {
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Should still insert",
            tombstoneRecordId = WORK_K,
            ao3WorkId = 4242
        )

        val summary = backupRepository.importPackage(pack)

        assertEquals(1, summary.worksCreated)
        assertEquals(0, summary.worksSuppressed)
        assertNotNull(database.workDao().getById(WORK_K))
        assertTrue(
            "incoming unsigned tombstones must not be written to Room",
            database.syncTombstoneDao().getAll().isEmpty()
        )
    }

    @Test
    fun importPackageDoesNotSuppressUsingIncomingTombstonesThenLaterMergeInserts() = runTest {
        val hostile = packageWithWorkAndTombstone(
            workId = WORK_J,
            workTitle = "Hostile first file",
            tombstoneRecordId = WORK_K,
            ao3WorkId = 999
        )
        backupRepository.importPackage(hostile)
        assertTrue(database.syncTombstoneDao().getAll().isEmpty())

        val later = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Later real backup",
            tombstoneRecordId = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
            ao3WorkId = 1
        )
        val summary = backupRepository.importPackage(later)

        assertEquals(1, summary.worksCreated)
        assertEquals(0, summary.worksSuppressed)
        assertNotNull("later merge must still insert K; no standing suppressor", database.workDao().getById(WORK_K))
        assertTrue(database.syncTombstoneDao().getAll().isEmpty())
    }

    @Test
    fun localTombstonesStillSuppressOnImportPackage() = runTest {
        database.syncTombstoneDao().upsert(
            SyncTombstone(
                id = TOMBSTONE_ID,
                recordID = WORK_K,
                recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
                createdAt = Instant.parse("2026-06-01T00:00:00Z"),
                lastModifiedAt = Instant.parse("2026-06-01T00:00:00Z"),
                sourceURL = "https://archiveofourown.org/works/4242",
                ao3WorkID = 4242
            ).toEntity()
        )

        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Stale copy",
            tombstoneRecordId = WORK_K,
            ao3WorkId = 4242,
            lastModifiedAt = "2026-01-01T00:00:00Z"
        )
        val summary = backupRepository.importPackage(pack)

        assertEquals(1, summary.worksSuppressed)
        assertNull(database.workDao().getById(WORK_K))
        assertEquals(1, database.syncTombstoneDao().getAll().size)
    }

    @Test
    fun replaceLibraryRemovesLocalOnlyWorkWithoutMintingTombstones() = runTest {
        database.workDao().upsert(savedWork(WORK_J, "Keep me out of the snapshot").toEntity())
        workFileStore.writeWorkEpub(WORK_J, "j-epub".toByteArray())
        database.workDao().upsert(savedWork(WORK_K, "Will be replaced").toEntity())

        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Snapshot K",
            tombstoneRecordId = WORK_J,
            ao3WorkId = 111
        )
        val summary = backupRepository.importPackage(pack, BackupImportMode.REPLACE_LIBRARY)

        assertEquals(1, summary.worksRemoved)
        val omitted = database.workDao().getById(WORK_J)
        assertNotNull("J stays in Room as Recently Deleted", omitted)
        assertEquals(true, omitted?.isDeleted)
        assertNotNull(omitted?.deletedAt)
        assertEquals(
            omitted!!.deletedAt!!.plus(WorkRepository.RECOVERY_WINDOW),
            omitted.permanentDeletionScheduledAt
        )
        assertTrue(
            database.workDao().getAllIncludingDeleted().any { it.id == WORK_J && it.isDeleted }
        )
        assertArrayEquals(
            "j-epub".toByteArray(),
            Files.readAllBytes(workFileStore.workEpubPath(WORK_J))
        )
        assertEquals("Snapshot K", database.workDao().getById(WORK_K)?.title)
        assertTrue(
            "replace must not persist the file tombstone or mint one for J",
            database.syncTombstoneDao().getAll().isEmpty()
        )

        val later = packageWithWorkAndTombstone(
            workId = WORK_J,
            workTitle = "J from later backup",
            tombstoneRecordId = "ffffffff-ffff-4fff-8fff-ffffffffffff",
            ao3WorkId = 222
        )
        val laterSummary = backupRepository.importPackage(later, BackupImportMode.MERGE)
        val restored = database.workDao().getById(WORK_J)
        assertEquals(false, restored?.isDeleted)
        assertEquals(null, restored?.deletedAt)
        // The work comes back; its fields are then decided by the clocks, as iOS's `apply`
        // does. This archive's copy is dated before the row was parked, so the row's own
        // title stays (audit A3-2: the archive row used to be copied over it whole).
        assertEquals("Keep me out of the snapshot", restored?.title)
        assertEquals(1, laterSummary.worksUpdated)
        assertTrue(database.syncTombstoneDao().getAll().isEmpty())
    }

    @Test
    fun previewImportCountsSameAo3WorkDifferentUuidAsInBoth() = runTest {
        database.workDao().upsert(
            savedWork(WORK_J, "Phone copy").copy(
                sourceUrl = "https://archiveofourown.org/works/4242"
            ).toEntity()
        )
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Backup copy",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242
        )

        val preview = backupRepository.previewImport(pack)

        assertEquals(1, preview.localWorkCount)
        assertEquals(1, preview.fileWorkCount)
        assertEquals(0, preview.willAdd)
        assertEquals(0, preview.willRemove)
        assertEquals(1, preview.inBoth)
    }

    @Test
    fun importPackageReconcileMergesByAo3IdentityNotUuid() = runTest {
        database.workDao().upsert(
            savedWork(WORK_J, "Phone copy").copy(
                sourceUrl = "https://archiveofourown.org/works/4242",
                lastModifiedAt = Instant.parse("2026-01-01T00:00:00Z")
            ).toEntity()
        )
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Peer copy",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242,
            lastModifiedAt = "2026-07-01T00:00:00Z"
        )

        val summary = backupRepository.importPackage(pack, BackupImportMode.RECONCILE)

        assertEquals(1, summary.worksUpdated)
        assertEquals(0, summary.worksCreated)
        assertEquals("Peer copy", database.workDao().getById(WORK_J)?.title)
        assertNull(
            "same AO3 work must not insert a second row under the file UUID",
            database.workDao().getById(WORK_K)
        )
    }

    @Test
    fun importPackageMergeDoesNotDuplicateSameAo3Work() = runTest {
        database.workDao().upsert(
            savedWork(WORK_J, "Phone copy").copy(
                sourceUrl = "https://archiveofourown.org/works/4242",
                lastModifiedAt = Instant.parse("2026-01-01T00:00:00Z")
            ).toEntity()
        )
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Hostile title",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242,
            lastModifiedAt = "2026-07-01T00:00:00Z"
        )

        backupRepository.importPackage(pack, BackupImportMode.MERGE)

        assertEquals("Phone copy", database.workDao().getById(WORK_J)?.title)
        assertNull(database.workDao().getById(WORK_K))
    }

    @Test
    fun importPackageReplaceRematchesAo3IdentityInsteadOfSoftDeleting() = runTest {
        database.workDao().upsert(
            savedWork(WORK_J, "Phone copy").copy(
                sourceUrl = "https://archiveofourown.org/works/4242",
                lastModifiedAt = Instant.parse("2026-07-01T00:00:00Z")
            ).toEntity()
        )
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Snapshot copy",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242,
            lastModifiedAt = "2026-01-01T00:00:00Z"
        )

        val summary = backupRepository.importPackage(pack, BackupImportMode.REPLACE_LIBRARY)

        assertEquals(0, summary.worksRemoved)
        val stored = database.workDao().getById(WORK_J)
        assertEquals(false, stored?.isDeleted)
        assertEquals("Snapshot copy", stored?.title)
        assertNull(database.workDao().getById(WORK_K))
    }

    @Test
    fun importPackageMergeKeepsExistingAnnotationNoteAndInsertsNewId() = runTest {
        database.workDao().upsert(
            savedWork(WORK_K, "Local Title").copy(
                sourceUrl = "https://archiveofourown.org/works/4242"
            ).toEntity()
        )
        database.annotationDao().upsert(
            ReadingAnnotation(
                id = ANN_EXISTING,
                workID = WORK_K,
                kindRaw = "highlight",
                colorRaw = "yellow",
                locatorString = """{"href":"local"}""",
                note = "keep this note",
                createdAt = Instant.parse("2026-01-01T00:00:00Z"),
                lastModifiedAt = Instant.parse("2026-01-01T00:00:00Z")
            ).toEntity()
        )
        val incoming = overlapPackage(
            title = "Incoming Title",
            lastModifiedAt = "2026-07-01T00:00:00Z",
            lastSpineIndex = 8,
            lastScrollFraction = 0.8,
            userTags = emptyList(),
            epubBytes = INCOMING_EPUB
        ).let { pack ->
            pack.copy(
                manifest = pack.manifest.copy(
                    annotations = listOf(
                        BackupAnnotation(
                            id = ANN_EXISTING,
                            workID = WORK_K,
                            kindRaw = "highlight",
                            colorRaw = "green",
                            locatorString = """{"href":"incoming"}""",
                            note = "do not overwrite",
                            createdAt = "2026-01-01T00:00:00Z",
                            lastModifiedAt = "2026-07-01T00:00:00Z"
                        ),
                        BackupAnnotation(
                            id = ANN_NEW,
                            workID = WORK_K,
                            kindRaw = "bookmark",
                            note = "new from file",
                            createdAt = "2026-07-01T00:00:00Z",
                            lastModifiedAt = "2026-07-01T00:00:00Z"
                        )
                    )
                )
            )
        }

        backupRepository.importPackage(incoming, BackupImportMode.MERGE)

        val existing = database.annotationDao().getById(ANN_EXISTING)
        val inserted = database.annotationDao().getById(ANN_NEW)
        assertEquals("keep this note", existing?.note)
        assertEquals("yellow", existing?.colorRaw)
        assertEquals("""{"href":"local"}""", existing?.locatorString)
        assertEquals("new from file", inserted?.note)
    }

    @Test
    fun importPackageReplaceSnapshotsBookmarksAndSavedSearches() = runTest {
        database.workDao().upsert(savedWork(WORK_K, "Keep").toEntity())
        database.bookmarkDao().upsert(
            Bookmark(
                id = BOOKMARK_LOCAL,
                title = "Local only",
                urlString = "https://example.com/local-only",
                dateAdded = FIXED_CLOCK
            ).toEntity()
        )
        database.savedSearchDao().upsert(
            SavedSearch(
                id = SEARCH_LOCAL,
                name = "Local only search",
                dateAdded = FIXED_CLOCK
            ).toEntity()
        )

        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Snapshot K",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242
        )
        backupRepository.importPackage(pack, BackupImportMode.REPLACE_LIBRARY)

        assertTrue(database.bookmarkDao().getAll().none { it.urlString == "https://example.com/local-only" })
        assertNull(database.savedSearchDao().getById(SEARCH_LOCAL))
        val minted = database.syncTombstoneDao().getAll()
        assertTrue(
            minted.any {
                it.recordTypeRaw == SyncTombstoneRecordType.BOOKMARK &&
                    it.recordID == BOOKMARK_LOCAL &&
                    it.signature.isNotEmpty()
            }
        )
        assertTrue(
            minted.any {
                it.recordTypeRaw == SyncTombstoneRecordType.SAVED_SEARCH &&
                    it.recordID == SEARCH_LOCAL &&
                    it.signature.isNotEmpty()
            }
        )
    }

    @Test
    fun importPackageReplaceThenMergeDoesNotResurrectBookmarkOrSavedSearch() = runTest {
        database.workDao().upsert(savedWork(WORK_K, "Keep").toEntity())
        database.bookmarkDao().upsert(
            Bookmark(
                id = BOOKMARK_LOCAL,
                title = "Local only",
                urlString = "https://example.com/local-only",
                dateAdded = FIXED_CLOCK
            ).toEntity()
        )
        database.savedSearchDao().upsert(
            SavedSearch(
                id = SEARCH_LOCAL,
                name = "Local only search",
                dateAdded = FIXED_CLOCK
            ).toEntity()
        )

        val replacePack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Snapshot K",
            tombstoneRecordId = TOMBSTONE_ID,
            ao3WorkId = 4242
        )
        backupRepository.importPackage(replacePack, BackupImportMode.REPLACE_LIBRARY)

        val stale = packageWithBookmarksAndSearches(
            workId = WORK_K,
            bookmarks = listOf(
                BackupBookmark(
                    title = "Local only",
                    urlString = "https://example.com/local-only",
                    dateAdded = "2026-01-01T00:00:00Z",
                    id = BOOKMARK_LOCAL
                )
            ),
            searches = listOf(
                BackupSavedSearch(
                    id = SEARCH_LOCAL,
                    name = "Local only search",
                    dateAdded = "2026-01-01T00:00:00Z"
                )
            )
        )
        backupRepository.importPackage(stale, BackupImportMode.MERGE)

        assertTrue(database.bookmarkDao().getAll().none { it.urlString == "https://example.com/local-only" })
        assertNull(database.savedSearchDao().getById(SEARCH_LOCAL))
    }

    @Test
    fun importPackageMergeDoesNotResurrectBookmarkOrSavedSearchWithLocalTombstone() = runTest {
        val now = Instant.parse("2026-06-01T00:00:00Z")
        database.syncTombstoneDao().upsert(
            TombstoneSigning.sign(
                SyncTombstone(
                    recordID = BOOKMARK_LOCAL,
                    recordTypeRaw = SyncTombstoneRecordType.BOOKMARK,
                    createdAt = now,
                    lastModifiedAt = now,
                    deletionReason = "bookmarkDeleted"
                )
            ).toEntity()
        )
        database.syncTombstoneDao().upsert(
            TombstoneSigning.sign(
                SyncTombstone(
                    recordID = SEARCH_LOCAL,
                    recordTypeRaw = SyncTombstoneRecordType.SAVED_SEARCH,
                    createdAt = now,
                    lastModifiedAt = now,
                    deletionReason = "savedSearchDeleted"
                )
            ).toEntity()
        )

        backupRepository.importPackage(
            packageWithBookmarksAndSearches(
                workId = WORK_K,
                bookmarks = listOf(
                    BackupBookmark(
                        title = "Deleted link",
                        urlString = "https://example.com/deleted",
                        dateAdded = "2026-01-01T00:00:00Z",
                        id = BOOKMARK_LOCAL
                    )
                ),
                searches = listOf(
                    BackupSavedSearch(
                        id = SEARCH_LOCAL,
                        name = "Deleted search",
                        dateAdded = "2026-01-01T00:00:00Z"
                    )
                )
            ),
            BackupImportMode.MERGE
        )

        assertTrue(database.bookmarkDao().getAll().none { it.id == BOOKMARK_LOCAL })
        assertNull(database.savedSearchDao().getById(SEARCH_LOCAL))
    }

    @Test
    fun importPackageInAppDeleteThenMergeDoesNotResurrectSavedSearch() = runTest {
        val repo = SavedSearchRepository(
            database.savedSearchDao(),
            clock = { FIXED_CLOCK },
            tombstoneDao = database.syncTombstoneDao(),
            uuidFactory = { "dddddddd-dddd-4ddd-8ddd-dddddddddddd" }
        )
        database.savedSearchDao().upsert(
            SavedSearch(
                id = SEARCH_LOCAL,
                name = "Mine",
                dateAdded = Instant.parse("2026-01-01T00:00:00Z")
            ).toEntity()
        )
        repo.delete(SEARCH_LOCAL)
        assertNull(database.savedSearchDao().getById(SEARCH_LOCAL))

        backupRepository.importPackage(
            packageWithBookmarksAndSearches(
                workId = WORK_K,
                bookmarks = emptyList(),
                searches = listOf(
                    BackupSavedSearch(
                        id = SEARCH_LOCAL,
                        name = "Mine",
                        dateAdded = "2026-01-01T00:00:00Z"
                    )
                )
            ),
            BackupImportMode.MERGE
        )
        assertNull(database.savedSearchDao().getById(SEARCH_LOCAL))
        assertTrue(
            database.syncTombstoneDao().getAll().any {
                it.recordTypeRaw == SyncTombstoneRecordType.SAVED_SEARCH &&
                    it.recordID == SEARCH_LOCAL &&
                    it.signature.isNotEmpty()
            }
        )
    }

    @Test
    fun importPackageMergeDoesNotOverwriteExistingOverlap() = runTest {
        seedLocalOverlapWork()
        val incoming = overlapPackage(
            title = "Incoming Title",
            lastModifiedAt = "2026-07-01T00:00:00Z",
            lastSpineIndex = 8,
            lastScrollFraction = 0.8,
            userTags = listOf("Incoming"),
            epubBytes = INCOMING_EPUB,
            tombstoneRecordId = WORK_J
        )

        val summary = backupRepository.importPackage(incoming, BackupImportMode.MERGE)

        val stored = database.workDao().getById(WORK_K)
        assertNotNull(stored)
        assertEquals("Local Title", stored?.title)
        assertEquals(3, stored?.lastSpineIndex)
        assertEquals(0.3, stored?.lastScrollFraction ?: -1.0, 0.0)
        assertEquals(listOf("Local"), database.tagDao().getTagsForWork(WORK_K).map { it.name })
        assertArrayEquals(
            "local-epub".toByteArray(),
            Files.readAllBytes(workFileStore.workEpubPath(WORK_K))
        )
        assertEquals(0, summary.worksUpdated)
        assertEquals(0, summary.worksCreated)
        assertTrue(
            "incoming unsigned tombstones must not be written to Room",
            database.syncTombstoneDao().getAll().isEmpty()
        )
    }

    @Test
    fun importPackageMergeUndeletesPendingDeletion() = runTest {
        database.workDao().upsert(
            savedWork(WORK_K, "Recently Deleted").copy(
                isDeleted = true,
                deletedAt = Instant.parse("2026-06-01T00:00:00Z"),
                permanentDeletionScheduledAt = Instant.parse("2026-08-30T00:00:00Z"),
                lastModifiedAt = Instant.parse("2026-06-01T00:00:00Z"),
                sourceUrl = "https://archiveofourown.org/works/4242"
            ).toEntity()
        )
        val incoming = overlapPackage(
            title = "Restored From File",
            lastModifiedAt = "2026-07-01T00:00:00Z",
            lastSpineIndex = 8,
            lastScrollFraction = 0.8,
            userTags = listOf("Incoming"),
            epubBytes = INCOMING_EPUB
        )

        val summary = backupRepository.importPackage(incoming, BackupImportMode.MERGE)

        val stored = database.workDao().getById(WORK_K)
        assertNotNull(stored)
        assertEquals(false, stored?.isDeleted)
        assertEquals(null, stored?.deletedAt)
        assertEquals("Restored From File", stored?.title)
        assertEquals(1, summary.worksUpdated)
        assertEquals(
            listOf("Incoming"),
            database.tagDao().getTagsForWork(WORK_K).map { it.name }
        )
        assertArrayEquals(
            INCOMING_EPUB,
            Files.readAllBytes(workFileStore.workEpubPath(WORK_K))
        )
    }

    @Test
    fun importPackageReconcileStillLwwUpdatesOverlap() = runTest {
        seedLocalOverlapWork()
        val incoming = overlapPackage(
            title = "Incoming Title",
            lastModifiedAt = "2026-07-01T00:00:00Z",
            lastSpineIndex = 8,
            lastScrollFraction = 0.8,
            userTags = listOf("Incoming"),
            epubBytes = INCOMING_EPUB
        )

        val summary = backupRepository.importPackage(incoming, BackupImportMode.RECONCILE)

        val stored = database.workDao().getById(WORK_K)
        assertNotNull(stored)
        assertEquals("Incoming Title", stored?.title)
        assertEquals(8, stored?.lastSpineIndex)
        assertEquals(0.8, stored?.lastScrollFraction ?: -1.0, 0.0)
        assertEquals(
            listOf("Incoming", "Local"),
            database.tagDao().getTagsForWork(WORK_K).map { it.name }.sorted()
        )
        assertArrayEquals(
            INCOMING_EPUB,
            Files.readAllBytes(workFileStore.workEpubPath(WORK_K))
        )
        assertEquals(1, summary.worksUpdated)
    }

    @Test
    fun importPackageMergeDoesNotAdoptIncomingTombstones() = runTest {
        val pack = packageWithWorkAndTombstone(
            workId = WORK_K,
            workTitle = "Should still insert",
            tombstoneRecordId = WORK_K,
            ao3WorkId = 4242
        )

        val summary = backupRepository.importPackage(pack, BackupImportMode.MERGE)

        assertEquals(1, summary.worksCreated)
        assertEquals(0, summary.worksSuppressed)
        assertNotNull(database.workDao().getById(WORK_K))
        assertTrue(
            "incoming unsigned tombstones must not be written to Room",
            database.syncTombstoneDao().getAll().isEmpty()
        )
    }

    @Test
    fun folderSyncIngestDoesNotAdoptIncomingTombstones() = runTest {
        val remoteWork = backupWork(WORK_K, "From sync folder", 4242)
        val remoteTombstone = BackupTombstone(
            id = TOMBSTONE_ID,
            recordID = WORK_K,
            recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
            createdAt = "2026-01-01T00:00:00Z",
            lastModifiedAt = "2026-01-01T00:00:00Z",
            sourceURL = "https://archiveofourown.org/works/4242",
            ao3WorkID = 4242
        )
        val manifest = KudosBackupManifest(
            version = BackupVersion.CURRENT,
            exportedAt = "2026-01-02T00:00:00Z",
            exportedBy = BackupExportedBy(
                platform = "android",
                appVersion = "test",
                schemaVersion = BackupVersion.CURRENT
            ),
            works = listOf(remoteWork),
            tombstones = listOf(remoteTombstone),
            settings = BackupSettingsPayload()
        )

        val kudos = ensureKudosLibrary()
        val worksDir = kudos.findFile(BackupPaths.WORKS_DIRECTORY)
            ?: kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        writeChild(
            kudos,
            BackupPaths.MANIFEST,
            "application/json",
            BackupJson.encodeToString(manifest).toByteArray()
        )
        writeChild(worksDir, "$WORK_K.epub", "application/epub+zip", "remote-epub".toByteArray())

        val result = syncRepository.runSync()
        assertTrue("sync: $result", result is SyncResult.Success)

        assertNotNull(
            "folder-sync must not skip a work present in the remote snapshot",
            database.workDao().getById(WORK_K)
        )
        assertTrue(
            "folder-sync must not insert the remote unsigned tombstone",
            database.syncTombstoneDao().getAll().isEmpty()
        )
    }

    @Test
    fun folderSyncIngestStillLwwUpdatesOverlap() = runTest {
        seedLocalOverlapWork()
        val remoteWork = backupWork(
            id = WORK_K,
            title = "From sync folder",
            ao3WorkId = 4242,
            lastModifiedAt = "2026-07-01T00:00:00Z"
        ).copy(
            lastSpineIndex = 8,
            lastScrollFraction = 0.8,
            lastReadDate = "2026-07-01T00:00:00Z",
            progressModifiedAt = "2026-07-01T00:00:00Z",
            userTags = listOf("Incoming")
        )
        val remoteTombstone = BackupTombstone(
            id = TOMBSTONE_ID,
            recordID = WORK_K,
            recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
            createdAt = "2026-01-01T00:00:00Z",
            lastModifiedAt = "2026-01-01T00:00:00Z",
            sourceURL = "https://archiveofourown.org/works/4242",
            ao3WorkID = 4242
        )
        val manifest = KudosBackupManifest(
            version = BackupVersion.CURRENT,
            exportedAt = "2026-07-02T00:00:00Z",
            exportedBy = BackupExportedBy(
                platform = "android",
                appVersion = "test",
                schemaVersion = BackupVersion.CURRENT
            ),
            works = listOf(remoteWork),
            tombstones = listOf(remoteTombstone),
            settings = BackupSettingsPayload()
        )

        val kudos = ensureKudosLibrary()
        val worksDir = kudos.findFile(BackupPaths.WORKS_DIRECTORY)
            ?: kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        writeChild(
            kudos,
            BackupPaths.MANIFEST,
            "application/json",
            BackupJson.encodeToString(manifest).toByteArray()
        )
        writeChild(worksDir, "$WORK_K.epub", "application/epub+zip", "remote-epub".toByteArray())

        val result = syncRepository.runSync()
        assertTrue("sync: $result", result is SyncResult.Success)

        val stored = database.workDao().getById(WORK_K)
        assertEquals("From sync folder", stored?.title)
        assertEquals(8, stored?.lastSpineIndex)
        assertEquals(0.8, stored?.lastScrollFraction ?: -1.0, 0.0)
        assertTrue(
            "folder-sync must not insert the remote unsigned tombstone",
            database.syncTombstoneDao().getAll().isEmpty()
        )
    }

    private suspend fun seedLocalOverlapWork() {
        database.workDao().upsert(
            savedWork(WORK_K, "Local Title").copy(
                lastSpineIndex = 3,
                lastScrollFraction = 0.3,
                lastReadDate = Instant.parse("2026-01-01T00:00:00Z"),
                progressModifiedAt = Instant.parse("2026-01-01T00:00:00Z"),
                lastModifiedAt = Instant.parse("2026-01-01T00:00:00Z"),
                sourceUrl = "https://archiveofourown.org/works/4242"
            ).toEntity()
        )
        database.tagDao().upsert(
            TagEntity(id = LOCAL_TAG_ID, name = "Local", dateCreated = FIXED_CLOCK)
        )
        database.tagDao().addToWork(WorkTagCrossRef(workId = WORK_K, tagId = LOCAL_TAG_ID))
        workFileStore.writeWorkEpub(WORK_K, "local-epub".toByteArray())
    }

    private fun overlapPackage(
        title: String,
        lastModifiedAt: String,
        lastSpineIndex: Int,
        lastScrollFraction: Double,
        userTags: List<String>,
        epubBytes: ByteArray,
        tombstoneRecordId: String = TOMBSTONE_ID
    ): KudosBackupPackage {
        return KudosBackupPackage(
            manifest = KudosBackupManifest(
                version = BackupVersion.CURRENT,
                exportedAt = "2026-07-02T00:00:00Z",
                exportedBy = BackupExportedBy(
                    platform = "android",
                    appVersion = "test",
                    schemaVersion = BackupVersion.CURRENT
                ),
                works = listOf(
                    backupWork(WORK_K, title, 4242, lastModifiedAt).copy(
                        lastSpineIndex = lastSpineIndex,
                        lastScrollFraction = lastScrollFraction,
                        lastReadDate = lastModifiedAt,
                        progressModifiedAt = lastModifiedAt,
                        userTags = userTags
                    )
                ),
                tombstones = listOf(
                    BackupTombstone(
                        id = TOMBSTONE_ID,
                        recordID = tombstoneRecordId,
                        recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
                        createdAt = lastModifiedAt,
                        lastModifiedAt = lastModifiedAt,
                        sourceURL = "https://archiveofourown.org/works/111",
                        ao3WorkID = 111
                    )
                ),
                settings = BackupSettingsPayload()
            ),
            epubFilesByWorkId = mapOf(WORK_K to epubBytes)
        )
    }

    private fun packageWithBookmarksAndSearches(
        workId: String,
        bookmarks: List<BackupBookmark>,
        searches: List<BackupSavedSearch>
    ): KudosBackupPackage {
        return KudosBackupPackage(
            manifest = KudosBackupManifest(
                version = BackupVersion.CURRENT,
                exportedAt = "2026-06-26T12:00:00Z",
                exportedBy = BackupExportedBy(
                    platform = "android",
                    appVersion = "test",
                    schemaVersion = BackupVersion.CURRENT
                ),
                works = listOf(backupWork(workId, "Keep", 4242)),
                bookmarks = bookmarks,
                savedSearches = searches,
                settings = BackupSettingsPayload()
            )
        )
    }

    private fun packageWithWorkAndTombstone(
        workId: String,
        workTitle: String,
        tombstoneRecordId: String,
        ao3WorkId: Int,
        lastModifiedAt: String = "2026-01-01T00:00:00Z"
    ): KudosBackupPackage {
        return KudosBackupPackage(
            manifest = KudosBackupManifest(
                version = BackupVersion.CURRENT,
                exportedAt = "2026-06-26T12:00:00Z",
                exportedBy = BackupExportedBy(
                    platform = "android",
                    appVersion = "test",
                    schemaVersion = BackupVersion.CURRENT
                ),
                works = listOf(backupWork(workId, workTitle, ao3WorkId, lastModifiedAt)),
                savedSearches = emptyList(),
                tombstones = listOf(
                    BackupTombstone(
                        id = TOMBSTONE_ID,
                        recordID = tombstoneRecordId,
                        recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
                        createdAt = lastModifiedAt,
                        lastModifiedAt = lastModifiedAt,
                        sourceURL = "https://archiveofourown.org/works/$ao3WorkId",
                        ao3WorkID = ao3WorkId
                    )
                ),
                settings = BackupSettingsPayload()
            ),
            epubFilesByWorkId = mapOf(workId to "epub".toByteArray())
        )
    }

    private fun backupWork(
        id: String,
        title: String,
        ao3WorkId: Int,
        lastModifiedAt: String = "2026-01-01T00:00:00Z"
    ): BackupWork {
        return BackupWork(
            id = id,
            title = title,
            author = "Author",
            sourceURL = "https://archiveofourown.org/works/$ao3WorkId",
            dateAdded = lastModifiedAt,
            isSaved = true,
            hasEPUB = true,
            lastModifiedAt = lastModifiedAt,
            ao3WorkID = ao3WorkId
        )
    }

    private fun savedWork(id: String, title: String): SavedWork {
        return SavedWork(
            id = id,
            title = title,
            author = "Author",
            dateAdded = FIXED_CLOCK,
            isSaved = true,
            hasEpub = true
        )
    }

    private fun ensureKudosLibrary(): DocumentFile {
        val root = DocumentFile.fromTreeUri(context, treeUri)
            ?: error("fromTreeUri returned null for $treeUri")
        return root.findFile("KudosLibrary")
            ?: root.createDirectory("KudosLibrary")
            ?: error("Could not create KudosLibrary")
    }

    private fun writeChild(dir: DocumentFile, name: String, mime: String, bytes: ByteArray) {
        val file = dir.findFile(name) ?: dir.createFile(mime, name)
            ?: error("createFile failed for $name")
        context.contentResolver.openOutputStream(file.uri, "wt")?.use { output ->
            output.write(bytes)
            output.flush()
        } ?: error("openOutputStream failed for $name")
    }

    companion object {
        private val FIXED_CLOCK: Instant = Instant.parse("2026-06-26T12:00:00Z")
        private const val WORK_J = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        private const val WORK_K = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        private const val TOMBSTONE_ID = "33333333-3333-4333-8333-333333333333"
        private const val LOCAL_TAG_ID = "44444444-4444-4444-8444-444444444444"
        private const val ANN_EXISTING = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        private const val ANN_NEW = "66666666-6666-4666-8666-666666666666"
        private const val BOOKMARK_LOCAL = "77777777-7777-4777-8777-777777777777"
        private const val SEARCH_LOCAL = "55555555-5555-4555-8555-555555555555"
    }
}
