package io.github.cidy02.kudos.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * Material's own roles, left at Material's defaults: Material components (dialogs, menus, text
 * fields, snackbars) keep Android's look. The redesign's own text uses [KudosType].
 */
val KudosTypography = Typography()

/**
 * The redesign's type roles, one per iOS Dynamic Type text style (SHELL-2). iOS sets nearly every
 * label in a text style (`.font(.headline)`, `.font(.subheadline)`), so a screen that names the
 * same role here gets the same size, weight and leading as the iPhone, and grows with the
 * reader's font scale the same way (sp).
 *
 * Sizes and leading are Apple's for the default text size ("Large"): largeTitle 34/41,
 * title1 28/34, title2 22/28, title3 20/25, headline 17/22 semibold, body 17/22, callout 16/21,
 * subheadline 15/20, footnote 13/18, caption1 12/16, caption2 11/13.
 *
 * Not copied: SF Pro's per-size tracking. Android sets these in the platform font, whose own
 * spacing is right for it; iOS's tracking values would only make Roboto look wrong.
 *
 * Use a role and [bold] / [weight] for iOS's `.bold()` / `.weight(…)`, instead of a raw
 * `fontSize`. A size iOS draws as a fixed number (`.font(.system(size: 13))`) has no role and
 * stays a number at its call site.
 */
object KudosType {
    /** iOS `.largeTitle`: 34/41 regular. Shell titles and a standalone page heading (bold). */
    val largeTitle: TextStyle = role(34, 41)

    /** iOS `.title` (Title 1): 28/34 regular. A page heading beside artwork (bold). */
    val title1: TextStyle = role(28, 34)

    /** iOS `.title2`: 22/28 regular. */
    val title2: TextStyle = role(22, 28)

    /** iOS `.title3`: 20/25 regular. Content-screen section headers (bold, T-483). */
    val title3: TextStyle = role(20, 25)

    /** iOS `.headline`: 17/22 semibold. Button labels (T-485) and row titles. */
    val headline: TextStyle = role(17, 22, FontWeight.SemiBold)

    /** iOS `.body`: 17/22 regular. Prose, field text, plain row labels. */
    val body: TextStyle = role(17, 22)

    /** iOS `.callout`: 16/21 regular. */
    val callout: TextStyle = role(16, 21)

    /** iOS `.subheadline`: 15/20 regular. Subtitles, counts beside a section title, dense buttons. */
    val subheadline: TextStyle = role(15, 20)

    /** iOS `.footnote`: 13/18 regular. Secondary lines, overlines, footers. */
    val footnote: TextStyle = role(13, 18)

    /** iOS `.caption` (Caption 1): 12/16 regular. */
    val caption1: TextStyle = role(12, 16)

    /** iOS `.caption2`: 11/13 regular. The smallest role. */
    val caption2: TextStyle = role(11, 13)

    /** Every role with its iOS name, largest first: for tests and design catalogues. */
    val all: List<Pair<String, TextStyle>>
        get() = listOf(
            "largeTitle" to largeTitle,
            "title1" to title1,
            "title2" to title2,
            "title3" to title3,
            "headline" to headline,
            "body" to body,
            "callout" to callout,
            "subheadline" to subheadline,
            "footnote" to footnote,
            "caption1" to caption1,
            "caption2" to caption2
        )

    private fun role(size: Int, leading: Int, weight: FontWeight = FontWeight.Normal): TextStyle =
        TextStyle(fontSize = size.sp, lineHeight = leading.sp, fontWeight = weight)
}

/** iOS `.bold()` on a text style: the same role, bold. */
fun TextStyle.bold(): TextStyle = copy(fontWeight = FontWeight.Bold)

/** iOS `.weight(_:)` on a text style. */
fun TextStyle.weight(weight: FontWeight): TextStyle = copy(fontWeight = weight)

/** iOS `.monospacedDigit()`: tabular figures, so counts do not jitter as they change. */
fun TextStyle.monospacedDigit(): TextStyle = copy(fontFeatureSettings = "tnum")
