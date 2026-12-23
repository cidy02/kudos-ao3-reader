package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.backup.FolderSyncSnapshot
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** DATA-14: the Account sheet's words, as iOS `AccountBoardCopyTests` pins them. */
class AccountSheetCopyTest {
    private val us = Locale.US
    private val utc = ZoneOffset.UTC

    /** iOS `AccountBoardCopyTests.accountSheetSignedOutAndSectionCopy` (the parts Android draws). */
    @Test fun sectionAndRowCopy() {
        assertEquals("On AO3", AccountSheetCopy.ON_AO3_SECTION_TITLE)
        assertEquals("Kudos", AccountSheetCopy.KUDOS_SECTION_TITLE)
        assertEquals("Open AO3 in Kudos", AccountSheetCopy.OPEN_AO3_TITLE)
        assertEquals("About Kudos", AccountSheetCopy.ABOUT_KUDOS_TITLE)
        assertEquals("Drafts on This Device", AccountSheetCopy.LOCAL_DRAFTS_TITLE)
        assertEquals("3 unread", AccountSheetCopy.inboxUnreadAccessibilityValue(3, us))
        assertEquals("1,204 unread", AccountSheetCopy.inboxUnreadAccessibilityValue(1204, us))
        assertNull(AccountSheetCopy.inboxUnreadAccessibilityValue(0, us))
        assertNull(AccountSheetCopy.inboxUnreadAccessibilityValue(null, us))
    }

    /** iOS `AccountBoardCopyTests.backupSyncDetailReflectsFolderSyncState`. */
    @Test fun backupSyncDetailReflectsFolderSyncState() {
        val now = Instant.parse("2026-11-27T00:00:00Z")
        val sameYear = Instant.parse("2026-10-21T00:00:00Z")
        val priorYear = Instant.parse("2025-10-21T00:00:00Z")
        fun detail(snapshot: FolderSyncSnapshot) = AccountSheetCopy.backupSyncDetail(snapshot, now, utc, us)

        assertNull(detail(FolderSyncSnapshot(isConnected = false, folderDisplayName = "", lastSyncAt = sameYear, autoSyncEnabled = true)))
        assertEquals("Error", detail(FolderSyncSnapshot(
            isConnected = true, folderDisplayName = "Sync", lastSyncAt = sameYear,
            lastError = "Disk full", isDirty = true, autoSyncEnabled = true
        )))
        assertEquals("Oct 21", detail(FolderSyncSnapshot(isConnected = true, folderDisplayName = "Sync", lastSyncAt = sameYear, autoSyncEnabled = true)))
        assertEquals("Oct 21, 2025", detail(FolderSyncSnapshot(isConnected = true, folderDisplayName = "Sync", lastSyncAt = priorYear, autoSyncEnabled = true)))
        assertEquals("On", detail(FolderSyncSnapshot(isConnected = true, folderDisplayName = "Sync", autoSyncEnabled = true)))
        assertEquals("Paused", detail(FolderSyncSnapshot(isConnected = true, folderDisplayName = "Sync", autoSyncEnabled = false)))
    }

    /** iOS `AccountBoardCopyTests.inboxPreviewAccessibilityNamesTheVisibleWorkAndUnavailableFallback`. */
    @Test fun inboxPreviewAccessibilityNamesTheVisibleWorkAndUnavailableFallback() {
        val item = previewItem()
        val label = AccountInboxPreviewCopy.accessibilityLabel(item, spokenTime = item.postedAgo)
        assertEquals("Lantern Season", AccountInboxPreviewCopy.visibleSubject(item))
        assertTrue(label.contains("Unread"))
        assertTrue(label.contains("anne_at_lyme"))
        assertTrue(label.contains("on Lantern Season"))
        assertFalse(label.contains("Chapter 3"))
        assertTrue(label.contains(item.excerpt))
        assertTrue(label.contains("2 hours ago"))
        assertEquals("Unread. anne_at_lyme. on Lantern Season. Bookmarking for the winter.. 2 hours ago", label)

        assertEquals(
            "A comment here is unavailable",
            AccountInboxPreviewCopy.accessibilityLabel(item.copy(isUnavailable = true), spokenTime = item.postedAgo)
        )
        // A read comment on a non-chapter subject, with no time: nothing empty is spoken.
        assertEquals(
            "anne_at_lyme. on Lantern Season. Bookmarking for the winter.",
            AccountInboxPreviewCopy.accessibilityLabel(
                item.copy(subjectTitle = "Lantern Season", isUnread = false), spokenTime = null
            )
        )
    }

    /**
     * iOS `AccountInboxItemRow`: "Chapter Comments" is offered whenever the subject names a
     * chapter; without a work it opens the comment's page, as `openInboxItem` does.
     */
    @Test fun chapterCommentsFollowTheChapterAndFallBackToTheCommentPage() {
        val opened = mutableListOf<Triple<Long, Long, Int>>()
        val web = mutableListOf<String>()
        fun action(item: AO3InboxItem) = inboxChapterCommentsAction(
            item, { work, comment, chapter -> opened += Triple(work, comment, chapter) }, { web += it }
        )
        assertNull(action(previewItem().copy(subjectTitle = "Lantern Season")))
        action(previewItem())!!.invoke()
        assertEquals(listOf(Triple(42L, 7L, 3)), opened)
        action(previewItem().copy(workId = null))!!.invoke()
        assertEquals(listOf("https://archiveofourown.org/comments/7"), web)
    }

    private fun previewItem() = AO3InboxItem(
        id = 7,
        commenterName = "anne_at_lyme",
        isGuest = false,
        subjectTitle = "Chapter 3 of Lantern Season",
        workId = 42,
        excerpt = "Bookmarking for the winter.",
        postedAgo = "2 hours ago",
        isUnread = true,
        isReplied = false,
        canReply = true
    )
}
