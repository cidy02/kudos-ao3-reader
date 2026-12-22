package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.ui.subject.LocalSettingsFormGround
import androidx.compose.runtime.CompositionLocalProvider
import io.github.cidy02.kudos.app.DebugShotEffect
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.FileUpload
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.settings.SettingsActionRow
import io.github.cidy02.kudos.settings.SettingsFootnote
import io.github.cidy02.kudos.settings.SettingsPage
import io.github.cidy02.kudos.settings.SettingsPanel
import io.github.cidy02.kudos.settings.SettingsSection
import io.github.cidy02.kudos.ui.components.DestructiveConfirmation
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.works.WorkRepository
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.RadioButtonChecked
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material3.Icon
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.produceState
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonSize
import kotlinx.coroutines.flow.map

@Composable
fun BackupScreen(
    repository: BackupRepository,
    settingsRepository: SettingsRepository,
    // Kept for the callers: the Devices section that used them moved to the Sync Folder page (DATA-12).
    @Suppress("UNUSED_PARAMETER") database: KudosDatabase,
    @Suppress("UNUSED_PARAMETER") workRepository: WorkRepository,
    incomingUri: Uri? = null,
    importOnly: Boolean = false,
    onIncomingHandled: () -> Unit = {},
    /** iOS's Sync Folder summary row opens the Sync Folder page; null leaves the row without a link. */
    onOpenSyncFolder: (() -> Unit)? = null
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var importing by remember { mutableStateOf(false) }
    // iOS `SettingsNotice`: every result is an alert with its own title (DATA-12).
    var notice by remember { mutableStateOf<BackupNotice?>(null) }
    var pendingImport by remember { mutableStateOf<PendingBackupImport?>(null) }
    var showResetConfirm by remember { mutableStateOf(false) }
    DebugShotEffect("backup") {
        val file = withContext(Dispatchers.IO) {
            BackupStagingFiles.newFile(context.cacheDir, "debug-").also { file ->
                context.assets.open("fixtures/android-export.kudosbackup").use { input ->
                    file.outputStream().use { input.copyTo(it) }
                }
            }
        }
        val manifest = withContext(Dispatchers.IO) {
            BackupImporter.openV2Zip(file, context.cacheDir).use { it.pack.manifest }
        }
        pendingImport = PendingBackupImport(file, repository.previewImport(KudosBackupPackage(manifest)), manifest,
            settingsRepository.settings.first().sync.isEnabled, archiveByteCount = file.length())
    }
    // A review left open when the screen goes deletes its cached copy.
    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose { pendingImport?.file?.delete() }
    }

    val exportLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/zip")
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            busy = true
            // iOS `exportBackup()`: the archive is streamed to a cache file, then copied out.
            val staged = withContext(Dispatchers.IO) { BackupStagingFiles.newFile(context.cacheDir, "export-") }
            try {
                val result = repository.exportV2ZipToFile(staged)
                withContext(Dispatchers.IO) {
                    val resolver = context.contentResolver
                    BackupStagingFiles.copyOut(
                        staged,
                        // "wt" truncates a document chosen to overwrite; a provider that refuses it gets "w".
                        open = {
                            runCatching { resolver.openOutputStream(uri, "wt") }.getOrNull()
                                ?: resolver.openOutputStream(uri, "w")
                        },
                        discard = { android.provider.DocumentsContract.deleteDocument(resolver, uri) }
                    )
                }
                notice = BackupNotice("Backup Exported", result.toUserMessage())
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                notice = BackupNotice("Couldn't Export Backup", userFacingError("Export failed", error))
            } finally {
                withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { staged.delete() }
                busy = false
            }
        }
    }

    fun prepareImport(uri: Uri) {
        scope.launch {
            busy = true
            var file: java.io.File? = null
            try {
                // Copied once to the cache and read in place: a backup of any size the format allows
                // is never held in memory (DATA-8). Only the manifest is read for the review.
                val copied = withContext(Dispatchers.IO) {
                    BackupStagingFiles.copyPicked(
                        context, uri, io.github.cidy02.kudos.works.ExternalFileImport.sizeFor(context, uri)
                    )
                }
                file = copied
                val manifest = withContext(Dispatchers.IO) {
                    BackupImporter.openV2Zip(copied, context.cacheDir).use { it.pack.manifest }
                }
                val preview = repository.previewImport(KudosBackupPackage(manifest))
                val syncEnabled = settingsRepository.settings.first().sync.isEnabled
                val byteCount = withContext(Dispatchers.IO) { copied.length() }
                pendingImport?.file?.delete()
                pendingImport = PendingBackupImport(
                    file = copied,
                    preview = preview,
                    manifest = manifest,
                    syncEnabled = syncEnabled,
                    archiveByteCount = byteCount
                )
                file = null
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                notice = BackupNotice("Couldn't Read Backup", userFacingError("Import failed", error))
            } finally {
                file?.let { withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { it.delete() } }
                busy = false
            }
        }
    }

    // 3fy: the picker opens on Replace's undo copies (OpenBackupDocument); 3ga: Import hands a
    // picked .kudosbackup to the same preparation.
    val importLauncher = rememberLauncherForActivityResult(
        contract = OpenBackupDocument()
    ) { uri: Uri? ->
        if (uri != null) prepareImport(uri)
    }
    LaunchedEffect(incomingUri) {
        incomingUri?.let(::prepareImport)
    }

    fun clearPendingImport() {
        pendingImport?.file?.delete()
        pendingImport = null
    }

    fun runImport(mode: BackupImportMode, pauseSync: Boolean) {
        val pending = pendingImport
        // The cached copy now belongs to this import, which deletes it when done.
        pendingImport = null
        if (pending == null) return
        scope.launch {
            busy = true
            importing = true
            var safetyName: String? = null
            try {
                if (mode == BackupImportMode.REPLACE_LIBRARY) {
                    // The undo copy streams straight into its folder (DATA-8).
                    val directory = withContext(Dispatchers.IO) { SafetyCopies.directory(context) }
                    val staged = withContext(Dispatchers.IO) { SafetyCopies.newStagedFile(directory) }
                    try {
                        // Flushed to the disk before it is published: it is the only undo a Replace has.
                        repository.exportV2ZipToFile(staged, durable = true)
                        safetyName = withContext(Dispatchers.IO) {
                            SafetyCopies.publish(directory, staged, Instant.now())
                        }
                    } finally {
                        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { staged.delete() }
                    }
                    if (pauseSync && pending.syncEnabled) {
                        settingsRepository.updateSyncIsEnabled(false)
                    }
                }
                val source = pending.file ?: error("The backup to import is no longer available.")
                val summary = repository.importV2ZipFile(source, mode)
                // iOS: "Library Replaced" or "Backup Imported"; Android's own summary as the message.
                val title = if (mode == BackupImportMode.REPLACE_LIBRARY) "Library Replaced" else "Backup Imported"
                notice = BackupNotice(title, buildString {
                    append(summary.toUserMessage())
                    if (safetyName != null) {
                        append(" Current library saved as ")
                        append(safetyName)
                        append(" first.")
                    }
                    if (pauseSync && pending.syncEnabled) {
                        append(" Sync paused on this device.")
                    }
                })
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                // iOS's "Could not save an undo copy". Android never offers iOS's second-attempt
                // "I understand the risks" override: no copy, no Replace (DECISIONS 2026-10-16).
                val noUndoCopy = mode == BackupImportMode.REPLACE_LIBRARY && safetyName == null
                notice = BackupNotice(if (noUndoCopy) "Could Not Save an Undo Copy" else "Couldn't Import Backup",
                    if (noUndoCopy) {
                    userFacingError("Could not save an undo copy", error) +
                        ". Your library was not replaced. Free some space and try again."
                } else userFacingError("Import failed", error) + (safetyName?.let {
                    if (error is BackupError.ReplaceNotUndone) {
                        " Not every file could be put back. Your library as it was is saved as $it: " +
                            "import that file with Replace to go back."
                    } else {
                        " Your library was not replaced. The safety copy is $it."
                    }
                } ?: ""))
            } finally {
                pending.file?.let { withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { it.delete() } }
                busy = false
                importing = false
            }
        }
    }

    val tokens = LocalKudosTokens.current
    val syncFlow = remember(settingsRepository) { settingsRepository.settings.map { it.sync } }
    val sync by syncFlow.collectAsState(initial = null)
    val syncSnapshot = if (importOnly) null else sync?.let { rememberFolderSyncSnapshot(it) }
    if (!importOnly) SettingsPage(title = "Backup") {
        // iOS board 49's Sync folder card, as one summary row; the controls stay on the Sync
        // Folder page. iOS's Devices section lives only on that page too (DATA-12).
        item {
            SettingsSection(label = "Sync folder", footnote = null) {
                // Disabled while an export or import runs: opening the page would dispose this
                // one and cancel the run in its scope (DATA-12 review P2-1).
                BackupSyncFolderSummaryRow(syncSnapshot, enabled = !busy, onOpen = onOpenSyncFolder)
            }
        }
        item {
            SettingsSection(label = "Backup file", footnote = BackupSettingsCopy.footerText) {
                SettingsActionRow(
                    label = "Export Backup…",
                    icon = Icons.Outlined.FileUpload,
                    enabled = !busy,
                    onClick = {
                        exportLauncher.launch(repository.suggestedExportFileName())
                    }
                )
                SubjectRowSeparator(inset = 47.dp)
                SettingsActionRow(
                    label = "Import Backup…",
                    icon = Icons.Outlined.FileDownload,
                    enabled = !busy,
                    onClick = {
                        importLauncher.launch(
                            arrayOf(
                                "application/zip",
                                "application/octet-stream",
                                "*/*"
                            )
                        )
                    }
                )
                // iOS: a full-width bar while either side works. Indeterminate on purpose: neither
                // the export nor the restore reports per-record progress.
                if (busy) {
                    LinearProgressIndicator(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 13.dp, vertical = 10.dp)
                            .semantics { contentDescription = if (importing) "Importing backup" else "Preparing backup" },
                        color = tokens.accentInk,
                        trackColor = tokens.glassFill(0.12)
                    )
                }
            }
            // Android's two blocks of technical notes, below iOS's footer. Owner question 9
            // (docs/android-port/OWNER-DECISIONS-ANDROID.md) keeps them until it is answered.
            SettingsFootnote(
                "Export writes ZIP packages at manifest v${BackupVersion.CURRENT} (Apple-compatible).\n" +
                    "Import accepts Apple/Android .kudosbackup ZIP versions ${BackupVersion.APPLE_V1}–${BackupVersion.CURRENT}.\n" +
                    "Merge adds works that are not already here. Replace Library makes this device match the file.\n" +
                    "Unsigned deletion claims in a backup or sync folder are ignored. Signed tombstones apply only from devices you already trust."
            )
            SettingsFootnote(
                "AO3 passwords are never stored.\n" +
                    "AO3 cookies, CSRF tokens, and session files are excluded from backups.\n" +
                    "Backup import treats ZIP paths and filenames as untrusted input."
            )
        }
        item {
            // Android only (iOS has no such row); kept until the owner decides (DATA-12).
            Column(Modifier.padding(top = 22.dp)) {
                SettingsPanel {
                    SettingsActionRow(
                        label = "Reset settings to defaults",
                        onClick = { showResetConfirm = true }
                    )
                }
            }
        }
    }

    DestructiveConfirmation(
        show = showResetConfirm,
        title = "Reset settings to defaults?",
        text = "This clears reader, theme, privacy, and other app preferences back to their defaults. Your Library, downloads, and AO3 session are not affected.",
        confirmText = "Reset",
        confirmBeforeDelete = true,
        onConfirm = {
            showResetConfirm = false
            scope.launch { settingsRepository.resetToDefaults() }
        },
        onDismissRequest = { showResetConfirm = false }
    )

    pendingImport?.let { pending ->
        ImportBackupDialog(
            pending = pending,
            onDismiss = {
                clearPendingImport()
                if (importOnly) onIncomingHandled()
            },
            onMerge = { runImport(BackupImportMode.MERGE, pauseSync = false) },
            onReplace = { pauseSync ->
                runImport(BackupImportMode.REPLACE_LIBRARY, pauseSync = pauseSync)
            }
        )
    }
    if (importOnly && busy) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = {},
            title = { Text("Import Backup") },
            text = { LinearProgressIndicator(Modifier.fillMaxWidth()) },
            confirmButton = {}
        )
    }
    notice?.takeIf { !busy }?.let { shown ->
        val close = {
            notice = null
            if (importOnly) onIncomingHandled()
        }
        androidx.compose.material3.AlertDialog(
            onDismissRequest = close,
            title = { Text(shown.title) },
            text = { Text(shown.message) },
            confirmButton = { TextButton(onClick = close) { Text("OK") } }
        )
    }
}

/** iOS `SettingsNotice`: an alert's title and message. */
internal data class BackupNotice(val title: String, val message: String)

/** iOS `SettingsRowSummary` for the Sync Folder: title, trailing status and a detail line. */
@Composable
internal fun BackupSyncFolderSummaryRow(
    sync: FolderSyncSnapshot?,
    enabled: Boolean = true,
    onOpen: (() -> Unit)?
) {
    val tokens = LocalKudosTokens.current
    val status = sync?.let(SyncFolderDisplayCopy::hubValue).orEmpty()
    val detail = sync?.let { BackupSyncSummary.detail(it) }.orEmpty()
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 52.dp)
            .then(if (onOpen != null) Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onOpen) else Modifier)
            .semantics(mergeDescendants = true) {}
            .padding(horizontal = 13.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Sync Folder", color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
            Text(detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        }
        Text(status, color = tokens.secondaryInk, fontSize = 16.sp, lineHeight = 22.sp)
        if (onOpen != null) {
            Icon(
                Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                tint = tokens.tertiaryInk, modifier = Modifier.size(16.dp)
            )
        }
    }
}

/**
 * iOS `FolderSyncService.snapshot()` for a page: the folder's own name is read from its
 * provider off the main thread, and the address's last segment stands in until then.
 */
@Composable
internal fun rememberFolderSyncSnapshot(sync: io.github.cidy02.kudos.core.model.SyncSettings): FolderSyncSnapshot {
    val context = LocalContext.current
    val folderName by produceState<String?>(initialValue = null, sync.folderUri) {
        // A new folder drops the old folder's name at once; its last segment stands in until the
        // provider answers (DATA-12 review P3-4).
        value = null
        val uri = sync.folderUri
        value = if (uri == null) null else withContext(Dispatchers.IO) {
            runCatching {
                androidx.documentfile.provider.DocumentFile.fromTreeUri(context, Uri.parse(uri))?.name
            }.getOrNull()?.takeIf { it.isNotBlank() }
        }
    }
    return FolderSyncSnapshot.of(sync, folderName)
}

internal data class PendingBackupImport(
    /** The cached copy of the picked backup; null only in previews and tests. */
    val file: java.io.File?,
    val preview: BackupImportPreview,
    val manifest: KudosBackupManifest,
    val syncEnabled: Boolean,
    /** The picked file's size, for the contents card (iOS `archiveByteCount`). */
    val archiveByteCount: Long? = null
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ImportBackupDialog(
    pending: PendingBackupImport,
    onDismiss: () -> Unit,
    onMerge: () -> Unit,
    onReplace: (pauseSync: Boolean) -> Unit
) {
    val preview = pending.preview
    val tokens = LocalKudosTokens.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var reviewingReplace by remember { mutableStateOf(false) }
    // iOS `RestoreChoice`: Merge is selected when the sheet opens.
    var replaceSelected by remember { mutableStateOf(false) }
    var acknowledgeRemoval by remember { mutableStateOf(false) }
    var pauseSync by remember { mutableStateOf(true) }
    var replaceArmed by remember { mutableStateOf(false) }
    // Each review/re-check gets its own full delay; leaving review cancels the wait.
    LaunchedEffect(reviewingReplace, acknowledgeRemoval, preview.willRemove) {
        replaceArmed = false
        if (reviewingReplace && acknowledgeRemoval) {
            delay(1_500)
            replaceArmed = true
        }
    }
    val replaceEnabled = replaceArmed && acknowledgeRemoval

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = tokens.background,
        contentColor = tokens.primaryInk
    ) {
        ImportBackupChoices(
            pending = pending,
            reviewingReplace = reviewingReplace,
            replaceSelected = replaceSelected,
            acknowledgeRemoval = acknowledgeRemoval,
            pauseSync = pauseSync,
            replaceEnabled = replaceEnabled,
            onReviewingReplace = { reviewingReplace = it },
            onReplaceSelected = { replaceSelected = it },
            onAcknowledgeRemoval = { acknowledgeRemoval = it },
            onPauseSync = { pauseSync = it },
            onDismiss = onDismiss,
            onMerge = onMerge,
            onReplace = onReplace
        )
    }
}

/**
 * iOS `BackupImportSheet`: one sheet for the whole decision. The choose step shows what the file
 * holds, the Merge and Replace rows to pick from and one Restore button; Replace's gate
 * (iOS `ReplaceLibraryConfirmationView`) is the second step of the same sheet.
 */
@Composable
internal fun ImportBackupChoices(
    pending: PendingBackupImport,
    reviewingReplace: Boolean,
    replaceSelected: Boolean = false,
    acknowledgeRemoval: Boolean,
    pauseSync: Boolean,
    replaceEnabled: Boolean,
    onReviewingReplace: (Boolean) -> Unit,
    onReplaceSelected: (Boolean) -> Unit = {},
    onAcknowledgeRemoval: (Boolean) -> Unit,
    onPauseSync: (Boolean) -> Unit,
    onDismiss: () -> Unit,
    onMerge: () -> Unit,
    onReplace: (pauseSync: Boolean) -> Unit
) {
    val preview = pending.preview
    val tokens = LocalKudosTokens.current
    // Replace is a choice only while the library has something it would remove.
    val replaceChosen = preview.hasReplaceableRecords && replaceSelected
    CompositionLocalProvider(LocalSettingsFormGround provides true) {
        Column(Modifier.fillMaxHeight(0.9f)) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.accountGutter),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                // iOS: Cancel is the leading (cancellation) item in both steps; in the Replace
                // step it goes back to the choice, not out of the flow (DATA-12 review P3-5).
                TextButton(
                    onClick = {
                        if (reviewingReplace) {
                            onReviewingReplace(false)
                            onAcknowledgeRemoval(false)
                        } else {
                            onDismiss()
                        }
                    },
                    colors = ButtonDefaults.textButtonColors(contentColor = tokens.accentInk)
                ) { Text("Cancel") }
                Text(
                    text = if (reviewingReplace) "Replace Library" else BackupRestoreCopy.sheetTitle,
                    color = tokens.primaryInk,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    // iOS `.navigationBarTitleDisplayMode(.inline)`: a centred title in both steps.
                    textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f).semantics { heading() }
                )
                if (reviewingReplace) {
                    TextButton(
                        onClick = { onReplace(pending.syncEnabled && pauseSync) },
                        enabled = replaceEnabled,
                        modifier = Modifier.testTag(ReplaceLibraryConfirmTag),
                        colors = ButtonDefaults.textButtonColors(
                            contentColor = tokens.destructive,
                            disabledContentColor = tokens.secondaryInk
                        )
                    ) { Text("Replace Library") }
                } else {
                    // iOS has no trailing item here; this keeps the title centred. Hidden from
                    // TalkBack and taps.
                    TextButton(
                        onClick = {},
                        enabled = false,
                        modifier = Modifier.alpha(0f).clearAndSetSemantics {}
                    ) { Text("Cancel") }
                }
            }
            Column(
                modifier = Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState())
                    .padding(bottom = 24.dp)
            ) {
                if (reviewingReplace) {
                    ReplaceLibraryReview(pending, acknowledgeRemoval, pauseSync, onAcknowledgeRemoval, onPauseSync)
                } else {
                    Column(Modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        BackupContentsCard(pending)
                        // One radio group for TalkBack ("1 of 2"), as iOS's Picker reads (P3-5).
                        SettingsPanel(Modifier.selectableGroup()) {
                            BackupModeRow(
                                title = BackupRestoreCopy.mergeTitle,
                                detail = BackupRestoreCopy.mergeDetail,
                                selected = !replaceChosen,
                                onClick = { onReplaceSelected(false) }
                            )
                            if (preview.hasReplaceableRecords) {
                                SubjectRowSeparator(inset = 16.dp)
                                BackupModeRow(
                                    title = BackupRestoreCopy.replaceTitle,
                                    detail = BackupRestoreCopy.replaceDetail,
                                    selected = replaceChosen,
                                    onClick = { onReplaceSelected(true) }
                                )
                            }
                        }
                        KudosButton(
                            text = BackupRestoreCopy.restoreButton,
                            onClick = { if (replaceChosen) onReviewingReplace(true) else onMerge() },
                            size = KudosButtonSize.Confirm,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = SubjectMetrics.accountGutter)
                        )
                        if (preview.hasReplaceableRecords) {
                            Text(
                                text = BackupRestoreCopy.replaceNote,
                                color = tokens.secondaryInk,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                modifier = Modifier.padding(horizontal = SubjectMetrics.accountGutter + 16.dp)
                            )
                        }
                    }
                }
            }
        }
    }
}

internal const val ReplaceLibraryConfirmTag = "replaceLibraryConfirm"

/** iOS `BackupImportSheet.contentsCard`. */
@Composable
private fun BackupContentsCard(pending: PendingBackupImport) {
    val tokens = LocalKudosTokens.current
    val manifest = pending.manifest
    SettingsPanel {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
                Icon(Icons.Outlined.Download, contentDescription = null, tint = tokens.accentInk,
                    modifier = Modifier.size(22.dp))
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        SystemBackupBoardCopy.title(SystemBackupBoardCopy.exportedAt(manifest.exportedAt)),
                        color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        SystemBackupBoardCopy.summary(
                            works = manifest.works.size,
                            queues = manifest.readingQueues.orEmpty().size,
                            collections = manifest.collections.orEmpty().size,
                            byteCount = pending.archiveByteCount
                        ),
                        color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp
                    )
                }
            }
            BackupContentsCount("Saved links", manifest.bookmarks.size)
            BackupContentsCount("Custom fonts", manifest.fonts.size)
        }
    }
}

@Composable
private fun BackupContentsCount(label: String, count: Int) {
    val tokens = LocalKudosTokens.current
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Text(label, Modifier.weight(1f), color = tokens.primaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        Text("$count", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
    }
}

/** iOS `BackupImportSheet.modeRow`: a selectable row with a radio mark, title and detail. */
@Composable
private fun BackupModeRow(title: String, detail: String, selected: Boolean, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 52.dp)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            if (selected) Icons.Filled.RadioButtonChecked else Icons.Outlined.RadioButtonUnchecked,
            contentDescription = null,
            tint = if (selected) tokens.accentInk else tokens.secondaryInk,
            modifier = Modifier.size(24.dp)
        )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
            Text(detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}

/** iOS `ReplaceLibraryConfirmationView`'s form: counts, the warning, the tick and pause-sync. */
@Composable
private fun ReplaceLibraryReview(
    pending: PendingBackupImport,
    acknowledgeRemoval: Boolean,
    pauseSync: Boolean,
    onAcknowledgeRemoval: (Boolean) -> Unit,
    onPauseSync: (Boolean) -> Unit
) {
    val preview = pending.preview
    val tokens = LocalKudosTokens.current
    SettingsSection(label = "This backup", footnote = null) {
        SubjectFormRow("Works in your library", value = "${preview.localWorkCount}")
        SubjectRowSeparator()
        SubjectFormRow("Works in this backup", value = "${preview.fileWorkCount}")
        SubjectRowSeparator()
        SubjectFormRow("Will be added", value = "${preview.willAdd}")
        SubjectRowSeparator()
        SubjectFormRow("Will be removed", value = "${preview.willRemove}")
        SubjectRowSeparator()
        SubjectFormRow("In both", value = "${preview.inBoth}")
    }
    // iOS shows this only on the Replace review, and only for a large removal.
    if (!preview.isLibraryEmpty && preview.isMuchSmallerThanLibrary) {
        SettingsSection(footnote = null) {
            Text(
                text = "This backup has far fewer works than your current library.",
                color = MaterialTheme.colorScheme.tertiary,
                fontSize = 16.sp,
                lineHeight = 22.sp,
                modifier = Modifier.padding(horizontal = 13.dp, vertical = 12.dp)
            )
        }
    }
    SettingsSection(footnote = BackupRestoreCopy.replaceFooterText) {
        // iOS asks for acknowledgement even when the removal count is zero.
        SubjectFormRow(
            label = "Remove ${preview.willRemove} works that are not in this backup",
            trailing = {
                SubjectToggle(
                    checked = acknowledgeRemoval,
                    onCheckedChange = onAcknowledgeRemoval,
                    contentDescription = "Remove ${preview.willRemove} works that are not in this backup"
                )
            }
        )
        if (pending.syncEnabled) {
            SubjectRowSeparator()
            SubjectFormRow(
                label = "Pause Library Sync on this device",
                trailing = {
                    SubjectToggle(
                        checked = pauseSync,
                        onCheckedChange = onPauseSync,
                        contentDescription = "Pause Library Sync on this device"
                    )
                }
            )
            Text(
                text = "If you leave Library Sync on, it will add the removed works back. " +
                    "Pause it on this device?",
                color = tokens.secondaryInk,
                fontSize = 13.sp,
                lineHeight = 18.sp,
                modifier = Modifier.padding(horizontal = 13.dp).padding(bottom = 8.dp)
            )
        }
        // Android takes the undo copy when Replace is confirmed, not when this step opens, and
        // never replaces without one (DECISIONS 2026-10-16), so it says so here.
        Text(
            text = "Kudos saves a copy of your current library before replacing it. " +
                "If the copy cannot be saved, your library will not be replaced.",
            color = tokens.secondaryInk,
            fontSize = 13.sp,
            lineHeight = 18.sp,
            modifier = Modifier.padding(horizontal = 13.dp, vertical = 12.dp)
        )
    }
}

private fun userFacingError(prefix: String, error: Throwable): String {
    val detail = when (error) {
        is BackupError -> error.message
        else -> error.message
    }?.takeIf { it.isNotBlank() } ?: error::class.simpleName ?: "Unknown error"
    return "$prefix: $detail"
}
