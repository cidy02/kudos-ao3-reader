package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.foundation.Image
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.settings.SettingsActionRow
import io.github.cidy02.kudos.settings.SettingsLinkRow
import io.github.cidy02.kudos.settings.SettingsPanel
import io.github.cidy02.kudos.ui.subject.LocalSettingsFormGround
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.QrCode2
import io.github.cidy02.kudos.settings.SettingsSection
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.works.WorkRepository
import java.time.Duration
import java.time.Instant
import kotlinx.coroutines.launch
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.PhoneAndroid
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import io.github.cidy02.kudos.settings.SubjectTextFieldRow
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale

/**
 * The Devices section of the Sync Folder page (iOS `TombstoneTrustSettingsSection`): this
 * device, the paired devices with rename, undo and revoke, and the pairing sheet. Android's
 * pairing role is QR-generate-only; this device never scans a code itself.
 */
@Composable
fun PairingCard(
    settingsRepository: SettingsRepository,
    @Suppress("UNUSED_PARAMETER") database: KudosDatabase,
    @Suppress("UNUSED_PARAMETER") workRepository: WorkRepository,
    /** iOS `lastSyncAt`: the This Device row says when it last synced. */
    lastSyncAt: Instant? = null
) {
    val tokens = LocalKudosTokens.current
    MaterialTheme(
        colorScheme = MaterialTheme.colorScheme.copy(
            primary = tokens.accent,
            onSurface = tokens.primaryInk,
            onSurfaceVariant = tokens.secondaryInk,
            surface = tokens.background,
            surfaceContainerLow = tokens.background
        )
    ) {
        PairingContent(settingsRepository, lastSyncAt)
    }
}

@Composable
private fun PairingContent(
    settingsRepository: SettingsRepository,
    lastSyncAt: Instant?
) {
    val trustStore = remember { TombstoneTrustStore(settingsRepository) }
    val revocationService = remember {
        KeyRevocationService(trustStore)
    }
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    val tokens = LocalKudosTokens.current

    var showSheet by remember { mutableStateOf(false) }
    var trustedDevices by remember { mutableStateOf<List<TrustedDevice>>(emptyList()) }
    var unknownSignerCount by remember { mutableStateOf(0) }
    var revokeTarget by remember { mutableStateOf<TrustedDevice?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    DebugShotEffect("pairing", ready = trustedDevices.any { it.label == "Demo reading tablet" }) { name ->
        if (name == "revokedevice") revokeTarget = trustedDevices.first { it.label == "Demo reading tablet" }
        else showSheet = true
    }

    // Re-read whenever the underlying trust set changes — trust()/revoke()
    // both write TrustedTombstonePublicKeys, so this Flow is the refresh signal.
    val trustedHexes by settingsRepository.trustedTombstonePublicKeys.collectAsState(initial = emptySet())
    LaunchedEffect(trustedHexes) {
        trustedDevices = trustStore.trustedDevices()
    }
    val unknownSignerIds by settingsRepository.unknownSignerTombstoneIds.collectAsState(initial = emptySet())
    LaunchedEffect(unknownSignerIds) {
        unknownSignerCount = unknownSignerIds.size
    }
    val copyKey: () -> Unit = {
        val hex = runCatching { TombstoneSigning.publicKeyHex() }.getOrDefault("")
        if (hex.isNotBlank()) {
            clipboard.setText(AnnotatedString(PairingKeyCodec.encode(hex)))
            // Android 13 and later confirm a copy themselves; earlier versions show nothing, so the
            // Devices status line says it (DATA-12 review P3-5).
            if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.TIRAMISU) {
                status = "Copied this device's key."
            }
        } else {
            status = "This device's key is unavailable."
        }
    }

    SettingsSection(
        label = "Devices",
        // iOS trusts devices on the same Apple account automatically; Android has no such account,
        // so two devices take each other's deletions only once each has paired the other.
        footnote = "Kudos checks that deletions came from one of your devices. Pair each of your " +
            "other devices here, and pair this one on each of them: scan its QR code or " +
            "share its pairing code. Deletions from a device that is not paired are " +
            "ignored. A backup file can never mark a device as trusted."
    ) {
        // iOS `thisDeviceRow`: Copy Key is its context menu and its accessibility action.
        val thisTitle = TrustedDeviceCopy.thisDeviceTitle()
        val thisDetail = TrustedDeviceCopy.thisDeviceStatus(lastSyncAt)
        Row(
            Modifier
                .fillMaxWidth()
                // A long press is Android's context menu; there is no tap action.
                .pointerInput(Unit) { detectTapGestures(onLongPress = { copyKey() }) }
                .semantics(mergeDescendants = true) {
                    customActions = listOf(CustomAccessibilityAction("Copy Key") { copyKey(); true })
                }
                .padding(horizontal = 13.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            SyncDeviceIcon(Icons.Outlined.PhoneAndroid)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(thisTitle, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
                Text(thisDetail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
        }

        if (unknownSignerCount > 0) {
            val label = if (unknownSignerCount == 1) {
                "1 deletion skipped from an unpaired device"
            } else {
                "$unknownSignerCount deletions skipped from an unpaired device"
            }
            SubjectRowSeparator()
            SettingsActionRow(
                label = label,
                icon = Icons.Outlined.WarningAmber,
                onClick = {
                    // iOS clears the count before the sheet, so the prompt is acted on.
                    unknownSignerCount = 0
                    scope.launch { settingsRepository.clearUnknownSignerTombstoneIds() }
                    showSheet = true
                }
            )
        }

        SubjectRowSeparator()
        if (trustedDevices.isEmpty()) {
            Text(
                TrustedDeviceCopy.emptyState,
                modifier = Modifier.padding(horizontal = 13.dp, vertical = 12.dp),
                color = tokens.secondaryInk,
                fontSize = 13.sp,
                lineHeight = 18.sp
            )
        } else {
            trustedDevices.forEachIndexed { index, device ->
                if (index > 0) SubjectRowSeparator()
                TrustedDeviceRow(
                    device = device,
                    undoWindow = trustStore.undoWindow,
                    onRename = { newLabel ->
                        scope.launch {
                            trustStore.rename(device.publicKeyHex, newLabel)
                            trustedDevices = trustStore.trustedDevices()
                        }
                    },
                    onUndo = {
                        scope.launch {
                            if (trustStore.undoTrust(device.publicKeyHex)) {
                                trustedDevices = trustStore.trustedDevices()
                                status = "Undid trust for that device."
                            }
                        }
                    },
                    onRevoke = { revokeTarget = device }
                )
            }
        }

        SubjectRowSeparator()
        SettingsActionRow(label = TrustedDeviceCopy.addDevice, icon = Icons.Outlined.Add, onClick = { showSheet = true })
        status?.let {
            Text(
                it,
                modifier = Modifier.padding(horizontal = 13.dp).padding(bottom = 12.dp),
                color = tokens.secondaryInk,
                fontSize = 13.sp,
                lineHeight = 18.sp
            )
        }
    }

    if (showSheet) {
        PairingBottomSheet(
            trustStore = trustStore,
            onDismiss = { showSheet = false },
            onTrusted = {
                scope.launch { trustedDevices = trustStore.trustedDevices() }
                showSheet = false
            }
        )
    }

    revokeTarget?.let { target ->
        RevokeDeviceDialog(
            device = target,
            onDismiss = { revokeTarget = null },
            onConfirm = { reason ->
                scope.launch {
                    // iOS RevokeDeviceSheet only removes the key. It does not restore works.
                    revocationService.revoke(target.publicKeyHex, reason)
                    trustedDevices = trustStore.trustedDevices()
                    status = "Revoked that device."
                }
                revokeTarget = null
            }
        )
    }
}

/** iOS `SystemSyncDeviceIcon`: an accent glyph on a small rounded tile. */
@Composable
private fun SyncDeviceIcon(icon: ImageVector) {
    val tokens = LocalKudosTokens.current
    Box(
        Modifier.size(26.dp).background(tokens.glassFill(0.12), RoundedCornerShape(6.dp)),
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(16.dp))
    }
}

/** iOS `TrustedDeviceRow`: icon, name, "Trusted since", Rename and Undo Trust or Revoke beside them. */
@Composable
private fun TrustedDeviceRow(
    device: TrustedDevice,
    undoWindow: Duration,
    onRename: (String) -> Unit,
    onUndo: () -> Unit,
    onRevoke: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    var renaming by remember(device.publicKeyHex) { mutableStateOf(false) }
    var nameDraft by remember(device.publicKeyHex) { mutableStateOf(device.label) }
    val withinUndoWindow = Duration.between(device.trustedAt, Instant.now()) <= undoWindow
    val displayLabel = device.label.ifBlank { "Unnamed device" }
    val stacked = isAccessibilityFontScale()
    val actions: @Composable () -> Unit = {
        TrustedDeviceAction("Rename") {
            nameDraft = device.label
            renaming = true
        }
        if (withinUndoWindow) {
            TrustedDeviceAction("Undo Trust", onClick = onUndo)
        } else {
            TrustedDeviceAction("Revoke", destructive = true, onClick = onRevoke)
        }
    }

    Column(Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            SyncDeviceIcon(Icons.Outlined.Devices)
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(displayLabel, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
                Text(TrustedDeviceCopy.trustedSince(device.trustedAt), color = tokens.secondaryInk,
                    fontSize = 13.sp, lineHeight = 18.sp)
            }
            if (!stacked) actions()
        }
        if (stacked) Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) { actions() }
        if (renaming) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    SubjectTextFieldRow(
                        label = "Name this device",
                        value = nameDraft,
                        placeholder = "Name this device",
                        onValueChange = { nameDraft = it },
                        fieldOnly = true
                    )
                }
                TrustedDeviceAction("Save") {
                    onRename(nameDraft)
                    renaming = false
                }
            }
        }
    }
}

/** iOS's borderless footnote button in a device row. */
@Composable
private fun TrustedDeviceAction(label: String, destructive: Boolean = false, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    TextButton(
        onClick = onClick,
        colors = ButtonDefaults.textButtonColors(contentColor = if (destructive) tokens.destructive else tokens.accentInk)
    ) { Text(label, fontSize = 13.sp) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PairingBottomSheet(
    trustStore: TombstoneTrustStore,
    onDismiss: () -> Unit,
    onTrusted: () -> Unit
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val tokens = LocalKudosTokens.current
    // iOS's grouped form: the page's ground with card-surface groups, as the Read Aloud sheet's.
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState,
        containerColor = tokens.background, contentColor = tokens.primaryInk) {
        PairingSheetContent(trustStore, onDismiss, onTrusted)
    }
}

/** The pairing sheet's content, apart from its window so a test can host it. */
@Composable
internal fun PairingSheetContent(
    trustStore: TombstoneTrustStore,
    onDismiss: () -> Unit,
    onTrusted: () -> Unit
) {
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()

    var deviceHex by remember { mutableStateOf("") }
    var showQr by remember { mutableStateOf(false) }
    var showAdvanced by remember { mutableStateOf(false) }
    var pasteText by remember { mutableStateOf("") }
    var confirmedFromOwnDevice by remember { mutableStateOf(false) }
    var trustLabel by remember { mutableStateOf("") }
    var justTrustedHex by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        deviceHex = TombstoneSigning.publicKeyHex()
    }

    val tokens = LocalKudosTokens.current
    CompositionLocalProvider(LocalSettingsFormGround provides true) {
        Column(
            modifier = Modifier
                .padding(bottom = 24.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.accountGutter),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    "Add a Device",
                    style = MaterialTheme.typography.titleLarge,
                    modifier = Modifier.weight(1f)
                )
                TextButton(onClick = onDismiss) { Text("Close") }
            }

            if (justTrustedHex == null) {
                // iOS's header card. Android never scans, so it takes iOS's non-scanning text (macOS's).
                SettingsPanel {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Icon(
                            Icons.Outlined.Sync, contentDescription = null, tint = tokens.accentInk,
                            modifier = Modifier.size(22.dp)
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                "Sync with another device",
                                color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                                fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold,
                                modifier = Modifier.semantics { heading() }
                            )
                            Text(
                                "Show your code so another device can trust deletions from this device.",
                                color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp
                            )
                        }
                    }
                }

                // One card of icon rows, as iOS's (A88b); its Scan a QR Code is iOS's only.
                SettingsPanel {
                    SettingsActionRow(
                        label = if (showQr) "Hide My QR Code" else TrustedDeviceCopy.showCodeTitle(),
                        onClick = { showQr = !showQr },
                        icon = Icons.Outlined.QrCode2,
                        enabled = deviceHex.isNotBlank()
                    )

                    if (showQr && deviceHex.isNotBlank()) {
                        val payload = PairingKeyCodec.encode(deviceHex)
                        val bitmap = remember(deviceHex) { QrCodeGenerator.encode(payload) }
                        Image(
                            bitmap = bitmap.asImageBitmap(),
                            contentDescription = "QR code of this device's public key",
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(220.dp)
                        )
                    }

                    SubjectRowSeparator(inset = 47.dp)
                    SettingsActionRow(
                        label = "Copy My Key",
                        onClick = {
                            clipboard.setText(AnnotatedString(PairingKeyCodec.encode(deviceHex)))
                        },
                        icon = Icons.Outlined.ContentCopy,
                        enabled = deviceHex.isNotBlank()
                    )
                }

                // iOS's DisclosureGroup: the field, the confirmation and Trust open under it.
                SettingsPanel {
                    SettingsLinkRow(
                        label = "Type a Key Instead",
                        onClick = { showAdvanced = !showAdvanced },
                        expanded = showAdvanced
                    )

                    if (showAdvanced) {
                        OutlinedTextField(
                            value = pasteText,
                            onValueChange = { pasteText = it; error = null },
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 13.dp),
                            singleLine = true,
                            label = { Text("Other device's key") },
                            placeholder = { Text("kudos-pub-v1:… or 64-char hex") }
                        )
                        SubjectFormRow(
                            label = "I got this key from my own device",
                            trailing = {
                                SubjectToggle(
                                    checked = confirmedFromOwnDevice,
                                    onCheckedChange = { confirmedFromOwnDevice = it },
                                    contentDescription = "I got this key from my own device"
                                )
                            }
                        )
                        SettingsActionRow(
                            label = "Trust",
                            onClick = {
                                val hex = PairingKeyCodec.decode(pasteText)
                                if (hex == null) {
                                    error = "Not a recognizable Kudos device key."
                                    return@SettingsActionRow
                                }
                                scope.launch {
                                    if (trustStore.trust(hex)) {
                                        justTrustedHex = hex
                                    } else {
                                        error = "That key can't be trusted (it may be revoked)."
                                    }
                                }
                            },
                            enabled = PairingTrustGate.canTrust(pasteText, confirmedFromOwnDevice)
                        )
                    }
                }
                error?.let {
                    Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(horizontal = SubjectMetrics.accountGutter))
                }

                SelectionContainer(Modifier.padding(horizontal = SubjectMetrics.accountGutter)) {
                    Text(
                        deviceHex.ifBlank { "Generating…" },
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else {
                // Trusted just now — name it locally. Never pre-filled from
                // the QR/pasted payload; the field starts blank.
                Text(
                    "This device is now trusted. Give it a name you will recognize later.",
                    modifier = Modifier.padding(horizontal = SubjectMetrics.accountGutter)
                )
                OutlinedTextField(
                    value = trustLabel,
                    onValueChange = { trustLabel = it },
                    modifier = Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.accountGutter),
                    singleLine = true,
                    label = { Text("Device name") },
                    placeholder = { Text("e.g. Sam's iPhone") }
                )
                SettingsPanel {
                    SettingsActionRow(
                        label = "Done",
                        onClick = {
                            val hex = justTrustedHex ?: return@SettingsActionRow
                            scope.launch {
                                if (trustLabel.isNotBlank()) trustStore.rename(hex, trustLabel)
                                onTrusted()
                            }
                        }
                    )
                }
            }
        }
    }
}

@Composable
private fun RevokeDeviceDialog(
    device: TrustedDevice,
    onDismiss: () -> Unit,
    onConfirm: (KeyRevocationReason) -> Unit
) {
    // Stolen/compromised is the default-selected, safe-lazy option.
    var reason by remember { mutableStateOf(KeyRevocationReason.STOLEN_OR_COMPROMISED) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text("Revoke ${device.label.ifBlank { "This Device" }}", color = LocalKudosTokens.current.primaryInk)
        },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text("Why are you removing this device?", color = LocalKudosTokens.current.primaryInk)
                Column(Modifier.subjectPanel()) {
                    SubjectFormRow(
                        label = "Stolen or compromised",
                        trailing = {
                            RadioButton(
                                selected = reason == KeyRevocationReason.STOLEN_OR_COMPROMISED,
                                onClick = { reason = KeyRevocationReason.STOLEN_OR_COMPROMISED }
                            )
                        }
                    )
                    SubjectRowSeparator()
                    SubjectFormRow(
                        label = "Retired or sold",
                        trailing = {
                            RadioButton(
                                selected = reason == KeyRevocationReason.RETIRED_OR_SOLD,
                                onClick = { reason = KeyRevocationReason.RETIRED_OR_SOLD }
                            )
                        }
                    )
                }
            }
        },
        confirmButton = {
            SettingsActionRow(
                label = "Revoke",
                onClick = { onConfirm(reason) },
                destructive = true,
                modifier = Modifier.testTag("confirmRevoke")
            )
        },
        dismissButton = {
            SettingsActionRow(label = "Cancel", onClick = onDismiss)
        }
    )
}
