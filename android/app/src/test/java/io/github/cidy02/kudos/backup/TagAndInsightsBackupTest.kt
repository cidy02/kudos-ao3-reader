package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.ChapterUpdateObservation
import io.github.cidy02.kudos.core.model.FollowedTagRules
import io.github.cidy02.kudos.core.model.InsightsEventIdentity
import io.github.cidy02.kudos.core.model.OwnAO3ActionKind
import io.github.cidy02.kudos.core.model.OwnAO3ActionObservation
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.toEntity
import java.time.Instant
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * DATA-3: followed tags, tag aliases and the two Insights event lists in backups and sync.
 * Each test names the iOS test it mirrors (KudosTests/FollowedTagBackupTests.swift,
 * TagAliasBackupTests.swift, InsightsActivityEventTests.swift, InsightsP3BackupTests.swift).
 * Pure merges: no Room, files or network. Content is invented.
 */
class TagAndInsightsBackupTest {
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

    /** Export as this build writes it, through JSON, then validate as an import does. */
    private fun archive(snapshot: BackupLibrarySnapshot, exportedAt: Instant = now.minusSeconds(60)): KudosBackupManifest =
        BackupValidator.validateManifest(
            BackupJson.decodeFromString(KudosBackupManifest.serializer(), json(snapshot, exportedAt)), now
        )

    private fun json(snapshot: BackupLibrarySnapshot, exportedAt: Instant = now.minusSeconds(60)): String =
        BackupJson.encodeToString(KudosBackupManifest.serializer(), snapshot.toV2Manifest(exportedAt = exportedAt))

    private fun root(snapshot: BackupLibrarySnapshot): JsonObject =
        BackupJson.parseToJsonElement(json(snapshot)).jsonObject

    private fun merge(
        local: BackupLibrarySnapshot,
        manifest: KudosBackupManifest,
        mode: BackupImportMode = BackupImportMode.RECONCILE
    ): BackupMergeResult = BackupMergeService.merge(local, KudosBackupPackage(manifest = manifest), mode, now)

    private fun tag(
        n: Int,
        ao3TagID: Int = n,
        modifiedAt: Instant = at(0),
        seen: List<Int> = emptyList()
    ) = FollowedTagEntity(
        id = uuid(n),
        ao3TagID = ao3TagID,
        name = "Tag $ao3TagID",
        followedAt = at(0),
        seenWorkIDsRaw = FollowedTagRules.encodeSeenWorkIDs(seen),
        lastModifiedAt = modifiedAt
    )

    private fun alias(n: Int, name: String = "Alias $n", parents: List<String> = emptyList(), modifiedAt: Instant = at(0)) =
        TagAliasEntity(
            id = uuid(n),
            name = name,
            canonicalName = "Canonical $n",
            kindRaw = "fandom",
            parentFandoms = parents,
            learnedAt = modifiedAt,
            lastModifiedAt = modifiedAt
        )

    private var nextMarker = 9000

    private fun deletion(kind: String, recordId: String, deletedAt: Instant, reason: String = "removed"): SyncTombstone =
        TombstoneSigning.sign(
            SyncTombstone(
                id = uuid(nextMarker++),
                recordID = recordId,
                recordTypeRaw = kind,
                createdAt = deletedAt,
                lastModifiedAt = deletedAt,
                deletionReason = reason
            )
        )

    private fun chapter(work: Int, previous: Int = 1, count: Int = 2, at: Instant = at(100), posted: Instant? = null) =
        ChapterUpdateObservation(
            ao3WorkID = work, previousChapterCount = previous, chapterCount = count,
            detectedAt = at, postedDate = posted, lastModifiedAt = at
        )

    private fun action(work: Int, kind: OwnAO3ActionKind = OwnAO3ActionKind.BOOKMARK, private: Boolean? = null, at: Instant = at(100)) =
        OwnAO3ActionObservation(ao3WorkID = work, account = "reader", kindRaw = kind.rawValue, bookmarkIsPrivate = private, lastModifiedAt = at)

    // endregion

    // region Followed tags

    @Test
    fun followedTagRoundTripPreservesFieldsAndSwitches() {
        // FollowedTagBackupTests.backupRoundTripPreservesFieldsAndSwitches
        val source = FollowedTagEntity(
            id = uuid(1),
            ao3TagID = 27785,
            name = "Invented Fandom (2005)",
            tagCategoryRaw = "Fandom",
            tagURLString = "https://example.invalid/tags/Invented%20Fandom/works",
            showOnHome = false,
            completeOnly = true,
            hideExplicit = true,
            followedAt = at(0),
            lastCheckedAt = at(10_000),
            lastSeenWorkID = 9123456,
            lastSeenPublishedAt = at(9_000),
            seenWorkIDsRaw = FollowedTagRules.encodeSeenWorkIDs(listOf(9123456, 9123400)),
            lastModifiedAt = at(20_000)
        )
        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(followedTags = listOf(source))))
            .snapshot.followedTags.single()
        assertEquals(source, restored)
        assertEquals(listOf(9123456, 9123400), restored.seenWorkIDs)
    }

    @Test
    fun anArchiveWithoutFollowedTagsLeavesLocalTagsUntouchedInEveryMode() {
        // FollowedTagBackupTests.oldBackupWithoutFollowedTagsKeyImportsCleanlyAndLeavesLocalTagsUntouched
        val empty = BackupLibrarySnapshot()
        assertNull(root(empty)["followedTags"])
        val local = BackupLibrarySnapshot(followedTags = listOf(tag(1, ao3TagID = 42)))
        for (mode in listOf(BackupImportMode.MERGE, BackupImportMode.REPLACE_LIBRARY, BackupImportMode.RECONCILE)) {
            val result = merge(local, archive(empty), mode)
            assertEquals("$mode", local.followedTags, result.snapshot.followedTags)
            assertTrue("$mode", result.removedFollowedTags.isEmpty())
        }
    }

    @Test
    fun unrecordedOptionalFollowedTagValuesExportNoneOfTheKeys() {
        // FollowedTagBackupTests.unrecordedOptionalValuesExportNoneOfTheKeys
        val exported = root(BackupLibrarySnapshot(followedTags = listOf(tag(1, ao3TagID = 777))))
            .getValue("followedTags").jsonArray.single().jsonObject
        listOf("tagCategoryRaw", "tagURLString", "lastCheckedAt", "lastSeenWorkID", "lastSeenPublishedAt", "seenWorkIDs")
            .forEach { assertFalse(it, it in exported) }
    }

    @Test
    fun unfollowingRecordsATombstoneSoAnOlderArchiveCannotResurrectTheTag() {
        // FollowedTagBackupTests.unfollowingRecordsTombstoneSoOlderBackupCannotResurrectTag
        val followed = tag(1, ao3TagID = 888)
        val stale = archive(BackupLibrarySnapshot(followedTags = listOf(followed)))
        val unfollowed = BackupLibrarySnapshot(
            tombstones = listOf(deletion(SyncTombstoneRecordType.FOLLOWED_TAG, followed.id, at(500), "followedTagDeleted"))
        )
        val result = merge(unfollowed, stale)
        assertTrue(result.snapshot.followedTags.isEmpty())
    }

    @Test
    fun aPeersUnfollowRemovesTheTagHereEvenWhenItWasThePeersLastTag() {
        // Device check for T-464: follow on Android, unfollow on iPhone, sync both ways. iOS omits
        // `followedTags` when the list is empty; the marker alone still removes the tag here.
        val followed = tag(1, ao3TagID = 31)
        val local = BackupLibrarySnapshot(followedTags = listOf(followed))
        val peer = BackupLibrarySnapshot(
            tombstones = listOf(deletion(SyncTombstoneRecordType.FOLLOWED_TAG, followed.id, at(500), "followedTagDeleted"))
        )
        assertNull(root(peer)["followedTags"])
        val result = merge(local, archive(peer))
        assertTrue(result.snapshot.followedTags.isEmpty())
        assertEquals(listOf(followed.id), result.removedFollowedTags.map { it.id })

        // And it stays gone when the other device's older copy comes back.
        val again = merge(result.snapshot, archive(local))
        assertTrue(again.snapshot.followedTags.isEmpty())
    }

    @Test
    fun reconcileAtTheTwentyTagCapDropsTombstonedTagsBeforeAddingNewFollows() {
        // FollowedTagBackupTests.reconcileAtTwentyTagCapDeletesTombstonedTagsBeforeInsertingNewFollows
        val shared = (1..20).map { tag(it) }
        val remote = BackupLibrarySnapshot(
            followedTags = shared.filter { it.ao3TagID <= 15 } + (21..25).map { tag(it, modifiedAt = at(600)) },
            tombstones = shared.filter { it.ao3TagID > 15 }.map {
                deletion(SyncTombstoneRecordType.FOLLOWED_TAG, it.id, at(500), "followedTagDeleted")
            }
        )
        val result = merge(BackupLibrarySnapshot(followedTags = shared), archive(remote))
        assertEquals(20, result.snapshot.followedTags.size)
        assertEquals(((1..15) + (21..25)).toSet(), result.snapshot.followedTags.map { it.ao3TagID }.toSet())
    }

    @Test
    fun newFollowsStopAtTwenty() {
        val result = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(followedTags = (1..25).map { tag(it) })))
        assertEquals(FollowedTagRules.MAX_FOLLOWED_COUNT, result.snapshot.followedTags.size)
    }

    @Test
    fun aNewerArchiveKeepsLocalSeenWorkIdsAheadOfIncomingOnes() {
        // FollowedTagBackupTests.newerArchivePreservesLocalSeenWorkIDsAheadOfIncomingIDs
        val localIds = (1..80).toList()
        val remoteIds = (1001..1080).toList()
        val local = BackupLibrarySnapshot(followedTags = listOf(tag(1, ao3TagID = 27785, modifiedAt = at(10), seen = localIds)))
        val remote = BackupLibrarySnapshot(followedTags = listOf(tag(1, ao3TagID = 27785, modifiedAt = at(20), seen = remoteIds)))
        val seen = merge(local, archive(remote)).snapshot.followedTags.single().seenWorkIDs
        assertEquals(FollowedTagRules.SEEN_ID_RETENTION_LIMIT, seen.size)
        assertEquals(localIds, seen.take(80))
        assertEquals(100, seen.toSet().size)
        assertTrue(remoteIds.containsAll(seen.drop(80)))
    }

    @Test
    fun fileMergeLeavesAnIdMatchedTagAndReplaceRemovesAndMarksTheRest() {
        val local = BackupLibrarySnapshot(followedTags = listOf(tag(1, modifiedAt = at(10)), tag(2)))
        val remote = BackupLibrarySnapshot(followedTags = listOf(tag(1, modifiedAt = at(20)).copy(name = "Renamed")))

        val merged = merge(local, archive(remote), BackupImportMode.MERGE)
        assertEquals(listOf("Tag 1", "Tag 2"), merged.snapshot.followedTags.map { it.name })

        val replaced = merge(local, archive(remote), BackupImportMode.REPLACE_LIBRARY)
        assertEquals(listOf("Renamed"), replaced.snapshot.followedTags.map { it.name })
        val marker = replaced.snapshot.tombstones.single()
        assertEquals(SyncTombstoneRecordType.FOLLOWED_TAG, marker.recordTypeRaw)
        assertEquals(uuid(2), marker.recordID)
        assertEquals("followedTagDeleted", marker.deletionReason)
        assertTrue(TombstoneSigning.verify(marker))
    }

    // endregion

    // region Tag aliases

    @Test
    fun aliasRoundTripRestoresAliasesAndParentFandoms() {
        // TagAliasBackupTests.roundTripRestoresAliasesAndParentFandoms
        val source = listOf(alias(1, parents = listOf("Anime & Manga")), alias(2).copy(kindRaw = "character"))
        val restored = merge(BackupLibrarySnapshot(), archive(BackupLibrarySnapshot(tagAliases = source))).snapshot.tagAliases
        assertEquals(source.sortedBy { it.id }, restored.sortedBy { it.id })
    }

    @Test
    fun emptyAliasListAndEmptyParentsOmitTheirKeys() {
        // TagAliasBackupTests.emptyArrayAndEmptyParentsOmitJSONKeysAndKeepV8
        assertNull(root(BackupLibrarySnapshot())["tagAliases"])
        val exported = root(BackupLibrarySnapshot(tagAliases = listOf(alias(1))))
        assertFalse("parentFandoms" in exported.getValue("tagAliases").jsonArray.single().jsonObject)
        assertEquals(JsonPrimitive(BackupVersion.CURRENT), exported["version"])
    }

    @Test
    fun aLegacyManifestWithoutAliasesLeavesLocalAliasesUntouched() {
        // TagAliasBackupTests.legacyManifestWithoutTagAliasesLeavesLocalAliasesUntouched
        val local = BackupLibrarySnapshot(tagAliases = listOf(alias(1)))
        for (mode in BackupImportMode.entries) {
            assertEquals("$mode", local.tagAliases, merge(local, archive(BackupLibrarySnapshot()), mode).snapshot.tagAliases)
        }
    }

    @Test
    fun anAliasDeletionBlocksStaleResurrectionAcrossDevices() {
        // TagAliasBackupTests.deleteMintsTombstoneAndBlocksStaleResurrectionAcrossDevices
        val learned = alias(1)
        val stale = archive(BackupLibrarySnapshot(tagAliases = listOf(learned)))
        val marker = deletion(SyncTombstoneRecordType.TAG_ALIAS, learned.id, at(500), "tagAliasDeleted")

        // This device deleted it: the stale archive does not bring it back.
        assertTrue(merge(BackupLibrarySnapshot(tombstones = listOf(marker)), stale).snapshot.tagAliases.isEmpty())

        // Another device still holds it: the deleting device's archive (no aliases left) removes it.
        val peer = BackupLibrarySnapshot(tombstones = listOf(marker))
        assertNull(root(peer)["tagAliases"])
        val result = merge(BackupLibrarySnapshot(tagAliases = listOf(learned)), archive(peer))
        assertTrue(result.snapshot.tagAliases.isEmpty())
        assertEquals(listOf(learned.id), result.removedTagAliases.map { it.id })
    }

    @Test
    fun replaceOmissionMintsATagAliasTombstone() {
        // TagAliasBackupTests.replaceModeOmissionMintsTagAliasTombstone
        val local = BackupLibrarySnapshot(tagAliases = listOf(alias(1), alias(2)))
        val result = merge(local, archive(BackupLibrarySnapshot(tagAliases = listOf(alias(1)))), BackupImportMode.REPLACE_LIBRARY)
        assertEquals(listOf(uuid(1)), result.snapshot.tagAliases.map { it.id })
        val marker = result.snapshot.tombstones.single()
        assertEquals(SyncTombstoneRecordType.TAG_ALIAS, marker.recordTypeRaw)
        assertEquals(uuid(2), marker.recordID)
        assertEquals("tagAliasDeleted", marker.deletionReason)
    }

    @Test
    fun aliasesMatchByKindAndNameAndUnionParentsOutsideReplace() {
        val local = BackupLibrarySnapshot(tagAliases = listOf(alias(1, name = "BNHA", parents = listOf("A"), modifiedAt = at(10))))
        val remote = BackupLibrarySnapshot(tagAliases = listOf(alias(2, name = " BNHA ", parents = listOf("B"), modifiedAt = at(20))))
        val merged = merge(local, archive(remote)).snapshot.tagAliases.single()
        assertEquals(uuid(1), merged.id)
        assertEquals(listOf("A", "B"), merged.parentFandoms)
        assertEquals("Canonical 2", merged.canonicalName)
    }

    // endregion

    // region Insights events

    @Test
    fun eventsRoundTripAndAnOlderReplaceWithoutTheKeysLeavesThemAlone() {
        // InsightsActivityEventTests.streamedBackupRoundTripsIntoAnEmptyStoreAndOlderReplaceLeavesObservationsAlone
        val events = BackupLibrarySnapshot(
            chapterUpdateEvents = listOf(chapter(11, posted = at(50)).toEntity()),
            ownAO3ActionEvents = listOf(action(11, private = true).toEntity(), action(12, OwnAO3ActionKind.KUDOS).toEntity())
        )
        val restored = merge(BackupLibrarySnapshot(), archive(events)).snapshot
        assertEquals(events.chapterUpdateEvents, restored.chapterUpdateEvents)
        assertEquals(events.ownAO3ActionEvents.sortedBy { it.id }, restored.ownAO3ActionEvents.sortedBy { it.id })

        // An older app's manifest has neither key: Replace leaves the observations alone.
        val older = archive(BackupLibrarySnapshot()).copy(chapterUpdateEvents = null, ownAO3ActionEvents = null)
        val replaced = merge(restored, older, BackupImportMode.REPLACE_LIBRARY).snapshot
        assertEquals(restored.chapterUpdateEvents, replaced.chapterUpdateEvents)
        assertEquals(restored.ownAO3ActionEvents, replaced.ownAO3ActionEvents)
    }

    @Test
    fun eventListsAreAlwaysWrittenAndTheirMarkersTravelUnderTheInsightsKey() {
        // InsightsP3BackupTests: the event lists are always present; markers go to `insightsEventTombstones`.
        val out = root(BackupLibrarySnapshot())
        assertEquals(JsonArray(emptyList()), out["chapterUpdateEvents"])
        assertEquals(JsonArray(emptyList()), out["ownAO3ActionEvents"])

        val local = BackupLibrarySnapshot(chapterUpdateEvents = listOf(chapter(11).toEntity()))
        val result = merge(local, archive(BackupLibrarySnapshot()), BackupImportMode.REPLACE_LIBRARY)
        assertTrue(result.snapshot.chapterUpdateEvents.isEmpty())
        val marker = result.snapshot.tombstones.single()
        assertEquals(SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, marker.recordTypeRaw)
        assertEquals("insightsEventDeleted", marker.deletionReason)
        assertEquals(chapter(11).id, marker.recordID)

        val written = root(result.snapshot)
        assertEquals(listOf(marker.id), written.getValue("insightsEventTombstones").jsonArray.map { it.jsonObject.getValue("id").let { id -> (id as JsonPrimitive).content } })
        assertTrue(written.getValue("tombstones").jsonArray.isEmpty())

        // The marker keeps the stale copy out on the next reconcile, and removes it on a peer.
        val stale = archive(local)
        assertTrue(merge(result.snapshot, stale).snapshot.chapterUpdateEvents.isEmpty())
        // Exported when it was minted, so the signed deletion date is not clamped.
        assertTrue(merge(local, archive(result.snapshot, exportedAt = now)).snapshot.chapterUpdateEvents.isEmpty())
    }

    @Test
    fun anEqualClockKeepsTheBookmarkPrivateAndANewerClockWins() {
        // InsightsActivityEventTests.folderSyncMergesNewerPrivacyAndSweepsRowsDeletedByReplace
        val local = BackupLibrarySnapshot(ownAO3ActionEvents = listOf(action(11, private = false, at = at(100)).toEntity()))
        val sameClock = BackupLibrarySnapshot(ownAO3ActionEvents = listOf(action(11, private = true, at = at(100)).toEntity()))
        assertEquals(true, merge(local, archive(sameClock)).snapshot.ownAO3ActionEvents.single().bookmarkIsPrivate)

        val newerPublic = BackupLibrarySnapshot(ownAO3ActionEvents = listOf(action(11, private = false, at = at(200)).toEntity()))
        val privateHere = BackupLibrarySnapshot(ownAO3ActionEvents = listOf(action(11, private = true, at = at(100)).toEntity()))
        assertEquals(false, merge(privateHere, archive(newerPublic)).snapshot.ownAO3ActionEvents.single().bookmarkIsPrivate)
    }

    @Test
    fun chapterObservationsMergeToTheEarliestPostedDate() {
        val local = BackupLibrarySnapshot(chapterUpdateEvents = listOf(chapter(11, at = at(300), posted = at(250)).toEntity()))
        val remote = BackupLibrarySnapshot(chapterUpdateEvents = listOf(chapter(11, at = at(100), posted = at(90)).toEntity()))
        val merged = merge(local, archive(remote)).snapshot.chapterUpdateEvents.single()
        assertEquals(at(90), merged.postedDate)
        assertEquals(at(300), merged.lastModifiedAt)
    }

    @Test
    fun eventIdentityIsTheIosDerivedUuid() {
        // InsightsEventIdentity: first 16 bytes of SHA-256 over the natural key, as a UUID.
        val id = InsightsEventIdentity.id("chapter|11|1|2")
        assertEquals(id, chapter(11).id)
        assertEquals(36, id.length)
        assertEquals(id, InsightsEventIdentity.id("chapter|11|1|2"))
        assertFalse(id == chapter(11, count = 3).id)
        assertEquals("reader", InsightsEventIdentity.account("  Reader "))
        assertNull(InsightsEventIdentity.account("AO3 account"))
        assertNull(InsightsEventIdentity.account("   "))
    }

    @Test
    fun anImportRejectsAnEventWithAnUnreadableDate() {
        val bad = BackupJson.parseToJsonElement(json(BackupLibrarySnapshot(chapterUpdateEvents = listOf(chapter(11).toEntity()))))
            .jsonObject.let { root ->
                val event = root.getValue("chapterUpdateEvents").jsonArray.single().jsonObject
                JsonObject(root + ("chapterUpdateEvents" to JsonArray(listOf(JsonObject(event + ("detectedAt" to JsonPrimitive("soon")))))))
            }
        val manifest = BackupJson.decodeFromJsonElement(KudosBackupManifest.serializer(), bad)
        val failed = runCatching { BackupValidator.validateManifest(manifest, now) }
        assertTrue(failed.isFailure)
    }

    // endregion

    @Test
    fun publishKeepsFieldsALaterAppAddedToTheseRecords() {
        // DATA-2/DATA-5 pattern: a field this build does not model rides along on the matched record.
        val tagged = BackupLibrarySnapshot(
            followedTags = listOf(tag(1, ao3TagID = 5)),
            tagAliases = listOf(alias(2, name = "Alias")),
            chapterUpdateEvents = listOf(chapter(11).toEntity()),
            ownAO3ActionEvents = listOf(action(11).toEntity())
        )
        val outgoing = root(tagged)
        val lists = listOf("followedTags", "tagAliases", "chapterUpdateEvents", "ownAO3ActionEvents")
        val folder = JsonObject(outgoing + lists.associateWith { name ->
            val record = outgoing.getValue(name).jsonArray.single().jsonObject
            // The folder's copy was written under another id where a natural key also matches.
            val renamed = if (name == "tagAliases" || name == "followedTags") record + ("id" to JsonPrimitive(uuid(77))) else record
            JsonArray(listOf(JsonObject(renamed + ("laterField" to JsonPrimitive("kept")))))
        })
        val written = carryUnknownRecordKeys(outgoing, folder)
        lists.forEach { name ->
            val record = written.getValue(name).jsonArray.single().jsonObject
            assertEquals(name, JsonPrimitive("kept"), record["laterField"])
            assertEquals(name, outgoing.getValue(name).jsonArray.single().jsonObject["id"], record["id"])
        }

        // A list this device no longer writes does not come back from the folder.
        val emptied = root(BackupLibrarySnapshot())
        assertNull(carryUnknownRecordKeys(emptied, folder)["followedTags"])
        assertNull(carryUnknownRecordKeys(emptied, folder)["tagAliases"])
    }

    private companion object {
        fun uuid(n: Int): String = "%08d-0000-4000-8000-%012d".format(n, n)
    }
}
