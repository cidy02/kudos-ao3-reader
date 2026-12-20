package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.account.AO3CollectionsFilter
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.DraftExpiry
import io.github.cidy02.kudos.writing.editor.EditorThisDeviceName
import io.github.cidy02.kudos.writing.editor.grouped
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.temporal.ChronoUnit
import java.util.Locale

/** iOS `StudioWorkItem.wordCountLabel`. */
object StudioWordCount {
    fun label(words: Int): String = if (words == 1) "1 word" else "${words.grouped()} words"
}

/**
 * iOS `StudioDateCopy`: the Writing Studio boards' dates (`today`, `yesterday`, `Oct 2`, `edited yesterday, 23:10`,
 * `edited 20 min ago`).
 */
object StudioDateCopy {
    private fun monthDay(locale: Locale) = DateTimeFormatter.ofPattern("MMM d", locale)
    private fun monthDayYear(locale: Locale) = DateTimeFormatter.ofPattern("MMM d, yyyy", locale)

    /** `today`, `yesterday`, `Oct 2` (same year) or `Oct 2, 2025`. */
    fun shortDate(
        date: Instant,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val day = date.atZone(zone).toLocalDate()
        val today = now.atZone(zone).toLocalDate()
        val days = ChronoUnit.DAYS.between(day, today)
        if (days == 0L) return "today"
        if (days == 1L) return "yesterday"
        val formatter = if (day.year != today.year) monthDayYear(locale) else monthDay(locale)
        return day.format(formatter)
    }

    /** iOS `WorkStat.date(from:)`: an AO3 calendar date at midnight GMT, or null for an unknown shape. */
    fun ao3Instant(rawText: String): Instant? =
        AO3CollectionsFilter.updatedDate(rawText)?.atStartOfDay(ZoneOffset.UTC)?.toInstant()

    /** An AO3 calendar date in the board's short style, read in GMT; the raw text when it does not parse. */
    fun shortAO3Date(
        rawText: String,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val trimmed = rawText.trim()
        val parsed: LocalDate = AO3CollectionsFilter.updatedDate(trimmed) ?: return trimmed
        val sameYear = parsed.year == now.atZone(zone).year
        return parsed.format(if (sameYear) monthDay(locale) else monthDayYear(locale))
    }

    /** The Continue card's phrase: `edited just now`, `edited 20 min ago`, `edited today, 9:10`, `edited Oct 2`. */
    fun editedPhrase(
        date: Instant,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val elapsed = Duration.between(date, now).toMillis() / 1000.0
        if (elapsed >= 0 && elapsed < 60) return "edited just now"
        if (elapsed >= 60 && elapsed < 3_600) return "edited ${maxOf(1, (elapsed / 60).toInt())} min ago"
        val day = date.atZone(zone).toLocalDate()
        val today = now.atZone(zone).toLocalDate()
        val days = ChronoUnit.DAYS.between(day, today)
        val time = date.atZone(zone).format(timeFormatter(locale))
        if (days == 0L) return "edited today, $time"
        if (days == 1L) return "edited yesterday, $time"
        return "edited ${shortDate(date, now, zone, locale)}"
    }

    fun timeFormatter(locale: Locale): DateTimeFormatter = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale)
}

/** iOS `StudioTodayCopy`: the Today card's subtitle and spoken label. */
object StudioTodayCopy {
    fun subtitle(dailyGoal: Int?, streak: Int): String {
        val parts = mutableListOf(if (dailyGoal != null) "of your ${dailyGoal.grouped()}-word goal" else "Daily goal off")
        if (streak > 0) parts += "$streak-day streak"
        return parts.joinToString(" · ")
    }

    fun accessibilityLabel(wordsToday: Int, dailyGoal: Int?, streak: Int): String {
        val wordsPart = StudioWordCount.label(wordsToday)
        val goalPart = if (dailyGoal != null) {
            "of your ${dailyGoal.grouped()}-word goal, ${StudioWritingGoal.percent(wordsToday, dailyGoal)} percent"
        } else {
            "daily goal off"
        }
        return if (streak > 0) "Today: $wordsPart, $goalPart, $streak-day streak" else "Today: $wordsPart, $goalPart"
    }
}

/** iOS `StudioContinueCopy`. */
object StudioContinueCopy {
    fun expiryLine(daysLeft: Int): String = when {
        daysLeft <= 0 -> "AO3 deletes this draft today"
        daysLeft == 1 -> "AO3 keeps this draft 1 more day"
        else -> "AO3 keeps this draft $daysLeft more days"
    }
}

/** iOS `StudioCommentsBoard` helpers the Overview glance uses. */
object StudioCommentsGlance {
    fun isOnYourWork(item: AO3InboxItem): Boolean = item.workId != null && !item.isUnavailable

    /** Answerable and not yet answered; a replied row can still print a Reply link. */
    fun needsReply(item: AO3InboxItem): Boolean = isOnYourWork(item) && item.canReply && !item.isReplied

    fun needsReplyCount(items: List<AO3InboxItem>): Int = items.count(::needsReply)

    fun unreadCount(items: List<AO3InboxItem>): Int = items.count { isOnYourWork(it) && it.isUnread }

    /** Overview's two previews: the comments waiting for a reply, else unread comments on your works. */
    fun previews(items: List<AO3InboxItem>): List<AO3InboxItem> {
        val awaiting = items.filter(::needsReply)
        if (awaiting.isNotEmpty()) return awaiting
        return items.filter { isOnYourWork(it) && it.isUnread }
    }
}

/** iOS `StudioOverviewCopy`. */
object StudioOverviewCopy {
    fun commentsSubtitle(awaitingReplyCount: Int, unreadCount: Int?): String {
        if (awaitingReplyCount > 0) {
            return if (awaitingReplyCount == 1) "1 needs a reply" else "${awaitingReplyCount.grouped()} need a reply"
        }
        if (unreadCount != null && unreadCount > 0) return "${unreadCount.grouped()} unread"
        return "All caught up"
    }

    /** Comments glance for the rows on this page; the inbox's own unread total includes gifts and news. */
    fun commentsGlanceSubtitle(items: List<AO3InboxItem>): String = commentsSubtitle(
        awaitingReplyCount = StudioCommentsGlance.needsReplyCount(items),
        unreadCount = StudioCommentsGlance.unreadCount(items),
    )

    fun statsSubtitle(
        baselineDate: Instant?,
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        baselineDate ?: return "All Years"
        return "since ${baselineDate.atZone(zone).format(DateTimeFormatter.ofPattern("MMM d", locale))}"
    }

    fun statsGlanceValue(total: Int, change: Int?): String {
        change ?: return total.grouped()
        if (change == 0) return "0"
        return if (change > 0) "+${change.grouped()}" else change.grouped()
    }

    /**
     * Recent-strip meta. [editedFallback] is the GMT calendar date of an AO3 `dateUpdated` (midnight GMT, so a local
     * short date of that instant is the previous evening west of UTC). A null fallback is a real local time and can say
     * `yesterday`.
     */
    fun recentMetaLine(
        subtitle: String,
        editedAt: Instant?,
        editedFallback: String?,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): String {
        val fallback = editedFallback?.trim()
        val datePart = when {
            !fallback.isNullOrEmpty() -> fallback
            editedAt != null -> StudioDateCopy.shortDate(editedAt, now, zone, locale)
            else -> null
        } ?: return subtitle
        if (subtitle.isEmpty()) return datePart
        return "$subtitle · $datePart"
    }
}

/** The Continue card's lines (iOS `StudioContinueCard`), kept out of the view for tests. */
data class StudioContinueCardText(
    val workTitle: String,
    val contextDetail: String,
    val preview: String,
    val wordAndEditLine: String,
    val expiryLine: String?,
) {
    companion object {
        fun of(
            item: StudioContinueItem,
            now: Instant,
            draftTitle: (AO3WorkSummary) -> String = { it.title.trim().ifEmpty { "Untitled" } },
            zone: ZoneId = ZoneId.systemDefault(),
        ): StudioContinueCardText = when (item) {
            is StudioContinueItem.Local -> {
                val doc = item.document
                val chapter = io.github.cidy02.kudos.writing.store.WritingText.trimWhitespaceAndNewlines(doc.chapterTitle)
                val detail = when {
                    doc.totalChapters > 1 || chapter.isNotEmpty() ->
                        if (chapter.isEmpty()) "Chapter ${doc.chapterNumber}" else "Chapter ${doc.chapterNumber}, “$chapter”"
                    else -> "on this $EditorThisDeviceName"
                }
                StudioContinueCardText(
                    workTitle = doc.displayWorkTitle,
                    contextDetail = detail,
                    preview = doc.excerpt,
                    wordAndEditLine = listOf(StudioWordCount.label(doc.wordCount),
                        StudioDateCopy.editedPhrase(doc.updatedAt, now, zone)).joinToString(" · "),
                    expiryLine = null,
                )
            }
            is StudioContinueItem.AO3Draft -> {
                val work = item.work
                val parts = mutableListOf<String>()
                work.wordCount?.let { parts += StudioWordCount.label(it) }
                if (work.updatedDate.isNotEmpty()) parts += "edited ${StudioDateCopy.shortAO3Date(work.updatedDate, now, zone)}"
                val today = now.atZone(zone).toLocalDate()
                StudioContinueCardText(
                    workTitle = draftTitle(work),
                    contextDetail = "AO3 draft",
                    preview = work.summary.trim(),
                    wordAndEditLine = parts.joinToString(" · "),
                    expiryLine = item.deletion?.let { StudioContinueCopy.expiryLine(DraftExpiry.daysLeft(it, today)) },
                )
            }
        }
    }
}
