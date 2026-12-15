package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import kotlin.math.max

/**
 * Where [CappedFlowRow] puts its children: an origin per chip (null for a chip that did not fit),
 * the trailing chip's origin, how many chips fit, and the whole size. iOS
 * `CappedFlowLayout.Arrangement` (Features/Search/MediaBrowserView.swift).
 */
data class CappedFlowArrangement(
    val origins: List<IntOffset?>,
    val trailing: IntOffset?,
    val fitCount: Int,
    val size: IntSize
)

/** The pure layout behind [CappedFlowRow], in pixels. */
object CappedFlow {
    /**
     * Wraps [sizes] into at most [maxRows] rows of [width], keeping a place for [trailing] after
     * the last chip that fits: chips are dropped from the end until the trailing one fits too.
     */
    fun arrange(
        sizes: List<IntSize>,
        trailing: IntSize,
        width: Int,
        spacing: Int,
        rowSpacing: Int,
        maxRows: Int
    ): CappedFlowArrangement {
        for (fitCount in sizes.size downTo 0) {
            val placed = place(sizes.take(fitCount) + trailing, width, spacing, rowSpacing, maxRows) ?: continue
            val origins: List<IntOffset?> = placed.first.dropLast(1) + List(sizes.size - fitCount) { null }
            return CappedFlowArrangement(origins, placed.first.last(), fitCount, placed.second)
        }
        return CappedFlowArrangement(List(sizes.size) { null }, null, 0, IntSize.Zero)
    }

    private fun place(
        sizes: List<IntSize>,
        width: Int,
        spacing: Int,
        rowSpacing: Int,
        maxRows: Int
    ): Pair<List<IntOffset>, IntSize>? {
        val origins = mutableListOf<IntOffset>()
        var x = 0
        var y = 0
        var rowHeight = 0
        var rows = 1
        var widest = 0
        for (size in sizes) {
            if (x > 0 && x.toLong() + size.width > width) {
                rows += 1
                if (rows > maxRows) return null
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            origins += IntOffset(x, y)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return origins to IntSize(widest, y + rowHeight)
    }
}

/**
 * A wrapping chip cluster that stops at [maxRows] rows and always keeps a place for [trailing]
 * (a "+N more" chip) after the chips that fit (iOS `CappedFlowLayout`, board 1g). Chips that do
 * not fit are not placed; [onFit] reports how many did, so the trailing chip can count the rest.
 * A chip wider than the row is measured at the row's width, so its text wraps inside it.
 */
@Composable
fun CappedFlowRow(
    maxRows: Int,
    modifier: Modifier = Modifier,
    spacing: Dp = 8.dp,
    rowSpacing: Dp = 8.dp,
    onFit: (Int) -> Unit = {},
    trailing: @Composable () -> Unit,
    content: @Composable () -> Unit
) {
    val reported = remember { IntArray(1) { -1 } }
    Layout(contents = listOf(content, trailing), modifier = modifier) { (chips, trailers), constraints ->
        val width = if (constraints.hasBoundedWidth) constraints.maxWidth else Int.MAX_VALUE
        val loose = Constraints(maxWidth = constraints.maxWidth)
        val chipPlaceables = chips.map { it.measure(loose) }
        val trailingPlaceable = trailers.firstOrNull()?.measure(loose)
        val result = CappedFlow.arrange(
            sizes = chipPlaceables.map { IntSize(it.width, it.height) },
            trailing = trailingPlaceable?.let { IntSize(it.width, it.height) } ?: IntSize.Zero,
            width = width,
            spacing = spacing.roundToPx(),
            rowSpacing = rowSpacing.roundToPx(),
            maxRows = maxRows
        )
        val layoutWidth = result.size.width.coerceIn(constraints.minWidth, constraints.maxWidth)
        val layoutHeight = result.size.height.coerceIn(constraints.minHeight, constraints.maxHeight)
        layout(layoutWidth, layoutHeight) {
            chipPlaceables.forEachIndexed { index, placeable ->
                result.origins[index]?.let { placeable.place(it) }
            }
            result.trailing?.let { origin -> trailingPlaceable?.place(origin) }
            if (reported[0] != result.fitCount) {
                reported[0] = result.fitCount
                onFit(result.fitCount)
            }
        }
    }
}

/**
 * A horizontal chip row (iOS `AccessibilityChipRail`): one scrolling line at ordinary text sizes,
 * wrapping rows at accessibility sizes, so no label is cut to "…".
 */
@Composable
fun AccessibilityChipRail(
    modifier: Modifier = Modifier,
    spacing: Dp = 8.dp,
    horizontalPadding: Dp = 0.dp,
    content: @Composable () -> Unit
) {
    if (isAccessibilityFontScale()) {
        FlowRow(
            modifier = modifier.padding(horizontal = horizontalPadding),
            horizontalArrangement = Arrangement.spacedBy(spacing),
            verticalArrangement = Arrangement.spacedBy(spacing)
        ) {
            content()
        }
    } else {
        Row(
            modifier = modifier
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = horizontalPadding),
            horizontalArrangement = Arrangement.spacedBy(spacing),
            verticalAlignment = Alignment.CenterVertically
        ) {
            content()
        }
    }
}
