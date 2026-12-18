package io.github.cidy02.kudos.onboarding

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.app.KudosAppContainer
import io.github.cidy02.kudos.backup.SyncResult
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonSize
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight
import kotlinx.coroutines.launch

/**
 * The sync-folder setup's words (iOS `SyncOnboardingBoardCopy` and the literals in
 * `SyncFolderOnboardingView`), kept pure so tests can pin them to iOS's `SystemBoardCopyTests`.
 * Titles of the four rows are sentence case, as iOS's. The one Android adaptation is the first
 * row: iOS names iCloud Drive; Android names the system folder picker and "a cloud storage app",
 * because the picker lists whatever storage apps are installed (DECISIONS 2026-10-05).
 */
object SyncOnboardingBoardCopy {
    const val TITLE = "Protect Your Library"
    const val SUBTITLE = "Optional. You can set this up any time in Settings."
    const val CHOOSE_FOLDER = "Choose Sync Folder"
    const val CONNECTING = "Connecting sync folder"
    const val NOT_NOW = "Not Now"
    const val DONT_REMIND = "Don't remind me again"
    const val COULDNT_CONNECT = "Couldn't Connect"

    data class Point(val icon: ImageVector, val title: String, val message: String)

    /** iOS's four rows in order: folder, wifi.slash, clock, ipad.and.iphone. */
    val points: List<Point> = listOf(
        Point(
            Icons.Outlined.Folder,
            "Choose a folder",
            "Pick one in the system folder picker; Kudos keeps a second copy of your library there. " +
                "In a cloud storage app's folder, that app keeps it on your other devices too."
        ),
        Point(
            Icons.Outlined.WifiOff,
            "Works fully offline",
            "Skip this and Kudos still works; nothing needs the internet."
        ),
        Point(
            Icons.Outlined.Schedule,
            "Changes take a moment",
            "Kudos saves the same file as a backup. Updates are not instant."
        ),
        Point(
            Icons.Outlined.Devices,
            "More than one device?",
            "Point each one at the same folder, then pair them in Settings."
        )
    )

    /** iOS's system blue for the hero and row symbols: #007AFF, #0A84FF in a dark scheme. */
    fun iconBlue(theme: ReaderTheme): Color =
        if (theme.isDarkFamily) Color(0xFF0A84FF) else Color(0xFF007AFF)

    /** The hero tile under the symbol: #E5F1FF, or the blue at 18 % in a dark scheme. */
    fun heroTileFill(theme: ReaderTheme): Color =
        if (theme.isDarkFamily) iconBlue(theme).copy(alpha = 0.18f) else Color(0xFFE5F1FF)
}

@Composable
fun SyncFolderOnboardingScreen(
    container: KudosAppContainer,
    onFinished: (permanentlyDismissed: Boolean) -> Unit,
    modifier: Modifier = Modifier
) {
    val scope = rememberCoroutineScope()
    var dontRemindAgain by remember { mutableStateOf(false) }
    var isConnecting by remember { mutableStateOf(false) }
    var connectionError by remember { mutableStateOf<String?>(null) }
    androidx.activity.compose.BackHandler {
        if (!isConnecting) onFinished(dontRemindAgain)
    }

    val launcher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        isConnecting = true
        connectionError = null
        
        scope.launch {
            try {
                container.syncRepository.connect(uri)
                when (val result = container.syncRepository.runSync()) {
                    is SyncResult.Error -> {
                        connectionError = result.message
                        return@launch
                    }
                    SyncResult.SkippedAlreadyRunning -> return@launch
                    is SyncResult.Success -> Unit
                }

                container.settingsRepository.setHasConfiguredSyncFolder(true)
                onFinished(false)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                connectionError = e.localizedMessage ?: "Unknown error"
            } finally {
                isConnecting = false
            }
        }
    }

    SyncFolderOnboardingContent(
        dontRemindAgain = dontRemindAgain,
        onDontRemindAgainChange = { dontRemindAgain = it },
        isConnecting = isConnecting,
        connectionError = connectionError,
        onChooseFolder = { launcher.launch(null) },
        onNotNow = { onFinished(dontRemindAgain) },
        modifier = modifier
    )
}

@Composable
fun SyncFolderOnboardingContent(
    dontRemindAgain: Boolean,
    onDontRemindAgainChange: (Boolean) -> Unit,
    isConnecting: Boolean,
    connectionError: String?,
    onChooseFolder: () -> Unit,
    onNotNow: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    // iOS: OnboardingScaffold(introSpacing: 30, topInset: 44, bottomInset: 8), footer spacing 12.
    OnboardingScaffold(
        modifier = modifier,
        introSpacing = 30.dp,
        topInset = 44.dp,
        bottomInset = 8.dp,
        footerSpacing = 12.dp,
        content = {
            SyncFolderHeader()
            SyncFolderPoints(connectionError)
        },
        footer = {
            // Android keeps its checkbox, read by Not Now and Back (DECISIONS 2026-10-21);
            // iOS has a third "Don't Remind Me Again" button. See parity-reviews/SHELL-7.md.
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp)
                    .semantics(mergeDescendants = true) {}
                    .toggleable(
                        value = dontRemindAgain,
                        enabled = !isConnecting,
                        role = Role.Checkbox,
                        onValueChange = onDontRemindAgainChange
                    )
            ) {
                Checkbox(
                    checked = dontRemindAgain,
                    onCheckedChange = null,
                    enabled = !isConnecting,
                    colors = CheckboxDefaults.colors(
                        checkedColor = tokens.accent,
                        checkmarkColor = SubjectPalette.label(tokens.accent),
                        uncheckedColor = tokens.secondaryInk
                    )
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    SyncOnboardingBoardCopy.DONT_REMIND,
                    style = KudosType.subheadline,
                    color = tokens.primaryInk,
                    modifier = Modifier.weight(1f)
                )
            }
            KudosButton(
                onClick = onChooseFolder,
                variant = KudosButtonVariant.Primary,
                size = KudosButtonSize.Confirm,
                enabled = !isConnecting,
                modifier = Modifier.fillMaxWidth()
            ) {
                if (isConnecting) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(22.dp).semantics {
                            contentDescription = SyncOnboardingBoardCopy.CONNECTING
                        },
                        color = LocalContentColor.current,
                        strokeWidth = 2.5.dp
                    )
                } else {
                    Text(SyncOnboardingBoardCopy.CHOOSE_FOLDER)
                }
            }
            TextButton(
                onClick = onNotNow,
                enabled = !isConnecting,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = tokens.accentInk,
                    disabledContentColor = tokens.secondaryInk
                )
            ) {
                Text(SyncOnboardingBoardCopy.NOT_NOW, style = KudosType.body, textAlign = TextAlign.Center)
            }
        }
    )
}

@Composable
private fun SyncFolderHeader() {
    val tokens = LocalKudosTokens.current
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        // iOS: icloud.and.arrow.down at 36 in system blue, on a 64 tile with the card corner.
        Box(
            modifier = Modifier
                .size(64.dp)
                .background(
                    SyncOnboardingBoardCopy.heroTileFill(tokens.theme),
                    RoundedCornerShape(SubjectMetrics.cornerRadius)
                ),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Outlined.CloudDownload,
                contentDescription = null,
                modifier = Modifier.size(36.dp),
                tint = SyncOnboardingBoardCopy.iconBlue(tokens.theme)
            )
        }
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = SyncOnboardingBoardCopy.TITLE,
                // iOS `.title.weight(.heavy)`.
                style = KudosType.title1.weight(FontWeight.ExtraBold),
                color = tokens.primaryInk,
                textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() }
            )
            Text(
                text = SyncOnboardingBoardCopy.SUBTITLE,
                style = KudosType.subheadline,
                color = tokens.secondaryInk,
                textAlign = TextAlign.Center
            )
        }
    }
}

@Composable
private fun SyncFolderPoints(error: String?) {
    val blue = SyncOnboardingBoardCopy.iconBlue(LocalKudosTokens.current.theme)
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(22.dp)
    ) {
        SyncOnboardingBoardCopy.points.forEach { point ->
            OnboardingPoint(
                icon = point.icon,
                title = point.title,
                body = point.message,
                iconWidth = 30.dp,
                horizontalSpacing = 14.dp,
                messageStyle = KudosType.footnote,
                iconColor = blue
            )
        }
        if (error != null) {
            // iOS draws this row with the default row style (accent symbol, Subheadline).
            OnboardingPoint(
                icon = Icons.Outlined.WarningAmber,
                title = SyncOnboardingBoardCopy.COULDNT_CONNECT,
                body = error
            )
        }
    }
}
