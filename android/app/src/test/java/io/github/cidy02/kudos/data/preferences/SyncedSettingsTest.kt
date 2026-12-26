package io.github.cidy02.kudos.data.preferences

import java.time.Instant
import java.util.Base64
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * DATA-5: the synced-settings clock and the settings apply, mirroring iOS
 * `KudosTests/SyncedSettingsTests.swift` (T-541). Each test names the iOS test it follows.
 * A sync may replace a setting only with a newer one; an explicit restore takes the file's.
 */
class SyncedSettingsTest {
    /** UserDefaults stand-in: the clock and the apply see only this key-value view. */
    private class MapStore : SyncedSettingsStore {
        val values = linkedMapOf<String, Any>()
        var writes = 0
        override fun get(key: String): Any? = values[key]
        override fun put(key: String, value: Any) { values[key] = value; writes++ }
        override fun remove(key: String) { values.remove(key); writes++ }
    }

    private val t0: Instant = Instant.parse("2026-11-01T10:00:00Z")
    private val now: Instant = t0.plusSeconds(3_600)

    private fun capture(store: MapStore, at: Instant = now) = SyncedSettings.capture(store, at)

    /** The folder's copy as another device wrote it: the values here at [fontPt], no stamps. */
    private fun folderCopy(
        store: MapStore,
        fontPt: Double = 18.0,
        named: Map<String, Any> = emptyMap(),
        absent: Set<String> = emptySet(),
        hideMature: Boolean = (store["hideMatureContent"] as? Boolean) ?: true,
        matureMode: String = (store["matureContentMode"] as? String) ?: "obscure",
        modifiedAt: Map<String, Instant> = emptyMap(),
        extras: Map<String, SyncedSettings.Value> = emptyMap(),
        extrasIncomplete: Boolean = false
    ): SyncedSettings.Incoming {
        capture(store) // also records the baseline, as a sync-up does
        return SyncedSettings.Incoming(
            named = mapOf<String, Any>("readerFontPt" to fontPt) + named,
            absentOptional = absent,
            confirmBeforeDelete = (store["confirmBeforeDelete"] as? Boolean) ?: true,
            hideMatureContent = hideMature,
            requireBiometricToReveal = (store["requireBiometricToReveal"] as? Boolean) ?: false,
            matureContentMode = matureMode,
            modifiedAt = modifiedAt,
            extras = extras,
            extrasIncomplete = extrasIncomplete
        )
    }

    private fun SyncedSettings.Incoming.applyTo(
        store: MapStore,
        fromSync: Boolean = false,
        archiveDate: Instant? = null,
        at: Instant = now
    ) = SyncedSettings.apply(store, this, fromSync, archiveDate, at)

    // iOS aSettingChangedHereSurvivesAnOlderCopyFromTheFolder
    @Test fun aSettingChangedHereSurvivesAnOlderCopyFromTheFolder() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        val stale = folderCopy(store, fontPt = 18.0)
        store.put("readerFontPt", 22.0) // the reader changes it afterwards
        stale.applyTo(store, fromSync = true)
        assertEquals(22.0, store["readerFontPt"])
    }

    // iOS aPrivacyGateTurnedOffHereStaysOffAfterAnOlderCopyFromTheFolder
    @Test fun aPrivacyGateTurnedOffHereStaysOffAfterAnOlderCopyFromTheFolder() {
        val store = MapStore()
        store.put("hideMatureContent", true)
        val stale = folderCopy(store, hideMature = true)
        store.put("hideMatureContent", false)
        stale.applyTo(store, fromSync = true)
        assertEquals(false, store["hideMatureContent"])
    }

    // iOS aPrivacyGateNobodyChangedHereIsStillTightenedByTheFolder
    @Test fun aPrivacyGateNobodyChangedHereIsStillTightenedByTheFolder() {
        val store = MapStore()
        store.put("hideMatureContent", false)
        folderCopy(store, hideMature = true).applyTo(store, fromSync = true)
        assertEquals(true, store["hideMatureContent"])
    }

    // iOS aPrivacyGateIsNeverLoosenedByACopy and aSyncStillCannotLoosenAPrivacyGate
    @Test fun aPrivacyGateIsNeverLoosenedByACopy() {
        val store = MapStore()
        store.put("hideMatureContent", true)
        val other = folderCopy(store, hideMature = false, modifiedAt = mapOf("hideMatureContent" to now.minusSeconds(1)))
        other.applyTo(store, fromSync = true)
        other.applyTo(store)
        assertEquals(true, store["hideMatureContent"])
        // A gate never set here takes the stricter of its default and the copy's value.
        val fresh = MapStore()
        folderCopy(fresh, hideMature = false).applyTo(fresh, fromSync = true)
        assertEquals(true, fresh["hideMatureContent"])
    }

    // iOS anExplicitRestoreStillTightensAGateChangedHere
    @Test fun anExplicitRestoreStillTightensAGateChangedHere() {
        val store = MapStore()
        store.put("hideMatureContent", true)
        val backup = folderCopy(store, hideMature = true)
        store.put("hideMatureContent", false)
        backup.applyTo(store)
        assertEquals(true, store["hideMatureContent"])
    }

    // iOS blurChosenHereIsNotTurnedBackIntoHideByAnOlderCopy
    @Test fun blurChosenHereIsNotTurnedBackIntoHideByAnOlderCopy() {
        val store = MapStore()
        store.put("matureContentMode", "hide")
        val stale = folderCopy(store, matureMode = "hide")
        store.put("matureContentMode", "obscure")
        stale.applyTo(store, fromSync = true)
        assertEquals("obscure", store["matureContentMode"])
        // An unknown mode is never coerced.
        folderCopy(store, matureMode = "future").applyTo(store, fromSync = true, archiveDate = now)
        assertEquals("obscure", store["matureContentMode"])
    }

    // iOS privacyGatesAreWatchedSoAChangeIsStampedAndUploaded
    @Test fun privacyGatesAreWatchedSoAChangeIsStampedAndUploaded() {
        SyncedSettings.privacyGateKeys.forEach { assertTrue(it, it in SyncedSettings.observedKeys) }
        // and never travel as extras
        SyncedSettings.privacyGateKeys.forEach { assertFalse(it, it in SyncedSettings.extraKeys) }
    }

    // iOS aSettingNobodyChangedHereTakesTheFoldersValue
    @Test fun aSettingNobodyChangedHereTakesTheFoldersValue() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        folderCopy(store, fontPt = 20.0).applyTo(store, fromSync = true)
        assertEquals(20.0, store["readerFontPt"])
    }

    // iOS theNewerStampWinsAndTheOlderLoses
    @Test fun theNewerStampWinsAndTheOlderLoses() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        SyncedSettingsClock.noteLocalChanges(listOf("readerFontPt"), store, t0.minusSeconds(600))
        store.put("readerFontPt", 22.0)
        SyncedSettingsClock.noteLocalChanges(listOf("readerFontPt"), store, t0)

        folderCopy(store, fontPt = 16.0, modifiedAt = mapOf("readerFontPt" to t0.minusSeconds(60)))
            .applyTo(store, fromSync = true)
        assertEquals(22.0, store["readerFontPt"])

        folderCopy(store, fontPt = 24.0, modifiedAt = mapOf("readerFontPt" to t0.plusSeconds(60)))
            .applyTo(store, fromSync = true)
        assertEquals(24.0, store["readerFontPt"])
        // The value that arrived keeps the stamp it came with; it is not a change made here.
        assertEquals(t0.plusSeconds(60), capture(store).modifiedAt["readerFontPt"])
    }

    // iOS aRestoreTheReaderAskedForStillTakesTheFilesSettings
    @Test fun aRestoreTheReaderAskedForStillTakesTheFilesSettings() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        val file = folderCopy(store, fontPt = 18.0)
        store.put("readerFontPt", 22.0)
        file.applyTo(store)
        assertEquals(18.0, store["readerFontPt"])
    }

    // iOS extrasCarryOnlyStoredChoicesAndOnlyKnownKeys
    @Test fun extrasCarryOnlyStoredChoicesAndOnlyKnownKeys() {
        val store = MapStore()
        store.put("keepScreenAwake", true)
        val captured = capture(store)
        assertEquals(JsonPrimitive(true), captured.extras["keepScreenAwake"])
        assertNull(captured.extras["showsZeroStats"]) // never chosen here: not exported

        val target = MapStore()
        folderCopy(target, extras = mapOf(
            "keepScreenAwake" to SyncedSettings.Value.Bool(true),
            "readerSpeechRate" to SyncedSettings.Value.Text("fast"), // wrong kind
            "not.a.kudos.setting" to SyncedSettings.Value.Text("xx") // not on the allowlist
        )).applyTo(target, fromSync = true)
        assertEquals(true, target["keepScreenAwake"])
        assertNull(target["readerSpeechRate"])
        assertNull(target["not.a.kudos.setting"])
    }

    // iOS anOlderConflictCopyCannotReplaceWhatANewerManifestJustSet
    @Test fun anOlderConflictCopyCannotReplaceWhatANewerManifestJustSet() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        val live = folderCopy(store, fontPt = 20.0)
        val conflict = folderCopy(store, fontPt = 14.0)
        live.applyTo(store, fromSync = true, archiveDate = t0)
        conflict.applyTo(store, fromSync = true, archiveDate = t0.minusSeconds(600))
        assertEquals(20.0, store["readerFontPt"])
    }

    // iOS aChoiceResetOnAnotherDeviceIsRemovedHere
    @Test fun aChoiceResetOnAnotherDeviceIsRemovedHere() {
        val store = MapStore()
        store.put("readerCustomPaperHex", "#F4ECD8")
        folderCopy(store, modifiedAt = mapOf("readerCustomPaperHex" to now.minusSeconds(5)))
            .applyTo(store, fromSync = true, archiveDate = now.minusSeconds(5))
        assertNull(store["readerCustomPaperHex"])

        // A copy that does not know the key carries no stamp for it: that is not a reset.
        store.put("readerCustomPaperHex", "#F4ECD8")
        folderCopy(store).applyTo(store, fromSync = true, archiveDate = now)
        assertEquals("#F4ECD8", store["readerCustomPaperHex"])
    }

    // iOS anExplicitRestoreAlsoAppliesAReset
    @Test fun anExplicitRestoreAlsoAppliesAReset() {
        val store = MapStore()
        store.put("readerCustomPaperHex", "#F4ECD8")
        folderCopy(store, modifiedAt = mapOf("readerCustomPaperHex" to now.minusSeconds(5))).applyTo(store)
        assertNull(store["readerCustomPaperHex"])
    }

    // iOS aResetOfANamedOptionalSettingTravels
    @Test fun aResetOfANamedOptionalSettingTravels() {
        for (fromSync in listOf(true, false)) {
            val store = MapStore()
            store.put("accentColorHex", "#2468AC")
            store.put("workSymbolPlacement", "beside")
            folderCopy(
                store,
                absent = setOf("accentColorHex", "workSymbolPlacement"),
                modifiedAt = mapOf("accentColorHex" to now.minusSeconds(5))
            ).applyTo(store, fromSync, archiveDate = now.minusSeconds(5))
            assertNull("fromSync: $fromSync", store["accentColorHex"])
            // No stamp for the symbol placement: an unaware writer, not a reset.
            assertEquals("beside", store["workSymbolPlacement"])
        }
    }

    // iOS aDeviceThatNeverHadTheValueStillPassesTheResetOn
    @Test fun aDeviceThatNeverHadTheValueStillPassesTheResetOn() {
        val removedAt = now.minusSeconds(5)
        val untouched = MapStore()
        folderCopy(
            untouched,
            absent = setOf("accentColorHex"),
            modifiedAt = mapOf("readerCustomPaperHex" to removedAt, "accentColorHex" to removedAt)
        ).applyTo(untouched, fromSync = true, archiveDate = removedAt)
        assertNull(untouched["readerCustomPaperHex"])
        val passedOn = capture(untouched).modifiedAt
        listOf("readerCustomPaperHex", "accentColorHex").forEach { assertEquals(it, removedAt, passedOn[it]) }

        // The offline device's older value then loses to the passed-on reset.
        val offline = MapStore()
        offline.put("readerCustomPaperHex", "#F4ECD8")
        SyncedSettingsClock.adopt("readerCustomPaperHex", SyncedSettingsClock.Stamp(removedAt.minusSeconds(100), false), offline)
        folderCopy(offline, modifiedAt = passedOn).applyTo(offline, fromSync = true, archiveDate = now)
        assertNull(offline["readerCustomPaperHex"])
    }

    // iOS aFirstChoiceForAnUntouchedSettingIsStampedAndAnnounced
    @Test fun aFirstChoiceForAnUntouchedSettingIsStampedAndAnnounced() {
        val store = MapStore()
        val keys = listOf("readerFontPt", "readerLineHeight")
        store.put("readerLineHeight", 1.4)
        // First look: nothing is stamped, an existing value included.
        SyncedSettingsClock.noteLocalChanges(keys, store, t0)
        assertTrue(SyncedSettingsClock.stamps(store).isEmpty())
        // The reader then sets a setting that was absent: an edit, stamped.
        val whenSet = t0.plusSeconds(60)
        store.put("readerFontPt", 20.0)
        SyncedSettingsClock.noteLocalChanges(keys, store, whenSet)
        assertEquals(whenSet, SyncedSettingsClock.stamps(store)["readerFontPt"])
        assertNull(SyncedSettingsClock.stamps(store)["readerLineHeight"])
        // An older stamped copy from elsewhere then loses to that first choice.
        val older = SyncedSettingsClock.Stamp(whenSet.minusSeconds(60), inferred = false)
        assertFalse(SyncedSettingsClock.incomingWins(SyncedSettingsClock.localStamps(store)["readerFontPt"], older, true))
    }

    // iOS checkingForChangesWritesNothingWhenNothingChanged
    @Test fun checkingForChangesWritesNothingWhenNothingChanged() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        SyncedSettingsClock.noteLocalChanges(SyncedSettings.observedKeys, store, t0)
        val writes = store.writes
        SyncedSettingsClock.noteLocalChanges(SyncedSettings.observedKeys, store, t0.plusSeconds(1))
        assertEquals(writes, store.writes)
        store.put("readerFontPt", 22.0)
        SyncedSettingsClock.noteLocalChanges(SyncedSettings.observedKeys, store, t0.plusSeconds(2))
        assertEquals(t0.plusSeconds(2), SyncedSettingsClock.stamps(store)["readerFontPt"])
    }

    // iOS anExportDateNeverBeatsARealEditMadeHere
    @Test fun anExportDateNeverBeatsARealEditMadeHere() {
        val store = MapStore()
        store.put("readerFontPt", 18.0)
        val stale = folderCopy(store, fontPt = 18.0) // Android or an older build: no stamps
        store.put("readerFontPt", 22.0)
        capture(store) // the edit is stamped
        // Exported after the edit, but the value in it is the old one.
        stale.applyTo(store, fromSync = true, archiveDate = now.plusSeconds(60))
        assertEquals(22.0, store["readerFontPt"])
    }

    // iOS oneUnreadableExtraKeepsTheRestAndRemovesNothing
    @Test fun oneUnreadableExtraKeepsTheRestAndRemovesNothing() {
        val store = MapStore()
        store.put("keepScreenAwake", true)
        store.put("readerCustomPaperHex", "#F4ECD8")
        val (extras, failed) = SyncedSettings.decodeExtras(JsonObject(mapOf(
            "keepScreenAwake" to JsonPrimitive(false),
            "showsZeroStats" to JsonObject(mapOf("unexpected" to JsonPrimitive(1)))
        )))
        assertTrue(failed)
        folderCopy(
            store,
            modifiedAt = mapOf("readerCustomPaperHex" to now, "keepScreenAwake" to now),
            extras = extras,
            extrasIncomplete = failed
        ).applyTo(store, fromSync = true, archiveDate = now)
        assertEquals(false, store["keepScreenAwake"])
        assertEquals("#F4ECD8", store["readerCustomPaperHex"]) // not taken as a reset
    }

    // iOS theKeysWrittenByNameAreTheKeysTheirOwnersUse: the extras this build holds are iOS's own.
    @Test fun ownedExtrasAreIosExtraKeysWithIosKinds() {
        val ios = mapOf(
            "keepScreenAwake" to SyncedSettings.Kind.BOOL, "readerCardAtChapterEnds" to SyncedSettings.Kind.BOOL,
            "showsZeroStats" to SyncedSettings.Kind.BOOL,
            "downloadOnSubscribe" to SyncedSettings.Kind.BOOL, "keepsWorksYouRead" to SyncedSettings.Kind.BOOL,
            "browse.fandoms.groupsVariants" to SyncedSettings.Kind.BOOL,
            "readerSpeechRate" to SyncedSettings.Kind.NUMBER, "readerSpeechPitch" to SyncedSettings.Kind.NUMBER,
            "readerSpeechReadAuthorNotes" to SyncedSettings.Kind.BOOL, "readerSpeechEngine" to SyncedSettings.Kind.STRING,
            "readerCustomPaperHex" to SyncedSettings.Kind.STRING, "library.favorites.order" to SyncedSettings.Kind.STRING,
            "library.favorites.scope" to SyncedSettings.Kind.STRING,
            "library.favorites.authorQuickFilter" to SyncedSettings.Kind.STRING,
            "library.favorites.tagsUnreadOnly" to SyncedSettings.Kind.BOOL,
            "account.shortcuts" to SyncedSettings.Kind.STRING, "writing.recentTags.v1" to SyncedSettings.Kind.DATA
        )
        assertEquals(ios, SyncedSettings.extraKeys.mapValues { it.value.kind })
    }

    // iOS perListLayoutsAndStoredBytesTravel: a data value goes out as {"data": base64} and back.
    @Test fun storedBytesTravelAsIosDataAndComeBackUnchanged() {
        val tags = """{"byKind":{"fandom":["Good Omens"]}}"""
        val store = MapStore()
        store.put("writing.recentTags.v1", tags)
        store.put("readerSpeechRate", 1.05f)
        store.put("readerSpeechPitch", 1.0f)
        val extras = capture(store).extras
        val encoded = Base64.getEncoder().encodeToString(tags.toByteArray(Charsets.UTF_8))
        assertEquals(JsonObject(mapOf("data" to JsonPrimitive(encoded))), extras["writing.recentTags.v1"])
        assertEquals("1.05", extras["readerSpeechRate"].toString())
        assertEquals("1", extras["readerSpeechPitch"].toString()) // a whole Double, as iOS writes it

        val target = MapStore()
        val (decoded, failed) = SyncedSettings.decodeExtras(JsonObject(extras))
        assertFalse(failed)
        folderCopy(target, extras = decoded).applyTo(target, fromSync = true, archiveDate = now)
        assertEquals(tags, target["writing.recentTags.v1"])
        assertEquals(1.05f, target["readerSpeechRate"])
        assertEquals(1.0f, target["readerSpeechPitch"])
        // Bytes that are not text are not taken.
        val binary = MapStore()
        folderCopy(binary, extras = mapOf("writing.recentTags.v1" to SyncedSettings.Value.Data(byteArrayOf(-1, -2))))
            .applyTo(binary, fromSync = true, archiveDate = now)
        assertNull(binary["writing.recentTags.v1"])
    }

    // iOS KudosBackupSettingValue decoding: wrapped data, wrapped map, then Bool, Double, String.
    @Test fun extraValuesDecodeAsIosDecodesThem() {
        assertTrue(SyncedSettings.decodeValue(JsonPrimitive(true)) is SyncedSettings.Value.Bool)
        assertTrue(SyncedSettings.decodeValue(JsonPrimitive(1.5)) is SyncedSettings.Value.Number)
        assertTrue(SyncedSettings.decodeValue(JsonPrimitive("x")) is SyncedSettings.Value.Text)
        assertTrue(SyncedSettings.decodeValue(JsonObject(mapOf("data" to JsonPrimitive("e30=")))) is SyncedSettings.Value.Data)
        assertTrue(SyncedSettings.decodeValue(JsonObject(mapOf("map" to JsonObject(mapOf("42" to JsonPrimitive("d")))))) is SyncedSettings.Value.StringMap)
        assertNull(SyncedSettings.decodeValue(JsonObject(mapOf("map" to JsonObject(mapOf("42" to JsonPrimitive(1)))))))
        assertNull(SyncedSettings.decodeValue(kotlinx.serialization.json.JsonArray(listOf(JsonPrimitive(1)))))
    }

    // iOS KudosBackupContents.clampedArchiveDate: a stamp from the future is clamped to now + 24 h.
    @Test fun aStampFromTheFutureIsClamped() {
        val stamps = SyncedSettings.decodeStamps(JsonObject(mapOf(
            "readerFontPt" to JsonPrimitive("2099-01-01T00:00:00.000Z"),
            "readerMode" to JsonPrimitive("not-a-date"),
            "readerMargin" to JsonPrimitive("2026-11-01T10:00:00Z")
        )), now)
        assertEquals(now.plusSeconds(86_400), stamps["readerFontPt"])
        assertEquals(t0, stamps["readerMargin"])
        assertFalse("readerMode" in stamps)
    }

    // iOS SyncedSettingsClock.entryID / JSONEncoder: compact, `/` escaped, control characters escaped.
    @Test fun entryIdsAreWrittenExactlyAsIosWritesThem() {
        assertEquals("""["ao3CommentDrafts","me|w1-c0-p0"]""", SyncedSettingsClock.entryID("ao3CommentDrafts", "me|w1-c0-p0"))
        assertEquals("""["k","a\/b \"q\" \\ \n\t\u001f é"]""", SwiftJsonStringArray.encode(listOf("k", "a/b \"q\" \\ \n\t\u001F é")))
        assertEquals("k" to "a/b \"q\" \\ \n\t\u001F é", SyncedSettingsClock.entry(SwiftJsonStringArray.encode(listOf("k", "a/b \"q\" \\ \n\t\u001F é"))))
        assertNull(SyncedSettingsClock.entry("readerFontPt"))
    }
}
