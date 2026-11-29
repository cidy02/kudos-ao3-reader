package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.search.LocalTagSearch
import io.github.cidy02.kudos.search.SearchSubjectField
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectChip
import io.github.cidy02.kudos.ui.subject.SubjectChipStyle
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.UpdateMarker
import io.github.cidy02.kudos.ui.subject.WorkFandomKicker
import io.github.cidy02.kudos.ui.subject.compactCount
import io.github.cidy02.kudos.ui.subject.fandomOpener
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.works.detail.WorkDetailDates
import io.github.cidy02.kudos.works.detail.WorkDetailTagLinkGroup
import io.github.cidy02.kudos.works.rememberWorkChapterBarState
import java.text.NumberFormat

@Composable
internal fun AO3ResultWorkRow(
    work: AO3WorkSummary,
    onOpenWork: (AO3WorkSummary) -> Unit,
    expandAll: Boolean,
    showsSummary: Boolean,
    modifier: Modifier = Modifier,
    rankingSignal: String? = null,
    selected: Boolean = false,
    onToggleSelection: (() -> Unit)? = null,
    onTagSearch: (SearchSubjectField, String) -> Unit = LocalTagSearch.current,
    onOpenSeries: ((String) -> Unit)? = null
) {
    val environment = LocalWorkRowEnvironment.current
    val selecting = onToggleSelection != null
    RemoteWorkRowFrame(work, onOpenWork, modifier, selecting) { matched, obscured, open, longPress ->
        val local = if (selecting) environment?.index?.findMatch(work) else matched
        val selectionVisibility = if (selecting && environment != null) {
            LibraryPrivacy.remoteRowVisibility(
                work.id.toString(), work.rating, local, environment.privacy, environment.revealState
            )
        } else LibraryPrivacyVisibility.Visible
        AO3ResultWorkContent(
            work = work,
            local = local,
            savedForLater = local?.id in environment?.savedForLaterIds.orEmpty(),
            obscured = obscured || selectionVisibility != LibraryPrivacyVisibility.Visible,
            selected = selected,
            expandAll = expandAll,
            showsSummary = showsSummary,
            rankingSignal = rankingSignal,
            onOpen = open,
            onLongPress = if (selecting) null else longPress,
            onSelect = onToggleSelection,
            onTagSearch = onTagSearch,
            onOpenSeries = onOpenSeries
        )
    }
}

@Composable
internal fun AO3ResultWorkContent(
    work: AO3WorkSummary,
    local: SavedWork?,
    savedForLater: Boolean,
    expandAll: Boolean,
    showsSummary: Boolean,
    onOpen: () -> Unit,
    onTagSearch: (SearchSubjectField, String) -> Unit,
    modifier: Modifier = Modifier,
    obscured: Boolean = false,
    selected: Boolean = false,
    rankingSignal: String? = null,
    onLongPress: (() -> Unit)? = null,
    onSelect: (() -> Unit)? = null,
    onOpenSeries: ((String) -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val accessible = isAccessibilityFontScale()
    val palette = SubjectPalette.fromHue(HomeFacts.workHue(work.fandoms, work.title), tokens.theme)
    val fandoms = remember(work.fandoms) { work.fandoms.map(String::trim).filter(String::isNotEmpty) }
    val groups = remember(work, fandoms) { resultTagGroups(work, fandoms) }
    val expandable = (showsSummary && work.summary.length > 120) || fandoms.size > 1 ||
        groups.any { it.field != SearchSubjectField.FANDOM }
    var expanded by remember(work.id, expandAll) { mutableStateOf(expandAll) }
    val showDetails = expandable && expanded
    val selecting = onSelect != null
    val (bars, chapterLabel) = if (local != null && !obscured) {
        rememberWorkChapterBarState(local)
    } else {
        remember(work.chapters) { ChapterBarModel.layout(work.chapters, progress = null, weights = null, scale = ChapterBarScale.Row) } to null
    }
    val status = resultLocalStatus(local, chapterLabel, savedForLater)

    val expandButton: @Composable () -> Unit = {
        if (expandable && !obscured) {
            IconButton(
                onClick = { expanded = !expanded },
                modifier = Modifier.semantics { stateDescription = if (showDetails) "Expanded" else "Collapsed" }
            ) {
                Icon(
                    if (showDetails) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = if (showDetails) "Show less" else "Show more",
                    tint = tokens.secondaryInk
                )
            }
        }
    }
    val kicker: @Composable (Modifier) -> Unit = { kickerModifier ->
        if (fandoms.isNotEmpty()) {
            Row(
                kickerModifier,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.Top
            ) {
                WorkFandomKicker(
                    fandoms, palette, fandomOpener(!selecting && !obscured, onTagSearch),
                    modifier = Modifier.weight(1f, fill = false), expanded = true, size = 10.sp
                )
                if (fandoms.size > 1) {
                    val label = "Crossover with ${fandoms.drop(1).joinToString(", ")}"
                    Canvas(
                        Modifier.padding(top = 7.dp).size(width = 18.dp, height = 12.dp)
                            .semantics { contentDescription = label }
                    ) {
                        val radius = size.height * 0.42f
                        drawCircle(palette.controlInk, radius, Offset(size.width * 0.36f, center.y), style = Stroke(1.5.dp.toPx()))
                        drawCircle(palette.controlInk, radius, Offset(size.width * 0.64f, center.y), style = Stroke(1.5.dp.toPx()))
                    }
                }
            }
        }
    }

    Column(
        modifier.fillMaxWidth().workCardZoomSource(work.id)
            .then(if (selected) Modifier.background(MaterialTheme.colorScheme.primaryContainer) else Modifier)
            .combinedClickable(onClick = onSelect ?: onOpen, onLongClick = onLongPress)
            .hiddenMatureWorkSemantics(obscured, selecting, selected)
            .clipToBounds()
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            if (onSelect != null) {
                Checkbox(checked = selected, onCheckedChange = { onSelect() })
            }
            Column(
                Modifier.weight(1f)
                    .then(if (obscured) Modifier.blur(16.dp) else Modifier)
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                if (accessible) {
                    kicker(Modifier.fillMaxWidth())
                    if (status != null || expandable) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                status?.let { UpdateMarker(it, maxLines = Int.MAX_VALUE) }
                            }
                            expandButton()
                        }
                    }
                } else if (fandoms.isNotEmpty() || status != null || expandable) {
                    Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                        // Giving the kicker its own column prevents the status from hiding the fandom.
                        Column(Modifier.weight(1f)) { kicker(Modifier) }
                        status?.let { UpdateMarker(it) }
                        expandButton()
                    }
                }
                Text(
                    work.title, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold,
                    color = tokens.primaryInk, maxLines = if (accessible) Int.MAX_VALUE else 2,
                    overflow = TextOverflow.Ellipsis
                )
                Text("by ${work.authorText}", fontSize = 15.sp, color = tokens.secondaryInk)
                HomeStatusTray(
                    rating = work.rating, categories = work.categories, warnings = work.warnings,
                    isComplete = work.isComplete, arrangement = HomeStatusArrangement.Row,
                    tileSize = 22.dp, announces = true, modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                )
                when {
                    obscured -> Unit
                    showDetails -> groups.forEach { group ->
                        WorkDetailTagLinkGroup(group.title, group.tags, group.field, palette, onTagSearch)
                    }
                    else -> AO3ResultTagPreview(groups, palette, onTagSearch)
                }
                if (showsSummary && work.summary.isNotBlank()) {
                    Text(
                        work.summary, fontSize = 15.sp, lineHeight = 20.sp, color = tokens.secondaryInk,
                        maxLines = if (showDetails || accessible) Int.MAX_VALUE else 3, overflow = TextOverflow.Ellipsis
                    )
                }
                work.seriesTitle?.trim()?.takeIf { it.isNotEmpty() }?.let { title ->
                    val url = work.seriesUrl?.takeIf { it.isNotBlank() }
                    Text(
                        "Part ${work.seriesPosition ?: "—"} of $title", fontSize = 13.sp,
                        color = if (!obscured && url != null && onOpenSeries != null) palette.controlInk else tokens.secondaryInk,
                        modifier = if (!obscured && url != null && onOpenSeries != null) {
                            Modifier.clickable(onClickLabel = "open series") { onOpenSeries(url) }
                        } else Modifier
                    )
                }
                AO3ResultStats(work)
                if (rankingSignal != null) Text(rankingSignal, fontSize = 12.sp, color = tokens.secondaryInk)
                if (!bars.isEmpty) WorkChapterBarLine(bars, label = chapterLabel)
            }
        }
        HorizontalDivider(color = tokens.secondaryInk.copy(alpha = 0.18f))
    }
}

internal fun resultLocalStatus(work: SavedWork?, chapterLabel: String?, savedForLater: Boolean): String? = when {
    work == null -> null
    work.isFinished -> "Finished"
    work.isInProgress -> chapterLabel?.takeIf { it.startsWith("Ch ") }
        ?.let { "Reading · $it" } ?: "Reading"
    savedForLater -> "Want to Read"
    work.isQueuedForLater -> "In a queue"
    else -> "In Library"
}

private data class ResultTagGroup(val title: String, val tags: List<String>, val field: SearchSubjectField)

private fun resultTagGroups(work: AO3WorkSummary, fandoms: List<String>): List<ResultTagGroup> {
    val categorized = (fandoms + work.warnings + work.relationships + work.characters)
        .mapTo(mutableSetOf()) { it.trim().lowercase() }
    val additional = work.freeforms.map(String::trim).filter { it.isNotEmpty() && categorized.add(it.lowercase()) }
    return listOf(
        ResultTagGroup("Fandoms", fandoms, SearchSubjectField.FANDOM),
        ResultTagGroup("Warnings", work.warnings, SearchSubjectField.WARNING),
        ResultTagGroup("Relationships", work.relationships, SearchSubjectField.RELATIONSHIP),
        ResultTagGroup("Characters", work.characters, SearchSubjectField.CHARACTER),
        ResultTagGroup("Additional tags", additional, SearchSubjectField.FREEFORM)
    ).filter { it.tags.isNotEmpty() }
}

@Composable
private fun AO3ResultTagPreview(
    groups: List<ResultTagGroup>,
    palette: SubjectPalette,
    onTagSearch: (SearchSubjectField, String) -> Unit
) {
    val tags = groups.filter { it.field != SearchSubjectField.FANDOM && it.field != SearchSubjectField.WARNING }
        .flatMap { group -> group.tags.map { group.field to it } }
    if (tags.isEmpty()) return
    FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        tags.take(3).forEach { (field, name) ->
            SubjectChip(
                name, style = if (field == SearchSubjectField.RELATIONSHIP) SubjectChipStyle.Tinted else SubjectChipStyle.Neutral,
                palette = palette, modifier = Modifier.clickable { onTagSearch(field, name) }
            )
        }
        if (tags.size > 3) SubjectChip("+${tags.size - 3}", palette = palette)
    }
}

private data class ResultStat(val label: String?, val value: String, val spoken: String)

@Composable
private fun AO3ResultStats(work: AO3WorkSummary) {
    val tokens = LocalKudosTokens.current
    val format = NumberFormat.getIntegerInstance()
    fun known(value: Int?) = value ?: if (work.wordCount != null) 0 else null
    fun number(label: String, value: Int?, compact: Boolean = false): ResultStat {
        val formatted = value?.let(format::format)
        val display = if (compact) value?.compactCount() else formatted
        return ResultStat(label, display ?: "—", formatted?.let { "$it ${label.lowercase()}" } ?: "$label unknown")
    }
    val chapters = work.chapters.trim()
    val language = work.language.trim()
    val updated = WorkDetailDates.displayDate(work.updatedDate.trim())
    val cells = listOf(
        number("Words", work.wordCount),
        ResultStat("Ch", chapters.ifEmpty { "—" }, if (chapters.isEmpty()) "Chapters unknown" else "Chapters $chapters"),
        number("Kudos", known(work.kudos)),
        number("Hits", known(work.hits), compact = true),
        number("Comments", known(work.comments)),
        number("Bookmarks", known(work.bookmarks)),
        ResultStat(null, language.ifEmpty { "—" }, if (language.isEmpty()) "Language unknown" else "Language $language"),
        ResultStat(null, updated.ifEmpty { "—" }, if (updated.isEmpty()) "Updated date unknown" else "Updated $updated")
    )
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        cells.chunked(if (isAccessibilityFontScale()) 2 else 4).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { cell ->
                    val text = buildAnnotatedString {
                        if (cell.label != null) {
                            append(cell.label)
                            append(" ")
                        }
                        withStyle(
                            SpanStyle(
                                color = if (cell.label == null) tokens.secondaryInk else tokens.primaryInk,
                                fontWeight = if (cell.label == null) FontWeight.Normal else FontWeight.SemiBold
                            )
                        ) { append(cell.value) }
                    }
                    Box(Modifier.weight(1f).clearAndSetSemantics { contentDescription = cell.spoken }) {
                        Text(text, fontSize = 12.sp, lineHeight = 16.sp, color = tokens.secondaryInk)
                    }
                }
            }
        }
    }
}
