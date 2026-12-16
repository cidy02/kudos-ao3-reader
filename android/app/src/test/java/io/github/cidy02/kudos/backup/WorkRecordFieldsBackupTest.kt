package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-2: the typed work fields iOS carries in `KudosBackupWork` (reading status, author identities,
 * cover pin, D3 chapter counts, D8/D9 provenance) through Android's backup and folder-sync merge.
 * Each test names the iOS test it mirrors.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WorkRecordFieldsBackupTest {

    // MARK: - Export shape

    /**
     * iOS `ReadingLogBackupTests.defaultInsightsFieldsAreAbsentFromManifest`,
     * `InsightsP3BackupTests.provenanceRoundTripsAndAnUntouchedWorkExportsNoKeys` (untouched half),
     * `InsightsD3D4PersistenceTests.d3BackupFieldsOmitWhenEmpty…` (untouched half).
     */
    @Test
    fun anUntouchedWorkWritesNoneOfTheKeys() {
        val json = encoded(work())
        ALL_KEYS.forEach { key -> assertFalse("an untouched work must not export $key", key in json) }
    }

    /** iOS `ReadingLogBackupTests.sessionsFavoritesAndWatermarksRoundTrip` (status half). */
    @Test
    fun aRecordedStatusWritesEveryKeyAndRoundTrips() {
        val stopped = work().copy(
            readingStatusRaw = "stopped",
            statusChangedAt = T1,
            stoppedAt = T1,
            stopReasonRaw = "tagDealbreaker",
            stopTag = "Major Character Death",
            stopNote = "Not for me",
            stackThreshold = 5,
            stackBaselineChapterCount = 4
        )
        val json = encoded(stopped)
        STATUS_KEYS.forEach { key -> assertTrue("a recorded status must export $key", key in json) }
        assertEquals(JsonPrimitive(true), json["statusWasRecorded"])
        assertEquals(JsonPrimitive("2026-06-01T00:00:00.000Z"), json["stoppedAt"])

        val restored = restoredFrom(json)
        assertEquals("stopped", restored.readingStatusRaw)
        assertEquals(T1, restored.statusChangedAt)
        assertEquals(T1, restored.stoppedAt)
        assertEquals("tagDealbreaker", restored.stopReasonRaw)
        assertEquals("Major Character Death", restored.stopTag)
        assertEquals("Not for me", restored.stopNote)
        assertEquals(5, restored.stackThreshold)
        assertEquals(4, restored.stackBaselineChapterCount)
        assertTrue(restored.statusWasRecorded)
    }

    /** iOS `SavedWork.hasRecordedStatus`: a recorded default status writes its cleared dates as null. */
    @Test
    fun aRecordedDefaultStatusWritesNullDates() {
        val json = encoded(work().copy(statusWasRecorded = true))
        STATUS_KEYS.forEach { key -> assertTrue(key, key in json) }
        assertEquals(JsonNull, json["statusChangedAt"])
        assertEquals(JsonNull, json["stoppedAt"])
        assertEquals(JsonPrimitive(""), json["readingStatusRaw"])
        assertEquals(JsonPrimitive(3), json["stackThreshold"])
    }

    // MARK: - Status merge

    /** iOS `ReadingLogBackupTests.recordedDefaultsReplaceOlderValuesOnExistingRows`. */
    @Test
    fun aNewerRecordedDefaultClearsAnOlderStatus() {
        val local = work().copy(
            readingStatusRaw = "stopped", statusChangedAt = T0, stoppedAt = T0, stopReasonRaw = "other",
            stackThreshold = 9, stackBaselineChapterCount = 8, lastModifiedAt = T0
        )
        val archive = work().copy(statusWasRecorded = true, lastModifiedAt = T1).toBackupWork()
        val merged = mergedWork(local, archive)
        assertEquals("", merged.readingStatusRaw)
        assertNull(merged.statusChangedAt)
        assertNull(merged.stoppedAt)
        assertEquals("", merged.stopReasonRaw)
        assertEquals(3, merged.stackThreshold)
        assertEquals(0, merged.stackBaselineChapterCount)
        assertTrue(merged.statusWasRecorded)
    }

    /**
     * iOS `KudosBackupWork.init(from:)` decodes a present `null` date as "cleared" (`Date??`), which
     * a winning record applies. Read from manifest text through both decoders Android uses (the
     * streamed file and the staged tree), not only built as objects.
     */
    @Test
    fun aPresentNullDateInManifestTextClearsTheLocalDate() {
        val local = stoppedWork().copy(lastModifiedAt = T0)
        val text = encoded(work().copy(statusWasRecorded = true, lastModifiedAt = T1)).toString()
        assertTrue(text.contains("\"stoppedAt\":null"))
        val streamed = BackupJson.decodeFromString(BackupWork.serializer(), text)
        val tree = BackupJson.decodeFromJsonElement(BackupWork.serializer(), Json.parseToJsonElement(text))
        for (archived in listOf(streamed, tree)) {
            assertEquals(JsonNull, archived.stoppedAt)
            assertEquals(JsonNull, archived.statusChangedAt)
            val merged = mergedWork(local, archived)
            assertNull(merged.stoppedAt)
            assertNull(merged.statusChangedAt)
            assertEquals("", merged.readingStatusRaw)
        }
        // An absent key is no opinion: the local dates stay.
        val absent = BackupJson.decodeFromString(BackupWork.serializer(), encoded(work().copy(lastModifiedAt = T1)).toString())
        assertNull(absent.stoppedAt)
        assertEquals(T0, mergedWork(local, absent).stoppedAt)
    }

    /**
     * iOS `ReadingLogBackupTests.sessionsFavoritesAndWatermarksRoundTrip` ("An Android/old-build
     * archive may have the same timestamp but no new keys"): no key, no opinion, however new.
     */
    @Test
    fun anArchiveWithoutStatusKeysKeepsTheStatusEvenWhenNewer() {
        val local = stoppedWork().copy(lastModifiedAt = T0)
        val archive = work().copy(title = "Newer", lastModifiedAt = T1).toBackupWork()
        for (mode in BackupImportMode.entries) {
            val merged = mergedWork(local, archive, mode)
            assertEquals("mode $mode", "stopped", merged.readingStatusRaw)
            assertEquals("mode $mode", T0, merged.stoppedAt)
            assertEquals("mode $mode", "Lost the thread", merged.stopNote)
        }
    }

    /** iOS `apply`: the status group follows the work's clock; an older archive's status loses. */
    @Test
    fun anOlderArchiveStatusLosesToTheLocalOne() {
        val local = work().copy(readingStatusRaw = "reading", statusChangedAt = T1, lastModifiedAt = T1)
        val archive = stoppedWork().copy(lastModifiedAt = T0).toBackupWork()
        val merged = mergedWork(local, archive)
        assertEquals("reading", merged.readingStatusRaw)
        assertNull(merged.stoppedAt)
        assertEquals("", merged.stopNote)
    }

    /** iOS `KudosBackupWork` decodes `Date??` with the archive date strategy: bad text fails the import. */
    @Test
    fun anUnreadableStatusDateFailsValidationAndAFutureOneIsClamped() {
        val bad = work().toBackupWork().copy(readingStatusRaw = "stopped", stoppedAt = JsonPrimitive("yesterday"))
        assertThrows(BackupError.InvalidDate::class.java) {
            BackupValidator.validateManifest(manifest(bad), NOW)
        }
        val numeric = work().toBackupWork().copy(statusChangedAt = JsonPrimitive(1234))
        assertThrows(BackupError.InvalidDate::class.java) {
            BackupValidator.validateManifest(manifest(numeric), NOW)
        }
        val future = stoppedWork().copy(lastModifiedAt = T1).toBackupWork()
            .copy(stoppedAt = JsonPrimitive("2099-01-01T00:00:00Z"))
        val merged = mergedWork(work(), future)
        assertEquals(NOW.plus(BackupMergeService.FUTURE_CLOCK_SKEW), merged.stoppedAt)
    }

    // MARK: - Author identities (X-2c)

    /** iOS `apply` (T-541 X-2c): fill in, or newer wins; an absent or empty value never clears. */
    @Test
    fun authorIdentitiesFillInOrFollowTheNewerRecordAndAreNeverCleared() {
        val mine = "[{\"username\":\"alice\"}]"
        val theirs = "[{\"username\":\"alice\",\"pseud\":\"Al\"}]"

        val emptyLocal = work().copy(lastModifiedAt = T1)
        val older = work().copy(authorIdentitiesJSON = theirs, lastModifiedAt = T0).toBackupWork()
        assertEquals("an empty local fills in from an older record", theirs, mergedWork(emptyLocal, older).authorIdentitiesJSON)

        val local = work().copy(authorIdentitiesJSON = mine, lastModifiedAt = T1)
        assertEquals("an older record does not replace", mine, mergedWork(local, older).authorIdentitiesJSON)

        val newer = work().copy(authorIdentitiesJSON = theirs, lastModifiedAt = NOW).toBackupWork()
        assertEquals("a newer record replaces", theirs, mergedWork(local, newer).authorIdentitiesJSON)

        val newerWithout = work().copy(lastModifiedAt = NOW).toBackupWork()
        assertNull(newerWithout.authorIdentitiesJSON)
        assertEquals(mine, mergedWork(local, newerWithout).authorIdentitiesJSON)
        assertEquals(mine, mergedWork(local, newerWithout.copy(authorIdentitiesJSON = "")).authorIdentitiesJSON)
        assertEquals(mine, mergedWork(local, newerWithout, BackupImportMode.REPLACE_LIBRARY).authorIdentitiesJSON)

        assertEquals(mine, encoded(local)["authorIdentitiesJSON"].let { (it as JsonPrimitive).content })
        assertFalse("authorIdentitiesJSON" in encoded(emptyLocal))
    }

    /** iOS `try? container.decodeIfPresent(String.self, forKey: .authorIdentitiesJSON)`. */
    @Test
    fun aNonStringAuthorIdentitiesValueDecodesAsAbsent() {
        val raw = JsonObject(
            BackupJson.encodeToJsonElement(BackupWork.serializer(), work().toBackupWork()).jsonObject +
                mapOf("authorIdentitiesJSON" to Json.parseToJsonElement("""{"unexpected":[1,null]}"""))
        )
        val decoded = BackupJson.decodeFromJsonElement(BackupWork.serializer(), raw)
        assertNull(decoded.authorIdentitiesJSON)
    }

    // MARK: - Cover pin

    /** iOS `KudosBackupTests.nilLocalPinAdoptsIncomingDespiteNewerWorkClock`. */
    @Test
    fun aMissingLocalPinAdoptsTheIncomingOneDespiteANewerWorkClock() {
        val local = work().copy(title = "Local", lastModifiedAt = NOW)
        val incoming = work().copy(title = "Older", coverRecipeJSON = pin(pinnedAt = 1_700_000_000.0), lastModifiedAt = T0)
        val merged = mergedWork(local, incoming.toBackupWork())
        assertEquals("Local", merged.title)
        assertEquals(incoming.coverRecipeJSON, merged.coverRecipeJSON)
    }

    /** iOS `shouldApplyIncomingCover`: the pin's own clock decides; the work's clock plays no part. */
    @Test
    fun theNewerPinWinsWhateverTheWorkClocks() {
        val earlier = pin(pinnedAt = 1_700_000_000.0, salt = 1)
        val later = pin(pinnedAt = 1_700_000_500.0, salt = 2)
        val local = work().copy(coverRecipeJSON = later, lastModifiedAt = T0)
        assertEquals(later, mergedWork(local, work().copy(coverRecipeJSON = earlier, lastModifiedAt = NOW).toBackupWork()).coverRecipeJSON)
        val stale = work().copy(coverRecipeJSON = earlier, lastModifiedAt = NOW)
        assertEquals(later, mergedWork(stale, work().copy(coverRecipeJSON = later, lastModifiedAt = T0).toBackupWork()).coverRecipeJSON)
    }

    /** iOS `KudosBackupTests.laterBackfillDoesNotOverwriteEarlierShuffleAndTwoBackfillsConverge`. */
    @Test
    fun twoAutomaticPinsConvergeOnTheRicherOne() {
        val plain = pin(pinnedAt = 0.0, fandom = "", tier = 0)
        val rich = pin(pinnedAt = 0.0, fandom = "Sherlock Holmes", tier = 3, closedRing = true)
        assertEquals(rich, mergedWork(work().copy(coverRecipeJSON = rich), work().copy(coverRecipeJSON = plain).toBackupWork()).coverRecipeJSON)
        assertEquals(rich, mergedWork(work().copy(coverRecipeJSON = plain), work().copy(coverRecipeJSON = rich).toBackupWork()).coverRecipeJSON)
        // A shuffle (a real `pinnedAt`) is never undone by a later automatic backfill.
        val shuffled = pin(pinnedAt = 1_700_000_000.0, salt = 1)
        assertEquals(shuffled, mergedWork(work().copy(coverRecipeJSON = shuffled), work().copy(coverRecipeJSON = rich).toBackupWork()).coverRecipeJSON)
        // Equal ranks fall back to the strings, so both devices settle on the same pin.
        val a = pin(pinnedAt = 0.0, salt = 1)
        val b = pin(pinnedAt = 0.0, salt = 2)
        val winner = maxOf(a, b)
        assertEquals(winner, mergedWork(work().copy(coverRecipeJSON = a), work().copy(coverRecipeJSON = b).toBackupWork()).coverRecipeJSON)
        assertEquals(winner, mergedWork(work().copy(coverRecipeJSON = b), work().copy(coverRecipeJSON = a).toBackupWork()).coverRecipeJSON)
    }

    /**
     * The equal-rank tie-break is Swift's `String` `>`, which orders by Unicode scalar. Kotlin's
     * `>` orders by UTF-16 unit and would keep the other pin when a title has a character above
     * U+FFFF (a surrogate pair) where the other has one in U+E000..U+FFFF.
     */
    @Test
    fun equalAutomaticPinsAreOrderedByUnicodeScalarAsOnIos() {
        val fullwidth = pin(pinnedAt = 0.0).replace("Example Work", "\uFF01")
        val emoji = pin(pinnedAt = 0.0).replace("Example Work", "\uD83D\uDE00")
        assertTrue("UTF-16 order is the other way round", emoji < fullwidth)
        assertTrue(WorkRecordFieldsMerge.compareByScalars(emoji, fullwidth) > 0)
        assertEquals(0, WorkRecordFieldsMerge.compareByScalars(emoji, emoji))
        assertTrue(WorkRecordFieldsMerge.compareByScalars("ab", "abc") < 0)
        assertTrue(WorkRecordFieldsMerge.shouldApplyIncomingCover(fullwidth, emoji, NOW))
        assertFalse(WorkRecordFieldsMerge.shouldApplyIncomingCover(emoji, fullwidth, NOW))
        assertEquals(emoji, mergedWork(work().copy(coverRecipeJSON = fullwidth), work().copy(coverRecipeJSON = emoji).toBackupWork()).coverRecipeJSON)
        assertEquals(emoji, mergedWork(work().copy(coverRecipeJSON = emoji), work().copy(coverRecipeJSON = fullwidth).toBackupWork()).coverRecipeJSON)
    }

    /** iOS `KudosBackupTests.replaceLibraryRestoresArchivedCoverOverNewerLocalShuffle`. */
    @Test
    fun replaceRestoresTheArchivedPinAndAnAbsentKeyKeepsTheLocalOne() {
        val snapshot = pin(pinnedAt = 1_700_000_000.0, salt = 0)
        val localPin = pin(pinnedAt = 1_700_000_900.0, salt = 2)
        val local = work().copy(coverRecipeJSON = localPin)
        val replace = BackupImportMode.REPLACE_LIBRARY
        assertEquals(snapshot, mergedWork(local, work().copy(coverRecipeJSON = snapshot).toBackupWork(), replace).coverRecipeJSON)
        assertEquals(localPin, mergedWork(local, work().toBackupWork(), replace).coverRecipeJSON)
    }

    /** iOS `KudosBackupTests.futureSkewedIncomingPinIsClampedDuringBackupRestore`. */
    @Test
    fun aFutureSkewedPinIsClampedWithEveryOtherByteKept() {
        val skewed = pin(pinnedAt = 32_503_680_000.0, salt = 1)
        val restored = mergedWork(work(), work().copy(coverRecipeJSON = skewed).toBackupWork()).coverRecipeJSON!!
        val ceiling = NOW.plus(BackupMergeService.FUTURE_CLOCK_SKEW)
        assertEquals(ceiling, WorkRecordFieldsMerge.pinnedAt(restored, NOW))
        assertEquals(skewed.replace("\"pinnedAt\":32503680000", "\"pinnedAt\":${jsonSeconds(ceiling)}"), restored)
        assertEquals(1, Json.parseToJsonElement(restored).jsonObject["salt"].let { (it as JsonPrimitive).content.toInt() })
    }

    /** iOS `KudosBackupTests.futureUndecodablePinPassesThroughRestoreAndActions`. */
    @Test
    fun aPinFromANewerRendererPassesThroughUntouched() {
        val raw = pin(pinnedAt = NOW.epochSecond + 60.0, salt = 1)
            .replace("\"rendererVersion\":1", "\"rendererVersion\":2")
            .replace("\"ground\":0", "\"ground\":99")
            .replace("}", ",\"futureField\":\"keep me\"}")
        assertNull(WorkRecordFieldsMerge.supportedPin(raw))
        val local = work().copy(coverRecipeJSON = pin(pinnedAt = 1_700_000_000.0), lastModifiedAt = NOW)
        val merged = mergedWork(local, work().copy(coverRecipeJSON = raw, lastModifiedAt = T0).toBackupWork())
        assertEquals(raw, merged.coverRecipeJSON)
        assertEquals(raw, encoded(merged)["coverRecipeJSON"].let { (it as JsonPrimitive).content })
        // Not this build's to rewrite: a far-future undecodable pin is not clamped either.
        val farFuture = raw.replace("\"pinnedAt\":${num(NOW.epochSecond + 60.0)}", "\"pinnedAt\":32503680000")
        assertNotEquals(raw, farFuture)
        assertEquals(farFuture, WorkRecordFieldsMerge.clampingFuturePinIfSupported(farFuture, NOW))
    }

    // MARK: - D3 chapter counts

    /** iOS `InsightsD3D4PersistenceTests.d3BackupFieldsOmitWhenEmptyRoundTripValidValuesAndSurviveOldPayloads`. */
    @Test
    fun chapterCountsRoundTripAreValidatedAndAbsentKeysKeepLocalValues() {
        val counted = work().copy(chapterWordCountsJSON = "[1200,2300]", wordUnitRaw = "characters")
        val json = encoded(counted)
        assertEquals(JsonPrimitive("[1200,2300]"), json["chapterWordCountsJSON"])
        assertEquals(JsonPrimitive("characters"), json["wordUnitRaw"])
        val restored = restoredFrom(json)
        assertEquals("[1200,2300]", restored.chapterWordCountsJSON)
        assertEquals("characters", restored.wordUnitRaw)

        val newerWithout = work().copy(lastModifiedAt = NOW).toBackupWork()
        val kept = mergedWork(counted.copy(lastModifiedAt = T0), newerWithout)
        assertEquals("[1200,2300]", kept.chapterWordCountsJSON)
        assertEquals("characters", kept.wordUnitRaw)

        val damaged = newerWithout.copy(chapterWordCountsJSON = "[-5, 10]", wordUnitRaw = "bogus")
        val untouched = mergedWork(work().copy(lastModifiedAt = T0), damaged)
        assertEquals("", untouched.chapterWordCountsJSON)
        assertEquals("", untouched.wordUnitRaw)
        val stillCounted = mergedWork(counted.copy(lastModifiedAt = T0), damaged)
        assertEquals("[1200,2300]", stillCounted.chapterWordCountsJSON)
        assertEquals("characters", stillCounted.wordUnitRaw)
    }

    /** iOS `SavedWork.validatedChapterWordCountsJSON` / `validatedWordUnitRaw`. */
    @Test
    fun chapterCountValidationMatchesIos() {
        assertEquals("[1200,2300]", WorkRecordFieldsMerge.validatedChapterWordCountsJSON("[ 1200 , 2300 ]"))
        assertEquals("[0]", WorkRecordFieldsMerge.validatedChapterWordCountsJSON("[0]"))
        listOf(null, "", "[]", "[-1]", "[1.5]", "[\"12\"]", "{}", "[1,null]", "nope", "[true]").forEach {
            assertNull(it, WorkRecordFieldsMerge.validatedChapterWordCountsJSON(it))
        }
        assertEquals("words", WorkRecordFieldsMerge.validatedWordUnitRaw("words"))
        assertEquals("characters", WorkRecordFieldsMerge.validatedWordUnitRaw("characters"))
        assertNull(WorkRecordFieldsMerge.validatedWordUnitRaw("Words"))
    }

    /** iOS `InsightsD3D4PersistenceTests.backupReconcileWithNewerEPUBBytesPreservesArchivedD3Fields`. */
    @Test
    fun newerEpubBytesTakeTheArchivedCountsAndDropStaleOnes() {
        val initial = SyncFixtureBuilder.fixtureEpub("V1", 0)
        val newer = SyncFixtureBuilder.fixtureEpub("V2", 0)
        val local = work().copy(
            hasEpub = true, lastModifiedAt = T0, chapterWordCountsJSON = "[100]", wordUnitRaw = "words",
            epubDigest = BackupPaths.sha256(initial)
        )
        val archived = work().copy(hasEpub = true, lastModifiedAt = T1, chapterWordCountsJSON = "[200,300]", wordUnitRaw = "characters")
            .toBackupWork()
        val result = merge(local, archived, epubs = mapOf(WORK_ID to newer))
        val merged = result.snapshot.works.single()
        assertTrue(result.epubFilesToWriteByWorkId.containsKey(WORK_ID))
        assertEquals("[200,300]", merged.chapterWordCountsJSON)
        assertEquals("characters", merged.wordUnitRaw)

        // The same new bytes without counts: the old file's counts no longer describe it.
        val bare = merge(local, archived.copy(chapterWordCountsJSON = null, wordUnitRaw = null), epubs = mapOf(WORK_ID to newer))
            .snapshot.works.single()
        assertEquals("", bare.chapterWordCountsJSON)
        assertEquals("", bare.wordUnitRaw)

        // The same bytes again keep what was measured from them.
        val same = merge(local, archived.copy(chapterWordCountsJSON = null, wordUnitRaw = null), epubs = mapOf(WORK_ID to initial))
            .snapshot.works.single()
        assertEquals("[100]", same.chapterWordCountsJSON)
    }

    // MARK: - Provenance (D8, D9)

    /** iOS `InsightsP3BackupTests.provenanceRoundTripsAndAnUntouchedWorkExportsNoKeys`. */
    @Test
    fun provenanceRoundTrips() {
        val json = encoded(recordedWork())
        PROVENANCE_KEYS.forEach { key -> assertTrue("a recorded work must export $key", key in json) }
        val restored = restoredFrom(json)
        assertEquals("series", restored.importSourceRaw)
        assertEquals(T0, restored.importSourceSince)
        assertEquals(310, restored.kudosAtSave)
        assertEquals(4_000, restored.hitsAtSave)
        assertEquals(12, restored.bookmarksAtSave)
        assertEquals(T0, restored.statsSavedAt)
        assertEquals(30, restored.ageDaysAtSave)
        assertEquals(9_000, restored.fandomWorksAtSave)
        val plain = restoredFrom(encoded(work()))
        assertNull(plain.importSourceRaw)
        assertNull(plain.statsSavedAt)
    }

    /** iOS `InsightsP3BackupTests.anArchiveWithoutTheKeysNeverWipesWhatTheDeviceRecorded`. */
    @Test
    fun anArchiveWithoutProvenanceKeysNeverWipesIt() {
        val local = recordedWork().copy(lastModifiedAt = T0)
        val newer = work().copy(lastModifiedAt = NOW).toBackupWork()
        for (mode in BackupImportMode.entries) {
            val after = mergedWork(local, newer, mode)
            assertEquals("mode $mode", "series", after.importSourceRaw)
            assertEquals("mode $mode", 310, after.kudosAtSave)
        }
    }

    /** iOS `InsightsP3BackupTests.mergeKeepsFirstFactsAndReplaceAdoptsTheArchives`. */
    @Test
    fun reconcileKeepsTheFirstFactsAndReplaceAdoptsTheArchives() {
        val here = work().copy(
            importSourceRaw = "search", importSourceSince = T0, kudosAtSave = 50, hitsAtSave = 500, statsSavedAt = T0,
            lastModifiedAt = T0
        )
        val there = work().copy(
            importSourceRaw = "fandom", importSourceSince = T0.minusSeconds(9), kudosAtSave = 3, hitsAtSave = 30,
            statsSavedAt = T0.minusSeconds(9), lastModifiedAt = NOW
        ).toBackupWork()
        val reconciled = mergedWork(here, there)
        assertEquals("search", reconciled.importSourceRaw)
        assertEquals(50, reconciled.kudosAtSave)
        val replaced = mergedWork(here, there, BackupImportMode.REPLACE_LIBRARY)
        assertEquals("fandom", replaced.importSourceRaw)
        assertEquals(T0.minusSeconds(9), replaced.importSourceSince)
        assertEquals(3, replaced.kudosAtSave)
        assertEquals(30, replaced.hitsAtSave)
    }

    /** iOS `InsightsP3BackupTests.replaceNeverClearsAMemberTheArchiveRecordOmits`. */
    @Test
    fun replaceNeverClearsAMemberTheRecordOmits() {
        val local = recordedWork()
        val archive = local.toBackupWork().copy(ageDaysAtSave = null, fandomWorksAtSave = null)
        val after = mergedWork(local, archive, BackupImportMode.REPLACE_LIBRARY)
        assertEquals(30, after.ageDaysAtSave)
        assertEquals(9_000, after.fandomWorksAtSave)
    }

    // MARK: - Room

    /** Every DATA-2 field through Room, the exporter and the importer onto an empty library. */
    @Test
    fun everyFieldRoundTripsThroughRoomAndABackupArchive() = runTest {
        val full = recordedWork().copy(
            readingStatusRaw = "stacking", statusChangedAt = T1, stopReasonRaw = "", stackThreshold = 6,
            stackBaselineChapterCount = 11, statusWasRecorded = true,
            authorIdentitiesJSON = "[{\"username\":\"alice\"}]",
            coverRecipeJSON = pin(pinnedAt = 1_700_000_000.0),
            chapterWordCountsJSON = "[1,2,3]", wordUnitRaw = "words"
        )
        Device().use { source ->
            source.db.workDao().upsert(full.toEntity())
            assertEquals(fields(full), fields(source.db.workDao().getById(WORK_ID)!!.toDomain()))
            val archive = source.backup.exportV2ZipBytes()
            Device().use { target ->
                target.backup.importV2ZipBytes(archive)
                val restored = target.db.workDao().getById(WORK_ID)!!.toDomain()
                assertEquals(fields(full), fields(restored))
            }
        }
    }

    /** OmittedFieldKeepsPreferenceTests shape: an archive without the keys keeps every stored value. */
    @Test
    fun aRoomRowKeepsEveryFieldWhenANewerArchiveOmitsThem() = runTest {
        val full = recordedWork().copy(
            readingStatusRaw = "onHold", statusChangedAt = T1, statusWasRecorded = true,
            authorIdentitiesJSON = "[{\"username\":\"alice\"}]", coverRecipeJSON = pin(pinnedAt = 1_700_000_000.0),
            chapterWordCountsJSON = "[7]", wordUnitRaw = "words", lastModifiedAt = T0
        )
        Device().use { device ->
            device.db.workDao().upsert(full.toEntity())
            val bare = JsonObject(
                BackupJson.encodeToJsonElement(BackupWork.serializer(), work().copy(title = "Newer", lastModifiedAt = T1).toBackupWork())
                    .jsonObject
            )
            device.backup.importV2ZipBytes(zip(bare))
            val after = device.db.workDao().getById(WORK_ID)!!.toDomain()
            assertEquals("Newer", after.title)
            assertEquals(fields(full), fields(after))
        }
    }

    // MARK: - Helpers

    private class Device : AutoCloseable {
        private val root: File = Files.createTempDirectory("kudos-data2").toFile()
        private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val db: KudosDatabase = Room.inMemoryDatabaseBuilder(
            ApplicationProvider.getApplicationContext<Context>(), KudosDatabase::class.java
        ).allowMainThreadQueries().build()
        val backup = BackupRepository(
            database = db,
            workFileStore = WorkFileStore(root.toPath()),
            fontFileStore = FontFileStore(root.toPath()),
            settingsRepository = SettingsRepository(
                PreferenceDataStoreFactory.create(scope = scope, produceFile = { File(root, "settings.preferences_pb") })
            ),
            persistenceGate = PersistenceGate(),
            clock = { NOW },
            appVersion = "test"
        )

        override fun close() {
            db.close()
            scope.cancel()
            root.deleteRecursively()
        }
    }

    private fun zip(work: JsonObject): ByteArray {
        val manifest = JsonObject(
            BackupJson.encodeToJsonElement(KudosBackupManifest.serializer(), manifest(work().toBackupWork())).jsonObject +
                mapOf("works" to JsonArray(listOf(work)))
        )
        return ByteArrayOutputStream().use { out ->
            ZipOutputStream(out).use { zip ->
                zip.putNextEntry(ZipEntry(BackupPaths.MANIFEST))
                zip.write(BackupJson.encodeToString(JsonObject.serializer(), manifest).toByteArray(Charsets.UTF_8))
                zip.closeEntry()
            }
            out.toByteArray()
        }
    }

    private fun fields(work: SavedWork): List<Any?> = with(work) {
        listOf(
            readingStatusRaw, statusChangedAt, stoppedAt, stopReasonRaw, stopTag, stopNote, stackThreshold,
            stackBaselineChapterCount, statusWasRecorded, authorIdentitiesJSON, coverRecipeJSON,
            chapterWordCountsJSON, wordUnitRaw, importSourceRaw, importSourceSince, kudosAtSave, hitsAtSave,
            bookmarksAtSave, statsSavedAt, ageDaysAtSave, fandomWorksAtSave
        )
    }

    private fun work(): SavedWork = SavedWork(
        id = WORK_ID,
        title = "Example Work",
        author = "Example Author",
        sourceUrl = "https://archiveofourown.org/works/123",
        dateAdded = T0,
        isSaved = true,
        hasEpub = false,
        lastModifiedAt = T0
    )

    private fun stoppedWork(): SavedWork = work().copy(
        readingStatusRaw = "stopped", statusChangedAt = T0, stoppedAt = T0, stopReasonRaw = "other",
        stopNote = "Lost the thread"
    )

    /** iOS `InsightsP3BackupTests.recordedWork`. */
    private fun recordedWork(): SavedWork = work().copy(
        importSourceRaw = "series", importSourceSince = T0, kudosAtSave = 310, hitsAtSave = 4_000,
        bookmarksAtSave = 12, statsSavedAt = T0, ageDaysAtSave = 30, fandomWorksAtSave = 9_000
    )

    private fun encoded(work: SavedWork): JsonObject =
        Json.parseToJsonElement(BackupJson.encodeToString(BackupWork.serializer(), work.toBackupWork())).jsonObject

    private fun restoredFrom(json: JsonObject): SavedWork =
        merge(null, BackupJson.decodeFromJsonElement(BackupWork.serializer(), json)).snapshot.works.single()

    private fun mergedWork(
        local: SavedWork,
        archived: BackupWork,
        mode: BackupImportMode = BackupImportMode.RECONCILE
    ): SavedWork = merge(local, archived, mode).snapshot.works.single()

    private fun merge(
        local: SavedWork?,
        archived: BackupWork,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        epubs: Map<String, ByteArray> = emptyMap()
    ): BackupMergeResult = BackupMergeService.merge(
        current = BackupLibrarySnapshot(works = listOfNotNull(local)),
        backup = KudosBackupPackage(manifest = manifest(archived), epubFilesByWorkId = epubs),
        mode = mode,
        now = NOW
    )

    private fun manifest(vararg works: BackupWork) = KudosBackupManifest(
        version = BackupVersion.CURRENT,
        exportedAt = "2026-08-31T00:00:00Z",
        exportedBy = BackupExportedBy(platform = "ios", appVersion = "test", schemaVersion = BackupVersion.CURRENT),
        works = works.toList(),
        bookmarks = emptyList(),
        fonts = emptyList(),
        settings = BackupSettingsPayload()
    )

    /** A renderer-1 recipe with every key iOS's `GeneratedCoverRecipe` encodes. */
    private fun pin(
        pinnedAt: Double?,
        salt: Int = 3,
        fandom: String = "Fandom",
        tier: Int = 1,
        closedRing: Boolean = false
    ): String = buildString {
        append("{\"rendererVersion\":1,\"salt\":$salt,")
        if (pinnedAt != null) append("\"pinnedAt\":${num(pinnedAt)},")
        append("\"hues\":[150,205],\"lightness\":0.42,\"ground\":0,\"motif\":\"rings\",\"tier\":$tier,")
        append("\"closedRing\":$closedRing,\"hasRing\":true,\"placement\":1,\"titleStyle\":0,\"rotation\":0.1,")
        append("\"scale\":1,\"lineWidth\":1.5,\"opacity\":0.8,\"shapeSeed\":12345,\"title\":\"Example Work\",")
        append("\"subtitle\":\"\",\"author\":\"Example Author\",\"fandom\":\"$fandom\",\"part\":0,\"groundChroma\":0.085}")
    }

    private fun jsonSeconds(instant: Instant): String = num(instant.toEpochMilli() / 1000.0)

    /** A plain JSON number, as iOS's `JSONSerialization` writes one (`1700000000`, not `1.7E9`). */
    private fun num(value: Double): String =
        java.math.BigDecimal(value.toString()).stripTrailingZeros().toPlainString()

    private companion object {
        const val WORK_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        val T0: Instant = Instant.parse("2026-05-01T00:00:00Z")
        val T1: Instant = Instant.parse("2026-06-01T00:00:00Z")
        val NOW: Instant = Instant.parse("2026-09-01T00:00:00Z")
        val STATUS_KEYS = listOf(
            "readingStatusRaw", "statusChangedAt", "stoppedAt", "stopReasonRaw", "stopTag", "stopNote",
            "stackThreshold", "stackBaselineChapterCount", "statusWasRecorded"
        )
        val PROVENANCE_KEYS = listOf(
            "importSourceRaw", "importSourceSince", "kudosAtSave", "hitsAtSave", "bookmarksAtSave",
            "statsSavedAt", "ageDaysAtSave", "fandomWorksAtSave"
        )
        val ALL_KEYS = STATUS_KEYS + PROVENANCE_KEYS +
            listOf("authorIdentitiesJSON", "coverRecipeJSON", "chapterWordCountsJSON", "wordUnitRaw")
    }
}
