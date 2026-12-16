package io.github.cidy02.kudos.writing.store

import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** A clock the test moves by hand (iOS `WritingDocumentClock`). */
internal class WritingDocumentClock(var date: Instant) {
    fun advance(seconds: Long) {
        date = date.plusSeconds(seconds)
    }
}

internal fun <T> withWritingStore(
    deviceID: String? = "device-test",
    body: suspend (WritingDocumentStore, WritingDocumentClock, Path) -> T,
): T {
    val root = Files.createTempDirectory("writing-docs-").resolve("Writing")
    try {
        val clock = WritingDocumentClock(Instant.ofEpochSecond(1_700_000_000))
        val store = WritingDocumentStore(root, deviceID = deviceID, now = { clock.date })
        return runBlocking { body(store, clock, root) }
    } finally {
        root.parent.toFile().deleteRecursively()
    }
}

internal suspend inline fun <reified E : Throwable> assertThrowsSuspending(
    expected: E? = null,
    block: suspend () -> Unit,
) {
    try {
        block()
    } catch (error: Throwable) {
        if (error !is E) throw AssertionError("Expected ${E::class.simpleName}, got $error", error)
        if (expected != null) assertEquals(expected, error)
        return
    }
    fail("Expected ${E::class.simpleName} to be thrown")
}

internal fun utf16Range(needle: String, body: String): Pair<Int, Int> {
    val start = body.indexOf(needle)
    check(start >= 0) { "$needle not in $body" }
    return start to start + needle.length
}

internal fun capture(body: String, needle: String): WritingAnnotationAnchor {
    val (start, end) = utf16Range(needle, body)
    return checkNotNull(WritingAnnotationReanchor.capture(body, start, end))
}

private val WritingDocumentStore.TEN_MINUTES: Long get() = WritingDocumentStore.AUTOMATIC_VERSION_GAP.seconds
private val RETENTION_SECONDS: Long = WritingDocumentStore.RETENTION.seconds

/** iOS KudosTests/WritingDocumentStoreTests.swift `WritingDocumentStoreTests`, case for case. */
class WritingDocumentStoreTests {
    @Test fun recordsRoundTrip() = withWritingStore { store, _, _ ->
        val work = store.createWork(title = "A Story", ao3WorkID = 42)
        assertEquals(work, store.openWork(work.id))
        assertEquals(listOf(work.id), store.listWorks().map { it.id })
        val renamed = store.renameWork(work.id, title = "Renamed")
        assertEquals("Renamed", renamed.title)
        assertEquals(work.createdAt, renamed.createdAt)
        assertEquals(42, renamed.ao3WorkID)
        assertEquals("device-test", renamed.updatedBy)

        var chapter = store.addChapter(work.id, title = "One")
        val second = store.addChapter(work.id, title = "Two")
        val reordered = store.reorderChapters(work.id, listOf(second.id, chapter.id))
        assertEquals(listOf(second.id, chapter.id), reordered.chapterOrder)
        assertThrowsSuspending<WritingDocumentError>(WritingDocumentError.ChapterOrderMismatch) {
            store.reorderChapters(work.id, listOf(chapter.id))
        }

        chapter = chapter.copy(
            summary = "Sum",
            notesBefore = "Before",
            notesAfter = "After & 世界",
            ao3ChapterID = 7,
            status = WritingChapterStatus.AO3_DRAFT,
        )
        val document = store.saveChapter(work.id, chapter, "<p>Hello <strong>brave</strong> world</p>")
        assertEquals(3, document.chapter.wordCount)
        assertEquals("Sum", document.chapter.summary)
        assertEquals("Before", document.chapter.notesBefore)
        assertEquals("After & 世界", document.chapter.notesAfter)
        assertEquals(7, document.chapter.ao3ChapterID)
        assertEquals(WritingChapterStatus.AO3_DRAFT, document.chapter.status)
        assertEquals(document, store.loadChapter(work.id, chapter.id))
        assertTrue(store.listVersions(work.id, chapter.id).isEmpty())

        val posted = document.chapter.copy(status = WritingChapterStatus.POSTED)
        val postedDocument = store.saveChapter(work.id, posted, document.bodyHTML)
        assertEquals(WritingChapterStatus.POSTED, postedDocument.chapter.status)
        assertEquals(document.chapter.bodySavedAt, postedDocument.chapter.bodySavedAt)
    }

    @Test fun worksWithNoAO3Ids() = withWritingStore { store, _, _ ->
        val work = store.createWork(title = "Offline")
        assertNull(work.ao3WorkID)
        val chapter = store.addChapter(work.id, title = "Local")
        val document = store.saveChapter(work.id, chapter, "<p>Only on this device</p>")
        assertNull(document.chapter.ao3ChapterID)
        assertEquals(WritingChapterStatus.LOCAL, document.chapter.status)
        assertEquals(listOf(WritingChapterStatus.LOCAL), store.listChapters(work.id).map { it.status })
    }

    @Test fun storyNotesRoundTripAndSupplyNames() = withWritingStore { store, _, _ ->
        val work = store.createWork(title = "Notes")
        val allKinds = listOf(
            WritingStoryNoteKind.CHARACTER, WritingStoryNoteKind.PLACE, WritingStoryNoteKind.CANON,
            WritingStoryNoteKind.TIMELINE, WritingStoryNoteKind.OTHER,
        )
        for (kind in allKinds) store.addStoryNote(work.id, kind, name = kind.rawValue, detail = "d", pinned = false)
        assertEquals(allKinds, store.listStoryNotes(work.id).map { it.kind })
        store.addStoryNote(work.id, WritingStoryNoteKind.CHARACTER, name = "Alice", detail = "brave", pinned = true)
        store.addStoryNote(work.id, WritingStoryNoteKind.PLACE, name = "  Baker Street ", detail = "221B", pinned = false)
        val again = store.addStoryNote(work.id, WritingStoryNoteKind.CHARACTER, name = "Alice", detail = "again", pinned = false)
        store.addStoryNote(work.id, WritingStoryNoteKind.OTHER, name = "   ", detail = "blank", pinned = false)
        assertEquals(
            listOf("character", "place", "canon", "timeline", "other", "Alice", "Baker Street"),
            store.storyNoteNames(work.id),
        )
        val alice = store.listStoryNotes(work.id).first { it.name == "Alice" }
        assertTrue(alice.pinned)
        val saved = store.updateStoryNote(work.id, alice.copy(detail = "changed", pinned = false))
        assertEquals("changed", saved.detail)
        assertFalse(saved.pinned)
        assertEquals("device-test", saved.updatedBy)
        store.deleteStoryNote(work.id, alice.id)
        assertTrue(store.storyNoteNames(work.id).contains("Alice"))
        store.deleteStoryNote(work.id, again.id)
        assertFalse(store.storyNoteNames(work.id).contains("Alice"))
    }

    @Test fun annotationsRoundTrip() = withWritingStore { store, _, _ ->
        val work = store.createWork(title = "Margin")
        val chapter = store.addChapter(work.id)
        val body = "The quick brown fox jumps."
        store.saveChapter(work.id, chapter, body)
        val anchor = capture(body, "brown fox")
        val note = store.addAnnotation(work.id, chapter.id, anchor, text = "check this", kind = WritingAnnotationKind.NOTE)
        val marker = store.addAnnotation(
            work.id, chapter.id,
            WritingAnnotationAnchor(quote = "quick", prefix = "The ", suffix = " brown", utf16Offset = 4),
            text = "to come", kind = WritingAnnotationKind.TK,
        )
        val longPrefix = "a".repeat(40)
        val clamped = store.addAnnotation(
            work.id, chapter.id,
            WritingAnnotationAnchor(quote = "fox", prefix = longPrefix, suffix = longPrefix, utf16Offset = 1),
            text = "edges", kind = WritingAnnotationKind.NOTE,
        )
        assertEquals(WritingAnnotationReanchor.CONTEXT_LIMIT, clamped.prefix.length)
        assertEquals(WritingAnnotationReanchor.CONTEXT_LIMIT, clamped.suffix.length)
        val edited = note.copy(resolvedAt = Instant.ofEpochSecond(1_700_000_100), text = "checked")
        val resolved = store.updateAnnotation(work.id, edited)
        assertEquals(edited.resolvedAt, resolved.resolvedAt)
        assertEquals("checked", resolved.text)
        assertEquals(WritingAnnotationKind.NOTE, resolved.kind)
        assertEquals(WritingAnnotationKind.TK, marker.kind)
        assertEquals(
            listOf(resolved.id, marker.id, clamped.id),
            store.listAnnotations(work.id, chapter.id).map { it.id },
        )
        val loaded = store.loadChapter(work.id, chapter.id)
        assertFalse(loaded.bodyHTML.contains("checked"))
        assertFalse(loaded.bodyHTML.contains("to come"))
        store.deleteAnnotation(work.id, marker.id)
        assertEquals(listOf(resolved.id, clamped.id), store.listAnnotations(work.id).map { it.id })
    }

    @Test fun anInterruptedWriteNeverReplacesGoodData() = withWritingStore { store, _, root ->
        val work = store.createWork(title = "Good")
        val chapter = store.addChapter(work.id, title = "Ch")
        val saved = store.saveChapter(work.id, chapter, "<p>Good body</p>")
        val workDirectory = WritingDocumentPaths.workDirectory(root, work.id)
        val workFile = WritingDocumentPaths.workFile(workDirectory)
        val bodyFile = WritingDocumentPaths.bodyFile(WritingDocumentPaths.chapterDirectory(workDirectory, chapter.id))
        Files.writeString(WritingDocumentPaths.temporaryFile(workFile), """{"title":"Bad"}""")
        Files.writeString(WritingDocumentPaths.temporaryFile(bodyFile), "bad body")
        assertEquals("Good", store.openWork(work.id).title)
        assertEquals(saved.bodyHTML, store.loadChapter(work.id, chapter.id).bodyHTML)

        Files.delete(workFile)
        assertThrowsSuspending<WritingDocumentError>(WritingDocumentError.WorkNotFound(work.id)) {
            store.openWork(work.id)
        }
        assertFalse(Files.exists(workFile))
    }

    @Test fun aMissingOrderEntryDoesNotDropTheChapter() = withWritingStore { store, _, root ->
        val work = store.createWork(title = "Heal")
        val chapter = store.addChapter(work.id, title = "Kept")
        val file = WritingDocumentPaths.workFile(WritingDocumentPaths.workDirectory(root, work.id))
        val stored = WritingDocumentIO.readJSON(WritingWork.serializer(), file)
        WritingDocumentIO.writeJSON(WritingWork.serializer(), stored.copy(chapterOrder = emptyList()), file)
        assertEquals(listOf(chapter.id), store.listChapters(work.id).map { it.id })
    }

    @Test fun recentlyDeletedRetainsAndRestores() = withWritingStore { store, clock, _ ->
        val work = store.createWork(title = "Bin")
        val first = store.addChapter(work.id, title = "A")
        val middle = store.addChapter(work.id, title = "B")
        val last = store.addChapter(work.id, title = "C")
        val note = store.addStoryNote(work.id, WritingStoryNoteKind.PLACE, "Baker Street", "221B", pinned = true)

        store.deleteChapter(work.id, middle.id)
        assertEquals(listOf(first.id, last.id), store.listChapters(work.id).map { it.id })
        assertEquals(listOf(middle.id), store.listRecentlyDeleted().map { it.id })
        assertEquals("B", store.restoreChapter(middle.id).title)
        assertEquals(listOf("A", "B", "C"), store.listChapters(work.id).map { it.title })

        store.deleteWork(work.id)
        assertTrue(store.listWorks().isEmpty())
        assertThrowsSuspending<WritingDocumentError>(WritingDocumentError.WorkNotFound(work.id)) {
            store.openWork(work.id)
        }
        assertEquals("Bin", store.restoreWork(work.id).title)
        assertEquals(listOf("A", "B", "C"), store.listChapters(work.id).map { it.title })
        assertEquals(listOf(note), store.listStoryNotes(work.id))

        store.deleteChapter(work.id, middle.id)
        clock.advance(RETENTION_SECONDS)
        assertTrue(store.emptyRecentlyDeleted().isEmpty())
        clock.advance(1)
        assertEquals(listOf(middle.id), store.emptyRecentlyDeleted().map { it.id })
        assertEquals(listOf(work.id), store.listWorks().map { it.id })
        assertThrowsSuspending<WritingDocumentError>(WritingDocumentError.NotInRecentlyDeleted(middle.id)) {
            store.restoreChapter(middle.id)
        }

        store.deleteWork(work.id)
        store.deleteNow(work.id)
        assertTrue(store.listRecentlyDeleted().isEmpty())
        assertThrowsSuspending<WritingDocumentError>(WritingDocumentError.NotInRecentlyDeleted(work.id)) {
            store.deleteNow(work.id)
        }
    }

    @Test fun versionsFollowTheTenMinuteRule() = withWritingStore { store, clock, _ ->
        val work = store.createWork(title = "Versions")
        var document = store.saveChapter(work.id, store.addChapter(work.id, title = "Ch"), "one")
        val chapterID = document.chapter.id
        clock.advance(5 * 60)
        document = store.saveChapter(work.id, document.chapter, "two")
        assertTrue(store.listVersions(work.id, chapterID).isEmpty())

        clock.advance(store.TEN_MINUTES)
        val retitled = store.saveChapter(work.id, document.chapter.copy(title = "Retitled"), "two")
        assertTrue(store.listVersions(work.id, chapterID).isEmpty())
        assertEquals(document.chapter.bodySavedAt, retitled.chapter.bodySavedAt)

        clock.advance(1)
        document = store.saveChapter(work.id, retitled.chapter, "three")
        val versions = store.listVersions(work.id, chapterID)
        assertEquals(listOf(WritingVersionCause.AUTOMATIC), versions.map { it.cause })
        assertEquals("two", store.versionBody(work.id, chapterID, versions[0].id))
        assertEquals("three", document.bodyHTML)
    }
}

/** iOS KudosTests/WritingDocumentStoreTests.swift `WritingDocumentPolicyTests`, case for case. */
class WritingDocumentPolicyTests {
    @Test fun destructiveSnapshotsStayOutsideTheAutomaticCap() = withWritingStore { store, clock, _ ->
        val work = store.createWork(title = "Cap")
        var document = store.saveChapter(work.id, store.addChapter(work.id), "v0")
        val chapterID = document.chapter.id
        for (index in 1..21) {
            clock.advance(store.TEN_MINUTES)
            document = store.saveChapter(work.id, document.chapter, "v$index")
        }
        val beforeDestructive = document.bodyHTML
        val replaced = store.saveChapter(work.id, document.chapter, "replaced", WritingChapterSaveKind.DESTRUCTIVE)
        clock.advance(store.TEN_MINUTES)
        var latest = replaced
        for (index in 1..3) {
            latest = store.saveChapter(work.id, latest.chapter, "after-$index")
            clock.advance(store.TEN_MINUTES)
        }
        assertEquals("after-3", latest.bodyHTML)
        val versions = store.listVersions(work.id, chapterID)
        val automatic = versions.filter { it.cause == WritingVersionCause.AUTOMATIC }
        val destructive = versions.filter { it.cause == WritingVersionCause.DESTRUCTIVE }
        assertEquals(WritingDocumentStore.RETAINED_AUTOMATIC_VERSIONS, automatic.size)
        assertEquals(1, destructive.size)
        assertEquals(beforeDestructive, store.versionBody(work.id, chapterID, destructive[0].id))
    }

    @Test fun restoringAVersionKeepsTheTextItReplaces() = withWritingStore { store, clock, _ ->
        val work = store.createWork(title = "Restore")
        var document = store.saveChapter(work.id, store.addChapter(work.id), "first")
        clock.advance(store.TEN_MINUTES)
        document = store.saveChapter(work.id, document.chapter, "second")
        val previous = store.listVersions(work.id, document.chapter.id).first()
        val restored = store.restoreVersion(work.id, document.chapter.id, previous.id)
        assertEquals("first", restored.bodyHTML)
        val destructive = store.listVersions(work.id, document.chapter.id)
            .first { it.cause == WritingVersionCause.DESTRUCTIVE }
        assertEquals("second", store.versionBody(work.id, document.chapter.id, destructive.id))
    }

    @Test fun destructiveSnapshotsExpireAndAutomaticOnesDoNot() = withWritingStore { store, clock, _ ->
        val work = store.createWork(title = "Age")
        var document = store.saveChapter(work.id, store.addChapter(work.id), "body")
        document = store.saveChapter(work.id, document.chapter, "mid", WritingChapterSaveKind.DESTRUCTIVE)
        clock.advance(store.TEN_MINUTES)
        val automaticAt = clock.date
        document = store.saveChapter(work.id, document.chapter, "later")
        clock.date = automaticAt.plusSeconds(RETENTION_SECONDS + 1)
        store.emptyRecentlyDeleted()
        val versions = store.listVersions(work.id, document.chapter.id)
        assertEquals(listOf(WritingVersionCause.AUTOMATIC), versions.map { it.cause })
        assertEquals("mid", store.versionBody(work.id, document.chapter.id, versions[0].id))
    }

    @Test fun theStoreSavesAReanchoredNoteAndLeavesALostOne() = withWritingStore { store, _, _ ->
        val work = store.createWork(title = "Anchor")
        val chapter = store.addChapter(work.id)
        val body = "The quick brown fox jumps over the lazy dog."
        store.saveChapter(work.id, chapter, body)
        val note = store.addAnnotation(work.id, chapter.id, capture(body, "brown fox"), "private", WritingAnnotationKind.NOTE)
        val other = store.addChapter(work.id, title = "Other")
        val otherNote = store.addAnnotation(
            work.id, other.id,
            WritingAnnotationAnchor(quote = "other", prefix = "", suffix = "", utf16Offset = 0),
            "stays", WritingAnnotationKind.NOTE,
        )
        val placed = store.reanchorAnnotations(work.id, chapter.id, "INTRO $body")
        assertTrue(placed.lost.isEmpty())
        assertEquals(listOf(note.id), placed.placed.map { it.id })
        assertNotEquals(note.utf16Offset, placed.placed[0].utf16Offset)
        assertEquals(placed.placed[0].utf16Offset, store.listAnnotations(work.id, chapter.id).first().utf16Offset)

        val lost = store.reanchorAnnotations(work.id, chapter.id, "The quick cat jumps over the lazy dog.")
        assertTrue(lost.placed.isEmpty())
        assertEquals(listOf(note.id), lost.lost.map { it.id })
        assertEquals(placed.placed[0].quote, store.listAnnotations(work.id, chapter.id).first().quote)
        assertEquals(listOf(otherNote), store.listAnnotations(work.id, other.id))
    }

    @Test fun concurrentCallsStayConsistent() = withWritingStore { store, _, root ->
        coroutineScope {
            val count = 24
            val workIDs = (0 until count).map { index ->
                async(Dispatchers.Default) { store.createWork("Work $index").id }
            }.awaitAll()
            assertEquals(count, workIDs.toSet().size)
            assertEquals(count, store.listWorks().size)

            val work = store.createWork("Chapters")
            val chapterIDs = (0 until count).map { index ->
                async(Dispatchers.Default) { store.addChapter(work.id, "C$index").id }
            }.awaitAll()
            val opened = store.openWork(work.id)
            assertEquals(count, opened.chapterOrder.size)
            assertEquals(chapterIDs.toSet(), opened.chapterOrder.toSet())

            val bodies = (0 until 12).map { "complete-body-$it" }
            val target = chapterIDs[0]
            bodies.map { body ->
                async(Dispatchers.Default) {
                    val current = store.loadChapter(work.id, target)
                    store.saveChapter(work.id, current.chapter, body)
                }
            }.awaitAll()
            assertTrue(bodies.contains(store.loadChapter(work.id, target).bodyHTML))
            val temporary = Files.walk(root).use { paths -> paths.anyMatch { it.fileName.toString().endsWith(".tmp") } }
            assertFalse(temporary)
        }
    }

    @Test fun theInstallDeviceIdIsReused() {
        val root = Files.createTempDirectory("writing-docs-").resolve("Writing")
        try {
            val clock = Instant.ofEpochSecond(1_700_000_000)
            runBlocking {
                val created = WritingDocumentStore(root, now = { clock }).createWork("One")
                val again = WritingDocumentStore(root, now = { clock }).createWork("Two")
                assertEquals(created.updatedBy, again.updatedBy)
                assertTrue(created.updatedBy.isNotEmpty())
                assertEquals(created.updatedBy, Files.readString(WritingDocumentPaths.deviceID(root)))
                // Android addition: the id is spelled as Swift's uuidString, upper-case.
                assertNotNull(WritingDocumentPaths.parseUUID(created.updatedBy))
                assertEquals(created.updatedBy.uppercase(), created.updatedBy)
            }
        } finally {
            root.parent.toFile().deleteRecursively()
        }
    }
}

/** iOS KudosTests/BetaPlacementAndStoreTests.swift, the store half of `storePersistsBetaCopies…`. */
class WritingDocumentBetaStoreTests {
    @Test fun storePersistsBetaCopiesSnapshotsUnchangedBodyAndLinksCommentNotes() = withWritingStore(
        deviceID = "test-device",
    ) { store, clock, _ ->
        clock.date = Instant.ofEpochSecond(1_763_650_800)
        val work = store.createWork("What the Tide Keeps")
        val chapter = store.addChapter(work.id, "Slack Water")
        val bodyHTML = "<p>Ines counted the ribs because the number would not stay still.</p>"
        store.saveChapter(work.id, chapter, bodyHTML)

        var larkCopy = store.recordBetaCopy(work.id, chapter.id, "Lark", BetaCopyFormat.DOCX, bodyHTML)
        clock.advance(120)
        store.recordBetaCopy(work.id, chapter.id, " nightjar\n", BetaCopyFormat.PDF, bodyHTML)

        val listed = store.listBetaCopies(work.id, chapter.id)
        assertEquals(listOf("nightjar", "Lark"), listed.map { it.betaName })
        assertEquals(listOf(BetaCopyStatus.WAITING, BetaCopyStatus.WAITING), listed.map { it.status })
        assertEquals(listOf("nightjar", "Lark"), store.recentBetaNames(preferringWorkID = work.id))

        assertTrue(store.listVersions(work.id, chapter.id).isEmpty())
        val snap = store.snapshotChapterVersion(work.id, chapter.id)
        assertEquals(WritingVersionCause.DESTRUCTIVE, snap.cause)
        assertEquals(1, store.listVersions(work.id, chapter.id).size)
        assertEquals(bodyHTML, store.versionBody(work.id, chapter.id, snap.id))

        // The comment-to-note link; BetaComparisonEngine (which finds this anchor on iOS) is not ported here.
        var commentItem = BetaCommentItem(
            sourceCommentID = "0",
            author = "Lark",
            quote = "the number would not stay still",
            text = "Keep this line.",
            paragraphIndex = 0,
            characterOffsetUTF16 = 33,
        )
        val createdNote = store.addAnnotation(
            work.id, chapter.id, capture(bodyHTML, "the number would not stay still"),
            commentItem.annotationNoteText, WritingAnnotationKind.NOTE,
        )
        assertEquals("Lark: Keep this line.", createdNote.text)
        commentItem = commentItem.copy(annotationID = createdNote.id)

        larkCopy = larkCopy.copy(returnedAt = clock.date, comments = listOf(commentItem)).refreshedStatusFromItems()
        assertEquals(BetaCopyStatus.CAME_BACK, larkCopy.status)
        val savedResolved = store.updateAnnotation(work.id, createdNote.copy(resolvedAt = clock.date))
        assertNotNull(savedResolved.resolvedAt)

        larkCopy = larkCopy.copy(comments = listOf(commentItem.copy(isDone = true))).refreshedStatusFromItems()
        assertEquals(BetaCopyStatus.REVIEWED, larkCopy.status)
        val persisted = store.updateBetaCopy(work.id, chapter.id, larkCopy)
        assertEquals(BetaCopyStatus.REVIEWED, persisted.status)
        assertEquals(persisted, store.listBetaCopies(work.id, chapter.id).first { it.id == persisted.id })

        store.deleteBetaCopy(work.id, chapter.id, persisted.id)
        assertEquals(listOf("nightjar"), store.listBetaCopies(work.id, chapter.id).map { it.betaName })
        assertThrowsSuspending<WritingDocumentError.Corrupt> {
            store.updateBetaCopy(work.id, chapter.id, persisted)
        }
    }

    @Test fun recentBetaNamesPreferTheGivenWorkOnATieAndSkipDeletedWorks() = withWritingStore { store, clock, _ ->
        val first = store.createWork("First")
        val firstChapter = store.addChapter(first.id)
        val second = store.createWork("Second")
        val secondChapter = store.addChapter(second.id)
        store.recordBetaCopy(first.id, firstChapter.id, "Wren", BetaCopyFormat.DOCX, "<p>a</p>")
        store.recordBetaCopy(second.id, secondChapter.id, "Avocet", BetaCopyFormat.DOCX, "<p>b</p>")
        assertEquals(listOf("Avocet", "Wren"), store.recentBetaNames())
        assertEquals(listOf("Wren", "Avocet"), store.recentBetaNames(preferringWorkID = first.id))

        clock.advance(60)
        store.recordBetaCopy(second.id, secondChapter.id, "wren", BetaCopyFormat.PDF, "<p>b</p>")
        assertEquals(listOf("wren", "Avocet"), store.recentBetaNames())

        store.deleteWork(second.id)
        assertEquals(listOf("Wren"), store.recentBetaNames())
    }
}
