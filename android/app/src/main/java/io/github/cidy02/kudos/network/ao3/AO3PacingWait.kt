package io.github.cidy02.kudos.network.ao3

import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.withContext

// iOS Services/AO3PacingWait.swift (T-SKEL 49935f66): a read-only "is this screen's request
// waiting its turn in the pacer?" signal for Work Detail's "Waiting on AO3…" line.
//
// The flag is a side table. The pacer claims its slot and waits exactly as long as it did before;
// nothing here retries, backs off, reads a 429 or changes any spacing (docs/AO3_NETWORKING_POLICY.md).
// A request that no screen scoped (every background fetch) carries no token, so it lights nothing.

/** The token of the screen that started this coroutine (iOS `AO3PacingWaitScope.tokenID`). */
class AO3PacingWaitScope(val token: Long) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<AO3PacingWaitScope>
}

/**
 * The coalescer key of the fetch running in this coroutine (iOS `AO3PacingFetchKey`). Set inside
 * the shared fetch, which runs in the coalescer's own scope: no caller's token reaches it, so
 * every scoped caller watches this key instead, the first one included.
 */
class AO3PacingFetchKey(val fetch: Any) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<AO3PacingFetchKey>
}

/**
 * Hold counts the pacer writes and a screen reads on its own tick (iOS `AO3PacingWaitHub`).
 *
 * iOS hands holds out to joiners when a sleep starts and takes them back when it ends; this keeps
 * the same answer by deriving it instead: a token is waiting while a wait scoped to it is in
 * progress, or while it watches a fetch whose own wait is in progress. A screen that joins or
 * leaves mid-wait therefore lights or goes dark at once, and nothing is released twice.
 */
class AO3PacingWaitHub {
    private val lock = Any()
    private val nextId = AtomicLong(0)
    private val tokenWaits = mutableMapOf<Long, Int>()
    private val keyWaits = mutableMapOf<Any, Int>()
    private val watchers = mutableMapOf<Any, MutableMap<Long, Int>>()

    fun allocate(): Long = nextId.incrementAndGet()

    /** One pacer wait begins for [token] (null: unscoped) inside the fetch [key] (null: none). */
    fun beginWait(token: Long?, key: Any?) {
        synchronized(lock) {
            if (token != null) tokenWaits[token] = (tokenWaits[token] ?: 0) + 1
            if (key != null) keyWaits[key] = (keyWaits[key] ?: 0) + 1
        }
    }

    fun endWait(token: Long?, key: Any?) {
        synchronized(lock) {
            if (token != null) decrement(tokenWaits, token)
            if (key != null) decrement(keyWaits, key)
        }
    }

    /** [token] is waiting on the fetch [key], which it started or joined. */
    fun watch(key: Any, token: Long) {
        synchronized(lock) {
            val tokens = watchers.getOrPut(key) { mutableMapOf() }
            tokens[token] = (tokens[token] ?: 0) + 1
        }
    }

    fun unwatch(key: Any, token: Long) {
        synchronized(lock) {
            val tokens = watchers[key] ?: return
            decrement(tokens, token)
            if (tokens.isEmpty()) watchers.remove(key)
        }
    }

    fun isWaiting(token: Long): Boolean {
        synchronized(lock) {
            if ((tokenWaits[token] ?: 0) > 0) return true
            return watchers.any { (key, tokens) -> token in tokens && (keyWaits[key] ?: 0) > 0 }
        }
    }

    private fun <K> decrement(map: MutableMap<K, Int>, key: K) {
        val next = (map[key] ?: 1) - 1
        if (next <= 0) map.remove(key) else map[key] = next
    }

    companion object {
        val shared = AO3PacingWaitHub()
    }
}

/**
 * One screen's in-flight read (iOS `AO3PacingWaitToken`). [isWaiting] is true only while a
 * request scoped to this token waits its turn in [AO3RequestCoordinator]'s spacing.
 */
class AO3PacingWaitToken(private val hub: AO3PacingWaitHub = AO3PacingWaitHub.shared) {
    val id: Long = hub.allocate()

    @Volatile
    var isWaiting: Boolean = false
        private set

    /** Copies the hub into [isWaiting]. The screen's handoff clock calls this; the pacer never pushes. */
    fun refresh(): Boolean {
        isWaiting = hub.isWaiting(id)
        return isWaiting
    }

    /** Binds [operation] and the AO3 reads it awaits to this token. */
    suspend fun <T> scoped(operation: suspend () -> T): T = withContext(AO3PacingWaitScope(id)) { operation() }
}
