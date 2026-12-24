package io.github.cidy02.kudos.works

/**
 * A refusal whose message is Kudos's own copy (too large, not a format Kudos reads, empty), safe
 * to show as it is. Every other exception's message may be raw system text, such as a provider's
 * "Permission Denial: opening provider … uid …", and is never shown (SHELL-13 fix round 1,
 * review P3-2). An [IllegalArgumentException], so callers that caught `require` still catch it.
 */
class DocumentImportRefusal(message: String) : IllegalArgumentException(message)

/** `require` for import refusals: throws [DocumentImportRefusal] with Kudos's own [message]. */
internal inline fun refuseUnless(condition: Boolean, message: () -> String) {
    if (!condition) throw DocumentImportRefusal(message())
}

/**
 * What a failed file's reason reads as. iOS shows `error.localizedDescription`, which for a file
 * the system could not read is Foundation's own sentence naming the file; Android has no such
 * text, so these are Foundation's sentences (`NSFileReadNoPermissionError`,
 * `NSFileReadNoSuchFileError`, `NSFileReadUnknownError`).
 */
object ImportFailureText {
    fun forError(error: Throwable, fileName: String?): String = when (error) {
        is DocumentImportRefusal -> error.message?.takeIf { it.isNotBlank() } ?: couldNotOpen(fileName)
        is SecurityException -> "${theFile(fileName)} couldn’t be opened because you don’t have permission to view it."
        is java.io.FileNotFoundException -> "${theFile(fileName)} couldn’t be opened because there is no such file."
        else -> couldNotOpen(fileName)
    }

    /** Foundation's `NSFileReadUnknownError` sentence. */
    fun couldNotOpen(fileName: String?): String = "${theFile(fileName)} couldn’t be opened."

    /** For an import that failed past reading, with no reason of Kudos's own. */
    fun couldNotImport(fileName: String?): String = "${theFile(fileName)} couldn’t be imported."

    /**
     * For a work file Kudos could not write while importing (fix round 2, review N4): Foundation's
     * `NSFileWriteOutOfSpaceError` sentence when the disk is full, else `NSFileWriteUnknownError`'s.
     * The store's own message (a system string with an internal path) is never shown; [cause] is
     * read only to tell a full disk from any other failure.
     */
    fun couldNotSave(fileName: String?, cause: Throwable?): String =
        if (cause.isOutOfSpace()) {
            "${theFile(fileName)} couldn’t be saved because there isn’t enough space."
        } else {
            "${theFile(fileName)} couldn’t be saved."
        }

    /** ENOSPC anywhere in the cause chain (`ErrnoException`'s and `FileSystemException`'s text). */
    private fun Throwable?.isOutOfSpace(): Boolean =
        generateSequence(this) { it.cause.takeIf { next -> next !== it } }.take(8).any { error ->
            val text = error.message.orEmpty()
            text.contains("ENOSPC") || text.contains("No space left on device", ignoreCase = true)
        }

    private fun theFile(fileName: String?): String =
        fileName?.substringAfterLast('/')?.takeIf { it.isNotBlank() }?.let { "The file “$it”" } ?: "The file"
}
