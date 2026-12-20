package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** LIB-5: the four queue sections, board copy and the Sort New session (pure parts). */
class ReadingQueueSectionsTest {
    private val now = Instant.parse("2026-11-16T12:00:00Z")

    private fun work(
        id: String,
        chapters: String = "1/1",
        isComplete: Boolean = true,
        isFinished: Boolean = false,
        known: Int? = null,
        spine: Int = 0,
        scroll: Double = 0.0
    ) = SavedWork(
        id = id, title = id, author = "Author", chapters = chapters, isComplete = isComplete,
        isFinished = isFinished, knownChapterCount = known, lastSpineIndex = spine, lastScrollFraction = scroll,
        dateAdded = now
    )

    private fun member(
        work: SavedWork,
        state: String = ReadingQueueMembershipStates.IN_LINE,
        order: Int = 0,
        originKind: String? = null,
        queuedAt: Instant = now
    ) = ReadingQueueMembership(
        id = "m-${work.id}", queueID = "q", workID = work.id, queuedAt = queuedAt, sortOrderInQueue = order,
        stateRaw = state, stateWasRecorded = state != ReadingQueueMembershipStates.IN_LINE, originKindRaw = originKind
    ) to work

    // iOS ReadingQueueSectionsTests.existingMembershipDefaultsToInLineAndNoOrigin
    @Test
    fun existingMembershipDefaultsToInLineAndAnUnknownStateReadsAsInLine() {
        val legacy = work("legacy")
        val membership = ReadingQueueMembership(queueID = "q", workID = legacy.id)
        assertEquals("inLine", membership.stateRaw)
        assertFalse(membership.stateWasRecorded)
        assertNull(ReadingQueueSections.originDisplayLine(membership))
        val partition = ReadingQueueSections.partition(listOf(membership.copy(stateRaw = "unknownFutureState") to legacy))
        assertTrue(partition.new.isEmpty())
        assertEquals(legacy.id, partition.upNext?.id)
        assertTrue(partition.inLineRest.isEmpty() && partition.waiting.isEmpty() && partition.finished.isEmpty())
    }

    // iOS ReadingQueueSectionsTests.derivedTransitionsBetweenInLineWaitingNewChapterAndFinished
    @Test
    fun derivedTransitionsBetweenInLineWaitingNewChapterAndFinished() {
        var wip = work("wip", chapters = "3/?", isComplete = false, known = 3)
        fun split() = ReadingQueueSections.partition(listOf(member(wip)))
        assertEquals("wip", split().upNext?.id)
        assertFalse(split().upNext!!.hasNewChapter)

        wip = wip.copy(lastSpineIndex = 2, lastScrollFraction = 1.0)
        assertTrue(split().inLineAll.isEmpty())
        assertEquals(listOf("wip"), split().waiting.map { it.id })

        wip = wip.copy(chapters = "4/?")
        assertTrue(split().waiting.isEmpty())
        assertEquals("wip", split().upNext?.id)
        assertTrue(split().upNext!!.hasNewChapter)

        wip = wip.copy(knownChapterCount = 4, lastSpineIndex = 3, lastScrollFraction = 1.0)
        assertEquals(listOf("wip"), split().waiting.map { it.id })
        assertFalse(split().waiting[0].hasNewChapter)

        val done = work("done", chapters = "5/5", isFinished = true)
        val manualWip = work("manual", chapters = "2/?", isComplete = false, isFinished = true)
        val all = ReadingQueueSections.partition(listOf(member(wip), member(done, order = 1), member(manualWip, order = 2)))
        assertEquals(listOf("done"), all.finished.map { it.id })
        assertEquals(listOf("wip"), all.waiting.map { it.id })
        assertEquals(listOf("manual"), all.inLineAll.map { it.id })
    }

    // iOS ReadingQueueSectionsTests.newWIPReturningFromWaitingEvenWhenFinalChapterCompletesItEntersInLine
    @Test
    fun aNewWipReturningFromWaitingEntersInLineEvenWhenItsLastChapterCompletesIt() {
        var completed = work("w", chapters = "3/?", isComplete = false, known = 3, spine = 2, scroll = 1.0)
        fun split() = ReadingQueueSections.partition(listOf(member(completed, ReadingQueueMembershipStates.NEW)))
        assertEquals(listOf("w"), split().waiting.map { it.id })
        completed = completed.copy(chapters = "4/4", isComplete = true)
        assertTrue(split().waiting.isEmpty() && split().new.isEmpty() && split().finished.isEmpty())
        assertEquals(listOf("w"), split().inLineAll.map { it.id })
        assertTrue(split().upNext!!.hasNewChapter)
        completed = completed.copy(isFinished = true)
        assertEquals(listOf("w"), split().finished.map { it.id })
        assertFalse(split().finished[0].hasNewChapter)
    }

    // iOS ReadingQueueSectionsTests.homeAndQueueCardUpNextIgnoresNewAndWaiting...
    @Test
    fun upNextIgnoresNewAndWaitingWorks() {
        val members = listOf(
            member(work("new"), ReadingQueueMembershipStates.NEW, 0),
            member(work("waiting", "3/?", false, known = 3, spine = 2, scroll = 1.0), order = 1),
            member(work("first"), order = 2),
            member(work("second"), order = 3)
        )
        val (upNext, inLine) = ReadingQueueSections.upNext(members)
        assertEquals("first", upNext?.id)
        assertEquals(listOf("second"), inLine.map { it.id })
        val partition = ReadingQueueSections.partition(members)
        assertEquals(listOf("new", "first", "second", "waiting"), partition.orderedWorks.map { it.id })
        assertEquals(ReadingQueueSectionKind.Waiting, partition.section("waiting"))
    }

    // iOS ReadingQueueSectionsTests: In line whose works are all finished (incomplete) still has a lead.
    @Test
    fun upNextFallsBackToTheFirstInLineWhenEveryInLineWorkIsFinished() {
        val a = work("a", "2/?", false, isFinished = true)
        val b = work("b", "2/?", false, isFinished = true)
        val partition = ReadingQueueSections.partition(listOf(member(a), member(b, order = 1)))
        assertEquals("a", partition.upNext?.id)
        assertEquals(listOf("b"), partition.inLineRest.map { it.id })
    }

    // iOS QueueBoardCopyTests.newSectionBannerAndFinishedDisclosureMatchSectionsBoard
    @Test
    fun newSectionBannerAndFinishedDisclosureMatchTheSectionsBoard() {
        assertEquals("New, not sorted yet", ReadingQueueSections.NEW_BANNER_TITLE)
        assertEquals("Added today from Find More", ReadingQueueSections.newBannerSubtitle(7, true, true))
        assertEquals("Added today", ReadingQueueSections.newBannerSubtitle(3, true, false))
        assertEquals("Added from Find More", ReadingQueueSections.newBannerSubtitle(4, false, true))
        assertEquals("1 work waiting to sort", ReadingQueueSections.newBannerSubtitle(1, false, false))
        assertEquals("5 works waiting to sort", ReadingQueueSections.newBannerSubtitle(5, false, false))
        assertEquals("1 work", ReadingQueueSections.finishedSectionCount(1))
        assertEquals("2 works", ReadingQueueSections.finishedSectionCount(2))
        assertEquals("You are caught up. A work moves back to In line when a chapter posts.",
            ReadingQueueSectionKind.Waiting.subtitle)
        assertNull(ReadingQueueSectionKind.New.subtitle)
    }

    // iOS QueueBoardCopyTests.newBannerDoesNotClaimFindMoreUnlessEveryWorkCameFromIt
    @Test
    fun newBannerDoesNotClaimFindMoreUnlessEveryWorkCameFromIt() {
        val earlier = now.minusSeconds(3 * 24 * 3600)
        fun entries(vararg pairs: Pair<String, Instant>) = ReadingQueueSections.partition(
            pairs.mapIndexed { index, (kind, at) ->
                member(work("w$index"), ReadingQueueMembershipStates.NEW, index, kind, at)
            }
        ).new
        assertEquals("Added today", ReadingQueueSections.newBannerSubtitle(
            entries("search" to now, "manual" to now), now, ZoneOffset.UTC))
        assertEquals("Added from Find More", ReadingQueueSections.newBannerSubtitle(
            entries("search" to earlier, "source" to earlier), now, ZoneOffset.UTC))
        assertEquals("Added today from Find More", ReadingQueueSections.newBannerSubtitle(
            entries("search" to now, "source" to now), now, ZoneOffset.UTC))
        assertEquals("2 works waiting to sort", ReadingQueueSections.newBannerSubtitle(
            entries("manual" to earlier, "link" to earlier), now, ZoneOffset.UTC))
    }

    @Test
    fun originDisplayLineIsFromTheTrimmedLabel() {
        val membership = ReadingQueueMembership(queueID = "q", workID = "w", originKindRaw = "search", originLabel = "  Holmes casefic ")
        assertEquals("From Holmes casefic", ReadingQueueSections.originDisplayLine(membership))
        assertNull(ReadingQueueSections.originDisplayLine(membership.copy(originLabel = "  ")))
    }

    // iOS ReadingQueueTests.moveOffsets* (the In line Move Up / Move Down steps)
    @Test
    fun moveTargetClampsAndIsANoOpAtTheEnds() {
        assertEquals(2, ReadingQueueSections.moveTarget(0, 2, 4))
        assertEquals(1, ReadingQueueSections.moveTarget(3, 1, 4))
        assertEquals(3, ReadingQueueSections.moveTarget(1, 99, 4))
        assertEquals(0, ReadingQueueSections.moveTarget(2, -99, 4))
        assertNull(ReadingQueueSections.moveTarget(2, 2, 4))
        assertNull(ReadingQueueSections.moveTarget(0, -1, 4))
        assertNull(ReadingQueueSections.moveTarget(3, 4, 4))
        assertNull(ReadingQueueSections.moveTarget(0, 0, 0))
        assertEquals(false to true, ReadingQueueSections.moveStepAvailability(0, 3))
        assertEquals(true to false, ReadingQueueSections.moveStepAvailability(2, 3))
        assertEquals(false to false, ReadingQueueSections.moveStepAvailability(null, 3))
        assertEquals(false to false, ReadingQueueSections.moveStepAvailability(0, 1))
    }

    // iOS LibraryWorkSwipePrivacy.reorderTargets via ReadingQueueSectionsTests (trailing sections keep slots)
    @Test
    fun reorderTargetsMovesInLineWorksWithinTheirOwnSlots() {
        val all = listOf("new", "a", "waiting", "b", "c")
        assertEquals(listOf("new", "c", "waiting", "a", "b"),
            ReadingQueueSections.reorderTargets(listOf("c", "a", "b"), all, listOf("a", "b", "c")))
        assertNull(ReadingQueueSections.reorderTargets(listOf("a", "b"), all, listOf("a", "b", "c")))
        assertNull(ReadingQueueSections.reorderTargets(listOf("a", "b", "x"), all, listOf("a", "b", "c")))
    }

    // iOS HomeView `HomeQueueRow.resolveState`
    @Test
    fun homeRowEmptyLabelNamesNewThenWaitingThenAllFinished() {
        val waiting = work("waiting", "3/?", false, known = 3, spine = 2, scroll = 1.0)
        val finished = work("finished", isFinished = true)
        fun label(vararg members: Pair<ReadingQueueMembership, SavedWork>) =
            ReadingQueueSections.homeEmptyLabel(ReadingQueueSections.partition(members.toList()))
        assertEquals("1 new to sort", label(member(work("n"), ReadingQueueMembershipStates.NEW), member(waiting, order = 1)))
        assertEquals("2 new to sort", label(
            member(work("n1"), ReadingQueueMembershipStates.NEW), member(work("n2"), ReadingQueueMembershipStates.NEW, 1)))
        assertEquals("Waiting for new chapters", label(member(waiting), member(finished, order = 1)))
        assertEquals("All finished", label(member(finished)))
    }

    // iOS QueueSortNewTests.sessionCountsProgressSegmentsAndSubtitle
    @Test
    fun sessionCountsProgressSegmentsAndSubtitle() {
        val ids = listOf("a", "b", "c", "d")
        val session = QueueSortSession("q", ids + "a")
        assertEquals(4, session.total)
        assertEquals("1 of 4 · Summer Reading", session.subtitle("Summer Reading"))
        assertEquals(listOf(QueueSortSession.Segment.Current) + List(3) { QueueSortSession.Segment.Upcoming }, session.segments)
        assertFalse(session.canUndo)

        val keep = QueueSortRecord("a", "wa", QueueSortAction.Keep)
        session.record(keep)
        session.record(keep) // only the current membership can be recorded
        session.record(QueueSortRecord.skip("b"))
        assertEquals(2, session.sortedCount)
        assertEquals("c", session.currentMembershipID)
        assertEquals("d", session.nextMembershipID)
        assertEquals(
            listOf(QueueSortSession.Segment.Sorted, QueueSortSession.Segment.Sorted,
                QueueSortSession.Segment.Current, QueueSortSession.Segment.Upcoming),
            session.segments
        )
        assertEquals("2 of 4 sorted", session.progressAccessibilityLabel)
        assertEquals(1, session.count(QueueSortAction.Keep))
        assertEquals(0, session.count(QueueSortAction.Later))
        assertEquals(keep, session.popLast())
        assertEquals("a", session.currentMembershipID)
        assertNull(session.popLast())
    }

    // iOS QueueSortNewTests.footerLineFollowsBoardCopy
    @Test
    fun footerLineFollowsBoardCopy() {
        assertEquals("About 35 min to read · found by Holmes casefic under 20k",
            QueueSortSession.footerLine(37.0, "Holmes casefic under 20k"))
        assertNull(QueueSortSession.footerLine(null, "  "))
        assertEquals("About 1 h 30 min to read", QueueSortSession.footerLine(90.0, null))
    }

    // iOS QueueSortNewTests.swipeRequiresClearHorizontalIntent
    @Test
    fun swipeRequiresClearHorizontalIntent() {
        assertFalse(QueueSortSwipe.isHorizontalIntent(-115f, -260f))
        assertEquals(0f, QueueSortSwipe.dragOffset(-115f, -260f))
        assertNull(QueueSortSwipe.decision(-115f, -260f))
        assertFalse(QueueSortSwipe.isHorizontalIntent(120f, 100f))
        assertNull(QueueSortSwipe.decision(120f, 100f))
        assertEquals(80f, QueueSortSwipe.dragOffset(80f, 10f))
        assertNull(QueueSortSwipe.decision(80f, 10f))
        assertEquals(QueueSortAction.Keep, QueueSortSwipe.decision(120f, 20f))
        assertEquals(-120f, QueueSortSwipe.dragOffset(-120f, -30f))
        assertEquals(QueueSortAction.Drop, QueueSortSwipe.decision(-120f, -30f))
    }

    // iOS QueueSortNewTests.voiceOverAnnouncementsDescribeActionAndHideConcealedTitles
    @Test
    fun announcementsDescribeTheActionAndHideConcealedTitles() {
        val session = QueueSortSession("q", listOf("a", "b", "c"))
        session.record(QueueSortRecord("a", "wa", QueueSortAction.Keep))
        assertEquals("Kept. Next: Second Fic, 2 of 3.", session.announcement(QueueSortAction.Keep, "Second Fic", false))
        assertEquals("Left for later. Next: hidden mature work, 2 of 3.",
            session.announcement(QueueSortAction.Later, "Secret", true))
        assertEquals("Dropped. All sorted.", session.announcement(QueueSortAction.Drop, null, false))
        assertEquals("Undone. First Fic, 2 of 3.", session.undoAnnouncement("First Fic", false))
        assertEquals("Undone. Hidden mature work, 2 of 3.", session.undoAnnouncement("Secret", true))
        assertEquals(
            "1 newer step was on a work hidden by your mature content privacy settings, so Undo went back " +
                "to the step before and left it as decided.",
            QueueSortSession.skippedHiddenNotice(1)
        )
    }
}
