package io.github.cidy02.kudos.library

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.rememberKudosHaptics
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.systemAnimationsEnabled
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight
import kotlinx.coroutines.launch

/**
 * LIB-5, iOS `QueueSortNewView` (T-529, board `Queue-Sort`): the queue's New works one at a time,
 * Keep / Later / Drop with Undo back to the start of the session. Shown full screen over the
 * queue page, as iOS's full-screen cover. "Swipe left to drop, right to keep".
 */
@Composable
internal fun QueueSortNewScreen(
    repository: ReadingQueueRepository,
    queue: ReadingQueue,
    membershipIds: List<String>,
    palette: SubjectPalette,
    /** iOS `LibraryWorkSwipePrivacy.allowsRowActions`: a hidden or blurred work is passed over. */
    isVisible: (SavedWork) -> Boolean,
    /** Changes when Hide Mature or a reveal changes, so the cursor steps over a newly hidden work. */
    privacyKey: Any?,
    onDismiss: () -> Unit
) {
    val engine = repository.sortNew
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    val view = LocalView.current
    val haptics = rememberKudosHaptics()
    val animations = systemAnimationsEnabled()
    val large = isAccessibilityFontScale()
    val session = remember(queue.id) { QueueSortSession(queue.id, membershipIds) }
    var version by remember { mutableIntStateOf(0) }
    var current by remember { mutableStateOf<Pair<ReadingQueueMembership, SavedWork>?>(null) }
    var loaded by remember { mutableStateOf(false) }
    var hasNext by remember { mutableStateOf(false) }
    var committing by remember { mutableStateOf(false) }
    var undoError by remember { mutableStateOf<String?>(null) }
    var undoNotice by remember { mutableStateOf<String?>(null) }
    val flyOut = remember { Animatable(0f) }
    var dragX by remember { mutableStateOf(0f) }

    suspend fun refresh() {
        engine.skipMissing(session, queue.id, isVisible)
        current = session.currentMembershipID?.let { engine.membership(it, queue.id) }
        hasNext = session.membershipIDs.drop(session.sortedCount + 1).any { id ->
            if (id in session.unrevisitableIDs) return@any false
            val (membership, work) = engine.membership(id, queue.id) ?: return@any false
            (!session.requiresNewState || membership.stateRaw == "new") && isVisible(work)
        }
        loaded = true
        version = session.version
    }

    LaunchedEffect(queue.id, privacyKey) {
        if (repository.getQueue(queue.id)?.isDeleted != false) onDismiss() else refresh()
    }

    fun announce(message: String) {
        @Suppress("DEPRECATION")
        view.announceForAccessibility(message)
    }

    fun decide(action: QueueSortAction, widthPx: Float) {
        val (membership, work) = current ?: return
        if (committing) return
        committing = true
        haptics.selection()
        scope.launch {
            try {
                // Later has nowhere to fly; without animations the cards only change.
                if (animations && action != QueueSortAction.Later) {
                    flyOut.snapTo(dragX)
                    dragX = 0f
                    val target = maxOf(640f, widthPx + 80f) * if (action == QueueSortAction.Keep) 1 else -1
                    flyOut.animateTo(target, tween(180))
                }
                val applied = engine.apply(action, session, queue.id, membership.id, work.id, isVisible)
                refresh()
                if (applied) {
                    val next = current?.second
                    announce(session.announcement(action, next?.title, nextIsConcealed = false))
                }
            } finally {
                flyOut.snapTo(0f)
                dragX = 0f
                committing = false
            }
        }
    }

    fun undo() {
        if (!session.canUndo || committing) return
        haptics.selection()
        scope.launch {
            committing = true
            try {
                when (val outcome = engine.undo(session, queue.id, isVisible)) {
                    is QueueSortUndoResult.Undone, is QueueSortUndoResult.UndoneSkippingHidden -> {
                        refresh()
                        announce(session.undoAnnouncement(current?.second?.title, nextIsConcealed = false))
                        if (outcome is QueueSortUndoResult.UndoneSkippingHidden) {
                            undoNotice = QueueSortSession.skippedHiddenNotice(outcome.skippedHidden)
                        }
                    }
                    is QueueSortUndoResult.Hidden -> undoError =
                        "That work is hidden by your mature content privacy settings. Show mature content to undo this step."
                    is QueueSortUndoResult.SaveFailed -> undoError = "Couldn’t save the Undo. Nothing was changed; try again."
                    is QueueSortUndoResult.Blocked -> {
                        refresh()
                        undoError = "That change couldn’t be undone because the work or queue was changed or deleted elsewhere."
                    }
                    QueueSortUndoResult.NothingToUndo -> Unit
                }
            } finally {
                committing = false
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
    ) {
        BoxWithConstraints(Modifier.fillMaxSize().background(tokens.background).systemBarsPadding()) {
            val widthPx = with(LocalDensity.current) { maxWidth.toPx() }
            val shownVersion = version
            Column(Modifier.fillMaxSize()) {
                // Toolbar: Close, "Sort New" over "3 of 7 · Queue", Undo.
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    IconButton(onClick = onDismiss) {
                        Icon(Icons.Filled.Close, contentDescription = "Close", tint = palette.controlInk)
                    }
                    Column(
                        Modifier.weight(1f).semantics(mergeDescendants = true) { heading() },
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Text("Sort New", style = KudosType.headline, color = tokens.primaryInk)
                        Text(session.subtitle(queue.displayName), style = KudosType.caption1, color = tokens.secondaryInk)
                    }
                    TextButton(onClick = { undo() }, enabled = session.canUndo && !committing) {
                        Text("Undo", color = if (session.canUndo && !committing) palette.controlInk else tokens.tertiaryInk)
                    }
                }
                val shown = current
                if (!loaded) {
                    Spacer(Modifier.weight(1f))
                } else if (shown == null) {
                    FinishedView(session, palette, onDone = onDismiss, modifier = Modifier.weight(1f))
                } else {
                    val (membership, work) = shown
                    val footer = QueueSortSession.footerLine(ReadingQueueSections.minutesLeft(work), membership.originLabel)
                    val offset = flyOut.value + dragX
                    val card: @Composable () -> Unit = {
                        SortCard(
                            work = work,
                            footer = footer,
                            hasNext = hasNext,
                            modifier = Modifier
                                .graphicsLayer {
                                    translationX = offset
                                    rotationZ = if (animations) offset / 30f / density else 0f
                                    transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0.5f, 1f)
                                }
                                .pointerInput(membership.id, committing) {
                                    if (committing) return@pointerInput
                                    var rawX = 0f
                                    var rawY = 0f
                                    detectDragGestures(
                                        onDragStart = { rawX = 0f; rawY = 0f },
                                        onDragEnd = {
                                            // iOS QueueSortSwipe: only a clear horizontal swipe past 110 decides.
                                            val decision = QueueSortSwipe.decision(rawX / density, rawY / density)
                                            if (decision != null) decide(decision, widthPx) else dragX = 0f
                                        },
                                        onDragCancel = { dragX = 0f }
                                    ) { change, amount ->
                                        rawX += amount.x
                                        rawY += amount.y
                                        val shownX = QueueSortSwipe.dragOffset(rawX, rawY)
                                        if (shownX != 0f) change.consume()
                                        dragX = shownX
                                    }
                                }
                                .semantics {
                                    customActions = buildList {
                                        add(CustomAccessibilityAction("Keep in queue") { decide(QueueSortAction.Keep, widthPx); true })
                                        add(CustomAccessibilityAction("Decide later") { decide(QueueSortAction.Later, widthPx); true })
                                        add(CustomAccessibilityAction("Drop from queue") { decide(QueueSortAction.Drop, widthPx); true })
                                        if (session.canUndo) add(CustomAccessibilityAction("Undo") { undo(); true })
                                    }
                                }
                        )
                    }
                    if (large) {
                        // At large text the card can outgrow the screen; the actions scroll with it.
                        Column(
                            Modifier.weight(1f).verticalScroll(rememberScrollState())
                                .padding(horizontal = SubjectMetrics.gutter, vertical = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp)
                        ) {
                            SortProgressBar(session, palette, shownVersion)
                            card()
                            SwipeHint()
                            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                listOf(QueueSortAction.Keep, QueueSortAction.Later, QueueSortAction.Drop).forEach { action ->
                                    WideSortAction(action, palette, enabled = !committing) { decide(action, widthPx) }
                                }
                            }
                        }
                    } else {
                        SortProgressBar(session, palette, shownVersion, Modifier.padding(horizontal = SubjectMetrics.gutter).padding(top = 8.dp))
                        Column(
                            Modifier.weight(1f).verticalScroll(rememberScrollState())
                                .padding(horizontal = SubjectMetrics.gutter).padding(top = 20.dp, bottom = 16.dp)
                        ) { card() }
                        Column(
                            Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 16.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp)
                        ) {
                            SwipeHint()
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(36.dp, Alignment.CenterHorizontally),
                                verticalAlignment = Alignment.Top
                            ) {
                                RoundSortAction(QueueSortAction.Drop, 64.dp, palette, !committing) { decide(QueueSortAction.Drop, widthPx) }
                                RoundSortAction(QueueSortAction.Later, 52.dp, palette, !committing, Modifier.padding(top = 6.dp)) {
                                    decide(QueueSortAction.Later, widthPx)
                                }
                                RoundSortAction(QueueSortAction.Keep, 64.dp, palette, !committing) { decide(QueueSortAction.Keep, widthPx) }
                            }
                        }
                    }
                }
            }
        }
    }

    undoError?.let { message ->
        AlertDialog(
            onDismissRequest = { undoError = null },
            title = { Text("Couldn’t Undo") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { undoError = null }) { Text("OK") } }
        )
    }
    undoNotice?.let { message ->
        AlertDialog(
            onDismissRequest = { undoNotice = null },
            title = { Text("Undone") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { undoNotice = null }) { Text("OK") } }
        )
    }
}

@Composable
private fun SortCard(work: SavedWork, footer: String?, hasNext: Boolean, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    val shape = RoundedCornerShape(24.dp)
    Box(Modifier.fillMaxWidth().widthIn(max = 560.dp)) {
        // The next work waiting behind this one (the board's peeking card).
        if (hasNext) Box(
            Modifier
                .padding(horizontal = 16.dp)
                .fillMaxWidth()
                .height(80.dp)
                .graphicsLayer { translationY = -10.dp.toPx() }
                .background(tokens.cardFill.copy(alpha = 0.7f), shape)
                .clearAndSetSemantics { }
        )
        Column(
            modifier
                .fillMaxWidth()
                .shadow(8.dp, shape)
                .clip(shape)
                .background(tokens.cardFill)
                .border(0.5.dp, tokens.separator, shape)
        ) {
            io.github.cidy02.kudos.ui.components.SensitiveWorkRow(
                work = work,
                onOpenWork = {},
                expandAll = true,
                neutralCard = true,
                modifier = Modifier.padding(vertical = 4.dp)
            )
            if (footer != null) {
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(tokens.separator))
                Text(
                    footer, style = KudosType.footnote, color = tokens.secondaryInk,
                    modifier = Modifier.fillMaxWidth().padding(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 10.dp, bottom = 14.dp)
                )
            }
        }
    }
}

/** iOS `progressBar`: sorted works full, the one on screen at 45 %, the rest at 15 %; one bar past 30. */
@Composable
private fun SortProgressBar(session: QueueSortSession, palette: SubjectPalette, version: Int, modifier: Modifier = Modifier) {
    val label = session.progressAccessibilityLabel.also { version }
    Box(modifier.fillMaxWidth().widthIn(max = 560.dp).clearAndSetSemantics { contentDescription = label }) {
        if (session.total <= 30) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                session.segments.forEach { segment ->
                    val alpha = when (segment) {
                        QueueSortSession.Segment.Sorted -> 1f
                        QueueSortSession.Segment.Current -> 0.45f
                        QueueSortSession.Segment.Upcoming -> 0.15f
                    }
                    Box(Modifier.weight(1f).height(5.dp).background(palette.tint.copy(alpha = alpha), CircleShape))
                }
            }
        } else {
            val share = session.sortedCount.toFloat() / maxOf(session.total, 1).toFloat()
            Box(Modifier.fillMaxWidth().height(5.dp).background(palette.tint.copy(alpha = 0.15f), CircleShape)) {
                Box(Modifier.fillMaxWidth(share).height(5.dp).background(palette.tint, CircleShape))
            }
        }
    }
}

@Composable
private fun SwipeHint() {
    Text(
        "Swipe left to drop, right to keep",
        style = KudosType.footnote,
        color = LocalKudosTokens.current.secondaryInk,
        textAlign = TextAlign.Center,
        // iOS `swipeHint` is `.accessibilityHidden(true)`: TalkBack uses the card's actions instead.
        modifier = Modifier.fillMaxWidth().clearAndSetSemantics { testTag = QUEUE_SORT_SWIPE_HINT_TAG }
    )
}

internal const val QUEUE_SORT_SWIPE_HINT_TAG = "QueueSortSwipeHint"

private fun sortIcon(action: QueueSortAction): ImageVector = when (action) {
    QueueSortAction.Keep -> Icons.Filled.Check
    QueueSortAction.Later -> Icons.Outlined.Schedule
    QueueSortAction.Drop -> Icons.Filled.Close
}

private fun sortTitle(action: QueueSortAction) = when (action) {
    QueueSortAction.Keep -> "Keep"
    QueueSortAction.Later -> "Later"
    QueueSortAction.Drop -> "Drop"
}

/** iOS `accessibilityLabel(for:)`. */
internal fun sortAccessibilityLabel(action: QueueSortAction) = when (action) {
    QueueSortAction.Keep -> "Keep in queue"
    QueueSortAction.Later -> "Decide later"
    QueueSortAction.Drop -> "Drop from queue"
}

/** iOS `roundAction`: Drop and Keep 64, Later 52; Keep is the filled accent, Drop's cross red. */
@Composable
private fun RoundSortAction(
    action: QueueSortAction,
    diameter: Dp,
    palette: SubjectPalette,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val keep = action == QueueSortAction.Keep
    Column(
        modifier
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = sortAccessibilityLabel(action); role = Role.Button },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Box(
            Modifier
                .size(diameter)
                .shadow(if (keep) 6.dp else 4.dp, CircleShape)
                .background(if (keep) palette.tint else tokens.cardFill, CircleShape)
                .then(if (keep) Modifier else Modifier.border(0.5.dp, tokens.separator, CircleShape)),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                sortIcon(action), contentDescription = null,
                tint = when (action) {
                    QueueSortAction.Keep -> palette.labelOnTint
                    QueueSortAction.Drop -> tokens.destructive
                    QueueSortAction.Later -> tokens.primaryInk
                },
                modifier = Modifier.size(diameter * 0.4f)
            )
        }
        Text(sortTitle(action), style = KudosType.footnote.weight(FontWeight.SemiBold), color = tokens.primaryInk)
    }
}

/** iOS `accessibilitySizeActions`: full-width capsules at large text. */
@Composable
private fun WideSortAction(action: QueueSortAction, palette: SubjectPalette, enabled: Boolean, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val keep = action == QueueSortAction.Keep
    val ink = when (action) {
        QueueSortAction.Keep -> palette.labelOnTint
        QueueSortAction.Drop -> tokens.destructive
        QueueSortAction.Later -> tokens.primaryInk
    }
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(50))
            .background(if (keep) palette.tint else tokens.cardFill)
            .then(if (keep) Modifier else Modifier.border(0.5.dp, tokens.separator, RoundedCornerShape(50)))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(vertical = 12.dp)
            .clearAndSetSemantics { contentDescription = sortAccessibilityLabel(action); role = Role.Button },
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(sortIcon(action), contentDescription = null, tint = ink)
        Text(sortTitle(action), style = KudosType.body.weight(FontWeight.SemiBold), color = ink)
    }
}

/** iOS `finishedView`: "All sorted", what happened, and Done. */
@Composable
private fun FinishedView(session: QueueSortSession, palette: SubjectPalette, onDone: () -> Unit, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    Column(
        modifier.fillMaxWidth().padding(horizontal = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)
    ) {
        Icon(Icons.Outlined.CheckCircle, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(48.dp))
        Text("All sorted", style = KudosType.title2.weight(FontWeight.Bold), color = tokens.primaryInk,
            modifier = Modifier.semantics { heading() })
        Text(
            "${session.count(QueueSortAction.Keep)} kept · ${session.count(QueueSortAction.Later)} left for later · " +
                "${session.count(QueueSortAction.Drop)} dropped",
            style = KudosType.subheadline, color = tokens.secondaryInk, textAlign = TextAlign.Center
        )
        KudosButton("Done", onClick = onDone)
    }
}
