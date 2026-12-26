package io.github.cidy02.kudos.network.ao3

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit

class AO3MaintenanceException : RuntimeException("AO3 is down for maintenance.")

class AO3RequestCoordinator(
    private val config: AO3NetworkConfig = AO3NetworkConfig(),
    private val clock: AO3Clock = SystemAO3Clock,
    private val delay: AO3Delay = CoroutineAO3Delay,
    /** Where pacer notices go; a seam so plain JVM tests need no Android log. */
    private val notice: (String) -> Unit = { message ->
        runCatching { android.util.Log.i("AO3RequestCoordinator", message) }
    },
    /** Read-only side table for a screen's "Waiting on AO3…" line (iOS `AO3PacingWaitHub`). */
    private val pacingWait: AO3PacingWaitHub = AO3PacingWaitHub.shared
) {
    private val semaphore = Semaphore(config.maxConcurrentRequests)
    private val spacingMutex = Mutex()
    private var hasStartedRequest = false
    private var nextRequestStartMillis = 0L

    /**
     * Request starts still inside the rolling budget window. Only real starts are kept:
     * a wait that is cancelled or stopped by a maintenance hold throws before its start
     * is added. That is iOS's reservation rollback in this design, where the wait runs
     * under [spacingMutex] so no other caller can take the slot meanwhile.
     */
    private val recentStarts = ArrayDeque<Long>()
    private var lastBudgetNoticeMillis: Long? = null

    /** Test seam (iOS `budgetNoticeCount`): budget-wait notices emitted. */
    var budgetNoticeCount: Int = 0
        private set

    private val updateCheckMutex = Mutex()
    private var hasStartedUpdateCheck = false
    private var nextUpdateCheckStartMillis = 0L

    companion object {
        const val MAINTENANCE_HOLD_MILLIS: Long = 60_000L

        /**
         * Apple `AO3Client.budgetedStart`. [recentStarts] are earlier request starts (any
         * order, may include old ones); [plannedStart] is when the next request would start
         * under the 0.6 s rule. Returns the start that also respects "at most [limit] starts
         * in any [window] millis", and the starts to keep (only those newer than
         * `start - window`, plus the start itself, oldest first).
         */
        fun budgetedStart(
            plannedStart: Long,
            recentStarts: List<Long>,
            limit: Int,
            window: Long
        ): Pair<Long, List<Long>> {
            // Budget off: no crash, just the planned time and a sorted list.
            if (limit <= 0 || window <= 0) return plannedStart to recentStarts.sorted()

            val sorted = recentStarts.sorted()
            // A start counts while it is strictly newer than `plannedStart - window`.
            val countFrom = plannedStart - window
            val counting = sorted.filter { it > countFrom }

            var start = plannedStart
            // At `limit` starts in the window already: wait for the oldest counting one to leave it.
            if (counting.size >= limit) {
                val pushed = counting[counting.size - limit] + window
                if (pushed > start) start = pushed
            }

            val keepFrom = start - window
            val keep = (sorted.filter { it > keepFrom } + start).sorted()
            return start to keep
        }
    }

    @Volatile
    private var maintenanceHoldUntilMillis: Long = 0L

    fun holdForMaintenance(durationMillis: Long = MAINTENANCE_HOLD_MILLIS) {
        maintenanceHoldUntilMillis = clock.nowMillis() + durationMillis
    }

    fun liftMaintenanceHold() {
        maintenanceHoldUntilMillis = 0L
    }

    fun isHeldForMaintenance(): Boolean {
        return clock.nowMillis() < maintenanceHoldUntilMillis
    }

    private fun throwIfHeldForMaintenance() {
        if (isHeldForMaintenance()) {
            throw AO3MaintenanceException()
        }
    }

    suspend fun <T> coordinate(operation: suspend () -> T): T {
        // Before the slot claim: a held request books no pacer time or concurrency slot.
        throwIfHeldForMaintenance()
        return semaphore.withPermit {
            awaitSpacingTurn()
            operation()
        }
    }

    /**
     * Apple `AO3Client.paceUpdateCheck()`: Home's update-check reads start at least
     * [AO3NetworkConfig.updateCheckSpacingMillis] apart. Called before [coordinate], as
     * iOS calls it before `pace()`: the other order would claim a 0.6 s slot and then
     * sleep past it. Cancellable; a maintenance hold stops it before and after the wait.
     */
    suspend fun awaitUpdateCheckTurn() {
        throwIfHeldForMaintenance()
        updateCheckMutex.withLock {
            val now = clock.nowMillis()
            val waitMillis = if (hasStartedUpdateCheck) (nextUpdateCheckStartMillis - now).coerceAtLeast(0) else 0
            if (waitMillis > 0) delay.delay(waitMillis)
            throwIfHeldForMaintenance()
            val start = maxOf(now + waitMillis, clock.nowMillis())
            hasStartedUpdateCheck = true
            nextUpdateCheckStartMillis = start + config.updateCheckSpacingMillis
        }
    }

    private suspend fun awaitSpacingTurn() {
        // WORK-16 (iOS T-SKEL): which screen, if any, waits here. Read only; the wait is unchanged.
        val context = currentCoroutineContext()
        val token = context[AO3PacingWaitScope]?.token
        val fetchKey = context[AO3PacingFetchKey]?.fetch
        val scoped = token != null || fetchKey != null
        // Queued behind the request that holds the spacing turn is waiting on the pacer too: iOS
        // books each reservation at once and sleeps through all of them, so its line is lit then.
        if (!spacingMutex.tryLock()) {
            if (scoped) pacingWait.beginWait(token, fetchKey)
            try {
                spacingMutex.lock()
            } finally {
                if (scoped) pacingWait.endWait(token, fetchKey)
            }
        }
        try {
            spacingTurnLocked(token, fetchKey, scoped)
        } finally {
            spacingMutex.unlock()
        }
    }

    private suspend fun spacingTurnLocked(token: Long?, fetchKey: Any?, scoped: Boolean) {
        val now = clock.nowMillis()
        val window = config.requestBudgetWindowMillis
        recentStarts.removeAll { it <= now - window }

        val plannedStart = if (hasStartedRequest) maxOf(now, nextRequestStartMillis) else now
        val budgetStart = budgetedStart(plannedStart, recentStarts, config.requestBudgetLimit, window).first
        val waitMillis = budgetStart - now
        if (budgetStart > plannedStart) {
            // Once per window, as iOS: sustained traffic must not log every request.
            val last = lastBudgetNoticeMillis
            if (last == null || now - last >= window) {
                lastBudgetNoticeMillis = now
                budgetNoticeCount += 1
                notice(
                    "Pacer budget: ${config.requestBudgetLimit} starts in ${window / 1000}s reached, " +
                        "waiting ${waitMillis / 1000.0}s"
                )
            }
        } else if (waitMillis > 5_000) {
            notice("Pacer backlog: waiting ${waitMillis / 1000.0}s")
        }
        if (waitMillis > 0) {
            if (scoped) pacingWait.beginWait(token, fetchKey)
            try {
                delay.delay(waitMillis)
            } finally {
                if (scoped) pacingWait.endWait(token, fetchKey)
            }
        }
        // A request that waited here must not go out after another one met the maintenance page meanwhile.
        throwIfHeldForMaintenance()
        val actualStart = maxOf(budgetStart, clock.nowMillis())
        recentStarts.addLast(actualStart)
        hasStartedRequest = true
        nextRequestStartMillis = actualStart + config.minDelayBetweenRequestsMillis
    }
}
