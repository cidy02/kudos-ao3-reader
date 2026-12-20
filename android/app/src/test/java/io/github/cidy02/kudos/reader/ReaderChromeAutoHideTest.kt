package io.github.cidy02.kudos.reader

import android.graphics.PointF
import android.view.View
import io.github.cidy02.kudos.reader.readium.ReadiumPageTurnBinding
import io.github.cidy02.kudos.reader.readium.readerCanTurn
import io.github.cidy02.kudos.reader.settings.ReaderPageTransition
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.readium.r2.navigator.OverflowableNavigator
import org.readium.r2.navigator.input.InputListener
import org.readium.r2.navigator.input.Key
import org.readium.r2.navigator.input.KeyEvent
import org.readium.r2.navigator.input.TapEvent
import org.readium.r2.navigator.preferences.Axis
import org.readium.r2.navigator.preferences.ReadingProgression
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Link
import org.readium.r2.shared.publication.Locator
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * READ-10: the reader's controls hide only when the reader's own input commits a page turn (an
 * edge tap or key Readium accepts), never on a refused one, a jump, a scrub, the close drag or Read
 * Aloud; an edge tap never reaches the centre-tap chrome toggle. Mirrors iOS
 * `KudosTests/ReaderChromeAutoHideTests.swift` (T-562b/f); each test names the one it follows.
 */
@OptIn(ExperimentalReadiumApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ReaderChromeAutoHideTest {
    /** iOS `DirectionalAutoHideTestNavigator`: answers each move as told, 390 x 844. */
    private class FakeNavigator(isScroll: Boolean = false) : OverflowableNavigator {
        var goForwardResult = true
        var goBackwardResult = true
        var onGoForward: (() -> Boolean)? = null
        val animatedCalls = mutableListOf<Boolean>()
        val overflowState = MutableStateFlow(overflow(isScroll))

        override val publicationView: View = View(RuntimeEnvironment.getApplication()).apply { layout(0, 0, 390, 844) }
        override val overflow: StateFlow<OverflowableNavigator.Overflow> get() = overflowState
        override val currentLocator: StateFlow<Locator> = MutableStateFlow(
            Locator.fromJSON(org.json.JSONObject("""{"href":"ch1.xhtml","type":"application/xhtml+xml"}"""))!!
        )
        override fun go(locator: Locator, animated: Boolean): Boolean = false
        override fun go(link: Link, animated: Boolean): Boolean = false
        override fun addInputListener(listener: InputListener) {}
        override fun removeInputListener(listener: InputListener) {}
        override fun goForward(animated: Boolean): Boolean {
            animatedCalls += animated
            return onGoForward?.invoke() ?: goForwardResult
        }
        override fun goBackward(animated: Boolean): Boolean {
            animatedCalls += animated
            return goBackwardResult
        }

        companion object {
            fun overflow(isScroll: Boolean): OverflowableNavigator.Overflow = object : OverflowableNavigator.Overflow {
                override val readingProgression: ReadingProgression = ReadingProgression.LTR
                override val scroll: Boolean = isScroll
                override val axis: Axis = if (isScroll) Axis.VERTICAL else Axis.HORIZONTAL
            }
        }
    }

    private class Harness(
        val navigator: FakeNavigator = FakeNavigator(),
        var transition: ReaderPageTransition = ReaderPageTransition.None,
        var canTurn: (Boolean) -> Boolean = { true },
        ingestionBlocked: () -> Boolean = { false },
        scrubbing: () -> Boolean = { false }
    ) {
        var turns = 0
        var chromeToggles = 0
        var fades = 0
        val autoHide = ReaderTurnAutoHide(ingestionBlocked, scrubbing).also { it.onUserPageTurn = { turns++ } }
        val binding = ReadiumPageTurnBinding(
            navigator = navigator,
            turns = autoHide,
            transition = { transition },
            canTurn = { canTurn(it) },
            fade = { move -> fades++; move() }
        )

        /** The host's order: the directional input first, then the centre-tap chrome toggle. */
        private val chromeToggle = object : InputListener {
            override fun onTap(event: TapEvent): Boolean {
                chromeToggles++
                return true
            }
        }
        private val listeners = listOf(binding.listener, chromeToggle)

        /** Readium's `CompositeInputListener`: the first listener that handles it wins. */
        fun tap(x: Float): Boolean = listeners.any { it.onTap(TapEvent(PointF(x, 422f))) }
        fun key(key: Key): Boolean = listeners.any {
            it.onKey(KeyEvent(KeyEvent.Type.Down, key, emptySet(), null))
        }
    }

    // iOS aPanelOrSheetOpenKeepsTheControls
    @Test fun aPanelOrSheetOpenKeepsTheControls() {
        assertTrue(ReaderChromeAutoHide.hidesControls(controlsShowing = true, overlayOpen = false, screenReaderRunning = false))
        assertFalse(ReaderChromeAutoHide.hidesControls(controlsShowing = true, overlayOpen = true, screenReaderRunning = false))
        assertFalse(ReaderChromeAutoHide.hidesControls(controlsShowing = false, overlayOpen = false, screenReaderRunning = false))
    }

    // iOS voiceOverKeepsTheControls (TalkBack on Android)
    @Test fun talkBackKeepsTheControls() {
        assertFalse(ReaderChromeAutoHide.hidesControls(controlsShowing = true, overlayOpen = false, screenReaderRunning = true))
        assertEquals(250, ReaderChromeAutoHide.FADE_MILLIS)
    }

    // iOS settlesAloneNeverHide: only the input path reports; a jump (a Contents or search
    // link, the slider, Read Aloud's page-follow) never does.
    @Test fun jumpsAndSettlesAloneNeverHide() {
        val turns = mutableListOf<Unit>()
        val autoHide = ReaderTurnAutoHide().also { it.onUserPageTurn = { turns += Unit } }
        assertTrue(autoHide.jump { true })
        autoHide.invalidatePendingTurnAttribution()
        assertFalse(autoHide.hasJumpInFlight)
        assertEquals(0, turns.size)
    }

    // iOS anAcceptedKeyReportsOnceAndARejectedOneNever
    @Test fun anAcceptedKeyReportsOnceAndARejectedOneNever() {
        val h = Harness()
        h.navigator.goBackwardResult = false
        assertFalse(h.key(Key.ArrowLeft))
        assertEquals(0, h.turns)

        h.navigator.goForwardResult = true
        assertTrue(h.key(Key.ArrowRight))
        assertEquals(1, h.turns)
        assertTrue(h.key(Key.Space))
        assertEquals(2, h.turns)
        // Not a turn key: nothing moves.
        assertFalse(h.key(Key.KeyA))
        assertEquals(2, h.turns)
    }

    // iOS aJumpOrRelayoutBeginningMidTurnDropsTheTurn
    @Test fun aJumpOrRelayoutBeginningMidTurnDropsTheTurn() {
        val h = Harness()
        h.navigator.onGoForward = { h.autoHide.jump { true } }
        h.key(Key.ArrowRight)
        assertEquals(0, h.turns)

        h.navigator.onGoForward = { h.autoHide.invalidatePendingTurnAttribution(); true }
        h.key(Key.ArrowRight)
        assertEquals(0, h.turns)

        h.navigator.onGoForward = null
        h.key(Key.ArrowRight)
        assertEquals(1, h.turns)
    }

    // iOS reportUserTurn's guard: the slider held or the close drag under way drops the report.
    @Test fun aTurnWhileScrubbingOrClosingNeverHides() {
        var scrubbing = true
        var closing = false
        val h = Harness(scrubbing = { scrubbing }, ingestionBlocked = { closing })
        h.key(Key.ArrowRight)
        assertEquals(0, h.turns)
        scrubbing = false
        closing = true
        h.key(Key.ArrowRight)
        assertEquals(0, h.turns)
        closing = false
        h.key(Key.ArrowRight)
        assertEquals(1, h.turns)
    }

    // iOS openWiresProductionDirectionalInputPathForAcceptedAndRejectedTurns: a refused edge
    // tap reports nothing and never falls through to the chrome toggle; an accepted one reports
    // once; a centre tap toggles the chrome.
    @Test fun edgeTapsTurnRefusedOnesAreConsumedAndOnlyTheCentreTogglesTheChrome() {
        val h = Harness(canTurn = { forward -> forward })
        assertTrue(h.tap(24f))
        assertEquals(0, h.turns)
        assertEquals(0, h.chromeToggles)
        assertTrue(h.navigator.animatedCalls.isEmpty())

        assertTrue(h.tap(390f - 24f))
        assertEquals(1, h.turns)
        assertEquals(0, h.chromeToggles)

        assertTrue(h.tap(195f))
        assertEquals(1, h.turns)
        assertEquals(1, h.chromeToggles)
    }

    // iOS ReadiumPageTurn: "Scroll mode ignores edge taps"; READ-10 leaves keys alone there.
    @Test fun scrollModeTogglesTheChromeOnEdgeTapsAndLeavesKeysAlone() {
        val h = Harness(navigator = FakeNavigator(isScroll = true))
        assertTrue(h.tap(24f))
        assertTrue(h.tap(390f - 24f))
        assertEquals(2, h.chromeToggles)
        assertFalse(h.key(Key.ArrowDown))
        assertEquals(0, h.turns)
        assertTrue(h.navigator.animatedCalls.isEmpty())
    }

    // iOS ReaderPageTurnPolicy at the call site: the transition is read at each turn.
    @Test fun eachTurnUsesTheTransitionChosenAtThatMoment() {
        val h = Harness()
        h.transition = ReaderPageTransition.None
        h.key(Key.ArrowRight)
        h.transition = ReaderPageTransition.Slide
        h.key(Key.ArrowRight)
        h.transition = ReaderPageTransition.Fade
        h.key(Key.ArrowRight)
        assertEquals(listOf(false, true, false), h.navigator.animatedCalls)
        assertEquals(1, h.fades)
        assertEquals(3, h.turns)
    }

    // Readium Swift answers false at the publication's ends; the viewport stands in for it here.
    @Test fun turnsStopAtThePublicationsFirstAndLastPage() {
        assertTrue(readerCanTurn(null, 3, forward = true))
        assertFalse(readerCanTurn(ReaderViewport(0, 1, 4), 3, forward = false))
        assertTrue(readerCanTurn(ReaderViewport(0, 1, 4), 3, forward = true))
        assertTrue(readerCanTurn(ReaderViewport(1, 1, 4), 3, forward = false))
        assertTrue(readerCanTurn(ReaderViewport(2, 3, 4), 3, forward = true))
        assertFalse(readerCanTurn(ReaderViewport(2, 4, 4), 3, forward = true))
        assertTrue(readerCanTurn(ReaderViewport(2, 4, 4), 3, forward = false))
    }

    // The controller's explicit turns (iOS `ReadiumBook.goForward`) report; its seeks never do.
    @Test fun anExplicitTurnReportsAndASeekNever() {
        val autoHide = ReaderTurnAutoHide()
        var turns = 0
        autoHide.onUserPageTurn = { turns++ }
        assertTrue(autoHide.userTurn { true })
        assertFalse(autoHide.userTurn { false })
        assertEquals(1, turns)
        val controller = io.github.cidy02.kudos.reader.readium.ReadiumNavigatorController()
        controller.turnAutoHide = autoHide
        // No navigator attached: nothing moves and nothing is reported.
        assertFalse(controller.goForward())
        assertEquals(1, turns)
    }
}
