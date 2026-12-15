package io.github.cidy02.kudos.writing.store

import io.github.cidy02.kudos.network.ao3.writing.WritingWordCount
import java.nio.file.Files
import java.nio.file.Path
import java.text.Collator
import java.time.Duration
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * File store for local manuscripts (iOS Services/WritingDocumentStore.swift and its
 * `+Chapters`, `+Notes` and `+Betas` extensions).
 *
 * Layout, under [root] (`filesDir/Writing/` in the app, Application Support `Writing/` on iOS):
 * `<work id>/work.json`, `storyNotes.json`, `annotations.json`, and
 * `chapters/<chapter id>/chapter.json`, `body.html`, `betas.json`, `versions/`.
 * Deleting a work or chapter moves that folder to `Recently Deleted/` for 30 days. Only
 * [deleteNow] or [emptyRecentlyDeleted] removes it. A `*.tmp` beside a file is an interrupted
 * write and is never promoted over the real file.
 *
 * iOS runs this as an actor. Here every call runs its whole body, without suspending, on one
 * serial dispatcher shared by every store, so calls never interleave and never touch the main
 * thread.
 *
 * This store does not talk to AO3. Annotations have no posting path.
 */
class WritingDocumentStore(
    val root: Path,
    /** Tests pass a fixed id; the app leaves it null and uses `Writing/device-id`. */
    deviceID: String? = null,
    private val now: () -> Instant = { Instant.now() },
    private val dispatcher: CoroutineDispatcher = diskDispatcher,
) {
    private val deviceIDOverride: String? = deviceID
    private var resolvedDeviceID: String? = null

    // region Works

    suspend fun listWorks(): List<WritingWork> = io {
        settleDeletedWorks()
        uuidDirectories(root)
            .filter { exists(WritingDocumentPaths.workFile(it)) }
            .map(::readWork)
            .sortedWith(compareByDescending<WritingWork> { it.updatedAt }.thenBy { it.id.uuidString })
    }

    suspend fun createWork(title: String, ao3WorkID: Int? = null): WritingWork = io {
        val stamp = stamp()
        val work = WritingWork(
            id = UUID.randomUUID(),
            title = title,
            ao3WorkID = ao3WorkID,
            createdAt = stamp,
            updatedAt = stamp,
            updatedBy = deviceIDBlocking(),
            chapterOrder = emptyList(),
        )
        val directory = WritingDocumentPaths.workDirectory(root, work.id)
        writeWork(work, directory)
        WritingDocumentIO.writeJSON(
            WritingStoryNotesFile.serializer(), WritingStoryNotesFile(emptyList()),
            WritingDocumentPaths.storyNotes(directory),
        )
        WritingDocumentIO.writeJSON(
            WritingAnnotationsFile.serializer(), WritingAnnotationsFile(emptyList()),
            WritingDocumentPaths.annotations(directory),
        )
        Files.createDirectories(WritingDocumentPaths.chapters(directory))
        work
    }

    suspend fun openWork(id: UUID): WritingWork = io {
        val directory = liveWorkDirectory(id)
        settleChapters(directory, readWork(directory))
    }

    suspend fun renameWork(id: UUID, title: String): WritingWork = io {
        val directory = liveWorkDirectory(id)
        val work = readWork(directory)
        if (work.title == title) return@io work
        val renamed = work.copy(title = title, updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeWork(renamed, directory)
        renamed
    }

    suspend fun deleteWork(id: UUID): Unit = io {
        val directory = liveWorkDirectory(id)
        val marker = WritingDocumentPaths.deletionMarker(directory)
        writeDeletionMarker(directory, workID = null, chapterIndex = null)
        try {
            moveWithoutOverwrite(directory, WritingDocumentPaths.deletedWorkDirectory(root, id))
        } catch (error: Exception) {
            runCatching { Files.deleteIfExists(marker) }
            throw error
        }
    }

    suspend fun restoreWork(id: UUID): WritingWork = io {
        val source = WritingDocumentPaths.deletedWorkDirectory(root, id)
        if (!exists(WritingDocumentPaths.workFile(source))) throw WritingDocumentError.NotInRecentlyDeleted(id)
        val destination = WritingDocumentPaths.workDirectory(root, id)
        if (exists(destination)) throw WritingDocumentError.Corrupt(id.uuidString)
        Files.deleteIfExists(WritingDocumentPaths.deletionMarker(source))
        moveWithoutOverwrite(source, destination)
        val restored = readWork(destination).copy(updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeWork(restored, destination)
        restored
    }

    // endregion

    // region Recently Deleted

    suspend fun listRecentlyDeleted(): List<WritingDeletedItem> = io { listRecentlyDeletedBlocking() }

    /** Removes one Recently Deleted work or chapter. A live id is left where it is. */
    suspend fun deleteNow(id: UUID): Unit = io { deleteNowBlocking(id) }

    /**
     * Removes Recently Deleted entries older than 30 days, and destructive version snapshots older
     * than 30 days. Automatic snapshots are capped at 20 on save, not by age. Returns what the bin
     * dropped.
     */
    suspend fun emptyRecentlyDeleted(): List<WritingDeletedItem> = io {
        val stamp = stamp()
        val removed = mutableListOf<WritingDeletedItem>()
        for (item in listRecentlyDeletedBlocking()) {
            if (!isExpired(item.deletedAt, stamp)) continue
            if (!deletionWasRecorded(item.id)) continue
            deleteNowBlocking(item.id)
            removed += item
        }
        pruneLiveVersions(stamp)
        removed
    }

    private fun listRecentlyDeletedBlocking(): List<WritingDeletedItem> {
        settleDeletedWorks()
        return (deletedWorks() + deletedChapters())
            .sortedWith(compareByDescending<WritingDeletedItem> { it.deletedAt }.thenBy { it.id.uuidString })
    }

    private fun deleteNowBlocking(id: UUID) {
        val work = WritingDocumentPaths.deletedWorkDirectory(root, id)
        if (exists(WritingDocumentPaths.workFile(work))) {
            removeItem(work)
            return
        }
        val chapter = WritingDocumentPaths.deletedChapterDirectory(root, id)
        if (exists(WritingDocumentPaths.chapterFile(chapter))) {
            removeItem(chapter)
            return
        }
        throw WritingDocumentError.NotInRecentlyDeleted(id)
    }

    private fun deletedWorks(): List<WritingDeletedItem> =
        uuidDirectories(WritingDocumentPaths.recentlyDeleted(root)).mapNotNull { directory ->
            if (!exists(WritingDocumentPaths.workFile(directory))) return@mapNotNull null
            val id = WritingDocumentPaths.parseUUID(directory.fileName.toString()) ?: return@mapNotNull null
            WritingDeletedItem(
                id = id,
                kind = WritingDeletedItem.Kind.Work,
                title = readWork(directory).title,
                deletedAt = readDeletionMarker(directory)?.deletedAt ?: DISTANT_FUTURE,
            )
        }

    private fun deletedChapters(): List<WritingDeletedItem> =
        uuidDirectories(WritingDocumentPaths.recentlyDeleted(root).resolve("chapters")).mapNotNull { directory ->
            if (!exists(WritingDocumentPaths.chapterFile(directory))) return@mapNotNull null
            val id = WritingDocumentPaths.parseUUID(directory.fileName.toString()) ?: return@mapNotNull null
            val chapter = readChapter(directory)
            val marker = readDeletionMarker(directory)
            WritingDeletedItem(
                id = id,
                kind = WritingDeletedItem.Kind.Chapter(marker?.workID),
                title = chapter.title,
                // Missing marker: keep the folder. A date we invented must not sweep it.
                deletedAt = marker?.deletedAt ?: DISTANT_FUTURE,
            )
        }

    private fun deletionWasRecorded(id: UUID): Boolean {
        val work = WritingDocumentPaths.deletedWorkDirectory(root, id)
        if (exists(WritingDocumentPaths.deletionMarker(work))) return true
        val chapter = WritingDocumentPaths.deletedChapterDirectory(root, id)
        return exists(WritingDocumentPaths.deletionMarker(chapter))
    }

    // endregion

    // region Chapters

    suspend fun listChapters(workID: UUID): List<WritingChapter> = io {
        val directory = liveWorkDirectory(workID)
        val work = settleChapters(directory, readWork(directory))
        work.chapterOrder.map { readChapter(WritingDocumentPaths.chapterDirectory(directory, it)) }
    }

    suspend fun addChapter(workID: UUID, title: String = ""): WritingChapter = io {
        val directory = liveWorkDirectory(workID)
        val work = settleChapters(directory, readWork(directory))
        val stamp = stamp()
        val author = deviceIDBlocking()
        val chapter = WritingChapter(
            id = UUID.randomUUID(),
            title = title,
            summary = "",
            notesBefore = "",
            notesAfter = "",
            ao3ChapterID = null,
            status = WritingChapterStatus.LOCAL,
            wordCount = 0,
            bodySavedAt = stamp,
            updatedAt = stamp,
            updatedBy = author,
        )
        val folder = WritingDocumentPaths.chapterDirectory(directory, chapter.id)
        writeChapter(chapter, folder)
        WritingDocumentIO.writeText("", WritingDocumentPaths.bodyFile(folder))
        writeWork(work.copy(chapterOrder = work.chapterOrder + chapter.id, updatedAt = stamp, updatedBy = author), directory)
        chapter
    }

    suspend fun reorderChapters(workID: UUID, order: List<UUID>): WritingWork = io {
        val directory = liveWorkDirectory(workID)
        val work = settleChapters(directory, readWork(directory))
        if (order.size != work.chapterOrder.size || order.toSet() != work.chapterOrder.toSet()) {
            throw WritingDocumentError.ChapterOrderMismatch
        }
        if (order == work.chapterOrder) return@io work
        val reordered = work.copy(chapterOrder = order, updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeWork(reordered, directory)
        reordered
    }

    suspend fun deleteChapter(workID: UUID, chapterID: UUID): Unit = io {
        val directory = liveWorkDirectory(workID)
        val work = settleChapters(directory, readWork(directory))
        val index = work.chapterOrder.indexOf(chapterID)
        if (index < 0) throw WritingDocumentError.ChapterNotFound(chapterID)
        val folder = WritingDocumentPaths.chapterDirectory(directory, chapterID)
        if (!exists(WritingDocumentPaths.chapterFile(folder))) throw WritingDocumentError.ChapterNotFound(chapterID)
        writeDeletionMarker(folder, workID = workID, chapterIndex = index)
        val marker = WritingDocumentPaths.deletionMarker(folder)
        try {
            moveWithoutOverwrite(folder, WritingDocumentPaths.deletedChapterDirectory(root, chapterID))
        } catch (error: Exception) {
            runCatching { Files.deleteIfExists(marker) }
            throw error
        }
        writeWork(
            work.copy(
                chapterOrder = work.chapterOrder.filterIndexed { position, _ -> position != index },
                updatedAt = stamp(),
                updatedBy = deviceIDBlocking(),
            ),
            directory,
        )
    }

    suspend fun restoreChapter(id: UUID): WritingChapter = io {
        val source = WritingDocumentPaths.deletedChapterDirectory(root, id)
        if (!exists(WritingDocumentPaths.chapterFile(source))) throw WritingDocumentError.NotInRecentlyDeleted(id)
        val marker = readDeletionMarker(source) ?: throw WritingDocumentError.Corrupt("deletion.json")
        val workID = marker.workID ?: throw WritingDocumentError.Corrupt("deletion.json")
        val workDirectory = directoryContainingWork(workID)
        val destination = WritingDocumentPaths.chapterDirectory(workDirectory, id)
        if (exists(destination)) throw WritingDocumentError.Corrupt(id.uuidString)
        // Move first, marker and all. Removing the marker before the move would strand the chapter
        // if the move failed: restore reads the marker to know which work it belongs to.
        moveWithoutOverwrite(source, destination)
        Files.delete(WritingDocumentPaths.deletionMarker(destination))
        var work = readWork(workDirectory)
        if (!work.chapterOrder.contains(id)) {
            val index = (marker.chapterIndex ?: work.chapterOrder.size).coerceIn(0, work.chapterOrder.size)
            work = work.copy(chapterOrder = work.chapterOrder.toMutableList().apply { add(index, id) })
        }
        writeWork(work.copy(updatedAt = stamp(), updatedBy = deviceIDBlocking()), workDirectory)
        readChapter(destination)
    }

    suspend fun loadChapter(workID: UUID, chapterID: UUID): WritingChapterDocument = io {
        loadChapterBlocking(workID, chapterID)
    }

    /**
     * Saves fields and body. The previous body is copied into `versions/` when the text changes and
     * either [kind] is destructive or the last text save was at least ten minutes ago. Field-only
     * saves do not start that clock.
     */
    suspend fun saveChapter(
        workID: UUID,
        chapter: WritingChapter,
        bodyHTML: String,
        kind: WritingChapterSaveKind = WritingChapterSaveKind.EDIT,
    ): WritingChapterDocument = io { saveChapterBlocking(workID, chapter, bodyHTML, kind) }

    suspend fun listVersions(workID: UUID, chapterID: UUID): List<WritingChapterVersion> = io {
        readVersions(chapterDirectory(workID, chapterID))
    }

    suspend fun versionBody(workID: UUID, chapterID: UUID, versionID: UUID): String = io {
        versionBodyBlocking(workID, chapterID, versionID)
    }

    /** Puts an older body back. The text being replaced is kept as a destructive snapshot. */
    suspend fun restoreVersion(workID: UUID, chapterID: UUID, versionID: UUID): WritingChapterDocument = io {
        val body = versionBodyBlocking(workID, chapterID, versionID)
        val current = loadChapterBlocking(workID, chapterID)
        saveChapterBlocking(workID, current.chapter, body, WritingChapterSaveKind.DESTRUCTIVE)
    }

    /**
     * Snapshots the chapter right now as a destructive version, even when the body matches what
     * is already on disk (used before accepting beta edits).
     */
    suspend fun snapshotChapterVersion(
        workID: UUID,
        chapterID: UUID,
        bodyHTML: String? = null,
    ): WritingChapterVersion = io {
        val folder = chapterDirectory(workID, chapterID)
        val body = bodyHTML ?: readBody(folder)
        writeSnapshot(body, WritingVersionCause.DESTRUCTIVE, folder, stamp(), deviceIDBlocking())
    }

    private fun loadChapterBlocking(workID: UUID, chapterID: UUID): WritingChapterDocument {
        val folder = chapterDirectory(workID, chapterID)
        return WritingChapterDocument(chapter = readChapter(folder), bodyHTML = readBody(folder))
    }

    private fun saveChapterBlocking(
        workID: UUID,
        chapter: WritingChapter,
        bodyHTML: String,
        kind: WritingChapterSaveKind,
    ): WritingChapterDocument {
        val folder = chapterDirectory(workID, chapter.id)
        val existing = readChapter(folder)
        val previousBody = readBody(folder)
        val stamp = stamp()
        val author = deviceIDBlocking()
        val bodyChanged = previousBody != bodyHTML
        if (bodyChanged && shouldSnapshot(existing, kind, stamp)) {
            val cause = if (kind == WritingChapterSaveKind.DESTRUCTIVE) {
                WritingVersionCause.DESTRUCTIVE
            } else {
                WritingVersionCause.AUTOMATIC
            }
            writeSnapshot(previousBody, cause, folder, stamp, author)
        }
        val saved = chapter.copy(
            id = existing.id,
            wordCount = WritingWordCount.count(bodyHTML),
            updatedAt = stamp,
            updatedBy = author,
            bodySavedAt = if (bodyChanged) stamp else existing.bodySavedAt,
        )
        if (!bodyChanged && !fieldsChanged(existing, saved)) {
            return WritingChapterDocument(chapter = existing, bodyHTML = previousBody)
        }
        if (bodyChanged) WritingDocumentIO.writeText(bodyHTML, WritingDocumentPaths.bodyFile(folder))
        writeChapter(saved, folder)
        return WritingChapterDocument(chapter = saved, bodyHTML = bodyHTML)
    }

    private fun versionBodyBlocking(workID: UUID, chapterID: UUID, versionID: UUID): String {
        val folder = chapterDirectory(workID, chapterID)
        val html = WritingDocumentPaths.versionFile(folder, versionID, "html")
        val meta = WritingDocumentPaths.versionFile(folder, versionID, "json")
        if (!exists(html) || !exists(meta)) throw WritingDocumentError.VersionNotFound(versionID)
        return WritingDocumentIO.readText(html)
    }

    private fun shouldSnapshot(existing: WritingChapter, kind: WritingChapterSaveKind, now: Instant): Boolean {
        if (kind == WritingChapterSaveKind.DESTRUCTIVE) return true
        return Duration.between(existing.bodySavedAt, now) >= AUTOMATIC_VERSION_GAP
    }

    private fun fieldsChanged(existing: WritingChapter, saved: WritingChapter): Boolean =
        existing.title != saved.title ||
            existing.summary != saved.summary ||
            existing.notesBefore != saved.notesBefore ||
            existing.notesAfter != saved.notesAfter ||
            existing.ao3ChapterID != saved.ao3ChapterID ||
            existing.status != saved.status ||
            existing.wordCount != saved.wordCount

    /**
     * HTML first, then the JSON record. The JSON is the commit: a body without it is an
     * interrupted snapshot and is not listed.
     */
    private fun writeSnapshot(
        body: String,
        cause: WritingVersionCause,
        chapterDirectory: Path,
        stamp: Instant,
        author: String,
    ): WritingChapterVersion {
        val version = WritingChapterVersion(id = UUID.randomUUID(), cause = cause, updatedAt = stamp, updatedBy = author)
        WritingDocumentIO.writeText(body, WritingDocumentPaths.versionFile(chapterDirectory, version.id, "html"))
        WritingDocumentIO.writeJSON(
            WritingChapterVersion.serializer(), version,
            WritingDocumentPaths.versionFile(chapterDirectory, version.id, "json"),
        )
        pruneVersions(chapterDirectory, stamp)
        return version
    }

    private fun pruneLiveVersions(now: Instant) {
        for (directory in uuidDirectories(root)) {
            if (!exists(WritingDocumentPaths.workFile(directory))) continue
            if (exists(WritingDocumentPaths.deletionMarker(directory))) continue
            for (folder in uuidDirectories(WritingDocumentPaths.chapters(directory))) pruneVersions(folder, now)
        }
    }

    private fun pruneVersions(chapterDirectory: Path, now: Instant) {
        val versions = readVersions(chapterDirectory)
        val dropping = versions
            .filter { it.cause == WritingVersionCause.AUTOMATIC }
            .sortedByDescending { it.updatedAt }
            .drop(RETAINED_AUTOMATIC_VERSIONS) +
            versions.filter { it.cause == WritingVersionCause.DESTRUCTIVE && isExpired(it.updatedAt, now) }
        for (version in dropping) {
            runCatching { Files.deleteIfExists(WritingDocumentPaths.versionFile(chapterDirectory, version.id, "html")) }
            runCatching { Files.deleteIfExists(WritingDocumentPaths.versionFile(chapterDirectory, version.id, "json")) }
        }
    }

    private fun readVersions(chapterDirectory: Path): List<WritingChapterVersion> {
        val directory = WritingDocumentPaths.versions(chapterDirectory)
        if (!exists(directory)) return emptyList()
        val versions = mutableListOf<WritingChapterVersion>()
        for (file in visibleEntries(directory)) {
            val name = file.fileName.toString()
            if (!name.endsWith(".json")) continue
            val id = WritingDocumentPaths.parseUUID(name.removeSuffix(".json")) ?: continue
            if (!exists(WritingDocumentPaths.versionFile(chapterDirectory, id, "html"))) continue
            val version = runCatching {
                WritingDocumentIO.readJSON(WritingChapterVersion.serializer(), file)
            }.getOrNull() ?: continue
            if (version.id != id) continue
            versions += version
        }
        return versions.sortedWith(
            compareByDescending<WritingChapterVersion> { it.updatedAt }.thenBy { it.id.uuidString },
        )
    }

    /**
     * Finishes a delete that crashed after the marker was written, and puts back a chapter folder
     * whose `work.json` order never got the id (a crashed add). Returns the settled work.
     */
    private fun settleChapters(workDirectory: Path, work: WritingWork): WritingWork {
        val live = mutableListOf<UUID>()
        for (folder in uuidDirectories(WritingDocumentPaths.chapters(workDirectory))) {
            val id = WritingDocumentPaths.parseUUID(folder.fileName.toString()) ?: continue
            if (exists(WritingDocumentPaths.deletionMarker(folder))) {
                finishChapterDeletion(folder, id)
            } else {
                live += id
            }
        }
        val liveIDs = live.toSet()
        val healed = work.chapterOrder.filter { it in liveIDs }.toMutableList()
        for (id in live) if (id !in healed) healed += id
        if (healed == work.chapterOrder) return work
        val settled = work.copy(chapterOrder = healed, updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeWork(settled, workDirectory)
        return settled
    }

    private fun chapterDirectory(workID: UUID, chapterID: UUID): Path {
        val workDirectory = liveWorkDirectory(workID)
        val work = settleChapters(workDirectory, readWork(workDirectory))
        val folder = WritingDocumentPaths.chapterDirectory(workDirectory, chapterID)
        if (!work.chapterOrder.contains(chapterID) || !exists(WritingDocumentPaths.chapterFile(folder))) {
            throw WritingDocumentError.ChapterNotFound(chapterID)
        }
        return folder
    }

    private fun finishChapterDeletion(folder: Path, id: UUID) {
        val destination = WritingDocumentPaths.deletedChapterDirectory(root, id)
        if (exists(destination)) return
        moveWithoutOverwrite(folder, destination)
    }

    private fun readChapter(directory: Path): WritingChapter =
        WritingDocumentIO.readJSON(WritingChapter.serializer(), WritingDocumentPaths.chapterFile(directory))

    private fun writeChapter(chapter: WritingChapter, directory: Path) {
        WritingDocumentIO.writeJSON(WritingChapter.serializer(), chapter, WritingDocumentPaths.chapterFile(directory))
    }

    private fun readBody(directory: Path): String {
        val path = WritingDocumentPaths.bodyFile(directory)
        if (!exists(path)) throw WritingDocumentError.Corrupt("body.html")
        return WritingDocumentIO.readText(path)
    }

    // endregion

    // region Story notes and annotations

    suspend fun listStoryNotes(workID: UUID): List<WritingStoryNote> = io {
        readStoryNotes(liveWorkDirectory(workID)).notes
    }

    suspend fun addStoryNote(
        workID: UUID,
        kind: WritingStoryNoteKind,
        name: String,
        detail: String,
        pinned: Boolean,
    ): WritingStoryNote = io {
        val directory = liveWorkDirectory(workID)
        val file = readStoryNotes(directory)
        val note = WritingStoryNote(
            id = UUID.randomUUID(),
            kind = kind,
            name = name,
            detail = detail,
            pinned = pinned,
            updatedAt = stamp(),
            updatedBy = deviceIDBlocking(),
        )
        writeStoryNotes(WritingStoryNotesFile(file.notes + note), directory)
        note
    }

    suspend fun updateStoryNote(workID: UUID, note: WritingStoryNote): WritingStoryNote = io {
        val directory = liveWorkDirectory(workID)
        val file = readStoryNotes(directory)
        val index = file.notes.indexOfFirst { it.id == note.id }
        if (index < 0) throw WritingDocumentError.StoryNoteNotFound(note.id)
        val saved = note.copy(updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeStoryNotes(WritingStoryNotesFile(file.notes.toMutableList().apply { set(index, saved) }), directory)
        saved
    }

    suspend fun deleteStoryNote(workID: UUID, noteID: UUID): Unit = io {
        val directory = liveWorkDirectory(workID)
        val file = readStoryNotes(directory)
        if (file.notes.none { it.id == noteID }) throw WritingDocumentError.StoryNoteNotFound(noteID)
        writeStoryNotes(WritingStoryNotesFile(file.notes.filter { it.id != noteID }), directory)
    }

    /** Names for spell-check and suggestions, in note order, blanks and repeats dropped. */
    suspend fun storyNoteNames(workID: UUID): List<String> = io {
        val names = LinkedHashSet<String>()
        for (note in readStoryNotes(liveWorkDirectory(workID)).notes) {
            val name = WritingText.trimWhitespaceAndNewlines(note.name)
            if (name.isNotEmpty()) names += name
        }
        names.toList()
    }

    suspend fun listAnnotations(workID: UUID, chapterID: UUID? = null): List<WritingAnnotation> = io {
        val annotations = readAnnotations(liveWorkDirectory(workID)).annotations
        if (chapterID == null) annotations else annotations.filter { it.chapterID == chapterID }
    }

    suspend fun addAnnotation(
        workID: UUID,
        chapterID: UUID,
        anchor: WritingAnnotationAnchor,
        text: String,
        kind: WritingAnnotationKind,
    ): WritingAnnotation = io {
        chapterDirectory(workID, chapterID)
        val directory = liveWorkDirectory(workID)
        val file = readAnnotations(directory)
        val clamped = WritingAnnotationReanchor.clamped(anchor)
        val stamp = stamp()
        val annotation = WritingAnnotation(
            id = UUID.randomUUID(),
            chapterID = chapterID,
            quote = clamped.quote,
            prefix = clamped.prefix,
            suffix = clamped.suffix,
            utf16Offset = clamped.utf16Offset,
            text = text,
            createdAt = stamp,
            resolvedAt = null,
            kind = kind,
            updatedAt = stamp,
            updatedBy = deviceIDBlocking(),
        )
        writeAnnotations(WritingAnnotationsFile(file.annotations + annotation), directory)
        annotation
    }

    suspend fun updateAnnotation(workID: UUID, annotation: WritingAnnotation): WritingAnnotation = io {
        chapterDirectory(workID, annotation.chapterID)
        val directory = liveWorkDirectory(workID)
        val file = readAnnotations(directory)
        val index = file.annotations.indexOfFirst { it.id == annotation.id }
        if (index < 0) throw WritingDocumentError.AnnotationNotFound(annotation.id)
        val saved = annotation
            .withAnchor(WritingAnnotationReanchor.clamped(annotation.anchor))
            .copy(updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeAnnotations(WritingAnnotationsFile(file.annotations.toMutableList().apply { set(index, saved) }), directory)
        saved
    }

    suspend fun deleteAnnotation(workID: UUID, annotationID: UUID): Unit = io {
        val directory = liveWorkDirectory(workID)
        val file = readAnnotations(directory)
        if (file.annotations.none { it.id == annotationID }) throw WritingDocumentError.AnnotationNotFound(annotationID)
        writeAnnotations(WritingAnnotationsFile(file.annotations.filter { it.id != annotationID }), directory)
    }

    /**
     * Places each of the chapter's notes against [bodyHTML]. Placed notes whose hint moved are
     * saved. Notes that cannot be placed are left untouched and returned in `lost`. Nothing here
     * is written to AO3.
     */
    suspend fun reanchorAnnotations(
        workID: UUID,
        chapterID: UUID,
        bodyHTML: String,
    ): WritingAnnotationReanchorReport = io {
        chapterDirectory(workID, chapterID)
        val directory = liveWorkDirectory(workID)
        val annotations = readAnnotations(directory).annotations.toMutableList()
        val placed = mutableListOf<WritingAnnotation>()
        val lost = mutableListOf<WritingAnnotation>()
        var changed = false
        for (index in annotations.indices) {
            val current = annotations[index]
            if (current.chapterID != chapterID) continue
            when (val outcome = WritingAnnotationReanchor.reanchor(current.anchor, bodyHTML)) {
                WritingReanchorOutcome.Lost -> lost += current
                is WritingReanchorOutcome.Placed -> {
                    if (current.anchor != outcome.anchor) {
                        annotations[index] = current.withAnchor(outcome.anchor)
                            .copy(updatedAt = stamp(), updatedBy = deviceIDBlocking())
                        changed = true
                    }
                    placed += annotations[index]
                }
            }
        }
        if (changed) writeAnnotations(WritingAnnotationsFile(annotations), directory)
        WritingAnnotationReanchorReport(placed = placed, lost = lost)
    }

    private fun readStoryNotes(directory: Path): WritingStoryNotesFile {
        val path = WritingDocumentPaths.storyNotes(directory)
        if (!exists(path)) return WritingStoryNotesFile(emptyList())
        return WritingDocumentIO.readJSON(WritingStoryNotesFile.serializer(), path)
    }

    private fun writeStoryNotes(file: WritingStoryNotesFile, directory: Path) {
        WritingDocumentIO.writeJSON(WritingStoryNotesFile.serializer(), file, WritingDocumentPaths.storyNotes(directory))
    }

    private fun readAnnotations(directory: Path): WritingAnnotationsFile {
        val path = WritingDocumentPaths.annotations(directory)
        if (!exists(path)) return WritingAnnotationsFile(emptyList())
        return WritingDocumentIO.readJSON(WritingAnnotationsFile.serializer(), path)
    }

    private fun writeAnnotations(file: WritingAnnotationsFile, directory: Path) {
        WritingDocumentIO.writeJSON(WritingAnnotationsFile.serializer(), file, WritingDocumentPaths.annotations(directory))
    }

    // endregion

    // region Beta copies (betas.json in each chapter folder; device-local, never sent to AO3)

    suspend fun listBetaCopies(workID: UUID, chapterID: UUID): List<BetaCopyRecord> = io {
        readBetaCopies(chapterDirectory(workID, chapterID))
            .sortedWith(compareByDescending<BetaCopyRecord> { it.sentAt }.thenBy { it.id.uuidString })
    }

    suspend fun recordBetaCopy(
        workID: UUID,
        chapterID: UUID,
        betaName: String,
        format: BetaCopyFormat,
        sentHTML: String,
    ): BetaCopyRecord = io {
        val folder = chapterDirectory(workID, chapterID)
        val copies = readBetaCopies(folder)
        val stamp = stamp()
        val record = BetaCopyRecord(
            id = UUID.randomUUID(),
            betaName = WritingText.trimWhitespaceAndNewlines(betaName),
            format = format,
            sentAt = stamp,
            sentHTML = sentHTML,
            returnedAt = null,
            status = BetaCopyStatus.WAITING,
            hasSnapshottedBeforeAccept = false,
            suggestions = emptyList(),
            comments = emptyList(),
            updatedAt = stamp,
            updatedBy = deviceIDBlocking(),
        )
        writeBetaCopies(copies + record, folder)
        record
    }

    suspend fun updateBetaCopy(workID: UUID, chapterID: UUID, copy: BetaCopyRecord): BetaCopyRecord = io {
        val folder = chapterDirectory(workID, chapterID)
        val copies = readBetaCopies(folder)
        val index = copies.indexOfFirst { it.id == copy.id }
        if (index < 0) throw WritingDocumentError.Corrupt("Beta copy ${copy.id.uuidString} not found")
        val updated = copy.copy(updatedAt = stamp(), updatedBy = deviceIDBlocking())
        writeBetaCopies(copies.toMutableList().apply { set(index, updated) }, folder)
        updated
    }

    suspend fun deleteBetaCopy(workID: UUID, chapterID: UUID, copyID: UUID): Unit = io {
        val folder = chapterDirectory(workID, chapterID)
        writeBetaCopies(readBetaCopies(folder).filter { it.id != copyID }, folder)
    }

    /**
     * Distinct beta names used across live works, most recently sent first; on a tie the
     * preferred work's names come first.
     */
    suspend fun recentBetaNames(preferringWorkID: UUID? = null): List<String> = io {
        data class Entry(val name: String, val sentAt: Instant, val sameWork: Boolean)
        val entries = mutableListOf<Entry>()
        for (workDirectory in uuidDirectories(root)) {
            if (!exists(WritingDocumentPaths.workFile(workDirectory))) continue
            if (exists(WritingDocumentPaths.deletionMarker(workDirectory))) continue
            val preferred = preferringWorkID?.let { workDirectory.fileName.toString() == it.uuidString } ?: false
            for (chapterDirectory in uuidDirectories(WritingDocumentPaths.chapters(workDirectory))) {
                if (exists(WritingDocumentPaths.deletionMarker(chapterDirectory))) continue
                val copies = runCatching { readBetaCopies(chapterDirectory) }.getOrDefault(emptyList())
                for (copy in copies) {
                    val trimmed = WritingText.trimWhitespaceAndNewlines(copy.betaName)
                    if (trimmed.isEmpty()) continue
                    entries += Entry(trimmed, copy.sentAt, preferred)
                }
            }
        }
        // localizedCaseInsensitiveCompare: the user's locale, case ignored, accents kept.
        val collator = Collator.getInstance().apply { strength = Collator.SECONDARY }
        entries.sortWith(
            compareByDescending<Entry> { it.sentAt }
                .thenByDescending { it.sameWork }
                .then { left, right -> collator.compare(left.name, right.name) },
        )
        val seen = HashSet<String>()
        entries.filter { seen.add(it.name.lowercase(Locale.ROOT)) }.map { it.name }
    }

    private fun readBetaCopies(chapterDirectory: Path): List<BetaCopyRecord> {
        val path = WritingDocumentPaths.betas(chapterDirectory)
        if (!exists(path)) return emptyList()
        return WritingDocumentIO.readJSON(WritingChapterBetasFile.serializer(), path).copies
    }

    private fun writeBetaCopies(copies: List<BetaCopyRecord>, chapterDirectory: Path) {
        WritingDocumentIO.writeJSON(
            WritingChapterBetasFile.serializer(), WritingChapterBetasFile(copies),
            WritingDocumentPaths.betas(chapterDirectory),
        )
    }

    // endregion

    // region Shared file helpers

    /** This install's id: `Writing/device-id`, made once and reused by every store on [root]. */
    suspend fun deviceID(): String = io { deviceIDBlocking() }

    private fun deviceIDBlocking(): String {
        deviceIDOverride?.let { return it }
        resolvedDeviceID?.let { return it }
        val path = WritingDocumentPaths.deviceID(root)
        if (exists(path)) {
            val stored = runCatching { WritingText.trimWhitespaceAndNewlines(WritingDocumentIO.readText(path)) }
                .getOrNull()
            if (!stored.isNullOrEmpty()) {
                resolvedDeviceID = stored
                return stored
            }
        }
        val created = UUID.randomUUID().uuidString
        WritingDocumentIO.writeText(created, path)
        resolvedDeviceID = created
        return created
    }

    /** iOS stores `Date`s as millisecond ISO-8601, so a value read back equals the one just made. */
    private fun stamp(): Instant = now().truncatedTo(ChronoUnit.MILLIS)

    private fun exists(path: Path): Boolean = Files.exists(path)

    private fun readWork(directory: Path): WritingWork =
        WritingDocumentIO.readJSON(WritingWork.serializer(), WritingDocumentPaths.workFile(directory))

    private fun writeWork(work: WritingWork, directory: Path) {
        WritingDocumentIO.writeJSON(WritingWork.serializer(), work, WritingDocumentPaths.workFile(directory))
    }

    private fun liveWorkDirectory(id: UUID): Path {
        settleDeletedWorks()
        val directory = WritingDocumentPaths.workDirectory(root, id)
        if (!exists(WritingDocumentPaths.workFile(directory))) throw WritingDocumentError.WorkNotFound(id)
        return directory
    }

    /** The work folder, still in the bin or live. Used when a deleted chapter is put back. */
    private fun directoryContainingWork(id: UUID): Path {
        settleDeletedWorks()
        val live = WritingDocumentPaths.workDirectory(root, id)
        if (exists(WritingDocumentPaths.workFile(live))) return live
        val deleted = WritingDocumentPaths.deletedWorkDirectory(root, id)
        if (exists(WritingDocumentPaths.workFile(deleted))) return deleted
        throw WritingDocumentError.WorkNotFound(id)
    }

    private fun isExpired(date: Instant, now: Instant): Boolean = date.plus(RETENTION).isBefore(now)

    /** Finishes a work delete that crashed after its marker was written. */
    private fun settleDeletedWorks() {
        for (directory in uuidDirectories(root)) {
            if (!exists(WritingDocumentPaths.deletionMarker(directory))) continue
            val id = WritingDocumentPaths.parseUUID(directory.fileName.toString()) ?: continue
            val destination = WritingDocumentPaths.deletedWorkDirectory(root, id)
            if (exists(destination)) continue
            moveWithoutOverwrite(directory, destination)
        }
    }

    private fun readDeletionMarker(directory: Path): WritingDeletionMarker? {
        val path = WritingDocumentPaths.deletionMarker(directory)
        if (!exists(path)) return null
        return WritingDocumentIO.readJSON(WritingDeletionMarker.serializer(), path)
    }

    private fun writeDeletionMarker(directory: Path, workID: UUID?, chapterIndex: Int?) {
        val stamp = stamp()
        val marker = WritingDeletionMarker(
            deletedAt = stamp,
            updatedAt = stamp,
            updatedBy = deviceIDBlocking(),
            workID = workID,
            chapterIndex = chapterIndex,
        )
        WritingDocumentIO.writeJSON(WritingDeletionMarker.serializer(), marker, WritingDocumentPaths.deletionMarker(directory))
    }

    /** Folders whose name is a UUID, hidden entries and plain files skipped (iOS `uuidDirectories`). */
    private fun uuidDirectories(directory: Path): List<Path> {
        if (!exists(directory)) return emptyList()
        return visibleEntries(directory).filter { path ->
            WritingDocumentIO.isDirectory(path) && WritingDocumentPaths.parseUUID(path.fileName.toString()) != null
        }
    }

    private fun visibleEntries(directory: Path): List<Path> =
        Files.newDirectoryStream(directory).use { stream ->
            stream.filter { !it.fileName.toString().startsWith(".") }.sortedBy { it.fileName.toString() }
        }

    private fun moveWithoutOverwrite(source: Path, destination: Path) {
        if (exists(destination)) throw WritingDocumentError.Corrupt(destination.fileName.toString())
        Files.createDirectories(destination.parent)
        Files.move(source, destination)
    }

    /** `FileManager.removeItem`: a folder and everything in it; links are removed, not followed. */
    private fun removeItem(path: Path) {
        if (WritingDocumentIO.isDirectory(path)) {
            Files.newDirectoryStream(path).use { stream -> stream.toList() }.forEach(::removeItem)
        }
        Files.delete(path)
    }

    private suspend fun <T> io(block: () -> T): T = withContext(dispatcher) { block() }

    // endregion

    companion object {
        /** First text save after a quiet stretch of this long keeps the previous body. */
        val AUTOMATIC_VERSION_GAP: Duration = Duration.ofMinutes(10)
        const val RETAINED_AUTOMATIC_VERSIONS = 20

        /** Recently Deleted entries, and destructive version snapshots, older than this go. */
        val RETENTION: Duration = Duration.ofDays(30)

        /** Swift's `Date.distantFuture` (the year 4001): a deletion with no recorded date never expires. */
        val DISTANT_FUTURE: Instant = Instant.parse("4001-01-01T00:00:00Z")

        /** One serial lane for every store's disk work, the way one iOS actor runs one call at a time. */
        val diskDispatcher: CoroutineDispatcher = Dispatchers.IO.limitedParallelism(1)

        /** `filesDir/Writing/`, the Android home of iOS's Application Support `Writing/`. */
        fun defaultRoot(filesDir: Path): Path = filesDir.resolve(WritingDocumentPaths.DIRECTORY_NAME)
    }
}
