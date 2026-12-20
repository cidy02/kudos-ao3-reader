package io.github.cidy02.kudos.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.ListAlt
import androidx.compose.material.icons.outlined.BugReport
import androidx.compose.material.icons.outlined.Cloud
import androidx.compose.material.icons.outlined.Contrast
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FontDownload
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.automirrored.outlined.LibraryBooks
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.automirrored.outlined.NoteAdd
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.Upload
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.automirrored.outlined.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavController
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import androidx.compose.material.icons.outlined.TrackChanges

private enum class SettingsHubEntry(
    val route: String,
    val title: String,
    val icon: ImageVector,
    val tile: Color?,
    val searchTerms: String
) {
    Appearance("appearance", "Appearance", Icons.Outlined.Contrast, Color(0xFF5856D6), "theme light dark oled sepia accent colour color symbols lists covers art"),
    Font("font", "Font", Icons.Outlined.FontDownload, Color(0xFF8E8E93), "typeface serif sans text size reading fonts"),
    Reader("reader", "Reader", Icons.AutoMirrored.Outlined.MenuBook, Color(0xFFFF9500), "layout paged scrolled spread awake"),
    Listening("listening", "Listening", Icons.AutoMirrored.Outlined.VolumeUp, Color(0xFFFF2D55), "tts voice speech read aloud speed pitch pronunciation"),
    Downloads("downloads", "Downloads", Icons.Outlined.Download, null, "storage offline space disk EPUB keep subscribe"),
    Preservation("preservation", "Preservation", Icons.Outlined.Shield, Color(0xFF30B0C7), "availability check archive works still on AO3"),
    Queues("reading_queues", "Reading Queues", Icons.AutoMirrored.Outlined.ListAlt, Color(0xFF007AFF), "auto-preserve series queue storage"),
    Library("library", "Library", Icons.AutoMirrored.Outlined.LibraryBooks, Color(0xFFA2845E), "shelves edit shelves symbols delete zero counts"),
    Backup("backup", "Backup", Icons.Outlined.Upload, Color(0xFF64D2FF), "export archive kudosbackup import restore"),
    Sync("folder_sync", "Sync Folder", Icons.Outlined.Cloud, Color(0xFF007AFF), "cloud devices pair"),
    Import("import_files", "Import", Icons.AutoMirrored.Outlined.NoteAdd, Color(0xFFAF52DE), "files EPUB PDF HTML TXT documents"),
    Account("account", "AO3 Account", Icons.Outlined.Person, null, "login sign in username session"),
    Privacy("privacy_settings", "Privacy", Icons.Outlined.Visibility, Color(0xFF3A3A3C), "mature explicit blur hide biometric lock"),
    About("about", "About Kudos", Icons.Outlined.Info, Color(0xFF8E8E93), "version license legal source github"),
    ReportBug("report_bug", "Report a Bug", Icons.Outlined.BugReport, Color(0xFFFF383C), "feedback about")
}

private val settingsHubGroups = listOf(
    "Reading" to listOf(SettingsHubEntry.Appearance, SettingsHubEntry.Font, SettingsHubEntry.Reader, SettingsHubEntry.Listening),
    "Downloads & storage" to listOf(SettingsHubEntry.Downloads, SettingsHubEntry.Preservation, SettingsHubEntry.Queues),
    "Library & sync" to listOf(SettingsHubEntry.Library, SettingsHubEntry.Backup, SettingsHubEntry.Sync, SettingsHubEntry.Import),
    "Account & privacy" to listOf(SettingsHubEntry.Account, SettingsHubEntry.Privacy),
    "About" to listOf(SettingsHubEntry.About, SettingsHubEntry.ReportBug)
)

@Composable
fun SettingsHubScreen(
    navController: NavController,
    settings: KudosSettings,
    authRepository: AO3AuthRepository?,
    fontName: String = "System",
    onReportBug: (() -> Unit)? = null,
    listeningSummary: String = "Automatic",
    /** iOS hub's Writing section toggle; null leaves the section out. */
    richTextEditorEnabled: Boolean = false,
    onRichTextEditorChange: ((Boolean) -> Unit)? = null,
    /** iOS hub's Start Writing and Daily Writing Goal rows (WRITE-7); null leaves them out. */
    writing: SettingsHubWriting? = null,
    onOpenBackup: () -> Unit
) {
    val authState by (authRepository?.state ?: flowOf(AO3AuthState.SignedOut))
        .collectAsState(initial = AO3AuthState.SignedOut)
    var search by rememberSaveable { mutableStateOf("") }
    val appTheme = settings.app.appTheme.storageValue
    val readerTheme = settings.reader.readerTheme.storageValue
    val themeSummary = if (settings.reader.matchAppReaderTheme || appTheme == readerTheme) {
        settingsThemeTitle(appTheme)
    } else {
        "${settingsThemeTitle(appTheme)}, ${settingsThemeTitle(readerTheme)} reader"
    }
    val values = mapOf(
        SettingsHubEntry.Appearance to themeSummary,
        SettingsHubEntry.Font to fontName,
        SettingsHubEntry.Reader to if (settings.reader.readerMode == ReaderMode.Scroll) "Scrolled" else "Paged",
        SettingsHubEntry.Listening to listeningSummary,
        SettingsHubEntry.Downloads to when {
            settings.app.keepsWorksYouRead -> "Keep what you read"
            settings.app.downloadOnSubscribe -> "On subscribe"
            else -> "Manual"
        },
        SettingsHubEntry.Queues to if (settings.app.autoPreserveSmallSeriesOnSaveForLater) {
            "Auto up to ${settings.app.autoPreserveSeriesWorkThreshold} works"
        } else "Ask first",
        SettingsHubEntry.Library to settingsShelvesShown(settings.app.libraryPageArrangement ?: LibraryPageArrangement.Default),
        SettingsHubEntry.Sync to when {
            settings.sync.folderUri == null -> "Off"
            !settings.sync.lastError.isNullOrBlank() -> "Error"
            settings.sync.isEnabled -> "On"
            else -> "Paused"
        },
        SettingsHubEntry.Account to when (val auth = authState) {
            is AO3AuthState.SignedIn -> auth.username
            AO3AuthState.Restoring -> "Checking…"
            else -> "Not signed in"
        },
        SettingsHubEntry.Privacy to when {
            !settings.privacy.hideMatureContent -> "Off"
            settings.privacy.matureContentMode == MatureContentMode.Hide -> "Hide mature works"
            else -> "Blur mature works"
        },
        SettingsHubEntry.About to "Version ${BuildConfig.VERSION_NAME}"
    )
    val query = search.trim()
    val sections = settingsHubGroups.mapNotNull { (group, entries) ->
        val matches = entries.filter { entry ->
            (entry != SettingsHubEntry.ReportBug || onReportBug != null) &&
                (entry.title.contains(query, ignoreCase = true) ||
                    entry.searchTerms.contains(query, ignoreCase = true) ||
                    values[entry]?.contains(query, ignoreCase = true) == true)
        }
        if (matches.isEmpty()) null else group to matches
    }
    SettingsPage(title = "Settings", kicker = "") {
        item {
            OutlinedTextField(
                value = search,
                onValueChange = { search = it },
                label = { Text("Search") },
                leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.accountGutter)
            )
        }
        sections.forEach { (group, entries) ->
            item(key = group) {
                SettingsSection(
                    label = group,
                    footnote = if (group == "Reading") "Changes here affect Kudos, not your AO3 account" else null
                ) {
                    entries.forEachIndexed { index, entry ->
                        if (index > 0) SubjectRowSeparator(inset = 54.dp)
                        SettingsValueRow(entry.title, values[entry], entry.icon, entry.tile ?: LocalKudosTokens.current.accent) {
                            when (entry) {
                                SettingsHubEntry.Backup -> onOpenBackup()
                                SettingsHubEntry.ReportBug -> onReportBug?.invoke()
                                else -> navController.navigate(entry.route)
                            }
                        }
                    }
                }
            }
        }
        val showsWriting = (onRichTextEditorChange != null || writing != null) &&
            (query.isEmpty() || settingsHubWritingSearchTerms.any { it.contains(query, ignoreCase = true) })
        if (showsWriting) item(key = "Writing") {
            SettingsSection(
                label = "Writing",
                footnote = if (writing != null) io.github.cidy02.kudos.writing.studio.StudioStartWritingCopy.settingsFooter else null
            ) {
                if (writing != null) {
                    SettingsWritingRows(writing)
                    if (onRichTextEditorChange != null) SubjectRowSeparator(inset = 54.dp)
                }
                if (onRichTextEditorChange != null) SubjectFormRow(
                    "Rich Text editor (beta)",
                    leadingIcon = Icons.Outlined.Edit,
                    labelSpokenByControl = true,
                    trailing = {
                        SubjectToggle(
                            checked = richTextEditorEnabled,
                            onCheckedChange = onRichTextEditorChange,
                            contentDescription = "Rich Text editor (beta)"
                        )
                    }
                )
            }
        }
        if (sections.isEmpty() && !showsWriting) item { SettingsFootnote("No results") }
    }
}

/** What the hub's Writing section needs for Start Writing and the daily goal (iOS `SettingsHubView`). */
class SettingsHubWriting(
    val storedDailyGoal: Int,
    val onSaveDailyGoal: (Int) -> Unit,
    /** Makes a manuscript and opens it; returns the alert's message when the store refuses. Null hides the row. */
    val onStartWriting: (suspend () -> String?)?,
)

/** iOS Settings › Writing: Start Writing (with "Starting…"), then Daily Writing Goal and its sheet. */
@Composable
private fun SettingsWritingRows(writing: SettingsHubWriting) {
    val tokens = LocalKudosTokens.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var isStarting by androidx.compose.runtime.remember { mutableStateOf(false) }
    var error by androidx.compose.runtime.remember { mutableStateOf<String?>(null) }
    var showingGoalSheet by androidx.compose.runtime.remember { mutableStateOf(false) }
    val start = writing.onStartWriting
    if (start != null) {
        SettingsValueRow(
            label = if (isStarting) "Starting…" else "Start Writing",
            icon = Icons.Outlined.Edit,
            tile = tokens.accent,
            showsDisclosure = !isStarting,
            onClick = {
                if (!isStarting) {
                    isStarting = true
                    scope.launch {
                        try { error = start() } finally { isStarting = false }
                    }
                }
            }
        )
        SubjectRowSeparator(inset = 54.dp)
    }
    val goalValue = io.github.cidy02.kudos.writing.studio.StudioWritingGoal.summaryText(
        io.github.cidy02.kudos.writing.studio.StudioWritingGoal.resolvedGoal(writing.storedDailyGoal)
    )
    SettingsValueRow(
        label = "Daily Writing Goal",
        value = goalValue,
        icon = Icons.Outlined.TrackChanges,
        tile = tokens.accent,
        onClick = { showingGoalSheet = true }
    )
    if (showingGoalSheet) {
        io.github.cidy02.kudos.writing.studio.StudioWritingGoalSheet(
            storedGoal = writing.storedDailyGoal,
            onSave = writing.onSaveDailyGoal,
            onDismiss = { showingGoalSheet = false }
        )
    }
    error?.let { message ->
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { error = null },
            title = { Text(io.github.cidy02.kudos.writing.studio.StudioStartWritingCopy.ERROR_TITLE) },
            text = { Text(message) },
            confirmButton = { androidx.compose.material3.TextButton(onClick = { error = null }) { Text("OK") } }
        )
    }
}

/** iOS `SettingsHubView.showsWritingSection`'s search terms. */
internal val settingsHubWritingSearchTerms = listOf(
    "Writing", "Start Writing", "Daily Writing Goal", "goal", "daily", "words", "draft", "document",
    "Rich Text editor (beta)", "rich text", "editor", "beta", "experimental",
)

internal fun settingsThemeTitle(storageValue: String): String =
    if (storageValue == "oled") "OLED" else storageValue.replaceFirstChar { it.uppercase() }

/** A grouped form row with an optional icon tile, value and disclosure. */
@Composable
internal fun SettingsValueRow(
    label: String,
    value: String? = null,
    icon: ImageVector? = null,
    tile: Color? = null,
    actionInk: Boolean = false,
    /** False for a row that acts rather than opens a page (iOS's form `Button`): no chevron. */
    showsDisclosure: Boolean = true,
    onClick: (() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val stack = isAccessibilityFontScale()
    val labelInk = if (actionInk) tokens.accentInk else tokens.primaryInk
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val valueLimit = maxWidth * 0.42f
        Row(
            Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp)
                .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick)
                    else Modifier.semantics(mergeDescendants = true) {})
                .padding(horizontal = 13.dp, vertical = 9.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (icon != null && tile != null) {
                Box(Modifier.size(29.dp).background(tile, RoundedCornerShape(7.dp)), contentAlignment = Alignment.Center) {
                    Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(17.dp))
                }
            }
            if (stack && value != null) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(label, color = labelInk, fontSize = 16.sp, lineHeight = 22.sp)
                    Text(value, color = tokens.secondaryInk, fontSize = 14.sp, lineHeight = 20.sp)
                }
            } else {
                Text(label, Modifier.weight(1f), color = labelInk, fontSize = 16.sp, lineHeight = 22.sp)
                if (value != null) {
                    Text(value, Modifier.widthIn(max = valueLimit), color = tokens.secondaryInk,
                        fontSize = 15.sp, lineHeight = 21.sp, textAlign = TextAlign.End)
                }
            }
            if (onClick != null && showsDisclosure) {
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                    tint = tokens.tertiaryInk, modifier = Modifier.size(16.dp)
                )
            }
        }
    }
}
