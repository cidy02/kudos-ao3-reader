package io.github.cidy02.kudos.writing.editor

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.components.AO3TagPalette
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectAmber
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.writing.store.WritingAnnotationKind
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import kotlinx.coroutines.launch

/** iOS `ChapterNotesBlocks`: Summary and Notes before above the text, Notes after below it, or all three. */
@Composable
internal fun ChapterNotesBlocks(
    controller: ChapterEditorController,
    placement: ChapterNotesPlacement,
    modifier: Modifier = Modifier,
    /** The For AO3 sheet opens every block. */
    expandedByDefault: Boolean = false,
) {
    var summaryExpanded by remember { mutableStateOf(expandedByDefault) }
    var beforeExpanded by remember { mutableStateOf(expandedByDefault) }
    var afterExpanded by remember { mutableStateOf(expandedByDefault) }
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (placement != ChapterNotesPlacement.AfterChapter) {
            ChapterCollapsibleNoteBlock(ChapterNoteField.Summary, controller.summary, controller::updateSummary,
                summaryExpanded, { summaryExpanded = it }, showsCollapsedPreview = true)
            ChapterCollapsibleNoteBlock(ChapterNoteField.NotesBefore, controller.notesBefore, controller::updateNotesBefore,
                beforeExpanded, { beforeExpanded = it }, showsCollapsedPreview = false)
        }
        if (placement != ChapterNotesPlacement.BeforeChapter) {
            ChapterCollapsibleNoteBlock(ChapterNoteField.NotesAfter, controller.notesAfter, controller::updateNotesAfter,
                afterExpanded, { afterExpanded = it }, showsCollapsedPreview = false)
        }
    }
}

/**
 * iOS `ChapterCollapsibleNoteBlock`: one card with its live AO3 counter. The counter is grey, amber within 10% of the
 * limit and red over it, with "AO3 won't accept more than … characters" below.
 */
@Composable
internal fun ChapterCollapsibleNoteBlock(
    field: ChapterNoteField,
    text: String,
    onTextChange: (String) -> Unit,
    isExpanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    showsCollapsedPreview: Boolean,
) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val status = CharacterLimitStatus.evaluate(text, field.limit)
    val error = tokens.semantic.error
    // Readable amber on Light and Sepia paper, the brighter amber on Dark and OLED (iOS `warningAmber`).
    val amber = if (tokens.theme.isDarkFamily) SubjectAmber else AO3TagPalette.TeenTextOnLight
    val counterColor = when (status.severity) {
        CharacterLimitSeverity.Normal -> tokens.secondaryInk
        CharacterLimitSeverity.Warning -> amber
        CharacterLimitSeverity.Exceeded -> error
    }
    val trailing = field.headerTrailing(isExpanded, showsCollapsedPreview, status)
    val shape = RoundedCornerShape(10.dp)
    val exceeded = status.severity == CharacterLimitSeverity.Exceeded
    Column(Modifier.fillMaxWidth().background(tokens.glassFill(0.08), shape)
        .border(if (exceeded) 1.dp else 0.5.dp, if (exceeded) error.copy(alpha = 0.6f) else tokens.glassStroke(0.10), shape)
        .padding(horizontal = 12.dp, vertical = 9.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val header = Modifier.fillMaxWidth().heightIn(min = 28.dp).clickable { onExpandedChange(!isExpanded) }
            .semantics(mergeDescendants = true) {
                contentDescription = field.headerAccessibilityLabel(text, isExpanded, showsCollapsedPreview)
                stateDescription = if (isExpanded) "Expanded" else "Collapsed"
            }
        val chevron: @Composable () -> Unit = {
            Icon(if (isExpanded) Icons.Outlined.KeyboardArrowDown else Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(14.dp))
        }
        val trailingView: @Composable () -> Unit = {
            when (trailing) {
                ChapterNoteHeaderTrailing.None -> Unit
                is ChapterNoteHeaderTrailing.Counter -> Text(trailing.text, color = counterColor, fontSize = 12.sp, lineHeight = 16.sp,
                    fontWeight = if (status.severity == CharacterLimitSeverity.Normal) FontWeight.Normal else FontWeight.SemiBold,
                    style = TextStyle(fontFeatureSettings = "tnum"), maxLines = 1)
                is ChapterNoteHeaderTrailing.Helper -> Text(trailing.text, color = tokens.secondaryInk, fontSize = 12.sp,
                    lineHeight = 16.sp, maxLines = if (accessibility) 2 else 1)
            }
        }
        val preview = showsCollapsedPreview && !isExpanded && text.isNotEmpty()
        if (accessibility) {
            Column(header, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    chevron()
                    Text(field.title, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
                }
                if (preview) Text(text, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, maxLines = 2,
                    overflow = TextOverflow.Ellipsis)
                trailingView()
            }
        } else {
            Row(header, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                chevron()
                Text(field.title, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1)
                if (preview) {
                    Text(text, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                } else {
                    Spacer(Modifier.weight(1f))
                }
                trailingView()
            }
        }
        if (isExpanded) {
            val style = TextStyle(color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp)
            BasicTextField(text, onValueChange = onTextChange, textStyle = style, cursorBrush = SolidColor(tokens.primaryInk),
                minLines = 2, maxLines = 12,
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = field.title },
                decorationBox = { input ->
                    Box {
                        if (text.isEmpty()) Text(field.placeholder, style = style.copy(color = tokens.tertiaryInk))
                        input()
                    }
                })
        }
        status.overLimitMessage?.let { message ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.semantics(mergeDescendants = true) { contentDescription = message }) {
                Icon(Icons.Outlined.WarningAmber, contentDescription = null, tint = error, modifier = Modifier.size(14.dp))
                Text(message, color = error, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
            }
        }
    }
}

/**
 * iOS `ChapterEditorNotesSheet`: "For AO3" (the chapter's title, summary and notes with AO3's limits), "In Chapter"
 * (this chapter's private notes and TK markers) and "Story Notes" (the work's notes, kept on this device).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ChapterEditorNotesSheet(
    controller: ChapterEditorController,
    initialTab: ChapterEditorNotesTab,
    onDismiss: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    var selected by remember(initialTab) { mutableStateOf(initialTab) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.sheetGround, contentColor = tokens.primaryInk) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.9f)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Notes", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(onClick = onDismiss) {
                    Text("Done", color = tokens.scopePalette.controlInk, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
                }
            }
            NotesTabSelector(selected) { selected = it }
            when (selected) {
                ChapterEditorNotesTab.ForAO3 -> ForAO3Content(controller)
                ChapterEditorNotesTab.ChapterNotes -> ChapterNotesContent(controller)
                ChapterEditorNotesTab.StoryNotes -> StoryNotesContent(controller)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NotesTabSelector(selected: ChapterEditorNotesTab, onSelect: (ChapterEditorNotesTab) -> Unit) {
    val tokens = LocalKudosTokens.current
    val modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)
    if (isAccessibilityFontScale()) {
        // At accessibility sizes a three-part control truncates its titles; wrap whole labels (iOS `FlowLayout`).
        FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ChapterEditorNotesTab.entries.forEach { tab ->
                val isSelected = tab == selected
                val shape = RoundedCornerShape(16.dp)
                Text(tab.title, color = if (isSelected) tokens.scopePalette.solidButtonLabel else tokens.primaryInk,
                    fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.heightIn(min = 40.dp)
                        .background(if (isSelected) tokens.scopePalette.solidButtonFill else tokens.cardFill, shape)
                        .border(0.5.dp, if (isSelected) Color.Transparent else tokens.glassStroke(0.16), shape)
                        .clickable { onSelect(tab) }.padding(horizontal = 12.dp, vertical = 8.dp)
                        .semantics { this.selected = isSelected })
            }
        }
    } else {
        SubjectSegmentedControl(options = ChapterEditorNotesTab.entries.toList(), selected = selected, onSelect = onSelect,
            title = { it.title }, modifier = modifier, contentDescription = "Which notes")
    }
}

@Composable
private fun ForAO3Content(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("CHAPTER TITLE", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                modifier = Modifier.padding(start = 16.dp))
            val style = TextStyle(color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp)
            val shape = RoundedCornerShape(10.dp)
            BasicTextField(controller.chapterTitle, onValueChange = controller::updateChapterTitle, textStyle = style,
                singleLine = true, cursorBrush = SolidColor(tokens.primaryInk),
                modifier = Modifier.fillMaxWidth().background(tokens.cardFill, shape).border(0.5.dp, tokens.glassStroke(0.16), shape)
                    .padding(horizontal = 12.dp, vertical = 10.dp).semantics { contentDescription = "Chapter title" },
                decorationBox = { input ->
                    Box {
                        if (controller.chapterTitle.isEmpty()) Text("Chapter title (optional)", style = style.copy(color = tokens.tertiaryInk))
                        input()
                    }
                })
        }
        ChapterNotesBlocks(controller, ChapterNotesPlacement.All, expandedByDefault = true)
    }
}

/**
 * The In Chapter tab. Listing, resolving and placing notes by paragraph is WRITE-6's; until then this shows the notes
 * the store has, with iOS's copy.
 */
@Composable
private fun ChapterNotesContent(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    val annotations = controller.bridge.annotations
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (annotations.isEmpty()) {
            EmptyNotesMessage("No Notes in This Chapter",
                "Select text in Rich Text and choose Add Note, or type TK followed by a space. " +
                    "Notes stay on this $EditorThisDeviceName and never go to AO3.")
        } else {
            Text("In this chapter", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                modifier = Modifier.semantics { heading() })
            val ordered = annotations.sortedWith(compareBy({ it.resolvedAt != null }, { it.utf16Offset }))
            ordered.forEach { annotation ->
                val badge = when {
                    annotation.resolvedAt != null -> "Resolved"
                    annotation.kind == WritingAnnotationKind.TK -> "TK"
                    else -> "Note"
                }
                Row(Modifier.fillMaxWidth().heightIn(min = 40.dp).semantics(mergeDescendants = true) {},
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(badge, color = tokens.accentInk, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.width(72.dp))
                    Text(annotation.text.ifEmpty { annotation.quote }, color = tokens.primaryInk, fontSize = 15.sp,
                        lineHeight = 20.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                }
            }
            Text("Notes and TK markers stay on this $EditorThisDeviceName and never go to AO3.", color = tokens.secondaryInk,
                fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}

@Composable
private fun EmptyNotesMessage(title: String, description: String) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.fillMaxWidth().padding(vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp, fontWeight = FontWeight.Bold,
            modifier = Modifier.semantics { heading() })
        Text(description, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
    }
}

/** iOS story note categories, in its order. */
internal val orderedStoryNoteKinds = listOf(
    WritingStoryNoteKind.CHARACTER, WritingStoryNoteKind.PLACE, WritingStoryNoteKind.CANON,
    WritingStoryNoteKind.TIMELINE, WritingStoryNoteKind.OTHER,
)

internal fun storyNoteSectionTitle(kind: WritingStoryNoteKind): String = when (kind) {
    WritingStoryNoteKind.CHARACTER -> "Characters"
    WritingStoryNoteKind.PLACE -> "Places"
    WritingStoryNoteKind.CANON -> "Canon"
    WritingStoryNoteKind.TIMELINE -> "Timeline"
    WritingStoryNoteKind.OTHER -> "Other"
}

@Composable
private fun StoryNotesContent(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var showingNewNote by remember { mutableStateOf(false) }
    val groups = orderedStoryNoteKinds.mapNotNull { kind ->
        controller.bridge.storyNotes.filter { it.kind == kind }.takeIf { it.isNotEmpty() }?.let { kind to it }
    }
    if (showingNewNote) {
        NewStoryNoteForm(onCancel = { showingNewNote = false }, onAdd = { kind, name, detail, pinned ->
            showingNewNote = false
            scope.launch { controller.bridge.addStoryNote(kind, name, detail, pinned) }
        })
        return
    }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (groups.isEmpty()) {
            EmptyNotesMessage("No Story Notes",
                "Keep characters, places, and canon details here. " +
                    "Story notes stay on this $EditorThisDeviceName and never go to AO3.")
        } else {
            groups.forEach { (kind, notes) ->
                Text(storyNoteSectionTitle(kind), color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                    modifier = Modifier.padding(top = 8.dp).semantics { heading() })
                notes.forEach { note ->
                    StoryNoteRow(note,
                        onTogglePin = { scope.launch { controller.bridge.togglePinStoryNote(note) } },
                        onDelete = { scope.launch { controller.bridge.deleteStoryNote(note.id) } })
                }
            }
        }
        val shape = RoundedCornerShape(16.dp)
        val pill: @Composable () -> Unit = {
            Text("New Note", color = tokens.accentInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.heightIn(min = 44.dp).background(tokens.cardFill, shape).border(0.5.dp, tokens.glassStroke(0.16), shape)
                    .clickable { showingNewNote = true }.padding(horizontal = 16.dp, vertical = 11.dp))
        }
        val caption = "Story notes belong to this work, stay on this $EditorThisDeviceName, and never go to AO3."
        if (isAccessibilityFontScale()) {
            Column(Modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                pill()
                Text(caption, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
        } else {
            Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                pill()
                Text(caption, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, modifier = Modifier.weight(1f))
            }
        }
    }
}

/** A story note; iOS's trailing swipe to delete is a long press menu and a TalkBack action here. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun StoryNoteRow(note: WritingStoryNote, onTogglePin: () -> Unit, onDelete: () -> Unit) {
    val tokens = LocalKudosTokens.current
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().background(tokens.cardFill, RoundedCornerShape(10.dp))
            .combinedClickable(onClick = {}, onLongClick = { menu = true })
            .semantics { customActions = listOf(CustomAccessibilityAction("Delete") { onDelete(); true }) }
            .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(note.name, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
                if (note.detail.isNotEmpty()) Text(note.detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
            Box(Modifier.size(44.dp).clickable(onClick = onTogglePin)
                .semantics { contentDescription = if (note.pinned) "Pinned. Unpin ${note.name}" else "Not pinned. Pin ${note.name}" },
                contentAlignment = Alignment.Center) {
                Icon(if (note.pinned) Icons.Filled.PushPin else Icons.Outlined.PushPin, contentDescription = null,
                    tint = if (note.pinned) tokens.accentInk else tokens.secondaryInk, modifier = Modifier.size(20.dp))
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = tokens.cardFill) {
            DropdownMenuItem(text = { Text("Delete", color = tokens.destructive, lineHeight = 22.sp) },
                onClick = { menu = false; onDelete() })
        }
    }
}

/**
 * iOS `newStoryNoteSheet` (Category, Name, Details, Pinned; Add needs a name), drawn in the Notes sheet's place
 * rather than as a sheet over the sheet.
 */
@Composable
private fun NewStoryNoteForm(onCancel: () -> Unit, onAdd: (WritingStoryNoteKind, String, String, Boolean) -> Unit) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    var kind by remember { mutableStateOf(WritingStoryNoteKind.CHARACTER) }
    var name by remember { mutableStateOf("") }
    var detail by remember { mutableStateOf("") }
    var pinned by remember { mutableStateOf(false) }
    var kindMenu by remember { mutableStateOf(false) }
    val canAdd = io.github.cidy02.kudos.writing.store.WritingText.trimWhitespaceAndNewlines(name).isNotEmpty()
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = onCancel) { Text("Cancel", color = palette.controlInk, lineHeight = 20.sp) }
            Text("New Story Note", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                modifier = Modifier.weight(1f).semantics { heading() })
            TextButton(onClick = { onAdd(kind, name, detail, pinned) }, enabled = canAdd,
                modifier = Modifier.semantics { contentDescription = "Add story note" }) {
                Text("Add", color = if (canAdd) palette.controlInk else tokens.tertiaryInk, lineHeight = 20.sp,
                    fontWeight = FontWeight.SemiBold)
            }
        }
        Text("DETAILS", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, modifier = Modifier.padding(start = 16.dp))
        Column(Modifier.fillMaxWidth().background(tokens.cardFill, RoundedCornerShape(10.dp)).padding(horizontal = 12.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Box {
                Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable { kindMenu = true }
                    .semantics(mergeDescendants = true) { contentDescription = "Category, ${storyNoteSectionTitle(kind)}" },
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("Category", color = tokens.primaryInk, lineHeight = 22.sp, modifier = Modifier.weight(1f))
                    Text(storyNoteSectionTitle(kind), color = tokens.secondaryInk, lineHeight = 22.sp)
                }
                DropdownMenu(expanded = kindMenu, onDismissRequest = { kindMenu = false }, containerColor = tokens.cardFill) {
                    orderedStoryNoteKinds.forEach { option ->
                        DropdownMenuItem(text = { Text(storyNoteSectionTitle(option), color = tokens.primaryInk, lineHeight = 22.sp) },
                            onClick = { kind = option; kindMenu = false })
                    }
                }
            }
            NoteField(name, { name = it }, "Name", "Note name", singleLine = true)
            NoteField(detail, { detail = it }, "Details", "Note details", singleLine = false)
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Pinned", color = tokens.primaryInk, lineHeight = 22.sp, modifier = Modifier.weight(1f))
                Switch(checked = pinned, onCheckedChange = { pinned = it },
                    colors = SwitchDefaults.colors(checkedTrackColor = palette.solidButtonFill))
            }
        }
    }
}

@Composable
private fun NoteField(value: String, onChange: (String) -> Unit, placeholder: String, label: String, singleLine: Boolean) {
    val tokens = LocalKudosTokens.current
    val style = TextStyle(color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp)
    val shape = RoundedCornerShape(10.dp)
    BasicTextField(value, onValueChange = onChange, textStyle = style, singleLine = singleLine,
        minLines = if (singleLine) 1 else 2, maxLines = if (singleLine) 1 else 6, cursorBrush = SolidColor(tokens.primaryInk),
        modifier = Modifier.fillMaxWidth().background(tokens.glassFill(0.08), shape).padding(horizontal = 12.dp, vertical = 10.dp)
            .semantics { contentDescription = label },
        decorationBox = { input ->
            Box {
                if (value.isEmpty()) Text(placeholder, style = style.copy(color = tokens.tertiaryInk))
                input()
            }
        })
}
