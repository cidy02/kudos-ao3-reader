package io.github.cidy02.kudos.writing

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.writing.editor.grouped

/** One figure on the totals panel (iOS `WritingStatsTotalsPanel.Figure`). */
internal data class WritingStatsFigure(val value: Int, val label: String)

/** iOS `WritingStatsTotalsPanel`'s two rows: what it leaves out is a figure AO3 did not give. */
internal object WritingStatsTotals {
    fun heroFigures(stats: AO3UserStats): List<WritingStatsFigure> = listOfNotNull(
        stats.hits?.let { WritingStatsFigure(it, "Hits") },
        stats.kudos?.let { WritingStatsFigure(it, "Kudos") }
    )

    fun secondaryFigures(stats: AO3UserStats): List<WritingStatsFigure> = listOfNotNull(
        stats.commentThreads?.let { WritingStatsFigure(it, "Comment Threads") },
        stats.bookmarks?.let { WritingStatsFigure(it, "Bookmarks") },
        stats.subscriptions?.let { WritingStatsFigure(it, "Subscriptions") },
        stats.userSubscriptions?.let { WritingStatsFigure(it, "User Subscriptions") },
        stats.wordCount?.let { WritingStatsFigure(it, "Word Count") }
    )
}

/** The screen's state, as iOS `WritingStatsView`'s `stats`, `isLoading` and `errorMessage`. */
internal sealed interface WritingStatsPhase {
    data object Loading : WritingStatsPhase
    data class Failed(val message: String) : WritingStatsPhase
    data class Loaded(val stats: AO3UserStats) : WritingStatsPhase
}

/**
 * iOS `WritingStatsView` (AO3's own stats page), opened from your own Works' Stats item. Until
 * Studio Stats lands (WRITE-11) it shows the account's totals: the same figures, read from the
 * same kept stats page, as the Works line and the Writing Studio's Stats glance. The year menu,
 * grouping, sort and per-work rows wait for the per-work parse.
 *
 * [load] reads the stats page; `null` means there is no signed-in account to read it for.
 */
@Composable
fun WritingStatsScreen(
    sessionKey: Any?,
    load: suspend (bypassCache: Boolean) -> AO3Result<AO3UserStats>?,
    modifier: Modifier = Modifier,
    /** The sign-in is still being restored: wait, as the drafts screen does, rather than ask for a login. */
    restoring: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    var phase by remember(sessionKey) { mutableStateOf<WritingStatsPhase>(WritingStatsPhase.Loading) }
    // Not saved: a screen restored after a Try Again reads the kept page again, not past it, until
    // the next tap.
    var reloadToken by remember(sessionKey) { mutableIntStateOf(0) }
    // iOS `.task(id: loadKey)`: a new session or Try Again reads again; a stale answer is dropped
    // with the effect that asked for it.
    LaunchedEffect(sessionKey, reloadToken, restoring) {
        phase = WritingStatsPhase.Loading
        if (restoring) return@LaunchedEffect
        phase = when (val result = load(reloadToken > 0)) {
            null -> WritingStatsPhase.Failed(AO3Error.AuthenticationRequired.displayMessage())
            is AO3Result.Success -> WritingStatsPhase.Loaded(result.value)
            is AO3Result.Failure -> WritingStatsPhase.Failed(result.error.displayMessage())
        }
    }
    LazyColumn(
        modifier
            .fillMaxSize()
            .testTag("Writing stats")
            .subjectScreenWash(tokens.scopePalette),
        contentPadding = PaddingValues(start = SubjectMetrics.accountGutter, end = SubjectMetrics.accountGutter,
            top = 8.dp, bottom = 48.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        when (val current = phase) {
            // iOS `ProgressView("Loading stats…")`: the spinner and its label.
            WritingStatsPhase.Loading -> item {
                Row(Modifier.fillMaxWidth().padding(top = 18.dp), horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(color = tokens.secondaryInk, modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text("Loading stats…", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                        modifier = Modifier.padding(start = 8.dp))
                }
            }
            is WritingStatsPhase.Failed -> item {
                Column(Modifier.fillMaxWidth().padding(top = 18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(current.message, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                    KudosButton("Try Again", onClick = { reloadToken += 1 }, variant = KudosButtonVariant.Secondary)
                }
            }
            is WritingStatsPhase.Loaded -> if (current.stats.isEmpty) {
                item {
                    EmptyStateCard("No stats for this year", "AO3 has no posted-work statistics for this selection.",
                        modifier = Modifier.padding(top = 18.dp))
                }
            } else {
                item { SectionRuleHeader(title = "Totals", countText = "All Years", gutter = 0.dp,
                    modifier = Modifier.padding(top = 18.dp)) }
                item { WritingStatsTotalsPanel(current.stats) }
            }
        }
    }
}

/** iOS `WritingStatsTotalsPanel`: Hits and Kudos large, the rest below a rule. */
@Composable
internal fun WritingStatsTotalsPanel(stats: AO3UserStats, modifier: Modifier = Modifier) {
    val large = isAccessibilityFontScale()
    val hero = WritingStatsTotals.heroFigures(stats)
    val secondary = WritingStatsTotals.secondaryFigures(stats)
    Column(modifier.fillMaxWidth().subjectPanel().padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (hero.isNotEmpty()) FigureGrid(hero, columns = if (large) 1 else 2, valueSize = 28, labelSize = 13)
        if (secondary.isNotEmpty()) {
            if (hero.isNotEmpty()) HorizontalDivider(color = LocalKudosTokens.current.glassStroke(0.13))
            FigureGrid(secondary, columns = if (large) 2 else 3, valueSize = 17, labelSize = 12)
        }
    }
}

@Composable
private fun FigureGrid(figures: List<WritingStatsFigure>, columns: Int, valueSize: Int, labelSize: Int) {
    val tokens = LocalKudosTokens.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        figures.chunked(columns).forEach { row ->
            Row(Modifier.fillMaxWidth()) {
                row.forEach { figure ->
                    Column(Modifier.weight(1f).semantics(mergeDescendants = true) {},
                        verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(figure.value.grouped(), color = tokens.primaryInk, fontSize = valueSize.sp,
                            lineHeight = (valueSize + 6).sp, fontWeight = FontWeight.Bold,
                            style = TextStyle(fontFeatureSettings = "tnum"))
                        Text(figure.label, color = tokens.secondaryInk, fontSize = labelSize.sp,
                            lineHeight = (labelSize + 4).sp)
                    }
                }
                repeat(columns - row.size) { androidx.compose.foundation.layout.Spacer(Modifier.weight(1f)) }
            }
        }
    }
}
