package io.github.cidy02.kudos.writing.store

import java.time.Instant
import java.util.UUID
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/*
 * Local manuscripts for the Writing Studio (iOS Models/WritingDocument.swift, T-574a).
 *
 * One folder per work under `filesDir/Writing/`. AO3 ids are optional, so a document exists with
 * no account. Annotations are private: nothing in this package posts them. Every record carries
 * `updatedAt` and `updatedBy` (this install's device id) so a later sync can stamp the file
 * without a migration. `bodySavedAt` is the chapter-text clock for the ten-minute version rule; a
 * title or notes edit does not move it.
 *
 * Property names are the JSON keys iOS writes, so a manuscript folder written on one platform
 * reads on the other. Optional properties are left out of the file when null, as Swift's
 * synthesized Codable does.
 */

/** iOS `WritingDocumentError`. Each case is a value, so tests can compare thrown errors. */
sealed class WritingDocumentError(message: String) : Exception(message) {
    data class WorkNotFound(val id: UUID) : WritingDocumentError("Work ${id.uuidString} not found")
    data class ChapterNotFound(val id: UUID) : WritingDocumentError("Chapter ${id.uuidString} not found")
    data class VersionNotFound(val id: UUID) : WritingDocumentError("Version ${id.uuidString} not found")
    data class StoryNoteNotFound(val id: UUID) : WritingDocumentError("Story note ${id.uuidString} not found")
    data class AnnotationNotFound(val id: UUID) : WritingDocumentError("Note ${id.uuidString} not found")
    data class NotInRecentlyDeleted(val id: UUID) :
        WritingDocumentError("${id.uuidString} is not in Recently Deleted")
    data object ChapterOrderMismatch : WritingDocumentError("Chapter order does not match the work")
    data object InvalidAnchor : WritingDocumentError("Invalid note anchor")
    data class Corrupt(val detail: String) : WritingDocumentError("Corrupt: $detail")
}

@Serializable
enum class WritingChapterStatus {
    @SerialName("local") LOCAL,
    @SerialName("ao3Draft") AO3_DRAFT,
    @SerialName("posted") POSTED,
}

/** Why a chapter save is happening. Destructive saves always keep the previous text. */
enum class WritingChapterSaveKind {
    /** Snapshot the previous body only when this is the first text save in ten minutes. */
    EDIT,

    /**
     * Replacing the text from outside the editor: paste-report undo, a beta's copy, or restoring
     * an older version. The previous body is kept for 30 days.
     */
    DESTRUCTIVE,
}

@Serializable
enum class WritingVersionCause {
    @SerialName("automatic") AUTOMATIC,
    @SerialName("destructive") DESTRUCTIVE,
}

@Serializable
enum class WritingStoryNoteKind(val rawValue: String) {
    @SerialName("character") CHARACTER("character"),
    @SerialName("place") PLACE("place"),
    @SerialName("canon") CANON("canon"),
    @SerialName("timeline") TIMELINE("timeline"),
    @SerialName("other") OTHER("other"),
}

@Serializable
enum class WritingAnnotationKind {
    @SerialName("note") NOTE,
    @SerialName("tk") TK,
}

@Serializable
data class WritingWork(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    val title: String,
    val ao3WorkID: Int? = null,
    @Serializable(with = WritingInstantSerializer::class) val createdAt: Instant,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
    val chapterOrder: List<@Serializable(with = WritingUUIDSerializer::class) UUID>,
)

@Serializable
data class WritingChapter(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    val title: String,
    val summary: String,
    val notesBefore: String,
    val notesAfter: String,
    val ao3ChapterID: Int? = null,
    val status: WritingChapterStatus,
    /** AO3's word count of `body.html`, so a chapter list does not reread the text. */
    val wordCount: Int,
    /** When `body.html` was last written. The ten-minute rule reads this, not `updatedAt`. */
    @Serializable(with = WritingInstantSerializer::class) val bodySavedAt: Instant,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
)

data class WritingChapterDocument(
    val chapter: WritingChapter,
    val bodyHTML: String,
)

@Serializable
data class WritingChapterVersion(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    val cause: WritingVersionCause,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
)

@Serializable
data class WritingStoryNote(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    val kind: WritingStoryNoteKind,
    val name: String,
    val detail: String,
    val pinned: Boolean,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
)

/**
 * A private note anchored in `body.html`. The quote is a slice of that HTML, tags included.
 * `utf16Offset` is only a hint: placement uses the quote, then the prefix and suffix. Kotlin
 * string indices are UTF-16 code units, the same unit iOS stores.
 */
@Serializable
data class WritingAnnotation(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    @Serializable(with = WritingUUIDSerializer::class) val chapterID: UUID,
    val quote: String,
    val prefix: String,
    val suffix: String,
    val utf16Offset: Int,
    val text: String,
    @Serializable(with = WritingInstantSerializer::class) val createdAt: Instant,
    @Serializable(with = WritingInstantSerializer::class) val resolvedAt: Instant? = null,
    val kind: WritingAnnotationKind,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
) {
    val anchor: WritingAnnotationAnchor
        get() = WritingAnnotationAnchor(quote = quote, prefix = prefix, suffix = suffix, utf16Offset = utf16Offset)

    fun withAnchor(anchor: WritingAnnotationAnchor): WritingAnnotation = copy(
        quote = anchor.quote,
        prefix = anchor.prefix,
        suffix = anchor.suffix,
        utf16Offset = anchor.utf16Offset,
    )
}

data class WritingAnnotationAnchor(
    val quote: String,
    val prefix: String,
    val suffix: String,
    val utf16Offset: Int,
)

sealed interface WritingReanchorOutcome {
    data class Placed(val anchor: WritingAnnotationAnchor) : WritingReanchorOutcome
    data object Lost : WritingReanchorOutcome
}

@Serializable
data class WritingStoryNotesFile(val notes: List<WritingStoryNote>)

@Serializable
data class WritingAnnotationsFile(val annotations: List<WritingAnnotation>)

@Serializable
data class WritingDeletionMarker(
    @Serializable(with = WritingInstantSerializer::class) val deletedAt: Instant,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
    @Serializable(with = WritingUUIDSerializer::class) val workID: UUID? = null,
    val chapterIndex: Int? = null,
)

data class WritingDeletedItem(
    val id: UUID,
    val kind: Kind,
    val title: String,
    val deletedAt: Instant,
) {
    sealed interface Kind {
        data object Work : Kind

        /** `workID` is null only when a crashed delete left the chapter with no marker. */
        data class Chapter(val workID: UUID?) : Kind
    }
}

data class WritingAnnotationReanchorReport(
    val placed: List<WritingAnnotation>,
    val lost: List<WritingAnnotation>,
)

/** Swift's `UUID.uuidString`: upper-case, the spelling iOS uses for folder names and JSON. */
val UUID.uuidString: String
    get() = toString().uppercase(java.util.Locale.ROOT)
