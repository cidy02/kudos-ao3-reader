package io.github.cidy02.kudos.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.heading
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
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonDefaults
import io.github.cidy02.kudos.ui.components.KudosButtonSize
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight

/**
 * The end of a work (iOS `ReaderEndCard`, board 34, T-496). It sits in the reader's bottom
 * chrome in place of the position card and shows and hides with the chrome, so it never moves
 * the page or the saved position.
 *
 * Complete: "The End", the title, "Read in 1 h 20 min over 3 evenings · moved to Finished",
 * Give Kudos, Comment, Bookmark, then "Up next in <queue>" with Start.
 * WIP: "You're caught up" (or "End of this copy"), the title, the latest-chapter line, Subscribe
 * (or Give Kudos once subscribed), Kudos / Subscribed, Comment, Bookmark.
 */
@Composable
fun ReaderEndCard(
    title: String,
    isComplete: Boolean,
    log: ReaderEndOfWorkFacts.ReadingLog,
    modifier: Modifier = Modifier,
    isFinished: Boolean = false,
    showsAO3Actions: Boolean = true,
    kudosGiven: Boolean = false,
    kudosEnabled: Boolean = true,
    isBookmarked: Boolean = false,
    bookmarkEnabled: Boolean = true,
    upNext: ReaderEndOfWorkFacts.UpNext? = null,
    latestChapterLine: String? = null,
    copyBehind: Boolean = false,
    maxHeight: Dp? = null,
    offersSubscribe: Boolean = false,
    isSubscribed: Boolean = false,
    subscribeEnabled: Boolean = true,
    onSubscribe: () -> Unit = {},
    onKudos: () -> Unit = {},
    onComment: () -> Unit = {},
    onBookmark: (() -> Unit)? = null,
    onStartNextWork: ((SavedWork) -> Unit)? = null
) {
    val heading = ReaderEndOfWorkFacts.heading(isComplete, copyBehind)
    ReaderEndCardSurface(
        label = heading,
        maxHeight = maxHeight,
        horizontalPadding = 18.dp,
        modifier = modifier
    ) {
        EndHeader(
            heading = heading,
            title = title,
            latestChapterLine = latestChapterLine,
            subtitle = ReaderEndOfWorkFacts.subtitle(log.durationSeconds, isFinished, log.readingDays)
        )
        val showsSubscribeButton = offersSubscribe && showsAO3Actions && !isSubscribed
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (showsSubscribeButton) {
                KudosButton(
                    onClick = onSubscribe,
                    enabled = subscribeEnabled,
                    size = KudosButtonSize.Confirm,
                    accessibilityLabel = "Subscribe",
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Outlined.Notifications, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.size(8.dp))
                    Text("Subscribe")
                }
            } else if (showsAO3Actions) {
                KudosButton(
                    onClick = onKudos,
                    enabled = kudosEnabled && !kudosGiven,
                    size = KudosButtonSize.Confirm,
                    accessibilityLabel = ReaderEndCopy.kudosButtonTitle(kudosGiven),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(
                        if (kudosGiven) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                        contentDescription = null, modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.size(8.dp))
                    Text(ReaderEndCopy.kudosButtonTitle(kudosGiven))
                }
            }
            if (showsAO3Actions || onBookmark != null) {
                // Three across (Kudos, Comment, Bookmark / Subscribed, Comment, Bookmark) is tighter.
                val threeAcross = offersSubscribe && showsAO3Actions
                ReaderEndActionRow(spacing = if (threeAcross) 8.dp else 10.dp) {
                    if (showsSubscribeButton) {
                        ReaderEndSecondaryButton(
                            title = "Kudos",
                            icon = if (kudosGiven) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                            label = ReaderEndCopy.kudosButtonTitle(kudosGiven),
                            compact = threeAcross,
                            enabled = kudosEnabled && !kudosGiven,
                            selected = kudosGiven,
                            onClick = onKudos,
                            modifier = it
                        )
                    } else if (offersSubscribe && showsAO3Actions && isSubscribed) {
                        ReaderEndSecondaryButton(
                            title = "Subscribed",
                            icon = Icons.Filled.Notifications,
                            label = "Subscribed. Double tap to unsubscribe",
                            compact = threeAcross,
                            enabled = subscribeEnabled,
                            selected = true,
                            onClick = onSubscribe,
                            modifier = it
                        )
                    }
                    if (showsAO3Actions) {
                        ReaderEndSecondaryButton(
                            title = "Comment",
                            icon = Icons.Outlined.ChatBubbleOutline,
                            label = "Comment",
                            compact = threeAcross,
                            onClick = onComment,
                            modifier = it
                        )
                    }
                    if (onBookmark != null) {
                        ReaderEndSecondaryButton(
                            title = ReaderEndCopy.bookmarkButtonTitle(showsAO3Actions, isBookmarked),
                            icon = if (isBookmarked) Icons.Filled.Bookmark else Icons.Outlined.BookmarkBorder,
                            label = ReaderEndCopy.bookmarkAccessibilityLabel(showsAO3Actions, isBookmarked),
                            compact = threeAcross,
                            enabled = bookmarkEnabled,
                            selected = isBookmarked,
                            onClick = onBookmark,
                            modifier = it
                        )
                    }
                }
            }
            if (showsSubscribeButton) {
                Text(
                    ReaderEndCopy.SUBSCRIBE_NOTE,
                    style = KudosType.footnote,
                    color = LocalKudosTokens.current.secondaryInk,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }
        if (upNext != null) {
            HorizontalDivider(color = LocalKudosTokens.current.separator, modifier = Modifier.padding(vertical = 2.dp))
            UpNextBlock(upNext, onStartNextWork)
        }
    }
}

@Composable
private fun EndHeader(heading: String, title: String, latestChapterLine: String?, subtitle: String?) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Text(
            heading,
            // iOS: 30pt semibold serif, scaled relative to Title.
            style = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold, fontSize = 30.sp, lineHeight = 36.sp),
            color = tokens.primaryInk,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() }
        )
        Text(
            title,
            style = KudosType.subheadline.weight(FontWeight.SemiBold),
            color = tokens.primaryInk,
            textAlign = TextAlign.Center,
            maxLines = if (large) Int.MAX_VALUE else 3,
            overflow = TextOverflow.Ellipsis
        )
        latestChapterLine?.let {
            Text(it, style = KudosType.footnote, color = tokens.secondaryInk, textAlign = TextAlign.Center)
        }
        subtitle?.let {
            Text(it, style = KudosType.footnote, color = tokens.secondaryInk, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun UpNextBlock(upNext: ReaderEndOfWorkFacts.UpNext, onStart: ((SavedWork) -> Unit)?) {
    val tokens = LocalKudosTokens.current
    val next = upNext.nextWork
    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        Text(
            "Up next in ${upNext.queueName}",
            style = KudosType.caption1.weight(FontWeight.SemiBold),
            color = tokens.secondaryInk
        )
        // One row at every size so the card stays compact at large text sizes.
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            HomeStatusTray(
                rating = next.rating,
                categories = next.workCategories,
                warnings = next.workWarnings,
                isComplete = next.knownCompletion,
                tileSize = 17.dp,
                announces = true,
                backed = true
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    next.title,
                    style = KudosType.subheadline.weight(FontWeight.SemiBold),
                    color = tokens.primaryInk,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                val meta = ReaderEndOfWorkFacts.nextWorkMeta(next.author, next.wordCount)
                if (meta.isNotEmpty()) {
                    Text(meta, style = KudosType.caption1, color = tokens.secondaryInk, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (onStart != null) {
                Surface(
                    onClick = { onStart(next) },
                    shape = subjectControlShape(),
                    color = KudosButtonDefaults.neutralFill(tokens.theme),
                    contentColor = tokens.accentInk,
                    modifier = Modifier
                        .heightIn(min = 44.dp)
                        .semantics { contentDescription = "Start reading ${next.title}" }
                ) {
                    Box(Modifier.heightIn(min = 36.dp).padding(horizontal = 14.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
                        Text("Start", style = KudosType.subheadline.weight(FontWeight.SemiBold), color = tokens.accentInk,
                            modifier = Modifier.clearAndSetSemantics { })
                    }
                }
            }
        }
    }
}

/**
 * The card both end cards share: the T-484 card corner on the reader's glass, a 480dp reading
 * width, and a height cap past which the content scrolls inside the card so no action is ever
 * off-screen at a large text size (iOS `ReaderContentCappedScroll`).
 */
@Composable
internal fun ReaderEndCardSurface(
    label: String,
    maxHeight: Dp?,
    horizontalPadding: Dp,
    modifier: Modifier = Modifier,
    topPadding: Dp = 20.dp,
    bottomPadding: Dp = 16.dp,
    content: @Composable ColumnScope.() -> Unit
) {
    val tokens = LocalKudosTokens.current
    val shape = SubjectMetrics.cardShape
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier
                .widthIn(max = 480.dp)
                .fillMaxWidth()
                .clip(shape)
                .background(tokens.cardFill.copy(alpha = 0.94f), shape)
                .background(tokens.glassFill(), shape)
                .border(0.5.dp, tokens.glassStroke(), shape)
                // iOS `.accessibilityElement(children: .contain)` + the heading as its label: a
                // group that names itself as it appears, not one more stop that repeats the heading.
                .semantics {
                    isTraversalGroup = true
                    paneTitle = label
                }
                .let { base ->
                    if (maxHeight != null) base.heightIn(max = maxHeight).verticalScroll(rememberScrollState()) else base
                }
                .padding(start = horizontalPadding, end = horizontalPadding, top = topPadding, bottom = bottomPadding),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            content = content
        )
    }
}

/** Side by side at ordinary sizes; stacked at accessibility text sizes (iOS `AnyLayout`). */
@Composable
internal fun ReaderEndActionRow(spacing: Dp, content: @Composable (Modifier) -> Unit) {
    if (isAccessibilityFontScale()) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            content(Modifier.fillMaxWidth())
        }
    } else {
        Row(horizontalArrangement = Arrangement.spacedBy(spacing), modifier = Modifier.fillMaxWidth()) {
            content(Modifier.weight(1f))
        }
    }
}

/**
 * The neutral pill under an end card's filled button (iOS `ReaderEndSecondaryButton`): Comment,
 * Bookmark, Subscribed, Kudos. Shared by both end cards so the two cannot drift.
 */
@Composable
internal fun ReaderEndSecondaryButton(
    title: String,
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
    enabled: Boolean = true,
    selected: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val ink = if (selected) tokens.accentInk else tokens.primaryInk
    val style = if (compact) KudosType.footnote.weight(FontWeight.SemiBold) else KudosType.callout.weight(FontWeight.SemiBold)
    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = subjectControlShape(),
        color = KudosButtonDefaults.neutralFill(tokens.theme),
        contentColor = ink,
        modifier = modifier
            .heightIn(min = 44.dp)
            .alpha(if (enabled) 1f else KudosButtonDefaults.disabledAlpha(tokens.theme))
            .semantics {
                contentDescription = label
                this.selected = selected
            }
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(if (compact) 5.dp else 7.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 10.dp).clearAndSetSemantics { }
        ) {
            Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(if (compact) 17.dp else 18.dp))
            Text(
                title,
                style = style,
                color = ink,
                maxLines = if (large) Int.MAX_VALUE else 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
