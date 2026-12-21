package io.github.cidy02.kudos.writing.studio.documents

import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import io.github.cidy02.kudos.writing.studio.StudioDateCopy
import java.text.Collator
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import org.jsoup.parser.Parser

/** iOS `StudioDocumentsSnapshot`: the built catalog behind Pages and Files. */
data class StudioDocumentsSnapshot(
    val allWorks: List<StudioWorkItem>,
    val manuscripts: List<StudioWorkItem>,
    val looseDrafts: List<StudioWorkItem>,
    val recent: List<StudioRecentDocumentItem>,
    val chipCounts: Map<StudioDocumentsFilterChip, Int>,
) {
    /** Chapters (at least one per manuscript) and story notes on this device: the storage summary's count. */
    val localDocumentCount: Int
        get() = allWorks.sumOf { item ->
            if (!item.hasLocalCopy) 0 else maxOf(1, item.localChapters.size) + item.storyNotes.size
        }

    companion object {
        val EMPTY = StudioDocumentsSnapshot(
            allWorks = emptyList(),
            manuscripts = emptyList(),
            looseDrafts = emptyList(),
            recent = emptyList(),
            chipCounts = StudioDocumentsFilterChip.entries.associateWith { 0 },
        )
    }
}

/** iOS `StudioDocumentsCatalog`: the pure merge, filter, sort and Recent builder for Documents. */
object StudioDocumentsCatalog {
    const val MAX_RECENT_COUNT = 4

    /**
     * Merges manuscripts with the account's posted works and drafts. A manuscript linked to an AO3 work takes that work
     * in, so the work is listed once, under the manuscript's own id. [deviceName] reads in sentences ("On this
     * device"); [deviceBadge] is the device's pill on the Recent cards. [giftRecipients] holds each AO3 work's gift
     * recipients by id, which Android's work summary does not carry.
     */
    fun build(
        localWorks: List<StudioLocalWorkSnapshot>,
        ao3PostedWorks: List<AO3WorkSummary>,
        ao3DraftWorks: List<AO3WorkSummary>,
        ao3DraftDaysLeft: Map<Long, Int> = emptyMap(),
        giftRecipients: Map<Long, List<String>> = emptyMap(),
        deviceName: String = "iPhone",
        deviceBadge: String = deviceName,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): StudioDocumentsSnapshot {
        val postedByID = LinkedHashMap<Long, AO3WorkSummary>()
        for (work in ao3PostedWorks) postedByID[work.id] = work
        val draftsByID = LinkedHashMap<Long, AO3WorkSummary>()
        for (draft in ao3DraftWorks) draftsByID[draft.id] = draft

        fun gifts(work: AO3WorkSummary?): List<String> = work?.let { giftRecipients[it.id] }.orEmpty()

        val consumed = HashSet<Long>()
        val merged = mutableListOf<StudioWorkItem>()

        for (snapshot in localWorks) {
            val ao3ID = snapshot.work.ao3WorkID?.toLong()
            val posted = ao3ID?.let { postedByID[it] }
            val draft = ao3ID?.let { draftsByID[it] }
            if (ao3ID != null && (posted != null || draft != null)) consumed += ao3ID
            // A local folder keeps its own id. Two locals linked to the same AO3 work must not share an identity.
            merged += StudioWorkItem(
                id = "local:${snapshot.work.id.uuidString}",
                localWork = snapshot.work,
                localChapters = snapshot.chapters,
                storyNotes = snapshot.storyNotes,
                chapterExcerpts = snapshot.chapterExcerpts,
                ao3PostedWork = posted,
                ao3DraftWork = draft,
                ao3DraftDaysLeft = ao3ID?.let { ao3DraftDaysLeft[it] },
                postedGiftRecipients = gifts(posted),
                draftGiftRecipients = gifts(draft),
            )
        }

        for (posted in ao3PostedWorks) {
            if (posted.id in consumed) continue
            consumed += posted.id
            val draft = draftsByID[posted.id]
            merged += StudioWorkItem(
                id = "ao3:${posted.id}",
                ao3PostedWork = posted,
                ao3DraftWork = draft,
                ao3DraftDaysLeft = ao3DraftDaysLeft[posted.id],
                postedGiftRecipients = gifts(posted),
                draftGiftRecipients = gifts(draft),
            )
        }

        for (draft in ao3DraftWorks) {
            if (draft.id in consumed) continue
            consumed += draft.id
            merged += StudioWorkItem(
                id = "ao3:${draft.id}",
                ao3DraftWork = draft,
                ao3DraftDaysLeft = ao3DraftDaysLeft[draft.id],
                draftGiftRecipients = gifts(draft),
            )
        }

        val sorted = sortFolders(merged, StudioFilesSort.Edited)
        val manuscripts = sorted.filter { !it.isLooseDraft }
        val looseDrafts = sorted.filter { it.isLooseDraft }
        val recent = buildRecent(sorted, deviceBadge, DateContext(now, zone, locale))
        val counts = mapOf(
            StudioDocumentsFilterChip.All to sorted.size,
            StudioDocumentsFilterChip.Drafts to sorted.count { it.hasDraftContent },
            StudioDocumentsFilterChip.Posted to sorted.count { it.hasPostedBadge },
            StudioDocumentsFilterChip.Gifts to sorted.count { it.isGift },
        )
        return StudioDocumentsSnapshot(sorted, manuscripts, looseDrafts, recent, counts)
    }

    fun filter(items: List<StudioWorkItem>, chip: StudioDocumentsFilterChip, query: String): List<StudioWorkItem> {
        val needle = WritingText.trimWhitespaceAndNewlines(query).lowercase()
        return items.filter { item ->
            if (!matchesChip(item, chip)) return@filter false
            needle.isEmpty() || matchesQuery(item, needle)
        }
    }

    fun sortFolders(items: List<StudioWorkItem>, sort: StudioFilesSort): List<StudioWorkItem> {
        val collator = titleCollator()
        val byTitle = Comparator<StudioWorkItem> { lhs, rhs -> compareTitle(collator, lhs, rhs) }
        val comparator = when (sort) {
            StudioFilesSort.Edited -> compareByDescending<StudioWorkItem> { it.lastEditedDate }.then(byTitle)
            StudioFilesSort.Title -> byTitle
            StudioFilesSort.Words -> compareByDescending<StudioWorkItem> { it.totalWordCount }.then(byTitle)
        }
        return items.sortedWith(comparator)
    }

    /** iOS `excerpt(fromBodyHTML:maxLength:)`: the body as one line of plain text, cut at [maxLength] with an ellipsis. */
    fun excerpt(bodyHTML: String, maxLength: Int = 220): String {
        val plain = WritingText.trimWhitespaceAndNewlines(strippingHTML(bodyHTML).replace(WHITESPACE_RUN, " "))
        if (plain.length <= maxLength) return plain
        return WritingText.trimWhitespaceAndNewlines(plain.take(maxLength)) + "…"
    }

    /** iOS `String.strippingHTML()`: block ends become newlines, other tags go, entities are decoded. */
    internal fun strippingHTML(html: String): String {
        if ('<' !in html && '&' !in html) return html
        var text = html
        for (tag in BLOCK_ENDS) text = text.replace(tag, "\n", ignoreCase = true)
        text = text.replace(TAG, "")
        text = Parser.unescapeEntities(text, false)
        text = text.replace(TRAILING_SPACE_BEFORE_NEWLINE, "\n")
        text = text.replace(BLANK_LINE_RUN, "\n\n")
        return WritingText.trimWhitespaceAndNewlines(text)
    }

    // region Private

    private val WHITESPACE_RUN = Regex("\\s+")
    private val TAG = Regex("<[^>]+>")
    private val TRAILING_SPACE_BEFORE_NEWLINE = Regex("[ \\t]+\n")
    private val BLANK_LINE_RUN = Regex("\n{3,}")
    private val BLOCK_ENDS = listOf(
        "<br>", "<br/>", "<br />", "</p>", "</div>", "</li>", "</h1>", "</h2>", "</h3>", "</h4>", "</h5>", "</h6>",
    )

    /** `localizedCaseInsensitiveCompare`: secondary strength ignores case but not accents. */
    internal fun titleCollator(): Collator = Collator.getInstance().apply { strength = Collator.SECONDARY }

    private fun compareTitle(collator: Collator, lhs: StudioWorkItem, rhs: StudioWorkItem): Int {
        val order = collator.compare(lhs.title, rhs.title)
        if (order != 0) return order
        return lhs.id.compareTo(rhs.id)
    }

    private fun matchesChip(item: StudioWorkItem, chip: StudioDocumentsFilterChip): Boolean = when (chip) {
        StudioDocumentsFilterChip.All -> true
        StudioDocumentsFilterChip.Drafts -> item.hasDraftContent
        StudioDocumentsFilterChip.Posted -> item.hasPostedBadge
        StudioDocumentsFilterChip.Gifts -> item.isGift
    }

    private fun matchesQuery(item: StudioWorkItem, needle: String): Boolean {
        if (needle in item.title.lowercase()) return true
        if (item.localChapters.any { needle in it.title.lowercase() }) return true
        if (item.storyNotes.any { needle in it.name.lowercase() }) return true
        if (matchesSummary(item.ao3PostedWork, item.postedGiftRecipients, needle)) return true
        return matchesSummary(item.ao3DraftWork, item.draftGiftRecipients, needle)
    }

    private fun matchesSummary(summary: AO3WorkSummary?, gifts: List<String>, needle: String): Boolean {
        if (summary == null) return false
        if (summary.fandoms.any { needle in it.lowercase() }) return true
        if (needle in summary.summary.lowercase()) return true
        return gifts.any { needle in it.lowercase() }
    }

    private class DateContext(val now: Instant, val zone: ZoneId, val locale: Locale) {
        fun shortDate(date: Instant): String = StudioDateCopy.shortDate(date, now, zone, locale)
        fun shortAO3Date(raw: String): String = StudioDateCopy.shortAO3Date(raw, now, zone, locale)
    }

    private fun buildRecent(
        works: List<StudioWorkItem>,
        deviceBadge: String,
        dates: DateContext,
    ): List<StudioRecentDocumentItem> {
        val candidates = mutableListOf<StudioRecentDocumentItem>()
        for (item in works) {
            val localWork = item.localWork
            val draft = item.ao3DraftWork
            val posted = item.ao3PostedWork
            when {
                localWork != null -> candidates += recentLocalItem(item, localWork, deviceBadge, dates)
                draft != null -> candidates += recentAO3DraftItem(item, draft, dates)
                posted != null -> candidates += recentAO3PostedItem(item, posted, dates)
            }
        }
        return candidates
            .sortedWith(compareByDescending<StudioRecentDocumentItem> { it.editedAt }.thenBy { it.id })
            .take(MAX_RECENT_COUNT)
    }

    private fun recentLocalItem(
        item: StudioWorkItem,
        localWork: WritingWork,
        deviceBadge: String,
        dates: DateContext,
    ): StudioRecentDocumentItem {
        val latest = latestChapter(item.localChapters) ?: return StudioRecentDocumentItem(
            id = "recent-local-${localWork.id.uuidString}",
            workItemID = item.id,
            title = item.title,
            paperHeading = item.title,
            excerpt = "Start writing…",
            badgeText = deviceBadge,
            badgeTone = StudioRecentDocumentItem.BadgeTone.OnDevice,
            metaLine = dates.shortDate(localWork.updatedAt),
            editedAt = localWork.updatedAt,
            target = StudioRecentDocumentItem.Target.LocalWork(localWork.id, item.title),
        )
        val index = item.localChapters.indexOfFirst { it.id == latest.id }.coerceAtLeast(0)
        val chapterTitle = WritingText.trimWhitespaceAndNewlines(latest.title)
        val cardTitle = chapterTitle.ifEmpty { item.title }
        val heading = if (item.localChapters.size > 1) {
            "${index + 1}. ${chapterTitle.ifEmpty { "Untitled" }}"
        } else {
            chapterTitle.ifEmpty { item.title }
        }
        val excerpt = item.chapterExcerpts[latest.id].orEmpty()
        val (badgeText, badgeTone) = when (latest.status) {
            WritingChapterStatus.AO3_DRAFT -> "Draft" to StudioRecentDocumentItem.BadgeTone.Draft
            WritingChapterStatus.LOCAL -> deviceBadge to StudioRecentDocumentItem.BadgeTone.OnDevice
            WritingChapterStatus.POSTED -> null to StudioRecentDocumentItem.BadgeTone.None
        }
        val shortDate = dates.shortDate(latest.updatedAt)
        val dateText = if (latest.status == WritingChapterStatus.POSTED) "posted $shortDate" else shortDate
        val meta = if (latest.wordCount > 0) "${StudioWorkItem.wordCountLabel(latest.wordCount)} · $dateText" else dateText
        return StudioRecentDocumentItem(
            id = "recent-ch-${latest.id.uuidString}",
            workItemID = item.id,
            title = cardTitle,
            paperHeading = heading,
            excerpt = excerpt.ifEmpty { "Empty document" },
            badgeText = badgeText,
            badgeTone = badgeTone,
            metaLine = meta,
            editedAt = latest.updatedAt,
            target = StudioRecentDocumentItem.Target.LocalChapter(localWork.id, latest.id, item.title),
        )
    }

    private fun recentAO3DraftItem(item: StudioWorkItem, draft: AO3WorkSummary, dates: DateContext): StudioRecentDocumentItem {
        val edited = StudioDateCopy.ao3Instant(draft.updatedDate) ?: Instant.MIN
        val words = draft.wordCount ?: 0
        val datePart = if (draft.updatedDate.isEmpty()) null else dates.shortAO3Date(draft.updatedDate)
        val meta = listOfNotNull(if (words > 0) StudioWorkItem.wordCountLabel(words) else null, datePart).joinToString(" · ")
        return StudioRecentDocumentItem(
            id = "recent-draft-${draft.id}",
            workItemID = item.id,
            title = item.title,
            paperHeading = item.title,
            excerpt = draft.summary.ifEmpty { "Saved as an AO3 draft." },
            badgeText = "Draft",
            badgeTone = StudioRecentDocumentItem.BadgeTone.Draft,
            metaLine = meta.ifEmpty { "AO3 draft" },
            editedAt = edited,
            target = StudioRecentDocumentItem.Target.AO3Draft(draft.id),
        )
    }

    private fun recentAO3PostedItem(item: StudioWorkItem, posted: AO3WorkSummary, dates: DateContext): StudioRecentDocumentItem {
        val edited = StudioDateCopy.ao3Instant(posted.updatedDate) ?: Instant.MIN
        val words = posted.wordCount ?: 0
        val datePart = if (posted.updatedDate.isEmpty()) null else "posted ${dates.shortAO3Date(posted.updatedDate)}"
        val meta = listOfNotNull(if (words > 0) StudioWorkItem.wordCountLabel(words) else null, datePart).joinToString(" · ")
        return StudioRecentDocumentItem(
            id = "recent-posted-${posted.id}",
            workItemID = item.id,
            title = item.title,
            paperHeading = item.title,
            excerpt = posted.summary.ifEmpty { "Posted on AO3." },
            badgeText = null,
            badgeTone = StudioRecentDocumentItem.BadgeTone.None,
            metaLine = meta.ifEmpty { "Posted on AO3" },
            editedAt = edited,
            target = StudioRecentDocumentItem.Target.AO3PostedWork(posted.id, item.title),
        )
    }

    /** iOS `max(by:)` with the id as the tie-break: the newest chapter, the smaller id winning a tie. */
    private fun latestChapter(chapters: List<WritingChapter>): WritingChapter? = chapters.maxWithOrNull(
        compareBy<WritingChapter> { it.updatedAt }.thenByDescending { it.id.uuidString }
    )

    // endregion
}
