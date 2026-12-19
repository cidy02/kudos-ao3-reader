package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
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
 * DATA-6 through the backup repository: an iOS-made archive with writing recovery copies restores
 * on Android in every mode and goes back out; a copy this device saved is exported; a malicious
 * file name is refused; iOS's data files ride the pass-through, folded by newer file. Mirrors the
 * restore half of iOS `CompleteSnapshotSyncTests` (`KudosBackupRecoveryCopy.apply` /
 * `KudosBackupDocument.apply` run on every mode, `KudosBackup.swift` restore).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WritingRecoveryBackupRoundTripTest {
    private val root = Files.createTempDirectory("kudos-writing-recovery-backup").toFile()
    private val settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private lateinit var database: KudosDatabase
    private lateinit var repository: BackupRepository
    private val recovery = WritingTextRecovery.inFilesDir(root.toPath())
    private val now = Instant.parse("2026-06-27T00:00:00Z")
    private val digest = "0123456789abcdef".repeat(4)

    private fun iosManifest(extra: String = "") = """{
        "version":8,"exportedAt":"2026-06-26T11:00:00.000Z","works":[],
        "writingRecovery":[
            {"entry":{"originalDigest":"od","savedAt":"2026-06-26T10:30:00.000Z","text":"Unpublished chapter"},
             "fileName":"$digest.0F6B2C8E-1D2A-4B3C-9E8F-7A6B5C4D3E2F.json"},
            {"entry":{"originalDigest":"od","savedAt":"2026-06-26T10:31:00.000Z","text":"escape"},
             "fileName":"../$digest.json"}
        ],
        "documents":[{"data":"e30=","modifiedAt":"2026-06-26T10:35:00.000Z","name":"mail/updates.json"}]
        $extra
    }"""

    private fun zip(manifest: String): ByteArray = ByteArrayOutputStream().use { out ->
        ZipOutputStream(out).use { zip ->
            zip.putNextEntry(ZipEntry(BackupPaths.MANIFEST))
            zip.write(manifest.toByteArray(Charsets.UTF_8))
            zip.closeEntry()
        }
        out.toByteArray()
    }

    private fun manifestOf(archive: ByteArray): JsonObject = ZipInputStream(ByteArrayInputStream(archive)).use { zip ->
        generateSequence { zip.nextEntry }.first { it.name == BackupPaths.MANIFEST }
        Json.parseToJsonElement(zip.readBytes().toString(Charsets.UTF_8)).jsonObject
    }

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).allowMainThreadQueries().build()
        val settings = SettingsRepository(PreferenceDataStoreFactory.create(scope = settingsScope,
            produceFile = { root.resolve("settings.preferences_pb") }))
        repository = BackupRepository(database, WorkFileStore(root.toPath()), FontFileStore(root.toPath()),
            settings, PersistenceGate(), clock = { now })
    }

    @After fun cleanUp() { database.close(); settingsScope.cancel(); root.deleteRecursively() }

    private val sessionName = "$digest.0F6B2C8E-1D2A-4B3C-9E8F-7A6B5C4D3E2F.json"

    @Test fun anIosArchiveWithRecoveryCopiesRestoresHereAndGoesBackOut() = runTest {
        repository.importV2ZipBytes(zip(iosManifest()))
        val restored = recovery.load(recovery.directory.resolve(sessionName))!!
        assertEquals("Unpublished chapter", restored.text)
        assertEquals("od", restored.originalDigest)
        assertEquals(Instant.parse("2026-06-26T10:30:00Z"), WritingTextRecovery.savedAtInstant(restored.savedAt))
        // The malicious name wrote nothing, inside the folder or beside it.
        assertEquals(listOf(sessionName), recovery.allCopyURLs().map { it.fileName.toString() })
        assertFalse(Files.exists(root.toPath().resolve("$digest.json")))

        val outgoing = manifestOf(repository.exportV2ZipBytes())
        val original = Json.parseToJsonElement(iosManifest()).jsonObject
        assertEquals(original.getValue("writingRecovery").jsonArray.take(1), outgoing.getValue("writingRecovery").jsonArray.toList())
        // The data files Android does not read pass on as they came.
        assertEquals(original["documents"], outgoing["documents"])
    }

    @Test fun everyRestoreModeAddsCopiesAndNoneRemovesOne() = runTest {
        val mine = recovery.fileURL("reader", "work:1:chapter:2", "content")
        val session = recovery.sessionURL(mine)
        recovery.save("typed here", "original", session)
        for (mode in BackupImportMode.entries) {
            repository.importV2ZipBytes(zip(iosManifest()), mode)
            assertEquals(mode.name, "Unpublished chapter", recovery.load(recovery.directory.resolve(sessionName))?.text)
            // An archive that does not hold this device's copy never removes it.
            assertEquals(mode.name, "typed here", recovery.load(session)?.text)
            Files.delete(recovery.directory.resolve(sessionName))
        }
    }

    @Test fun aNewerSaveHereIsKeptAndANewerIncomingSaveReplacesAnOlderOne() = runTest {
        val path = recovery.directory.resolve(sessionName)
        recovery.writeRestoredCopy(
            sessionName,
            WritingTextRecovery.Entry("newer here", "od", WritingTextRecovery.savedAtValue(Instant.parse("2026-06-26T10:45:00Z")))
        )
        repository.importV2ZipBytes(zip(iosManifest()))
        assertEquals("newer here", recovery.load(path)?.text)

        recovery.writeRestoredCopy(
            sessionName,
            WritingTextRecovery.Entry("older here", "od", WritingTextRecovery.savedAtValue(Instant.parse("2026-06-26T10:00:00Z")))
        )
        repository.importV2ZipBytes(zip(iosManifest()))
        assertEquals("Unpublished chapter", recovery.load(path)?.text)
    }

    @Test fun aCopyThisDeviceSavedIsExportedWithIOSsShape() = runTest {
        val key = recovery.fileURL("reader", "work:new", "content")
        val session = recovery.sessionURL(key)
        recovery.save("<p>draft</p>", "", session)
        val copy = manifestOf(repository.exportV2ZipBytes()).getValue("writingRecovery").jsonArray.single().jsonObject
        assertEquals(session.fileName.toString(), copy["fileName"]?.jsonPrimitive?.content)
        val entry = copy.getValue("entry").jsonObject
        assertEquals(setOf("accountDigest", "originalDigest", "savedAt", "text"), entry.keys)
        // The account is a digest, never the name (iOS `Entry.accountDigest`).
        assertEquals(WritingTextRecovery.digest("reader"), entry["accountDigest"]?.jsonPrimitive?.content)
        assertEquals("<p>draft</p>", entry["text"]?.jsonPrimitive?.content)
        assertEquals(WritingTextRecovery.digest(""), entry["originalDigest"]?.jsonPrimitive?.content)
        // An ISO-8601 date with milliseconds, as every manifest date.
        assertTrue(Regex("""\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z""").matches(entry["savedAt"]!!.jsonPrimitive.content))
    }

    @Test fun aLibraryWithNoCopiesWritesNoKey() = runTest {
        assertNull(manifestOf(repository.exportV2ZipBytes())["writingRecovery"])
    }

    /**
     * Replace still sets the old overlay's data files aside with the library it described (A-541);
     * the recovery copies, which are this device's files, stay.
     */
    @Test fun replaceKeepsRecoveryCopiesAndTakesOnlyTheIncomingDataFiles() = runTest {
        repository.importV2ZipBytes(zip(iosManifest()), BackupImportMode.MERGE)
        val second = """{"version":8,"exportedAt":"2026-06-26T12:00:00.000Z","works":[],
            "documents":[{"data":"e30=","modifiedAt":"2026-06-26T11:50:00.000Z","name":"subscriptionScan/a.json"}]}"""
        repository.importV2ZipBytes(zip(second), BackupImportMode.REPLACE_LIBRARY)
        val outgoing = manifestOf(repository.exportV2ZipBytes())
        assertEquals(
            listOf("subscriptionScan/a.json"),
            outgoing.getValue("documents").jsonArray.map { it.jsonObject["name"]?.jsonPrimitive?.content }
        )
        assertEquals(listOf(sessionName), outgoing.getValue("writingRecovery").jsonArray.map {
            it.jsonObject["fileName"]?.jsonPrimitive?.content
        })
    }

    @Test fun aMergeImportKeepsTheNewerOfTwoDataFiles() = runTest {
        repository.importV2ZipBytes(zip(iosManifest()), BackupImportMode.MERGE)
        // A later archive whose mail list is older than the one already carried.
        val later = """{"version":8,"exportedAt":"2026-06-26T12:00:00.000Z","works":[],
            "documents":[{"data":"W10=","modifiedAt":"2026-06-26T09:00:00.000Z","name":"mail/updates.json"}]}"""
        repository.importV2ZipBytes(zip(later), BackupImportMode.MERGE)
        val mail = manifestOf(repository.exportV2ZipBytes()).getValue("documents").jsonArray.single().jsonObject
        assertEquals("e30=", mail["data"]?.jsonPrimitive?.content)
    }
}
