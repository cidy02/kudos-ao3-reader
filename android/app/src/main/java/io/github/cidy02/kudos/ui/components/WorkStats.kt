package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Book
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.TextFields
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.material.icons.outlined.People
import androidx.compose.material3.Surface
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.sp

import androidx.compose.runtime.staticCompositionLocalOf
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement

val LocalShowsZeroStats = staticCompositionLocalOf { true }
val LocalWorkSymbolPlacement = staticCompositionLocalOf { WorkSymbolPlacement.Default }
val LocalUseEmbeddedCoverArt = staticCompositionLocalOf { true }

/**
 * Compact work metadata expressed with Material 3 color/type roles.
 *
 * Product rule (from Apple cover cards): one stat per row on compact cards,
 * spelled-out nouns. Expression: [Material 3 icon + labelSmall] on the
 * surface, using [MaterialTheme.colorScheme.primary] for icons and
 * [MaterialTheme.colorScheme.onSurfaceVariant] for values — not SF Symbols
 * and not a SwiftUI caption clone.
 */
@Composable
fun CoverCardStatsColumn(
    stats: List<WorkStatItem>,
    modifier: Modifier = Modifier
) {
    if (stats.isEmpty()) return
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        stats.forEach { stat ->
            WorkStatLabel(item = stat)
        }
    }
}

/**
 * Horizontal wrapping stats for dense list rows (Search / Library detailed).
 * Material [FlowRow] + icon labels — same product fields as Apple
 * `WorkListStatsRow`, MD3 expression.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WorkListStatsRow(
    stats: List<WorkStatItem>,
    modifier: Modifier = Modifier
) {
    if (stats.isEmpty()) return
    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        stats.forEachIndexed { index, stat ->
            if (index > 0) {
                Text(
                    text = "•",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.CenterVertically)
                )
            }
            WorkStatLabel(item = stat)
        }
    }
}

@Composable
fun WorkStatLabel(
    item: WorkStatItem,
    modifier: Modifier = Modifier
) {
    val iconSize = with(LocalDensity.current) { 14.sp.toDp() }
    Row(
        modifier = modifier.semantics {
            contentDescription = item.accessibilityLabel ?: item.text
        },
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        item.icon?.let { icon ->
            Icon(
                imageVector = icon,
                contentDescription = null,
                // Secondary — not primary/accent. Language, words, kudos etc. sit
                // under the category chips as quiet metadata (iOS WorkStatLabel).
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(iconSize)
            )
        }
        Text(
            text = item.text,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

data class WorkStatItem(
    val text: String,
    val accessibilityLabel: String? = null,
    val icon: ImageVector? = null,
    /** AO3's own colour coding for this value, if it has one — see [AO3StatusTint].
     *  Only [WorkStatusChipRow] paints it; the plain count labels ignore it. */
    val tint: Color? = null,
    /** A T-479 vector mark for warning/completion chips; ordinary stat rows keep [icon]. */
    val symbolMark: WorkSymbolMark? = null
)

/**
 * AO3's rating and category colour coding, as the site itself uses it, so a rating
 * or a ship category is identifiable before the text is read.
 *
 * Product data shared with iOS (`AO3TagPalette`), not platform styling. These
 * fixed hexes do not shift with Material or system appearance.
 */
object AO3StatusTint {
    val green = AO3TagPalette.General
    val yellow = AO3TagPalette.Teen
    val orange = AO3TagPalette.Mature
    val red = AO3TagPalette.Explicit
    val femaleFemale = AO3TagPalette.FemaleFemale
    val pink = AO3TagPalette.FemaleMale
    val blue = AO3TagPalette.MaleMale
    val purple = Color(0xFFAF52DE)
    val gray = Color(0xFF8E8E93)

    /** Grey rather than null for "Not Rated": falling through to the theme accent
     *  painted it the app's red, which reads as the *most* severe rating. */
    fun rating(rating: String): Color? = when (rating.trim()) {
        "General Audiences" -> green
        "Teen And Up Audiences" -> yellow
        "Mature" -> orange
        "Explicit" -> red
        "Not Rated" -> gray
        else -> null
    }

    fun category(category: String): Color? = when (category.trim()) {
        "F/F" -> femaleFemale
        "F/M" -> pink
        "Gen" -> green
        "M/M" -> blue
        "Multi" -> purple
        "Other" -> AO3TagPalette.Other
        else -> null
    }

    /** Retained for callers that still pass appearance; T-479's palette itself never changes. */
    @Suppress("UNUSED_PARAMETER")
    fun forAppearance(tint: Color, isDark: Boolean): Color = tint
}

object WorkStatIcons {
    val rating: ImageVector get() = Icons.Outlined.Shield
    val chapters: ImageVector get() = Icons.Outlined.Book
    val complete: ImageVector get() = Icons.Outlined.CheckCircle
    val inProgress: ImageVector get() = Icons.Outlined.RadioButtonUnchecked
    val words: ImageVector get() = Icons.Outlined.TextFields
    val kudos: ImageVector get() = Icons.Outlined.FavoriteBorder
    val comments: ImageVector get() = Icons.Outlined.ChatBubbleOutline
    val bookmarks: ImageVector get() = Icons.Outlined.BookmarkBorder
    val hits: ImageVector get() = Icons.Outlined.Visibility
    val language: ImageVector get() = Icons.Outlined.Public
}

/** AO3 rating → short readable name for cover-card density (not single letters). */
fun ratingDisplayName(rating: String): String? {
    return when (rating.trim()) {
        "" -> null
        "General Audiences" -> "General"
        "Teen And Up Audiences" -> "Teen"
        "Mature" -> "Mature"
        "Explicit" -> "Explicit"
        "Not Rated" -> "Not Rated"
        else -> rating
    }
}

/**
 * iOS `WorkStat.ratingLetter`: AO3's own single-letter shorthand, for the row of four chips on
 * a detailed card, where the names spelled out do not all fit on one line. Cover cards keep
 * the name. A screen reader is given the full rating either way.
 */
fun ratingLetter(rating: String): String? = when (rating.trim()) {
    "" -> null
    "General Audiences" -> "G"
    "Teen And Up Audiences" -> "T"
    "Mature" -> "M"
    "Explicit" -> "E"
    "Not Rated" -> "NR"
    else -> rating
}

fun chapterStatText(chapters: String): String {
    val trimmed = chapters.trim()
    if (trimmed.isEmpty()) return ""
    return if (trimmed == "1") "1 chapter" else "$trimmed chapters"
}

fun wordStatText(count: Int): String {
    return when {
        count <= 0 -> ""
        count == 1 -> "1 word"
        count < 1_000 -> "%,d words".format(count)
        count < 10_000 -> {
            val tenths = (count + 50) / 100
            val whole = tenths / 10
            val frac = tenths % 10
            if (frac == 0) "${whole}K words" else "$whole.${frac}K words"
        }
        else -> {
            val k = (count + 500) / 1_000
            "%,dK words".format(k)
        }
    }
}

fun completionStatText(isComplete: Boolean?): String? {
    return when (isComplete) {
        true -> "Complete"
        false -> "In Progress"
        null -> "Unknown"
    }
}

fun coverCardStats(
    rating: String,
    chapters: String,
    isComplete: Boolean?,
    wordCount: Int?,
    kudos: Int? = null
): List<WorkStatItem> {
    val completion = completionStatText(isComplete)
    return listOfNotNull(
        ratingDisplayName(rating)?.let {
            WorkStatItem(
                text = it,
                accessibilityLabel = rating,
                icon = WorkStatIcons.rating
            )
        },
        chapters.takeIf { it.isNotBlank() }?.let {
            WorkStatItem(
                text = chapterStatText(it),
                accessibilityLabel = "Chapters $it",
                icon = WorkStatIcons.chapters
            )
        },
        completion?.let {
            WorkStatItem(
                text = it,
                icon = if (isComplete == true) WorkStatIcons.complete else WorkStatIcons.inProgress
            )
        },
        wordCount?.takeIf { it > 0 }?.let {
            WorkStatItem(
                text = wordStatText(it),
                accessibilityLabel = "%,d words".format(it),
                icon = WorkStatIcons.words
            )
        },
        kudos?.takeIf { it > 0 }?.let {
            WorkStatItem(
                text = if (it == 1) "1 kudos" else "%,d kudos".format(it),
                icon = WorkStatIcons.kudos
            )
        }
    )
}

/** List-row stats: full rating name, compact numbers (Apple WorkListStatsRow fields). */
fun listRowStats(
    language: String?,
    wordCount: Int?,
    chapters: String,
    comments: Int?,
    kudos: Int?,
    bookmarks: Int?,
    hits: Int?,
    showsZeroStats: Boolean
): List<WorkStatItem> {
    val unknownText = "—"
    val result = mutableListOf<WorkStatItem>()
    // iOS WorkStatLabel.secondaryItems: only an empty value is unknown ("English", "1/1" show).
    val lang = language?.takeIf { it.isNotBlank() }
    val chaps = chapters.takeIf { it.isNotBlank() }

    if (lang != null || showsZeroStats) {
        result += WorkStatItem(
            text = lang ?: unknownText,
            accessibilityLabel = lang?.let { "Language: $it" } ?: "Language unknown",
            icon = WorkStatIcons.language
        )
    }

    fun count(value: Int?, noun: String, icon: ImageVector): WorkStatItem? {
        if (value == null) return null
        if (value == 0 && !showsZeroStats) return null
        return WorkStatItem(
            text = "%,d".format(value),
            accessibilityLabel = "%,d $noun".format(value),
            icon = icon
        )
    }

    count(wordCount, "words", WorkStatIcons.words)?.let { result += it }

    if (chaps != null || showsZeroStats) {
        result += WorkStatItem(
            text = chaps ?: unknownText,
            accessibilityLabel = chaps?.let { "Chapters $it" } ?: "Chapter count unknown",
            icon = WorkStatIcons.chapters
        )
    }

    count(comments, "comments", WorkStatIcons.comments)?.let { result += it }
    count(kudos, "kudos", WorkStatIcons.kudos)?.let { result += it }
    count(bookmarks, "bookmarks", WorkStatIcons.bookmarks)?.let { result += it }
    count(hits, "hits", WorkStatIcons.hits)?.let { result += it }

    return result
}

/**
 * The four states AO3 itself surfaces up front on a work: rating, category,
 * warnings and completion. These are *what the work is*, where [listRowStats] is
 * counts — which is why they render as capsules and the counts don't.
 *
 * Every slot always says something, "N/A" and "No Warnings" included: a blank
 * reads as a layout gap rather than a real state. AO3's own legend never lists the
 * specific warnings either, just how many apply, so the visible text stays short
 * and the full list reaches TalkBack through the accessibility label.
 */
fun statusChips(
    rating: String,
    categories: List<String>,
    warnings: List<String>,
    isComplete: Boolean?,
    /** The host card is showing its full detail. Only the category chip changes. */
    expanded: Boolean = false
): List<WorkStatItem> {
    val chips = mutableListOf<WorkStatItem>()

    rating.takeIf { it.isNotBlank() }?.let {
        chips += WorkStatItem(
            // The letter, as on iOS: with the names spelled out the four chips took two lines.
            text = ratingLetter(it) ?: it,
            accessibilityLabel = it,
            icon = WorkStatIcons.rating,
            tint = AO3StatusTint.rating(it)
        )
    }

    val named = categories.filter { it.isNotBlank() && AO3StatusTint.category(it) != null }
    if (named.size > 1 && !expanded) {
        // AO3's own rule, verified live on 2026-08-07: its blurb draws
        // `category-multi` for *any* work with more than one category, whether or
        // not the literal "Multi" tag is among them — `F/F, M/M` and `Gen, M/M`
        // both get it. One chip keeps a collapsed card glanceable; expanding
        // spells them out, which is what AO3's own work page does.
        chips += WorkStatItem(
            text = "Multi",
            accessibilityLabel = "Categories: ${named.joinToString(", ")}",
            icon = Icons.Outlined.People,
            tint = AO3StatusTint.category("Multi")
        )
    } else if (named.isEmpty()) {
        chips += WorkStatItem(
            text = "N/A",
            accessibilityLabel = "Category: not categorized",
            icon = Icons.Outlined.People,
            tint = AO3StatusTint.gray
        )
    } else {
        named.forEach {
            chips += WorkStatItem(
                text = it,
                accessibilityLabel = "Category: $it",
                icon = Icons.Outlined.People,
                tint = AO3StatusTint.category(it)
            )
        }
    }

    // "No Archive Warnings Apply" and "Creator Chose Not To Use Archive Warnings"
    // are AO3's two ways of saying "nothing to flag"; anything else is a real
    // warning and gets counted rather than spelled out.
    val real = warnings.filter { warning ->
        val text = warning.trim()
        text.isNotBlank() &&
            !text.equals("No Archive Warnings Apply", ignoreCase = true) &&
            !text.startsWith("Creator Chose Not To Use", ignoreCase = true)
    }
    val chooseNotTo = warnings.any { it.trim().startsWith("Creator Chose Not To Use", ignoreCase = true) }
    if (real.isNotEmpty() && !chooseNotTo && expanded) {
        // Expanded, the count becomes the warnings themselves — the same split the
        // categories take. Only this branch has anything to expand: "No Warnings"
        // and "Not Disclosed" are single states, not folded lists.
        real.forEach { warning ->
            chips += WorkStatItem(
                text = warning,
                accessibilityLabel = "Warning: $warning",
                tint = AO3StatusTint.red,
                symbolMark = WorkSymbolMark.Exclamation
            )
        }
    } else chips += when {
        real.isNotEmpty() && !chooseNotTo -> WorkStatItem(
            text = if (real.size == 1) "1 Warning" else "${real.size} Warnings",
            accessibilityLabel = "Warnings: ${real.joinToString(", ")}",
            tint = AO3StatusTint.red,
            symbolMark = WorkSymbolMark.Exclamation
        )
        chooseNotTo -> WorkStatItem(
            text = "Not Disclosed",
            accessibilityLabel = "Creator chose not to use archive warnings",
            tint = AO3StatusTint.orange,
            symbolMark = WorkSymbolMark.Question
        )
        else -> WorkStatItem(
            text = "No Warnings",
            accessibilityLabel = "No archive warnings apply",
            tint = AO3StatusTint.gray,
            symbolMark = WorkSymbolMark.Dash
        )
    }

    chips += when (isComplete) {
        true -> WorkStatItem(
            text = "Complete",
            accessibilityLabel = "Status: complete",
            tint = AO3StatusTint.green,
            symbolMark = WorkSymbolMark.Check
        )
        false -> WorkStatItem(
            text = "WIP",
            accessibilityLabel = "Status: work in progress",
            tint = AO3TagPalette.WipInk,
            symbolMark = WorkSymbolMark.HalfRing
        )
        // An import with no declared status must not become a WIP.
        null -> WorkStatItem(
            text = "Unknown",
            accessibilityLabel = "Status: unknown",
            tint = AO3StatusTint.gray,
            symbolMark = WorkSymbolMark.Question
        )
    }

    return chips
}

/**
 * [statusChips] as capsules, bullet-separated and centred — matching Apple
 * `WorkListStatsRow`. Centred rather than stretched edge-to-edge: stretching only
 * squares this row with the counts row under it while both are full, and a
 * two-chip work would get two capsules pinned to opposite edges with a canyon
 * between them.
 */
@Composable
fun WorkStatusChipRow(
    stats: List<WorkStatItem>,
    modifier: Modifier = Modifier
) {
    if (stats.isEmpty()) return
    val iconSize = with(LocalDensity.current) { 13.sp.toDp() }
    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        stats.forEach { stat ->
            // The capsule carries AO3's colour coding, not the glyph — a chip is a
            // block of colour, so painting it is what the coding is for. Icon and
            // text stay on the theme's own onSurfaceVariant: legible on every tint
            // in both appearances, where a saturated glyph on a capsule of the same
            // hue just goes muddy. Tinted, not filled — "Explicit" is red and four
            // solid blocks of that beside the cover art would read as an error.
            Surface(
                color = stat.tint?.copy(alpha = 0.22f)
                    ?: MaterialTheme.colorScheme.surfaceContainerHighest,
                shape = MaterialTheme.shapes.small
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                        .semantics { contentDescription = stat.accessibilityLabel ?: stat.text }
                ) {
                    stat.symbolMark?.let {
                        WorkSymbolMarkView(
                            mark = it,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(iconSize)
                        )
                    } ?: stat.icon?.let {
                        Icon(
                            imageVector = it,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(iconSize)
                        )
                    }
                    Text(text = stat.text, style = MaterialTheme.typography.labelSmall)
                }
            }
        }
    }
}

/**
 * iOS `AO3WorkRow.ledgerMetadata`: the ledger card's one line of figures, in words.
 *
 * A blurb always has a word count. Without one this is a sparse list row (subscriptions,
 * marked for later) whose figures are unknown, not zero, and are left out. On a full blurb a
 * missing figure is AO3 leaving out a zero, shown or not as the reader's setting says.
 */
fun ledgerMetadata(
    language: String?,
    wordCount: Int?,
    chapters: String,
    comments: Int?,
    kudos: Int?,
    bookmarks: Int?,
    hits: Int?,
    showsZeroStats: Boolean,
    /** False on a bookmark's card (iOS 1q): language, words and chapters only. */
    includesPerformance: Boolean = true,
    localLibraryStyle: Boolean = false
): List<String> = buildList {
    language?.trim()?.takeIf { it.isNotEmpty() }?.let(::add)
    val isFullBlurb = wordCount != null && !localLibraryStyle
    val showZeros = showsZeroStats && (!localLibraryStyle || (wordCount ?: 0) > 0)
    val locale = if (localLibraryStyle) java.util.Locale.getDefault() else java.util.Locale.US
    fun figure(value: Int?, singular: String, plural: String = "${singular}s") {
        val count = value ?: return
        if (count > 0 || showZeros && (!localLibraryStyle || count == 0)) {
            add("${"%,d".format(locale, count)} ${if (count == 1) singular else plural}")
        }
    }
    fun count(value: Int?) = value ?: if (isFullBlurb) 0 else null
    if (localLibraryStyle && (wordCount ?: 0) > 0) {
        add("${"%,d".format(locale, wordCount)} words")
    } else if (!localLibraryStyle) figure(wordCount, "word")
    chapters.trim().takeIf { it.isNotEmpty() }?.let {
        add(if (localLibraryStyle && !it.contains("ch", ignoreCase = true)) "$it ch" else it)
    }
    if (!includesPerformance) return@buildList
    figure(count(comments), "comment")
    if (localLibraryStyle) {
        if (kudos != null && (kudos > 0 || kudos == 0 && showZeros)) add("♥ ${"%,d".format(locale, kudos)}")
    } else figure(count(kudos), "kudos", "kudos")
    figure(count(bookmarks), "bookmark")
    figure(count(hits), "hit")
}
