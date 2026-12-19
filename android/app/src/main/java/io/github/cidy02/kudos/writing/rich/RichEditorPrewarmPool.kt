package io.github.cidy02.kudos.writing.rich

import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.os.SystemClock
import android.util.Log

/**
 * Holds at most one hidden pre-warmed Rich Text WebView while the writer is on the Writing screens
 * (docs/WRITING_EDITOR_ARCHITECTURE.md §9.3, §10.3 N10). The Android half of iOS
 * `Features/Writing/RichEditorPrewarmPool.swift`.
 *
 * - **Pre-warm:** when a Writing screen appears and the Rich Text flag is on, one hidden host is built and starts
 *   loading the bundled page.
 * - **Reuse:** the field editor claims the warm host, so opening Rich Text pays no page load.
 * - **W4:** a memory warning (`onTrimMemory` ≥ `TRIM_MEMORY_RUNNING_LOW`, or `onLowMemory`) drops the hidden host and
 *   starts a 60 s cooldown before pre-warming again.
 *
 * Main-thread confined. A warm host is built on the application context; [RichEditorHost.attachContext] points it at
 * the screen that shows it.
 */
class RichEditorPrewarmPool(
    private val clock: () -> Long = SystemClock::uptimeMillis,
    private val makeHost: (Int) -> RichEditorPrewarmableHost,
) {
    /** The unclaimed hidden warm host waiting for the next editor open. */
    var warmHost: RichEditorPrewarmableHost? = null
        private set
    var reuseCount = 0
        private set
    var memoryWarningDropCount = 0
        private set
    var lastMemoryWarningAt: Long? = null
        private set

    /** Told when the warm slot changes, so the hidden mount can follow it. */
    var onWarmHostChanged: (() -> Unit)? = null

    val hasWarmHost: Boolean get() = warmHost != null

    val isWithinMemoryWarningCooldown: Boolean get() {
        val warning = lastMemoryWarningAt ?: return false
        return clock() < warning + MEMORY_WARNING_COOLDOWN_MILLIS
    }

    /** Ensures at most one hidden host is loading, with [backgroundColor]. Flag off drops any warm host. */
    fun prewarmIfNeeded(backgroundColor: Int, isFeatureEnabled: Boolean) {
        if (!isFeatureEnabled) {
            dropWarmHost()
            return
        }
        if (isWithinMemoryWarningCooldown) return
        warmHost?.let { existing ->
            existing.applyNativeBackgroundColor(backgroundColor)
            existing.startLoadingIfNeeded()
            return
        }
        val host = makeHost(backgroundColor)
        host.startLoadingIfNeeded()
        warmHost = host
        onWarmHostChanged?.invoke()
    }

    /** Claims the warm host if there is one, otherwise builds a fresh one. */
    fun takeOrCreateHost(backgroundColor: Int): RichEditorPrewarmableHost {
        warmHost?.let { existing ->
            warmHost = null
            existing.applyNativeBackgroundColor(backgroundColor)
            reuseCount += 1
            onWarmHostChanged?.invoke()
            return existing
        }
        return makeHost(backgroundColor)
    }

    /** W4: drops the idle hidden WebView and starts the 60 s cooldown. */
    fun handleMemoryWarning() {
        lastMemoryWarningAt = clock()
        if (warmHost != null) {
            dropWarmHost()
            memoryWarningDropCount += 1
            runCatching { Log.i("KudosRichEditor", "Dropped pre-warmed Rich Text WebView on memory warning") }
        }
    }

    /** Tears down and clears the idle warm host without a cooldown. */
    fun dropWarmHost() {
        val existing = warmHost ?: return
        warmHost = null
        existing.teardown()
        onWarmHostChanged?.invoke()
    }

    companion object {
        const val MEMORY_WARNING_COOLDOWN_MILLIS = 60_000L

        @Volatile private var shared: RichEditorPrewarmPool? = null

        /** The app's one pool (iOS `RichEditorPrewarmPool.shared`), watching the app's memory callbacks. */
        fun shared(context: Context): RichEditorPrewarmPool = shared ?: synchronized(this) {
            shared ?: run {
                val application = context.applicationContext
                val pool = RichEditorPrewarmPool { color -> RichEditorHost(application, color) }
                application.registerComponentCallbacks(object : ComponentCallbacks2 {
                    override fun onConfigurationChanged(newConfig: Configuration) = Unit
                    override fun onLowMemory() = pool.handleMemoryWarning()
                    override fun onTrimMemory(level: Int) {
                        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) pool.handleMemoryWarning()
                    }
                })
                pool.also { shared = it }
            }
        }
    }
}
