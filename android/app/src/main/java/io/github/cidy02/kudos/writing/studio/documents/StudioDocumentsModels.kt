package io.github.cidy02.kudos.writing.studio.documents

import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.editor.grouped
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.studio.StudioDateCopy
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.util.UUID

/** iOS `StudioDocumentsMode`: the Pages | Files switch at the top of Documents. */
enum class StudioDocumentsMode(val rawValue: String, val title: String) {
    Pages("pages", "Pages"),
    Files("files", "Files"),
}

/** iOS `StudioDocumentsFilterChip`: the chips on Pages. */
enum class StudioDocumentsFilterChip(val rawValue: String, val title: String) {
    All("all", "All"),
    Drafts("drafts", "Drafts"),
    Posted("posted", "Posted"),
    Gifts("gifts", "Gifts"),
}

/** iOS `StudioFilesSort`: how Files orders the work folders. */
enum class StudioFilesSort(val rawValue: String, val title: String) {
    Edited("edited", "Edited"),
    Title("title", "Title"),
    Words("words", "Words"),
}

/** iOS `StudioFolderBadge`: where a folder's writing lives (`Studio-Files`). */
enum class StudioFolderBadge {
    Posted,
    AO3Draft,
    OnDevice;

    /** The pill's text. [deviceBadge] is the device's pill label (iOS passes `ThisDevice.name`). */
    fun title(deviceBadge: String): String = when (this) {
        Posted -> "Posted"
        AO3Draft -> "AO3 draft"
        OnDevice -> deviceBadge
    }

    fun legendDescription(deviceName: String): String = when (this) {
        Posted -> "live on AO3"
        AO3Draft -> "saved as an AO3 draft"
        OnDevice -> "only on this $deviceName"
    }
}

/** iOS `StudioLocalWorkSnapshot`: one manuscript as read from the store. */
data class StudioLocalWorkSnapshot(
    val work: WritingWork,
    val chapters: List<WritingChapter>,
    val storyNotes: List<WritingStoryNote> = emptyList(),
    /** Plain-text excerpt per chapter id, for the Recent cards on Pages. */
    val chapterExcerpts: Map<UUID, String> = emptyMap(),
)

/** iOS `StudioChapterCount`: AO3's `"posted/expected"` chapter text (`3/8`, `3/?`, `7/7`). */
data class StudioChapterCount(val posted: Int?, val expected: Int?) {
    companion object {
        fun parse(raw: String): StudioChapterCount {
            val trimmed = WritingText.trimWhitespaceAndNewlines(raw)
            if (trimmed.isEmpty()) return StudioChapterCount(null, null)
            val parts = trimmed.split("/", limit = 2)
            val posted = parts[0].trim(' ', '\t').toIntOrNullSwift()
            val expected = if (parts.size > 1) parts[1].trim(' ', '\t').toIntOrNullSwift() else null
            return StudioChapterCount(posted, expected)
        }

        /** Swift's `Int(_:)`: an optional sign then digits only. */
        private fun String.toIntOrNullSwift(): Int? = if (isEmpty()) null else toIntOrNull()
    }
}

/**
 * iOS `StudioWorkItem`: one work, merging a manuscript folder on this device with its AO3 posted work and AO3 draft
 * when they are linked by `ao3WorkID`.
 *
 * Android's [AO3WorkSummary] does not carry gift recipients yet, so they travel beside it ([postedGiftRecipients],
 * [draftGiftRecipients]); the catalog fills them from what it is given.
 */
data class StudioWorkItem(
    val id: String,
    val localWork: WritingWork? = null,
    val localChapters: List<WritingChapter> = emptyList(),
    val storyNotes: List<WritingStoryNote> = emptyList(),
    val chapterExcerpts: Map<UUID, String> = emptyMap(),
    val ao3PostedWork: AO3WorkSummary? = null,
    val ao3DraftWork: AO3WorkSummary? = null,
    val ao3DraftDaysLeft: Int? = null,
    val postedGiftRecipients: List<String> = emptyList(),
    val draftGiftRecipients: List<String> = emptyList(),
) {
    val ao3WorkID: Long? get() = ao3PostedWork?.id ?: ao3DraftWork?.id ?: localWork?.ao3WorkID?.toLong()

    /** The linked work's rating as AO3 last listed it; null while that listing is not loaded. */
    val ao3Rating: String? get() = (ao3PostedWork ?: ao3DraftWork)?.rating

    val title: String
        get() {
            for (candidate in listOf(localWork?.title, ao3PostedWork?.title, ao3DraftWork?.title)) {
                val trimmed = WritingText.trimWhitespaceAndNewlines(candidate.orEmpty())
                if (trimmed.isNotEmpty()) return trimmed
            }
            return "Untitled"
        }

    val isPostedOnAO3: Boolean get() = ao3PostedWork != null
    val isAO3Draft: Boolean get() = ao3DraftWork != null
    val isLocalOnly: Boolean get() = ao3WorkID == null && localWork != null
    val hasLocalCopy: Boolean get() = localWork != null

    val hasPostedBadge: Boolean
        get() = ao3PostedWork != null || localChapters.any { it.status == WritingChapterStatus.POSTED }

    val hasAO3DraftBadge: Boolean
        get() = ao3DraftWork != null || localChapters.any { it.status == WritingChapterStatus.AO3_DRAFT }

    val hasOnDeviceBadge: Boolean
        get() {
            if (localWork == null) return false
            if (!hasPostedBadge && !hasAO3DraftBadge) return true
            return localChapters.any { it.status == WritingChapterStatus.LOCAL }
        }

    val folderBadges: List<StudioFolderBadge>
        get() = buildList {
            if (hasPostedBadge) add(StudioFolderBadge.Posted)
            if (hasAO3DraftBadge) add(StudioFolderBadge.AO3Draft)
            if (hasOnDeviceBadge) add(StudioFolderBadge.OnDevice)
        }

    val hasDraftContent: Boolean
        get() = ao3DraftWork != null || isLocalOnly ||
            localChapters.any { it.status == WritingChapterStatus.AO3_DRAFT || it.status == WritingChapterStatus.LOCAL }

    val isGift: Boolean
        get() = (ao3PostedWork != null && postedGiftRecipients.isNotEmpty()) ||
            (ao3DraftWork != null && draftGiftRecipients.isNotEmpty())

    /**
     * A single-chapter local document with no AO3 work and no story notes lives under Loose Drafts; multi-chapter
     * works, works with story notes, and AO3 works live under Manuscripts.
     */
    val isLooseDraft: Boolean
        get() = ao3WorkID == null && localWork != null && localChapters.size <= 1 && storyNotes.isEmpty()

    val isCompleteOnAO3: Boolean
        get() {
            val posted = ao3PostedWork ?: return false
            posted.isComplete?.let { return it }
            val counts = StudioChapterCount.parse(posted.chapters)
            val postedCount = counts.posted
            val expected = counts.expected
            if (postedCount != null && expected != null) return postedCount >= expected && expected > 0
            return false
        }

    val parsedAO3Chapters: StudioChapterCount
        get() = StudioChapterCount.parse(ao3PostedWork?.chapters ?: ao3DraftWork?.chapters ?: "")

    val totalWordCount: Int
        get() {
            val localTotal = localChapters.sumOf { it.wordCount }
            ao3PostedWork?.wordCount?.let { ao3Words ->
                val hasPostedLocal = localChapters.any { it.status == WritingChapterStatus.POSTED }
                if (hasPostedLocal) return maxOf(ao3Words, localTotal)
                val unpostedLocal = localChapters.filter { it.status != WritingChapterStatus.POSTED }.sumOf { it.wordCount }
                return maxOf(localTotal, ao3Words + unpostedLocal)
            }
            ao3DraftWork?.wordCount?.let { return maxOf(it, localTotal) }
            return localTotal
        }

    val chapterCountForDisplay: Int
        get() {
            val parsed = parsedAO3Chapters
            val ao3Count = maxOf(parsed.expected ?: 0, parsed.posted ?: 0)
            val combined = maxOf(ao3Count, localChapters.size)
            if (combined > 0) return combined
            return if (ao3DraftWork != null) 1 else 0
        }

    val lastEditedDate: Instant
        get() {
            val candidates = mutableListOf<Instant>()
            localWork?.updatedAt?.let { candidates += it }
            candidates += localChapters.map { it.updatedAt }
            ao3PostedWork?.let { StudioDateCopy.ao3Instant(it.updatedDate) }?.let { candidates += it }
            ao3DraftWork?.let { StudioDateCopy.ao3Instant(it.updatedDate) }?.let { candidates += it }
            return candidates.maxOrNull() ?: Instant.MIN
        }

    val primaryFandom: String?
        get() {
            val fandoms = ao3PostedWork?.fandoms ?: ao3DraftWork?.fandoms ?: emptyList()
            return fandoms.firstOrNull { WritingText.trimWhitespaceAndNewlines(it).isNotEmpty() }
        }

    fun manuscriptStateLine(deviceName: String): String {
        ao3PostedWork?.let { return postedStateLine(it) }
        ao3DraftWork?.let { draft ->
            val parts = mutableListOf("AO3 draft")
            ao3DraftDaysLeft?.let { days -> parts += if (days == 1) "1 day left" else "$days days left" }
            val words = maxOf(draft.wordCount ?: 0, localChapters.sumOf { it.wordCount })
            if (words > 0) parts += wordCountLabel(words)
            return parts.joinToString(" · ")
        }
        val parts = mutableListOf("On this $deviceName")
        if (localChapters.isNotEmpty()) parts += chapterCountLabel(localChapters.size)
        val words = totalWordCount
        if (words > 0) parts += wordCountLabel(words)
        return parts.joinToString(" · ")
    }

    /** The Work Files header line: `In progress · 3 of 8 posted · 9,800 words · last posted Oct 20`. */
    fun workFilesStateLine(
        deviceName: String,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val posted = ao3PostedWork ?: return manuscriptStateLine(deviceName)
        val counts = StudioChapterCount.parse(posted.chapters)
        val ao3Words = posted.wordCount ?: totalWordCount
        val parts = mutableListOf<String>()
        if (isCompleteOnAO3) {
            parts += "Complete"
            val count = counts.posted ?: counts.expected
            if (count != null && count > 0) parts += chapterCountLabel(count)
        } else {
            parts += "In progress"
            val postedCount = counts.posted
            val expected = counts.expected
            if (postedCount != null && expected != null) {
                parts += "$postedCount of $expected posted"
            } else if (postedCount != null) {
                parts += "$postedCount posted"
            }
        }
        if (ao3Words > 0) parts += wordCountLabel(ao3Words)
        val updated = WritingText.trimWhitespaceAndNewlines(posted.updatedDate)
        if (updated.isNotEmpty()) {
            parts += "last posted ${StudioDateCopy.shortAO3Date(updated, now, zone, locale)}"
        }
        return parts.joinToString(" · ")
    }

    fun looseDraftMetaLine(deviceName: String): String {
        val words = totalWordCount
        if (words == 0) return "Not started · only on this $deviceName"
        return "${wordCountLabel(words)} · only on this $deviceName"
    }

    fun folderMetaLine(): String {
        val parts = mutableListOf<String>()
        if (isLooseDraft) {
            parts += "1 document"
            if (totalWordCount > 0) parts += wordCountLabel(totalWordCount)
        } else {
            val chapters = chapterCountForDisplay
            parts += if (chapters > 0) chapterCountLabel(chapters) else "Empty folder"
            if (storyNotes.isNotEmpty()) {
                val count = storyNotes.size
                parts += if (count == 1) "1 note" else "$count notes"
            }
        }
        return parts.joinToString(" · ")
    }

    fun selectMetaLine(deviceName: String): String {
        if (ao3PostedWork != null) {
            val parts = mutableListOf("Posted")
            val counts = parsedAO3Chapters
            val postedCount = counts.posted
            val expected = counts.expected
            if (isCompleteOnAO3) {
                parts += "complete"
                if (postedCount != null && postedCount > 0) parts += chapterCountLabel(postedCount)
            } else if (postedCount != null && expected != null) {
                parts += "$postedCount of $expected chapters"
            } else if (postedCount != null) {
                parts += chapterCountLabel(postedCount)
            }
            primaryFandom?.let { parts += it }
            return parts.joinToString(" · ")
        }
        if (ao3DraftWork != null) {
            ao3DraftDaysLeft?.let { days -> return "AO3 draft · ${if (days == 1) "1 day left" else "$days days left"}" }
            return "AO3 draft"
        }
        return "On this $deviceName only"
    }

    private fun postedStateLine(posted: AO3WorkSummary): String {
        val counts = StudioChapterCount.parse(posted.chapters)
        val ao3Words = posted.wordCount ?: totalWordCount
        val parts = mutableListOf<String>()
        if (isCompleteOnAO3) {
            parts += "Complete"
            val count = counts.posted ?: counts.expected
            if (count != null && count > 0) parts += chapterCountLabel(count)
            if (ao3Words > 0) parts += wordCountLabel(ao3Words)
        } else {
            parts += "In progress"
            val postedCount = counts.posted
            val expected = counts.expected
            if (postedCount != null && expected != null) {
                parts += "$postedCount of $expected posted"
            } else if (postedCount != null) {
                parts += "$postedCount posted"
            }
            if (ao3Words > 0) parts += "${wordCountLabel(ao3Words)} on AO3"
        }
        return parts.joinToString(" · ")
    }

    companion object {
        fun chapterCountLabel(count: Int): String = if (count == 1) "1 chapter" else "$count chapters"

        fun wordCountLabel(words: Int): String = if (words == 1) "1 word" else "${words.grouped()} words"
    }
}

/** iOS `StudioRecentDocumentItem`: one paper card in the Recent grid on Pages. */
data class StudioRecentDocumentItem(
    val id: String,
    val workItemID: String,
    val title: String,
    val paperHeading: String,
    val excerpt: String,
    val badgeText: String?,
    val badgeTone: BadgeTone,
    val metaLine: String,
    val editedAt: Instant,
    val target: Target,
) {
    enum class BadgeTone { None, Draft, OnDevice }

    sealed interface Target {
        data class LocalChapter(val workID: UUID, val chapterID: UUID, val workTitle: String) : Target
        data class LocalWork(val workID: UUID, val workTitle: String) : Target
        data class AO3Draft(val workID: Long) : Target
        data class AO3PostedWork(val workID: Long, val workTitle: String) : Target
    }
}

/** iOS `StudioChapterBadgeStatus`: a chapter's badge in Work Files and on the featured manuscript card. */
enum class StudioChapterBadgeStatus {
    Posted,
    AO3Draft,
    OnDevice,
    Planned;

    fun label(deviceBadge: String): String = when (this) {
        Posted -> "Posted"
        AO3Draft -> "AO3 draft"
        OnDevice -> deviceBadge
        Planned -> "Not started"
    }
}

/** iOS `StudioFeaturedManuscriptCopy`: the featured manuscript card's chapter status lines. */
object StudioFeaturedManuscriptCopy {
    fun chapterStatusLine(
        badge: StudioChapterBadgeStatus,
        updatedAt: Instant,
        ao3DraftDaysLeft: Int?,
        deviceName: String,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String = when (badge) {
        StudioChapterBadgeStatus.Posted -> "Posted ${StudioDateCopy.shortDate(updatedAt, now, zone, locale)}"
        StudioChapterBadgeStatus.AO3Draft -> {
            val parts = mutableListOf("Draft", "edited ${StudioDateCopy.shortDate(updatedAt, now, zone, locale)}")
            if (ao3DraftDaysLeft != null) {
                parts += when {
                    ao3DraftDaysLeft <= 0 -> "AO3 deletes it today"
                    ao3DraftDaysLeft == 1 -> "AO3 keeps it 1 more day"
                    else -> "AO3 keeps it $ao3DraftDaysLeft more days"
                }
            }
            parts.joinToString(" · ")
        }
        StudioChapterBadgeStatus.OnDevice ->
            "On this $deviceName · edited ${StudioDateCopy.shortDate(updatedAt, now, zone, locale)}"
        StudioChapterBadgeStatus.Planned -> "Planned"
    }
}
