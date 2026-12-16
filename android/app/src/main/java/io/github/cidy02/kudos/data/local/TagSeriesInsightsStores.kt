package io.github.cidy02.kudos.data.local

import io.github.cidy02.kudos.backup.TombstoneSigning
import io.github.cidy02.kudos.core.model.ChapterUpdateObservation
import io.github.cidy02.kudos.core.model.FollowedTagRules
import io.github.cidy02.kudos.core.model.InsightsEventIdentity
import io.github.cidy02.kudos.core.model.OwnAO3ActionKind
import io.github.cidy02.kudos.core.model.OwnAO3ActionObservation
import io.github.cidy02.kudos.core.model.SavedSeriesRules
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.TagAliasKind
import io.github.cidy02.kudos.core.model.TagAliasRules
import io.github.cidy02.kudos.data.local.dao.FollowedTagDao
import io.github.cidy02.kudos.data.local.dao.InsightsEventDao
import io.github.cidy02.kudos.data.local.dao.SavedSeriesDao
import io.github.cidy02.kudos.data.local.dao.SyncTombstoneDao
import io.github.cidy02.kudos.data.local.dao.TagAliasDao
import io.github.cidy02.kudos.data.local.entity.FollowedTagEntity
import io.github.cidy02.kudos.data.local.entity.SavedSeriesEntity
import io.github.cidy02.kudos.data.local.entity.TagAliasEntity
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.local.entity.toObservation
import java.time.Instant
import java.util.UUID

/*
 * DATA-3: the write paths iOS keeps beside these models (FollowedTagStore, TagAliasStore,
 * SavedSeriesStore in Models/, InsightsEventStore in Services/). Data layer only: no screen
 * calls them yet. Room's invalidation tracker marks folder sync dirty for the synced tables.
 */

private fun signedDeletion(
    recordId: String,
    kind: String,
    reason: String,
    at: Instant,
    id: String,
    sourceURL: String = ""
): SyncTombstone = TombstoneSigning.sign(
    SyncTombstone(
        id = id,
        recordID = recordId.lowercase(),
        recordTypeRaw = kind,
        createdAt = at,
        lastModifiedAt = at,
        sourceURL = sourceURL,
        deletionReason = reason
    )
)

/** iOS `FollowedTagStore`: follow up to 20 tags, unfollow with a signed `followedTag` tombstone. */
class FollowedTagStore(
    private val dao: FollowedTagDao,
    private val tombstoneDao: SyncTombstoneDao? = null,
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    private val clock: () -> Instant = Instant::now
) {
    sealed class FollowError(message: String) : Exception(message) {
        class LimitReached(val limit: Int) :
            FollowError("You can follow up to $limit tags at a time. Unfollow one to add another.")
        class InvalidTag : FollowError("This tag does not provide an AO3 Atom feed.")
    }

    /** iOS `canFollow(existing:ao3TagID:)`: already followed, or strictly below the cap. */
    fun canFollow(existing: List<FollowedTagEntity>, ao3TagID: Int): Boolean =
        FollowedTagRules.canFollow(existing.size, existing.any { it.ao3TagID == ao3TagID })

    /** iOS `followOrUpdate`: edits the row for [ao3TagID] in place, or adds one under the cap. */
    suspend fun followOrUpdate(
        ao3TagID: Int,
        name: String,
        tagCategoryRaw: String? = null,
        tagURLString: String? = null,
        showOnHome: Boolean = true,
        completeOnly: Boolean = false,
        hideExplicit: Boolean = false,
        now: Instant = clock()
    ): FollowedTagEntity {
        val trimmedName = name.trim()
        if (ao3TagID <= 0 || trimmedName.isEmpty()) throw FollowError.InvalidTag()
        val all = dao.getAll()
        val existing = all.firstOrNull { it.ao3TagID == ao3TagID }
        if (existing != null) {
            val updated = existing.copy(
                name = trimmedName,
                tagCategoryRaw = tagCategoryRaw?.trim()?.takeIf { it.isNotEmpty() } ?: existing.tagCategoryRaw,
                tagURLString = tagURLString?.trim()?.takeIf { it.isNotEmpty() } ?: existing.tagURLString,
                showOnHome = showOnHome,
                completeOnly = completeOnly,
                hideExplicit = hideExplicit,
                lastModifiedAt = now
            )
            dao.upsert(updated)
            return updated
        }
        if (all.size >= FollowedTagRules.MAX_FOLLOWED_COUNT) {
            throw FollowError.LimitReached(FollowedTagRules.MAX_FOLLOWED_COUNT)
        }
        val created = FollowedTagEntity(
            id = uuidFactory(),
            ao3TagID = ao3TagID,
            name = trimmedName,
            tagCategoryRaw = tagCategoryRaw,
            tagURLString = tagURLString,
            showOnHome = showOnHome,
            completeOnly = completeOnly,
            hideExplicit = hideExplicit,
            followedAt = now,
            lastModifiedAt = now
        )
        dao.upsert(created)
        return created
    }

    /** iOS `unfollow` with `SyncTombstones.recordDeletion(of: FollowedTag)`: tombstone first. */
    suspend fun unfollow(tag: FollowedTagEntity) {
        if (dao.getById(tag.id) == null) return
        tombstoneDao?.upsert(
            signedDeletion(
                recordId = tag.id,
                kind = SyncTombstoneRecordType.FOLLOWED_TAG,
                reason = "followedTagDeleted",
                at = clock(),
                id = uuidFactory(),
                sourceURL = tag.tagURLString.orEmpty()
            ).toEntity()
        )
        dao.deleteById(tag.id)
    }
}

/** iOS `TagAliasStore`: one row per `(kind, name)`, deletes leave a signed `tagAlias` tombstone. */
class TagAliasStore(
    private val dao: TagAliasDao,
    private val tombstoneDao: SyncTombstoneDao? = null,
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    private val clock: () -> Instant = Instant::now
) {
    /**
     * Inserts or updates a learned alias on `(name, kind)`, keeping one row and updating
     * `learnedAt`, `canonicalName`, `parentFandoms` and `lastModifiedAt`. Self-aliases and empty
     * names are ignored (null).
     */
    suspend fun upsert(
        name: String,
        canonicalName: String,
        kind: TagAliasKind,
        parentFandoms: List<String> = emptyList(),
        now: Instant = clock()
    ): TagAliasEntity? {
        val trimmedName = name.trim()
        val trimmedCanonical = canonicalName.trim()
        if (trimmedName.isEmpty() || trimmedCanonical.isEmpty() || trimmedName == trimmedCanonical) return null
        val normalizedParents = TagAliasRules.normalizedParentFandoms(parentFandoms)
        val matches = dao.getByKindAndName(kind.rawValue, trimmedName)
        val existing = matches.firstOrNull()
        if (existing == null) {
            val created = TagAliasEntity(
                id = uuidFactory(),
                name = trimmedName,
                canonicalName = trimmedCanonical,
                kindRaw = kind.rawValue,
                parentFandoms = normalizedParents,
                learnedAt = now,
                lastModifiedAt = now
            )
            dao.upsert(created)
            return created
        }
        var parents = existing.parentFandoms
        if (normalizedParents.isNotEmpty()) {
            parents = TagAliasRules.normalizedParentFandoms(parents + normalizedParents)
        }
        // Deduplicate rows a sync race left behind, keeping their parent fandoms.
        matches.drop(1).forEach { duplicate ->
            parents = TagAliasRules.normalizedParentFandoms(parents + duplicate.parentFandoms)
            dao.deleteById(duplicate.id)
        }
        val updated = existing.copy(
            canonicalName = trimmedCanonical,
            parentFandoms = parents,
            learnedAt = now,
            lastModifiedAt = now
        )
        dao.upsert(updated)
        return updated
    }

    /** iOS `TagAliasStore.delete`: records the `tagAlias` tombstone first. */
    suspend fun delete(alias: TagAliasEntity) {
        if (dao.getById(alias.id) == null) return
        tombstoneDao?.upsert(
            signedDeletion(
                recordId = alias.id,
                kind = SyncTombstoneRecordType.TAG_ALIAS,
                reason = "tagAliasDeleted",
                at = clock(),
                id = uuidFactory()
            ).toEntity()
        )
        dao.deleteById(alias.id)
    }
}

/** What a series page read gives the store (iOS `AO3ParsedSeries`). */
data class ParsedSeries(
    val ao3SeriesID: Int,
    val title: String,
    val partCount: Int,
    val isComplete: Boolean,
    val wordCount: Int,
    val partWorkIDs: List<Int>,
    /** False when only page 1 of a multi-page series was read. */
    val hasCompleteWorkList: Boolean
)

/** iOS `SavedSeriesStore`. Device-local: saved series never travel in a backup or sync. */
class SavedSeriesStore(
    private val dao: SavedSeriesDao,
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    private val clock: () -> Instant = Instant::now
) {
    /** One row per AO3 series; never keeps a partial work list as if it were the whole series. */
    suspend fun upsert(parsed: ParsedSeries, now: Instant = clock()): SavedSeriesEntity? {
        if (parsed.ao3SeriesID <= 0) return null
        val title = parsed.title.trim()
        val partCount = maxOf(0, parsed.partCount)
        val wordCount = maxOf(0, parsed.wordCount)
        val workIDs = SavedSeriesRules.normalizedPartWorkIDs(parsed.partWorkIDs)
        val matches = dao.getByAo3SeriesId(parsed.ao3SeriesID)
        val existing = matches.firstOrNull()
        if (existing != null) {
            matches.drop(1).forEach { dao.deleteById(it.id) }
            val partWorkIDsRaw = when {
                parsed.hasCompleteWorkList -> SavedSeriesRules.encodePartWorkIDs(workIDs)
                // Don't leave an outdated or partial list pretending to be complete after growth.
                partCount > 0 && existing.partWorkIDs.size != partCount -> ""
                else -> existing.partWorkIDsRaw
            }
            val updated = existing.copy(
                title = title.ifEmpty { existing.title },
                partCount = partCount,
                isComplete = parsed.isComplete,
                wordCount = wordCount,
                partWorkIDsRaw = partWorkIDsRaw,
                checkedAt = now,
                lastModifiedAt = now
            )
            dao.upsert(updated)
            return updated
        }
        val created = SavedSeriesEntity(
            id = uuidFactory(),
            ao3SeriesID = parsed.ao3SeriesID,
            title = title,
            partCount = partCount,
            isComplete = parsed.isComplete,
            wordCount = wordCount,
            partWorkIDsRaw = if (parsed.hasCompleteWorkList) SavedSeriesRules.encodePartWorkIDs(workIDs) else "",
            checkedAt = now,
            lastModifiedAt = now
        )
        dao.upsert(created)
        return created
    }
}

/** iOS `InsightsEventStore.recordChapters` / `recordAction`. */
class InsightsEventStore(private val dao: InsightsEventDao) {
    suspend fun recordChapters(
        ao3WorkID: Int,
        workID: String? = null,
        previous: Int,
        posted: Int,
        detectedAt: Instant,
        postedDate: Instant?
    ) {
        val observation = ChapterUpdateObservation(
            workID = workID,
            ao3WorkID = ao3WorkID,
            previousChapterCount = previous,
            chapterCount = posted,
            detectedAt = detectedAt,
            postedDate = postedDate?.takeIf { !it.isAfter(detectedAt) },
            lastModifiedAt = detectedAt
        )
        if (!observation.isValid) return
        val prior = dao.getChapterUpdate(observation.id)?.toObservation()
        if (prior == null) {
            dao.upsertChapterUpdate(observation.toEntity())
            return
        }
        // Checking the same count again isn't a new edit.
        val merged = prior.merged(observation).withLastModifiedAt(prior.lastModifiedAt)
        if (merged == prior) return
        val clock = maxOf(prior.lastModifiedAt, observation.lastModifiedAt)
        dao.upsertChapterUpdate(merged.withLastModifiedAt(clock).toEntity())
    }

    /**
     * Records the user's own kudos, bookmark or comment. A repeated kudos is no new fact; an
     * observed bookmark whose privacy did not change is not either.
     */
    suspend fun recordAction(
        kind: OwnAO3ActionKind,
        ao3WorkID: Int,
        username: String?,
        bookmarkIsPrivate: Boolean? = null,
        at: Instant = Instant.now(),
        observed: Boolean = false
    ) {
        val account = InsightsEventIdentity.account(username) ?: return
        val observation = OwnAO3ActionObservation(
            ao3WorkID = ao3WorkID,
            account = account,
            kindRaw = kind.rawValue,
            bookmarkIsPrivate = bookmarkIsPrivate,
            lastModifiedAt = at
        )
        if (!observation.isValid) return
        val prior = dao.getOwnAction(observation.id)?.toObservation()
        if (prior == null) {
            dao.upsertOwnAction(observation.toEntity())
            return
        }
        if (kind == OwnAO3ActionKind.KUDOS || (observed && prior.bookmarkIsPrivate == bookmarkIsPrivate)) return
        val merged = prior.merged(observation)
        if (merged != prior) dao.upsertOwnAction(merged.toEntity())
    }
}
