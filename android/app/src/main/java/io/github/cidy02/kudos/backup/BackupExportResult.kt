package io.github.cidy02.kudos.backup

/**
 * Local export receipt; the shared ZIP and manifest are unchanged. [bytes] holds the archive for an
 * in-memory export and is empty for one streamed to a file, whose length is [archiveSize].
 */
data class BackupExportResult(
    val bytes: ByteArray,
    val omittedBookTitles: List<String> = emptyList(),
    val omittedFontNames: List<String> = emptyList(),
    val pronunciationsUnreadable: Boolean = false,
    val omittedOriginalTitles: List<String> = emptyList(),
    val archiveSize: Long = bytes.size.toLong()
) {
    fun toUserMessage(): String = buildString {
        append("Exported ${archiveSize / 1024} KB as a v${BackupVersion.CURRENT} .kudosbackup ZIP.")
        if (omittedBookTitles.isNotEmpty()) {
            append(" ${omission(omittedBookTitles, "book")}.")
        }
        if (omittedFontNames.isNotEmpty()) {
            append(" ${omission(omittedFontNames, "font")}.")
        }
        if (pronunciationsUnreadable) {
            append(" $PRONUNCIATIONS_EXPORT_WARNING")
        }
        originalExportWarning(omittedOriginalTitles)?.let { append("\n$it") }
    }

    private fun omission(values: List<String>, noun: String): String {
        val reason = if (values.size == 1) {
            "$noun was left out because its file is missing"
        } else {
            "${noun}s were left out because their files are missing"
        }
        val names = if (values.size > 3) {
            values.take(3).joinToString(", ") + " and ${values.size - 3} more"
        } else {
            values.dropLast(1).joinToString(", ").let { first ->
                if (first.isEmpty()) values.last() else "$first and ${values.last()}"
            }
        }
        return "${values.size} $reason: $names"
    }
}

internal fun originalExportWarning(titles: List<String>): String? {
    if (titles.isEmpty()) return null
    val subject = if (titles.size == 1) "original file" else "original files"
    return "${titles.size} $subject couldn't be included.\n" + titles.joinToString("\n") { "• $it" }
}

internal fun originalRestoreWarning(count: Int): String? {
    if (count == 0) return null
    val subject = if (count == 1) "original" else "originals"
    return "$count $subject couldn't be restored."
}

internal const val PRONUNCIATIONS_EXPORT_WARNING =
    "Pronunciation corrections could not be read. Their file was kept; no local corrections were exported."
