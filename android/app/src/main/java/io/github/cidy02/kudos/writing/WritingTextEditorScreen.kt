package io.github.cidy02.kudos.writing

import io.github.cidy02.kudos.app.DebugShotEffect
import android.content.ComponentCallbacks2
import android.content.res.Configuration
import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import android.os.Build
import android.view.View
import android.view.ViewGroup
import androidx.compose.ui.platform.LocalConfiguration
import io.github.cidy02.kudos.KudosApplication
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.writing.rich.RichEditorAppearance
import io.github.cidy02.kudos.writing.rich.RichEditorFeatureFlag
import io.github.cidy02.kudos.writing.rich.RichEditorHost
import io.github.cidy02.kudos.writing.rich.RichEditorPrewarmPool
import io.github.cidy02.kudos.writing.rich.RichEditorTheme
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import java.text.DateFormat
import java.text.NumberFormat
import java.util.Date

/** Optional chapter callbacks carry no client, auth service or form into the editor. */
data class WritingChapterEditorActions(val preview: () -> Unit, val deleteName: String? = null, val delete: () -> Unit = {})

/** One string, with optional explicit caller actions. */
@Composable
fun WritingTextEditorScreen(
    text: String,
    title: String,
    account: String,
    target: String,
    field: String,
    onDone: (String) -> Unit,
    onBack: () -> Unit,
    ruleTitle: String? = null,
    onCheckpoint: (String) -> Unit = {},
    chapterActions: WritingChapterEditorActions? = null,
    notifyWritingTab: Boolean = true,
) {
    val context = LocalContext.current
    val updatedCheckpoint by rememberUpdatedState(onCheckpoint)
    val richTextEnabled = rememberRichTextEditorFlag()
    val background by rememberUpdatedState(LocalKudosTokens.current.background.toArgb())
    val session = remember(account, target, field, notifyWritingTab) {
        WritingEditorSession(WritingNativeTextField(context, text), text,
            WritingTextRecovery.inFilesDir(
                context.filesDir.toPath(),
                onDraftSaved = if (notifyWritingTab) {
                    { savedAccount -> io.github.cidy02.kudos.app.WritingTabEvents.notifyDraftSaved(savedAccount) }
                } else {
                    null
                }
            ), account, target, field,
            CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate), SystemClock::uptimeMillis,
            onCheckpoint = { updatedCheckpoint(it) },
            // Only the chapter text can switch (iOS `showsRichTextSwitch`); the host is made on the first switch.
            richTransportFactory = if (field == "content") {
                { claimRichEditorHost(context, background) }
            } else {
                null
            })
    }
    WritingTextEditorContent(session, title, ruleTitle, onDone, onBack, chapterActions,
        showsRichTextSwitch = RichEditorFeatureFlag.showsRichTextSwitch(field, richTextEnabled))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WritingTextEditorContent(
    session: WritingEditorSession,
    title: String,
    ruleTitle: String?,
    onDone: (String) -> Unit,
    onBack: () -> Unit,
    chapterActions: WritingChapterEditorActions? = null,
    /** The Rich Text / HTML switch: the beta flag is on and this is the chapter text. */
    showsRichTextSwitch: Boolean = false,
) {
    val tokens = LocalKudosTokens.current
    val draft = session.draft
    val scope = rememberCoroutineScope()
    val isRichMode = draft.owner == DraftEditorMode.Rich
    val isHandingOff = draft.isHandingOff
    val showsModeSwitch = showsRichTextSwitch && !session.isPreviewing
    val richHost = session.richTransport as? RichEditorHost
    var showWhatChanged by remember { mutableStateOf(false) }
    val palette = tokens.scopePalette
    val density = LocalDensity.current
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var showDeleteChapter by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    var showLink by remember { mutableStateOf(false) }
    var link by remember { mutableStateOf("https://") }
    // In Rich Text, leaving commits in the session's own scope as the screen goes (iOS `teardownEditor`).
    val leave = {
        if (draft.owner == DraftEditorMode.Source) {
            session.editor.commitComposition(); session.scheduler.fireNow(); session.editor.endEditing()
        }
        onBack()
    }
    // iOS `closeEditor`: Rich Text waits for its commit; HTML is the instant synchronous checkpoint.
    var isClosing by remember { mutableStateOf(false) }
    val close: (() -> Unit) -> Unit = { then ->
        if (draft.owner == DraftEditorMode.Rich) {
            // A second tap while the page commits must not finish the screen twice.
            if (!isClosing) {
                isClosing = true
                scope.launch { onDone(session.commitForDone()); then() }
            }
        } else {
            onDone(session.done()); then()
        }
    }
    DebugShotEffect("text-editor") { name ->
        session.opening.join()
        if (name == "texteditor") session.keepFormText()
    }

    BackHandler(enabled = session.recoveries.isEmpty() && !showLink && session.error == null && !showDeleteChapter, onBack = leave)
    // The field's name in the bar, as iOS's inline title ("Chapter text", "Summary", "End notes"):
    // 3gx removed the large heading, which had been the only place it was named.
    ProvidePushedShellChrome(hasSubjectHeader = true, hideTabBar = true, customTitle = title, wholeTitleOnly = true, onBack = {
        if (session.recoveries.isEmpty()) leave()
    }, trailingContent = {
        EditorToolbarButton(if (session.isPreviewing) "Edit" else "Preview",
            if (session.isPreviewing) Icons.Outlined.Code else Icons.Outlined.Visibility,
            enabled = !isRichMode && !isHandingOff, action = session::togglePreview)
        // In Rich Text these route to the page's history (U1); both are off during a hand-off.
        EditorToolbarButton("Undo", Icons.AutoMirrored.Outlined.Undo, !session.isPreviewing && !isHandingOff, draft::undo)
        EditorToolbarButton("Redo", Icons.AutoMirrored.Outlined.Redo, !session.isPreviewing && !isHandingOff, draft::redo)
        Box {
            EditorToolbarButton("More", Icons.Outlined.MoreHoriz) { more = true }
            DropdownMenu(expanded = more, onDismissRequest = { more = false }, containerColor = tokens.cardFill) {
                DropdownMenuItem(text = { Text("Paste as plain text", color = tokens.primaryInk, lineHeight = 22.sp) },
                    enabled = !session.isPreviewing && !isRichMode && !isHandingOff,
                    onClick = { more = false; session.editor.pastePlainText() })
                if (chapterActions != null) {
                    DropdownMenuItem(text = { Text("Preview on AO3", color = tokens.primaryInk, lineHeight = 22.sp) },
                        onClick = { more = false; close(chapterActions.preview) })
                    if (chapterActions.deleteName != null) DropdownMenuItem(
                        text = { Text("Delete chapter", color = tokens.destructive, lineHeight = 22.sp) },
                        onClick = { more = false; showDeleteChapter = true })
                }
            }
        }
        EditorToolbarButton("Done", Icons.Outlined.Check) { close {} }
    })

    SideEffect {
        session.editor.setAppearance(tokens.primaryInk.toArgb(), with(density) { 15.5.sp.toPx() })
        draft.isRichPreloadEnabled = showsRichTextSwitch
    }
    // The page's theme and N5 appearance follow the app's; the page is told only once it is configured.
    val richTheme = richEditorTheme(density.fontScale)
    LaunchedEffect(draft, richTheme) { draft.updateTheme(richTheme) }
    val appearance = richEditorAppearance(density.fontScale)
    LaunchedEffect(richHost, appearance) {
        val host = richHost ?: return@LaunchedEffect
        host.appearanceProvider = { appearance }
        host.updateAppearance(appearance)
    }
    LaunchedEffect(richHost, tokens.background) { richHost?.applyNativeBackgroundColor(tokens.background.toArgb()) }
    DisposableEffect(session, lifecycle, context) {
        val observer = LifecycleEventObserver { _, event ->
            // §8.1 / W4: checkpoint without committing a composition; an idle preload is dropped.
            when (event) {
                Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP -> draft.handleSceneInactiveOrBackground()
                Lifecycle.Event.ON_RESUME -> draft.handleSceneActive()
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
            session.finish()
        }
    }

    Column(Modifier.fillMaxSize().subjectScreenWash(palette).imePadding().navigationBarsPadding()
        .semantics { paneTitle = title }) {
        Spacer(Modifier.windowInsetsTopHeight(WindowInsets.statusBars))
        Spacer(Modifier.height(76.dp))
        val words = session.wordCount?.let { "${NumberFormat.getIntegerInstance().format(it)} ${if (it == 1) "word" else "words"}" }
        // At accessibility size the figure gets its own line; don't clip the shared header's one-line count.
        val accessibility = isAccessibilityFontScale()
        SectionRuleHeader(ruleTitle ?: title, countText = if (accessibility) null else words,
            modifier = Modifier.padding(top = 8.dp))
        if (accessibility && words != null) Text(words, color = tokens.tertiaryInk, fontSize = 11.sp,
            lineHeight = 16.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.padding(horizontal = 16.dp))
        if (showsModeSwitch) RichTextModeSwitch(draft, onSwitch = { next ->
            scope.launch { if (next == DraftEditorMode.Rich) draft.switchToRich() else draft.switchToSource() }
        }, onWhatChanged = { showWhatChanged = true })
        Box(Modifier.weight(1f).fillMaxWidth()) {
            // Nothing may edit the buffer behind Preview or Rich Text (I1).
            AndroidView(factory = { session.editor.view }, modifier = Modifier.fillMaxSize(),
                update = { session.editor.showEditing(!session.isPreviewing && !isRichMode) })
            if (richHost != null) RichEditorLayer(richHost, visible = !session.isPreviewing && isRichMode)
            if (draft.isShowingSwitchTransition) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Row(Modifier.background(tokens.cardFill, RoundedCornerShape(12.dp)).padding(16.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), color = palette.controlInk, strokeWidth = 2.dp)
                    Text("Switching to Rich Text…", color = tokens.primaryInk, lineHeight = 22.sp)
                }
            }
            if (session.isPreviewing) EditorPreview(session.previewState)
        }
        Text("Recovery copy on this device · Save from the work form", color = tokens.secondaryInk,
            fontSize = 11.5.sp, lineHeight = 17.sp,
            modifier = Modifier.align(Alignment.End).padding(horizontal = 16.dp, vertical = 4.dp))
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(tokens.glassStroke(0.12)))
        WritingMarkupTagBar(session, enabled = !session.isPreviewing && !isHandingOff, onLink = { showLink = true })
    }

    if (showDeleteChapter && chapterActions?.deleteName != null) AlertDialog(
        onDismissRequest = { showDeleteChapter = false }, containerColor = tokens.cardFill,
        titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
        title = { Text("Delete “${chapterActions.deleteName}”?", lineHeight = 28.sp) },
        text = { Text("This will delete all comments on the chapter as well and cannot be undone.", lineHeight = 22.sp) },
        confirmButton = { TextButton(onClick = {
            showDeleteChapter = false; close(chapterActions.delete)
        }) { Text("Delete on AO3", color = tokens.destructive, lineHeight = 20.sp) } },
        dismissButton = { TextButton(onClick = { showDeleteChapter = false }) { Text("Cancel", color = palette.controlInk, lineHeight = 20.sp) } })

    session.error?.let { message ->
        AlertDialog(onDismissRequest = { session.error = null }, containerColor = tokens.cardFill,
            titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
            title = { Text("Editor error", lineHeight = 28.sp) }, text = { Text(message, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = { session.error = null }) {
                Text("OK", color = palette.controlInk, lineHeight = 20.sp)
            } })
    }
    if (showLink) WritingInsertLinkDialog(session, link, onLinkChange = { link = it }, onDismiss = { showLink = false })

    RichTextAlerts(draft, showWhatChanged, onDismissWhatChanged = { showWhatChanged = false })

    if (session.recoveries.isNotEmpty()) {
        WritingRecoverySheet(session)
    }
}

/** The beta flag from device-local settings; off where the app container isn't there (tests, previews). */
@Composable
internal fun rememberRichTextEditorFlag(): Boolean = rememberRichTextEditorFlagOrNull() ?: false

/** Null until the stored value is read, so a screen doesn't act on the default first. */
@Composable
private fun rememberRichTextEditorFlagOrNull(): Boolean? {
    val context = LocalContext.current
    val flow = remember(context) {
        val application = context.applicationContext as? KudosApplication
        runCatching { application?.container?.settingsRepository?.experimentalRichTextEditorEnabled }.getOrNull()
            ?: flowOf(false)
    }
    return flow.collectAsState(initial = null).value
}

/** §9.3: claims the pre-warmed host when there is one, so opening Rich Text costs no page load. */
internal fun claimRichEditorHost(context: android.content.Context, backgroundColor: Int): RichEditorHost {
    val host = RichEditorPrewarmPool.shared(context).takeOrCreateHost(backgroundColor) as? RichEditorHost
        ?: RichEditorHost(context.applicationContext, backgroundColor)
    host.attachContext(context)
    return host
}

/** iOS `richEditorTheme`: the app's page colours, the serif stack and the editor's 15.5 size at the font scale. */
@Composable
internal fun richEditorTheme(fontScale: Float): RichEditorTheme {
    val tokens = LocalKudosTokens.current
    return RichEditorTheme(
        background = cssHex(tokens.background), text = cssHex(tokens.primaryInk), accent = cssHex(tokens.accentInk),
        link = cssHex(tokens.scopePalette.controlInk), fontFamily = RichEditorTheme.DEFAULT_FONT_FAMILY,
        fontSizePx = 15.5 * fontScale, lineHeight = RichEditorTheme.DEFAULT_LINE_HEIGHT,
    )
}

/** N5 / N13: the platform's text size, dark theme and bold text, for the page's `setAppearance`. */
@Composable
internal fun richEditorAppearance(fontScale: Float): RichEditorAppearance {
    val tokens = LocalKudosTokens.current
    val configuration = LocalConfiguration.current
    val boldText = if (Build.VERSION.SDK_INT >= 31) {
        val adjustment = configuration.fontWeightAdjustment
        adjustment != Configuration.FONT_WEIGHT_ADJUSTMENT_UNDEFINED && adjustment > 0
    } else {
        false
    }
    return RichEditorAppearance(
        fontFamily = RichEditorTheme.DEFAULT_FONT_FAMILY, fontSizePx = 15.5 * fontScale,
        lineHeight = RichEditorTheme.DEFAULT_LINE_HEIGHT, contentSizeCategory = "android",
        isAccessibilityCategory = isAccessibilityFontScale(), colorScheme = if (tokens.theme.isDarkFamily) "dark" else "light",
        increaseContrast = false, boldText = boldText,
    )
}

internal fun cssHex(color: androidx.compose.ui.graphics.Color): String =
    String.format(java.util.Locale.ROOT, "#%06X", color.toArgb() and 0xFFFFFF)

/** iOS `modeSwitchBar`: the Rich Text / HTML picker, the unavailable caption and "What changed". */
@Composable
private fun RichTextModeSwitch(draft: DraftSession, onSwitch: (DraftEditorMode) -> Unit, onWhatChanged: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val unavailable = !draft.isRichAvailable && draft.owner == DraftEditorMode.Source
    val disabled = draft.isHandingOff || unavailable
    Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 4.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        SubjectSegmentedControl(
            options = listOf(DraftEditorMode.Rich, DraftEditorMode.Source),
            selected = draft.displayedMode,
            onSelect = { next -> if (!disabled && next != draft.displayedMode) onSwitch(next) },
            title = { it.title },
            modifier = Modifier.alpha(if (disabled) 0.4f else 1f).semantics { if (disabled) disabled() },
            contentDescription = "Editor mode",
        )
        if (unavailable) {
            Text(if (draft.isRichPermanentlyDisabled) "Rich Text is unavailable until you reopen this editor."
                else "Rich Text is temporarily unavailable while it recovers.",
                color = tokens.secondaryInk, fontSize = 11.sp, lineHeight = 16.sp)
        } else if (draft.owner == DraftEditorMode.Rich && draft.lastSwitchChanges != null) {
            Text("What changed", color = tokens.accentInk, fontSize = 11.sp, lineHeight = 16.sp,
                modifier = Modifier.heightIn(min = 32.dp).clickable(onClick = onWhatChanged))
        }
    }
}

/**
 * The page host's stable container in the editor's place. Hidden (not removed) outside Rich Text, so the page stays
 * loaded as the warm preload (W5) and is never recreated on recomposition (§10.2).
 */
@Composable
internal fun RichEditorLayer(host: RichEditorHost, visible: Boolean) {
    key(host) {
        AndroidView(
            factory = {
                (host.container.parent as? ViewGroup)?.removeView(host.container)
                host.container
            },
            modifier = Modifier.fillMaxSize(),
            update = { container ->
                container.visibility = if (visible) View.VISIBLE else View.INVISIBLE
                container.importantForAccessibility = if (visible) View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
                    else View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            },
        )
    }
}

/** iOS `richEditorAlerts` and the "What Changed" alert. */
@Composable
internal fun RichTextAlerts(draft: DraftSession, showWhatChanged: Boolean, onDismissWhatChanged: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    val scope = rememberCoroutineScope()
    draft.pendingLossConfirmation?.let { confirmation ->
        AlertDialog(onDismissRequest = draft::cancelPendingRichSwitch, containerColor = tokens.cardFill,
            titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
            title = { Text("Switch to Rich Text?", lineHeight = 28.sp) },
            text = { Text(confirmation.message, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = { scope.launch { draft.confirmLossAndCompleteSwitchToRich() } }) {
                Text("Switch Anyway", color = palette.controlInk, lineHeight = 20.sp)
            } },
            dismissButton = { TextButton(onClick = draft::cancelPendingRichSwitch) {
                Text("Cancel", color = palette.controlInk, lineHeight = 20.sp)
            } })
    }
    draft.noticeMessage?.let { message ->
        AlertDialog(onDismissRequest = { draft.noticeMessage = null }, containerColor = tokens.cardFill,
            titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
            title = { Text("Rich Text", lineHeight = 28.sp) }, text = { Text(message, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = { draft.noticeMessage = null }) {
                Text("OK", color = palette.controlInk, lineHeight = 20.sp)
            } })
    }
    val changes = draft.lastSwitchChanges
    if (showWhatChanged && changes != null) {
        AlertDialog(onDismissRequest = onDismissWhatChanged, containerColor = tokens.cardFill,
            titleContentColor = tokens.primaryInk, textContentColor = tokens.secondaryInk,
            title = { Text("What Changed", lineHeight = 28.sp) },
            text = { Text(changes.nonBlockingChangesSummary, lineHeight = 22.sp) },
            confirmButton = { TextButton(onClick = onDismissWhatChanged) {
                Text("OK", color = palette.controlInk, lineHeight = 20.sp)
            } })
    }
}

/**
 * §9.3: keeps one hidden Rich Text page warm while a Writing screen is up and the beta flag is on (iOS
 * `richEditorPrewarm`). The flag turned off drops it.
 */
@Composable
fun RichEditorPrewarmEffect() {
    val context = LocalContext.current
    val enabled = rememberRichTextEditorFlagOrNull()
    val background = LocalKudosTokens.current.background.toArgb()
    LaunchedEffect(enabled, background) {
        if (enabled == null) return@LaunchedEffect
        RichEditorPrewarmPool.shared(context).prewarmIfNeeded(background, isFeatureEnabled = enabled)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WritingRecoverySheet(
    session: WritingEditorSession,
    presentSheet: @Composable (androidx.compose.ui.graphics.Color, @Composable () -> Unit) -> Unit = { ground, content ->
        val tokens = LocalKudosTokens.current
        val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true,
            confirmValueChange = { it != SheetValue.Hidden })
        ModalBottomSheet(onDismissRequest = {}, sheetState = sheet, containerColor = ground,
            contentColor = tokens.primaryInk, scrimColor = tokens.primaryInk.copy(alpha = 0.32f), dragHandle = null) { content() }
    }
) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    presentSheet(tokens.sheetGround) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.85f).verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Recover unfinished text?", fontSize = 18.sp, lineHeight = 25.sp, fontWeight = FontWeight.SemiBold)
            val copy = session.selectedRecovery
            if (copy != null) {
                if (session.recoveries.size > 1) Column {
                    Text("Local copy", color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 18.sp)
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        session.recoveries.forEach { item ->
                            TextButton(onClick = { session.selectRecovery(item) }) {
                                Text(recoveryDate(item.entry.savedAt), color = palette.controlInk, lineHeight = 20.sp,
                                    fontWeight = if (item == copy) FontWeight.Bold else FontWeight.Normal)
                            }
                        }
                    }
                }
                Text("A recovery copy was saved on this device ${recoveryDate(copy.entry.savedAt)}.", lineHeight = 22.sp)
                if (session.recoveryFormChanged) Text(
                    "The text on the form has changed since this copy began. Review the copy before restoring it.",
                    color = tokens.secondaryInk, lineHeight = 22.sp)
                // A line at a time: one Text holding a whole chapter froze the sheet for seconds.
                val lines = remember(copy) { copy.entry.text.lines() }
                SelectionContainer {
                    LazyColumn(Modifier.heightIn(max = 240.dp)) {
                        items(lines) { Text(it, fontFamily = FontFamily.Monospace, fontSize = 14.sp, lineHeight = 20.sp) }
                    }
                }
                // Always visible beneath the independently scrolling copy.
                Column {
                    // The copy is drawn a line at a time, so selecting it takes a line at a time;
                    // this copies all of it (A83; iOS has the same action).
                    val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
                    val context = androidx.compose.ui.platform.LocalContext.current
                    EditorSheetAction("Copy text", { copyRecoveryText(context, clipboard, copy.entry.text) })
                    EditorSheetAction("Restore local copy", session::restore)
                    EditorSheetAction("Keep form text", session::keepFormText)
                    EditorSheetAction("Delete this local copy", { session.deleteSelectedCopy() }, destructive = true)
                }
            }
        }
    }
}

@Composable
internal fun EditorToolbarButton(name: String, icon: ImageVector, enabled: Boolean = true, action: () -> Unit) {
    ToolbarCircleButton(onClick = { if (enabled) action() }, accessibilityName = name,
        modifier = Modifier.alpha(if (enabled) 1f else 0.4f).semantics { if (!enabled) disabled() },
        palette = LocalKudosTokens.current.scopePalette) { Icon(icon, contentDescription = null) }
}

@Composable
private fun EditorSheetAction(text: String, action: () -> Unit, destructive: Boolean = false) {
    val tokens = LocalKudosTokens.current
    TextButton(onClick = action) {
        Text(text, lineHeight = 22.sp, color = if (destructive) tokens.destructive else tokens.scopePalette.controlInk)
    }
}

internal fun recoveryDate(seconds: Double): String = DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(
    Date(((seconds + 978_307_200) * 1_000).toLong()))

@Composable
internal fun EditorPreview(state: WritingBufferPreview.State?) {
    val tokens = LocalKudosTokens.current
    when (state) {
        null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(color = tokens.scopePalette.controlInk)
        }
        WritingBufferPreview.State.Failed -> Column(Modifier.fillMaxSize().padding(16.dp),
            verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Outlined.WarningAmber, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(48.dp))
            Text("Couldn't render this HTML", fontSize = 20.sp, lineHeight = 27.sp, color = tokens.primaryInk)
            Text("Your text is unchanged.", lineHeight = 22.sp, color = tokens.secondaryInk)
        }
        // Lazy: a full-length chapter is over a thousand paragraphs.
        is WritingBufferPreview.State.Rendered -> LazyColumn(
            Modifier.fillMaxSize().semantics { contentDescription = "Preview" },
            contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            items(state.blocks) { block ->
                WritingPreviewParagraph(block)
            }
        }
    }
}

@Composable
internal fun WritingPreviewParagraph(block: WritingBufferPreview.Block) {
    val tokens = LocalKudosTokens.current
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (block.listItem) Text("•", fontSize = 15.5.sp, lineHeight = 25.sp, color = tokens.primaryInk)
        // AO3RichTextView's own default .body overrides the editor's outer font modifier.
        Text(buildAnnotatedString {
            block.runs.forEach { run ->
                withStyle(SpanStyle(fontWeight = if (run.isBold) FontWeight.Bold else FontWeight.Normal,
                    fontStyle = if (run.isItalic) FontStyle.Italic else FontStyle.Normal,
                    color = if (run.link != null) tokens.scopePalette.controlInk else tokens.primaryInk,
                    textDecoration = if (run.link != null) TextDecoration.Underline else null)) { append(run.text) }
            }
        }, fontFamily = FontFamily.Default, fontSize = 17.sp, lineHeight = 24.sp)
    }
}

/**
 * Copies a recovery copy, or shares it as a text file when it is too long for the clipboard: a
 * chapter near AO3's limit is about a megabyte, over what the clipboard's transfer carries, and
 * setPrimaryClip then throws (A85) on the very screen meant to rescue that text.
 */
internal fun copyRecoveryText(
    context: android.content.Context,
    clipboard: androidx.compose.ui.platform.ClipboardManager,
    text: String
) {
    if (text.length <= RECOVERY_CLIPBOARD_LIMIT &&
        runCatching { clipboard.setText(androidx.compose.ui.text.AnnotatedString(text)) }.isSuccess) return
    runCatching {
        val dir = java.io.File(context.cacheDir, "recovery-copy").apply { mkdirs() }
        val file = java.io.File(dir, "Recovered text.txt").apply { writeText(text) }
        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val send = android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain")
            .putExtra(android.content.Intent.EXTRA_STREAM, uri)
            .addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(android.content.Intent.createChooser(send, "Recovered text")
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

/** Characters the clipboard takes safely (UTF-16, well under the ~1 MB transaction limit). */
internal const val RECOVERY_CLIPBOARD_LIMIT = 200_000

/**
 * The AO3 tag bar under the HTML field (and, until the keys bar lands, under Rich Text, where it sends page commands:
 * WRITE-4 decision 1). Shared by the field editor and the whole-chapter editor.
 */
@Composable
internal fun WritingMarkupTagBar(session: WritingEditorSession, enabled: Boolean, onLink: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val draft = session.draft
    val isRichMode = draft.owner == DraftEditorMode.Rich
    Column(Modifier.fillMaxWidth().background(tokens.glassFill(0.09)).padding(horizontal = 14.dp, vertical = 11.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp)) {
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            WritingMarkup.tags.forEach { tag ->
                val shape = RoundedCornerShape(9.dp)
                Column(Modifier.heightIn(min = 48.dp).background(tokens.glassFill(0.09), shape).border(0.5.dp, tokens.glassStroke(0.13), shape)
                    .clickable(enabled = enabled) {
                        when {
                            tag.element == "a" -> onLink()
                            isRichMode -> WritingMarkup.richCommand(tag.element)?.let(draft::applyRichCommand)
                            else -> session.editor.insert(tag.element)
                        }
                    }.semantics { contentDescription = tag.name }
                    .padding(horizontal = 11.dp, vertical = 7.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("<${tag.tagLabel}>", fontSize = 13.sp, lineHeight = 18.sp, fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold, color = tokens.primaryInk)
                    Text(tag.name.lowercase(), fontSize = 8.5.sp, lineHeight = 12.sp, color = tokens.secondaryInk)
                }
            }
        }
        Text("AO3 supports only certain formatting. The toolbar adds formatting that AO3 can keep when you post.",
            fontSize = 10.5.sp, lineHeight = 15.sp, color = tokens.secondaryInk)
    }
}

/** The tag bar's "Insert link" alert (iOS `.alert("Insert link")`). */
@Composable
internal fun WritingInsertLinkDialog(session: WritingEditorSession, link: String, onLinkChange: (String) -> Unit, onDismiss: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val palette = tokens.scopePalette
    val draft = session.draft
    AlertDialog(onDismissRequest = onDismiss, containerColor = tokens.cardFill,
        titleContentColor = tokens.primaryInk,
        title = { Text("Insert link", lineHeight = 28.sp) },
        text = {
            BasicTextField(link, onValueChange = onLinkChange, singleLine = true,
                cursorBrush = SolidColor(tokens.primaryInk),
                textStyle = TextStyle(color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Link URL" },
                decorationBox = { input ->
                    Box { if (link.isEmpty()) Text("https://example.com", color = tokens.secondaryInk, lineHeight = 22.sp); input() }
                })
        },
        confirmButton = { TextButton(onClick = {
            onDismiss()
            when {
                !WritingMarkup.safeLink(link) -> session.error = "Enter an HTTP, HTTPS, or mailto link."
                draft.owner == DraftEditorMode.Rich -> draft.applyRichCommand(WritingMarkup.linkCommand(link))
                else -> session.editor.insert("a", link)
            }
        }) { Text("Insert", color = palette.controlInk, lineHeight = 20.sp) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel", color = palette.controlInk, lineHeight = 20.sp) } })
}
