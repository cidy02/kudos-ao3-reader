package io.github.cidy02.kudos.home

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.library.ReadingQueueSections
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.publicationProgress
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.QueueCardPress
import io.github.cidy02.kudos.library.QueueProgressStrip
import io.github.cidy02.kudos.library.ReadingQueueFacts
import io.github.cidy02.kudos.library.queuePalette
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.ui.components.ChapterBarGeometry
import io.github.cidy02.kudos.ui.components.CoverStack
import io.github.cidy02.kudos.ui.components.CoverStackKind
import io.github.cidy02.kudos.ui.components.CoverStackLayout
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.works.rememberChapterLengths
import java.text.NumberFormat
import kotlin.math.roundToInt

internal data class HomeQueuePreview(
    val rows: List<Pair<ReadingQueue, List<SavedWork>>> = emptyList(),
    val total: Int = 0,
    /** LIB-5: each row's memberships by work id, for iOS's sections (New, Waiting). */
    val memberships: Map<String, Map<String, ReadingQueueMembership>> = emptyMap()
) {
    companion object {
        suspend fun load(
            queues: List<ReadingQueue>,
            membershipsFor: (suspend (String) -> List<ReadingQueueMembership>)? = null,
            worksFor: suspend (String) -> List<SavedWork>
        ): HomeQueuePreview {
            val custom = queues.filter { it.kindRaw == ReadingQueueKind.CUSTOM && !it.isDeleted }
                .sortedBy { it.sortOrder }
            val shown = custom.take(HomeBoardCopy.queueRowLimit)
            return HomeQueuePreview(
                rows = shown.map { it to worksFor(it.id) },
                total = custom.size,
                memberships = if (membershipsFor == null) emptyMap() else shown.associate { queue ->
                    queue.id to membershipsFor(queue.id).associateBy { it.workID }
                }
            )
        }
    }
}

@Composable
internal fun HomeQueuesSection(
    preview: HomeQueuePreview,
    visibility: (SavedWork) -> LibraryPrivacyVisibility,
    onOrganise: () -> Unit,
    onOpenQueue: (String) -> Unit,
    onStart: (SavedWork) -> Unit,
    onEdit: (ReadingQueue) -> Unit,
    onPin: (ReadingQueue) -> Unit,
    onDelete: (ReadingQueue) -> Unit
) {
    val more = preview.total - preview.rows.size
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        HomeReadingHeader(
            title = HomeBoardCopy.queuesTitle,
            actionTitle = HomeBoardCopy.queuesActionTitle,
            onSeeAll = onOrganise.takeIf { preview.total > 0 }
        )
        if (preview.rows.isEmpty()) {
            HomeSectionEmpty("No reading queues yet.", HomeEmptyIcons.queues)
        } else {
            Column {
                preview.rows.forEachIndexed { index, (queue, works) ->
                    key(queue.id) {
                        if (index > 0) HomeLedgerDivider(start = 16.dp, end = 16.dp)
                        HomeQueueCard(
                            queue = queue,
                            works = works,
                            memberships = preview.memberships[queue.id].orEmpty(),
                            visibility = visibility,
                            onOpen = { onOpenQueue(queue.id) },
                            onStart = onStart,
                            onEdit = { onEdit(queue) },
                            onPin = { onPin(queue) },
                            onDelete = { onDelete(queue) }
                        )
                    }
                }
                if (more > 0) {
                    HomeLedgerDivider(start = 16.dp, end = 16.dp)
                    HomeListMoreRow(HomeBoardCopy.moreQueuesLabel(more), 80.dp, onOrganise)
                }
            }
        }
    }
}

@Composable
private fun HomeQueueCard(
    queue: ReadingQueue,
    works: List<SavedWork>,
    memberships: Map<String, ReadingQueueMembership>,
    visibility: (SavedWork) -> LibraryPrivacyVisibility,
    onOpen: () -> Unit,
    onStart: (SavedWork) -> Unit,
    onEdit: () -> Unit,
    onPin: () -> Unit,
    onDelete: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val visible = works.filter { visibility(it) == LibraryPrivacyVisibility.Visible }
    // LIB-5, iOS `HomeQueueRow.resolveState`: up next is the lead of In line, never a New or
    // Waiting work. A work with no membership row read (older callers) counts as In line.
    val members = visible.map { work ->
        (memberships[work.id] ?: ReadingQueueMembership(queueID = queue.id, workID = work.id)) to work
    }.let { if (memberships.isEmpty()) it else ReadingQueueSections.ordered(it) }
    val partition = ReadingQueueSections.partition(members)
    val upNext = partition.upNext?.work
    val backs = (listOfNotNull(upNext) + partition.inLineRest.map { it.work }).take(CoverStackLayout.maxBacks)
    val palette = queuePalette(tokens.theme, queue)
    val progress = remember(works) { ReadingQueueFacts.progress(works) }
    val fills = remember(works) {
        works.map {
            when {
                it.isFinished -> 1f
                it.isInProgress -> (it.readingProgressFraction() ?: 0.45).coerceIn(0.0, 1.0).toFloat()
                else -> 0f
            }
        }
    }
    // The legacy chapter ratio can be positive for a multi-chapter work that was never opened.
    val resume = upNext != null && (
        upNext.isInProgress || (upNext.publicationProgress ?: 0.0) > 0.0 ||
            (upNext.hasStartedReading && (upNext.readingProgressFraction() ?: 0.0) > 0.0)
    )
    val metadata = upNext?.let { homeQueueMetadata(it, resume) }.orEmpty()
    val lines = if (large) Int.MAX_VALUE else 1

    val details: @Composable (Modifier) -> Unit = { modifier ->
        QueueCardPress(queue, true, onOpen, onEdit, onPin, onDelete, modifier) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = if (large) Alignment.Top else Alignment.CenterVertically
            ) {
                CoverStack(
                    kind = CoverStackKind.Queue,
                    name = queue.displayName,
                    hue = queue.hue,
                    pickedHex = queue.colorHex,
                    backs = backs,
                    width = 52.dp,
                    height = 52.dp,
                    identity = queue.id
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(
                        queue.displayName, color = palette.accent, fontSize = 13.sp, lineHeight = 16.sp,
                        fontWeight = FontWeight.SemiBold, maxLines = lines,
                        overflow = if (large) TextOverflow.Clip else TextOverflow.Ellipsis
                    )
                    val title = when {
                        upNext != null -> upNext.title
                        works.isEmpty() -> "Empty queue"
                        visible.isEmpty() -> "Works hidden"
                        else -> ReadingQueueSections.homeEmptyLabel(partition)
                    }
                    Text(
                        title, color = if (upNext == null) tokens.secondaryInk else tokens.primaryInk,
                        fontSize = 17.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = lines,
                        overflow = if (large) TextOverflow.Clip else TextOverflow.Ellipsis
                    )
                    if (upNext != null) {
                        val left = "${progress.total - progress.finished} to go"
                        if (large) {
                            QueueProgressStrip(progress, palette, height = 4.dp, fills = fills)
                            Text(left, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 14.sp)
                        } else {
                            Row(
                                Modifier.padding(vertical = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                QueueProgressStrip(progress, palette, Modifier.weight(1f), height = 4.dp, fills = fills)
                                Text(left, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 14.sp, maxLines = 1)
                            }
                        }
                        if (metadata.isNotEmpty()) {
                            Text(
                                metadata, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 16.sp,
                                maxLines = lines, overflow = if (large) TextOverflow.Clip else TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
    val inset = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 11.dp)
    if (large) {
        Column(inset, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            details(Modifier.fillMaxWidth())
            if (upNext != null) HomeQueueStart(upNext, resume, Modifier.align(Alignment.End), onStart)
        }
    } else {
        Row(inset, horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            details(Modifier.weight(1f))
            if (upNext != null) HomeQueueStart(upNext, resume, Modifier, onStart)
        }
    }
}

@Composable
private fun HomeQueueStart(work: SavedWork, resume: Boolean, modifier: Modifier, onStart: (SavedWork) -> Unit) {
    val tokens = LocalKudosTokens.current
    val action = if (resume) "Resume" else "Start"
    Box(
        modifier
            .heightIn(min = 48.dp)
            .widthIn(min = 48.dp)
            .clip(CircleShape)
            .clickable(role = Role.Button) { onStart(work) }
            .semantics { contentDescription = "$action ${work.title}" },
        contentAlignment = Alignment.Center
    ) {
        Text(
            action,
            modifier = Modifier
                .heightIn(min = 34.dp)
                .background(tokens.accent.copy(alpha = 0.10f), CircleShape)
                .padding(horizontal = 14.dp, vertical = 7.dp),
            color = tokens.accentInk,
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold
        )
    }
}

@Composable
private fun homeQueueMetadata(work: SavedWork, resume: Boolean): String {
    val author = work.author.trim()
    val weights = if (resume) rememberChapterLengths(work)?.positions?.map(Int::toDouble) else null
    return buildList {
        if (author.isNotEmpty()) add(author)
        if (resume) {
            val progress = work.readingProgressFraction()
            if (progress != null && progress > 0.0 && work.postedChapterCount > 0) {
                add("Ch ${ChapterBarGeometry.readingChapter(work.postedChapterCount, progress, weights)}")
            } else if (work.chapters.isNotBlank()) {
                add("Ch ${work.chapters}")
            }
        } else {
            if (work.wordCount > 0) {
                add("${NumberFormat.getIntegerInstance().format(work.wordCount)} words")
                val minutes = (work.wordCount / 1000.0).roundToInt().coerceAtLeast(1) * 5
                val hours = minutes / 60
                val rest = minutes % 60
                add(
                    when {
                        hours == 0 -> "about $rest min"
                        rest == 0 -> "about $hours h"
                        else -> "about $hours h $rest min"
                    }
                )
            }
            if (!work.hasEpub) add("not downloaded")
        }
    }.joinToString(" · ")
}
