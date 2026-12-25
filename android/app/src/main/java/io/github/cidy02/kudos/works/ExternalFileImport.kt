package io.github.cidy02.kudos.works

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import java.time.Instant
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * The window (one composed `KudosApp`, one `MainActivity` instance) that a screen belongs to, so
 * a file picked with the in-app picker is shown in that window ([ExternalFileImport.offer]).
 * Null outside `KudosApp`: the file then goes to any started window.
 */
val LocalImportWindow = androidx.compose.runtime.staticCompositionLocalOf<Any?> { null }

/**
 * Keeps [window]'s place in [ExternalFileImport] for as long as this composition lives: it joins
 * when composed, leaves when disposed, and is marked started or not from the lifecycle of the
 * hosting activity (`ON_START` / `ON_STOP`).
 *
 * Fix round 3 (review N5): the flag follows the lifecycle itself, not recomposed lifecycle state.
 * Compose pauses a window's recomposer while its activity is stopped, so an effect keyed on
 * `currentStateAsState()` never ran on `ON_STOP`, and a window sent to the background stayed
 * "started" for good. A lifecycle observer is called on the event itself.
 */
@androidx.compose.runtime.Composable
fun TrackImportWindow(window: Any) {
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    androidx.compose.runtime.DisposableEffect(window) {
        ExternalFileImport.join(window)
        // A screen that goes away mid-pass (its coroutines are cancelled with it) lets go of its
        // files, and a file picked in it goes to any window.
        onDispose { ExternalFileImport.leave(window) }
    }
    androidx.compose.runtime.DisposableEffect(window, lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            ExternalFileImport.setStarted(
                window, event.targetState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
            )
        }
        // addObserver replays the events up to the current state, so the flag is set at once.
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            ExternalFileImport.setStarted(window, false)
        }
    }
}

/**
 * "Open with Kudos" / "Share to Kudos" handling (iOS `ExternalFileImport`).
 *
 * `MainActivity`'s manifest entry advertises `ACTION_VIEW`/`ACTION_SEND` for the
 * mime types Kudos can import; this is the other half — without it the Activity
 * launches and the incoming file is silently dropped.
 *
 * Process-scoped rather than Activity-scoped on purpose. `MainActivity` has the standard launch
 * mode, so "Open with" from another app usually starts a new instance in that app's task (its
 * `onCreate` offers the file); `onNewIntent` fires only when an instance is reused. Several
 * instances ("windows" here) can be alive at once, so the queue and each window's progress text
 * live here.
 *
 * Each window runs its own pass: it takes what it may from the queue ([take]), checks it, asks
 * for the download dates, imports and shows the result, then lets go ([release]). A pass left
 * open in a window the person has moved away from blocks no other window (fix round 2, review
 * N2). Two guarantees hold across windows:
 *  - Imports into the library run one at a time for the whole process ([exclusive]), so no two
 *    passes ever import at once, the same file or not, and a second import of a file finds the
 *    first and reports "Already in Your Library" rather than adding a second work. Reads from
 *    another app's provider (checking, reading a confirmed file) run outside it, so a provider
 *    that stalls stops only its own window's pass (fix round 3, review N6).
 *  - A file already on screen in a started window is not taken again by another (it joins the
 *    pass shown there); a file held by a window that is not started (its activity is stopped,
 *    [TrackImportWindow]) is kept in the queue and shown in the window the person is in.
 *
 * A file the person picks with the in-app picker (Settings > Import, Library > Import Files) is
 * offered with the picking window ([LocalImportWindow]) and only that window takes it, so it is
 * shown where it was picked. Files from another app's intent go to whichever started window is
 * free. Nothing here survives process death: a file still queued or awaiting its confirmation
 * then is dropped without a message (only the result sheet is restored, by `KudosApp`).
 */
object ExternalFileImport {

    /** One queued file and, for an in-app pick, the window it was picked in (null: another app). */
    private data class Offer(val uri: Uri, val window: Any?)

    /** A live window: whether it is started (on screen), and the files its current pass holds. */
    private class Window(var started: Boolean = false, var claims: Set<Uri> = emptySet())

    private val lock = Any()
    private var queue: List<Offer> = emptyList()
    private val windows = HashMap<Any, Window>()
    private val _pending = MutableStateFlow<List<Uri>>(emptyList())
    private val _changes = MutableStateFlow(0)

    /** URIs waiting to be imported, from another app or the in-app picker. */
    val pending: StateFlow<List<Uri>> = _pending.asStateFlow()

    /**
     * Changes whenever a window starts, stops, lets go of its pass or goes away, any of which can
     * let a free window take a queued file; `KudosApp` keys its intake on it with [pending].
     */
    val changes: StateFlow<Int> = _changes.asStateFlow()

    /**
     * Extracts any importable URIs from [intent] and queues them.
     *
     * The URIs come from another app and are untrusted: they are only ever read,
     * and document preparation checks size/format before the importer validates
     * the EPUB and writes anything to the library.
     */
    fun offer(context: Context, intent: Intent?) {
        offer(extractUris(context, intent ?: return))
    }

    /**
     * Queues files for the same confirmation and import. [window] is the window whose in-app
     * picker chose them (Settings > Import, Library > Import Files), which then takes them; null
     * for another app's intent.
     *
     * A file offered again before it is taken is queued once (two quick "Open with" taps, or a
     * share that lists it twice). One a started window's pass holds is on screen there and is not
     * queued again. One held by a window that is not started is kept (fix round 2, review N2;
     * round 3, N5: "started" follows the activity's lifecycle), so it is shown in the window the
     * person is in, and the importer's identity check under [exclusive] keeps it to one work.
     */
    fun offer(uris: List<Uri>, window: Any? = null): Unit = synchronized(lock) {
        var next = queue
        for (uri in uris.distinct()) {
            val queued = next.indexOfFirst { it.uri == uri }
            if (queued >= 0) {
                // A pick of a file another app offered moves it to the picking window.
                if (window != null && next[queued].window == null) {
                    next = next.toMutableList().also { it[queued] = Offer(uri, window) }
                }
                continue
            }
            if (shownElsewhere(uri, window)) continue
            next = next + Offer(uri, window)
        }
        setQueue(next)
    }

    /** Whether a started window other than [window] holds [uri] in its pass (it is on screen there). */
    private fun shownElsewhere(uri: Uri, window: Any?): Boolean =
        windows.any { (owner, state) -> owner !== window && state.started && uri in state.claims }

    private fun setQueue(next: List<Offer>) {
        if (next == queue) return
        queue = next
        _pending.value = next.map { it.uri }
    }

    private fun changed() {
        _changes.value = _changes.value + 1
    }

    /** A window joins when it is composed; until then a file picked in it is anyone's. */
    fun join(window: Any): Unit = synchronized(lock) {
        windows.getOrPut(window) { Window() }
    }

    /**
     * Whether [window] is started (on screen); only a started window takes files. [TrackImportWindow]
     * calls it from the window's lifecycle. A window that has not joined, or has left, is ignored,
     * so a late call never brings back a window that went away.
     */
    fun setStarted(window: Any, started: Boolean): Unit = synchronized(lock) {
        val state = windows[window] ?: return
        if (state.started != started) {
            state.started = started
            changed()
        }
    }

    /**
     * Takes the files [window] may run as its own pass and holds them until [release], or returns
     * null when there are none, the window is not started or its last pass is still held. A
     * window takes its own picks and every file from another app; a file another started window
     * holds is dropped as a duplicate, since that window shows it.
     */
    fun take(window: Any): List<Uri>? = synchronized(lock) {
        val state = windows[window] ?: return null
        if (!state.started || state.claims.isNotEmpty()) return null
        val mine = queue.filter { offer ->
            val picked = offer.window
            picked == null || picked === window || !windows.containsKey(picked)
        }
        if (mine.isEmpty()) return null
        setQueue(queue - mine.toSet())
        val uris = mine.map { it.uri }.filterNot { shownElsewhere(it, window) }
        if (uris.isEmpty()) return null
        state.claims = uris.toSet()
        uris
    }

    /** [window]'s pass is over (its result closed, or cancelled): its files may be opened again. */
    fun release(window: Any): Unit = synchronized(lock) {
        val state = windows[window] ?: return
        if (state.claims.isNotEmpty()) {
            state.claims = emptySet()
            changed()
        }
    }

    /**
     * [window] went away: its pass is over, a file picked in it may go to any window, and its
     * progress text is cleared (a read it left blocked may still be running).
     */
    fun leave(window: Any): Unit = synchronized(lock) {
        setProgress(window, null)
        if (windows.remove(window) != null) changed()
    }

    private val work = Mutex()

    /**
     * Runs [block], one window's import of one file into the library (the importer's identity
     * check and its write), while no other window imports. A second import of the same file then
     * finds the first and reports "Already in Your Library".
     *
     * Fix round 3 (review N6): hold it for nothing that reads another app's provider. Those reads
     * have no time bound, so a provider that stalls inside the lock would stop every import in
     * the process. Checking (`prepareDocumentImports`) and reading a confirmed file
     * (`readPickedDocument`) run outside it.
     */
    suspend fun <T> exclusive(block: suspend () -> T): T = work.withLock { block() }

    /**
     * Whether `onCreate` should offer its launch intent (SHELL-13). Not on a restore: the same
     * intent comes back and the file was offered a second time. Not on a relaunch from Recents
     * either: Android hands back the intent that first opened the task, so a file imported days
     * ago would be offered again (and its read permission has usually lapsed).
     */
    fun offersLaunchIntent(intent: Intent?, restoring: Boolean): Boolean =
        !restoring && intent != null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0

    private val _progress = MutableStateFlow<String?>(null)
    private val _windowProgress = MutableStateFlow<Map<Any, String>>(emptyMap())

    /**
     * What an import is doing, or null when idle (iOS `workFileImporter`'s `isImporting` and
     * `progressText`): "Checking download dates…", "Checking 2 of 5…", "Importing 2 of 5…". The
     * latest text of any window; a screen inside a window reads [progressFor] instead.
     */
    val progress: StateFlow<String?> = _progress.asStateFlow()

    /** Each window's own progress text (fix round 3, review N6); see [progressFor]. */
    val windowProgress: StateFlow<Map<Any, String>> = _windowProgress.asStateFlow()

    /**
     * The progress text Library's empty state shows on its Import Files button in [window]: that
     * window's own, so a pass that stalls or waits in another window neither shows nor disables
     * anything here. Outside a window (null), the latest text of any window, [progress].
     */
    fun progressFor(window: Any?, all: Map<Any, String>, latest: String?): String? =
        if (window == null) latest else all[window]

    /** Sets [window]'s progress text, null when its step is over. */
    fun reportProgress(window: Any, text: String?): Unit = synchronized(lock) { setProgress(window, text) }

    /** Progress text with no window (tests and screens outside a window). */
    fun reportProgress(text: String?) = reportProgress(this, text)

    private fun setProgress(window: Any, text: String?) {
        val current = _windowProgress.value
        if (current[window] == text) return
        // Re-inserted last, so the latest writer's text is the one [progress] shows.
        val next = LinkedHashMap(current).apply { remove(window); if (text != null) put(window, text) }
        _windowProgress.value = next
        _progress.value = next.values.lastOrNull()
    }

    /** iOS copy for the checking step: "Checking 2 of 5…". */
    fun checkingProgress(index: Int, count: Int): String = "Checking ${index + 1} of $count…"

    /** iOS copy for the import step: "Importing 2 of 5…". */
    fun importingProgress(index: Int, count: Int): String = "Importing ${index + 1} of $count…"

    const val CHECKING_DOWNLOAD_DATES = "Checking download dates…"

    /** Takes every queued URI and clears the queue without starting a pass (tests; KudosApp uses [take]). */
    fun consume(): List<Uri> = synchronized(lock) {
        val current = queue.map { it.uri }
        setQueue(emptyList())
        current
    }

    /** Tests only: forget every window and file, as a fresh process would. */
    internal fun resetForTest(): Unit = synchronized(lock) {
        setQueue(emptyList())
        windows.clear()
        _changes.value = 0
        _windowProgress.value = emptyMap()
        _progress.value = null
    }

    /**
     * The URIs of [intent] that Kudos may read (SHELL-13 fix round 1, review P2-1).
     *
     * `content:` only. A `file:` path is opened with Kudos's own identity, and `MainActivity` is
     * exported, so any installed app could name a file inside Kudos's private folder with an
     * explicit intent; Kudos holds no storage permission, so a real `file:` share would not open
     * anyway. A `content:` URI served by one of Kudos's own providers (its FileProvider, the undo
     * copies' document provider, or any other authority Kudos declares) is refused for the same
     * reason: Kudos never imports or restores from itself through another app's intent. A web
     * address is never read here either.
     */
    internal fun extractUris(context: Context, intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_VIEW -> listOfNotNull(intent.data)
        Intent.ACTION_SEND -> listOfNotNull(intent.streamExtra())
        Intent.ACTION_SEND_MULTIPLE -> intent.streamExtras()
        else -> emptyList()
    }.filter { uri ->
        uri.scheme?.lowercase() == android.content.ContentResolver.SCHEME_CONTENT && !isKudosOwnProvider(context, uri)
    }

    /**
     * Whether [uri] names a provider of Kudos's own. Every authority Kudos declares starts with its
     * application id, so that prefix is refused outright (an app that names an authority after
     * Kudos is refused too, which only fails closed); any other authority that the package manager
     * resolves to Kudos is refused as well. A cross-user prefix (`content://0@authority/...`) is
     * stripped first, as `ContentResolver` does. A URI with no authority is refused.
     *
     * Fix round 2 (review N1): the check reads the decoded authority, because that is the string
     * `ContentResolver` resolves; `content://io%2Egithub%2E…` or a `%40` user prefix would
     * otherwise pass the check and still open Kudos's own provider. An authority that does not
     * decode cleanly (a broken escape, bytes that are not UTF-8, a `%` left after decoding, or any
     * character no provider authority uses) is refused too, which only fails closed.
     */
    internal fun isKudosOwnProvider(context: Context, uri: Uri): Boolean {
        val decoded = uri.authority?.takeIf { it.isNotEmpty() } ?: return true
        if (!decoded.all { it.isCleanAuthorityChar() }) return true
        val authority = decoded.substringAfterLast('@').substringBefore(':').trimEnd('.').lowercase()
            .takeIf { it.isNotEmpty() } ?: return true
        val ownPackage = context.packageName.lowercase()
        if (authority == ownPackage || authority.startsWith("$ownPackage.")) return true
        val provider = runCatching {
            context.packageManager.resolveContentProvider(authority, 0)
        }.getOrNull()
        return provider?.packageName == context.packageName
    }

    /** ASCII letters, digits and `.`, `_`, `-`, plus the user prefix's `@` and a port's `:`. */
    private fun Char.isCleanAuthorityChar(): Boolean =
        this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9' || this == '.' || this == '_' ||
            this == '-' || this == '@' || this == ':'

    @Suppress("DEPRECATION")
    private fun Intent.streamExtra(): Uri? =
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    @Suppress("DEPRECATION")
    private fun Intent.streamExtras(): List<Uri> =
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }

    /**
     * SAF display name for [uri], falling back to the last path segment.
     * Shared with Settings' own EPUB picker so both paths name files the same way.
     */
    fun displayNameFor(context: Context, uri: Uri): String? {
        val fromResolver = runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        }.getOrNull()
        return fromResolver?.takeIf { it.isNotBlank() } ?: uri.lastPathSegment
    }

    /** A missing provider size is allowed, but every read still has a streaming bound. */
    fun sizeFor(context: Context, uri: Uri): Long? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            val index = cursor.getColumnIndex(OpenableColumns.SIZE)
            if (index < 0 || cursor.isNull(index)) null else cursor.getLong(index).takeIf { it >= 0 }
        }
    }.getOrNull()

    /** SAF usually exposes modification time but not creation time. */
    fun lastModifiedFor(context: Context, uri: Uri): Instant? = runCatching {
        context.contentResolver.query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED),
            null,
            null,
            null
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            if (index < 0 || cursor.isNull(index)) return@use null
            cursor.getLong(index).takeIf { it > 0 }?.let(Instant::ofEpochMilli)
        }
    }.getOrNull()
}
