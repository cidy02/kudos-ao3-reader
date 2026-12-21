package io.github.cidy02.kudos.writing.studio.documents

import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

internal fun makeAO3Work(
    id: Long,
    title: String,
    words: Int? = 2000,
    chapters: String = "1/1",
    isComplete: Boolean? = true,
    dateUpdated: String = "2026-10-20",
    fandoms: List<String> = listOf("Original Work"),
    summary: String = "",
) = AO3WorkSummary(
    id = id,
    title = title,
    authors = listOf("saltwindow"),
    fandoms = fandoms,
    rating = "General Audiences",
    warnings = listOf("No Archive Warnings Apply"),
    categories = listOf("Gen"),
    summary = summary,
    language = "English",
    wordCount = words,
    chapters = chapters,
    isComplete = isComplete,
    updatedDate = dateUpdated,
)

internal fun makeLocalWork(
    id: UUID = UUID.randomUUID(),
    title: String,
    ao3WorkID: Int? = null,
    updatedAt: Instant = Instant.ofEpochSecond(1_760_000_000),
    chapters: List<WritingChapter> = emptyList(),
    storyNotes: List<WritingStoryNote> = emptyList(),
    excerpts: Map<UUID, String> = emptyMap(),
) = StudioLocalWorkSnapshot(
    work = WritingWork(
        id = id,
        title = title,
        ao3WorkID = ao3WorkID,
        createdAt = updatedAt,
        updatedAt = updatedAt,
        updatedBy = "test-device",
        chapterOrder = chapters.map { it.id },
    ),
    chapters = chapters,
    storyNotes = storyNotes,
    chapterExcerpts = excerpts,
)

internal fun makeChapter(
    id: UUID = UUID.randomUUID(),
    title: String,
    status: WritingChapterStatus = WritingChapterStatus.LOCAL,
    wordCount: Int = 500,
    ao3ChapterID: Int? = null,
    updatedAt: Instant = Instant.ofEpochSecond(1_760_000_000),
) = WritingChapter(
    id = id,
    title = title,
    summary = "",
    notesBefore = "",
    notesAfter = "",
    ao3ChapterID = ao3ChapterID,
    status = status,
    wordCount = wordCount,
    bodySavedAt = updatedAt,
    updatedAt = updatedAt,
    updatedBy = "test-device",
)

private fun storyNote(kind: WritingStoryNoteKind, name: String, detail: String, pinned: Boolean) = WritingStoryNote(
    id = UUID.randomUUID(),
    kind = kind,
    name = name,
    detail = detail,
    pinned = pinned,
    updatedAt = Instant.ofEpochSecond(1_761_000_000),
    updatedBy = "test-device",
)

/** Port of iOS `KudosTests/StudioDocumentsCatalogTests.swift`. */
class StudioDocumentsCatalogTests {
    private val locale = Locale.US

    /** iOS `mergesLocalAndAO3WorksIntoManuscriptsAndLooseDrafts`. */
    @Test
    fun mergesLocalAndAO3WorksIntoManuscriptsAndLooseDrafts() {
        Locale.setDefault(locale)
        val baseDate = Instant.ofEpochSecond(1_761_000_000)

        val linkedLocal = makeLocalWork(
            title = "What the Tide Keeps",
            ao3WorkID = 101,
            updatedAt = baseDate,
            chapters = listOf(
                makeChapter(title = "Low Water", status = WritingChapterStatus.POSTED, wordCount = 2980, ao3ChapterID = 1),
                makeChapter(title = "Slack Water", status = WritingChapterStatus.AO3_DRAFT, wordCount = 1240, ao3ChapterID = 4),
            ),
            storyNotes = listOf(storyNote(WritingStoryNoteKind.CHARACTER, "Ines", "Boatbuilder", true)),
        )
        val localMultiChapter = makeLocalWork(
            title = "Harbour Notes",
            updatedAt = baseDate.minusSeconds(100),
            chapters = listOf(
                makeChapter(title = "Part One", wordCount = 800),
                makeChapter(title = "Part Two", wordCount = 900),
            ),
        )
        val localSingleWithNote = makeLocalWork(
            title = "Sea Glass",
            updatedAt = baseDate.minusSeconds(200),
            chapters = listOf(makeChapter(title = "Opening", wordCount = 400)),
            storyNotes = listOf(storyNote(WritingStoryNoteKind.PLACE, "Pier", "North side", false)),
        )
        val looseLocal = makeLocalWork(
            title = "Untitled lighthouse piece",
            updatedAt = baseDate.minusSeconds(300),
            chapters = listOf(makeChapter(title = "", wordCount = 640)),
        )

        val postedMatched = makeAO3Work(101, "What the Tide Keeps", words = 9800, chapters = "3/8", isComplete = false)
        val postedRemoteOnly = makeAO3Work(202, "Keeper of the Northern Light", words = 22_410, chapters = "7/7",
            isComplete = true, dateUpdated = "2026-10-15")
        val ao3DraftOnly = makeAO3Work(303, "Small Weathers II", words = 3980, chapters = "1/1", isComplete = false,
            dateUpdated = "2026-10-02")

        val snapshot = StudioDocumentsCatalog.build(
            localWorks = listOf(linkedLocal, localMultiChapter, localSingleWithNote, looseLocal),
            ao3PostedWorks = listOf(postedMatched, postedRemoteOnly),
            ao3DraftWorks = listOf(ao3DraftOnly),
            ao3DraftDaysLeft = mapOf(303L to 12),
            giftRecipients = mapOf(202L to listOf("quietharbor")),
            deviceName = "iPhone",
            locale = locale,
        )

        // Linked work 101 appears once, not twice.
        assertEquals(6, snapshot.allWorks.size)
        assertEquals(5, snapshot.manuscripts.size)
        assertEquals(1, snapshot.looseDrafts.size)
        assertEquals("Untitled lighthouse piece", snapshot.looseDrafts.first().title)

        val tide = snapshot.manuscripts.firstOrNull { it.ao3WorkID == 101L }
        assertNotNull(tide)
        assertEquals("In progress · 3 of 8 posted · 9,800 words on AO3", tide!!.manuscriptStateLine("iPhone"))
        assertEquals("Complete · 7 chapters · 22,410 words",
            snapshot.manuscripts.first { it.ao3WorkID == 202L }.manuscriptStateLine("iPhone"))
        assertEquals("AO3 draft · 12 days left · 3,980 words",
            snapshot.manuscripts.first { it.ao3WorkID == 303L }.manuscriptStateLine("iPhone"))

        assertEquals(StudioDocumentsCatalog.MAX_RECENT_COUNT, snapshot.recent.size)
        assertEquals(6, snapshot.chipCounts[StudioDocumentsFilterChip.All])
        assertEquals(2, snapshot.chipCounts[StudioDocumentsFilterChip.Posted])
        assertEquals(1, snapshot.chipCounts[StudioDocumentsFilterChip.Gifts])
        assertEquals(5, snapshot.chipCounts[StudioDocumentsFilterChip.Drafts])
    }

    /** iOS `filterChipsAndSearchMatchExpectedWorks`. */
    @Test
    fun filterChipsAndSearchMatchExpectedWorks() {
        val giftWork = makeAO3Work(10, "Austen Exchange Gift", fandoms = listOf("Persuasion"))
        val localOnly = makeLocalWork(title = "Ferry Timetable", chapters = listOf(makeChapter(title = "Dawn", wordCount = 300)))
        val snapshot = StudioDocumentsCatalog.build(
            localWorks = listOf(localOnly),
            ao3PostedWorks = listOf(giftWork),
            ao3DraftWorks = emptyList(),
            giftRecipients = mapOf(10L to listOf("quietharbor")),
        )

        fun titles(chip: StudioDocumentsFilterChip, query: String) =
            StudioDocumentsCatalog.filter(snapshot.allWorks, chip, query).map { it.title }

        assertEquals(listOf("Austen Exchange Gift"), titles(StudioDocumentsFilterChip.Gifts, ""))
        assertEquals(listOf("Austen Exchange Gift"), titles(StudioDocumentsFilterChip.Posted, ""))
        assertEquals(listOf("Ferry Timetable"), titles(StudioDocumentsFilterChip.Drafts, ""))
        assertEquals(listOf("Ferry Timetable"), titles(StudioDocumentsFilterChip.All, "dawn"))
        assertEquals(listOf("Austen Exchange Gift"), titles(StudioDocumentsFilterChip.All, "quietharbor"))
        // Android: a search by fandom, and one with surrounding spaces, as iOS's trimming does.
        assertEquals(listOf("Austen Exchange Gift"), titles(StudioDocumentsFilterChip.All, "  PERSUASION "))
    }

    /** iOS `folderBadgesReflectPostedAO3DraftAndOnDeviceStates`. */
    @Test
    fun folderBadgesReflectPostedAO3DraftAndOnDeviceStates() {
        val snapshot = StudioDocumentsCatalog.build(
            localWorks = listOf(
                makeLocalWork(title = "Local Only", chapters = listOf(makeChapter(title = "Ch 1", wordCount = 250))),
                makeLocalWork(title = "Posted Plus Draft", ao3WorkID = 3, chapters = listOf(
                    makeChapter(title = "Ch 1", status = WritingChapterStatus.POSTED, wordCount = 1000, ao3ChapterID = 11),
                    makeChapter(title = "Ch 2", status = WritingChapterStatus.AO3_DRAFT, wordCount = 800, ao3ChapterID = 12),
                )),
                makeLocalWork(title = "Posted Plus Local", ao3WorkID = 4, chapters = listOf(
                    makeChapter(title = "Ch 1", status = WritingChapterStatus.POSTED, wordCount = 1000, ao3ChapterID = 21),
                    makeChapter(title = "Ch 2", wordCount = 600),
                )),
                makeLocalWork(title = "Posted Mirror", ao3WorkID = 5, chapters = listOf(
                    makeChapter(title = "Ch 1", status = WritingChapterStatus.POSTED, wordCount = 1000, ao3ChapterID = 31),
                )),
            ),
            ao3PostedWorks = listOf(
                makeAO3Work(1, "Posted Only"),
                makeAO3Work(3, "Posted Plus Draft"),
                makeAO3Work(4, "Posted Plus Local"),
                makeAO3Work(5, "Posted Mirror"),
            ),
            ao3DraftWorks = listOf(makeAO3Work(2, "Draft Only")),
        )

        fun badges(title: String) = snapshot.allWorks.firstOrNull { it.title == title }?.folderBadges.orEmpty()

        assertEquals(listOf(StudioFolderBadge.Posted), badges("Posted Only"))
        assertEquals(listOf(StudioFolderBadge.AO3Draft), badges("Draft Only"))
        assertEquals(listOf(StudioFolderBadge.OnDevice), badges("Local Only"))
        assertEquals(listOf(StudioFolderBadge.Posted, StudioFolderBadge.AO3Draft), badges("Posted Plus Draft"))
        assertEquals(listOf(StudioFolderBadge.Posted, StudioFolderBadge.OnDevice), badges("Posted Plus Local"))
        assertEquals(listOf(StudioFolderBadge.Posted), badges("Posted Mirror"))
    }

    /** iOS `sortFoldersOrdersByEditedTitleAndWords`. */
    @Test
    fun sortFoldersOrdersByEditedTitleAndWords() {
        val older = Instant.ofEpochSecond(1_700_000_000)
        val newer = Instant.ofEpochSecond(1_760_000_000)
        val zeta = makeLocalWork(title = "Zeta", updatedAt = newer,
            chapters = listOf(makeChapter(title = "One", wordCount = 100, updatedAt = newer)))
        val alpha = makeLocalWork(title = "Alpha", updatedAt = older,
            chapters = listOf(makeChapter(title = "One", wordCount = 5000, updatedAt = older)))
        val snapshot = StudioDocumentsCatalog.build(listOf(alpha, zeta), emptyList(), emptyList())

        fun sorted(sort: StudioFilesSort) = StudioDocumentsCatalog.sortFolders(snapshot.allWorks, sort).map { it.title }
        assertEquals(listOf("Zeta", "Alpha"), sorted(StudioFilesSort.Edited))
        assertEquals(listOf("Alpha", "Zeta"), sorted(StudioFilesSort.Title))
        assertEquals(listOf("Alpha", "Zeta"), sorted(StudioFilesSort.Words))
    }

    /** iOS `renamedLinkedWorkStaysOneRowUnderTheLocalTitle`. */
    @Test
    fun renamedLinkedWorkStaysOneRowUnderTheLocalTitle() {
        val localID = UUID.randomUUID()
        val local = makeLocalWork(id = localID, title = "Harbour Name", ao3WorkID = 101,
            chapters = listOf(makeChapter(title = "One")))
        val snapshot = StudioDocumentsCatalog.build(listOf(local), listOf(makeAO3Work(101, "AO3 Name")), emptyList())
        assertEquals(1, snapshot.allWorks.size)
        val row = snapshot.allWorks[0]
        assertEquals("Harbour Name", row.title)
        assertEquals("local:${localID.uuidString}", row.id)
        assertEquals(101L, row.ao3PostedWork?.id)
    }

    /** iOS `linkedLocalMissingFromAO3ListsStaysOneRow`. */
    @Test
    fun linkedLocalMissingFromAO3ListsStaysOneRow() {
        val local = makeLocalWork(title = "Kept", ao3WorkID = 55,
            chapters = listOf(makeChapter(title = "One", status = WritingChapterStatus.POSTED)))
        val snapshot = StudioDocumentsCatalog.build(listOf(local), emptyList(), emptyList())
        assertEquals(1, snapshot.allWorks.size)
        val row = snapshot.allWorks[0]
        assertEquals(local.work.id, row.localWork?.id)
        assertNull(row.ao3PostedWork)
        assertNull(row.ao3DraftWork)
    }

    /** iOS `twoLocalsSharingAnAO3IDStayDistinctRows`. */
    @Test
    fun twoLocalsSharingAnAO3IDStayDistinctRows() {
        val first = makeLocalWork(title = "First Copy", ao3WorkID = 7, chapters = listOf(makeChapter(title = "A")))
        val second = makeLocalWork(title = "Second Copy", ao3WorkID = 7, chapters = listOf(makeChapter(title = "B")))
        val snapshot = StudioDocumentsCatalog.build(listOf(first, second), listOf(makeAO3Work(7, "On AO3")), emptyList())
        assertEquals(2, snapshot.allWorks.size)
        assertEquals(2, snapshot.allWorks.map { it.id }.toSet().size)
        assertEquals(listOf(7L, 7L), snapshot.allWorks.mapNotNull { it.ao3PostedWork?.id })
    }

    // region Android: Recent cards, lines and copy the screens read

    @Test
    fun recentCardsPickEachWorksNewestChapterAndUseIOSCopy() {
        val now = Instant.parse("2026-10-25T12:00:00Z")
        val oldChapter = makeChapter(title = "One", wordCount = 300, updatedAt = Instant.parse("2026-10-01T10:00:00Z"))
        val newChapter = makeChapter(title = "  ", wordCount = 0, updatedAt = Instant.parse("2026-10-25T09:00:00Z"))
        val twoChapters = makeLocalWork(title = "Tide", updatedAt = Instant.parse("2026-10-25T09:00:00Z"),
            chapters = listOf(oldChapter, newChapter))
        val empty = makeLocalWork(title = "Blank", updatedAt = Instant.parse("2026-10-24T08:00:00Z"))
        val draft = makeAO3Work(9, "Weathers", words = 1, dateUpdated = "2026-10-20")
        val snapshot = StudioDocumentsCatalog.build(listOf(twoChapters, empty), emptyList(), listOf(draft),
            deviceName = "device", deviceBadge = "Device", now = now, zone = ZoneOffset.UTC, locale = locale)

        assertEquals(listOf("recent-ch-${newChapter.id.uuidString}", "recent-local-${empty.work.id.uuidString}",
            "recent-draft-9"), snapshot.recent.map { it.id })
        val tide = snapshot.recent[0]
        assertEquals("Tide", tide.title)
        assertEquals("2. Untitled", tide.paperHeading)
        assertEquals("Empty document", tide.excerpt)
        assertEquals("Device", tide.badgeText)
        assertEquals("today", tide.metaLine)
        val blank = snapshot.recent[1]
        assertEquals("Start writing…", blank.excerpt)
        assertEquals("yesterday", blank.metaLine)
        val weathers = snapshot.recent[2]
        assertEquals("Draft", weathers.badgeText)
        assertEquals("Saved as an AO3 draft.", weathers.excerpt)
        assertEquals("1 word · Oct 20", weathers.metaLine)
        assertEquals(StudioRecentDocumentItem.Target.AO3Draft(9), weathers.target)
    }

    @Test
    fun workLinesMatchIOS() {
        Locale.setDefault(locale)
        val now = Instant.parse("2026-10-25T12:00:00Z")
        val posted = StudioWorkItem(id = "ao3:1", ao3PostedWork = makeAO3Work(1, "P", words = 9800, chapters = "3/8",
            isComplete = false, dateUpdated = "2026-10-20"))
        assertEquals("In progress · 3 of 8 posted · 9,800 words · last posted Oct 20",
            posted.workFilesStateLine("iPhone", now, ZoneOffset.UTC, locale))
        assertEquals("Posted · 3 of 8 chapters · Original Work", posted.selectMetaLine("iPhone"))
        assertEquals("8 chapters", posted.folderMetaLine())

        val loose = StudioWorkItem(id = "local:x", localWork = makeLocalWork(title = "L").work,
            localChapters = listOf(makeChapter(title = "", wordCount = 0)))
        assertEquals("Not started · only on this device", loose.looseDraftMetaLine("device"))
        assertEquals("1 document", loose.folderMetaLine())
        assertEquals("On this device · 1 chapter", loose.manuscriptStateLine("device"))
        assertEquals("On this device only", loose.selectMetaLine("device"))

        val emptyFolder = StudioWorkItem(id = "local:y", localWork = makeLocalWork(title = "F").work,
            storyNotes = listOf(storyNote(WritingStoryNoteKind.OTHER, "A", "", false),
                storyNote(WritingStoryNoteKind.OTHER, "B", "", false)))
        assertEquals("Empty folder · 2 notes", emptyFolder.folderMetaLine())

        assertEquals(StudioChapterCount(3, null), StudioChapterCount.parse(" 3/? "))
        assertEquals(StudioChapterCount(null, null), StudioChapterCount.parse(""))
        assertEquals(StudioChapterCount(7, 7), StudioChapterCount.parse("7/7"))

        assertEquals("Draft · edited today · AO3 keeps it 3 more days",
            StudioFeaturedManuscriptCopy.chapterStatusLine(StudioChapterBadgeStatus.AO3Draft, now, 3, "device", now,
                ZoneOffset.UTC, locale))
        assertEquals("Draft · edited today · AO3 deletes it today",
            StudioFeaturedManuscriptCopy.chapterStatusLine(StudioChapterBadgeStatus.AO3Draft, now, 0, "device", now,
                ZoneOffset.UTC, locale))
        assertEquals("On this device · edited today",
            StudioFeaturedManuscriptCopy.chapterStatusLine(StudioChapterBadgeStatus.OnDevice, now, null, "device", now,
                ZoneOffset.UTC, locale))
        assertEquals("Planned", StudioFeaturedManuscriptCopy.chapterStatusLine(StudioChapterBadgeStatus.Planned, now,
            null, "device", now, ZoneOffset.UTC, locale))
    }

    @Test
    fun excerptStripsMarkupAndCutsAt220Characters() {
        assertEquals("Hello & welcome. Next line", StudioDocumentsCatalog.excerpt("<p>Hello &amp; welcome.</p><p>Next <b>line</b></p>"))
        val long = "<p>" + "word ".repeat(100) + "</p>"
        // The 220-character cut ends on a space, which is trimmed before the ellipsis.
        assertEquals("word ".repeat(44).trim() + "…", StudioDocumentsCatalog.excerpt(long))
    }

    // endregion
}
