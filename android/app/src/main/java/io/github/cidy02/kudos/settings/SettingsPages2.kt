package io.github.cidy02.kudos.settings

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.BugReport
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.automirrored.outlined.LibraryBooks
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.automirrored.outlined.NoteAdd
import androidx.compose.material.icons.outlined.PanTool
import androidx.compose.material.icons.outlined.Storage
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavController
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.KudosApplication
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.backup.PairingCard
import io.github.cidy02.kudos.backup.SyncResult
import io.github.cidy02.kudos.core.model.AppThemeSetting
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.ReaderFontCatalog
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.CustomFontRepository
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.library.LibraryEditShelvesDialog
import io.github.cidy02.kudos.library.LibraryFilterState
import io.github.cidy02.kudos.library.LibraryQuery
import io.github.cidy02.kudos.library.LibraryRepository
import io.github.cidy02.kudos.library.LibrarySort
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.library.libraryAllWorksCount
import io.github.cidy02.kudos.library.libraryShelfCounts
import io.github.cidy02.kudos.reader.settings.ReaderSettingsMapper
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.ui.components.LogOutConfirmation
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.update.AppUpdateRepository
import io.github.cidy02.kudos.update.AppUpdateState
import io.github.cidy02.kudos.works.WorkImportResult
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// iOS's .data catch-all: the importer, rather than the picker, explains unsupported files.
internal val EpubOpenMimeTypes = arrayOf("*/*")

internal fun settingsShelvesShown(arrangement: LibraryPageArrangement): String =
    // A shelf this build draws (A-LIB-1 draws every known shelf; a newer app's unknown id round-trips unseen).
    "${arrangement.sections.count { LibraryShelf.fromId(it.id) != null }} shown"

@Composable
fun SettingsLibraryPage(repository: SettingsRepository, settings: KudosSettings) {
    val container = (LocalContext.current.applicationContext as? KudosApplication)?.container
    SettingsLibraryPage(
        repository, settings, container?.libraryRepository, container?.readingQueueRepository, container?.privacyGate?.state
    )
}

@Composable
internal fun SettingsLibraryPage(
    repository: SettingsRepository,
    settings: KudosSettings,
    library: LibraryRepository?,
    queues: ReadingQueueRepository?,
    reveal: StateFlow<PrivacyRevealState>?
) {
    val scope = rememberCoroutineScope()
    val arrangement = settings.app.libraryPageArrangement ?: LibraryPageArrangement.Default
    var editShelves by rememberSaveable { mutableStateOf(false) }
    SettingsPage(title = "Library") {
        item {
            SettingsSection(label = "Shelves", footnote = null) {
                SettingsValueRow(
                    "Edit Shelves", value = settingsShelvesShown(arrangement), icon = Icons.AutoMirrored.Outlined.LibraryBooks,
                    tile = Color(0xFFC25E00), onClick = { editShelves = true }
                )
            }
        }
        item {
            SettingsSection(
                label = "Work lists",
                footnote = "Row puts the four symbols under the title. Grid keeps them in a square beside it."
            ) {
                val symbols: @Composable () -> Unit = {
                    SubjectSegmentedControl(
                        options = listOf(WorkSymbolPlacement.UnderTitle, WorkSymbolPlacement.Beside),
                        selected = settings.app.workSymbolPlacement,
                        onSelect = { scope.launch { repository.updateWorkSymbolPlacement(it) } },
                        title = { if (it == WorkSymbolPlacement.UnderTitle) "Row" else "Grid" },
                        contentDescription = "Symbols"
                    )
                }
                val tokens = LocalKudosTokens.current
                val label: @Composable () -> Unit = {
                    Text("Symbols", color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp)
                }
                val insets = Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 10.dp)
                if (isAccessibilityFontScale()) {
                    Column(insets, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        label()
                        symbols()
                    }
                } else {
                    Row(insets, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.weight(1f)) { label() }
                        Box(Modifier.weight(1f)) { symbols() }
                    }
                }
            }
        }
        item {
            SettingsSection(label = "Recently Deleted", footnote = null) {
                SettingsValueRow(
                    "Keep deleted works for",
                    value = "${WorkRepository.RECOVERY_WINDOW.toDays()} days",
                    icon = Icons.Outlined.Delete,
                    tile = Color(0xFF8E8E93)
                )
            }
        }
        item {
            SettingsSection(
                footnote = "Confirm before deleting asks before a swipe removes a work from your Library. " +
                    "Show zero counts keeps empty stats on work cards; turn it off to hide them."
            ) {
                SettingsToggleRow("Confirm before deleting", settings.app.confirmBeforeDelete) {
                    scope.launch { repository.updateConfirmBeforeDelete(it) }
                }
                SubjectRowSeparator()
                SettingsToggleRow("Show zero counts", settings.app.showsZeroStats) {
                    scope.launch { repository.updateShowsZeroStats(it) }
                }
            }
        }
    }
    if (editShelves) {
        val snapshot by remember(library) { library?.observeSnapshot() ?: flowOf(null) }
            .collectAsState(initial = library?.latestSnapshot())
        val privacy by remember(reveal) { reveal ?: flowOf(PrivacyRevealState()) }
            .collectAsState(initial = reveal?.value ?: PrivacyRevealState())
        val queueCount: Int? by remember(queues) { queues?.observeUserQueueCount() ?: flowOf(0) }
            .collectAsState(initial = null)
        val state = remember(snapshot, privacy) {
            snapshot?.let { LibraryQuery.buildState(it, "", LibraryFilterState(), LibrarySort.Natural, privacy) }
        }
        val counts = remember(state, queueCount) {
            state?.let { libraryShelfCounts(it, queueCount ?: 0) }
                ?.let { if (queueCount == null) it - LibraryShelf.Queues else it }
        }
        LibraryEditShelvesDialog(
            arrangement = arrangement,
            counts = counts,
            allWorksCount = state?.libraryAllWorksCount,
            onEdit = { transform -> scope.launch { repository.editLibraryPageArrangement(transform) } },
            onDismiss = { editShelves = false }
        )
    }
}

@Composable
fun SettingsImportPage(workImporter: WorkImporter?) {
    // T-353: imports go through the app's one import path (ExternalFileImport ->
    // KudosApp), which confirms each file's detected download date, as iOS's
    // SettingsImportPage does through DownloadDateImportConfirmation.
    val importEpubLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<Uri> ->
        io.github.cidy02.kudos.works.ExternalFileImport.offer(uris)
    }

    SettingsPage(title = "Import") {
        item {
            SettingsSection(
                label = "Import",
                footnote = "Add EPUBs and other books from Files. They join your library like any work."
            ) {
                SettingsActionRow(
                    label = "Import Files…",
                    icon = Icons.AutoMirrored.Outlined.NoteAdd,
                    enabled = workImporter != null,
                    onClick = { importEpubLauncher.launch(EpubOpenMimeTypes) }
                )
            }
        }
    }
}

@Composable
fun SettingsPreservationPage(onOpenAvailabilitySweep: () -> Unit, lastAvailabilityCheck: Instant? = null) {
    SettingsPage(title = "Preservation") {
        item {
            SettingsSection(
                label = "Works that leave AO3",
                footnote = "Kudos never deletes a work because AO3 lost it."
            ) {
                SettingsValueRow(
                    label = "Check what’s still on AO3",
                    value = lastAvailabilityCheck?.let { "Last: ${settingsAvailabilityDate(it)}" },
                    icon = Icons.Outlined.Language,
                    tile = Color(0xFF1E63C8),
                    onClick = onOpenAvailabilitySweep
                )
            }
        }
    }
}

@Composable
internal fun settingsLastAvailabilityCheck(repository: WorkRepository?): Instant? {
    val checks = remember(repository) {
        repository?.let {
            combine(it.observeLibraryWorks(), it.observeRecentlyDeleted()) { active, deleted ->
                listOfNotNull(
                    active.mapNotNull { work -> work.lastAvailabilityCheck }.maxOrNull(),
                    deleted.mapNotNull { work -> work.lastAvailabilityCheck }.maxOrNull()
                ).maxOrNull()
            }.distinctUntilChanged()
        } ?: flowOf(null)
    }
    return checks.collectAsState(initial = null).value
}

internal fun settingsAvailabilityDate(instant: Instant): String {
    val locale = Locale.getDefault()
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMd")
    return DateTimeFormatter.ofPattern(pattern, locale).format(instant.atZone(ZoneId.systemDefault()))
}

@Composable
fun SettingsAccountPage(authRepository: AO3AuthRepository?, onLogin: () -> Unit) {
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
        .collectAsState(initial = AO3AuthState.SignedOut)
    // iOS shows the sign-in notice (a session that ended, say) in place of the footnote (A66 #17).
    val notice by (authRepository?.noticeMessage ?: flowOf(null)).collectAsState(initial = null)
    SettingsPage(title = "AO3 Account") {
        item {
            SettingsSection(
                footnote = notice ?: ("Sign in to use your AO3 bookmarks, history, subscriptions, kudos, " +
                    "comments, and restricted works in Kudos.")
            ) {
                when (authState) {
                    is AO3AuthState.SignedIn -> {
                        // iOS: `Label("Signed In", systemImage: "checkmark.circle.fill")` in green (A70b).
                        SubjectFormRow(
                            "Signed In",
                            value = (authState as AO3AuthState.SignedIn).username,
                            leadingIcon = Icons.Filled.CheckCircle,
                            statusInk = androidx.compose.ui.graphics.Color(0xFF34C759)
                        )
                        SubjectRowSeparator()
                        SettingsActionRow(
                            label = "Log Out",
                            icon = Icons.AutoMirrored.Outlined.Logout,
                            onClick = { confirmingLogOut = true },
                            // iOS `Button(role: .destructive)` (SettingsAccountPages.swift:147).
                            destructive = true
                        )
                    }
                    AO3AuthState.Restoring, AO3AuthState.SigningIn -> {
                        SubjectFormRow("Checking AO3 session…")
                    }
                    else -> {
                        SettingsActionRow(
                            label = "Log In to AO3…",
                            icon = Icons.Outlined.Info,
                            onClick = onLogin
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun SettingsPrivacySettingsPage(
    repository: SettingsRepository,
    settings: KudosSettings,
    navController: NavController
) {
    val scope = rememberCoroutineScope()
    val hide = settings.privacy.hideMatureContent
    val footnote = when {
        !hide -> "You see Mature and Explicit works normally."
        settings.privacy.matureContentMode == MatureContentMode.Hide ->
            "Kudos hides Mature and Explicit works from your Library, History, and " +
                "Favorites until you reveal them."
        else ->
            "Kudos blurs Mature and Explicit works in your Library, History, and " +
                "Favorites until you tap to reveal them."
    }
    SettingsPage(title = "Privacy") {
        item {
            SettingsSection(footnote = footnote) {
                SubjectFormRow(
                    "Hide mature content",
                    trailing = {
                        SubjectToggle(
                            checked = hide,
                            onCheckedChange = { scope.launch { repository.updateHideMatureContent(it) } }
                        )
                    }
                )
                if (hide) {
                    SubjectRowSeparator()
                    SubjectSegmentedControl(
                        options = MatureContentMode.entries,
                        selected = settings.privacy.matureContentMode,
                        onSelect = { mode -> scope.launch { repository.updateMatureContentMode(mode) } },
                        title = { mode -> if (mode == MatureContentMode.Hide) "Hide" else "Blur" },
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp)
                    )
                    SubjectRowSeparator()
                    SubjectFormRow(
                        label = "Require biometric to reveal",
                        trailing = {
                            SubjectToggle(
                                checked = settings.privacy.requireBiometricToReveal,
                                onCheckedChange = { scope.launch { repository.updateRequireBiometricToReveal(it) } },
                                contentDescription = "Require biometric to reveal"
                            )
                        }
                    )
                }
                SubjectRowSeparator()
                SettingsLinkRow(
                    label = "Privacy & Local Data",
                    icon = Icons.Outlined.PanTool,
                    onClick = { navController.navigate("privacy") }
                )
            }
        }
    }
}

@Composable
fun SettingsAboutPage(
    onOpenAbout: () -> Unit,
    onReportBug: () -> Unit,
    navController: NavController,
    appUpdateRepository: AppUpdateRepository?
) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val updateState by (appUpdateRepository?.state ?: flowOf(AppUpdateState.Idle))
        .collectAsState(initial = AppUpdateState.Idle)

    SettingsPage(title = "About") {
        item {
            SettingsSection(
                footnote = "These settings only change Kudos. Change anything AO3 stores about your " +
                    "account in AO3 Preferences."
            ) {
                SubjectFormRow("Version", value = BuildConfig.VERSION_NAME)
                SubjectRowSeparator()
                SettingsLinkRow(
                    label = "Privacy and local data",
                    icon = Icons.Outlined.PanTool,
                    onClick = { navController.navigate("privacy") }
                )
                SubjectRowSeparator()
                SettingsActionRow(
                    label = "About Kudos",
                    icon = Icons.Outlined.Info,
                    onClick = onOpenAbout
                )
                SubjectRowSeparator()
                SettingsActionRow(
                    label = "Report a Bug",
                    icon = Icons.Outlined.BugReport,
                    onClick = onReportBug
                )
                SubjectRowSeparator()
                SettingsActionRow(
                    label = "Source on GitHub",
                    icon = Icons.Outlined.Code,
                    onClick = {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/cidy02/kudos-ao3-reader"))
                        runCatching { context.startActivity(intent) }
                    }
                )
            }
        }
        if (appUpdateRepository != null) {
            item {
                Column(Modifier.padding(top = 22.dp)) {
                    SectionRuleHeader("Software Update")
                    SettingsPanel(Modifier.padding(top = 10.dp)) {
                        when (val state = updateState) {
                            AppUpdateState.Idle, AppUpdateState.UpToDate -> {
                                SubjectFormRow(
                                    "Status",
                                    value = "Up to date",
                                    onClick = { scope.launch { appUpdateRepository.checkNow(autoDownload = true) } }
                                )
                                SubjectRowSeparator()
                                SubjectFormRow(
                                    "Check Now",
                                    onClick = { scope.launch { appUpdateRepository.checkNow(autoDownload = true) } }
                                )
                            }
                            AppUpdateState.Checking -> SubjectFormRow("Checking GitHub for updates…")
                            is AppUpdateState.UpdateAvailable ->
                                SubjectFormRow("Version ${state.match.version} is available")
                            is AppUpdateState.Downloading ->
                                SubjectFormRow("Downloading version ${state.match.version}…")
                            is AppUpdateState.ReadyToInstall -> {
                                SubjectFormRow(
                                    "Install Update",
                                    onClick = {
                                        runCatching {
                                            context.startActivity(appUpdateRepository.installIntentFor(state.apkPath))
                                        }
                                    }
                                )
                            }
                            is AppUpdateState.Failed -> {
                                SubjectFormRow("Status", value = state.message)
                                SubjectRowSeparator()
                                SubjectFormRow(
                                    "Try Again",
                                    onClick = { scope.launch { appUpdateRepository.checkNow(autoDownload = true) } }
                                )
                            }
                        }
                    }
                    Text(
                        text = "Kudos Android is Alpha until it reaches iOS feature parity — expect rougher edges and more frequent updates.",
                        color = tokens.secondaryInk,
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        modifier = Modifier.padding(horizontal = SubjectMetrics.accountGutter).padding(top = 8.dp)
                    )
                }
            }
        }
    }
}

@Composable
fun SettingsReadingQueuesPageWrapper(
    onOpenQueues: () -> Unit,
    repository: SettingsRepository,
    settings: KudosSettings
) {
    val scope = rememberCoroutineScope()
    val enabled = settings.app.autoPreserveSmallSeriesOnSaveForLater
    val limit = settings.app.autoPreserveSeriesWorkThreshold.coerceIn(2, 25)
    SettingsPage(title = "Reading Queues") {
        item {
            SettingsSection(
                footnote = "Want to Read keeps a downloaded copy. When you save a work from a series, " +
                    "Kudos asks before downloading the rest of the series unless this option is on " +
                    "and the series is within your limit."
            ) {
                SettingsValueRow(
                    label = "Queue Storage",
                    icon = Icons.Outlined.Storage,
                    tile = Color(0xFF007AFF),
                    onClick = onOpenQueues
                )
                SubjectRowSeparator()
                SettingsToggleRow("Auto-preserve small series", enabled) {
                    scope.launch { repository.updateAutoPreserveSmallSeries(it) }
                }
                SubjectRowSeparator()
                val stepper: @Composable () -> Unit = {
                    SeriesLimitStepper(
                        value = limit,
                        enabled = enabled,
                        onChange = { scope.launch { repository.updateAutoPreserveSeriesThreshold(it) } }
                    )
                }
                if (isAccessibilityFontScale()) {
                    Column(Modifier.padding(horizontal = 13.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Series limit: $limit", color = LocalKudosTokens.current.primaryInk,
                            fontSize = 16.sp, lineHeight = 22.sp)
                        stepper()
                    }
                } else {
                    SubjectFormRow("Series limit: $limit", trailing = stepper)
                }
            }
        }
    }
}

@Composable
fun SettingsFontPage(
    repository: SettingsRepository,
    settings: KudosSettings,
    customFontRepository: CustomFontRepository
) {
    val scope = rememberCoroutineScope()
    SettingsPage(title = "Font") {
        item {
            ReaderFontSection(settings.reader.readerFontId, customFontRepository) { id ->
                scope.launch { repository.updateReaderFontId(id) }
            }
        }
    }
}

/** Shared by Settings › Font and the reader, as iOS ReaderFontSection is. */
@Composable
internal fun ReaderFontSection(
    fontId: String,
    customFontRepository: CustomFontRepository,
    onSelect: (String) -> Unit
) {
    val scope = rememberCoroutineScope()
    val tokens = LocalKudosTokens.current
    val context = LocalContext.current
    val importedFonts by remember(customFontRepository) { customFontRepository.observeImported() }
        .collectAsState(initial = emptyList())
    val options = remember(importedFonts) {
        ReaderFontCatalog.options(importedFonts)
    }
    var fontBusy by remember { mutableStateOf(false) }
    var fontStatus by remember { mutableStateOf<String?>(null) }
    var fontStatusIsError by remember { mutableStateOf(false) }

    val importFontLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<Uri> ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            fontBusy = true
            fontStatus = null
            try {
                val successes = mutableListOf<String>()
                val failures = mutableListOf<String>()
                for (uri in uris) {
                    val displayName = withContext(Dispatchers.IO) {
                        io.github.cidy02.kudos.works.ExternalFileImport.displayNameFor(context, uri)
                    }
                    val label = displayName?.substringAfterLast('/')?.substringAfterLast('\\')?.ifBlank { null } ?: "file"
                    if (!CustomFontRepository.isSupportedFontFileName(displayName)) {
                        failures += "$label: Only .ttf and .otf font files are supported."
                        continue
                    }
                    try {
                        val bytes = withContext(Dispatchers.IO) {
                            context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                                ?: error("Could not read the selected font file.")
                        }
                        val nameWithoutExt = displayName
                            ?.substringAfterLast('/')
                            ?.substringAfterLast('\\')
                            ?.substringBeforeLast('.')
                            ?.trim()
                            .orEmpty()
                        val result = customFontRepository.importFont(
                            displayName = nameWithoutExt,
                            originalFileName = displayName,
                            bytes = bytes
                        )
                        result.fold(
                            onSuccess = { font -> successes += "“${font.name}”" },
                            onFailure = { error -> failures += "$label: ${error.message ?: "Could not import font."}" }
                        )
                    } catch (error: Exception) {
                        failures += "$label: ${error.message ?: "Could not import font."}"
                    }
                }
                fontStatusIsError = failures.isNotEmpty() && successes.isEmpty()
                fontStatus = buildList {
                    if (successes.isNotEmpty()) add("Imported ${successes.size} fonts")
                    addAll(failures)
                }.joinToString("\n").ifEmpty { "Nothing imported." }
            } catch (error: Exception) {
                fontStatusIsError = true
                fontStatus = error.message ?: "Could not import font."
            } finally {
                fontBusy = false
            }
        }
    }

    Column(Modifier.padding(top = 22.dp)) {
        SettingsGroupLabel("Reading fonts")
        SettingsPanel {
            options.forEachIndexed { index, option ->
                if (index > 0) SubjectRowSeparator()
                val customFont = importedFonts.firstOrNull { it.selectionId == option.id }
                val customFamily = customFont?.let { font ->
                    key(font, customFontRepository) {
                        produceState<FontFamily?>(null) {
                            value = withContext(Dispatchers.IO) {
                                runCatching {
                                    val file = customFontRepository.fontPath(font).toFile()
                                    FontFamily(android.graphics.Typeface.createFromFile(file))
                                }.getOrNull()
                            }
                        }.value
                    }
                }
                val chosen = fontId == option.id
                Row(
                    Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp)
                        .clickable { onSelect(option.id) }
                        .semantics { selected = chosen }
                        .padding(start = 13.dp, end = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        option.name, Modifier.weight(1f).padding(vertical = 8.dp),
                        color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp,
                        fontFamily = customFamily ?: settingsBuiltInFontFamily(option.id)
                    )
                    if (chosen) {
                        Icon(Icons.Filled.Check, contentDescription = null,
                            tint = tokens.accentInk, modifier = Modifier.size(18.dp))
                    }
                    if (customFont != null) {
                        IconButton(
                            onClick = {
                                scope.launch {
                                    fontBusy = true
                                    fontStatus = null
                                    try {
                                        customFontRepository.deleteImported(customFont)
                                        fontStatusIsError = false
                                        fontStatus = "Removed “${customFont.name}”."
                                    } catch (error: Exception) {
                                        fontStatusIsError = true
                                        fontStatus = error.message ?: "Could not delete font."
                                    } finally {
                                        fontBusy = false
                                    }
                                }
                            },
                            enabled = !fontBusy
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Delete,
                                contentDescription = "Delete ${option.name}",
                                tint = tokens.secondaryInk
                            )
                        }
                    }
                }
            }
            SubjectRowSeparator()
            SettingsActionRow(
                label = if (fontBusy) "Working…" else "Add Font…",
                icon = Icons.Outlined.Add,
                enabled = !fontBusy,
                contentDescription = "Import font (.ttf / .otf)",
                onClick = {
                    importFontLauncher.launch(
                        arrayOf(
                            "font/ttf",
                            "font/otf",
                            "application/x-font-ttf",
                            "application/x-font-otf",
                            "application/font-sfnt",
                            "application/octet-stream"
                        )
                    )
                }
            )
        }
        if (fontStatus != null) {
            Text(
                text = fontStatus!!,
                color = if (fontStatusIsError) MaterialTheme.colorScheme.error else tokens.secondaryInk,
                fontSize = 13.sp,
                modifier = Modifier.padding(horizontal = SubjectMetrics.accountGutter).padding(top = 8.dp)
            )
        }
    }
}

/** Same platform family the reader uses for each existing portable font ID. */
internal fun settingsBuiltInFontFamily(id: String): FontFamily = when (ReaderSettingsMapper.BUILT_IN_GENERIC_FAMILY[id]) {
    "serif" -> FontFamily.Serif
    "sans-serif" -> FontFamily.SansSerif
    "monospace" -> FontFamily.Monospace
    else -> FontFamily.Default
}

@Composable
fun SettingsFolderSyncPage(repository: SettingsRepository, settings: KudosSettings) {
    val scope = rememberCoroutineScope()
    val tokens = LocalKudosTokens.current
    val context = LocalContext.current
    val container = (context.applicationContext as? KudosApplication)?.container
    val syncRepository = container?.syncRepository
    val metadataCheck = container?.backupRepository?.metadataCheck
    val metadataFlow = remember(metadataCheck) {
        metadataCheck?.status ?: kotlinx.coroutines.flow.MutableStateFlow(io.github.cidy02.kudos.backup.SyncMetadataCheck.Status())
    }
    val metadata by metadataFlow.collectAsState()
    LaunchedEffect(metadataCheck) {
        if (metadata.lastChecked == null) metadataCheck?.run()
    }
    var lastSyncResult by remember { mutableStateOf<SyncResult.Success?>(null) }
    var syncBusy by remember { mutableStateOf(false) }

    fun syncNow() {
        if (syncBusy) return
        syncBusy = true
        scope.launch {
            val result = syncRepository?.runSync() as? SyncResult.Success
            lastSyncResult = result
            syncBusy = false
        }
    }

    val syncFolderLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { uri: Uri? ->
        if (uri != null) {
            // iOS syncs as soon as a folder is connected.
            scope.launch { syncRepository?.connect(uri); syncNow() }
        }
    }
    // Connected is a chosen folder, as on iOS. `sync.isEnabled` is iOS's Auto Sync: off, the
    // folder stays and only Sync Now runs (Replace's "Pause Library Sync" turns it off too).
    val connected = settings.sync.folderUri != null
    val folderLabel = settings.sync.folderUri?.let(::syncFolderName)

    SettingsPage(title = "Sync Folder") {
        item {
            // The section the Backup page shows too: this device's key, the paired devices
            // with rename, undo and revoke, and the pairing sheet.
            if (container != null) {
                PairingCard(
                    settingsRepository = container.settingsRepository,
                    database = container.database,
                    workRepository = container.workRepository
                )
            }
        }
        item {
            Column(Modifier.padding(top = 22.dp)) {
                SettingsPanel {
                    SubjectFormRow("Metadata", value = metadata.title, leadingIcon = Icons.Outlined.Storage)
                    SubjectRowSeparator()
                    if (folderLabel != null) {
                        SubjectFormRow("Folder", value = folderLabel, leadingIcon = Icons.Outlined.Folder)
                        SubjectRowSeparator()
                        SubjectFormRow(
                            label = "Auto Sync",
                            leadingIcon = Icons.Outlined.Sync,
                            trailing = {
                                SubjectToggle(
                                    checked = settings.sync.isEnabled,
                                    onCheckedChange = { enabled ->
                                        scope.launch { syncRepository?.setAutoSync(enabled) }
                                    }
                                )
                            }
                        )
                        SubjectRowSeparator()
                        SettingsActionRow(
                            label = "Sync Now",
                            icon = Icons.Outlined.Sync,
                            enabled = !syncBusy && !metadata.checking,
                            onClick = ::syncNow
                        )
                        SubjectRowSeparator()
                        SettingsActionRow(
                            label = "Change Folder",
                            icon = Icons.Outlined.FolderOpen,
                            contentDescription = "Change sync folder",
                            enabled = !syncBusy && !metadata.checking,
                            onClick = { syncFolderLauncher.launch(null) }
                        )
                        SubjectRowSeparator()
                        SettingsActionRow(
                            label = "Disconnect",
                            icon = Icons.Outlined.Cancel,
                            destructive = true,
                            enabled = !syncBusy && !metadata.checking,
                            onClick = { scope.launch { syncRepository?.disconnect() } }
                        )
                    } else {
                        SettingsActionRow(
                            label = "Choose Sync Folder",
                            icon = Icons.Outlined.FolderOpen,
                            contentDescription = "Select sync folder",
                            enabled = !syncBusy && !metadata.checking,
                            onClick = { syncFolderLauncher.launch(null) }
                        )
                    }
                    metadata.lastChecked?.let { instant ->
                        SubjectRowSeparator()
                        SubjectFormRow("Last Checked", value = formatSyncInstant(instant))
                    }
                    settings.sync.lastSyncAt?.let { instant ->
                        SubjectRowSeparator()
                        SubjectFormRow("Last Synced", value = formatSyncInstant(instant))
                    }
                    SubjectRowSeparator()
                    SettingsActionRow(
                        label = metadata.action,
                        icon = Icons.Outlined.Refresh,
                        enabled = metadataCheck != null && !metadata.checking && !syncBusy,
                        onClick = { scope.launch { metadataCheck?.run() } }
                    )
                    if (syncBusy || metadata.checking) {
                        SubjectRowSeparator()
                        SubjectFormRow(if (syncBusy) "Syncing library…" else "Preparing your library…")
                    }
                }
                metadata.error?.let { SettingsFootnote(it) }
                // The stored error covers manual, lifecycle and background worker runs.
                settings.sync.lastError?.takeIf { connected && it.isNotBlank() }?.let { SettingsFootnote(it) }
                if (connected) {
                    for (line in lastSyncResult?.footnoteLines().orEmpty()) {
                        SettingsFootnote(line)
                    }
                }
                SettingsFootnote(
                    "Kudos stores your library data, including reading history, in the folder you " +
                        "choose using the same kind of file as a backup. If the folder belongs to a " +
                        "cloud storage app, that app shares changes through your account with it; " +
                        "changes may not appear immediately, and Kudos still works offline. Turning off Auto Sync " +
                        "stops automatic updates, but Sync Now still works."
                )
            }
        }
    }
}

@Composable
internal fun SeriesLimitStepper(value: Int, enabled: Boolean, onChange: (Int) -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(tokens.glassFill(0.16))
    ) {
        StepButton(label = "−", enabled = enabled && value > 2) { onChange(value - 1) }
        Box(
            Modifier
                .padding(vertical = 6.dp)
                .size(width = 0.5.dp, height = 18.dp)
                .background(tokens.glassStroke(0.25))
        )
        StepButton(label = "+", enabled = enabled && value < 25) { onChange(value + 1) }
    }
}

@Composable
private fun StepButton(label: String, enabled: Boolean, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Box(
        Modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(enabled = enabled, role = androidx.compose.ui.semantics.Role.Button, onClick = onClick)
            .semantics { contentDescription = if (label == "+") "Increase series limit" else "Decrease series limit" }
            .padding(horizontal = 14.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            // iOS's disabled stepper keeps its − and + nearly full strength; secondary ink read as
            // grey on grey (A69 #26, A70b).
            color = if (enabled) tokens.primaryInk else tokens.primaryInk.copy(alpha = 0.6f),
            fontSize = 18.sp
        )
    }
}

enum class ThemeChipOption(val label: String, val setting: AppThemeSetting) {
    Light("Light", AppThemeSetting.Light),
    Sepia("Sepia", AppThemeSetting.Sepia),
    Dark("Dark", AppThemeSetting.Dark),
    Oled("OLED", AppThemeSetting.Oled),
    System("System", AppThemeSetting.System)
}

private fun syncFolderName(uri: String): String {
    val last = Uri.parse(uri).lastPathSegment?.substringAfter(':')?.substringAfterLast('/')
    return last?.takeIf { it.isNotBlank() } ?: "Selected folder"
}

private fun formatSyncInstant(instant: java.time.Instant): String {
    val formatter = DateTimeFormatter.ofPattern("MMM d, yyyy 'at' h:mm a")
    return formatter.format(instant.atZone(ZoneId.systemDefault()))
}
