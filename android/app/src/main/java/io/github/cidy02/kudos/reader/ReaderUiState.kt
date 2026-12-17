package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.reader.settings.ReaderPreferences
import java.nio.file.Path

sealed interface ReaderUiState {
    data object Loading : ReaderUiState

    data class Error(val error: ReaderError, val work: SavedWork?) : ReaderUiState

    data class Reading(
        val work: SavedWork,
        val epubPath: Path,
        val restoreTarget: ReaderRestoreTarget,
        val preferences: ReaderPreferences,
        val endOfWork: EndOfWorkActions,
        val finished: Boolean,
        /**
         * The 1-based story chapter an AO3 chapter link named, for this open only (iOS
         * `ReadiumReaderView.initialSpineIndex`). The screen opens at its spine item when its
         * sections have one; null for every ordinary open and after a reload.
         */
        val openingStoryChapter: Int? = null,
        /** Latest navigator position for bottom progress chrome (not a second save path). */
        val liveProgress: ReaderProgress? = null,
        val viewport: ReaderViewport? = null,
        val bookmarks: List<ReadingAnnotation> = emptyList(),
        val highlights: List<ReadingAnnotation> = emptyList(),
        /** Resolve against live highlights so colour/note changes do not leave an old snapshot. */
        val editingAnnotationId: String? = null,
        val colorBarAnnotationId: String? = null
    ) : ReaderUiState
}
