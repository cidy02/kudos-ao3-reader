package io.github.cidy02.kudos.works.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.components.WorkSymbolGeometry
import io.github.cidy02.kudos.ui.subject.SkeletonShimmer
import io.github.cidy02.kudos.ui.subject.SkeletonWaitingSlot
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonBlock
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.skeletonBlockFill
import io.github.cidy02.kudos.ui.subject.subjectPanel

/**
 * Work Detail's first-load shape (iOS `WorkDetailSkeleton`, T-SKEL, T-689): identity, the symbol
 * strip, the Resume card, the stats card and the start of the summary, each block in the line box
 * of the text it stands for, so each starts where that part of the page starts. The shape is a
 * work this device has not opened, which is what a fetched link lands on: no progress ring.
 *
 * It names nothing about the work. One column, at the page's readable width and centred on a wide
 * screen; the page's second pane is its own (iOS: wide layouts not looked at).
 */
@Composable
fun WorkDetailSkeleton() {
    // WorkDetailPageLayout: the shell bar's height under the status bar, then the heading's 20.
    val top = WindowInsets.systemBars.asPaddingValues().calculateTopPadding() + 56.dp + WorkDetailSkeletonMetrics.headingTopInset
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier
                .widthIn(max = WorkDetailSkeletonMetrics.readablePaneWidth)
                .fillMaxWidth()
                .padding(top = top)
        ) {
            WorkDetailSkeletonHeading()
            SkeletonShimmer {
                Column {
                    Spacer(Modifier.height(14.dp))
                    WorkDetailSkeletonSymbols()
                    Spacer(Modifier.height(14.dp))
                    WorkDetailSkeletonResume()
                    Spacer(Modifier.height(14.dp))
                    WorkDetailSkeletonStats()
                    Spacer(Modifier.height(14.dp))
                    WorkDetailSkeletonSummary()
                }
            }
        }
    }
}

internal object WorkDetailSkeletonMetrics {
    /** Above the page's heading (iOS `WorkDetailPresentation.headingTopInset`). */
    val headingTopInset = 20.dp

    /** Widest single column (iOS `readablePaneWidth`, Android `WorkDetailPageLayout`). */
    val readablePaneWidth = 720.dp
}

/** A placeholder bar centred in the line box of the text it stands for. */
@Composable
private fun SkeletonLineBox(
    fontSize: TextUnit,
    lineHeight: TextUnit,
    barHeight: Int,
    width: Int? = null,
    fontWeight: FontWeight? = null,
    alignment: Alignment = Alignment.CenterStart
) {
    Box(Modifier.fillMaxWidth(), contentAlignment = alignment) {
        Text(
            text = "A",
            fontSize = fontSize,
            lineHeight = lineHeight,
            fontWeight = fontWeight,
            maxLines = 1,
            modifier = Modifier.graphicsLayer { alpha = 0f }
        )
        SubjectSkeletonBlock(barHeight, width)
    }
}

/** `SubjectKicker` as the page draws it, and the place the waiting line shows. */
@Composable
internal fun WorkDetailSkeletonKicker() {
    SkeletonWaitingSlot {
        Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
            SkeletonLineBox(fontSize = 10.sp, lineHeight = 14.sp, barHeight = 10, width = 120, fontWeight = FontWeight.Bold)
            Box(
                Modifier
                    .size(width = SubjectMetrics.pageRuleWidth, height = SubjectMetrics.kickerRuleHeight)
                    .background(skeletonBlockFill(), SubjectMetrics.capsuleShape)
            )
        }
    }
}

/** `SubjectHeaderBlock`'s three rows, at its 9 dp spacing. */
@Composable
private fun WorkDetailSkeletonHeading() {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.gutter),
        verticalArrangement = Arrangement.spacedBy(9.dp)
    ) {
        WorkDetailSkeletonKicker()
        SkeletonShimmer {
            Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
                SkeletonLineBox(fontSize = 32.sp, lineHeight = 38.sp, barHeight = 28, width = 240, fontWeight = FontWeight.Bold)
                SkeletonLineBox(fontSize = 15.5.sp, lineHeight = 21.sp, barHeight = 16, width = 160)
            }
        }
    }
}

/** The four-symbol strip, `HomeStatusTray` in a row of 22 dp tiles. */
@Composable
private fun WorkDetailSkeletonSymbols() {
    val tile = 22f
    Row(
        Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.gutter),
        horizontalArrangement = Arrangement.spacedBy((tile * WorkSymbolGeometry.GapRatio).dp)
    ) {
        repeat(4) {
            Box(
                Modifier
                    .size(tile.dp)
                    .background(skeletonBlockFill(), RoundedCornerShape((tile * WorkSymbolGeometry.CornerRadiusRatio).dp))
            )
        }
    }
}

/** The detail Resume card of an unopened work: chapter line, bars and legend, Read and two circles. */
@Composable
private fun WorkDetailSkeletonResume() {
    val accessible = isAccessibilityFontScale()
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = SubjectMetrics.gutter)
            .subjectPanel()
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        SkeletonLineBox(fontSize = 15.5.sp, lineHeight = 21.sp, barHeight = 16, width = 180, fontWeight = FontWeight.SemiBold)
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            SkeletonBar(height = 34.dp, radius = 8.dp)
            SkeletonLineBox(fontSize = 11.sp, lineHeight = 14.sp, barHeight = 10, width = 200)
        }
        if (accessible) {
            SkeletonBar(height = 48.dp, radius = SubjectMetrics.cornerRadius)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { Circle(); Circle() }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { SkeletonBar(height = 48.dp, radius = 24.dp) }
                Circle()
                Circle()
            }
        }
    }
}

/** The 3×3 stats card, or the stacked label-over-value rows it becomes at large text sizes. */
@Composable
private fun WorkDetailSkeletonStats() {
    val accessible = isAccessibilityFontScale()
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = SubjectMetrics.gutter)
            .subjectPanel(cornerRadius = SubjectMetrics.panelRadius)
            .then(if (accessible) Modifier else Modifier.padding(vertical = 14.dp)),
        verticalArrangement = Arrangement.spacedBy(if (accessible) 0.5.dp else 14.dp)
    ) {
        if (accessible) {
            repeat(9) {
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    SkeletonLineBox(fontSize = 15.sp, lineHeight = 20.sp, barHeight = 15, width = 88)
                    SkeletonLineBox(fontSize = 15.sp, lineHeight = 20.sp, barHeight = 15, width = 48)
                }
            }
        } else {
            repeat(3) {
                Row(Modifier.fillMaxWidth()) {
                    repeat(3) {
                        Column(
                            Modifier.weight(1f).padding(horizontal = 4.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            SkeletonLineBox(10.sp, 13.sp, 9, 52, FontWeight.SemiBold, Alignment.Center)
                            SkeletonLineBox(17.sp, 22.sp, 15, 36, FontWeight.Bold, Alignment.Center)
                        }
                    }
                }
            }
        }
    }
}

/** The Summary header and its three-line clamp. */
@Composable
private fun WorkDetailSkeletonSummary() {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.gutter),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        SkeletonLineBox(fontSize = 20.sp, lineHeight = 25.sp, barHeight = 18, width = 96, fontWeight = FontWeight.Bold)
        Column {
            SkeletonLineBox(fontSize = 17.sp, lineHeight = 24.sp, barHeight = 13)
            SkeletonLineBox(fontSize = 17.sp, lineHeight = 24.sp, barHeight = 13)
            SkeletonLineBox(fontSize = 17.sp, lineHeight = 24.sp, barHeight = 13, width = 220)
        }
    }
}

@Composable
private fun SkeletonBar(height: Dp, radius: Dp) {
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = height)
            .height(height)
            .background(skeletonBlockFill(), RoundedCornerShape(radius))
    )
}

@Composable
private fun Circle() {
    Box(Modifier.size(44.dp).background(skeletonBlockFill(), RoundedCornerShape(percent = 50)))
}
