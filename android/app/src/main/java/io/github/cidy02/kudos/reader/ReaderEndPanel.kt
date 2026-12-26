package io.github.cidy02.kudos.reader

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight
import kotlin.math.abs

/**
 * READ-18 (iOS `ReaderEndTab`): the last page's tab, "End of Chapter 1 ⌃" / "The End ⌃". A tap or
 * an upward flick opens the end card. It sits in the strip the page always leaves free at its foot,
 * so it never covers a line.
 */
@Composable
fun ReaderEndTab(heading: String, onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val open by rememberUpdatedState(onOpen)
    Surface(
        onClick = onOpen,
        color = Color.Transparent,
        contentColor = tokens.accentInk,
        modifier = modifier
            .heightIn(min = 44.dp)
            .semantics {
                contentDescription = heading
                onClick(label = "Opens the end card") { open(); true }
            }
            .pointerInput(Unit) {
                var total = 0f
                detectVerticalDragGestures(
                    onDragStart = { total = 0f },
                    onDragEnd = { if (-total > 20.dp.toPx()) open() },
                    onVerticalDrag = { change, amount ->
                        change.consume()
                        total += amount
                    }
                )
            }
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.heightIn(min = 44.dp).padding(horizontal = 12.dp).clearAndSetSemantics { }
        ) {
            Text(
                heading,
                style = KudosType.footnote.weight(FontWeight.SemiBold),
                color = tokens.accentInk,
                textAlign = TextAlign.Center
            )
            Icon(Icons.Filled.KeyboardArrowUp, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(18.dp))
        }
    }
}

/**
 * READ-18 (iOS `ReaderEndPanel`): the end card and the bottom controls in one glass panel over
 * the blurred page. The controls fold away with the chrome and the card stays. A drag that begins
 * with the panel scrolled to its top and goes down closes it; a forward drag goes on. The handle
 * closes it with a short downward drag. Android's Back closes it too (the reader's handler).
 */
@Composable
fun ReaderEndPanel(
    heading: String,
    showsControls: Boolean,
    maxHeight: Dp,
    rightToLeft: Boolean,
    scrolling: Boolean,
    onClose: () -> Unit,
    onToggleControls: () -> Unit,
    onForward: () -> Unit,
    modifier: Modifier = Modifier,
    card: @Composable () -> Unit,
    controls: @Composable () -> Unit
) {
    val tokens = LocalKudosTokens.current
    val shape = RoundedCornerShape(32.dp)
    val scroll = rememberScrollState()
    val drag = remember { ReaderEndPanelDrag() }
    val density = LocalDensity.current
    val close by rememberUpdatedState(onClose)
    val forward by rememberUpdatedState(onForward)
    val isRtl by rememberUpdatedState(rightToLeft)
    val isScrolling by rememberUpdatedState(scrolling)
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.BottomCenter) {
        Column(
            modifier = Modifier
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .heightIn(max = maxHeight.coerceAtLeast(44.dp))
                .clip(shape)
                .background(tokens.cardFill.copy(alpha = 0.94f), shape)
                .background(tokens.glassFill(), shape)
                .border(0.5.dp, tokens.glassStroke(), shape)
                .semantics {
                    isTraversalGroup = true
                    paneTitle = heading
                    customActions = listOf(
                        CustomAccessibilityAction(if (showsControls) "Hide reader controls" else "Show reader controls") {
                            onToggleControls(); true
                        },
                        CustomAccessibilityAction("Close end card") { onClose(); true }
                    )
                }
        ) {
            // The handle: a short downward drag closes the panel.
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 26.dp)
                    .clearAndSetSemantics { }
                    .pointerInput(Unit) {
                        var total = 0f
                        detectVerticalDragGestures(
                            onDragStart = { total = 0f },
                            onDragEnd = { if (total > 24.dp.toPx()) close() },
                            onVerticalDrag = { change, amount ->
                                change.consume()
                                total += amount
                            }
                        )
                    }
            ) {
                Box(Modifier.size(width = 38.dp, height = 5.dp).background(tokens.secondaryInk, RoundedCornerShape(50)))
            }
            Column(
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    // iOS `simultaneousGesture(panelDrag)`: watched, never taken, so the panel
                    // still scrolls. A drag the scroll moved is the scroll's (T-687's cancel).
                    .pointerInput(Unit) {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                            val startScroll = scroll.value
                            drag.changed(atTop = startScroll == 0, continuing = false)
                            var last = down.position
                            var cancelled = false
                            while (true) {
                                val event = awaitPointerEvent(PointerEventPass.Initial)
                                val change = event.changes.firstOrNull { it.id == down.id }
                                if (change == null) {
                                    cancelled = true
                                    break
                                }
                                drag.changed(atTop = scroll.value == 0, continuing = true)
                                last = change.position
                                if (!change.pressed) break
                            }
                            if (cancelled || scroll.value != startScroll) {
                                drag.stopped()
                            } else {
                                val dx = with(density) { (last.x - down.position.x).toDp().value }
                                val dy = with(density) { (last.y - down.position.y).toDp().value }
                                when (drag.stopped(dx, dy, isRtl, isScrolling && scroll.maxValue == 0)) {
                                    ReaderEndPanelDrag.Action.CLOSE -> close()
                                    ReaderEndPanelDrag.Action.FORWARD -> forward()
                                    null -> Unit
                                }
                            }
                        }
                    }
                    .verticalScroll(scroll)
                    .animateContentSize()
                    .padding(bottom = if (showsControls) 8.dp else 18.dp)
            ) {
                Box(Modifier.padding(horizontal = 18.dp).semantics { isTraversalGroup = true }) { card() }
                AnimatedVisibility(
                    visible = showsControls,
                    enter = fadeIn(tween(ReaderChromeAutoHide.FADE_MILLIS)),
                    exit = fadeOut(tween(ReaderChromeAutoHide.FADE_MILLIS))
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
                        HorizontalDivider(color = tokens.separator)
                        controls()
                    }
                }
            }
        }
    }
}

/** Swipe offsets the backdrop over the blurred page reads (iOS `endCardBackdrop`), in dp. */
internal fun readerEndBackdropAction(dx: Float, dy: Float, rightToLeft: Boolean, scrolling: Boolean): ReaderEndPanelDrag.Action? {
    if (dy > maxOf(40f, abs(dx))) return ReaderEndPanelDrag.Action.CLOSE
    if (ReaderEndState.isForward(dx, dy, rightToLeft, scrolling)) return ReaderEndPanelDrag.Action.FORWARD
    return null
}
