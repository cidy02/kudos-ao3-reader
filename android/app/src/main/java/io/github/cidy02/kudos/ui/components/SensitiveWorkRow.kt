package io.github.cidy02.kudos.ui.components

import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.KickerTargetReachUp
import io.github.cidy02.kudos.ui.subject.SubjectKicker
import io.github.cidy02.kudos.ui.subject.WorkFandomKicker
import io.github.cidy02.kudos.ui.subject.fandomOpener
import io.github.cidy02.kudos.ui.subject.SubjectStateBadge
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.clickable
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Event
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.core.strippingHtml
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.works.CanonicalWork
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Star
import androidx.compose.ui.graphics.Color
import kotlin.math.absoluteValue
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.search.LocalTagSearch
import io.github.cidy02.kudos.search.SearchSubjectField
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.WorkReadingOrDownloadRing
import io.github.cidy02.kudos.ui.subject.downloadDimmed
import io.github.cidy02.kudos.ui.subject.rememberWorkDownloadFraction
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.works.rememberWorkChapterBarState
import androidx.compose.material3.Checkbox
import io.github.cidy02.kudos.ui.subject.WorkSelectionBubble


/**
 * What a blurred mature work tells a screen reader: that it is hidden, and nothing else. It
 * takes everything drawn under the blur out of what accessibility is given. Put it **last**
 * on the blurred surface: before a click on the same chain it would take the click's action
 * too. iOS says the same words (`Features/Privacy/MatureContent.swift`); audits A18-5, A19-8.
 */
fun Modifier.hiddenMatureWorkSemantics(
    obscured: Boolean, selecting: Boolean = false, isSelected: Boolean = false
): Modifier = if (!obscured) this else clearAndSetSemantics {
    contentDescription = if (selecting) "Hidden mature work" else "Hidden mature work. Activate to reveal."
    if (selecting) {
        selected = isSelected
        stateDescription = if (isSelected) "Selected" else "Not selected"
        // TalkBack says "Double-tap to" before this, so iOS's hint "Double-tap to select this work." reads whole.
        onClick(label = "${if (isSelected) "deselect" else "select"} this work", action = null)
    }
}

/**
 * Dense AO3 work summary for Search / Browse / Account lists.
 *
 * Material 3 [Card] expressing Apple `AO3WorkRow` hierarchy:
 * fandom → title → author → summary → status chips → list stats.
 * Tags use progressive disclosure (expand) so the default row stays scannable.
 *
 * [expandAll] is a batch seed from the parent (Search "Expand all" / "Collapse
 * all"): every time it changes, local expand state is reset to match. Individual
 * cards can still be toggled afterward — expand-all is not a permanent lock.
 *
 * Whole-card tap opens Work Detail. [WorkDetailsIconButton] is the explicit
 * MD3 detail affordance (same destination for remote works until download-into-
 * reader lands).
 */


private fun sensitiveRowBlendOver(base: Color, overlay: Color): Color {
    val a = overlay.alpha
    val inv = 1f - a
    return Color(
        red = base.red * inv + overlay.red * a,
        green = base.green * inv + overlay.green * a,
        blue = base.blue * inv + overlay.blue * a,
        alpha = 1f
    )
}


/** The Library uses the same ledger inside a card or on a shelf's plain list. */
enum class LibraryLedgerChrome { Card, Plain }

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SensitiveWorkRow(
    id: String,
    title: String,
    author: String,
    fandoms: List<String>,
    summary: String,
    discoveryTags: List<String>,
    relationships: List<String> = emptyList(),
    characters: List<String> = emptyList(),
    freeforms: List<String> = emptyList(),
    warnings: List<String>,
    categories: List<String>,
    rating: String,
    isComplete: Boolean? = null,
    wordCount: Int?,
    chapters: String,
    kudos: Int?,
    comments: Int? = null,
    bookmarks: Int? = null,
    hits: Int? = null,
    language: String? = null,
    isFavorite: Boolean = false,
    obscured: Boolean = false,
    selected: Boolean = false,
    selecting: Boolean = false,
    selectionAllowsDetails: Boolean = false,
    expandAll: Boolean = false,
    showsZeroStats: Boolean = LocalShowsZeroStats.current,
    mutedHistory: Boolean = false,
    /** No wash behind the card, its meta unchanged (series works, author bookmarks, as iOS; A92). */
    neutralCard: Boolean = false,
    /** iOS `AO3WorkRow.Presentation.searchLedger`: see [LedgerBody]. */
    ledger: Boolean = false,
    /** The ledger's closing date, as AO3 printed it. */
    dateText: String = "",
    /** With [ledger]: this row is a bookmark, and draws iOS's one bookmark card. */
    bookmark: LedgerBookmark? = null,
    /** Drawn last inside the card, in either form (History's visit line). */
    footer: (@Composable () -> Unit)? = null,
    /**
     * The tray of four symbols beside the title of the detailed card. iOS draws it on an AO3
     * work's card (`AO3WorkRow.standardCard`) and on a saved work's (`WorkRow.standardRow`) alike.
     */
    showsStatusTray: Boolean = true,
    /**
     * A saved work's detailed card, iOS `WorkRow`: every fandom is on its line, and the card
     * unfolds beside its title only for a long summary or for tags. An AO3 work's card (`AO3WorkRow`) names one
     * fandom and counts the rest, and unfolds for those and for its warnings too.
     */
    savedWork: Boolean = false,
    /**
     * False where the card's foot carries kudos, comments and hits in a strip of its own (the
     * writer's own works, iOS `showsPerformance`): the line of figures then leaves them out.
     */
    figuresIncludePerformance: Boolean = true,
    /** The rank's ratio or momentum line. Null hides it. */
    rankingSignal: String? = null,
    onClick: () -> Unit,
    onReveal: (() -> Unit)? = null,
    onSelect: (() -> Unit)? = null,
    onTagClick: ((String) -> Unit)? = null,
    onTagSearch: ((SearchSubjectField, String) -> Unit)? = null,
    onLongClick: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    authorIdentities: String = "",
    authorNames: List<String> = io.github.cidy02.kudos.works.resolveTappableAuthorNames(null, author),
    leadingProgress: (@Composable () -> Unit)? = null,
    chapterBarLayout: ChapterBarLayout? = null,
    chapterProgressLabel: String? = null,
    newChapterCount: Int = 0,
    libraryLedger: LibraryLedgerChrome? = null,
    circularSelection: Boolean = false
) {
    val staticLedger = libraryLedger != null
    val resolvedChapterBarLayout = chapterBarLayout ?: remember(chapters, newChapterCount) {
        ChapterBarModel.layout(
            chapters = chapters,
            progress = null,
            weights = null,
            newChapterCount = newChapterCount,
            scale = ChapterBarScale.Row
        )
    }
    val symbolPlacement = LocalWorkSymbolPlacement.current
    var expanded by remember(id) { mutableStateOf(expandAll) }
    LaunchedEffect(expandAll) { expanded = expandAll }
    
    val savedCard = savedWork && !ledger
    // A-509 gave saved cards the same "+N" kicker as the others, so a saved card with
    // several fandoms must be expandable too — otherwise it advertises more fandoms and
    // offers no way to reach them. Warnings stay behind `!savedCard` as before: that
    // predates A-509 and is not what this fixes.
    val expandable = !staticLedger && (
        summary.length > 120 || discoveryTags.isNotEmpty() ||
            relationships.isNotEmpty() || characters.isNotEmpty() || freeforms.isNotEmpty() ||
            fandoms.size > 1 || (!savedCard && warnings.any { it.isNotBlank() })
        )
    
    val tokens = LocalKudosTokens.current
    val palette = SubjectPalette.fromHue(HomeFacts.workHue(fandoms, title), tokens.theme)
    val defaultTagSearch = LocalTagSearch.current
    val cardTap: () -> Unit = {
        when {
            selecting -> onSelect?.invoke()
            obscured -> onReveal?.invoke()
            else -> onClick()
        }
    }
    // Concealed content never opens a tag search. Remote selection keeps iOS's detail actions;
    // local selection continues to treat the whole row as its selection target.
    val tagSearch: (SearchSubjectField, String) -> Unit = when {
        obscured || (selecting && !selectionAllowsDetails) -> { _, _ -> cardTap() }
        onTagSearch != null -> onTagSearch
        else -> { field, tag -> if (onTagClick != null) onTagClick(tag) else defaultTagSearch(field, tag) }
    }

    Box(modifier = modifier.workCardZoomSource(id.toLongOrNull() ?: 0L)) {
        val cardMod = Modifier
            .fillMaxWidth()
            .then(
                when {
                    selected -> Modifier.background(MaterialTheme.colorScheme.primaryContainer, MaterialTheme.shapes.medium)
                    libraryLedger == LibraryLedgerChrome.Plain -> Modifier
                    libraryLedger == LibraryLedgerChrome.Card -> Modifier
                        .background(tokens.cardFill, MaterialTheme.shapes.medium)
                        .border(0.5.dp, tokens.separator, MaterialTheme.shapes.medium)
                    else -> Modifier
                        .background(tokens.cardFill, MaterialTheme.shapes.medium)
                        .then(if (mutedHistory || neutralCard) Modifier else Modifier.background(if (savedWork) palette.rowWash else palette.cardWash, MaterialTheme.shapes.medium))
                }
            )
            .combinedClickable(
                onClick = cardTap,
                onLongClick = onLongClick,
                onClickLabel = if (obscured || !selecting) null else if (selected) "deselect this work" else "select this work"
            )
            // After the click, so its action stays: a blurred row is one button that says
            // nothing of the work. It used to read out the title and author it had just
            // blurred (audit A18-5; iOS `SensitiveWorkRow`, the same words as `WorkLedgerRow`).
            .then(
                if (obscured) Modifier.hiddenMatureWorkSemantics(true, selecting, selected)
                else Modifier.semantics {
                    contentDescription = "$title, by ${author.ifBlank { "Anonymous" }}"
                    if (selecting && circularSelection) this.selected = selected
                }
            )

        Card(
            colors = CardDefaults.cardColors(containerColor = Color.Transparent),
            shape = MaterialTheme.shapes.medium,
            modifier = cardMod
        ) {
            Box(modifier = Modifier.fillMaxWidth().clipToBounds()) {
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    if (selecting && circularSelection) {
                        WorkSelectionBubble(selected, Modifier.padding(start = 16.dp))
                    } else if (selecting) {
                        Checkbox(
                            checked = selected,
                            onCheckedChange = { onSelect?.invoke() },
                            colors = androidx.compose.material3.CheckboxDefaults.colors(
                                checkedColor = tokens.accent,
                                checkmarkColor = SubjectPalette.label(tokens.accent)
                            ),
                            modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 12.dp)
                        )
                    }
                    leadingProgress?.invoke()
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .run { if (obscured) blur(16.dp) else this }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(if (ledger) 12.dp else 6.dp)
                    ) {
                        if (ledger) {
                            LedgerBody(
                                title = title, author = author, fandoms = fandoms, summary = summary,
                                tagGroups = if (staticLedger) emptyList() else buildList {
                                    val named = fandoms.filter { it.isNotBlank() }
                                    if (named.size > 1) add(Triple("Fandoms", named.drop(1), SearchSubjectField.FANDOM))
                                    val listed = warnings.filter { it.isNotBlank() }
                                    if (listed.isNotEmpty()) add(Triple("Archive Warnings", listed, SearchSubjectField.WARNING))
                                    if (relationships.isNotEmpty()) add(Triple("Relationships", relationships, SearchSubjectField.RELATIONSHIP))
                                    if (characters.isNotEmpty()) add(Triple("Characters", characters, SearchSubjectField.CHARACTER))
                                    if (freeforms.isNotEmpty()) add(Triple("Additional Tags", freeforms, SearchSubjectField.FREEFORM))
                                    if (relationships.isEmpty() && characters.isEmpty() && freeforms.isEmpty() &&
                                        discoveryTags.isNotEmpty()) add(Triple("Tags", discoveryTags, SearchSubjectField.FREEFORM))
                                },
                                rating = rating, categories = categories, warnings = warnings, isComplete = isComplete,
                                figures = ledgerMetadata(
                                    language, wordCount, chapters, comments, kudos, bookmarks, hits, showsZeroStats,
                                    includesPerformance = bookmark == null && figuresIncludePerformance,
                                    localLibraryStyle = staticLedger
                                ),
                                dateText = bookmark?.date ?: dateText,
                                dateLabel = if (bookmark == null) "Updated" else "Bookmarked",
                                badges = bookmark?.badges.orEmpty(), footnote = bookmark?.footnote,
                                isFavorite = isFavorite && !selecting,
                                // A bookmark's card has nothing folded away: its note and tags are out.
                                expandable = expandable && bookmark == null, expanded = expanded,
                                // Under the blur, or while selecting, the glyph is part of the row.
                                onToggleExpanded = if (obscured || (selecting && !selectionAllowsDetails)) cardTap else { { expanded = !expanded } },
                                palette = palette, tagSearch = tagSearch,
                                fandomIsLink = !selecting && !obscured,
                                rankingSignal = rankingSignal,
                                chapterBarLayout = resolvedChapterBarLayout,
                                chapterProgressLabel = chapterProgressLabel,
                                staticLedger = staticLedger
                            )
                        } else {
                            // iOS `WorkPlainRow`: the 2x2 grid beside the title; at an accessibility size
                            // it stacks above the text instead of leaving, and "under the title" is a row.
                            val stacked = isAccessibilityFontScale()
                            val gridStackedAbove = showsStatusTray && stacked && symbolPlacement == WorkSymbolPlacement.Beside
                            val statusTray: @Composable (HomeStatusArrangement) -> Unit = { arrangement ->
                                HomeStatusTray(
                                    rating = rating,
                                    categories = categories,
                                    warnings = warnings,
                                    isComplete = isComplete,
                                    arrangement = arrangement,
                                    tileSize = 24.dp,
                                    modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
                                )
                            }
                            val namedFandoms = fandoms.filter { it.isNotBlank() }
                            val headingTitle: @Composable () -> Unit = {
                                // The fandom is a link (opens that fandom), 48 dp to hit; none, no label.
                                // Not while selecting or hidden: the whole row is then one button (iOS
                                // `selectingOrNavigating`). A saved card keeps its "+N" open, as `WorkRow`
                                // does, since it names every fandom in text rather than as chips.
                                WorkFandomKicker(
                                    fandoms = namedFandoms,
                                    palette = palette,
                                    onOpenFandom = fandomOpener(
                                        interactive = !selecting && !obscured, search = tagSearch
                                    ),
                                    expanded = expanded && !savedCard,
                                    reachUp = if (gridStackedAbove) 0.dp else KickerTargetReachUp
                                )
                                Text(
                                    text = title,
                                    style = MaterialTheme.typography.titleMedium,
                                    color = MaterialTheme.colorScheme.onSurface,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            val bylineBlock: @Composable () -> Unit = {
                                io.github.cidy02.kudos.works.detail.VerifiedAuthorByline(
                                    author, authorIdentities, authorNames, includesBy = true
                                )
                                // A saved work's expanded row still names every fandom (iOS `WorkRow`).
                                // An AO3 work's row lists the others as tappable chips below instead.
                                if (savedCard && expanded && namedFandoms.size > 1) {
                                    Text(
                                        text = namedFandoms.joinToString(", "),
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                            val trailingStar: @Composable () -> Unit = {
                                if (isFavorite && !selecting) {
                                    Icon(
                                        imageVector = Icons.Filled.Star,
                                        contentDescription = "Favorite",
                                        tint = Color(0xFFFFCC00),
                                        modifier = Modifier.padding(8.dp)
                                    )
                                }
                            }
                            val trailingExpand: @Composable () -> Unit = {
                                if (savedCard && expandable) {
                                    IconButton(
                                        onClick = if (obscured || (selecting && !selectionAllowsDetails)) cardTap else { { expanded = !expanded } },
                                        modifier = Modifier.size(48.dp)
                                    ) {
                                        Icon(
                                            imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                                            contentDescription = if (expanded) "Show less" else "Show more",
                                            tint = palette.controlInk
                                        )
                                    }
                                }
                            }
                            if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                                // Under the Title (T-523b): star and expand sit at the top trailing
                                // edge beside the title block, so the 48 dp target never pushes the strip down.
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.Top
                                ) {
                                    Column(
                                        modifier = Modifier.weight(1f),
                                        verticalArrangement = Arrangement.spacedBy(6.dp)
                                    ) {
                                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                            headingTitle()
                                        }
                                        if (showsStatusTray) {
                                            statusTray(HomeStatusArrangement.Row)
                                        }
                                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                            bylineBlock()
                                        }
                                    }
                                    if ((isFavorite && !selecting) || (savedCard && expandable)) {
                                        Row(verticalAlignment = Alignment.CenterVertically) {
                                            trailingStar()
                                            trailingExpand()
                                        }
                                    }
                                }
                            } else {
                                if (gridStackedAbove) {
                                    statusTray(HomeStatusArrangement.Grid)
                                }
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    verticalAlignment = Alignment.Top
                                ) {
                                    Column(
                                        modifier = Modifier.weight(1f),
                                        verticalArrangement = Arrangement.spacedBy(2.dp)
                                    ) {
                                        headingTitle()
                                        bylineBlock()
                                    }
                                    trailingStar()
                                    trailingExpand()
                                    // iOS `standardCard`: AO3's required-tag grid beside the title.
                                    if (showsStatusTray && !stacked) {
                                        statusTray(HomeStatusArrangement.Grid)
                                    }
                                }
                            }

                            if (summary.isNotBlank()) {
                                Text(
                                    text = summary,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = if (expanded) Int.MAX_VALUE else 3,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }

                            if (expanded) {
                                val groups = standardExpandedTagGroups(
                                    savedCard = savedCard, fandoms = fandoms, warnings = warnings,
                                    relationships = relationships, characters = characters,
                                    freeforms = freeforms, discoveryTags = discoveryTags
                                )
                                groups.forEach { (label, tags, field) ->
                                    Text(
                                        text = label,
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                    MetadataChipRow(
                                        labels = tags,
                                        maxItems = tags.size,
                                        onLabelClick = { tag -> tagSearch(field, tag) }
                                    )
                                }
                            }

                            WorkStatusChipRow(
                                stats = statusChips(
                                    rating = rating,
                                    categories = categories,
                                    warnings = warnings,
                                    isComplete = isComplete,
                                    expanded = expanded
                                )
                            )

                            Spacer(modifier = Modifier.height(2.dp))

                            WorkListStatsRow(
                                stats = listRowStats(
                                    language = language,
                                    wordCount = wordCount,
                                    chapters = chapters,
                                    comments = comments,
                                    kudos = kudos,
                                    bookmarks = bookmarks,
                                    hits = hits,
                                    showsZeroStats = showsZeroStats
                                )
                            )
                            if (!resolvedChapterBarLayout.isEmpty) {
                                WorkChapterBarLine(
                                    layout = resolvedChapterBarLayout,
                                    label = chapterProgressLabel
                                )
                            }
                            // iOS's standard card closes with the day AO3 gives the work and the unfold control at the foot.
                            if (dateText.isNotBlank() || (!savedCard && expandable)) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    if (dateText.isNotBlank()) {
                                        CardMetaLine(
                                            text = dateText,
                                            icon = Icons.Outlined.Event,
                                            accessibilityLabel = "Updated $dateText",
                                            color = if (mutedHistory) tokens.secondaryInk else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    } else {
                                        Spacer(Modifier.weight(1f))
                                    }
                                    if (!savedCard && expandable) {
                                        IconButton(
                                            onClick = { expanded = !expanded },
                                            modifier = Modifier.size(48.dp)
                                        ) {
                                            Icon(
                                                imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                                                contentDescription = if (expanded) "Show less" else "Show more",
                                                tint = palette.controlInk
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        footer?.invoke()
                    }
                }
                if (obscured) {
                    Surface(
                        shape = RoundedCornerShape(50),
                        color = tokens.secondaryInk,
                        contentColor = tokens.background,
                        modifier = Modifier.align(Alignment.Center)
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                imageVector = Icons.Filled.VisibilityOff,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                text = "Tap to reveal",
                                style = MaterialTheme.typography.labelMedium,
                                maxLines = 1
                            )
                        }
                    }
                }
            }
        }
    }
}


/**
 * What a bookmark adds to the ledger card (iOS 1q, `AO3WorkRow.bookmarkCard`): "Rec" and
 * "Private" beside the kicker, the bookmark's own note and tags where the work's summary and
 * tags would be, and the day it was bookmarked closing the line of figures.
 */
class LedgerBookmark(
    val badges: List<String>, val date: String,
    val localFootnote: (@Composable () -> Unit)? = null,
    val footnote: @Composable () -> Unit
)

/** The standard card's 2x2 symbol tray, so a test can tell whether a row drew it. */
internal const val WORK_STATUS_TRAY_TAG = "workStatusTray"

/**
 * The labelled chip groups an expanded standard card draws, in order. An AO3 work's card leads
 * with its other fandoms as tappable chips (iOS `AO3WorkRow.chipGroup("Fandoms", dropFirst)`);
 * the first is the label above the title. A saved work's card names every fandom in text
 * instead (iOS `WorkRow`), keeps warnings in its stats, and so has neither group.
 */
internal fun standardExpandedTagGroups(
    savedCard: Boolean,
    fandoms: List<String>,
    warnings: List<String>,
    relationships: List<String>,
    characters: List<String>,
    freeforms: List<String>,
    discoveryTags: List<String>
): List<Triple<String, List<String>, SearchSubjectField>> = buildList {
    val otherFandoms = fandoms.filter { it.isNotBlank() }.drop(1)
    if (!savedCard && otherFandoms.isNotEmpty()) {
        add(Triple("Fandoms", otherFandoms, SearchSubjectField.FANDOM))
    }
    if (warnings.isNotEmpty() && !savedCard) {
        add(Triple("Archive Warnings", warnings, SearchSubjectField.WARNING))
    }
    if (relationships.isNotEmpty()) {
        add(Triple("Relationships", relationships, SearchSubjectField.RELATIONSHIP))
    }
    if (characters.isNotEmpty()) {
        add(Triple("Characters", characters, SearchSubjectField.CHARACTER))
    }
    if (freeforms.isNotEmpty()) {
        add(Triple("Additional Tags", freeforms, SearchSubjectField.FREEFORM))
    }
    val hasCategorizedDiscoveryTags = relationships.isNotEmpty() || characters.isNotEmpty() || freeforms.isNotEmpty()
    if (!hasCategorizedDiscoveryTags && discoveryTags.isNotEmpty()) {
        add(Triple("Tags", discoveryTags, SearchSubjectField.FREEFORM))
    }
}

/**
 * iOS `AO3WorkRow.searchLedgerCard`, which Search, Browse and the AO3 lists draw: the fandom
 * as a kicker, the title and byline beside the tray of four symbols, the summary, then one
 * line of figures in words that ends with the date. It stands in for the fandom line, the row
 * of four word chips and the row of glyphs and numbers. At the large text sizes the tray goes
 * under the names and the date under the figures, as there.
 */
@Composable
private fun LedgerBody(
    title: String,
    author: String,
    fandoms: List<String>,
    summary: String,
    tagGroups: List<Triple<String, List<String>, SearchSubjectField>>,
    rating: String,
    categories: List<String>,
    warnings: List<String>,
    isComplete: Boolean?,
    figures: List<String>,
    dateText: String,
    dateLabel: String,
    badges: List<String>,
    footnote: (@Composable () -> Unit)?,
    isFavorite: Boolean,
    expandable: Boolean,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
    palette: SubjectPalette,
    tagSearch: (SearchSubjectField, String) -> Unit,
    /** False while selecting or hidden: the label is then plain text and the row owns the tap. */
    fandomIsLink: Boolean,
    rankingSignal: String? = null,
    chapterBarLayout: ChapterBarLayout = ChapterBarLayout(),
    chapterProgressLabel: String? = null,
    staticLedger: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val symbolPlacement = LocalWorkSymbolPlacement.current
    val named = fandoms.filter { it.isNotBlank() }
    val kickerAndBadges: @Composable () -> Unit = {
        // The badges too: a private bookmark of a work that names no fandom had no line to
        // say "Private" on, and said nothing.
        if (named.isNotEmpty() || badges.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.Top) {
                WorkFandomKicker(
                    fandoms = named,
                    palette = palette,
                    onOpenFandom = fandomOpener(interactive = fandomIsLink, search = tagSearch),
                    expanded = expanded,
                    size = 10.sp,
                    ruleSpacing = 6.dp,
                    modifier = Modifier.weight(1f, fill = false)
                )
                // iOS draws Private and Rec as `SubjectStateBadge`s in the secondary colour (A70).
                badges.forEach { badge -> SubjectStateBadge(text = badge, color = tokens.secondaryInk) }
            }
        }
    }
    val titleText: @Composable (Modifier) -> Unit = { titleModifier ->
        Text(
            text = title,
            color = tokens.primaryInk,
            fontSize = 19.sp,
            lineHeight = 24.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = if (staticLedger && accessibility) Int.MAX_VALUE else if (accessibility) 3 else 2,
            overflow = TextOverflow.Ellipsis,
            modifier = titleModifier
        )
    }
    val favoriteStar: @Composable () -> Unit = {
        if (isFavorite) {
            Icon(Icons.Filled.Star, contentDescription = "Favorite", tint = Color(0xFFFFCC00),
                modifier = Modifier.size(16.dp))
        }
    }
    val authorText: @Composable () -> Unit = {
        if (!staticLedger || author.isNotBlank()) Text(
            text = if (staticLedger) author else "by ${author.ifBlank { "Anonymous" }}",
            style = MaterialTheme.typography.bodyMedium,
            color = tokens.secondaryInk,
            maxLines = if (staticLedger && accessibility) Int.MAX_VALUE else if (accessibility) 2 else 1,
            overflow = TextOverflow.Ellipsis
        )
    }
    val identity: @Composable (Modifier) -> Unit = { modifier ->
        Column(modifier, verticalArrangement = Arrangement.spacedBy(5.dp)) {
            kickerAndBadges()
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                titleText(Modifier.weight(1f, fill = false))
                favoriteStar()
            }
            authorText()
        }
    }
    val signals: @Composable () -> Unit = {
        HomeStatusTray(
            rating = rating,
            categories = categories,
            warnings = warnings,
            isComplete = isComplete,
            arrangement = if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
                HomeStatusArrangement.Row
            } else {
                HomeStatusArrangement.Grid
            },
            tileSize = 24.dp,
            announces = true,
            modifier = Modifier.testTag(WORK_STATUS_TRAY_TAG)
        )
    }
    if (symbolPlacement == WorkSymbolPlacement.UnderTitle) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.Top
        ) {
            Column(Modifier.weight(1f)) {
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    kickerAndBadges()
                    titleText(Modifier)
                }
                Spacer(Modifier.height(6.dp))
                signals()
                Spacer(Modifier.height(6.dp))
                authorText()
            }
            favoriteStar()
        }
    } else if (accessibility) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            identity(Modifier.fillMaxWidth())
            signals()
        }
    } else {
        Row(horizontalArrangement = Arrangement.spacedBy(13.dp), verticalAlignment = Alignment.Top) {
            identity(Modifier.weight(1f))
            signals()
        }
    }

    footnote?.invoke()

    if (footnote == null && summary.isNotBlank()) {
        Text(
            text = summary,
            style = MaterialTheme.typography.bodyMedium,
            color = tokens.secondaryInk,
            maxLines = when {
                expanded || staticLedger && accessibility -> Int.MAX_VALUE
                staticLedger -> 2
                else -> 3
            },
            overflow = TextOverflow.Ellipsis
        )
    }

    if (expanded && footnote == null) {
        tagGroups.forEach { (label, tags, field) ->
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(text = label, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = tokens.tertiaryInk)
                MetadataChipRow(labels = tags, maxItems = tags.size, onLabelClick = { tag -> tagSearch(field, tag) })
            }
        }
    }

    val line = figures.joinToString(if (staticLedger) " · " else "  ·  ")
    if (staticLedger) {
        val visible = listOf(line, dateText).filter { it.isNotBlank() }.joinToString(" · ")
        if (visible.isNotEmpty()) {
            val spoken = figures.map { if (it.startsWith("♥ ")) "${it.drop(2)} kudos" else it } +
                listOfNotNull(dateText.takeIf { it.isNotBlank() }?.let { "Updated $it" })
            Text(
                visible, fontSize = 12.sp, color = tokens.secondaryInk,
                modifier = Modifier.semantics { contentDescription = spoken.joinToString(", ") }
            )
        }
    } else if (line.isNotEmpty() || dateText.isNotBlank() || expandable) {
        val date: @Composable () -> Unit = {
            if (dateText.isNotBlank()) {
                Text(
                    text = dateText,
                    fontSize = 11.5.sp,
                    color = tokens.secondaryInk,
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier.semantics { contentDescription = "$dateLabel $dateText" }
                )
            }
        }
        val unfold: @Composable () -> Unit = {
            if (expandable) {
                IconButton(
                    onClick = onToggleExpanded,
                    modifier = Modifier.size(48.dp)
                ) {
                    Icon(
                        imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                        contentDescription = if (expanded) "Show less" else "Show more",
                        tint = palette.controlInk,
                        modifier = Modifier.size(20.dp)
                    )
                }
            }
        }
        // The date may not wrap; beside the figures at a large size it left them a column a
        // few letters wide (iOS T-386), so there it goes under them.
        if (accessibility) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                if (line.isNotEmpty()) Text(line, fontSize = 11.5.sp, lineHeight = 17.sp, color = tokens.secondaryInk)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    date()
                    unfold()
                }
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (line.isNotEmpty()) {
                    Text(line, fontSize = 11.5.sp, lineHeight = 16.sp, color = tokens.secondaryInk, modifier = Modifier.weight(1f))
                } else {
                    Spacer(Modifier.weight(1f))
                }
                date()
                unfold()
            }
        }
    }
    if (!rankingSignal.isNullOrBlank()) {
        Text(rankingSignal, fontSize = 11.5.sp, lineHeight = 16.sp, color = tokens.secondaryInk)
    }
    if (!chapterBarLayout.isEmpty) {
        WorkChapterBarLine(layout = chapterBarLayout, label = chapterProgressLabel)
    }
}

@Composable
fun SensitiveWorkRow(
    work: AO3WorkSummary,
    onOpenWork: (AO3WorkSummary) -> Unit,
    modifier: Modifier = Modifier,
    expandAll: Boolean = false,
    onTagClick: ((String) -> Unit)? = null,
    onTagSearch: ((SearchSubjectField, String) -> Unit)? = null,
    onLongClick: (() -> Unit)? = null,
    ledger: Boolean = false,
    bookmark: LedgerBookmark? = null,
    footer: (@Composable () -> Unit)? = null,
    figuresIncludePerformance: Boolean = true,
    rankingSignal: String? = null,
    selecting: Boolean = false,
    selected: Boolean = false,
    selectionAllowsDetails: Boolean = false,
    neutralCard: Boolean = false,
    newChapterCount: Int = 0
) {
    val row: @Composable (SavedWork?, Boolean, () -> Unit, () -> Unit) -> Unit = { local, obscured, click, longClick ->
        if (local != null) {
            Column {
                SensitiveWorkRow(work = local, onOpenWork = { click() }, expandAll = expandAll,
                    ledger = ledger, obscured = obscured, onReveal = click, neutralCard = neutralCard,
                    onLongClick = longClick, onTagClick = onTagClick, onTagSearch = onTagSearch,
                    footer = footer, rankingSignal = rankingSignal)
                if (bookmark != null && !obscured) (bookmark.localFootnote ?: bookmark.footnote).invoke()
            }
        } else {
            SensitiveWorkRow(
                id = work.id.toString(),
                title = work.title,
                author = work.authorText,
                authorIdentities = work.authorIdentitiesJSON, authorNames = work.authors,
                fandoms = work.fandoms.filter { it.isNotBlank() },
                summary = work.summary,
                discoveryTags = (work.relationships + work.characters + work.freeforms).filter { it.isNotBlank() },
                relationships = work.relationships.filter { it.isNotBlank() },
                characters = work.characters.filter { it.isNotBlank() },
                freeforms = work.freeforms.filter { it.isNotBlank() },
                warnings = work.warnings,
                categories = work.categories,
                rating = work.rating,
                isComplete = work.isComplete,
                wordCount = work.wordCount,
                chapters = work.chapters,
                kudos = work.kudos,
                comments = work.comments,
                bookmarks = work.bookmarks,
                hits = work.hits,
                language = work.language,
                expandAll = expandAll,
                ledger = ledger,
                dateText = work.updatedDate,
                neutralCard = neutralCard,
                bookmark = bookmark,
                footer = footer,
                showsStatusTray = true,
                figuresIncludePerformance = figuresIncludePerformance,
                rankingSignal = rankingSignal,
                selecting = selecting,
                selectionAllowsDetails = selectionAllowsDetails,
                selected = selected,
                obscured = obscured,
                onClick = click,
                onReveal = click,
                onSelect = { onOpenWork(work) },
                onTagClick = onTagClick,
                onTagSearch = onTagSearch,
                onLongClick = if (obscured) longClick else onLongClick ?: longClick,
                newChapterCount = newChapterCount
            )
        }
    }
    RemoteWorkRowFrame(work, onOpenWork, modifier, selecting, row)
}

@Composable
internal fun RemoteWorkRowFrame(
    work: AO3WorkSummary,
    onOpenWork: (AO3WorkSummary) -> Unit,
    modifier: Modifier,
    selecting: Boolean,
    row: @Composable (SavedWork?, Boolean, () -> Unit, () -> Unit) -> Unit
) {
    val environment = LocalWorkRowEnvironment.current
    Box(modifier) {
        if (selecting) {
            row(null, false, { onOpenWork(work) }, {})
        } else if (environment != null) {
            RemoteWorkActionFrame(work, environment, onOpenWork, content = row)
        } else {
            var showMenu by remember(work.id) { mutableStateOf(false) }
            val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
            row(null, false, { onOpenWork(work) }, { showMenu = true })
            DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                DropdownMenuItem(text = { Text("Open Work") }, onClick = {
                    showMenu = false; onOpenWork(work)
                })
                DropdownMenuItem(text = { Text("Copy Link") }, onClick = {
                    showMenu = false
                    clipboard.setText(androidx.compose.ui.text.AnnotatedString(work.workUrl))
                })
            }
        }
    }
}


@Composable
fun SensitiveWorkRow(
    work: SavedWork,
    onOpenWork: (String) -> Unit,
    modifier: Modifier = Modifier,
    expandAll: Boolean = false,
    selecting: Boolean = false,
    selected: Boolean = false,
    obscured: Boolean = false,
    onSelect: (() -> Unit)? = null,
    onReveal: (() -> Unit)? = null,
    onTagClick: ((String) -> Unit)? = null,
    onTagSearch: ((SearchSubjectField, String) -> Unit)? = null,
    onLongClick: (() -> Unit)? = null,
    showsZeroStats: Boolean = LocalShowsZeroStats.current,
    mutedHistory: Boolean = false,
    neutralCard: Boolean = false,
    ledger: Boolean = false,
    rankingSignal: String? = null,
    footer: (@Composable () -> Unit)? = null,
    downloadFraction: Double? = rememberWorkDownloadFraction(work),
    libraryLedger: LibraryLedgerChrome? = null,
    circularSelection: Boolean = false
) {
    val newChapterCount = if (work.hasUpdate) {
        maxOf(0, work.postedChapterCount - (work.knownChapterCount ?: work.postedChapterCount))
    } else 0
    val (chapterBarLayout, chapterProgressLabel) = rememberWorkChapterBarState(
        work = work,
        scale = ChapterBarScale.Row,
        newChapterCount = newChapterCount
    )
    SensitiveWorkRow(
        id = work.id,
        title = work.title,
        author = work.author,
        authorIdentities = work.authorIdentitiesJSON,
        fandoms = work.workFandoms,
        summary = remember(work.summary) { work.summary.strippingHtml() },
        discoveryTags = (work.workRelationships + work.workCharacters + work.workFreeforms),
        relationships = work.workRelationships,
        characters = work.workCharacters,
        freeforms = work.workFreeforms,
        warnings = work.workWarnings,
        categories = work.workCategories,
        rating = work.rating,
        isComplete = work.knownCompletion,
        wordCount = work.wordCount,
        chapters = work.chapters,
        kudos = work.kudos,
        comments = work.comments,
        bookmarks = work.bookmarks,
        hits = work.hits,
        language = work.language,
        isFavorite = work.isFavorite,
        obscured = obscured,
        selecting = selecting,
        selected = selected,
        expandAll = expandAll,
        onClick = { onOpenWork(work.id) },
        onSelect = onSelect,
        onReveal = onReveal,
        onTagClick = onTagClick,
        onTagSearch = onTagSearch,
        onLongClick = onLongClick,
        showsZeroStats = showsZeroStats,
        mutedHistory = mutedHistory,
        neutralCard = neutralCard,
        ledger = ledger,
        dateText = if (libraryLedger != null) {
            io.github.cidy02.kudos.works.detail.WorkDetailDates.displayAbbreviatedDate(
                work.dateUpdated.trim(), java.util.Locale.getDefault()
            )
        } else "",
        footer = footer,
        rankingSignal = rankingSignal,
        savedWork = true,
        // iOS `WorkRow.standardRow` hands `WorkPlainRow` the same 2x2 grid as an AO3 card.
        showsStatusTray = true,
        modifier = modifier.downloadDimmed(if (downloadFraction != null) 1f else 0f),
        leadingProgress = if (libraryLedger == null && (downloadFraction != null || work.hasStartedReading)) {
            {
                WorkReadingOrDownloadRing(
                    downloadFraction = downloadFraction,
                    progress = work.readingProgressFraction(),
                    state = null,
                    diameter = 48.dp,
                    modifier = Modifier.padding(start = 16.dp)
                )
            }
        } else null,
        chapterBarLayout = chapterBarLayout,
        chapterProgressLabel = chapterProgressLabel,
        newChapterCount = newChapterCount,
        libraryLedger = libraryLedger,
        circularSelection = circularSelection
    )
}
