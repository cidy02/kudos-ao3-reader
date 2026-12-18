package io.github.cidy02.kudos.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import io.github.cidy02.kudos.KudosApplication
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.ui.components.DestructiveConfirmation
import io.github.cidy02.kudos.ui.components.LocalActionToastCenter
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.launch

/** The four clears both Privacy pages offer (iOS `LocalDataClearDialogs`). */
internal enum class LocalDataClear { History, Downloads, Positions, BrowseCache }

/**
 * The words of iOS `LocalDataClearDialogs`, `WorkActionUndo.softDeleteMessage` and the
 * counts both Privacy pages print, kept apart so tests pin them to iOS.
 */
internal object LocalDataClearCopy {
    fun title(clear: LocalDataClear): String = when (clear) {
        LocalDataClear.History -> "Clear Reading History?"
        LocalDataClear.Downloads -> "Free Up Space?"
        LocalDataClear.Positions -> "Clear Reading Positions?"
        LocalDataClear.BrowseCache -> "Clear Browse Cache?"
    }

    /** iOS writes `PreservedWorkService.recoveryWindowText` into the history message: 90 days. */
    fun message(clear: LocalDataClear): String = when (clear) {
        LocalDataClear.History ->
            "Moves works that only remain in your reading history to Recently Deleted for " +
                "${recoveryWindowText()}. Your saved and downloaded works stay where they are, and you " +
                "can download these works from AO3 again."
        LocalDataClear.Downloads ->
            "Removes the copies of works you've finished reading and didn't download, favourite or " +
                "queue. Kudos gets them again from AO3 if you open them."
        LocalDataClear.Positions ->
            "Clears your place in every work. Your works and their order in Continue Reading stay the same."
        LocalDataClear.BrowseCache ->
            "Removes saved fandom and category lists. Your reading, saved works, and downloads stay " +
                "untouched; Browse rebuilds the lists next time you open it."
    }

    /**
     * The destructive button: "Clear 3 Works", "Free 1 File", "Clear 2 Positions", "Clear 118 KB".
     * [cacheLabel] is the size as the page prints it (an em dash before the scan).
     */
    fun confirm(clear: LocalDataClear, count: Int, cacheLabel: String): String = when (clear) {
        LocalDataClear.History -> "Clear ${countLabel(count, "Work")}"
        LocalDataClear.Downloads -> "Free ${countLabel(count, "File")}"
        LocalDataClear.Positions -> "Clear ${countLabel(count, "Position")}"
        // A page that cannot measure (no scanner) prints no size at all.
        LocalDataClear.BrowseCache -> if (cacheLabel.isBlank()) "Clear" else "Clear $cacheLabel"
    }

    /** iOS `WorkActionUndo.softDeleteMessage`. */
    fun softDeleteMessage(count: Int): String =
        if (count == 1) "Moved to Recently Deleted." else "Moved $count works to Recently Deleted."

    /** iOS `SettingsPrivacyPage.workCount`: "1 work", "4 works". */
    fun workCount(count: Int): String = countLabel(count, "work")

    /** iOS `SystemPrivacyBoardCopy.downloadDetail`: the size joins the count once it is known. */
    fun downloadDetail(count: Int, bytes: Long?): String {
        val works = workCount(count)
        if (bytes == null || count <= 0) return works
        return "$works · ${LocalStorageFootprint.formatted(bytes)}"
    }

    private fun recoveryWindowText(): String = WorkRepository.RECOVERY_WINDOW.toDays().let { days ->
        "$days day${if (days == 1L) "" else "s"}"
    }
}

/**
 * The confirmation for [confirming] (iOS `LocalDataClearDialogs`), shared by Privacy and Local
 * Data and Settings › Privacy so a clear asks the same question, with the same words, wherever it
 * is started from. Each clear always asks, whatever "Confirm before deleting" says.
 *
 * Clearing reading history offers Undo in the app's toast (iOS `toastCenter.show(outcome)`).
 * The counts are the ones the page shows; the repository picks the works again when it clears.
 */
@Composable
internal fun LocalDataClearDialogs(
    confirming: LocalDataClear?,
    onDismiss: () -> Unit,
    historyCount: Int,
    downloadCount: Int,
    positionCount: Int,
    cacheLabel: String,
    workRepository: WorkRepository?,
    cache: FandomCatalogCache,
    onBrowseCacheCleared: () -> Unit,
    /** Re-measure after a clear that changes bytes on disk. */
    onMeasure: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val toasts = LocalActionToastCenter.current
    val application = LocalContext.current.applicationContext as? KudosApplication
    for (clear in LocalDataClear.entries) {
        val count = when (clear) {
            LocalDataClear.History -> historyCount
            LocalDataClear.Downloads -> downloadCount
            LocalDataClear.Positions -> positionCount
            LocalDataClear.BrowseCache -> 0
        }
        DestructiveConfirmation(
            show = confirming == clear,
            title = LocalDataClearCopy.title(clear),
            text = LocalDataClearCopy.message(clear),
            confirmText = LocalDataClearCopy.confirm(clear, count, cacheLabel),
            confirmBeforeDelete = true,
            onConfirm = {
                onDismiss()
                scope.launch {
                    when (clear) {
                        LocalDataClear.History -> {
                            val ids = workRepository?.softDeleteHistoryOnlyWorks().orEmpty()
                            if (ids.isNotEmpty() && workRepository != null) {
                                toasts?.showUndo(LocalDataClearCopy.softDeleteMessage(ids.size)) {
                                    // The toast outlives this page, so the restore must too.
                                    val restore: suspend () -> Unit = { workRepository.undoSoftDelete(ids) }
                                    if (application != null) application.launchIo(restore)
                                    else scope.launch { restore() }
                                }
                            }
                        }
                        LocalDataClear.Downloads -> workRepository?.freeFinishedCopies()
                        LocalDataClear.Positions -> workRepository?.clearReadingPositions()
                        LocalDataClear.BrowseCache -> {
                            cache.clear()
                            onBrowseCacheCleared()
                        }
                    }
                    onMeasure()
                }
            },
            onDismissRequest = onDismiss
        )
    }
}
