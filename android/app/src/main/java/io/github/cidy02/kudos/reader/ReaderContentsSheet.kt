package io.github.cidy02.kudos.reader

import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.BorderColor
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SwipeAction
import io.github.cidy02.kudos.ui.subject.SwipeActionRow
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import kotlin.math.roundToInt

/** The Contents sheet's segments (iOS `ReaderContentsSegment`). */
enum class ReaderContentsSegment(val title: String) {
    CHAPTERS("Contents"),
    BOOKMARKS("Bookmarks"),
    NOTES("Highlights")
}

/** Copy for the Contents sheet, ported from iOS `ReaderContentsLabels`. */
object ReaderContentsLabels {
    data class ChapterRowPresentation(
        val number: String,
        val isCurrent: Boolean,
        val state: String,
        val accessibilityLabel: String
    )

    /** "Bookmarks · 3"; Contents, and an empty list, carry no count. */
    fun segmentTitle(segment: ReaderContentsSegment, count: Int): String =
        if (segment == ReaderContentsSegment.CHAPTERS || count <= 0) segment.title else "${segment.title} · $count"

    /** "22% of the work · about 4 hr 10 min left", or the percent alone with no honest estimate. */
    fun progress(percent: Int, remainingPositions: Int?): String {
        val place = "$percent% of the work"
        // Under half a minute rounds to "0 min": say nothing rather than "about 0 min left".
        if (remainingPositions == null || ReaderTimeEstimate.minutesForPositions(remainingPositions) <= 0) return place
        return "$place · about ${ReaderTimeEstimate.workRemainingLabel(remainingPositions)}"
    }

    fun chapterRow(
        section: ReaderSection,
        currentSpineIndex: Int?,
        currentChapterProgression: Double?,
        storyChapterWords: List<Int>?
    ): ChapterRowPresentation {
        val isCurrent = currentSpineIndex != null && section.spineIndex == currentSpineIndex
        val storyIndex = section.storyChapterIndex
        val number = if (section.kind == ReaderSectionKind.CHAPTER && storyIndex != null) "$storyIndex" else ""
        val state = when {
            isCurrent -> {
                val percent = currentChapterProgression?.takeIf { it.isFinite() }
                    ?.let { (it * 100).roundToInt().coerceIn(0, 100) } ?: 0
                "$percent% · reading"
            }
            currentSpineIndex == null -> ""
            section.spineIndex < currentSpineIndex -> if (section.kind == ReaderSectionKind.CHAPTER) "read" else ""
            else -> {
                val words = storyIndex?.takeIf { section.kind == ReaderSectionKind.CHAPTER }
                    ?.let { storyChapterWords?.getOrNull(it - 1) }
                if (words != null && words > 0) {
                    val minutes = maxOf(1, (words / ReaderTimeEstimate.READING_WORDS_PER_MINUTE).roundToInt())
                    ReaderTimeEstimate.durationLabel(minutes)
                } else ""
            }
        }
        val accessibilityLabel = buildList {
            if (number.isNotEmpty()) add(number)
            add(section.title)
            if (state.isNotEmpty()) add(state)
        }.joinToString(", ")
        return ChapterRowPresentation(number, isCurrent, state, accessibilityLabel)
    }
}

/**
 * Contents sheet matching iOS `ReaderContentsSheet.swift`:
 * Segmented control for Contents, Bookmarks, and Highlights.
 * Highlights display with a quote bar in their saved highlight swatch color.
 *
 * Chapter rows are the reader's [ReaderSection]s, as on iOS: story chapters are numbered,
 * the current one is tinted and says how far into it the reader is, earlier chapters say
 * "read" and later ones how long they take. `.other` sections are not listed.
 */
@Composable
fun ReaderContentsSheet(
    sections: List<ReaderSection>,
    bookmarks: List<ReadingAnnotation>,
    highlights: List<ReadingAnnotation>,
    initialTab: Int = 0,
    onSelectSection: (ReaderSection) -> Unit,
    onSelectAnnotation: (ReadingAnnotation) -> Unit,
    onDeleteAnnotation: (ReadingAnnotation) -> Unit,
    onBookmarkSection: ((ReaderSection) -> Unit)? = null,
    onAddNoteToSection: ((ReaderSection) -> Unit)? = null,
    modifier: Modifier = Modifier,
    /** Closes the sheet: the tick its sibling sheets have beside their titles. */
    onDone: (() -> Unit)? = null,
    /**
     * Where in the work a chapter starts, as a whole percent (iOS `chapterStartPercent`). As on
     * iOS it is only the readiness signal for Bookmark and Add Note: both anchor to the
     * chapter's first position, which arrives after the section list does.
     */
    startPercent: (ReaderSection) -> Int? = { null },
    /** The sheet's title: the work's, as iOS's navigation title. */
    title: String = "Contents",
    /** The reader's live spine item (iOS `currentSpineIndex ?? work.lastSpineIndex`). */
    currentSpineIndex: Int? = null,
    /** How far into the current chapter the reader is, 0…1. */
    currentChapterProgression: Double? = null,
    /** Story chapters' word counts, in reading order (iOS `chapterLengths?.words`). */
    storyChapterWords: List<Int>? = null,
    /** "x% of the work · about N min left" under the segments, when the place is known. */
    progressLabel: String? = null
) {
    val tokens = LocalKudosTokens.current
    var selectedTab by remember { mutableIntStateOf(initialTab.coerceIn(0, 2)) }
    val segments = ReaderContentsSegment.entries
    fun count(segment: ReaderContentsSegment) = when (segment) {
        ReaderContentsSegment.CHAPTERS -> 0
        ReaderContentsSegment.BOOKMARKS -> bookmarks.size
        ReaderContentsSegment.NOTES -> highlights.size
    }
    // `.other` sections have no heading of their own and aren't part of the story (iOS).
    val rows = remember(sections) { sections.filter { it.kind != ReaderSectionKind.OTHER } }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(bottom = 16.dp)
    ) {
        // A title and Done, as this reader's other sheets (Find in Work, Display & Themes) and
        // as iOS. This one opened on a bare row of tabs.
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(title.ifBlank { "Contents" }, color = tokens.primaryInk, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            if (onDone != null) {
                ToolbarCircleButton(onClick = onDone, accessibilityName = "Done") {
                    Icon(Icons.Filled.Check, contentDescription = null, tint = tokens.accentInk)
                }
            }
        }
        // The app's segmented control, as iOS draws it and as every other choice of this kind
        // in the app. It was Material's row of tabs, on a strip of another colour.
        SubjectSegmentedControl(
            options = segments.indices.toList(),
            selected = selectedTab,
            onSelect = { selectedTab = it },
            title = { ReaderContentsLabels.segmentTitle(segments[it], count(segments[it])) },
            contentDescription = "Contents sections",
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
        )
        if (progressLabel != null) {
            Text(
                progressLabel,
                style = MaterialTheme.typography.bodySmall,
                color = tokens.secondaryInk,
                modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 12.dp)
            )
        }

        when (selectedTab) {
            0 -> {
                // Chapters
                if (rows.isEmpty()) {
                    SheetEmptyState(
                        icon = Icons.Filled.Bookmark,
                        title = "No Chapters",
                        message = "No chapters available."
                    )
                } else {
                    LazyColumn(
                        contentPadding = PaddingValues(bottom = 16.dp)
                    ) {
                        itemsIndexed(rows, key = { _, section -> section.spineIndex }) { index, section ->
                            val presentation = ReaderContentsLabels.chapterRow(
                                section, currentSpineIndex, currentChapterProgression, storyChapterWords
                            )
                            val ready = startPercent(section) != null
                            val actions = buildList {
                                add(SwipeAction("Go", Icons.AutoMirrored.Filled.ArrowForward, tokens.scopePalette.tint) {
                                    onSelectSection(section)
                                })
                                if (ready) {
                                    if (onBookmarkSection != null) add(SwipeAction("Bookmark", Icons.Filled.Bookmark, Color(0xFFFF9500)) {
                                        onBookmarkSection(section)
                                    })
                                    if (onAddNoteToSection != null) add(SwipeAction("Add Note", Icons.Filled.BorderColor, Color.Gray) {
                                        onAddNoteToSection(section)
                                    })
                                }
                            }
                            SwipeActionRow(leading = emptyList(), trailing = actions) {
                                ChapterRow(
                                    section = section,
                                    presentation = presentation,
                                    actions = actions,
                                    onSelect = { onSelectSection(section) }
                                )
                            }
                            if (index < rows.lastIndex) HorizontalDivider(Modifier.testTag("Contents separator").padding(start = 20.dp), thickness = 0.5.dp, color = tokens.separator)
                        }
                    }
                }
            }
            1 -> {
                // Bookmarks
                if (bookmarks.isEmpty()) {
                    SheetEmptyState(
                        icon = Icons.Filled.Bookmark,
                        title = "No Bookmarks Yet",
                        message = "Bookmarks you add while reading will appear here."
                    )
                } else {
                    LazyColumn(
                        contentPadding = PaddingValues(bottom = 16.dp)
                    ) {
                        items(bookmarks, key = { it.id }) { annotation ->
                            BookmarkRow(
                                annotation = annotation,
                                onSelect = { onSelectAnnotation(annotation) },
                                onDelete = { onDeleteAnnotation(annotation) }
                            )
                        }
                    }
                }
            }
            2 -> {
                // Highlights
                if (highlights.isEmpty()) {
                    SheetEmptyState(
                        icon = Icons.Filled.BorderColor,
                        title = "No Highlights Yet",
                        message = "Highlights and notes you add while reading will appear here. Swipe a row to delete, or tap to edit."
                    )
                } else {
                    LazyColumn(
                        contentPadding = PaddingValues(bottom = 16.dp)
                    ) {
                        items(highlights, key = { it.id }) { annotation ->
                            HighlightRow(
                                annotation = annotation,
                                onSelect = { onSelectAnnotation(annotation) },
                                onDelete = { onDeleteAnnotation(annotation) }
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * One Contents row (iOS `chapterRowContent`): a number column, the title (semibold in the
 * accent ink on the current chapter) and the state on the trailing edge. At an accessibility
 * text size the state moves under the title. TalkBack hears the one combined label.
 */
@Composable
private fun ChapterRow(
    section: ReaderSection,
    presentation: ReaderContentsLabels.ChapterRowPresentation,
    actions: List<SwipeAction>,
    onSelect: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val fill = if (presentation.isCurrent) tokens.accent.copy(alpha = 0.08f).compositeOver(tokens.background)
        else tokens.background
    val numberStyle = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
    val titleStyle = MaterialTheme.typography.bodyLarge.copy(
        fontWeight = if (presentation.isCurrent) FontWeight.SemiBold else FontWeight.Normal
    )
    val titleColor = if (presentation.isCurrent) tokens.accentInk else tokens.primaryInk
    val stateStyle = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum")
    val rowModifier = Modifier
        .fillMaxWidth()
        .background(fill)
        .clickable(onClick = onSelect)
        // One spoken label, as iOS's `.accessibilityElement(children: .ignore)`. TalkBack can't
        // swipe a row open: the same actions are in its actions menu, as iOS's swipe actions
        // are in VoiceOver's rotor.
        .clearAndSetSemantics {
            contentDescription = presentation.accessibilityLabel
            role = Role.Button
            onClick { onSelect(); true }
            customActions = actions.map { CustomAccessibilityAction(it.label) { it.onClick(); true } }
        }
    if (large) {
        Column(
            modifier = rowModifier.padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (presentation.number.isNotEmpty()) {
                    Text(presentation.number, style = numberStyle, color = tokens.secondaryInk,
                        modifier = Modifier.alignByBaseline())
                }
                Text(section.title, style = titleStyle, color = titleColor, maxLines = 5,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.alignByBaseline())
            }
            if (presentation.state.isNotEmpty()) {
                Text(presentation.state, style = stateStyle, color = tokens.secondaryInk)
            }
        }
    } else {
        Row(
            modifier = rowModifier.padding(horizontal = 20.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(presentation.number, style = numberStyle, color = tokens.secondaryInk,
                modifier = Modifier.widthIn(min = 26.dp).alignByBaseline())
            Text(section.title, style = titleStyle, color = titleColor, maxLines = 2,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).alignByBaseline())
            if (presentation.state.isNotEmpty()) {
                Text(presentation.state, style = stateStyle, color = tokens.secondaryInk,
                    modifier = Modifier.padding(start = 8.dp).alignByBaseline())
            }
        }
    }
}

@Composable
private fun BookmarkRow(
    annotation: ReadingAnnotation,
    onSelect: () -> Unit,
    onDelete: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val title = annotation.chapterTitle.ifBlank { "In this work" }
    val percent = (annotation.progression * 100).roundToInt()

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onSelect)
            .padding(horizontal = 20.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(title, modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge,
                    color = tokens.primaryInk, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text("$percent%", style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace, color = tokens.secondaryInk)
            }
            if (annotation.selectedText.isNotBlank()) Text(annotation.selectedText,
                style = MaterialTheme.typography.bodyMedium, color = tokens.primaryInk, maxLines = 3,
                overflow = TextOverflow.Ellipsis)
            if (annotation.note.isNotBlank()) Text(annotation.note,
                style = MaterialTheme.typography.bodySmall, color = tokens.secondaryInk, maxLines = 3,
                overflow = TextOverflow.Ellipsis)
        }
        TextButton(onClick = onDelete) {
            Text("Delete", color = MaterialTheme.colorScheme.error)
        }
    }
}

@Composable
private fun HighlightRow(
    annotation: ReadingAnnotation,
    onSelect: () -> Unit,
    onDelete: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val title = annotation.chapterTitle.ifBlank { "In this work" }
    val percent = (annotation.progression * 100).roundToInt()
    val swatchColor = ReadingAnnotationColor.displayColor(annotation.colorRaw)

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onSelect)
            .padding(horizontal = 20.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.Top
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            // Chapter title caption + progress
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.labelMedium,
                    color = tokens.secondaryInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "$percent%",
                    style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace,
                    color = tokens.secondaryInk
                )
            }

            // Quoted text with highlight color quote bar
            if (annotation.selectedText.isNotBlank()) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(28.dp)
                            .clip(RoundedCornerShape(1.5.dp))
                            .background(swatchColor)
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = annotation.selectedText,
                        style = MaterialTheme.typography.bodyMedium,
                        color = tokens.primaryInk,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            // User note if present
            if (annotation.note.isNotBlank()) {
                Text(
                    text = annotation.note,
                    style = MaterialTheme.typography.bodySmall,
                    color = tokens.secondaryInk,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }

        IconButton(onClick = onDelete) {
            Icon(
                imageVector = Icons.Filled.Delete,
                contentDescription = "Delete",
                tint = tokens.secondaryInk,
                modifier = Modifier.size(20.dp)
            )
        }
    }
}

@Composable
private fun SheetEmptyState(
    icon: ImageVector,
    title: String,
    message: String
) {
    val tokens = LocalKudosTokens.current

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 32.dp, vertical = 40.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tokens.secondaryInk,
            modifier = Modifier.size(44.dp)
        )
        Text(
            text = title,
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.SemiBold,
            color = tokens.primaryInk,
            textAlign = TextAlign.Center
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = tokens.secondaryInk,
            textAlign = TextAlign.Center
        )
    }
}
