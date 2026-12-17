package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.CollectionWorkCrossRef
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.data.local.entity.ReadingFavoriteEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BackupReplacePresenceTest {
    @Test
    fun replaceKeepsEachIndividuallyMissingKey() = runTest {
        checkKeysKept(useNull = false)
    }

    @Test
    fun replaceKeepsEachIndividuallyNullKey() = runTest {
        checkKeysKept(useNull = true)
    }

    private suspend fun checkKeysKept(useNull: Boolean) {
        val changedKeys = mutableListOf<String>()
        val newTombstoneTypes = mutableSetOf<String>()
        for (key in SNAPSHOT_KEYS) {
            Device().use { device ->
                device.seed()
                val before = device.manifest()
                val incoming = before - key + if (useNull) mapOf(key to JsonNull) else emptyMap()
                device.replace(zipManifest(JsonObject(incoming)))
                if (before[key] != device.manifest()[key]) changedKeys += key
                newTombstoneTypes += device.tombstoneTypes()
            }
        }
        assertEquals("Changed keys / tombstoned kinds", emptyList<String>() to emptySet<String>(),
            changedKeys to newTombstoneTypes)
    }

    @Test
    fun replaceSweepsEveryExplicitlyEmptyArrayIndependently() = runTest {
        for (key in SNAPSHOT_KEYS) {
            Device().use { device ->
                device.seed()
                val before = device.manifest()
                // Other types are omitted. A membership sweep must still run when its queue key is absent.
                device.replace(zipManifest(JsonObject(before - SNAPSHOT_KEYS + (key to JsonArray(emptyList())))))
                val after = device.manifest()
                assertEquals(key, emptySet<String>(), activeIds(after, key))
                val omitted = SNAPSHOT_KEYS - key
                assertEquals(key, before.filterKeys { it in omitted }, after.filterKeys { it in omitted })
                val expectedTombstones = READING_LOG_AND_SEARCH_TOMBSTONES[key]?.let(::setOf).orEmpty()
                assertEquals(key, expectedTombstones, device.tombstoneTypes())
                if (key in setOf("collections", "readingQueues", "annotations")) {
                    assertEquals(key, before.getValue(key).jsonArray.size, after.getValue(key).jsonArray.size)
                }
            }
        }
    }

    @Test
    fun replaceWithMembershipRowsAndWithoutQueuesReplacesMembershipsInTheRetainedQueue() = runTest {
        Device().use { device ->
            device.seed()
            val before = device.manifest()
            val membership = before.getValue("readingQueueMemberships").jsonArray.single().jsonObject
            val replacement = JsonArray(listOf(JsonObject(membership + mapOf(
                "id" to JsonPrimitive(id(11)),
                "note" to JsonPrimitive("Archived queue note")
            ))))
            val incoming = before - "readingQueues" + ("readingQueueMemberships" to replacement)
            device.replace(zipManifest(JsonObject(incoming)))

            val after = device.manifest()
            assertEquals(before["readingQueues"], after["readingQueues"])
            // DATA-4 (X-4): the archive's row is the same (queue, work), so it lands on the local
            // membership and keeps the local id, as iOS does.
            val expected = JsonArray(listOf(JsonObject(membership + ("note" to JsonPrimitive("Archived queue note")))))
            assertEquals(expected, after["readingQueueMemberships"])
            assertTrue(device.tombstoneTypes().isEmpty())
        }
    }

    @Test
    fun replaceWithCurrentIosExportSweepsEveryKindToTheArchiveRows() = runTest {
        Device().use { device ->
            device.seed()
            val iosZip = checkNotNull(javaClass.classLoader?.getResourceAsStream("cross-platform/ios-export.kudosbackup"))
                .use { it.readBytes() }
            val ios = checkNotNull(BackupImporter.importV2Zip(iosZip).rawManifestJson)

            device.replace(iosZip)

            val actual = device.manifest()
            for (key in SNAPSHOT_KEYS) {
                val expectedIds = activeIds(ios, key)
                assertTrue("Fixture must contain active rows for $key", expectedIds.isNotEmpty())
                assertEquals(key, expectedIds, activeIds(actual, key))
            }
            assertEquals(READING_LOG_AND_SEARCH_TOMBSTONES.values.toSet(), device.tombstoneTypes())
        }
    }

    @Test
    fun replaceWithLegacyManifestKeepsEveryLocalKind() = runTest {
        Device().use { device ->
            device.seed()
            val before = device.manifest()
            // A v2 archive from before these arrays were written can still replace its work rows.
            val old = BackupJson.parseToJsonElement(
                """{"version":2,"exportedAt":"2024-01-02T03:04:05Z","works":[],"bookmarks":[],"fonts":[],"settings":{}}"""
            ).jsonObject
            device.replace(zipManifest(old))

            val actual = device.manifest()
            assertEquals(before.filterKeys { it in SNAPSHOT_KEYS }, actual.filterKeys { it in SNAPSHOT_KEYS })
            assertTrue(device.tombstoneTypes().isEmpty())
            assertTrue(device.repository.captureLibrarySnapshot().works.single().isDeleted)
        }
    }

    @Test
    fun mergeStillKeepsLocalRowsWhenTheArchiveCarriesEmptyArrays() = runTest {
        Device().use { device ->
            device.seed()
            val before = device.manifest()
            val archive = JsonObject(before + SNAPSHOT_KEYS.associateWith { JsonArray(emptyList()) })
            device.repository.importV2ZipBytes(zipManifest(archive), BackupImportMode.MERGE)
            assertEquals(before.filterKeys { it in SNAPSHOT_KEYS }, device.manifest().filterKeys { it in SNAPSHOT_KEYS })
            assertTrue(device.tombstoneTypes().isEmpty())
        }
    }

    @Test
    fun decodedManifestKeepsTheDifferenceBetweenAnEmptyArrayAndNoSnapshot() {
        val header = mapOf("version" to JsonPrimitive(8), "exportedAt" to JsonPrimitive(NOW.toString()))
        val keys = SNAPSHOT_KEYS.toList()
        val empty = SNAPSHOT_KEYS.associateWith { JsonArray(emptyList()) }
        val withNulls = SNAPSHOT_KEYS.associateWith { JsonNull }
        fun roundTrip(json: Map<String, JsonElement>): JsonObject {
            val manifest = BackupImporter.decodeManifest(JsonObject(header + json).toString().toByteArray())
            return BackupJson.parseToJsonElement(BackupJson.encodeToString(manifest)).jsonObject
        }
        val absent = roundTrip(emptyMap())
        val nulled = roundTrip(withNulls)
        val present = roundTrip(empty)
        assertEquals(
            Triple(List(keys.size) { null }, List(keys.size) { null }, keys.map { empty.getValue(it) }),
            Triple(keys.map { absent[it] }, keys.map { nulled[it] }, keys.map { present[it] })
        )
    }

    @Test
    fun androidExportsEmptyArraysAndRoundTripsPopulatedRowsThroughReplace() = runTest {
        Device().use { source ->
            Device().use { fresh ->
                val empty = fresh.manifest()
                for (key in SNAPSHOT_KEYS) assertEquals(key, JsonArray(emptyList()), empty[key])

                source.seed()
                val bytes = source.repository.exportV2ZipBytes()
                val before = checkNotNull(BackupImporter.importV2Zip(bytes).rawManifestJson)
                fresh.replace(bytes)

                val after = fresh.manifest()
                for (key in SNAPSHOT_KEYS) {
                    assertFalse("Source must have rows for $key", before.getValue(key).jsonArray.isEmpty())
                    assertEquals(key, before[key], after[key])
                }
                assertTrue(fresh.tombstoneTypes().isEmpty())
            }
        }
    }

    private fun activeIds(manifest: JsonObject, key: String): Set<String> {
        val liveQueues = manifest.getValue("readingQueues").jsonArray.map { it.jsonObject }
            .filterNot { it["isDeleted"]?.jsonPrimitive?.content == "true" }
            .mapTo(mutableSetOf()) { it.getValue("id").jsonPrimitive.content.lowercase() }
        return manifest.getValue(key).jsonArray.map { it.jsonObject }
            .filterNot {
                it["isDeleted"]?.jsonPrimitive?.content == "true" ||
                    it["isPendingDeletion"]?.jsonPrimitive?.content == "true"
            }
            .filter { key != "readingQueueMemberships" || it.getValue("queueID").jsonPrimitive.content.lowercase() in liveQueues }
            .mapTo(mutableSetOf()) { it.getValue("id").jsonPrimitive.content.lowercase() }
    }

    private class Device : AutoCloseable {
        private val root = Files.createTempDirectory("kudos-replace-presence")
        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        private val db = Room.inMemoryDatabaseBuilder(
            ApplicationProvider.getApplicationContext<Context>(), KudosDatabase::class.java
        ).allowMainThreadQueries().build()
        val repository = BackupRepository(
            database = db,
            workFileStore = WorkFileStore(root),
            fontFileStore = FontFileStore(root),
            settingsRepository = SettingsRepository(PreferenceDataStoreFactory.create(scope = scope) {
                File(root.toFile(), "settings.preferences_pb")
            }),
            persistenceGate = PersistenceGate(),
            clock = { NOW },
            appVersion = "test"
        )

        suspend fun seed() {
            val work = SavedWork(id = id(1), title = "Local work", author = "Local author", dateAdded = CREATED,
                hasEpub = false, isQueuedForLater = true, epubPreservationStatusRaw = "queued")
            db.workDao().upsert(work.toEntity())
            val collection = WorkCollection(id = id(2), name = "Local collection", dateAdded = CREATED)
            db.collectionDao().upsert(collection.toEntity())
            db.collectionDao().addWork(CollectionWorkCrossRef(collection.id, work.id))
            val queue = ReadingQueue(id = id(3), name = "Local queue", dateCreated = CREATED,
                lastMembershipChangedAt = CREATED)
            db.readingQueueDao().upsertQueue(queue.toEntity())
            db.readingQueueDao().upsertMembership(
                ReadingQueueMembership(id = id(4), queueID = queue.id, workID = work.id, queuedAt = CREATED,
                    lastModifiedAt = CREATED, note = "Local queue note").toEntity()
            )
            db.savedSearchDao().upsert(SavedSearch(id = id(5), name = "Local search", dateAdded = CREATED).toEntity())
            val mark = ReadingAnnotation(id = id(6), workID = work.id, kindRaw = "highlight",
                locatorString = """{"href":"one.xhtml"}""", selectedText = "Highlight", createdAt = CREATED, lastModifiedAt = CREATED)
            db.annotationDao().upsert(mark.toEntity())
            db.annotationDao().upsert(mark.copy(id = id(7), kindRaw = "bookmark",
                locatorString = """{"href":"two.xhtml"}""", note = "Reading note").toEntity())
            db.readingLogDao().upsertSession(ReadingSessionEntity(id(8), work.id, workTitle = work.title,
                startedAt = CREATED, endedAt = CREATED.plusSeconds(60), durationSeconds = 60.0,
                lastModifiedAt = CREATED.plusSeconds(60)))
            db.readingLogDao().upsertFavorite(ReadingFavoriteEntity(id(9), "tag", "Local tag",
                createdAt = CREATED, lastModifiedAt = CREATED))
            db.readingLogDao().upsertWatermark(FandomReadWatermarkEntity(id(10), "Local fandom",
                lastVisitedAt = CREATED, lastModifiedAt = CREATED))
        }

        suspend fun manifest(): JsonObject =
            checkNotNull(BackupImporter.importV2Zip(repository.exportV2ZipBytes()).rawManifestJson)

        suspend fun replace(zip: ByteArray) {
            repository.importV2ZipBytes(zip, BackupImportMode.REPLACE_LIBRARY)
        }

        suspend fun tombstoneTypes(): Set<String> = db.syncTombstoneDao().getAll().mapTo(mutableSetOf()) { it.recordTypeRaw }

        override fun close() {
            db.close()
            scope.cancel()
            root.toFile().deleteRecursively()
        }
    }

    private companion object {
        val CREATED: Instant = Instant.parse("2024-01-01T00:00:00Z")
        val NOW: Instant = Instant.parse("2026-11-24T00:00:00Z")
        val READING_LOG_AND_SEARCH_TOMBSTONES = mapOf(
            "savedSearches" to SyncTombstoneRecordType.SAVED_SEARCH,
            "readingSessions" to SyncTombstoneRecordType.READING_SESSION,
            "readingFavorites" to SyncTombstoneRecordType.READING_FAVORITE,
            "fandomReadWatermarks" to SyncTombstoneRecordType.FANDOM_READ_WATERMARK
        )
        val SNAPSHOT_KEYS = setOf("collections", "readingQueues", "readingQueueMemberships", "annotations") +
            READING_LOG_AND_SEARCH_TOMBSTONES.keys

        fun id(n: Int) = "f0000000-0000-4000-8000-${n.toString().padStart(12, '0')}"

        fun zipManifest(manifest: JsonObject): ByteArray {
            val bytes = ByteArrayOutputStream()
            ZipOutputStream(bytes).use { zip ->
                zip.putNextEntry(ZipEntry(BackupPaths.MANIFEST))
                zip.write(manifest.toString().toByteArray())
                zip.closeEntry()
            }
            return bytes.toByteArray()
        }
    }
}
