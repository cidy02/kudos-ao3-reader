package io.github.cidy02.kudos.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.UpdateMarker
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.bold
import io.github.cidy02.kudos.ui.theme.monospacedDigit
import io.github.cidy02.kudos.ui.theme.weight

/** iOS `ReadingQueueBrowser.queueSectionHeader`: title3 bold, a heading, 16 gutter. */
@Composable
internal fun QueueSectionTitle(title: String, modifier: Modifier = Modifier) {
    Text(
        title,
        style = KudosType.title3.bold(),
        color = LocalKudosTokens.current.primaryInk,
        modifier = modifier
            .fillMaxWidth()
            .padding(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 12.dp, bottom = 2.dp)
            .semantics { heading() }
    )
}

/** iOS `waitingSectionHeader`: "Waiting" with the board's caption under it. */
@Composable
internal fun QueueWaitingHeader(modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Column(
        modifier
            .fillMaxWidth()
            .padding(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 12.dp, bottom = 2.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        Text(
            ReadingQueueSectionKind.Waiting.title, style = KudosType.title3.bold(), color = tokens.primaryInk,
            modifier = Modifier.semantics { heading() }
        )
        ReadingQueueSectionKind.Waiting.subtitle?.let {
            Text(it, style = KudosType.footnote, color = tokens.secondaryInk)
        }
    }
}

/**
 * iOS `finishedSectionHeader`: a 48 dp disclosure row on a 10 % glass card, "Finished" and its
 * count, with a chevron. Collapsed by default.
 */
@Composable
internal fun QueueFinishedHeader(count: Int, expanded: Boolean, onToggle: () -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val countText = ReadingQueueSections.finishedSectionCount(count)
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier
            .fillMaxWidth()
            .padding(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 12.dp, bottom = 4.dp)
            .background(tokens.glassFill(0.10), shape)
            .clickable(role = Role.Button, onClick = onToggle)
            .heightIn(min = 48.dp)
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .clearAndSetSemantics {
                heading()
                contentDescription = "Finished, $countText"
                stateDescription = if (expanded) "Expanded" else "Collapsed"
                role = Role.Button
                onClick { onToggle(); true }
            },
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (large) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Finished", style = KudosType.headline, color = tokens.primaryInk)
                if (count > 0) Text(countText, style = KudosType.subheadline, color = tokens.secondaryInk)
            }
        } else {
            Text("Finished", style = KudosType.headline, color = tokens.primaryInk)
            Spacer(Modifier.weight(1f))
            if (count > 0) Text(countText, style = KudosType.subheadline, color = tokens.secondaryInk)
        }
        Icon(
            if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown,
            contentDescription = null,
            tint = tokens.secondaryInk
        )
    }
}

/**
 * iOS `newSectionHeader`: the triage banner, a count badge, "New, not sorted yet" and its
 * subtitle, and the filled Sort pill (opens Sort New), with "Sort into line" under it. While
 * selecting or reordering, or with nothing actionable, it is a plain header.
 */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
internal fun QueueNewSectionBanner(
    entries: List<ReadingQueueSectionEntry>,
    palette: SubjectPalette,
    canSort: Boolean,
    onSort: () -> Unit,
    onSortAllIntoLine: () -> Unit,
    modifier: Modifier = Modifier
) {
    if (entries.isEmpty()) {
        QueueSectionTitle(ReadingQueueSectionKind.New.title, modifier)
        return
    }
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val subtitle = ReadingQueueSections.newBannerSubtitle(entries)
    val shape = RoundedCornerShape(14.dp)
    val badge: @Composable () -> Unit = {
        Box(
            Modifier
                .heightIn(min = 28.dp)
                .widthIn(min = 28.dp)
                .background(palette.tint, RoundedCornerShape(50))
                .padding(horizontal = if (entries.size >= 100) 6.dp else 0.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(
                "${entries.size}",
                style = KudosType.footnote.weight(FontWeight.Bold).monospacedDigit(),
                color = palette.labelOnTint
            )
        }
    }
    val labels: @Composable (Modifier) -> Unit = { labelModifier ->
        Column(labelModifier, verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(
                ReadingQueueSections.NEW_BANNER_TITLE, style = KudosType.subheadline.weight(FontWeight.SemiBold),
                color = tokens.primaryInk
            )
            Text(subtitle, style = KudosType.caption1, color = tokens.secondaryInk, maxLines = if (large) 2 else 1)
        }
    }
    val pill: @Composable () -> Unit = {
        Text(
            "Sort",
            style = KudosType.subheadline.weight(FontWeight.SemiBold),
            color = palette.labelOnTint,
            modifier = Modifier
                .heightIn(min = 36.dp)
                .background(palette.tint, RoundedCornerShape(50))
                .padding(horizontal = 16.dp, vertical = 8.dp)
        )
    }
    val bannerModifier = Modifier
        .fillMaxWidth()
        .heightIn(min = 56.dp)
        .background(palette.tint.copy(alpha = 0.10f), shape)
    val body: @Composable (Modifier) -> Unit = { bodyModifier ->
        if (large) {
            Column(bodyModifier.padding(start = 12.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    badge(); labels(Modifier)
                }
                if (canSort) pill()
            }
        } else {
            Row(bodyModifier.padding(start = 12.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                badge()
                labels(Modifier.weight(1f))
                if (canSort) pill()
            }
        }
    }
    Column(
        modifier
            .fillMaxWidth()
            .padding(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 8.dp, bottom = 4.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (canSort) {
            body(
                bannerModifier
                    .combinedClickable(role = Role.Button, onClick = onSort, onLongClick = onSortAllIntoLine)
                    .clearAndSetSemantics {
                        contentDescription = ReadingQueueSections.sortNewAccessibilityLabel(entries.size)
                        stateDescription = subtitle
                        role = Role.Button
                        onClick { onSort(); true }
                        customActions = listOf(CustomAccessibilityAction("Sort all into line") { onSortAllIntoLine(); true })
                    }
            )
            // The board's banner is only Sort; Sort into line stays one tap, under it.
            Text(
                "Sort into line",
                style = KudosType.subheadline.weight(FontWeight.SemiBold),
                color = palette.controlInk,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .clickable(role = Role.Button, onClick = onSortAllIntoLine)
                    .padding(vertical = 12.dp)
                    .semantics { contentDescription = "Sort all into line" }
            )
        } else {
            body(bannerModifier.semantics(mergeDescendants = true) { heading() })
        }
    }
}

/** iOS `queueAnnotationLine`: "New chapter" and "From <label>" under a queue row. */
@Composable
internal fun QueueAnnotationLine(hasNewChapter: Boolean, originLine: String?, modifier: Modifier = Modifier) {
    if (!hasNewChapter && originLine == null) return
    val tokens = LocalKudosTokens.current
    if (isAccessibilityFontScale()) {
        Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (hasNewChapter) UpdateMarker("New chapter", maxLines = Int.MAX_VALUE)
            originLine?.let { Text(it, style = KudosType.footnote, color = tokens.secondaryInk) }
        }
    } else {
        Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (hasNewChapter) UpdateMarker("New chapter")
            originLine?.let { Text(it, style = KudosType.footnote, color = tokens.secondaryInk) }
        }
    }
}
