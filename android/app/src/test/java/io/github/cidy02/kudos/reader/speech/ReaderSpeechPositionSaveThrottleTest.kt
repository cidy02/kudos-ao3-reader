package io.github.cidy02.kudos.reader.speech

import io.github.cidy02.kudos.reader.speech.ReaderSpeechPositionSaveThrottle.Event
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS ReaderSpeechSessionPolicyTests, the page-follow part (`ReaderSpeechPositionSaveThrottle`). */
class ReaderSpeechPositionSaveThrottleTest {
    @Test fun checkpointsRequireSuccessfullySavedDetachedProgress() {
        val throttle = ReaderSpeechPositionSaveThrottle()
        val spokenRange = throttle.shouldSave("one", Event.SPOKEN_RANGE)
        val beforeBoundary = throttle.shouldSave("one", Event.PAUSE)
        val boundary = throttle.shouldSave("two", Event.UTTERANCE_BOUNDARY)
        val repeatedBoundary = throttle.shouldSave("two", Event.UTTERANCE_BOUNDARY)
        val beforeSuccessfulSave = throttle.shouldSave("two", Event.STOP)
        throttle.didSave(Event.UTTERANCE_BOUNDARY)
        val afterSuccessfulSave = throttle.shouldSave("two", Event.APP_BACKGROUND)
        assertFalse(spokenRange)
        assertFalse(beforeBoundary)
        assertTrue(boundary)
        assertFalse(repeatedBoundary)
        assertFalse(beforeSuccessfulSave)
        assertTrue(afterSuccessfulSave)
    }

    @Test fun noPlaceIsNeverSavedAndResetForgetsTheLastBoundary() {
        val throttle = ReaderSpeechPositionSaveThrottle()
        assertFalse(throttle.shouldSave(null, Event.UTTERANCE_BOUNDARY))
        assertFalse(throttle.shouldSave("", Event.UTTERANCE_BOUNDARY))
        assertTrue(throttle.shouldSave("one", Event.UTTERANCE_BOUNDARY))
        throttle.didSave(Event.UTTERANCE_BOUNDARY)
        throttle.reset()
        assertTrue(throttle.shouldSave("one", Event.UTTERANCE_BOUNDARY))
        assertFalse(throttle.shouldSave("one", Event.SESSION_END))
    }
}
