package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.publicationProgress
import io.github.cidy02.kudos.core.model.readingProgress
import java.time.Instant
import java.time.ZoneId

/**
 * LIB-5, iOS `ReadingQueueSectionKind` (T-528): the four sections of a reading queue.
 * Only `new` and `inLine` are stored on the membership (`stateRaw`); Waiting and Finished are
 * derived from the work and never stored.
 */
enum class ReadingQueueSectionKind(val title: String) {
    New("New"),
    InLine("In line"),
    Waiting("Waiting"),
    Finished("Finished");

    /** iOS board (`Queue-Sections.dc.html`) caption under Waiting. */
    val subtitle: String?
        get() = if (this == Waiting) WAITING_CAPTION else null

    companion object {
        const val WAITING_CAPTION = "You are caught up. A work moves back to In line when a chapter posts."
    }
}

/** iOS `ReadingQueueSectionEntry`: one work in a partitioned queue. */
data class ReadingQueueSectionEntry(
    val membership: ReadingQueueMembership,
    val work: SavedWork,
    val section: ReadingQueueSectionKind,
    val hasNewChapter: Boolean
) {
    val id: String get() = work.id

    /** iOS `ReadingQueueMembership.originDisplayLine`: "From <label>" when a label was recorded. */
    val originDisplayLine: String?
        get() = ReadingQueueSections.originDisplayLine(membership)

    val originKind: String?
        get() = ReadingQueueMembershipStates.normalizedOrigin(
            membership.originKindRaw, membership.originSearchID, membership.originLabel
        )?.first
}

/** iOS `ReadingQueueSectionPartition`, with the lead In line entry split out as Up next. */
data class ReadingQueueSectionPartition(
    val new: List<ReadingQueueSectionEntry> = emptyList(),
    val upNext: ReadingQueueSectionEntry? = null,
    val inLineRest: List<ReadingQueueSectionEntry> = emptyList(),
    val waiting: List<ReadingQueueSectionEntry> = emptyList(),
    val finished: List<ReadingQueueSectionEntry> = emptyList()
) {
    val inLineAll: List<ReadingQueueSectionEntry>
        get() = listOfNotNull(upNext) + inLineRest

    val isEmpty: Boolean
        get() = new.isEmpty() && upNext == null && inLineRest.isEmpty() && waiting.isEmpty() && finished.isEmpty()

    /** Works in display order across the four sections. */
    val orderedWorks: List<SavedWork>
        get() = (new + inLineAll + waiting + finished).map { it.work }

    fun section(workId: String): ReadingQueueSectionKind? = when {
        new.any { it.id == workId } -> ReadingQueueSectionKind.New
        upNext?.id == workId || inLineRest.any { it.id == workId } -> ReadingQueueSectionKind.InLine
        waiting.any { it.id == workId } -> ReadingQueueSectionKind.Waiting
        finished.any { it.id == workId } -> ReadingQueueSectionKind.Finished
        else -> null
    }
}

/**
 * iOS `SavedWork.isCaughtUpOnWIP`: not complete, not finished, started, every posted chapter
 * reached (99 % of the last spine or the whole book read), and no newer chapter since
 * `knownChapterCount`.
 */
val SavedWork.isCaughtUpOnWip: Boolean
    get() = !isComplete &&
        !isFinished &&
        hasStartedReading &&
        postedChapterCount > 0 &&
        lastSpineIndex + 1 >= postedChapterCount &&
        (lastScrollFraction >= 0.99 || publicationProgress == 1.0) &&
        !hasUpdate

object ReadingQueueSections {
    /** iOS `ReadingQueueFacts.newBannerTitle`. */
    const val NEW_BANNER_TITLE = "New, not sorted yet"

    /**
     * iOS `ReadingQueueFacts.section(for:work:)`. Precedence: Finished (finished and complete),
     * Waiting (caught up on a WIP), In line (sorted, or a New WIP the reader had caught up on
     * before a chapter posted), New.
     */
    fun section(stateRaw: String, work: SavedWork): ReadingQueueSectionKind {
        val state = ReadingQueueMembershipStates.state(stateRaw)
        if (work.isFinished && work.isComplete) return ReadingQueueSectionKind.Finished
        if (work.isCaughtUpOnWip) return ReadingQueueSectionKind.Waiting
        val known = work.knownChapterCount ?: 0
        val returnedFromWaiting = state == ReadingQueueMembershipStates.NEW &&
            work.hasStartedReading &&
            work.hasUpdate &&
            known > 0 &&
            work.lastSpineIndex + 1 >= known
        if (state == ReadingQueueMembershipStates.IN_LINE || returnedFromWaiting) return ReadingQueueSectionKind.InLine
        return ReadingQueueSectionKind.New
    }

    /** iOS `ReadingQueueFacts.hasNewChapter(for:)`. */
    fun hasNewChapter(work: SavedWork): Boolean = !work.isFinished && work.hasUpdate

    /**
     * iOS `ReadingQueueFacts.partition(memberships:)`. [members] are in the queue's order
     * (sort order, then newest queued first); deleted works are skipped.
     */
    fun partition(members: List<Pair<ReadingQueueMembership, SavedWork>>): ReadingQueueSectionPartition {
        val new = mutableListOf<ReadingQueueSectionEntry>()
        val inLine = mutableListOf<ReadingQueueSectionEntry>()
        val waiting = mutableListOf<ReadingQueueSectionEntry>()
        val finished = mutableListOf<ReadingQueueSectionEntry>()
        for ((membership, work) in members) {
            if (work.isDeleted) continue
            val kind = section(membership.stateRaw, work)
            val entry = ReadingQueueSectionEntry(
                membership, work, kind,
                hasNewChapter = if (kind == ReadingQueueSectionKind.Finished) false else hasNewChapter(work)
            )
            when (kind) {
                ReadingQueueSectionKind.New -> new += entry
                ReadingQueueSectionKind.InLine -> inLine += entry
                ReadingQueueSectionKind.Waiting -> waiting += entry
                ReadingQueueSectionKind.Finished -> finished += entry
            }
        }
        val upNextIndex = inLine.indexOfFirst { !it.work.isFinished }
            .let { if (it < 0) (if (inLine.isEmpty()) -1 else 0) else it }
        return ReadingQueueSectionPartition(
            new = new,
            upNext = inLine.getOrNull(upNextIndex),
            inLineRest = inLine.filterIndexed { index, _ -> index != upNextIndex },
            waiting = waiting,
            finished = finished
        )
    }

    /** iOS `ReadingQueueFacts.upNext(inMemberships:)`: section-aware up next for queue cards and Home. */
    fun upNext(members: List<Pair<ReadingQueueMembership, SavedWork>>): Pair<SavedWork?, List<SavedWork>> {
        val split = partition(members)
        return split.upNext?.work to split.inLineRest.map { it.work }
    }

    /** iOS `ReadingQueueService.orderedMemberships` order: sort order, then most recently queued. */
    fun ordered(members: List<Pair<ReadingQueueMembership, SavedWork>>): List<Pair<ReadingQueueMembership, SavedWork>> =
        members.sortedWith(
            compareBy<Pair<ReadingQueueMembership, SavedWork>> { it.first.sortOrderInQueue }
                .thenByDescending { it.first.queuedAt }
        )

    /** iOS `ReadingQueueFacts.inLinePositions`: 1-based place within In line. */
    fun inLinePositions(works: List<SavedWork>): Map<String, Int> {
        val positions = LinkedHashMap<String, Int>()
        works.forEachIndexed { index, work -> positions.putIfAbsent(work.id, index + 1) }
        return positions
    }

    /** iOS `ReadingQueueMembershipOrigin.displayLine`. */
    fun originDisplayLine(membership: ReadingQueueMembership): String? =
        ReadingQueueMembershipStates.normalizedOrigin(
            membership.originKindRaw, membership.originSearchID, membership.originLabel
        )?.third?.let { "From $it" }

    /** iOS `ReadingQueueFacts.newBannerSubtitle(count:allAddedToday:fromFindMore:)`. */
    fun newBannerSubtitle(count: Int, allAddedToday: Boolean, fromFindMore: Boolean): String = when {
        allAddedToday && fromFindMore -> "Added today from Find More"
        allAddedToday -> "Added today"
        fromFindMore -> "Added from Find More"
        count == 1 -> "1 work waiting to sort"
        else -> "$count works waiting to sort"
    }

    /**
     * iOS `ReadingQueueFacts.newBannerSubtitle(for:now:calendar:)`: "today" in the device's zone;
     * Find More only when every work came from a search or a source.
     */
    fun newBannerSubtitle(
        entries: List<ReadingQueueSectionEntry>,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault()
    ): String {
        val today = now.atZone(zone).toLocalDate()
        val allAddedToday = entries.isNotEmpty() &&
            entries.all { it.membership.queuedAt.atZone(zone).toLocalDate() == today }
        val fromFindMore = entries.isNotEmpty() &&
            entries.all { it.originKind == "search" || it.originKind == "source" }
        return newBannerSubtitle(entries.size, allAddedToday, fromFindMore)
    }

    /** iOS `ReadingQueueFacts.finishedSectionCount`. */
    fun finishedSectionCount(count: Int): String = if (count == 1) "1 work" else "$count works"

    /** iOS New banner's accessibility label. */
    fun sortNewAccessibilityLabel(count: Int): String =
        if (count == 1) "Sort 1 new work" else "Sort $count new works"

    /**
     * iOS `ReadingQueueService.moveOffsets`: a single-step move clamped into the list.
     * Returns the target index in the list after the move (Kotlin's remove-then-insert), or null
     * when the clamp lands where the work already is.
     */
    fun moveTarget(currentIndex: Int, requestedIndex: Int, count: Int): Int? {
        if (count <= 0 || currentIndex !in 0 until count) return null
        val clamped = requestedIndex.coerceIn(0, count - 1)
        return if (clamped == currentIndex) null else clamped
    }

    /** iOS `ReadingQueueBrowser.moveStepAvailability`: whether Move Up / Move Down apply. */
    fun moveStepAvailability(index: Int?, count: Int): Pair<Boolean, Boolean> {
        if (index == null) return false to false
        return (moveTarget(index, index - 1, count) != null) to (moveTarget(index, index + 1, count) != null)
    }

    /**
     * iOS `LibraryWorkSwipePrivacy.reorderTargets`: puts a permutation of the movable works
     * ([requested]) into their existing slots of [allIds]. Null when [requested] is not exactly
     * the movable set.
     */
    fun reorderTargets(requested: List<String>, allIds: List<String>, movable: List<String>): List<String>? {
        val movableSet = movable.toSet()
        if (requested.size != movableSet.size || requested.toSet() != movableSet || !allIds.containsAll(movableSet)) {
            return null
        }
        val replacements = requested.iterator()
        return allIds.map { if (it in movableSet && replacements.hasNext()) replacements.next() else it }
    }

    /** iOS `ReadingQueueFacts.minutesLeft(for:)` at 200 words a minute. */
    fun minutesLeft(work: SavedWork): Double? {
        if (work.wordCount <= 0) return null
        val total = work.wordCount / 200.0
        val unread = when {
            work.isFinished -> 0.0
            !work.hasStartedReading -> 1.0
            else -> (1.0 - (work.readingProgress ?: 0.0).coerceIn(0.0, 1.0)).coerceAtLeast(0.0)
        }
        return total * unread
    }

    /** iOS `ReadingQueueFacts.readingTimeEstimate(minutes:)`: "about 35 min", "about 1 h 30 min". */
    fun readingTimeEstimate(minutes: Double): String? {
        if (minutes <= 0.0) return null
        val rounded = maxOf(5, Math.round(minutes / 5.0).toInt() * 5)
        val hours = rounded / 60
        val remainder = rounded % 60
        if (hours > 0) return "about $hours h" + if (remainder > 0) " $remainder min" else ""
        return "about $rounded min"
    }

    /** iOS `HomeQueueRow.resolveState` empty label for a custom queue with no up next. */
    fun homeEmptyLabel(partition: ReadingQueueSectionPartition): String = when {
        partition.new.isNotEmpty() ->
            if (partition.new.size == 1) "1 new to sort" else "${partition.new.size} new to sort"
        partition.waiting.isNotEmpty() -> "Waiting for new chapters"
        else -> "All finished"
    }
}
