package io.github.cidy02.kudos.reader

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Favorite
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
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight

/**
 * The last page of a chapter (iOS `ReaderChapterEndCard`, Reader-ChapterEnd, T-554): the
 * author's end note cut to four lines with More, the next chapter as the one filled button,
 * Comment on this chapter, and Kudos. Swiping on still turns to the next chapter, so nothing
 * here blocks reading.
 *
 * It sits in the reader's bottom chrome (like [ReaderEndCard]) in place of the position card,
 * so it never moves the page or the saved position; it shows and hides with the chrome. Kudos
 * is per work on AO3, so once given the button reads "Kudos Given". With no end note the note
 * card is absent.
 */
@Composable
fun ReaderChapterEndCard(
    chapter: Int,
    nextChapterTitle: String,
    footer: String,
    modifier: Modifier = Modifier,
    /** "About 15 min", or null when the work has no usable per-chapter counts. */
    nextChapterTime: String? = null,
    endNote: String? = null,
    /** Comment and Kudos exist only for a work that has an AO3 page. */
    showsAO3Actions: Boolean = true,
    kudosGiven: Boolean = false,
    kudosEnabled: Boolean = true,
    maxHeight: Dp = 420.dp,
    onNextChapter: () -> Unit = {},
    onComment: () -> Unit = {},
    onKudos: () -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val heading = ReaderChapterEndFacts.heading(chapter)
    ReaderEndCardSurface(
        label = heading,
        maxHeight = maxHeight,
        horizontalPadding = 16.dp,
        topPadding = 14.dp,
        bottomPadding = 14.dp,
        modifier = modifier
    ) {
        HeadingRule(heading)
        if (!endNote.isNullOrEmpty()) NoteCard(endNote)
        NextChapterButton(nextChapterTitle, nextChapterTime, onNextChapter)
        if (showsAO3Actions) {
            ReaderEndActionRow(spacing = 10.dp) {
                ReaderEndSecondaryButton(
                    title = "Comment on Ch $chapter",
                    icon = Icons.Outlined.ChatBubbleOutline,
                    label = "Comment on chapter $chapter",
                    onClick = onComment,
                    modifier = it
                )
                ReaderEndSecondaryButton(
                    title = ReaderEndCopy.kudosButtonTitle(kudosGiven),
                    icon = if (kudosGiven) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                    label = ReaderEndCopy.kudosButtonTitle(kudosGiven),
                    enabled = kudosEnabled && !kudosGiven,
                    selected = kudosGiven,
                    onClick = onKudos,
                    modifier = it
                )
            }
        }
        Text(
            footer,
            style = KudosType.footnote,
            color = tokens.secondaryInk,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun HeadingRule(heading: String) {
    val tokens = LocalKudosTokens.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp)
    ) {
        Box(Modifier.weight(1f).height(0.5.dp).background(tokens.separator))
        Text(
            heading.uppercase(),
            style = KudosType.caption1.weight(FontWeight.SemiBold).copy(letterSpacing = KudosType.caption1.fontSize * 0.066f),
            color = tokens.secondaryInk,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics {
                heading()
                contentDescription = heading
            }
        )
        Box(Modifier.weight(1f).height(0.5.dp).background(tokens.separator))
    }
}

@Composable
private fun NoteCard(note: String) {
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
            maxLines = if (expanded) Int.MAX_VALUE else 4,
            overflow = TextOverflow.Ellipsis,
            // Judged only while collapsed; once expanded the button stays so Less is reachable.
            onTextLayout = { layout -> if (!expanded) truncated = layout.hasVisualOverflow },
            modifier = Modifier.fillMaxWidth()
        )
        if (truncated) {
            val action = if (expanded) "Show less of the author's note" else "Show all of the author's note"
            Surface(
                onClick = { expanded = !expanded },
                color = androidx.compose.ui.graphics.Color.Transparent,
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

@Composable
private fun NextChapterButton(title: String, time: String?, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val label = SubjectPalette.label(tokens.accent)
    val spoken = listOfNotNull(title, time).joinToString(", ")
    val goNext = onClick
    Surface(
        onClick = onClick,
        shape = subjectControlShape(),
        color = tokens.accent,
        contentColor = label,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .semantics {
                contentDescription = spoken
                onClick(label = "Goes to the next chapter") { goNext(); true }
            }
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 10.dp).clearAndSetSemantics { }
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(
                    title,
                    style = KudosType.headline,
                    color = label,
                    maxLines = if (isAccessibilityFontScale()) Int.MAX_VALUE else 1,
                    overflow = TextOverflow.Ellipsis
                )
                time?.let { Text(it, style = KudosType.footnote, color = label.copy(alpha = 0.86f)) }
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = label, modifier = Modifier.size(20.dp))
        }
    }
}
