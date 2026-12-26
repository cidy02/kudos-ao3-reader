package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SkeletonFill
import io.github.cidy02.kudos.ui.subject.subjectSkeletonAlpha
import io.github.cidy02.kudos.ui.subject.systemIncreasedContrast
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Full-page reading wireframe shown while the EPUB opens.
 *
 * Material expression of hig-review's `ReaderPageSkeleton` / `ReaderOpeningSkeleton`:
 * fills the available height, uses the current theme surface (no system-background
 * flash), and avoids a centered spinner that competes with the first paint of the
 * navigator. Decorative only — does not trigger network or open work.
 */
@Composable
fun ReaderPageSkeleton(
    message: String = "Opening…",
    modifier: Modifier = Modifier,
    backgroundColor: Color = MaterialTheme.colorScheme.background,
    /**
     * The bars (iOS `skeletonPage`, T-SKEL): the reader passes its page's step, custom paper
     * included, so the bars show on any paper. Elsewhere the app theme's step.
     */
    barColor: Color = SkeletonFill.color(LocalKudosTokens.current.theme, systemIncreasedContrast())
) {
    // iOS `.skeletonShimmer()` over the whole page: 0.5 to 0.9, a resting 0.85 with animations off.
    val shimmerAlpha = subjectSkeletonAlpha()
    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(backgroundColor)
            .clipToBounds()
            .semantics { contentDescription = message }
    ) {
        val paragraphs = ReaderPageSkeletonLayout.paragraphs((maxHeight.value - 28f).coerceAtLeast(0f))
        val shortLineLimit = (maxWidth - 56.dp).coerceAtLeast(0.dp) * 0.8f
        Column(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer { alpha = shimmerAlpha }
                .padding(start = 28.dp, end = 28.dp, top = 12.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(ReaderPageSkeletonLayout.paragraphSpacing.dp)
        ) {
            SkeletonLine(
                widthFraction = 0.62f,
                height = (ReaderPageSkeletonLayout.headingHeight + 4).dp,
                color = barColor
            )
            paragraphs.forEach { widths ->
                Column(verticalArrangement = Arrangement.spacedBy(ReaderPageSkeletonLayout.lineSpacing.dp)) {
                    widths.forEach { width ->
                        Box(
                            modifier = (if (width == null) Modifier.fillMaxWidth()
                                else Modifier.width(width.dp.coerceAtMost(shortLineLimit)))
                                .height(ReaderPageSkeletonLayout.lineHeight.dp)
                                .clip(RoundedCornerShape(percent = 50))
                                .background(barColor)
                        )
                    }
                }
            }
        }
    }
}

/** iOS's bounded paragraph budget, in dp; the view clips the tiny-height fallback. */
internal object ReaderPageSkeletonLayout {
    const val headingHeight = 22f
    const val lineHeight = 13f
    const val lineSpacing = 9f
    const val paragraphSpacing = 20f
    private val shortLineEnds = listOf(180f, 120f, 210f, 160f, 140f, 200f)

    fun paragraphHeight(lineCount: Int): Float =
        lineCount * lineHeight + (lineCount - 1).coerceAtLeast(0) * lineSpacing

    fun paragraphs(height: Float): List<List<Float?>> {
        var remaining = (height - headingHeight - 4 - paragraphSpacing).coerceAtLeast(0f)
        val result = mutableListOf<List<Float?>>()
        while (remaining >= lineHeight) {
            val spacingBefore = if (result.isEmpty()) 0f else paragraphSpacing
            val budget = remaining - spacingBefore
            if (budget < lineHeight) break
            var lineCount = 1
            while (lineCount < 5 && paragraphHeight(lineCount + 1) <= budget) lineCount++
            result += List<Float?>(lineCount - 1) { null } + shortLineEnds[result.size % shortLineEnds.size]
            remaining -= spacingBefore + paragraphHeight(lineCount)
            if (result.size > 40) break
        }
        return result.ifEmpty { listOf(listOf(null, null, 160f)) }
    }
}

@Composable
private fun SkeletonLine(
    widthFraction: Float,
    height: Dp,
    color: Color
) {
    Box(
        modifier = Modifier
            .fillMaxWidth(widthFraction.coerceIn(0.2f, 1f))
            .height(height)
            .clip(RoundedCornerShape(percent = 50))
            .background(color)
    )
}
