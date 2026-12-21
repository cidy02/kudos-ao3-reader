package io.github.cidy02.kudos.settings

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.Cloud
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.KudosApplication
import io.github.cidy02.kudos.backup.FolderSyncSnapshot
import io.github.cidy02.kudos.backup.PairingCard
import io.github.cidy02.kudos.backup.SyncDisplayDates
import io.github.cidy02.kudos.backup.SyncFolderDisplayCopy
import io.github.cidy02.kudos.backup.SyncMetadataCheck
import io.github.cidy02.kudos.backup.SyncResult
import io.github.cidy02.kudos.backup.rememberFolderSyncSnapshot
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.LocalSettingsFormGround
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/**
 * iOS `SettingsSyncFolderPage` (Settings/SettingsSyncFolderPage.swift): the Sync folder section,
 * then Devices (iOS `TombstoneTrustSettingsSection`), then Library metadata (DATA-12).
 */
@Composable
fun SettingsFolderSyncPage(@Suppress("UNUSED_PARAMETER") repository: SettingsRepository, settings: KudosSettings) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val container = (context.applicationContext as? KudosApplication)?.container
    val syncRepository = container?.syncRepository
    val metadataCheck = container?.backupRepository?.metadataCheck
    val metadataFlow = remember(metadataCheck) { metadataCheck?.status ?: MutableStateFlow(SyncMetadataCheck.Status()) }
    val metadata by metadataFlow.collectAsState()
    LaunchedEffect(metadataCheck) {
        if (metadata.lastChecked == null) metadataCheck?.run()
    }
    // iOS `lastFolderSyncResult`: this session's last run, for Sync Details.
    var lastSyncResult by remember { mutableStateOf<SyncResult.Success?>(null) }
    var syncBusy by remember { mutableStateOf(false) }
    var showingSyncDetails by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<Pair<String, String>?>(null) }
    val snapshot = rememberFolderSyncSnapshot(settings.sync)

    fun syncNow() {
        if (syncBusy || syncRepository == null) return
        syncBusy = true
        scope.launch {
            try {
                when (val result = syncRepository.runSync()) {
                    is SyncResult.Success -> lastSyncResult = result
                    // iOS "Folder Sync Couldn't Finish". The message is also kept as the status line.
                    is SyncResult.Error -> notice = "Folder Sync Couldn't Finish" to result.message
                    SyncResult.SkippedAlreadyRunning -> Unit
                }
            } finally {
                syncBusy = false
            }
        }
    }

    val syncFolderLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { uri: Uri? ->
        if (uri != null && syncRepository != null) {
            scope.launch {
                try {
                    syncRepository.connect(uri)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Exception) {
                    notice = "Couldn't Connect Sync Folder" to (error.message ?: "The folder could not be opened.")
                    return@launch
                }
                // iOS syncs as soon as a folder is connected.
                syncNow()
            }
        }
    }
    val preparing = metadata.checking

    SettingsPage(title = "Sync Folder") {
        item {
            FolderSyncSettingsSection(
                folderStatus = snapshot,
                isPreparing = preparing,
                isSyncing = syncBusy,
                onChooseFolder = { syncFolderLauncher.launch(null) },
                onSyncNow = ::syncNow,
                onDisconnect = { scope.launch { syncRepository?.disconnect() } },
                onToggleAutoSync = { enabled -> scope.launch { syncRepository?.setAutoSync(enabled) } },
                onShowSyncDetails = { showingSyncDetails = true }
            )
        }
        item {
            if (container != null) {
                PairingCard(
                    settingsRepository = container.settingsRepository,
                    database = container.database,
                    workRepository = container.workRepository,
                    lastSyncAt = snapshot.lastSyncAt
                )
            }
        }
        item {
            SettingsSection(label = "Library metadata", footnote = metadata.error) {
                SubjectFormRow("Metadata", value = metadata.title)
                metadata.lastChecked?.let { instant ->
                    SubjectRowSeparator()
                    SubjectFormRow("Last Checked", value = SyncDisplayDates.shortened(instant))
                }
                SubjectRowSeparator()
                SettingsActionRow(
                    label = metadata.action,
                    icon = Icons.Outlined.Refresh,
                    enabled = metadataCheck != null && !metadata.checking && !syncBusy,
                    onClick = { scope.launch { metadataCheck?.run() } }
                )
            }
        }
    }

    if (showingSyncDetails) {
        FolderSyncDetailsSheet(snapshot, lastSyncResult, onDismiss = { showingSyncDetails = false })
    }
    notice?.let { (title, message) ->
        AlertDialog(
            onDismissRequest = { notice = null },
            title = { Text(title) },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { notice = null }) { Text("OK") } }
        )
    }
}

/** iOS `FolderSyncSettingsSection`. */
@Composable
internal fun FolderSyncSettingsSection(
    folderStatus: FolderSyncSnapshot,
    isPreparing: Boolean,
    isSyncing: Boolean,
    onChooseFolder: () -> Unit,
    onSyncNow: () -> Unit,
    onDisconnect: () -> Unit,
    onToggleAutoSync: (Boolean) -> Unit,
    onShowSyncDetails: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.padding(top = 22.dp)) {
        SettingsGroupLabel("Sync folder")
        SettingsPanel {
            if (folderStatus.isConnected) {
                SyncFolderHeaderRow(folderStatus, isSyncing)
                SubjectRowSeparator()
                SyncFolderIconRow(
                    label = "Auto Sync",
                    icon = Icons.Outlined.Sync,
                    trailing = {
                        SubjectToggle(
                            checked = folderStatus.autoSyncEnabled,
                            onCheckedChange = onToggleAutoSync,
                            contentDescription = "Auto Sync"
                        )
                    }
                )
                SubjectRowSeparator()
                SettingsActionRow(
                    label = "Sync Now",
                    icon = Icons.Outlined.Refresh,
                    enabled = !isSyncing && !isPreparing,
                    onClick = onSyncNow
                )
                SubjectRowSeparator()
                SyncFolderIconRow(
                    label = "Sync Details",
                    icon = Icons.AutoMirrored.Outlined.List,
                    value = SyncFolderDisplayCopy.pendingLabel(folderStatus.isDirty),
                    onClick = onShowSyncDetails
                )
                SubjectRowSeparator()
                SyncFolderIconRow(
                    label = "Change Folder",
                    icon = Icons.Outlined.Folder,
                    enabled = !isSyncing && !isPreparing,
                    onClick = onChooseFolder
                )
                SubjectRowSeparator()
                SettingsActionRow(
                    label = SyncFolderDisplayCopy.removeDeviceTitle(),
                    icon = Icons.Outlined.Cancel,
                    destructive = true,
                    enabled = !isSyncing,
                    onClick = onDisconnect
                )
            } else {
                SettingsActionRow(
                    label = "Choose Sync Folder",
                    icon = Icons.Outlined.CreateNewFolder,
                    enabled = !isSyncing && !isPreparing,
                    onClick = onChooseFolder
                )
            }
            if (isPreparing || isSyncing) {
                SubjectRowSeparator()
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    CircularProgressIndicator(Modifier.size(18.dp), color = tokens.accentInk, strokeWidth = 2.dp)
                    Text(
                        if (isSyncing) "Syncing library…" else "Preparing your library…",
                        color = tokens.secondaryInk, fontSize = 16.sp, lineHeight = 22.sp
                    )
                }
            }
        }
        SettingsFootnote(SyncFolderDisplayCopy.footerText)
        if (folderStatus.isConnected) SettingsFootnote(SyncFolderDisplayCopy.removeDeviceDetail())
    }
}

/** iOS `connectedHeaderRow`: a cloud tile, the folder's heading and its status line. */
@Composable
private fun SyncFolderHeaderRow(sync: FolderSyncSnapshot, isSyncing: Boolean) {
    val tokens = LocalKudosTokens.current
    val semantic = tokens.semantic
    val heading = SyncFolderDisplayCopy.folderHeading(sync)
    val status = SyncFolderDisplayCopy.statusLine(sync, isSyncing)
    val statusInk = when {
        sync.lastError.isNotEmpty() -> semantic.error
        SyncFolderDisplayCopy.isUpToDate(sync, isSyncing) -> semantic.success
        else -> tokens.secondaryInk
    }
    Row(
        Modifier
            .fillMaxWidth()
            // Read as one: the heading, then its status (iOS label and value).
            .semantics(mergeDescendants = true) {}
            .padding(horizontal = 13.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            Modifier.size(40.dp).background(SyncFolderBlue.copy(alpha = 0.15f), RoundedCornerShape(10.dp)),
            contentAlignment = Alignment.Center
        ) {
            Icon(Icons.Outlined.Cloud, contentDescription = null, tint = SyncFolderBlue, modifier = Modifier.size(22.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(heading, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
            Text(status, color = statusInk, fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}

/** iOS's system blue, the Sync Folder route's tile colour (`SettingsRoute.syncFolder`). */
private val SyncFolderBlue = Color(0xFF007AFF)

/**
 * A form row with a secondary-ink icon, as iOS's Auto Sync, Sync Details and Change Folder:
 * a disclosure chevron when it opens something, an optional value and an optional control.
 */
@Composable
private fun SyncFolderIconRow(
    label: String,
    icon: ImageVector,
    value: String? = null,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .then(if (onClick != null) Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onClick) else Modifier)
            .then(if (trailing == null) Modifier.semantics(mergeDescendants = true) {} else Modifier)
            .alpha(if (enabled) 1f else 0.45f)
            .padding(horizontal = 13.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(22.dp))
        Text(label, Modifier.weight(1f), color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
        if (value != null) Text(value, color = tokens.secondaryInk, fontSize = 16.sp, lineHeight = 22.sp)
        trailing?.invoke()
        if (onClick != null) {
            Icon(
                Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                tint = tokens.tertiaryInk, modifier = Modifier.size(16.dp)
            )
        }
    }
}

/** iOS `FolderSyncDetailsView`, in a sheet as iOS presents it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FolderSyncDetailsSheet(folderStatus: FolderSyncSnapshot, lastResult: SyncResult.Success?, onDismiss: () -> Unit) {
    val tokens = LocalKudosTokens.current
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false),
        containerColor = tokens.background,
        contentColor = tokens.primaryInk
    ) {
        FolderSyncDetailsContent(folderStatus, lastResult, onDismiss)
    }
}

/** The Sync Details sheet's content, apart from its window so a test can host it. */
@Composable
internal fun FolderSyncDetailsContent(folderStatus: FolderSyncSnapshot, lastResult: SyncResult.Success?, onDismiss: () -> Unit) {
    val tokens = LocalKudosTokens.current
    CompositionLocalProvider(LocalSettingsFormGround provides true) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.accountGutter),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("Sync Details", Modifier.weight(1f), color = tokens.primaryInk, fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold)
                TextButton(onClick = onDismiss) { Text("Done", color = tokens.accentInk) }
            }
            SettingsSection(label = "Status", footnote = null, top = 8.dp) {
                SubjectFormRow("Connected", value = if (folderStatus.isConnected) "Yes" else "No")
                SubjectRowSeparator()
                SubjectFormRow("Auto Sync", value = if (folderStatus.autoSyncEnabled) "On" else "Off")
                SubjectRowSeparator()
                SubjectFormRow("Pending Changes", value = if (folderStatus.isDirty) "Yes" else "No")
                folderStatus.lastSyncAt?.let {
                    SubjectRowSeparator()
                    SubjectFormRow("Last Synced", value = SyncDisplayDates.standard(it), valueMaxLines = 2)
                }
                if (folderStatus.lastError.isNotEmpty()) {
                    SubjectRowSeparator()
                    SubjectFormRow("Last Error", value = folderStatus.lastError, valueMaxLines = 6)
                }
            }
            if (lastResult != null) {
                // iOS also lists Read Remote File, Wrote Remote File and Missing Remote File;
                // Android's sync result does not record them (DATA-12 note).
                SettingsSection(label = "Last Sync Result", footnote = null) {
                    SubjectFormRow("Conflicts Folded", value = "${lastResult.foldedConflicts}")
                    SubjectRowSeparator()
                    SubjectFormRow("Works Restored", value = "${lastResult.restoredWorks}")
                    SubjectRowSeparator()
                    SubjectFormRow("Queues Suppressed", value = "${lastResult.suppressedQueues}")
                    SubjectRowSeparator()
                    SubjectFormRow("Queues Revived", value = "${lastResult.revivedQueues}")
                    SubjectRowSeparator()
                    SubjectFormRow("Ambiguous Queue Conflicts", value = "${lastResult.ambiguousQueueConflicts}")
                }
            } else {
                SettingsSection(footnote = null) {
                    Text(
                        "No sync has run yet this session.",
                        color = tokens.secondaryInk, fontSize = 16.sp, lineHeight = 22.sp,
                        modifier = Modifier.padding(horizontal = 13.dp, vertical = 12.dp)
                    )
                }
            }
        }
    }
}
