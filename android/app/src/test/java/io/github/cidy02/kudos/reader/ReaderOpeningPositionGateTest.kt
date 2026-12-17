package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.app.ReaderLaunchRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WORK-4: a chapter link's landing is not a reading place until the reader moves. Port of
 * iOS `ReadiumProgressPersistenceTests.chapterTargetedOpenWaitsForMovementBeforePersisting`
 * and `ordinaryOpenNeverGatesPersistence`.
 */
class ReaderOpeningPositionGateTest {
    private fun locator(total: Double, href: String = "chapter7.xhtml"): String =
        """{"href":"$href","type":"application/xhtml+xml","locations":{"totalProgression":$total}}"""

    @After fun clearLaunch() {
        ReaderLaunchRequest.consume("linked-work")
    }

    @Test fun chapterTargetedOpenWaitsForMovementBeforePersisting() {
        val gate = ReaderOpeningPositionGate(protectsOpeningPosition = true)
        assertFalse(gate.allowsPersistence)

        gate.observeSettledLocator(locator(0.6))
        assertFalse(gate.allowsPersistence)
        gate.observeSettledLocator(locator(0.6))
        assertFalse(gate.allowsPersistence)

        gate.observeSettledLocator(locator(0.61))
        assertTrue(gate.allowsPersistence)
    }

    @Test fun ordinaryOpenNeverGatesPersistence() {
        val gate = ReaderOpeningPositionGate(protectsOpeningPosition = false)
        assertTrue(gate.allowsPersistence)
        gate.observeSettledLocator(locator(0.2))
        assertTrue(gate.allowsPersistence)
    }

    @Test fun anEmptyLocatorIsNotTheLanding() {
        val gate = ReaderOpeningPositionGate(protectsOpeningPosition = true)
        gate.observeSettledLocator("")
        gate.observeSettledLocator(null)
        gate.observeSettledLocator(locator(0.3))
        assertFalse(gate.allowsPersistence)
        gate.observeSettledLocator(locator(0.3, href = "chapter8.xhtml"))
        assertTrue(gate.allowsPersistence)
    }

    @Test fun aLinkedChapterAloneIsALaunchRequestAndANonPositiveOneIsNot() {
        ReaderLaunchRequest.request("linked-work", storyChapter = 3)
        assertEquals(3, ReaderLaunchRequest.peek("linked-work")?.storyChapter)
        assertFalse(ReaderLaunchRequest.peek("linked-work")!!.openContents)
        // The reader consumes it once it has opened, whatever else it asked for.
        assertEquals(3, ReaderLaunchRequest.consumeWhenReady("linked-work", speechReady = false)?.storyChapter)
        assertNull(ReaderLaunchRequest.peek("linked-work"))

        ReaderLaunchRequest.request("linked-work", storyChapter = 0)
        assertNull(ReaderLaunchRequest.peek("linked-work"))
    }
}
