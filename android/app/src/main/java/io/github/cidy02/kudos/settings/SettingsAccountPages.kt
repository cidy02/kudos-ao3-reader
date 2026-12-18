package io.github.cidy02.kudos.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Key
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.components.LogOutConfirmation
import io.github.cidy02.kudos.ui.components.WorkSymbolTile
import io.github.cidy02.kudos.ui.components.WorkSymbolTileView
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonBlock
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectSkeletonAlpha
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch

// Settings › AO3 Account and Settings › Privacy (iOS `Settings/SettingsAccountPages.swift`).

/**
 * The device as iOS's `ThisDevice.name` names it in copy ("this iPhone"). Android names no
 * model: "device" is the word every other Android privacy line already uses.
 */
internal const val SettingsThisDeviceName = "device"

/** iOS `SettingsAccountCopy`: Settings › AO3 Account (`Settings-Account`). */
internal object SettingsAccountCopy {
    fun loggedInTitle(username: String): String = "Logged in as $username"

    fun sessionSubtitle(deviceName: String): String = "Session stored on this $deviceName only"

    const val FOOTER = "Sign in to use your AO3 bookmarks, history, subscriptions, kudos, " +
        "comments, and restricted works in Kudos."

    /** iOS `username.first.map { String($0).uppercased() } ?? "?"`: the first character, not a half of a pair. */
    fun avatarInitial(username: String): String {
        if (username.isEmpty()) return "?"
        val end = username.offsetByCodePoints(0, 1)
        return username.substring(0, end).uppercase()
    }
}

/** iOS `SystemPrivacyBoardCopy` and the fixed lines of `SettingsPrivacyPage`. */
internal object SettingsPrivacyCopy {
    const val MATURE_HEADER = "Mature and Explicit works"
    const val HIDE_MATURE = "Hide mature content"

    /**
     * iOS says "Require Face ID to reveal" on iPhone and "Require authentication to reveal"
     * elsewhere; Android's prompt takes any biometric (fingerprint or face).
     */
    const val AUTHENTICATION_TITLE = "Require biometric to reveal"

    val dataHeader: String get() = "Data on this $SettingsThisDeviceName"

    /** iOS names the Keychain; Android keeps the session in an encrypted file only this app can read. */
    const val DATA_FOOTER = "Kudos keeps your reading on this device. Your AO3 sign-in stays encrypted " +
        "on this device and is never in a backup."

    const val PRIVACY_DATA_LINK = "Privacy and Local Data"

    fun modeTitle(mode: MatureContentMode): String = when (mode) {
        MatureContentMode.Obscure -> "Blur"
        MatureContentMode.Hide -> "Hide Completely"
    }

    fun matureFooter(hidingMature: Boolean): String =
        if (hidingMature) "Applies to your Library, Home and history. Revealed works hide again when Kudos locks."
        else "You see Mature and Explicit works normally."
}

/**
 * Settings › AO3 Account (iOS `SettingsAccountPage` / `AO3AccountSettingsSection`): the AO3
 * session rows, the only section in Settings that touches AO3, and it says so in its footer.
 */
@Composable
fun SettingsAccountPage(
    authRepository: AO3AuthRepository?,
    onLogin: () -> Unit,
    onOpenAO3Preferences: () -> Unit = {}
) {
    val scope = rememberCoroutineScope()
    var confirmingLogOut by remember { mutableStateOf(false) }
    LogOutConfirmation(
        show = confirmingLogOut,
        onConfirm = {
            confirmingLogOut = false
            scope.launch { authRepository?.logout() }
        },
        onDismissRequest = { confirmingLogOut = false }
    )
    val authState by (authRepository?.state ?: flowOf(AO3AuthState.SignedOut))
        .collectAsState(initial = authRepository?.state?.value ?: AO3AuthState.SignedOut)
    // iOS shows the sign-in notice (a session that ended, say) in place of the footnote (A66 #17).
    val notice by (authRepository?.noticeMessage ?: flowOf(null)).collectAsState(initial = null)
    SettingsPage(title = "AO3 Account") {
        item {
            SettingsSection(footnote = notice ?: SettingsAccountCopy.FOOTER, label = "AO3") {
                when (val state = authState) {
                    // Restoring the AO3 session: the shape of the signed-in row.
                    AO3AuthState.Restoring -> SettingsSkeletonListRow(width = 96, trailingWidth = 120)
                    is AO3AuthState.SignedIn -> {
                        SettingsAccountIdentityRow(state.username)
                        SubjectRowSeparator()
                        SettingsValueRow(
                            label = "AO3 Preferences",
                            icon = Icons.Outlined.Tune,
                            tile = Color(0xFF8E8E93),
                            onClick = onOpenAO3Preferences
                        )
                        SubjectRowSeparator()
                        // iOS `Button("Log Out", role: .destructive)`: red text, no icon.
                        SettingsActionRow(label = "Log Out", onClick = { confirmingLogOut = true }, destructive = true)
                    }
                    // iOS: `.signedOut, .signingIn, .usingFallback` all offer the sign-in.
                    else -> SettingsValueRow(
                        label = "Log In to AO3…",
                        icon = Icons.Outlined.Key,
                        tile = Color(0xFF821019),
                        actionInk = true,
                        showsDisclosure = false,
                        onClick = onLogin
                    )
                }
            }
        }
    }
}

/** The signed-in row: the username's initial on its own colour, who is signed in, and where. */
@Composable
internal fun SettingsAccountIdentityRow(username: String) {
    val tokens = LocalKudosTokens.current
    val identity = remember(username, tokens.theme) { SubjectPalette.fromHue(HomeFacts.coverHue(username), tokens.theme) }
    val title = SettingsAccountCopy.loggedInTitle(username)
    val subtitle = SettingsAccountCopy.sessionSubtitle(SettingsThisDeviceName)
    Row(
        Modifier
            .fillMaxWidth()
            .clearAndSetSemantics {
                contentDescription = title
                stateDescription = subtitle
            }
            .padding(horizontal = 13.dp, vertical = 9.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.size(36.dp).background(identity.accent, CircleShape), contentAlignment = Alignment.Center) {
            Text(
                SettingsAccountCopy.avatarInitial(username),
                color = identity.labelOnAccent,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold
            )
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
            Text(subtitle, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}

/** iOS `SkeletonListRow`: a 14-high line, and a second one at the trailing edge; hidden from TalkBack. */
@Composable
private fun SettingsSkeletonListRow(width: Int, trailingWidth: Int?) {
    val alpha = subjectSkeletonAlpha()
    Row(
        Modifier
            .fillMaxWidth()
            .clearAndSetSemantics { testTag = SettingsAccountRestoringTag }
            .graphicsLayer { this.alpha = alpha }
            .padding(horizontal = 13.dp, vertical = 15.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        // Each block is as wide as asked, or narrower when the row is (iOS `SkeletonTextLine`).
        SubjectSkeletonBlock(height = 14, width = width)
        if (trailingWidth != null) {
            Spacer(Modifier.weight(1f))
            SubjectSkeletonBlock(height = 14, width = trailingWidth)
        }
    }
}

internal const val SettingsAccountRestoringTag = "settings-account-restoring"

/**
 * Settings › Privacy (iOS `SettingsPrivacyPage`, board 51): mature-content privacy, the data
 * kept on this device with a clear for each (the same figures and confirmations as Privacy and
 * Local Data, through [LocalDataClearDialogs]), and the way on to Privacy and Local Data.
 */
@Composable
fun SettingsPrivacySettingsPage(
    repository: SettingsRepository,
    settings: KudosSettings,
    onOpenPrivacyData: () -> Unit,
    workRepository: WorkRepository? = null,
    fandomCatalogCache: FandomCatalogCache? = null,
    footprintScanner: LocalDataFootprintScanner? = null
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val tokens = LocalKudosTokens.current
    val cache = remember(fandomCatalogCache, context) {
        fandomCatalogCache ?: FandomCatalogCache(context.cacheDir.toPath())
    }
    val hide = settings.privacy.hideMatureContent

    val history by remember(workRepository) {
        workRepository?.observeHistoryOnlyWorks() ?: flowOf(emptyList())
    }.collectAsState(initial = emptyList())
    val positions by remember(workRepository) {
        workRepository?.observePositionedWorks() ?: flowOf(emptyList())
    }.collectAsState(initial = emptyList())
    val freeable by remember(workRepository) {
        workRepository?.observeFreeableCopies() ?: flowOf(emptyList())
    }.collectAsState(initial = emptyList())

    // iOS measures the cache when the page opens and again after a clear; an em dash until then.
    var measurement by remember { mutableIntStateOf(0) }
    var cacheBytes by remember(footprintScanner) { mutableStateOf<Long?>(null) }
    LaunchedEffect(footprintScanner, measurement) {
        cacheBytes = footprintScanner?.cacheBytes()
    }
    // The downloads' size belongs to the works it measured; a new set shows the count alone until measured.
    val freeableIds = freeable.map { it.id }
    var downloadMeasurement by remember(footprintScanner) { mutableStateOf<Pair<List<String>, Long?>?>(null) }
    LaunchedEffect(footprintScanner, freeableIds) {
        downloadMeasurement = freeableIds to footprintScanner?.copyBytes(freeableIds)
    }
    val downloadBytes = downloadMeasurement?.takeIf { it.first == freeableIds }?.second
    val cacheLabel = cacheBytes?.let { LocalStorageFootprint.formatted(it) } ?: "—"

    var browseCacheCleared by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf<LocalDataClear?>(null) }

    SettingsPage(title = "Privacy") {
        item {
            SettingsSection(
                footnote = SettingsPrivacyCopy.matureFooter(hide),
                label = SettingsPrivacyCopy.MATURE_HEADER,
                top = 14.dp
            ) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = 46.dp)
                        .padding(horizontal = 13.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    WorkSymbolTileView(
                        WorkSymbolTile.rating("Explicit", dark = tokens.isDarkFamily),
                        22.dp,
                        Modifier.clearAndSetSemantics { }
                    )
                    Text(
                        SettingsPrivacyCopy.HIDE_MATURE,
                        Modifier.weight(1f),
                        color = tokens.primaryInk,
                        fontSize = 14.5.sp,
                        lineHeight = 20.sp
                    )
                    SubjectToggle(
                        checked = hide,
                        onCheckedChange = { scope.launch { repository.updateHideMatureContent(it) } },
                        contentDescription = SettingsPrivacyCopy.HIDE_MATURE
                    )
                }
                if (hide) {
                    SubjectRowSeparator()
                    SubjectSegmentedControl(
                        options = MatureContentMode.entries,
                        selected = settings.privacy.matureContentMode,
                        onSelect = { mode -> scope.launch { repository.updateMatureContentMode(mode) } },
                        title = SettingsPrivacyCopy::modeTitle,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp),
                        contentDescription = "How to hide"
                    )
                    SubjectRowSeparator()
                    SettingsToggleRow(
                        label = SettingsPrivacyCopy.AUTHENTICATION_TITLE,
                        checked = settings.privacy.requireBiometricToReveal,
                        onCheckedChange = { scope.launch { repository.updateRequireBiometricToReveal(it) } }
                    )
                }
            }
        }
        item {
            SettingsSection(
                footnote = SettingsPrivacyCopy.DATA_FOOTER,
                label = SettingsPrivacyCopy.dataHeader,
                top = 14.dp
            ) {
                SettingsDataRow(
                    title = "Browse cache",
                    detail = cacheLabel,
                    button = if (browseCacheCleared) "Cleared" else "Clear",
                    enabled = !browseCacheCleared
                ) { confirming = LocalDataClear.BrowseCache }
                SubjectRowSeparator()
                SettingsDataRow(
                    title = "Reading history",
                    detail = LocalDataClearCopy.workCount(history.size),
                    button = "Clear…",
                    enabled = history.isNotEmpty()
                ) { confirming = LocalDataClear.History }
                SubjectRowSeparator()
                SettingsDataRow(
                    title = "Reading positions",
                    detail = LocalDataClearCopy.workCount(positions.size),
                    button = "Clear…",
                    enabled = positions.isNotEmpty()
                ) { confirming = LocalDataClear.Positions }
                SubjectRowSeparator()
                SettingsDataRow(
                    title = "Downloads of finished works",
                    detail = LocalDataClearCopy.downloadDetail(freeable.size, downloadBytes),
                    button = "Free…",
                    enabled = freeable.isNotEmpty()
                ) { confirming = LocalDataClear.Downloads }
            }
        }
        item {
            // iOS: a card of its own under the two panels, not a row in either.
            SettingsPanel(Modifier.padding(top = 14.dp)) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = 46.dp)
                        .clickable(role = Role.Button, onClick = onOpenPrivacyData)
                        .padding(horizontal = 13.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Outlined.Shield, contentDescription = null, tint = tokens.accentInk,
                        modifier = Modifier.size(20.dp))
                    Text(SettingsPrivacyCopy.PRIVACY_DATA_LINK, Modifier.weight(1f), color = tokens.primaryInk,
                        fontSize = 16.sp, lineHeight = 22.sp)
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                        tint = tokens.secondaryInk, modifier = Modifier.size(16.dp))
                }
            }
        }
    }

    LocalDataClearDialogs(
        confirming = confirming,
        onDismiss = { confirming = null },
        historyCount = history.size,
        downloadCount = freeable.size,
        positionCount = positions.size,
        cacheLabel = cacheLabel,
        workRepository = workRepository,
        cache = cache,
        onBrowseCacheCleared = { browseCacheCleared = true },
        onMeasure = { measurement++ }
    )
}

@Composable
private fun SettingsToggleRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 46.dp)
            .padding(horizontal = 13.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, Modifier.weight(1f), color = LocalKudosTokens.current.primaryInk, fontSize = 14.5.sp,
            lineHeight = 20.sp)
        SubjectToggle(checked = checked, onCheckedChange = onCheckedChange, contentDescription = label)
    }
}

/**
 * iOS `SettingsPrivacyPage.dataRow`: the title and its measured figure, and an inline destructive
 * button. The button is the only control, so a stray tap on the text cannot start a clear. At
 * accessibility text sizes the button goes under the text.
 */
@Composable
private fun SettingsDataRow(
    title: String,
    detail: String,
    button: String,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val text: @Composable (Modifier) -> Unit = { modifier ->
        Column(modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = tokens.primaryInk, fontSize = 14.5.sp, lineHeight = 20.sp)
            Text(detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                fontFeatureSettings = "tnum")
        }
    }
    val action: @Composable () -> Unit = {
        KudosButton(
            onClick = onClick,
            variant = KudosButtonVariant.Secondary,
            dense = true,
            destructive = true,
            enabled = enabled,
            accessibilityLabel = "$button $title"
        ) { Text(button) }
    }
    if (isAccessibilityFontScale()) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            text(Modifier.fillMaxWidth())
            action()
        }
    } else {
        Row(
            Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 52.dp)
                .padding(horizontal = 13.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            text(Modifier.weight(1f))
            action()
        }
    }
}
