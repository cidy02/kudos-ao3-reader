package io.github.cidy02.kudos.backup

import android.app.Application
import io.github.cidy02.kudos.core.model.SyncSettings
import io.github.cidy02.kudos.settings.LocalStorageFootprint
import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-12: the Backup, Sync Folder and Devices copy, as iOS's board tests pin it. Robolectric only
 * for `Uri`; the dates use UTC so the expected strings do not depend on the machine.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class BackupSyncPageCopyTest {
    private val utc = ZoneOffset.UTC
    private val base = Instant.ofEpochSecond(1_760_961_600) // 2025-10-20 12:00 UTC

    private fun connected(
        name: String = "Kudos",
        provider: String? = "Google Drive",
        lastSyncAt: Instant? = base.minusSeconds(120),
        lastError: String = "",
        isDirty: Boolean = false
    ) = FolderSyncSnapshot(
        isConnected = true, folderDisplayName = name, providerName = provider, lastSyncAt = lastSyncAt,
        lastError = lastError, isDirty = isDirty, autoSyncEnabled = true
    )

    /** iOS `SettingsBoardCopyTests.syncFolderDisplayCopyCoversHeadingStatusPendingAndFooter`. */
    @Test fun syncFolderDisplayCopyCoversHeadingStatusPendingAndFooter() {
        val cloud = connected()
        assertEquals("Google Drive › Kudos", SyncFolderDisplayCopy.folderHeading(cloud))
        assertTrue(SyncFolderDisplayCopy.isUpToDate(cloud))
        assertFalse(SyncFolderDisplayCopy.isUpToDate(cloud, isSyncing = true))
        assertEquals("Up to date · synced 2 min ago", SyncFolderDisplayCopy.statusLine(cloud, now = base, zone = utc))
        assertEquals("Syncing library…", SyncFolderDisplayCopy.statusLine(cloud, isSyncing = true, now = base, zone = utc))

        val local = connected(provider = null, isDirty = true)
        assertEquals("Kudos", SyncFolderDisplayCopy.folderHeading(local))
        assertFalse(SyncFolderDisplayCopy.isUpToDate(local))
        assertEquals("Changes pending · synced 2 min ago", SyncFolderDisplayCopy.statusLine(local, now = base, zone = utc))

        val errored = connected(lastError = "No access")
        assertFalse(SyncFolderDisplayCopy.isUpToDate(errored))
        assertEquals("No access", SyncFolderDisplayCopy.statusLine(errored, now = base, zone = utc))

        val neverSynced = connected(name = "   ", lastSyncAt = null)
        assertEquals("Sync Folder", SyncFolderDisplayCopy.folderHeading(neverSynced))
        assertEquals("Not synced yet", SyncFolderDisplayCopy.statusLine(neverSynced, now = base, zone = utc))

        assertEquals("just now", SyncFolderDisplayCopy.relativeSyncAge(base.minusSeconds(10), base, utc))
        assertEquals("1 hr ago", SyncFolderDisplayCopy.relativeSyncAge(base.minusSeconds(3_600), base, utc))
        assertEquals("2 hrs ago", SyncFolderDisplayCopy.relativeSyncAge(base.minusSeconds(7_200), base, utc))
        val twoDaysEarlier = base.minusSeconds(172_800)
        assertEquals(SyncDisplayDates.shortened(twoDaysEarlier, utc),
            SyncFolderDisplayCopy.relativeSyncAge(twoDaysEarlier, base, utc))
        assertEquals("Oct 18, 2025 at 12:00 PM", SyncDisplayDates.shortened(twoDaysEarlier, utc, java.util.Locale.US))

        assertEquals("0 pending", SyncFolderDisplayCopy.pendingLabel(isDirty = false))
        assertEquals("Pending", SyncFolderDisplayCopy.pendingLabel(isDirty = true))
        assertEquals(
            "Kudos keeps a copy of your library in this folder. Other devices that use the same folder stay in step.",
            SyncFolderDisplayCopy.footerText
        )
    }

    /** iOS `SettingsBoardCopyTests.devicesBackupAndImportCopyMatchBoard`, with Android's device word. */
    @Test fun devicesBackupAndImportCopyMatchBoard() {
        assertEquals("This Device", TrustedDeviceCopy.thisDeviceTitle())
        assertEquals("This iPhone", TrustedDeviceCopy.thisDeviceTitle("iPhone"))
        assertEquals("Signs deletions with its own key", TrustedDeviceCopy.thisDeviceDetail)
        assertEquals("Trusted since Oct 20", TrustedDeviceCopy.trustedSince(base, utc))
        assertEquals("No other devices paired yet.", TrustedDeviceCopy.emptyState)
        assertEquals(
            "A .kudosbackup holds your works, progress, tags, queues, collections and fonts. " +
                "Importing merges by default; you can replace your library instead, after a preview " +
                "and an undo copy. Your AO3 sign-in is never included.",
            BackupSettingsCopy.footerText
        )
    }

    /** iOS `SystemBoardCopyTests.syncActionsUseTheCurrentDeviceName`. */
    @Test fun syncActionsUseTheCurrentDeviceName() {
        val lastSync = base.minusSeconds(10)
        assertEquals("Signs deletions with its own key", TrustedDeviceCopy.thisDeviceStatus(null, base, utc))
        assertEquals("Signs deletions with its own key · synced just now",
            TrustedDeviceCopy.thisDeviceStatus(lastSync, base, utc))
        assertEquals("Add a Device…", TrustedDeviceCopy.addDevice)
        assertEquals("Show a Code on This Device", TrustedDeviceCopy.showCodeTitle())
        assertEquals("Show a Code on This iPad", TrustedDeviceCopy.showCodeTitle("iPad"))
        assertEquals("Remove This Device from Sync", SyncFolderDisplayCopy.removeDeviceTitle())
        assertEquals("Remove This iPhone from Sync", SyncFolderDisplayCopy.removeDeviceTitle("iPhone"))
        assertEquals("Your library stays on this device; it just stops syncing.", SyncFolderDisplayCopy.removeDeviceDetail())
        assertEquals("Your library stays on this Mac; it just stops syncing.", SyncFolderDisplayCopy.removeDeviceDetail("Mac"))
    }

    /** iOS `SystemBoardCopyTests.restoreFormatsManifestDateCountsAndOptionalArchiveSize`. */
    @Test fun restoreFormatsManifestDateCountsAndOptionalArchiveSize() {
        assertEquals("Kudos backup, Oct 20", SystemBackupBoardCopy.title(base, utc))
        assertEquals("Kudos backup", SystemBackupBoardCopy.title(null, utc))
        assertEquals("1 work · 1 queue · 0 collections",
            SystemBackupBoardCopy.summary(works = 1, queues = 1, collections = 0, byteCount = null))
        val bytes = 31_000_000L
        assertEquals("214 works · 6 queues · 4 collections · ${LocalStorageFootprint.formatted(bytes)}",
            SystemBackupBoardCopy.summary(works = 214, queues = 6, collections = 4, byteCount = bytes))
        // Both of the manifest's date shapes, and none.
        assertEquals(base, SystemBackupBoardCopy.exportedAt("2025-10-20T12:00:00Z"))
        assertEquals(base, SystemBackupBoardCopy.exportedAt("2025-10-20T14:00:00+02:00"))
        assertNull(SystemBackupBoardCopy.exportedAt("yesterday"))
    }

    /** iOS `SettingsFid3Tests.syncDetailReadsTheSnapshot`. */
    @Test fun syncDetailReadsTheSnapshot() {
        var sync = FolderSyncSnapshot(isConnected = false, folderDisplayName = "")
        assertEquals("No folder connected", BackupSyncSummary.detail(sync, utc))
        sync = sync.copy(isConnected = true, folderDisplayName = "Kudos")
        assertEquals("Kudos · Not synced yet", BackupSyncSummary.detail(sync, utc))
        sync = sync.copy(lastSyncAt = Instant.EPOCH)
        assertTrue(BackupSyncSummary.detail(sync, utc).startsWith("Kudos · Synced "))
        assertEquals("Not synced yet", BackupSyncSummary.detail(sync.copy(folderDisplayName = "", lastSyncAt = null), utc))
    }

    /** iOS `SettingsHubValue.syncFolder`: Off, Error, On, Paused. */
    @Test fun theSummaryRowSaysWhatTheHubSays() {
        assertEquals("Off", SyncFolderDisplayCopy.hubValue(FolderSyncSnapshot(isConnected = false, folderDisplayName = "")))
        assertEquals("Error", SyncFolderDisplayCopy.hubValue(connected(lastError = "No access")))
        assertEquals("On", SyncFolderDisplayCopy.hubValue(connected()))
        assertEquals("Paused", SyncFolderDisplayCopy.hubValue(connected().copy(autoSyncEnabled = false)))
    }

    /** Android's snapshot: a connected folder, its name from the tree address, Drive named as iOS names iCloud. */
    @Test fun theSnapshotReadsAndroidsSyncSettings() {
        val drive = "content://com.google.android.apps.docs.storage/tree/acc%3D1%3Bdoc%3Dencoded%3Dabc"
        val local = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FKudos"
        val off = FolderSyncSnapshot.of(SyncSettings())
        assertFalse(off.isConnected)
        assertEquals("Off", SyncFolderDisplayCopy.hubValue(off))

        val named = FolderSyncSnapshot.of(SyncSettings(folderUri = local, isEnabled = true, hasPendingChanges = true,
            lastError = null, lastSyncAt = base))
        assertTrue(named.isConnected)
        assertEquals("Kudos", named.folderDisplayName)
        assertNull(named.providerName)
        assertTrue(named.isDirty)
        assertTrue(named.autoSyncEnabled)
        assertEquals("", named.lastError)
        assertEquals(base, named.lastSyncAt)

        val onDrive = FolderSyncSnapshot.of(SyncSettings(folderUri = drive), folderDisplayName = "Kudos")
        assertEquals("Google Drive › Kudos", SyncFolderDisplayCopy.folderHeading(onDrive))
    }
}
