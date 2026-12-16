package io.github.cidy02.kudos.writing.store

import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.util.UUID
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The on-disk format is iOS's, so a manuscript folder moves between platforms with no conversion.
 *
 * The fixtures in `src/test/resources/writing/ios-store/` are invented content laid out the way
 * Swift's `JSONEncoder` with `[.prettyPrinted, .sortedKeys]` and the iOS ISO-8601 date strategy
 * writes them (two-space indent, `"key" : value`, escaped `/`, upper-case ids, millisecond UTC
 * dates, empty arrays as `[` blank line `]`, no trailing newline).
 */
class WritingDocumentFormatTests {
    private val workID = UUID.fromString("6F1C2A3B-4D5E-4F60-8172-93A4B5C6D7E8")
    private val chapterID = UUID.fromString("1A2B3C4D-5E6F-4A7B-8C9D-0E1F2A3B4C5D")
    private val deletedChapterID = UUID.fromString("2B3C4D5E-6F70-4B8C-9DAE-1F2A3B4C5D6E")
    private val versionID = UUID.fromString("3C4D5E6F-7081-4C9D-AEBF-2A3B4C5D6E7F")
    private val iosDevice = "0D9E8F7A-6B5C-4D3E-A2F1-0E9D8C7B6A59"

    private fun fixture(name: String): String =
        checkNotNull(javaClass.getResourceAsStream("/writing/ios-store/$name")) { "missing fixture $name" }
            .use { String(it.readBytes(), Charsets.UTF_8) }

    private fun <T> assertRoundTrips(serializer: KSerializer<T>, name: String): T {
        val text = fixture(name)
        val value = WritingDocumentIO.decode(serializer, text)
        assertEquals("$name re-encoded", text, WritingDocumentIO.encode(serializer, value))
        return value
    }

    @Test fun everyIOSRecordReadsAndWritesBackByteForByte() {
        val work = assertRoundTrips(WritingWork.serializer(), "work.json")
        assertEquals(workID, work.id)
        assertEquals("Lamp/Harbour: a \"night\" log", work.title)
        assertEquals(123456, work.ao3WorkID)
        assertEquals(Instant.parse("2026-03-02T18:45:12.345Z"), work.updatedAt)
        assertEquals(listOf(chapterID), work.chapterOrder)

        val chapter = assertRoundTrips(WritingChapter.serializer(), "chapter.json")
        assertEquals(WritingChapterStatus.POSTED, chapter.status)
        assertEquals("Merci à ma bêta 🌊", chapter.notesBefore)
        assertEquals("Night one.\tTab.", chapter.summary)
        assertEquals(987654, chapter.ao3ChapterID)

        val deleted = assertRoundTrips(WritingChapter.serializer(), "deleted-chapter.json")
        assertNull(deleted.ao3ChapterID)
        assertEquals(WritingChapterStatus.LOCAL, deleted.status)

        val notes = assertRoundTrips(WritingStoryNotesFile.serializer(), "storyNotes.json").notes
        assertEquals("Maren Ødegård", notes.single().name)
        assertEquals("Keeps the lamp.\nHates fog.", notes.single().detail)
        assertEquals(WritingStoryNoteKind.CHARACTER, notes.single().kind)

        val annotations = assertRoundTrips(WritingAnnotationsFile.serializer(), "annotations.json").annotations
        assertEquals(listOf(WritingAnnotationKind.NOTE, WritingAnnotationKind.TK), annotations.map { it.kind })
        assertEquals(listOf(null, Instant.parse("2026-03-02T18:40:00.500Z")), annotations.map { it.resolvedAt })
        assertEquals("<em>slowly</em>", annotations[0].quote)

        assertTrue(assertRoundTrips(WritingAnnotationsFile.serializer(), "empty-annotations.json").annotations.isEmpty())

        val version = assertRoundTrips(WritingChapterVersion.serializer(), "version.json")
        assertEquals(WritingVersionCause.AUTOMATIC, version.cause)

        val marker = assertRoundTrips(WritingDeletionMarker.serializer(), "deletion.json")
        assertEquals(workID, marker.workID)
        assertEquals(1, marker.chapterIndex)

        val copy = assertRoundTrips(WritingChapterBetasFile.serializer(), "betas.json").copies.single()
        assertEquals(BetaCopyStatus.CAME_BACK, copy.status)
        assertEquals(BetaCopyFormat.DOCX, copy.format)
        assertTrue(copy.hasSnapshottedBeforeAccept)
        assertEquals("twice", copy.suggestions.single().insertedText)
        assertEquals(BetaSuggestionState.PENDING, copy.suggestions.single().state)
        assertEquals("0", copy.comments.single().sourceCommentID)
        assertEquals(UUID.fromString("5E6F7081-92A3-4EBF-80D1-4C5D6E7F8091"), copy.comments.single().annotationID)
    }

    @Test fun readingIsAsForgivingAsSwiftDecodable() {
        // Whole-second dates, lower-case ids, an unknown key and a missing optional all read.
        val text = """
            {"id":"6f1c2a3b-4d5e-4f60-8172-93a4b5c6d7e8","title":"T","createdAt":"2026-03-01T09:30:00Z",
             "updatedAt":"2026-03-01T10:30:00+01:00","updatedBy":"d","chapterOrder":[],"syncRevision":3}
        """.trimIndent()
        val work = WritingDocumentIO.decode(WritingWork.serializer(), text)
        assertEquals(workID, work.id)
        assertNull(work.ao3WorkID)
        assertEquals(Instant.parse("2026-03-01T09:30:00Z"), work.updatedAt)
        // Written back the iOS way: upper-case id, milliseconds, no null key.
        val written = WritingDocumentIO.encode(WritingWork.serializer(), work)
        assertTrue(written.contains("\"id\" : \"6F1C2A3B-4D5E-4F60-8172-93A4B5C6D7E8\""))
        assertTrue(written.contains("\"createdAt\" : \"2026-03-01T09:30:00.000Z\""))
        assertFalse(written.contains("ao3WorkID"))
        assertFalse(written.contains("syncRevision"))
    }

    @Test fun aRecordIOSCouldNotReadIsCorrupt() {
        val root = Files.createTempDirectory("writing-format-")
        try {
            val bad = mapOf(
                "short-id" to """{"cause":"automatic","id":"1-2-3-4-5","updatedAt":"2026-03-01T09:30:00Z","updatedBy":"d"}""",
                "bad-date" to """{"cause":"automatic","id":"$versionID","updatedAt":"yesterday","updatedBy":"d"}""",
                "unknown-cause" to """{"cause":"manual","id":"$versionID","updatedAt":"2026-03-01T09:30:00Z","updatedBy":"d"}""",
                "missing-key" to """{"cause":"automatic","id":"$versionID","updatedAt":"2026-03-01T09:30:00Z"}""",
                "not-json" to "{",
            )
            for ((name, text) in bad) {
                val path = root.resolve("$name.json")
                Files.writeString(path, text)
                try {
                    WritingDocumentIO.readJSON(WritingChapterVersion.serializer(), path)
                    throw AssertionError("$name should not read")
                } catch (error: WritingDocumentError.Corrupt) {
                    assertEquals("$name.json", error.detail)
                }
            }
            val invalidUTF8 = root.resolve("body.html")
            Files.write(invalidUTF8, byteArrayOf(0x3C, 0xC3.toByte(), 0x28))
            try {
                WritingDocumentIO.readText(invalidUTF8)
                throw AssertionError("Malformed UTF-8 should not read")
            } catch (error: WritingDocumentError.Corrupt) {
                assertEquals("body.html", error.detail)
            }
        } finally {
            root.toFile().deleteRecursively()
        }
    }

    /** A `Writing/` folder copied from an iPhone opens as it is, Recently Deleted and all. */
    @Test fun aFolderWrittenByIOSOpensOnAndroid() {
        val root = Files.createTempDirectory("writing-ios-").resolve("Writing")
        try {
            val work = WritingDocumentPaths.workDirectory(root, workID)
            val chapter = WritingDocumentPaths.chapterDirectory(work, chapterID)
            val bin = WritingDocumentPaths.deletedChapterDirectory(root, deletedChapterID)
            fun place(name: String, path: Path) {
                Files.createDirectories(path.parent)
                Files.writeString(path, fixture(name))
            }
            place("device-id", WritingDocumentPaths.deviceID(root))
            place("work.json", WritingDocumentPaths.workFile(work))
            place("storyNotes.json", WritingDocumentPaths.storyNotes(work))
            place("annotations.json", WritingDocumentPaths.annotations(work))
            place("chapter.json", WritingDocumentPaths.chapterFile(chapter))
            place("body.html", WritingDocumentPaths.bodyFile(chapter))
            place("betas.json", WritingDocumentPaths.betas(chapter))
            place("version.json", WritingDocumentPaths.versionFile(chapter, versionID, "json"))
            place("version.html", WritingDocumentPaths.versionFile(chapter, versionID, "html"))
            place("deleted-chapter.json", WritingDocumentPaths.chapterFile(bin))
            place("deleted-body.html", WritingDocumentPaths.bodyFile(bin))
            place("deletion.json", WritingDocumentPaths.deletionMarker(bin))
            // An interrupted iOS write is left beside the real file and must not be read.
            Files.writeString(WritingDocumentPaths.temporaryFile(WritingDocumentPaths.workFile(work)), "{")

            val clock = Instant.parse("2026-03-04T12:00:00Z")
            val store = WritingDocumentStore(root, now = { clock })
            kotlinx.coroutines.runBlocking {
                assertEquals(iosDevice, store.deviceID())
                assertEquals(listOf("Lamp/Harbour: a \"night\" log"), store.listWorks().map { it.title })
                assertEquals(listOf("Fog"), store.listChapters(workID).map { it.title })
                val document = store.loadChapter(workID, chapterID)
                assertEquals(fixture("body.html"), document.bodyHTML)
                assertEquals(listOf(versionID), store.listVersions(workID, chapterID).map { it.id })
                assertEquals(fixture("version.html"), store.versionBody(workID, chapterID, versionID))
                assertEquals(listOf("Maren Ødegård"), store.storyNoteNames(workID))
                assertEquals(listOf("Lark"), store.listBetaCopies(workID, chapterID).map { it.betaName })

                // The stored anchors still place in the stored body, unchanged.
                val report = store.reanchorAnnotations(workID, chapterID, document.bodyHTML)
                assertTrue(report.lost.isEmpty())
                assertEquals(store.listAnnotations(workID, chapterID), report.placed)
                assertEquals(fixture("annotations.json"), Files.readString(WritingDocumentPaths.annotations(work)))

                val deleted = store.listRecentlyDeleted().single()
                assertEquals(WritingDeletedItem.Kind.Chapter(workID), deleted.kind)
                assertEquals("Cut scene", deleted.title)
                assertEquals("Cut scene", store.restoreChapter(deletedChapterID).title)
                assertEquals(listOf(chapterID, deletedChapterID), store.openWork(workID).chapterOrder)
                assertEquals(iosDevice, store.openWork(workID).updatedBy)
            }
        } finally {
            root.parent.toFile().deleteRecursively()
        }
    }

    /** What Android writes is laid out exactly where iOS looks for it. */
    @Test fun androidWritesTheIOSLayout() = withWritingStore(deviceID = null) { store, _, root ->
        val work = store.createWork("Layout")
        val chapter = store.addChapter(work.id, "One")
        store.saveChapter(work.id, chapter, "<p>Body</p>", WritingChapterSaveKind.DESTRUCTIVE)
        val version = store.listVersions(work.id, chapter.id).single()

        val workFolder = root.resolve(work.id.uuidString)
        val chapterFolder = workFolder.resolve("chapters").resolve(chapter.id.uuidString)
        assertEquals(work.id.uuidString.uppercase(), work.id.uuidString)
        for (path in listOf(
            workFolder.resolve("work.json"),
            workFolder.resolve("storyNotes.json"),
            workFolder.resolve("annotations.json"),
            chapterFolder.resolve("chapter.json"),
            chapterFolder.resolve("body.html"),
            chapterFolder.resolve("versions").resolve("${version.id.uuidString}.json"),
            chapterFolder.resolve("versions").resolve("${version.id.uuidString}.html"),
            root.resolve("device-id"),
        )) {
            assertTrue("$path", Files.isRegularFile(path))
        }
        assertEquals("<p>Body</p>", Files.readString(chapterFolder.resolve("body.html")))
        assertEquals("", Files.readString(chapterFolder.resolve("versions").resolve("${version.id.uuidString}.html")))
        assertEquals("{\n  \"notes\" : [\n\n  ]\n}", Files.readString(workFolder.resolve("storyNotes.json")))
        assertTrue(Files.readString(workFolder.resolve("work.json")).startsWith("{\n  \"chapterOrder\" : [\n    \""))

        store.deleteChapter(work.id, chapter.id)
        val marker = root.resolve("Recently Deleted").resolve("chapters").resolve(chapter.id.uuidString).resolve("deletion.json")
        assertTrue(Files.isRegularFile(marker))
        store.deleteWork(work.id)
        assertTrue(Files.isRegularFile(root.resolve("Recently Deleted").resolve(work.id.uuidString).resolve("deletion.json")))
    }
}
