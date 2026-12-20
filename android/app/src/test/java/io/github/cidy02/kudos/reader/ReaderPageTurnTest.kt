package io.github.cidy02.kudos.reader

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import io.github.cidy02.kudos.backup.BackupJson
import io.github.cidy02.kudos.backup.BackupSettingsPayload
import io.github.cidy02.kudos.backup.BackupValidator
import io.github.cidy02.kudos.backup.SyncedSettingsPayload
import io.github.cidy02.kudos.backup.toBackupSettingsPayload
import io.github.cidy02.kudos.backup.toCoreBackupSettings
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.core.model.ReaderPageTurnStyle
import io.github.cidy02.kudos.core.model.ReaderSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.reader.settings.ReaderPageTransition
import io.github.cidy02.kudos.reader.settings.ReaderPageTurnPolicy
import io.github.cidy02.kudos.reader.settings.ReaderSettingsMapper
import io.github.cidy02.kudos.core.model.AppSettings
import java.io.File
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * READ-10: the Page Turn setting. Mirrors iOS `KudosTests/ReaderPageTurnTests.swift`; each test
 * names the one it follows. Android leaves Curl out of the picker (no renderer) but keeps it.
 */
class ReaderPageTurnTest {
    private val tempDir = Files.createTempDirectory("kudos-page-turn").toFile()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val now = Instant.parse("2026-12-20T10:00:00Z")

    private fun storeFile(name: String) = File(tempDir, "$name.preferences_pb")
    private fun dataStore(name: String) = PreferenceDataStoreFactory.create(scope = scope, produceFile = { storeFile(name) })
    private fun device(store: androidx.datastore.core.DataStore<androidx.datastore.preferences.core.Preferences>) =
        SettingsRepository(store, clock = { now })

    private suspend fun publish(from: SettingsRepository): String =
        BackupJson.encodeToString(BackupSettingsPayload.serializer(), from.captureBackupSettings().toBackupSettingsPayload())

    /** An explicit restore of [json] (iOS `apply(to:)`), through the manifest's own decoding. */
    private suspend fun restore(into: SettingsRepository, json: String) {
        val raw = BackupJson.decodeFromString(BackupSettingsPayload.serializer(), json)
        val normalized = BackupValidator.normalizeSettings(raw, emptySet()).toCoreBackupSettings()
        into.applyBackupSettings(SyncedSettingsPayload.incoming(raw, normalized, now), fromSync = false, archiveDate = now)
    }

    @After fun tearDown() { scope.cancel(); tempDir.deleteRecursively() }

    // iOS defaultIsSlideAndTheKeyIsReaderPageTurn
    @Test fun defaultIsSlideAndTheKeyIsReaderPageTurn() = runBlocking {
        assertEquals(ReaderPageTurnStyle.Slide, ReaderPageTurnStyle.Default)
        assertEquals("readerPageTurn", ReaderPageTurnStyle.STORAGE_KEY)
        assertEquals("None", ReaderPageTurnStyle.None.title)
        assertEquals("Slide", ReaderPageTurnStyle.Slide.title)
        assertEquals("Fast Fade", ReaderPageTurnStyle.Fade.title)
        val settings = device(dataStore("fresh")).snapshot()
        assertNull(settings.reader.readerPageTurn)
        assertEquals(ReaderPageTurnStyle.Slide, settings.reader.pageTurnStyle)
    }

    // iOS storedStyleFollowsTheDefaultsKey
    @Test fun storedStyleFollowsTheDefaultsKey() = runBlocking {
        val store = dataStore("stored")
        val repository = device(store)
        repository.updateReaderPageTurn(ReaderPageTurnStyle.None)
        assertEquals(ReaderPageTurnStyle.None, repository.snapshot().reader.pageTurnStyle)
        repository.updateReaderPageTurn(ReaderPageTurnStyle.Slide)
        assertEquals(ReaderPageTurnStyle.Slide, repository.snapshot().reader.pageTurnStyle)
        store.edit { it[stringPreferencesKey("readerPageTurn")] = "curl" }
        assertEquals(ReaderPageTurnStyle.Curl, repository.snapshot().reader.pageTurnStyle)
        store.edit { it[stringPreferencesKey("readerPageTurn")] = "nope" }
        assertEquals(ReaderPageTurnStyle.Slide, repository.snapshot().reader.pageTurnStyle)
        assertEquals("nope", repository.snapshot().reader.readerPageTurn)
        store.edit { it.remove(stringPreferencesKey("readerPageTurn")) }
        assertEquals(ReaderPageTurnStyle.Slide, repository.snapshot().reader.pageTurnStyle)
        assertEquals(ReaderPageTurnStyle.Slide, ReaderSettings(readerPageTurn = "").pageTurnStyle)
    }

    // iOS pickerOffersNoneSlideFastFadeAndCurl: every case exists; Android's picker leaves
    // Curl out because nothing here draws it (READ-10 decision).
    @Test fun pickerOffersNoneSlideAndFastFadeAndKeepsCurl() {
        assertEquals(
            listOf(ReaderPageTurnStyle.None, ReaderPageTurnStyle.Slide, ReaderPageTurnStyle.Fade, ReaderPageTurnStyle.Curl),
            ReaderPageTurnStyle.entries
        )
        assertEquals(listOf(ReaderPageTurnStyle.None, ReaderPageTurnStyle.Slide, ReaderPageTurnStyle.Fade), ReaderPageTurnStyle.pickerCases)
        assertEquals("Curl", ReaderPageTurnStyle.Curl.title)
    }

    // iOS animatedTransitionIsSlideFadeOrCurlInPagedModeAndSlideSurvivesReduceMotion
    @Test fun animatedTransitionIsSlideFadeOrCurlInPagedModeAndSlideSurvivesReduceMotion() {
        for (style in ReaderPageTurnStyle.entries) {
            for (scroll in listOf(false, true)) {
                for (reduceMotion in listOf(false, true)) {
                    val animated = ReaderPageTurnPolicy.animatedTransition(style, scroll, reduceMotion)
                    val plays = style == ReaderPageTurnStyle.Slide ||
                        ((style == ReaderPageTurnStyle.Fade || style == ReaderPageTurnStyle.Curl) && !reduceMotion)
                    assertEquals("style $style scroll $scroll reduceMotion $reduceMotion", plays && !scroll, animated)
                }
            }
        }
    }

    // What Android draws for each: Slide under Remove animations fades (iOS fork), Curl slides.
    @Test fun androidDrawsSlideFadeOrNothing() {
        fun transition(style: ReaderPageTurnStyle, scroll: Boolean = false, reduce: Boolean = false) =
            ReaderPageTurnPolicy.transition(style, scroll, reduce)
        assertEquals(ReaderPageTransition.Slide, transition(ReaderPageTurnStyle.Slide))
        assertEquals(ReaderPageTransition.Fade, transition(ReaderPageTurnStyle.Slide, reduce = true))
        assertEquals(ReaderPageTransition.Fade, transition(ReaderPageTurnStyle.Fade))
        assertEquals(ReaderPageTransition.None, transition(ReaderPageTurnStyle.Fade, reduce = true))
        assertEquals(ReaderPageTransition.Slide, transition(ReaderPageTurnStyle.Curl))
        assertEquals(ReaderPageTransition.None, transition(ReaderPageTurnStyle.Curl, reduce = true))
        assertEquals(ReaderPageTransition.None, transition(ReaderPageTurnStyle.None))
        for (style in ReaderPageTurnStyle.entries) {
            assertEquals(ReaderPageTransition.None, transition(style, scroll = true))
        }
    }

    // The reader's preferences follow the stored style.
    @Test fun theReaderFollowsTheStoredStyle() {
        val mapper = ReaderSettingsMapper()
        assertEquals(ReaderPageTurnStyle.Slide, mapper.map(ReaderSettings(), AppSettings()).pageTurn)
        assertEquals(
            ReaderPageTurnStyle.Fade,
            mapper.map(ReaderSettings(readerMode = ReaderMode.Paged, readerPageTurn = "fade"), AppSettings()).pageTurn
        )
    }

    // iOS backupOmitsAnUnsetPageTurnAndLeavesTheLocalChoice
    @Test fun backupOmitsAnUnsetPageTurnAndLeavesTheLocalChoice() = runBlocking {
        val source = device(dataStore("source"))
        val captured = publish(source)
        assertNull(BackupJson.parseToJsonElement(captured).jsonObject["readerPageTurn"])

        val local = device(dataStore("local"))
        local.updateReaderPageTurn(ReaderPageTurnStyle.None)
        restore(local, captured)
        assertEquals("none", local.snapshot().reader.readerPageTurn)

        val older = """{"readerMode":"paged"}"""
        assertNull(BackupJson.decodeFromString(BackupSettingsPayload.serializer(), older).toCoreBackupSettings().readerPageTurn)
        restore(local, older)
        assertEquals("none", local.snapshot().reader.readerPageTurn)
    }

    // iOS backupRoundTripsAChosenPageTurnAndSkipsAnUnknownValue
    @Test fun backupRoundTripsAChosenPageTurnAndSkipsAnUnknownValue() = runBlocking {
        val sourceStore = dataStore("source")
        val source = device(sourceStore)
        source.updateReaderPageTurn(ReaderPageTurnStyle.None)
        val captured = publish(source)
        assertEquals(JsonPrimitive("none"), BackupJson.parseToJsonElement(captured).jsonObject["readerPageTurn"])
        val roundTripped = BackupJson.decodeFromString(BackupSettingsPayload.serializer(), captured)
        assertEquals("none", roundTripped.toCoreBackupSettings().readerPageTurn)

        val destination = device(dataStore("destination"))
        destination.updateReaderPageTurn(ReaderPageTurnStyle.Slide)
        restore(destination, captured)
        assertEquals("none", destination.snapshot().reader.readerPageTurn)

        // Curl is an iOS picker case and must survive a backup here.
        sourceStore.edit { it[stringPreferencesKey("readerPageTurn")] = "curl" }
        restore(destination, publish(source))
        assertEquals("curl", destination.snapshot().reader.readerPageTurn)

        // An unknown string travels on in the archive but is never written.
        sourceStore.edit { it[stringPreferencesKey("readerPageTurn")] = "zigzag" }
        val unknown = publish(source)
        assertEquals(JsonPrimitive("zigzag"), BackupJson.parseToJsonElement(unknown).jsonObject["readerPageTurn"])
        destination.updateReaderPageTurn(ReaderPageTurnStyle.Slide)
        restore(destination, unknown)
        assertEquals("slide", destination.snapshot().reader.readerPageTurn)

        // A value that is not a string reads as absent, and is not a reset.
        val malformed = """{"readerPageTurn":3}"""
        assertNull(BackupJson.decodeFromString(BackupSettingsPayload.serializer(), malformed).toCoreBackupSettings().readerPageTurn)
        restore(destination, malformed)
        assertEquals("slide", destination.snapshot().reader.readerPageTurn)
    }
}
