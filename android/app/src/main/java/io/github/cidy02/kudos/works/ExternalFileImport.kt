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

/**
 * "Open with Kudos" / "Share to Kudos" handling (iOS `ExternalFileImport`).
 *
 * `MainActivity`'s manifest entry advertises `ACTION_VIEW`/`ACTION_SEND` for the
 * mime types Kudos can import; this is the other half — without it the Activity
 * launches and the incoming file is silently dropped.
 *
 * Process-scoped rather than Activity-scoped on purpose: the Activity is not
 * recreated on configuration change (see `android:configChanges`), and a shared
 * flow lets Compose pick the file up whenever it next composes, including when
 * the app was already running and only `onNewIntent` fired.
 */
object ExternalFileImport {

    private val _pending = MutableStateFlow<List<Uri>>(emptyList())

    /** URIs handed to us by another app, waiting to be imported. */
    val pending: StateFlow<List<Uri>> = _pending.asStateFlow()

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

    /** Queues picked files (Settings > Import) for the same confirmation and import. */
    fun offer(uris: List<Uri>) {
        // SHELL-13: one file offered twice before it is taken (two quick "Open with" taps, or a
        // share that lists it twice) is checked and imported once.
        val fresh = uris.distinct().filterNot { it in _pending.value }
        if (fresh.isNotEmpty()) {
            _pending.value = _pending.value + fresh
        }
    }

    /**
     * Whether `onCreate` should offer its launch intent (SHELL-13). Not on a restore: the same
     * intent comes back and the file was offered a second time. Not on a relaunch from Recents
     * either: Android hands back the intent that first opened the task, so a file imported days
     * ago would be offered again (and its read permission has usually lapsed).
     */
    fun offersLaunchIntent(intent: Intent?, restoring: Boolean): Boolean =
        !restoring && intent != null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0

    private val _progress = MutableStateFlow<String?>(null)

    /**
     * What the shared import is doing, or null when idle (iOS `workFileImporter`'s
     * `isImporting` and `progressText`): "Checking download dates…", "Checking 2 of 5…",
     * "Importing 2 of 5…". Library's empty state shows it on its Import Files button.
     */
    val progress: StateFlow<String?> = _progress.asStateFlow()

    fun reportProgress(text: String?) {
        _progress.value = text
    }

    /** iOS copy for the checking step: "Checking 2 of 5…". */
    fun checkingProgress(index: Int, count: Int): String = "Checking ${index + 1} of $count…"

    /** iOS copy for the import step: "Importing 2 of 5…". */
    fun importingProgress(index: Int, count: Int): String = "Importing ${index + 1} of $count…"

    const val CHECKING_DOWNLOAD_DATES = "Checking download dates…"

    /** Takes the queued URIs and clears the queue, so one file imports once. */
    fun consume(): List<Uri> {
        val current = _pending.value
        if (current.isNotEmpty()) _pending.value = emptyList()
        return current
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
     */
    internal fun isKudosOwnProvider(context: Context, uri: Uri): Boolean {
        val authority = uri.encodedAuthority?.substringAfterLast('@')?.substringBefore(':')?.lowercase()
            ?.takeIf { it.isNotEmpty() } ?: return true
        val ownPackage = context.packageName.lowercase()
        if (authority == ownPackage || authority.startsWith("$ownPackage.")) return true
        val provider = runCatching {
            context.packageManager.resolveContentProvider(authority, 0)
        }.getOrNull()
        return provider?.packageName == context.packageName
    }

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
