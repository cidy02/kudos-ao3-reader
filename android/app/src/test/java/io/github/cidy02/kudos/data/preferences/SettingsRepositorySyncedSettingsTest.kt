package io.github.cidy02.kudos.data.preferences

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import io.github.cidy02.kudos.backup.BackupJson
import io.github.cidy02.kudos.backup.BackupSettingsPayload
import io.github.cidy02.kudos.backup.BackupValidator
import io.github.cidy02.kudos.backup.SyncedSettingsPayload
import io.github.cidy02.kudos.backup.toBackupSettingsPayload
import io.github.cidy02.kudos.backup.toCoreBackupSettings
import java.io.File
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Two devices' settings through the same JSON a sync folder carries (DATA-5, T-541): the
 * repository's capture, the manifest's settings payload, and the clock's apply on the other side.
 */
class SettingsRepositorySyncedSettingsTest {
    private val tempDir = Files.createTempDirectory("kudos-synced-settings").toFile()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var now = Instant.parse("2026-07-01T10:00:00Z")

    private fun device(name: String) = SettingsRepository(
        PreferenceDataStoreFactory.create(scope = scope, produceFile = { File(tempDir, "$name.preferences_pb") }),
        clock = { now }
    )

    /** What one device writes to the folder: its settings payload as JSON, and its export date. */
    private suspend fun publish(from: SettingsRepository): Pair<String, Instant> =
        BackupJson.encodeToString(from.captureBackupSettings().toBackupSettingsPayload()) to now

    private suspend fun pull(into: SettingsRepository, copy: Pair<String, Instant>, fromSync: Boolean = true) {
        val raw = BackupJson.decodeFromString<BackupSettingsPayload>(copy.first)
        val normalized = BackupValidator.normalizeSettings(raw, emptySet()).toCoreBackupSettings()
        into.applyBackupSettings(SyncedSettingsPayload.incoming(raw, normalized, now), fromSync, copy.second)
    }

    private fun tick(minutes: Long = 1) { now = now.plusSeconds(60 * minutes) }

    @After fun tearDown() { scope.cancel(); tempDir.deleteRecursively() }

    /** iOS CompleteSnapshotSyncTests.aSettingChangedHereSurvivesTheNextSyncAndReachesTheOtherDevice. */
    @Test fun aSettingChangedHereSurvivesTheNextSyncAndReachesTheOtherDevice() = runBlocking {
        val here = device("here")
        val there = device("there")
        here.updateReaderFontPt(19.0)
        tick()
        val first = publish(here)
        pull(there, first)
        assertEquals(19.0, there.snapshot().reader.readerFontPt, 0.0)

        tick()
        here.updateReaderFontPt(22.0)
        tick()
        // The folder still holds the older copy: it must not put the edit back.
        pull(here, first)
        assertEquals(22.0, here.snapshot().reader.readerFontPt, 0.0)
        val second = publish(here)
        pull(there, second)
        assertEquals(22.0, there.snapshot().reader.readerFontPt, 0.0)
    }

    /**
     * The audit's device check, on two repositories: Keep screen awake changed on one device and
     * text size on the other, each syncing both ways, keeps both edits on both
     * (iOS SyncedSettingsTests `theNewerStampWinsAndTheOlderOneLeavesTheValueAlone`).
     */
    @Test fun twoDevicesEachKeepBothEditsAfterSyncingBothWays() = runBlocking {
        val android = device("android")
        val other = device("other")
        tick()
        android.updateKeepScreenAwake(true)
        tick()
        other.updateReaderFontPt(24.0)
        tick()

        val fromAndroid = publish(android)
        val fromOther = publish(other)
        pull(other, fromAndroid)
        pull(android, fromOther)
        tick()
        // A second round, each reading the copy the other wrote after the first.
        val androidAgain = publish(android)
        val otherAgain = publish(other)
        pull(other, androidAgain)
        pull(android, otherAgain)

        for (device in listOf(android, other)) {
            val settings = device.snapshot()
            assertTrue(settings.reader.keepScreenAwake)
            assertEquals(24.0, settings.reader.readerFontPt, 0.0)
        }
        // Both copies now carry the same stamp for each edit.
        val a = BackupJson.parseToJsonElement(publish(android).first).jsonObject
        val b = BackupJson.parseToJsonElement(publish(other).first).jsonObject
        assertEquals(a["modifiedAt"], b["modifiedAt"])
        assertEquals(JsonPrimitive(true), a.getValue("extras").jsonObject["keepScreenAwake"])
    }

    /** iOS SyncedSettingsTests `aChoiceResetOnAnotherDeviceIsResetHereToo`, end to end. */
    @Test fun aResetHereTravelsAndIsResetThere() = runBlocking {
        val here = device("reset-here")
        val there = device("reset-there")
        tick()
        here.updateKeepScreenAwake(true)
        tick()
        pull(there, publish(here))
        assertTrue(there.snapshot().reader.keepScreenAwake)

        tick()
        here.resetToDefaults()
        tick()
        val afterReset = publish(here)
        assertFalse(BackupJson.parseToJsonElement(afterReset.first).jsonObject["extras"]
            ?.jsonObject.orEmpty().containsKey("keepScreenAwake"))
        pull(there, afterReset)
        assertFalse(there.snapshot().reader.keepScreenAwake)
    }

    /** A device that never edited anything writes neither key, as iOS's `capture` does. */
    @Test fun aDeviceWithNoEditsWritesNoStampsOrExtras() = runBlocking {
        val fresh = device("fresh")
        val json = BackupJson.parseToJsonElement(publish(fresh).first).jsonObject
        assertNull(json["modifiedAt"])
        assertNull(json["extras"])
    }
}
