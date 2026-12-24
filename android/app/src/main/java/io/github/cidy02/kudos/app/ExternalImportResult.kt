package io.github.cidy02.kudos.app

import androidx.compose.runtime.saveable.Saver
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.works.LocalImportOutcome
import io.github.cidy02.kudos.works.WorkIdentityIndex
import java.text.NumberFormat
import java.util.Locale

/**
 * SHELL-13, iOS `ExternalFileImport.Notice`: what an import said, shown on the import result sheet.
 * [workId] is set when a single work came in, so the sheet can show it and offer Read Now.
 *
 * Holds no work title on purpose: the sheet reads the work by id and decides then whether Hide
 * Mature lets it be named, so a notice kept across process death never names a covered work.
 */
internal data class ExternalImportNotice(
    val title: String,
    val message: String,
    val workId: String? = null
) {
    companion object {
        /** The sheet comes back after process death; the work is read again by id. */
        val Saver: Saver<ExternalImportNotice?, Any> = Saver(
            save = { notice -> notice?.let { arrayListOf(it.title, it.message, it.workId.orEmpty()) } },
            restore = { saved ->
                @Suppress("UNCHECKED_CAST")
                val values = saved as? List<String>
                if (values == null || values.size != 3) null
                else ExternalImportNotice(values[0], values[1], values[2].ifEmpty { null })
            }
        )
    }
}

/** One file of an import pass: a work that came in, or a file that didn't. */
internal sealed interface ExternalImportFileResult {
    data class Imported(
        val workId: String,
        val outcome: LocalImportOutcome,
        val convertedFrom: ImportedFileFormat?
    ) : ExternalImportFileResult

    data class Failed(val fileName: String, val message: String) : ExternalImportFileResult
}

internal object ExternalImportNotices {
    const val FAILURE_TITLE = "Couldn't Import This File"

    /** iOS `ExternalFileImport.successNotice(for:)`, copy for copy. */
    fun success(workId: String, outcome: LocalImportOutcome, convertedFrom: ImportedFileFormat?): ExternalImportNotice {
        val converted = convertedFrom?.let { "Converted from ${it.displayName}. Kudos kept the original file." }
        return when (outcome) {
            LocalImportOutcome.Imported -> ExternalImportNotice(
                title = "Added to Your Library",
                message = converted ?: "Your file was imported.",
                workId = workId
            )
            LocalImportOutcome.Restored -> ExternalImportNotice(
                title = "Restored to Your Library",
                message = listOfNotNull("This work was already in your library. Its file was restored.", converted)
                    .joinToString(" "),
                workId = workId
            )
            LocalImportOutcome.Duplicate -> ExternalImportNotice(
                title = "Already in Your Library",
                message = if (convertedFrom == null) {
                    "This work is already in your library. Kudos kept one copy."
                } else {
                    "This work is already in your library. Kudos kept one copy and updated its original file."
                },
                workId = workId
            )
        }
    }

    /** iOS `ExternalFileImport.handle`/`confirm` failure notice: the reason is the message. */
    fun failure(message: String): ExternalImportNotice = ExternalImportNotice(FAILURE_TITLE, message, null)

    /**
     * One failed file's message names it (review P3-2): a reason that already does (Foundation's
     * "The file “a.epub” couldn’t be opened.") reads as it is; Kudos's own reasons, which say
     * "This file …", lead with the name as iOS's summary lines do ("name: reason").
     */
    private fun ExternalImportFileResult.Failed.singleMessage(): String {
        val name = fileName.substringAfterLast('/')
        return if (name.isBlank() || name == UNNAMED_FILE || message.contains(name)) message else "$name: $message"
    }

    /** The label KudosApp and preparation give a file the provider did not name. */
    private const val UNNAMED_FILE = "file"

    /**
     * The notice for one pass. One file reads as iOS's "Open in Kudos" notice; several (Android's
     * share of several files, or Settings' multi-pick, which shares this queue) read as iOS's
     * Settings import summary (`EPUBImportNoticeSummary`) and offer no single work to read.
     */
    fun forPass(results: List<ExternalImportFileResult>): ExternalImportNotice? {
        val single = results.singleOrNull()
        return when {
            results.isEmpty() -> null
            single is ExternalImportFileResult.Imported -> success(single.workId, single.outcome, single.convertedFrom)
            single is ExternalImportFileResult.Failed -> failure(single.singleMessage())
            else -> {
                val summary = Summary()
                results.forEach { result ->
                    when (result) {
                        is ExternalImportFileResult.Imported -> summary.record(result.outcome, result.convertedFrom)
                        is ExternalImportFileResult.Failed -> summary.recordFailure(result.fileName, result.message)
                    }
                }
                ExternalImportNotice(summary.title, summary.message, null)
            }
        }
    }

    /** iOS `EPUBImportNoticeSummary` (Settings/SettingsImportPage.swift), copy for copy. */
    class Summary(private val locale: Locale = Locale.getDefault()) {
        private var imported = 0
        private var restored = 0
        private var duplicates = 0
        private var updatedOriginals = 0
        private val converted = mutableMapOf<ImportedFileFormat, Int>()
        private val failures = mutableListOf<Pair<String, String>>()

        val title: String get() = if (failures.isEmpty()) "Import Complete" else "Import Finished"

        val message: String
            get() {
                val parts = mutableListOf<String>()
                if (imported > 0) parts += "Imported ${imported.formatted()}."
                if (converted.isNotEmpty()) parts += conversionSentence()
                if (restored > 0) parts += "Restored ${restored.formatted()} existing Library file${plural(restored)}."
                if (duplicates > 0) parts += "Skipped ${duplicates.formatted()} duplicate${plural(duplicates)}."
                if (updatedOriginals > 0) {
                    parts += "Updated ${updatedOriginals.formatted()} original file${plural(updatedOriginals)}."
                }
                if (failures.isEmpty()) {
                    return if (parts.isEmpty()) "No files were selected." else parts.joinToString(" ")
                }
                val failureText = failures.take(3).joinToString("\n") { (name, reason) -> "$name: $reason" }
                val extra = if (failures.size > 3) "\n…and ${failures.size - 3} more." else ""
                return (if (parts.isEmpty()) "Nothing was imported." else parts.joinToString(" ")) +
                    "\n\n" + failureText + extra
            }

        fun record(outcome: LocalImportOutcome, convertedFrom: ImportedFileFormat? = null) {
            when (outcome) {
                LocalImportOutcome.Imported -> imported += 1
                LocalImportOutcome.Restored -> restored += 1
                LocalImportOutcome.Duplicate -> if (convertedFrom == null) duplicates += 1 else updatedOriginals += 1
            }
            // Only fresh imports count as conversions: a duplicate can update the original only.
            if (convertedFrom != null && outcome == LocalImportOutcome.Imported) {
                converted[convertedFrom] = (converted[convertedFrom] ?: 0) + 1
            }
        }

        fun recordFailure(fileName: String, message: String) {
            failures += fileName to message
        }

        /** "Converted 2 from HTML, 1 from plain text into readable downloads. The original files were kept." */
        private fun conversionSentence(): String {
            val clauses = converted.entries.sortedBy { it.key.displayName }
                .joinToString(", ") { "${it.value.formatted()} from ${it.key.displayName}" }
            val total = converted.values.sum()
            return "Converted $clauses into readable downloads. The original file" +
                "${if (total == 1) "" else "s"} ${if (total == 1) "was" else "were"} kept."
        }

        private fun plural(count: Int) = if (count == 1) "" else "s"

        private fun Int.formatted(): String = NumberFormat.getIntegerInstance(locale).format(this)
    }

    /**
     * The work Read Now may open at the tap, or null (iOS `readNow`): checked again with the work
     * and the reveals as they are at that moment, never a covered, deleted or different work.
     */
    fun readNowTarget(
        workId: String,
        current: SavedWork?,
        privacy: PrivacySettings,
        reveal: PrivacyRevealState
    ): String? = workId.takeIf {
        current != null && current.id == workId && !current.isDeleted && !conceals(current, privacy, reveal)
    }

    /**
     * Whether Hide Mature covers [work] on the result sheet: the Library's rule
     * ([LibraryPrivacy.isConcealed]), and also iOS's `isPrivacyUndetermined`: an AO3-backed copy
     * with no rating stays covered until revealed (`ConcealedWorkSweepTests.unratedFeedbackStaysCovered`).
     * A local file with no AO3 source and no rating is not covered, as on iOS.
     */
    fun conceals(work: SavedWork, privacy: PrivacySettings, reveal: PrivacyRevealState): Boolean {
        if (LibraryPrivacy.isConcealed(work, privacy, reveal)) return true
        return privacy.hideMatureContent && work.rating.isBlank() &&
            WorkIdentityIndex.ao3WorkId(work) != null && !reveal.isRevealed(work.id)
    }
}
