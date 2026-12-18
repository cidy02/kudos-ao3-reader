package io.github.cidy02.kudos.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.automirrored.filled.Notes
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.ViewDay
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.compactCount
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import java.text.NumberFormat

internal const val LibraryShelfLimit = 12

internal val LibraryUiState.libraryAllWorksCount: Int
    get() = collectionMembers.count { !it.item.work.isQueueOnlyWork && !it.item.work.isDeleted }

internal fun libraryShelfCounts(
    state: LibraryUiState,
    userQueueCount: Int,
    importedCount: Int = libraryImportedShelf(state).size
): Map<LibraryShelf, Int> =
    LibraryShelf.entries.associateWith { shelf ->
        when (shelf) {
            LibraryShelf.Collections -> state.collections.size
            LibraryShelf.Queues -> userQueueCount
            LibraryShelf.Imported -> importedCount
            else -> shelfKind(shelf).items(state).size
        }
    }

internal data class LibraryHeaderFacts(
    val workCount: Int,
    val downloadedCount: Int,
    val byteText: String
)

internal fun libraryImportedShelf(state: LibraryUiState): List<LibraryDisplayItem> =
    LibraryQuery.filterOnly(LibrarySectionKind.Imported.items(state), state.searchQuery, state.filters)

private fun workCountPhrase(count: Int) = "$count ${if (count == 1) "work" else "works"}"

internal fun libraryShelfTally(
    visibleCount: Int,
    totalCount: Int,
    order: String,
    grid: Boolean,
    filtered: Boolean,
    selectedCount: Int?
): String {
    if (selectedCount != null) {
        val tally = "$selectedCount of $visibleCount selected"
        return if (filtered || order.isEmpty()) tally else "$tally · $order"
    }
    if (filtered && visibleCount == 0 && totalCount > 0) {
        return "${workCountPhrase(totalCount)} · none match the current filters"
    }
    val tally = workCountPhrase(visibleCount)
    return when {
        grid -> "$tally · Grid"
        filtered || order.isEmpty() -> tally
        else -> "$tally · $order"
    }
}

@Composable
internal fun LibraryAllWorksLink(facts: LibraryHeaderFacts, onOpen: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val works = workCountPhrase(facts.workCount)
    val detail = " · ${facts.downloadedCount} downloaded · ${facts.byteText}"
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onOpen)
            .heightIn(min = 48.dp).padding(horizontal = 16.dp)
            .semantics { contentDescription = "All Works, $works$detail" },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = tokens.primaryInk, fontWeight = FontWeight.SemiBold)) { append(works) }
                append(detail)
            },
            color = tokens.secondaryInk,
            fontSize = 15.sp,
            modifier = Modifier.weight(1f, fill = false)
        )
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(16.dp), tint = tokens.tertiaryInk)
    }
}

/**
 * iOS `libraryHeaderLink` in Select: "N of M selected" in place of the All Works link, M being the
 * works Select may act on (`WorkSelectionTitle.count`).
 */
@Composable
internal fun LibrarySelectionCountLine(selected: Int, selectable: Int) {
    val tokens = LocalKudosTokens.current
    val label = LibrarySelection.countLine(selected, selectable)
    Text(
        buildAnnotatedString {
            withStyle(SpanStyle(color = tokens.primaryInk, fontWeight = FontWeight.SemiBold)) { append("$selected ") }
            append("of $selectable selected")
        },
        color = tokens.secondaryInk,
        fontSize = 15.sp,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp)
            .wrapContentHeight(Alignment.CenterVertically)
            .clearAndSetSemantics { contentDescription = label }
    )
}

@Composable
internal fun LibraryShelfHeader(
    title: String,
    count: String? = null,
    actionTitle: String = "See All",
    onAction: (() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val stacked = isAccessibilityFontScale()
    val heading: @Composable () -> Unit = {
        Text(title, color = tokens.primaryInk, fontSize = 20.sp, fontWeight = FontWeight.Bold)
    }
    val figure: @Composable () -> Unit = {
        count?.let { Text(it, color = tokens.secondaryInk, fontSize = 15.sp) }
    }
    val action: @Composable () -> Unit = {
        if (onAction != null) {
            Text(
                actionTitle,
                color = tokens.accentInk,
                fontSize = 16.sp,
                modifier = Modifier.then(if (stacked) Modifier.fillMaxWidth() else Modifier)
                    .clickable(role = Role.Button, onClick = onAction)
                    .semantics { contentDescription = "$actionTitle $title" }
                    .heightIn(min = 48.dp).widthIn(min = 48.dp)
                    .wrapContentHeight(Alignment.CenterVertically)
            )
        }
    }
    if (stacked) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            heading()
            figure()
            action()
        }
    } else {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                Modifier.weight(1f),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Box(Modifier.weight(1f, fill = false)) { heading() }
                Box { figure() }
            }
            action()
        }
    }
}

@Composable
internal fun LibraryShelfCount(count: Int, compact: Boolean = false, prominent: Boolean = false) {
    val tokens = LocalKudosTokens.current
    Text(
        if (compact) count.compactCount() else NumberFormat.getIntegerInstance().format(count),
        color = if (prominent) tokens.primaryInk else tokens.secondaryInk,
        fontSize = if (prominent) 20.sp else 16.sp,
        fontWeight = if (prominent) FontWeight.Bold else FontWeight.Normal,
        style = TextStyle(fontFeatureSettings = "tnum")
    )
}

@Composable
private fun libraryShelfTileFill(): Color = LocalKudosTokens.current.let {
    if (it.theme == ReaderTheme.Light) Color(0xFFF2F2F7) else it.cardFill
}

@Composable
internal fun LibraryShelfGlyph(shelf: LibraryShelf?) {
    val (icon, color) = when (shelf) {
        LibraryShelf.Favourites -> Icons.Filled.Star to 0xFFE0A100
        LibraryShelf.Collections -> Icons.Filled.ViewDay to 0xFF9C2F6B
        LibraryShelf.Downloaded -> Icons.Filled.ArrowDownward to 0xFF5856D6
        LibraryShelf.WantToRead -> Icons.Filled.Bookmark to 0xFF1E63C8
        LibraryShelf.ReadingNow -> Icons.AutoMirrored.Filled.MenuBook to 0xFFE07000
        LibraryShelf.Finished -> Icons.Filled.Check to 0xFF2F8F3A
        LibraryShelf.Queues -> Icons.AutoMirrored.Filled.Notes to 0xFF7B3FA0
        LibraryShelf.History -> Icons.Filled.Schedule to 0xFF6C6C70
        LibraryShelf.Imported -> Icons.Filled.Description to 0xFF6C6C70
        null -> Icons.Filled.GridView to 0xFF6C6C70
    }
    Box(Modifier.size(30.dp).background(Color(color), CircleShape), contentAlignment = Alignment.Center) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(16.dp), tint = Color.White)
    }
}

@Composable
internal fun LibraryShelfButtons(
    buttons: List<LibraryShelf>,
    counts: Map<LibraryShelf, Int>,
    onOpen: (LibraryShelf) -> Unit,
    onEditShelves: (() -> Unit)?
) {
    if (buttons.isEmpty()) return
    val tokens = LocalKudosTokens.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        LibraryShelfHeader("Shelves", actionTitle = "Edit", onAction = onEditShelves)
        BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            val columns = when {
                isAccessibilityFontScale() -> 1
                maxWidth >= 568.dp -> 3
                else -> 2
            }
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                buttons.chunked(columns).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        row.forEach { shelf ->
                            val count = counts[shelf] ?: 0
                            Column(
                                Modifier.weight(1f).clip(RoundedCornerShape(16.dp))
                                    .background(libraryShelfTileFill())
                                    .clickable(role = Role.Button) { onOpen(shelf) }
                                    .semantics { contentDescription = "${shelf.displayTitle}, $count" }
                                    .heightIn(min = 62.dp).padding(horizontal = 12.dp, vertical = 9.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                    LibraryShelfGlyph(shelf)
                                    Spacer(Modifier.weight(1f))
                                    LibraryShelfCount(count, compact = true, prominent = true)
                                }
                                Text(shelf.displayTitle, color = tokens.primaryInk, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
    }
}

@Composable
internal fun LibraryDashboardShelf(
    title: String,
    count: Int,
    emptyMessage: String,
    onSeeAll: () -> Unit,
    countText: String = NumberFormat.getIntegerInstance().format(count),
    emptyIcon: ImageVector? = null,
    emptyAction: String? = null,
    content: @Composable () -> Unit
) {
    val tokens = LocalKudosTokens.current
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        LibraryShelfHeader(title, countText, onAction = if (count > 0) onSeeAll else null)
        if (count > 0) {
            content()
        } else {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    emptyIcon?.let { Icon(it, null, Modifier.size(16.dp), tint = tokens.tertiaryInk) }
                    Text(emptyMessage, color = tokens.secondaryInk, fontSize = 15.sp)
                }
                if (emptyAction != null) TextButton(onSeeAll) { Text(emptyAction) }
            }
        }
    }
}

@Composable
internal fun <T> LibraryShelfCarousel(
    title: String,
    values: List<T>,
    key: (T) -> Any,
    spacing: Dp = 12.dp,
    onSeeAll: () -> Unit,
    card: @Composable (T, Modifier) -> Unit
) {
    val tokens = LocalKudosTokens.current
    val shown = values.take(LibraryShelfLimit)
    val extra = values.size - shown.size
    val stacked = isAccessibilityFontScale()
    val more: @Composable (Modifier) -> Unit = { modifier ->
        Column(
            modifier.heightIn(min = if (stacked) 48.dp else 166.dp)
                .clip(RoundedCornerShape(16.dp)).background(libraryShelfTileFill())
                .clickable(role = Role.Button, onClick = onSeeAll)
                .semantics { contentDescription = "$extra more in $title" }
                .padding(8.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text("+${extra.compactCount()}", fontSize = 22.sp, fontWeight = FontWeight.Bold, color = tokens.accentInk)
            Text("more", fontSize = 15.sp, color = tokens.accentInk)
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(16.dp), tint = tokens.accentInk)
        }
    }
    if (stacked) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(spacing)) {
            shown.forEach { value -> androidx.compose.runtime.key(key(value)) { card(value, Modifier.fillMaxWidth()) } }
            if (extra > 0) more(Modifier.fillMaxWidth())
        }
    } else {
        LazyRow(
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(spacing)
        ) {
            items(shown, key = key) { card(it, Modifier) }
            if (extra > 0) item { more(Modifier.width(96.dp)) }
        }
    }
}
