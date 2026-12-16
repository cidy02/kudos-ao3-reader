package io.github.cidy02.kudos.ui.subject

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.bold
import io.github.cidy02.kudos.ui.theme.monospacedDigit
import java.text.BreakIterator
import kotlin.math.max

/**
 * Pure scroll-collapse geometry for a subject page (work, fandom, collection, queue, author or
 * challenge) that opens with its own heading under the top bar and shrinks that heading into the
 * bar's title on scroll (iOS `SubjectHeadingScrollCollapse`, UIComponents/SubjectScreen.swift).
 * Offsets are in dp, which is iOS's points.
 */
object SubjectHeadingScrollCollapse {
    /** Scroll offset at which the bar's title becomes visible. */
    const val SHOW_INLINE_THRESHOLD = 44f

    /** Offset at or below which the bar's title hides again; the gap stops a flicker at rest. */
    const val HIDE_INLINE_THRESHOLD = 28f

    /** Beyond this the heading has cleared the bar, so the offset stops changing. */
    const val MAX_TRACKED_OFFSET = 60f

    /** Pins overscroll to 0 and stops at [MAX_TRACKED_OFFSET], rounded half to even as iOS rounds. */
    fun clampedOffset(rawOffset: Float): Float =
        Math.rint(rawOffset.coerceIn(0f, MAX_TRACKED_OFFSET).toDouble()).toFloat()

    /** Hysteresis: shows at 44, hides at 28, and keeps its last answer in between. */
    fun showsInlineTitle(scrollOffset: Float, previouslyVisible: Boolean): Boolean = when {
        scrollOffset >= SHOW_INLINE_THRESHOLD -> true
        scrollOffset <= HIDE_INLINE_THRESHOLD -> false
        else -> previouslyVisible
    }

    /** Shrinks the heading from 1 to 0.92 as it enters the bar. */
    fun headingScale(scrollOffset: Float): Float {
        val progress = (scrollOffset / SHOW_INLINE_THRESHOLD).coerceIn(0f, 1f)
        return 1f - 0.08f * progress
    }

    /** Fades the heading out between 12 and 50 as the bar's title takes over. */
    fun headingOpacity(scrollOffset: Float): Float {
        val start = 12f
        val end = SHOW_INLINE_THRESHOLD + 6f
        val progress = ((scrollOffset - start) / (end - start)).coerceIn(0f, 1f)
        return 1f - progress
    }
}

/**
 * The clamped scroll offset (dp) an own-heading page publishes so its [SubjectPageHeading] shrinks
 * into the bar (iOS `subjectHeadingScrollOffset`). 0, the default, leaves the heading at rest.
 */
val LocalSubjectHeadingScrollOffset = compositionLocalOf { 0f }

/** A lazy list's offset for [LocalSubjectHeadingScrollOffset]: past the first item it is the maximum. */
@Composable
fun rememberSubjectHeadingScrollOffset(state: LazyListState): Float {
    val density = LocalDensity.current
    val offset by remember(state, density) {
        derivedStateOf {
            if (state.firstVisibleItemIndex > 0) {
                SubjectHeadingScrollCollapse.MAX_TRACKED_OFFSET
            } else {
                SubjectHeadingScrollCollapse.clampedOffset(with(density) { state.firstVisibleItemScrollOffset.toDp().value })
            }
        }
    }
    return offset
}

/** A scrolling column's offset for [LocalSubjectHeadingScrollOffset]. */
@Composable
fun rememberSubjectHeadingScrollOffset(state: ScrollState): Float {
    val density = LocalDensity.current
    val offset by remember(state, density) {
        derivedStateOf { SubjectHeadingScrollCollapse.clampedOffset(with(density) { state.value.toDp().value }) }
    }
    return offset
}

/**
 * Shrinks and fades a page's own heading as it enters the bar (iOS `subjectOwnHeadingScrollEffect`).
 * With Android's "Remove animations" on, it fades without shrinking, as iOS does under Reduce Motion.
 */
@Composable
fun Modifier.subjectOwnHeadingScrollEffect(): Modifier {
    val offset = LocalSubjectHeadingScrollOffset.current
    val scales = systemAnimationsEnabled()
    if (offset <= 0f) return this
    val scale = if (scales) SubjectHeadingScrollCollapse.headingScale(offset) else 1f
    val alpha = SubjectHeadingScrollCollapse.headingOpacity(offset)
    return graphicsLayer {
        scaleX = scale
        scaleY = scale
        this.alpha = alpha
        transformOrigin = TransformOrigin(0f, 0f)
    }
}

/** [SubjectPageHeading]'s two title sizes (iOS `SubjectPageHeading.Size`). */
enum class SubjectPageHeadingSize {
    /** Large Title, bold (34): the heading stands alone. */
    Standalone,

    /** Title 1, bold (28): artwork or an avatar sits beside it, or a condensed Work Detail. */
    BesideArtwork
}

/**
 * In-page heading for a subject page (iOS `SubjectPageHeading`, T-481), the replacement for
 * [SubjectHeaderBlock]: no caps kicker over every title, only a work's page passes [fandomKicker]
 * (its fandom label and a short 16×2.5 rule, rule I-18). Another subject may name its kind with a
 * plain [overline] ("Gift exchange"). The title is Large Title or Title 1, bold, and wraps; a title
 * of one word stays on one line and shrinks to 60 %. [subtitle] and [trailing] share a line when
 * they fit, with a dot between them, and stack when they do not (iOS `ViewThatFits`).
 *
 * It shrinks into the bar with [LocalSubjectHeadingScrollOffset]; the bar's own title is the
 * screen's ([SubjectHeadingScrollCollapse.showsInlineTitle]).
 */
@Composable
fun SubjectPageHeading(
    title: String,
    modifier: Modifier = Modifier,
    fandomKicker: String? = null,
    fandomExtraCount: Int = 0,
    onFandomTap: (() -> Unit)? = null,
    overline: String? = null,
    subtitle: String? = null,
    palette: SubjectPalette? = null,
    size: SubjectPageHeadingSize = SubjectPageHeadingSize.Standalone,
    gutter: Dp = SubjectMetrics.gutter,
    trailing: (@Composable () -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    Column(
        modifier.fillMaxWidth().padding(horizontal = gutter),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (!fandomKicker.isNullOrEmpty() && palette != null) {
            val oneWord = fandomKicker.none { it.isWhitespace() }
            SubjectKicker(
                text = fandomKicker,
                palette = palette,
                trailingCount = fandomExtraCount,
                size = 13.sp,
                ruleWidth = 16.dp,
                ruleSpacing = 6.dp,
                // A one-word name has nowhere to break but its middle: one line, iOS shrinks it.
                maxLines = if (oneWord) 1 else if (accessibility) 3 else 2,
                modifier = if (onFandomTap != null) {
                    Modifier.clickable(onClickLabel = "Search this fandom on AO3", onClick = onFandomTap)
                } else {
                    Modifier
                }
            )
        } else if (!overline.isNullOrBlank()) {
            Text(overline, style = KudosType.footnote, color = tokens.secondaryInk)
        }

        val isOneWord = title.none { it.isWhitespace() }
        val titleStyle = when (size) {
            SubjectPageHeadingSize.Standalone -> KudosType.largeTitle
            SubjectPageHeadingSize.BesideArtwork -> KudosType.title1
        }.bold().monospacedDigit()
        Text(
            text = title,
            color = tokens.primaryInk,
            style = titleStyle,
            maxLines = if (isOneWord) 1 else Int.MAX_VALUE,
            overflow = if (isOneWord) TextOverflow.Ellipsis else TextOverflow.Clip,
            // iOS's minimumScaleFactor 0.6 for one word. Auto-size counts up from the minimum in
            // 0.25sp steps, so the minimum is a whole number of steps below the maximum.
            autoSize = if (isOneWord) {
                TextAutoSize.StepBased(
                    minFontSize = oneWordMinimum(titleStyle.fontSize.value).sp,
                    maxFontSize = titleStyle.fontSize
                )
            } else {
                null
            },
            modifier = Modifier.semantics { heading() }.subjectOwnHeadingScrollEffect()
        )

        val trimmed = subtitle?.trim().orEmpty()
        when {
            trimmed.isNotEmpty() && trailing != null -> FitsBesideOrStacks(
                spacing = 8.dp,
                lead = { SubtitleLine(trimmed) },
                separator = {
                    Box(Modifier.size(4.dp).background(tokens.secondaryInk.withOpacity(0.4), CircleShape))
                },
                trailing = trailing
            )
            trimmed.isNotEmpty() -> SubtitleLine(trimmed)
            trailing != null -> trailing()
        }
    }
}

/**
 * A secondary fact line at the top of a pushed page whose title lives in the top bar
 * (iOS `SubjectPageFact`). Draws nothing when [text] is blank and there is no [trailing].
 * The trailing content sits at the far edge when it fits, under the text when it does not.
 */
@Composable
fun SubjectPageFact(
    text: String?,
    modifier: Modifier = Modifier,
    gutter: Dp = SubjectMetrics.gutter,
    trailing: (@Composable () -> Unit)? = null
) {
    val trimmed = text?.trim().orEmpty()
    if (trimmed.isEmpty() && trailing == null) return
    Box(modifier.fillMaxWidth().padding(horizontal = gutter)) {
        when {
            trimmed.isNotEmpty() && trailing != null -> FitsBesideOrStacks(
                spacing = 8.dp,
                lead = { SubtitleLine(trimmed) },
                separator = null,
                trailing = trailing,
                trailingAtEnd = true
            )
            trimmed.isNotEmpty() -> SubtitleLine(trimmed)
            else -> trailing?.invoke()
        }
    }
}

@Composable
private fun SubtitleLine(text: String) {
    Text(text, style = KudosType.subheadline, color = LocalKudosTokens.current.secondaryInk)
}

/** 0.6 of [size], rounded up to the 0.25sp step auto-size counts in. */
internal fun oneWordMinimum(size: Float): Float = kotlin.math.ceil(size * 0.6f * 4f) / 4f

/**
 * iOS `ViewThatFits(in: .horizontal) { HStack; VStack }` for a line of text and a trailing view:
 * one row (centred, [spacing] apart, an optional [separator] between) when both fit their natural
 * widths, otherwise the text (wrapping) over the trailing view, 6 apart. Each child is composed and
 * measured once, so nothing is read twice by a screen reader.
 */
@Composable
private fun FitsBesideOrStacks(
    spacing: Dp,
    lead: @Composable () -> Unit,
    separator: (@Composable () -> Unit)?,
    trailing: @Composable () -> Unit,
    trailingAtEnd: Boolean = false
) {
    val separatorContent: @Composable () -> Unit = separator ?: {}
    Layout(
        contents = listOf(lead, separatorContent, trailing),
        modifier = Modifier.fillMaxWidth()
    ) { (leadM, sepM, trailM), constraints ->
        val maxWidth = constraints.maxWidth
        val loose = Constraints(maxWidth = maxWidth)
        val leadP = leadM.first().measure(loose)
        val sepP = sepM.firstOrNull()?.measure(loose)
        val trailP = trailM.firstOrNull()?.measure(loose)
        val gap = spacing.roundToPx()
        val sepWidth = sepP?.let { it.width + gap } ?: 0
        val trailWidth = trailP?.width ?: 0
        val rowWidth = leadP.width + gap + sepWidth + trailWidth
        // A wrapped lead fills the width, so it never "fits" beside anything.
        val fits = constraints.hasBoundedWidth.not() || rowWidth <= maxWidth
        if (fits) {
            val height = max(leadP.height, max(sepP?.height ?: 0, trailP?.height ?: 0))
            val width = if (constraints.hasBoundedWidth) maxWidth else rowWidth
            layout(width, height) {
                leadP.place(0, (height - leadP.height) / 2)
                var x = leadP.width + gap
                if (sepP != null) {
                    sepP.place(x, (height - sepP.height) / 2)
                    x += sepP.width + gap
                }
                if (trailP != null) {
                    val tx = if (trailingAtEnd) width - trailP.width else x
                    trailP.place(tx, (height - trailP.height) / 2)
                }
            }
        } else {
            val between = 6.dp.roundToPx()
            val height = leadP.height + (trailP?.let { between + it.height } ?: 0)
            layout(maxWidth, height) {
                leadP.place(0, 0)
                trailP?.place(0, leadP.height + between)
            }
        }
    }
}

/**
 * Which ground a screen sits on (iOS `SubjectScreenRole`, UIComponents/AppThemeSurface.swift).
 * Only a subject's own screen is entitled to the identity wash.
 */
enum class SubjectScreenRole {
    /** A plain content screen: the content ground (white on Light). */
    Content,

    /** A grouped screen (forms, settings): the grouped canvas behind its cards. */
    Grouped,

    /** A subject's own screen: the subject wash over the content ground. */
    SubjectWash;

    val usesSubjectWash: Boolean get() = this == SubjectWash

    val baseSurface: AppScreenSurfaceRole
        get() = if (this == Grouped) AppScreenSurfaceRole.Grouped else AppScreenSurfaceRole.Content
}

/** iOS `AppScreenSurfaceRole`: the two plain grounds. */
enum class AppScreenSurfaceRole { Content, Grouped }

/** The ground a screen of [role] paints: `contentBackdrop` or `cardBackdrop`. */
fun ReaderTheme.screenBackdrop(role: SubjectScreenRole) =
    if (role.baseSurface == AppScreenSurfaceRole.Content) contentBackdrop else cardBackdrop

/**
 * Zero-width break opportunities for a word Compose would otherwise not wrap
 * (iOS `AccessibilitySoftBreak`). A space already breaks; `_` and `-` gain a break after them, and
 * a run of more than [unbrokenLimit] letters may break between any two. Opportunities only: a run
 * that fits its line stays whole. Works on whole characters, so an emoji is never split.
 */
object AccessibilitySoftBreak {
    const val ZERO_WIDTH_SPACE = "​"

    fun opportunities(text: String, unbrokenLimit: Int = 8): String {
        val out = StringBuilder(text.length + text.length / max(unbrokenLimit, 1))
        val run = mutableListOf<String>()
        fun flushRun() {
            if (run.size > unbrokenLimit) {
                run.forEachIndexed { index, character ->
                    if (index > 0) out.append(ZERO_WIDTH_SPACE)
                    out.append(character)
                }
            } else {
                run.forEach { out.append(it) }
            }
            run.clear()
        }
        val characters = BreakIterator.getCharacterInstance().apply { setText(text) }
        var start = characters.first()
        var end = characters.next()
        while (end != BreakIterator.DONE) {
            val character = text.substring(start, end)
            when {
                character == "_" || character == "-" -> {
                    flushRun()
                    out.append(character).append(ZERO_WIDTH_SPACE)
                }
                character.first().isWhitespace() -> {
                    flushRun()
                    out.append(character)
                }
                else -> run.add(character)
            }
            start = end
            end = characters.next()
        }
        flushRun()
        return out.toString()
    }
}
