package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import java.time.Instant
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * DATA-1: deletion markers of a kind Android does not apply (iOS queueSource and later kinds;
 * followedTag, tagAlias and the insights kinds until DATA-3 applied them) are kept and written
 * back out unchanged, under iOS's adoption rules, and never touch local data.
 *
 * iOS references: KudosTests/NewestTombstoneWinsTests.swift (newest wins, the adopted row
 * still verifies, an older incoming marker leaves the later one alone),
 * FollowedTagBackupTests.unfollowingRecordsTombstoneSoOlderBackupCannotResurrectTag and
 * TagAliasBackupTests.deleteMintsTombstoneAndBlocksStaleResurrectionAcrossDevices (the marker
 * travels to the next device), QueueSourceBackupTests.aRemovalTravelsAsItsOwnTombstoneAndANewerReAddSurvives,
 * InsightsP3BackupTests (insights markers travel under `insightsEventTombstones`).
 */
class PassThroughTombstoneTest {
    private val peer = Ed25519Sign.KeyPair.newKeyPair()
    private val peerKey = peer.publicKey.toLowerHex()
    private val stranger = Ed25519Sign.KeyPair.newKeyPair()

    private val earlier = Instant.parse("2026-11-01T10:00:00.123Z")
    private val later = Instant.parse("2026-11-03T10:00:00.456Z")
    private val exportedAt = Instant.parse("2026-11-05T12:00:00.000Z")
    private val now = Instant.parse("2026-11-06T00:00:00Z")

    private fun signed(
        kind: String,
        id: String,
        recordId: String,
        createdAt: Instant,
        reason: String = "removed",
        device: String = "iphone-a",
        key: Ed25519Sign.KeyPair = peer
    ): SyncTombstone = TombstoneSigning.signWithRawKey(
        SyncTombstone(
            id = id,
            recordID = recordId,
            recordTypeRaw = kind,
            createdAt = createdAt,
            lastModifiedAt = createdAt,
            deletedOnDeviceID = device,
            deletionReason = reason
        ),
        key.privateKey,
        key.publicKey.toLowerHex()
    )

    /** The JSON object iOS `KudosBackupTombstone` encodes: no `ao3WorkID` key when it is nil. */
    private fun iosJson(tombstone: SyncTombstone): JsonObject = buildJsonObject {
        put("id", tombstone.id)
        put("recordID", tombstone.recordID)
        put("recordTypeRaw", tombstone.recordTypeRaw)
        put("createdAt", BackupValidator.formatInstant(tombstone.createdAt))
        put("lastModifiedAt", BackupValidator.formatInstant(tombstone.lastModifiedAt))
        put("sourceURL", tombstone.sourceURL)
        tombstone.ao3WorkID?.let { put("ao3WorkID", it) }
        put("deletedOnDeviceID", tombstone.deletedOnDeviceID)
        put("deletionReason", tombstone.deletionReason)
        put("signerPublicKey", tombstone.signerPublicKey)
        put("signature", tombstone.signature)
    }

    private fun iosManifest(shared: List<JsonObject>, insights: List<JsonObject> = emptyList()): KudosBackupManifest {
        val json = buildJsonObject {
            put("version", 8)
            put("exportedAt", BackupValidator.formatInstant(exportedAt))
            put("works", JsonArray(emptyList()))
            put("bookmarks", JsonArray(emptyList()))
            put("fonts", JsonArray(emptyList()))
            put("tombstones", JsonArray(shared))
            if (insights.isNotEmpty()) put("insightsEventTombstones", JsonArray(insights))
        }
        return BackupJson.decodeFromJsonElement(KudosBackupManifest.serializer(), json)
    }

    private fun merge(
        manifest: KudosBackupManifest,
        current: BackupLibrarySnapshot = BackupLibrarySnapshot(),
        trusted: Set<String> = setOf(peerKey),
        mode: BackupImportMode = BackupImportMode.RECONCILE
    ) = BackupMergeService.merge(current, KudosBackupPackage(manifest = manifest), mode, now, trusted)

    private fun manifestJson(manifest: KudosBackupManifest): JsonObject =
        BackupJson.encodeToJsonElement(KudosBackupManifest.serializer(), manifest).jsonObject

    @Test
    fun everySkippedKindIsKeptAndReEmittedByteIdenticalOnExport() {
        // DATA-3: followedTag and tagAlias are applied kinds now; they round-trip the same way.
        val followed = signed(SyncTombstoneRecordType.FOLLOWED_TAG, uuid(1), uuid(101), earlier)
        val alias = signed("anotherLaterKind", uuid(2), uuid(102), earlier)
        val source = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(3), uuid(103), later)
        val future = signed("someLaterKind", uuid(4), uuid(104), later)
        val chapter = signed(SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, uuid(5), uuid(105), earlier)
        val action = signed(SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT, uuid(6), uuid(106), later)
        val shared = listOf(followed, alias, source, future).map(::iosJson)
        val insights = listOf(chapter, action).map(::iosJson)

        val result = merge(iosManifest(shared, insights))
        assertEquals(6, result.snapshot.tombstones.size)
        assertEquals((1..6).map(::uuid).toSet(), result.adoptedIncomingTombstoneIds)

        val out = manifestJson(result.snapshot.toV2Manifest(exportedAt = now))
        // iOS `KudosBackupManifest.init`: insights markers under their own key, the rest shared.
        assertEquals(shared.toSet(), out.getValue("tombstones").jsonArray.map { it.jsonObject }.toSet())
        assertEquals(insights.toSet(), out.getValue("insightsEventTombstones").jsonArray.map { it.jsonObject }.toSet())
        // The re-emitted markers still verify for a third device.
        result.snapshot.tombstones.forEach { assertTrue(it.recordTypeRaw, TombstoneSigning.verify(it)) }

        // Idempotent: a second device importing Android's export keeps the same set.
        val again = merge(BackupJson.decodeFromJsonElement(KudosBackupManifest.serializer(), out))
        val outAgain = manifestJson(again.snapshot.toV2Manifest(exportedAt = now))
        assertEquals(out["tombstones"], outAgain["tombstones"])
        assertEquals(out["insightsEventTombstones"], outAgain["insightsEventTombstones"])
    }

    @Test
    fun aKeptMarkerNeverSuppressesOrRemovesLocalData() {
        // A followedTag marker whose record id happens to equal a work's id must not touch it.
        val workId = uuid(200)
        val marker = signed("aKindFromALaterApp", uuid(1), workId, later)
        val manifest = iosManifest(listOf(iosJson(marker))).copy(
            works = listOf(BackupWork(id = workId, title = "Kept", dateAdded = BackupValidator.formatInstant(earlier)))
        )
        val result = merge(manifest)
        assertEquals(0, result.summary.worksSuppressed)
        assertTrue(result.snapshot.works.any { it.id == workId })
        assertEquals(listOf("aKindFromALaterApp"), result.snapshot.tombstones.map { it.recordTypeRaw })
    }

    @Test
    fun unsignedOrUntrustedMarkersOfThoseKindsAreNotKept() {
        // iOS `TombstoneSigning.shouldAdopt`: a signature from a trusted key or nothing.
        val unsigned = buildJsonObject {
            put("id", uuid(1)); put("recordID", uuid(101)); put("recordTypeRaw", SyncTombstoneRecordType.QUEUE_SOURCE)
            put("createdAt", BackupValidator.formatInstant(earlier)); put("lastModifiedAt", BackupValidator.formatInstant(earlier))
            put("sourceURL", ""); put("deletedOnDeviceID", ""); put("deletionReason", "")
        }
        val untrusted = iosJson(signed("aKindFromALaterApp", uuid(2), uuid(102), earlier, key = stranger))
        val forged = iosJson(signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(3), uuid(103), earlier))
            .let { JsonObject(it + ("recordID" to JsonPrimitive(uuid(999)))) }

        val result = merge(iosManifest(listOf(unsigned, untrusted, forged)))
        assertTrue(result.snapshot.tombstones.isEmpty())
        // The count-only unknown-signer badge sees the verified, untrusted one alone.
        assertEquals(setOf(uuid(2)), result.unknownSignerTombstoneIds)
    }

    @Test
    fun aMalformedMarkerOfAnUnappliedKindIsSkippedAndTheImportGoesOn() {
        val good = iosJson(signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), earlier))
        val badRecordId = JsonObject(good + mapOf("id" to JsonPrimitive(uuid(2)), "recordID" to JsonPrimitive("not-a-uuid"), "recordTypeRaw" to JsonPrimitive("futureKind")))
        val badDate = JsonObject(good + mapOf("id" to JsonPrimitive(uuid(3)), "createdAt" to JsonPrimitive("yesterday")))
        val farFuture = JsonObject(good + mapOf("id" to JsonPrimitive(uuid(4)), "createdAt" to JsonPrimitive("2099-01-01T00:00:00.000Z")))

        val result = merge(iosManifest(listOf(badRecordId, badDate, farFuture, good)))
        assertEquals(listOf(uuid(1)), result.snapshot.tombstones.map { it.id })
    }

    @Test
    fun createdAtStaysSignedAndLastModifiedAtIsPinnedAndClampedToExportedAt() {
        // iOS `makeTombstone` pins lastModifiedAt to createdAt; the restore clamps it to exportedAt (G5).
        val afterExport = Instant.parse("2026-11-05T18:00:00.000Z")
        val marker = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), afterExport)
        val wire = JsonObject(iosJson(marker) + ("lastModifiedAt" to JsonPrimitive("2026-11-05T23:00:00.000Z")))

        val kept = merge(iosManifest(listOf(wire))).snapshot.tombstones.single()
        assertEquals(afterExport, kept.createdAt)
        assertEquals(exportedAt, kept.lastModifiedAt)
        assertTrue(TombstoneSigning.verify(kept))
    }

    @Test
    fun aLaterDeletionReplacesTheEarlierMarkerForTheSameRecord() {
        // NewestTombstoneWinsTests.aLaterDeletionReplacesTheEarlierTombstone and
        // theAdoptedRowStillVerifiesAndTakesTheSignedIdentity, for a queue source.
        val record = uuid(101)
        val local = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), record, earlier, device = "android")
        val peerLater = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(2), record, later, reason = "again")

        val result = merge(
            iosManifest(listOf(iosJson(peerLater))),
            current = BackupLibrarySnapshot(tombstones = listOf(local))
        )
        val kept = result.snapshot.tombstones.single()
        assertEquals(uuid(1), kept.id)
        assertEquals(later, kept.createdAt)
        assertEquals(later, kept.lastModifiedAt)
        assertEquals("again", kept.deletionReason)
        assertEquals("iphone-a", kept.deletedOnDeviceID)
        assertEquals(peerLater.signature, kept.signature)
        assertTrue(TombstoneSigning.verify(kept))
        assertTrue(uuid(1) in result.adoptedIncomingTombstoneIds)
    }

    @Test
    fun anOlderIncomingMarkerLeavesTheLaterOneAlone() {
        // NewestTombstoneWinsTests.anOlderIncomingTombstoneLeavesTheLaterOneAlone.
        val record = uuid(101)
        val local = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), record, later, device = "android")
        val older = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(2), record, earlier)

        val result = merge(
            iosManifest(listOf(iosJson(older))),
            current = BackupLibrarySnapshot(tombstones = listOf(local))
        )
        assertEquals(listOf(local), result.snapshot.tombstones)
        assertTrue(result.adoptedIncomingTombstoneIds.isEmpty())
    }

    @Test
    fun anIncomingMarkerNeverOverwritesAnotherRecordsRowWithTheSameId() {
        // `id` is unsigned: reusing a local row's id must not replace that row.
        val localWork = signed(SyncTombstoneRecordType.SAVED_WORK, uuid(1), uuid(300), earlier, device = "android")
        val collision = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), later)

        val result = merge(
            iosManifest(listOf(iosJson(collision))),
            current = BackupLibrarySnapshot(tombstones = listOf(localWork))
        )
        assertEquals(listOf(localWork), result.snapshot.tombstones)
    }

    @Test
    fun onlyInsightsKindsAreReadFromTheInsightsKey() {
        // iOS reads `insightsEventTombstones` through `filter(\.isInsightsEvent)`.
        val stray = iosJson(signed(SyncTombstoneRecordType.FOLLOWED_TAG, uuid(1), uuid(101), earlier))
        val chapter = iosJson(signed(SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, uuid(2), uuid(102), earlier))

        val result = merge(iosManifest(shared = emptyList(), insights = listOf(stray, chapter)))
        assertEquals(listOf(uuid(2)), result.snapshot.tombstones.map { it.id })
    }

    @Test
    fun keptMarkersSurviveEveryImportMode() {
        val marker = iosJson(signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), earlier))
        BackupImportMode.values().forEach { mode ->
            val result = merge(iosManifest(listOf(marker)), mode = mode)
            assertEquals(mode.name, listOf(uuid(1)), result.snapshot.tombstones.map { it.id })
        }
    }

    @Test
    fun exportWithNoInsightsMarkersOmitsTheKey() {
        val result = merge(iosManifest(listOf(iosJson(signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), earlier)))))
        val out = BackupJson.encodeToString(KudosBackupManifest.serializer(), result.snapshot.toV2Manifest(exportedAt = now))
        assertFalse(out.contains("insightsEventTombstones"))
    }

    @Test
    fun publishCarriesUnappliedMarkersTheFolderHeldWhetherOrNotThisDeviceKeptThem() {
        // A-541a: what the folder's manifest held that this build does not apply stays in the
        // manifest it writes, unchanged and in the list it was in. Kinds it applies are not carried
        // (DATA-3: the insights kinds are applied now, so the folder's untrusted one is not).
        val untrustedAlias = iosJson(signed("aKindFromALaterApp", uuid(1), uuid(101), earlier, key = stranger))
        val untrustedChapter = iosJson(signed(SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, uuid(2), uuid(102), earlier, key = stranger))
        val droppedWork = iosJson(signed(SyncTombstoneRecordType.SAVED_WORK, uuid(3), uuid(103), earlier, key = stranger))
        val keptHere = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(4), uuid(104), later)
        val folderCopyOfSameRecord = iosJson(signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(5), uuid(104), earlier))
        val replaced = manifestJson(iosManifest(
            listOf(untrustedAlias, droppedWork, folderCopyOfSameRecord),
            listOf(untrustedChapter)
        ))
        val outgoing = manifestJson(
            BackupLibrarySnapshot(tombstones = listOf(keptHere)).toV2Manifest(exportedAt = now)
        )

        val written = carryUnknownRecordKeys(outgoing, replaced)
        val shared = written.getValue("tombstones").jsonArray.map { it.jsonObject }
        assertEquals(listOf(iosJson(keptHere), untrustedAlias), shared)
        assertNull(written["insightsEventTombstones"])

        // Carrying again adds nothing: the folder's copy is already there.
        assertEquals(written, carryUnknownRecordKeys(written, replaced))
    }

    @Test
    fun aMarkerKeptHereKeepsTheFoldersUnknownFields() {
        val marker = signed(SyncTombstoneRecordType.QUEUE_SOURCE, uuid(1), uuid(101), earlier)
        val folderCopy = JsonObject(iosJson(marker) + ("futureField" to JsonPrimitive("kept")))
        // Raw, as read from the folder: a typed decode would drop the unknown field.
        val replaced = JsonObject(manifestJson(iosManifest(emptyList())) + ("tombstones" to JsonArray(listOf(folderCopy))))
        val outgoing = manifestJson(BackupLibrarySnapshot(tombstones = listOf(marker)).toV2Manifest(exportedAt = now))

        val written = carryUnknownRecordKeys(outgoing, replaced)
        assertEquals(listOf(folderCopy), written.getValue("tombstones").jsonArray.map { it.jsonObject })
        assertNull(written["insightsEventTombstones"])
    }

    @Test
    fun passThroughKindsAreExactlyTheNonBlankKindsThisBuildDoesNotApply() {
        listOf(SyncTombstoneRecordType.QUEUE_SOURCE, "aKindFromALaterApp")
            .forEach { assertTrue(it, SyncTombstoneRecordType.isPassThrough(it)) }
        // DATA-3 applies these four now.
        listOf(
            SyncTombstoneRecordType.FOLLOWED_TAG, SyncTombstoneRecordType.TAG_ALIAS,
            SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT
        ).forEach {
            assertTrue(it, it in SyncTombstoneRecordType.KNOWN)
            assertFalse(it, SyncTombstoneRecordType.isPassThrough(it))
        }
        SyncTombstoneRecordType.KNOWN.forEach { assertFalse(it, SyncTombstoneRecordType.isPassThrough(it)) }
        assertFalse(SyncTombstoneRecordType.isPassThrough("   "))
        assertEquals(
            setOf(SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT),
            (SyncTombstoneRecordType.KNOWN + listOf(
                SyncTombstoneRecordType.FOLLOWED_TAG, SyncTombstoneRecordType.TAG_ALIAS, SyncTombstoneRecordType.QUEUE_SOURCE,
                SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT, SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT
            )).filter(SyncTombstoneRecordType::isInsightsEvent).toSet()
        )
    }

    private companion object {
        fun uuid(n: Int): String = "%08d-0000-4000-8000-%012d".format(n, n)
    }
}
