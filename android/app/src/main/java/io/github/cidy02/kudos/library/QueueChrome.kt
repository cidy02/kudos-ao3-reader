package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.ui.components.hiddenMatureWorkSemantics
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.DragHandle
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.ui.components.LocalWorkSymbolPlacement
import io.github.cidy02.kudos.ui.components.WORK_STATUS_TRAY_TAG
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.RevealCapsule
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectChip
import io.github.cidy02.kudos.ui.subject.SubjectChipStyle
import io.github.cidy02.kudos.ui.subject.LedgerAuthorLine
import io.github.cidy02.kudos.ui.subject.SubjectKicker
import io.github.cidy02.kudos.ui.subject.WorkFandomKicker
import io.github.cidy02.kudos.ui.subject.fandomOpener
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.search.LocalTagSearch
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.downloadDimmed
import io.github.cidy02.kudos.ui.subject.WorkReadingOrDownloadRing
import io.github.cidy02.kudos.ui.subject.parseStoredColor
import io.github.cidy02.kudos.ui.subject.withOpacity
import kotlin.math.roundToInt

fun queuePalette(theme: ReaderTheme, queue: ReadingQueue): SubjectPalette {
    val picked = queue.colorHex?.let(::parseStoredColor)
    if (picked != null) return SubjectPalette.fromColor(picked, theme)
    return SubjectPalette.fromHue(ReadingQueueFacts.displayHue(queue), theme)
}

@Composable
fun QueueProgressStrip(
    progress: QueueProgress,
    palette: SubjectPalette,
    modifier: Modifier = Modifier,
    height: androidx.compose.ui.unit.Dp = 5.dp,
    gap: androidx.compose.ui.unit.Dp = 3.dp,
    fills: List<Float>? = null
) {
    Canvas(
        modifier
            .fillMaxWidth()
            .height(height)
            .clip(CircleShape)
    ) {
        val count = fills?.size ?: progress.total
        if (count <= 0) return@Canvas
        val spacing = if (count > 40 || gap.toPx() * (count - 1) >= size.width) 0f else gap.toPx()
        val width = (size.width - spacing * (count - 1)) / count
        val radius = if (spacing == 0f) 0f else size.height / 2f
        for (index in 0 until count) {
            val rect = androidx.compose.ui.geometry.Rect(
                Offset(index * (width + spacing), 0f),
                Size(width, size.height)
            )
            drawRoundRect(palette.accent.withOpacity(0.22), rect.topLeft, rect.size, CornerRadius(radius, radius))
            val fill = fills?.get(index) ?: when {
                index < progress.finished -> 1f
                index < progress.finished + progress.inProgress -> 0.45f
                else -> 0f
            }
            if (fill > 0f) {
                drawRoundRect(
                    palette.accent,
                    rect.topLeft,
                    Size(rect.width * fill, rect.height),
                    CornerRadius(radius, radius)
                )
            }
        }
    }
}

@Composable
fun QueueRowTagLabel(text: String, dashed: Boolean = false, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val shape = RoundedCornerShape(6.dp)
    Text(
        text = text.uppercase(),
        modifier = modifier
            .then(
                if (dashed) {
                    Modifier.border(0.75.dp, tokens.tertiaryInk, shape)
                } else {
                    Modifier.background(tokens.primaryInk.withOpacity(0.08), shape)
                }
            )
            .padding(horizontal = 7.dp, vertical = 3.dp),
        color = tokens.secondaryInk,
        fontSize = 9.5.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.4.sp,
        maxLines = 1
    )
}

@Composable
fun QueueSelectionStatusRow(queueName: String, selectedCount: Int, total: Int, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = queueName.uppercase(),
            color = tokens.secondaryInk,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.4.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Box(Modifier.weight(1f).size(height = 0.5.dp, width = 0.dp).background(tokens.primaryInk.withOpacity(0.14)))
        Text(
            text = "$selectedCount / $total",
            color = tokens.secondaryInk,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold
        )
    }
}

@Composable
fun WorkLedgerCard(work: SavedWork, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val tokens = LocalKudosTokens.current
    val palette = SubjectPalette.fromHue(
        ReadingQueueFacts.coverHue(work.workFandoms.firstOrNull { it.isNotBlank() } ?: work.title),
        tokens.theme
    )
    val shape = RoundedCornerShape(SubjectMetrics.rowRadius)
    Box(
        modifier
            .clip(shape)
            .background(tokens.theme.cardSurface)
            .background(palette.rowWash)
            .border(0.5.dp, palette.rowBorder, shape)
    ) { content() }
}

/**
 * Up Next, and In Line while the page is a list. Port of `WorkRow(.ledger)` on
 * `WorkLedgerCardBackground`: ring, fandom kicker (a link; none when the work has no fandom),
 * title, the author under it, words · chapters on a line of their own, and Home's status tray.
 */
@Composable
fun QueueLedgerCard(
    work: SavedWork,
    downloadFraction: Double?,
    obscured: Boolean,
    modifier: Modifier = Modifier,
    selecting: Boolean = false,
    selected: Boolean = false,
    drag: Boolean = false,
    onStep: (Int) -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val fontScale = LocalDensity.current.fontScale
    val symbolPlacement = LocalWorkSymbolPlacement.current
    val fandoms = work.workFandoms.filter { it.isNotBlank() }
    val openFandom = fandomOpener(interactive = !obscured && !selecting && !drag, search = LocalTagSearch.current)
    val kickerPalette = remember(fandoms, work.title, tokens.theme) {
        SubjectPalette.fromHue(
            ReadingQueueFacts.coverHue(fandoms.firstOrNull() ?: work.title),
            tokens.theme
        )
    }
    val fraction = work.readingProgressFraction() ?: if (work.isFinished) 1.0 else 0.0
    val state = when {
        fraction >= 1.0 -> "Finished"
        fraction > 0.0 -> "Reading"
        else -> null
    }
    val figures = HomeFacts.localWorkFigures(work.wordCount, work.chapters)
    val tile = 24.dp
    WorkLedgerCard(work, modifier.downloadDimmed(if (downloadFraction != null) 1f else 0f)) {
        Box {
            if (accessibility) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .then(if (obscured) Modifier.blur(8.dp) else Modifier)
                        .padding(horizontal = 16.dp, vertical = 15.dp)
                        .hiddenMatureWorkSemantics(obscured, selecting, selected),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    // No fandom, no label: nothing is drawn, and no line is held open for it.
                    WorkFandomKicker(
                        fandoms = fandoms,
                        palette = kickerPalette,
                        onOpenFandom = openFandom
                    )
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WorkReadingOrDownloadRing(
                            downloadFraction = downloadFraction,
                            progress = fraction,
                            state = state,
                            diameter = tile * 2.12f * fontScale.coerceAtMost(1.8f)
                        )
                        if (selecting || drag) {
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                if (selecting) SelectionBubble(selected)
                                if (drag) DragGrip(Modifier.queueDragHandle(true, onStep))
                            }
                        }
                    }
                    if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = work.title,
                                color = tokens.primaryInk,
                                fontSize = 16.5.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                            HomeStatusTray(
                                rating = work.rating,
                                categories = work.workCategories,
                                warnings = work.workWarnings,
                                isComplete = work.knownCompletion,
                                arrangement = HomeStatusArrangement.Row,
                                tileSize = tile,
                                announces = true,
                                modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                            )
                            LedgerAuthorLine(work.author, wraps = true)
                        }
                    } else {
                        Text(
                            text = work.title,
                            color = tokens.primaryInk,
                            fontSize = 16.5.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                        LedgerAuthorLine(work.author, wraps = true)
                    }
                    if (figures.isNotEmpty()) {
                        Text(
                            text = figures.joinToString("  ·  "),
                            color = tokens.secondaryInk,
                            fontSize = 11.5.sp
                        )
                    }
                    if (symbolPlacement == WorkSymbolPlacement.Beside) {
                        HomeStatusTray(
                            rating = work.rating,
                            categories = work.workCategories,
                            warnings = work.workWarnings,
                            isComplete = work.knownCompletion,
                            arrangement = HomeStatusArrangement.Grid,
                            tileSize = tile,
                            announces = true
                        )
                    }
                }
            } else Row(
                Modifier
                    .fillMaxWidth()
                    .then(if (obscured) Modifier.blur(8.dp) else Modifier)
                    .padding(horizontal = 16.dp, vertical = 15.dp)
                    .hiddenMatureWorkSemantics(obscured, selecting, selected),
                horizontalArrangement = Arrangement.spacedBy(13.dp),
                verticalAlignment = Alignment.Top
            ) {
                WorkReadingOrDownloadRing(
                    downloadFraction = downloadFraction,
                    progress = fraction,
                    state = state,
                    diameter = tile * 2.12f
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    // No fandom, no label: nothing is drawn, and no line is held open for it.
                    WorkFandomKicker(
                        fandoms = fandoms,
                        palette = kickerPalette,
                        onOpenFandom = openFandom
                    )
                    if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = work.title,
                                color = tokens.primaryInk,
                                fontSize = 16.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                            HomeStatusTray(
                                rating = work.rating,
                                categories = work.workCategories,
                                warnings = work.workWarnings,
                                isComplete = work.knownCompletion,
                                arrangement = HomeStatusArrangement.Row,
                                tileSize = tile,
                                announces = true,
                                modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                            )
                            LedgerAuthorLine(work.author, wraps = false)
                        }
                    } else {
                        Text(
                            text = work.title,
                            color = tokens.primaryInk,
                            fontSize = 16.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        LedgerAuthorLine(work.author, wraps = false)
                    }
                    if (figures.isNotEmpty()) {
                        Text(
                            text = figures.joinToString("  ·  "),
                            color = tokens.secondaryInk,
                            fontSize = 11.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                if (symbolPlacement == WorkSymbolPlacement.Beside || selecting) {
                    Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (symbolPlacement == WorkSymbolPlacement.Beside) HomeStatusTray(
                            rating = work.rating,
                            categories = work.workCategories,
                            warnings = work.workWarnings,
                            isComplete = work.knownCompletion,
                            arrangement = HomeStatusArrangement.Grid,
                            tileSize = tile,
                            announces = true
                        )
                        if (selecting) SelectionBubble(selected)
                    }
                }
                if (drag) DragGrip(Modifier.queueDragHandle(true, onStep))
            }
            if (obscured && !selecting) {
                RevealCapsule(Modifier.align(Alignment.Center))
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun QueueHeaderDetails(
    works: List<SavedWork>,
    preservedIds: Set<String>,
    tags: List<String>,
    palette: SubjectPalette,
    quickFilter: QueueQuickFilter,
    onQuickFilter: (QueueQuickFilter) -> Unit,
    onAddTag: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    val progress = ReadingQueueFacts.progress(works)
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (works.isNotEmpty()) {
            Column(Modifier.padding(horizontal = SubjectMetrics.headerGutter), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                QueueProgressStrip(progress, palette)
                Text(
                    text = ReadingQueueFacts.legend(progress, preservedIds.size),
                    color = tokens.secondaryInk,
                    fontSize = 11.5.sp
                )
            }
        }
        FlowRow(
            modifier = Modifier.padding(horizontal = SubjectMetrics.headerGutter).fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            tags.sorted().forEach { name -> QueueRowTagLabel(name) }
            Box(Modifier.clickable(onClick = onAddTag)) { QueueRowTagLabel("+ Tag", dashed = true) }
        }
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = SubjectMetrics.gutter),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            QueueQuickFilter.entries.forEach { filter ->
                val count = works.count { filter.matches(it, it.id in preservedIds) }
                SubjectChip(
                    text = "${filter.title} $count",
                    style = SubjectChipStyle.Pill(filter == quickFilter),
                    palette = palette,
                    modifier = Modifier.clickable { onQuickFilter(filter) }
                )
            }
        }
    }
}

/** Press-and-hold: Edit Queue, Pin or Unpin, Delete. Saved for Later has none. */
@Composable
fun QueueCardPress(
    queue: ReadingQueue,
    enabled: Boolean,
    onClick: () -> Unit,
    onEdit: () -> Unit,
    onPin: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    val custom = enabled && queue.kindRaw == ReadingQueueKind.CUSTOM
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    Box(modifier) {
        if (custom) {
            Box(Modifier.combinedClickable(onClick = onClick, onLongClick = { menu = true })) { content() }
        } else {
            Box(Modifier.clickable(onClick = onClick)) { content() }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text("Edit Queue") }, onClick = { menu = false; onEdit() })
            DropdownMenuItem(
                text = { Text(if (queue.isPinned) "Unpin" else "Pin") },
                leadingIcon = { androidx.compose.material3.Icon(Icons.Outlined.PushPin, contentDescription = null) },
                onClick = { menu = false; onPin() }
            )
            DropdownMenuItem(text = { Text("Delete Queue", color = LocalKudosTokens.current.destructive) }, onClick = { menu = false; confirm = true })
        }
    }
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(ReadingQueueFacts.deleteTitle(listOf(queue))) },
            text = { Text(ReadingQueueFacts.deleteMessage(1)) },
            confirmButton = {
                TextButton(onClick = { confirm = false; onDelete() }) { Text("Delete", color = LocalKudosTokens.current.destructive) }
            },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } }
        )
    }
}

@Composable
fun QueueSwipeRow(
    enabled: Boolean,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    if (!enabled) {
        Box(modifier) { content() }
        return
    }
    val density = LocalDensity.current
    val revealed = with(density) { -148.dp.toPx() }
    var offset by remember { mutableFloatStateOf(0f) }
    Box(modifier.fillMaxWidth()) {
        if (offset < -1f) {
            Row(
                Modifier
                    .align(Alignment.CenterEnd)
                    .width(with(density) { (-offset).toDp() })
                    .clipToBounds(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically
            ) {
                TextButton(onClick = { offset = 0f; onEdit() }) { Text("Edit") }
                TextButton(onClick = { offset = 0f; onDelete() }) { Text("Delete", color = LocalKudosTokens.current.destructive) }
            }
        }
        Box(
            Modifier
                .fillMaxWidth()
                .offset { IntOffset(offset.roundToInt(), 0) }
                .pointerInput(Unit) {
                    detectHorizontalDragGestures(
                        onDragEnd = { offset = if (offset < revealed / 2f) revealed else 0f }
                    ) { _, drag ->
                        offset = (offset + drag).coerceIn(revealed, 0f)
                    }
                }
        ) { content() }
    }
}

fun Modifier.queueDragHandle(enabled: Boolean, onStep: (Int) -> Unit): Modifier {
    if (!enabled) return this
    return this
        .semantics {
            customActions = listOf(
                CustomAccessibilityAction("Move up") { onStep(-1); true },
                CustomAccessibilityAction("Move down") { onStep(1); true }
            )
        }
        .pointerInput(onStep) {
            var accrued = 0f
            val step = 56.dp.toPx()
            detectVerticalDragGestures { _, drag ->
                accrued += drag
                while (accrued >= step) {
                    onStep(1)
                    accrued -= step
                }
                while (accrued <= -step) {
                    onStep(-1)
                    accrued += step
                }
            }
        }
}

@Composable
fun DragGrip(modifier: Modifier = Modifier) {
    Box(
        modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .semantics(mergeDescendants = true) { },
        contentAlignment = Alignment.Center
    ) {
        androidx.compose.material3.Icon(
            imageVector = Icons.Filled.DragHandle,
            contentDescription = "Reorder",
            tint = LocalKudosTokens.current.secondaryInk,
            modifier = Modifier.size(22.dp)
        )
    }
}

@Composable
fun SelectionBubble(selected: Boolean, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Box(
        modifier
            .size(22.dp)
            .clip(CircleShape)
            .background(if (selected) tokens.accent else Color.Transparent)
            .border(1.5.dp, if (selected) tokens.accent else tokens.secondaryInk, CircleShape),
        contentAlignment = Alignment.Center
    ) {
        if (selected) {
            androidx.compose.material3.Icon(Icons.Filled.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(14.dp))
        }
    }
}
