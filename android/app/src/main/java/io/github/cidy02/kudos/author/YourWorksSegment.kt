package io.github.cidy02.kudos.author

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.account.AO3AccountListCountsCache
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorHeader
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale

/** iOS `YourWorksSegment`: the segments of the own-profile works screen (board 41). */
enum class YourWorksSegment(val label: String) {
    Works("Works"),
    Series("Series"),
    Drafts("Drafts");

    /** This segment's title with an optional count ("Works · 6", "Drafts"). */
    fun title(count: String?): String = formatTitle(label, count)

    companion object {
        /** iOS `YourWorksSegment.formatTitle(label:count:)`: a blank count leaves the label alone. */
        fun formatTitle(label: String, count: String?): String =
            if (count == null || count.isBlank()) label else "$label · $count"
    }
}

/**
 * The figures on the segments and the "Posting as" line of your own Works and Series, as iOS
 * `AuthorProfileView` (`yourWorksCountText`, `yourSeriesCountText`, `yourDraftsCountText`,
 * `postingPseud`). Each one is the first that is known: the number AO3 prints in the dashboard
 * link, then the in-session count cache, then what the page has already loaded. Never a guess.
 */
internal object YourWorksFacts {
    private fun figure(value: Int): String = java.text.NumberFormat.getIntegerInstance().format(value)

    /** iOS `AO3AccountListCount.displayText`: the exact count, or "N+" for a lower bound above zero. */
    fun display(count: AO3AccountListCountsCache.Count?): String? = when {
        count == null -> null
        count.exact != null -> figure(count.exact)
        count.lowerBound != null && count.lowerBound > 0 -> "${figure(count.lowerBound)}+"
        else -> null
    }

    fun works(header: AO3AuthorHeader?, route: AO3AuthorRoute, cached: AO3AccountListCountsCache.Count?,
        loadedWorks: Int): String? {
        header?.let { h -> AuthorOverview.listCount(h, route, AuthorSeeAll.Works)?.let { return figure(it) } }
        display(cached)?.let { return it }
        if (loadedWorks > 0) return figure(loadedWorks)
        return null
    }

    fun series(header: AO3AuthorHeader?, route: AO3AuthorRoute, cached: AO3AccountListCountsCache.Count?,
        loadedSeries: Int): String? {
        header?.let { h -> AuthorOverview.listCount(h, route, AuthorSeeAll.Series)?.let { return figure(it) } }
        display(cached)?.let { return it }
        if (loadedSeries > 0) return figure(loadedSeries)
        header?.recentSeries?.size?.takeIf { it > 0 }?.let { return figure(it) }
        return null
    }

    fun drafts(header: AO3AuthorHeader?, cached: AO3AccountListCountsCache.Count?): String? {
        header?.draftsListCount()?.let { return figure(it) }
        return display(cached)
    }

    /**
     * iOS `postingPseud`: the pseud this page is for, else the pseud the reader chose to post as
     * (`preferredPostingPseudName`), else the account name.
     */
    fun postingPseud(routePseud: String?, preferredPseud: String?, username: String?): String? =
        routePseud?.takeIf { it.isNotEmpty() }
            ?: preferredPseud?.takeIf { it.isNotEmpty() }
            ?: username?.takeIf { it.isNotEmpty() }

    /** iOS `accountHeader`: before the counts load the line is the name, which "Posting as" already says. */
    fun subtitleBelowPostingLine(subtitle: String?, postingLine: String?): String? =
        subtitle?.takeIf { it != postingLine }
}

/**
 * iOS `YourWorksSegmentControl`: Works · N / Series · N / Drafts · N. Works and Series switch the
 * list in place; Drafts is never selected and opens the drafts screen. A row at ordinary sizes,
 * a column at the accessibility sizes, where each title may wrap.
 */
@Composable
internal fun YourWorksSegmentControl(
    worksSelected: Boolean,
    seriesSelected: Boolean,
    worksCount: String?,
    seriesCount: String?,
    draftsCount: String?,
    onSelectWorks: () -> Unit,
    onSelectSeries: () -> Unit,
    onSelectDrafts: (() -> Unit)?,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val shape = SubjectMetrics.controlShape(large)
    val track = modifier
        .fillMaxWidth()
        .semantics { contentDescription = "Your Works Sections" }
        .clip(shape)
        .background(tokens.glassFill(), shape)
        .padding(2.dp)
    val buttons: @Composable (Modifier) -> Unit = { segmentModifier ->
        YourWorksSegmentButton(YourWorksSegment.Works.title(worksCount), worksSelected, large, segmentModifier, onSelectWorks)
        YourWorksSegmentButton(YourWorksSegment.Series.title(seriesCount), seriesSelected, large, segmentModifier, onSelectSeries)
        if (onSelectDrafts != null) {
            YourWorksSegmentButton(YourWorksSegment.Drafts.title(draftsCount), false, large, segmentModifier, onSelectDrafts)
        }
    }
    if (large) {
        Column(track, verticalArrangement = Arrangement.spacedBy(6.dp)) { buttons(Modifier.fillMaxWidth()) }
    } else {
        Row(track, horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
            buttons(Modifier.weight(1f))
        }
    }
}

@Composable
private fun YourWorksSegmentButton(
    title: String,
    isSelected: Boolean,
    large: Boolean,
    modifier: Modifier,
    onClick: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val shape = SubjectMetrics.controlShape(large)
    Box(
        modifier
            .heightIn(min = 32.dp)
            .clip(shape)
            .background(if (isSelected) tokens.cardFill else Color.Transparent, shape)
            .clickable(onClick = onClick)
            .semantics {
                role = Role.Tab
                selected = isSelected
            }
            .padding(vertical = 4.dp, horizontal = 4.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = title,
            color = if (isSelected) tokens.primaryInk else tokens.secondaryInk,
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = if (large) Int.MAX_VALUE else 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center
        )
    }
}

/**
 * iOS `accountHeader`'s lines under the title on your own Works and Series: "Posting as <pseud>",
 * then the counts line when it says more than the name.
 */
@Composable
internal fun YourWorksPostingLines(postingPseud: String, subtitle: String?) {
    val tokens = LocalKudosTokens.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("Posting as $postingPseud", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
        if (subtitle != null) {
            Text(subtitle, color = tokens.secondaryInk, fontSize = 15.5.sp,
                maxLines = if (isAccessibilityFontScale()) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis)
        }
    }
}
