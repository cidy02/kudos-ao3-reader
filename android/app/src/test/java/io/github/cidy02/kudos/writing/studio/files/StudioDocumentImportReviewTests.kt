package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.studio.StudioAuth
import io.github.cidy02.kudos.writing.studio.documents.StudioDocumentsModel
import java.io.ByteArrayInputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * WRITE-8 review round 1: Import a Document survives leaving Files and never leaves half a manuscript behind
 * (iOS `StudioFilesView.handleFileImport` runs `StudioDocumentImporter.importFile` in an unstructured `Task`).
 */
class StudioDocumentImportReviewTests {
    private lateinit var root: Path
    private lateinit var store: WritingDocumentStore
    private val clock = Instant.parse("2026-11-02T09:00:00Z")
    private val scopes = mutableListOf<CoroutineScope>()

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-import-review")
        store = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { clock })
    }

    @After
    fun tearDown() {
        scopes.forEach { it.cancel() }
        root.toFile().deleteRecursively()
    }

    private fun scope(job: Job = SupervisorJob()) = CoroutineScope(job + Dispatchers.Default).also { scopes += it }

    @Test
    fun aSaveThatFailsAfterTheWorkExistsLeavesNothingBehind() = runBlocking {
        try {
            StudioDocumentImporter.importData("Harbour Lights.txt", "The tide was out.".toByteArray(), store) { _, _, _ ->
                throw IOException("The disk is full.")
            }
            fail("expected the save's error")
        } catch (error: IOException) {
            assertEquals("The disk is full.", error.message)
        }
        // Before the fix the work and its empty chapter stayed in Documents.
        assertTrue(store.listWorks().isEmpty())
        assertTrue(store.listRecentlyDeleted().isEmpty())
    }

    @Test
    fun cancellingTheCallerMidImportStillFinishesTheManuscript() = runBlocking {
        val entered = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        val caller = scope().launch {
            StudioDocumentImporter.importData("Harbour Lights.txt", "The tide was out.".toByteArray(), store) { id, chapter, body ->
                entered.complete(Unit)
                gate.await()
                store.saveChapter(id, chapter, body)
            }
        }
        withTimeout(5_000) { entered.await() }
        // The Files list leaves composition: its scope is cancelled between the chapter and its body.
        caller.cancel()
        gate.complete(Unit)
        caller.join()

        val works = store.listWorks()
        assertEquals(listOf("Harbour Lights"), works.map { it.title })
        val chapters = store.listChapters(works.single().id)
        assertEquals(1, chapters.size)
        assertTrue(store.loadChapter(works.single().id, chapters.single().id).bodyHTML.contains("The tide was out."))
    }

    @Test
    fun runningOutOfMemoryFailsAsTooLargeAndRollsBack() = runBlocking {
        try {
            StudioDocumentImporter.importData("Harbour Lights.txt", "The tide was out.".toByteArray(), store) { _, _, _ ->
                throw OutOfMemoryError("test heap")
            }
            fail("expected a too-large error")
        } catch (error: StudioDocumentImportError.FileTooLarge) {
            assertEquals("This file is too large to import as a single chapter.", error.message)
        }
        assertTrue(store.listWorks().isEmpty())
    }

    @Test
    fun thePickedTypeNamesAFileWhoseNameHasNoExtension() = runBlocking {
        val docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        assertEquals("Harbour Lights.docx", StudioDocumentImporter.nameForImport("Harbour Lights", docx))
        assertEquals("Chapter 1.5.txt", StudioDocumentImporter.nameForImport("Chapter 1.5", "text/plain; charset=utf-8"))
        assertEquals("Notes.md", StudioDocumentImporter.nameForImport("Notes", "text/x-markdown"))
        assertEquals("Page.html", StudioDocumentImporter.nameForImport("Page", "application/xhtml+xml"))
        // A name that already says what it is wins, and .doc keeps its own message.
        assertEquals("Harbour Lights.md", StudioDocumentImporter.nameForImport("Harbour Lights.md", "text/plain"))
        assertEquals("Old.doc", StudioDocumentImporter.nameForImport("Old.doc", docx))
        assertEquals("Mystery", StudioDocumentImporter.nameForImport("Mystery", null))
        assertEquals("Mystery", StudioDocumentImporter.nameForImport("Mystery", "application/octet-stream"))

        val name = StudioDocumentImporter.nameForImport("Shore Notes", "text/plain")
        val imported = StudioDocumentImporter.importFile(name, ByteArrayInputStream("Low water.".toByteArray()), null, store)
        assertEquals("Shore Notes", imported.work.title)
        assertEquals(StudioImportableFormat.PlainText, imported.format)
    }

    private fun model() = StudioDocumentsModel(store, postedSource = null, auth = { StudioAuth(null, 1) }, clock = { clock })

    @Test
    fun anImportOutlivesTheFilesScopeThatStartedIt() = runBlocking {
        val model = model()
        model.attachWorkScope(scope())
        val files = scope(Job())
        val gate = CompletableDeferred<Unit>()
        var created = 0
        assertTrue(model.startImport(files, onCreated = { created += 1 }) {
            gate.await()
            StudioDocumentImporter.importData("Harbour Lights.txt", "The tide was out.".toByteArray(), store)
        })
        assertTrue(model.isImporting)
        // A second pick while one runs is ignored, as the card is disabled.
        assertFalse(model.startImport(files) { error("not run") })

        files.cancel()
        gate.complete(Unit)
        withTimeout(5_000) { while (model.isImporting) delay(10) }

        assertEquals(1, created)
        assertNotNull(model.importedToOpen)
        val imported = model.takeImportedToOpen()!!
        assertEquals("Harbour Lights", imported.work.title)
        assertNull(model.takeImportedToOpen())
        assertNull(model.importError)
    }

    @Test
    fun aFailedImportShowsItsMessageAndOpensNothing() = runBlocking {
        val model = model()
        model.attachWorkScope(scope())
        model.startImport(scope()) { StudioDocumentImporter.importData("Empty.txt", ByteArray(0), store) }
        withTimeout(5_000) { while (model.isImporting) delay(10) }
        assertEquals("This document has no text to import.", model.importError)
        assertNull(model.importedToOpen)
        assertTrue(store.listWorks().isEmpty())
    }
}
