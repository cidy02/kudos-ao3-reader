package io.github.cidy02.kudos.ui.subject

import io.github.cidy02.kudos.ui.components.hiddenMatureWorkSemantics
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.search.LocalTagSearch
import io.github.cidy02.kudos.ui.components.ChapterBarLayout
import io.github.cidy02.kudos.ui.components.LocalWorkSymbolPlacement
import io.github.cidy02.kudos.ui.components.WORK_STATUS_TRAY_TAG
import io.github.cidy02.kudos.ui.components.WorkChapterBarLine
import kotlinx.coroutines.launch

enum class WorkSectionLayout { Shelves, Ledger }

object SubjectWorkCardMetrics {
    val width = 164.dp
    val height = 232.dp
    val spacing = 12.dp
    val coverStackSpacing = 20.dp
}

@Composable
fun WorkCarouselSection(
    title: String,
    count: Int,
    collapsed: Boolean,
    onToggleCollapsed: () -> Unit,
    onSeeAll: (() -> Unit)?,
    emptyMessage: String,
    layout: WorkSectionLayout,
    modifier: Modifier = Modifier,
    /** iOS `SectionEmptyState`: the section's glyph before its empty line. */
    emptyIcon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    content: @Composable () -> Unit
) {
    val tokens = LocalKudosTokens.current
    Column(modifier, verticalArrangement = Arrangement.spacedBy(if (layout == WorkSectionLayout.Shelves) 5.dp else 8.dp)) {
        SectionRuleHeader(
            title = title,
            count = count,
            isCollapsed = collapsed,
            onToggleCollapse = onToggleCollapsed,
            onSeeAll = if (count > 0) onSeeAll else null
        )
        AnimatedVisibility(!collapsed) {
            if (count == 0) {
                Row(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    emptyIcon?.let {
                        androidx.compose.material3.Icon(
                            it, contentDescription = null, tint = tokens.secondaryInk.copy(alpha = 0.6f),
                            modifier = Modifier.padding(top = 1.dp).size(16.dp)
                        )
                    }
                    Text(
                        text = emptyMessage,
                        color = tokens.secondaryInk,
                        fontSize = 13.sp
                    )
                }
            } else {
                content()
            }
        }
    }
}

@Composable
fun <T> WorkCardCarousel(
    values: List<T>,
    key: (T) -> Any,
    cardSpacing: Dp = SubjectWorkCardMetrics.spacing,
    card: @Composable (T) -> Unit
) {
    LazyRow(
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(cardSpacing)
    ) {
        items(values, key = key) { card(it) }
    }
}

/** The part of a ledger row that blurs; selection chrome must stay outside it. */
internal const val WORK_LEDGER_CONTENT_TAG = "workLedgerContent"

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun WorkLedgerRow(
    title: String,
    author: String,
    fandoms: List<String>,
    /**
     * The figures line (words · chapters), without the author: the author is [author], on the
     * line under the title (iOS T-509). Blank draws no figures line.
     */
    metadata: String,
    progress: Double,
    progressState: String?,
    rating: String,
    categories: List<String>,
    warnings: List<String>,
    /** Null is Unknown (a non-AO3 import that declares none), as the status tray draws it. */
    isComplete: Boolean?,
    obscured: Boolean,
    favorite: Boolean,
    selected: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    modifier: Modifier = Modifier,
    downloadFraction: Double? = null,
    selecting: Boolean = false,
    muted: Boolean = false,
    chapterBarLayout: ChapterBarLayout? = null,
    chapterProgressLabel: String? = null,
    circularSelection: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    val fontScale = LocalDensity.current.fontScale
    val accessibilityFontScale = isAccessibilityFontScale()
    val symbolPlacement = LocalWorkSymbolPlacement.current
    // The fandom label opens that fandom, except where the card owns the tap: a hidden row
    // reveals, a selecting row selects.
    val openFandom = fandomOpener(interactive = !obscured && !selecting, search = LocalTagSearch.current)
    // iOS CoverArt.workHue, as every other work surface uses.
    val palette = remember(fandoms, title, tokens.theme) {
        SubjectPalette.fromHue(HomeFacts.workHue(fandoms, title), tokens.theme)
    }
    val shape = RoundedCornerShape(14.dp)
    // Keep the selection chrome outside the blurred work content, as SensitiveWorkRow does.
    Box(
        modifier.downloadDimmed(if (downloadFraction != null) 1f else 0f).fillMaxWidth().clip(shape)
            .background(tokens.cardFill)
            .then(if (muted) Modifier else Modifier.background(palette.rowWash))
            .border(if (selected) 2.dp else 0.5.dp, if (selected) tokens.accent else palette.rowBorder, shape)
            .combinedClickable(onClick = onClick, onLongClick = onLongClick)
            .then(
                if (obscured) Modifier.hiddenMatureWorkSemantics(true, selecting, selected)
                else Modifier.semantics {
                    contentDescription = "$title, by ${author.ifBlank { "Anonymous" }}"
                    if (selecting && circularSelection) this.selected = selected
                }
            )
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (selecting && circularSelection) {
                WorkSelectionBubble(selected, Modifier.padding(start = 14.dp))
            } else if (selecting) {
                androidx.compose.material3.Checkbox(
                    checked = selected,
                    onCheckedChange = { onClick() },
                    colors = androidx.compose.material3.CheckboxDefaults.colors(
                        checkedColor = tokens.accent,
                        checkmarkColor = SubjectPalette.label(tokens.accent)
                    ),
                    modifier = Modifier.padding(start = 14.dp)
                )
            }
            Box(Modifier.weight(1f).testTag(WORK_LEDGER_CONTENT_TAG).then(if (obscured) Modifier.blur(10.dp) else Modifier)) {
                if (accessibilityFontScale) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 13.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        WorkFandomKicker(fandoms, palette, openFandom, ruleSpacing = 4.dp)
                        WorkReadingOrDownloadRing(downloadFraction, progress, state = if (downloadFraction != null) "Downloading" else progressState, diameter = 44.dp * fontScale, showsZeroPercent = true)
                        if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.Top
                            ) {
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Text(
                                        title,
                                        color = tokens.primaryInk,
                                        fontSize = 16.5.sp,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    HomeStatusTray(
                                        rating, categories, warnings, isComplete, HomeStatusArrangement.Row,
                                        tileSize = 24.dp, announces = true,
                                        modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                                    )
                                    LedgerAuthorLine(author, wraps = true)
                                }
                                if (favorite) Text("★", color = Color(0xFFFFC107), fontSize = 13.sp)
                            }
                        } else {
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    title,
                                    color = tokens.primaryInk,
                                    fontSize = 16.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                                if (favorite) Text("★", color = Color(0xFFFFC107), fontSize = 13.sp)
                            }
                            LedgerAuthorLine(author, wraps = true)
                        }
                        if (metadata.isNotBlank()) Text(metadata, color = tokens.secondaryInk, fontSize = 11.5.sp)
                        if (chapterBarLayout != null && !chapterBarLayout.isEmpty) {
                            WorkChapterBarLine(layout = chapterBarLayout, label = chapterProgressLabel)
                        }
                        if (symbolPlacement == WorkSymbolPlacement.Beside) {
                            HomeStatusTray(rating, categories, warnings, isComplete, HomeStatusArrangement.Grid,
                                tileSize = 24.dp, announces = true)
                        }
                    }
                } else Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 13.dp),
                    horizontalArrangement = Arrangement.spacedBy(13.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    WorkReadingOrDownloadRing(downloadFraction, progress, state = if (downloadFraction != null) "Downloading" else progressState, diameter = 44.dp * fontScale, showsZeroPercent = true)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.Top
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                                        WorkFandomKicker(fandoms, palette, openFandom, ruleSpacing = 4.dp)
                                        Text(
                                            title,
                                            color = tokens.primaryInk,
                                            fontSize = 16.5.sp,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                    Spacer(Modifier.height(6.dp))
                                    HomeStatusTray(
                                        rating, categories, warnings, isComplete, HomeStatusArrangement.Row,
                                        tileSize = 24.dp, announces = true,
                                        modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                                    )
                                    Spacer(Modifier.height(6.dp))
                                    LedgerAuthorLine(author, wraps = false)
                                }
                                if (favorite) Text("★", color = Color(0xFFFFC107), fontSize = 13.sp)
                            }
                        } else {
                            WorkFandomKicker(fandoms, palette, openFandom, ruleSpacing = 4.dp)
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    title,
                                    color = tokens.primaryInk,
                                    fontSize = 16.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                                if (favorite) Text("★", color = Color(0xFFFFC107), fontSize = 13.sp)
                            }
                            LedgerAuthorLine(author, wraps = false)
                        }
                        if (metadata.isNotBlank()) Text(
                            metadata,
                            color = tokens.secondaryInk,
                            fontSize = 11.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (chapterBarLayout != null && !chapterBarLayout.isEmpty) {
                            WorkChapterBarLine(layout = chapterBarLayout, label = chapterProgressLabel)
                        }
                    }
                    if (symbolPlacement == WorkSymbolPlacement.Beside) {
                        HomeStatusTray(rating, categories, warnings, isComplete, HomeStatusArrangement.Grid,
                            tileSize = 24.dp, announces = true)
                    }
                }
            }
        }
        if (obscured && !selecting) RevealCapsule(Modifier.align(Alignment.Center))
    }
}

/**
 * The grey line under a ledger row's title: the author and nothing else (iOS `ledgerByline`).
 * No author, no line. [wraps] lets it run to several lines at accessibility font scales.
 */
@Composable
internal fun LedgerAuthorLine(author: String, wraps: Boolean, modifier: Modifier = Modifier) {
    if (author.isBlank()) return
    Text(
        text = author.trim(),
        color = LocalKudosTokens.current.secondaryInk,
        fontSize = 12.5.sp,
        maxLines = if (wraps) Int.MAX_VALUE else 1,
        overflow = TextOverflow.Ellipsis,
        modifier = modifier
    )
}

data class SwipeAction(
    val label: String,
    val icon: ImageVector,
    val color: Color,
    val onClick: () -> Unit
)

internal fun settleSwipeOffset(current: Float, leadingWidth: Float, trailingWidth: Float): Float = when {
    current > 56f && leadingWidth > 0f -> leadingWidth
    current < -56f && trailingWidth > 0f -> -trailingWidth
    else -> 0f
}

/** Partial swipe reveal: releasing never performs an action. */
@Composable
fun SwipeActionRow(
    leading: List<SwipeAction>,
    trailing: List<SwipeAction>,
    modifier: Modifier = Modifier,
    /** The row's own outline, so a row of a joined panel keeps its square corners. */
    shape: androidx.compose.ui.graphics.Shape = RoundedCornerShape(14.dp),
    content: @Composable () -> Unit
) {
    val actionWidth = 78.dp
    val density = LocalDensity.current
    val leadingPx = with(density) { (actionWidth * leading.size).toPx() }
    val trailingPx = with(density) { (actionWidth * trailing.size).toPx() }
    val offset = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val dragState = rememberDraggableState { delta ->
        scope.launch {
            offset.snapTo((offset.value + delta).coerceIn(-trailingPx, leadingPx))
        }
    }
    // A side whose actions went away (selection began, a write started) closes instead of
    // showing an empty gap beside the row.
    androidx.compose.runtime.LaunchedEffect(leadingPx, trailingPx) {
        val bounded = offset.value.coerceIn(-trailingPx, leadingPx)
        if (bounded != offset.value) offset.animateTo(bounded, tween(160))
    }
    Box(
        modifier
            .fillMaxWidth()
            .clip(shape)
    ) {
        // Only the side being revealed is drawn: a glass card is translucent, so
        // actions drawn at rest would show through it.
        Row(Modifier.matchParentSize(), horizontalArrangement = Arrangement.SpaceBetween) {
            if (offset.value > 0f) {
                ActionButtons(leading, actionWidth) { action ->
                    action.onClick()
                    scope.launch { offset.animateTo(0f, tween(160)) }
                }
            }
            Spacer(Modifier.weight(1f))
            if (offset.value < 0f) {
                ActionButtons(trailing, actionWidth) { action ->
                    action.onClick()
                    scope.launch { offset.animateTo(0f, tween(160)) }
                }
            }
        }
        Box(
            Modifier
                .fillMaxWidth()
                .graphicsLayer { translationX = offset.value }
                .draggable(
                    state = dragState,
                    orientation = Orientation.Horizontal,
                    onDragStopped = {
                        offset.animateTo(
                            settleSwipeOffset(offset.value, leadingPx, trailingPx),
                            tween(180)
                        )
                    }
                )
        ) { content() }
    }
}

@Composable
private fun ActionButtons(actions: List<SwipeAction>, width: Dp, onClick: (SwipeAction) -> Unit) {
    Row(Modifier.fillMaxHeight()) {
        actions.forEach { action ->
            Column(
                Modifier
                    .width(width)
                    .fillMaxHeight()
                    .background(action.color)
                    .combinedClickable(onClick = { onClick(action) }),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center
            ) {
                Icon(action.icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                Text(action.label, color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}
