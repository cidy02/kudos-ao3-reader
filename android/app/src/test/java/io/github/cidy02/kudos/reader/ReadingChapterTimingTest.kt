package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.backup.ChapterTiming
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pure D7 rules and the T-536 snapshot a sitting records. Each test names the iOS test it
 * mirrors (`KudosTests/InsightsP3DataTests.swift`, `InsightsDataTests.swift`). Invented works only.
 */
class ReadingChapterTimingTest {
    // iOS InsightsP3DataTests.medianPaceNeedsTwentyChaptersOfHistory
    @Test
    fun medianPaceNeedsTwentyChaptersOfHistory() {
        val sample = ReadingChapterTiming.PaceSample(words = 3_000, seconds = 600.0) // 5 words a second
        assertNull(ReadingChapterTiming.medianWordsPerSecond(List(19) { sample }))
        assertEquals(5.0, ReadingChapterTiming.medianWordsPerSecond(List(20) { sample })!!, 0.0)
        // Samples with no words or no time are not history.
        val unusable = List(10) { ReadingChapterTiming.PaceSample(words = 0, seconds = 10.0) }
        assertNull(ReadingChapterTiming.medianWordsPerSecond(List(19) { sample } + unusable))
    }

    @Test
    fun medianOfAnEvenCountIsTheMeanOfTheMiddleTwo() {
        val slow = List(10) { ReadingChapterTiming.PaceSample(words = 1_000, seconds = 1_000.0) }
        val fast = List(10) { ReadingChapterTiming.PaceSample(words = 3_000, seconds = 1_000.0) }
        assertEquals(2.0, ReadingChapterTiming.medianWordsPerSecond(slow + fast)!!, 1e-9)
    }

    // iOS InsightsP3DataTests.skimmedNeedsThreeHundredWordsAndUnderHalfTheTimeThePaceNeeds
    @Test
    fun skimmedNeedsThreeHundredWordsAndUnderHalfTheTimeThePaceNeeds() {
        // 5 words a second: 3,000 words needs 600 s, so under 300 s is skimmed.
        val words = mapOf(4 to 3_000, 5 to 3_000, 6 to 299, 7 to 3_000)
        val seconds = mapOf(4 to 299.0, 5 to 300.0, 6 to 1.0, 7 to 600.0)
        assertEquals(listOf(4), ReadingChapterTiming.skimmedChapters(seconds, words, 5.0))
        // No pace yet: nothing is called skimmed.
        assertTrue(ReadingChapterTiming.skimmedChapters(seconds, words, null).isEmpty())
        // A chapter never timed counts as zero seconds: skimmed, not skipped.
        assertEquals(listOf(9), ReadingChapterTiming.skimmedChapters(emptyMap(), mapOf(9 to 400), 1.0))
    }

    // iOS InsightsP3DataTests.aSkimmedChapterDoesNotFeedThePace
    @Test
    fun aSkimmedChapterDoesNotFeedThePace() {
        val samples = ReadingChapterTiming.paceSamples(
            seconds = mapOf(1 to 100.0, 2 to 5.0, 3 to 80.0),
            words = mapOf(1 to 500, 2 to 500, 3 to 400),
            skimmed = listOf(2)
        )
        assertEquals(listOf(500, 400), samples.map { it.words })
    }

    // iOS InsightsP3DataTests.endingAndPeekRules
    @Test
    fun endingAndPeekRules() {
        assertEquals(true, ReadingChapterTiming.endedAtChapterEnd(0.95))
        assertEquals(false, ReadingChapterTiming.endedAtChapterEnd(0.94))
        assertNull(ReadingChapterTiming.endedAtChapterEnd(null))
        // A jump from chapter 2 of 10 to the last chapter is a peek; reading on is not; the second
        // half is not; a short work is not.
        assertTrue(ReadingChapterTiming.isPeek(10, 2, 10, 0.0))
        assertFalse(ReadingChapterTiming.isPeek(10, 9, 10, 0.0))
        assertFalse(ReadingChapterTiming.isPeek(10, 6, 10, 0.0))
        assertFalse(ReadingChapterTiming.isPeek(10, 2, 10, 0.6))
        assertFalse(ReadingChapterTiming.isPeek(2, 1, 2, 0.0))
        // From front matter (no story chapter) is never a peek.
        assertFalse(ReadingChapterTiming.isPeek(10, null, 10, 0.0))
    }

    // iOS InsightsP3DataTests.chapterJSONRoundTripsAndRejectsDamage
    @Test
    fun chapterJSONRoundTripsAndRejectsDamage() {
        val seconds = mapOf(3 to 41.5, 4 to 120.0)
        val json = ReadingChapterTiming.encodeSeconds(seconds)
        assertEquals("{\"3\":41.5,\"4\":120}", json)
        assertEquals(seconds, ReadingChapterTiming.decodeSeconds(json))
        assertNull(ReadingChapterTiming.encodeSeconds(emptyMap()))
        assertEquals("[]", ReadingChapterTiming.encodeList(emptyList()))
        assertEquals(listOf(2, 5), ReadingChapterTiming.decodeList("[5,2,2]"))
        assertTrue(ReadingChapterTiming.decodeSeconds("{\"3\":-1,\"x\":2}").isEmpty())
        assertFalse(ChapterTiming.isValidSeconds("[1]"))
        assertFalse(ChapterTiming.isValidWords("{\"1\":\"a\"}"))
        assertTrue(ChapterTiming.isValidList("[]"))
    }

    /** iOS `JSONEncoder` with `.sortedKeys` sorts the spine keys as strings. */
    @Test
    fun keysSortAsStringsAndRecordedValuesPassARestore() {
        val words = ReadingChapterTiming.encodeWords(mapOf(10 to 3_000, 2 to 2_500, 1 to 40))
        assertEquals("{\"1\":40,\"10\":3000,\"2\":2500}", words)
        assertTrue(ChapterTiming.isValidWords(words))
        val seconds = ReadingChapterTiming.encodeSeconds(mapOf(12 to 0.0001, 3 to 299.25, 100 to 0.0))
        assertEquals("{\"100\":0,\"12\":0.0001,\"3\":299.25}", seconds)
        assertTrue(ChapterTiming.isValidSeconds(seconds))
        assertEquals(mapOf(1 to 40, 2 to 2_500, 10 to 3_000), ReadingChapterTiming.decodeWords(words))
        // One wrongly typed value voids the whole map, as Swift's decode does.
        assertTrue(ReadingChapterTiming.decodeWords("{\"1\":40,\"2\":1.5}").isEmpty())
    }

    // iOS InsightsDataTests.snapshotUsesStoredBylineOrVerifiedDisplayNames
    @Test
    fun snapshotUsesStoredBylineOrVerifiedDisplayNames() {
        val work = SavedWork(title = "A", author = "First, Second", datePublished = "2020-01-01")
        val session = ReadingSessionEntity(id = "s", workID = work.id, startedAt = T0, endedAt = T0, lastModifiedAt = T0)
        val first = with(ReadingSessionSnapshot) { session.withSnapshot(work) }
        assertEquals(listOf("First", "Second"), first.authorAccounts)
        assertEquals(2020, first.publishedYear)
        val verified = work.copy(
            authorIdentitiesJSON = """[{"displayName":"Anonymous","kind":"anonymous"},""" +
                """{"username":"orphan_account","displayName":"orphan_account","kind":"orphaned"}]"""
        )
        val second = with(ReadingSessionSnapshot) { session.withSnapshot(verified) }
        assertEquals(listOf("Anonymous", "orphan_account"), second.authorAccounts)
    }

    // iOS ReadingSession.snapshot(from:) field by field; iOS ReadingLogBackupTests: a real WIP
    // visit records false and an empty list rather than leaving the snapshot unknown.
    @Test
    fun snapshotCopiesEveryFieldAndMarksItRecorded() {
        val work = SavedWork(
            title = "A", author = "B", rating = "Teen And Up Audiences", language = "English",
            isComplete = false, seriesPosition = 3, ao3SeriesID = 77, datePublished = "05 Mar 2019",
            workFandoms = listOf("Fandom"), workRelationships = listOf("A/B"), workCharacters = listOf("A"),
            workFreeforms = listOf("Fluff"), workWarnings = listOf("No Archive Warnings Apply"),
            workCategories = listOf("M/M")
        )
        val empty = ReadingSessionEntity(id = "s", workID = work.id, startedAt = T0, endedAt = T0, lastModifiedAt = T0)
        assertFalse(ReadingSessionSnapshot.hasMetadataSnapshot(empty))
        val row = with(ReadingSessionSnapshot) { empty.withSnapshot(work) }
        assertTrue(row.metadataSnapshotRecorded)
        assertTrue(ReadingSessionSnapshot.hasMetadataSnapshot(row))
        assertEquals(listOf("Fandom"), row.fandoms)
        assertEquals(listOf("A/B"), row.relationships)
        assertEquals(listOf("A"), row.characters)
        assertEquals(listOf("Fluff"), row.freeformTags)
        assertEquals("Teen And Up Audiences", row.rating)
        assertEquals(listOf("No Archive Warnings Apply"), row.warnings)
        assertEquals(listOf("M/M"), row.categories)
        assertEquals(listOf("B"), row.authorAccounts)
        assertEquals("English", row.language)
        assertFalse(row.isCompleteAtVisit)
        assertEquals(77, row.ao3SeriesID)
        assertEquals(3, row.seriesPosition)
        assertEquals(2019, row.publishedYear)
        // A snapshot from a bare work is still recorded.
        val bare = with(ReadingSessionSnapshot) { empty.withSnapshot(SavedWork(title = "", author = "")) }
        assertTrue(ReadingSessionSnapshot.hasMetadataSnapshot(bare))
        assertEquals(emptyList<String>(), bare.authorAccounts)
        assertNull(bare.publishedYear)
    }

    /** iOS `WorkStat.date(from:)` formats; anything else records no year. */
    @Test
    fun publishedYearReadsAO3DateFormsOnly() {
        assertEquals(2021, ReadingSessionSnapshot.publishedYear(" 2021-12-31 "))
        assertEquals(2018, ReadingSessionSnapshot.publishedYear("9 September 2018"))
        assertEquals(2017, ReadingSessionSnapshot.publishedYear("1 Jan 2017"))
        assertNull(ReadingSessionSnapshot.publishedYear(""))
        assertNull(ReadingSessionSnapshot.publishedYear("2021-02-30"))
        assertNull(ReadingSessionSnapshot.publishedYear("last year"))
    }

    /** Swift `split(separator: ",")` drops empty pieces, then trims spaces. */
    @Test
    fun bylineSplitsLikeSwift() {
        assertEquals(listOf("A", "B"), ReadingSessionSnapshot.bylineAccounts("A,,B"))
        assertEquals(listOf("A", "", "B"), ReadingSessionSnapshot.bylineAccounts("A, ,B"))
        assertEquals(emptyList<String>(), ReadingSessionSnapshot.bylineAccounts(""))
    }

    /** iOS `SavedWork.wordUnit`: the recorded unit, else the one the language implies. */
    @Test
    fun wordUnitFollowsTheRecordedUnitThenTheLanguage() {
        val work = SavedWork(title = "A", author = "B")
        assertTrue(ReadingSessionSnapshot.countsWords(work))
        assertFalse(ReadingSessionSnapshot.countsWords(work.copy(wordUnitRaw = "characters")))
        assertFalse(ReadingSessionSnapshot.countsWords(work.copy(language = "zh-Hant")))
        assertFalse(ReadingSessionSnapshot.countsWords(work.copy(language = "日本語")))
        assertFalse(ReadingSessionSnapshot.countsWords(work.copy(language = "Thai")))
        assertTrue(ReadingSessionSnapshot.countsWords(work.copy(language = "ja", wordUnitRaw = "words")))
        assertTrue(ReadingSessionSnapshot.countsWords(work.copy(language = "English")))
    }

    private companion object {
        val T0: Instant = Instant.parse("2026-06-26T12:00:00Z")
    }
}
