package io.github.cidy02.kudos.writing.store

import java.time.Instant
import java.util.UUID
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/*
 * The stored part of beta reading (iOS Features/Writing/Beta/BetaReadingModels.swift, T-576f):
 * the records kept in `chapters/<chapter id>/betas.json`. Device-local, never sent to AO3.
 * The sheet's copy, file names and .docx parsing belong to the beta-reading package; only what
 * the store reads and writes is here, with the same JSON keys as iOS.
 */

/** Export format offered when sending a chapter to a beta reader. */
@Serializable
enum class BetaCopyFormat(val rawValue: String) {
    @SerialName("docx") DOCX("docx"),
    @SerialName("pdf") PDF("pdf"),
    ;

    /** Only `.docx` round-trips edits and comments back into Kudos. */
    val supportsReturnImport: Boolean get() = this == DOCX
}

/** Lifecycle state shown on the chip for each beta copy in "With your betas". */
@Serializable
enum class BetaCopyStatus {
    @SerialName("waiting") WAITING,
    @SerialName("cameBack") CAME_BACK,
    @SerialName("reviewed") REVIEWED,
}

/** Handling state for one suggested edit in a returned beta copy. */
@Serializable
enum class BetaSuggestionState {
    @SerialName("pending") PENDING,
    @SerialName("accepted") ACCEPTED,
    @SerialName("rejected") REJECTED,
    @SerialName("unplaceable") UNPLACEABLE,
    @SerialName("dismissed") DISMISSED,
    ;

    val isHandled: Boolean get() = this == ACCEPTED || this == REJECTED || this == DISMISSED
}

/** One suggested edit extracted from a beta's returned `.docx` (tracked or untracked). */
@Serializable
data class BetaSuggestionItem(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID = UUID.randomUUID(),
    val author: String,
    @Serializable(with = WritingInstantSerializer::class) val date: Instant? = null,
    val isTracked: Boolean,
    val paragraphIndex: Int,
    /** Sent paragraph plain text (empty when `isWholeParagraphAddition` is true). */
    val paragraphText: String,
    /** Up to 32 characters before `paragraphText` in the sent document plain text. */
    val paragraphPrefix: String,
    /** Up to 32 characters after `paragraphText` in the sent document plain text. */
    val paragraphSuffix: String,
    /** UTF-16 offset of `paragraphText` in the sent document plain text. */
    val paragraphUTF16Offset: Int,
    /** UTF-16 start offset of `deletedText` within `paragraphText`. */
    val editStartUTF16: Int,
    /** UTF-16 end offset of `deletedText` within `paragraphText`. */
    val editEndUTF16: Int,
    val deletedText: String,
    val insertedText: String,
    /** Up to 32 characters of `paragraphText` immediately before `editStartUTF16`. */
    val localPrefix: String,
    /** Up to 32 characters of `paragraphText` immediately after `editEndUTF16`. */
    val localSuffix: String,
    /** True when the beta added a brand-new paragraph not present in the sent copy. */
    val isWholeParagraphAddition: Boolean = false,
    val state: BetaSuggestionState = BetaSuggestionState.PENDING,
) {
    /** Plain text offered when the writer taps Copy on an unplaceable suggestion. */
    val copyableText: String get() = insertedText.ifEmpty { deletedText }

    /** Anchor for locating the sent paragraph inside the current plain text. */
    val paragraphAnchor: WritingAnnotationAnchor
        get() = WritingAnnotationAnchor(
            quote = paragraphText,
            prefix = paragraphPrefix,
            suffix = paragraphSuffix,
            utf16Offset = paragraphUTF16Offset,
        )
}

/** One comment extracted from a beta's returned `.docx`, linked to a chapter note. */
@Serializable
data class BetaCommentItem(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID = UUID.randomUUID(),
    val sourceCommentID: String? = null,
    val author: String,
    @Serializable(with = WritingInstantSerializer::class) val date: Instant? = null,
    val quote: String,
    val text: String,
    val paragraphIndex: Int,
    val characterOffsetUTF16: Int,
    /** Linked `WritingAnnotation.id` created when the copy came back. */
    @Serializable(with = WritingUUIDSerializer::class) val annotationID: UUID? = null,
    val isDone: Boolean = false,
) {
    /** Text saved on the `.note` annotation (prefixed with the beta's name). */
    val annotationNoteText: String
        get() {
            val trimmedAuthor = WritingText.trimWhitespaceAndNewlines(author)
            val trimmedText = WritingText.trimWhitespaceAndNewlines(text)
            if (trimmedAuthor.isEmpty()) return trimmedText
            if (trimmedText.startsWith("$trimmedAuthor:")) return trimmedText
            return "$trimmedAuthor: $trimmedText"
        }
}

/** Persisted record of one beta copy sent from a chapter, stored in `betas.json`. */
@Serializable
data class BetaCopyRecord(
    @Serializable(with = WritingUUIDSerializer::class) val id: UUID,
    val betaName: String,
    val format: BetaCopyFormat,
    @Serializable(with = WritingInstantSerializer::class) val sentAt: Instant,
    val sentHTML: String,
    @Serializable(with = WritingInstantSerializer::class) val returnedAt: Instant? = null,
    val status: BetaCopyStatus,
    val hasSnapshottedBeforeAccept: Boolean,
    val suggestions: List<BetaSuggestionItem>,
    val comments: List<BetaCommentItem>,
    @Serializable(with = WritingInstantSerializer::class) val updatedAt: Instant,
    val updatedBy: String,
) {
    val pendingSuggestions: List<BetaSuggestionItem>
        get() = suggestions.filter { it.state == BetaSuggestionState.PENDING }

    val openComments: List<BetaCommentItem>
        get() = comments.filter { !it.isDone }

    val remainingCount: Int
        get() = suggestions.count { !it.state.isHandled } + openComments.size

    val isFullyHandled: Boolean get() = remainingCount == 0

    /** iOS `refreshStatusFromItems()`: `.reviewed` once every returned card is handled. */
    fun refreshedStatusFromItems(): BetaCopyRecord {
        if (returnedAt == null) return this
        return copy(status = if (isFullyHandled) BetaCopyStatus.REVIEWED else BetaCopyStatus.CAME_BACK)
    }
}

/** On-disk envelope for a chapter's beta records (`chapters/<chapterID>/betas.json`). */
@Serializable
data class WritingChapterBetasFile(val copies: List<BetaCopyRecord>)
