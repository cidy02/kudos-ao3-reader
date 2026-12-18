package io.github.cidy02.kudos.reader.speech

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.readium.r2.shared.publication.Locator
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ReaderSpeechSkipTest {
    private fun locator(spine: Int, progression: Double) = Locator.fromJSON(JSONObject("""
        {"href":"spine$spine.xhtml","type":"application/xhtml+xml","locations":{"progression":$progression}}
    """))!!
    private val positions = (0..3).map { listOf(locator(it, 0.0), locator(it, 0.5), locator(it, 1.0)) }

    @Test fun previousRestartsMidChapterAndGoesBackWithinTheFirstTwoPages() {
        assertEquals(positions[2][0], ReaderSpeechSkip.target(positions, 2, 3, false))
        assertEquals(positions[1][0], ReaderSpeechSkip.target(positions, 2, 1, false))
        assertEquals(positions[1][0], ReaderSpeechSkip.target(positions, 2, 2, false))
        assertEquals(positions[1][0], ReaderSpeechSkip.target(positions, 2, 0, false))
    }

    @Test fun firstChapterRestartsOnlyPastPageOneAndNextStopsAtTheLastChapter() {
        assertNull(ReaderSpeechSkip.target(positions, 0, 1, false))
        assertEquals(positions[0][0], ReaderSpeechSkip.target(positions, 0, 2, false))
        assertEquals(positions[0][0], ReaderSpeechSkip.target(positions, 0, 5, false))
        assertEquals(positions[1][0], ReaderSpeechSkip.target(positions, 0, 100, true))
        assertNull(ReaderSpeechSkip.target(positions, 3, 1, true))
    }

    // iOS InsightsReadAloudReview4Tests: one origin rule for ⏭ and ⏮ (iOS chapters are
    // 1-based, Android spine indexes 0-based; the cases are iOS's, shifted by one).
    @Test fun pausedAfterBrowsingBothSkipsCountFromTheVisiblePage() {
        val origin = ReaderSpeechSkip.origin(followsSpeech = false, speechSpineIndex = 1, visibleSpineIndex = 4, visiblePage = 1)
        assertEquals(ReaderSpeechSkip.Origin(4, 1), origin)
        val tenChapters = (0..9).map { listOf(locator(it, 0.0)) }
        assertEquals(tenChapters[5][0], ReaderSpeechSkip.target(tenChapters, origin!!, forward = true))
        assertEquals(tenChapters[3][0], ReaderSpeechSkip.target(tenChapters, origin, forward = false))
    }

    @Test fun playingSkipsCountFromTheSpeechPosition() {
        val tenChapters = (0..9).map { listOf(locator(it, 0.0)) }
        val inStep = ReaderSpeechSkip.origin(followsSpeech = true, speechSpineIndex = 1, visibleSpineIndex = 1, visiblePage = 4)!!
        assertEquals(tenChapters[2][0], ReaderSpeechSkip.target(tenChapters, inStep, forward = true))
        assertEquals(tenChapters[1][0], ReaderSpeechSkip.target(tenChapters, inStep, forward = false))
        // Speech just moved to the next chapter; the page follows only once it is heard.
        val stale = ReaderSpeechSkip.origin(followsSpeech = true, speechSpineIndex = 2, visibleSpineIndex = 1, visiblePage = 7)!!
        assertEquals(ReaderSpeechSkip.Origin(2, 1), stale)
        assertEquals(tenChapters[3][0], ReaderSpeechSkip.target(tenChapters, stale, forward = true))
        assertEquals(tenChapters[1][0], ReaderSpeechSkip.target(tenChapters, stale, forward = false))
    }

    @Test fun skipBoundsAndMissingPositions() {
        val fourChapters = (0..3).map { listOf(locator(it, 0.0)) }
        assertNull(ReaderSpeechSkip.target(fourChapters, ReaderSpeechSkip.Origin(3, 3), forward = true))
        assertNull(ReaderSpeechSkip.target(fourChapters, ReaderSpeechSkip.Origin(0, 1), forward = false))
        assertNull(ReaderSpeechSkip.origin(followsSpeech = false, speechSpineIndex = null, visibleSpineIndex = null, visiblePage = 1))
        assertEquals(
            ReaderSpeechSkip.Origin(2, 1),
            ReaderSpeechSkip.origin(followsSpeech = false, speechSpineIndex = 2, visibleSpineIndex = null, visiblePage = 1)
        )
        assertEquals(
            ReaderSpeechSkip.Origin(1, 1),
            ReaderSpeechSkip.origin(followsSpeech = false, speechSpineIndex = null, visibleSpineIndex = 1, visiblePage = 0)
        )
    }

    @Test fun chaptersAreSpineItemsAndMissingTargetsNeverFallThroughToParagraphSkipping() {
        assertEquals(positions[3][0], ReaderSpeechSkip.target(positions, 2, 1, true))
        assertNull(ReaderSpeechSkip.target(positions, -1, 1, true))
        assertNull(ReaderSpeechSkip.target(emptyList(), 0, 1, true))
        assertNull(ReaderSpeechSkip.target(listOf(positions[0], emptyList()), 0, 1, true))
        assertNull(ReaderSpeechSkip.target(listOf(positions[0]), 0, 1, true))
    }
}
