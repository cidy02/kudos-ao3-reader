package io.github.cidy02.kudos.ui.components

import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.library.ReadingQueueFacts
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of the iOS `ActionToastCenter` tests: `WorkActionUndoTests.toastCenterAnnouncesPerformsUndoAndRespectsVoiceOverTimeout`
 * and `T609ConcealedBulkTests.toastUndoCannotRunAfterRelock`, plus the queue toast's timing and
 * copy from `RemoteWorkSelectionController.present` (KudosTests/QueueQuickAddTests).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ActionToastCenterTest {
    private class Harness(scope: TestScope, var screenReader: Boolean = false, recommended: (Long) -> Long = { it }) {
        val announcements = mutableListOf<String>()
        val center = ActionToastCenter(
            scope = scope,
            isScreenReaderRunning = { screenReader },
            recommendedTimeoutMillis = recommended,
            announce = { announcements += it }
        )
    }

    // iOS WorkActionUndoTests.toastCenterAnnouncesPerformsUndoAndRespectsVoiceOverTimeout
    @Test fun announcesPerformsUndoAndRespectsScreenReaderTimeout() = runTest {
        val h = Harness(this)
        var didUndo = false
        h.center.showUndo("Moved to Recently Deleted.") { didUndo = true }
        assertEquals("Moved to Recently Deleted.", h.center.current?.message)
        assertEquals("Moved to Recently Deleted. Undo available.", h.announcements.last())

        h.center.performUndo()
        assertTrue(didUndo)
        assertNull(h.center.current)
        assertEquals("Undone.", h.announcements.last())

        // Standard timeout auto-dismisses at 5 s.
        h.center.showUndo("Removed from Want to Read.") {}
        advanceTimeBy(4_999); runCurrent()
        assertNotNull(h.center.current)
        advanceTimeBy(2); runCurrent()
        assertNull(h.center.current)

        // TalkBack extends the timeout to 12 s so Undo stays reachable.
        h.screenReader = true
        h.center.showUndo("Removed from Want to Read.") {}
        advanceTimeBy(11_999); runCurrent()
        assertNotNull(h.center.current)
        advanceTimeBy(2); runCurrent()
        assertNull(h.center.current)
    }

    // iOS T609ConcealedBulkTests.toastUndoCannotRunAfterRelock
    @Test fun undoCannotRunAfterRelock() = runTest {
        val h = Harness(this)
        var revealed = true
        var undoCount = 0
        h.center.showUndo("Moved to Recently Deleted.", allowsUndo = { revealed }) { undoCount += 1 }
        assertNotNull(h.center.current)
        revealed = false
        assertNull(h.center.current)
        h.center.performUndo()
        assertEquals(0, undoCount)
        h.center.dismissIfUnavailable()
        revealed = true
        assertNull("A relock dismissal is final.", h.center.current)
    }

    @Test fun aToastThatIsAlreadyUnavailableIsNeverShown() = runTest {
        val h = Harness(this)
        h.center.showUndo("Moved to Recently Deleted.", allowsUndo = { false }) { error("must not run") }
        assertNull(h.center.current)
        assertTrue(h.announcements.isEmpty())
    }

    @Test fun aNewToastReplacesTheOldAndKeepsItsWholeTimeout() = runTest {
        val h = Harness(this)
        var firstUndone = false
        h.center.showUndo("First.") { firstUndone = true }
        advanceTimeBy(4_000); runCurrent()
        h.center.showUndo("Second.") {}
        // The first toast's timer must not close the second one.
        advanceTimeBy(4_000); runCurrent()
        assertEquals("Second.", h.center.current?.message)
        h.center.performUndo()
        assertFalse("Undo acts on the toast shown, not the one it replaced.", firstUndone)
    }

    @Test fun dismissClosesWithoutUndo() = runTest {
        val h = Harness(this)
        var undone = false
        h.center.showUndo("Removed.") { undone = true }
        h.center.dismiss()
        assertNull(h.center.current)
        h.center.performUndo()
        assertFalse(undone)
    }

    // iOS RemoteWorkSelectionController.present: "Added to <queue>", announced, 5 s.
    @Test fun queueAddedToastCopyAnnouncementAndFixedTimeout() = runTest {
        val h = Harness(this, screenReader = true)
        val queue = ReadingQueue(name = "Offline")
        h.center.showQueueAdded(queue, change = {}) {}
        val toast = h.center.current
        assertEquals("Added to Offline", toast?.message)
        assertEquals(
            ActionToastCenter.Kind.QueueAdded("Offline", ReadingQueueFacts.displayHue(queue), null),
            toast?.kind
        )
        assertEquals("Added to Offline", h.announcements.last())
        // The queue toast keeps 5 s even with TalkBack on, as iOS's does.
        advanceTimeBy(4_999); runCurrent()
        assertNotNull(h.center.current)
        advanceTimeBy(2); runCurrent()
        assertNull(h.center.current)
    }

    @Test fun savedForLaterQueueUsesItsDisplayName() = runTest {
        val h = Harness(this)
        h.center.showQueueAdded(ReadingQueue(name = "x", kindRaw = ReadingQueueKind.SAVED_FOR_LATER), change = {}) {}
        assertEquals("Added to ${ReadingQueueKind.SAVED_FOR_LATER_NAME}", h.center.current?.message)
    }

    // iOS RemoteWorkSelectionController.undo / changeQueue: each closes the toast first.
    @Test fun queueAddedUndoAndChangeDispatch() = runTest {
        val h = Harness(this)
        var undone = 0
        var changed = 0
        h.center.showQueueAdded(ReadingQueue(name = "Offline"), change = { changed += 1 }) { undone += 1 }
        h.center.performUndo()
        assertEquals(1, undone)
        assertNull(h.center.current)
        assertEquals("iOS's queue undo says nothing more.", "Added to Offline", h.announcements.last())

        h.center.showQueueAdded(ReadingQueue(name = "Offline"), change = { changed += 1 }) { undone += 1 }
        h.center.performChange()
        assertEquals(1, changed)
        assertEquals(1, undone)
        assertNull(h.center.current)
        h.center.performChange()
        assertEquals("Change runs once.", 1, changed)
    }

    @Test fun changeDoesNothingOnAnUndoToast() = runTest {
        val h = Harness(this)
        h.center.showUndo("Removed.") {}
        h.center.performChange()
        assertNotNull(h.center.current)
    }

    @Test fun timeoutSelection() {
        val undo = ActionToastCenter.Kind.Undo
        val queue = ActionToastCenter.Kind.QueueAdded("Offline", 0.5, null)
        assertEquals(5_000L, ActionToastTiming.timeoutMillis(undo, screenReaderRunning = false))
        assertEquals(12_000L, ActionToastTiming.timeoutMillis(undo, screenReaderRunning = true))
        assertEquals(5_000L, ActionToastTiming.timeoutMillis(queue, screenReaderRunning = true))
        // Android's accessibility timeout may lengthen a toast, never shorten it.
        assertEquals(30_000L, ActionToastTiming.timeoutMillis(undo, false, recommended = { 30_000L }))
        assertEquals(12_000L, ActionToastTiming.timeoutMillis(undo, true, recommended = { 1_000L }))
    }

    @Test fun recommendedTimeoutReachesTheTimer() = runTest {
        val h = Harness(this, recommended = { it * 3 })
        h.center.showUndo("Removed.") {}
        advanceTimeBy(14_999); runCurrent()
        assertNotNull(h.center.current)
        advanceTimeBy(2); runCurrent()
        assertNull(h.center.current)
    }
}
