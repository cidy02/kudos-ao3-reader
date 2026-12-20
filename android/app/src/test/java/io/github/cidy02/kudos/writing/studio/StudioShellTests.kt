package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Port of iOS `KudosTests/StudioShellTests.swift` (the parts with no router; the tab rule is in `WritingTabVisibilityTest`). */
class StudioShellTests {
    private lateinit var directory: Path
    private val utcMinus5: ZoneId = ZoneOffset.ofHours(-5)

    @Before
    fun setUp() {
        directory = Files.createTempDirectory("StudioShellTests")
    }

    @After
    fun tearDown() {
        directory.toFile().deleteRecursively()
    }

    private fun date(year: Int, month: Int, day: Int, hour: Int, minute: Int, zone: ZoneId = utcMinus5): Instant =
        LocalDateTime.of(year, month, day, hour, minute).atZone(zone).toInstant()

    // region Day log (positive deltas, local midnight, streak)

    /** iOS `dayLogRecordsOnlyPositiveChangesAndPersists`. */
    @Test
    fun dayLogRecordsOnlyPositiveChangesAndPersists() = runBlocking {
        val file = directory.resolve("day-log.json")
        val noon = date(2026, 11, 25, 12, 0)
        val log = StudioWritingDayLog(file, zone = { utcMinus5 }, now = { noon })

        assertEquals(0, log.words(noon))
        assertEquals(120, log.recordChange(0, 120, noon))
        // Deletions and zero changes must not decrease or add to today's count.
        assertEquals(120, log.recordChange(120, 90, noon))
        assertEquals(120, log.recordChange(90, 90, noon))
        assertEquals(120, log.record(-40, noon))
        // Growth from the post-delete baseline records only the new positive delta.
        assertEquals(170, log.recordChange(90, 140, noon))

        // A fresh instance reads the same total from disk.
        val reloaded = StudioWritingDayLog(file, zone = { utcMinus5 }, now = { noon })
        assertEquals(170, reloaded.words(noon))
    }

    /** iOS `dayLogBucketsPositiveChangesAcrossLocalMidnight`. */
    @Test
    fun dayLogBucketsPositiveChangesAcrossLocalMidnight() = runBlocking {
        // UTC-5: 23:55 local on Nov 25 is already Nov 26 in UTC, proving local calendar bucketing.
        val beforeMidnight = date(2026, 11, 25, 23, 55)
        val afterMidnight = date(2026, 11, 26, 0, 5)
        val log = StudioWritingDayLog(directory.resolve("day-log.json"), zone = { utcMinus5 }, now = { afterMidnight })

        assertEquals(150, log.record(150, beforeMidnight))
        assertEquals(80, log.record(80, afterMidnight))
        assertEquals(150, log.words(beforeMidnight))
        assertEquals(80, log.words(afterMidnight))
        assertEquals(mapOf("2026-11-25" to 150, "2026-11-26" to 80), log.counts())
    }

    /** iOS `dayLogStreakIncludesAndExcludesToday`. */
    @Test
    fun dayLogStreakIncludesAndExcludesToday() = runBlocking {
        val today = date(2026, 11, 26, 15, 0)
        assertEquals(0, StudioWritingDayLogMath.streak(emptyMap(), today, utcMinus5))

        val priorOnly = mapOf("2026-11-24" to 300, "2026-11-25" to 420)
        assertEquals(2, StudioWritingDayLogMath.streak(priorOnly, today, utcMinus5))
        assertEquals(3, StudioWritingDayLogMath.streak(priorOnly + ("2026-11-26" to 50), today, utcMinus5))

        val brokenBeforeToday = mapOf("2026-11-23" to 200, "2026-11-24" to 300)
        assertEquals(0, StudioWritingDayLogMath.streak(brokenBeforeToday, today, utcMinus5))
        assertEquals(1, StudioWritingDayLogMath.streak(brokenBeforeToday + ("2026-11-26" to 10), today, utcMinus5))

        val log = StudioWritingDayLog(directory.resolve("day-log.json"), zone = { utcMinus5 }, now = { today })
        log.record(200, date(2026, 11, 24, 10, 0))
        log.record(350, date(2026, 11, 25, 10, 0))

        val before = log.snapshot(today)
        assertEquals(0, before.wordsToday)
        assertEquals(2, before.streak)
        assertEquals(7, before.recentDays.size)
        assertEquals("2026-11-26", before.recentDays.last().dayKey)
        assertTrue(before.recentDays.last().isToday)
        assertEquals("2026-11-20", before.recentDays.first().dayKey)

        log.record(75, today)
        val after = log.snapshot(today)
        assertEquals(75, after.wordsToday)
        assertEquals(3, after.streak)
    }

    /** iOS `dayLogTrackerSeedsExistingChapterWithoutCreditingLoadedWords`. */
    @Test
    fun dayLogTrackerSeedsExistingChapterWithoutCreditingLoadedWords() {
        val tracker = StudioWritingDayLogTracker()
        assertEquals(0, tracker.receive(500, isReady = false, sessionKey = "doc-1"))
        // Opening an existing 1,240-word chapter seeds the baseline without logging 1,240 words.
        assertEquals(0, tracker.receive(1_240, isReady = true, sessionKey = "doc-1"))
        assertEquals(25, tracker.receive(1_265, isReady = true, sessionKey = "doc-1"))
        assertEquals(0, tracker.receive(1_250, isReady = true, sessionKey = "doc-1"))
        assertEquals(20, tracker.receive(1_270, isReady = true, sessionKey = "doc-1"))
        // Switching chapters resets the baseline instead of diffing across chapters.
        assertEquals(0, tracker.receive(2_000, isReady = true, sessionKey = "doc-2"))
        assertEquals(15, tracker.receive(2_015, isReady = true, sessionKey = "doc-2"))
    }

    /** iOS `dayLogTrackerDoesNotCreditThePreviousChapterAcrossASessionChange`. */
    @Test
    fun dayLogTrackerDoesNotCreditThePreviousChapterAcrossASessionChange() {
        val tracker = StudioWritingDayLogTracker()
        assertEquals(0, tracker.receive(100, isReady = true, sessionKey = "chapter-a"))
        assertEquals(10, tracker.receive(110, isReady = true, sessionKey = "chapter-a"))
        assertEquals(0, tracker.receive(110, isReady = false, sessionKey = "chapter-b"))
        assertEquals(0, tracker.receive(500, isReady = true, sessionKey = "chapter-b"))
        assertEquals(15, tracker.receive(515, isReady = true, sessionKey = "chapter-b"))
    }

    /** Android: the file is iOS's `{"days": {...}}` beside the manuscripts, and a corrupt file is never overwritten. */
    @Test
    fun dayLogWritesIOSShapeAndRefusesToOverwriteACorruptFile() = runBlocking {
        val file = directory.resolve("day-log.json")
        val noon = date(2026, 11, 25, 12, 0)
        val log = StudioWritingDayLog(file, zone = { utcMinus5 }, now = { noon })
        log.record(42, noon)
        assertEquals("{\n  \"days\" : {\n    \"2026-11-25\" : 42\n  }\n}", String(Files.readAllBytes(file)))
        assertEquals(1, log.revision.value)

        Files.write(file, "{not json".toByteArray())
        val failure = runCatching { log.record(10, noon) }.exceptionOrNull()
        assertTrue(failure is io.github.cidy02.kudos.writing.store.WritingDocumentError.Corrupt)
        assertEquals("{not json", String(Files.readAllBytes(file)))
        // A refused record does not announce a change.
        assertEquals(1, log.revision.value)

        // `days` is beside the manuscripts and is not one of them.
        assertEquals(directory.resolve("Writing").resolve("day-log.json"), StudioWritingDayLog.defaultPath(directory))
    }

    // endregion

    // region Daily goal preference (default 1,000, off allowed)

    /** iOS `dailyGoalDefaultsToOneThousandAndSupportsOff`, against the stored values the repository keeps. */
    @Test
    fun dailyGoalDefaultsToOneThousandAndSupportsOff() {
        val unset = StudioWritingGoal.storedValue(null)
        assertEquals(1_000, StudioWritingGoal.resolvedGoal(unset))
        assertEquals("1,000 words", StudioWritingGoal.summaryText(StudioWritingGoal.resolvedGoal(unset)))

        val off = StudioWritingGoal.storedValue(StudioWritingGoal.valueToStore(null))
        assertEquals(0, off)
        assertNull(StudioWritingGoal.resolvedGoal(off))
        assertEquals("Off", StudioWritingGoal.summaryText(null))
        assertEquals(0.0, StudioWritingGoal.progress(640, null), 0.0)
        assertEquals(0, StudioWritingGoal.percent(640, null))

        assertNull(StudioWritingGoal.resolvedGoal(StudioWritingGoal.storedValue(StudioWritingGoal.valueToStore(0))))
        assertEquals(0, StudioWritingGoal.storedValue(-5))

        val fiveHundred = StudioWritingGoal.storedValue(StudioWritingGoal.valueToStore(500))
        assertEquals(500, StudioWritingGoal.resolvedGoal(fiveHundred))
        assertEquals(0.5, StudioWritingGoal.progress(250, 500), 0.0)
        assertEquals(50, StudioWritingGoal.percent(250, 500))
        assertEquals(1.0, StudioWritingGoal.progress(900, 500), 0.0)
    }

    /** iOS `StudioWritingGoalSheet`: loading, presets, the custom field and Save. */
    @Test
    fun goalSheetDraftLoadsPicksAndSavesAsIOS() {
        val fromDefault = StudioWritingGoalDraft(StudioWritingGoal.DEFAULT_GOAL)
        assertTrue(fromDefault.isEnabled)
        assertEquals("1000", fromDefault.customText)
        assertEquals(1_000, fromDefault.resolvedDraftGoal)

        val fromOff = StudioWritingGoalDraft(0)
        assertFalse(fromOff.isEnabled)
        assertEquals(1_000, fromOff.targetWords)
        assertEquals(0, fromOff.valueToStore())

        val draft = StudioWritingGoalDraft(500)
        draft.selectPreset(1_500)
        assertEquals("1500", draft.customText)
        assertEquals(1_500, draft.valueToStore())
        draft.updateCustomText("2,5x00")
        assertEquals("2500", draft.customText)
        assertEquals(2_500, draft.valueToStore())
        draft.updateCustomText("999999")
        assertEquals(100_000, draft.valueToStore())
        // An empty field falls back to the last target, so Save stays on.
        draft.updateCustomText("")
        assertEquals(100_000, draft.resolvedDraftGoal)
        assertTrue(draft.canSave)
        draft.setGoalEnabled(false)
        assertEquals(0, draft.valueToStore())
        assertEquals(listOf(250, 500, 1_000, 1_500, 2_000), StudioWritingGoal.PRESETS)
    }

    // endregion

    // region Shell section memory

    /** iOS `shellSectionStoreRemembersSelectionAndAccountRequirements`. */
    @Test
    fun shellSectionStoreRemembersSelectionAndAccountRequirements() {
        assertEquals(StudioSection.Overview, StudioSectionStore.load(null))
        for (section in StudioSection.entries) {
            assertEquals(section, StudioSectionStore.load(StudioSectionStore.save(section)))
        }
        assertEquals(StudioSection.Overview, StudioSectionStore.load("unknown-section"))
        assertEquals("writingStudioSelectedSection", StudioSectionStore.STORAGE_KEY)
        assertFalse(StudioSection.Overview.requiresAccount)
        assertFalse(StudioSection.Documents.requiresAccount)
        assertTrue(StudioSection.Comments.requiresAccount)
        assertTrue(StudioSection.Stats.requiresAccount)
        assertEquals(listOf("Overview", "Documents", "Comments", "Stats"), StudioSection.entries.map { it.title })
        assertEquals("Comments need an AO3 account", StudioSection.Comments.signedOutHeadline)
        assertEquals("Stats need an AO3 account", StudioSection.Stats.signedOutHeadline)
    }

    // endregion

    // region Start Writing

    /** iOS `startWritingDoubleTapCreatesOneDocument`. */
    @Test
    fun startWritingDoubleTapCreatesOneDocument() = runBlocking {
        val store = WritingDocumentStore(directory.resolve("Writing"), deviceID = "test")
        var created = 0
        val first = async { StudioStartWritingAction.createFirstDocument(store) { created += 1 } }
        val second = async { StudioStartWritingAction.createFirstDocument(store) { created += 1 } }
        assertEquals(first.await(), second.await())
        assertEquals(1, store.listWorks().size)
        assertEquals(1, created)
        val target = first.await()
        assertEquals(listOf(target.chapterID), store.listChapters(target.workID).map { it.id })
    }

    // endregion

    /** iOS `ao3LoadSkipsAFreshSnapshotUntilRefreshSignInOrTheWindow`. */
    @Test
    fun ao3LoadSkipsAFreshSnapshotUntilRefreshSignInOrTheWindow() {
        val window = StudioAO3Load.FRESHNESS_WINDOW
        val start = Instant.ofEpochSecond(1_700_000_000)
        val fresh = StudioAO3Load.Stamp(loadedAt = start, sessionGeneration = 3, username = "writer", reloadToken = 1)

        assertFalse(StudioAO3Load.shouldLoad(fresh, start + window - java.time.Duration.ofSeconds(1), 3, "writer", 1, false))
        assertTrue(StudioAO3Load.shouldLoad(fresh, start + window, 3, "writer", 1, false))
        assertTrue(StudioAO3Load.shouldLoad(StudioAO3Load.Stamp(), start, 3, "writer", 0, false))
        assertTrue(StudioAO3Load.shouldLoad(fresh, start.plusSeconds(10), 4, "writer", 1, false))
        assertTrue(StudioAO3Load.shouldLoad(fresh, start.plusSeconds(10), 3, "other", 1, false))
        assertTrue(StudioAO3Load.shouldLoad(fresh, start.plusSeconds(10), 3, "writer", 2, false))
        assertTrue(StudioAO3Load.shouldLoad(fresh, start.plusSeconds(10), 3, "writer", 1, true))
    }

    /**
     * iOS `WritingTabReloadTests.draftsAndStatsLoadOnceThenOnlyWhenStale`, restated for `StudioAO3Load` (the audit's
     * note: iOS's `WritingView.isStale` is no longer mounted). A clock set back is not stale here: iOS's Studio rule
     * compares the elapsed time with the window, so a negative interval reads as fresh.
     */
    @Test
    fun draftsAndStatsLoadOnceThenOnlyWhenStale() {
        val now = Instant.ofEpochSecond(1_800_000_000)
        val stamp = { at: Instant -> StudioAO3Load.Stamp(at, 1, "writer", 0) }
        assertTrue("the first visit loads", StudioAO3Load.shouldLoad(StudioAO3Load.Stamp(), now, 1, "writer", 0, false))
        assertFalse("a minute later, switching back doesn't",
            StudioAO3Load.shouldLoad(stamp(now.minusSeconds(60)), now, 1, "writer", 0, false))
        assertFalse(StudioAO3Load.shouldLoad(stamp(now.minus(StudioAO3Load.FRESHNESS_WINDOW).plusSeconds(1)), now, 1,
            "writer", 0, false))
        assertTrue("15 minutes on, it does",
            StudioAO3Load.shouldLoad(stamp(now.minus(StudioAO3Load.FRESHNESS_WINDOW)), now, 1, "writer", 0, false))
        assertFalse(StudioAO3Load.shouldLoad(stamp(now.plusSeconds(3600)), now, 1, "writer", 0, false))
    }

    /** iOS `htmlExcerptStripsMarkupAndDecodesEntities`, plus the clip at a word. */
    @Test
    fun htmlExcerptStripsMarkupAndDecodesEntities() {
        val html = "<p>The tide &amp; wind turned.</p><p><em>Still</em> the boat sat&nbsp;there.</p>"
        assertEquals("The tide & wind turned. Still the boat sat there.", StudioHTMLText.excerpt(html))
        assertEquals("", StudioHTMLText.excerpt(""))
        assertEquals("one two…", StudioHTMLText.excerpt("<p>one two three</p>", maxCharacters = 9))
    }
}
