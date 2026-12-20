package io.github.cidy02.kudos.writing.editor

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.writing.store.WritingChapterDocument
import io.github.cidy02.kudos.writing.store.WritingChapterStatus
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * iOS `LocalChapterEditorScreen`: the account-free chapter editor, backed only by the [WritingDocumentStore]. Opens a
 * manuscript on this device, or makes one, with chapter switching, new chapters and Recently Deleted.
 *
 * The editor for each chapter is a fresh [ChapterEditorController] (iOS `.id(chapterID)`), so a late recovery or save
 * of the chapter left behind can never land in the one now on screen.
 */
@Composable
fun LocalChapterEditorScreen(
    workID: UUID?,
    chapterID: UUID?,
    initialWorkTitle: String,
    store: WritingDocumentStore,
    onClose: () -> Unit,
    recoveryStore: WritingTextRecovery? = null,
    /** Studio's day log (WRITE-7): positive word changes are added to today, and the status line reads today's total. */
    dayLog: io.github.cidy02.kudos.writing.studio.StudioWritingDayLog? = null,
    /** Studio's daily goal; null when off. */
    dailyGoal: Int? = EditorWritingGoal.DEFAULT_GOAL,
) {
    val tokens = LocalKudosTokens.current
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val close by rememberUpdatedState(onClose)
    // Queued saves outlive a recomposition and the screen's own scope, as iOS's tasks do.
    val bridge = remember(store) { ChapterEditorDocumentBridge(store, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)) }
    var workTitle by remember { mutableStateOf(initialWorkTitle) }
    var loaded by remember { mutableStateOf<WritingChapterDocument?>(null) }
    var chapterNumber by remember { mutableIntStateOf(1) }
    var loggedWordsToday by remember { mutableStateOf<Int?>(null) }
    // A recorded change finishes even after the screen goes, as iOS's detached `Task` does.
    val dayLogScope = remember { CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate) }

    // iOS reads the day log on open and on every `didChangeNotification`.
    if (dayLog != null) {
        LaunchedEffect(dayLog) {
            dayLog.revision.collect { loggedWordsToday = runCatching { dayLog.words() }.getOrNull() }
        }
    }

    fun show(document: WritingChapterDocument) {
        loaded = document
        val index = bridge.chapters.indexOfFirst { it.id == document.chapter.id }
        chapterNumber = if (index >= 0) index + 1 else 1
    }

    LaunchedEffect(bridge) {
        if (loaded != null) return@LaunchedEffect
        val snapshot = bridge.open(
            ChapterEditorDocumentTarget.Local(workID, chapterID),
            ChapterEditorChapterPayload(initialWorkTitle, "", "", "", "", "", null, WritingChapterStatus.LOCAL),
        ) ?: return@LaunchedEffect
        workTitle = snapshot.work.title
        show(WritingChapterDocument(snapshot.activeChapter, snapshot.activeBodyHTML))
    }

    val document = loaded
    val openWorkID = bridge.workID
    if (document != null && openWorkID != null) {
        key(document.chapter.id) {
            val controller = remember {
                val chapter = document.chapter
                ChapterEditorController(
                    workTitle = workTitle,
                    chapterNumber = chapterNumber,
                    initial = ChapterEditorFields(chapter.title, chapter.summary, chapter.notesBefore, chapter.notesAfter,
                        document.bodyHTML),
                    recoveryTarget = ChapterEditorController.recoveryTarget(openWorkID, chapter.id),
                    localDocumentTarget = ChapterEditorDocumentTarget.Local(openWorkID, chapter.id),
                    bridge = bridge,
                    scope = scope,
                    onSwitchLocalChapter = { next -> scope.launch { bridge.switchChapter(next)?.let(::show) } },
                    onNewLocalChapter = { scope.launch { bridge.addChapter()?.let(::show) } },
                    onDeleteLocalChapter = { scope.launch { bridge.deleteActiveChapter()?.let(::show) } },
                    isActive = { lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) },
                    copyToClipboard = { html -> copyAO3HTML(context, html) },
                    dismiss = { close() },
                    dailyGoal = dailyGoal,
                    onDayLogDelta = { delta ->
                        if (dayLog != null) dayLogScope.launch { runCatching { dayLog.record(delta) } }
                    },
                )
            }
            androidx.compose.runtime.SideEffect {
                controller.dailyGoal = dailyGoal
                controller.loggedWordsToday = loggedWordsToday
            }
            LaunchedEffect(controller) {
                androidx.compose.runtime.snapshotFlow { controller.currentWordCount to (controller.initialWordCount != null) }
                    .collect { controller.reportWordsForDayLog() }
            }
            ChapterEditorScreen(controller, recoveryStore)
        }
    } else {
        ProvidePushedShellChrome(hasSubjectHeader = true, hideTabBar = true, onBack = onClose)
        val error = bridge.lastError
        Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
            if (error != null) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Outlined.WarningAmber, contentDescription = null, tint = tokens.secondaryInk,
                        modifier = Modifier.size(40.dp))
                    Text("Couldn't Open Document", color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp,
                        fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
                    Text(error, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp, textAlign = TextAlign.Center)
                }
            } else {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    CircularProgressIndicator(color = tokens.scopePalette.controlInk)
                    Text("Opening document…", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
                }
            }
        }
    }
}
