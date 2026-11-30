package io.github.cidy02.kudos.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ViewCarousel
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.RemoveCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.github.cidy02.kudos.core.model.LibraryPageArrangement
import io.github.cidy02.kudos.core.model.LibraryShelf
import io.github.cidy02.kudos.core.model.LibraryStyleCarousel
import io.github.cidy02.kudos.core.model.LibraryStyleList
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale

internal typealias ArrangementEdit = (LibraryPageArrangement) -> LibraryPageArrangement

/** Move the shelf [id] to where [targetId] is, in whatever the latest stored layout is. */
internal fun moveSectionTo(id: String, targetId: String): ArrangementEdit = { cur ->
    val from = cur.sections.indexOfFirst { it.id == id }
    val to = cur.sections.indexOfFirst { it.id == targetId }
    if (from < 0 || to < 0) cur else cur.movingSection(from, to)
}

internal fun moveButtonTo(id: String, targetId: String): ArrangementEdit = { cur ->
    val from = cur.buttons.indexOf(id)
    val to = cur.buttons.indexOf(targetId)
    if (from < 0 || to < 0) cur else cur.movingButton(from, to)
}

@Composable
internal fun LibraryEditShelvesDialog(
    arrangement: LibraryPageArrangement,
    // Null when the caller has no library counts (Settings › Library): the rows then show none.
    counts: Map<LibraryShelf, Int>? = null,
    allWorksCount: Int? = null,
    onEdit: (ArrangementEdit) -> Unit,
    onDismiss: () -> Unit
) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        LibraryEditShelvesContent(arrangement, counts, allWorksCount, onEdit, onDismiss)
    }
}

@Composable
internal fun LibraryEditShelvesContent(
    arrangement: LibraryPageArrangement,
    // Null when the caller has no library counts (Settings › Library): the rows then show none.
    counts: Map<LibraryShelf, Int>? = null,
    allWorksCount: Int? = null,
    onEdit: (ArrangementEdit) -> Unit,
    onDismiss: () -> Unit
) {
    // Keep newer IDs in the persisted arrangement so they can round-trip.
    val sections = arrangement.sections.mapNotNull { section ->
        LibraryShelf.fromId(section.id)?.let { it to section }
    }
    val buttons = arrangement.buttons.mapNotNull(LibraryShelf::fromId)
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    Surface(Modifier.fillMaxSize(), color = tokens.formSheetGround) {
        Column(Modifier.windowInsetsPadding(WindowInsets.systemBars)) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(onClick = onDismiss) { Icon(Icons.Filled.Close, "Close") }
                Text("Edit Shelves", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                IconButton(onClick = onDismiss) { Icon(Icons.Filled.Check, "Done", tint = tokens.accentInk) }
            }
            LazyColumn(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                item { EditHeader("On the Library page") }
                if (sections.isEmpty()) item { EditNote("Nothing is on the page. Add a shelf below.") }
                items(sections.size, key = { "section-${sections[it].first.id}" }) { i ->
                    val (shelf, section) = sections[i]
                    val up = sections.getOrNull(i - 1)?.first
                    val down = sections.getOrNull(i + 1)?.first
                    EditRow(
                        shelf = shelf,
                        onUp = up?.let { { onEdit(moveSectionTo(shelf.id, it.id)) } },
                        onDown = down?.let { { onEdit(moveSectionTo(shelf.id, it.id)) } },
                        actionIcon = Icons.Filled.RemoveCircle,
                        actionTint = tokens.destructive,
                        actionLabel = "Remove ${shelf.displayTitle} from the Library page",
                        onAction = { onEdit { it.removingFromPage(shelf.id) } },
                        style = section.style,
                        onStyle = { style -> onEdit { it.settingStyle(shelf.id, style) } }
                    )
                }
                item { EditHeader("As shelf buttons") }
                if (buttons.isEmpty()) item { EditNote("Every shelf is on the page.") }
                items(buttons.size, key = { "button-${buttons[it].id}" }) { i ->
                    val shelf = buttons[i]
                    val up = buttons.getOrNull(i - 1)
                    val down = buttons.getOrNull(i + 1)
                    EditRow(
                        shelf = shelf,
                        onUp = up?.let { { onEdit(moveButtonTo(shelf.id, it.id)) } },
                        onDown = down?.let { { onEdit(moveButtonTo(shelf.id, it.id)) } },
                        actionIcon = Icons.Filled.AddCircle,
                        actionTint = if (tokens.theme.isDarkFamily) Color(0xFF79CA81) else Color(0xFF2F8F3A),
                        actionLabel = "Show ${shelf.displayTitle} on the Library page",
                        onAction = { onEdit { it.addingToPage(shelf.id) } },
                        count = counts?.get(shelf)
                    )
                }
                item {
                    val modifier = Modifier.padding(vertical = 12.dp).fillMaxWidth()
                        .background(tokens.cardFill, RoundedCornerShape(12.dp)).padding(12.dp)
                    if (large) {
                        Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            LibraryShelfGlyph(null)
                            AllWorksNote()
                            allWorksCount?.let { LibraryShelfCount(it) }
                        }
                    } else {
                        Row(modifier, verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            LibraryShelfGlyph(null)
                            AllWorksNote(Modifier.weight(1f))
                            allWorksCount?.let { LibraryShelfCount(it) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EditHeader(text: String) {
    Text(text, color = LocalKudosTokens.current.secondaryInk, style = MaterialTheme.typography.titleSmall,
        modifier = Modifier.padding(top = 12.dp, bottom = 6.dp))
}

@Composable
private fun EditNote(text: String) {
    Text(text, color = LocalKudosTokens.current.secondaryInk, style = MaterialTheme.typography.bodyMedium,
        modifier = Modifier.padding(vertical = 6.dp))
}

@Composable
private fun AllWorksNote(modifier: Modifier = Modifier) {
    Column(modifier) {
        Text("All Works", style = MaterialTheme.typography.bodyLarge)
        Text("Always in the Library header", style = MaterialTheme.typography.bodyMedium,
            color = LocalKudosTokens.current.secondaryInk)
    }
}

@Composable
private fun EditRow(
    shelf: LibraryShelf,
    onUp: (() -> Unit)?,
    onDown: (() -> Unit)?,
    actionIcon: ImageVector,
    actionTint: Color,
    actionLabel: String,
    onAction: () -> Unit,
    count: Int? = null,
    style: String? = null,
    onStyle: (String) -> Unit = {}
) {
    val title = shelf.displayTitle
    val actions = buildList {
        if (onUp != null) add(CustomAccessibilityAction("Move $title up") { onUp(); true })
        if (onDown != null) add(CustomAccessibilityAction("Move $title down") { onDown(); true })
    }
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    BoxWithConstraints(
        Modifier.fillMaxWidth().background(tokens.cardFill, RoundedCornerShape(12.dp))
            .semantics { customActions = actions }
    ) {
        val inlinePicker = style != null && !large && maxWidth >= 372.dp
        Column {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onAction) { Icon(actionIcon, actionLabel, tint = actionTint) }
                LibraryShelfGlyph(shelf)
                if (large) {
                    Spacer(Modifier.weight(1f))
                } else {
                    Text(title, Modifier.weight(1f).padding(horizontal = 3.dp), style = MaterialTheme.typography.bodyLarge)
                }
                if (inlinePicker) ShelfLayoutPicker(title, requireNotNull(style), onStyle)
                count?.let { LibraryShelfCount(it) }
                IconButton(onClick = { onUp?.invoke() }, enabled = onUp != null) {
                    Icon(Icons.Filled.KeyboardArrowUp, "Move $title up")
                }
                IconButton(onClick = { onDown?.invoke() }, enabled = onDown != null) {
                    Icon(Icons.Filled.KeyboardArrowDown, "Move $title down")
                }
            }
            if (large) {
                Text(title, Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = 8.dp),
                    style = MaterialTheme.typography.bodyLarge)
            }
            if (style != null && !inlinePicker) {
                val pickerModifier = if (large) Modifier.fillMaxWidth() else Modifier
                ShelfLayoutPicker(title, style, onStyle, pickerModifier.padding(horizontal = 12.dp, vertical = 4.dp))
            }
        }
    }
}

@Composable
private fun ShelfLayoutPicker(title: String, style: String, onStyle: (String) -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val colors = SegmentedButtonDefaults.colors(
        activeContainerColor = tokens.accent.copy(alpha = 0.14f),
        activeContentColor = tokens.accentInk,
        activeBorderColor = tokens.accentInk,
        inactiveContainerColor = tokens.cardFill,
        inactiveContentColor = tokens.primaryInk,
        inactiveBorderColor = tokens.separator
    )
    SingleChoiceSegmentedButtonRow(modifier.semantics { contentDescription = "$title layout" }) {
        SegmentedButton(
            selected = style != LibraryStyleList,
            onClick = { onStyle(LibraryStyleCarousel) },
            shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2),
            modifier = Modifier.heightIn(min = 48.dp),
            colors = colors,
            icon = {}
        ) { Icon(Icons.Filled.ViewCarousel, "Carousel") }
        SegmentedButton(
            selected = style == LibraryStyleList,
            onClick = { onStyle(LibraryStyleList) },
            shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2),
            modifier = Modifier.heightIn(min = 48.dp),
            colors = colors,
            icon = {}
        ) { Icon(Icons.AutoMirrored.Filled.List, "List") }
    }
}
