package io.github.cidy02.kudos.data.preferences

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** KOKORO-ENGINE: the one-time move of the stored voice from a sherpa index to a v1.0 name. */
class SettingsRepositoryKokoroV1MigrationTest {
    private val tempDir = Files.createTempDirectory("kudos-kokoro-v1-migration").toFile()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val dataStore = PreferenceDataStoreFactory.create(
        scope = scope, produceFile = { File(tempDir, "settings.preferences_pb") })
    private val repository = SettingsRepository(dataStore)
    private val voiceKey = stringPreferencesKey("readerSpeechVoiceID")
    private val doneKey = booleanPreferencesKey("readerSpeechVoiceID.kokoroV1")

    @After fun tearDown() {
        scope.cancel()
        tempDir.deleteRecursively()
    }

    private fun migrated(stored: String?): String? = runBlocking {
        dataStore.edit {
            it.remove(doneKey)
            if (stored == null) it.remove(voiceKey) else it[voiceKey] = stored
        }
        repository.migrateSpeechVoiceToKokoroV1()
        assertEquals(true, dataStore.data.first()[doneKey])
        dataStore.data.first()[voiceKey]
    }

    @Test fun storedIndexesBecomeVoiceNames() {
        assertEquals("af_heart", migrated("0"))
        assertEquals("af_bella", migrated("1"))
        assertEquals("bf_emma", migrated("7"))
        assertEquals("bm_lewis", migrated("10"))
    }

    @Test fun anIndexV1CannotPlaceIsClearedAndNamesAreLeftAlone() {
        assertNull(migrated("11"))
        assertNull(migrated(null))
        assertEquals("af_bella", migrated("af_bella"))
        // Not ours to judge: a non-index value stays as stored and reads as the default voice.
        assertEquals("com.example.voice", migrated("com.example.voice"))
    }

    @Test fun itRunsOnce() = runBlocking {
        dataStore.edit { it[voiceKey] = "3" }
        repository.migrateSpeechVoiceToKokoroV1()
        assertEquals("af_sarah", repository.speechPreferences.first().voiceIdentifier)
        // A later "3" (never written by a v1.0 build) is left as it is.
        dataStore.edit { it[voiceKey] = "3" }
        repository.migrateSpeechVoiceToKokoroV1()
        assertEquals("3", dataStore.data.first()[voiceKey])
    }
}
