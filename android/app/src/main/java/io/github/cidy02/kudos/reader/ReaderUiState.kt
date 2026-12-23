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
        /**
         * Which [ReaderViewModel.load] produced this state. The screen opens the publication again
         * when it changes: a reload after a rebuild keeps the same EPUB path, and the Loading state
         * between can pass without a frame, so the path alone would keep the old open result.
         */
        val openGeneration: Int = 0,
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

/**
 * What the end-of-work card shows beyond the work itself (iOS `ReadiumReaderView.endCardLog`,
 * `AO3WorkActionsModel`'s work-page states). Transient: never stored or backed up.
 */
data class ReaderEndCardState(
    /** Logged time and reading days, read once on arrival at the end (never while the card draws). */
    val log: ReaderEndOfWorkFacts.ReadingLog = ReaderEndOfWorkFacts.ReadingLog(),
    val upNext: ReaderEndOfWorkFacts.UpNext? = null,
    /** AO3's Subscribe state for this work, known only for [statesGeneration]'s session. */
    val subscribed: Boolean? = null,
    /** AO3's bookmark form for this work, known only for [statesGeneration]'s session. */
    val bookmark: io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkState? = null,
    val statesGeneration: Int? = null,
    /** A bookmark saved from this reader, in this session (iOS `bookmarkedWorkID`). */
    val bookmarkedGeneration: Int? = null,
    val hasBookmarked: Boolean = false,
    /** A subscribe or bookmark write is running (iOS `ao3Actions.isWorking`). */
    val ao3Working: Boolean = false,
    val bookmarkComposer: ReaderBookmarkComposer? = null
)

/** The AO3 bookmark composer opened from the end card (iOS `startBookmark`). */
data class ReaderBookmarkComposer(
    val input: io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput =
        io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput(),
    /** The saved bookmark the composer shows; a save sends nothing unless AO3 still shows it. */
    val expected: io.github.cidy02.kudos.network.ao3.writes.AO3ExistingBookmark? = null,
    val isEdit: Boolean = false,
    /** Save is offered only after a successful lookup for this session. */
    val ready: Boolean = false,
    val saving: Boolean = false,
    val error: String? = null
)

/**
 * The reader's failed-to-open recovery (iOS `ReadiumReaderView.isRecoveringBook`,
 * `recoveryError`). [canRebuild] is iOS `WorkReconversion.candidate(for:) != nil`. Transient.
 */
data class ReaderOpenFailureRecovery(
    val canRebuild: Boolean = false,
    val isRebuilding: Boolean = false,
    val error: String? = null
)
