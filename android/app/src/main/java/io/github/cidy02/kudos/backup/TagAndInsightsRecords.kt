package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.ChapterUpdateObservation
import io.github.cidy02.kudos.core.model.FollowedTagRules
import io.github.cidy02.kudos.core.model.InsightsEventObservation
import io.github.cidy02.kudos.core.model.OwnAO3ActionObservation
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.TagAliasKind
import io.github.cidy02.kudos.core.model.TagAliasRules
import io.github.cidy02.kudos.data.local.entity.ChapterUpdateEventEntity
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.OwnAO3ActionEventEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.local.entity.toObservation
import java.time.Instant

/**
 * DATA-3: backup and folder-sync handling of iOS's followed tags, tag aliases and insights
 * events (`followedTags`, `tagAliases`, `chapterUpdateEvents`, `ownAO3ActionEvents`, and the
 * `followedTag` / `tagAlias` / `chapterUpdateEvent` / `ownAO3ActionEvent` deletion markers).
 *
 * iOS sources: `Services/KudosBackup.swift` (`KudosBackupFollowedTag`, `KudosBackupTagAlias`,
 * `restoreFollowedTags`, `restoreTagAliases`), `Services/InsightsEventStore.swift` (`restore`) and
 * `Models/InsightsEventRecords.swift`. Every date is read with iOS's archive strategy
 * ([WorkRecordFieldsMerge.parseArchiveDate]: clamped to now + 24 h, unreadable text fails the import).
 */
internal object TagAndInsightsRecords {

    // region Validation

    /**
     * What iOS's decoder refuses fails the import here too: an id that is not a UUID, a `workID`
     * that is not one, a date it cannot read. Ids come back canonical (lower case).
     */
    fun validate(manifest: KudosBackupManifest, now: Instant): KudosBackupManifest {
        fun date(value: String?, field: String) = WorkRecordFieldsMerge.parseArchiveDate(value, field, now)
        val followedTags = manifest.followedTags?.mapIndexed { index, tag ->
            listOf(tag.followedAt to "followedAt", tag.lastCheckedAt to "lastCheckedAt",
                tag.lastSeenPublishedAt to "lastSeenPublishedAt", tag.lastModifiedAt to "lastModifiedAt")
                .forEach { (value, key) -> date(value, "followedTags[$index].$key") }
            tag.copy(id = BackupPaths.canonicalUuid(tag.id, "followedTags[$index].id"))
        }
        val tagAliases = manifest.tagAliases?.mapIndexed { index, alias ->
            date(alias.learnedAt, "tagAliases[$index].learnedAt")
            date(alias.lastModifiedAt, "tagAliases[$index].lastModifiedAt")
            alias.copy(id = BackupPaths.canonicalUuid(alias.id, "tagAliases[$index].id"))
        }
        val chapterUpdateEvents = manifest.chapterUpdateEvents?.mapIndexed { index, event ->
            date(event.detectedAt, "chapterUpdateEvents[$index].detectedAt")
            date(event.postedDate, "chapterUpdateEvents[$index].postedDate")
            date(event.lastModifiedAt, "chapterUpdateEvents[$index].lastModifiedAt")
            event.copy(workID = event.workID?.let { BackupPaths.canonicalUuid(it, "chapterUpdateEvents[$index].workID") })
        }
        manifest.ownAO3ActionEvents?.forEachIndexed { index, event ->
            date(event.lastModifiedAt, "ownAO3ActionEvents[$index].lastModifiedAt")
        }
        return manifest.copy(
            followedTags = followedTags,
            tagAliases = tagAliases,
            chapterUpdateEvents = chapterUpdateEvents
        )
    }

    // endregion

    // region Export (iOS `KudosBackupFollowedTag(tag:)`, `KudosBackupTagAlias(alias:)`, the observations)

    fun FollowedTagEntity.toBackup(): BackupFollowedTag = BackupFollowedTag(
        id = BackupPaths.canonicalUuid(id, "followedTag.id"),
        ao3TagID = ao3TagID,
        name = name,
        tagCategoryRaw = tagCategoryRaw,
        tagURLString = tagURLString,
        showOnHome = showOnHome,
        completeOnly = completeOnly,
        hideExplicit = hideExplicit,
        followedAt = BackupValidator.formatInstant(followedAt),
        lastCheckedAt = lastCheckedAt?.let(BackupValidator::formatInstant),
        lastSeenWorkID = lastSeenWorkID,
        lastSeenPublishedAt = lastSeenPublishedAt?.let(BackupValidator::formatInstant),
        seenWorkIDs = seenWorkIDs.takeIf { it.isNotEmpty() },
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    )

    fun TagAliasEntity.toBackup(): BackupTagAlias = BackupTagAlias(
        id = BackupPaths.canonicalUuid(id, "tagAlias.id"),
        name = name,
        canonicalName = canonicalName,
        kindRaw = kindRaw,
        parentFandoms = TagAliasRules.normalizedParentFandoms(parentFandoms).takeIf { it.isNotEmpty() },
        learnedAt = BackupValidator.formatInstant(learnedAt),
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    )

    fun ChapterUpdateEventEntity.toBackup(): BackupChapterUpdateEvent = BackupChapterUpdateEvent(
        workID = workID,
        ao3WorkID = ao3WorkID,
        previousChapterCount = previousChapterCount,
        chapterCount = chapterCount,
        detectedAt = BackupValidator.formatInstant(detectedAt),
        postedDate = postedDate?.let(BackupValidator::formatInstant),
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    )

    fun OwnAO3ActionEventEntity.toBackup(): BackupOwnAO3ActionEvent = BackupOwnAO3ActionEvent(
        ao3WorkID = ao3WorkID,
        account = account,
        kindRaw = kindRaw,
        bookmarkIsPrivate = bookmarkIsPrivate,
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    )

    // endregion

    // region Followed tags

    /**
     * iOS `restoreFollowedTags`: match by id, then by AO3 tag id; File Merge leaves a row matched
     * by id alone; otherwise the newer-or-equal clock wins and [applyFollowedTag] keeps the
     * newer check facts. New follows stop at [FollowedTagRules.MAX_FOLLOWED_COUNT], counted after
     * tombstoned local rows are dropped so an unfollow elsewhere frees the slot in the same pass.
     * Replace removes (and marks deleted) every local tag the archive does not carry.
     *
     * One difference, on purpose: iOS returns at once when the archive has no `followedTags` key,
     * which it omits when empty, so a peer that unfollowed its last tag never deletes it here.
     * This build still drops local rows that a deletion marker suppresses, as iOS's own
     * `restoreTagAliases` does (docs/android/parity-reviews/DATA-3.md).
     */
    fun mergeFollowedTags(
        current: List<FollowedTagEntity>,
        incoming: List<BackupFollowedTag>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<FollowedTagEntity> {
        val replace = mode == BackupImportMode.REPLACE_LIBRARY
        val survivors = if (replace) current else current.filterNot {
            tombstoneIndex.followedTagResolution(it.id, it.lastModifiedAt) == TombstoneResolution.SUPPRESS_STALE
        }
        if (incoming == null) return if (replace) current else survivors

        val byId = survivors.associateByTo(linkedMapOf()) { key(it.id) }
        val byAo3TagId = linkedMapOf<Int, String>()
        survivors.forEach { byAo3TagId.putIfAbsent(it.ao3TagID, key(it.id)) }
        val resolvedLocalIds = linkedSetOf<String>()

        for (archived in incoming) {
            if (archived.ao3TagID <= 0) continue
            val archivedId = key(archived.id)
            val followedAt = WorkRecordFieldsMerge.parseArchiveDate(archived.followedAt, "followedTag.followedAt", now) ?: now
            val modifiedAt = WorkRecordFieldsMerge.parseArchiveDate(
                archived.lastModifiedAt, "followedTag.lastModifiedAt", now
            ) ?: followedAt
            if (!replace && tombstoneIndex.followedTagResolution(archivedId, modifiedAt) ==
                TombstoneResolution.SUPPRESS_STALE
            ) continue

            val direct = byId[archivedId]
            val localId = if (direct != null) archivedId else byAo3TagId[archived.ao3TagID]
            val local = localId?.let { byId[it] }
            if (localId != null && local != null) {
                resolvedLocalIds += localId
                if (mode == BackupImportMode.MERGE && direct != null) continue
                if (!SyncMerge.shouldApplyIncoming(local.lastModifiedAt, modifiedAt)) continue
                val updated = applyFollowedTag(archived, local, followedAt, modifiedAt, now)
                byId[localId] = updated
                byAo3TagId[updated.ao3TagID] = localId
            } else {
                val count = if (replace) resolvedLocalIds.size else byId.size
                if (count >= FollowedTagRules.MAX_FOLLOWED_COUNT) continue
                val tag = FollowedTagEntity(
                    id = archivedId,
                    ao3TagID = archived.ao3TagID,
                    name = archived.name,
                    tagCategoryRaw = FollowedTagRules.trimmedOrNull(archived.tagCategoryRaw),
                    tagURLString = FollowedTagRules.trimmedOrNull(archived.tagURLString),
                    showOnHome = archived.showOnHome,
                    completeOnly = archived.completeOnly,
                    hideExplicit = archived.hideExplicit,
                    followedAt = followedAt,
                    lastCheckedAt = date(archived.lastCheckedAt, now),
                    lastSeenWorkID = archived.lastSeenWorkID,
                    lastSeenPublishedAt = date(archived.lastSeenPublishedAt, now),
                    seenWorkIDsRaw = FollowedTagRules.encodeSeenWorkIDs(archived.seenWorkIDs.orEmpty()),
                    lastModifiedAt = modifiedAt
                )
                byId[archivedId] = tag
                byAo3TagId[tag.ao3TagID] = archivedId
                resolvedLocalIds += archivedId
            }
        }

        if (replace) {
            current.filter { key(it.id) !in resolvedLocalIds }.forEach { tag ->
                byId.remove(key(tag.id))
                mint(
                    recordId = tag.id,
                    kind = SyncTombstoneRecordType.FOLLOWED_TAG,
                    reason = "followedTagDeleted",
                    sourceURL = tag.tagURLString.orEmpty(),
                    now = now,
                    tombstonesById = tombstonesById
                )
            }
        }
        return byId.values.sortedWith(compareBy({ it.followedAt }, { key(it.id) }))
    }

    /** iOS `apply(_:to:)` for a followed tag. */
    private fun applyFollowedTag(
        archived: BackupFollowedTag,
        local: FollowedTagEntity,
        followedAt: Instant,
        modifiedAt: Instant,
        now: Instant
    ): FollowedTagEntity {
        val archivedChecked = date(archived.lastCheckedAt, now)
        val lastChecked = if (archivedChecked != null &&
            (local.lastCheckedAt == null || archivedChecked.isAfter(local.lastCheckedAt))
        ) archivedChecked else local.lastCheckedAt
        val archivedPublished = date(archived.lastSeenPublishedAt, now)
        val takeSeen = archived.lastSeenWorkID != null && (local.lastSeenPublishedAt == null ||
            !(archivedPublished ?: Instant.MIN).isBefore(local.lastSeenPublishedAt))
        val archivedSeen = archived.seenWorkIDs.orEmpty()
        return local.copy(
            ao3TagID = archived.ao3TagID,
            name = archived.name,
            tagCategoryRaw = archived.tagCategoryRaw,
            tagURLString = archived.tagURLString,
            showOnHome = archived.showOnHome,
            completeOnly = archived.completeOnly,
            hideExplicit = archived.hideExplicit,
            followedAt = followedAt,
            lastCheckedAt = lastChecked,
            lastSeenWorkID = if (takeSeen) archived.lastSeenWorkID else local.lastSeenWorkID,
            lastSeenPublishedAt = if (takeSeen) archivedPublished else local.lastSeenPublishedAt,
            // Local ids first: the cap of 100 keeps what this device has already alerted on.
            seenWorkIDsRaw = if (archivedSeen.isEmpty()) local.seenWorkIDsRaw else
                FollowedTagRules.encodeSeenWorkIDs(local.seenWorkIDs + archivedSeen),
            lastModifiedAt = modifiedAt
        )
    }

    // endregion

    // region Tag aliases

    /**
     * iOS `restoreTagAliases`: with no `tagAliases` key and no alias deletion markers nothing
     * changes; markers drop the local rows they suppress even without the key. Match by id, then
     * by (`kindRaw`, `name`); self-aliases and blank names are skipped. File Merge leaves a row
     * matched by id alone; Replace adopts the archive's values (parents included) and removes,
     * marking deleted, every local alias it does not carry.
     */
    fun mergeTagAliases(
        current: List<TagAliasEntity>,
        incoming: List<BackupTagAlias>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<TagAliasEntity> {
        if (incoming == null && !tombstoneIndex.hasTagAliasTombstones) return current
        val replace = mode == BackupImportMode.REPLACE_LIBRARY
        val survivors = if (replace) current else current.filterNot {
            tombstoneIndex.tagAliasResolution(it.id, it.lastModifiedAt) == TombstoneResolution.SUPPRESS_STALE
        }
        if (incoming == null) return survivors

        val byId = survivors.associateByTo(linkedMapOf()) { key(it.id) }
        val byNaturalKey = linkedMapOf<String, String>()
        survivors.forEach { byNaturalKey.putIfAbsent(TagAliasRules.normalizedKey(it.name, it.kind), key(it.id)) }
        val resolvedLocalIds = linkedSetOf<String>()

        for (archived in incoming) {
            val name = archived.name.trim()
            val canonicalName = archived.canonicalName.trim()
            if (name.isEmpty() || canonicalName.isEmpty() || name == canonicalName) continue
            val kind = TagAliasKind.fromRaw(archived.kindRaw)
            val naturalKey = TagAliasRules.normalizedKey(name, kind)
            val parents = TagAliasRules.normalizedParentFandoms(archived.parentFandoms.orEmpty())
            val archivedId = key(archived.id)
            val learnedAt = WorkRecordFieldsMerge.parseArchiveDate(archived.learnedAt, "tagAlias.learnedAt", now) ?: now
            val modifiedAt = WorkRecordFieldsMerge.parseArchiveDate(
                archived.lastModifiedAt, "tagAlias.lastModifiedAt", now
            ) ?: learnedAt
            if (!replace && tombstoneIndex.tagAliasResolution(archivedId, modifiedAt) ==
                TombstoneResolution.SUPPRESS_STALE
            ) continue

            val direct = byId[archivedId]
            val localId = if (direct != null) archivedId else byNaturalKey[naturalKey]
            val local = localId?.let { byId[it] }
            if (localId != null && local != null) {
                resolvedLocalIds += localId
                if (mode == BackupImportMode.MERGE && direct != null) continue
                if (!replace && !SyncMerge.shouldApplyIncoming(local.lastModifiedAt, modifiedAt)) continue
                byId[localId] = local.copy(
                    name = name,
                    canonicalName = canonicalName,
                    kindRaw = kind.rawValue,
                    parentFandoms = when {
                        replace -> parents
                        parents.isNotEmpty() -> TagAliasRules.normalizedParentFandoms(local.parentFandoms + parents)
                        else -> local.parentFandoms
                    },
                    learnedAt = learnedAt,
                    lastModifiedAt = modifiedAt
                )
                byNaturalKey[naturalKey] = localId
            } else {
                byId[archivedId] = TagAliasEntity(
                    id = archivedId,
                    name = name,
                    canonicalName = canonicalName,
                    kindRaw = kind.rawValue,
                    parentFandoms = parents,
                    learnedAt = learnedAt,
                    lastModifiedAt = modifiedAt
                )
                byNaturalKey[naturalKey] = archivedId
                resolvedLocalIds += archivedId
            }
        }

        if (replace) {
            current.filter { key(it.id) !in resolvedLocalIds }.forEach { alias ->
                byId.remove(key(alias.id))
                mint(alias.id, SyncTombstoneRecordType.TAG_ALIAS, "tagAliasDeleted", "", now, tombstonesById)
            }
        }
        return byId.values.sortedWith(compareBy({ it.kindRaw }, { it.name }, { key(it.id) }))
    }

    // endregion

    // region Insights events

    fun mergeChapterUpdateEvents(
        current: List<ChapterUpdateEventEntity>,
        incoming: List<BackupChapterUpdateEvent>?,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<ChapterUpdateEventEntity> = restoreEvents(
        current = current.map { it.toObservation() },
        archived = incoming?.map { it.toObservation(now) },
        kind = SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT,
        mode = mode,
        now = now,
        tombstonesById = tombstonesById
    )?.map { it.toEntity() } ?: current

    fun mergeOwnAO3ActionEvents(
        current: List<OwnAO3ActionEventEntity>,
        incoming: List<BackupOwnAO3ActionEvent>?,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<OwnAO3ActionEventEntity> = restoreEvents(
        current = current.map { it.toObservation() },
        archived = incoming?.map { it.toObservation(now) },
        kind = SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT,
        mode = mode,
        now = now,
        tombstonesById = tombstonesById
    )?.map { it.toEntity() } ?: current

    fun BackupChapterUpdateEvent.toObservation(now: Instant) = ChapterUpdateObservation(
        workID = workID?.let(BackupPaths::normalizeIdForComparison),
        ao3WorkID = ao3WorkID,
        previousChapterCount = previousChapterCount,
        chapterCount = chapterCount,
        detectedAt = WorkRecordFieldsMerge.parseArchiveDate(detectedAt, "chapterUpdateEvent.detectedAt", now)!!,
        postedDate = WorkRecordFieldsMerge.parseArchiveDate(postedDate, "chapterUpdateEvent.postedDate", now),
        lastModifiedAt = WorkRecordFieldsMerge.parseArchiveDate(lastModifiedAt, "chapterUpdateEvent.lastModifiedAt", now)!!
    )

    fun BackupOwnAO3ActionEvent.toObservation(now: Instant) = OwnAO3ActionObservation(
        ao3WorkID = ao3WorkID,
        account = account,
        kindRaw = kindRaw,
        bookmarkIsPrivate = bookmarkIsPrivate,
        lastModifiedAt = WorkRecordFieldsMerge.parseArchiveDate(lastModifiedAt, "ownAO3ActionEvent.lastModifiedAt", now)!!
    )

    /**
     * iOS `InsightsEventStore.restore`. Null when nothing changes: no archived list and no marker
     * of this kind. Replace (with a list) adopts each archived observation (`replacing`), lifts its
     * clock past a deletion marker it would otherwise lose to, and removes, marking deleted, each
     * local one it does not carry. Otherwise markers drop the local rows they suppress and skip the
     * archived ones, and each archived observation merges into its row (`merged`). Invalid
     * observations are skipped.
     */
    private fun <T : InsightsEventObservation<T>> restoreEvents(
        current: List<T>,
        archived: List<T>?,
        kind: String,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<T>? {
        val tombstones = insightsTombstones(tombstonesById.values, kind)
        if (archived == null && tombstones.isEmpty()) return null
        val replaces = mode == BackupImportMode.REPLACE_LIBRARY && archived != null
        val rows = linkedMapOf<String, T>()
        current.forEach { rows.putIfAbsent(key(it.id), it) }
        if (!replaces) rows.entries.removeAll { (id, row) -> isSuppressed(row, tombstones[id]) }

        val incomingIds = hashSetOf<String>()
        for (candidate in archived.orEmpty()) {
            if (!candidate.isValid) continue
            var observation = candidate
            val id = key(observation.id)
            if (!replaces && isSuppressed(observation, tombstones[id])) continue
            incomingIds += id
            val deletedAt = tombstones[id]?.lastModifiedAt
            if (replaces && deletedAt != null && !observation.lastModifiedAt.isAfter(deletedAt)) {
                observation = observation.withLastModifiedAt(maxOf(now, deletedAt.plusMillis(2)))
            }
            val row = rows[id]
            rows[id] = when {
                row == null -> observation
                replaces -> row.replacing(observation)
                else -> row.merged(observation)
            }
        }
        if (replaces) {
            rows.keys.filter { it !in incomingIds }.forEach { id ->
                rows.remove(id)
                mint(id, kind, "insightsEventDeleted", "", now, tombstonesById)
            }
        }
        return rows.entries.sortedBy { it.key }.map { it.value }
    }

    /** iOS `TombstoneIndex.insightsEvents`: one marker per record, the later one (`SyncTombstones.replaces`). */
    private fun insightsTombstones(held: Collection<SyncTombstone>, kind: String): Map<String, SyncTombstone> {
        val byRecord = linkedMapOf<String, SyncTombstone>()
        held.filter { it.recordTypeRaw == kind }.forEach { tombstone ->
            val record = key(tombstone.recordID)
            val existing = byRecord[record]
            if (existing == null || replaces(tombstone, existing)) byRecord[record] = tombstone
        }
        return byRecord
    }

    private fun replaces(incoming: SyncTombstone, existing: SyncTombstone): Boolean =
        incoming.lastModifiedAt.isAfter(existing.lastModifiedAt) ||
            (incoming.lastModifiedAt == existing.lastModifiedAt &&
                incoming.deletionReason in PERMANENT_REASONS && existing.deletionReason !in PERMANENT_REASONS)

    private val PERMANENT_REASONS = setOf("workPermanentlyDeleted", "collectionPermanentlyDeleted", "queuePermanentlyDeleted")

    private fun isSuppressed(observation: InsightsEventObservation<*>, tombstone: SyncTombstone?): Boolean =
        SyncMerge.tombstoneResolution(observation.lastModifiedAt, tombstone?.lastModifiedAt) ==
            TombstoneResolution.SUPPRESS_STALE

    // endregion

    private fun key(id: String) = BackupPaths.normalizeIdForComparison(id)

    private fun date(value: String?, now: Instant): Instant? =
        WorkRecordFieldsMerge.parseArchiveDate(value, "date", now)

    /** iOS `SyncTombstones.recordDeletion(of:)` / `recordInsightsDeletion`, signed with this device's key. */
    private fun mint(
        recordId: String,
        kind: String,
        reason: String,
        sourceURL: String,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ) {
        val signed = TombstoneSigning.sign(
            SyncTombstone(
                recordID = key(recordId),
                recordTypeRaw = kind,
                createdAt = now,
                lastModifiedAt = now,
                sourceURL = sourceURL,
                deletionReason = reason
            )
        )
        tombstonesById[key(signed.id)] = signed
    }
}
