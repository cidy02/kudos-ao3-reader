package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingDocumentError
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.StudioDateCopy
import io.github.cidy02.kudos.writing.studio.documents.StudioChapterBadgeStatus
import io.github.cidy02.kudos.writing.studio.documents.StudioWorkItem
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.util.UUID

/** iOS `StudioWorkChapterItem`: one chapter row in Work Files. */
data class StudioWorkChapterItem(
    val id: String,
    val position: Int,
    val title: String,
    val badge: StudioChapterBadgeStatus,
    val wordCount: Int? = null,
    val dateText: String? = null,
    val updatedAt: Instant? = null,
    val localWorkID: UUID? = null,
    val localChapterID: UUID? = null,
    val ao3WorkID: Long? = null,
    val ao3ChapterID: Long? = null,
) {
    val displayTitle: String get() = "$position. $shortTitle"

    val shortTitle: String get() = WritingText.trimWhitespaceAndNewlines(title).ifEmpty { "Untitled" }

    val canEditLocally: Boolean get() = localWorkID != null && localChapterID != null

    fun metaLine(
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        if (badge == StudioChapterBadgeStatus.Planned) return "Planned"
        val parts = mutableListOf<String>()
        if (wordCount != null && wordCount > 0) parts += StudioWorkItem.wordCountLabel(wordCount)
        val date = dateText
        val edited = updatedAt
        when {
            badge == StudioChapterBadgeStatus.Posted && !date.isNullOrEmpty() ->
                parts += StudioDateCopy.shortAO3Date(date, now, zone, locale)
            edited != null -> parts += "edited ${StudioDateCopy.shortDate(edited, now, zone, locale)}"
            !date.isNullOrEmpty() -> {
                val formatted = StudioDateCopy.shortAO3Date(date, now, zone, locale)
                parts += if (badge == StudioChapterBadgeStatus.AO3Draft) "edited $formatted" else formatted
            }
        }
        return if (parts.isEmpty()) "Ready to edit" else parts.joinToString(" · ")
    }
}

/** iOS `StudioWorkFilesLogic`: chapter merging and the local chapter operations behind Work Files. */
object StudioWorkFilesLogic {
    enum class MoveDirection { Up, Down }

    /**
     * AO3's chapters first, each with the manuscript chapter linked to it; then the manuscript's unlinked chapters. A
     * draft-only work with nothing to list shows one Draft row.
     */
    fun mergeChapters(
        localWorkID: UUID?,
        localChapters: List<WritingChapter>,
        ao3WorkID: Long?,
        ao3Chapters: List<AO3ChapterRef>,
        isAO3DraftWork: Boolean,
        ao3DraftWordCount: Int? = null,
        ao3DraftDateText: String? = null,
    ): List<StudioWorkChapterItem> {
        val matched = HashSet<UUID>()
        val result = mutableListOf<StudioWorkChapterItem>()

        for (ref in ao3Chapters) {
            val local = localChapters.firstOrNull { it.ao3ChapterID?.toLong() == ref.chapterId }
            if (local != null) matched += local.id
            val status = when {
                local != null -> badgeStatus(local)
                ref.dateText.isEmpty() && isAO3DraftWork -> StudioChapterBadgeStatus.AO3Draft
                else -> StudioChapterBadgeStatus.Posted
            }
            val cleaned = cleanedAO3ChapterTitle(ref.title, ref.position)
            val title = local?.title?.takeIf { WritingText.trimWhitespaceAndNewlines(it).isNotEmpty() } ?: cleaned
            result += StudioWorkChapterItem(
                id = "ao3-ch-${ref.chapterId}",
                position = result.size + 1,
                title = title,
                badge = status,
                wordCount = local?.wordCount,
                dateText = ref.dateText.ifEmpty { null },
                updatedAt = local?.updatedAt,
                localWorkID = if (local != null) localWorkID else null,
                localChapterID = local?.id,
                ao3WorkID = ao3WorkID,
                ao3ChapterID = ref.chapterId,
            )
        }

        for (local in localChapters) {
            if (local.id in matched) continue
            result += StudioWorkChapterItem(
                id = "local-ch-${local.id.uuidString}",
                position = result.size + 1,
                title = local.title,
                badge = badgeStatus(local),
                wordCount = local.wordCount,
                updatedAt = local.updatedAt,
                localWorkID = localWorkID,
                localChapterID = local.id,
                ao3WorkID = ao3WorkID,
                ao3ChapterID = local.ao3ChapterID?.toLong(),
            )
        }

        if (result.isEmpty() && isAO3DraftWork && ao3WorkID != null) {
            result += StudioWorkChapterItem(
                id = "ao3-draft-work-$ao3WorkID",
                position = 1,
                title = "Draft",
                badge = StudioChapterBadgeStatus.AO3Draft,
                wordCount = ao3DraftWordCount,
                dateText = ao3DraftDateText,
                ao3WorkID = ao3WorkID,
            )
        }
        return result
    }

    fun badgeStatus(chapter: WritingChapter): StudioChapterBadgeStatus = when (chapter.status) {
        WritingChapterStatus.POSTED -> StudioChapterBadgeStatus.Posted
        WritingChapterStatus.AO3_DRAFT -> StudioChapterBadgeStatus.AO3Draft
        WritingChapterStatus.LOCAL ->
            if (chapter.wordCount == 0) StudioChapterBadgeStatus.Planned else StudioChapterBadgeStatus.OnDevice
    }

    fun canMove(chapterID: UUID, direction: MoveDirection, localChapters: List<WritingChapter>): Boolean {
        val index = localChapters.indexOfFirst { it.id == chapterID }
        if (index < 0) return false
        return when (direction) {
            MoveDirection.Up -> index > 0
            MoveDirection.Down -> index < localChapters.size - 1
        }
    }

    suspend fun renameChapter(store: WritingDocumentStore, workID: UUID, chapterID: UUID, title: String): WritingChapter {
        val document = store.loadChapter(workID, chapterID)
        val updated = document.chapter.copy(title = WritingText.trimWhitespaceAndNewlines(title))
        return store.saveChapter(workID, updated, document.bodyHTML).chapter
    }

    /** A copy titled "<title> Copy" (or "Copy"), as a chapter on this device only, placed right after its source. */
    suspend fun duplicateChapter(store: WritingDocumentStore, workID: UUID, chapterID: UUID): WritingChapter {
        val source = store.loadChapter(workID, chapterID)
        val workBefore = store.openWork(workID)
        val baseTitle = WritingText.trimWhitespaceAndNewlines(source.chapter.title)
        val copyTitle = if (baseTitle.isEmpty()) "Copy" else "$baseTitle Copy"

        val added = store.addChapter(workID, copyTitle)
        val copy = added.copy(
            summary = source.chapter.summary,
            notesBefore = source.chapter.notesBefore,
            notesAfter = source.chapter.notesAfter,
            status = WritingChapterStatus.LOCAL,
            ao3ChapterID = null,
        )
        val saved = store.saveChapter(workID, copy, source.bodyHTML)

        val sourceIndex = workBefore.chapterOrder.indexOf(chapterID)
        if (sourceIndex >= 0) {
            val nextOrder = workBefore.chapterOrder.toMutableList()
            nextOrder.add(sourceIndex + 1, saved.chapter.id)
            store.reorderChapters(workID, nextOrder)
        }
        return saved.chapter
    }

    suspend fun moveChapter(store: WritingDocumentStore, workID: UUID, chapterID: UUID, direction: MoveDirection): WritingWork {
        val work = store.openWork(workID)
        val index = work.chapterOrder.indexOf(chapterID)
        if (index < 0) throw WritingDocumentError.ChapterNotFound(chapterID)
        val target = if (direction == MoveDirection.Up) index - 1 else index + 1
        if (target !in work.chapterOrder.indices) return work
        val order = work.chapterOrder.toMutableList()
        order[index] = order[target].also { order[target] = order[index] }
        return store.reorderChapters(workID, order)
    }

    suspend fun deleteChapter(store: WritingDocumentStore, workID: UUID, chapterID: UUID) {
        store.deleteChapter(workID, chapterID)
    }

    fun storyNoteKindTitle(kind: WritingStoryNoteKind): String = when (kind) {
        WritingStoryNoteKind.CHARACTER -> "Character"
        WritingStoryNoteKind.PLACE -> "Place"
        WritingStoryNoteKind.CANON -> "Canon"
        WritingStoryNoteKind.TIMELINE -> "Timeline"
        WritingStoryNoteKind.OTHER -> "Note"
    }

    fun storyNoteMetaLine(note: WritingStoryNote, deviceBadge: String): String {
        val wordCount = note.detail.split(Regex("\\s+")).count { it.isNotEmpty() }
        return listOfNotNull(
            storyNoteKindTitle(note.kind),
            if (wordCount > 0) StudioWorkItem.wordCountLabel(wordCount) else null,
            if (note.pinned) "Pinned" else null,
            deviceBadge,
        ).joinToString(" · ")
    }

    fun workDetailsSubtitle(
        postedDateText: String?,
        isAO3Draft: Boolean,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val raw = postedDateText?.let { WritingText.trimWhitespaceAndNewlines(it) }
        if (!raw.isNullOrEmpty()) {
            return "Summary, tags, rating, notes · as posted ${StudioDateCopy.shortAO3Date(raw, now, zone, locale)}"
        }
        if (isAO3Draft) return "Summary, tags, rating, notes · AO3 draft"
        return "Summary, tags, rating, notes"
    }

    private fun cleanedAO3ChapterTitle(title: String, position: Int): String {
        val trimmed = WritingText.trimWhitespaceAndNewlines(title)
        return if (trimmed == "Chapter $position") "" else trimmed
    }
}
