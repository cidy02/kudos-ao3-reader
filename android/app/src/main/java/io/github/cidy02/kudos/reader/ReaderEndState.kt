package io.github.cidy02.kudos.reader

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.works.WorkTags
import kotlin.math.abs
import kotlin.math.max

/**
 * READ-18 (iOS `ReaderEndState`, Features/ReaderReadium/ReaderEndState.swift, T-END1/T-END3/T-688):
 * the navigator owns where the page ends. Arriving at a boundary only offers the end tab; only an
 * explicit action (the tab, or one more forward swipe, edge tap or key) presents the card there.
 *
 * Both fields are Compose state, so the reader redraws when either changes. Main thread only, as
 * the navigator is.
 */
class ReaderEndState {
    /** The boundary whose trailing edge is on screen, or null. */
    var boundary: Boundary? by mutableStateOf(null)
        private set

    /** The boundary whose card is open, or null. */
    var presented: Boundary? by mutableStateOf(null)
        private set

    sealed interface Boundary {
        /** A story chapter's end with a story chapter after it. */
        data class Chapter(val end: ReaderChapterEndFacts.ChapterEnd) : Boundary

        /** The publication's last page. */
        data object Publication : Boundary

        fun kind(isComplete: Boolean, copyBehind: Boolean): Kind = when (this) {
            is Chapter -> Kind.Chapter(end)
            Publication -> if (isComplete) Kind.Complete else Kind.CaughtUp(copyBehind)
        }

        companion object {
            /**
             * The boundary for the navigator's own viewport (iOS `viewportDidChange`): The End wins
             * over the end of its last chapter.
             */
            fun of(viewport: ReaderViewport?, spineCount: Int, sections: List<ReaderSection>): Boundary? = resolve(
                atPublicationEnd = EndOfWorkActions.isAtEndOfPublication(viewport, spineCount),
                endingSpineIndex = EndOfWorkActions.endingSpineIndex(viewport),
                sections = sections
            )

            fun resolve(
                atPublicationEnd: Boolean,
                endingSpineIndex: Int?,
                sections: List<ReaderSection>
            ): Boundary? {
                if (atPublicationEnd) return Publication
                return ReaderChapterEndFacts.chapterEnd(endingSpineIndex, sections)?.let(::Chapter)
            }
        }
    }

    sealed interface Kind {
        data class Chapter(val end: ReaderChapterEndFacts.ChapterEnd) : Kind
        data object Complete : Kind
        data class CaughtUp(val copyBehind: Boolean) : Kind

        val heading: String
            get() = when (this) {
                is Chapter -> ReaderChapterEndFacts.heading(end.storyChapter)
                Complete -> ReaderEndOfWorkFacts.heading(isComplete = true)
                is CaughtUp -> ReaderEndOfWorkFacts.heading(isComplete = false, copyBehind = copyBehind)
            }

        sealed interface Target {
            data class NextChapter(val spineIndex: Int) : Target
            data object Queue : Target
            data object Subscribe : Target
        }

        /** The card's one filled button. */
        fun target(hasQueue: Boolean, canSubscribe: Boolean, subscribed: Boolean): Target? = when {
            this is Chapter -> Target.NextChapter(end.nextSpineIndex)
            this is CaughtUp && canSubscribe && !subscribed -> Target.Subscribe
            else -> if (hasQueue) Target.Queue else null
        }
    }

    enum class Input { TAB, FORWARD }

    /** iOS `arrive(at:scrubbing:)`: a live slider jump must not tear down the panel under the finger. */
    fun arrive(end: Boundary?, scrubbing: Boolean = false) {
        boundary = end
        if (!scrubbing) settle()
    }

    /** iOS `settle()`: the slider was let go. */
    fun settle() {
        if (presented != boundary) dismiss()
    }

    fun dismiss() {
        presented = null
    }

    /** Returns a spine index only when the gesture should leave this chapter. */
    fun handle(input: Input, chapterCards: Boolean): Int? {
        val current = boundary ?: return null
        if (input == Input.FORWARD && current is Boundary.Chapter && (presented != null || !chapterCards)) {
            dismiss()
            return current.end.nextSpineIndex
        }
        presented = current
        return null
    }

    /** iOS `applyAllowsCard`: on a privacy relock the card's title, note and counts must go. */
    fun applyAllowsCard(allowsCard: Boolean) {
        if (!allowsCard) dismiss()
    }

    companion object {
        /** iOS `ReaderEndState.preferenceKey`: the same key, so backups and sync carry it. */
        const val PREFERENCE_KEY = "readerCardAtChapterEnds"
        const val DEFAULT_ENABLED = true

        /**
         * iOS `isForward`: page turns follow the publication's direction. A further upward drag
         * at the bottom is also forward in scrolling mode. Offsets and [threshold] are in dp
         * (iOS points).
         */
        fun isForward(dx: Float, dy: Float, rightToLeft: Boolean, scrolling: Boolean, threshold: Float = 32f): Boolean {
            val forward = if (rightToLeft) dx else -dx
            if (forward > max(threshold, abs(dy))) return true
            return scrolling && -dy > max(threshold, abs(dx))
        }

        /**
         * iOS `consumesForwardTurn`: a forward swipe, edge tap or key opens the card instead of
         * turning, when a card applies. Off, the chapter card's turn goes to the next spine item;
         * The End and caught-up still take it. [requireUnpresented] is the swipe, which only claims
         * the gesture that opens the card; a key or edge tap also continues a card already up,
         * including one the tab opened while chapter cards are off (T-688).
         */
        fun consumesForwardTurn(
            boundary: Boundary?,
            presented: Boundary?,
            chapterCards: Boolean,
            allowsCard: Boolean,
            hasPresentedFirstPage: Boolean,
            chromeBlocks: Boolean,
            editingSlider: Boolean,
            requireUnpresented: Boolean
        ): Boolean {
            if (!hasPresentedFirstPage || boundary == null || !allowsCard || chromeBlocks || editingSlider) return false
            if (presented != null) return !requireUnpresented
            if (boundary == Boundary.Publication) return true
            return chapterCards
        }

        /**
         * iOS `allowsCard(work:remote:gate:hideMature:)` for Android's reader, which has no AO3
         * listing beside the saved copy: the copy's own rating decides, as iOS
         * `PrivacyGate.isConcealed(SavedWork)` does. An adult rating (Not Rated included) is
         * covered; a blank rating covers an AO3-backed copy and leaves a local file with no AO3 id
         * uncovered. A reveal for this session lifts it. The display mode (blur or hide) does not
         * matter here.
         */
        fun allowsCard(work: SavedWork, privacy: PrivacySettings, reveal: PrivacyRevealState): Boolean =
            !isConcealed(work, privacy, reveal)

        /**
         * READ-18 fix round 1: whether the opener hides each non-final chapter's trailing end note.
         * iOS keys this on `chapterCards && allowsEndCard`, which includes this session's reveals,
         * so a reveal, and the relock every trip to the background brings, reopens the book.
         * Android keys it on the setting, Hide Mature and the work's own rating only: a work that
         * Hide Mature would cover keeps its notes on the page even while revealed (the card, when
         * a reveal allows it, shows the same note again), so a reveal or a relock never reflows
         * the book. Reverse: return `chapterCards && allowsCard(work, privacy, reveal)` and pass
         * the reveals back in.
         */
        fun hidesTrailingEndNotes(chapterCards: Boolean, work: SavedWork, privacy: PrivacySettings): Boolean =
            chapterCards && !isConcealed(work, privacy, PrivacyRevealState())

        /** iOS `bottomChromeLayer`'s end tab: a boundary on screen, no card up, a page shown, privacy allowing. */
        fun showsTab(boundary: Boundary?, presented: Boundary?, hasPresentedFirstPage: Boolean, allowsCard: Boolean): Boolean =
            boundary != null && presented == null && hasPresentedFirstPage && allowsCard

        /**
         * The card on screen, or null: one that privacy no longer allows is not drawn, and system
         * Back (iOS's edge swipe back) closes the card only while it is drawn.
         */
        fun presentedOnScreen(presented: Boundary?, allowsCard: Boolean): Boundary? = presented?.takeIf { allowsCard }

        /** iOS `allowsQueuedWork`: Up next may name a queued work only when that same gate would. */
        fun allowsQueuedWork(next: SavedWork, privacy: PrivacySettings, reveal: PrivacyRevealState): Boolean =
            !isConcealed(next, privacy, reveal)

        private fun isConcealed(work: SavedWork, privacy: PrivacySettings, reveal: PrivacyRevealState): Boolean {
            if (!privacy.hideMatureContent || reveal.isRevealed(work.id)) return false
            val blank = work.rating.isBlank()
            if (!blank) return LibraryPrivacy.isAdultRating(work.rating)
            return work.ao3WorkID != null || WorkTags.ao3WorkIdFromUrl(work.sourceUrl) != null
        }
    }
}

/**
 * iOS `ReaderEndPanelDrag` (T-687): a downward dismiss counts only when the drag began at the top
 * of the panel. A scroll that takes the drag over never ends it, so the next drag, which is not
 * continuing, samples the top again.
 */
class ReaderEndPanelDrag {
    var startedAtTop: Boolean? = null
        private set

    enum class Action { CLOSE, FORWARD }

    /** [continuing] is whether this drag has already been seen. A new drag has it false. */
    fun changed(atTop: Boolean, continuing: Boolean) {
        if (!continuing || startedAtTop == null) startedAtTop = atTop
    }

    /** The drag ended (or was cancelled). */
    fun stopped() {
        startedAtTop = null
    }

    /** Offsets in dp. */
    fun stopped(dx: Float, dy: Float, rightToLeft: Boolean, scrolling: Boolean): Action? {
        val started = startedAtTop == true
        stopped()
        if (started && dy > max(40f, abs(dx))) return Action.CLOSE
        if (ReaderEndState.isForward(dx, dy, rightToLeft, scrolling)) return Action.FORWARD
        return null
    }
}

/**
 * iOS `ReaderEndCardKey` (T-END3): a forward edge tap or key at an end. The navigator's turn proxy
 * calls [claim] at the press, so every input is read then: privacy, the setting, what is open over
 * the page. Nothing is captured when the navigator is built.
 */
object ReaderEndCardKey {
    sealed interface Result {
        /** The page turns. */
        data object Passed : Result

        /** The card opened, or the key was taken and did not move. */
        data object Consumed : Result

        /** The chapter card was already up (or the setting is off): go to this spine item. */
        data class Advanced(val spineIndex: Int) : Result
    }

    fun claim(
        endCard: ReaderEndState,
        allowsCard: Boolean,
        hasPresentedFirstPage: Boolean,
        chapterCards: Boolean,
        chromeBlocks: Boolean,
        editingSlider: Boolean,
        ingestionBlocked: Boolean
    ): Result {
        if (!ReaderEndState.consumesForwardTurn(
                boundary = endCard.boundary,
                presented = endCard.presented,
                chapterCards = chapterCards,
                allowsCard = allowsCard,
                hasPresentedFirstPage = hasPresentedFirstPage,
                chromeBlocks = chromeBlocks,
                editingSlider = editingSlider,
                requireUnpresented = false
            )
        ) return Result.Passed
        if (ingestionBlocked || endCard.boundary == null) return Result.Consumed
        val index = endCard.handle(ReaderEndState.Input.FORWARD, chapterCards) ?: return Result.Consumed
        return Result.Advanced(index)
    }
}
