package io.github.cidy02.kudos.reader.speech

/**
 * iOS `ReaderSpeechPositionSaveThrottle` (ReaderSpeechSessionPolicy.swift): Read Aloud saves
 * the reading position at speech boundaries and lifecycle checkpoints, never for every
 * spoken-range report, and the same boundary reported twice is saved once.
 *
 * The checkpoint events (pause, stop, session end, app background) save only once a boundary
 * has been saved; on iOS they belong to detached Read Aloud, which Android does not have yet
 * (READ-5), so the reader uses the boundary rule only.
 */
internal class ReaderSpeechPositionSaveThrottle {
    enum class Event {
        UTTERANCE_BOUNDARY,
        SPOKEN_RANGE,
        PAUSE,
        STOP,
        SESSION_END,
        APP_BACKGROUND
    }

    private var lastBoundaryLocator: String? = null
    private var hasSavedDetachedProgress = false

    fun shouldSave(locatorString: String?, event: Event): Boolean {
        if (locatorString.isNullOrEmpty()) return false
        return when (event) {
            Event.SPOKEN_RANGE -> false
            Event.UTTERANCE_BOUNDARY -> {
                if (locatorString == lastBoundaryLocator) return false
                lastBoundaryLocator = locatorString
                true
            }
            Event.PAUSE, Event.STOP, Event.SESSION_END, Event.APP_BACKGROUND -> {
                if (!hasSavedDetachedProgress) return false
                lastBoundaryLocator = locatorString
                true
            }
        }
    }

    fun didSave(event: Event) {
        if (event == Event.UTTERANCE_BOUNDARY) hasSavedDetachedProgress = true
    }

    fun reset() {
        lastBoundaryLocator = null
        hasSavedDetachedProgress = false
    }
}
