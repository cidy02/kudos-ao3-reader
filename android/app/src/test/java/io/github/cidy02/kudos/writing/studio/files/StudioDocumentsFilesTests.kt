package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.documents.StudioAddChapterOutcome
import io.github.cidy02.kudos.writing.studio.documents.StudioAddChapterPlanner
import io.github.cidy02.kudos.writing.studio.documents.StudioAddChapterTarget
import io.github.cidy02.kudos.writing.studio.documents.StudioChapterBadgeStatus
import io.github.cidy02.kudos.writing.studio.documents.StudioWorkItem
import java.io.ByteArrayInputStream
import java.nio.file.Files
import java.nio.file.Path
import java.time.Duration
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * Port of the Files half of iOS `KudosTests/StudioDocumentsFilesAndSelectTests.swift`: `StudioDocumentsImportTests`,
 * `StudioRecentlyDeletedAndWorkFilesTests` and `StudioAddChapterPlannerTests`. The Select policy and the exporter
 * belong to the Select screen, which Android does not have yet.
 */
class StudioDocumentsFilesTests {
    private lateinit var root: Path
    private var clock: Instant = Instant.ofEpochSecond(1_760_000_000)
    private lateinit var store: WritingDocumentStore

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-s2")
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { clock })
    }

    @After
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    private fun advance(days: Double) {
        clock = clock.plus(Duration.ofMillis((days * 86_400_000).toLong()))
    }

    private suspend fun import(name: String, text: String) = import(name, text.toByteArray())

    private suspend fun import(name: String, data: ByteArray) =
        StudioDocumentImporter.importFile(name, ByteArrayInputStream(data), data.size.toLong(), store)

    private fun makeSelectWork(title: String, postedID: Long? = null, draftID: Long? = null, hasLocal: Boolean = false): StudioWorkItem {
        val now = Instant.ofEpochSecond(1_760_000_000)
        val localWork = if (hasLocal) {
            WritingWork(UUID.randomUUID(), title, (postedID ?: draftID)?.toInt(), now, now, "test-device", emptyList())
        } else {
            null
        }
        fun summary(id: Long) = AO3WorkSummary(
            id = id, title = title, authors = listOf("saltwindow"), fandoms = listOf("Original Work"),
            rating = "General Audiences", warnings = listOf("No Archive Warnings Apply"), categories = listOf("Gen"),
            language = "English", wordCount = 1500, chapters = "1/1", isComplete = true, updatedDate = "2026-10-20",
        )
        val id = when {
            localWork != null -> "local:${localWork.id.uuidString}"
            (postedID ?: draftID) != null -> "ao3:${postedID ?: draftID}"
            else -> "local:${UUID.randomUUID().uuidString}"
        }
        return StudioWorkItem(
            id = id,
            localWork = localWork,
            ao3PostedWork = postedID?.let(::summary),
            ao3DraftWork = draftID?.let(::summary),
            ao3DraftDaysLeft = if (draftID != null) 12 else null,
        )
    }

    // region StudioDocumentsImportTests

    /** iOS `importsPlainTextMarkdownAndHTMLIntoStore`. */
    @Test
    fun importsPlainTextMarkdownAndHTMLIntoStore() = runBlocking {
        val txt = import("Salt_Air.txt", "First line & <tag>\nSecond line\n\nSecond paragraph.")
        assertEquals(StudioImportableFormat.PlainText, txt.format)
        assertEquals("Salt Air", txt.work.title)
        assertNull(txt.work.ao3WorkID)
        val loadedTxt = store.loadChapter(txt.work.id, txt.chapter.id)
        assertTrue(loadedTxt.bodyHTML.contains("&amp; &lt;tag&gt;"))
        assertTrue(loadedTxt.bodyHTML.contains("<br>"))
        assertTrue(loadedTxt.chapter.wordCount > 0)

        val markdown = """
            # Slack Water

            The tide had **turned** an *hour* ago.

            > "Wait for the bell."

            - One
            - Two
        """.trimIndent()
        val md = import("draft.md", markdown)
        assertEquals(StudioImportableFormat.Markdown, md.format)
        assertEquals("Slack Water", md.work.title)
        val loadedMD = store.loadChapter(md.work.id, md.chapter.id).bodyHTML
        assertTrue(loadedMD.contains("<strong>turned</strong>"))
        assertTrue(loadedMD.contains("<em>hour</em>"))
        assertTrue(loadedMD.contains("<blockquote>"))
        assertTrue(loadedMD.contains("<ul>"))

        val html = """
            <html><head><title>Spring Tide</title><script>alert(1)</script></head>
            <body><p onclick="evil()">Everyone in the village watched.</p>
            <img src="https://evil.example/pixel.png"><a href="javascript:alert(1)">bad</a></body></html>
        """.trimIndent()
        val imported = import("chapter.html", html)
        assertEquals(StudioImportableFormat.HTML, imported.format)
        assertEquals("Spring Tide", imported.work.title)
        val loadedHTML = store.loadChapter(imported.work.id, imported.chapter.id).bodyHTML
        assertTrue(loadedHTML.contains("Everyone in the village watched."))
        assertFalse(loadedHTML.contains("<script"))
        assertFalse(loadedHTML.contains("<img"))
        assertFalse(loadedHTML.contains("onclick"))
        assertFalse(loadedHTML.contains("javascript:"))

        assertEquals(3, store.listWorks().size)
    }

    /** iOS `rejectsUnsupportedFormatsAndBinaryDisguisedAsText`. */
    @Test
    fun rejectsUnsupportedFormatsAndBinaryDisguisedAsText() = runBlocking {
        val zipMagic = byteArrayOf(0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00)
        val rejected = listOf(
            "book.epub" to zipMagic,
            "archive.zip" to zipMagic,
            "story.pdf" to "%PDF-1.7\n1 0 obj".toByteArray(),
            "notes.rtf" to "{\\rtf1\\ansi Hello}".toByteArray(),
            "data.json" to "{\"hello\":\"world\"}".toByteArray(),
            "noextension" to "Just plain text without an extension".toByteArray(),
            "disguised.txt" to zipMagic,
            "binary.md" to byteArrayOf(0x48, 0x65, 0x00, 0x6C, 0x6F),
        )
        for ((name, data) in rejected) {
            try {
                import(name, data)
                fail("$name should have been refused")
            } catch (_: StudioDocumentImportError) {
            }
        }
        for ((name, text) in listOf("empty.txt" to "   \n\n  ", "scripts.html" to "<script>alert('x')</script>")) {
            try {
                import(name, text)
                fail("$name should have been refused")
            } catch (error: StudioDocumentImportError) {
                assertEquals(StudioDocumentImportError.EmptyDocument, error)
            }
        }
        assertTrue(store.listWorks().isEmpty())

        val allowed = StudioDocumentImporter.OPEN_MIME_TYPES.toList()
        assertTrue(allowed.contains("text/plain"))
        assertTrue(allowed.contains("text/html"))
        assertFalse(allowed.contains("application/pdf"))
        assertTrue(allowed.contains("application/vnd.openxmlformats-officedocument.wordprocessingml.document"))
    }

    /** iOS `windows1252SmartQuotesDecodeAndRemoteImagesStayOut`. */
    @Test
    fun windows1252SmartQuotesDecodeAndRemoteImagesStayOut() {
        val text = StudioDocumentImporter.decodeText(byteArrayOf(0x93.toByte(), 0x48, 0x69, 0x94.toByte()))
        assertTrue(text.contains("\u201C"))
        assertTrue(text.contains("Hi"))
        assertTrue(text.contains("\u201D"))
        assertFalse(text.contains("\u0093"))

        val html = "<html><head><title>T</title></head><body><p>Hello</p>" +
            "<div style=\"background-image:url(https://evil.example/a.png)\">x</div>" +
            "<img src=\"https://evil.example/b.png\" alt=\"pic\"></body></html>"
        val converted = StudioDocumentImporter.convertToHTML(html, StudioImportableFormat.HTML, "T")
        assertTrue(converted.second.contains("Hello"))
        assertFalse(converted.second.contains("evil.example", ignoreCase = true))

        val rendered = StudioDocumentImporter.convertToHTML("See ![cover](https://evil.example/a.png) please.",
            StudioImportableFormat.Markdown, "Note")
        assertTrue(rendered.second.contains("cover"))
        assertFalse(rendered.second.contains("evil.example", ignoreCase = true))
    }

    /** Android: the size cap for text (iOS `fileTooLarge` from `detectFormat`), reported or read. */
    @Test
    fun anOversizedTextFileIsRefusedBeforeAnythingIsCreated() = runBlocking {
        val big = ByteArray(StudioDocumentImporter.MAX_FILE_BYTES + 1) { 'a'.code.toByte() }
        for (reported in listOf<Long?>(big.size.toLong(), null)) {
            try {
                StudioDocumentImporter.importFile("big.txt", ByteArrayInputStream(big), reported, store)
                fail("an oversized file should have been refused")
            } catch (error: StudioDocumentImportError.FileTooLarge) {
                assertEquals("This file is too large to import as a single chapter.", error.message)
            }
        }
        assertTrue(store.listWorks().isEmpty())
    }

    // endregion

    // region StudioRecentlyDeletedAndWorkFilesTests

    /** iOS `recentlyDeletedSupportsRestoreDeleteNowAnd30DayPurge`. */
    @Test
    fun recentlyDeletedSupportsRestoreDeleteNowAnd30DayPurge() = runBlocking {
        val workA = store.createWork("Keep Me")
        val chapterA = store.addChapter(workA.id, "Chapter One")
        store.saveChapter(workA.id, chapterA, "<p>Hello</p>")
        val workB = store.createWork("Delete Immediately")
        val workC = store.createWork("Expire After Thirty Days")

        store.deleteWork(workA.id)
        store.deleteWork(workB.id)
        store.deleteWork(workC.id)
        assertEquals(3, store.listRecentlyDeleted().size)

        val deletedAt = clock
        assertEquals(30, StudioRecentlyDeletedHelper.daysRemaining(deletedAt, deletedAt))
        assertFalse(StudioRecentlyDeletedHelper.isUrgent(deletedAt, deletedAt))

        assertEquals("Keep Me", store.restoreWork(workA.id).title)
        assertEquals(listOf(workA.id), store.listWorks().map { it.id })

        store.deleteNow(workB.id)
        assertEquals(listOf(workC.id), store.listRecentlyDeleted().map { it.id })

        // Day 29: still kept, marked urgent (1 day left).
        advance(29.0)
        assertEquals(1, StudioRecentlyDeletedHelper.daysRemaining(deletedAt, clock))
        assertTrue(StudioRecentlyDeletedHelper.isUrgent(deletedAt, clock))
        assertEquals("1 day left", StudioRecentlyDeletedHelper.countdownText(deletedAt, clock))
        assertTrue(store.emptyRecentlyDeleted().isEmpty())

        // Past 30 days: purged by the sweep.
        advance(2.0)
        assertEquals(listOf(workC.id), store.emptyRecentlyDeleted().map { it.id })
        assertTrue(store.listRecentlyDeleted().isEmpty())
    }

    /** Android: the bin's other labels (iOS `StudioRecentlyDeletedHelper`). */
    @Test
    fun recentlyDeletedLabels() {
        val deletedAt = Instant.ofEpochSecond(1_760_000_000)
        assertEquals("30 days left", StudioRecentlyDeletedHelper.countdownText(deletedAt, deletedAt))
        assertEquals("Expires today", StudioRecentlyDeletedHelper.countdownText(deletedAt, deletedAt.plus(Duration.ofDays(31))))
        assertEquals("Kept until restored or deleted",
            StudioRecentlyDeletedHelper.countdownText(WritingDocumentStore.DISTANT_FUTURE, deletedAt))
        assertNull(StudioRecentlyDeletedHelper.daysRemaining(WritingDocumentStore.DISTANT_FUTURE, deletedAt))
        assertTrue(StudioRecentlyDeletedHelper.isUrgent(deletedAt, deletedAt.plus(Duration.ofDays(23))))
        assertFalse(StudioRecentlyDeletedHelper.isUrgent(deletedAt, deletedAt.plus(Duration.ofDays(22))))
        assertEquals("Empty · kept for 30 days", StudioRecentlyDeletedHelper.rowSubtitle(0))
        assertEquals("1 document · kept for 30 days", StudioRecentlyDeletedHelper.rowSubtitle(1))
        assertEquals("2 documents · kept for 30 days", StudioRecentlyDeletedHelper.rowSubtitle(2))
    }

    /** iOS `workFilesChapterRenameDuplicateMoveAndDelete`. */
    @Test
    fun workFilesChapterRenameDuplicateMoveAndDelete() = runBlocking {
        val work = store.createWork("Tide")
        val ch1 = store.addChapter(work.id, "Low Water")
        val ch2 = store.addChapter(work.id, "The Bar")
        store.saveChapter(work.id, ch1, "<p>First chapter body</p>")

        assertEquals("Spring Tide", StudioWorkFilesLogic.renameChapter(store, work.id, ch2.id, "Spring Tide").title)

        val duplicated = StudioWorkFilesLogic.duplicateChapter(store, work.id, ch1.id)
        assertEquals("Low Water Copy", duplicated.title)
        assertEquals(WritingChapterStatus.LOCAL, duplicated.status)
        assertNull(duplicated.ao3ChapterID)
        assertEquals(listOf(ch1.id, duplicated.id, ch2.id), store.listChapters(work.id).map { it.id })

        StudioWorkFilesLogic.moveChapter(store, work.id, ch2.id, StudioWorkFilesLogic.MoveDirection.Up)
        assertEquals(listOf(ch1.id, ch2.id, duplicated.id), store.listChapters(work.id).map { it.id })

        StudioWorkFilesLogic.deleteChapter(store, work.id, duplicated.id)
        assertEquals(listOf(ch1.id, ch2.id), store.listChapters(work.id).map { it.id })
        assertEquals(listOf(duplicated.id), store.listRecentlyDeleted().map { it.id })

        // Merging AO3 chapters with an unlinked local and a planned chapter.
        val merged = StudioWorkFilesLogic.mergeChapters(
            localWorkID = work.id,
            localChapters = store.listChapters(work.id),
            ao3WorkID = 777,
            ao3Chapters = listOf(AO3ChapterRef(90, 1, "Chapter 1", "2026-09-03")),
            isAO3DraftWork = false,
        )
        assertEquals(3, merged.size)
        assertEquals(StudioChapterBadgeStatus.Posted, merged[0].badge)
        assertEquals(StudioChapterBadgeStatus.OnDevice, merged[1].badge)
        assertEquals(StudioChapterBadgeStatus.Planned, merged[2].badge)
        // AO3's default "Chapter 1" title is dropped, so the row reads "1. Untitled".
        assertEquals("1. Untitled", merged[0].displayTitle)
    }

    /** Android: move limits, the draft-only row, the row lines and the story-note line (iOS `StudioWorkFilesLogic`). */
    @Test
    fun workFilesRowsAndLines() {
        Locale.setDefault(Locale.US)
        val now = Instant.parse("2026-10-25T12:00:00Z")
        val draftOnly = StudioWorkFilesLogic.mergeChapters(null, emptyList(), 55, emptyList(), isAO3DraftWork = true,
            ao3DraftWordCount = 1200, ao3DraftDateText = "2026-10-20")
        assertEquals(1, draftOnly.size)
        assertEquals("1. Draft", draftOnly[0].displayTitle)
        assertEquals("1,200 words · edited Oct 20", draftOnly[0].metaLine(now, ZoneOffset.UTC, Locale.US))
        assertFalse(draftOnly[0].canEditLocally)

        val linked = StudioWorkFilesLogic.mergeChapters(null, emptyList(), 55,
            listOf(AO3ChapterRef(1, 1, "Opening", "2026-09-03"), AO3ChapterRef(2, 2, "", "")), isAO3DraftWork = true)
        assertEquals(StudioChapterBadgeStatus.Posted, linked[0].badge)
        assertEquals("Sep 3", linked[0].metaLine(now, ZoneOffset.UTC, Locale.US))
        assertEquals(StudioChapterBadgeStatus.AO3Draft, linked[1].badge)
        assertEquals("Ready to edit", linked[1].metaLine(now, ZoneOffset.UTC, Locale.US))

        val note = WritingStoryNote(UUID.randomUUID(), WritingStoryNoteKind.CHARACTER, "Ines", "  Builds  boats ", true,
            now, "test-device")
        assertEquals("Character · 2 words · Pinned · Device", StudioWorkFilesLogic.storyNoteMetaLine(note, "Device"))
        assertEquals("Note", StudioWorkFilesLogic.storyNoteKindTitle(WritingStoryNoteKind.OTHER))

        assertEquals("Summary, tags, rating, notes · as posted Oct 20",
            StudioWorkFilesLogic.workDetailsSubtitle("2026-10-20", false, now, ZoneOffset.UTC, Locale.US))
        assertEquals("Summary, tags, rating, notes · AO3 draft", StudioWorkFilesLogic.workDetailsSubtitle(null, true))
        assertEquals("Summary, tags, rating, notes", StudioWorkFilesLogic.workDetailsSubtitle("  ", false))
    }

    @Test
    fun moveLimitsFollowTheChapterOrder() = runBlocking {
        val work = store.createWork("Order")
        val first = store.addChapter(work.id, "A")
        val second = store.addChapter(work.id, "B")
        val chapters = store.listChapters(work.id)
        assertFalse(StudioWorkFilesLogic.canMove(first.id, StudioWorkFilesLogic.MoveDirection.Up, chapters))
        assertTrue(StudioWorkFilesLogic.canMove(first.id, StudioWorkFilesLogic.MoveDirection.Down, chapters))
        assertFalse(StudioWorkFilesLogic.canMove(second.id, StudioWorkFilesLogic.MoveDirection.Down, chapters))
        assertFalse(StudioWorkFilesLogic.canMove(UUID.randomUUID(), StudioWorkFilesLogic.MoveDirection.Up, chapters))
        // Moving the first chapter up leaves the order alone.
        val unchanged = StudioWorkFilesLogic.moveChapter(store, work.id, first.id, StudioWorkFilesLogic.MoveDirection.Up)
        assertEquals(listOf(first.id, second.id), unchanged.chapterOrder)
    }

    @Test
    fun storageSummaryCountsVisibleFilesOnly() {
        val folder = Files.createDirectories(root.resolve("measure"))
        Files.write(folder.resolve("a.html"), ByteArray(1500))
        Files.createDirectories(folder.resolve("sub"))
        Files.write(folder.resolve("sub/b.json"), ByteArray(500))
        Files.write(folder.resolve(".hidden"), ByteArray(9000))
        val summary = StudioStorageSummary.measure(folder, documentCount = 2)
        assertEquals(2000L, summary.byteCount)
        assertEquals("2 documents · 2 KB on this device.", summary.summaryText("device"))
        assertEquals("1 document · 0 bytes on this device.", StudioStorageSummary(1, 0).summaryText("device"))
        assertEquals(0L, StudioStorageSummary.measure(root.resolve("missing"), 0).byteCount)
    }

    // endregion

    // region StudioAddChapterPlannerTests

    /** iOS `postedWithoutLocalOpensAO3WhenSignedIn`. */
    @Test
    fun postedWithoutLocalOpensAO3WhenSignedIn() {
        val item = makeSelectWork("Posted", postedID = 4)
        assertEquals(StudioAddChapterTarget.AO3NewChapter(4), StudioAddChapterPlanner.target(item, true, null))
    }

    /** iOS `signedOutPostedCreatesALocalCopy`. */
    @Test
    fun signedOutPostedCreatesALocalCopy() {
        val item = makeSelectWork("Posted", postedID = 4)
        assertEquals(StudioAddChapterTarget.CreateLocal(4, "Posted"), StudioAddChapterPlanner.target(item, false, null))
    }

    /** iOS `existingLocalLinkWinsOverANewFolder`. */
    @Test
    fun existingLocalLinkWinsOverANewFolder() {
        val existing = UUID.randomUUID()
        val item = makeSelectWork("Draft", draftID = 4)
        assertEquals(StudioAddChapterTarget.LocalChapter(existing), StudioAddChapterPlanner.target(item, true, existing))
    }

    /** iOS `localOnTheItemWinsOverAnotherFolder`. */
    @Test
    fun localOnTheItemWinsOverAnotherFolder() {
        val item = makeSelectWork("Both", postedID = 4, hasLocal = true)
        val localID = item.localWork!!.id
        assertEquals(StudioAddChapterTarget.LocalChapter(localID), StudioAddChapterPlanner.target(item, true, UUID.randomUUID()))
    }

    /** iOS `performReusesTheNewestLocalWorkWithTheSameAO3ID`. */
    @Test
    fun performReusesTheNewestLocalWorkWithTheSameAO3ID() = runBlocking {
        store.createWork("Older", 42)
        advance(1.0)
        val newer = store.createWork("Newer", 42)
        val item = makeSelectWork("AO3 Draft", draftID = 42)
        val outcome = StudioAddChapterPlanner.perform(item, true, store, null)
        assertEquals(newer.id, (outcome as? StudioAddChapterOutcome.OpenedLocal)?.workID)
        assertEquals(2, store.listWorks().size)
    }

    /** iOS `performDoesNotCreateALocalWorkForASignedInPostedWork`. */
    @Test
    fun performDoesNotCreateALocalWorkForASignedInPostedWork() = runBlocking {
        val item = makeSelectWork("Posted", postedID = 7)
        val outcome = StudioAddChapterPlanner.perform(item, true, store, 3)
        assertEquals(StudioAddChapterOutcome.OpenAO3(7, "Posted", 3), outcome)
        assertEquals(0, store.listWorks().size)
    }

    /** Android: signed out, a posted work gets a linked manuscript with its first chapter. */
    @Test
    fun performCreatesALinkedManuscriptSignedOut() = runBlocking {
        val item = makeSelectWork("Posted", postedID = 7)
        val outcome = StudioAddChapterPlanner.perform(item, false, store, 3) as StudioAddChapterOutcome.OpenedLocal
        val work = store.openWork(outcome.workID)
        assertEquals(7, work.ao3WorkID)
        assertEquals("Posted", work.title)
        assertEquals(listOf(outcome.chapterID), work.chapterOrder)
    }

    // endregion
}
