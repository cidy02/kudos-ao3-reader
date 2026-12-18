package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.reader.ReaderSection
import io.github.cidy02.kudos.reader.ReaderSectionKind
import io.github.cidy02.kudos.reader.spineIndexForStoryChapter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** WORK-4: an AO3 chapter link lands on its chapter. Invented ids and titles only. */
class LinkedChapterTargetTest {
    private val chapters = listOf(
        AO3ChapterRef(chapterId = 456, position = 1, title = "First"),
        AO3ChapterRef(chapterId = 789, position = 2, title = "Second")
    )
    private val sections = listOf(
        ReaderSection("preface", "Preface", ReaderSectionKind.PREFACE, spineIndex = 0, storyChapterIndex = null),
        ReaderSection("ch1", "First", ReaderSectionKind.CHAPTER, spineIndex = 1, storyChapterIndex = 1),
        ReaderSection("ch2", "Second", ReaderSectionKind.CHAPTER, spineIndex = 2, storyChapterIndex = 2)
    )

    // iOS AO3LinkTests.linkedChapterMapsThroughStoryPositionNotRawSpine
    @Test fun linkedChapterMapsThroughStoryPositionNotRawSpine() {
        assertEquals(2, LinkedChapterTarget.spineIndex(789, chapters, sections))
        assertNull(LinkedChapterTarget.spineIndex(999, chapters, sections))
    }

    @Test fun theTwoHalvesMeetAtTheStoryPosition() {
        assertEquals(2, LinkedChapterTarget.storyChapter(789, chapters))
        assertNull(LinkedChapterTarget.storyChapter(999, chapters))
        assertEquals(1, sections.spineIndexForStoryChapter(1))
        assertNull(sections.spineIndexForStoryChapter(3))
        // iOS `spineIndex(forStoryChapter:)` guards position > 0.
        assertNull(sections.spineIndexForStoryChapter(0))
        assertNull(sections.spineIndexForStoryChapter(-1))
    }

    @Test fun aSummaryAndAfterwordAroundTheChaptersDoNotShiftTheTarget() {
        val withMatter = listOf(
            ReaderSection("preface", "Preface", ReaderSectionKind.PREFACE, 0, null),
            ReaderSection("summary", "Summary", ReaderSectionKind.SUMMARY, 1, null),
            ReaderSection("ch1", "Chapter 1", ReaderSectionKind.CHAPTER, 2, 1),
            ReaderSection("ch2", "Chapter 2", ReaderSectionKind.CHAPTER, 3, 2),
            ReaderSection("after", "Afterword", ReaderSectionKind.AFTERWORD, 4, null)
        )
        assertEquals(3, LinkedChapterTarget.spineIndex(789, chapters, withMatter))
    }

    @Test fun aChapterPastTheDownloadedCopyIsNotInTheDownload() {
        assertTrue(LinkedChapterTarget.isInDownload(2, storyChapterCount = 2))
        assertFalse(LinkedChapterTarget.isInDownload(3, storyChapterCount = 2))
        assertFalse(LinkedChapterTarget.isInDownload(0, storyChapterCount = 2))
        // A copy whose chapters could not be counted leaves the decision to the reader.
        assertTrue(LinkedChapterTarget.isInDownload(3, storyChapterCount = null))
        assertEquals("This chapter is not in the downloaded work.", LinkedChapterTarget.NOT_IN_DOWNLOAD_MESSAGE)
    }

    // iOS AO3LinkTests.landingWaitsForRestoreAndOnlyLoginFailuresPrompt
    @Test fun landingWaitsForRestoreAndOnlyLoginFailuresPrompt() {
        assertFalse(LinkedWorkLanding.canFetchRemote(AO3AuthState.Restoring))
        assertTrue(LinkedWorkLanding.canFetchRemote(AO3AuthState.SignedOut))
        assertTrue(LinkedWorkLanding.canFetchRemote(null))
        assertTrue(LinkedWorkLanding.requiresLogin(AO3Error.AuthenticationRequired, isLoggedIn = true))
        assertTrue(LinkedWorkLanding.requiresLogin(AO3Error.Parse("login wall"), isLoggedIn = false))
        assertFalse(LinkedWorkLanding.requiresLogin(AO3Error.NotFound, isLoggedIn = false))
        assertFalse(LinkedWorkLanding.requiresLogin(AO3Error.Parse("changed page"), isLoggedIn = true))
    }

    @Test fun aFailedReadLandsOnLoginOrOnTheErrorWithItsTitle() {
        assertEquals(
            LinkedWorkLanding.State.NeedsLogin,
            LinkedWorkLanding.stateFor(AO3Error.AuthenticationRequired, isLoggedIn = false, message = "m")
        )
        assertEquals(
            LinkedWorkLanding.State.Failed(isNotFound = true, message = "gone"),
            LinkedWorkLanding.stateFor(AO3Error.NotFound, isLoggedIn = false, message = "gone")
        )
        assertEquals(
            LinkedWorkLanding.State.Failed(isNotFound = false, message = "busy"),
            LinkedWorkLanding.stateFor(AO3Error.Overloaded(503, null), isLoggedIn = true, message = "busy")
        )
        // iOS BrowseBoardCopy.restrictedWorkMessage, word for word.
        assertEquals(
            "This work may be available only to logged-in AO3 readers.",
            LinkedWorkLanding.RESTRICTED_WORK_MESSAGE
        )
    }
}
