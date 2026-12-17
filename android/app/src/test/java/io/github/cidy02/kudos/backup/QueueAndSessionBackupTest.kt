package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.entity.QueueSourceEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import java.time.Instant
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * DATA-4: reading-session snapshot and chapter timing, membership state and origin (and X-4),
 * collection and saved-search clocks, smart-queue rules, and queue sources with their
 * `.queueSource` tombstones. Each test names the iOS test it mirrors (KudosTests/
 * ReadingLogBackupTests.swift, QueueSourceBackupTests.swift, SmartQueuePersistenceTests.swift,
 * QueueSortNewSyncTests.swift, CollectionMembershipDeletionTests.swift). Pure merges; invented content.
 */
class QueueAndSessionBackupTest {
    private val now = Instant.parse("2026-11-06T00:00:00Z")
    private fun at(seconds: Long): Instant = Instant.parse("2026-11-01T00:00:00Z").plusSeconds(seconds)

    @Before
    fun signingKey() {
        val key = Ed25519Sign.KeyPair.newKeyPair()
        TombstoneSigning.initializeWithRawKeyPair(key.privateKey, key.publicKey)
    }

    @After
    fun resetSigningKey() = TombstoneSigning.resetForTests()

    // region helpers

    private fun json(snapshot: BackupLibrarySnapshot): String =
        BackupJson.encodeToString(KudosBackupManifest.serializer(), snapshot.toV2Manifest(exportedAt = now.minusSeconds(60)))

    private fun archive(snapshot: BackupLibrarySnapshot): KudosBackupManifest =
        BackupValidator.validateManifest(BackupJson.decodeFromString(KudosBackupManifest.serializer(), json(snapshot)), now)

    private fun root(snapshot: BackupLibrarySnapshot): JsonObject = BackupJson.parseToJsonElement(json(snapshot)).jsonObject

    private fun merge(
        local: BackupLibrarySnapshot,
        manifest: KudosBackupManifest,
        mode: BackupImportMode = BackupImportMode.RECONCILE
    ): BackupMergeResult = BackupMergeService.merge(local, KudosBackupPackage(manifest = manifest), mode, now)

    private fun session(n: Int, modifiedAt: Instant = at(100)) = ReadingSessionEntity(
        id = uuid(n), workID = uuid(900), workTitle = "Invented", startedAt = at(0), endedAt = at(50),
        lastModifiedAt = modifiedAt
    )

    private val work = SavedWork(id = uuid(1), title = "Invented work", author = "Someone", dateAdded = at(0))
    private val queue = ReadingQueue(id = uuid(2), name = "Queue", dateCreated = at(0), dateUpdated = at(0))

    private fun membership(id: Int, modifiedAt: Instant, sort: Int = 0, note: String = "") = ReadingQueueMembership(
        id = uuid(id), queueID = queue.id, workID = work.id, queuedAt = at(1), lastModifiedAt = modifiedAt,
        sortOrderInQueue = sort, note = note
    )

    private fun author(
        id: Int,
        name: String,
        queueId: String = queue.id,
        added: Instant = at(10),
        targetKey: String? = "user:$name"
    ) = QueueSourceEntity(
        id = uuid(id), queueID = queueId, sourceKindRaw = "author", targetKey = targetKey,
        displayName = name, authorUsername = name, dateAdded = added
    )

    private fun deletion(recordId: String, deletedAt: Instant): SyncTombstone = TombstoneSigning.sign(
        SyncTombstone(
            id = uuid(nextMarker++), recordID = recordId, recordTypeRaw = SyncTombstoneRecordType.QUEUE_SOURCE,
            createdAt = deletedAt, lastModifiedAt = deletedAt, deletionReason = "queueSourceDeleted"
        )
    )

    private var nextMarker = 9000

    // endregion

    // region Reading sessions

    @Test
    fun snapshotAndChapterTimingRoundTrip() {
        // ReadingLogBackupTests.sessionsFavoritesAndWatermarksRoundTrip (the T-536 snapshot and D7 timing).
        val recorded = session(10).copy(
            fandoms = listOf("Fandom A"), relationships = listOf("A/B"), characters = listOf("A"),
            freeformTags = listOf("Fluff"), rating = "General Audiences", warnings = listOf("No Warnings"),
            categories = listOf("Gen"), authorAccounts = listOf("someone"), language = "English",
            isCompleteAtVisit = true, metadataSnapshotRecorded = true, ao3SeriesID = null, seriesPosition = 2,
            publishedYear = 2020, chapterSecondsJSON = """{"0":12.5,"1":40}""", chapterWordsJSON = """{"0":1000,"1":2000}""",
            skimmedChaptersJSON = "[]", skimmedStoryChaptersJSON = "[1]", reachedStoryChaptersJSON = "[1,2]",
            endedAtChapterEnd = true, peekedAtEnding = false
        )
        val written = root(BackupLibrarySnapshot(readingSessions = listOf(recorded)))
            .getValue("readingSessions").jsonArray.single().jsonObject
        // iOS writes the `Int??` keys whenever a snapshot was recorded, a missing value as null.
        assertEquals(JsonNull, written["ao3SeriesID"])
        assertEquals(JsonPrimitive(2020), written["publishedYear"])
        assertEquals(JsonPrimitive(true), written["metadataSnapshotRecorded"])

        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(readingSessions = listOf(recorded))))
            .snapshot.readingSessions.single()
        assertEquals(recorded, restored)
    }

    @Test
    fun anUnrecordedSnapshotAndTimingWriteNoKeys() {
        // ReadingLogBackupTests.defaultInsightsFieldsAreAbsentFromManifest.
        val written = root(BackupLibrarySnapshot(readingSessions = listOf(session(10))))
            .getValue("readingSessions").jsonArray.single().jsonObject
        listOf(
            "fandoms", "rating", "language", "isCompleteAtVisit", "metadataSnapshotRecorded", "ao3SeriesID",
            "seriesPosition", "publishedYear", "chapterSecondsJSON", "reachedStoryChaptersJSON", "endedAtChapterEnd"
        ).forEach { assertFalse(it, it in written) }
    }

    @Test
    fun chapterTimingFillsOnlyWhatTheRowLacksWhateverTheClocks() {
        // KudosBackup `applyChapterTiming(fillOnly: true)`: Merge and an older-clock Reconcile.
        val local = session(10, modifiedAt = at(500)).copy(chapterWordsJSON = """{"0":10}""", reachedStoryChaptersJSON = "[3]")
        val older = session(10, modifiedAt = at(100)).copy(
            chapterSecondsJSON = """{"0":30}""", chapterWordsJSON = """{"0":999}""",
            reachedStoryChaptersJSON = "[1,3]", endedAtChapterEnd = true
        )
        for (mode in listOf(BackupImportMode.MERGE, BackupImportMode.RECONCILE)) {
            val merged = merge(BackupLibrarySnapshot(readingSessions = listOf(local)),
                archive(BackupLibrarySnapshot(readingSessions = listOf(older))), mode).snapshot.readingSessions.single()
            assertEquals(mode.name, """{"0":30}""", merged.chapterSecondsJSON)
            assertEquals(mode.name, """{"0":10}""", merged.chapterWordsJSON)
            assertEquals(mode.name, "[1,3]", merged.reachedStoryChaptersJSON)
            assertEquals(mode.name, true, merged.endedAtChapterEnd)
            assertEquals(mode.name, at(500), merged.lastModifiedAt)
        }
    }

    @Test
    fun malformedOrOutOfRangeTimingNeverLandsOnARow() {
        // ChapterTiming.isValidSeconds / isValidWords / isValidList.
        assertFalse(ChapterTiming.isValidSeconds("""{"0":-1}"""))
        assertFalse(ChapterTiming.isValidSeconds("""{"100001":1}"""))
        assertFalse(ChapterTiming.isValidSeconds("""{"1":1,"01":2}"""))
        assertFalse(ChapterTiming.isValidSeconds("""{"0":"1"}"""))
        assertTrue(ChapterTiming.isValidSeconds("""{"0":1.5,"7":604800}"""))
        assertFalse(ChapterTiming.isValidWords("""{"0":1.5}"""))
        assertFalse(ChapterTiming.isValidList("[1,-2]"))
        assertFalse(ChapterTiming.isValidList(""))
        assertTrue(ChapterTiming.isValidList("[]"))
        assertEquals(listOf(1, 3), ChapterTiming.decodeList("[3,1,3]"))

        val damaged = session(10, modifiedAt = at(500)).copy(chapterSecondsJSON = """{"0":-5}""", skimmedChaptersJSON = "nope")
        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(readingSessions = listOf(damaged))))
            .snapshot.readingSessions.single()
        assertNull(restored.chapterSecondsJSON)
        assertNull(restored.skimmedChaptersJSON)
    }

    @Test
    fun aNewerSittingWithoutSnapshotKeysKeepsTheLocalSnapshot() {
        // ReadingLogBackupTests.recordedDefaultsReplaceOlderValuesOnExistingRows: `archived ?? local`.
        val local = session(10, modifiedAt = at(100)).copy(
            fandoms = listOf("Kept"), metadataSnapshotRecorded = true, ao3SeriesID = 7, publishedYear = 2019,
            chapterSecondsJSON = """{"0":5}"""
        )
        val newerWithoutSnapshot = session(10, modifiedAt = at(300)).copy(chapterTitle = "Newer")
        val kept = merge(BackupLibrarySnapshot(readingSessions = listOf(local)),
            archive(BackupLibrarySnapshot(readingSessions = listOf(newerWithoutSnapshot)))).snapshot.readingSessions.single()
        assertEquals("Newer", kept.chapterTitle)
        assertEquals(listOf("Kept"), kept.fandoms)
        assertEquals(7, kept.ao3SeriesID)
        assertEquals("""{"0":5}""", kept.chapterSecondsJSON)

        // A newer recorded snapshot whose series is none clears it (present JSON null).
        val newerRecorded = newerWithoutSnapshot.copy(metadataSnapshotRecorded = true, ao3SeriesID = null, fandoms = listOf("New"))
        val cleared = merge(BackupLibrarySnapshot(readingSessions = listOf(local)),
            archive(BackupLibrarySnapshot(readingSessions = listOf(newerRecorded)))).snapshot.readingSessions.single()
        assertNull(cleared.ao3SeriesID)
        assertEquals(listOf("New"), cleared.fandoms)
        assertNull(cleared.publishedYear) // the recorded snapshot wrote publishedYear: null
    }

    // endregion

    // region Memberships

    @Test
    fun membershipStateAndOriginRoundTrip() {
        // QueueSortNewSyncTests: a sorted-in `new` membership and its search origin survive a sync.
        val sorted = membership(3, at(100)).copy(
            stateRaw = "new", stateWasRecorded = true, originKindRaw = "search", originSearchID = uuid(50),
            originLabel = "  Sync search  "
        )
        val snapshot = BackupLibrarySnapshot(works = listOf(work), readingQueues = listOf(queue), readingQueueMemberships = listOf(sorted))
        val written = root(snapshot).getValue("readingQueueMemberships").jsonArray.single().jsonObject
        assertEquals(JsonPrimitive("new"), written["stateRaw"])
        assertEquals(JsonPrimitive(true), written["stateWasRecorded"])
        assertEquals(JsonPrimitive("Sync search"), written["originLabel"])

        val restored = merge(BackupLibrarySnapshot(), archive(snapshot)).snapshot.readingQueueMemberships.single()
        assertEquals("new", restored.stateRaw)
        assertTrue(restored.stateWasRecorded)
        assertEquals("search", restored.originKindRaw)
        assertEquals(uuid(50), restored.originSearchID)
        assertEquals("Sync search", restored.originLabel)

        // An unrecorded `inLine` membership writes neither key, so older archives stay byte-identical.
        val plain = root(snapshot.copy(readingQueueMemberships = listOf(membership(3, at(100)))))
            .getValue("readingQueueMemberships").jsonArray.single().jsonObject
        assertFalse("stateRaw" in plain)
        assertFalse("stateWasRecorded" in plain)
        assertFalse("originKindRaw" in plain)
    }

    @Test
    fun aNewerArchiveWithoutStateKeysKeepsTheLocalState() {
        // KudosBackupReadingQueueMembership: an absent key is an older writer, not a sort into `inLine`.
        val local = membership(3, at(100)).copy(stateRaw = "new", stateWasRecorded = true, originKindRaw = "manual", originLabel = "Mine")
        val newer = membership(3, at(300), sort = 4)
        val merged = merge(
            BackupLibrarySnapshot(works = listOf(work), readingQueues = listOf(queue), readingQueueMemberships = listOf(local)),
            archive(BackupLibrarySnapshot(works = listOf(work), readingQueues = listOf(queue), readingQueueMemberships = listOf(newer)))
        ).snapshot.readingQueueMemberships.single()
        assertEquals(4, merged.sortOrderInQueue)
        assertEquals("new", merged.stateRaw)
        assertEquals("Mine", merged.originLabel)
    }

    @Test
    fun theSameWorkAddedToTheSameQueueOnTwoDevicesLeavesOneMembershipWithTheLocalId() {
        // X-4, iOS `work.queueMemberships.first(where: queue matches)`; fixture b1.
        val local = BackupLibrarySnapshot(
            works = listOf(work), readingQueues = listOf(queue),
            readingQueueMemberships = listOf(membership(3, at(100), sort = 1))
        )
        val peer = archive(local.copy(readingQueueMemberships = listOf(membership(4, at(200), sort = 5, note = "peer"))))

        val reconciled = merge(local, peer).snapshot.readingQueueMemberships.single()
        assertEquals(uuid(3), reconciled.id)
        assertEquals(5, reconciled.sortOrderInQueue)
        assertEquals("peer", reconciled.note)
        assertEquals(at(1), reconciled.queuedAt)

        val merged = merge(local, peer, BackupImportMode.MERGE).snapshot.readingQueueMemberships.single()
        assertEquals(uuid(3), merged.id)
        assertEquals(1, merged.sortOrderInQueue)

        val replaced = merge(local, peer, BackupImportMode.REPLACE_LIBRARY)
        assertEquals(listOf(uuid(3)), replaced.snapshot.readingQueueMemberships.map { it.id })
        assertEquals(5, replaced.snapshot.readingQueueMemberships.single().sortOrderInQueue)
    }

    // endregion

    // region Collections and saved searches

    @Test
    fun aCollectionKeepsTheNewerMembershipClockInEveryMode() {
        // KudosBackup collection restore: `max(local ?? incoming, incoming)`; an absent key keeps local.
        val local = WorkCollection(id = uuid(20), name = "Shelf", dateAdded = at(0), lastModifiedAt = at(0), lastMembershipChangedAt = at(300))
        val older = local.copy(lastModifiedAt = at(500), lastMembershipChangedAt = at(100))
        val newer = local.copy(lastModifiedAt = at(500), lastMembershipChangedAt = at(700))
        BackupImportMode.values().forEach { mode ->
            val kept = merge(BackupLibrarySnapshot(collections = listOf(local)), archive(BackupLibrarySnapshot(collections = listOf(older))), mode)
            assertEquals(mode.name, at(300), kept.snapshot.collections.single().lastMembershipChangedAt)
            val moved = merge(BackupLibrarySnapshot(collections = listOf(local)), archive(BackupLibrarySnapshot(collections = listOf(newer))), mode)
            assertEquals(mode.name, at(700), moved.snapshot.collections.single().lastMembershipChangedAt)
        }
        val absent = merge(BackupLibrarySnapshot(collections = listOf(local)),
            archive(BackupLibrarySnapshot(collections = listOf(older.copy(lastMembershipChangedAt = null)))))
        assertEquals(at(300), absent.snapshot.collections.single().lastMembershipChangedAt)
    }

    @Test
    fun aSavedSearchVisitMovesForwardAndReplaceTakesTheArchives() {
        // QueueSourceBackupTests.sourceFieldsRoundTripAndLegacyKeysPreserveStoredValues (lastOpenedAt).
        val local = SavedSearch(id = uuid(30), name = "Search", dateAdded = at(0), lastOpenedAt = at(300))
        val older = archive(BackupLibrarySnapshot(savedSearches = listOf(local.copy(lastOpenedAt = at(100)))))
        assertEquals(at(300), merge(BackupLibrarySnapshot(savedSearches = listOf(local)), older).snapshot.savedSearches.single().lastOpenedAt)
        assertEquals(at(100), merge(BackupLibrarySnapshot(savedSearches = listOf(local)), older, BackupImportMode.REPLACE_LIBRARY)
            .snapshot.savedSearches.single().lastOpenedAt)
        val never = archive(BackupLibrarySnapshot(savedSearches = listOf(local.copy(lastOpenedAt = null))))
        assertFalse("lastOpenedAt" in root(BackupLibrarySnapshot(savedSearches = listOf(local.copy(lastOpenedAt = null))))
            .getValue("savedSearches").jsonArray.single().jsonObject)
        assertEquals(at(300), merge(BackupLibrarySnapshot(savedSearches = listOf(local)), never, BackupImportMode.REPLACE_LIBRARY)
            .snapshot.savedSearches.single().lastOpenedAt)
    }

    // endregion

    // region Smart queues

    @Test
    fun smartRulesRoundTripAndAnOlderArchiveDoesNotClearThem() {
        // SmartQueuePersistenceTests.backupRoundTripKeepsKindAndRulesAndAnOlderArchiveDoesNotClearThem.
        val smart = queue.copy(kindRaw = ReadingQueueKind.SMART, smartRulesJSON = """{"fandoms":["A"]}""", keepsWorksOffline = true)
        val written = root(BackupLibrarySnapshot(readingQueues = listOf(smart))).getValue("readingQueues").jsonArray.single().jsonObject
        assertEquals(JsonPrimitive("""{"fandoms":["A"]}"""), written["smartRulesJSON"])
        // SmartQueuePersistenceTests.exportOmitsSmartQueueMembershipsAndKeepOffline.
        assertEquals(JsonPrimitive(false), written["keepsWorksOffline"])

        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(readingQueues = listOf(smart))))
            .snapshot.readingQueues.single()
        assertEquals(ReadingQueueKind.SMART, restored.kindRaw)
        assertEquals(smart.smartRulesJSON, restored.smartRulesJSON)

        val newerWithoutRules = smart.copy(smartRulesJSON = null, name = "Renamed", dateUpdated = at(900))
        BackupImportMode.values().forEach { mode ->
            val kept = merge(BackupLibrarySnapshot(readingQueues = listOf(smart)),
                archive(BackupLibrarySnapshot(readingQueues = listOf(newerWithoutRules))), mode).snapshot.readingQueues.single()
            assertEquals(mode.name, smart.smartRulesJSON, kept.smartRulesJSON)
        }
    }

    @Test
    fun anOlderCustomDowngradeDoesNotConvertALocalSmartQueueAndACustomQueueCarriesNoRules() {
        // SmartQueuePersistenceTests.olderIOSCustomDowngradeDoesNotConvertLocalSmartQueue and
        // customHybridWithRulesNeverDowngradesOrCarriesRules.
        val smart = queue.copy(kindRaw = ReadingQueueKind.SMART, smartRulesJSON = """{"r":1}""")
        val downgraded = queue.copy(kindRaw = ReadingQueueKind.CUSTOM, name = "Newer", dateUpdated = at(900))
        val kept = merge(BackupLibrarySnapshot(readingQueues = listOf(smart)),
            archive(BackupLibrarySnapshot(readingQueues = listOf(downgraded)))).snapshot.readingQueues.single()
        assertEquals(ReadingQueueKind.SMART, kept.kindRaw)
        assertEquals("Newer", kept.name)

        val hybrid = queue.copy(smartRulesJSON = """{"r":1}""")
        val written = root(BackupLibrarySnapshot(readingQueues = listOf(hybrid))).getValue("readingQueues").jsonArray.single().jsonObject
        assertFalse("smartRulesJSON" in written)
        val incomingRules = BackupLibrarySnapshot(readingQueues = listOf(queue.copy(kindRaw = ReadingQueueKind.SMART,
            smartRulesJSON = """{"r":2}""", dateUpdated = at(900))))
        val custom = merge(BackupLibrarySnapshot(readingQueues = listOf(queue)), archive(incomingRules)).snapshot.readingQueues.single()
        // The archive's smart kind wins on recency; a queue that is smart takes its rules.
        assertEquals(ReadingQueueKind.SMART, custom.kindRaw)
        assertEquals("""{"r":2}""", custom.smartRulesJSON)
    }

    @Test
    fun aSmartQueueRefusesMembershipsAndSources() {
        // SmartQueuePersistenceTests.restoreRefusesSmartQueueMembershipsKeepOfflineAndSearchSources.
        val smart = queue.copy(kindRaw = ReadingQueueKind.SMART, smartRulesJSON = "{}")
        val search = SavedSearch(id = uuid(30), name = "Search", dateAdded = at(0))
        val peer = BackupLibrarySnapshot(
            works = listOf(work), readingQueues = listOf(queue), savedSearches = listOf(search),
            readingQueueMemberships = listOf(membership(3, at(100))),
            queueSources = listOf(author(40, "alice"), QueueSourceEntity(id = uuid(41), queueID = queue.id, searchID = search.id))
        )
        val result = merge(
            BackupLibrarySnapshot(works = listOf(work), readingQueues = listOf(smart), savedSearches = listOf(search),
                queueSources = listOf(author(42, "stray"))),
            archive(peer)
        ).snapshot
        assertTrue(result.readingQueueMemberships.isEmpty())
        assertTrue(result.queueSources.isEmpty())
        assertNull(result.readingQueues.single().sourcesModifiedAt)
    }

    // endregion

    // region Queue sources

    @Test
    fun allFourKindsAndUnknownKindsRoundTrip() {
        // QueueSourceBackupTests.allFourKindsAndUnknownKindsRoundTripWithoutBumpingVersion.
        val search = SavedSearch(id = uuid(30), name = "Search", dateAdded = at(0), lastOpenedAt = at(5))
        val future = QueueSourceEntity(
            id = uuid(43), queueID = queue.id, sourceKindRaw = "collection", targetKey = "collection:x",
            dateAdded = at(10), unknownPayloadJSON = """{"futureKey":{"b":1,"a":[true,null]}}"""
        )
        val sources = listOf(
            QueueSourceEntity(id = uuid(41), queueID = queue.id, searchID = search.id, lastCheckedAt = at(4), newResultCount = 3),
            author(40, "alice"),
            QueueSourceEntity(id = uuid(44), queueID = queue.id, sourceKindRaw = "series", targetKey = "series:12", ao3SeriesID = 12, dateAdded = at(10)),
            QueueSourceEntity(id = uuid(45), queueID = queue.id, sourceKindRaw = "tag", targetKey = "tag:fluff", tagName = "Fluff",
                tagCategoryRaw = "freeform", dateAdded = at(10), lastOpenedAt = at(20), lastCheckedAt = at(30), newResultCount = 2),
            future
        )
        val snapshot = BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(searchSourcesModifiedAt = at(10), sourcesModifiedAt = at(11))),
            savedSearches = listOf(search), queueSources = sources
        )
        val written = root(snapshot).getValue("readingQueues").jsonArray.single().jsonObject
        val entries = written.getValue("sources").jsonArray.map { it.jsonObject }
        assertEquals(listOf("author", "collection", "series", "tag"), entries.map { it.getValue("kindRaw").jsonPrimitive.content })
        val unknown = entries[1]
        assertEquals(listOf("id", "kindRaw", "targetKey", "dateAdded", "futureKey"), unknown.keys.toList())
        assertEquals(1, written.getValue("searchSources").jsonArray.size)

        val restored = merge(BackupLibrarySnapshot(savedSearches = listOf(search)), archive(snapshot)).snapshot
        // A saved-search link travels without an id (iOS `KudosBackupQueueSearchLink`), so it gets a new one.
        val restoredLink = restored.queueSources.single { it.searchID != null }
        assertEquals(at(4), restoredLink.lastCheckedAt)
        assertEquals(0, restoredLink.newResultCount) // the search was opened after the check
        assertEquals(sources.drop(1).map { it.id }.toSet(), restored.queueSources.filter { it.searchID == null }.map { it.id }.toSet())
        val tag = restored.queueSources.single { it.sourceKindRaw == "tag" }
        assertEquals(sources[3], tag)
        assertEquals("""{"futureKey":{"a":[true,null],"b":1}}""", restored.queueSources.single { it.id == future.id }.unknownPayloadJSON)
        val again = root(restored).getValue("readingQueues").jsonArray.single().jsonObject
        assertEquals(written.getValue("sources"), again.getValue("sources"))
        // iOS sets `sourcesModifiedAt` only in Replace; a Reconcile takes the saved-search list's stamp.
        assertNull(restored.readingQueues.single().sourcesModifiedAt)
        assertEquals(at(10), restored.readingQueues.single().searchSourcesModifiedAt)
    }

    @Test
    fun unrecordedSourcesWriteNoKeysAndAnAbsentKeyKeepsLocalSources() {
        // QueueSourceBackupTests.absentSourcesKeyPreservesLocalAndUnrecordedOmitsKeysAndClearingTravels.
        val written = root(BackupLibrarySnapshot(readingQueues = listOf(queue))).getValue("readingQueues").jsonArray.single().jsonObject
        listOf("sources", "sourcesModifiedAt", "searchSources", "searchSourcesModifiedAt", "smartRulesJSON")
            .forEach { assertFalse(it, it in written) }

        val local = BackupLibrarySnapshot(readingQueues = listOf(queue.copy(sourcesModifiedAt = at(5))), queueSources = listOf(author(40, "alice")))
        BackupImportMode.values().forEach { mode ->
            val kept = merge(local, archive(BackupLibrarySnapshot(readingQueues = listOf(queue))), mode).snapshot
            assertEquals(mode.name, listOf(uuid(40)), kept.queueSources.map { it.id })
        }
        // Clearing travels as an empty, stamped list: Replace takes it.
        val cleared = archive(BackupLibrarySnapshot(readingQueues = listOf(queue.copy(sourcesModifiedAt = at(9)))))
        assertTrue(cleared.readingQueues!!.single().sources!!.isEmpty())
        assertTrue(merge(local, cleared, BackupImportMode.REPLACE_LIBRARY).snapshot.queueSources.isEmpty())
    }

    @Test
    fun mergeAndReconcileUnionSourcesAndNeverDeleteLocalOnes() {
        // QueueSourceBackupTests.mergeAndReconcileUnionSourcesAndNeverDeleteLocalOnes.
        val local = BackupLibrarySnapshot(readingQueues = listOf(queue), queueSources = listOf(author(40, "alice")))
        val peer = archive(BackupLibrarySnapshot(readingQueues = listOf(queue.copy(sourcesModifiedAt = at(900))),
            queueSources = listOf(author(41, "bob"), author(42, "Alice", targetKey = "user:alice"))))
        listOf(BackupImportMode.MERGE, BackupImportMode.RECONCILE).forEach { mode ->
            val names = merge(local, peer, mode).snapshot.queueSources.map { it.authorUsername }.toSet()
            assertEquals(mode.name, setOf("alice", "bob"), names)
        }
    }

    @Test
    fun aRemovalTravelsAsItsOwnTombstoneAndANewerReAddSurvives() {
        // QueueSourceBackupTests.aRemovalTravelsAsItsOwnTombstoneAndANewerReAddSurvives.
        val removal = deletion(QueueSourceRules.tombstoneId(queue, "author|user:alice"), at(5_000))
        val local = BackupLibrarySnapshot(
            readingQueues = listOf(queue), queueSources = listOf(author(40, "alice", added = at(1_000)), author(41, "bob", added = at(1_000))),
            tombstones = listOf(removal)
        )
        val peer = archive(BackupLibrarySnapshot(readingQueues = listOf(queue.copy(sourcesModifiedAt = at(6_000))),
            queueSources = listOf(author(42, "carol", added = at(6_000)), author(43, "alice", added = at(4_000)))))
        val names = merge(local, peer).snapshot.queueSources.map { it.authorUsername }.toSet()
        assertEquals(setOf("bob", "carol"), names)

        // QueueSourceBackupTests.anIncomingReAddNewerThanTheRemovalIsAdmitted.
        val reAdd = archive(BackupLibrarySnapshot(readingQueues = listOf(queue), queueSources = listOf(author(44, "alice", added = at(9_000)))))
        assertTrue(merge(local, reAdd).snapshot.queueSources.any { it.authorUsername == "alice" })
    }

    @Test
    fun aWantToReadRemovalReachesAnotherDevicesWantToRead() {
        // QueueSourceBackupTests.aWantToReadRemovalReachesAnotherDevicesWantToRead: a fixed scope.
        val mine = ReadingQueue(id = uuid(60), name = "Saved for Later", kindRaw = ReadingQueueKind.SAVED_FOR_LATER, dateCreated = at(0))
        val theirs = mine.copy(id = uuid(61))
        assertEquals(QueueSourceRules.tombstoneId(mine, "tag|tag:fluff"), QueueSourceRules.tombstoneId(theirs, "tag|tag:fluff"))
        assertEquals("d5d51944-04e2-d487-2319-1227632c9d2d", QueueSourceRules.tombstoneId(mine, "author|user:alice"))

        val removal = deletion(QueueSourceRules.tombstoneId(theirs, "author|user:alice"), at(5_000))
        val local = BackupLibrarySnapshot(readingQueues = listOf(mine), queueSources = listOf(author(40, "alice", queueId = mine.id, added = at(1_000))))
        val peer = archive(BackupLibrarySnapshot(readingQueues = listOf(theirs), tombstones = listOf(removal)))
        // The marker is the peer's own; a local copy of it suppresses the same way.
        val result = merge(local.copy(tombstones = listOf(removal)), peer)
        assertTrue(result.snapshot.queueSources.isEmpty())
    }

    @Test
    fun replaceLibraryTakesTheSnapshotStampsEvenWhenNilAndDropsUnlistedWithATombstone() {
        // QueueSourceBackupTests.replaceLibraryTakesTheSnapshotStampsEvenWhenTheyAreNilAndDropsUnlisted
        // and removingASourceRecordsItsTombstone.
        val local = BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(sourcesModifiedAt = at(500))),
            queueSources = listOf(
                author(40, "alice").copy(lastOpenedAt = at(400), lastCheckedAt = at(400), newResultCount = 0),
                author(41, "bob"),
                QueueSourceEntity(id = uuid(46), queueID = queue.id, sourceKindRaw = "later", targetKey = "later:1")
            )
        )
        val snapshot = archive(BackupLibrarySnapshot(readingQueues = listOf(queue.copy(sourcesModifiedAt = at(100))),
            queueSources = listOf(author(42, "alice"))))
        val result = merge(local, snapshot, BackupImportMode.REPLACE_LIBRARY)
        val kept = result.snapshot.queueSources.single()
        assertEquals(uuid(40), kept.id)
        assertNull(kept.lastOpenedAt)
        assertNull(kept.lastCheckedAt)
        assertEquals(at(100), result.snapshot.readingQueues.single().sourcesModifiedAt)
        // Bob is known and tombstoned; the later build's kind goes without one.
        val marker = result.snapshot.tombstones.single()
        assertEquals(SyncTombstoneRecordType.QUEUE_SOURCE, marker.recordTypeRaw)
        assertEquals(QueueSourceRules.tombstoneId(queue, "author|user:bob"), marker.recordID)
        assertEquals("queueSourceDeleted", marker.deletionReason)
        assertTrue(TombstoneSigning.verify(marker))
        assertEquals(setOf(uuid(41), uuid(46)), result.removedQueueSources.map { it.id }.toSet())
    }

    @Test
    fun aRestoredRowWithoutATargetKeyGetsItsDerivedKey() {
        // QueueSourceBackupTests.aRestoredRowWithoutATargetKeyGetsItsDerivedKey.
        val keyless = author(40, "Alice", targetKey = null).copy(authorPseud = "Pen")
        val restored = merge(BackupLibrarySnapshot(readingQueues = listOf(queue)),
            archive(BackupLibrarySnapshot(readingQueues = listOf(queue), queueSources = listOf(keyless)))).snapshot.queueSources.single()
        assertEquals("user:alice/pseud:pen", restored.targetKey)
    }

    @Test
    fun aVisitNewerThanTheCheckZeroesTheRestoredCount() {
        // QueueSourceBackupTests.aVisitNewerThanTheCheckZeroesTheRestoredCount.
        val source = author(40, "alice").copy(lastCheckedAt = at(2_000), lastOpenedAt = at(3_000), newResultCount = 9)
        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(sourcesModifiedAt = at(1_000))), queueSources = listOf(source)
        ))).snapshot.queueSources.single()
        assertEquals(0, restored.newResultCount)
    }

    @Test
    fun openingASearchClearsTheBadgeAndAnOlderListDoesNotDetachLinks() {
        // QueueSourceBackupTests.openingSearchClearsBadgeAcrossRestoreAndOlderCountCannotReviveIt and
        // unrecordedValuesExportNoKeysAndDeletingSearchOnlyDetaches.
        val search = SavedSearch(id = uuid(30), name = "Search", dateAdded = at(0), lastOpenedAt = at(700))
        val other = SavedSearch(id = uuid(31), name = "Other", dateAdded = at(0))
        val local = BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(searchSourcesModifiedAt = at(500))), savedSearches = listOf(search, other),
            queueSources = listOf(
                QueueSourceEntity(id = uuid(41), queueID = queue.id, searchID = search.id, lastCheckedAt = at(600), newResultCount = 0),
                QueueSourceEntity(id = uuid(42), queueID = queue.id, searchID = other.id)
            )
        )
        val olderList = archive(BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(searchSourcesModifiedAt = at(100))), savedSearches = listOf(search, other),
            queueSources = listOf(QueueSourceEntity(id = uuid(43), queueID = queue.id, searchID = search.id,
                lastCheckedAt = at(650), newResultCount = 5))
        ))
        val result = merge(local, olderList).snapshot
        assertEquals(setOf(uuid(41), uuid(42)), result.queueSources.map { it.id }.toSet())
        val link = result.queueSources.single { it.id == uuid(41) }
        assertEquals(at(650), link.lastCheckedAt)
        assertEquals(0, link.newResultCount)
        assertEquals(at(500), result.readingQueues.single().searchSourcesModifiedAt)

        // A newer list is the list: the other search's link goes.
        val newerList = archive(BackupLibrarySnapshot(
            readingQueues = listOf(queue.copy(searchSourcesModifiedAt = at(900))), savedSearches = listOf(search, other),
            queueSources = listOf(QueueSourceEntity(id = uuid(43), queueID = queue.id, searchID = search.id))
        ))
        assertEquals(listOf(uuid(41)), merge(local, newerList).snapshot.queueSources.map { it.id })
    }

    @Test
    fun aSourceOfTheWrongTypeFailsTheArchiveAndUnknownKeysAreKept() {
        // KudosBackupQueueSource.init(from:): `decodeIfPresent` throws on a wrong type.
        val good = buildJsonObject {
            put("id", uuid(40)); put("kindRaw", "tag"); put("targetKey", "tag:x"); put("extra", 3)
        }
        val decoded = BackupJson.decodeFromJsonElement(BackupQueueSource.serializer(), good)
        assertEquals(buildJsonObject { put("extra", 3) }, decoded.unknownFields)
        val bad = JsonObject(good + ("ao3SeriesID" to JsonPrimitive("12")))
        assertTrue(runCatching { BackupJson.decodeFromJsonElement(BackupQueueSource.serializer(), bad) }.isFailure)
        val noId = BackupJson.decodeFromJsonElement(BackupQueueSource.serializer(), buildJsonObject { put("kindRaw", "tag") })
        assertEquals("", noId.targetKey)
        assertTrue(noId.id.isNotEmpty())
    }

    // endregion

    private companion object {
        fun uuid(n: Int): String = "%08d-0000-4000-8000-%012d".format(n, n)
    }
}
