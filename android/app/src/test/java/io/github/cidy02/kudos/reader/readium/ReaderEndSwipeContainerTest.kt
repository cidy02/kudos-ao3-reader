package io.github.cidy02.kudos.reader.readium

import android.os.SystemClock
import android.view.MotionEvent
import android.view.ViewConfiguration
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * READ-18 fix round 1 (review P3-4, P3-5): the end swipe in [ReaderSelectionContainer]
 * (iOS `ReadiumNavigatorContainer.endPan`) takes only a forward swipe at a boundary, and stands
 * aside while text is selected (iOS declines the pan while a selection is up).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReaderEndSwipeContainerTest {
    private val container = ReaderSelectionContainer(ApplicationProvider.getApplicationContext(), { it() }, { it() })
    private var swipes = 0

    private fun swipe(dx: Float, dy: Float = 0f, holdMillis: Long = 0) {
        val start = SystemClock.uptimeMillis()
        fun event(action: Int, at: Long, x: Float, y: Float) =
            MotionEvent.obtain(start, at, action, x, y, 0).also { container.dispatchTouchEvent(it); it.recycle() }
        event(MotionEvent.ACTION_DOWN, start, 400f, 400f)
        event(MotionEvent.ACTION_MOVE, start + holdMillis + 10, 400f + dx / 2, 400f + dy / 2)
        event(MotionEvent.ACTION_UP, start + holdMillis + 20, 400f + dx, 400f + dy)
    }

    @Test fun aForwardSwipeAtABoundaryOpensTheCardAndOthersStayThePages() {
        container.endSwipe = { swipes++ }
        swipe(dx = -200f)
        assertEquals(1, swipes)
        // A swipe back and a downward drag are the navigator's.
        swipe(dx = 200f)
        swipe(dx = 0f, dy = 200f)
        assertEquals(1, swipes)
        // Right to left: the forward swipe goes right.
        container.endSwipeRightToLeft = true
        swipe(dx = 200f)
        assertEquals(2, swipes)
        swipe(dx = -200f)
        assertEquals(2, swipes)
    }

    @Test fun noBoundaryMeansNoSwipeIsTaken() {
        container.endSwipe = null
        swipe(dx = -200f)
        assertEquals(0, swipes)
    }

    @Test fun aLongPressFirstAndASelectionOnThePageLeaveTheSwipeToThePage() {
        container.endSwipe = { swipes++ }
        swipe(dx = -200f, holdMillis = ViewConfiguration.getLongPressTimeout().toLong())
        assertEquals(0, swipes)

        container.noteSelectionMenu(true)
        swipe(dx = -200f)
        assertEquals(0, swipes)
        // Chromium can open the next menu before it closes the last one.
        container.noteSelectionMenu(true)
        container.noteSelectionMenu(false)
        swipe(dx = -200f)
        assertEquals(0, swipes)
        container.noteSelectionMenu(false)
        swipe(dx = -200f)
        assertEquals(1, swipes)
    }
}
