package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.search.SearchFiltersCodec
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.time.ZoneId
import java.util.zip.ZipInputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class CrossPlatformRestoreTest {
    private lateinit var harness: Harness

    @Before
    fun setUp() {
        harness = Harness()
    }

    @After
    fun tearDown() {
        harness.close()
    }

    // DATA-8 second review: the Replace undo copy is streamed to a file and forced to the disk; the file
    // reads back with every book the in-memory export holds. A failed export leaves no file behind.
    @Test
    fun aDurableFileExportReadsBackAndAFailedOneLeavesNothing() = runTest {
        BackupJson.decodeFromString<KudosBackupManifest>(
            resourceBytes("cross-platform/expected-values.json").toString(Charsets.UTF_8)
        ).tombstones.map { it.signerPublicKey }.filter { it.isNotBlank() }.forEach {
            harness.settings.trustTombstonePublicKey(it)
        }
        harness.repository.importV2ZipBytes(resourceBytes("cross-platform/ios-export.kudosbackup"))
        val inMemory = BackupImporter.importV2Zip(harness.repository.exportV2ZipBytes())
        val file = harness.root.resolve("undo.kudosbackup").toFile()

        val result = harness.repository.exportV2ZipToFile(file, durable = true)

        assertEquals(file.length(), result.archiveSize)
        BackupImporter.openV2Zip(file).use { opened ->
            assertEquals(inMemory.manifest.works.map { it.id }, opened.pack.manifest.works.map { it.id })
            assertEquals(inMemory.epubFilesByWorkId.keys, opened.pack.epubFilesByWorkId.keys)
            inMemory.epubFilesByWorkId.keys.forEach { id ->
                assertArrayEquals(inMemory.epubFilesByWorkId[id], opened.pack.epubFilesByWorkId[id])
            }
        }

        val unwritable = harness.root.resolve("missing-folder/undo.kudosbackup").toFile()
        assertTrue(runCatching { harness.repository.exportV2ZipToFile(unwritable, durable = true) }.isFailure)
        assertFalse(unwritable.exists())
    }

    @Test
    fun iosGoldenRestoresThroughRepositoryAndAndroidRoundTripsEverySharedField() = runTest {
        val iosBytes = resourceBytes("cross-platform/ios-export.kudosbackup")
        assertDeviceLocalFieldsAreAbsent(iosBytes)
        CrossPlatformFixtureFields.assertManifest(resourceBytes("cross-platform/expected-values.json"))
        val expected = BackupJson.decodeFromString<KudosBackupManifest>(
            resourceBytes("cross-platform/expected-values.json").toString(Charsets.UTF_8)
        )
        expected.tombstones.map { it.signerPublicKey }.filter { it.isNotBlank() }.forEach {
            harness.settings.trustTombstonePublicKey(it)
        }

        harness.repository.importV2ZipBytes(iosBytes)
        assertEquals("#2468AC", harness.settings.snapshot().app.accentColorHex)
        val importedPack = BackupImporter.importV2Zip(iosBytes)
        importedPack.epubFilesByWorkId.forEach { (workId, bytes) ->
            assertArrayEquals(bytes, Files.readAllBytes(harness.workFiles.workEpubPath(workId)))
        }
        // The converted import's original and the record of its conversion (iOS `Originals/`).
        assertEquals(2, importedPack.originalFilesByName.size)
        assertOriginalsRestored(importedPack, harness)
        CrossPlatformFixtureFields.assertPack(importedPack)
        CrossPlatformFixtureFields.assertRestored(harness.database, harness.fontFiles, harness.root.toFile())
        // Seed through Android models/stores too: its golden must exercise its own writers.
        CrossPlatformFixtureFields.seed(harness.database, harness.fontFiles, harness.root.toFile(),
            checkNotNull(harness.database.workDao().getById("10000000-0000-4000-8000-000000000002")).toDomain())

        val androidBytes = harness.repository.exportV2ZipBytes()
        assertDeviceLocalFieldsAreAbsent(androidBytes)
        val androidPack = BackupImporter.importV2Zip(androidBytes)
        CrossPlatformFixtureFields.assertPack(androidPack)
        val androidManifest = androidPack.manifest
        // What iOS put in comes back out of Android, byte for byte, under iOS's names.
        assertEquals(importedPack.originalFilesByName.keys, androidPack.originalFilesByName.keys)
        importedPack.originalFilesByName.forEach { (name, bytes) ->
            assertArrayEquals(name, bytes, androidPack.originalFilesByName[name])
        }
        assertEquals(canonical(expected), canonical(androidManifest))
        assertFalse(androidManifest.works.any { it.id.isBlank() })

        val androidFixture = fixturePath("KudosTests/Fixtures/cross-platform/android-export.kudosbackup")
        if (System.getProperty("kudos.writeGolden") == "true") {
            Files.createDirectories(androidFixture.parent)
            Files.write(androidFixture, androidBytes)
        } else {
            val committed = Files.readAllBytes(androidFixture)
            CrossPlatformFixtureFields.assertPack(BackupImporter.importV2Zip(committed))
            assertEquals(canonical(androidManifest), canonical(BackupImporter.importV2Zip(committed).manifest))
        }

        val roundTrip = Harness()
        try {
            expected.tombstones.map { it.signerPublicKey }.filter { it.isNotBlank() }.forEach {
                roundTrip.settings.trustTombstonePublicKey(it)
            }
            roundTrip.repository.importV2ZipBytes(androidBytes)
            val roundTripManifest = BackupImporter.importV2Zip(
                roundTrip.repository.exportV2ZipBytes()
            ).manifest
            assertEquals(canonical(expected), canonical(roundTripManifest))
            importedPack.epubFilesByWorkId.forEach { (workId, bytes) ->
                assertArrayEquals(bytes, Files.readAllBytes(roundTrip.workFiles.workEpubPath(workId)))
            }
            assertOriginalsRestored(importedPack, roundTrip)
            CrossPlatformFixtureFields.assertRestored(roundTrip.database, roundTrip.fontFiles, roundTrip.root.toFile())
        } finally {
            roundTrip.close()
        }
    }

    @Test
    fun goldenManifestRestoresChosenAccentThroughDecodeManifest() = runTest {
        val manifestBytes = ZipInputStream(
            ByteArrayInputStream(resourceBytes("cross-platform/ios-export.kudosbackup"))
        ).use { zip ->
            generateSequence { zip.nextEntry }
                .first { it.name == BackupPaths.MANIFEST }
            zip.readBytes()
        }
        val manifest = BackupValidator.decodeManifest(manifestBytes)
        assertEquals("#2468AC", manifest.settings.accentColorHex)
        val normalized = BackupValidator.normalizeSettings(manifest.settings, emptySet())
        harness.settings.replaceAll(normalized.toCoreBackupSettings().toSettings())
        assertEquals("#2468AC", harness.settings.snapshot().app.accentColorHex)
    }

    /**
     * Android's own saved-search writer against a search Swift's encoder wrote: the same 37 keys
     * and, dates aside, the same values. iOS throws on a value it does not know, and that fails
     * its whole manifest, so this is the check that an Android-made search cannot stop an iPhone.
     * A date is an instant on iOS and a calendar day here; same text shape, same day.
     */
    @Test
    fun androidWritesASavedSearchsFiltersTheWayIosDoes() {
        val iosManifest = BackupImporter.importV2Zip(resourceBytes("cross-platform/ios-export.kudosbackup")).manifest
        val ios = requireNotNull(iosManifest.savedSearches).single().filters
        assertEquals(37, ios.size)
        val decoded = SearchFiltersCodec.decode(ios.toString())
        val android = BackupJson.parseToJsonElement(
            SearchFiltersCodec.encode(decoded.copy(preservedFilterValues = emptyMap()))
        ).jsonObject
        val dates = setOf("dateFrom", "dateTo")
        assertEquals(ios.keys, android.keys)
        assertEquals(ios - dates, android - dates)
        val shape = Regex("""\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z""")
        dates.forEach { key ->
            val theirs = ios.getValue(key).jsonPrimitive.content
            val ours = android.getValue(key).jsonPrimitive.content
            assertTrue("$key $theirs", shape.matches(theirs))
            assertTrue("$key $ours", shape.matches(ours))
            assertEquals(key, localDay(theirs), localDay(ours))
        }
    }

    /**
     * DATA-9: every key the iOS golden's manifest carries comes back out of Android as iOS wrote
     * it, compared as JSON values rather than through Android's typed model (which would hide a
     * key it does not type). Checked after one Android export and after a second Android device
     * restores that export. [GOLDEN_KEY_DIFFS] lists every path that does not come back
     * unchanged; a path that starts or stops differing fails this test until the list says so.
     * iOS mirror: KudosTests/CrossPlatformBackupTests.swift (typed fields only today).
     */
    @Test
    fun everyKeyTheIosGoldenCarriesComesBackOutOfAndroidUnchanged() = runTest {
        val iosBytes = resourceBytes("cross-platform/ios-export.kudosbackup")
        val ios = manifestObject(iosBytes)
        trustGoldenSigners(harness)
        harness.repository.importV2ZipBytes(iosBytes)
        val firstBytes = harness.repository.exportV2ZipBytes()
        val second = Harness().use { device ->
            trustGoldenSigners(device)
            device.repository.importV2ZipBytes(firstBytes)
            manifestObject(device.repository.exportV2ZipBytes())
        }
        val afterOne = GoldenKeyDiff.between(ios, manifestObject(firstBytes))
        val afterTwo = GoldenKeyDiff.between(ios, second)
        fun shown(diffs: Map<String, String>) = diffs.entries.joinToString("\n") { "  ${it.key}: ${it.value}" }
        val report = "after one Android export:\n${shown(afterOne)}\nafter a second Android device:\n${shown(afterTwo)}"
        println("DATA-9 golden key diff\n$report")
        assertTrue(report, afterOne == GOLDEN_KEY_DIFFS && afterTwo == GOLDEN_KEY_DIFFS)
    }

    private suspend fun trustGoldenSigners(device: Harness) {
        val golden = BackupImporter.importV2Zip(resourceBytes("cross-platform/ios-export.kudosbackup")).manifest
        golden.tombstones.map { it.signerPublicKey }.filter { it.isNotBlank() }.forEach {
            device.settings.trustTombstonePublicKey(it)
        }
    }

    private fun manifestObject(archive: ByteArray): JsonObject {
        val text = ZipInputStream(ByteArrayInputStream(archive)).use { zip ->
            generateSequence { zip.nextEntry }.first { it.name == BackupPaths.MANIFEST }
            zip.readBytes().toString(Charsets.UTF_8)
        }
        return Json.parseToJsonElement(text).jsonObject
    }

    private fun localDay(instant: String) = Instant.parse(instant).atZone(ZoneId.systemDefault()).toLocalDate()

    /** Every `Originals/` file of [pack] is on [device], under the work it names. */
    private suspend fun assertOriginalsRestored(pack: KudosBackupPackage, device: Harness) {
        pack.originalFilesByName.forEach { (name, bytes) ->
            val (workId, isRecord) = checkNotNull(BackupPaths.parseOriginalFileName(name)) { name }
            if (isRecord) {
                assertArrayEquals(name, bytes, device.workFiles.readConversionRecord(workId))
            } else {
                val (extension, original) = checkNotNull(device.workFiles.readOriginal(workId)) { name }
                assertEquals(name.substringAfterLast('.'), extension)
                assertArrayEquals(name, bytes, original)
            }
        }
    }

    private fun canonical(manifest: KudosBackupManifest): KudosBackupManifest {
        val systemQueue = requireNotNull(manifest.readingQueues).firstOrNull { it.kindRaw == "savedForLater" }
        val canonicalSystemId = "00000000-0000-0000-0000-000000000000"
        return manifest.copy(
            exportedAt = "",
            exportedBy = null,
            // DATA-3: Android, like iOS today, always writes both Insights event lists; the golden
            // fixture predates them. Empty and absent hold the same (no) observations.
            chapterUpdateEvents = manifest.chapterUpdateEvents?.takeIf { it.isNotEmpty() },
            ownAO3ActionEvents = manifest.ownAO3ActionEvents?.takeIf { it.isNotEmpty() },
            works = manifest.works.map {
                it.copy(
                    id = canonicalId(it.id),
                    permanentDeletionScheduledAt = null,
                    collectionIDs = emptyList(),
                    readiumLocatorPlatform = null,
                    readiumLocatorEngine = null,
                    readiumLocatorVersion = null
                )
            }.sortedBy { it.id },
            bookmarks = manifest.bookmarks.map {
                it.copy(id = it.id?.let(::canonicalId))
            }.sortedBy { it.id ?: it.urlString },
            fonts = manifest.fonts.sortedBy { it.fileName },
            collections = requireNotNull(manifest.collections).map {
                it.copy(
                    id = canonicalId(it.id),
                    workIDs = it.workIDs.map(::canonicalId),
                    // An empty order (a collection with no works, as 3ge's deleted one) stays empty.
                    workOrderRaw = it.workOrderRaw?.takeIf(String::isNotEmpty)
                        ?.split(',')?.joinToString(",", transform = ::canonicalId) ?: it.workOrderRaw,
                    permanentDeletionScheduledAt = null
                )
            }.sortedBy { it.id },
            savedSearches = requireNotNull(manifest.savedSearches).map {
                it.copy(id = canonicalId(it.id))
            }.sortedBy { it.id },
            readingQueues = requireNotNull(manifest.readingQueues).map {
                it.copy(
                    id = if (it.kindRaw == "savedForLater") canonicalSystemId else canonicalId(it.id),
                    permanentDeletionScheduledAt = null
                )
            }.sortedBy { it.id },
            readingQueueMemberships = requireNotNull(manifest.readingQueueMemberships).map {
                it.copy(
                    id = canonicalId(it.id),
                    queueID = if (canonicalId(it.queueID) == systemQueue?.id?.let(::canonicalId)) {
                        canonicalSystemId
                    } else {
                        canonicalId(it.queueID)
                    },
                    workID = canonicalId(it.workID)
                )
            }.sortedBy { it.id },
            annotations = requireNotNull(manifest.annotations).map {
                it.copy(id = canonicalId(it.id), workID = canonicalId(it.workID))
            }.sortedBy { it.id },
            readingSessions = requireNotNull(manifest.readingSessions).map {
                it.copy(id = canonicalId(it.id), workID = canonicalId(it.workID))
            }.sortedBy { it.id },
            readingFavorites = requireNotNull(manifest.readingFavorites).map {
                it.copy(id = canonicalId(it.id))
            }.sortedBy { it.id },
            fandomReadWatermarks = requireNotNull(manifest.fandomReadWatermarks).map {
                it.copy(id = canonicalId(it.id))
            }.sortedBy { it.id },
            tombstones = manifest.tombstones.map {
                it.copy(id = canonicalId(it.id), recordID = canonicalId(it.recordID))
            }.sortedBy { it.id },
            settings = manifest.settings.copy(readerFontID = "system")
        )
    }

    private fun canonicalId(value: String): String = BackupPaths.canonicalUuid(value)

    private fun assertDeviceLocalFieldsAreAbsent(archive: ByteArray) {
        val manifest = ZipInputStream(ByteArrayInputStream(archive)).use { zip ->
            generateSequence { zip.nextEntry }
                .first { it.name == BackupPaths.MANIFEST }
            zip.readBytes().toString(Charsets.UTF_8)
        }
        CrossPlatformFixtureFields.assertManifest(manifest.toByteArray())
        assertFalse(manifest.contains("\"freedAt\""))
        // DATA-2: `authorIdentitiesJSON` is no longer device-local. iOS exports it since T-541 (X-2c),
        // and Android now types it, so it is covered by WorkRecordFieldsBackupTest instead.
    }

    private fun resourceBytes(name: String): ByteArray {
        return checkNotNull(javaClass.classLoader?.getResourceAsStream(name)) {
            "Missing test resource $name. Regenerate with KUDOS_WRITE_GOLDEN=1."
        }.use { it.readBytes() }
    }

    private fun fixturePath(relative: String): java.nio.file.Path {
        var candidate = File(System.getProperty("user.dir")).absoluteFile
        while (!File(candidate, "KudosTests").isDirectory && candidate.parentFile != null) {
            candidate = candidate.parentFile
        }
        return candidate.toPath().resolve(relative)
    }

    private companion object {
        /**
         * Paths of the iOS golden that do not come back out of Android byte for byte, with how
         * they differ. `[]` stands for every record of a list. See
         * docs/android/parity-reviews/DATA-9.md for what each means and which package fixes it.
         */
        val GOLDEN_KEY_DIFFS: Map<String, String> = sortedMapOf(
            // Android writes every UUID lowercase; iOS writes uppercase. Both read either case.
            "annotations[].id" to "uuid case",
            "bookmarks[].id" to "uuid case",
            "collections[].id" to "uuid case",
            "readingQueues[].id" to "uuid case",
            "tombstones[].id" to "uuid case",
            "tombstones[].recordID" to "uuid case",
            // A whole-number Double: iOS writes `33`, kotlinx.serialization writes `33.0`.
            "annotations[].progression" to "number spelling",
            "readingSessions[].durationSeconds" to "number spelling",
            "settings.readerMargin" to "number spelling",
            "works[].lastScrollFraction" to "number spelling"
        )
    }

    private class Harness : AutoCloseable {
        private val context = ApplicationProvider.getApplicationContext<Context>()
        private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val root = Files.createTempDirectory("kudos-cross-platform")
        val database: KudosDatabase = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val settings = SettingsRepository(
            PreferenceDataStoreFactory.create(
                scope = scope,
                produceFile = { root.resolve("settings.preferences_pb").toFile() }
            )
        )
        val workFiles = WorkFileStore(root)
        val fontFiles = FontFileStore(root)
        val repository = BackupRepository(
            database = database,
            workFileStore = workFiles,
            fontFileStore = fontFiles,
            settingsRepository = settings,
            persistenceGate = PersistenceGate(),
            clock = { Instant.parse("2026-01-15T12:00:00Z") },
            appVersion = "cross-platform-test"
        )

        override fun close() {
            database.close()
            scope.cancel()
            root.toFile().deleteRecursively()
        }
    }
}
