package io.github.cidy02.kudos.reader

/**
 * Board-matched reader copy, ported from iOS `ReaderBoardPresentation.swift`
 * (`ReaderMenuCopy`, `ReaderSearchCopy`, `ReaderOpenFailureCopy`). Pure, so `ReaderBoardCopyTests` can pin every string.
 */
object ReaderMenuCopy {
    /** "Contents · 22%" when progress is known, otherwise "Contents". */
    fun contentsRowTitle(percent: Int?): String = if (percent == null) "Contents" else "Contents · $percent%"

    /** "Bookmarks & Highlights · 5" when any mark exists, otherwise "Bookmarks & Highlights". */
    fun bookmarksRowTitle(count: Int): String =
        if (count > 0) "Bookmarks & Highlights · $count" else "Bookmarks & Highlights"
}

/** Copy and scope labels for Find in Work (iOS `ReaderSearchCopy`, board `Reader-Find`). */
object ReaderSearchCopy {
    enum class Scope { ThisChapter, WholeWork }

    const val SEARCH_FIELD_ACCESSIBILITY_LABEL = "Find in this work"
    const val SCOPE_ACCESSIBILITY_LABEL = "Scope"
    const val EMPTY_THIS_CHAPTER_TITLE = "No Matches in This Chapter"
    const val SHOW_WHOLE_WORK_ACTION_TITLE = "Show Whole Work"

    /**
     * The This Chapter list hides every other chapter, so no row near the end of the loaded
     * pages is on screen to ask for more. Keep asking until this chapter's hits arrive or the
     * search finishes, and never while a page is already in flight.
     */
    fun shouldContinuePaging(scope: Scope, isCurrentChapterPending: Boolean, isLoadingMore: Boolean): Boolean =
        scope == Scope.ThisChapter && isCurrentChapterPending && !isLoadingMore

    /** "This Chapter" or "Whole Work · 9" (with "+" while more pages remain). */
    fun scopeTitle(scope: Scope, wholeWorkCount: Int, hasMore: Boolean): String = when (scope) {
        Scope.ThisChapter -> "This Chapter"
        Scope.WholeWork -> if (wholeWorkCount <= 0) "Whole Work"
            else "Whole Work · $wholeWorkCount${if (hasMore) "+" else ""}"
    }

    /** "Chapter 1 · 3" / "This Chapter (Ch. 7) · 4". */
    fun sectionHeaderTitle(baseTitle: String, matchCount: Int): String = "$baseTitle · $matchCount"

    /** Secondary text under the empty This Chapter view when other chapters matched. */
    fun emptyThisChapterMessage(wholeWorkCount: Int): String =
        if (wholeWorkCount == 1) "1 match in another chapter." else "$wholeWorkCount matches in other chapters."
}

/**
 * Copy for the reader's failed-to-open state (`States-Error`), iOS `ReaderOpenFailureCopy`. The
 * apostrophes are straight, as iOS has them.
 */
object ReaderOpenFailureCopy {
    const val HEADING = "This book won't open"
    const val MESSAGE = "This file couldn't be opened. Your place in the story is safe."
    const val REBUILD_TITLE = "Rebuild from Original"
    const val DETAILS_AND_REPORT_TITLE = "Details · Report a Bug"

    /** The rebuild button while the rebuild runs (iOS `isRecoveringBook ? "Rebuilding…" : …`). */
    fun rebuildButtonTitle(isRebuilding: Boolean): String = if (isRebuilding) "Rebuilding…" else REBUILD_TITLE

    /**
     * The line under the heading. iOS reaches this view only with a work in hand, so it always
     * says the place is safe; Android also lands here when the work has left the library, and
     * there that would not be true, so that one case says what happened.
     */
    fun message(error: ReaderError): String =
        if (error is ReaderError.WorkNotFound) error.message else MESSAGE
}
