package io.github.cidy02.kudos.testing

import androidx.compose.ui.test.IdlingResource
import androidx.room.RoomDatabase
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * TEST-FLAKES round 2: a test database's own Room executor, which the Compose test rule waits for.
 *
 * Without one, Room runs a test database's queries, transactions and invalidation refreshes on
 * `ArchTaskExecutor.getIOThreadExecutor()`: one pool of four threads for the whole test JVM, so
 * shared by every test class in a fork (100 classes), and the Compose rule's idling does not see
 * it. A screen's reload could still be running on that pool when `waitForIdle()` returned, a tap
 * then reached a form that was still busy, and a test's `@After` closed the database under a read
 * the screen had started ("connection pool has been closed"); a wall-clock wait for such work
 * also depended on how busy the shared pool was with earlier classes' work.
 *
 * Registered with `compose.registerIdlingResource`, this executor makes `waitForIdle()` (and so
 * every finder, action and `waitUntil` check) wait until no Room task is queued or running. It
 * does not make Room synchronous: the work still runs on other threads, as on a phone.
 */
internal class IdlingRoomExecutor(threads: Int = 4) : Executor, IdlingResource {
    private val pending = AtomicInteger(0)
    private val pool: ExecutorService = Executors.newFixedThreadPool(threads) { task ->
        Thread(task, "test-room").apply { isDaemon = true }
    }

    override fun execute(command: Runnable) {
        pending.incrementAndGet()
        try {
            pool.execute {
                try {
                    command.run()
                } finally {
                    pending.decrementAndGet()
                }
            }
        } catch (rejected: RejectedExecutionException) {
            pending.decrementAndGet()
            throw rejected
        }
    }

    override val isIdleNow: Boolean get() = pending.get() == 0

    override fun getDiagnosticMessageIfBusy(): String? =
        pending.get().takeIf { it > 0 }?.let { "$it Room task(s) of the test database queued or running" }

    /** After the database is closed. Lets a task already running finish; takes no new ones. */
    fun shutdown() {
        pool.shutdown()
        pool.awaitTermination(5, TimeUnit.SECONDS)
    }
}

/** Runs the database's queries and transactions on [executor] instead of the JVM-wide pool. */
internal fun <T : RoomDatabase> RoomDatabase.Builder<T>.onExecutor(executor: IdlingRoomExecutor): RoomDatabase.Builder<T> =
    setQueryExecutor(executor).setTransactionExecutor(executor)
