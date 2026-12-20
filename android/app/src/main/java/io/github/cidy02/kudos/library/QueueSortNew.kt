package io.github.cidy02.kudos.library

import androidx.room.withTransaction
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.works.WorkTags
import java.time.Duration
import java.time.Instant
import kotlin.math.abs

/**
 * LIB-5, iOS `QueueSortNew.swift` (T-529 Sort New, board `Queue-Sort`): one decision on one New
 * work. Keep sorts it into In line, Later leaves it in New, Drop takes it out of the queue (a
 * queue-only work goes to Recently Deleted; a Library work stays in the Library).
 */
enum class QueueSortAction { Keep, Later, Drop }

/** iOS `QueueSortMembershipSnapshot`: a membership's stored fields before a decision. */
data class QueueSortMembershipSnapshot(
    val id: String,
    val queuedAt: Instant,
    val sortOrderInQueue: Int,
    val note: String,
    val stateRaw: String,
    val stateWasRecorded: Boolean,
    val originKindRaw: String?,
    val originSearchID: String?,
    val originLabel: String?
) {
    constructor(membership: ReadingQueueMembership) : this(
        membership.id, membership.queuedAt, membership.sortOrderInQueue, membership.note,
        membership.stateRaw, membership.stateWasRecorded, membership.originKindRaw,
        membership.originSearchID, membership.originLabel
    )
}

/** iOS `QueueSortTombstoneStamp`: the tombstone a Drop wrote, so Undo only retracts that one. */
data class QueueSortTombstoneStamp(
    val id: String,
    val lastModifiedAt: Instant,
    val deletedOnDeviceID: String,
    val signerPublicKey: String,
    val signature: String
) {
    constructor(tombstone: SyncTombstone) : this(
        tombstone.id, tombstone.lastModifiedAt, tombstone.deletedOnDeviceID,
        tombstone.signerPublicKey, tombstone.signature
    )

    /** Tolerates 1 ms of archive rounding; any other change (a peer's overwrite) does not match. */
    fun matches(tombstone: SyncTombstone): Boolean =
        tombstone.id == id &&
            tombstone.deletedOnDeviceID == deletedOnDeviceID &&
            tombstone.signerPublicKey == signerPublicKey &&
            tombstone.signature == signature &&
            abs(Duration.between(tombstone.lastModifiedAt, lastModifiedAt).toMillis()) <= 1
}

/** iOS `QueueSortKeepOutcome`: the three fields Keep wrote. */
data class QueueSortKeepOutcome(val stateRaw: String, val stateWasRecorded: Boolean, val sortOrderInQueue: Int)

/** iOS `QueueSortDropOutcome`: what Drop changed, with the stamps it wrote. */
data class QueueSortDropOutcome(
    val sentWorkToRecentlyDeleted: Boolean,
    val preservationStatusRaw: String?,
    val preservedAt: Instant?,
    val workDeletedAt: Instant?,
    val membershipTombstone: QueueSortTombstoneStamp?,
    val workTombstone: QueueSortTombstoneStamp?,
    /** Tombstones for this membership or work that already existed when Drop ran. */
    val priorTombstones: List<QueueSortTombstoneStamp>
)

/** iOS `QueueSortRecord`: one decision of a session and what it changed. */
data class QueueSortRecord(
    val membershipID: String,
    val workID: String,
    val action: QueueSortAction,
    val before: QueueSortMembershipSnapshot? = null,
    val keepOutcome: QueueSortKeepOutcome? = null,
    val dropOutcome: QueueSortDropOutcome? = null,
    /** The membership left the queue some other way before it came up. */
    val skipped: Boolean = false,
    /** Undo was refused because the record changed elsewhere. */
    val undoBlocked: Boolean = false
) {
    val sentWorkToRecentlyDeleted: Boolean get() = dropOutcome?.sentWorkToRecentlyDeleted ?: false
    val isUndoable: Boolean get() = !skipped && !undoBlocked

    companion object {
        fun skip(membershipID: String) =
            QueueSortRecord(membershipID, membershipID, QueueSortAction.Later, skipped = true)
    }
}

/** iOS `QueueSortUndoResult`. */
sealed class QueueSortUndoResult {
    data class Undone(val record: QueueSortRecord) : QueueSortUndoResult()
    data class UndoneSkippingHidden(val record: QueueSortRecord, val skippedHidden: Int) : QueueSortUndoResult()
    data class Hidden(val record: QueueSortRecord) : QueueSortUndoResult()
    data class Blocked(val record: QueueSortRecord) : QueueSortUndoResult()
    data class SaveFailed(val record: QueueSortRecord) : QueueSortUndoResult()
    object NothingToUndo : QueueSortUndoResult()

    val undoneRecord: QueueSortRecord?
        get() = when (this) {
            is Undone -> record
            is UndoneSkippingHidden -> record
            else -> null
        }
}

/** iOS `QueueSortSwipe`: only a clear horizontal swipe tilts or decides the card. */
object QueueSortSwipe {
    /** Past this travel (dp), letting go decides: right keeps, left drops. */
    const val THRESHOLD = 110f
    const val HORIZONTAL_INTENT_RATIO = 1.5f

    fun isHorizontalIntent(dx: Float, dy: Float): Boolean {
        val x = abs(dx)
        return x > 0f && x >= abs(dy) * HORIZONTAL_INTENT_RATIO
    }

    fun dragOffset(dx: Float, dy: Float): Float = if (isHorizontalIntent(dx, dy)) dx else 0f

    fun decision(dx: Float, dy: Float): QueueSortAction? {
        if (!isHorizontalIntent(dx, dy)) return null
        if (dx > THRESHOLD) return QueueSortAction.Keep
        if (dx < -THRESHOLD) return QueueSortAction.Drop
        return null
    }
}

/**
 * iOS `QueueSortSession`: the cursor through a queue's New works, captured in queue order when the
 * session opens. Mutable, as the Swift value is mutated in place; the screen redraws on [version].
 */
class QueueSortSession(
    val queueID: String,
    membershipIDs: List<String>,
    /** Real sessions sort only New memberships and skip any moved to In line elsewhere. */
    val requiresNewState: Boolean = true
) {
    enum class Segment { Sorted, Current, Upcoming }

    val membershipIDs: List<String> = membershipIDs.distinct()
    private val _history = mutableListOf<QueueSortRecord>()
    val history: List<QueueSortRecord> get() = _history
    private val _unrevisitable = mutableSetOf<String>()
    val unrevisitableIDs: Set<String> get() = _unrevisitable
    private val _passedOverHidden = mutableListOf<QueueSortRecord>()
    val passedOverHidden: List<QueueSortRecord> get() = _passedOverHidden

    /** Bumped on every change, for Compose. */
    var version: Int = 0
        private set

    val total: Int get() = membershipIDs.size
    val sortedCount: Int get() = _history.size
    val isFinished: Boolean get() = _history.size >= membershipIDs.size
    val lastUndoableIndex: Int? get() = _history.indexOfLast { it.isUndoable }.takeIf { it >= 0 }
    val canUndo: Boolean get() = lastUndoableIndex != null || _passedOverHidden.any { it.isUndoable }
    val currentMembershipID: String? get() = if (isFinished) null else membershipIDs[_history.size]
    val nextMembershipID: String? get() = membershipIDs.getOrNull(_history.size + 1)

    /** 1-based place of the work on screen; [total] once finished. */
    val position: Int get() = minOf(_history.size + 1, total)

    /** iOS board subtitle: "3 of 7 · Summer Reading". */
    fun subtitle(queueName: String): String = "$position of $total · $queueName"

    val segments: List<Segment>
        get() = membershipIDs.indices.map { index ->
            when {
                index < _history.size -> Segment.Sorted
                index == _history.size -> Segment.Current
                else -> Segment.Upcoming
            }
        }

    fun count(action: QueueSortAction): Int = _history.count { it.action == action && !it.skipped }

    val progressAccessibilityLabel: String get() = "$sortedCount of $total sorted"

    fun announcement(after: QueueSortAction, nextTitle: String?, nextIsConcealed: Boolean): String {
        val verb = when (after) {
            QueueSortAction.Keep -> "Kept"
            QueueSortAction.Later -> "Left for later"
            QueueSortAction.Drop -> "Dropped"
        }
        return "$verb. ${nextCardAnnouncement(nextTitle, nextIsConcealed, prefixNext = true)}"
    }

    fun undoAnnouncement(nextTitle: String?, nextIsConcealed: Boolean): String =
        "Undone. ${nextCardAnnouncement(nextTitle, nextIsConcealed, prefixNext = false)}"

    private fun nextCardAnnouncement(title: String?, isConcealed: Boolean, prefixNext: Boolean): String {
        if (isConcealed) {
            val label = if (prefixNext) "Next: hidden mature work" else "Hidden mature work"
            return "$label, $position of $total."
        }
        if (title.isNullOrEmpty()) return "All sorted."
        val label = if (prefixNext) "Next: $title" else title
        return "$label, $position of $total."
    }

    fun record(record: QueueSortRecord) {
        if (record.membershipID != currentMembershipID) return
        _passedOverHidden.removeAll { it.membershipID == record.membershipID }
        _history += record
        version += 1
    }

    /** Pops back to, and returns, the last undoable decision. */
    fun popLast(): QueueSortRecord? {
        val index = lastUndoableIndex ?: return null
        val record = _history[index]
        popFrom(index)
        return record
    }

    fun popFrom(index: Int) {
        if (index !in _history.indices) return
        while (_history.size > index) _history.removeAt(_history.lastIndex)
        version += 1
    }

    fun popFrom(index: Int, keepingHidden: List<QueueSortRecord>) {
        popFrom(index)
        _passedOverHidden.addAll(0, keepingHidden)
        version += 1
    }

    fun removePassedOver(membershipID: String) {
        _passedOverHidden.removeAll { it.membershipID == membershipID }
        version += 1
    }

    fun markUndoBlocked(index: Int) {
        if (index !in _history.indices) return
        _history[index] = _history[index].copy(undoBlocked = true)
        _unrevisitable += _history[index].membershipID
        version += 1
    }

    companion object {
        /** iOS `skippedHiddenNotice`. */
        fun skippedHiddenNotice(count: Int): String {
            val steps = if (count == 1) "1 newer step was" else "$count newer steps were"
            val works = if (count == 1) "a work" else "works"
            return "$steps on $works hidden by your mature content privacy settings, so Undo went back " +
                "to the step before and left ${if (count == 1) "it" else "them"} as decided."
        }

        /** iOS `footerLine`: "About 35 min to read · found by Holmes casefic". */
        fun footerLine(minutes: Double?, originLabel: String?): String? {
            val parts = mutableListOf<String>()
            minutes?.let { ReadingQueueSections.readingTimeEstimate(it) }?.let { estimate ->
                parts += estimate.replaceFirstChar { it.uppercase() } + " to read"
            }
            originLabel?.trim()?.takeIf { it.isNotEmpty() }?.let { parts += "found by $it" }
            return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
        }
    }
}

/**
 * iOS `enum QueueSortNew`: applies and undoes decisions through the queue repository. Undo
 * restores only what that decision changed, and after a Drop brings a work back from Recently
 * Deleted only when nothing newer happened to it on this or another device.
 */
class QueueSortNewEngine internal constructor(
    private val database: KudosDatabase,
    private val repository: ReadingQueueRepository,
    private val clock: () -> Instant
) {
    private val queueDao = database.readingQueueDao()
    private val workDao = database.workDao()
    private val tombstoneDao = database.syncTombstoneDao()

    /** iOS `membership(_:in:)`: the live membership while queue and work are live. */
    suspend fun membership(id: String, queueId: String): Pair<ReadingQueueMembership, SavedWork>? {
        val queue = queueDao.getQueueById(queueId) ?: return null
        if (queue.isDeleted) return null
        val membership = queueDao.getMembershipById(id)?.toDomain() ?: return null
        if (membership.queueID != queueId) return null
        val work = workDao.getById(membership.workID)?.toDomain() ?: return null
        if (work.isDeleted) return null
        return membership to work
    }

    /** iOS `actionableMemberships`: the ids still New, live and allowed, in queue order. */
    suspend fun actionableMemberships(
        ids: List<String>,
        queueId: String,
        allowsWork: (SavedWork) -> Boolean
    ): List<ReadingQueueMembership> {
        val queue = queueDao.getQueueById(queueId) ?: return emptyList()
        if (queue.isDeleted) return emptyList()
        val items = repository.listWorks(queueId).mapNotNull { item -> item.work?.let { item.membership to it } }
        val byId = ReadingQueueSections.ordered(items).associateBy { it.first.id }
        return ids.mapNotNull { id ->
            val (membership, work) = byId[id] ?: return@mapNotNull null
            membership.takeIf { it.stateRaw == ReadingQueueMembershipStates.NEW && allowsWork(work) }
        }
    }

    /** iOS `apply(_:session:...)`: applies and records [action] on the session's current work. */
    suspend fun apply(
        action: QueueSortAction,
        session: QueueSortSession,
        queueId: String,
        expectedMembershipID: String? = null,
        expectedWorkID: String? = null,
        allowsWork: (SavedWork) -> Boolean = { true }
    ): Boolean {
        if (queueId != session.queueID) return false
        val id = session.currentMembershipID ?: return false
        if (expectedMembershipID != null && expectedMembershipID != id) return false
        val record = apply(action, id, expectedWorkID, session.requiresNewState, queueId, allowsWork) ?: return false
        session.record(record)
        return true
    }

    /** iOS `skipMissing`: steps over works that left, moved out of New, or became hidden. */
    suspend fun skipMissing(session: QueueSortSession, queueId: String, isVisible: (SavedWork) -> Boolean = { true }) {
        while (true) {
            val id = session.currentMembershipID ?: return
            val live = if (id in session.unrevisitableIDs) null else membership(id, queueId)
            val ok = live != null &&
                (!session.requiresNewState || live.first.stateRaw == ReadingQueueMembershipStates.NEW) &&
                isVisible(live.second)
            if (ok) return
            session.record(QueueSortRecord.skip(id))
        }
    }

    /** iOS `undo(session:...)`: undoes the newest undoable step, passing over hidden ones. */
    suspend fun undo(
        session: QueueSortSession,
        queueId: String,
        isVisible: (SavedWork) -> Boolean = { true }
    ): QueueSortUndoResult {
        if (queueId != session.queueID || !session.canUndo) return QueueSortUndoResult.NothingToUndo
        var firstHidden: QueueSortRecord? = null
        val hiddenRecords = mutableListOf<QueueSortRecord>()
        for (record in session.passedOverHidden.toList().filter { it.isUndoable }) {
            when (undoOutcome(record, queueId, session.requiresNewState, isVisible)) {
                is QueueSortUndoResult.Undone, is QueueSortUndoResult.UndoneSkippingHidden -> {
                    session.removePassedOver(record.membershipID)
                    skipMissing(session, queueId, isVisible)
                    return QueueSortUndoResult.Undone(record)
                }
                is QueueSortUndoResult.Hidden -> if (firstHidden == null) firstHidden = record
                is QueueSortUndoResult.SaveFailed -> return QueueSortUndoResult.SaveFailed(record)
                is QueueSortUndoResult.Blocked -> {
                    session.removePassedOver(record.membershipID)
                    return QueueSortUndoResult.Blocked(record)
                }
                QueueSortUndoResult.NothingToUndo -> return QueueSortUndoResult.NothingToUndo
            }
        }
        for (index in session.history.indices.reversed()) {
            val record = session.history[index]
            if (!record.isUndoable) continue
            when (undoOutcome(record, queueId, session.requiresNewState, isVisible)) {
                is QueueSortUndoResult.Undone, is QueueSortUndoResult.UndoneSkippingHidden -> {
                    session.popFrom(index, hiddenRecords.reversed())
                    skipMissing(session, queueId, isVisible)
                    return if (hiddenRecords.isEmpty()) {
                        QueueSortUndoResult.Undone(record)
                    } else {
                        QueueSortUndoResult.UndoneSkippingHidden(record, hiddenRecords.size)
                    }
                }
                is QueueSortUndoResult.Hidden -> {
                    if (firstHidden == null) firstHidden = record
                    hiddenRecords += record
                }
                is QueueSortUndoResult.SaveFailed -> return QueueSortUndoResult.SaveFailed(record)
                is QueueSortUndoResult.Blocked -> {
                    session.markUndoBlocked(index)
                    skipMissing(session, queueId, isVisible)
                    return QueueSortUndoResult.Blocked(record)
                }
                QueueSortUndoResult.NothingToUndo -> return QueueSortUndoResult.NothingToUndo
            }
        }
        return firstHidden?.let { QueueSortUndoResult.Hidden(it) } ?: QueueSortUndoResult.NothingToUndo
    }

    private suspend fun isSmartOrGone(queueId: String): Boolean {
        val queue = queueDao.getQueueById(queueId) ?: return true
        return queue.isDeleted || queue.kindRaw == ReadingQueueKind.SMART
    }

    suspend fun apply(
        action: QueueSortAction,
        membershipID: String,
        expectedWorkID: String? = null,
        requiresNewState: Boolean = true,
        queueId: String,
        allowsWork: (SavedWork) -> Boolean = { true }
    ): QueueSortRecord? {
        if (isSmartOrGone(queueId)) return null
        val (membership, work) = membership(membershipID, queueId) ?: return null
        if (requiresNewState && membership.stateRaw != ReadingQueueMembershipStates.NEW) return null
        if (expectedWorkID != null && expectedWorkID != work.id) return null
        if (!allowsWork(work)) return null
        return when (action) {
            QueueSortAction.Later -> QueueSortRecord(membershipID, work.id, QueueSortAction.Later)
            QueueSortAction.Keep -> {
                val before = QueueSortMembershipSnapshot(membership)
                repository.sortIntoLine(queueId, listOf(membershipID))
                val after = queueDao.getMembershipById(membershipID)?.toDomain() ?: membership
                QueueSortRecord(
                    membershipID, work.id, QueueSortAction.Keep, before = before,
                    keepOutcome = QueueSortKeepOutcome(after.stateRaw, after.stateWasRecorded, after.sortOrderInQueue)
                )
            }
            QueueSortAction.Drop -> {
                val before = QueueSortMembershipSnapshot(membership)
                val wasDeleted = work.isDeleted
                val existing = tombstoneDao.getAll().map { it.toDomain() }
                val existingIds = existing.mapTo(hashSetOf()) { it.id }
                val prior = (
                    existing.filter {
                        it.recordTypeRaw == SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP && it.recordID == membershipID
                    } + matchingWorkTombstones(work, existing)
                    ).map(::QueueSortTombstoneStamp)
                repository.removeWorkAndDeleteIfQueueOnly(queueId, work.id)
                val after = workDao.getById(work.id)?.toDomain()
                val sentToRecentlyDeleted = !wasDeleted && after?.isDeleted == true
                val fresh = tombstoneDao.getAll().map { it.toDomain() }.filter { it.id !in existingIds }
                val membershipTombstone = fresh.firstOrNull {
                    it.recordTypeRaw == SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP && it.recordID == membershipID
                }?.let(::QueueSortTombstoneStamp)
                val workTombstone = if (sentToRecentlyDeleted) {
                    fresh.firstOrNull {
                        it.recordTypeRaw == SyncTombstoneRecordType.SAVED_WORK && it.recordID.equals(work.id, ignoreCase = true)
                    }?.let(::QueueSortTombstoneStamp)
                } else {
                    null
                }
                QueueSortRecord(
                    membershipID, work.id, QueueSortAction.Drop, before = before,
                    dropOutcome = QueueSortDropOutcome(
                        sentWorkToRecentlyDeleted = sentToRecentlyDeleted,
                        preservationStatusRaw = work.epubPreservationStatusRaw,
                        preservedAt = work.preservedAt,
                        workDeletedAt = if (sentToRecentlyDeleted) after?.deletedAt else null,
                        membershipTombstone = membershipTombstone,
                        workTombstone = workTombstone,
                        priorTombstones = prior
                    )
                )
            }
        }
    }

    private suspend fun undoOutcome(
        record: QueueSortRecord,
        queueId: String,
        requiresNewState: Boolean,
        isVisible: (SavedWork) -> Boolean
    ): QueueSortUndoResult {
        if (isSmartOrGone(queueId)) return QueueSortUndoResult.Blocked(record)
        return when (record.action) {
            QueueSortAction.Later -> {
                val (membership, work) = membership(record.membershipID, queueId)
                    ?: return QueueSortUndoResult.Blocked(record)
                if (!isVisible(work)) return QueueSortUndoResult.Hidden(record)
                if (requiresNewState && membership.stateRaw != ReadingQueueMembershipStates.NEW) {
                    return QueueSortUndoResult.Blocked(record)
                }
                QueueSortUndoResult.Undone(record)
            }
            QueueSortAction.Keep -> undoKeep(record, queueId, isVisible)
            QueueSortAction.Drop -> undoDrop(record, queueId, isVisible)
        }
    }

    private suspend fun undoKeep(
        record: QueueSortRecord,
        queueId: String,
        isVisible: (SavedWork) -> Boolean
    ): QueueSortUndoResult {
        val before = record.before ?: return QueueSortUndoResult.Blocked(record)
        val expected = record.keepOutcome ?: return QueueSortUndoResult.Blocked(record)
        val (membership, work) = membership(record.membershipID, queueId) ?: return QueueSortUndoResult.Blocked(record)
        if (!isVisible(work)) return QueueSortUndoResult.Hidden(record)
        if (membership.stateRaw != expected.stateRaw ||
            membership.stateWasRecorded != expected.stateWasRecorded ||
            membership.sortOrderInQueue != expected.sortOrderInQueue
        ) {
            return QueueSortUndoResult.Blocked(record)
        }
        // A no-op Keep (already In line) changes nothing on Undo either.
        if (before.stateRaw == expected.stateRaw &&
            before.stateWasRecorded == expected.stateWasRecorded &&
            before.sortOrderInQueue == expected.sortOrderInQueue
        ) {
            return QueueSortUndoResult.Undone(record)
        }
        return try {
            database.withTransaction {
                val now = clock()
                val current = queueDao.getMembershipById(record.membershipID) ?: error("gone")
                // Only the three fields Keep wrote; note, origin and queuedAt edits stay.
                queueDao.upsertMembership(
                    current.copy(
                        stateRaw = before.stateRaw,
                        stateWasRecorded = before.stateWasRecorded,
                        sortOrderInQueue = before.sortOrderInQueue,
                        lastModifiedAt = now
                    )
                )
                repository.stampMembershipChanged(queueId, now)
            }
            QueueSortUndoResult.Undone(record)
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            QueueSortUndoResult.SaveFailed(record)
        }
    }

    private suspend fun undoDrop(
        record: QueueSortRecord,
        queueId: String,
        isVisible: (SavedWork) -> Boolean
    ): QueueSortUndoResult {
        val before = record.before ?: return QueueSortUndoResult.Blocked(record)
        val drop = record.dropOutcome ?: return QueueSortUndoResult.Blocked(record)
        val expectedMembershipTombstone = drop.membershipTombstone ?: return QueueSortUndoResult.Blocked(record)
        val work = workDao.getById(record.workID)?.toDomain() ?: return QueueSortUndoResult.Blocked(record)
        if (!isVisible(work)) return QueueSortUndoResult.Hidden(record)
        // The work already joined this queue again: refuse before reviving anything.
        if (queueDao.getMembershipForWork(queueId, work.id) != null) return QueueSortUndoResult.Blocked(record)
        val all = tombstoneDao.getAll().map { it.toDomain() }
        val membershipTombstones = all.filter {
            it.recordTypeRaw == SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP && it.recordID == before.id
        }
        if (!canUndoDropTombstones(work, drop, expectedMembershipTombstone, membershipTombstones, all)) {
            return QueueSortUndoResult.Blocked(record)
        }
        return try {
            database.withTransaction {
                val stamps = listOfNotNull(
                    expectedMembershipTombstone.lastModifiedAt,
                    drop.workTombstone?.lastModifiedAt
                ) + drop.priorTombstones.map { it.lastModifiedAt }
                val minAfter = stamps.maxOrNull()?.plusMillis(2)
                val now = clock().let { if (minAfter != null && minAfter.isAfter(it)) minAfter else it }
                val entity = workDao.getById(work.id) ?: error("gone")
                if (drop.sentWorkToRecentlyDeleted && entity.isDeleted) {
                    // PreservedWorkService.restore: back from Recently Deleted, tombstone retracted.
                    workDao.upsert(entity.copy(
                        isDeleted = false, deletedAt = null, permanentDeletionScheduledAt = null, lastModifiedAt = now
                    ))
                    tombstoneDao.deleteSavedWorkByIdentity(
                        recordId = entity.id,
                        ao3WorkId = entity.ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(entity.sourceUrl)
                            ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }?.toInt(),
                        canonicalSourceUrl = WorkTags.canonicalAO3WorkURL(entity.sourceUrl).orEmpty(),
                        sourceUrl = entity.sourceUrl,
                        recordType = SyncTombstoneRecordType.SAVED_WORK
                    )
                    // The id match above is exact; the work tombstone's record id may differ in case.
                    for (tombstone in matchingWorkTombstones(work, all)) tombstoneDao.deleteById(tombstone.id)
                }
                queueDao.upsertMembership(
                    ReadingQueueMembership(
                        id = before.id,
                        queueID = queueId,
                        workID = work.id,
                        queuedAt = before.queuedAt,
                        lastModifiedAt = now,
                        sortOrderInQueue = before.sortOrderInQueue,
                        note = before.note,
                        stateRaw = before.stateRaw,
                        stateWasRecorded = before.stateWasRecorded,
                        originKindRaw = before.originKindRaw,
                        originSearchID = before.originSearchID,
                        originLabel = before.originLabel
                    ).toEntity()
                )
                for (tombstone in membershipTombstones) tombstoneDao.deleteById(tombstone.id)
                repository.stampMembershipChanged(queueId, now)
                repository.normalizeQueuedWork(work.id, now, markModified = true)
                val normalized = workDao.getById(work.id)
                if (normalized != null && drop.preservationStatusRaw != null &&
                    normalized.epubPreservationStatusRaw == drop.preservationStatusRaw
                ) {
                    workDao.upsert(normalized.copy(preservedAt = drop.preservedAt))
                }
            }
            QueueSortUndoResult.Undone(record)
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            QueueSortUndoResult.SaveFailed(record)
        }
    }

    /**
     * iOS `canUndoDropTombstones`: Undo goes ahead only if the tombstones now on file for this
     * membership and work are the ones this Drop wrote, plus ones that existed before it.
     */
    private fun canUndoDropTombstones(
        work: SavedWork,
        drop: QueueSortDropOutcome,
        expectedMembershipTombstone: QueueSortTombstoneStamp,
        membershipTombstones: List<SyncTombstone>,
        all: List<SyncTombstone>
    ): Boolean {
        fun isPrior(tombstone: SyncTombstone) = drop.priorTombstones.any { it.matches(tombstone) }
        if (membershipTombstones.none { expectedMembershipTombstone.matches(it) }) return false
        if (!membershipTombstones.all { expectedMembershipTombstone.matches(it) || isPrior(it) }) return false
        val workTombstones = matchingWorkTombstones(work, all)
        if (work.isDeleted) {
            if (!drop.sentWorkToRecentlyDeleted) return false
            val expectedDeletedAt = drop.workDeletedAt ?: return false
            val actualDeletedAt = work.deletedAt ?: return false
            if (abs(Duration.between(actualDeletedAt, expectedDeletedAt).toMillis()) > 1) return false
            val expectedWorkTombstone = drop.workTombstone ?: return false
            return workTombstones.any { expectedWorkTombstone.matches(it) } &&
                workTombstones.all { expectedWorkTombstone.matches(it) || isPrior(it) }
        }
        // A live work: only tombstones from before the Drop.
        return workTombstones.all { isPrior(it) }
    }

    /** iOS `matchingWorkTombstones`: by record id, AO3 work id or canonical source URL. */
    private fun matchingWorkTombstones(work: SavedWork, tombstones: List<SyncTombstone>): List<SyncTombstone> {
        val ao3WorkId = work.ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(work.sourceUrl)
            ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }?.toInt()
        val canonical = WorkTags.canonicalAO3WorkURL(work.sourceUrl)
        return tombstones.filter { tombstone ->
            tombstone.recordTypeRaw == SyncTombstoneRecordType.SAVED_WORK && (
                tombstone.recordID.equals(work.id, ignoreCase = true) ||
                    (ao3WorkId != null && tombstone.ao3WorkID == ao3WorkId) ||
                    (canonical != null && WorkTags.canonicalAO3WorkURL(tombstone.sourceURL) == canonical)
                )
        }
    }
}
