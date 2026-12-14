package io.github.cidy02.kudos.home

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.account.SubscriptionWatermarks
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.ui.components.ChapterBarLayout
import io.github.cidy02.kudos.ui.components.ChapterBarModel
import io.github.cidy02.kudos.ui.components.ChapterBarScale
import io.github.cidy02.kudos.ui.components.ChapterBars
import io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment
import io.github.cidy02.kudos.ui.components.LocalWorkSymbolPlacement
import io.github.cidy02.kudos.ui.components.RemoteWorkActionFrame
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.RevealCapsule
import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import io.github.cidy02.kudos.ui.subject.UpdateMarker
import io.github.cidy02.kudos.ui.subject.WorkSelectionBubble
import io.github.cidy02.kudos.ui.subject.downloadDimmed
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.rememberWorkDownloadFraction
import io.github.cidy02.kudos.works.CanonicalWorkMerge
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.works.detail.WorkDetailDates
import io.github.cidy02.kudos.works.rememberChapterLengths

@Composable
internal fun HomeNewChaptersSection(
    works: List<LibraryDisplayItem>,
    onSeeAll: () -> Unit,
    row: @Composable (LibraryDisplayItem) -> Unit
) {
    val kind = HomeSectionKind.RecentlyUpdated
    val more = works.size - HomeBoardCopy.newChapterRowLimit
    val inset = homeChapterRowInset()
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        HomeReadingHeader(kind.title, count = works.size, onSeeAll = onSeeAll.takeIf { more > 0 })
        if (works.isEmpty()) {
            HomeSectionEmpty(kind.emptyMessage, HomeEmptyIcons.updated)
        } else {
            Column {
                works.take(HomeBoardCopy.newChapterRowLimit).forEachIndexed { index, item ->
                    key(item.item.work.id) {
                        if (index > 0) HomeLedgerDivider(inset)
                        row(item)
                    }
                }
                if (more > 0) {
                    HomeLedgerDivider(inset)
                    HomeListMoreRow(HomeBoardCopy.moreUpdatesLabel(more), inset, onSeeAll)
                }
            }
        }
    }
}

@Composable
internal fun HomeSubscriptionsSection(
    state: HomeUiState,
    reveal: PrivacyRevealState,
    downloadQueue: DownloadQueue?,
    onOpenRemote: (AO3WorkSummary) -> Unit,
    onRevealRemote: (AO3WorkSummary) -> Unit,
    onOpenFollowing: () -> Unit,
    localRow: @Composable (LibraryDisplayItem, Boolean) -> Unit
) {
    // Auth and the cached page come from separate flows during sign-out.
    val subscriptions = state.subscriptions.takeIf { state.isSignedIn }.orEmpty()
    val showSkeleton = state.isSignedIn && state.subscriptionsLoading && subscriptions.isEmpty()
    val localById = remember(state.visibleItems) { state.visibleItems.associateBy { it.item.work.id } }
    val merged = remember(subscriptions, state.visibleItems) {
        CanonicalWorkMerge.remoteLed(subscriptions, state.visibleItems.map { it.item.work })
    }
    val environment = LocalWorkRowEnvironment.current?.takeIf { it.loaded }
    val shown = merged.mapNotNull { entry ->
        val match = entry.local ?: environment?.index?.findMatch(entry.remote)
        val visibility = LibraryPrivacy.remoteRowVisibility(
            entry.remote.id.toString(), entry.remote.rating, match, state.privacy, reveal
        )
        if (visibility == LibraryPrivacyVisibility.Hidden) null else entry to visibility
    }
    val totalKnown = state.isSignedIn && state.subscriptionsExactCount != null
    val more = shown.size - HomeBoardCopy.subscriptionRowLimit
    val hasMore = more > 0 || (!totalKnown && subscriptions.isNotEmpty())
    val inset = homeChapterRowInset()
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        HomeReadingHeader(
            title = "Subscriptions",
            count = shown.size.takeIf { totalKnown && !showSkeleton },
            onSeeAll = onOpenFollowing.takeIf { hasMore }
        )
        when {
            showSkeleton -> SubjectSkeletonList("Loading Subscriptions", count = 2, scrollable = false)
            shown.isEmpty() -> {
                HomeSectionEmpty(
                    message = if (subscriptions.isNotEmpty()) {
                        "No subscriptions to show."
                    } else {
                        HomeSubscriptionsCopy.emptyMessage(state.isSignedIn, state.subscriptionsLoadFailed)
                    },
                    icon = HomeEmptyIcons.subscriptions
                )
                if (hasMore) HomeListMoreRow("More subscriptions", inset, onOpenFollowing)
            }
            else -> {
                val context = LocalContext.current
                val watermarks = remember(context, subscriptions) {
                    SubscriptionWatermarks.load(context, SubscriptionWatermarks.NAMESPACE_SUBSCRIPTIONS)
                }
                Column {
                    shown.take(HomeBoardCopy.subscriptionRowLimit).forEachIndexed { index, (entry, visibility) ->
                        key(entry.remote.id) {
                            if (index > 0) HomeLedgerDivider(inset)
                            val local = entry.local?.let { localById[it.id] }
                            if (local != null) {
                                localRow(local, visibility == LibraryPrivacyVisibility.Obscured)
                            } else {
                                val summary = entry.remote
                                val newCount = SubscriptionWatermarks.newChapterCount(summary, watermarks)
                                if (environment != null) {
                                    RemoteWorkActionFrame(summary, environment, onOpenRemote) { matched, obscured, click, longClick ->
                                        Box(
                                            Modifier.combinedClickable(
                                                onClick = click,
                                                onLongClick = longClick.takeUnless { obscured }
                                            )
                                        ) {
                                            if (matched != null) {
                                                HomeChapterWorkRow(matched, obscured, downloadQueue)
                                            } else {
                                                HomeRemoteChapterRow(summary, newCount, obscured)
                                            }
                                        }
                                    }
                                } else {
                                    val obscured = visibility == LibraryPrivacyVisibility.Obscured
                                    Box(Modifier.clickable { if (obscured) onRevealRemote(summary) else onOpenRemote(summary) }) {
                                        HomeRemoteChapterRow(summary, newCount, obscured)
                                    }
                                }
                            }
                        }
                    }
                    if (hasMore) {
                        HomeLedgerDivider(inset)
                        val label = if (totalKnown) "$more more" else "More subscriptions"
                        HomeListMoreRow(label, inset, onOpenFollowing)
                    }
                }
            }
        }
    }
}

@Composable
private fun homeChapterRowInset() =
    if (isAccessibilityFontScale() || LocalWorkSymbolPlacement.current == WorkSymbolPlacement.UnderTitle) 16.dp else 79.dp

@Composable
internal fun HomeChapterWorkRow(
    work: SavedWork,
    obscured: Boolean,
    downloadQueue: DownloadQueue?,
    isSelecting: Boolean = false,
    isSelected: Boolean = false,
    isNewChapter: Boolean = false
) {
    if (obscured) {
        HomeObscuredChapterRow(isSelecting, isSelected)
        return
    }
    val chapterLengths = rememberChapterLengths(work)
    val update = HomeFacts.updateFooter(work) ?: "Updated".takeIf { isNewChapter }
    val newCount = if (work.hasUpdate) work.postedChapterCount - (work.knownChapterCount ?: work.postedChapterCount) else 0
    HomeChapterRow(
        title = work.title,
        author = work.author,
        fandoms = work.workFandoms,
        dateUpdated = work.dateUpdated,
        rating = work.rating,
        categories = work.workCategories,
        warnings = work.workWarnings,
        isComplete = work.knownCompletion,
        layout = ChapterBarModel.layout(
            chapters = work.chapters,
            progress = work.readingProgressFraction(),
            isFinished = work.isFinished,
            weights = chapterLengths?.positions,
            heights = chapterLengths?.words,
            newChapterCount = newCount,
            scale = ChapterBarScale.Row
        ),
        update = update,
        preservationBadge = work.preservationBadge,
        isSelecting = isSelecting,
        isSelected = isSelected,
        modifier = Modifier.downloadDimmed(if (rememberWorkDownloadFraction(work, downloadQueue) != null) 1f else 0f)
    )
}

@Composable
private fun HomeRemoteChapterRow(work: AO3WorkSummary, newCount: Int, obscured: Boolean) {
    if (obscured) {
        HomeObscuredChapterRow()
        return
    }
    HomeChapterRow(
        title = work.title,
        author = work.authorText,
        fandoms = work.fandoms,
        dateUpdated = work.updatedDate,
        rating = work.rating,
        categories = work.categories,
        warnings = work.warnings,
        isComplete = work.isComplete,
        layout = ChapterBarModel.layout(
            chapters = work.chapters,
            progress = null,
            weights = null,
            newChapterCount = newCount,
            scale = ChapterBarScale.Row
        ),
        update = if (newCount > 0) "+$newCount new" else null
    )
}

@Composable
private fun HomeObscuredChapterRow(isSelecting: Boolean = false, isSelected: Boolean = false) {
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 78.dp)
            .background(LocalKudosTokens.current.theme.cardSurface)
            .padding(horizontal = 16.dp, vertical = 10.dp)
            .semantics {
                contentDescription = LibraryPrivacy.HIDDEN_WORK_TITLE
                if (isSelecting) selected = isSelected
            }
    ) {
        if (isSelecting) {
            WorkSelectionBubble(isSelected, Modifier.align(Alignment.CenterStart))
        } else {
            RevealCapsule(Modifier.align(Alignment.Center))
        }
    }
}

@Composable
private fun HomeChapterRow(
    title: String,
    author: String,
    fandoms: List<String>,
    dateUpdated: String,
    rating: String,
    categories: List<String>,
    warnings: List<String>,
    isComplete: Boolean?,
    layout: ChapterBarLayout,
    update: String?,
    preservationBadge: String? = null,
    modifier: Modifier = Modifier,
    isSelecting: Boolean = false,
    isSelected: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val symbolsBeside = LocalWorkSymbolPlacement.current == WorkSymbolPlacement.Beside
    val metaText = remember(author, fandoms, dateUpdated) {
        listOfNotNull(
            author.trim().takeIf { it.isNotEmpty() },
            HomeFacts.primaryFandom(fandoms),
            dateUpdated.trim().takeIf { it.isNotEmpty() }?.let(WorkDetailDates::displayDate)
        ).joinToString(" · ")
    }
    val symbols: @Composable (HomeStatusArrangement) -> Unit = { arrangement ->
        HomeStatusTray(
            rating = rating,
            categories = categories,
            warnings = warnings,
            isComplete = isComplete,
            arrangement = arrangement,
            tileSize = if (arrangement == HomeStatusArrangement.Grid) 24.dp else 18.dp,
            announces = true
        )
    }
    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 11.dp)
            .then(if (isSelecting) Modifier.semantics { selected = isSelected } else Modifier),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (isSelecting) WorkSelectionBubble(isSelected)
        if (symbolsBeside && !large) symbols(HomeStatusArrangement.Grid)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                title,
                color = tokens.primaryInk,
                fontSize = 17.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = if (large) Int.MAX_VALUE else 1,
                overflow = if (large) TextOverflow.Clip else TextOverflow.Ellipsis
            )
            if (!symbolsBeside || large) symbols(HomeStatusArrangement.Row)
            if (!layout.isEmpty) {
                ChapterBars(layout, modifier = Modifier.fillMaxWidth(), scale = ChapterBarScale.Row, height = 16.dp)
            }
            if (metaText.isNotEmpty()) {
                Text(
                    metaText,
                    color = tokens.secondaryInk,
                    fontSize = 13.sp,
                    lineHeight = 16.sp,
                    maxLines = if (large) Int.MAX_VALUE else 1,
                    overflow = if (large) TextOverflow.Clip else TextOverflow.Ellipsis
                )
            }
            if (preservationBadge != null) {
                Text(preservationBadge, color = tokens.secondaryInk, fontSize = 11.sp, lineHeight = 14.sp)
            }
            if (large && update != null) UpdateMarker(update, confirmed = update != "Updated")
        }
        if (!large && update != null) UpdateMarker(update, confirmed = update != "Updated")
    }
}
