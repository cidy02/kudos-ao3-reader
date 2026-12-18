package io.github.cidy02.kudos.library

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import io.github.cidy02.kudos.core.model.CoverArtResolution
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.ui.components.GeneratedCoverBitmap
import io.github.cidy02.kudos.ui.components.LocalUseEmbeddedCoverArt
import io.github.cidy02.kudos.ui.components.generatedCoverRecipe
import io.github.cidy02.kudos.ui.components.rememberStoredBool
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.works.EmbeddedWorkCoverImage
import io.github.cidy02.kudos.works.EpubCoverExport
import java.io.File
import java.text.BreakIterator
import java.util.UUID
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield

/**
 * The rules of iOS `WorkEPUBExportSheet` (`Features/Library/WorkEPUBExportSheet.swift`) that do not
 * draw anything, kept apart so they are tested without a screen.
 */
internal object WorkEpubExport {
    /** iOS `"KudosWorkExport-"` folders, here under one cache folder FileProvider may hand out. */
    const val FOLDER_PREFIX = "KudosWorkExport-"
    /** `res/xml/file_paths.xml`'s `work-export` cache path. */
    const val CACHE_FOLDER = "work-export"
    const val STALE_AFTER_MILLIS: Long = 24L * 60 * 60 * 1000
    /** iOS `@AppStorage("workExportIncludesCover")`, default on. */
    const val INCLUDE_COVER_KEY = "workExportIncludesCover"
    const val GENERIC_FAILURE = "Could not read or write its EPUB."

    data class Outcome(val files: List<File>, val failures: List<String>)

    /** Where a work's files and art come from; tests supply their own. */
    interface Sources {
        fun epubFile(work: SavedWork): File?
        fun wantsEmbeddedArt(work: SavedWork): Boolean
        fun embeddedJpeg(epub: File, isCancelled: () -> Boolean): ByteArray?
        fun generatedJpeg(work: SavedWork): ByteArray?
    }

    class DeviceSources(private val context: Context, private val useEmbeddedCoverArt: Boolean) : Sources {
        private val store = WorkFileStore(context.filesDir.toPath())
        override fun epubFile(work: SavedWork): File? = runCatching { store.workEpubPath(work.id).toFile() }.getOrNull()
        // The work's own art only when its resolved Cover choice wants it (iOS T-573).
        override fun wantsEmbeddedArt(work: SavedWork): Boolean =
            CoverArtResolution.wantsEmbeddedArt(work, useEmbeddedCoverArt)
        override fun embeddedJpeg(epub: File, isCancelled: () -> Boolean): ByteArray? =
            EmbeddedWorkCoverImage.downsampledJPEG(
                EmbeddedWorkCoverImage.data(epub, isCancelled),
                maxPixelSize = EpubCoverExport.EMBEDDED_MAX_PIXEL_SIZE
            )
        override fun generatedJpeg(work: SavedWork): ByteArray? = GeneratedCoverBitmap.jpeg(
            context, work.generatedCoverRecipe(),
            EpubCoverExport.GENERATED_WIDTH_PX, EpubCoverExport.GENERATED_HEIGHT_PX, EpubCoverExport.JPEG_QUALITY
        )
    }

    /** iOS `exportable`: works with an EPUB that are still here and not covered by Hide Mature. */
    fun exportable(works: List<SavedWork>, isAvailable: (SavedWork) -> Boolean): List<SavedWork> =
        works.filter { it.hasEpub && isAvailable(it) }

    fun exportCountLine(count: Int): String = "Export $count EPUB${if (count == 1) "" else "s"} to Files or another app."

    fun skippedLine(omitted: Int): String? = if (omitted <= 0) null else
        "$omitted unavailable or hidden work${if (omitted == 1) "" else "s"} will be skipped."

    fun failureHeader(count: Int): String = "$count work${if (count == 1) "" else "s"} could not be exported:"

    fun progressLine(done: Int, total: Int): String = "Preparing $done of $total"

    /** iOS's alert when nothing was written. */
    fun emptyResultMessage(failures: List<String>): String =
        if (failures.isEmpty()) "No works were available to export."
        else "No EPUBs could be exported. See the per-work failures below."

    /**
     * iOS `safeFilename`: control characters (Cc and Cf), `/`, `\` and `:` become `-`, the title keeps
     * its first 70 characters, then `-<id>.epub`. Android also keeps the title under 180 UTF-8 bytes,
     * since a file name over 255 bytes cannot be written here.
     */
    fun safeFilename(title: String, id: String): String {
        val clean = clean(title)
        val iterator = BreakIterator.getCharacterInstance().apply { setText(clean) }
        var end = 0
        var count = 0
        while (count < 70) {
            val next = iterator.next()
            if (next == BreakIterator.DONE) break
            if (clean.substring(0, next).toByteArray(Charsets.UTF_8).size > 180) break
            end = next
            count++
        }
        return clean.substring(0, end) + "-" + clean(id) + ".epub"
    }

    private fun clean(text: String): String = buildString {
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val type = Character.getType(codePoint)
            val forbidden = type == Character.CONTROL.toInt() || type == Character.FORMAT.toInt() ||
                codePoint == '/'.code || codePoint == '\\'.code || codePoint == ':'.code
            if (forbidden) append('-') else appendCodePoint(codePoint)
            index += Character.charCount(codePoint)
        }
    }

    /** iOS `removeStaleExports`: only this export's own folders, and only once they are older than [cutoffMillis]. */
    fun removeStaleExports(root: File, cutoffMillis: Long) {
        val folders = root.listFiles() ?: return
        for (folder in folders) {
            if (!folder.name.startsWith(FOLDER_PREFIX) || !folder.isDirectory) continue
            val modified = folder.lastModified()
            if (modified == 0L || modified >= cutoffMillis) continue
            folder.deleteRecursively()
        }
    }

    /**
     * iOS `prepareFiles`: one work at a time, rechecking each work at every boundary (it may have been
     * deleted or covered after the sheet opened), with progress after each. A cancelled export leaves
     * no partial file and rethrows. [isAvailable] is read on the caller's dispatcher.
     */
    suspend fun prepareFiles(
        selected: List<SavedWork>,
        folder: File,
        wantsCover: Boolean,
        isAvailable: (SavedWork) -> Boolean,
        sources: Sources,
        onProgress: (Int) -> Unit = {}
    ): Outcome {
        val created = mutableListOf<Pair<SavedWork, File>>()
        val failures = mutableListOf<String>()
        for ((index, work) in selected.withIndex()) {
            coroutineContext.ensureActive()
            // Check at the boundary, even if selection or privacy changed after the sheet opened.
            if (!isAvailable(work)) {
                onProgress(index + 1)
                continue
            }
            val target = File(folder, safeFilename(work.title, work.id))
            try {
                val source = withContext(Dispatchers.IO) { sources.epubFile(work)?.takeIf { it.isFile } }
                    ?: throw EpubCoverExport.ExportException(EpubCoverExport.UNREADABLE_FILE)
                var cover: ByteArray? = null
                if (wantsCover) {
                    if (sources.wantsEmbeddedArt(work)) {
                        cover = withContext(Dispatchers.IO) {
                            val job = coroutineContext.job
                            sources.embeddedJpeg(source) { !job.isActive }
                        }
                    }
                    coroutineContext.ensureActive()
                    if (!isAvailable(work)) {
                        onProgress(index + 1)
                        continue
                    }
                    if (cover == null) cover = withContext(Dispatchers.Default) { sources.generatedJpeg(work) }
                }
                val coverJpeg = cover
                withContext(Dispatchers.IO) {
                    val job = coroutineContext.job
                    EpubCoverExport.copy(source, target, includeCover = wantsCover, coverJpeg = coverJpeg) {
                        job.ensureActive()
                    }
                }
                created += work to target
            } catch (cancelled: CancellationException) {
                target.delete()
                throw cancelled
            } catch (failure: Exception) {
                target.delete()
                val detail = (failure as? EpubCoverExport.ExportException)?.message ?: GENERIC_FAILURE
                failures += "Work ${index + 1}: $detail"
            }
            onProgress(index + 1)
            yield()
        }
        coroutineContext.ensureActive()
        val (kept, dropped) = created.partition { isAvailable(it.first) }
        dropped.forEach { it.second.delete() }
        return Outcome(kept.map { it.second }, failures)
    }

    /** The send intent for prepared files, read-only to the app the reader picks. */
    fun shareIntent(uris: List<Uri>): Intent? {
        if (uris.isEmpty()) return null
        val clip = ClipData.newRawUri("EPUBs", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        val send = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
            type = "application/epub+zip"
            if (uris.size == 1) putExtra(Intent.EXTRA_STREAM, uris.first())
            else putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            clipData = clip
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return Intent.createChooser(send, "Export EPUBs").apply {
            clipData = clip
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
}

/**
 * iOS `WorkEPUBExportSheet`: one sheet for Work Detail and the selection action bars. "Include Cover"
 * (remembered), the count, the "N will be skipped" note, per-work progress with Cancel Export, and
 * the per-work failures; then the system share sheet with the prepared copies.
 *
 * [works] is what the reader chose. [isAvailable] says, live, whether a work is still in the Library;
 * [isConcealed] whether Hide Mature now covers it. A covered work closes the sheet and stops any
 * export, as iOS's privacy boundary replaces the sheet.
 */
@Composable
internal fun WorkEpubExportSheet(
    works: List<SavedWork>,
    isAvailable: (SavedWork) -> Boolean,
    isConcealed: (SavedWork) -> Boolean,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    val useEmbeddedCoverArt = LocalUseEmbeddedCoverArt.current
    var includeCover by rememberStoredBool(WorkEpubExport.INCLUDE_COVER_KEY, true)
    var progress by remember { mutableStateOf<Int?>(null) }
    var exportTotal by remember { mutableStateOf(0) }
    var failures by remember { mutableStateOf(emptyList<String>()) }
    var error by remember { mutableStateOf<String?>(null) }
    var exportJob by remember { mutableStateOf<Job?>(null) }
    var directory by remember { mutableStateOf<File?>(null) }
    var showingShare by remember { mutableStateOf(false) }
    val latestAvailable by rememberUpdatedState(isAvailable)
    val latestConcealed by rememberUpdatedState(isConcealed)
    val usable: (SavedWork) -> Boolean = { latestAvailable(it) && !latestConcealed(it) }
    val eligible = WorkEpubExport.exportable(works, usable)

    fun cleanUp() {
        directory?.deleteRecursively()
        directory = null
    }

    val shareLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        // The receiving app may still be reading the copies; they go with the next export's sweep
        // of folders over a day old, never while another app may hold them.
        showingShare = false
        directory = null
    }

    fun prepare() {
        if (works.any { latestConcealed(it) }) return
        val root = File(context.cacheDir, WorkEpubExport.CACHE_FOLDER)
        val selected = eligible
        val wantsCover = includeCover
        val folder = File(root, WorkEpubExport.FOLDER_PREFIX + UUID.randomUUID().toString().uppercase())
        failures = emptyList()
        exportTotal = selected.size
        progress = 0
        exportJob = scope.launch {
            val created = withContext(Dispatchers.IO) {
                WorkEpubExport.removeStaleExports(root, System.currentTimeMillis() - WorkEpubExport.STALE_AFTER_MILLIS)
                folder.mkdirs() && folder.isDirectory
            }
            if (!created) {
                error = "The export folder could not be created."
                progress = null
                exportJob = null
                return@launch
            }
            directory = folder
            try {
                val outcome = WorkEpubExport.prepareFiles(
                    selected = selected,
                    folder = folder,
                    wantsCover = wantsCover,
                    isAvailable = usable,
                    sources = WorkEpubExport.DeviceSources(context.applicationContext, useEmbeddedCoverArt),
                    onProgress = { progress = it }
                )
                failures = outcome.failures
                val uris = withContext(Dispatchers.IO) {
                    outcome.files.mapNotNull { file ->
                        runCatching {
                            FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                        }.getOrNull()
                    }
                }
                val intent = WorkEpubExport.shareIntent(uris)
                if (intent == null) {
                    error = WorkEpubExport.emptyResultMessage(outcome.failures)
                    cleanUp()
                } else {
                    try {
                        showingShare = true
                        shareLauncher.launch(intent)
                    } catch (_: ActivityNotFoundException) {
                        showingShare = false
                        error = "No app on this device can export EPUBs."
                        cleanUp()
                    }
                }
            } catch (cancelled: CancellationException) {
                withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { folder.deleteRecursively() }
                if (directory == folder) directory = null
                throw cancelled
            } finally {
                progress = null
                exportJob = null
            }
        }
    }

    fun dismiss() {
        exportJob?.cancel()
        if (!showingShare) cleanUp()
        onDismiss()
    }

    // iOS `workPrivacyBoundary(onConceal:)`: a relock under Hide Mature ends the export and the sheet.
    val concealed = works.any { isConcealed(it) }
    LaunchedEffect(concealed) {
        if (concealed) {
            exportJob?.cancel()
            failures = emptyList()
            if (!showingShare) cleanUp()
            onDismiss()
        }
    }
    DisposableEffect(Unit) {
        onDispose { exportJob?.cancel() }
    }

    Dialog(
        onDismissRequest = { if (progress == null) dismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Column(
            Modifier
                .fillMaxSize()
                .background(tokens.formSheetGround)
                .windowInsetsPadding(WindowInsets.safeDrawing)
                .testTag("workEpubExportSheet")
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                TextButton(onClick = { if (progress == null) dismiss() else exportJob?.cancel() }) {
                    Text(if (progress == null) "Cancel" else "Cancel Export", color = tokens.accentInk)
                }
                Text(
                    "Export Works",
                    Modifier.weight(1f),
                    color = tokens.primaryInk,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center
                )
                val canExport = eligible.isNotEmpty() && progress == null && !showingShare
                TextButton(onClick = { prepare() }, enabled = canExport) {
                    Text(
                        "Export",
                        color = if (canExport) tokens.accentInk else tokens.tertiaryInk,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                ExportGroup {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("Include Cover", Modifier.weight(1f), color = tokens.primaryInk, style = KudosType.body)
                        SubjectToggle(
                            checked = includeCover,
                            onCheckedChange = { includeCover = it },
                            enabled = progress == null,
                            contentDescription = "Include Cover"
                        )
                    }
                }
                Text(
                    "Existing EPUB covers are kept. A cover is added only to a copy for export.",
                    color = tokens.secondaryInk,
                    style = KudosType.footnote,
                    modifier = Modifier.padding(horizontal = 16.dp)
                )
                Spacer16()
                ExportGroup {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(WorkEpubExport.exportCountLine(eligible.size), color = tokens.primaryInk, style = KudosType.body)
                        WorkEpubExport.skippedLine(works.size - eligible.size)?.let { line ->
                            HorizontalDivider(thickness = 0.5.dp, color = tokens.separator)
                            Text(line, color = tokens.primaryInk, style = KudosType.body)
                        }
                        progress?.let { done ->
                            HorizontalDivider(thickness = 0.5.dp, color = tokens.separator)
                            val label = WorkEpubExport.progressLine(done, exportTotal)
                            Text(label, color = tokens.primaryInk, style = KudosType.body)
                            LinearProgressIndicator(
                                progress = { done.toFloat() / exportTotal.coerceAtLeast(1) },
                                modifier = Modifier.fillMaxWidth().semantics { stateDescription = label },
                                color = tokens.accent,
                                trackColor = tokens.separator
                            )
                        }
                        if (failures.isNotEmpty()) {
                            HorizontalDivider(thickness = 0.5.dp, color = tokens.separator)
                            Text(WorkEpubExport.failureHeader(failures.size), color = tokens.primaryInk, style = KudosType.body)
                            failures.forEach { failure ->
                                HorizontalDivider(thickness = 0.5.dp, color = tokens.separator)
                                Text(failure, color = tokens.primaryInk, style = KudosType.body)
                            }
                        }
                    }
                }
            }
        }
    }

    error?.let { message ->
        AlertDialog(
            onDismissRequest = { error = null },
            title = { Text("Export failed") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { error = null }) { Text("OK") } }
        )
    }
}

@Composable
private fun ExportGroup(content: @Composable () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(tokens.cardFill)) { content() }
}

@Composable
private fun Spacer16() {
    androidx.compose.foundation.layout.Spacer(Modifier.padding(top = 10.dp))
}
