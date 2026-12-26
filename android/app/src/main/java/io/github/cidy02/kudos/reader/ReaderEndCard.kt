package io.github.cidy02.kudos.reader

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.components.KudosButtonDefaults
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight

/**
 * READ-18 (iOS `ReaderEndCard`, iOS body, T-END1): one native card for all three stops: the end
 * of a chapter, The End, and caught up. The reader's end panel ([ReaderEndPanel]) supplies the
 * glass, the drag handle and the merged controls around it.
 *
 * Top to bottom: the work's title (not at a chapter's end), the heading, one facts line (the
 * chapter footer, the latest-chapter line, or the reading log's subtitle), the chapter's author
 * note, the reactions (Kudos, Comment, Bookmark) and one filled button that goes on: the next
 * chapter, Subscribe, or the next work in a queue.
 */
@Composable
fun ReaderEndCard(
    title: String,
    log: ReaderEndOfWorkFacts.ReadingLog,
    modifier: Modifier = Modifier,
    isComplete: Boolean = true,
    isFinished: Boolean = false,
    /** Kudos and Comment exist only for a work that has an AO3 page. */
    showsAO3Actions: Boolean = true,
    kudosGiven: Boolean = false,
    kudosEnabled: Boolean = true,
    isBookmarked: Boolean = false,
    bookmarkEnabled: Boolean = true,
    upNext: ReaderEndOfWorkFacts.UpNext? = null,
    latestChapterLine: String? = null,
    copyBehind: Boolean = false,
    offersSubscribe: Boolean = false,
    isSubscribed: Boolean = false,
    subscribeEnabled: Boolean = true,
    onSubscribe: () -> Unit = {},
    onKudos: () -> Unit = {},
    onComment: () -> Unit = {},
    onBookmark: (() -> Unit)? = null,
    onStartNextWork: ((SavedWork) -> Unit)? = null,
    chapter: ReaderEndCardChapter? = null,
    onNextChapter: (Int) -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val boundary = chapter?.let { ReaderEndState.Boundary.Chapter(it.end) } ?: ReaderEndState.Boundary.Publication
    val kind = boundary.kind(isComplete, copyBehind)
    val facts = chapter?.facts ?: latestChapterLine
        ?: ReaderEndOfWorkFacts.subtitle(log.durationSeconds, isFinished, log.readingDays)
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            if (chapter == null) {
                Text(
                    title,
                    style = KudosType.subheadline.weight(FontWeight.SemiBold),
                    color = tokens.secondaryInk,
                    textAlign = TextAlign.Center,
                    maxLines = if (large) Int.MAX_VALUE else 3,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Text(
                kind.heading,
                // iOS: 30pt semibold serif, scaled relative to Title.
                style = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold, fontSize = 30.sp, lineHeight = 36.sp),
                color = tokens.primaryInk,
                textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() }
            )
            facts?.let {
                Text(it, style = KudosType.footnote, color = tokens.secondaryInk, textAlign = TextAlign.Center)
            }
        }
        chapter?.note?.let { ReaderChapterEndNote(it) }
        if (showsAO3Actions || onBookmark != null) {
            ReaderEndActionRow(spacing = 8.dp) { cell ->
                if (showsAO3Actions) {
                    ReaderEndSecondaryButton(
                        title = if (kudosGiven) ReaderEndCopy.kudosButtonTitle(true) else "Kudos",
                        icon = if (kudosGiven) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                        label = ReaderEndCopy.kudosButtonTitle(kudosGiven),
                        enabled = kudosEnabled && !kudosGiven,
                        selected = kudosGiven,
                        onClick = onKudos,
                        modifier = cell
                    )
                    ReaderEndSecondaryButton(
                        title = "Comment",
                        icon = Icons.Outlined.ChatBubbleOutline,
                        label = chapter?.let { "Comment on chapter ${it.end.storyChapter}" } ?: "Comment",
                        onClick = onComment,
                        modifier = cell
                    )
                }
                if (onBookmark != null) {
                    ReaderEndSecondaryButton(
                        title = ReaderEndCopy.bookmarkButtonTitle(showsAO3Actions, isBookmarked),
                        icon = if (isBookmarked) Icons.Filled.Bookmark else Icons.Outlined.BookmarkBorder,
                        label = ReaderEndCopy.bookmarkAccessibilityLabel(showsAO3Actions, isBookmarked),
                        enabled = bookmarkEnabled,
                        selected = isBookmarked,
                        onClick = onBookmark,
                        modifier = cell
                    )
                }
            }
        }
        when (val target = kind.target(
            hasQueue = upNext != null,
            canSubscribe = offersSubscribe && showsAO3Actions,
            subscribed = isSubscribed
        )) {
            is ReaderEndState.Kind.Target.NextChapter -> if (chapter != null) {
                ReaderEndGoOn(
                    title = chapter.nextTitle,
                    detail = chapter.nextTime ?: "Next chapter",
                    actionLabel = "Goes to the next chapter",
                    onClick = { onNextChapter(target.spineIndex) }
                )
            }
            ReaderEndState.Kind.Target.Subscribe -> ReaderEndGoOn(
                title = "Subscribe",
                detail = "New chapters appear on Home.",
                enabled = subscribeEnabled,
                onClick = onSubscribe
            )
            ReaderEndState.Kind.Target.Queue -> if (upNext != null && onStartNextWork != null) {
                val next = upNext.nextWork
                ReaderEndGoOn(
                    title = next.title,
                    detail = ReaderEndOfWorkFacts.nextWorkMeta(next.author, next.wordCount),
                    queue = upNext.queueName,
                    work = next,
                    actionLabel = "Starts the next work",
                    onClick = { onStartNextWork(next) }
                )
            }
            null -> Unit
        }
    }
}

/** iOS `ReaderEndCard.Chapter`: what only a chapter's end shows. */
data class ReaderEndCardChapter(
    val end: ReaderChapterEndFacts.ChapterEnd,
    /** "Chapter 7 of 20 · 12 posted". */
    val facts: String,
    val nextTitle: String,
    val nextTime: String?,
    val note: String?
)

/** iOS `goOn`: the card's one filled button. */
@Composable
private fun ReaderEndGoOn(
    title: String,
    detail: String,
    onClick: () -> Unit,
    queue: String? = null,
    work: SavedWork? = null,
    enabled: Boolean = true,
    actionLabel: String? = null
) {
    val tokens = LocalKudosTokens.current
    val label = SubjectPalette.label(tokens.accent)
    val large = isAccessibilityFontScale()
    val spoken = listOfNotNull(queue?.let { "Up next in $it" }, title, detail.ifEmpty { null }).joinToString(", ")
    val go = onClick
    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = subjectControlShape(),
        color = tokens.accent,
        contentColor = label,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .alpha(if (enabled) 1f else KudosButtonDefaults.disabledAlpha(tokens.theme))
            .semantics {
                contentDescription = spoken
                if (actionLabel != null) onClick(label = actionLabel) { go(); true }
            }
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp).clearAndSetSemantics { }
        ) {
            if (work != null) {
                HomeStatusTray(
                    rating = work.rating,
                    categories = work.workCategories,
                    warnings = work.workWarnings,
                    isComplete = work.knownCompletion,
                    tileSize = 17.dp,
                    announces = false,
                    backed = true
                )
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                queue?.let { Text("Up next in $it", style = KudosType.caption1.weight(FontWeight.SemiBold), color = label) }
                Text(
                    title,
                    style = KudosType.headline,
                    color = label,
                    maxLines = if (large) Int.MAX_VALUE else 3,
                    overflow = TextOverflow.Ellipsis
                )
                if (detail.isNotEmpty()) Text(detail, style = KudosType.footnote, color = label)
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = label, modifier = Modifier.size(20.dp))
        }
    }
}

/**
 * iOS `ReaderChapterEndNote`: the author's end note, three lines with More / Less. It expands inside
 * the panel's own scroll.
 */
@Composable
internal fun ReaderChapterEndNote(note: String) {
    val tokens = LocalKudosTokens.current
    var expanded by remember(note) { mutableStateOf(false) }
    var truncated by remember(note) { mutableStateOf(false) }
    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .background(tokens.primaryInk.copy(alpha = 0.05f), RoundedCornerShape(16.dp))
            .padding(14.dp)
            .animateContentSize()
    ) {
        Text(ReaderEndCopy.AUTHOR_NOTE_HEADING, style = KudosType.footnote.weight(FontWeight.SemiBold), color = tokens.secondaryInk)
        Text(
            note,
            style = KudosType.subheadline,
            color = tokens.primaryInk,
            maxLines = if (expanded) Int.MAX_VALUE else 3,
            overflow = TextOverflow.Ellipsis,
            // Judged only while collapsed; once expanded the button stays so Less is reachable.
            onTextLayout = { layout -> if (!expanded) truncated = layout.hasVisualOverflow },
            modifier = Modifier.fillMaxWidth()
        )
        if (truncated) {
            val action = if (expanded) "Show less of the author's note" else "Show all of the author's note"
            Surface(
                onClick = { expanded = !expanded },
                color = Color.Transparent,
                contentColor = tokens.accentInk,
                modifier = Modifier.heightIn(min = 44.dp).semantics { contentDescription = action }
            ) {
                Box(Modifier.heightIn(min = 28.dp), contentAlignment = Alignment.CenterStart) {
                    Text(
                        if (expanded) "Less" else "More",
                        style = KudosType.subheadline.weight(FontWeight.SemiBold),
                        color = tokens.accentInk,
                        modifier = Modifier.clearAndSetSemantics { }
                    )
                }
            }
        }
    }
}

/** Equal tiles side by side at ordinary sizes; stacked at accessibility text sizes (iOS `AnyLayout`). */
@Composable
internal fun ReaderEndActionRow(spacing: Dp, content: @Composable (Modifier) -> Unit) {
    if (isAccessibilityFontScale()) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            content(Modifier.fillMaxWidth())
        }
    } else {
        Row(
            horizontalArrangement = Arrangement.spacedBy(spacing),
            modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Min)
        ) {
            content(Modifier.weight(1f).fillMaxHeight())
        }
    }
}

/**
 * iOS `ReaderEndSecondaryButton` (iPhone body): equal reaction tiles, the icon over the title in
 * the accent ink on a faint fill; at accessibility sizes a full-width row with the icon beside it.
 */
@Composable
internal fun ReaderEndSecondaryButton(
    title: String,
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    selected: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val ink = tokens.accentInk
    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(16.dp),
        color = tokens.primaryInk.copy(alpha = 0.07f),
        contentColor = ink,
        modifier = modifier
            .heightIn(min = 44.dp)
            .alpha(if (enabled) 1f else KudosButtonDefaults.disabledAlpha(tokens.theme))
            .semantics {
                contentDescription = label
                this.selected = selected
            }
    ) {
        if (large) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(horizontal = 3.dp, vertical = 10.dp).clearAndSetSemantics { }
            ) {
                Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(20.dp))
                Text(title, style = KudosType.footnote.weight(FontWeight.SemiBold), color = ink, textAlign = TextAlign.Center)
            }
        } else {
            Column(
                verticalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier.padding(horizontal = 3.dp, vertical = 10.dp).clearAndSetSemantics { }
            ) {
                Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(20.dp))
                Text(title, style = KudosType.footnote.weight(FontWeight.SemiBold), color = ink, textAlign = TextAlign.Center)
            }
        }
    }
}
