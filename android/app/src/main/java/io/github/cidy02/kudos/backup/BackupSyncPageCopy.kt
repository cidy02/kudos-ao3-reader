package io.github.cidy02.kudos.backup

import android.net.Uri
import io.github.cidy02.kudos.core.model.SyncSettings
import io.github.cidy02.kudos.settings.LocalStorageFootprint
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * The device in this package's titles and lines, as iOS's `ThisDevice.name` ("iPhone", "iPad",
 * "Mac"). Android names no model, as the rest of Settings and Writing do ("device"), so the
 * titles read "This Device" and "Remove This Device from Sync" (DATA-12).
 */
internal const val SyncThisDeviceTitleName = "Device"
internal const val SyncThisDeviceSentenceName = "device"

/**
 * What iOS `FolderSyncService.snapshot()` holds, read from Android's [SyncSettings].
 * `isDirty` is Android's `hasPendingChanges` (set by `DatabaseChangeTracker`).
 */
data class FolderSyncSnapshot(
    val isConnected: Boolean,
    val folderDisplayName: String,
    /** The provider's own name when it is a known cloud app, for iOS's "iCloud Drive › Kudos". */
    val providerName: String? = null,
    val lastSyncAt: Instant? = null,
    val lastError: String = "",
    val isDirty: Boolean = false,
    val autoSyncEnabled: Boolean = false
) {
    companion object {
        fun of(sync: SyncSettings, folderDisplayName: String? = null): FolderSyncSnapshot {
            val uri = sync.folderUri
            return FolderSyncSnapshot(
                isConnected = uri != null,
                folderDisplayName = folderDisplayName ?: uri?.let(::syncFolderNameFromUri).orEmpty(),
                providerName = uri?.let(::syncFolderProviderName),
                lastSyncAt = sync.lastSyncAt,
                lastError = sync.lastError.orEmpty(),
                isDirty = sync.hasPendingChanges,
                autoSyncEnabled = sync.isEnabled
            )
        }
    }
}

/** The folder's last path segment from a SAF tree address, or "" when none can be read from it. */
internal fun syncFolderNameFromUri(uri: String): String {
    val last = runCatching { Uri.parse(uri).lastPathSegment }.getOrNull()
        ?.substringAfter(':')?.substringAfterLast('/')
    return last?.takeIf { it.isNotBlank() }.orEmpty()
}

/**
 * Android's counterpart of iOS's `com~apple~CloudDocs` check: the tree address names its
 * provider. Only Google Drive is named, as iOS names only iCloud Drive.
 */
internal fun syncFolderProviderName(uri: String): String? {
    val authority = runCatching { Uri.parse(uri).authority }.getOrNull() ?: return null
    return if (authority.startsWith("com.google.android.apps.docs")) "Google Drive" else null
}

/** iOS `WorkStat.displayDate(_, time:)`: an abbreviated date with a short or standard time. */
internal object SyncDisplayDates {
    fun shortened(instant: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
        DateTimeFormatter.ofPattern("MMM d, yyyy 'at' h:mm a", locale).format(instant.atZone(zone))

    fun standard(instant: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
        DateTimeFormatter.ofPattern("MMM d, yyyy 'at' h:mm:ss a", locale).format(instant.atZone(zone))

    /** iOS `.dateTime.month(.abbreviated).day()`: "Oct 20". */
    fun monthDay(instant: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
        DateTimeFormatter.ofPattern("MMM d", locale).format(instant.atZone(zone))
}

/** iOS `SyncFolderDisplayCopy` (Settings/SettingsSyncFolderPage.swift). */
internal object SyncFolderDisplayCopy {
    const val footerText =
        "Kudos keeps a copy of your library in this folder. Other devices that use the same folder stay in step."

    fun removeDeviceTitle(deviceName: String = SyncThisDeviceTitleName): String = "Remove This $deviceName from Sync"

    fun removeDeviceDetail(deviceName: String = SyncThisDeviceSentenceName): String =
        "Your library stays on this $deviceName; it just stops syncing."

    fun folderHeading(sync: FolderSyncSnapshot): String {
        val name = sync.folderDisplayName.trim()
        if (name.isEmpty()) return "Sync Folder"
        return sync.providerName?.let { "$it › $name" } ?: name
    }

    fun isUpToDate(sync: FolderSyncSnapshot, isSyncing: Boolean = false): Boolean =
        !isSyncing && sync.isConnected && sync.lastError.isEmpty() && !sync.isDirty && sync.lastSyncAt != null

    fun statusLine(sync: FolderSyncSnapshot, isSyncing: Boolean = false, now: Instant = Instant.now(),
                   zone: ZoneId = ZoneId.systemDefault()): String {
        if (isSyncing) return "Syncing library…"
        if (sync.lastError.isNotEmpty()) return sync.lastError
        val date = sync.lastSyncAt ?: return "Not synced yet"
        val age = relativeSyncAge(date, now, zone)
        return if (sync.isDirty) "Changes pending · synced $age" else "Up to date · synced $age"
    }

    fun relativeSyncAge(from: Instant, to: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
        val seconds = maxOf(0L, Duration.between(from, to).seconds)
        if (seconds < 60) return "just now"
        if (seconds < 3600) return "${seconds / 60} min ago"
        if (seconds < 86_400) {
            val hours = seconds / 3600
            return "$hours ${if (hours == 1L) "hr" else "hrs"} ago"
        }
        return SyncDisplayDates.shortened(from, zone)
    }

    fun pendingLabel(isDirty: Boolean): String = if (isDirty) "Pending" else "0 pending"

    /** iOS `SettingsHubValue.syncFolder`: the Backup page's summary row and the hub use the same word. */
    fun hubValue(sync: FolderSyncSnapshot): String = when {
        !sync.isConnected -> "Off"
        sync.lastError.isNotEmpty() -> "Error"
        sync.autoSyncEnabled -> "On"
        else -> "Paused"
    }
}

/** iOS `BackupSyncSummary`: the detail line under the Backup page's Sync Folder row. */
internal object BackupSyncSummary {
    fun detail(sync: FolderSyncSnapshot, zone: ZoneId = ZoneId.systemDefault()): String {
        if (!sync.isConnected) return "No folder connected"
        val name = sync.folderDisplayName
        val date = sync.lastSyncAt ?: return if (name.isEmpty()) "Not synced yet" else "$name · Not synced yet"
        val synced = "Synced ${SyncDisplayDates.shortened(date, zone)}"
        return if (name.isEmpty()) synced else "$name · $synced"
    }
}

/** iOS `BackupSettingsSection.footerText`. */
internal object BackupSettingsCopy {
    const val footerText =
        "A .kudosbackup holds your works, progress, tags, queues, collections and fonts. " +
            "Importing merges by default; you can replace your library instead, after a preview " +
            "and an undo copy. Your AO3 sign-in is never included."
}

/** iOS `SystemBackupBoardCopy` (Settings/BackupImportSheet.swift): the Restore sheet's contents card. */
internal object SystemBackupBoardCopy {
    fun title(exportedAt: Instant?, zone: ZoneId = ZoneId.systemDefault()): String =
        exportedAt?.let { "Kudos backup, ${SyncDisplayDates.monthDay(it, zone)}" } ?: "Kudos backup"

    fun summary(works: Int, queues: Int, collections: Int, byteCount: Long?): String {
        val parts = mutableListOf(
            "$works work${if (works == 1) "" else "s"}",
            "$queues queue${if (queues == 1) "" else "s"}",
            "$collections collection${if (collections == 1) "" else "s"}"
        )
        if (byteCount != null) parts += LocalStorageFootprint.formatted(byteCount)
        return parts.joinToString(" · ")
    }

    /** A manifest's `exportedAt`, or null when it does not parse (the title then names no day). */
    fun exportedAt(raw: String): Instant? =
        runCatching { Instant.parse(raw) }.getOrNull()
            ?: runCatching { OffsetDateTime.parse(raw).toInstant() }.getOrNull()
}

/** iOS `BackupImportSheet` mode rows and footnote. */
internal object BackupRestoreCopy {
    const val sheetTitle = "Restore Backup"
    const val mergeTitle = "Merge with This Library"
    const val mergeDetail = "Keeps existing works and adds missing items from the backup"
    const val replaceTitle = "Replace This Library"
    const val replaceDetail = "Changes data included in the backup to match it"
    const val restoreButton = "Restore"
    const val replaceNote =
        "Works removed by Replace go to Recently Deleted. Review what will change before confirming."

    /** iOS `ReplaceLibraryConfirmationView.replaceFooterText`. */
    const val replaceFooterText =
        "Replace only changes this device. Removed works go to Recently Deleted and " +
            "can return through Merge; saved links, saved searches, reading history, stars, " +
            "and fandom visits the backup does not list are deleted completely and " +
            "remembered as deleted, so Merge will not bring them back; a kind of data an " +
            "older backup leaves out entirely is kept. To restore everything, import the " +
            "saved copy and choose Replace."
}

/** iOS `TrustedDeviceCopy` (Settings/PairingSheet.swift). */
internal object TrustedDeviceCopy {
    const val thisDeviceDetail = "Signs deletions with its own key"
    const val emptyState = "No other devices paired yet."
    const val addDevice = "Add a Device…"

    fun showCodeTitle(deviceName: String = SyncThisDeviceTitleName): String = "Show a Code on This $deviceName"

    fun thisDeviceTitle(deviceName: String = SyncThisDeviceTitleName): String = "This $deviceName"

    fun thisDeviceStatus(lastSyncAt: Instant?, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val synced = lastSyncAt ?: return thisDeviceDetail
        return "$thisDeviceDetail · synced ${SyncFolderDisplayCopy.relativeSyncAge(synced, now, zone)}"
    }

    fun trustedSince(date: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        "Trusted since ${SyncDisplayDates.monthDay(date, zone)}"
}
