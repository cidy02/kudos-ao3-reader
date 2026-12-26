package io.github.cidy02.kudos.ui.subject

import android.view.View
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

// iOS UIComponents/SkeletonHandoff.swift (T-SKEL, T-689): cross-fades a skeleton into the page,
// the empty page or the error. The show delay, the fade and the waiting line all come from
// [LoadingHandoffState]; this file only stores instants and draws what that state says.

/** "Waiting on AO3…", as iOS writes it. */
const val SKELETON_WAITING_LINE = "Waiting on AO3…"

/** The shared pulse every block of one handoff reads (iOS `SkeletonPulseClock`), read at draw time. */
@Stable
class SkeletonPulseSource internal constructor(private val read: () -> Float) {
    fun alpha(): Float = read()
}

/** The waiting line as a handoff publishes it to its skeleton (iOS `SkeletonWaitingLineState`). */
data class SkeletonWaitingLineState(
    val opacity: Float,
    /** Null while the skeleton is leaving: the layer's opacity is the only curve then. */
    val fadeMillis: Int?
)

val LocalSkeletonPulse = compositionLocalOf<SkeletonPulseSource?> { null }
val LocalSkeletonWaitingLine = compositionLocalOf<SkeletonWaitingLineState?> { null }

/**
 * iOS `skeletonShimmer()`. Inside a handoff every block follows its one clock, which stops when the
 * handoff freezes it; elsewhere the per-view pulse stays as it was (0.5 to 0.9, 0.85 at rest).
 */
@Composable
fun SkeletonShimmer(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    val shared = LocalSkeletonPulse.current
    if (shared != null) {
        Box(modifier.graphicsLayer { alpha = shared.alpha() }, content = content)
    } else {
        val alpha = subjectSkeletonAlpha()
        Box(modifier.graphicsLayer { this.alpha = alpha }, content = content)
    }
}

/**
 * The line's reserved place: the skeleton's first placeholder, which gives way while the line
 * shows (iOS `SkeletonWaitingSlot`). The line is drawn over the slot and takes no part in layout,
 * so no row moves at any text size. Words do not pulse. A skeleton without this slot draws no
 * line; TalkBack still hears it from the loading label.
 */
@Composable
fun SkeletonWaitingSlot(modifier: Modifier = Modifier, placeholder: @Composable () -> Unit) {
    val line = LocalSkeletonWaitingLine.current
    val target = line?.opacity ?: 0f
    val shown = remember { Animatable(target) }
    LaunchedEffect(target, line?.fadeMillis) {
        val fade = line?.fadeMillis
        if (fade == null) shown.snapTo(target) else shown.animateTo(target, tween(fade, easing = EaseOut))
    }
    Box(modifier.fillMaxWidth()) {
        Box(Modifier.graphicsLayer { alpha = 1f - shown.value }) {
            SkeletonShimmer { placeholder() }
        }
        Box(Modifier.matchParentSize(), contentAlignment = Alignment.CenterStart) {
            BasicText(
                text = SKELETON_WAITING_LINE,
                modifier = Modifier
                    .wrapContentHeight(unbounded = true)
                    .graphicsLayer { alpha = shown.value }
                    .clearAndSetSemantics { },
                style = TextStyle(color = LocalKudosTokens.current.secondaryInk, fontSize = 13.sp),
                maxLines = 1,
                softWrap = false,
                // iOS `.minimumScaleFactor(0.6)`: a narrow screen at the largest text size shrinks it.
                autoSize = TextAutoSize.StepBased(minFontSize = 7.8.sp, maxFontSize = 13.sp, stepSize = 0.2.sp)
            )
        }
    }
}

/**
 * Where TalkBack lands when the handoff moves its focus into the page (iOS `contentFocused`). The
 * page marks one element with [loadingHandoffArrival]; without a mark focus is left to TalkBack.
 */
@Stable
class LoadingHandoffArrivalTarget internal constructor() {
    internal val requester = FocusRequester()
    internal var armed by mutableStateOf(false)
}

val LocalLoadingHandoffArrival = compositionLocalOf<LoadingHandoffArrivalTarget?> { null }

/**
 * Marks the element TalkBack moves to when its focus was on the skeleton. It takes focus (and
 * speaks as one element) only once the handoff has armed it, until the next load begins.
 */
fun Modifier.loadingHandoffArrival(target: LoadingHandoffArrivalTarget?): Modifier {
    if (target == null) return this
    return this
        .focusRequester(target.requester)
        .then(if (target.armed) Modifier.semantics(mergeDescendants = true) { }.focusable() else Modifier)
}

/** Times the handoff stores, in seconds on the frame clock (iOS `@State` dates). */
private class LoadingHandoffMemory {
    var startedAt by mutableStateOf<Double?>(null)
    var now by mutableDoubleStateOf(0.0)
    var resolvedAt by mutableStateOf<Double?>(null)
    var waitingAtResolution by mutableStateOf<Boolean?>(null)
    var focusWasOnLoading = false
    /**
     * Set when a loading frame has drawn the skeleton (iOS `paintedToken`), so a resolve that never
     * passed through such a frame does not fade in a skeleton that was never on screen. Written at
     * draw time and read when the phase changes, which recomputes the visual anyway.
     */
    var skeletonDidShow = false
    var didArrive = false
    var trackedPhase: LoadingHandoffPhase? = null
}

/** Stands in for the start and resolve of a screen that opened already resolved. */
private const val OPENED_RESOLVED = -1.0e9

/**
 * Cross-fades [skeleton] into [content], [empty] or [failure] (iOS `LoadingHandoff`). Content that
 * is ready before the 150 ms show delay is drawn directly, with no wrapper and no fade. Android's
 * "Remove animations" is iOS Reduce Motion here: a resting skeleton and the 150 ms fade.
 */
@Composable
fun LoadingHandoff(
    phase: LoadingHandoffPhase,
    sectionName: String,
    modifier: Modifier = Modifier,
    waitingOnAO3: Boolean = false,
    resultCount: Int? = null,
    refreshWaiting: () -> Unit = {},
    skeleton: @Composable () -> Unit,
    failure: @Composable () -> Unit,
    empty: @Composable () -> Unit = {},
    content: @Composable () -> Unit
) {
    val reduceMotion = !systemAnimationsEnabled()
    val increasedContrast = systemIncreasedContrast()
    val tokens = LocalKudosTokens.current
    val view = LocalView.current
    val memory = remember { LoadingHandoffMemory() }
    val arrival = remember { LoadingHandoffArrivalTarget() }
    val currentPhase by rememberUpdatedState(phase)
    val currentWaiting by rememberUpdatedState(waitingOnAO3)
    val currentReduceMotion by rememberUpdatedState(reduceMotion)
    val currentRefresh by rememberUpdatedState(refreshWaiting)

    fun inputs(instant: Double): LoadingHandoffInputs {
        val phaseNow = currentPhase
        val waiting = LoadingHandoffState.waitingForVisual(phaseNow, currentWaiting, memory.waitingAtResolution)
        val started = memory.startedAt
        if (started == null) {
            // No loading frame has run: a load starts now, and a page that opened resolved passes through.
            return if (phaseNow == LoadingHandoffPhase.Loading) {
                LoadingHandoffInputs(phaseNow, instant, null, waiting, currentReduceMotion, instant, null)
            } else {
                LoadingHandoffInputs(phaseNow, OPENED_RESOLVED, OPENED_RESOLVED, waiting, currentReduceMotion, instant, false)
            }
        }
        if (LoadingHandoffState.suppressesStaleLoadingClock(phaseNow, memory.resolvedAt)) {
            return LoadingHandoffInputs(phaseNow, instant, null, waiting, currentReduceMotion, instant, false)
        }
        val resolved = if (phaseNow == LoadingHandoffPhase.Loading) null else memory.resolvedAt ?: instant
        return LoadingHandoffInputs(
            phase = phaseNow,
            startedAt = started,
            resolvedAt = resolved,
            waitingOnAO3 = waiting,
            reduceMotion = currentReduceMotion,
            now = instant,
            paintedSkeleton = if (phaseNow == LoadingHandoffPhase.Loading) null else memory.skeletonDidShow
        )
    }

    val visualState = remember { derivedStateOf { LoadingHandoffState.visual(inputs(memory.now)) } }
    // What changes the tree, without the two opacities, which are read at draw time.
    val structure by remember {
        derivedStateOf { visualState.value.copy(skeletonOpacity = 0.0, contentOpacity = 0.0) }
    }

    /** Stores the resolving instant and whether TalkBack was on the skeleton; the first caller wins. */
    fun noteResolution(instant: Double) {
        if (memory.startedAt == null) return
        val snapshot = LoadingHandoffFocus.wasOnLoading(
            currentPhase, memory.resolvedAt, loadingFocused = screenReaderIsOnLoading(view, sectionName)
        ) ?: return
        memory.focusWasOnLoading = LoadingHandoffFocus.retained(memory.focusWasOnLoading, snapshot)
        memory.resolvedAt = instant
    }

    LaunchedEffect(phase, reduceMotion) {
        val first = frameSeconds()
        val previous = memory.trackedPhase
        memory.trackedPhase = phase
        if (phase == LoadingHandoffPhase.Loading) {
            if (previous != LoadingHandoffPhase.Loading || memory.startedAt == null) {
                memory.startedAt = first
                memory.resolvedAt = null
                memory.focusWasOnLoading = false
                memory.skeletonDidShow = false
                memory.didArrive = false
                memory.waitingAtResolution = currentWaiting
                if (LoadingHandoffFocus.clearsContentFocus(phase)) arrival.armed = false
            }
        } else if (previous == LoadingHandoffPhase.Loading) {
            noteResolution(first)
        }
        memory.now = first
        if (LoadingHandoffState.visual(inputs(first)).let { it.passesThrough || it.isSettled }) return@LaunchedEffect
        var holding = false
        while (isActive) {
            currentRefresh()
            // A skeleton up while the load runs is open-ended, like any infinite animation, so its
            // frames go through the infinite-animation policy (UI tests stop it there); the show
            // delay and the fade are finite and use plain frames.
            val instant = if (holding) infiniteFrameSeconds() else frameSeconds()
            if (currentPhase == LoadingHandoffPhase.Loading) {
                // iOS `onChange(of: loadingFocused)`: read while the loading element is still up.
                if (structure.showsSkeleton) memory.focusWasOnLoading = screenReaderIsOnLoading(view, sectionName)
                memory.waitingAtResolution = currentWaiting
            } else {
                noteResolution(instant)
            }
            // Ask with the stored time: a fresh one past the show delay would look like a resting skeleton.
            if (LoadingHandoffState.advancesClock(inputs(memory.now))) memory.now = instant
            val snapshot = inputs(memory.now)
            val shown = LoadingHandoffState.visual(snapshot)
            if (shown.passesThrough || shown.isSettled) return@LaunchedEffect
            holding = currentPhase == LoadingHandoffPhase.Loading && shown.showsSkeleton
            val pause = LoadingHandoffState.tick(snapshot)
            if (pause > 1.0 / 60.0 + 1e-9) delay((pause * 1000).toLong())
        }
    }

    // iOS `settleToken` / `handleSettle`: focus or the announcement once the page can take TalkBack.
    val settleToken by remember {
        derivedStateOf {
            val shown = visualState.value
            if (LoadingHandoffFocus.movesVoiceOver(shown, resolvedAtStored = memory.resolvedAt != null)) {
                shown.contentPhase
            } else {
                null
            }
        }
    }
    LaunchedEffect(settleToken) {
        if (settleToken == null || memory.didArrive) return@LaunchedEffect
        // A failure is not the arrival: a retry can go straight from the error to the page.
        memory.didArrive = currentPhase != LoadingHandoffPhase.Failed
        when (val arrives = LoadingHandoffState.voiceOverArrival(
            skeletonWasShown = true,
            focusIsOnLoading = memory.focusWasOnLoading,
            sectionName = sectionName,
            resultCount = resultCount,
            phase = currentPhase
        )) {
            LoadingHandoffArrival.Silent -> Unit
            LoadingHandoffArrival.MoveFocus -> {
                arrival.armed = true
                withFrameNanos { }
                runCatching { arrival.requester.requestFocus() }
                memory.focusWasOnLoading = false
            }
            is LoadingHandoffArrival.Announce -> if (screenReaderRunning(view)) {
                @Suppress("DEPRECATION")
                view.announceForAccessibility(arrives.text)
            }
        }
    }

    val shape = structure
    if (shape.passesThrough) {
        CompositionLocalProvider(LocalLoadingHandoffArrival provides arrival) {
            ResolvedPage(shape.contentPhase, content, empty, failure)
        }
        return
    }
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        if (shape.showsContent) {
            Box(
                Modifier
                    .fillMaxSize()
                    .graphicsLayer { alpha = visualState.value.contentOpacity.toFloat() }
                    // Opacity 0 is not a TalkBack target; the rows stay out until the fade has drawn them.
                    .then(if (shape.contentAccessible) Modifier else Modifier.clearAndSetSemantics { })
            ) {
                CompositionLocalProvider(LocalLoadingHandoffArrival provides arrival) {
                    ResolvedPage(shape.contentPhase, content, empty, failure)
                }
            }
        }
        if (shape.showsSkeleton) {
            val pulse = remember {
                SkeletonPulseSource {
                    val shown = visualState.value
                    val sampled = SkeletonPulse.sampledNow(
                        memory.now, memory.resolvedAt, shown.pulseFrozen, currentReduceMotion
                    )
                    SkeletonPulse.opacity(sampled, memory.startedAt ?: sampled, currentReduceMotion).toFloat()
                }
            }
            val waitingLine = SkeletonWaitingLineState(
                opacity = shape.waitingLineOpacity.toFloat(),
                fadeMillis = if (shape.showsContent) null
                    else (SkeletonHandoffTiming.fadeDuration(reduceMotion) * 1000).toInt()
            )
            // Decorative and clipped: its offset is not the page's, so it does not scroll, and a tall
            // text size is cut off until the page arrives. Taps fall through to the page below.
            Box(
                Modifier
                    .fillMaxSize()
                    .clipToBounds()
                    .drawWithContent {
                        drawContent()
                        if (currentPhase == LoadingHandoffPhase.Loading) memory.skeletonDidShow = true
                    }
                    .graphicsLayer { alpha = visualState.value.skeletonOpacity.toFloat() }
                    .then(
                        // The page is in the tree from the first fade frame, at opacity 0; this element
                        // stays until that page can take focus.
                        if (shape.contentAccessible) Modifier.clearAndSetSemantics { }
                        else Modifier.clearAndSetSemantics {
                            contentDescription = LoadingHandoffState.loadingLabel(sectionName, shape.waitingLineOpacity > 0)
                        }
                    )
            ) {
                CompositionLocalProvider(
                    LocalSkeletonPulse provides pulse,
                    LocalSkeletonWaitingLine provides waitingLine,
                    LocalSkeletonFill provides SkeletonFill.color(tokens.theme, increasedContrast)
                ) {
                    skeleton()
                }
            }
        }
    }
}

@Composable
private fun ResolvedPage(
    phase: LoadingHandoffPhase,
    content: @Composable () -> Unit,
    empty: @Composable () -> Unit,
    failure: @Composable () -> Unit
) {
    when (LoadingHandoffPage.choice(phase)) {
        LoadingHandoffPage.Failure -> failure()
        LoadingHandoffPage.Empty -> empty()
        LoadingHandoffPage.Content -> content()
    }
}

private suspend fun frameSeconds(): Double = withFrameNanos { it } / 1_000_000_000.0

private suspend fun infiniteFrameSeconds(): Double = withInfiniteAnimationFrameNanos { it } / 1_000_000_000.0

private fun screenReaderRunning(view: View): Boolean {
    val manager = view.context.getSystemService(AccessibilityManager::class.java) ?: return false
    return manager.isEnabled && manager.isTouchExplorationEnabled
}

/**
 * Whether TalkBack's focus is on this handoff's loading element (iOS `loadingFocused`). Compose has
 * no public accessibility-focus state, so this asks the view's node provider for the focused node
 * and compares its label. False when no screen reader runs.
 */
private fun screenReaderIsOnLoading(view: View, sectionName: String): Boolean {
    if (!screenReaderRunning(view)) return false
    return runCatching {
        val focused = view.accessibilityNodeProvider?.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
        val label = focused?.contentDescription?.toString()
        label == LoadingHandoffState.loadingLabel(sectionName, false) ||
            label == LoadingHandoffState.loadingLabel(sectionName, true)
    }.getOrDefault(false)
}
