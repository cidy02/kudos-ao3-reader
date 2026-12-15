package io.github.cidy02.kudos.backup

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * DATA-5: a sync-up passes the folder's settings stamps and extras on byte for byte for the
 * settings this build does not hold, and its own capture decides the ones it does.
 * iOS has no such step (it captures every key itself); this keeps an Android sync-up from
 * dropping or mis-dating what iOS wrote (docs/SYNC_OPERATION_MATRIX.md, "Folder sync").
 */
class SyncedSettingsOverlayTest {
    private fun obj(text: String) = Json.parseToJsonElement(text).jsonObject
    private val knownSettings = setOf("readerMode", "readerFontPt", "keepScreenAwake", "modifiedAt", "extras")
    private val knownPronunciations = setOf("global", "fandoms", "works", "stamps")

    @Test fun unownedExtrasAndStampsPassOnUnchangedAndOwnedOnesFollowThisDevice() {
        val folder = obj("""{
            "readerMode": "paged", "readerFontPt": 18, "checksSavedSeriesWeekly": true,
            "modifiedAt": {"readerMode": "2026-06-26T10:00:00.000Z", "keepScreenAwake": "2026-06-26T10:00:00.000Z",
                           "readerPageTurn": "2026-06-26T09:00:00.000Z", "[\"ao3CommentDrafts\",\"42\"]": "2026-06-26T09:30:00.000Z",
                           "readerFontPt": "2026-06-20T10:00:00.000Z"},
            "extras": {"keepScreenAwake": true, "ao3CommentDrafts": {"map": {"42": "Draft"}}, "readerHighlightColor": "yellow"}
        }""")
        // This device changed keepScreenAwake (stamped), took readerMode from the folder (adopted
        // stamp), and holds readerFontPt 18.0 without a stamp of its own.
        val outgoing = obj("""{
            "readerMode": "paged", "readerFontPt": 18.0,
            "modifiedAt": {"keepScreenAwake": "2026-06-27T08:00:00.000Z", "readerMode": "2026-06-26T10:00:00.000Z"},
            "extras": {"keepScreenAwake": false}
        }""")
        val merged = SyncedSettingsOverlay.settings(outgoing, folder, knownSettings)
        assertEquals(obj("""{
            "readerMode": "2026-06-26T10:00:00.000Z", "keepScreenAwake": "2026-06-27T08:00:00.000Z",
            "readerPageTurn": "2026-06-26T09:00:00.000Z", "[\"ao3CommentDrafts\",\"42\"]": "2026-06-26T09:30:00.000Z",
            "readerFontPt": "2026-06-20T10:00:00.000Z"
        }"""), merged["modifiedAt"])
        assertEquals(obj("""{"ao3CommentDrafts": {"map": {"42": "Draft"}}, "readerHighlightColor": "yellow", "keepScreenAwake": false}"""),
            merged["extras"])
        assertEquals(true, (merged["checksSavedSeriesWeekly"] as JsonPrimitive).content.toBoolean())
    }

    @Test fun aFolderStampNeverTravelsOnWithAValueItDoesNotDate() {
        val folder = obj("""{"readerFontPt": 18, "modifiedAt": {"readerFontPt": "2026-06-20T10:00:00.000Z", "keepScreenAwake": "2026-06-20T10:00:00.000Z"},
            "extras": {"keepScreenAwake": true}}""")
        val outgoing = obj("""{"readerFontPt": 22.0, "extras": {"keepScreenAwake": false}}""")
        val merged = SyncedSettingsOverlay.settings(outgoing, folder, knownSettings)
        assertNull(merged["modifiedAt"])
        assertEquals(obj("""{"keepScreenAwake": false}"""), merged["extras"])
    }

    @Test fun anOwnedExtraResetHereIsNotBroughtBackButOneThisDeviceCouldNotReadPassesOn() {
        val folder = obj("""{"extras": {"keepScreenAwake": "not-a-bool", "readerCustomPaperHex": "#F4ECD8", "readerHighlightColor": "yellow"},
            "modifiedAt": {"readerCustomPaperHex": "2026-06-20T10:00:00.000Z"}}""")
        // readerCustomPaperHex was reset here (stamped, no value); keepScreenAwake never read.
        val outgoing = obj("""{"readerMode": "scroll", "modifiedAt": {"readerCustomPaperHex": "2026-06-27T10:00:00.000Z"}}""")
        val merged = SyncedSettingsOverlay.settings(outgoing, folder, knownSettings)
        assertEquals(obj("""{"keepScreenAwake": "not-a-bool", "readerHighlightColor": "yellow"}"""), merged["extras"])
        assertEquals(obj("""{"readerCustomPaperHex": "2026-06-27T10:00:00.000Z"}"""), merged["modifiedAt"])
    }

    @Test fun unreadableMapsPassOnWholeWhenThisDeviceWritesNone() {
        val folder = obj("""{"modifiedAt": "not-a-timestamp-map", "extras": [1, null]}""")
        val merged = SyncedSettingsOverlay.settings(obj("""{"readerMode": "scroll"}"""), folder, knownSettings)
        assertEquals(folder["modifiedAt"], merged["modifiedAt"])
        assertEquals(folder["extras"], merged["extras"])
    }

    @Test fun correctionStampsFollowTheCorrectionTheyDate() {
        val folder = obj("""{
            "global": {"Sam": "sæm", "Liv": "old"},
            "stamps": {"[\"g\",\"Sam\"]": "2026-06-26T10:00:00.000Z", "[\"g\",\"Liv\"]": "2026-06-26T10:00:00.000Z",
                       "[\"g\",\"Gone\"]": "2026-06-26T10:00:00.000Z", "[global]Sam": "2026-06-26T10:00:00.000Z"},
            "notes": "kept"
        }""")
        // Sam unchanged here; Liv changed here without a stamp (an older build); Gone still removed.
        val outgoing = obj("""{"global": {"Sam": "sæm", "Liv": "new"}, "fandoms": {}, "works": {}}""")
        val merged = SyncedSettingsOverlay.pronunciations(outgoing, folder, knownPronunciations)
        val stamps = merged["stamps"]!!.jsonObject
        assertEquals(setOf("[\"g\",\"Sam\"]", "[\"g\",\"Gone\"]", "[global]Sam"), stamps.keys)
        assertFalse("[\"g\",\"Liv\"]" in stamps)
        assertEquals(folder["notes"], merged["notes"])
        // This device's own stamps win over the folder's.
        val own = obj("""{"global": {"Liv": "new"}, "stamps": {"[\"g\",\"Liv\"]": "2026-06-27T10:00:00.000Z"}}""")
        assertEquals(obj("""{"[\"g\",\"Gone\"]": "2026-06-26T10:00:00.000Z", "[global]Sam": "2026-06-26T10:00:00.000Z",
            "[\"g\",\"Liv\"]": "2026-06-27T10:00:00.000Z"}"""),
            SyncedSettingsOverlay.pronunciations(own, folder, knownPronunciations)["stamps"])
    }
}
