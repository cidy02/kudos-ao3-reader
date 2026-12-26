package io.github.cidy02.kudos.reader.readium

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.reader.ReaderChapterEndFacts
import io.github.cidy02.kudos.reader.ReaderEndCardKey
import io.github.cidy02.kudos.reader.ReaderEndState
import io.github.cidy02.kudos.reader.ReaderSection
import io.github.cidy02.kudos.reader.ReaderSectionKind
import io.github.cidy02.kudos.reader.ReaderTurnAutoHide
import io.github.cidy02.kudos.reader.settings.ReaderPageTransition
import java.lang.reflect.Proxy
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.readium.r2.navigator.OverflowableNavigator
import org.readium.r2.navigator.input.Key
import org.readium.r2.navigator.input.KeyEvent
import org.readium.r2.navigator.preferences.Axis
import org.readium.r2.navigator.preferences.ReadingProgression
import org.readium.r2.navigator.util.DirectionalNavigationAdapter
import org.readium.r2.shared.ExperimentalReadiumApi

/**
 * READ-18: forward keys go through the end card at the turn (iOS `ReaderChapterEndHTMLTests.
 * forwardKeyOpensTheEndCardInsteadOfTurning`, `ReaderEndStateTests.
 * forwardKeyAtTheEndFollowsPrivacyAfterTheClosureIsBuilt` and
 * `forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff`), through Readium's own adapter and
 * the reader's turn proxy over a spy navigator.
 */
@OptIn(ExperimentalReadiumApi::class)
class ReaderEndCardKeyTest {
    private class Spy(val rtl: Boolean) {
        var forwardCalls = 0
        var backwardCalls = 0
        val navigator: OverflowableNavigator = Proxy.newProxyInstance(
            OverflowableNavigator::class.java.classLoader,
            arrayOf(OverflowableNavigator::class.java)
        ) { _, method, _ ->
            when (method.name) {
                "goForward" -> { forwardCalls += 1; true }
                "goBackward" -> { backwardCalls += 1; true }
                "getOverflow" -> MutableStateFlow(object : OverflowableNavigator.Overflow {
                    override val readingProgression = if (rtl) ReadingProgression.RTL else ReadingProgression.LTR
                    override val scroll = false
                    override val axis = Axis.HORIZONTAL
                })
                "hashCode" -> 0
                "toString" -> "Spy"
                else -> throw UnsupportedOperationException(method.name)
            }
        } as OverflowableNavigator
    }

    private fun keys(spy: Spy, consumeForward: () -> Boolean): DirectionalNavigationAdapter =
        DirectionalNavigationAdapter(
            navigator = ReaderTurnTrackingNavigator(
                spy.navigator, ReaderTurnAutoHide(), { ReaderPageTransition.None }, { true }, { it() }, consumeForward
            )
        )

    private fun press(adapter: DirectionalNavigationAdapter, key: Key) =
        adapter.onKey(KeyEvent(KeyEvent.Type.Down, key, emptySet(), null))

    // iOS forwardKeyOpensTheEndCardInsteadOfTurning
    @Test fun forwardKeyOpensTheEndCardInsteadOfTurning() {
        val ltr = Spy(rtl = false)
        var consumed = 0
        val taken = keys(ltr) { consumed += 1; true }
        assertTrue(press(taken, Key.ArrowDown))
        assertTrue(press(taken, Key.ArrowRight))
        assertTrue(press(taken, Key.ArrowLeft))
        assertEquals(2, consumed)
        assertEquals(0, ltr.forwardCalls)
        assertEquals(1, ltr.backwardCalls)

        val passed = Spy(rtl = false)
        assertTrue(press(keys(passed) { false }, Key.ArrowRight))
        assertEquals(1, passed.forwardCalls)

        val rtl = Spy(rtl = true)
        var rtlConsumed = 0
        val rtlKeys = keys(rtl) { rtlConsumed += 1; true }
        assertTrue(press(rtlKeys, Key.ArrowLeft))
        assertTrue(press(rtlKeys, Key.ArrowRight))
        assertEquals(1, rtlConsumed)
        assertEquals(0, rtl.forwardCalls)
        assertEquals(1, rtl.backwardCalls)
    }

    // iOS forwardKeyAtTheEndFollowsPrivacyAfterTheClosureIsBuilt (T-END3): the key reads the
    // privacy answer at the press, not the one from when the proxy was built.
    @Test fun forwardKeyAtTheEndFollowsPrivacyAfterTheProxyIsBuilt() {
        val endCard = ReaderEndState().apply { arrive(ReaderEndState.Boundary.Publication) }
        val privacy = PrivacySettings(hideMatureContent = true)
        val covered = SavedWork(title = "Serial", author = "Writer", rating = "Explicit", ao3WorkID = 440)
        val revealed = covered.copy(rating = "General Audiences")
        var work = covered
        val spy = Spy(rtl = false)
        val adapter = keys(spy) {
            when (val result = ReaderEndCardKey.claim(
                endCard, ReaderEndState.allowsCard(work, privacy, PrivacyRevealState()),
                hasPresentedFirstPage = true, chapterCards = false, chromeBlocks = false,
                editingSlider = false, ingestionBlocked = false
            )) {
                ReaderEndCardKey.Result.Passed -> false
                ReaderEndCardKey.Result.Consumed -> true
                is ReaderEndCardKey.Result.Advanced -> error("no next chapter at The End: $result")
            }
        }

        work = revealed
        assertTrue(press(adapter, Key.ArrowRight))
        assertEquals(ReaderEndState.Boundary.Publication, endCard.presented)
        assertEquals(0, spy.forwardCalls)

        endCard.dismiss()
        work = covered
        assertTrue(press(adapter, Key.ArrowRight))
        assertNull(endCard.presented)
        assertEquals(1, spy.forwardCalls)
    }

    // iOS forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff (T-688)
    @Test fun forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff() {
        val sections = listOf(
            ReaderSection("intro.xhtml", "Preface", ReaderSectionKind.PREFACE, 0, null),
            ReaderSection("one.xhtml", "Dawn", ReaderSectionKind.CHAPTER, 1, 1),
            ReaderSection("map.xhtml", "Map", ReaderSectionKind.OTHER, 2, null),
            ReaderSection("two.xhtml", "Dusk", ReaderSectionKind.CHAPTER, 3, 2)
        )
        val chapter = ReaderEndState.Boundary.Chapter(ReaderChapterEndFacts.chapterEnd(1, sections)!!)
        val endCard = ReaderEndState().apply { arrive(chapter) }
        assertNull(endCard.handle(ReaderEndState.Input.TAB, chapterCards = false))
        assertEquals(chapter, endCard.presented)
        val advanced = mutableListOf<Int>()
        val spy = Spy(rtl = false)
        val adapter = keys(spy) {
            when (val result = ReaderEndCardKey.claim(
                endCard, allowsCard = true, hasPresentedFirstPage = true, chapterCards = false,
                chromeBlocks = false, editingSlider = false, ingestionBlocked = false
            )) {
                ReaderEndCardKey.Result.Passed -> false
                ReaderEndCardKey.Result.Consumed -> true
                is ReaderEndCardKey.Result.Advanced -> { advanced += result.spineIndex; true }
            }
        }
        assertTrue(press(adapter, Key.ArrowRight))
        assertNull(endCard.presented)
        assertEquals(listOf(3), advanced)
        assertEquals(0, spy.forwardCalls)

        assertTrue(press(adapter, Key.ArrowRight))
        assertNull(endCard.presented)
        assertEquals(1, spy.forwardCalls)
    }
}
