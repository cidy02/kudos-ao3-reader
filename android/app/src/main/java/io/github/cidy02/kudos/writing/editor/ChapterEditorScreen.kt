package io.github.cidy02.kudos.writing.editor

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import io.github.cidy02.kudos.writing.DraftEditorMode
import io.github.cidy02.kudos.writing.EditorToolbarButton
import io.github.cidy02.kudos.writing.RichEditorLayer
import io.github.cidy02.kudos.writing.RichTextAlerts
import io.github.cidy02.kudos.writing.WritingEditorSession
import io.github.cidy02.kudos.writing.WritingInsertLinkDialog
import io.github.cidy02.kudos.writing.WritingMarkupTagBar
import io.github.cidy02.kudos.writing.WritingNativeTextField
import io.github.cidy02.kudos.writing.WritingRecoverySheet
import io.github.cidy02.kudos.writing.claimRichEditorHost
import io.github.cidy02.kudos.writing.rememberRichTextEditorFlag
import io.github.cidy02.kudos.writing.richEditorAppearance
import io.github.cidy02.kudos.writing.richEditorTheme
import io.github.cidy02.kudos.writing.rich.RichEditorHost
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Copies the committed HTML (iOS `UIPasteboard.general.string = …`). */
internal fun copyAO3HTML(context: Context, html: String) {
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
    clipboard.setPrimaryClip(ClipData.newPlainText("AO3 HTML", html))
}

/**
 * iOS `ChapterEditorScreen` for a manuscript on this device (`Studio-Editor.dc.html`): the work title over the chapter
 * switcher, Notes, the ••• menu and Done in the bar; the chapter's title and notes around the text; and the status line
 * (today's words against the goal, notes and TK markers, Saved). Every save goes to the [ChapterEditorController]'s
 * bridge, so the chapter is kept on this device.
 *
 * The text is the existing HTML field and its [WritingEditorSession] (recovery copies and checkpoints included). With
 * the Rich Text beta on (WRITE-4), the editor opens in Rich Text and the "Editing HTML" strip switches back.
 */
@Composable
fun ChapterEditorScreen(
    controller: ChapterEditorController,
    /** Tests pass a recovery store in a temporary folder; the app uses `filesDir`. */
    recoveryStore: WritingTextRecovery? = null,
) {
    val context = LocalContext.current
    val tokens = LocalKudosTokens.current
    val richTextEnabled = rememberRichTextEditorFlag()
    val background by rememberUpdatedState(tokens.background.toArgb())
    val session = remember(controller) {
        WritingEditorSession(
            WritingNativeTextField(context, controller.content), controller.content,
            recoveryStore ?: WritingTextRecovery.inFilesDir(context.filesDir.toPath()),
            LOCAL_ACCOUNT, controller.recoveryTarget, "content",
            CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate), SystemClock::uptimeMillis,
            onCheckpoint = { controller.updateContent(it) },
            // The host is made on the first switch; the switch shows only with the beta on.
            richTransportFactory = { claimRichEditorHost(context, background) },
        )
    }
    LaunchedEffect(session) { controller.attachSession(session.draft) }
    ChapterEditorContent(controller, session, showsRichText = richTextEnabled)
}

/** The account recovery copies of local manuscripts are kept under (iOS `account: "local"`). */
internal const val LOCAL_ACCOUNT = "local"

@Composable
internal fun ChapterEditorContent(controller: ChapterEditorController, session: WritingEditorSession, showsRichText: Boolean) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    val draft = session.draft
    val density = LocalDensity.current
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val accessibility = isAccessibilityFontScale()
    var showWhatChanged by remember { mutableStateOf(false) }
    var showLink by remember { mutableStateOf(false) }
    var link by remember { mutableStateOf("https://") }
    val isRichMode = draft.owner == DraftEditorMode.Rich
    val richHost = session.richTransport as? RichEditorHost

    // iOS `startEmbeddedIfNeeded`: with the beta on, the chapter opens in Rich Text.
    LaunchedEffect(session, showsRichText) {
        draft.isRichPreloadEnabled = showsRichText
        if (showsRichText && draft.owner == DraftEditorMode.Source && draft.revision == 0) draft.switchToRich()
    }
    LaunchedEffect(controller) { controller.openDocument() }
    LaunchedEffect(draft) { snapshotFlow { draft.wordCount }.collect(controller::noteWordCount) }
    LaunchedEffect(draft) { snapshotFlow { draft.lastPaste }.collect { controller.receivePaste() } }

    // The page's theme and appearance follow the app's (as in the field editor).
    val richTheme = richEditorTheme(density.fontScale)
    LaunchedEffect(draft, richTheme) { draft.updateTheme(richTheme) }
    val appearance = richEditorAppearance(density.fontScale)
    LaunchedEffect(richHost, appearance) {
        val host = richHost ?: return@LaunchedEffect
        host.appearanceProvider = { appearance }
        host.updateAppearance(appearance)
    }
    LaunchedEffect(richHost, tokens.background) { richHost?.applyNativeBackgroundColor(tokens.background.toArgb()) }
    SideEffect { session.editor.setAppearance(tokens.primaryInk.toArgb(), with(density) { 15.5.sp.toPx() }) }

    DisposableEffect(session, lifecycle, context) {
        var wasActive = lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    if (wasActive) controller.handleActiveChange(wasActive = true, isNowActive = false)
                    else draft.handleSceneInactiveOrBackground()
                    wasActive = false
                }
                Lifecycle.Event.ON_RESUME -> {
                    draft.handleSceneActive()
                    controller.handleActiveChange(wasActive = wasActive, isNowActive = true)
                    wasActive = true
                }
                Lifecycle.Event.ON_STOP -> draft.handleSceneInactiveOrBackground()
                else -> Unit
            }
        }
        val memory = object : ComponentCallbacks2 {
            override fun onConfigurationChanged(newConfig: Configuration) = Unit
            override fun onLowMemory() { draft.handleMemoryWarning() }
            override fun onTrimMemory(level: Int) {
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) draft.handleMemoryWarning()
            }
        }
        lifecycle.addObserver(observer)
        context.registerComponentCallbacks(memory)
        onDispose {
            lifecycle.removeObserver(observer)
            context.unregisterComponentCallbacks(memory)
            controller.cancelPendingWork()
            session.finish()
        }
    }

    val blocksBack = session.recoveries.isNotEmpty() || showLink || controller.leaveAfterFailedSave != null
    BackHandler(enabled = !blocksBack) { controller.commitAndClose() }
    ProvidePushedShellChrome(hasSubjectHeader = true, hideTabBar = true, onBack = {
        if (!blocksBack) controller.commitAndClose()
    }, trailingContent = {
        EditorToolbarButton("Notes", Icons.Outlined.Description) { controller.openStoryNotes() }
        EditorMoreMenuButton(controller)
        EditorToolbarButton("Done", Icons.Outlined.Check, enabled = !controller.isSavingToLeave) { controller.commitAndClose() }
    })

    Column(Modifier.fillMaxSize().subjectScreenWash(palette).imePadding().navigationBarsPadding()
        .semantics { paneTitle = controller.resolvedWorkTitle }) {
        Spacer(Modifier.windowInsetsTopHeight(WindowInsets.statusBars))
        Spacer(Modifier.height(64.dp))
        EditorTitleStack(controller)
        val summary = controller.statusSummary
        if (summary.showsTopMeta) EditorTopMetaStrip(summary)
        EditorNoticeBanner(controller, session, showsRichText, onWhatChanged = { showWhatChanged = true })

        val editorSurface: @Composable (Modifier) -> Unit = { modifier ->
            Column(modifier) {
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    // Nothing may edit the buffer behind Rich Text (I1).
                    AndroidView(factory = { session.editor.view }, modifier = Modifier.fillMaxSize(),
                        update = { session.editor.showEditing(!isRichMode) })
                    if (richHost != null) RichEditorLayer(richHost, visible = isRichMode)
                    if (draft.isShowingSwitchTransition) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Row(Modifier.background(tokens.cardFill, RoundedCornerShape(12.dp)).padding(16.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(Modifier.size(20.dp), color = palette.controlInk, strokeWidth = 2.dp)
                            Text("Switching to Rich Text…", color = tokens.primaryInk, lineHeight = 22.sp)
                        }
                    }
                    controller.pasteReport?.let { report ->
                        PasteReportCard(report, onUndoPaste = controller::undoPaste, onDismiss = controller::dismissPaste,
                            modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 12.dp, vertical = 10.dp))
                    }
                }
                WritingMarkupTagBar(session, enabled = !draft.isHandingOff, onLink = { showLink = true })
            }
        }

        if (accessibility) {
            // At accessibility sizes the whole page scrolls, so title, notes and the text stay reachable.
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                ChapterHeadingAndBeforeNotes(controller)
                editorSurface(Modifier.fillMaxWidth().height(300.dp))
                ChapterNotesBlocks(controller, ChapterNotesPlacement.AfterChapter)
            }
        } else {
            Column(Modifier.weight(1f).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                ChapterHeadingAndBeforeNotes(controller, Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp))
                editorSurface(Modifier.weight(1f).fillMaxWidth())
                ChapterNotesBlocks(controller, ChapterNotesPlacement.AfterChapter,
                    Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp))
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(tokens.glassStroke(0.14)))
        EditorStatusLine(summary, onTapNotes = controller::openChapterNotes,
            modifier = Modifier.fillMaxWidth().background(tokens.background.copy(alpha = 0.96f))
                .padding(horizontal = 16.dp, vertical = 8.dp))
    }

    controller.notesSheetTab?.let { tab ->
        ChapterEditorNotesSheet(controller, initialTab = tab, onDismiss = { controller.notesSheetTab = null })
    }
    if (controller.showingDeleteConfirmation) EditorAlert(
        title = controller.deleteAlertTitle, message = controller.deleteAlertMessage,
        confirm = "Delete Chapter", destructive = true, onConfirm = controller::confirmDeleteChapter,
        dismiss = "Cancel", onDismiss = { controller.showingDeleteConfirmation = false })
    if (controller.leaveAfterFailedSave != null) EditorAlert(
        title = "Couldn't save this chapter", message = controller.failedSaveMessage,
        confirm = "Leave Anyway", destructive = true, onConfirm = controller::leaveAnyway,
        dismiss = "Keep Editing", onDismiss = { controller.leaveAfterFailedSave = null })
    session.error?.let { message ->
        EditorAlert(title = "Editor error", message = message, confirm = "OK", onConfirm = { session.error = null },
            onDismiss = { session.error = null })
    }
    if (showLink) WritingInsertLinkDialog(session, link, onLinkChange = { link = it }, onDismiss = { showLink = false })
    RichTextAlerts(draft, showWhatChanged, onDismissWhatChanged = { showWhatChanged = false })
    if (session.recoveries.isNotEmpty()) WritingRecoverySheet(session)
}

/** iOS `titleStack`: the work title over the chapter switcher. */
@Composable
private fun EditorTitleStack(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
        if (controller.resolvedWorkTitle.isNotEmpty()) {
            Text(controller.resolvedWorkTitle, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp,
                maxLines = if (accessibility) 2 else 1, overflow = TextOverflow.Ellipsis)
        }
        ChapterSwitcherMenu(controller)
    }
}

/** iOS `ChapterSwitcherMenu`: every chapter with its words and status, the current one ticked, then New Chapter. */
@Composable
private fun ChapterSwitcherMenu(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    var expanded by remember { mutableStateOf(false) }
    val chapters = controller.switcherChapters
    val current = chapters.firstOrNull { it.id == controller.currentSwitcherChapterID }
    val accessibility = isAccessibilityFontScale()
    Box {
        Row(Modifier.heightIn(min = 36.dp).clickable { expanded = true }
            .semantics { contentDescription = EditorChapterSummary.accessibilityTriggerLabel(current) },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(current?.headerTitle ?: controller.headerChapterTitle, color = tokens.primaryInk, fontSize = 17.sp,
                lineHeight = 22.sp, fontWeight = FontWeight.SemiBold, maxLines = if (accessibility) 2 else 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Icon(Icons.Outlined.KeyboardArrowDown, contentDescription = null, tint = tokens.secondaryInk,
                modifier = Modifier.size(18.dp))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, containerColor = tokens.cardFill) {
            chapters.forEach { chapter ->
                val selected = chapter.id == controller.currentSwitcherChapterID
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(chapter.menuTitle, color = tokens.primaryInk, lineHeight = 22.sp)
                            Text(chapter.menuSubtitle, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                        }
                    },
                    leadingIcon = {
                        if (selected) Icon(Icons.Outlined.Check, contentDescription = null, tint = tokens.primaryInk)
                        else Spacer(Modifier.size(24.dp))
                    },
                    modifier = Modifier.semantics { if (selected) contentDescription = "${chapter.menuTitle}, current" },
                    onClick = { expanded = false; controller.selectChapter(chapter.id) },
                )
            }
            if (controller.showsNewChapter) {
                HorizontalDivider(color = tokens.glassStroke(0.14))
                DropdownMenuItem(text = { Text("New Chapter", color = tokens.primaryInk, lineHeight = 22.sp) },
                    leadingIcon = { Icon(Icons.Outlined.Add, contentDescription = null, tint = tokens.primaryInk) },
                    onClick = { expanded = false; controller.newChapter() })
            }
        }
    }
}

/** iOS `EditorMoreMenu`: the sections of [EditorMoreMenuModel] with only what this editor can do. */
@Composable
private fun EditorMoreMenuButton(controller: ChapterEditorController) {
    val tokens = LocalKudosTokens.current
    var expanded by remember { mutableStateOf(false) }
    val model = controller.menuCapabilities.menuModel()
    val actions = controller.moreMenuActions()
    Box {
        Box {
            EditorToolbarButton(model.triggerAccessibilityLabel, Icons.Outlined.MoreHoriz) { expanded = true }
            if (model.showsUnpostedDot) Box(Modifier.align(Alignment.TopEnd).padding(top = 8.dp, end = 8.dp).size(8.dp)
                .background(tokens.accentInk, CircleShape))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, containerColor = tokens.cardFill) {
            val sections = listOf(
                null to model.topRow,
                "AO3" to model.ao3Items,
                "Export" to model.exportItems,
                "This document" to model.documentItems,
                null to if (model.showsDeleteItem) listOf(model.deleteItem) else emptyList(),
            ).filter { it.second.isNotEmpty() }
            sections.forEachIndexed { index, (title, items) ->
                if (index > 0) HorizontalDivider(color = tokens.glassStroke(0.14))
                if (title != null) Text(title, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp))
                items.forEach { item ->
                    DropdownMenuItem(
                        text = {
                            Column {
                                Text(item.title, lineHeight = 22.sp,
                                    color = if (item.isDestructive) tokens.destructive else tokens.primaryInk)
                                item.subtitle?.let { Text(it, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp) }
                            }
                        },
                        enabled = item.isEnabled,
                        onClick = { expanded = false; actions.dispatch(item.id) },
                    )
                }
            }
        }
    }
}

/** iOS `EditorTopMetaStrip`: the AO3 draft chip and the chapter's word count. */
@Composable
private fun EditorTopMetaStrip(summary: EditorStatusSummary) {
    val tokens = LocalKudosTokens.current
    Row(Modifier.fillMaxWidth().heightIn(min = 30.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        summary.ao3DraftChipText?.let { chip ->
            Text(chip, color = tokens.accentInk, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold,
                modifier = Modifier.background(tokens.accentInk.copy(alpha = if (tokens.theme.isDarkFamily) 0.22f else 0.12f),
                    RoundedCornerShape(50)).padding(horizontal = 8.dp, vertical = 2.dp)
                    .semantics { contentDescription = summary.ao3DraftChipAccessibilityLabel ?: chip })
        }
        Spacer(Modifier.weight(1f))
        summary.chapterWordCountText?.let {
            Text(it, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp,
                style = TextStyle(fontFeatureSettings = "tnum"))
        }
    }
}

/** iOS `noticeBanner`: the "Editing HTML" strip (beta on), What Changed, and the short status line. */
@Composable
private fun EditorNoticeBanner(
    controller: ChapterEditorController,
    session: WritingEditorSession,
    showsRichText: Boolean,
    onWhatChanged: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val draft = session.draft
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxWidth()) {
        if (showsRichText && draft.owner == DraftEditorMode.Source) {
            Row(Modifier.fillMaxWidth().background(tokens.glassFill(0.06)).padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(when {
                    draft.isRichAvailable -> "Editing HTML"
                    draft.isRichPermanentlyDisabled -> "Rich Text unavailable until you reopen"
                    else -> "Rich Text recovering…"
                }, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, modifier = Modifier.weight(1f))
                val enabled = draft.isRichAvailable && !draft.isHandingOff
                TextButton(onClick = { if (enabled) scope.launch { draft.switchToRich() } },
                    modifier = Modifier.alpha(if (enabled) 1f else 0.4f)
                        .semantics { contentDescription = "Switch to Rich Text"; if (!enabled) disabled() }) {
                    Text("Rich Text", color = tokens.scopePalette.controlInk, fontSize = 12.sp, lineHeight = 16.sp,
                        fontWeight = FontWeight.SemiBold)
                }
            }
        } else if (draft.owner == DraftEditorMode.Rich && draft.lastSwitchChanges != null) {
            Text("What Changed", color = tokens.accentInk, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium,
                modifier = Modifier.padding(horizontal = 16.dp).padding(top = 6.dp).heightIn(min = 32.dp)
                    .clickable(onClick = onWhatChanged))
        }
        controller.transientStatusMessage?.let { message ->
            Text(message, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 6.dp))
        }
    }
}

/** iOS `chapterHeadingAndBeforeNotes`: CHAPTER N, the title field, Summary and Notes before. */
@Composable
private fun ChapterHeadingAndBeforeNotes(controller: ChapterEditorController, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("CHAPTER ${controller.resolvedChapterNumber}", color = tokens.secondaryInk, fontSize = 12.sp,
                lineHeight = 16.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.4.sp)
            val style = TextStyle(color = tokens.primaryInk, fontSize = 28.sp, lineHeight = 34.sp,
                fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold)
            BasicTextField(controller.chapterTitle, onValueChange = controller::updateChapterTitle, textStyle = style,
                cursorBrush = SolidColor(tokens.primaryInk),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Chapter title" },
                decorationBox = { input ->
                    Box {
                        if (controller.chapterTitle.isEmpty()) Text("Chapter title", style = style.copy(color = tokens.tertiaryInk))
                        input()
                    }
                })
        }
        ChapterNotesBlocks(controller, ChapterNotesPlacement.BeforeChapter)
    }
}

/** iOS `EditorStatusLine` (footer variant): the goal ring and today's words, then notes, TK markers and Saved. */
@Composable
internal fun EditorStatusLine(summary: EditorStatusSummary, onTapNotes: (() -> Unit)?, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val goal: @Composable () -> Unit = {
        Row(Modifier.semantics(mergeDescendants = true) { contentDescription = summary.goalAccessibilityLabel },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (summary.dailyGoal != null) GoalRing(summary.goalProgress)
            Text(buildGoalText(summary, tokens.primaryInk, tokens.secondaryInk), fontSize = 12.sp, lineHeight = 16.sp,
                maxLines = if (accessibility) 2 else 1, overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontFeatureSettings = "tnum"))
        }
    }
    val trailing: @Composable () -> Unit = {
        val tappable = onTapNotes != null && (summary.noteCount > 0 || summary.tkCount > 0)
        Text(summary.trailingStatusText, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp,
            maxLines = if (accessibility) 2 else 1, overflow = TextOverflow.Ellipsis,
            style = TextStyle(fontFeatureSettings = "tnum"),
            modifier = Modifier.then(if (tappable) Modifier.heightIn(min = 32.dp).clickable { onTapNotes?.invoke() } else Modifier)
                .semantics { contentDescription = summary.trailingAccessibilityLabel })
    }
    if (accessibility) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) { goal(); trailing() }
    } else {
        Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.weight(1f)) { goal() }
            trailing()
        }
    }
}

private fun buildGoalText(summary: EditorStatusSummary, primary: androidx.compose.ui.graphics.Color,
    secondary: androidx.compose.ui.graphics.Color) = androidx.compose.ui.text.buildAnnotatedString {
    pushStyle(androidx.compose.ui.text.SpanStyle(color = primary, fontWeight = FontWeight.SemiBold))
    append(summary.todayWordsText)
    pop()
    summary.goalRemainderText?.let {
        pushStyle(androidx.compose.ui.text.SpanStyle(color = secondary))
        append(" · $it")
        pop()
    }
}

@Composable
private fun GoalRing(progress: Double) {
    val tokens = LocalKudosTokens.current
    val track = tokens.glassStroke(0.22)
    val ink = tokens.accentInk
    androidx.compose.foundation.Canvas(Modifier.size(16.dp)) {
        val stroke = androidx.compose.ui.graphics.drawscope.Stroke(width = size.minDimension * 0.16f, cap = StrokeCap.Round)
        val inset = stroke.width / 2
        val arcSize = androidx.compose.ui.geometry.Size(size.width - stroke.width, size.height - stroke.width)
        val topLeft = androidx.compose.ui.geometry.Offset(inset, inset)
        drawArc(track, 0f, 360f, useCenter = false, topLeft = topLeft, size = arcSize, style = stroke)
        drawArc(ink, -90f, (360 * progress).toFloat(), useCenter = false, topLeft = topLeft, size = arcSize, style = stroke)
    }
}

/** iOS `PasteReportCard` (compact): the headline, what was kept and removed, Undo Paste and dismiss. */
@Composable
private fun PasteReportCard(report: PasteLossReport, onUndoPaste: () -> Unit, onDismiss: () -> Unit, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    val shape = RoundedCornerShape(16.dp)
    Column(modifier.fillMaxWidth().widthIn(max = 560.dp).background(tokens.cardFill, shape)
        .border(0.5.dp, tokens.glassStroke(0.16), shape).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(report.headline, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
        Text(report.summaryText, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TextButton(onClick = onUndoPaste) { Text("Undo Paste", color = tokens.scopePalette.controlInk, lineHeight = 20.sp) }
            TextButton(onClick = onDismiss) { Text("Done", color = tokens.scopePalette.controlInk, lineHeight = 20.sp) }
        }
    }
}

@Composable
internal fun EditorAlert(
    title: String,
    message: String,
    confirm: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    destructive: Boolean = false,
    dismiss: String? = null,
) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    AlertDialog(onDismissRequest = onDismiss, containerColor = tokens.cardFill,
        titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
        title = { Text(title, lineHeight = 28.sp) }, text = { Text(message, lineHeight = 22.sp) },
        confirmButton = { TextButton(onClick = onConfirm) {
            Text(confirm, color = if (destructive) tokens.destructive else palette.controlInk, lineHeight = 20.sp)
        } },
        dismissButton = dismiss?.let { label -> { TextButton(onClick = onDismiss) {
            Text(label, color = palette.controlInk, lineHeight = 20.sp)
        } } })
}
