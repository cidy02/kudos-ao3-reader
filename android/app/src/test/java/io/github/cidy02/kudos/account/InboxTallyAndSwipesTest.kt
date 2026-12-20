package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Inbox's header line and row swipes, without a screen. Invented rows only. */
class InboxTallyAndSwipesTest {
    /** iOS `AO3InboxTallyTests.countsOnlyCommentsTheReaderCanStillAnswer`. */
    @Test fun countsOnlyCommentsTheReaderCanStillAnswer() {
        assertEquals(0, InboxTally.awaitingReplyCount(emptyList()))
        val items = listOf(
            item(1, canReply = true, isReplied = false),
            item(2, canReply = true, isReplied = true),
            item(3, canReply = false, isReplied = false),
            item(4, canReply = false, isReplied = true),
            item(5, canReply = true, isReplied = false, isUnread = true)
        )
        assertEquals("1 and 5: replied rows and rows with no Reply are not waiting", 2, InboxTally.awaitingReplyCount(items))
    }

    /** iOS `AO3InboxTallyTests.headerLineMarksThePageOnlyCount`. */
    @Test fun headerLineMarksThePageOnlyCount() {
        val paged = InboxTally.headerLine(total = 1204, unread = 12, awaitingOnPage = 3, totalPages = 60, locale = Locale.US)
        assertEquals("1,204 comments · 12 unread · 3 awaiting your reply on this page", paged)
        assertEquals("9 comments · 3 awaiting your reply",
            InboxTally.headerLine(total = 9, unread = 0, awaitingOnPage = 3, totalPages = 1, locale = Locale.US))
        assertEquals("1 comment", InboxTally.headerLine(total = 1, unread = null, awaitingOnPage = 0, totalPages = 1))
    }

    /** iOS `AO3InboxTimeLabelTests.summaryLineNamesTheFilterExceptAll`. */
    @Test fun summaryLineNamesTheFilterExceptAll() {
        val base = InboxTally.headerLine(total = 12, unread = 3, awaitingOnPage = 1, totalPages = 2, locale = Locale.US)
        assertEquals("$base · showing Unread",
            InboxTally.summaryLine(12, 3, 1, 2, showingTitle = "Unread", locale = Locale.US))
        assertEquals(base, InboxTally.summaryLine(12, 3, 1, 2, showingTitle = "All", locale = Locale.US))
        assertEquals(base, InboxTally.summaryLine(12, 3, 1, 2, showingTitle = null, locale = Locale.US))
    }

    /** iOS `AccountInboxCommentListRow.swipeActions` and `readSwipeTitle(isUnread:)`. */
    @Test fun swipesOfferReplyLeadingAndReadOrUnreadThenDeleteTrailing() {
        val unread = item(1, canReply = true, isReplied = false, isUnread = true)
        val swipes = inboxSwipeActions(unread, isSelecting = false, isPerformingAction = false,
            canToggleReadState = true, canDelete = true)
        assertEquals(listOf("Reply"), swipes.leading.map { it.title })
        assertEquals("Delete sits at the outer edge", listOf("Read", "Delete"), swipes.trailing.map { it.title })

        val read = item(2, canReply = false, isReplied = true)
        val readSwipes = inboxSwipeActions(read, isSelecting = false, isPerformingAction = false,
            canToggleReadState = true, canDelete = true)
        assertTrue("no Reply where AO3 offers none", readSwipes.leading.isEmpty())
        assertEquals(listOf("Unread", "Delete"), readSwipes.trailing.map { it.title })
    }

    @Test fun noSwipesWhileSelectingAndNoWritesWhileOneRunsOrTheFormCannotSendIt() {
        val row = item(1, canReply = true, isReplied = false, isUnread = true)
        val selecting = inboxSwipeActions(row, isSelecting = true, isPerformingAction = false,
            canToggleReadState = true, canDelete = true)
        assertTrue(selecting.leading.isEmpty() && selecting.trailing.isEmpty())

        val busy = inboxSwipeActions(row, isSelecting = false, isPerformingAction = true,
            canToggleReadState = true, canDelete = true)
        assertEquals("Reply still opens the thread", listOf("Reply"), busy.leading.map { it.title })
        assertTrue(busy.trailing.isEmpty())

        val noForm = inboxSwipeActions(row, isSelecting = false, isPerformingAction = false,
            canToggleReadState = false, canDelete = false)
        assertTrue(noForm.trailing.isEmpty())
    }

    private fun item(id: Long, canReply: Boolean, isReplied: Boolean, isUnread: Boolean = false) = AO3InboxItem(
        id = id,
        commenterName = "Reader",
        isGuest = false,
        commenterUsername = null,
        avatarUrl = null,
        subjectTitle = "Work",
        subjectUrl = null,
        workId = null,
        excerpt = "",
        postedAgo = "",
        isUnread = isUnread,
        isReplied = isReplied,
        canReply = canReply,
        bulkSelectionField = null
    )
}
