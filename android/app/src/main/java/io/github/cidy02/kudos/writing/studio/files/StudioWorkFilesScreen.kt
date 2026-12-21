package io.github.cidy02.kudos.writing.studio.files

import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ListAlt
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.AddCircleOutline
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.TextSnippet
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFieldLabel
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.studio.documents.LoadingRow
import io.github.cidy02.kudos.writing.studio.documents.StudioChapterBadgePill
import io.github.cidy02.kudos.writing.studio.documents.StudioChapterBadgeStatus
import io.github.cidy02.kudos.writing.studio.documents.StudioDeviceName
import io.github.cidy02.kudos.writing.studio.documents.StudioDocumentTones
import kotlinx.coroutines.launch

/** The story-note sheet's mode (iOS `StoryNoteSheetMode`). */
sealed interface StudioStoryNoteSheetMode {
    data object Create : StudioStoryNoteSheetMode
    data class Edit(val note: WritingStoryNote) : StudioStoryNoteSheetMode
}

/**
 * iOS `StudioWorkFilesView` (`Studio-Work-Files`): the work's header, Chapters (open, rename, duplicate, move, delete,
 * Add Chapter), private Story Notes, and For AO3 → Work details. The bar carries Add Chapter and More (New Story Note,
 * Rename Folder, Work Details on AO3).
 */
@Composable
fun StudioWorkFilesScreen(
    controller: StudioWorkFilesController,
    isSignedIn: Boolean,
    onOpen: (StudioWorkFilesRoute) -> Unit,
    onBack: () -> Unit,
    /** iOS `workPrivacyBoundary(.ownManuscript)`: Hide Mature covers this work now ([StudioWorkFilesPrivacy]). */
    concealed: Boolean = false,
    onReveal: () -> Unit = {},
) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var renamingChapter by remember { mutableStateOf<StudioWorkChapterItem?>(null) }
    var deletingChapter by remember { mutableStateOf<StudioWorkChapterItem?>(null) }
    var deletingNote by remember { mutableStateOf<WritingStoryNote?>(null) }
    var renamingWork by remember { mutableStateOf(false) }
    var noteSheet by remember { mutableStateOf<StudioStoryNoteSheetMode?>(null) }
    var moreOpen by remember { mutableStateOf(false) }
    val work = controller.currentWork
    val chapters = controller.mergedChapters

    fun addChapter() {
        scope.launch { controller.addChapter()?.let(onOpen) }
    }

    // iOS `workPrivacyBoundary(onConceal:)`: a relock closes every open prompt, menu and sheet over the work.
    LaunchedEffect(concealed) {
        if (!concealed) return@LaunchedEffect
        renamingChapter = null
        deletingChapter = null
        deletingNote = null
        renamingWork = false
        noteSheet = null
        moreOpen = false
        controller.errorMessage = null
    }
    if (concealed) {
        // The boundary wraps the bar's actions too, and nothing is read from the store or AO3 behind it.
        ProvidePushedShellChrome(hasSubjectHeader = false, hideTabBar = true, customTitle = "", onBack = onBack)
        StudioWorkFilesConcealedView(onReveal = onReveal, onClose = onBack)
        return
    }

    LaunchedEffect(controller, isSignedIn) {
        controller.reloadLocal()
        controller.loadAO3Chapters()
    }

    ProvidePushedShellChrome(hasSubjectHeader = false, hideTabBar = true, customTitle = "", onBack = onBack, trailingContent = {
        ToolbarCircleButton(onClick = ::addChapter, accessibilityName = "Add chapter to ${work.title}") {
            Icon(Icons.Outlined.Add, contentDescription = null)
        }
        Box {
            ToolbarCircleButton(onClick = { moreOpen = true }, accessibilityName = "More options for ${work.title}") {
                Icon(Icons.Outlined.MoreHoriz, contentDescription = null)
            }
            DropdownMenu(expanded = moreOpen, onDismissRequest = { moreOpen = false }) {
                DropdownMenuItem(text = { Text("New Story Note") }, onClick = {
                    moreOpen = false
                    noteSheet = StudioStoryNoteSheetMode.Create
                })
                if (controller.localWork != null) {
                    DropdownMenuItem(text = { Text("Rename Folder") }, onClick = {
                        moreOpen = false
                        renamingWork = true
                    })
                }
                val ao3WorkID = work.ao3WorkID
                if (ao3WorkID != null && isSignedIn) {
                    DropdownMenuItem(text = { Text("Work Details on AO3") }, onClick = {
                        moreOpen = false
                        onOpen(StudioWorkFilesRoute.AO3Work(ao3WorkID))
                    })
                }
            }
        }
    })

    KudosRefreshBox(onRefresh = {
        controller.reloadLocal()
        controller.loadAO3Chapters(force = true)
    }) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 12.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            item(key = "header") {
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(work.title, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold,
                        fontSize = 28.sp, lineHeight = 34.sp, modifier = Modifier.semantics { heading() })
                    Text(work.workFilesStateLine(StudioDeviceName.SENTENCE), color = tokens.secondaryInk, fontSize = 15.sp,
                        lineHeight = 20.sp)
                }
            }
            item(key = "chapters") {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    SubjectFieldLabel("Chapters")
                    val error = controller.ao3ChaptersError
                    when {
                        controller.isLoadingAO3Chapters && chapters.isEmpty() -> LoadingRow("Loading chapters…")
                        error != null && chapters.isEmpty() -> Column(
                            Modifier.padding(vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(error, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                            KudosButton("Try Again", onClick = { scope.launch { controller.loadAO3Chapters(force = true) } },
                                variant = KudosButtonVariant.Secondary)
                        }
                        else -> Column {
                            chapters.forEach { chapter ->
                                ChapterRow(
                                    chapter = chapter,
                                    canMoveUp = controller.canMove(chapter, StudioWorkFilesLogic.MoveDirection.Up),
                                    canMoveDown = controller.canMove(chapter, StudioWorkFilesLogic.MoveDirection.Down),
                                    onOpen = { controller.routeFor(chapter)?.let(onOpen) },
                                    onRename = { renamingChapter = chapter },
                                    onDuplicate = { scope.launch { controller.duplicateChapter(chapter) } },
                                    onMove = { direction -> scope.launch { controller.moveChapter(chapter, direction) } },
                                    onDelete = { deletingChapter = chapter },
                                )
                                SubjectRowSeparator(inset = 0.dp)
                            }
                            AccentRow(Icons.Outlined.AddCircleOutline, "Add Chapter", "Add chapter to ${work.title}", ::addChapter)
                            SubjectRowSeparator(inset = 0.dp)
                        }
                    }
                }
            }
            item(key = "notes") {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    SubjectFieldLabel("Notes")
                    if (controller.storyNotes.isEmpty()) {
                        Text(
                            "Keep characters, places, and canon details on this ${StudioDeviceName.SENTENCE}. " +
                                "Story notes never go to AO3.",
                            color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                            modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
                        )
                        SubjectRowSeparator(inset = 0.dp)
                    } else {
                        controller.storyNotes.forEach { note ->
                            StoryNoteRow(
                                note = note,
                                onEdit = { noteSheet = StudioStoryNoteSheetMode.Edit(note) },
                                onTogglePin = { scope.launch { controller.togglePin(note) } },
                                onDelete = { deletingNote = note },
                            )
                            SubjectRowSeparator(inset = 0.dp)
                        }
                    }
                    AccentRow(Icons.Outlined.AddCircleOutline, "New Story Note", "New story note for ${work.title}") {
                        noteSheet = StudioStoryNoteSheetMode.Create
                    }
                    SubjectRowSeparator(inset = 0.dp)
                }
            }
            val ao3WorkID = work.ao3WorkID
            if (ao3WorkID != null) {
                item(key = "for-ao3") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        SubjectFieldLabel("For AO3")
                        if (isSignedIn) {
                            val subtitle = StudioWorkFilesLogic.workDetailsSubtitle(work.ao3PostedWork?.updatedDate, work.isAO3Draft)
                            WorkDetailsRow(subtitle, enabled = true, spoken = "Work details on AO3, $subtitle") {
                                onOpen(StudioWorkFilesRoute.AO3Work(ao3WorkID))
                            }
                        } else {
                            WorkDetailsRow("Sign in to AO3 to edit tags, summary, and posting settings.", enabled = false,
                                spoken = null, onClick = {})
                        }
                        SubjectRowSeparator(inset = 0.dp)
                    }
                }
            }
        }
    }

    renamingChapter?.let { chapter ->
        TextFieldAlert(
            title = "Rename Chapter",
            placeholder = "Chapter title",
            initial = chapter.title,
            onDismiss = { renamingChapter = null },
            onSave = { text ->
                renamingChapter = null
                scope.launch { controller.renameChapter(chapter, text) }
            },
        )
    }
    if (renamingWork) {
        TextFieldAlert(
            title = "Rename Folder",
            placeholder = "Work title",
            initial = work.title,
            onDismiss = { renamingWork = false },
            onSave = { text ->
                renamingWork = false
                scope.launch { controller.renameWork(text) }
            },
        )
    }
    deletingChapter?.let { chapter ->
        ConfirmDeleteAlert(
            title = "Delete Chapter?",
            message = "Moves \"${chapter.shortTitle}\" to Recently Deleted for 30 days.",
            onDismiss = { deletingChapter = null },
            onConfirm = {
                deletingChapter = null
                scope.launch { controller.deleteChapter(chapter) }
            },
        )
    }
    deletingNote?.let { note ->
        val name = WritingText.trimWhitespaceAndNewlines(note.name).ifEmpty { "this note" }
        ConfirmDeleteAlert(
            title = "Delete Note?",
            message = "Deletes \"$name\" from this work. This cannot be undone.",
            onDismiss = { deletingNote = null },
            onConfirm = {
                deletingNote = null
                scope.launch { controller.deleteNote(note) }
            },
        )
    }
    noteSheet?.let { mode ->
        StudioStoryNoteEditorDialog(mode, onDismiss = { noteSheet = null }) { kind, name, detail, pinned, existing ->
            noteSheet = null
            scope.launch { controller.saveStoryNote(kind, name, detail, pinned, existing) }
        }
    }
    controller.errorMessage?.let { message ->
        AlertDialog(
            onDismissRequest = { controller.errorMessage = null },
            title = { Text("Couldn't Update Work") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { controller.errorMessage = null }) { Text("OK") } },
        )
    }
}

/** iOS `ConcealedMatureWorkView` (not a row): "Hidden mature work" with Reveal and Close. */
@Composable
private fun StudioWorkFilesConcealedView(onReveal: () -> Unit, onClose: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxSize().padding(horizontal = SubjectMetrics.gutter, vertical = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(Icons.Outlined.VisibilityOff, contentDescription = null, tint = tokens.secondaryInk,
            modifier = Modifier.size(40.dp))
        Text(LibraryPrivacy.HIDDEN_WORK_TITLE, color = tokens.primaryInk, fontSize = 22.sp, lineHeight = 28.sp,
            fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() })
        KudosButton("Reveal", onClick = onReveal)
        KudosButton("Close", onClick = onClose, variant = KudosButtonVariant.Secondary)
    }
}

@Composable
private fun ChapterRow(
    chapter: StudioWorkChapterItem,
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    onOpen: () -> Unit,
    onRename: () -> Unit,
    onDuplicate: () -> Unit,
    onMove: (StudioWorkFilesLogic.MoveDirection) -> Unit,
    onDelete: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    var menuOpen by remember { mutableStateOf(false) }
    val meta = chapter.metaLine()
    val planned = chapter.badge == StudioChapterBadgeStatus.Planned
    val actions = buildList {
        add(CustomAccessibilityAction("Open") { onOpen(); true })
        if (chapter.canEditLocally) {
            add(CustomAccessibilityAction("Rename") { onRename(); true })
            add(CustomAccessibilityAction("Duplicate") { onDuplicate(); true })
        }
        if (canMoveUp) add(CustomAccessibilityAction("Move Up") { onMove(StudioWorkFilesLogic.MoveDirection.Up); true })
        if (canMoveDown) add(CustomAccessibilityAction("Move Down") { onMove(StudioWorkFilesLogic.MoveDirection.Down); true })
        if (chapter.canEditLocally) add(CustomAccessibilityAction("Delete") { onDelete(); true })
    }
    Row(Modifier.fillMaxWidth().semantics { customActions = actions }, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            Modifier.weight(1f).heightIn(min = 56.dp).clickable(role = Role.Button, onClickLabel = "Opens chapter in the editor",
                onClick = onOpen)
                .clearAndSetSemantics {
                    contentDescription = "${chapter.displayTitle}, ${chapter.badge.label(StudioDeviceName.BADGE)}, $meta"
                    role = Role.Button
                }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(Icons.Outlined.Description, contentDescription = null,
                tint = if (planned) tokens.secondaryInk else tokens.accentInk, modifier = Modifier.width(22.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(chapter.displayTitle, color = if (planned) tokens.secondaryInk else tokens.primaryInk, fontSize = 17.sp,
                    lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
                if (isAccessibilityFontScale()) {
                    StudioChapterBadgePill(chapter.badge)
                    Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        StudioChapterBadgePill(chapter.badge)
                        Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1,
                            overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        Box {
            Box(
                Modifier.size(44.dp).clickable(role = Role.Button) { menuOpen = true }
                    .semantics { contentDescription = "Actions for ${chapter.displayTitle}" },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Outlined.MoreHoriz, contentDescription = null, tint = tokens.secondaryInk)
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                MenuItem("Open", Icons.Outlined.Description) { menuOpen = false; onOpen() }
                if (chapter.canEditLocally) {
                    MenuItem("Rename", Icons.Outlined.Edit) { menuOpen = false; onRename() }
                    MenuItem("Duplicate", Icons.Outlined.ContentCopy) { menuOpen = false; onDuplicate() }
                    if (canMoveUp) MenuItem("Move Up", Icons.Outlined.ArrowUpward) {
                        menuOpen = false
                        onMove(StudioWorkFilesLogic.MoveDirection.Up)
                    }
                    if (canMoveDown) MenuItem("Move Down", Icons.Outlined.ArrowDownward) {
                        menuOpen = false
                        onMove(StudioWorkFilesLogic.MoveDirection.Down)
                    }
                    HorizontalDivider()
                    MenuItem("Delete", Icons.Outlined.Delete, destructive = true) { menuOpen = false; onDelete() }
                }
            }
        }
    }
}

@Composable
private fun MenuItem(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, destructive: Boolean = false,
    onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val color = if (destructive) tokens.destructive else tokens.primaryInk
    DropdownMenuItem(
        text = { Text(title, color = color) },
        leadingIcon = { Icon(icon, contentDescription = null, tint = color) },
        onClick = onClick,
    )
}

@Composable
private fun AccentRow(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, spoken: String, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = spoken; role = Role.Button }
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(icon, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.width(22.dp))
        Text(title, color = tokens.accentInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** iOS `storyNoteRow`: the pin or note icon, name, two lines of detail, the meta line; a long press offers the edits. */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun StoryNoteRow(note: WritingStoryNote, onEdit: () -> Unit, onTogglePin: () -> Unit, onDelete: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val meta = StudioWorkFilesLogic.storyNoteMetaLine(note, StudioDeviceName.BADGE)
    var menuOpen by remember { mutableStateOf(false) }
    val pinTitle = if (note.pinned) "Unpin" else "Pin"
    Box {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 52.dp)
                .combinedClickableCompat(onClick = onEdit, onLongClick = { menuOpen = true })
                .clearAndSetSemantics {
                    contentDescription = "${note.name}, $meta"
                    role = Role.Button
                    customActions = listOf(
                        CustomAccessibilityAction("Edit") { onEdit(); true },
                        CustomAccessibilityAction(pinTitle) { onTogglePin(); true },
                        CustomAccessibilityAction("Delete") { onDelete(); true },
                    )
                }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(if (note.pinned) Icons.Outlined.PushPin else Icons.Outlined.TextSnippet, contentDescription = null,
                tint = if (note.pinned) tokens.accentInk else StudioDocumentTones.draftAmberInk(tokens.theme),
                modifier = Modifier.width(22.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(note.name, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp)
                if (note.detail.isNotEmpty()) {
                    Text(note.detail, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 2,
                        overflow = TextOverflow.Ellipsis)
                }
                Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
            }
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
            MenuItem("Edit", Icons.Outlined.Edit) { menuOpen = false; onEdit() }
            MenuItem(pinTitle, Icons.Outlined.PushPin) { menuOpen = false; onTogglePin() }
            MenuItem("Delete", Icons.Outlined.Delete, destructive = true) { menuOpen = false; onDelete() }
        }
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(onClick: () -> Unit, onLongClick: () -> Unit): Modifier =
    this.then(Modifier.combinedClickable(onClick = onClick, onLongClick = onLongClick))


@Composable
private fun WorkDetailsRow(subtitle: String, enabled: Boolean, spoken: String?, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp)
            .then(if (enabled) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .then(if (spoken != null) Modifier.clearAndSetSemantics { contentDescription = spoken; role = Role.Button }
            else Modifier.semantics(mergeDescendants = true) {})
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.AutoMirrored.Outlined.ListAlt, contentDescription = null,
            tint = if (enabled) StudioDocumentTones.workFolderInk(tokens.theme) else tokens.secondaryInk,
            modifier = Modifier.width(22.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Work details", color = if (enabled) tokens.primaryInk else tokens.secondaryInk, fontSize = 17.sp,
                lineHeight = 22.sp)
            Text(subtitle, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
        }
    }
}

@Composable
private fun TextFieldAlert(title: String, placeholder: String, initial: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            OutlinedTextField(value = text, onValueChange = { text = it }, singleLine = true,
                placeholder = { Text(placeholder) }, modifier = Modifier.fillMaxWidth())
        },
        confirmButton = { TextButton(onClick = { onSave(text) }) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun ConfirmDeleteAlert(title: String, message: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = onConfirm) { Text("Delete", color = LocalKudosTokens.current.destructive) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
