package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.auth.AO3AuthState
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.reader.ReaderSection
import io.github.cidy02.kudos.reader.spineIndexForStoryChapter

/**
 * Where an AO3 chapter link (`/works/<id>/chapters/<chapterId>`) lands in the downloaded
 * EPUB. Port of iOS `LinkedChapterTarget` (`Features/WorkDetail/WorkDetailView.swift`).
 *
 * AO3's chapter id is looked up in the work's `/navigate` index to get its 1-based story
 * position, and that position is mapped through the reader's normalized sections, never a
 * raw spine index (AO3 EPUBs put a Preface and a Summary before Chapter 1).
 *
 * Android splits the two halves because Work Detail holds the chapter index and the reader
 * holds the sections: Work Detail resolves [storyChapter] and hands it to the reader through
 * [io.github.cidy02.kudos.app.ReaderLaunchRequest]; the reader resolves the spine with
 * [spineIndexForStoryChapter]. [spineIndex] is the iOS function whole.
 */
object LinkedChapterTarget {
    /** iOS copy when the linked chapter is not in the copy on this device. */
    const val NOT_IN_DOWNLOAD_MESSAGE = "This chapter is not in the downloaded work."

    /** iOS `LinkedChapterTarget.spineIndex(chapterID:chapters:sections:)`. */
    fun spineIndex(chapterId: Long, chapters: List<AO3ChapterRef>, sections: List<ReaderSection>): Int? {
        val position = storyChapter(chapterId, chapters) ?: return null
        return sections.spineIndexForStoryChapter(position)
    }

    /** The linked chapter's 1-based story position on AO3, or null when the index lacks it. */
    fun storyChapter(chapterId: Long, chapters: List<AO3ChapterRef>): Int? =
        chapters.firstOrNull { it.chapterId == chapterId }?.position

    /**
     * Work Detail's check before it opens the reader: the position must be one of the
     * downloaded work's story chapters (iOS fails the same case when
     * `sections.spineIndex(forStoryChapter:)` finds none). [storyChapterCount] is null when
     * the copy's chapters could not be counted; the reader then decides.
     */
    fun isInDownload(position: Int, storyChapterCount: Int?): Boolean =
        position > 0 && (storyChapterCount == null || position <= storyChapterCount)
}

/**
 * Rules of the page a work link opens on when only the AO3 id is known. Port of iOS
 * `LinkedWorkLandingView` (`Features/WorkDetail/LinkedWorkLandingView.swift`).
 */
object LinkedWorkLanding {
    const val LOADING_MESSAGE = "Opening work…"
    const val LOG_IN_TITLE = "Log In to AO3"
    const val LOG_IN_ACTION = "Log In to AO3"
    const val NOT_FOUND_TITLE = "Work Not Found"
    const val FAILED_TITLE = "Couldn't Open Work"
    const val RETRY = "Retry"
    const val CLOSE = "Close"

    /** iOS `BrowseBoardCopy.restrictedWorkMessage`. */
    const val RESTRICTED_WORK_MESSAGE = "This work may be available only to logged-in AO3 readers."

    /** What the page shows in place of the work. */
    sealed interface State {
        data object NeedsLogin : State
        data class Failed(val isNotFound: Boolean, val message: String) : State
    }

    /** iOS `canFetchRemote(status:)`: wait while a saved session is still being restored. */
    fun canFetchRemote(status: AO3AuthState?): Boolean = status !is AO3AuthState.Restoring

    /**
     * iOS `requiresLogin(_:isLoggedIn:)`: AO3 asked for a session, or, signed out, the page
     * read as nothing (a restricted work answers an anonymous read with its login wall).
     */
    fun requiresLogin(error: AO3Error, isLoggedIn: Boolean): Boolean =
        error == AO3Error.AuthenticationRequired || (!isLoggedIn && error is AO3Error.Parse)

    /** The landing for a failed read: the login prompt, or the error with Retry. */
    fun stateFor(error: AO3Error, isLoggedIn: Boolean, message: String): State =
        if (requiresLogin(error, isLoggedIn)) State.NeedsLogin
        else State.Failed(isNotFound = error == AO3Error.NotFound, message = message)
}
