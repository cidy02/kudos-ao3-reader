package io.github.cidy02.kudos.network.ao3

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors iOS `AO3ClientBudgetTests` (rolling budget: 40 request starts in any 60 s). */
class AO3RequestBudgetTest {
    private val planned = 1_000_000L

    // iOS AO3ClientBudgetTests.underLimitReturnsPlannedStartUnchanged
    @Test fun underLimitReturnsPlannedStartUnchanged() {
        val (start, keep) = AO3RequestCoordinator.budgetedStart(planned, listOf(planned - 1_000), 2, 60_000)
        assertEquals(planned, start)
        assertEquals(2, keep.size)
        assertEquals(planned, keep.last())
    }

    // iOS AO3ClientBudgetTests.exactlyLimitStartsPushesToOldestPlusWindow
    @Test fun exactlyLimitStartsPushesToOldestPlusWindow() {
        val (start, _) = AO3RequestCoordinator.budgetedStart(
            planned, listOf(planned - 1_000, planned - 2_000, planned - 3_000), 3, 60_000
        )
        assertEquals(planned - 3_000 + 60_000, start)
        assertTrue(start > planned)
    }

    // iOS AO3ClientBudgetTests.startExactlyWindowOldDoesNotCount
    @Test fun startExactlyWindowOldDoesNotCount() {
        val (start, keep) = AO3RequestCoordinator.budgetedStart(planned, listOf(planned - 60_000), 1, 60_000)
        assertEquals(planned, start)
        assertEquals(listOf(planned), keep)
    }

    // iOS AO3ClientBudgetTests.unsortedInputWorks
    @Test fun unsortedInputWorks() {
        val starts = (1..40).map { planned - it * 1_400L }.shuffled(java.util.Random(7))
        val (start, keep) = AO3RequestCoordinator.budgetedStart(planned, starts, 40, 60_000)
        // The 40th oldest (-56 s) leaves the window 4 s from now.
        assertEquals(planned - 56_000 + 60_000, start)
        assertEquals(keep.sorted(), keep)
    }

    // iOS AO3ClientBudgetTests.keepDropsOldStartsAndEndsWithNewStart
    @Test fun keepDropsOldStartsAndEndsWithNewStart() {
        val (start, keep) = AO3RequestCoordinator.budgetedStart(
            planned, listOf(planned - 100_000, planned - 5_000), 10, 60_000
        )
        assertEquals(planned, start)
        assertFalse(keep.contains(planned - 100_000))
        assertEquals(planned, keep.last())
    }

    @Test fun budgetOffReturnsPlannedStart() {
        val (start, keep) = AO3RequestCoordinator.budgetedStart(planned, listOf(planned - 1, planned - 2), 0, 60_000)
        assertEquals(planned, start)
        assertEquals(listOf(planned - 2, planned - 1), keep)
    }

    // iOS AO3ClientBudgetTests.hundredBackToBackStartsNeverExceedLimitInWindow
    @Test fun hundredBackToBackStartsNeverExceedLimitInWindow() {
        var keep = emptyList<Long>()
        val all = mutableListOf<Long>()
        repeat(100) {
            val plannedStart = all.lastOrNull()?.plus(600) ?: 0L
            val (start, kept) = AO3RequestCoordinator.budgetedStart(plannedStart, keep, 40, 60_000)
            assertTrue(start >= plannedStart)
            assertTrue(kept.size <= 40)
            all += start
            assertTrue(all.count { it > start - 60_000 && it <= start } <= 40)
            keep = kept
        }
        assertEquals(100, all.size)
        assertTrue(all[99] - all[0] >= 2 * 60_000)
    }

    // iOS AO3ClientBudgetTests.pacerMakesTheFortyFirstRequestInABurstWaitForTheWindow
    @Test fun coordinatorMakesTheFortyFirstRequestInABurstWaitForTheWindow() = runTest {
        val waits = BudgetRecordingDelay()
        val coordinator = AO3RequestCoordinator(AO3NetworkConfig(), BudgetClock(), waits, notice = {})
        repeat(42) { coordinator.coordinate { } }
        // Request 1 doesn't wait; requests 2..42 record 41 waits (cumulative under a frozen clock).
        assertEquals(41, waits.delays.size)
        assertEquals(39 * 600L, waits.delays[38])
        // Request 41 goes when the first start leaves the 60 s window, not at 40 * 0.6 = 24 s.
        assertEquals(60_000L, waits.delays[39])
        // Request 42 keeps the 0.6 s gap after the budget-pushed 41st start.
        assertEquals(60_600L, waits.delays[40])
        assertEquals(1, coordinator.budgetNoticeCount)
    }

    // iOS AO3ClientBudgetTests.concurrentPacerCallersClaimDistinctSlotsUnderBudget
    @Test fun concurrentCallersClaimDistinctSlotsUnderBudget() = runTest {
        val waits = BudgetRecordingDelay()
        val coordinator = AO3RequestCoordinator(AO3NetworkConfig(), BudgetClock(), waits, notice = {})
        List(45) { async { coordinator.coordinate { } } }.awaitAll()
        val offsets = listOf(0L) + waits.delays.sorted()
        assertEquals(45, offsets.size)
        for (index in 1 until offsets.size) assertTrue(offsets[index] - offsets[index - 1] >= 600)
        assertEquals(60_000L, offsets[40])
        assertEquals(62_400L, offsets[44])
        for (offset in offsets) assertTrue(offsets.count { it > offset - 60_000 && it <= offset } <= 40)
    }

    // iOS AO3ClientBudgetTests.cancelledWaitRollsBackSlotAndPreservesInWindowBudget
    @Test fun cancelledWaitRollsBackSlotAndPreservesInWindowBudget() = runTest {
        val clock = BudgetClock()
        var cancelWaits = false
        val waits = BudgetRecordingDelay { if (cancelWaits) throw CancellationException("left the screen") }
        val coordinator = AO3RequestCoordinator(AO3NetworkConfig(), clock, waits, notice = {})

        // Part 1: 20 real starts (0 ... 11.4 s); then 20 cancelled waits must not take budget or spacing.
        repeat(20) { coordinator.coordinate { } }
        cancelWaits = true
        var ran = false
        repeat(20) {
            try {
                coordinator.coordinate { ran = true }
            } catch (_: CancellationException) {
            }
        }
        assertFalse("a cancelled wait must not run its request", ran)
        cancelWaits = false
        waits.delays.clear()
        clock.now = 12_500
        coordinator.coordinate { }
        assertTrue("request 21 must not wait on cancelled starts", waits.delays.isEmpty())

        // Part 2: 40 real starts in [0, 23.9 s]; a 41st cancelled mid-budget-wait.
        repeat(19) { coordinator.coordinate { } }
        waits.delays.clear()
        clock.now = 25_000
        cancelWaits = true
        val cancelled = try {
            coordinator.coordinate { ran = true }
            false
        } catch (_: CancellationException) {
            true
        }
        assertTrue(cancelled)
        assertFalse(ran)
        assertEquals(35_000L, waits.delays.last())

        // At 26 s a real request still waits until 60 s (the first start was not forgotten),
        // and not 60.6 s (the cancelled 41st took no slot).
        cancelWaits = false
        waits.delays.clear()
        clock.now = 26_000
        coordinator.coordinate { }
        assertEquals(34_000L, waits.delays.last())
    }

    // iOS AO3ClientBudgetTests.maintenanceHoldDuringSleepRollsBackUnspentSlot
    @Test fun maintenanceHoldDuringWaitRollsBackUnspentSlot() = runTest {
        val clock = BudgetClock()
        var holdDuringWait = false
        lateinit var coordinator: AO3RequestCoordinator
        val waits = BudgetRecordingDelay { if (holdDuringWait) coordinator.holdForMaintenance() }
        coordinator = AO3RequestCoordinator(AO3NetworkConfig(), clock, waits, notice = {})

        repeat(39) { coordinator.coordinate { } } // 0 ... 22.8 s
        holdDuringWait = true
        var sent = false
        val held = try {
            coordinator.coordinate { sent = true }
            false
        } catch (_: AO3MaintenanceException) {
            true
        }
        assertTrue(held)
        assertFalse(sent)
        holdDuringWait = false

        // Pull to refresh lifts the hold for one probe at 24 s: the 40th real start, no budget wait.
        coordinator.liftMaintenanceHold()
        waits.delays.clear()
        clock.now = 24_000
        coordinator.coordinate { }
        assertTrue(waits.delays.isEmpty())

        // The 41st real start right after it still meets the budget (36 s to 60 s).
        coordinator.coordinate { }
        assertEquals(36_000L, waits.delays.last())
    }

    // iOS AO3ClientBudgetTests.budgetNoticeLogsOncePerWindowUnderSustainedTraffic
    @Test fun budgetNoticeLogsOncePerWindowUnderSustainedTraffic() = runTest {
        val clock = BudgetClock()
        val notices = mutableListOf<String>()
        val coordinator = AO3RequestCoordinator(AO3NetworkConfig(), clock, BudgetRecordingDelay(), notice = { notices += it })

        for (second in 0 until 40) {
            clock.now = second * 1_000L
            coordinator.coordinate { }
        }
        assertEquals(0, coordinator.budgetNoticeCount)

        clock.now = 40_000
        coordinator.coordinate { }
        assertEquals(1, coordinator.budgetNoticeCount)
        assertTrue(notices.single().startsWith("Pacer budget: 40 starts in 60s reached"))

        // Requests at 60 ... 98 s are each pushed a little, all in the same 60 s episode: no more notices.
        for (second in 60..98) {
            clock.now = second * 1_000L
            coordinator.coordinate { }
        }
        assertEquals(1, coordinator.budgetNoticeCount)

        clock.now = 100_000
        coordinator.coordinate { }
        assertEquals(2, coordinator.budgetNoticeCount)
    }

    @Test fun defaultBudgetIsFortyStartsInSixtySeconds() {
        assertEquals(40, AO3NetworkConfig().requestBudgetLimit)
        assertEquals(60_000L, AO3NetworkConfig().requestBudgetWindowMillis)
        assertEquals(600L, AO3NetworkConfig().minDelayBetweenRequestsMillis)
        assertEquals(3, AO3NetworkConfig().maxConcurrentRequests)
    }
}

private class BudgetClock(var now: Long = 0L) : AO3Clock {
    override fun nowMillis(): Long = now
}

/** Records each wait without moving the clock, so waits add up from one frozen instant (as iOS's tests). */
private class BudgetRecordingDelay(private val onWait: () -> Unit = {}) : AO3Delay {
    val delays = mutableListOf<Long>()
    override suspend fun delay(millis: Long) {
        delays += millis
        onWait()
    }
}
