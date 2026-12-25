package io.github.cidy02.kudos.works

import android.content.Context
import android.net.Uri
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

data class PendingDocumentImport(
    val uri: Uri,
    val displayName: String?,
    val detection: DownloadDateDetection
)

data class SelectedDocumentImport(
    val pending: PendingDocumentImport,
    val downloadedAt: Instant
)

/** A file preparation refused: its name and why, kept apart for the import notice (SHELL-13). */
data class DocumentImportFailure(val fileName: String, val message: String) {
    val line: String get() = "$fileName: $message"
}

data class DocumentImportPreparation(
    val imports: List<PendingDocumentImport>,
    val failedFiles: List<DocumentImportFailure>,
    val backups: List<Uri> = emptyList()
) {
    /** "name: reason", one per refused file. */
    val failures: List<String> get() = failedFiles.map { it.line }
}

/** Inspects picks with bounded I/O; confirmation retains URIs, never document payloads. */
suspend fun prepareDocumentImports(
    context: Context,
    uris: List<Uri>,
    now: Instant = Instant.now(),
    onProgress: (index: Int, count: Int) -> Unit = { _, _ -> }
): DocumentImportPreparation = withContext(Dispatchers.IO) {
    val imports = mutableListOf<PendingDocumentImport>()
    val failures = mutableListOf<DocumentImportFailure>()
    val backups = mutableListOf<Uri>()
    for ((index, uri) in uris.withIndex()) {
        onProgress(index, uris.size)
        val displayName = ExternalFileImport.displayNameFor(context, uri)
        val label = displayName?.takeIf { it.isNotBlank() } ?: "file"
        try {
            val inspection = context.contentResolver.openInputStream(uri)?.use {
                PickedDocumentReader.inspect(it, ExternalFileImport.sizeFor(context, uri), displayName, context.cacheDir)
            } ?: error("Could not read the selected file.")
            if (inspection.isBackup) {
                backups += uri
                continue
            }
            val detection = DownloadDateDetector.detect(
                fileCreated = null,
                fileModified = ExternalFileImport.lastModifiedFor(context, uri),
                epubGeneratedAt = inspection.generatedAt,
                now = now
            )
            imports += PendingDocumentImport(uri, displayName, detection)
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            // Kudos's own refusals as they are; a system error's raw text is never shown (P3-2).
            failures += DocumentImportFailure(label, ImportFailureText.forError(error, displayName))
        }
    }
    DocumentImportPreparation(imports, failures, backups)
}

/** Read one confirmed document at a time, with the same size bound as preparation. */
suspend fun readPickedDocument(context: Context, uri: Uri): ByteArray = withContext(Dispatchers.IO) {
    context.contentResolver.openInputStream(uri)?.use {
        PickedDocumentReader.readBytes(it, ExternalFileImport.sizeFor(context, uri))
    } ?: error("Could not read the selected file.")
}
