package io.github.cidy02.kudos.library

import androidx.room.withTransaction
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.Tag
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.backup.TombstoneSigning
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.works.DownloadQueueItem
import io.github.cidy02.kudos.works.WorkTags
import io.github.cidy02.kudos.data.local.entity.QueueTagCrossRef
import io.github.cidy02.kudos.data.local.entity.TagEntity
import io.github.cidy02.kudos.data.local.entity.WorkTagCrossRef
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.isActive
import kotlinx.coroutines.delay
import kotlin.math.max
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkImportResult
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.time.Instant
import java.util.UUID

/**
 * Local reading-queue membership API (Apple ReadingQueueService subset).
 * Uses existing [io.github.cidy02.kudos.data.local.dao.ReadingQueueDao] + WorkDao.
 */
class ReadingQueueRepository(
    private val database: KudosDatabase,
    private val clock: () -> Instant = { Instant.now() },
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    /** Null means no file probe; only a real probe may invalidate a stored EPUB flag. */
    private val epubOnDisk: (suspend (String) -> Boolean)? = null,
    /** Serial [io.github.cidy02.kudos.works.DownloadQueue]. Empty means no network. */
    private val enqueueDownloads: (List<DownloadQueueItem>) -> Unit = {}
) {
    private val queueDao = database.readingQueueDao()
    private val workDao = database.workDao()
    private val tagDao = database.tagDao()
    private val collectionDao = database.collectionDao()
    private val tombstoneDao = database.syncTombstoneDao()
    private val readingLogDao = database.readingLogDao()

    suspend fun listQueues(): List<ReadingQueue> {
        return queueDao.getActiveQueues().map { it.toDomain() }
    }

    internal fun observeUserQueueCount() = queueDao.observeActiveQueues()
        .map { queues -> queues.count { it.kindRaw != ReadingQueueKind.SAVED_FOR_LATER } }
        .distinctUntilChanged()

    suspend fun getQueue(queueId: String): ReadingQueue? {
        return queueDao.getQueueById(queueId)?.toDomain()
    }

    /** Active (non-deleted-queue) membership count for multi-queue "In N" badges. */
    suspend fun activeMembershipCountForWork(workId: String): Int {
        return queueDao.getActiveMembershipCountForWork(workId)
    }

    /**
     * Memberships for [queueId] joined with work titles from WorkDao, excluding
     * works currently soft-deleted (Recently Deleted) — same as Collections'
     * getActiveWorkIdsForCollection. The membership row itself is untouched, so a
     * restored work reappears here automatically. Works missing outright (hard
     * deleted/tombstoned) still appear with a fallback title.
     */
    suspend fun listWorks(queueId: String): List<QueueMembershipItem> {
        return queueDao.getMembershipsForQueue(queueId).mapNotNull { membershipEntity ->
            val membership = membershipEntity.toDomain()
            val work = workDao.getById(membership.workID)?.toDomain()
            if (work?.isDeleted == true) return@mapNotNull null
            QueueMembershipItem(
                membership = membership,
                work = work,
                title = work?.title?.takeIf { it.isNotBlank() } ?: "Missing work",
                author = work?.author.orEmpty()
            )
        }
    }

    /**
     * iOS `ReadingQueueService.add`. [state] is iOS `ReadingQueueMembershipState` (`inLine` for a
     * single add, `new` for a bulk add or the picker, LIB-5); an existing membership keeps its own
     * state (a repeat add never demotes In line to New). A state other than `inLine` is recorded
     * (`stateWasRecorded`), as iOS's initializer does, so sync carries it.
     */
    suspend fun addWork(
        queueId: String,
        workId: String,
        enqueueMissingEpub: Boolean = true,
        state: String = ReadingQueueMembershipStates.IN_LINE,
        origin: QueueMembershipOrigin? = null
    ): ReadingQueueMembership {
        val queue = queueDao.getQueueById(queueId)
            ?: error("Queue not found: $queueId")
        require(!queue.isDeleted) { "Cannot add works to a deleted queue." }
        val entryState = ReadingQueueMembershipStates.state(state)
        // iOS `refusedSmartMembership`: a smart queue's works come from its rules, never a row.
        if (queue.kindRaw == ReadingQueueKind.SMART) {
            return ReadingQueueMembership(
                id = uuidFactory(), queueID = queueId, workID = workId, stateRaw = entryState,
                stateWasRecorded = entryState != ReadingQueueMembershipStates.IN_LINE,
                originKindRaw = origin?.kind, originSearchID = origin?.searchID, originLabel = origin?.cleanLabel
            )
        }

        reviveWorkIfNeeded(workId)
        val now = clock()
        backfillKnownChapterCount(workId)
        queueDao.getMembershipForWork(queueId, workId)?.let {
            normalizeWork(workId, now)
            return it.toDomain()
        }
        val nextOrder = queueDao.getMembershipsForQueue(queueId)
            .maxOfOrNull { it.sortOrderInQueue }
            ?.plus(1)
            ?: 0
        val membership = ReadingQueueMembership(
            id = uuidFactory(),
            queueID = queueId,
            workID = workId,
            queuedAt = now,
            lastModifiedAt = now,
            sortOrderInQueue = nextOrder,
            stateRaw = entryState,
            stateWasRecorded = entryState != ReadingQueueMembershipStates.IN_LINE,
            originKindRaw = origin?.kind,
            originSearchID = origin?.searchID,
            originLabel = origin?.cleanLabel
        )
        queueDao.upsertMembership(membership.toEntity())
        touchQueueMembershipChanged(queueId, now)

        normalizeWork(workId, now, markModified = true)

        if (enqueueMissingEpub && KeepOffline.queueKeeps(queue.keepsWorksOffline)) {
            workDao.getById(workId)?.toDomain()?.let { enqueueMissing(listOf(it)) }
        }

        return membership
    }

    /**
     * iOS 1bg's "Move to": two verbs, add and remove. Each work joins [toQueueId] (or is there
     * already) and then leaves [fromQueueId]; a work that could not join stays where it was.
     * Returns the ids that moved.
     */
    suspend fun moveWorks(
        fromQueueId: String,
        toQueueId: String,
        workIds: List<String>,
        state: String? = null,
        origin: QueueMembershipOrigin? = null
    ): List<String> {
        if (fromQueueId == toQueueId) return emptyList()
        val moved = mutableListOf<String>()
        for (id in workIds) {
            // iOS `ReadingQueueService.move`: a work keeps its state and origin unless the
            // caller names them (the bulk picker enters works as New, by hand).
            val source = queueDao.getMembershipForWork(fromQueueId, id)?.toDomain()
            val entryState = state ?: source?.stateRaw ?: ReadingQueueMembershipStates.IN_LINE
            val entryOrigin = origin ?: source?.let {
                ReadingQueueMembershipStates.normalizedOrigin(it.originKindRaw, it.originSearchID, it.originLabel)
                    ?.let { (kind, searchID, label) -> QueueMembershipOrigin(kind, searchID, label) }
            }
            if (runCatching { addWork(toQueueId, id, state = entryState, origin = entryOrigin) }.isFailure) continue
            removeWork(fromQueueId, id)
            moved += id
        }
        return moved
    }

    /** Removing a membership alone keeps the work and its EPUB live. */
    suspend fun removeWork(queueId: String, workId: String) {
        removeMembership(queueId, workId, deleteIfQueueOnly = false)
    }

    private suspend fun removeMembership(queueId: String, workId: String, deleteIfQueueOnly: Boolean) {
        database.withTransaction {
            val existing = queueDao.getMembershipForWork(queueId, workId) ?: return@withTransaction
            val now = clock()

            // Without a tombstone, restoring a backup that still lists this membership
            // silently resurrects it (mergeQueues/TombstoneIndex.membershipResolution
            // expect one to exist for every removed membership).
            upsertSignedTombstone(
                SyncTombstone(
                    id = uuidFactory(),
                    recordID = existing.id,
                    recordTypeRaw = SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP,
                    createdAt = now,
                    lastModifiedAt = now,
                    deletedOnDeviceID = "",
                    deletionReason = "queueMembershipRemoved"
                )
            )
            queueDao.deleteMembershipById(existing.id)
            touchQueueMembershipChanged(queueId, now)

            val freshEntity = workDao.getById(workId)
            if (freshEntity != null) {
                val wasQueueOnly = freshEntity.toDomain().isQueueOnlyWork
                normalizeWork(workId, now, markModified = true)
                val normalized = workDao.getById(workId) ?: return@withTransaction
                if (deleteIfQueueOnly && wasQueueOnly && !normalized.isQueuedForLater) {
                    workDao.upsert(normalized.copy(
                        isDeleted = true,
                        deletedAt = now,
                        permanentDeletionScheduledAt = now.plus(WorkRepository.RECOVERY_WINDOW)
                    ))
                    upsertSignedTombstone(SyncTombstone(
                        id = uuidFactory(),
                        recordID = workId.lowercase(),
                        recordTypeRaw = SyncTombstoneRecordType.SAVED_WORK,
                        createdAt = now,
                        lastModifiedAt = now,
                        sourceURL = WorkTags.canonicalAO3WorkURL(normalized.sourceUrl).orEmpty(),
                        ao3WorkID = normalized.ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(normalized.sourceUrl)
                            ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }?.toInt(),
                        deletionReason = "workDeleted"
                    ))
                }
            }
        }
    }

    suspend fun removeWorkAndDeleteIfQueueOnly(queueId: String, workId: String) {
        removeMembership(queueId, workId, deleteIfQueueOnly = true)
    }

    suspend fun removeFromAllQueuesAndDeleteIfQueueOnly(workId: String) {
        val memberships = queueDao.getMembershipsForWork(workId)
        for (membership in memberships) {
            removeWorkAndDeleteIfQueueOnly(membership.queueID, workId)
        }
    }

    /** Library's Remove swipe leaves the work on this device, as removing one membership does. */
    suspend fun removeFromAllQueues(workId: String) {
        for (membership in queueDao.getMembershipsForWork(workId)) {
            removeWork(membership.queueID, workId)
        }
    }

    // Room serializes concurrent withTransaction calls against the same database (each
    // waits for the prior one to commit before its own body runs), so the second of two
    // racing callers sees the first caller's insert on its own check and returns that
    // row instead of inserting a duplicate. Multiple call sites (LibraryViewModel's
    // refresh() and refreshQueues(), plus this repository's own add()/preserve() paths)
    // could otherwise both pass the check-then-create race at once — confirmed via a
    // fresh install producing two "Saved for Later" rows before this fix.
    suspend fun ensureSavedForLaterQueue(): ReadingQueue = database.withTransaction {
        queueDao.getActiveQueueByKind(ReadingQueueKind.SAVED_FOR_LATER)?.let { existing ->
            // One-time, migration-free pin. iOS does the same on every ensure:
            // `sortOrder = min(sortOrder, -1000)`.
            val pinned = minOf(existing.sortOrder, ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER)
            if (pinned != existing.sortOrder) {
                val updated = existing.copy(sortOrder = pinned)
                queueDao.upsertQueue(updated)
                return@withTransaction updated.toDomain()
            }
            return@withTransaction existing.toDomain()
        }
        val now = clock()
        val queue = ReadingQueue(
            id = uuidFactory(),
            name = ReadingQueueKind.SAVED_FOR_LATER_NAME,
            kindRaw = ReadingQueueKind.SAVED_FOR_LATER,
            sortOrder = ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER,
            dateCreated = now,
            dateUpdated = now
        )
        queueDao.upsertQueue(queue.toEntity())
        queue
    }

    /**
     * Creates a user-named custom queue (Library “+ New Queue”, Home's "+").
     * A case-insensitive name match returns the existing queue and does not
     * overwrite its hue, tags, or memberships.
     *
     * The New Queue sheet has asked, so [keepsWorksOffline] is the reader's
     * choice (`true` or `false`), not "never asked". [colorHex] is stored
     * exactly as picked. [tagNames] are looked up before they are created.
     * [seedFromSavedForLater] copies that queue's works and leaves them there;
     * [seedWorkIds] adds chosen Library works in the same transaction.
     */
    /** True when a custom queue already has [name] (case-insensitive); [createQueue] would reuse it. */
    suspend fun customQueueNameTaken(name: String): Boolean {
        val trimmed = name.trim()
        return queueDao.getActiveQueues().any {
            it.name.equals(trimmed, ignoreCase = true) && it.kindRaw == ReadingQueueKind.CUSTOM
        }
    }

    suspend fun createQueue(
        name: String,
        hue: Double? = null,
        colorHex: String? = null,
        keepsWorksOffline: Boolean? = null,
        notes: String? = null,
        tagNames: List<String> = emptyList(),
        seedFromSavedForLater: Boolean = false,
        seedWorkIds: List<String> = emptyList()
    ): ReadingQueue {
        val trimmed = name.trim()
        require(trimmed.isNotEmpty()) { "Queue name must not be blank." }
        var seededWorks = emptyList<SavedWork>()
        val queue = database.withTransaction {
            val existing = queueDao.getActiveQueues().firstOrNull {
                it.name.equals(trimmed, ignoreCase = true) &&
                    it.kindRaw == ReadingQueueKind.CUSTOM
            }
            if (existing != null) return@withTransaction existing.toDomain()

            val now = clock()
            val nextOrder = (queueDao.getActiveQueues().maxOfOrNull { it.sortOrder } ?: -1) + 1
            val created = ReadingQueue(
                id = uuidFactory(),
                name = trimmed,
                kindRaw = ReadingQueueKind.CUSTOM,
                sortOrder = nextOrder,
                dateCreated = now,
                dateUpdated = now,
                hue = hue,
                colorHex = colorHex,
                keepsWorksOffline = keepsWorksOffline,
                notes = notes
            )
            queueDao.upsertQueue(created.toEntity())
            if (tagNames.isNotEmpty()) replaceQueueTags(created.id, tagNames)

            // iOS `seedFromSavedForLater` copies each membership's state and origin, in the
            // queue's order; works picked in the sheet then enter as New, by hand (LIB-5).
            val seeds = LinkedHashMap<String, Pair<SavedWork, ReadingQueueMembership?>>()
            if (seedFromSavedForLater) {
                queueDao.getActiveQueueByKind(ReadingQueueKind.SAVED_FOR_LATER)?.let { source ->
                    val items = listWorks(source.id).mapNotNull { item -> item.work?.let { item.membership to it } }
                    for ((membership, work) in ReadingQueueSections.ordered(items)) {
                        seeds.putIfAbsent(work.id, work to membership)
                    }
                }
            }
            if (seedWorkIds.isNotEmpty()) {
                val libraryById = workDao.getAll().associateBy { it.id }
                for (id in seedWorkIds) {
                    val work = libraryById[id]?.toDomain()
                        ?.takeIf { !it.isDeleted && !it.isQueueOnlyWork }
                    if (work != null) seeds.putIfAbsent(work.id, work to null)
                }
            }
            seededWorks = seeds.values.map { it.first }
            for ((work, from) in seeds.values) {
                if (from != null) {
                    val origin = ReadingQueueMembershipStates.normalizedOrigin(
                        from.originKindRaw, from.originSearchID, from.originLabel
                    )?.let { (kind, searchID, label) -> QueueMembershipOrigin(kind, searchID, label) }
                    addWork(created.id, work.id, enqueueMissingEpub = false, state = from.stateRaw, origin = origin)
                } else {
                    addWork(
                        created.id, work.id, enqueueMissingEpub = false,
                        state = ReadingQueueMembershipStates.NEW, origin = QueueMembershipOrigin.manual
                    )
                }
            }
            getQueue(created.id) ?: created
        }
        if (seededWorks.isNotEmpty() && KeepOffline.queueKeeps(queue.keepsWorksOffline)) {
            enqueueMissing(seededWorks)
        }
        return queue
    }

    /**
     * Edit Queue: the New Queue sheet written onto an existing queue.
     * A blank name keeps the old one. Saved for Later cannot be renamed.
     * Offline is written only when the resolved keep changes, so a never-asked
     * queue stays never-asked. Tags not in [edit.tagNames] come off this queue
     * only. Returns true when Keep works offline was turned on.
     *
     * Stamps [ReadingQueue.dateUpdated]. Membership [ReadingQueueMembership.lastModifiedAt]
     * changes only when a membership itself moves (`updateSortOrder`).
     */
    suspend fun updateQueue(queueId: String, edit: QueueEdit): Boolean {
        val queue = queueDao.getQueueById(queueId) ?: return false
        require(!queue.isDeleted) { "Cannot edit a deleted queue." }
        var changed = false
        var name = queue.name
        val trimmed = edit.name.trim()
        if (trimmed.isNotEmpty() && trimmed != queue.name) {
            require(queue.kindRaw != ReadingQueueKind.SAVED_FOR_LATER) { "Cannot rename system queues." }
            name = trimmed
            changed = true
        }
        var hue = queue.hue
        var colorHex = queue.colorHex
        if (queue.hue != edit.hue || queue.colorHex != edit.colorHex) {
            hue = edit.hue
            colorHex = edit.colorHex
            changed = true
        }
        val wasKept = queue.keepsWorksOffline != false
        var keeps = queue.keepsWorksOffline
        if (edit.keepsWorksOffline != wasKept) {
            keeps = edit.keepsWorksOffline
            changed = true
        }
        var notes = queue.notes
        if ((edit.notes ?: "") != (queue.notes ?: "")) {
            notes = edit.notes
            changed = true
        }
        if (changed) {
            queueDao.upsertQueue(
                queue.copy(
                    name = name,
                    hue = hue,
                    colorHex = colorHex,
                    keepsWorksOffline = keeps,
                    notes = notes,
                    dateUpdated = clock()
                )
            )
        }
        replaceQueueTags(queueId, edit.tagNames)
        val turnedOn = edit.keepsWorksOffline && !wasKept
        if (turnedOn) {
            enqueueMissing(listWorks(queueId).mapNotNull { it.work })
        }
        return turnedOn
    }

    /**
     * Keep works offline just turned on, or a work was added to a queue that
     * keeps. Fetches AO3 works whose EPUB is not on disk. Does not delete files,
     * and a queue with Keep off never calls this.
     */
    private suspend fun enqueueMissing(works: List<SavedWork>) {
        val onDisk = works.associate { work ->
            work.id to runCatching { epubOnDisk?.invoke(work.id) == true }.getOrDefault(false)
        }
        val items = KeepOffline.downloadItems(works) { work -> onDisk[work.id] == true }
        if (items.isNotEmpty()) enqueueDownloads(items)
    }

    /** Pin, unless every selected queue already is. A queue already there is left alone. */
    suspend fun setQueuesPinned(queueIds: List<String>, pinned: Boolean) {
        val now = clock()
        database.withTransaction {
            for (id in queueIds) {
                val queue = queueDao.getQueueById(id) ?: continue
                if (queue.isDeleted || queue.isPinned == pinned) continue
                queueDao.upsertQueue(queue.copy(isPinned = pinned, dateUpdated = now))
            }
        }
    }

    /** Rewrites custom-queue [ReadingQueue.sortOrder] to match [orderedIds]. */
    suspend fun reorderQueues(orderedIds: List<String>) {
        val now = clock()
        database.withTransaction {
            orderedIds.forEachIndexed { index, id ->
                val queue = queueDao.getQueueById(id) ?: return@forEachIndexed
                if (queue.kindRaw != ReadingQueueKind.CUSTOM || queue.sortOrder == index) return@forEachIndexed
                queueDao.upsertQueue(queue.copy(sortOrder = index, dateUpdated = now))
            }
        }
    }

    suspend fun tagsForQueue(queueId: String): List<Tag> {
        val tags = tagDao.getAll().associateBy { it.id }
        return readingLogDao.getQueueTags(queueId).mapNotNull { ref ->
            tags[ref.tagId]?.toDomain()
        }.sortedBy { it.name.lowercase() }
    }

    suspend fun tagsByQueue(): Map<String, List<Tag>> {
        val tags = tagDao.getAll().associateBy { it.id }
        return readingLogDao.getAllQueueTags().groupBy { it.queueId }.mapValues { (_, refs) ->
            refs.mapNotNull { tags[it.tagId]?.toDomain() }.sortedBy { it.name.lowercase() }
        }
    }

    suspend fun allTags(): List<Tag> = tagDao.getAll().map { it.toDomain() }

    /**
     * Replaces this queue's tags with [tagNames]. A name is looked up
     * case-insensitively before a tag is created. Tags that come off stay in
     * the shared vocabulary. Stamps [ReadingQueue.dateUpdated] when the set changes.
     */
    suspend fun replaceQueueTags(queueId: String, tagNames: List<String>) {
        val queue = queueDao.getQueueById(queueId) ?: return
        val desired = LinkedHashSet<String>()
        for (raw in tagNames) {
            val tag = findOrCreateTag(raw) ?: continue
            desired.add(tag.id)
        }
        val existing = readingLogDao.getQueueTags(queueId).map { it.tagId }.toSet()
        var changed = false
        for (tagId in existing) {
            if (tagId !in desired) {
                readingLogDao.deleteQueueTag(queueId, tagId)
                changed = true
            }
        }
        for (tagId in desired) {
            if (tagId !in existing) {
                readingLogDao.upsertQueueTag(QueueTagCrossRef(queueId = queueId, tagId = tagId))
                changed = true
            }
        }
        if (changed) {
            val fresh = queueDao.getQueueById(queueId) ?: queue
            queueDao.upsertQueue(fresh.copy(dateUpdated = clock()))
        }
    }

    /**
     * One tag across several queues. On every selected queue it comes off;
     * on some or none it goes on the rest. "Some" never clears.
     */
    suspend fun toggleSharedTag(queueIds: List<String>, tagName: String) {
        val tag = findOrCreateTag(tagName) ?: return
        val ids = queueIds.mapNotNull { id ->
            queueDao.getQueueById(id)?.takeIf { !it.isDeleted }?.id
        }
        if (ids.isEmpty()) return
        val tagged = ids.filter { id ->
            readingLogDao.getQueueTags(id).any { it.tagId == tag.id }
        }.toSet()
        val enable = tagged.size != ids.size
        val now = clock()
        for (id in ids) {
            val has = id in tagged
            if (enable && !has) {
                readingLogDao.upsertQueueTag(QueueTagCrossRef(queueId = id, tagId = tag.id))
                stampQueue(id, now)
            } else if (!enable && has) {
                readingLogDao.deleteQueueTag(id, tag.id)
                stampQueue(id, now)
            }
        }
    }

    suspend fun savedForLaterSeedCount(): Int {
        val queue = queueDao.getActiveQueueByKind(ReadingQueueKind.SAVED_FOR_LATER) ?: return 0
        return listWorks(queue.id).size
    }

    /** How many visible works in [queueId] carry each user tag. Recently Deleted is excluded. */
    suspend fun workTagCounts(queueId: String): Map<String, Int> {
        val counts = mutableMapOf<String, Int>()
        for (item in listWorks(queueId)) {
            val work = item.work ?: continue
            for (tag in tagDao.getTagsForWork(work.id)) {
                counts[tag.id] = (counts[tag.id] ?: 0) + 1
            }
        }
        return counts
    }

    /** User-tag names on each work, for "show only this tag". */
    suspend fun userTagNamesByWork(workIds: List<String>): Map<String, Set<String>> {
        return workIds.associateWith { id -> tagDao.getTagsForWork(id).map { it.name }.toSet() }
    }

    /** The other tag a rename would collide with, matched without regard to case. */
    suspend fun tagRenameConflict(tagId: String, proposed: String): Tag? {
        val trimmed = proposed.trim()
        if (trimmed.isEmpty()) return null
        return otherTagNamed(trimmed, tagId)?.toDomain()
    }

    /**
     * iOS `localizedCaseInsensitiveCompare`, the tag itself left out: SQLite's NOCASE folds ASCII
     * only ("Émotions" and "émotions" passed), and with case variants already side by side its
     * LIMIT 1 could return the tag being renamed (A89). The user's tags are few.
     */
    private suspend fun otherTagNamed(name: String, exceptId: String): TagEntity? =
        tagDao.getAll().firstOrNull { it.id != exceptId && it.name.equals(name, ignoreCase = true) }

    /** Renaming never merges tags; the explicit queue-scoped merge is a separate action. */
    suspend fun renameUserTag(tagId: String, proposed: String) {
        database.withTransaction {
            val current = tagDao.getById(tagId) ?: return@withTransaction
            val trimmed = proposed.trim()
            if (trimmed.isEmpty() || trimmed == current.name) return@withTransaction
            val workIds = tagDao.getWorkIdsForTag(tagId)
            val queueIds = tagDao.getQueueIdsForTag(tagId)
            if (otherTagNamed(trimmed, tagId) != null) return@withTransaction
            // UPDATE preserves foreign-key links; INSERT OR REPLACE cascades them away.
            tagDao.rename(tagId, trimmed)
            val now = clock()
            for (workId in workIds) {
                val work = workDao.getById(workId)?.toDomain() ?: continue
                val indexed = io.github.cidy02.kudos.works.WorkSearchIndex.reindex(
                    work.copy(lastModifiedAt = now), tagDao.getTagsForWork(workId).map { it.name }
                )
                workDao.upsert(indexed.toEntity())
            }
            for (queueId in queueIds) stampQueue(queueId, now)
        }
    }

    /**
     * Moves this queue's works from [fromTagId] onto [intoTagId], then takes
     * [fromTagId] off the queue. Works outside the queue keep [fromTagId].
     */
    suspend fun mergeQueueTag(queueId: String, fromTagId: String, intoTagId: String) {
        if (fromTagId == intoTagId) return
        for (item in listWorks(queueId)) {
            val work = item.work ?: continue
            val tags = tagDao.getTagsForWork(work.id)
            if (tags.none { it.id == fromTagId }) continue
            tagDao.removeFromWork(work.id, fromTagId)
            if (tags.none { it.id == intoTagId }) {
                tagDao.addToWork(WorkTagCrossRef(workId = work.id, tagId = intoTagId))
            }
        }
        readingLogDao.deleteQueueTag(queueId, fromTagId)
        if (readingLogDao.getQueueTags(queueId).none { it.tagId == intoTagId }) {
            readingLogDao.upsertQueueTag(QueueTagCrossRef(queueId = queueId, tagId = intoTagId))
        }
        stampQueue(queueId, clock())
    }

    /** Takes [tagId] off this queue's visible works and off the queue. The tag row stays. */
    suspend fun stripQueueTag(queueId: String, tagId: String) {
        for (item in listWorks(queueId)) {
            val work = item.work ?: continue
            tagDao.removeFromWork(work.id, tagId)
        }
        readingLogDao.deleteQueueTag(queueId, tagId)
        stampQueue(queueId, clock())
    }

    /** Puts an existing tag name on another queue. Lookup before create. */
    suspend fun copyTagToQueue(tagName: String, destinationQueueId: String) {
        val tag = findOrCreateTag(tagName) ?: return
        if (readingLogDao.getQueueTags(destinationQueueId).any { it.tagId == tag.id }) return
        readingLogDao.upsertQueueTag(QueueTagCrossRef(queueId = destinationQueueId, tagId = tag.id))
        stampQueue(destinationQueueId, clock())
    }

    /**
     * iOS `appendCandidates`: real Library works that are not already in [queueId]. A work that
     * exists only as another queue's entry is not one.
     */
    suspend fun worksAvailableToAdd(queueId: String): List<SavedWork> {
        val memberIds = queueDao.getMembershipsForQueue(queueId).map { it.workID }.toSet()
        return workDao.getAll().map { it.toDomain() }.filter { work ->
            !work.isDeleted && !work.isQueueOnlyWork && work.id !in memberIds
        }
    }

    /** Library candidates for New Queue's pre-create picker; no queue exists to subtract yet. */
    suspend fun libraryWorksForNewQueue(): List<SavedWork> = workDao.getAll().map { it.toDomain() }
        .filter { !it.isDeleted && !it.isQueueOnlyWork }

    private suspend fun findOrCreateTag(raw: String): TagEntity? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        tagDao.getByNameCaseInsensitive(trimmed)?.let { return it }
        val created = Tag(name = trimmed, dateCreated = clock())
        tagDao.upsert(created.toEntity())
        return created.toEntity()
    }

    private suspend fun stampQueue(queueId: String, now: Instant) {
        val queue = queueDao.getQueueById(queueId) ?: return
        queueDao.upsertQueue(queue.copy(dateUpdated = now))
    }

    /** iOS `addToSavedForLater`: one work from a menu is In line; a bulk save passes `new`. */
    suspend fun addToSavedForLater(
        workId: String,
        enqueueMissingEpub: Boolean = true,
        state: String = ReadingQueueMembershipStates.IN_LINE,
        origin: QueueMembershipOrigin? = QueueMembershipOrigin.manual
    ): ReadingQueueMembership {
        val queue = ensureSavedForLaterQueue()
        return addWork(queue.id, workId, enqueueMissingEpub, state, origin)
    }

    /**
     * iOS `ReadingQueueService.sortIntoLine` (T-528): New memberships move into In line at the end
     * of the reader's order, in the order given. Each is recorded (`stateWasRecorded`) and stamped
     * so the sort syncs. Returns the memberships as written. A smart queue, a membership of another
     * queue and one already In line are left alone.
     */
    suspend fun sortIntoLine(queueId: String, membershipIds: List<String>): List<ReadingQueueMembership> {
        val written = mutableListOf<ReadingQueueMembership>()
        database.withTransaction {
            val queue = queueDao.getQueueById(queueId) ?: return@withTransaction
            if (queue.isDeleted || queue.kindRaw == ReadingQueueKind.SMART) return@withTransaction
            val all = queueDao.getMembershipsForQueue(queueId)
            val byId = all.associateBy { it.id }
            val candidates = membershipIds.distinct().mapNotNull { byId[it] }.filter {
                ReadingQueueMembershipStates.state(it.stateRaw) != ReadingQueueMembershipStates.IN_LINE
            }
            if (candidates.isEmpty()) return@withTransaction
            val now = clock()
            var next = (all.maxOfOrNull { it.sortOrderInQueue } ?: -1) + 1
            for (membership in candidates) {
                val updated = membership.copy(
                    stateRaw = ReadingQueueMembershipStates.IN_LINE,
                    stateWasRecorded = true,
                    sortOrderInQueue = next,
                    lastModifiedAt = now
                )
                next += 1
                queueDao.upsertMembership(updated)
                written += updated.toDomain()
            }
            touchQueueMembershipChanged(queueId, now)
        }
        return written
    }

    /**
     * iOS `ReadingQueueService.reorderInLine`: [requested] is a new order of the In line works
     * ([inLineIds]); they take the slots In line already holds and every other work keeps its
     * place. Returns false when [requested] is not a permutation of [inLineIds] or a work is gone.
     */
    suspend fun reorderInLine(queueId: String, requested: List<String>, inLineIds: List<String>): Boolean {
        val queue = queueDao.getQueueById(queueId) ?: return false
        if (queue.isDeleted || queue.kindRaw == ReadingQueueKind.SMART) return false
        val items = listWorks(queueId).mapNotNull { item -> item.work?.let { item.membership to it } }
        val allIds = ReadingQueueSections.ordered(items).map { it.second.id }
        val full = ReadingQueueSections.reorderTargets(requested, allIds, inLineIds) ?: return false
        if (full == allIds) return true
        updateSortOrder(queueId, full)
        return true
    }

    suspend fun isInSavedForLater(workId: String): Boolean {
        val queue = queueDao.getActiveQueueByKind(ReadingQueueKind.SAVED_FOR_LATER) ?: return false
        return queueDao.getMembershipForWork(queue.id, workId) != null
    }

    suspend fun removeFromSavedForLater(workId: String) {
        val queue = queueDao.getActiveQueueByKind(ReadingQueueKind.SAVED_FOR_LATER) ?: return
        removeWorkAndDeleteIfQueueOnly(queue.id, workId)
    }

    suspend fun renameQueue(queueId: String, newName: String) {
        val trimmed = newName.trim()
        require(trimmed.isNotEmpty()) { "Queue name must not be blank." }
        val queue = queueDao.getQueueById(queueId) ?: return
        require(queue.kindRaw != ReadingQueueKind.SAVED_FOR_LATER) { "Cannot rename system queues." }
        queueDao.upsertQueue(
            queue.copy(
                name = trimmed,
                dateUpdated = clock()
            )
        )
    }

    suspend fun deleteQueue(queueId: String) {
        val queue = queueDao.getQueueById(queueId) ?: return
        require(queue.kindRaw != ReadingQueueKind.SAVED_FOR_LATER) { "Cannot delete system queues." }
        val now = clock()
        queueDao.upsertQueue(
            queue.copy(
                isDeleted = true,
                deletedAt = now,
                permanentDeletionScheduledAt = now.plus(WorkRepository.RECOVERY_WINDOW),
                dateUpdated = now
            )
        )
    }

    suspend fun updateSortOrder(queueId: String, workIds: List<String>) {
        val now = clock()
        database.withTransaction {
            workIds.forEachIndexed { index, workId ->
                queueDao.getMembershipForWork(queueId, workId)?.let { membership ->
                    queueDao.upsertMembership(
                        membership.copy(
                            sortOrderInQueue = index,
                            lastModifiedAt = now
                        )
                    )
                }
            }
        }
        touchQueueMembershipChanged(queueId, now)
    }

    suspend fun listRecentlyDeletedQueues(): List<ReadingQueue> {
        return queueDao.getAllQueues().filter { it.isDeleted }.map { it.toDomain() }
    }

    suspend fun restoreQueueFromRecentlyDeleted(queueId: String): ReadingQueue? {
        val queue = queueDao.getQueueById(queueId) ?: return null
        val now = clock()
        val restored = queue.copy(
            isDeleted = false,
            deletedAt = null,
            permanentDeletionScheduledAt = null,
            dateUpdated = now
        )
        queueDao.upsertQueue(restored)
        tombstoneDao.deleteByRecord(queueId, SyncTombstoneRecordType.READING_QUEUE)
        return restored.toDomain()
    }

    suspend fun hardDeleteQueue(queueId: String, onlyIfStillDeleted: Boolean = false) {
        database.withTransaction {
            // See `WorkRepository.hardDelete`: keep 3fh's stale-confirmation guard.
            if (onlyIfStillDeleted && queueDao.getQueueById(queueId)?.isDeleted == false) return@withTransaction
            val now = clock()
            val memberships = queueDao.getMembershipsForQueue(queueId)
            for (membership in memberships) {
                upsertSignedTombstone(SyncTombstone(
                    id = uuidFactory(),
                    recordID = membership.id,
                    recordTypeRaw = SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP,
                    createdAt = now,
                    lastModifiedAt = now,
                    deletionReason = "queueDeleted"
                ))
                queueDao.deleteMembershipById(membership.id)
            }
            upsertSignedTombstone(SyncTombstone(
                id = uuidFactory(),
                recordID = queueId,
                recordTypeRaw = SyncTombstoneRecordType.READING_QUEUE,
                createdAt = now,
                lastModifiedAt = now,
                deletionReason = "queueDeleted"
            ))
            queueDao.deleteQueueById(queueId)
            for (workId in memberships.map { it.workID }.distinct()) {
                normalizeWork(workId, now, markModified = true)
            }
        }
    }

    /** iOS normalizeAllQueuedWorks: reconcile members and orphaned flags, without deleting works. */
    suspend fun normalizeAllQueuedWorks() {
        database.withTransaction {
            val ids = queueDao.getAllMemberships().mapTo(mutableSetOf()) { it.workID }
            workDao.getAllIncludingDeleted().filter { it.isQueuedForLater }.forEach { ids += it.id }
            val now = clock()
            for (workId in ids) normalizeWork(workId, now)
        }
    }

    private suspend fun normalizeWork(workId: String, now: Instant, markModified: Boolean = false) {
        if (workDao.getById(workId) == null) return
        // The file stat yields. On addWork that yield is outside a transaction, so the
        // row written afterwards has to be the one read after the stat, not before it.
        val probed = epubOnDisk?.invoke(workId)
        database.withTransaction {
            val work = workDao.getById(workId) ?: return@withTransaction
            // A Recently Deleted queue still owns its memberships until permanent deletion.
            val hasMembership = queueDao.getMembershipsForWork(workId).any {
                queueDao.getQueueById(it.queueID) != null
            }
            val hasFile = probed ?: work.hasEpub
            val releaseHold = work.freedAt != null && workDao.isKeptOffline(workId)
            var status = work.epubPreservationStatusRaw ?: "notPreserved"
            var preservedAt = work.preservedAt
            if (!hasFile && status == "preserved") status = "missingFile"
            if (hasMembership) {
                if (work.hasEpub && hasFile) {
                    if (status != "preserving") status = "preserved"
                    if (preservedAt == null) preservedAt = now
                } else if (status == "notPreserved") {
                    status = "queued"
                }
            } else {
                status = "notPreserved"
                preservedAt = null
            }
            val normalized = work.copy(
                isQueuedForLater = hasMembership,
                hasEpub = work.hasEpub && hasFile,
                freedAt = if (releaseHold) null else work.freedAt,
                epubPreservationStatusRaw = status,
                preservedAt = preservedAt,
                lastModifiedAt = if (markModified || releaseHold) now else work.lastModifiedAt
            )
            if (normalized != work) workDao.upsert(normalized)
        }
    }

    suspend fun sweepExpiredQueueSoftDeletes(): Int {
        val now = clock()
        val expired = queueDao.getAllQueues().filter { 
            it.isDeleted && it.permanentDeletionScheduledAt != null && it.permanentDeletionScheduledAt!! <= now 
        }
        for (entity in expired) {
            hardDeleteQueue(entity.id, onlyIfStillDeleted = true)
        }
        return expired.size
    }

    fun observeAllUserTags(): Flow<List<Tag>> {
        return tagDao.observeAll().map { tags -> tags.map { it.toDomain() } }
    }

    fun observeAllCollections(): Flow<List<WorkCollection>> {
        return collectionDao.observeAllActive().map { entities ->
            entities.map { it.toDomain() }
        }
    }

    private suspend fun upsertSignedTombstone(tombstone: SyncTombstone) {
        tombstoneDao.upsert(TombstoneSigning.sign(tombstone).toEntity())
    }

    private suspend fun reviveWorkIfNeeded(workId: String) {
        database.withTransaction {
            val entity = workDao.getById(workId) ?: return@withTransaction
            if (!entity.isDeleted) return@withTransaction
            workDao.upsert(entity.copy(
                isDeleted = false,
                deletedAt = null,
                permanentDeletionScheduledAt = null,
                lastModifiedAt = clock()
            ))
            tombstoneDao.deleteSavedWorkByIdentity(
                recordId = entity.id,
                ao3WorkId = entity.ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(entity.sourceUrl)
                    ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }?.toInt(),
                canonicalSourceUrl = WorkTags.canonicalAO3WorkURL(entity.sourceUrl).orEmpty(),
                sourceUrl = entity.sourceUrl,
                recordType = SyncTombstoneRecordType.SAVED_WORK
            )
        }
    }

    /**
     * iOS `WorkActionUndo.removeFromQueue`: takes [workIds] out of [queueId] (the works stay) and
     * returns what Undo needs to put each membership back exactly, state and origin included.
     * Null when none of them was in the queue.
     */
    suspend fun removeWorksWithUndo(queueId: String, workIds: List<String>): QueueRemovalUndo? {
        val queue = queueDao.getQueueById(queueId) ?: return null
        if (queue.kindRaw == ReadingQueueKind.SMART) return null
        val snapshots = mutableListOf<ReadingQueueMembership>()
        val prior = mutableMapOf<String, Pair<String?, Instant?>>()
        for (workId in workIds.distinct()) {
            val membership = queueDao.getMembershipForWork(queueId, workId)?.toDomain() ?: continue
            workDao.getById(workId)?.let { prior[workId] = it.epubPreservationStatusRaw to it.preservedAt }
            snapshots += membership
        }
        if (snapshots.isEmpty()) return null
        for (membership in snapshots) removeWork(queueId, membership.workID)
        return QueueRemovalUndo(queueId, ReadingQueue(queue.id, queue.name, queue.kindRaw).displayName, snapshots, prior)
    }

    /**
     * iOS `WorkActionUndo.undoQueueRemoval`: each membership comes back under its own id with its
     * stored state, order, note and origin; its tombstone is retracted. A work that rejoined the
     * queue meanwhile, or a queue or work since deleted, is left alone. Returns true when any came back.
     */
    suspend fun undoQueueRemoval(undo: QueueRemovalUndo): Boolean {
        var changed = false
        database.withTransaction {
            val queue = queueDao.getQueueById(undo.queueId) ?: return@withTransaction
            if (queue.isDeleted || queue.kindRaw == ReadingQueueKind.SMART) return@withTransaction
            val now = clock()
            for (snapshot in undo.memberships) {
                val work = workDao.getById(snapshot.workID) ?: continue
                if (work.isDeleted) continue
                if (queueDao.getMembershipForWork(undo.queueId, snapshot.workID) != null) continue
                queueDao.upsertMembership(snapshot.copy(lastModifiedAt = now).toEntity())
                tombstoneDao.deleteByRecord(snapshot.id, SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP)
                normalizeWork(snapshot.workID, now, markModified = true)
                val prior = undo.priorPreservation[snapshot.workID]
                val normalized = workDao.getById(snapshot.workID)
                if (prior != null && normalized != null && normalized.epubPreservationStatusRaw == prior.first) {
                    workDao.upsert(normalized.copy(preservedAt = prior.second))
                }
                changed = true
            }
            if (changed) touchQueueMembershipChanged(undo.queueId, now)
        }
        return changed
    }

    /** LIB-5 Sort New: the engine that applies and undoes one-at-a-time decisions. */
    internal val sortNew: QueueSortNewEngine by lazy { QueueSortNewEngine(database, this, clock) }

    internal suspend fun normalizeQueuedWork(workId: String, now: Instant, markModified: Boolean) =
        normalizeWork(workId, now, markModified)

    internal suspend fun stampMembershipChanged(queueId: String, now: Instant) =
        touchQueueMembershipChanged(queueId, now)

    /** iOS `ReadingQueueService.backfillKnownChapterCount`: a queued work starts its update baseline. */
    private suspend fun backfillKnownChapterCount(workId: String) {
        val entity = workDao.getById(workId) ?: return
        val work = entity.toDomain()
        if ((work.knownChapterCount ?: 0) == 0 && work.postedChapterCount > 0) {
            workDao.upsert(entity.copy(knownChapterCount = work.postedChapterCount))
        }
    }

    private suspend fun touchQueueMembershipChanged(queueId: String, now: Instant) {
        val queue = queueDao.getQueueById(queueId) ?: return
        queueDao.upsertQueue(
            queue.copy(
                dateUpdated = now,
                lastMembershipChangedAt = now
            )
        )
    }

    suspend fun preserveSeries(
        seriesUrl: String,
        targetQueues: List<ReadingQueue>?,
        seriesRepository: AO3SeriesRepository,
        workImporter: WorkImporter,
        pauseMillis: Long = 2000L,
        progress: ((SeriesPreservationResult) -> Unit)? = null,
        state: String = ReadingQueueMembershipStates.NEW,
        origin: QueueMembershipOrigin? = QueueMembershipOrigin.manual
    ): SeriesPreservationResult {
        if (seriesUrl.isBlank()) return SeriesPreservationResult()

        val summaries = try {
            when (val result = seriesRepository.seriesWorks(seriesUrl)) {
                is AO3Result.Success -> result.value
                is AO3Result.Failure -> return SeriesPreservationResult(failed = 1)
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            return SeriesPreservationResult(cancelled = 1)
        } catch (e: Exception) {
            return SeriesPreservationResult(failed = 1)
        }

        return preserveSeries(
            summaries = summaries,
            targetQueues = targetQueues,
            workImporter = workImporter,
            pauseMillis = pauseMillis,
            progress = progress,
            state = state,
            origin = origin
        )
    }

    suspend fun preserveSeries(
        summaries: List<AO3WorkSummary>,
        targetQueues: List<ReadingQueue>?,
        workImporter: WorkImporter,
        pauseMillis: Long = 2000L,
        progress: ((SeriesPreservationResult) -> Unit)? = null,
        // iOS callers preserve a series as New works, entered by hand (LIB-5).
        state: String = ReadingQueueMembershipStates.NEW,
        origin: QueueMembershipOrigin? = QueueMembershipOrigin.manual
    ): SeriesPreservationResult {
        val result = SeriesPreservationResult(total = summaries.size)
        // Room reads/writes suspend too: Cancel can arrive during a local lookup or queue add.
        try {
            val queues = targetQueues ?: listOf(ensureSavedForLaterQueue())
            progress?.invoke(result.copy())

            for (summary in summaries) {
                if (!currentCoroutineContext().isActive) {
                    result.cancelled += max(0, result.total - result.completed)
                    progress?.invoke(result.copy())
                    break
                }

                // The shared identity matcher handles UUID-backed and canonical AO3 identities.
                val existing = io.github.cidy02.kudos.works.WorkIdentityIndex.findExisting(
                    candidateSourceUrl = summary.workUrl,
                    loadWorks = { workDao.getAllIncludingDeleted().map { it.toDomain() } }
                )

                if (existing != null) {
                    reviveWorkIfNeeded(existing.id)

                    // T-684 (iOS `preserveSeries`): a flag may have been set by a download 404
                    // alone (AO3 switched downloads off on 2026-12-04), so it is re-checked rather
                    // than trusted: one work-page read, paced like any other request in the run.
                    // A page that loads clears the flag and the work is processed as normal; a
                    // 404 or no answer keeps the skip.
                    //
                    // Not for a restricted work (fix round 1): anonymously AO3 sends its page to
                    // sign-in, an answer that can never clear the flag, so the read would be spent
                    // on every run. The run reads nothing signed in (owner 2026-10-07, below), so
                    // the skip stands with no request and no pause; Work Detail's signed-in check
                    // is where such a work heals.
                    if (existing.ao3Unavailable && summary.isRestricted) {
                        result.unavailable += 1
                        progress?.invoke(result.copy())
                        continue
                    }
                    if (existing.ao3Unavailable) {
                        val verdict = workImporter.availability.confirm(existing.id)
                        if (verdict != io.github.cidy02.kudos.works.WorkAvailabilityCheck.Verdict.Present) {
                            result.unavailable += 1
                            progress?.invoke(result.copy())
                            if (result.completed >= result.total) continue
                            if (pauseBetweenRequests(pauseMillis)) continue
                            result.cancelled += max(0, result.total - result.completed)
                            progress?.invoke(result.copy())
                            break
                        }
                        if (!pauseBetweenRequests(pauseMillis)) {
                            result.cancelled += max(0, result.total - result.completed)
                            progress?.invoke(result.copy())
                            break
                        }
                    }

                    val isInAllQueues = queues.all { q ->
                        queueDao.getMembershipForWork(q.id, existing.id) != null
                    }

                    // ReadingQueueService.swift:628–646 uses the preservation status for accounting.
                    if (existing.epubPreservationStatusRaw == "preserved" && isInAllQueues) {
                        result.alreadyPreserved += 1
                        progress?.invoke(result.copy())
                        continue
                    }

                    if (existing.epubPreservationStatusRaw == "preserved") {
                        for (queue in queues) {
                            addWork(queue.id, existing.id, enqueueMissingEpub = false, state = state, origin = origin)
                        }
                        result.alreadyPreserved += 1
                        progress?.invoke(result.copy())
                        continue
                    }
                }

                if (queues.isEmpty()) {
                    result.skipped += 1
                    progress?.invoke(result.copy())
                    continue
                }

                // Owner 2026-10-07: anonymous EPUB endpoints cannot serve restricted works.
                // Do not attempt a known refusal (nor add an authenticated bulk read).
                if (summary.isRestricted && (existing == null || !existing.hasEpub || epubOnDisk?.invoke(existing.id) != true)) {
                    result.skipped += 1
                    progress?.invoke(result.copy())
                    continue
                }

                try {
                    currentCoroutineContext().ensureActive()
                    val importResult = workImporter.saveMetadataOnly(
                        summary,
                        markSaved = false,
                        isQueuedForLater = true,
                        enrichMetadata = false
                    )
                    when (importResult) {
                        is WorkImportResult.Success -> {
                            val saved = importResult.work
                            // ReadingQueueService.swift:725–732: membership first, then await this EPUB.
                            // Avoid addWork's background enqueue: Cancel owns this batch alone.
                            for (queue in queues) {
                                addWork(queue.id, saved.id, enqueueMissingEpub = false, state = state, origin = origin)
                            }
                            // Re-read after the memberships; a row removed meanwhile is a failure, not a crash.
                            val queued = workDao.getById(saved.id)?.toDomain() ?: saved
                            // iOS `preserveSeries` (T-684): the flag says gone, the outcome says why
                            // no file came.
                            val download = workImporter.preserveQueuedWork(queued, allowDownload = !summary.isRestricted)
                            val stored = when (download) {
                                is WorkImportResult.Success -> download.work
                                is WorkImportResult.Failure -> download.work
                            }
                            when {
                                stored?.ao3Unavailable == true -> result.unavailable += 1
                                download is WorkImportResult.Failure &&
                                    download.preservation == io.github.cidy02.kudos.works.PreservationOutcome.DownloadUnavailable ->
                                    result.downloadUnavailable += 1
                                download is WorkImportResult.Success -> result.preserved += 1
                                else -> result.failed += 1
                            }
                        }
                        is WorkImportResult.Failure -> {
                            result.failed += 1
                        }
                    }
                } catch (e: kotlinx.coroutines.CancellationException) {
                    result.cancelled += max(1, result.total - result.completed)
                    progress?.invoke(result.copy())
                    break
                } catch (e: Exception) {
                    result.failed += 1
                }
                progress?.invoke(result.copy())

                // ReadingQueueService.swift:668–679: 2s after each attempt, cancellable.
                if (result.completed < result.total && !pauseBetweenRequests(pauseMillis)) {
                    result.cancelled += max(0, result.total - result.completed)
                    progress?.invoke(result.copy())
                    break
                }
            }
        } catch (_: kotlinx.coroutines.CancellationException) {
            result.cancelled += max(0, result.total - result.completed)
            progress?.invoke(result.copy())
        }
        return result
    }
}

/**
 * iOS `ReadingQueueService.pauseBetweenRequests`: the series run's gap between AO3 requests.
 * False when the run was cancelled during the wait.
 */
private suspend fun pauseBetweenRequests(pauseMillis: Long): Boolean {
    if (pauseMillis <= 0) return true
    return try {
        delay(pauseMillis)
        true
    } catch (_: kotlinx.coroutines.CancellationException) {
        false
    }
}

data class QueueMembershipItem(
    val membership: ReadingQueueMembership,
    val work: SavedWork?,
    val title: String,
    val author: String
)

/** Fields the New Queue / Edit Queue sheet writes. Name and hue travel beside it. */
data class QueueEdit(
    val name: String,
    val hue: Double?,
    val colorHex: String?,
    val keepsWorksOffline: Boolean,
    val notes: String? = null,
    val tagNames: List<String> = emptyList()
)

/**
 * iOS `ReadingQueueMembershipOrigin` (kind, saved search id, label), how a work entered a queue.
 * Stored on the membership as `originKindRaw` / `originSearchID` / `originLabel`.
 */
data class QueueMembershipOrigin(
    val kind: String,
    val searchID: String? = null,
    val label: String? = null
) {
    /** iOS trims the label; blank is none. */
    val cleanLabel: String? get() = label?.trim()?.takeIf { it.isNotEmpty() }

    companion object {
        /** iOS `ReadingQueueMembershipOrigin(kind: .manual)`. */
        val manual = QueueMembershipOrigin("manual")
    }
}

/** What [ReadingQueueRepository.undoQueueRemoval] needs (iOS `WorkUndoRecord.QueueRemoval`). */
data class QueueRemovalUndo(
    val queueId: String,
    val queueName: String,
    val memberships: List<ReadingQueueMembership>,
    val priorPreservation: Map<String, Pair<String?, Instant?>>
) {
    /** iOS `WorkActionUndo.queueRemovalMessage` for one queue, no work sent to Recently Deleted. */
    val message: String
        get() = if (memberships.size == 1) "Removed from $queueName." else "Removed ${memberships.size} works from $queueName."
}
