package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.reader.ReaderSearchCopy.Scope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-11: the Reader-Menu and Reader-Find parts of iOS `KudosTests/ReaderBoardCopyTests.swift`
 * (`menuRowTitlesShowPercentAndBookmarkCountOnlyWhenPresent`, `findScopeAndSectionHeadersMatchReaderFindBoard`),
 * and READ-13 its failed-to-open copy (the `ReaderOpenFailureCopy` lines of
 * `endCardCopyAndChapterEndStylesheetMatchBoards`).
 */
class ReaderBoardCopyTests {
    @Test fun menuRowTitlesShowPercentAndBookmarkCountOnlyWhenPresent() {
        assertEquals("Contents · 22%", ReaderMenuCopy.contentsRowTitle(22))
        assertEquals("Contents · 0%", ReaderMenuCopy.contentsRowTitle(0))
        assertEquals("Contents", ReaderMenuCopy.contentsRowTitle(null))

        assertEquals("Bookmarks & Highlights · 5", ReaderMenuCopy.bookmarksRowTitle(5))
        assertEquals("Bookmarks & Highlights · 1", ReaderMenuCopy.bookmarksRowTitle(1))
        assertEquals("Bookmarks & Highlights", ReaderMenuCopy.bookmarksRowTitle(0))
        assertEquals("Bookmarks & Highlights", ReaderMenuCopy.bookmarksRowTitle(-2))
    }

    @Test fun findScopeAndSectionHeadersMatchReaderFindBoard() {
        assertEquals("Find in this work", ReaderSearchCopy.SEARCH_FIELD_ACCESSIBILITY_LABEL)
        assertEquals("Scope", ReaderSearchCopy.SCOPE_ACCESSIBILITY_LABEL)
        assertEquals("No Matches in This Chapter", ReaderSearchCopy.EMPTY_THIS_CHAPTER_TITLE)
        assertEquals("Show Whole Work", ReaderSearchCopy.SHOW_WHOLE_WORK_ACTION_TITLE)
        assertTrue(ReaderSearchCopy.shouldContinuePaging(Scope.ThisChapter, isCurrentChapterPending = true, isLoadingMore = false))
        assertFalse(ReaderSearchCopy.shouldContinuePaging(Scope.WholeWork, isCurrentChapterPending = true, isLoadingMore = false))
        assertFalse(ReaderSearchCopy.shouldContinuePaging(Scope.ThisChapter, isCurrentChapterPending = true, isLoadingMore = true))
        assertFalse(ReaderSearchCopy.shouldContinuePaging(Scope.ThisChapter, isCurrentChapterPending = false, isLoadingMore = false))

        assertEquals("This Chapter", ReaderSearchCopy.scopeTitle(Scope.ThisChapter, 9, false))
        assertEquals("Whole Work", ReaderSearchCopy.scopeTitle(Scope.WholeWork, 0, false))
        assertEquals("Whole Work · 9", ReaderSearchCopy.scopeTitle(Scope.WholeWork, 9, false))
        assertEquals("Whole Work · 9+", ReaderSearchCopy.scopeTitle(Scope.WholeWork, 9, true))

        assertEquals("Chapter 1 · 3", ReaderSearchCopy.sectionHeaderTitle("Chapter 1", 3))
        assertEquals("This Chapter (Ch. 7) · 4", ReaderSearchCopy.sectionHeaderTitle("This Chapter (Ch. 7)", 4))

        assertEquals("1 match in another chapter.", ReaderSearchCopy.emptyThisChapterMessage(1))
        assertEquals("5 matches in other chapters.", ReaderSearchCopy.emptyThisChapterMessage(5))
    }

    /** iOS `endCardCopyAndChapterEndStylesheetMatchBoards`, its `ReaderOpenFailureCopy` lines. */
    @Test fun openFailureCopyMatchesStatesErrorBoard() {
        assertEquals("This book won't open", ReaderOpenFailureCopy.HEADING)
        assertEquals(
            "This file couldn't be opened. Your place in the story is safe.",
            ReaderOpenFailureCopy.MESSAGE
        )
        assertEquals("Rebuild from Original", ReaderOpenFailureCopy.REBUILD_TITLE)
        assertEquals("Details · Report a Bug", ReaderOpenFailureCopy.DETAILS_AND_REPORT_TITLE)
        assertEquals("Rebuild from Original", ReaderOpenFailureCopy.rebuildButtonTitle(isRebuilding = false))
        assertEquals("Rebuilding…", ReaderOpenFailureCopy.rebuildButtonTitle(isRebuilding = true))

        // Every failure that still has a work says the place is safe, whatever the engine said.
        listOf(
            ReaderError.OpenFailed("Could not open this EPUB."),
            ReaderError.FileMissing,
            ReaderError.NotDownloaded,
            ReaderError.Unknown("boom")
        ).forEach { assertEquals(ReaderOpenFailureCopy.MESSAGE, ReaderOpenFailureCopy.message(it)) }
        // Android-only: a work that has left the library has no place to keep.
        assertEquals(ReaderError.WorkNotFound.message, ReaderOpenFailureCopy.message(ReaderError.WorkNotFound))
    }
}
