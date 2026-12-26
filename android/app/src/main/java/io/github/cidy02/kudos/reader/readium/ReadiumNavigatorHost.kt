package io.github.cidy02.kudos.reader.readium

import android.content.Context
import android.content.ContextWrapper
import android.view.View
import android.widget.FrameLayout
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.fragment.app.FragmentActivity
import androidx.fragment.app.FragmentContainerView
import io.github.cidy02.kudos.reader.settings.CustomFontDeclaration
import io.github.cidy02.kudos.reader.ReaderViewport
import io.github.cidy02.kudos.core.model.ReaderPageTurnStyle
import io.github.cidy02.kudos.reader.ReaderTurnAutoHide
import io.github.cidy02.kudos.reader.settings.ReaderPageTurnPolicy
import io.github.cidy02.kudos.ui.subject.systemAnimationsEnabled
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.readium.r2.navigator.preferences.ReadingProgression
import org.readium.r2.navigator.epub.EpubNavigatorFactory
import org.readium.r2.navigator.epub.EpubNavigatorFragment
import org.readium.r2.navigator.epub.EpubPreferences
import org.readium.r2.navigator.input.InputListener
import org.readium.r2.navigator.input.TapEvent
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Locator
import org.readium.r2.shared.publication.Publication
import org.readium.r2.shared.util.AbsoluteUrl

private const val FRAGMENT_TAG = "kudos-epub-navigator"

/**
 * Compose owns the reader's fragment and adds it again when the reader is drawn. Android also
 * rebuilds an activity's fragments itself after a restart, and Readium's has no empty
 * constructor: with a work open the app crashed when the activity was recreated, and when the
 * reader came back to it after its process had been killed. Readium's dummy stands in for the
 * rebuild and is removed before it is ever shown.
 */
internal object ReaderFragmentRestore {
    /** Ahead of `super.onCreate`, which is where the fragments are rebuilt. */
    fun before(activity: androidx.fragment.app.FragmentActivity) {
        activity.supportFragmentManager.fragmentFactory = EpubNavigatorFragment.createDummyFactory()
    }

    /** Straight after `super.onCreate`. */
    fun after(activity: androidx.fragment.app.FragmentActivity, savedInstanceState: android.os.Bundle?) {
        val fm = activity.supportFragmentManager
        val rebuilt = fm.fragments
        if (savedInstanceState == null || rebuilt.isEmpty()) return
        fm.beginTransaction().apply { rebuilt.forEach { remove(it) } }.commitNowAllowingStateLoss()
    }
}

/**
 * Hosts Readium's Fragment-based [EpubNavigatorFragment] inside Compose.
 *
 * Readium's navigator is View/Fragment-based (its reflowable EPUB navigator uses
 * a WebView internally), so this is the single Compose↔Fragment interop seam. It
 * requires a [FragmentActivity] host (see MainActivity). Location changes are
 * forwarded to [onLocatorChanged]; external links go to [onExternalLink].
 * Content taps call [onContentTap] (immersive chrome toggle). [controller]
 * exposes go() for TOC jumps.
 *
 * NOTE: actual rendering/lifecycle can only be verified on a device/emulator;
 * this file compiles against the Readium 3.3.0 API but is not exercised by the
 * JVM unit tests (see HANDOFF.md "manual verification").
 */
@OptIn(ExperimentalReadiumApi::class)
@Composable
fun ReadiumNavigatorHost(
    publication: Publication,
    initialLocator: Locator?,
    preferences: EpubPreferences,
    onLocatorChanged: (Locator) -> Unit,
    onExternalLink: (String) -> Unit,
    onHighlightSelection: (() -> Unit) -> Unit,
    onAddNoteSelection: (() -> Unit) -> Unit,
    onHighlightTap: (String) -> Unit,
    onViewportChanged: (ReaderViewport?) -> Unit,
    modifier: Modifier = Modifier,
    controller: ReadiumNavigatorController? = null,
    onContentTap: (() -> Unit)? = null,
    fontDeclarations: List<CustomFontDeclaration> = emptyList(),
    /** Fired once the fragment is attached and ready for decorations/go(). */
    onNavigatorReady: (() -> Unit)? = null,
    onFixPronunciationSelection: (() -> Unit) -> Unit = { complete -> complete() },
    /** READ-10: Settings' Page Turn, read at each edge tap or key. */
    pageTurnStyle: ReaderPageTurnStyle = ReaderPageTurnStyle.Default,
    /** READ-10: turn attribution for the chrome's auto-hide (iOS `ReadiumBook`). */
    turnAutoHide: ReaderTurnAutoHide? = null,
    /** READ-10: false where Readium could not move (the publication's first or last page). */
    canTurn: (forward: Boolean) -> Boolean = { true },
    /**
     * READ-18 (iOS `ReadiumBook.consumeForwardPageTurn`): asked at each forward edge tap or key;
     * true when the end card took it.
     */
    consumeForwardTurn: () -> Boolean = { false },
    /** READ-18 (iOS `onEndSwipe`): non-null only where one more forward swipe opens the end card. */
    endSwipe: (() -> Unit)? = null,
    /** READ-18: the page is behind the open end card, so TalkBack leaves it (iOS `accessibilityHidden`). */
    accessibilityHidden: Boolean = false
) {
    val activity = LocalContext.current.findFragmentActivity() ?: return
    val containerId = remember { View.generateViewId() }
    val currentOnLocatorChanged by rememberUpdatedState(onLocatorChanged)
    val currentOnExternalLink by rememberUpdatedState(onExternalLink)
    val currentOnContentTap by rememberUpdatedState(onContentTap)
    val currentOnHighlightTap by rememberUpdatedState(onHighlightTap)
    val currentOnHighlightSelection by rememberUpdatedState(onHighlightSelection)
    val currentOnAddNoteSelection by rememberUpdatedState(onAddNoteSelection)
    val currentOnFixPronunciationSelection by rememberUpdatedState(onFixPronunciationSelection)
    val currentController by rememberUpdatedState(controller)
    val currentOnNavigatorReady by rememberUpdatedState(onNavigatorReady)
    val currentOnViewportChanged by rememberUpdatedState(onViewportChanged)
    val scope = rememberCoroutineScope()
    var viewportJob by remember(publication) { mutableStateOf<Job?>(null) }
    // READ-10: read at the moment of each turn, as iOS refreshes the adapter before each.
    val animationsEnabled = systemAnimationsEnabled()
    val currentTransition by rememberUpdatedState(
        ReaderPageTurnPolicy.transition(pageTurnStyle, preferences.scroll ?: false, reduceMotion = !animationsEnabled)
    )
    val currentTurnAutoHide by rememberUpdatedState(turnAutoHide)
    val currentCanTurn by rememberUpdatedState(canTurn)
    val currentConsumeForwardTurn by rememberUpdatedState(consumeForwardTurn)
    val pageHolder = remember { arrayOfNulls<ReaderPageFade>(1) }

    val listener = remember(publication) {
        object : EpubNavigatorFragment.Listener {
            override fun onExternalLinkActivated(url: AbsoluteUrl) {
                currentOnExternalLink(url.toString())
            }
        }
    }

    val paginationListener = remember(publication) {
        object : EpubNavigatorFragment.PaginationListener {
            override fun onPageChanged(pageIndex: Int, totalPages: Int, locator: Locator) {
                viewportJob?.cancel()
                val nav = activity.supportFragmentManager.findFragmentByTag(FRAGMENT_TAG)
                    as? EpubNavigatorFragment ?: return
                val settings = nav.settings.value
                val index = ReadiumProgressAdapter.spineIndex(publication, locator)
                currentOnLocatorChanged(locator)
                if (!settings.scroll) {
                    val page = if (settings.readingProgression == ReadingProgression.RTL)
                        totalPages - pageIndex else pageIndex + 1
                    currentOnViewportChanged(ReaderViewport(index, page, totalPages))
                    return
                }
                // PaginationListener's horizontal count is not a scrolled page count.
                // Read the loaded current resource's scroll extent, never a book percent.
                viewportJob = scope.launch {
                    val raw = nav.evaluateJavascript(SCROLL_EXTENT_SCRIPT) ?: return@launch
                    if (nav.currentLocator.value != locator || nav.settings.value != settings) return@launch
                    val metrics = runCatching { JSONObject(raw) }.getOrNull() ?: return@launch
                    currentOnViewportChanged(ReaderViewport.scrolled(
                        index, metrics.optDouble("offset"), metrics.optDouble("extent"), metrics.optDouble("range")
                    ))
                }
            }
        }
    }

    val fragmentFactory = remember(publication, initialLocator, fontDeclarations) {
        val configuration = EpubNavigatorFragment.Configuration().apply {
            ReadiumSettingsAdapter.configureFontDeclarations(this, fontDeclarations)
        }
        EpubNavigatorFactory(publication).createFragmentFactory(
            // New imported fonts need new declarations, without returning to the opening page.
            // A reopen of the same book (READ-18) starts at the text that was on screen.
            initialLocator = controller?.takeReopenLocator() ?: controller?.currentLocator ?: initialLocator,
            initialPreferences = preferences,
            listener = listener,
            paginationListener = paginationListener,
            configuration = configuration
        )
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            ReaderSelectionContainer(
                ctx,
                onHighlight = { complete -> currentOnHighlightSelection(complete) },
                onAddNote = { complete -> currentOnAddNoteSelection(complete) },
                onFixPronunciation = { complete -> currentOnFixPronunciationSelection(complete) }
            ).apply {
                addView(
                    FragmentContainerView(ctx).apply { id = containerId },
                    FrameLayout.LayoutParams(
                        FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT
                    )
                )
                pageHolder[0] = ReaderPageFade(this)
            }
        },
        update = { container ->
            val nav = activity.supportFragmentManager.findFragmentByTag(FRAGMENT_TAG) as? EpubNavigatorFragment
            container.endSwipeRightToLeft = nav?.settings?.value?.readingProgression == ReadingProgression.RTL
            container.endSwipeScrolling = preferences.scroll ?: false
            container.endSwipe = endSwipe
            container.importantForAccessibility = if (accessibilityHidden) {
                View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            } else {
                View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
            }
        }
    )

    DisposableEffect(fragmentFactory) {
        val fm = activity.supportFragmentManager
        fm.fragmentFactory = fragmentFactory
        if (fm.findFragmentByTag(FRAGMENT_TAG) == null) {
            fm.beginTransaction()
                .setReorderingAllowed(true)
                .add(containerId, EpubNavigatorFragment::class.java, null, FRAGMENT_TAG)
                .commitNowAllowingStateLoss()
        }
        onDispose {
            viewportJob?.cancel()
            pageHolder[0]?.finish()
            currentController?.attach(null)
            val fragment = fm.findFragmentByTag(FRAGMENT_TAG)
            if (fragment != null && !fm.isDestroyed) {
                // Finish removal before a changed font factory mounts its replacement.
                fm.beginTransaction().remove(fragment).commitNowAllowingStateLoss()
            }
        }
    }

    // Wait for the fragment to be instantiated, then observe location updates + taps.
    LaunchedEffect(fragmentFactory) {
        val fm = activity.supportFragmentManager
        var fragment = fm.findFragmentByTag(FRAGMENT_TAG) as? EpubNavigatorFragment
        var tries = 0
        while (fragment == null && tries < FRAGMENT_LOOKUP_MAX_TRIES) {
            delay(FRAGMENT_LOOKUP_DELAY_MS)
            tries++
            fragment = fm.findFragmentByTag(FRAGMENT_TAG) as? EpubNavigatorFragment
        }
        val navigator = fragment ?: return@LaunchedEffect
        currentController?.attach(navigator)
        navigator.submitPreferences(preferences)
        currentOnNavigatorReady?.invoke()

        val tapListener = object : InputListener {
            override fun onTap(event: TapEvent): Boolean {
                val tap = currentOnContentTap ?: return false
                tap()
                // Chrome toggle only; scroll/pagination already handled by Readium
                // before this listener sees an unhandled content tap.
                return true
            }
        }
        val highlightListener = ReaderHighlightDecorationListener { currentOnHighlightTap(it) }
        navigator.addDecorationListener(
            ReadiumNavigatorController.DECORATION_GROUP_HIGHLIGHTS, highlightListener
        )
        // READ-10 (iOS `ReadiumPageTurnController.bind`): Readium's directional adapter first, so
        // an edge tap or key turns the page and never reaches the chrome toggle after it.
        val pageTurns = ReadiumPageTurnBinding(
            navigator = navigator,
            turns = currentTurnAutoHide ?: ReaderTurnAutoHide(),
            transition = { currentTransition },
            canTurn = { forward -> currentCanTurn(forward) },
            fade = { move -> fadeTurn(navigator, pageHolder[0], containerId, scope, move) },
            consumeForward = { currentConsumeForwardTurn() }
        )
        navigator.addInputListener(pageTurns.listener)
        navigator.addInputListener(tapListener)
        try {
            navigator.currentLocator.collect { currentOnLocatorChanged(it) }
        } finally {
            navigator.removeDecorationListener(highlightListener)
            navigator.removeInputListener(pageTurns.listener)
            navigator.removeInputListener(tapListener)
            pageHolder[0]?.finish()
            currentController?.attach(null)
        }
    }

    // Apply preference changes after the fragment exists.
    LaunchedEffect(preferences) {
        // iOS: a relayout drops a turn under way, so it never reads as the reader's.
        currentTurnAutoHide?.invalidatePendingTurnAttribution()
        currentOnViewportChanged(null)
        (activity.supportFragmentManager.findFragmentByTag(FRAGMENT_TAG) as? EpubNavigatorFragment)
            ?.submitPreferences(preferences)
    }
}

/**
 * READ-10 Fast Fade: a picture of the page over the navigator while it turns without animation,
 * faded out once the navigator reports the new page's location (or after a short wait).
 */
@OptIn(ExperimentalReadiumApi::class)
private fun fadeTurn(
    navigator: EpubNavigatorFragment,
    fader: ReaderPageFade?,
    containerId: Int,
    scope: kotlinx.coroutines.CoroutineScope,
    move: () -> Boolean
): Boolean {
    fader ?: return move()
    val source = fader.container.findViewById<View>(containerId) ?: return move()
    return fader.crossFade(source, move) { onLanded ->
        scope.launch {
            withTimeoutOrNull(ReaderPageFade.LANDING_TIMEOUT_MILLIS) { navigator.currentLocator.drop(1).first() }
            // One more frame for the web view to draw the page it has scrolled to.
            delay(FADE_PAINT_DELAY_MILLIS)
            onLanded()
        }
    }
}

private const val FADE_PAINT_DELAY_MILLIS = 32L

/** Same scrolling element/axes used by Readium's bundled scrollToPosition. No network. */
internal val SCROLL_EXTENT_SCRIPT = """
    (function() {
        var e = document.scrollingElement;
        if (!e || document.readyState !== 'complete' || !document.body || !document.body.firstChild ||
            (window.innerWidth || 0) < 32 || (window.innerHeight || 0) < 32) return null;
        var vertical = getComputedStyle(document.documentElement).writingMode.startsWith('vertical');
        return vertical
            ? {offset: Math.abs(e.scrollLeft), extent: e.clientWidth, range: e.scrollWidth}
            : {offset: e.scrollTop, extent: e.clientHeight, range: e.scrollHeight};
    })();
""".trimIndent()

private const val FRAGMENT_LOOKUP_MAX_TRIES = 40
private const val FRAGMENT_LOOKUP_DELAY_MS = 50L

private tailrec fun Context.findFragmentActivity(): FragmentActivity? = when (this) {
    is FragmentActivity -> this
    is ContextWrapper -> baseContext.findFragmentActivity()
    else -> null
}
