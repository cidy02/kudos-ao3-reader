package io.github.cidy02.kudos.ui.components

import android.os.Build
import android.view.accessibility.AccessibilityManager
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.animation.using
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.library.ReadingQueueFacts
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.theme.KudosType
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * App-scoped host for transient bottom Undo toasts (iOS `ActionToastCenter`, board
 * `States-Feedback`). It lives in the shell (`MainScaffold`) so a toast survives the screen that
 * raised it: deleting a work from Work Detail and popping back to the list keeps the Undo.
 *
 * One toast at a time. [showUndo] is the API feature areas call after a bulk removal, a download
 * deletion or a local data clear; [showQueueAdded] is the "Added to <queue>" confirmation with
 * Undo and Change (iOS `QueueAddedToast`). Call it on the main thread, as iOS's `@MainActor`.
 *
 * Timing follows iOS: an Undo toast stays 5 s, or 12 s while TalkBack is on so Undo stays
 * reachable; "Added to <queue>" stays 5 s ([ActionToastTiming]). Android's own accessibility
 * timeout ("Time to take action") can lengthen either, never shorten it.
 */
@Stable
class ActionToastCenter(
    private val scope: CoroutineScope,
    val defaultDurationMillis: Long = ActionToastTiming.DEFAULT_MILLIS,
    val screenReaderDurationMillis: Long = ActionToastTiming.SCREEN_READER_MILLIS,
    private val isScreenReaderRunning: () -> Boolean = { false },
    private val recommendedTimeoutMillis: (Long) -> Long = { it },
    private val announce: (String) -> Unit = {}
) {
    sealed interface Kind {
        /** iOS `UndoToastOverlay`: the message and one Undo button. */
        data object Undo : Kind

        /** iOS `QueueAddedToast`: "Added to <queue>", a queue-coloured dot, Undo and Change. */
        data class QueueAdded(val queueName: String, val hue: Double?, val colorHex: String?) : Kind
    }

    class ActiveToast internal constructor(
        val id: Long,
        val message: String,
        val kind: Kind,
        internal val allowsUndo: () -> Boolean,
        internal val undoAction: () -> Unit,
        internal val changeAction: (() -> Unit)?
    )

    private var active by mutableStateOf<ActiveToast?>(null)
    private var dismissJob: Job? = null
    private var nextId = 0L

    /** The toast to draw, or null. A toast whose [showUndo] guard now fails is never drawn. */
    val current: ActiveToast?
        get() = active?.takeIf { it.allowsUndo() }

    /**
     * iOS `ActionToastCenter.showUndo`. [allowsUndo] is asked again before the toast is drawn and
     * before Undo runs, so a work hidden again by privacy (relock) cannot be undone from the toast.
     */
    fun showUndo(message: String, allowsUndo: () -> Boolean = { true }, undo: () -> Unit) {
        if (!allowsUndo()) return
        present(ActiveToast(++nextId, message, Kind.Undo, allowsUndo, undo, null))
        announce("$message Undo available.")
    }

    /**
     * iOS `QueueAddedToast` as `RemoteWorkSelectionController.present` shows it: announces
     * "Added to <queue>", stays [defaultDurationMillis]. [change] opens the caller's queue picker.
     */
    fun showQueueAdded(
        queue: ReadingQueue,
        change: () -> Unit,
        allowsUndo: () -> Boolean = { true },
        undo: () -> Unit
    ) {
        if (!allowsUndo()) return
        val message = ActionToastTiming.queueAddedMessage(queue.displayName)
        val kind = Kind.QueueAdded(queue.displayName, ReadingQueueFacts.displayHue(queue), queue.colorHex)
        present(ActiveToast(++nextId, message, kind, allowsUndo, undo, change))
        announce(message)
    }

    /** iOS `performUndo`: closes the toast, runs Undo, says "Undone." (queue adds say nothing, as iOS). */
    fun performUndo() {
        val toast = current ?: return
        dismiss()
        toast.undoAction()
        if (toast.kind == Kind.Undo) announce("Undone.")
    }

    /** iOS `RemoteWorkSelectionController.changeQueue`: closes the toast and hands over to the picker. */
    fun performChange() {
        val toast = current ?: return
        val change = toast.changeAction ?: return
        dismiss()
        change()
    }

    fun dismiss() {
        dismissJob?.cancel()
        dismissJob = null
        active = null
    }

    /** iOS `dismissIfUnavailable`: drops a toast whose guard now fails (privacy relock). */
    fun dismissIfUnavailable() {
        if (active?.allowsUndo() == false) dismiss()
    }

    /** How long [kind] stays up now. */
    fun timeoutMillis(kind: Kind): Long = ActionToastTiming.timeoutMillis(
        kind = kind,
        screenReaderRunning = isScreenReaderRunning(),
        defaultMillis = defaultDurationMillis,
        screenReaderMillis = screenReaderDurationMillis,
        recommended = recommendedTimeoutMillis
    )

    private fun present(toast: ActiveToast) {
        active = toast
        dismissJob?.cancel()
        val timeout = timeoutMillis(toast.kind)
        dismissJob = scope.launch {
            delay(timeout)
            if (active?.id == toast.id) active = null
        }
    }
}

/** The timeouts and copy of [ActionToastCenter], kept apart so they are tested without a clock. */
object ActionToastTiming {
    /** iOS `ActionToastCenter.defaultDuration` and the queue toast's `.seconds(5)`. */
    const val DEFAULT_MILLIS = 5_000L

    /** iOS `ActionToastCenter.voiceOverDuration`. */
    const val SCREEN_READER_MILLIS = 12_000L

    fun queueAddedMessage(queueName: String): String = "Added to $queueName"

    /**
     * Undo toasts take [screenReaderMillis] while a screen reader runs; the queue toast keeps
     * [defaultMillis] as iOS does. [recommended] is Android's accessibility timeout, which may only
     * lengthen the result.
     */
    fun timeoutMillis(
        kind: ActionToastCenter.Kind,
        screenReaderRunning: Boolean,
        defaultMillis: Long = DEFAULT_MILLIS,
        screenReaderMillis: Long = SCREEN_READER_MILLIS,
        recommended: (Long) -> Long = { it }
    ): Long {
        val base = if (kind == ActionToastCenter.Kind.Undo && screenReaderRunning) screenReaderMillis else defaultMillis
        return maxOf(base, recommended(base))
    }
}

/** The shell's [ActionToastCenter]; null outside the shell (a preview or a test), as iOS's optional environment. */
val LocalActionToastCenter = staticCompositionLocalOf<ActionToastCenter?> { null }

/** A center wired to TalkBack, Android's accessibility timeout and spoken announcements. */
@Composable
fun rememberActionToastCenter(): ActionToastCenter {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val view = LocalView.current
    return remember(scope, context, view) {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        ActionToastCenter(
            scope = scope,
            isScreenReaderRunning = { manager != null && manager.isEnabled && manager.isTouchExplorationEnabled },
            recommendedTimeoutMillis = { millis ->
                if (manager != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    manager.getRecommendedTimeoutMillis(
                        millis.toInt(),
                        AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_CONTROLS
                    ).toLong()
                } else {
                    millis
                }
            },
            announce = { text ->
                if (manager != null && manager.isEnabled) {
                    @Suppress("DEPRECATION")
                    view.announceForAccessibility(text)
                }
            }
        )
    }
}

/**
 * iOS `UndoToastOverlay`: draws [center]'s toast at the bottom, above whatever the caller pads for
 * (the tab bar) and above the keyboard and the navigation bar. [bottomInset] is the space the
 * caller already keeps below this host.
 */
@Composable
fun ActionToastHost(
    center: ActionToastCenter,
    modifier: Modifier = Modifier,
    bottomInset: Dp = 0.dp
) {
    val toast = center.current
    val ime = WindowInsets.ime.asPaddingValues().calculateBottomPadding()
    val navigation = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val extra = (maxOf(ime, navigation) - bottomInset).coerceAtLeast(0.dp)
    LaunchedEffect(toast?.id) { center.dismissIfUnavailable() }
    AnimatedContent(
        targetState = toast,
        contentKey = { it?.id },
        transitionSpec = {
            (slideInVertically { it } + fadeIn()) togetherWith (slideOutVertically { it } + fadeOut()) using
                SizeTransform(clip = false)
        },
        modifier = modifier.fillMaxWidth(),
        label = "actionToast"
    ) { shown ->
        if (shown != null) {
            ActionToastContent(
                toast = shown,
                center = center,
                modifier = Modifier
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 12.dp + extra)
            )
        }
    }
}

@Composable
private fun ActionToastContent(toast: ActionToastCenter.ActiveToast, center: ActionToastCenter, modifier: Modifier) {
    when (val kind = toast.kind) {
        ActionToastCenter.Kind.Undo -> ActionToastPill(
            message = toast.message,
            buttons = listOf(ActionToastButton("undo", "Undo", center::performUndo)),
            modifier = modifier.semantics {
                customActions = listOf(CustomAccessibilityAction("Dismiss") { center.dismiss(); true })
            }
        )
        is ActionToastCenter.Kind.QueueAdded -> {
            val theme = LocalKudosTokens.current.theme
            ActionToastPill(
                message = toast.message,
                dotColor = HomeFacts.carouselQueueTint(theme, kind.hue, kind.colorHex),
                buttons = queueAddedButtons(undo = center::performUndo, change = center::performChange),
                modifier = modifier
            )
        }
    }
}

/** One pill button on an [ActionToastPill]. */
data class ActionToastButton(val id: String, val title: String, val action: () -> Unit)

/** iOS `QueueAddedToast`'s buttons, in its order. */
fun queueAddedButtons(undo: () -> Unit, change: () -> Unit): List<ActionToastButton> = listOf(
    ActionToastButton("undo", "Undo", undo),
    ActionToastButton("change", "Change", change)
)

/**
 * iOS `ActionToast`: the shared floating confirmation pill. White on 86% black with a hairline
 * border, a capsule (20 dp corners at accessibility text sizes, where the message stacks above
 * the buttons), at least 52 dp tall. Buttons are capsules of 18% white with a 44 dp hit target.
 */
@Composable
fun ActionToastPill(
    message: String,
    buttons: List<ActionToastButton>,
    modifier: Modifier = Modifier,
    dotColor: Color? = null
) {
    val stacks = isAccessibilityFontScale()
    val shape = RoundedCornerShape(if (stacks) 20.dp else 100.dp)
    Box(
        modifier = modifier
            .shadow(elevation = 10.dp, shape = shape, ambientColor = Color.Black.copy(alpha = 0.2f), spotColor = Color.Black.copy(alpha = 0.2f))
            .background(Color.Black.copy(alpha = 0.86f), shape)
            .border(1.dp, Color.White.copy(alpha = 0.16f), shape)
            .heightIn(min = 52.dp)
            .padding(start = 18.dp, end = if (stacks) 18.dp else 8.dp, top = 8.dp, bottom = 8.dp)
            .semantics { isTraversalGroup = true },
        contentAlignment = Alignment.CenterStart
    ) {
        if (stacks) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                ActionToastMessage(message, dotColor, Modifier.fillMaxWidth())
                ActionToastActions(buttons, stacks = true)
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                ActionToastMessage(message, dotColor, Modifier.weight(1f))
                ActionToastActions(buttons, stacks = false)
            }
        }
    }
}

@Composable
private fun ActionToastMessage(message: String, dotColor: Color?, modifier: Modifier) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        if (dotColor != null) {
            Box(Modifier.size(10.dp).background(dotColor, CircleShape).clearAndSetSemantics {})
        }
        Text(text = message, style = KudosType.subheadline, color = Color.White)
    }
}

@Composable
private fun ActionToastActions(buttons: List<ActionToastButton>, stacks: Boolean) {
    val content: @Composable () -> Unit = {
        for (item in buttons) ActionToastPillButton(item)
    }
    if (stacks) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { content() }
    } else {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { content() }
    }
}

@Composable
private fun ActionToastPillButton(item: ActionToastButton) {
    Box(
        modifier = Modifier
            .heightIn(min = 44.dp)
            .widthIn(min = 44.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                role = Role.Button,
                onClick = item.action
            ),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = item.title,
            style = KudosType.subheadline.copy(fontWeight = FontWeight.SemiBold),
            color = Color.White,
            maxLines = 1,
            overflow = TextOverflow.Clip,
            modifier = Modifier
                .clip(CircleShape)
                .background(Color.White.copy(alpha = 0.18f))
                .padding(horizontal = 14.dp, vertical = 8.dp)
        )
    }
}
