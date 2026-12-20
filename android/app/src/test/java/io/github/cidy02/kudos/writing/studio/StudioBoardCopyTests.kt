package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Port of the Overview half of iOS `KudosTests/StudioBoardCopyTests.swift` (`StudioOverviewBoardCopyTests`). */
class StudioBoardCopyTests {
    private val enUS = Locale.US
    private val utc: ZoneId = ZoneOffset.UTC

    private fun utcDate(year: Int, month: Int, day: Int, hour: Int = 12, minute: Int = 0): Instant =
        LocalDateTime.of(year, month, day, hour, minute).toInstant(ZoneOffset.UTC)

    /** iOS `dateCopyMatchesBoardShortDatesAndEditedPhrases`. */
    @Test
    fun dateCopyMatchesBoardShortDatesAndEditedPhrases() {
        val now = utcDate(2026, 10, 31, 10, 30)
        val sameDay = utcDate(2026, 10, 31, 10, 10)
        val yesterday = utcDate(2026, 10, 30, 23, 10)
        val earlierSameYear = utcDate(2026, 10, 2, 9, 0)
        val priorYear = utcDate(2025, 10, 2, 9, 0)

        assertEquals("today", StudioDateCopy.shortDate(sameDay, now, utc, enUS))
        assertEquals("yesterday", StudioDateCopy.shortDate(yesterday, now, utc, enUS))
        assertEquals("Oct 2", StudioDateCopy.shortDate(earlierSameYear, now, utc, enUS))
        assertEquals("Oct 2, 2025", StudioDateCopy.shortDate(priorYear, now, utc, enUS))

        assertEquals("Oct 20", StudioDateCopy.shortAO3Date("2026-10-20", now, utc, enUS))
        assertEquals("Oct 20, 2025", StudioDateCopy.shortAO3Date("2025-10-20", now, utc, enUS))
        assertEquals("not a date", StudioDateCopy.shortAO3Date(" not a date ", now, utc, enUS))

        assertEquals("edited 20 min ago", StudioDateCopy.editedPhrase(sameDay, now, utc, enUS))
        val time = yesterday.atZone(utc).format(StudioDateCopy.timeFormatter(enUS))
        assertEquals("edited yesterday, $time", StudioDateCopy.editedPhrase(yesterday, now, utc, enUS))
        assertEquals("edited Oct 2", StudioDateCopy.editedPhrase(earlierSameYear, now, utc, enUS))
        assertEquals("edited just now", StudioDateCopy.editedPhrase(now.minusSeconds(5), now, utc, enUS))
        val earlierToday = utcDate(2026, 10, 31, 8, 0)
        assertEquals("edited today, ${earlierToday.atZone(utc).format(StudioDateCopy.timeFormatter(enUS))}",
            StudioDateCopy.editedPhrase(earlierToday, now, utc, enUS))
    }

    /** iOS `todayContinueAndOverviewGlanceCopyMatchesBoards`. */
    @Test
    fun todayContinueAndOverviewGlanceCopyMatchesBoards() {
        assertEquals("of your 500-word goal · 6-day streak", StudioTodayCopy.subtitle(500, 6))
        assertEquals("Daily goal off", StudioTodayCopy.subtitle(null, 0))
        assertEquals("Today: 380 words, of your 500-word goal, 76 percent, 6-day streak",
            StudioTodayCopy.accessibilityLabel(380, 500, 6))
        assertEquals("Today: 1 word, daily goal off", StudioTodayCopy.accessibilityLabel(1, null, 0))

        assertEquals("AO3 deletes this draft today", StudioContinueCopy.expiryLine(0))
        assertEquals("AO3 keeps this draft 1 more day", StudioContinueCopy.expiryLine(1))
        assertEquals("AO3 keeps this draft 22 more days", StudioContinueCopy.expiryLine(22))

        assertEquals("1 needs a reply", StudioOverviewCopy.commentsSubtitle(1, 5))
        assertEquals("3 need a reply", StudioOverviewCopy.commentsSubtitle(3, 5))
        assertEquals("2 unread", StudioOverviewCopy.commentsSubtitle(0, 2))
        assertEquals("All caught up", StudioOverviewCopy.commentsSubtitle(0, 0))

        assertEquals("All Years", StudioOverviewCopy.statsSubtitle(null, utc, enUS))
        assertEquals("since Nov 19", StudioOverviewCopy.statsSubtitle(utcDate(2026, 11, 19), utc, enUS))

        assertEquals("+38", StudioOverviewCopy.statsGlanceValue(380, 38))
        assertEquals("0", StudioOverviewCopy.statsGlanceValue(380, 0))
        assertEquals("380", StudioOverviewCopy.statsGlanceValue(380, null))
        assertEquals("-4", StudioOverviewCopy.statsGlanceValue(380, -4))
    }

    /** iOS `recentPaperMetaKeepsTheAO3CalendarDate`. */
    @Test
    fun recentPaperMetaKeepsTheAO3CalendarDate() {
        val parsed = StudioDateCopy.ao3Instant("2026-10-20")
        assertEquals(utcDate(2026, 10, 20, 0, 0), parsed)
        val pacific = ZoneOffset.ofHours(-7)
        assertEquals("2,170 words · Oct 20", StudioOverviewCopy.recentMetaLine("2,170 words", parsed, "Oct 20",
            utcDate(2026, 10, 31, 18), pacific, enUS))
        assertEquals("640 words · yesterday", StudioOverviewCopy.recentMetaLine("640 words", utcDate(2026, 10, 30, 23, 10),
            null, utcDate(2026, 10, 31, 10), utc, enUS))
        assertEquals("Draft", StudioOverviewCopy.recentMetaLine("Draft", null, null, utcDate(2026, 10, 31), utc, enUS))
    }

    /** iOS `commentsGlanceCountsWorkCommentsOnThisPage`. */
    @Test
    fun commentsGlanceCountsWorkCommentsOnThisPage() {
        assertEquals("1 needs a reply", StudioOverviewCopy.commentsGlanceSubtitle(listOf(
            inboxItem(1, workId = 10, isUnread = false, isReplied = false),
            inboxItem(2, workId = null, isUnread = true, isReplied = false),
            inboxItem(3, workId = 12, isUnread = true, isReplied = false, isUnavailable = true),
        )))
        assertEquals("1 unread", StudioOverviewCopy.commentsGlanceSubtitle(listOf(
            inboxItem(2, workId = null, isUnread = true, isReplied = false),
            inboxItem(4, workId = 11, isUnread = true, isReplied = true),
        )))
        assertEquals("All caught up", StudioOverviewCopy.commentsGlanceSubtitle(listOf(
            inboxItem(2, workId = null, isUnread = true, isReplied = false),
        )))
        // Overview previews: replies waiting first, else unread comments on your works.
        val waiting = inboxItem(5, workId = 1, isUnread = false, isReplied = false)
        val unreadReplied = inboxItem(6, workId = 1, isUnread = true, isReplied = true)
        assertEquals(listOf(waiting), StudioCommentsGlance.previews(listOf(unreadReplied, waiting)))
        assertEquals(listOf(unreadReplied), StudioCommentsGlance.previews(listOf(unreadReplied)))
    }

    /** iOS `StudioContinueCard`'s lines for a manuscript and for an AO3 draft. */
    @Test
    fun continueCardLinesMatchTheBoard() {
        val now = utcDate(2026, 10, 31, 10, 30)
        val doc = StudioLocalDocumentSummary(
            workID = UUID.randomUUID(), chapterID = UUID.randomUUID(), workTitle = "  ", chapterTitle = "",
            chapterNumber = 1, totalChapters = 1, wordCount = 640, totalWordCount = 640,
            updatedAt = now.minusSeconds(20 * 60), excerpt = "", ao3WorkID = null,
        )
        val local = StudioContinueCardText.of(StudioContinueItem.Local(doc), now, zone = utc)
        assertEquals("Untitled", local.workTitle)
        assertEquals("on this device", local.contextDetail)
        assertEquals("640 words · edited 20 min ago", local.wordAndEditLine)
        assertNull(local.expiryLine)

        val chaptered = StudioContinueCardText.of(StudioContinueItem.Local(doc.copy(totalChapters = 3, chapterNumber = 2,
            chapterTitle = "Low Tide")), now, zone = utc)
        assertEquals("Chapter 2, “Low Tide”", chaptered.contextDetail)
        val untitledChapter = StudioContinueCardText.of(StudioContinueItem.Local(doc.copy(totalChapters = 3)), now, zone = utc)
        assertEquals("Chapter 1", untitledChapter.contextDetail)

        val draft = work(7, "What the Tide Keeps", words = 2_170, updated = "2026-10-20", summary = " A harbour. ")
        val ao3 = StudioContinueCardText.of(StudioContinueItem.AO3Draft(draft, LocalDate.of(2026, 11, 22)), now, zone = utc)
        assertEquals("AO3 draft", ao3.contextDetail)
        assertEquals("A harbour.", ao3.preview)
        assertEquals("2,170 words · edited Oct 20", ao3.wordAndEditLine)
        assertEquals("AO3 keeps this draft 22 more days", ao3.expiryLine)
    }

    private fun inboxItem(id: Long, workId: Long?, isUnread: Boolean, isReplied: Boolean, canReply: Boolean = true,
        isUnavailable: Boolean = false) = AO3InboxItem(
        id = id, commenterName = "quietharbor",
        subjectTitle = if (workId == null) "AO3 News" else "Chapter 3 of What the Tide Keeps",
        workId = workId, excerpt = "Thank you for this chapter.", postedAgo = "yesterday", isUnread = isUnread,
        isReplied = isReplied, canReply = canReply, isUnavailable = isUnavailable,
    )

    private fun work(id: Long, title: String, words: Int?, updated: String, summary: String = "") = AO3WorkSummary(
        id = id, title = title, authors = listOf("saltwindow"), fandoms = listOf("Harbour Lights"),
        rating = "General Audiences", warnings = emptyList(), categories = emptyList(), summary = summary,
        wordCount = words, updatedDate = updated,
    )
}
