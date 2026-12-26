package io.github.cidy02.kudos.settings

import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.core.model.ReaderThemeSetting
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.ui.subject.HsvColorDialog
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.toStoredHex
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.theme.AppAccents
import io.github.cidy02.kudos.ui.theme.DefaultAccentHex
import io.github.cidy02.kudos.ui.theme.parseAccentColor
import java.time.Instant
import kotlinx.coroutines.launch

@Composable
fun SettingsAppearancePage(
    repository: SettingsRepository, settings: KudosSettings,
    customFontRepository: io.github.cidy02.kudos.files.CustomFontRepository? = null
) {
    val scope = rememberCoroutineScope()
    var showCustomizeTheme by remember { mutableStateOf(false) }
    var showCustomWarning by remember { mutableStateOf(false) }
    var showCustomPicker by remember { mutableStateOf(false) }
    var showSymbolChoices by remember { mutableStateOf(false) }
    DebugShotEffect("appearance") { showCustomizeTheme = true }

    val matched = settings.reader.matchAppReaderTheme
    val themeFootnote = if (matched) {
        "Choose Light, Sepia, Dark, or OLED for Kudos and the reader."
    } else {
        "You can choose different themes for Kudos and the reader."
    }
    val appOption = ThemeChipOption.entries.firstOrNull { it.setting == settings.app.appTheme }
        ?: ThemeChipOption.Light
    val shownHex = AppAccents.pickerHex(settings.app.accentColorHex)
    SettingsPage(title = "Appearance") {
        item {
            SettingsSection(label = "Theme", footnote = themeFootnote) {
                if (!matched) SettingsDetailLabel("App Theme")
                SettingsThemeTiles(
                    options = ThemeChipOption.entries.filter { it != ThemeChipOption.System },
                    selection = appOption,
                    title = { it.label },
                    onSelect = { option -> scope.launch { repository.updateAppTheme(option.setting) } }
                )
                SettingsThemeSystemRow(appOption == ThemeChipOption.System) {
                    scope.launch { repository.updateAppTheme(ThemeChipOption.System.setting) }
                }
                SubjectRowSeparator()
                SettingsToggleRow("Match app and reader theme", matched) {
                    scope.launch { repository.updateMatchAppReaderTheme(it) }
                }
                if (!matched) {
                    SubjectRowSeparator()
                    SettingsDetailLabel("Reader Theme")
                    SettingsThemeTiles(
                        options = ReaderThemeSetting.entries,
                        selection = settings.reader.readerTheme,
                        title = { settingsThemeTitle(it.storageValue) },
                        onSelect = { theme -> scope.launch { repository.updateReaderTheme(theme) } }
                    )
                }
                SubjectRowSeparator()
                SettingsDetailLabel("Reader Text Size")
                TextSizeSlider(
                    value = settings.reader.readerFontPt.toFloat().coerceIn(12f, 28f),
                    onValueChangeFinished = { value ->
                        scope.launch {
                            repository.updateReaderFontPt(kotlin.math.round(value).toDouble())
                        }
                    }
                )
            }
        }
        item {
            SettingsSection(
                label = "Accent colour",
                footnote = "Delete and other destructive actions stay system red with every colour. " +
                    "Sepia keeps its warm tint."
            ) {
                AccentColourPicker(
                    accentHex = settings.app.accentColorHex,
                    onSelectNamed = { hex -> scope.launch { repository.updateAccentColor(hex) } },
                    onCustom = { showCustomWarning = true }
                )
            }
        }
        item {
            SettingsSection(
                label = "Lists",
                footnote = "Where work lists show the rating, category, warnings and status symbols. " +
                    "Under the Title puts them in a row under the title and gives the text the full width."
            ) {
                Box {
                    SubjectFormRow(
                        label = "Work Symbols",
                        value = settings.app.workSymbolPlacement.title,
                        showsChoice = true,
                        valueMaxLines = 3,
                        onClick = { showSymbolChoices = true }
                    )
                    DropdownMenu(expanded = showSymbolChoices, onDismissRequest = { showSymbolChoices = false }) {
                        WorkSymbolPlacement.entries.forEach { placement ->
                            DropdownMenuItem(text = { Text(placement.title) }, onClick = {
                                showSymbolChoices = false
                                scope.launch { repository.updateWorkSymbolPlacement(placement) }
                            })
                        }
                    }
                }
            }
        }
        item {
            SettingsSection(
                label = "Covers",
                footnote = "When this is off, Kudos uses generated covers by default. " +
                    "You can still choose a cover on a work’s page."
            ) {
                SettingsToggleRow("Use art from the work when there is some", settings.app.useEmbeddedCoverArt) {
                    scope.launch { repository.updateUseEmbeddedCoverArt(it) }
                }
            }
        }
        item {
            SettingsSection(footnote = null) {
                SettingsValueRow("Customize Theme", onClick = { showCustomizeTheme = true })
            }
        }
    }
    if (showCustomWarning) {
        AlertDialog(
            onDismissRequest = { showCustomWarning = false },
            title = { Text("Use a Custom Colour?") },
            text = {
                Text(
                    "Kudos is designed around its six accent colours. They keep text readable in Light, " +
                        "Sepia, Dark and OLED, and stay clear of the red used for Delete. A custom colour " +
                        "may make some buttons and links harder to read."
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        showCustomWarning = false
                        showCustomPicker = true
                    }
                ) { Text("Choose a Colour") }
            },
            dismissButton = {
                TextButton(onClick = { showCustomWarning = false }) { Text("Keep AO3 Red") }
            }
        )
    }
    if (showCustomPicker) {
        HsvColorDialog(
            initial = parseAccentColor(shownHex),
            onDismiss = { showCustomPicker = false },
            onConfirm = { color ->
                showCustomPicker = false
                val picked = color.toStoredHex()
                if (!picked.equals(settings.app.accentColorHex, ignoreCase = true)) {
                    scope.launch { repository.updateAccentColor(picked) }
                }
            }
        )
    }
    if (showCustomizeTheme) {
        io.github.cidy02.kudos.reader.CustomizeThemeSheet(repository, customFontRepository,
            onDismiss = { showCustomizeTheme = false })
    }
}

@Composable
private fun SettingsDetailLabel(label: String) {
    Text(label, color = LocalKudosTokens.current.secondaryInk, fontSize = 14.sp, lineHeight = 20.sp,
        modifier = Modifier.padding(start = 13.dp, end = 13.dp, top = 10.dp))
}

@Composable
private fun <T> SettingsThemeTiles(
    options: List<T>,
    selection: T,
    title: (T) -> String,
    onSelect: (T) -> Unit
) {
    val tokens = LocalKudosTokens.current
    val columns = if (isAccessibilityFontScale()) 2 else 4
    Column(Modifier.padding(13.dp).selectableGroup(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        options.chunked(columns).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { option ->
                    val name = title(option)
                    val checked = option == selection
                    // iOS `ReaderThemeTile`: each theme's own page and text colours
                    // (ReaderTheme.backgroundColor / textColor, ReaderStyle.swift).
                    val (paper, ink) = when (name) {
                        "Sepia" -> Color(0xFFFBF0D9) to Color(0xFF5B4636)
                        "Dark" -> Color(0xFF16161B) to Color(0xFFCFCFD4)
                        "OLED" -> Color.Black to Color(0xFFCFCFD4)
                        else -> Color.White to Color(0xFF1E1E1E)
                    }
                    val border = if (checked) tokens.accentInk else tokens.theme.separator
                    Column(
                        Modifier.weight(1f)
                            .selectable(selected = checked, role = Role.RadioButton, onClick = { onSelect(option) })
                            .semantics { contentDescription = "$name theme" },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        val shape = RoundedCornerShape(10.dp)
                        Box(
                            Modifier.fillMaxWidth().height(80.dp)
                                .clip(shape).background(paper).border(if (checked) 2.dp else 1.dp, border, shape)
                                .padding(9.dp).drawBehind {
                                    listOf(0.70f, 0.90f, 0.80f, 0.60f).forEachIndexed { index, fraction ->
                                        drawRoundRect(
                                            ink.copy(alpha = if (index == 0) 0.8f else 0.45f),
                                            Offset(0f, 9.dp.toPx() * index),
                                            Size(size.width * fraction, 4.dp.toPx()),
                                            CornerRadius(2.dp.toPx())
                                        )
                                    }
                                }
                        )
                        Text(name, Modifier.clearAndSetSemantics {}, color = tokens.primaryInk, fontSize = 13.sp,
                            lineHeight = 18.sp, textAlign = TextAlign.Center,
                            fontWeight = if (checked) FontWeight.SemiBold else FontWeight.Normal)
                    }
                }
            }
        }
    }
}

// The existing Android-only setting follows the device theme.
@Composable
private fun SettingsThemeSystemRow(checked: Boolean, onClick: () -> Unit) {
    SubjectFormRow("System", modifier = Modifier.semantics { selected = checked }, onClick = onClick, trailing = {
        if (checked) Icon(Icons.Filled.Check, contentDescription = null,
            tint = LocalKudosTokens.current.accentInk, modifier = Modifier.size(18.dp))
    })
}

@Composable
internal fun SettingsToggleRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    SubjectFormRow(label, trailing = {
        SubjectToggle(checked = checked, onCheckedChange = onCheckedChange, contentDescription = label)
    })
}

@Composable
private fun AccentColourPicker(
    accentHex: String,
    onSelectNamed: (String) -> Unit,
    onCustom: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val shownHex = AppAccents.pickerHex(accentHex)
    val named = AppAccents.named(shownHex)
    val selectedFill = named?.fillHex
    val customHex = if (named == null) shownHex else null
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 13.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clearAndSetSemantics {},
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = named?.name ?: "Custom",
                color = tokens.primaryInk,
                fontSize = 16.sp
            )
            Spacer(Modifier.weight(1f))
            if (shownHex.equals(DefaultAccentHex, ignoreCase = true)) {
                Text(
                    text = "Default",
                    color = Color(0xFF8E8E93),
                    fontSize = 14.sp
                )
            }
        }
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val columns = if (maxWidth >= 44.dp * (AppAccents.all.size + 1)) AppAccents.all.size + 1 else 4
            val options = AppAccents.all + listOf(null)
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                options.chunked(columns).forEach { row ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        row.forEach { accent ->
                            val isSelected = if (accent == null) customHex != null else selectedFill == accent.fillHex
                            val choose = if (accent == null) onCustom else { { onSelectNamed(accent.fillHex) } }
                            Box(
                                Modifier.weight(1f).heightIn(min = 44.dp)
                                    .selectable(selected = isSelected, role = Role.RadioButton, onClick = choose)
                                    .semantics { contentDescription = accent?.name ?: "Custom colour" },
                                contentAlignment = Alignment.Center
                            ) {
                                if (accent == null) AccentCustomWell(selectedHex = customHex)
                                else AccentSwatch(fill = accent.fill, isSelected = isSelected)
                            }
                        }
                        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
    }
}

@Composable
private fun AccentSwatch(fill: Color, isSelected: Boolean) {
    val gap = LocalKudosTokens.current.theme.cardSurface
    Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
        if (isSelected) {
            Box(
                Modifier
                    .size(40.dp)
                    .border(2.dp, fill, CircleShape)
            )
            Box(
                Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(gap)
            )
        }
        Box(
            Modifier
                .size(32.dp)
                .clip(CircleShape)
                .background(fill)
        )
    }
}

private val AccentCustomWheel = listOf(
    Color(0xFFF5C400),
    Color(0xFF5FBF5F),
    Color(0xFF5A9BE0),
    Color(0xFFA57BD8),
    Color(0xFFE86AA0),
    Color(0xFFE5484D),
    Color(0xFFF5C400)
)

@Composable
private fun AccentCustomWell(selectedHex: String?) {
    val theme = LocalKudosTokens.current.theme
    val gap = theme.cardSurface
    Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
        if (selectedHex != null) {
            val ringColor = parseAccentColor(selectedHex)
            Box(
                Modifier
                    .size(40.dp)
                    .border(2.dp, ringColor, CircleShape)
            )
            Box(
                Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(gap)
            )
        }
        Box(
            Modifier
                .size(32.dp)
                .clip(CircleShape)
                .background(Brush.sweepGradient(AccentCustomWheel))
        )
        Box(
            Modifier
                .size(24.dp)
                .clip(CircleShape)
                .background(gap)
        )
        Icon(
            imageVector = Icons.Filled.Add,
            contentDescription = null,
            tint = if (theme.isDarkFamily) Color.White else Color(0xFF1C1C1E),
            modifier = Modifier.size(14.dp)
        )
    }
}

@Composable
fun SettingsReaderPage(repository: SettingsRepository, settings: KudosSettings) {
    val scope = rememberCoroutineScope()
    SettingsPage(title = "Reader") {
        item {
            // iOS `ReaderSettingsSection`: Layout, Page Turn, Two-page spread on a wide screen, Keep
            // screen awake. Bold and Justify are in Customize Theme on both apps (owner Q29, 2026-10-20);
            // here Justify did nothing with Customize off (A66 #14).
            val wide = androidx.compose.ui.platform.LocalConfiguration.current.smallestScreenWidthDp >= 600
            SettingsSection(
                label = "Reading",
                // iOS `readingSectionFooter`: the spread line, then "Page Turn applies in Paged mode."
                footnote = (if (wide) "On a wide screen, Paged mode can show two pages side by side."
                    else "Choose whether you turn pages or scroll while reading.") + " " + PAGE_TURN_FOOTNOTE
            ) {
                SubjectSegmentedControl(
                    options = ReaderMode.entries,
                    selected = settings.reader.readerMode,
                    onSelect = { mode -> scope.launch { repository.updateReaderMode(mode) } },
                    title = { mode -> if (mode == ReaderMode.Scroll) "Scrolled" else "Paged" },
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp)
                )
                SubjectRowSeparator()
                // READ-10: iOS `ReaderLayoutSection` puts Page Turn under Layout.
                ReaderPageTurnRow(
                    selected = settings.reader.pageTurnStyle,
                    paged = settings.reader.readerMode == ReaderMode.Paged,
                    onSelect = { style -> scope.launch { repository.updateReaderPageTurn(style) } }
                )
                SubjectRowSeparator()
                // READ-18: iOS `ReaderLayoutSection`'s "Card at chapter ends", under Page Turn.
                ReaderChapterCardsRow(
                    checked = settings.reader.cardAtChapterEnds,
                    onCheckedChange = { scope.launch { repository.updateCardAtChapterEnds(it) } }
                )
                SubjectRowSeparator()
                if (wide) {
                    SubjectFormRow(
                        "Two-page spread",
                        trailing = {
                            SubjectToggle(
                                checked = settings.reader.readerTwoPage,
                                enabled = settings.reader.readerMode == ReaderMode.Paged,
                                onCheckedChange = { scope.launch { repository.updateReaderTwoPage(it) } }
                            )
                        }
                    )
                    SubjectRowSeparator()
                }
                SubjectFormRow(
                    "Keep screen awake",
                    trailing = {
                        SubjectToggle(
                            checked = settings.reader.keepScreenAwake,
                            onCheckedChange = { scope.launch { repository.updateKeepScreenAwake(it) } }
                        )
                    }
                )
            }
        }
    }
}

@Composable
fun SettingsDownloadsPage(
    repository: SettingsRepository,
    settings: KudosSettings,
    footprintScanner: LocalDataFootprintScanner? = null,
    lastAvailabilityCheck: Instant? = null,
    onOpenReadingQueues: (() -> Unit)? = null,
    onOpenAvailabilitySweep: (() -> Unit)? = null
) {
    val scope = rememberCoroutineScope()
    var footprint by remember(footprintScanner) { mutableStateOf<LocalStorageFootprint?>(null) }
    LaunchedEffect(footprintScanner) { footprint = footprintScanner?.measure() }
    SettingsPage(title = "Storage") {
        item {
            SettingsSection(footnote = null) {
                SettingsStorageSummary(footprint, measuring = footprintScanner != null && footprint == null)
            }
        }
        item {
            SettingsSection(
                label = "Downloads",
                footnote = "When you subscribe to a work already in your Library, Kudos downloads it " +
                    "if no copy is stored. Keep works you read keeps every work you open downloaded. " +
                    "When it’s off, finished reading copies can be freed unless they’re kept offline."
            ) {
                SettingsToggleRow("Download on subscribe", settings.app.downloadOnSubscribe) {
                    scope.launch { repository.updateDownloadOnSubscribe(it) }
                }
                SubjectRowSeparator()
                SettingsToggleRow("Keep works you read", settings.app.keepsWorksYouRead) {
                    scope.launch { repository.updateKeepsWorksYouRead(it) }
                }
                if (onOpenReadingQueues != null) {
                    SubjectRowSeparator()
                    val seriesValue = if (settings.app.autoPreserveSmallSeriesOnSaveForLater) {
                        "Up to ${settings.app.autoPreserveSeriesWorkThreshold} works"
                    } else "Ask first"
                    SettingsValueRow("Preserve series", value = seriesValue, onClick = onOpenReadingQueues)
                }
            }
        }
        item {
            SettingsSection(label = "Library", footnote = null) {
                SettingsToggleRow("Show zero counts", settings.app.showsZeroStats) {
                    scope.launch { repository.updateShowsZeroStats(it) }
                }
                SubjectRowSeparator()
                SettingsToggleRow("Confirm before deleting", settings.app.confirmBeforeDelete) {
                    scope.launch { repository.updateConfirmBeforeDelete(it) }
                }
            }
        }
        if (onOpenAvailabilitySweep != null) {
            item {
                SettingsSection(label = "AO3", footnote = null) {
                    SettingsValueRow(
                        "Check Availability",
                        value = lastAvailabilityCheck?.let { "Last run ${settingsAvailabilityDate(it)}" },
                        actionInk = true,
                        onClick = onOpenAvailabilitySweep
                    )
                }
            }
        }
    }
}

internal fun settingsStorageSegments(footprint: LocalStorageFootprint): List<Triple<String, Long, Int>> =
    listOf(
        Triple("EPUBs", footprint.downloadedWorkBytes + footprint.readingCopyBytes, 0),
        Triple("Original files", footprint.preservedOriginalBytes, 1),
        Triple("Fonts, cache", footprint.importedFontBytes + footprint.cacheBytes + footprint.draftRecoveryBytes, 2)
    ).filter { (_, bytes) -> bytes > 0 }

@Composable
private fun SettingsStorageSummary(footprint: LocalStorageFootprint?, measuring: Boolean) {
    val tokens = LocalKudosTokens.current
    SubjectFormRow(
        label = "Kudos on this device",
        value = if (measuring) null else footprint?.let { LocalStorageFootprint.formatted(it.totalBytes) } ?: "—",
        valueMaxLines = 2,
        trailing = if (measuring) {
            { CircularProgressIndicator(Modifier.size(18.dp), color = tokens.accentInk, strokeWidth = 2.dp) }
        } else null
    )
    val segments = footprint?.let(::settingsStorageSegments).orEmpty()
    if (segments.isEmpty()) return
    val colors = listOf(tokens.accentInk, Color(0xFFD88322), Color(0xFF8E8E93))
    Column(Modifier.padding(start = 13.dp, end = 13.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.fillMaxWidth().height(10.dp).clip(CircleShape),
            horizontalArrangement = Arrangement.spacedBy(1.dp)
        ) {
            segments.forEach { (_, bytes, color) ->
                Box(Modifier.weight(bytes.toFloat()).height(10.dp).background(colors[color]))
            }
        }
        val stackLegend = isAccessibilityFontScale()
        val legend: @Composable () -> Unit = {
            segments.forEach { (label, bytes, color) ->
                Row(
                    modifier = if (stackLegend) Modifier.fillMaxWidth() else Modifier,
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Box(Modifier.size(8.dp).background(colors[color], CircleShape))
                    Text(
                        "$label ${LocalStorageFootprint.formatted(bytes)}",
                        modifier = if (stackLegend) Modifier.weight(1f) else Modifier,
                        color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp
                    )
                }
            }
        }
        if (stackLegend) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) { legend() }
        } else {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)) { legend() }
        }
    }
}

/** iOS `TextSizeSlider`: a small A, the slider, a large A. Settings sets points; the reader's sheet, percent. */
@Composable
internal fun TextSizeSlider(
    value: Float,
    valueRange: ClosedFloatingPointRange<Float> = 12f..28f,
    steps: Int = 15,
    unit: String = " pt",
    onValueChange: (Float) -> Unit = {},
    onValueChangeFinished: (Float) -> Unit
) {
    val tokens = LocalKudosTokens.current
    var sliderValue by remember(value) { mutableStateOf(value) }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 13.dp, vertical = 4.dp)
            .semantics { contentDescription = "Text size, ${kotlin.math.round(sliderValue).toInt()}$unit" },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(text = "A", color = tokens.secondaryInk, fontSize = 13.sp)
        Slider(
            value = sliderValue,
            onValueChange = {
                sliderValue = it
                onValueChange(it)
            },
            onValueChangeFinished = { onValueChangeFinished(sliderValue) },
            valueRange = valueRange,
            steps = steps,
            modifier = Modifier.weight(1f),
            colors = accentSliderColors()
        )
        Text(text = "A", color = tokens.primaryInk, fontSize = 22.sp)
    }
}

@Composable
private fun accentSliderColors() = SliderDefaults.colors(
    thumbColor = LocalKudosTokens.current.accentInk,
    activeTrackColor = LocalKudosTokens.current.accent,
    inactiveTrackColor = LocalKudosTokens.current.glassFill(0.28)
)
