package io.github.cidy02.kudos.reader

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import io.github.cidy02.kudos.backup.BackupJson
import io.github.cidy02.kudos.backup.BackupSettingsPayload
import io.github.cidy02.kudos.backup.BackupValidator
import io.github.cidy02.kudos.backup.SyncedSettingsPayload
import io.github.cidy02.kudos.backup.toBackupSettingsPayload
import io.github.cidy02.kudos.backup.toCoreBackupSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.data.preferences.SyncedSettings
import java.io.File
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-18: "Card at chapter ends" (iOS `ReaderEndState.preferenceKey`). Mirrors iOS
 * `SyncedSettingsTests.theChapterEndCardChoiceTravelsAndAnUntouchedDeviceExportsNothing` and the
 * `extraKeys` lines added with T-END1.
 */
class ReaderCardAtChapterEndsSettingTest {
    private val tempDir = Files.createTempDirectory("kudos-card-setting").toFile()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val now = Instant.parse("2026-12-20T10:00:00Z")

    private fun device(name: String) = SettingsRepository(
        PreferenceDataStoreFactory.create(scope = scope, produceFile = { File(tempDir, "$name.preferences_pb") }),
        clock = { now }
    )

    private suspend fun publish(from: SettingsRepository): String =
        BackupJson.encodeToString(BackupSettingsPayload.serializer(), from.captureBackupSettings().toBackupSettingsPayload())

    private suspend fun pull(into: SettingsRepository, json: String) {
        val raw = BackupJson.decodeFromString(BackupSettingsPayload.serializer(), json)
        val normalized = BackupValidator.normalizeSettings(raw, emptySet()).toCoreBackupSettings()
        into.applyBackupSettings(SyncedSettingsPayload.incoming(raw, normalized, now), fromSync = true, archiveDate = now)
    }

    // LESSONS.md: cancel and join the DataStore's scope before deleting its folder (fix round 1, P3-6).
    @After fun tearDown() {
        runBlocking { scope.coroutineContext[Job]?.cancelAndJoin() }
        tempDir.deleteRecursively()
    }

    // iOS: `#expect(KudosBackupSettings.extraKeys[ReaderEndState.preferenceKey] == .bool)` and not a recency key.
    @Test fun theKeyAndDefaultAreIosOwnAndItTravelsAsABoolExtra() {
        assertEquals("readerCardAtChapterEnds", ReaderEndState.PREFERENCE_KEY)
        assertTrue(ReaderEndState.DEFAULT_ENABLED)
        assertEquals(SyncedSettings.Kind.BOOL, SyncedSettings.extraKeys[ReaderEndState.PREFERENCE_KEY]?.kind)
        assertFalse(ReaderEndState.PREFERENCE_KEY in SyncedSettings.namedKeys)
        assertTrue(SyncedSettings.isOwned(ReaderEndState.PREFERENCE_KEY))
    }

    // iOS theChapterEndCardChoiceTravelsAndAnUntouchedDeviceExportsNothing
    @Test fun theChapterEndCardChoiceTravelsAndAnUntouchedDeviceExportsNothing() = runBlocking {
        val source = device("source")
        assertTrue(source.snapshot().reader.cardAtChapterEnds)
        val untouched = BackupJson.parseToJsonElement(publish(source)).jsonObject
        assertNull((untouched["extras"] as? JsonObject)?.get(ReaderEndState.PREFERENCE_KEY))

        source.updateCardAtChapterEnds(false)
        assertFalse(source.snapshot().reader.cardAtChapterEnds)
        val captured = publish(source)
        val extras = BackupJson.parseToJsonElement(captured).jsonObject["extras"]?.jsonObject
        assertEquals(JsonPrimitive(false), extras?.get(ReaderEndState.PREFERENCE_KEY))

        val target = device("target")
        assertTrue(target.snapshot().reader.cardAtChapterEnds)
        pull(target, captured)
        assertFalse(target.snapshot().reader.cardAtChapterEnds)
    }
}
