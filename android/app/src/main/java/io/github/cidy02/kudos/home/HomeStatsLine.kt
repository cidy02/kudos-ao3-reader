package io.github.cidy02.kudos.home

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosType

/**
 * iOS `HomeView.statsLine`: "4 h 10 m this week · 2 finished · 9-day streak" with a small
 * chevron, opening Reading Insights. TalkBack reads iOS's single label; the click label
 * carries iOS's hint "Opens reading insights" ("Double-tap to open reading insights").
 */
@Composable
internal fun HomeStatsLine(
    stats: HomeReadingStats,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier = modifier
            .fillMaxWidth()
            .testTag(HomeStatsLineTag)
            .clickable(onClickLabel = "open reading insights", role = Role.Button, onClick = onOpen)
            .semantics { contentDescription = stats.accessibilityLabel }
            .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = homeStatsText(stats, tokens.primaryInk, tokens.secondaryInk),
            style = KudosType.subheadline,
            modifier = Modifier.weight(1f, fill = false).clearAndSetSemantics {}
        )
        Icon(
            Icons.AutoMirrored.Filled.KeyboardArrowRight,
            contentDescription = null,
            tint = tokens.tertiaryInk,
            modifier = Modifier.size(14.dp)
        )
    }
}

/** iOS `HomeView.statsText`: the figures semibold in primary ink, the words in secondary ink. */
internal fun homeStatsText(stats: HomeReadingStats, figureInk: Color, detailInk: Color): AnnotatedString =
    buildAnnotatedString {
        val figure = SpanStyle(fontWeight = FontWeight.SemiBold, color = figureInk)
        val detail = SpanStyle(color = detailInk)
        withStyle(figure) { append(stats.formattedDuration) }
        withStyle(detail) { append(" this week · ") }
        withStyle(figure) { append(stats.finishedCount.toString()) }
        withStyle(detail) { append(" finished · ") }
        withStyle(figure) { append(stats.formattedStreak) }
        withStyle(detail) { append(" streak") }
    }

internal const val HomeStatsLineTag = "home-stats-line"
