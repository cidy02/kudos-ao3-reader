package io.github.cidy02.kudos.backup

import android.content.Context
import android.net.Uri
import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * The app-cache copies a backup passes through (DATA-8). A picked `.kudosbackup` is copied here once and
 * read in place, and an export is written here before the file picker's destination gets it, so neither
 * is ever held in memory (iOS reads a mapped file and streams its export to a temp file). Each copy is
 * the caller's to delete; one an interrupted run left behind is swept on the next use.
 */
internal object BackupStagingFiles {
    private const val DIRECTORY = "backup-staging"
    private const val STALE_AFTER_MILLIS = 24L * 60L * 60L * 1000L
    private const val NOT_ENOUGH_SPACE = "There isn't enough free space on this device to read this backup."
    private const val TOO_LARGE = "This backup is larger than a backup can be."

    /** The largest archive accepted: every entry at its limit, plus generous room for ZIP headers. */
    internal val MAX_ARCHIVE_FILE_BYTES: Long = BackupLimits.MAX_TOTAL_UNCOMPRESSED_BYTES / 100 * 101

    fun directory(cacheRoot: File): File {
        val directory = File(cacheRoot, DIRECTORY)
        directory.mkdirs()
        val now = System.currentTimeMillis()
        directory.listFiles()?.forEach { file ->
            if (now - file.lastModified() > STALE_AFTER_MILLIS) file.delete()
        }
        return directory
    }

    fun newFile(cacheRoot: File, prefix: String): File =
        File.createTempFile(prefix, ".kudosbackup", directory(cacheRoot))

    /**
     * Copies [uri] into the cache. The provider's size is a hint only: the copy itself is bounded, and the
     * free space is checked as it goes, so a lying or endless stream cannot fill the disk.
     */
    fun copyPicked(context: Context, uri: Uri, knownSize: Long?): File {
        val file = newFile(context.cacheDir, "picked-")
        try {
            val input = context.contentResolver.openInputStream(uri)
                ?: throw IOException("Could not read the selected file.")
            input.use { copyBounded(it, file, knownSize) }
            return file
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
    }

    internal fun copyBounded(
        input: InputStream,
        destination: File,
        knownSize: Long?,
        maxBytes: Long = MAX_ARCHIVE_FILE_BYTES,
        freeSpace: (File) -> Long = { it.usableSpace }
    ) {
        if (knownSize != null && knownSize > maxBytes) throw BackupError.InvalidPackage(TOO_LARGE)
        if (knownSize != null && knownSize > freeSpace(destination.parentFile ?: destination)) {
            throw IOException(NOT_ENOUGH_SPACE)
        }
        val buffer = ByteArray(64 * 1024)
        var total = 0L
        var sinceCheck = 0L
        destination.outputStream().use { output ->
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > maxBytes) throw BackupError.InvalidPackage(TOO_LARGE)
                sinceCheck += count
                if (sinceCheck >= SPACE_CHECK_INTERVAL) {
                    sinceCheck = 0
                    if (freeSpace(destination.parentFile ?: destination) < MIN_FREE_BYTES) throw IOException(NOT_ENOUGH_SPACE)
                }
                output.write(buffer, 0, count)
            }
        }
    }

    /**
     * Copies a finished export out to the document the user picked. [open] should truncate (mode "wt"):
     * a provider may keep an existing document's old tail after a shorter write, and the old end record
     * there would make a corrupt archive look like a backup. If the copy fails after the document was
     * opened, [discard] removes it, so a half-written archive is never left behind under the user's name
     * (DATA-8 second review).
     */
    fun copyOut(source: File, open: () -> java.io.OutputStream?, discard: () -> Unit) {
        val output = open() ?: throw IOException("Could not open the chosen location for writing.")
        try {
            output.use { out ->
                source.inputStream().use { it.copyTo(out, 64 * 1024) }
                out.flush()
            }
        } catch (error: Throwable) {
            runCatching(discard)
            throw error
        }
    }

    private const val SPACE_CHECK_INTERVAL = 32L * 1024L * 1024L
    private const val MIN_FREE_BYTES = 64L * 1024L * 1024L
}
