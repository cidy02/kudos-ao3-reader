package io.github.cidy02.kudos.backup

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import io.github.cidy02.kudos.core.model.ReaderFontCatalog
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import java.time.Instant
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * READ-14: Android names fonts for what it shows, but stores, backs up and syncs every iOS font
 * id exactly as iOS writes it (`ReaderFontOption.builtIns` in Features/Reader/ReaderStyle.swift),
 * so a Palatino chosen on an iPhone is still Palatino there after a trip through Android. The
 * behaviour side of iOS `CustomFontBackupCompatibilityTests`: a font choice never changes on its
 * way through a backup.
 */
class ReaderFontIdRoundTripTest {
    private val dataStore = object : DataStore<Preferences> {
        override val data = MutableStateFlow(emptyPreferences())
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(data.value).also { data.value = it }
    }

    @Test fun everyIosBuiltInIdSurvivesBackupNormalizationAndSyncUnchanged() {
        ReaderFontCatalog.builtInIds.forEach { id ->
            val raw = BackupSettingsPayload(readerFontID = id)
            val normalized = BackupValidator.normalizeSettings(raw, availableFontFileNames = emptySet())
            assertEquals(id, normalized.readerFontID)
            // Sync takes the id as is (iOS `skipsReaderFont` is false for a known built-in).
            val incoming = SyncedSettingsPayload.incoming(raw, normalized.toCoreBackupSettings(), Instant.EPOCH)
            assertEquals(id, incoming.named["readerFontID"])
            assertEquals(id, normalized.toCoreBackupSettings().toBackupSettingsPayload().readerFontID)
        }
    }

    @Test fun everyIosBuiltInIdIsStoredAsIsAndAPickOfItsOwnRowKeepsIt() {
        val settings = SettingsRepository(dataStore)
        ReaderFontCatalog.builtInIds.forEach { id ->
            runBlocking { settings.updateReaderFontId(id) }
            val stored = runBlocking { settings.snapshot().reader.readerFontId }
            assertEquals(id, stored)
            val row = ReaderFontCatalog.builtIns.single { it.isChosen(stored) }
            runBlocking { settings.updateReaderFontId(row.idToStore(stored)) }
            assertEquals(id, runBlocking { settings.snapshot().reader.readerFontId })
        }
    }
}
