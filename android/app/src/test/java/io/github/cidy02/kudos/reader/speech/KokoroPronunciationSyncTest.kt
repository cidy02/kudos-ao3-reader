package io.github.cidy02.kudos.reader.speech

import io.github.cidy02.kudos.backup.BackupJson
import java.nio.file.Files
import java.time.Instant
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * DATA-5: pronunciation corrections merged entry by entry by their `stamps` (T-541), mirroring
 * the correction tests of iOS `KudosTests/SyncedSettingsTests.swift` and
 * `KudosTests/KokoroPronunciationBackupTests.swift`.
 */
class KokoroPronunciationSyncTest {
    private val root = Files.createTempDirectory("kudos-pronunciation-sync").toFile()
    private val store = KokoroPronunciationStore(root)
    private val now: Instant = Instant.parse("2026-11-01T10:00:00Z")

    @After fun cleanUp() { root.deleteRecursively() }

    private fun id(word: String) = KokoroPronunciationStore.entryID(PronunciationLayer.Global, word)

    private fun stamps(vararg entries: Pair<String, Instant>) =
        JsonObject(entries.associate { (id, date) -> id to JsonPrimitive(date.toString()) })

    /** Through JSON, as a manifest travels. */
    private fun throughJson(value: PronunciationCorrections): PronunciationCorrections =
        BackupJson.decodeFromString(PronunciationCorrections.serializer(), BackupJson.encodeToString(PronunciationCorrections.serializer(), value))

    // iOS aCorrectionEditedHereSurvivesAnOlderCopyFromTheFolder
    @Test fun aCorrectionEditedHereSurvivesAnOlderCopyFromTheFolder() {
        store.setOverride("Wren", "old", now = now.minusSeconds(600))
        val stale = store.load().corrections().let { it.copy(global = it.global + ("Maren" to "added elsewhere")) }
        store.setOverride("Wren", "new", now = now) // edited here afterwards
        throughJson(stale.copy(stamps = stamps(id("Wren") to now.minusSeconds(60))))
            .let { store.apply(it, fromSync = true, archiveDate = now.minusSeconds(30), now = now) }
        assertEquals("new", store.load().global["Wren"])
        assertEquals("added elsewhere", store.load().global["Maren"]) // only the folder had it: still arrives
    }

    // iOS aNewerCorrectionFromTheFolderReplacesTheOneHere
    @Test fun aNewerCorrectionFromTheFolderReplacesTheOneHere() {
        store.setOverride("Wren", "mine", now = now)
        val newer = PronunciationCorrections(global = mapOf("Wren" to "theirs"))
        store.apply(throughJson(newer.copy(stamps = stamps(id("Wren") to now.minusSeconds(1)))), fromSync = true, now = now)
        assertEquals("mine", store.load().global["Wren"]) // older by a second: stays
        store.apply(throughJson(newer.copy(stamps = stamps(id("Wren") to now.plusSeconds(1)))), fromSync = true, now = now)
        assertEquals("theirs", store.load().global["Wren"])
        // The value that arrived keeps the stamp it came with, and goes out with it.
        assertEquals(now.plusSeconds(1).toEpochMilli(), store.load().stamps?.get(id("Wren")))
    }

    // iOS twoDevicesEditingDifferentWordsBothKeepTheirEdit
    @Test fun twoDevicesEditingDifferentWordsBothKeepTheirEdit() {
        val start = now.minusSeconds(600)
        store.save(KokoroPronunciationStore.Document(global = mapOf("Wren" to "old", "Maren" to "old")))
        store.setOverride("Wren", "fixed here", now = start.plusSeconds(60))
        val theirs = PronunciationCorrections(
            global = mapOf("Wren" to "old", "Maren" to "fixed there"),
            stamps = stamps(id("Maren") to start.plusSeconds(120))
        )
        store.apply(throughJson(theirs), fromSync = true, archiveDate = start, now = now)
        assertEquals("fixed here", store.load().global["Wren"])
        assertEquals("fixed there", store.load().global["Maren"])
    }

    // iOS aCorrectionRemovedElsewhereIsRemovedHereAndOneRemovedHereStaysRemoved
    @Test fun aCorrectionRemovedElsewhereIsRemovedHereAndOneRemovedHereStaysRemoved() {
        store.setOverride("Wren", "x", now = now.minusSeconds(600))
        store.apply(throughJson(PronunciationCorrections(stamps = stamps(id("Wren") to now.minusSeconds(60)))), fromSync = true, now = now)
        assertNull(store.load().global["Wren"])

        store.setOverride("Maren", "y", now = now)
        store.removeOverride("Maren", now = now) // removed here, just now
        val stale = PronunciationCorrections(global = mapOf("Maren" to "y"), stamps = stamps(id("Maren") to now.minusSeconds(300)))
        store.apply(throughJson(stale), fromSync = true, now = now)
        assertNull(store.load().global["Maren"])
    }

    // iOS aRestoreTheReaderAskedForStillTakesTheFilesCorrections and theArchiveWinsOnAConflict
    @Test fun aRestoreTheReaderAskedForStillTakesTheFilesCorrections() {
        store.setOverride("Wren", "mine", now = now)
        store.apply(throughJson(PronunciationCorrections(global = mapOf("Wren" to "from the backup"))))
        assertEquals("from the backup", store.load().global["Wren"])
    }

    // iOS aDeviceThatNeverHadTheValueStillPassesTheResetOn, for corrections: the removal's stamp is kept.
    @Test fun aRemovalOfAWordNeverHereIsStillPassedOn() {
        val fandomWord = KokoroPronunciationStore.entryID(PronunciationLayer.Fandom("LOTR"), "Sam")
        store.apply(PronunciationCorrections(stamps = stamps(fandomWord to now.minusSeconds(5))), fromSync = true, now = now)
        assertTrue(store.load().fandoms.isEmpty())
        val passedOn = store.load().corrections().stamps!!.jsonObject
        assertEquals(JsonPrimitive("2026-11-01T09:59:55.000Z"), passedOn[fandomWord])
    }

    // iOS KudosBackupPronunciations.stampsIncomplete: an unreadable stamp removes nothing.
    @Test fun anUnreadableStampRemovesNothing() {
        store.setOverride("Wren", "x", now = now.minusSeconds(600))
        store.apply(PronunciationCorrections(stamps = JsonObject(mapOf(
            id("Wren") to JsonPrimitive(now.toString()),
            id("Maren") to JsonPrimitive("not-a-date")
        ))), fromSync = true, now = now)
        assertEquals("x", store.load().global["Wren"])
    }

    // iOS anEmptyArchiveChangesNothing and aManifestWithoutPronunciationsLeavesLocalCorrectionsAlone
    @Test fun anEmptyArchiveChangesNothing() {
        store.setOverride("Liv", "keep", now = now)
        val before = store.file.readText()
        store.apply(throughJson(PronunciationCorrections()), fromSync = true, archiveDate = now, now = now)
        assertEquals(before, store.file.readText())
    }

    // iOS updateGlobal: a paste stamps each word, so it travels as this device's edit.
    @Test fun aPasteAndAnEditAreStampedAndExported() {
        store.updateGlobal(mapOf("Sam" to "sæm", "Liv" to "lˈɪv"), now = now)
        store.setOverride("Samwise", "sˈæmwaɪz", previousWord = "Sam", now = now.plusSeconds(1))
        val exported = store.load().corrections()
        assertEquals(mapOf("Liv" to "lˈɪv", "Samwise" to "sˈæmwaɪz"), exported.global)
        val sent = exported.stamps!!.jsonObject
        assertEquals(JsonPrimitive("2026-11-01T10:00:00.000Z"), sent[id("Liv")])
        assertEquals(JsonPrimitive("2026-11-01T10:00:01.000Z"), sent[id("Sam")]) // the rename's removal
        assertEquals(JsonPrimitive("2026-11-01T10:00:01.000Z"), sent[id("Samwise")])
        // Only real stamps leave this device; the file keeps its own shape.
        val encoded = BackupJson.encodeToString(PronunciationCorrections.serializer(), exported)
        assertTrue(encoded.contains("\"stamps\""))
        assertTrue(!BackupJson.encodeToString(PronunciationCorrections.serializer(), PronunciationCorrections()).contains("stamps"))
    }

    // iOS correctionNamesReadBackWhateverTheyHold
    @Test fun correctionNamesReadBackWhateverTheyHold() {
        val word = "odd\u001Fword"
        val id = KokoroPronunciationStore.entryID(PronunciationLayer.Fandom("A\u001FB"), word)
        assertEquals("""["f","A\u001fB","odd\u001fword"]""", id)
        assertEquals(PronunciationLayer.Fandom("A\u001FB") to word, KokoroPronunciationStore.entry(id))
        assertEquals("""["g","Sam"]""", KokoroPronunciationStore.entryID(PronunciationLayer.Global, "Sam"))
        assertEquals("""["w","42","Sam"]""", KokoroPronunciationStore.entryID(PronunciationLayer.Work("42"), "Sam"))
        // The first version's identifiers still read.
        assertEquals(PronunciationLayer.Global to "Wren", KokoroPronunciationStore.entry("g\u001FWren"))
        assertNull(KokoroPronunciationStore.entry("[global]Sam"))
    }
}
