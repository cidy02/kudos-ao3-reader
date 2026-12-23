package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.backup.FolderSyncSnapshot
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * iOS `AccountSheetCopy` (Features/Account/AccountSheetBoardStyle.swift): the Account sheet's
 * words, kept out of the composables so tests pin them (DATA-14).
 */
internal object AccountSheetCopy {
    const val ON_AO3_SECTION_TITLE = "On AO3"
    const val KUDOS_SECTION_TITLE = "Kudos"
    const val OPEN_AO3_TITLE = "Open AO3 in Kudos"
    const val ABOUT_KUDOS_TITLE = "About Kudos"
    const val LOCAL_DRAFTS_TITLE = "Drafts on This Device"

    /** iOS `inboxUnreadAccessibilityValue`: "3 unread", nothing when there are none. */
    fun inboxUnreadAccessibilityValue(unreadCount: Int?, locale: Locale = Locale.getDefault()): String? {
        if (unreadCount == null || unreadCount <= 0) return null
        return "${NumberFormat.getIntegerInstance(locale).format(unreadCount)} unread"
    }

    /**
     * iOS `backupSyncDetail`: the Backup & Sync row's trailing detail. Manual backups keep no
     * date, so this follows the Sync Folder alone and is null with no folder connected.
     */
    fun backupSyncDetail(
        sync: FolderSyncSnapshot,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault()
    ): String? {
        if (!sync.isConnected) return null
        if (sync.lastError.isNotEmpty()) return "Error"
        val date = sync.lastSyncAt
        if (date != null) {
            val sameYear = date.atZone(zone).year == now.atZone(zone).year
            // iOS `.month(.abbreviated).day()` this year, else `WorkStat.displayDate` (date: .abbreviated).
            val pattern = if (sameYear) "MMM d" else "MMM d, yyyy"
            return DateTimeFormatter.ofPattern(pattern, locale).format(date.atZone(zone))
        }
        return if (sync.autoSyncEnabled) "On" else "Paused"
    }
}

/** iOS `AccountInboxPreviewRow`'s pure helpers: the name it prints and the line TalkBack says. */
internal object AccountInboxPreviewCopy {
    const val UNAVAILABLE = "A comment here is unavailable"

    /** iOS `visibleSubject`: a chapter subject ("Chapter 3 of Lantern Season") shows the work's title. */
    fun visibleSubject(item: AO3InboxItem): String = item.workTitle.ifEmpty { item.subjectTitle }

    /** iOS `previewAccessibilityLabel`: one element, named for what the row shows. */
    fun accessibilityLabel(item: AO3InboxItem, spokenTime: String?): String {
        if (item.isUnavailable) return UNAVAILABLE
        val subject = visibleSubject(item)
        return listOfNotNull(
            "Unread".takeIf { item.isUnread },
            item.commenterName,
            subject.takeIf { it.isNotEmpty() }?.let { "on $it" },
            item.excerpt.takeIf { it.isNotEmpty() },
            spokenTime?.takeIf { it.isNotEmpty() }
        ).joinToString(". ")
    }
}
