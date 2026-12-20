package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.Bookmark
import io.github.cidy02.kudos.core.model.CoverArtResolution
import io.github.cidy02.kudos.core.model.CustomFont
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.core.model.canonicalizeCollectionMembershipRecordId
import io.github.cidy02.kudos.core.model.collectionMembershipRecordId
import io.github.cidy02.kudos.core.model.readiumProgress
import io.github.cidy02.kudos.core.model.totalProgressionIn
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.data.local.entity.QueueSourceEntity
import io.github.cidy02.kudos.data.local.entity.ReadingFavoriteEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.reader.ReaderProgressGate
import io.github.cidy02.kudos.works.EpubImportMetadata
import io.github.cidy02.kudos.works.WorkIdentityIndex
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkTags
import java.io.File
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlin.math.abs

/**
 * Restore semantics aligned with Apple `KudosBackup` + `SyncMerge`:
 * - [BackupImportMode.RECONCILE] (default / folder sync): LWW on work metadata
 *   via [lastModifiedAt] and progress via [progressModifiedAt] / [lastReadDate]
 * - [BackupImportMode.MERGE] (file Merge): add-only; keep existing overlap
 * - Local Room tombstones suppress resurrection. Incoming unsigned tombstones
 *   still drop (Phase 1). Incoming signed tombstones are adopted only when the
 *   signature verifies and the signer public key is already trusted.
 * - Queues, memberships, annotations stored and restored by id (LWW)
 */
object BackupMergeService {
    fun merge(
        current: BackupLibrarySnapshot,
        backup: KudosBackupPackage,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        now: Instant = Instant.now(),
        trustedPublicKeys: Set<String> = emptySet(),
        /**
         * False for every batch of a sync but its last. The batches are one restore: iOS
         * selects every asset, restores once, and marks queued works preserved at the end.
         * Marked after an earlier batch, a queued work's old EPUB was protected from the
         * corrected one a later batch carried.
         */
        normalizeQueuePreservation: Boolean = true,
        /** Apply-only identity decisions from capture; does not rewrite archive record IDs. */
        workIdRemapForApply: Map<String, String> = emptyMap(),
        /** Where an incoming EPUB is staged while its package is checked. Null keeps the process temp dir. */
        cacheDirectory: File? = null
    ): BackupMergeResult {
        val manifest = BackupValidator.validateManifest(backup.manifest, now)
        val exportedAt = parseOptionalInstant(manifest.exportedAt)
        val epubFilesById = backup.epubFilesByWorkId.normalizedWorkFileMap()
        val currentEpubIds = current.epubWorkIds.map(BackupPaths::normalizeIdForComparison).toSet()

        var summary = BackupRestoreSummary()
        // Loaders, not bytes: an archive's EPUBs are read one at a time, when checked and when
        // installed, so a restore never holds the whole library in memory (DATA-8).
        val epubFilesToWrite = linkedMapOf<String, () -> ByteArray?>()
        val epubIncomingModifiedAt = linkedMapOf<String, Instant?>()

        // Phase 1: unsigned incoming still drop. Phase 2: verify + already-trusted
        // signer → adopt into the local store and this batch's TombstoneIndex.
        // A file never writes the trust store. Replace still does not mint
        // tombstones for omitted works, and still ignores pre-existing local
        // suppressors so the snapshot can load.
        val tombstonesById = current.tombstones
            .associateByTo(linkedMapOf()) { BackupPaths.normalizeIdForComparison(it.id) }
        val adoptedIncoming = ArrayList<SyncTombstone>()
        // Count-only unknown-signer badge source (D9b Android pairing UI): ids
        // whose signature verified but whose signer isn't trusted yet. Not
        // persisted here — BackupRepository.mergePackage feeds this into
        // SettingsRepository.recordUnknownSignerTombstoneIds after the merge.
        val unknownSignerIds = linkedSetOf<String>()
        // iOS's key (`recordTypeRaw|recordID`) for every adopted marker, so a later deletion of the
        // same record replaces the earlier one (DATA-1 for pass-through kinds, DATA-7 X-7 for all).
        val adoption = TombstoneAdoption(current.tombstones)
        // iOS `KudosBackupService.restore`: the shared list, then the insights-event markers
        // from their own key (only those kinds are read from it).
        val archivedTombstones = manifest.tombstones + manifest.insightsEventTombstones.orEmpty()
            .filter { SyncTombstoneRecordType.isInsightsEvent(it.recordTypeRaw) }
        archivedTombstones.forEach { archived ->
            // A kind this build does not apply (a newer app's kind) touches no local data, like iOS skipping a kind it does not know; a blank
            // kind still fails the import (owner decision 18 A, 2026-11-25). DATA-1: a trusted, signed
            // one is still kept, so every manifest this device writes carries it on.
            val kind = archived.recordTypeRaw.trim()
            if (SyncTombstoneRecordType.isPassThrough(kind)) {
                adoption.adoptPassThrough(
                    archived = archived,
                    exportedAt = exportedAt,
                    now = now,
                    trustedPublicKeys = trustedPublicKeys,
                    tombstonesById = tombstonesById,
                    adopted = adoptedIncoming,
                    unknownSignerIds = unknownSignerIds
                )
                return@forEach
            }
            // Only createdAt is inside the signed payload. lastModifiedAt
            // decides suppression, so never let an unsigned wire field set it.
            // Then min(createdAt, exportedAt) so a pinned tombstone still
            // cannot outrank the snapshot that carries it (iOS G5 clamp).
            val incoming = archived.toSyncTombstone(exportedAt)
                .let { it.copy(lastModifiedAt = it.createdAt) }
                .let { pinned ->
                    if (exportedAt != null && pinned.lastModifiedAt.isAfter(exportedAt)) {
                        pinned.copy(lastModifiedAt = exportedAt)
                    } else {
                        pinned
                    }
                }
            if (!TombstoneSigning.verify(incoming)) return@forEach
            if (!TombstoneSigning.isTrustedSigner(incoming.signerPublicKey, trustedPublicKeys)) {
                unknownSignerIds += BackupPaths.normalizeIdForComparison(incoming.id)
                return@forEach
            }
            // DATA-7 (X-7), iOS `NewestTombstoneWinsTests`: held by `recordTypeRaw|recordID`, the
            // newest deletion wins and a permanent one wins a tie. A later deletion of a record this
            // device holds a marker for is carried onto that row (signed identity included, as iOS
            // `theAdoptedRowStillVerifiesAndTakesTheSignedIdentity`); an incoming row id that names
            // another record's row is still never written over.
            adoption.place(incoming, tombstonesById, adoptedIncoming)
        }
        // Replace ignores every suppressor (local or adopted) so the snapshot
        // can load. Adopted trusted rows still write back via tombstonesById.
        val tombstoneIndex = TombstoneIndex(
            tombstones = if (mode == BackupImportMode.REPLACE_LIBRARY) {
                emptyList()
            } else {
                tombstonesById.values.toList()
            },
            exportedAt = exportedAt,
            now = now
        )
        // Provenance before any Replace omission mints a deletion. Captured and
        // adopted records must never be cancelled by an apply-time keep decision.
        val tombstoneIdsBeforeOmissions = tombstonesById.keys.toSet()

        val worksById = current.works
            .associateByTo(linkedMapOf()) { BackupPaths.normalizeIdForComparison(it.id) }
        val userTagsByWorkId = current.userTagsByWorkId
            .mapKeys { BackupPaths.normalizeIdForComparison(it.key) }
            .mapValues { it.value.normalizedNames() }
            .toMutableMap()
        val identity = WorkIdentityIndex.snapshot(current.works)
        // Archived work UUID → local row UUID after ao3 / canonical-URL rematch.
        val workIdRemap = linkedMapOf<String, String>()

        manifest.works.forEach { archived ->
            val archivedId = BackupPaths.canonicalUuid(archived.id, "work.id")
            val existing = workIdRemapForApply[archivedId]?.let { worksById[it] } ?: identity.existingWork(
                ao3WorkId = archived.ao3WorkID?.toLong(),
                sourceUrl = archived.sourceURL,
                recordId = archivedId
            )
            val targetId = existing?.let { BackupPaths.normalizeIdForComparison(it.id) } ?: archivedId

            if (existing == null && tombstoneIndex.suppressesWorkResurrection(archived)) {
                summary = summary.copy(worksSuppressed = summary.worksSuppressed + 1)
                return@forEach
            }
            // iOS `summary.works` is every archived work that was not suppressed.
            summary = summary.copy(worksRestored = summary.worksRestored + 1)
            workIdRemap[archivedId] = targetId

            val incomingModifiedAt = resolveIncomingLastModifiedAt(
                lastModifiedAt = archived.lastModifiedAt,
                dateAdded = archived.dateAdded,
                exportedAt = exportedAt,
                now = now
            )

            // Whether the archive's EPUB may be written over this work's (iOS
            // `KudosBackupService.restore`, around `mayReplaceEPUB`).
            //
            // The file on disk decides, not the `hasEpub` flag: a flag with no file
            // has nothing to protect, and "a work with no local file can always be
            // filled in" (iOS marks such a work `.missingFile` at launch).
            val existingHasFile = targetId in currentEpubIds
            val mayReplace = mayRestoreEpub(existing, existingHasFile, mode, incomingModifiedAt)
            // Check only what would be written, and never let bytes that are not a
            // readable EPUB replace a file or claim one. iOS stages and inspects the
            // asset the same way and skips an invalid one, leaving the existing
            // file, `hasEPUB` and preservation as they were.
            val packagedKey = when {
                archivedId in epubFilesById -> archivedId
                targetId in epubFilesById -> targetId
                else -> null
            }
            // Read only bytes that may be written. A lazily read archive entry that fails its
            // record reads as null: iOS refuses such bytes and reports the same absence.
            val packagedEpub = packagedKey?.takeIf { mayReplace }?.let { epubFilesById[it] }
            val incomingEpub = packagedEpub
                ?.takeIf { EpubImportMetadata.isReadablePackage(it, cacheDirectory) }
            // iOS counts a promised EPUB only when nothing usable arrived and
            // this device has no file. Bytes that are present but unreadable are
            // refused above and are not this absence.
            val nothingArrived = packagedKey == null || (mayReplace && packagedEpub == null)
            if (nothingArrived && archived.hasEPUB && !existingHasFile) {
                summary = summary.copy(
                    worksMissingPromisedEPUB = summary.worksMissingPromisedEPUB + 1
                )
            }
            val existingHasEpub = existingHasFile || existing?.hasEpub == true
            val restoredHasEpub = incomingEpub != null || existingHasEpub

            val restoredBase = archived.toSavedWork(
                hasEpub = restoredHasEpub,
                exportedAt = exportedAt,
                now = now
            )
            val restored = restoredBase.copy(
                id = existing?.id ?: restoredBase.id,
                lastModifiedAt = incomingModifiedAt ?: restoredBase.dateAdded
            )
            worksById[targetId] = if (existing == null) {
                summary = summary.copy(worksCreated = summary.worksCreated + 1)
                // iOS `SavedWork.init` names the file `<UUID>.epub` and `apply`
                // keeps that non-empty local identifier. A custom archived name
                // does not survive a restore onto an empty library.
                // DATA-7 (X-2f): no digest from the archive. iOS never restores `epubDigest`; the
                // install below stamps the digest of the bytes this device actually writes.
                restored.copy(assetIdentifier = BackupPaths.iosEpubAssetIdentifier(restored.id), epubDigest = "")
            } else if (mode == BackupImportMode.MERGE && existing.isDeleted && archived.isDeleted != true) {
                // A live archive copy can undo a Replace that parked this work.
                // An archived deletion keeps the local recovery window and tombstone intact.
                // The clocks decide the fields, as iOS's `apply` does: copying the archive
                // row put last month's reading position over today's (audit A3-2).
                summary = summary.copy(worksUpdated = summary.worksUpdated + 1)
                val retracted = WorkRepository.retractWorkTombstone(
                    tombstonesById.values.toList(), existing.id,
                    existing.ao3WorkID ?: archived.ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(existing.sourceUrl)
                        ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }?.toInt(),
                    existing.sourceUrl.ifEmpty { archived.sourceURL }
                )
                val retainedIds = retracted.mapTo(mutableSetOf()) { BackupPaths.normalizeIdForComparison(it.id) }
                tombstonesById.keys.retainAll(retainedIds)
                mergeWork(
                    existing.copy(isDeleted = false, deletedAt = null, permanentDeletionScheduledAt = null),
                    restored, archived, incomingModifiedAt, exportedAt, now
                ).copy(isDeleted = false, deletedAt = null, permanentDeletionScheduledAt = null)
            } else if (mode == BackupImportMode.MERGE) {
                // DATA-7 (X-3), iOS Merge overlap: the local row is left entirely as it is
                // (`continue` before `apply`), `downloadedAt` included. Only a missing file is filled.
                existing
            } else if (mode == BackupImportMode.REPLACE_LIBRARY) {
                summary = summary.copy(worksUpdated = summary.worksUpdated + 1)
                applyReplaceWork(existing, restored, archived, now)
            } else {
                summary = summary.copy(worksUpdated = summary.worksUpdated + 1)
                mergeWork(existing, restored, archived, incomingModifiedAt, exportedAt, now)
            }
            // Asset state is device-local and follows disk, independently of which
            // metadata snapshot won (including add-only File Merge).
            val merged = worksById.getValue(targetId)
            worksById[targetId] = merged.copy(
                hasEpub = incomingEpub != null || existingHasFile,
                remoteEpubPending = when {
                    incomingEpub != null -> false
                    archived.hasEPUB && !existingHasFile -> true
                    else -> existing?.remoteEpubPending ?: false
                }
            )
            if (incomingEpub != null) {
                // DATA-2, iOS `replaceEPUB`: counts measured from other bytes go. A full restore then
                // re-applies the record's own validated counts; Merge's gap-fill of a missing file
                // leaves the metadata alone, as on iOS.
                val gapFillOnly = mode == BackupImportMode.MERGE && existing != null && !existing.isDeleted
                worksById[targetId] = WorkRecordFieldsMerge.afterEpubInstall(
                    work = worksById.getValue(targetId),
                    previousDigest = existing?.epubDigest.orEmpty(),
                    newDigest = BackupPaths.sha256(incomingEpub),
                    archived = archived.takeUnless { gapFillOnly }
                )
            }
            identity.index(worksById.getValue(targetId))

            if (incomingEpub != null && packagedKey != null) {
                epubFilesToWrite[targetId] = { epubFilesById[packagedKey] }
                epubIncomingModifiedAt[targetId] = incomingModifiedAt
            }

            // DATA-7 (X-5b), iOS: user tags are a union in every mode, Replace included. There is
            // no per-tag deletion record, so absence never removes one ("A2-F1").
            val mergedTags = if (mode == BackupImportMode.MERGE && existing != null && !existing.isDeleted) {
                userTagsByWorkId[targetId].orEmpty()
            } else {
                (userTagsByWorkId[targetId].orEmpty() + archived.userTags).normalizedNames()
            }
            if (mergedTags.isNotEmpty()) {
                userTagsByWorkId[targetId] = mergedTags
            }
        }

        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            val keptWorkIds = workIdRemap.values.toSet()
            worksById.keys.toList().forEach { id ->
                if (id in keptWorkIds) return@forEach
                val existing = worksById[id] ?: return@forEach
                if (existing.isDeleted) return@forEach
                // Recently Deleted, no SyncTombstone. Keep the EPUB and tags.
                worksById[id] = existing.copy(
                    isDeleted = true,
                    deletedAt = now,
                    permanentDeletionScheduledAt = now.plus(WorkRepository.RECOVERY_WINDOW)
                )
                summary = summary.copy(worksRemoved = summary.worksRemoved + 1)
            }
        }

        val bookmarks = mergeBookmarks(
            current.bookmarks,
            manifest.bookmarks,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            now = now,
            tombstonesById = tombstonesById
        ).also {
            summary = summary.copy(
                bookmarksCreated = it.created,
                bookmarksUpdated = it.updated
            )
        }.items

        val fontMerge = mergeFonts(
            currentFonts = current.fonts,
            currentFontFiles = current.fontFilesByFileName,
            manifestFonts = manifest.fonts,
            backupFontFiles = backup.fontFilesByFileName,
            exportedAt = exportedAt
        )
        summary = summary.copy(
            fontsCreated = fontMerge.created,
            fontsUpdated = fontMerge.updated
        )

        val collections = if (mode == BackupImportMode.REPLACE_LIBRARY) {
            manifest.collections?.let { replaceCollections(current.collections, it, workIdRemap, exportedAt) }
                ?: MergeItems(current.collections, 0, 0)
        } else {
            mergeCollections(
                current.collections,
                manifest.collections.orEmpty(),
                tombstoneIndex,
                mode,
                exportedAt,
                now,
                workIdRemap
            )
        }.also {
            summary = summary.copy(
                collectionsCreated = it.created,
                collectionsUpdated = it.updated
            )
        }.items

        val savedSearches = mergeSavedSearches(
            current.savedSearches,
            manifest.savedSearches,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            now = now,
            tombstonesById = tombstonesById
        ).also {
            summary = summary.copy(
                savedSearchesCreated = it.created,
                savedSearchesUpdated = it.updated
            )
        }.items

        val queueMerge = mergeQueues(
            currentQueues = current.readingQueues,
            currentMemberships = current.readingQueueMemberships,
            currentQueueTagNames = current.queueTagNamesByQueueId,
            incomingQueues = manifest.readingQueues,
            incomingMemberships = manifest.readingQueueMemberships,
            worksById = worksById,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            now = now,
            workIdRemap = workIdRemap
        )
        summary = summary.copy(
            queuesCreated = queueMerge.queuesCreated,
            queuesUpdated = queueMerge.queuesUpdated,
            membershipsCreated = queueMerge.membershipsCreated,
            membershipsUpdated = queueMerge.membershipsUpdated,
            membershipsSuppressed = queueMerge.membershipsSuppressed,
            suppressedQueues = queueMerge.suppressedQueues,
            revivedQueues = queueMerge.revivedQueues,
            ambiguousQueueConflicts = queueMerge.ambiguousQueueConflicts
        )
        val restoredEpubIds = (currentEpubIds + epubFilesToWrite.keys)
            .map(BackupPaths::normalizeIdForComparison)
            .toSet()
        // iOS `ReadingQueueService.normalize` runs at the end of restore.
        // Port the queued-work half: membership implies isQueuedForLater, a
        // queued file is preserved, and unknown metadata that still needs an
        // AO3 refresh becomes pending. Unqueued preservation stays pass-through
        // (BackupEpubPreservationPassThroughTest): Android must not invent
        // `notPreserved` for a work the archive did not queue.
        normalizeQueuedWorks(
            worksById = worksById,
            memberships = queueMerge.memberships,
            epubIds = restoredEpubIds,
            now = now,
            reconcilePreservation = normalizeQueuePreservation
        )
        val finishedQueues = if (mode == BackupImportMode.REPLACE_LIBRARY && manifest.readingQueues == null) {
            queueMerge.queues
        } else {
            // Replace's absence cleanup never changes the omitted system queue.
            finishRestoredQueues(queueMerge.queues, queueMerge.memberships).map { queue ->
                if (mode == BackupImportMode.REPLACE_LIBRARY && queue.kindRaw == ReadingQueueKind.SAVED_FOR_LATER &&
                    manifest.readingQueues.orEmpty().none { it.kindRaw == ReadingQueueKind.SAVED_FOR_LATER }
                ) {
                    current.readingQueues.firstOrNull { it.id == queue.id } ?: queue
                } else queue
            }
        }

        // DATA-4, iOS `restore`: each archived queue's sources after the saved searches, then the
        // smart-queue sweep. The pass also sets the queues' two source clocks.
        val queueSourceMerge = QueueAndSessionRecords.mergeQueueSources(
            current = current.queueSources,
            incomingQueues = manifest.readingQueues,
            queues = finishedQueues,
            queueIdRemap = queueMerge.queueIdRemap,
            savedSearches = savedSearches,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            now = now,
            tombstonesById = tombstonesById
        )
        val restoredQueues = queueSourceMerge.queues.sortedBy { it.sortOrder }

        val readingSessions = mergeReadingSessions(
            current = current.readingSessions,
            incoming = manifest.readingSessions,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            workIdRemap = workIdRemap,
            now = now,
            tombstonesById = tombstonesById
        )
        val readingFavorites = mergeReadingFavorites(
            current = current.readingFavorites,
            incoming = manifest.readingFavorites,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            workIdRemap = workIdRemap,
            now = now,
            tombstonesById = tombstonesById
        )
        val fandomReadWatermarks = mergeFandomReadWatermarks(
            current = current.fandomReadWatermarks,
            incoming = manifest.fandomReadWatermarks,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            now = now,
            tombstonesById = tombstonesById
        )

        // DATA-3, iOS `restore`: the insights events, then followed tags and tag aliases.
        val chapterUpdateEvents = TagAndInsightsRecords.mergeChapterUpdateEvents(
            current.chapterUpdateEvents, manifest.chapterUpdateEvents, mode, now, tombstonesById
        )
        val ownAO3ActionEvents = TagAndInsightsRecords.mergeOwnAO3ActionEvents(
            current.ownAO3ActionEvents, manifest.ownAO3ActionEvents, mode, now, tombstonesById
        )
        val followedTags = TagAndInsightsRecords.mergeFollowedTags(
            current.followedTags, manifest.followedTags, tombstoneIndex, mode, now, tombstonesById
        )
        val tagAliases = TagAndInsightsRecords.mergeTagAliases(
            current.tagAliases, manifest.tagAliases, tombstoneIndex, mode, now, tombstonesById
        )

        val annotationMerge = mergeAnnotations(
            current = current.annotations,
            incoming = manifest.annotations,
            worksById = worksById,
            tombstoneIndex = tombstoneIndex,
            mode = mode,
            exportedAt = exportedAt,
            now = now,
            workIdRemap = workIdRemap,
            tombstonesById = tombstonesById
        )
        summary = summary.copy(
            annotationsCreated = annotationMerge.created,
            annotationsUpdated = annotationMerge.updated,
            annotationsSuppressed = annotationMerge.suppressed
        )

        val settings = if (mode == BackupImportMode.REPLACE_LIBRARY) {
            current.settings
        } else {
            // iOS `KudosBackup.swift` keeps `custom:<name>` only when that exact
            // file is on disk (or about to be written). A `-restored-N` copy or
            // a case-variant beside it is not the font the reader picked.
            val presentFontFiles = current.fontFilesByFileName.keys + fontMerge.filesToWrite.keys
            BackupValidator
                .normalizeSettings(manifest.settings, presentFontFiles)
                .toCoreBackupSettings()
        }

        return BackupMergeResult(
            snapshot = BackupLibrarySnapshot(
                pronunciations = current.pronunciations.merging(manifest.pronunciations),
                works = worksById.values.sortedByDescending { it.dateAdded },
                userTagsByWorkId = userTagsByWorkId,
                bookmarks = bookmarks,
                fonts = fontMerge.items,
                collections = collections,
                savedSearches = savedSearches,
                settings = settings,
                epubWorkIds = currentEpubIds + epubFilesToWrite.keys,
                fontFilesByFileName = current.fontFilesByFileName + fontMerge.filesToWrite,
                tombstones = tombstonesById.values.sortedBy { it.id },
                readingQueues = restoredQueues,
                queueSources = queueSourceMerge.sources,
                readingQueueMemberships = queueMerge.memberships,
                annotations = annotationMerge.items,
                readingSessions = readingSessions,
                readingFavorites = readingFavorites,
                fandomReadWatermarks = fandomReadWatermarks,
                followedTags = followedTags,
                tagAliases = tagAliases,
                chapterUpdateEvents = chapterUpdateEvents,
                ownAO3ActionEvents = ownAO3ActionEvents,
                queueTagNamesByQueueId = queueMerge.queueTagNamesByQueueId
            ),
            summary = summary,
            capturedSnapshot = current,
            sourceManifest = manifest,
            mergedAt = now,
            normalizeQueuePreservationForApply = normalizeQueuePreservation,
            replaceOmissionTombstoneIds = tombstonesById.keys - tombstoneIdsBeforeOmissions,
            epubFilesToWriteByWorkId = LazyByteMap(epubFilesToWrite),
            epubIncomingModifiedAtByWorkId = epubIncomingModifiedAt,
            fontFilesToWriteByFileName = fontMerge.filesToWrite,
            mode = mode,
            unknownSignerTombstoneIds = unknownSignerIds,
            adoptedIncomingTombstoneIds = adoptedIncoming
                .map { BackupPaths.normalizeIdForComparison(it.id) }
                .toSet(),
            removedSavedSearches = current.savedSearches.filter { local ->
                savedSearches.none { merged ->
                    BackupPaths.normalizeIdForComparison(merged.id) ==
                        BackupPaths.normalizeIdForComparison(local.id)
                }
            },
            removedBookmarks = current.bookmarks.filter { local ->
                bookmarks.none { it.urlString == local.urlString }
            },
            removedCollections = current.collections.filter { local ->
                collections.none {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id)
                }
            },
            removedReadingQueues = current.readingQueues.filter { local ->
                restoredQueues.none {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id)
                }
            },
            removedAnnotations = current.annotations.filter { local ->
                annotationMerge.items.none {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id)
                }
            },
            removedReadingSessions = current.readingSessions.filter { local ->
                readingSessions.none { it.id == local.id }
            },
            removedReadingFavorites = current.readingFavorites.filter { local ->
                readingFavorites.none { it.id == local.id }
            },
            removedFandomReadWatermarks = current.fandomReadWatermarks.filter { local ->
                fandomReadWatermarks.none { it.id == local.id }
            },
            removedFollowedTags = current.followedTags.filter { local ->
                followedTags.none { BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id) }
            },
            removedTagAliases = current.tagAliases.filter { local ->
                tagAliases.none { BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id) }
            },
            removedChapterUpdateEvents = current.chapterUpdateEvents.filter { local ->
                chapterUpdateEvents.none { BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id) }
            },
            removedOwnAO3ActionEvents = current.ownAO3ActionEvents.filter { local ->
                ownAO3ActionEvents.none { BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id) }
            },
            removedQueueSources = current.queueSources.filter { local ->
                queueSourceMerge.sources.none {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(local.id)
                }
            },
            workIdRemap = workIdRemap
        )
    }

    /**
     * Called with the database locked by apply. Reuse the original archive (not the
     * already-merged rows, which contain stale local values) for clocked conflicts.
     * Replace becomes reconcile only for changed rows; unchanged rows still replace.
     */
    internal fun refreshForApply(result: BackupMergeResult, stored: BackupLibrarySnapshot): BackupMergeResult {
        val captured = result.capturedSnapshot
        val fresh = stored.copy(
            settings = captured.settings,
            epubWorkIds = captured.epubWorkIds + result.epubFilesToWriteByWorkId.keys,
            fontFilesByFileName = captured.fontFilesByFileName
        )
        val conflicts = mutableSetOf<String>()
        val deferred = mutableSetOf<String>()
        // Assets have already been planned. This pass only resolves database rows;
        // it neither installs bytes nor creates another restored-font identity.
        val remerged by lazy {
            merge(
                current = fresh.copy(tombstones = if (result.mode == BackupImportMode.REPLACE_LIBRARY) {
                    emptyList()
                } else result.snapshot.tombstones),
                backup = KudosBackupPackage(result.sourceManifest.copy(fonts = emptyList(), tombstones = emptyList())),
                mode = if (result.mode == BackupImportMode.MERGE) result.mode else BackupImportMode.RECONCILE,
                now = result.mergedAt,
                normalizeQueuePreservation = result.normalizeQueuePreservationForApply,
                workIdRemapForApply = result.workIdRemap
            ).snapshot
        }
        fun <T> retain(
            kind: String, originals: List<T>, merged: List<T>, held: List<T>,
            id: (T) -> String, resolve: (T) -> T = { it }
        ): List<T> {
            val before = originals.associateBy { BackupPaths.normalizeIdForComparison(id(it)) }
            val current = held.associateBy { BackupPaths.normalizeIdForComparison(id(it)) }
            return merged.mapNotNull { row ->
                val key = BackupPaths.normalizeIdForComparison(id(row))
                val original = before[key]
                val live = current[key]
                when {
                    live == original -> row
                    live == null -> null // Deleted since capture: do not resurrect it.
                    else -> {
                        conflicts += "$kind:$key"
                        if (kind in setOf("bookmark", "search", "font", "tombstone")) deferred += "$kind:$key"
                        if (original == null) live else resolve(live)
                    }
                }
            }
        }
        fun <T> unchanged(kind: String, removed: List<T>, held: List<T>, id: (T) -> String): List<T> {
            val current = held.associateBy { BackupPaths.normalizeIdForComparison(id(it)) }
            return removed.filter {
                val key = BackupPaths.normalizeIdForComparison(id(it))
                val live = current[key]
                if (live != null && live != it) conflicts += "$kind:$key"
                live == it
            }
        }
        fun <T> resolved(
            kind: String, rows: List<T>, live: T, id: (T) -> String,
            clock: (T) -> Instant?, onTie: () -> T = { live }
        ): T {
            val candidate = rows.firstOrNull {
                BackupPaths.normalizeIdForComparison(id(it)) == BackupPaths.normalizeIdForComparison(id(live))
            } ?: live
            // The existing >= rule is right for an unchanged row, but an edit made
            // during this import owns an equal clock tick. Retain existing fills.
            if (clock(live) != null && clock(candidate) == clock(live)) {
                val kept = onTie()
                if (kept != candidate) deferred += "$kind:${BackupPaths.normalizeIdForComparison(id(live))}"
                return kept
            }
            return candidate
        }

        val displacedDuringApply = linkedMapOf<String, ReadingAnnotation>()
        val snapshot = result.snapshot.copy(
            works = retain("work", captured.works, result.snapshot.works, fresh.works, { it.id }) { live ->
                var merged = remerged.works.firstOrNull {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(live.id)
                } ?: live
                val original = captured.works.firstOrNull {
                    BackupPaths.normalizeIdForComparison(it.id) == BackupPaths.normalizeIdForComparison(live.id)
                }
                val archived = result.sourceManifest.works.firstOrNull {
                    result.workIdRemap[BackupPaths.normalizeIdForComparison(it.id)] ==
                        BackupPaths.normalizeIdForComparison(live.id)
                }
                if (original != null && archived != null && live.copy(
                    progressModifiedAt = original.progressModifiedAt, lastReadDate = original.lastReadDate,
                    readiumLocator = original.readiumLocator, lastSpineIndex = original.lastSpineIndex,
                    lastScrollFraction = original.lastScrollFraction, legacyReaderProgress = original.legacyReaderProgress,
                    coverArtPreferenceRaw = original.coverArtPreferenceRaw,
                    coverArtPreferenceChangedAt = original.coverArtPreferenceChangedAt
                ) != original && resolveIncomingLastModifiedAt(archived.lastModifiedAt, archived.dateAdded,
                    parseOptionalInstant(result.sourceManifest.exportedAt), result.mergedAt) == live.effectiveLastModifiedAt
                ) {
                    val kept = mergeWork(live, merged, archived, incomingModifiedAtOverride = null,
                        exportedAt = parseOptionalInstant(result.sourceManifest.exportedAt), now = result.mergedAt)
                    if (kept != merged) deferred += "work:${BackupPaths.normalizeIdForComparison(live.id)}"
                    merged = kept
                }
                // Progress saves can leave lastModifiedAt alone, or share a clock tick.
                // A position saved during this import must never move back, in any mode.
                if (original != null && (live.progressModifiedAt != original.progressModifiedAt ||
                    live.lastReadDate != original.lastReadDate || live.readiumLocator != original.readiumLocator ||
                    live.lastSpineIndex != original.lastSpineIndex || live.lastScrollFraction != original.lastScrollFraction ||
                    live.legacyReaderProgress != original.legacyReaderProgress)
                ) {
                    if (merged.progressModifiedAt != live.progressModifiedAt || merged.lastReadDate != live.lastReadDate ||
                        merged.readiumLocator != live.readiumLocator || merged.lastSpineIndex != live.lastSpineIndex ||
                        merged.lastScrollFraction != live.lastScrollFraction || merged.legacyReaderProgress != live.legacyReaderProgress
                    ) deferred += "work:${BackupPaths.normalizeIdForComparison(live.id)}"
                    merged.copy(
                        progressModifiedAt = live.progressModifiedAt, lastReadDate = live.lastReadDate,
                        readiumLocator = live.readiumLocator, lastSpineIndex = live.lastSpineIndex,
                        lastScrollFraction = live.lastScrollFraction, legacyReaderProgress = live.legacyReaderProgress
                    )
                } else merged
            },
            bookmarks = retain("bookmark", captured.bookmarks, result.snapshot.bookmarks, fresh.bookmarks, { it.id }),
            fonts = retain("font", captured.fonts, result.snapshot.fonts, fresh.fonts, { it.id }),
            savedSearches = retain("search", captured.savedSearches, result.snapshot.savedSearches, fresh.savedSearches, { it.id }),
            collections = retain("collection", captured.collections, result.snapshot.collections, fresh.collections, { it.id }) {
                val live = it
                resolved("collection", remerged.collections, live, { row -> row.id }, { row -> row.lastModifiedAt ?: row.dateAdded }) {
                    result.sourceManifest.collections?.firstOrNull { archived ->
                        BackupPaths.normalizeIdForComparison(archived.id) == BackupPaths.normalizeIdForComparison(live.id)
                    }?.let { archived -> fillCollectionFields(live, archived, incomingWins = false,
                        exportedAt = parseOptionalInstant(result.sourceManifest.exportedAt)) } ?: live
                }
            },
            readingQueues = retain("queue", captured.readingQueues, result.snapshot.readingQueues, fresh.readingQueues, { it.id }) {
                val live = it
                resolved("queue", remerged.readingQueues, live, { row -> row.id }, { row ->
                    SyncMerge.effectiveQueueModifiedAt(row.dateUpdated, row.lastMembershipChangedAt,
                        fresh.readingQueueMemberships.filter { member -> member.queueID == row.id }
                            .map { member -> member.lastModifiedAt ?: member.queuedAt })
                }) {
                    result.sourceManifest.readingQueues?.firstOrNull { archived ->
                        BackupPaths.normalizeIdForComparison(archived.id) == BackupPaths.normalizeIdForComparison(live.id) ||
                            (live.kindRaw == ReadingQueueKind.SAVED_FOR_LATER && archived.kindRaw == live.kindRaw)
                    }?.let { archived -> fillQueueFields(live, archived, incomingWins = false,
                        exportedAt = parseOptionalInstant(result.sourceManifest.exportedAt)) } ?: live
                }
            },
            readingQueueMemberships = retain("membership", captured.readingQueueMemberships,
                result.snapshot.readingQueueMemberships, fresh.readingQueueMemberships, { it.id }) {
                resolved("membership", remerged.readingQueueMemberships, it, { row -> row.id }, { row -> row.lastModifiedAt ?: row.queuedAt })
            },
            annotations = retain("annotation", captured.annotations, result.snapshot.annotations, fresh.annotations, { it.id }) { live ->
                val chosen = resolved("annotation", remerged.annotations, live, { row -> row.id }, { row -> row.effectiveLastModifiedAt })
                if (live.note.isNotEmpty() && chosen.note != live.note) {
                    parkDisplacedNote(live, chosen.workID, displacedDuringApply, result.mergedAt)
                }
                chosen
            } + displacedDuringApply.values,
            readingSessions = retain("session", captured.readingSessions, result.snapshot.readingSessions, fresh.readingSessions, { it.id }) {
                resolved("session", remerged.readingSessions, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            readingFavorites = retain("favorite", captured.readingFavorites, result.snapshot.readingFavorites, fresh.readingFavorites, { it.id }) {
                resolved("favorite", remerged.readingFavorites, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            fandomReadWatermarks = retain("watermark", captured.fandomReadWatermarks,
                result.snapshot.fandomReadWatermarks, fresh.fandomReadWatermarks, { it.id }) {
                resolved("watermark", remerged.fandomReadWatermarks, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            followedTags = retain("followedTag", captured.followedTags, result.snapshot.followedTags, fresh.followedTags, { it.id }) {
                resolved("followedTag", remerged.followedTags, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            tagAliases = retain("tagAlias", captured.tagAliases, result.snapshot.tagAliases, fresh.tagAliases, { it.id }) {
                resolved("tagAlias", remerged.tagAliases, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            chapterUpdateEvents = retain("chapterUpdateEvent", captured.chapterUpdateEvents,
                result.snapshot.chapterUpdateEvents, fresh.chapterUpdateEvents, { it.id }) {
                resolved("chapterUpdateEvent", remerged.chapterUpdateEvents, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            ownAO3ActionEvents = retain("ownAO3ActionEvent", captured.ownAO3ActionEvents,
                result.snapshot.ownAO3ActionEvents, fresh.ownAO3ActionEvents, { it.id }) {
                resolved("ownAO3ActionEvent", remerged.ownAO3ActionEvents, it, { row -> row.id }, { row -> row.lastModifiedAt })
            },
            // DATA-4: a source changed since capture (a check, a visit) is kept as it is now.
            queueSources = retain("queueSource", captured.queueSources, result.snapshot.queueSources,
                fresh.queueSources, { it.id }),
            // Adopted archive deletions are not local apply conflicts to cancel.
            tombstones = retain("tombstone", captured.tombstones, result.snapshot.tombstones.filterNot {
                BackupPaths.normalizeIdForComparison(it.id) in result.adoptedIncomingTombstoneIds
            }, fresh.tombstones, { it.id }) + result.snapshot.tombstones.filter {
                BackupPaths.normalizeIdForComparison(it.id) in result.adoptedIncomingTombstoneIds
            },
            userTagsByWorkId = result.snapshot.userTagsByWorkId.mapValues { (id, names) ->
                val before = captured.userTagsByWorkId[id].orEmpty()
                val live = fresh.userTagsByWorkId[id].orEmpty()
                if (before == live) names else (live + (names - before.toSet())).normalizedNames()
            },
            queueTagNamesByQueueId = result.snapshot.queueTagNamesByQueueId.mapValues { (id, names) ->
                val before = captured.queueTagNamesByQueueId[id].orEmpty()
                val live = fresh.queueTagNamesByQueueId[id].orEmpty()
                if (before == live) names else (live + (names - before.toSet())).normalizedNames()
            }
        )
        val refreshed = result.copy(
            snapshot = snapshot,
            removedBookmarks = unchanged("bookmark", result.removedBookmarks, fresh.bookmarks) { it.id },
            removedSavedSearches = unchanged("search", result.removedSavedSearches, fresh.savedSearches) { it.id },
            removedCollections = unchanged("collection", result.removedCollections, fresh.collections) { it.id },
            removedReadingQueues = unchanged("queue", result.removedReadingQueues, fresh.readingQueues) { it.id },
            removedAnnotations = unchanged("annotation", result.removedAnnotations, fresh.annotations) { it.id },
            removedReadingSessions = unchanged("session", result.removedReadingSessions, fresh.readingSessions) { it.id },
            removedReadingFavorites = unchanged("favorite", result.removedReadingFavorites, fresh.readingFavorites) { it.id },
            removedFandomReadWatermarks = unchanged("watermark", result.removedFandomReadWatermarks, fresh.fandomReadWatermarks) { it.id },
            removedFollowedTags = unchanged("followedTag", result.removedFollowedTags, fresh.followedTags) { it.id },
            removedTagAliases = unchanged("tagAlias", result.removedTagAliases, fresh.tagAliases) { it.id },
            removedChapterUpdateEvents = unchanged(
                "chapterUpdateEvent", result.removedChapterUpdateEvents, fresh.chapterUpdateEvents
            ) { it.id },
            removedOwnAO3ActionEvents = unchanged(
                "ownAO3ActionEvent", result.removedOwnAO3ActionEvents, fresh.ownAO3ActionEvents
            ) { it.id },
            removedQueueSources = unchanged("queueSource", result.removedQueueSources, fresh.queueSources) { it.id }
        )
        val omissionKinds = mapOf(
            SyncTombstoneRecordType.BOOKMARK to "bookmark",
            SyncTombstoneRecordType.SAVED_SEARCH to "search",
            SyncTombstoneRecordType.READING_SESSION to "session",
            SyncTombstoneRecordType.READING_FAVORITE to "favorite",
            SyncTombstoneRecordType.FANDOM_READ_WATERMARK to "watermark",
            SyncTombstoneRecordType.FOLLOWED_TAG to "followedTag",
            SyncTombstoneRecordType.TAG_ALIAS to "tagAlias",
            SyncTombstoneRecordType.CHAPTER_UPDATE_EVENT to "chapterUpdateEvent",
            SyncTombstoneRecordType.OWN_AO3_ACTION_EVENT to "ownAO3ActionEvent"
        )
        val keptTombstones = refreshed.snapshot.tombstones.filterNot { tombstone ->
            val id = BackupPaths.normalizeIdForComparison(tombstone.id)
            val recordId = BackupPaths.normalizeIdForComparison(tombstone.recordID)
            // Only this merge's own omission records. An archive or another device's
            // deletion for the very same row remains intact, including its signature.
            id in result.replaceOmissionTombstoneIds &&
                "${omissionKinds[tombstone.recordTypeRaw]}:$recordId" in conflicts
        }
        return refreshed.copy(
            snapshot = refreshed.snapshot.copy(tombstones = keptTombstones),
            deferredRecordKeysForApply = deferred,
            summary = result.summary.copy(
                concurrentRowsChanged = conflicts.size, concurrentRowsDeferred = deferred.size
            )
        )
    }

    fun preview(
        current: BackupLibrarySnapshot,
        backup: KudosBackupPackage
    ): BackupImportPreview {
        val localActive = current.works.filterNot { it.isDeleted }
        val index = WorkIdentityIndex.snapshot(localActive)
        val fileIds = backup.manifest.works
            .map { BackupPaths.canonicalUuid(it.id, "work.id") }
            .toSet()
        val matchedLocalIds = mutableSetOf<String>()
        var willAdd = 0
        backup.manifest.works.forEach { archived ->
            val match = index.existingWork(
                ao3WorkId = archived.ao3WorkID?.toLong(),
                sourceUrl = archived.sourceURL,
                recordId = BackupPaths.canonicalUuid(archived.id, "work.id")
            )
            if (match != null) {
                matchedLocalIds += BackupPaths.normalizeIdForComparison(match.id)
            } else {
                willAdd += 1
            }
        }
        return BackupImportPreview(
            localWorkCount = localActive.size,
            fileWorkCount = fileIds.size,
            willAdd = willAdd,
            willRemove = localActive.count {
                BackupPaths.normalizeIdForComparison(it.id) !in matchedLocalIds
            },
            inBoth = matchedLocalIds.size,
            // iOS SettingsBackupPage.hasAnythingReplaceWouldRemove. Collections come
            // back including deleted rows, so a deleted shelf is not something Replace
            // would take. Saved for Later is excluded: it is always there.
            hasReplaceableRecords = localActive.isNotEmpty() ||
                current.bookmarks.isNotEmpty() ||
                current.savedSearches.isNotEmpty() ||
                current.collections.any { !it.isDeleted } ||
                current.readingQueues.any { it.kindRaw != ReadingQueueKind.SAVED_FOR_LATER }
        )
    }

    /**
     * Apple-aligned work merge: metadata/flags LWW on lastModifiedAt; progress LWW
     * on progressModifiedAt (fallback lastReadDate). Tags are unioned.
     */
    internal fun mergeWork(
        existing: SavedWork,
        restored: SavedWork,
        archived: BackupWork,
        incomingModifiedAtOverride: Instant? = null,
        exportedAt: Instant? = null,
        now: Instant = Instant.now()
    ): SavedWork {
        // Null means the archive clock was missing or rejected as future skew.
        val incomingModifiedAt = incomingModifiedAtOverride
        val localModifiedAt = existing.effectiveLastModifiedAt
        val incomingWins = SyncMerge.shouldApplyIncoming(localModifiedAt, incomingModifiedAt)

        val chosen = if (incomingWins) {
            restored.copy(
                id = existing.id,
                // Never lose a local EPUB just because the archive lacked one.
                hasEpub = existing.hasEpub || restored.hasEpub,
                // No hasEpub coercion: an EPUB on disk is what `isQueuedForLater`
                // already protects, and promoting it to `isSaved` silently
                // converted every queue-only work into a library work on merge.
                // iOS `apply`: the winning snapshot's kept flag, so a work un-kept on one
                // device is un-kept here. ORed, as it was, the flag could never turn off.
                isSaved = restored.isSaved,
                // ORed on iOS too, where membership then decides it; see `normalizeQueuedWorks`.
                isQueuedForLater = restored.isQueuedForLater || existing.isQueuedForLater,
                permanentDeletionScheduledAt = keptDeletionSchedule(
                    restored.permanentDeletionScheduledAt,
                    existing.isDeleted,
                    existing.permanentDeletionScheduledAt
                ),
                dateAdded = minInstant(existing.dateAdded, restored.dateAdded),
                createdAt = minNullableInstant(existing.createdAt, restored.createdAt),
                lastModifiedAt = maxInstant(existing.lastModifiedAt, incomingModifiedAt)
                    ?: incomingModifiedAt,
                hasGivenKudos = existing.hasGivenKudos || restored.hasGivenKudos,
                freedAt = existing.freedAt,
                authorIdentitiesJSON = existing.authorIdentitiesJSON,
                keepInProgressOverride = archived.keepInProgressOverride ?: existing.keepInProgressOverride,
                hiddenFromHistoryAt = if (archived.hiddenFromHistoryAt != null) restored.hiddenFromHistoryAt else existing.hiddenFromHistoryAt,
                assetIdentifier = existing.assetIdentifier.ifEmpty { restored.assetIdentifier },
                // iOS `apply` merges the seven AO3 tag lists whoever wins: a fandom only this
                // device had fetched was dropped by a newer archive (audit A23-4).
                workWarnings = mergeStringLists(existing.workWarnings, restored.workWarnings),
                workCategories = mergeStringLists(existing.workCategories, restored.workCategories),
                workTags = mergeStringLists(existing.workTags, restored.workTags),
                workFandoms = mergeStringLists(existing.workFandoms, restored.workFandoms),
                workCharacters = mergeStringLists(existing.workCharacters, restored.workCharacters),
                workRelationships = mergeStringLists(existing.workRelationships, restored.workRelationships),
                workFreeforms = mergeStringLists(existing.workFreeforms, restored.workFreeforms)
            )
        } else {
            // Keep local flags/metadata; still absorb non-destructive fills.
            existing.copy(
                hasEpub = existing.hasEpub || restored.hasEpub,
                isQueuedForLater = existing.isQueuedForLater || restored.isQueuedForLater,
                createdAt = minNullableInstant(existing.createdAt, restored.createdAt),
                workWarnings = mergeStringLists(existing.workWarnings, restored.workWarnings),
                workCategories = mergeStringLists(existing.workCategories, restored.workCategories),
                workTags = mergeStringLists(existing.workTags, restored.workTags),
                workFandoms = mergeStringLists(existing.workFandoms, restored.workFandoms),
                workCharacters = mergeStringLists(existing.workCharacters, restored.workCharacters),
                workRelationships = mergeStringLists(
                    existing.workRelationships,
                    restored.workRelationships
                ),
                workFreeforms = mergeStringLists(existing.workFreeforms, restored.workFreeforms),
                lastModifiedAt = maxInstant(existing.lastModifiedAt, incomingModifiedAt)
                    ?: existing.effectiveLastModifiedAt,
                hasGivenKudos = existing.hasGivenKudos || restored.hasGivenKudos,
                assetIdentifier = existing.assetIdentifier.ifEmpty { restored.assetIdentifier }
            )
        }
        val base = withIosScalarRules(chosen, existing, restored, archived, incomingWins)

        // A-573 / iOS T-573: cover choice merges ONLY on its own clock, never on lastModifiedAt.
        val (mergedCoverPreference, mergedCoverChangedAt) = mergeCoverArtPreference(
            existing = existing,
            archived = archived,
            mode = BackupImportMode.RECONCILE,
            now = now
        )

        // Preservation trio: store/re-emit only. Never invent a status. Prefer the
        // non-null side when one is absent so a local-wins merge does not wipe
        // values that only arrived on the archive (and vice versa).
        val withPreservation = base.copy(
            dateAdded = minInstant(existing.dateAdded, restored.dateAdded),
            // iOS `apply`: `newest(work.lastAvailabilityCheck, archived.lastAvailabilityCheck)`
            // whichever side wins (A68 #6): an older or absent date made the sweep re-ask AO3.
            lastAvailabilityCheck = maxInstant(existing.lastAvailabilityCheck, restored.lastAvailabilityCheck),
            ao3Unavailable = existing.ao3Unavailable || restored.ao3Unavailable,
            downloadedAt = if (archived.downloadedAt != null &&
                (incomingWins || existing.downloadedAt == null)
            ) {
                restored.downloadedAt
            } else {
                existing.downloadedAt
            },
            // iOS `apply`: preservation is monotonic under merge. An archive may promote a work
            // to "preserved", never demote one: the demoted status let the next restore
            // replace the bytes `mayReplaceEpub` protects (audit A3-1).
            epubPreservationStatusRaw = when {
                existing.epubPreservationStatusRaw == "preserved" -> "preserved"
                incomingWins || existing.epubPreservationStatusRaw == "notPreserved" ->
                    restored.epubPreservationStatusRaw ?: existing.epubPreservationStatusRaw
                else -> existing.epubPreservationStatusRaw ?: restored.epubPreservationStatusRaw
            },
            metadataSyncStatusRaw = if (incomingWins) {
                restored.metadataSyncStatusRaw ?: existing.metadataSyncStatusRaw
            } else {
                existing.metadataSyncStatusRaw ?: restored.metadataSyncStatusRaw
            },
            preservedAt = maxInstant(existing.preservedAt, restored.preservedAt),
            lastPreservationAttemptAt = maxInstant(
                existing.lastPreservationAttemptAt,
                restored.lastPreservationAttemptAt
            ),
            coverArtPreferenceRaw = mergedCoverPreference,
            coverArtPreferenceChangedAt = mergedCoverChangedAt
        )

        // DATA-2: status, bylines, cover pin, D3 counts and provenance, each under its iOS rule.
        return WorkRecordFieldsMerge.merge(
            into = applyProgressLww(withPreservation, existing, restored, archived, exportedAt),
            local = existing,
            archived = archived,
            incomingWins = incomingWins,
            replaces = false,
            now = now
        )
    }

    /**
     * DATA-7: the scalar rules of iOS `KudosBackupService.apply`, for both outcomes of the work
     * clock and for Replace (`incomingWins` true there, as iOS forces it):
     * - X-2: text fields follow `mergedText` (blank incoming never overwrites) and counters
     *   `mergedPositive` (zero or negative incoming never overwrites); `seriesPosition` is a guarded
     *   max and `knownChapterCount` fills an unknown or zero count;
     * - X-2b: `workTagsFetched` is ORed whoever wins, and `lastUpdateCheck` is the newer of the two;
     * - X-2d: `ao3WorkID` and `ao3SeriesID` are local-first (`work.ao3WorkID ?? archived.ao3WorkID ??
     *   from the URL`; [restored] carries the archive's value or the one read from its URL);
     * - X-2f: `epubDigest` is never taken from the archive. It names the bytes on this disk, and
     *   only an install of the archive's bytes ([WorkRecordFieldsMerge.afterEpubInstall]) stamps it.
     */
    private fun withIosScalarRules(
        merged: SavedWork,
        existing: SavedWork,
        restored: SavedWork,
        archived: BackupWork,
        incomingWins: Boolean
    ): SavedWork = merged.copy(
        title = iosMergedText(existing.title, restored.title, incomingWins),
        author = iosMergedText(existing.author, restored.author, incomingWins),
        summary = iosMergedText(existing.summary, restored.summary, incomingWins),
        sourceUrl = iosMergedText(existing.sourceUrl, restored.sourceUrl, incomingWins),
        rating = iosMergedText(existing.rating, restored.rating, incomingWins),
        language = iosMergedText(existing.language, restored.language, incomingWins),
        datePublished = iosMergedText(existing.datePublished, restored.datePublished, incomingWins),
        dateUpdated = iosMergedText(existing.dateUpdated, restored.dateUpdated, incomingWins),
        chapters = iosMergedText(existing.chapters, restored.chapters, incomingWins),
        seriesTitle = iosMergedText(existing.seriesTitle, restored.seriesTitle, incomingWins),
        seriesUrl = iosMergedText(existing.seriesUrl, restored.seriesUrl, incomingWins),
        wordCount = iosMergedPositive(existing.wordCount, restored.wordCount, incomingWins),
        kudos = iosMergedPositive(existing.kudos, restored.kudos, incomingWins),
        comments = iosMergedPositive(existing.comments, archived.comments, incomingWins),
        bookmarks = iosMergedPositive(existing.bookmarks, archived.bookmarks, incomingWins),
        hits = iosMergedPositive(existing.hits, archived.hits, incomingWins),
        seriesPosition = if (incomingWins || existing.seriesPosition == 0) {
            maxOf(existing.seriesPosition, restored.seriesPosition)
        } else {
            existing.seriesPosition
        },
        knownChapterCount = if (archived.knownChapterCount != null &&
            (incomingWins || (existing.knownChapterCount ?: 0) == 0)
        ) {
            archived.knownChapterCount
        } else {
            existing.knownChapterCount
        },
        ao3SeriesID = existing.ao3SeriesID ?: archived.ao3SeriesID,
        ao3WorkID = existing.ao3WorkID ?: restored.ao3WorkID,
        workTagsFetched = existing.workTagsFetched || restored.workTagsFetched,
        // iOS `newest(work.lastUpdateCheck, archived.lastUpdateCheck)`, whoever wins.
        lastUpdateCheck = maxInstant(existing.lastUpdateCheck, restored.lastUpdateCheck),
        epubDigest = existing.epubDigest
    )

    /**
     * A-573 / iOS T-573 (`KudosBackup.swift:6341-6354`): the per-work cover choice is its own
     * field with its own clock ([CoverArtResolution.incomingWins]); `lastModifiedAt` (reading,
     * refreshing, favouriting) plays no part. [BackupImportMode.REPLACE_LIBRARY] adopts any
     * present archived value whatever the stamps so a restore rolls back; an absent key never
     * clears a local choice or stamp in any mode.
     */
    internal fun mergeCoverArtPreference(
        existing: SavedWork,
        archived: BackupWork,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        now: Instant = Instant.now()
    ): Pair<String?, Instant?> {
        val archivedPreference = archived.coverArtPreference
            ?: return existing.coverArtPreferenceRaw to existing.coverArtPreferenceChangedAt
        val incomingStamp = BackupValidator.parseClampedOptionalInstant(
            archived.coverArtPreferenceChangedAt,
            now
        )
        val adopt = mode == BackupImportMode.REPLACE_LIBRARY || CoverArtResolution.incomingWins(
            localRaw = existing.coverArtPreferenceRaw,
            localStamp = existing.coverArtPreferenceChangedAt,
            incomingRaw = archivedPreference,
            incomingStamp = incomingStamp,
            now = now
        )
        return if (adopt) {
            archivedPreference to incomingStamp
        } else {
            // A fast clock's stamp is healed to the ceiling, so it cannot outrank every later peer edit (iOS T-573).
            existing.coverArtPreferenceRaw to existing.coverArtPreferenceChangedAt?.let {
                minOf(it, now.plus(FUTURE_CLOCK_SKEW))
            }
        }
    }

    /**
     * Prefer newer progress. When the archive lacks progress timestamps, keep
     * local progress if local [lastReadDate] is later (non-destructive default).
     */
    private fun applyProgressLww(
        base: SavedWork,
        existing: SavedWork,
        restored: SavedWork,
        archived: BackupWork,
        exportedAt: Instant? = null
    ): SavedWork {
        val incomingHasProgress = restored.lastReadDate != null ||
            restored.lastSpineIndex > 0 ||
            restored.lastScrollFraction > 0.0 ||
            !restored.readiumLocator.isNullOrBlank()
        if (!incomingHasProgress) {
            return base.copy(
                lastSpineIndex = existing.lastSpineIndex,
                lastScrollFraction = existing.lastScrollFraction,
                lastReadDate = existing.lastReadDate,
                readiumLocator = existing.readiumLocator ?: restored.readiumLocator,
                legacyReaderProgress = existing.legacyReaderProgress,
                progressModifiedAt = existing.progressModifiedAt
            )
        }

        val localProgressAt = existing.effectiveProgressModifiedAt
        val incomingProgressAt = parseOptionalInstant(archived.progressModifiedAt, exportedAt)
            ?: restored.lastReadDate

        if (existing.hasStartedReading) {
            // Archive without any progress clock + local has later lastReadDate → keep local.
            if (incomingProgressAt == null && localProgressAt != null) {
                return base.copy(
                    lastSpineIndex = existing.lastSpineIndex,
                    lastScrollFraction = existing.lastScrollFraction,
                    lastReadDate = existing.lastReadDate,
                    readiumLocator = existing.readiumLocator ?: restored.readiumLocator,
                    legacyReaderProgress = existing.legacyReaderProgress,
                    progressModifiedAt = existing.progressModifiedAt
                )
            }
            if (!SyncMerge.shouldApplyIncoming(localProgressAt, incomingProgressAt)) {
                return base.copy(
                    lastSpineIndex = existing.lastSpineIndex,
                    lastScrollFraction = existing.lastScrollFraction,
                    lastReadDate = existing.lastReadDate,
                    readiumLocator = existing.readiumLocator ?: restored.readiumLocator,
                    legacyReaderProgress = existing.legacyReaderProgress,
                    progressModifiedAt = existing.progressModifiedAt
                )
            }
        }

        return base.copy(
            lastSpineIndex = restored.lastSpineIndex,
            lastScrollFraction = restored.lastScrollFraction,
            lastReadDate = restored.lastReadDate,
            readiumLocator = restored.readiumLocator ?: existing.readiumLocator,
            // The macOS reader's percent travels with the progress, not with the
            // metadata (iOS `SyncMerge.applyProgress`). The key present is a percent or
            // an explicit null from a device that read past it. No key at all (an
            // older build) is not a clear, unless the locator actually moved: the
            // card prefers the percent, and must not stay on a stale one.
            legacyReaderProgress = when {
                archived.legacyReaderProgress != null -> restored.legacyReaderProgress
                keylessLocatorMoved(
                    restored.readiumLocator,
                    existing.readiumProgress ?: existing.legacyReaderProgress
                ) -> null
                else -> existing.legacyReaderProgress
            },
            progressModifiedAt = incomingProgressAt ?: restored.lastReadDate
        )
    }

    /** iOS `keylessLocatorMoved`: by at least the reader's own delta from this device's place. */
    private fun keylessLocatorMoved(locator: String?, local: Double?): Boolean {
        val incoming = totalProgressionIn(locator) ?: return false
        return local != null && abs(incoming - local) >= ReaderProgressGate.MIN_DELTA
    }

    private fun mergeBookmarks(
        current: List<Bookmark>,
        incoming: List<BackupBookmark>,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        exportedAt: Instant? = null,
        now: Instant = Instant.now(),
        tombstonesById: MutableMap<String, SyncTombstone>
    ): MergeItems<Bookmark> {
        val byUrl = current.associateByTo(linkedMapOf()) { it.urlString }
        var created = 0
        var updated = 0
        incoming.forEach { archived ->
            val archivedId = archived.id?.takeIf { it.isNotBlank() }?.let {
                BackupPaths.canonicalUuid(it, "bookmark.id")
            }
            if (mode != BackupImportMode.REPLACE_LIBRARY && archivedId != null) {
                val incomingModified = BackupValidator.parseInstant(
                    archived.dateAdded,
                    "bookmark.dateAdded",
                    exportedAt
                )
                if (tombstoneIndex.bookmarkResolution(archivedId, incomingModified) ==
                    TombstoneResolution.SUPPRESS_STALE
                ) {
                    val local = byUrl[archived.urlString]
                    if (local != null && tombstoneIndex.bookmarkResolution(archivedId, local.dateAdded) ==
                        TombstoneResolution.SUPPRESS_STALE
                    ) {
                        byUrl.remove(archived.urlString)
                    }
                    return@forEach
                }
            }
            val existing = byUrl[archived.urlString]
            byUrl[archived.urlString] = if (existing == null) {
                created += 1
                archived.toBookmark(exportedAt)
            } else {
                updated += 1
                existing.copy(
                    title = archived.title,
                    dateAdded = BackupValidator.parseInstant(
                        archived.dateAdded,
                        "bookmark.dateAdded",
                        exportedAt
                    )
                )
            }
        }
        // iOS applyTombstonesToExisting: ask with the retained row's own clock.
        // Replace deliberately bypasses tombstones, including on repeated imports.
        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            byUrl.entries.removeAll { (_, link) ->
                tombstoneIndex.bookmarkResolution(link.id, link.dateAdded) == TombstoneResolution.SUPPRESS_STALE
            }
        }
        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            val incomingUrls = incoming.mapTo(mutableSetOf()) { it.urlString }
            byUrl.keys.toList().forEach { url ->
                if (url !in incomingUrls) {
                    val omitted = byUrl.remove(url) ?: return@forEach
                    mintImmediateTombstone(
                        recordId = omitted.id,
                        recordType = SyncTombstoneRecordType.BOOKMARK,
                        deletionReason = "bookmarkDeleted",
                        now = now,
                        tombstonesById = tombstonesById
                    )
                }
            }
        }
        return MergeItems(byUrl.values.sortedByDescending { it.dateAdded }, created, updated)
    }

    private fun mergeFonts(
        currentFonts: List<CustomFont>,
        currentFontFiles: Map<String, ByteArray>,
        manifestFonts: List<BackupFont>,
        backupFontFiles: Map<String, ByteArray>,
        exportedAt: Instant? = null
    ): FontMerge {
        val fontsByName = currentFonts.associateByTo(linkedMapOf()) { it.fileName }
        val fontNamesByFoldedName = currentFonts.groupByTo(
            linkedMapOf(),
            { BackupPaths.fontFileNameKey(it.fileName) },
            { it.fileName }
        ).mapValuesTo(linkedMapOf()) { (_, names) -> names.toMutableList() }
        val currentFilesByFoldedName = currentFontFiles.entries.groupBy {
            BackupPaths.fontFileNameKey(it.key)
        }
        val filesToWrite = linkedMapOf<String, ByteArray>()
        var created = 0
        var updated = 0

        fun restoreWithSuffix(archived: BackupFont, incomingBytes: ByteArray) {
            val reusableName = (currentFontFiles + filesToWrite).entries.firstOrNull { (name, bytes) ->
                BackupPaths.isRestoredFontFileName(name, archived.fileName) &&
                    bytes.size == incomingBytes.size && bytes.isNotEmpty() &&
                    BackupPaths.sha256(bytes) == BackupPaths.sha256(incomingBytes)
            }?.key
            if (reusableName != null) {
                val existing = fontsByName[reusableName]
                fontsByName[reusableName] = if (existing == null) {
                    created += 1
                    archived.toCustomFont(fileNameOverride = reusableName, exportedAt = exportedAt)
                } else {
                    updated += 1
                    existing.copy(name = archived.name, dateAdded = BackupValidator.parseInstant(
                        archived.dateAdded, "font.dateAdded", exportedAt
                    ))
                }
                val names = fontNamesByFoldedName.getOrPut(BackupPaths.fontFileNameKey(reusableName)) { mutableListOf() }
                if (reusableName !in names) names.add(reusableName)
                return
            }
            val newFileName = BackupPaths.uniqueSuffixedFontFileName(
                archived.fileName,
                fontsByName.keys + currentFontFiles.keys + filesToWrite.keys
            )
            fontsByName[newFileName] = archived.toCustomFont(
                fileNameOverride = newFileName,
                exportedAt = exportedAt
            )
            fontNamesByFoldedName.getOrPut(BackupPaths.fontFileNameKey(newFileName)) {
                mutableListOf()
            }.add(newFileName)
            filesToWrite[newFileName] = incomingBytes
            created += 1
        }

        manifestFonts.forEach { archived ->
            val incomingBytes = backupFontFiles[archived.fileName] ?: return@forEach
            val foldedName = BackupPaths.fontFileNameKey(archived.fileName)
            val existingNames = fontNamesByFoldedName[foldedName].orEmpty()
            val existingName = existingNames.singleOrNull()
            val existing = existingName?.let(fontsByName::get)
            val matchingFiles = currentFilesByFoldedName[foldedName].orEmpty()

            // iOS asks this before any byte compare: two case-folded rows, or
            // two case-variant files, are ambiguous. Keep every row and file,
            // and install the archive under `-restored-N`.
            if (existingNames.size > 1 || matchingFiles.size > 1) {
                restoreWithSuffix(archived, incomingBytes)
                return@forEach
            }

            if (existing == null) {
                val reusableFile = matchingFiles.singleOrNull()
                if (reusableFile != null && reusableFile.value.size == incomingBytes.size && reusableFile.value.isNotEmpty() &&
                    BackupPaths.sha256(reusableFile.value) == BackupPaths.sha256(incomingBytes)
                ) {
                    val localFileName = reusableFile.key
                    fontsByName[localFileName] = archived.toCustomFont(
                        fileNameOverride = localFileName,
                        exportedAt = exportedAt
                    )
                    fontNamesByFoldedName.getOrPut(foldedName) { mutableListOf() }.add(localFileName)
                    created += 1
                    return@forEach
                }

                if (matchingFiles.isNotEmpty()) {
                    restoreWithSuffix(archived, incomingBytes)
                    return@forEach
                }

                val font = archived.toCustomFont(exportedAt = exportedAt)
                fontsByName[font.fileName] = font
                fontNamesByFoldedName.getOrPut(foldedName) { mutableListOf() }.add(font.fileName)
                filesToWrite[font.fileName] = incomingBytes
                created += 1
                return@forEach
            }

            val canonicalExistingName = requireNotNull(existingName)
            val exactExistingBytes = currentFontFiles[canonicalExistingName]
            if (exactExistingBytes == null) {
                if (matchingFiles.isEmpty()) {
                    // The DB row exists and no case-variant file occupies its
                    // name. Repair the missing file without changing its selector.
                    fontsByName[canonicalExistingName] = existing.copy(
                        name = archived.name,
                        dateAdded = BackupValidator.parseInstant(
                            archived.dateAdded,
                            "font.dateAdded",
                            exportedAt
                        )
                    )
                    filesToWrite[canonicalExistingName] = incomingBytes
                    updated += 1
                } else {
                    // A differently-cased file occupies the folded name. Do not
                    // copy it over the DB row's exact filename or retarget the row;
                    // either action can destroy bytes or break the local selector.
                    restoreWithSuffix(archived, incomingBytes)
                }
                return@forEach
            }

            if (
                exactExistingBytes.size == incomingBytes.size && exactExistingBytes.isNotEmpty() &&
                BackupPaths.sha256(exactExistingBytes) == BackupPaths.sha256(incomingBytes)
            ) {
                fontsByName[canonicalExistingName] = existing.copy(
                    name = archived.name,
                    dateAdded = BackupValidator.parseInstant(
                        archived.dateAdded,
                        "font.dateAdded",
                        exportedAt
                    )
                )
                updated += 1
            } else {
                restoreWithSuffix(archived, incomingBytes)
            }
        }

        return FontMerge(
            items = fontsByName.values.sortedBy { it.fileName },
            filesToWrite = filesToWrite,
            created = created,
            updated = updated
        )
    }

    /**
     * LWW on `lastModifiedAt`, matching [mergeWork]/[mergeQueues]: an incoming
     * deletion or rename only applies if it's not older than the local copy, and a
     * new-to-this-device deleted collection is suppressed by its own tombstone
     * rather than silently recreated.
     */
    private fun applyReplaceWork(
        existing: SavedWork,
        restored: SavedWork,
        archived: BackupWork,
        now: Instant
    ): SavedWork {
        val (coverArtPreferenceRaw, coverArtPreferenceChangedAt) = mergeCoverArtPreference(
            existing = existing,
            archived = archived,
            mode = BackupImportMode.REPLACE_LIBRARY,
            now = now
        )
        return restored.copy(
            id = existing.id,
            hasEpub = existing.hasEpub || restored.hasEpub,
            downloadedAt = restored.downloadedAt ?: existing.downloadedAt,
            dateAdded = minInstant(existing.dateAdded, restored.dateAdded),
            ao3Unavailable = existing.ao3Unavailable || restored.ao3Unavailable,
            assetIdentifier = existing.assetIdentifier.ifEmpty { restored.assetIdentifier },
            // Replace takes the archive's word for what the archive carries. What it does not
            // carry is not wiped: iOS runs the same `apply` in Replace. This copy used to
            // clear the date a finished copy's hold began (a new 60 days), forget that kudos
            // had been given, and null every key an older archive lacks (audit A23-2).
            hasGivenKudos = existing.hasGivenKudos || restored.hasGivenKudos,
            freedAt = existing.freedAt,
            authorIdentitiesJSON = existing.authorIdentitiesJSON,
            keepInProgressOverride = archived.keepInProgressOverride ?: existing.keepInProgressOverride,
            coverArtPreferenceRaw = coverArtPreferenceRaw,
            coverArtPreferenceChangedAt = coverArtPreferenceChangedAt,
            hiddenFromHistoryAt = if (archived.hiddenFromHistoryAt != null) restored.hiddenFromHistoryAt else existing.hiddenFromHistoryAt,
            workWarnings = mergeStringLists(existing.workWarnings, restored.workWarnings),
            workCategories = mergeStringLists(existing.workCategories, restored.workCategories),
            workTags = mergeStringLists(existing.workTags, restored.workTags),
            workFandoms = mergeStringLists(existing.workFandoms, restored.workFandoms),
            workCharacters = mergeStringLists(existing.workCharacters, restored.workCharacters),
            workRelationships = mergeStringLists(existing.workRelationships, restored.workRelationships),
            workFreeforms = mergeStringLists(existing.workFreeforms, restored.workFreeforms)
        ).let { replaced ->
            // DATA-7 (X-2): iOS `apply` runs with `incomingWins` in Replace, but blank text and
            // zero counts still never overwrite, and the AO3 ids stay local-first.
            withIosScalarRules(replaced, existing, restored, archived, incomingWins = true)
        }.let { replaced ->
            // DATA-2: iOS runs the same `apply` in Replace, with `isNewRecord` and `.replaceLibrary`.
            WorkRecordFieldsMerge.merge(
                into = replaced, local = existing, archived = archived,
                incomingWins = true, replaces = true, now = now
            )
        }
    }

    private fun remapWorkId(raw: String, workIdRemap: Map<String, String>): String {
        val id = BackupPaths.normalizeIdForComparison(raw)
        return workIdRemap[id] ?: id
    }

    private fun replaceCollections(
        current: List<WorkCollection>,
        incoming: List<BackupCollection>,
        workIdRemap: Map<String, String> = emptyMap(),
        exportedAt: Instant? = null
    ): MergeItems<WorkCollection> {
        val collectionsById = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        var created = 0
        var updated = 0
        val incomingIds = mutableSetOf<String>()
        incoming.forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "collection.id")
            incomingIds += id
            val existing = collectionsById[id]
            val restored = archived.toWorkCollection(exportedAt = exportedAt)
            collectionsById[id] = restored.copy(
                dateAdded = existing?.let { minInstant(it.dateAdded, restored.dateAdded) } ?: restored.dateAdded,
                workIds = restored.workIds.map { remapWorkId(it, workIdRemap) }.distinct(),
                // DATA-4, iOS: Replace too keeps the newer membership clock, and an absent key the local one.
                lastMembershipChangedAt = restored.lastMembershipChangedAt
                    ?.let { maxInstant(existing?.lastMembershipChangedAt, it) }
                    ?: existing?.lastMembershipChangedAt
            )
            if (existing == null) created += 1 else updated += 1
        }
        collectionsById.keys.toList().forEach { id ->
            if (id !in incomingIds) collectionsById.remove(id)
        }
        return MergeItems(collectionsById.values.sortedBy { it.name.lowercase() }, created, updated)
    }

    private fun mergeCollections(
        current: List<WorkCollection>,
        incoming: List<BackupCollection>,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        exportedAt: Instant? = null,
        now: Instant = Instant.now(),
        workIdRemap: Map<String, String> = emptyMap()
    ): MergeItems<WorkCollection> {
        val collectionsById = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        var created = 0
        var updated = 0
        val affirmedMemberships = mutableMapOf<String, Set<String>>()

        incoming.forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "collection.id")
            val incomingModified = sanitizeArchivedLastModifiedAt(
                archived.lastModifiedAt,
                exportedAt,
                now
            ) ?: parseOptionalInstant(archived.dateAdded, exportedAt)
            val existing = collectionsById[id]
            // What this archive itself says is in the collection, and no deletion record
            // newer than the archive's copy contradicts (iOS `archiveAffirmedMemberships`).
            affirmedMemberships[id] = archived.workIDs
                .map { remapWorkId(it, workIdRemap) }
                .filterNot { workId ->
                    tombstoneIndex.collectionMembershipResolution(
                        collectionMembershipRecordId(id, workId), incomingModified
                    ) == TombstoneResolution.SUPPRESS_STALE
                }
                .mapTo(mutableSetOf()) { BackupPaths.normalizeIdForComparison(it) }

            if (existing == null) {
                when (tombstoneIndex.collectionResolution(id, incomingModified, archived)) {
                    TombstoneResolution.SUPPRESS_STALE -> return@forEach
                    TombstoneResolution.REVIVE_NEWER,
                    TombstoneResolution.PRESERVE_AMBIGUOUS,
                    TombstoneResolution.NO_TOMBSTONE -> Unit
                }
                // DATA-7 (X-12), iOS: a new collection keeps the archive's name, even when a
                // local collection already uses it (no "(Restored)" suffix).
                val restored = archived.toWorkCollection(exportedAt = exportedAt)
                collectionsById[id] = restored.copy(
                    workIds = restored.workIds.map { remapWorkId(it, workIdRemap) }.distinct()
                )
                created += 1
            } else if (mode == BackupImportMode.MERGE) {
                // Add-only: keep the local name/fields. Still attach incoming
                // work IDs so a newly added work is not orphaned.
                val incomingWorkIds = archived.workIDs
                    .map { remapWorkId(it, workIdRemap) }
                    .distinct()
                    .filterNot { workId ->
                        tombstoneIndex.collectionMembershipResolution(
                            collectionMembershipRecordId(id, workId),
                            incomingModified
                        ) == TombstoneResolution.SUPPRESS_STALE
                    }
                val existingIds = existing.workIds
                    .map { BackupPaths.normalizeIdForComparison(it) }
                    .toSet()
                val added = incomingWorkIds.filter { it !in existingIds }
                val filled = fillCollectionFields(
                    if (existing.isDeleted && archived.isDeleted != true) {
                        existing.copy(isDeleted = false, deletedAt = null, permanentDeletionScheduledAt = null)
                    } else existing,
                    archived, incomingWins = false, exportedAt = exportedAt
                )
                val target = if (added.isNotEmpty()) {
                    filled.copy(workIds = filled.workIds + added)
                } else {
                    filled
                }
                if (target != existing) {
                    collectionsById[id] = target
                    updated += 1
                }
            } else {
                val localModified = existing.lastModifiedAt ?: existing.dateAdded
                if (!SyncMerge.shouldApplyIncoming(localModified, incomingModified)) {
                    val filled = fillCollectionFields(
                        existing, archived, incomingWins = false, exportedAt = exportedAt
                    )
                    if (filled != existing) {
                        collectionsById[id] = filled
                        updated += 1
                    }
                    return@forEach
                }
                val archivedIsDeleted = archived.isDeleted == true
                val mergedWorkIds = (existing.workIds + archived.workIDs)
                    .map { remapWorkId(it, workIdRemap) }
                    .distinct()
                    // A work the user explicitly removed from this collection locally
                    // must not silently come back just because an older backup still
                    // lists it as a member.
                    .filterNot { workId ->
                        tombstoneIndex.collectionMembershipResolution(
                            collectionMembershipRecordId(id, workId),
                            incomingModified
                        ) == TombstoneResolution.SUPPRESS_STALE
                    }
                val deletionState = restoredDeletionState(archived.isDeleted)
                val base = existing.copy(
                    name = if (archivedIsDeleted) existing.name else archived.name,
                    dateAdded = minInstant(existing.dateAdded, BackupValidator.parseInstant(
                        archived.dateAdded,
                        "collection.dateAdded",
                        exportedAt
                    )),
                    createdAt = minNullableInstant(
                        existing.createdAt,
                        parseOptionalInstant(archived.createdAt, exportedAt)
                    ),
                    workIds = mergedWorkIds,
                    description = archived.description ?: existing.description,
                    sortOrder = archived.sortOrder ?: existing.sortOrder,
                    lastModifiedAt = incomingModified ?: existing.lastModifiedAt,
                    syncStatusRaw = archived.syncStatusRaw ?: existing.syncStatusRaw,
                    isDeleted = deletionState.isDeleted,
                    deletedAt = if (deletionState.isDeleted) {
                        parseOptionalInstant(archived.deletedAt, exportedAt) ?: incomingModified
                    } else {
                        null
                    },
                    permanentDeletionScheduledAt = keptDeletionSchedule(
                        deletionState.permanentDeletionScheduledAt,
                        existing.isDeleted,
                        existing.permanentDeletionScheduledAt
                    )
                )
                collectionsById[id] = fillCollectionFields(
                    base, archived, incomingWins = true, exportedAt = exportedAt
                )
                updated += 1
            }
        }

        // iOS's second pass, in every mode but Replace: a work already in a collection here is
        // taken out by a trusted deletion record newer than the collection's last membership
        // change, unless this archive affirms it. Without it a removal made on another device
        // never arrived when File Merge only added, or when this device's copy of the
        // collection was the newer one, and the next export published the work again
        // (audit A23-3; queue memberships and annotations already have this pass).
        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            collectionsById.entries.forEach { entry ->
                // Only a collection this archive carries, as on iOS, where the pass belongs
                // to that collection's own restore.
                val affirmed = affirmedMemberships[entry.key] ?: return@forEach
                val collection = entry.value
                val changedAt = collection.lastMembershipChangedAt ?: collection.lastModifiedAt
                val kept = collection.workIds.filterNot { workId ->
                    BackupPaths.normalizeIdForComparison(workId) !in affirmed &&
                        tombstoneIndex.collectionMembershipResolution(
                            collectionMembershipRecordId(entry.key, workId), changedAt
                        ) == TombstoneResolution.SUPPRESS_STALE
                }
                if (kept.size != collection.workIds.size) entry.setValue(collection.copy(workIds = kept))
            }
        }

        return MergeItems(collectionsById.values.sortedBy { it.name.lowercase() }, created, updated)
    }

    private fun fillCollectionFields(
        existing: WorkCollection,
        archived: BackupCollection,
        incomingWins: Boolean,
        exportedAt: Instant?
    ): WorkCollection {
        val (chosenHue, chosenHex) = SyncMerge.chosenColor(
            local = existing.hue to existing.colorHex,
            incoming = archived.hue to archived.colorHex,
            incomingWins = incomingWins
        )
        val keepsOffline = if (archived.keepsWorksOffline != null && (incomingWins || existing.keepsWorksOffline == null)) {
            archived.keepsWorksOffline
        } else {
            existing.keepsWorksOffline
        }
        val onHome = if (archived.showsOnHome != null && (incomingWins || !existing.showsOnHome)) {
            archived.showsOnHome
        } else {
            existing.showsOnHome
        }
        val orderRaw = if (!archived.workOrderRaw.isNullOrEmpty() && (incomingWins || existing.workOrderRaw.isEmpty())) {
            archived.workOrderRaw
        } else {
            existing.workOrderRaw
        }
        return existing.copy(
            dateAdded = minInstant(existing.dateAdded, BackupValidator.parseInstant(
                archived.dateAdded, "collection.dateAdded", exportedAt
            )),
            createdAt = minNullableInstant(
                existing.createdAt,
                parseOptionalInstant(archived.createdAt, exportedAt)
            ),
            syncStatusRaw = if (incomingWins) {
                archived.syncStatusRaw ?: existing.syncStatusRaw
            } else {
                existing.syncStatusRaw ?: archived.syncStatusRaw
            },
            hue = chosenHue,
            colorHex = chosenHex,
            keepsWorksOffline = keepsOffline,
            showsOnHome = onHome,
            workOrderRaw = orderRaw,
            // DATA-4, iOS: the newer of the two in every mode; an absent key keeps the local one.
            lastMembershipChangedAt = WorkRecordFieldsMerge.parseArchiveDate(
                archived.lastMembershipChangedAt, "collection.lastMembershipChangedAt"
            )?.let { maxInstant(existing.lastMembershipChangedAt, it) } ?: existing.lastMembershipChangedAt
        )
    }

    private fun mergeSavedSearches(
        current: List<SavedSearch>,
        incoming: List<BackupSavedSearch>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        exportedAt: Instant? = null,
        now: Instant = Instant.now(),
        tombstonesById: MutableMap<String, SyncTombstone>
    ): MergeItems<SavedSearch> {
        if (mode == BackupImportMode.REPLACE_LIBRARY && incoming == null) return MergeItems(current, 0, 0)

        val searchesById = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        var created = 0
        var updated = 0

        incoming.orEmpty().forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "savedSearch.id")
            if (mode != BackupImportMode.REPLACE_LIBRARY) {
                val incomingModified = BackupValidator.parseInstant(
                    archived.dateAdded,
                    "savedSearch.dateAdded",
                    exportedAt
                )
                if (tombstoneIndex.savedSearchResolution(id, incomingModified) ==
                    TombstoneResolution.SUPPRESS_STALE
                ) {
                    return@forEach
                }
            }
            val existing = searchesById[id]
            if (existing == null) {
                // DATA-7 (X-12), iOS: the archive's name, never a "(Restored)" variant.
                searchesById[id] = archived.toSavedSearch(exportedAt = exportedAt)
                created += 1
            } else {
                // DATA-4, iOS: a visit moves forward, or Replace takes the archive's.
                val opened = WorkRecordFieldsMerge.parseArchiveDate(archived.lastOpenedAt, "savedSearch.lastOpenedAt")
                searchesById[id] = existing.copy(
                    name = archived.name,
                    dateAdded = BackupValidator.parseInstant(
                        archived.dateAdded,
                        "savedSearch.dateAdded",
                        exportedAt
                    ),
                    filtersJson = archived.filters.toString(),
                    lastOpenedAt = if (opened != null && (mode == BackupImportMode.REPLACE_LIBRARY ||
                            existing.lastOpenedAt == null || opened.isAfter(existing.lastOpenedAt))
                    ) opened else existing.lastOpenedAt
                )
                updated += 1
            }
        }

        // A search this device still has that a trusted tombstone says was deleted
        // elsewhere (iOS `applyTombstonesToExisting`). The loop above only declines
        // to add one back: the copy already here stayed visible, and was published
        // again on the next export, so the deletion could never settle between two
        // devices. The reading-log merges below already make this pass. Never in
        // Replace, which is "make this device look like the archive".
        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            searchesById.entries.removeAll { (id, search) ->
                tombstoneIndex.savedSearchResolution(id, search.dateAdded) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        }

        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            val incomingIds = incoming.orEmpty().mapTo(mutableSetOf()) {
                BackupPaths.canonicalUuid(it.id, "savedSearch.id")
            }
            searchesById.keys.toList().forEach { id ->
                if (id !in incomingIds) {
                    val omitted = searchesById.remove(id) ?: return@forEach
                    mintImmediateTombstone(
                        recordId = omitted.id,
                        recordType = SyncTombstoneRecordType.SAVED_SEARCH,
                        deletionReason = "savedSearchDeleted",
                        now = now,
                        tombstonesById = tombstonesById
                    )
                }
            }
        }

        return MergeItems(searchesById.values.sortedBy { it.name.lowercase() }, created, updated)
    }

    private fun mintImmediateTombstone(
        recordId: String,
        recordType: String,
        deletionReason: String,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ) {
        val signed = TombstoneSigning.sign(
            SyncTombstone(
                recordID = BackupPaths.normalizeIdForComparison(recordId),
                recordTypeRaw = recordType,
                createdAt = now,
                lastModifiedAt = now,
                deletionReason = deletionReason
            )
        )
        tombstonesById[BackupPaths.normalizeIdForComparison(signed.id)] = signed
    }

    private fun mergeQueues(
        currentQueues: List<ReadingQueue>,
        currentMemberships: List<ReadingQueueMembership>,
        currentQueueTagNames: Map<String, List<String>>,
        incomingQueues: List<BackupReadingQueue>?,
        incomingMemberships: List<BackupReadingQueueMembership>?,
        worksById: Map<String, SavedWork>,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        exportedAt: Instant? = null,
        now: Instant = Instant.now(),
        workIdRemap: Map<String, String> = emptyMap()
    ): QueueMerge {
        val queuesById = currentQueues.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        var queuesCreated = 0
        var queuesUpdated = 0
        var suppressedQueues = 0
        var revivedQueues = 0
        var ambiguousQueueConflicts = 0

        // iOS folds each queue's *membership* timestamps into the conflict clock
        // (`ReadingQueue.effectiveModifiedAt(memberships:)`). Passing an empty list
        // here — which is what this used to do — makes a queue whose memberships
        // changed but whose `dateUpdated` did not pick a different winner on
        // Android than on iOS, from the very same file.
        val incomingMembershipTimes = incomingMemberships.orEmpty()
            .groupBy { BackupPaths.normalizeIdForComparison(it.queueID) }
            .mapValues { (_, memberships) ->
                memberships.mapNotNull { membership ->
                    parseOptionalInstant(membership.lastModifiedAt, exportedAt)
                        ?: parseOptionalInstant(
                            membership.queuedAt.takeIf { it.isNotBlank() },
                            exportedAt
                        )
                }
            }
        val localMembershipTimes = currentMemberships
            .groupBy { BackupPaths.normalizeIdForComparison(it.queueID) }
            .mapValues { (_, memberships) -> memberships.map { it.lastModifiedAt ?: it.queuedAt } }

        // The system queue is matched by *kind*, never by id: each platform mints
        // its own UUID for it (`ReadingQueueRepository.ensureSystemQueue`), so
        // matching on id alone inserts a *second* "Saved for Later" — and since
        // system queues cannot be renamed or deleted, the user is left with a
        // permanently split shelf. iOS special-cases the same way.
        val localSystemQueueId = currentQueues
            .firstOrNull { it.kindRaw == ReadingQueueKind.SAVED_FOR_LATER }
            ?.let { BackupPaths.normalizeIdForComparison(it.id) }
        val queueIdRemap = mutableMapOf<String, String>()
        val queueTagNamesByQueueId = currentQueueTagNames
            .mapKeys { BackupPaths.normalizeIdForComparison(it.key) }
            .mapValuesTo(linkedMapOf()) { it.value.normalizedNames() }

        incomingQueues.orEmpty().forEach { archived ->
            val incomingId = BackupPaths.canonicalUuid(archived.id, "queue.id")
            val isSystemQueue = archived.kindRaw == ReadingQueueKind.SAVED_FOR_LATER
            val id = if (isSystemQueue && localSystemQueueId != null) localSystemQueueId else incomingId
            queueIdRemap[incomingId] = id

            val incomingModified = SyncMerge.effectiveQueueModifiedAt(
                queueUpdatedAt = parseOptionalInstant(
                    archived.dateUpdated.takeIf { it.isNotBlank() },
                    exportedAt
                ),
                lastMembershipChangedAt = parseOptionalInstant(
                    archived.lastMembershipChangedAt,
                    exportedAt
                ),
                membershipModifiedAts = incomingMembershipTimes[incomingId].orEmpty()
            ) ?: parseOptionalInstant(archived.dateCreated.takeIf { it.isNotBlank() }, exportedAt)

            val existing = queuesById[id]
            if (existing == null) {
                // Same branches as before. The counts are the decision this
                // restore already made; an existing queue is not re-checked.
                when (tombstoneIndex.queueResolution(id, incomingModified, archived)) {
                    TombstoneResolution.SUPPRESS_STALE -> {
                        suppressedQueues += 1
                        return@forEach
                    }
                    TombstoneResolution.REVIVE_NEWER -> revivedQueues += 1
                    TombstoneResolution.PRESERVE_AMBIGUOUS -> ambiguousQueueConflicts += 1
                    TombstoneResolution.NO_TOMBSTONE -> Unit
                }
                val created = archived.toReadingQueue(exportedAt)
                queuesById[id] = if (isSystemQueue) {
                    // iOS `ensureSavedForLaterQueue` creates the system queue at
                    // -1000 and does not copy an archived sort onto it.
                    created.copy(sortOrder = ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER)
                } else {
                    created
                }
                queuesCreated += 1
            } else if (mode == BackupImportMode.MERGE) {
                // Keep local queue name / fields. New memberships still insert below.
                val filled = fillQueueFields(
                    if (existing.isDeleted && archived.isDeleted != true) {
                        existing.copy(isDeleted = false, deletedAt = null, permanentDeletionScheduledAt = null)
                    } else existing,
                    archived, incomingWins = false, exportedAt = exportedAt
                )
                if (filled != existing) {
                    queuesById[id] = filled
                    queuesUpdated += 1
                }
            } else {
                val localModified = SyncMerge.effectiveQueueModifiedAt(
                    queueUpdatedAt = existing.dateUpdated,
                    lastMembershipChangedAt = existing.lastMembershipChangedAt,
                    membershipModifiedAts = localMembershipTimes[id].orEmpty()
                )
                if (mode == BackupImportMode.REPLACE_LIBRARY || SyncMerge.shouldApplyIncoming(localModified, incomingModified)) {
                    val restored = archived.toReadingQueue(exportedAt)
                    val finalIsDeleted = !isSystemQueue && restored.isDeleted
                    val deletionState = restoredDeletionState(finalIsDeleted)
                    val base = restored.copy(
                        // Keep the local identity: local memberships already point
                        // at it, and for the system queue the incoming id is a
                        // different platform's UUID entirely.
                        id = existing.id,
                        // iOS pins the system queue's name and kind rather than let
                        // a restore rename it, and nothing may soft-delete it —
                        // there is no UI that could ever bring it back.
                        name = if (isSystemQueue) ReadingQueueKind.SAVED_FOR_LATER_NAME else restored.name,
                        // DATA-4, iOS: an archive's "custom" (how older builds read any kind they
                        // did not know) never downgrades a queue this device knows as another kind.
                        kindRaw = when {
                            isSystemQueue -> ReadingQueueKind.SAVED_FOR_LATER
                            restored.kindRaw == ReadingQueueKind.CUSTOM && existing.kindRaw != ReadingQueueKind.CUSTOM ->
                                existing.kindRaw
                            else -> restored.kindRaw
                        },
                        // Archived sort is not applied to Saved for Later. iOS
                        // keeps `min(local, -1000)` from ensure.
                        sortOrder = if (isSystemQueue) {
                            minOf(existing.sortOrder, ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER)
                        } else {
                            restored.sortOrder
                        },
                        isDeleted = deletionState.isDeleted,
                        deletedAt = if (deletionState.isDeleted) restored.deletedAt else null,
                        permanentDeletionScheduledAt = keptDeletionSchedule(
                            deletionState.permanentDeletionScheduledAt,
                            existing.isDeleted,
                            existing.permanentDeletionScheduledAt
                        ),
                        dateCreated = minInstant(existing.dateCreated, restored.dateCreated),
                        // Swift takes snapshot contents in Replace, while retaining
                        // the newest existing edit clocks rather than lowering them.
                        dateUpdated = maxOf(existing.dateUpdated, restored.dateUpdated),
                        lastMembershipChangedAt = maxInstant(existing.lastMembershipChangedAt, restored.lastMembershipChangedAt)
                    )
                    val filled = fillQueueFields(
                        existing.copy(kindRaw = base.kindRaw), archived, incomingWins = true, exportedAt = exportedAt
                    )
                    queuesById[id] = base.copy(
                        hue = filled.hue,
                        colorHex = filled.colorHex,
                        isPinned = filled.isPinned,
                        keepsWorksOffline = filled.keepsWorksOffline,
                        notes = filled.notes,
                        smartRulesJSON = filled.smartRulesJSON,
                        // Set by the queue-source pass below, never by the queue record alone.
                        searchSourcesModifiedAt = existing.searchSourcesModifiedAt,
                        sourcesModifiedAt = existing.sourcesModifiedAt
                    )
                    queuesUpdated += 1
                } else {
                    val filled = fillQueueFields(existing, archived, incomingWins = false, exportedAt = exportedAt)
                    if (filled != existing) {
                        queuesById[id] = filled
                        queuesUpdated += 1
                    }
                }
            }
            if (id in queuesById) {
                queueTagNamesByQueueId[id] = if (mode == BackupImportMode.REPLACE_LIBRARY) {
                    archived.tagNames.orEmpty().normalizedNames()
                } else {
                    (queueTagNamesByQueueId[id].orEmpty() + archived.tagNames.orEmpty())
                        .normalizedNames()
                }
            }
        }

        val membershipsById = currentMemberships.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        // X-4 (DATA-4), iOS `work.queueMemberships.first(where: { $0.queue?.id == queue.id })`: a
        // work is in a queue once. The same work added to the same queue on two devices offline
        // has two ids; the archive's row lands on this device's row, which keeps its id.
        fun pairKey(queueId: String, workId: String) =
            "${BackupPaths.normalizeIdForComparison(queueId)}|${BackupPaths.normalizeIdForComparison(workId)}"
        val membershipIdByPair = linkedMapOf<String, String>()
        membershipsById.forEach { (id, membership) ->
            membershipIdByPair.putIfAbsent(pairKey(membership.queueID, membership.workID), id)
        }
        // Local rows the archive accounted for (matched or created), for Replace's cleanup.
        val resolvedMembershipIds = mutableSetOf<String>()
        var membershipsCreated = 0
        var membershipsUpdated = 0
        var membershipsSuppressed = 0

        incomingMemberships.orEmpty().forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "membership.id")
            val incomingQueueId = BackupPaths.canonicalUuid(archived.queueID, "membership.queueID")
            // Follow the system-queue remap above, or these memberships would point
            // at the *other* platform's queue UUID and be dropped on the next line.
            val queueId = queueIdRemap[incomingQueueId] ?: incomingQueueId
            val workId = remapWorkId(
                BackupPaths.canonicalUuid(archived.workID, "membership.workID"),
                workIdRemap
            )
            if (queueId !in queuesById) return@forEach
            if (workId !in worksById) return@forEach
            // iOS: smart queues compute their works from rules; never attach stored memberships.
            if (queuesById[queueId]?.kindRaw == ReadingQueueKind.SMART) return@forEach

            val incomingModified = sanitizeArchivedLastModifiedAt(
                archived.lastModifiedAt,
                exportedAt,
                now
            ) ?: parseOptionalInstant(archived.queuedAt.takeIf { it.isNotBlank() }, exportedAt)

            when (tombstoneIndex.membershipResolution(id, incomingModified)) {
                TombstoneResolution.SUPPRESS_STALE -> {
                    membershipsSuppressed += 1
                    return@forEach
                }
                // Still applied. iOS records the ambiguity and keeps the membership.
                TombstoneResolution.PRESERVE_AMBIGUOUS -> ambiguousQueueConflicts += 1
                else -> Unit
            }

            val restored = archived.toReadingQueueMembership(exportedAt)
                .copy(queueID = queueId, workID = workId)
            val pair = pairKey(queueId, workId)
            // The pair first; an id match whose row is for another pair keeps the old behaviour
            // (the archive's row takes that id), as the table allows one row per id.
            val existingId = membershipIdByPair[pair] ?: id.takeIf { it in membershipsById }
            val existing = existingId?.let { membershipsById[it] }
            if (existing == null) {
                membershipsById[id] = restored
                membershipIdByPair[pair] = id
                resolvedMembershipIds += id
                membershipsCreated += 1
                return@forEach
            }
            val matchedId = checkNotNull(existingId)
            resolvedMembershipIds += matchedId
            if (BackupPaths.normalizeIdForComparison(existing.queueID) != queueId ||
                BackupPaths.normalizeIdForComparison(existing.workID) != workId
            ) {
                // Same id, another pair: the archive's row replaces it, as before X-4.
                if (mode != BackupImportMode.MERGE &&
                    (mode == BackupImportMode.REPLACE_LIBRARY ||
                        SyncMerge.shouldApplyIncoming(existing.lastModifiedAt ?: existing.queuedAt, incomingModified))
                ) {
                    membershipIdByPair.remove(pairKey(existing.queueID, existing.workID))
                    membershipsById[matchedId] = restored
                    membershipIdByPair[pair] = matchedId
                    membershipsUpdated += 1
                }
                return@forEach
            }
            val membershipWins = when (mode) {
                BackupImportMode.MERGE -> false
                BackupImportMode.REPLACE_LIBRARY -> true
                BackupImportMode.RECONCILE ->
                    SyncMerge.shouldApplyIncoming(existing.lastModifiedAt ?: existing.queuedAt, incomingModified)
            }
            if (membershipWins) {
                // iOS: order, note, state and origin from the archive; the local id, queue, work and
                // queuedAt stay. The state moves only when the archive recorded one (or Replace);
                // the origin only when the archive has one (Replace takes its absence too).
                var updated = existing.copy(
                    sortOrderInQueue = archived.sortOrderInQueue,
                    note = archived.note,
                    lastModifiedAt = incomingModified ?: restored.lastModifiedAt
                )
                if (mode == BackupImportMode.REPLACE_LIBRARY || archived.stateRaw != null || archived.stateWasRecorded == true) {
                    updated = updated.copy(
                        stateRaw = ReadingQueueMembershipStates.state(archived.stateRaw),
                        stateWasRecorded = archived.stateWasRecorded ?: (archived.stateRaw != null)
                    )
                }
                val origin = ReadingQueueMembershipStates.normalizedOrigin(
                    archived.originKindRaw, archived.originSearchID, archived.originLabel
                )
                if (mode == BackupImportMode.REPLACE_LIBRARY || origin != null) {
                    updated = updated.copy(
                        originKindRaw = origin?.first,
                        originSearchID = origin?.second,
                        originLabel = origin?.third
                    )
                }
                if (updated != existing) {
                    membershipsById[matchedId] = updated
                    membershipsUpdated += 1
                }
            }
        }
        // iOS deletes any membership left pointing at a smart queue.
        membershipsById.entries.removeAll { (_, membership) ->
            queuesById[BackupPaths.normalizeIdForComparison(membership.queueID)]?.kindRaw == ReadingQueueKind.SMART
        }

        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            membershipsById.entries.removeAll { (id, membership) ->
                tombstoneIndex.membershipResolution(id, membership.lastModifiedAt ?: membership.queuedAt) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        }

        if (mode == BackupImportMode.REPLACE_LIBRARY && incomingQueues != null) {
            val incomingQueueIds = incomingQueues.mapTo(mutableSetOf()) { archived ->
                val incomingId = BackupPaths.canonicalUuid(archived.id, "queue.id")
                queueIdRemap[incomingId] ?: incomingId
            }
            queuesById.keys.toList().forEach { id ->
                if (id in incomingQueueIds) return@forEach
                val existing = queuesById[id] ?: return@forEach
                if (existing.kindRaw == ReadingQueueKind.SAVED_FOR_LATER) return@forEach
                queuesById.remove(id)
                queueTagNamesByQueueId.remove(id)
            }
        }

        if (mode == BackupImportMode.REPLACE_LIBRARY && incomingMemberships != null) {
            // X-4: a local row matched by (queue, work) keeps its own id, so it counts as listed.
            val incomingMembershipIds = incomingMemberships.mapTo(mutableSetOf()) {
                BackupPaths.canonicalUuid(it.id, "membership.id")
            } + resolvedMembershipIds
            val systemQueueIds = queuesById.values
                .filter { it.kindRaw == ReadingQueueKind.SAVED_FOR_LATER }
                .mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
            membershipsById.keys.toList().forEach { id ->
                val membership = membershipsById.getValue(id)
                if (id !in incomingMembershipIds &&
                    BackupPaths.normalizeIdForComparison(membership.queueID) !in systemQueueIds
                ) membershipsById.remove(id)
            }
        }

        return QueueMerge(
            queueIdRemap = queueIdRemap,
            queues = queuesById.values.sortedBy { it.sortOrder },
            memberships = membershipsById.values.sortedBy { it.sortOrderInQueue },
            queueTagNamesByQueueId = queueTagNamesByQueueId,
            queuesCreated = queuesCreated,
            queuesUpdated = queuesUpdated,
            membershipsCreated = membershipsCreated,
            membershipsUpdated = membershipsUpdated,
            membershipsSuppressed = membershipsSuppressed,
            suppressedQueues = suppressedQueues,
            revivedQueues = revivedQueues,
            ambiguousQueueConflicts = ambiguousQueueConflicts
        )
    }

    private fun fillQueueFields(
        existing: ReadingQueue,
        archived: BackupReadingQueue,
        incomingWins: Boolean,
        exportedAt: Instant?
    ): ReadingQueue {
        val (chosenHue, chosenHex) = SyncMerge.chosenColor(
            local = existing.hue to existing.colorHex,
            incoming = archived.hue to archived.colorHex,
            incomingWins = incomingWins
        )
        val pinned = if (archived.isPinned != null && (incomingWins || !existing.isPinned)) {
            archived.isPinned
        } else {
            existing.isPinned
        }
        // iOS: a smart queue never keeps works offline (`nil` would read as "never asked").
        val keepsOffline = if (existing.kindRaw == ReadingQueueKind.SMART) {
            false
        } else if (archived.keepsWorksOffline != null && (incomingWins || existing.keepsWorksOffline == null)) {
            archived.keepsWorksOffline
        } else {
            existing.keepsWorksOffline
        }
        // DATA-4, iOS: a missing key never clears stored rules (Replace included), and a custom
        // queue or Saved for Later never stores them: they would be re-exported as a smart queue.
        val rules = if (archived.smartRulesJSON != null &&
            existing.kindRaw != ReadingQueueKind.CUSTOM && existing.kindRaw != ReadingQueueKind.SAVED_FOR_LATER &&
            (incomingWins || existing.smartRulesJSON == null)
        ) {
            archived.smartRulesJSON
        } else {
            existing.smartRulesJSON
        }
        val queueNotes = if (archived.notes != null && (incomingWins || existing.notes == null)) {
            archived.notes
        } else {
            existing.notes
        }
        return existing.copy(
            dateCreated = minInstant(existing.dateCreated, BackupValidator.parseInstant(
                archived.dateCreated, "queue.dateCreated", exportedAt
            )),
            hue = chosenHue,
            colorHex = chosenHex,
            isPinned = pinned,
            keepsWorksOffline = keepsOffline,
            notes = queueNotes,
            smartRulesJSON = rules
        )
    }

    private fun mergeReadingSessions(
        current: List<ReadingSessionEntity>,
        incoming: List<BackupReadingSession>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        exportedAt: Instant?,
        workIdRemap: Map<String, String>,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<ReadingSessionEntity> {
        if (mode == BackupImportMode.REPLACE_LIBRARY && incoming == null) return current

        val byId = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        val resolvedLocalIds = mutableSetOf<String>()
        incoming.orEmpty().forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "readingSession.id")
            val restored = archived.toReadingSession(exportedAt).let { session ->
                val archivedWorkId = BackupPaths.normalizeIdForComparison(session.workID)
                session.copy(workID = workIdRemap[archivedWorkId] ?: session.workID)
            }
            val incomingModified = parseOptionalInstant(archived.lastModifiedAt, exportedAt)
                ?: restored.lastModifiedAt
            if (mode != BackupImportMode.REPLACE_LIBRARY &&
                tombstoneIndex.readingSessionResolution(id, incomingModified) ==
                TombstoneResolution.SUPPRESS_STALE
            ) return@forEach

            val existing = byId[id]
            if (existing == null) {
                byId[id] = restored
                resolvedLocalIds += id
            } else {
                resolvedLocalIds += id
                // DATA-4, iOS: chapter timing the row lacks is filled in, whatever the clocks say
                // (a sitting a legacy archive restored without timing, met again in Merge or an
                // older-clock Reconcile). The reached chapters are a union.
                val filled = with(ReadingSessionRecords) { existing.withChapterTiming(archived, fillOnly = true) }
                byId[id] = filled
                if (mode != BackupImportMode.MERGE &&
                    SyncMerge.shouldApplyIncoming(existing.lastModifiedAt, incomingModified)
                ) {
                    // iOS `apply`: the snapshot fields `archived ?? local`, then the timing in full.
                    val applied = with(ReadingSessionRecords) {
                        filled.withSnapshot(archived).withChapterTiming(archived, fillOnly = false)
                    }
                    byId[id] = restored.copy(
                        fandoms = applied.fandoms,
                        relationships = applied.relationships,
                        characters = applied.characters,
                        freeformTags = applied.freeformTags,
                        rating = applied.rating,
                        warnings = applied.warnings,
                        categories = applied.categories,
                        authorAccounts = applied.authorAccounts,
                        language = applied.language,
                        isCompleteAtVisit = applied.isCompleteAtVisit,
                        metadataSnapshotRecorded = applied.metadataSnapshotRecorded,
                        ao3SeriesID = applied.ao3SeriesID,
                        seriesPosition = applied.seriesPosition,
                        publishedYear = applied.publishedYear,
                        chapterSecondsJSON = applied.chapterSecondsJSON,
                        chapterWordsJSON = applied.chapterWordsJSON,
                        skimmedChaptersJSON = applied.skimmedChaptersJSON,
                        skimmedStoryChaptersJSON = applied.skimmedStoryChaptersJSON,
                        reachedStoryChaptersJSON = applied.reachedStoryChaptersJSON,
                        endedAtChapterEnd = applied.endedAtChapterEnd,
                        peekedAtEnding = applied.peekedAtEnding,
                        id = existing.id,
                        tzOffsetSeconds = archived.tzOffsetSeconds ?: existing.tzOffsetSeconds,
                        startProgress = archived.startProgress ?: existing.startProgress,
                        startSpineIndex = archived.startSpineIndex ?: existing.startSpineIndex,
                        modeRaw = archived.modeRaw ?: existing.modeRaw,
                        playbackRate = archived.playbackRate ?: existing.playbackRate,
                        activeSeconds = archived.activeSeconds ?: existing.activeSeconds,
                        deviceID = archived.deviceID ?: existing.deviceID,
                        rulesVersion = archived.rulesVersion ?: existing.rulesVersion
                    )
                }
            }
        }

        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            byId.entries.removeAll { (id, session) ->
                tombstoneIndex.readingSessionResolution(id, session.lastModifiedAt) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        } else {
            current.forEach { session ->
                val id = BackupPaths.normalizeIdForComparison(session.id)
                if (id !in resolvedLocalIds) {
                    byId.remove(id)
                    mintImmediateTombstone(
                        session.id,
                        SyncTombstoneRecordType.READING_SESSION,
                        "readingSessionDeleted",
                        now,
                        tombstonesById
                    )
                }
            }
        }
        return byId.values.sortedByDescending { it.startedAt }
    }

    private fun mergeReadingFavorites(
        current: List<ReadingFavoriteEntity>,
        incoming: List<BackupReadingFavorite>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        exportedAt: Instant?,
        workIdRemap: Map<String, String>,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<ReadingFavoriteEntity> {
        if (mode == BackupImportMode.REPLACE_LIBRARY && incoming == null) return current

        val byId = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        val byTarget = current.associateByTo(linkedMapOf()) { "${it.kindRaw}|${it.targetKey}" }
        val resolvedLocalIds = mutableSetOf<String>()
        incoming.orEmpty().forEach { archived ->
            val archivedId = BackupPaths.canonicalUuid(archived.id, "readingFavorite.id")
            val resolvedTarget = if (archived.kindRaw == "work") {
                runCatching { BackupPaths.canonicalUuid(archived.targetKey, "readingFavorite.targetKey") }
                    .getOrNull()
                    ?.let { workIdRemap[it] }
                    ?: archived.targetKey
            } else {
                archived.targetKey
            }
            val incomingFavorite = archived.toReadingFavorite(exportedAt)
                .copy(targetKey = resolvedTarget)
            val incomingModified = parseOptionalInstant(archived.lastModifiedAt, exportedAt)
                ?: incomingFavorite.lastModifiedAt
            if (mode != BackupImportMode.REPLACE_LIBRARY &&
                tombstoneIndex.readingFavoriteResolution(archivedId, incomingModified) ==
                TombstoneResolution.SUPPRESS_STALE
            ) return@forEach

            val targetKey = "${archived.kindRaw}|$resolvedTarget"
            val direct = byId[archivedId]
            val existing = direct ?: byTarget[targetKey]
            if (existing == null) {
                byId[archivedId] = incomingFavorite
                byTarget[targetKey] = incomingFavorite
                resolvedLocalIds += archivedId
            } else {
                val localId = BackupPaths.normalizeIdForComparison(existing.id)
                resolvedLocalIds += localId
                if ((mode != BackupImportMode.MERGE || direct == null) &&
                    SyncMerge.shouldApplyIncoming(existing.lastModifiedAt, incomingModified)
                ) {
                    val restored = incomingFavorite.copy(
                        id = existing.id,
                        kindRaw = archived.kindRaw,
                        targetKey = resolvedTarget,
                        createdAt = minInstant(existing.createdAt, incomingFavorite.createdAt)
                    )
                    byId[localId] = restored
                    byTarget[targetKey] = restored
                }
            }
        }

        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            byId.entries.removeAll { (id, favorite) ->
                tombstoneIndex.readingFavoriteResolution(id, favorite.lastModifiedAt) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        } else {
            current.forEach { favorite ->
                val id = BackupPaths.normalizeIdForComparison(favorite.id)
                if (id !in resolvedLocalIds) {
                    byId.remove(id)
                    mintImmediateTombstone(
                        favorite.id,
                        SyncTombstoneRecordType.READING_FAVORITE,
                        "readingFavoriteDeleted",
                        now,
                        tombstonesById
                    )
                }
            }
        }
        return byId.values.sortedByDescending { it.createdAt }
    }

    private fun mergeFandomReadWatermarks(
        current: List<FandomReadWatermarkEntity>,
        incoming: List<BackupFandomReadWatermark>?,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        exportedAt: Instant?,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): List<FandomReadWatermarkEntity> {
        if (mode == BackupImportMode.REPLACE_LIBRARY && incoming == null) return current

        val byId = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        val byName = current.associateByTo(linkedMapOf()) { it.fandomName }
        val resolvedLocalIds = mutableSetOf<String>()
        incoming.orEmpty().forEach { archived ->
            val archivedId = BackupPaths.canonicalUuid(archived.id, "fandomReadWatermark.id")
            val incomingWatermark = archived.toFandomReadWatermark(exportedAt)
            val incomingModified = parseOptionalInstant(archived.lastModifiedAt, exportedAt)
                ?: incomingWatermark.lastModifiedAt
            if (mode != BackupImportMode.REPLACE_LIBRARY &&
                tombstoneIndex.fandomReadWatermarkResolution(archivedId, incomingModified) ==
                TombstoneResolution.SUPPRESS_STALE
            ) return@forEach

            val direct = byId[archivedId]
            val existing = direct ?: byName[archived.fandomName]
            if (existing == null) {
                byId[archivedId] = incomingWatermark
                byName[archived.fandomName] = incomingWatermark
                resolvedLocalIds += archivedId
            } else {
                val localId = BackupPaths.normalizeIdForComparison(existing.id)
                resolvedLocalIds += localId
                if ((mode != BackupImportMode.MERGE || direct == null) &&
                    SyncMerge.shouldApplyIncoming(existing.lastModifiedAt, incomingModified)
                ) {
                    val restored = incomingWatermark.copy(id = existing.id)
                    byId[localId] = restored
                    byName[archived.fandomName] = restored
                }
            }
        }

        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            byId.entries.removeAll { (id, watermark) ->
                tombstoneIndex.fandomReadWatermarkResolution(id, watermark.lastModifiedAt) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        } else {
            current.forEach { watermark ->
                val id = BackupPaths.normalizeIdForComparison(watermark.id)
                if (id !in resolvedLocalIds) {
                    byId.remove(id)
                    mintImmediateTombstone(
                        watermark.id,
                        SyncTombstoneRecordType.FANDOM_READ_WATERMARK,
                        "fandomReadWatermarkDeleted",
                        now,
                        tombstonesById
                    )
                }
            }
        }
        return byId.values.sortedBy { it.fandomName }
    }

    private fun mergeAnnotations(
        current: List<ReadingAnnotation>,
        incoming: List<BackupAnnotation>?,
        worksById: Map<String, SavedWork>,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        exportedAt: Instant? = null,
        now: Instant = Instant.now(),
        workIdRemap: Map<String, String> = emptyMap(),
        tombstonesById: MutableMap<String, SyncTombstone>
    ): AnnotationMerge {
        if (mode == BackupImportMode.REPLACE_LIBRARY && incoming == null) return AnnotationMerge(current, 0, 0, 0)

        val byId = current.associateByTo(linkedMapOf()) {
            BackupPaths.normalizeIdForComparison(it.id)
        }
        val preexistingIds = byId.keys.toSet()
        var created = 0
        var updated = 0
        var suppressed = 0

        incoming.orEmpty().forEach { archived ->
            val id = BackupPaths.canonicalUuid(archived.id, "annotation.id")
            val workId = remapWorkId(
                BackupPaths.canonicalUuid(archived.workID, "annotation.workID"),
                workIdRemap
            )
            // Never orphan annotations without a work in this restore.
            if (workId !in worksById) return@forEach
            // A pending-deletion annotation is a *tombstone*, not noise: dropping it
            // here (as this used to) means a highlight deleted on iOS silently comes
            // back on Android. iOS assigns `isPendingDeletion` through instead, and
            // the LWW check below decides whether the deletion actually wins.

            val incomingModified = sanitizeArchivedLastModifiedAt(
                archived.lastModifiedAt,
                exportedAt,
                now
            ) ?: parseOptionalInstant(archived.createdAt.takeIf { it.isNotBlank() }, exportedAt)
                ?: Instant.EPOCH

            when (tombstoneIndex.annotationResolution(id, incomingModified)) {
                TombstoneResolution.SUPPRESS_STALE -> {
                    suppressed += 1
                    return@forEach
                }
                else -> Unit
            }

            val existing = byId[id]
            val restored = archived.toReadingAnnotation(exportedAt).copy(workID = workId)
            if (existing == null) {
                byId[id] = restored
                created += 1
            } else if (mode == BackupImportMode.MERGE &&
                tombstoneIndex.annotationResolution(id, existing.effectiveLastModifiedAt) != TombstoneResolution.SUPPRESS_STALE
            ) {
                // Keep local note / locator / color. New ids still insert above.
                // Not when the copy here is one the sweep below removes (it is older than the deletion)
                // and the archive's is the one made after that deletion: skipped, the old copy was swept
                // and the newer one never installed, so neither was left (audit A30-4, iOS T-376).
            } else if (mode == BackupImportMode.REPLACE_LIBRARY ||
                SyncMerge.shouldApplyIncoming(existing.effectiveLastModifiedAt, incomingModified)
            ) {
                if (id in preexistingIds && existing.note.isNotEmpty() && existing.note != restored.note) {
                    parkDisplacedNote(existing, workId, byId, now)
                }
                byId[id] = restored.copy(
                    createdAt = minInstant(existing.createdAt, restored.createdAt)
                )
                updated += 1
            }
        }

        if (mode != BackupImportMode.REPLACE_LIBRARY) {
            byId.entries.removeAll { (id, annotation) ->
                tombstoneIndex.annotationResolution(id, annotation.effectiveLastModifiedAt) ==
                    TombstoneResolution.SUPPRESS_STALE
            }
        }
        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            val incomingIds = incoming.orEmpty().mapTo(mutableSetOf()) {
                BackupPaths.canonicalUuid(it.id, "annotation.id")
            }
            byId.keys.toList().forEach { id ->
                if (id in preexistingIds && id !in incomingIds) byId.remove(id)
            }
        }

        // iOS runs this only after restoring at least one archived annotation.
        if (!incoming.isNullOrEmpty()) {
            dedupeSamePassageAnnotations(byId, preexistingIds, worksById.keys, tombstonesById, now)
        }

        return AnnotationMerge(
            items = byId.values.sortedBy { it.createdAt },
            created = created,
            updated = updated,
            suppressed = suppressed
        )
    }

    /** iOS parkDisplacedNote: born hidden, original anchor/colour/creation, fresh UUID and edit/delete clocks. */
    private fun parkDisplacedNote(
        original: ReadingAnnotation,
        workId: String,
        byId: MutableMap<String, ReadingAnnotation>,
        now: Instant
    ) {
        if (original.note.isEmpty()) return
        val parked = original.copy(
            id = UUID.randomUUID().toString(), workID = workId,
            kindRaw = original.kindRaw.takeIf { it == "bookmark" || it == "highlight" } ?: "bookmark",
            colorRaw = original.colorRaw,
            isPendingDeletion = true, deletedAt = now, lastModifiedAt = now
        )
        byId[parked.id] = parked
    }

    private fun dedupeSamePassageAnnotations(
        byId: MutableMap<String, ReadingAnnotation>,
        preexistingIds: Set<String>,
        workIds: Set<String>,
        tombstonesById: MutableMap<String, SyncTombstone>,
        now: Instant
    ) {
        // Not a row with no locator: iOS has none, and Android's oldest builds stored some.
        // Grouped by an empty string they would all be "the same passage" and collapse to one.
        val groups = byId.values.filter {
            !it.isPendingDeletion && it.deletedAt == null && it.locatorString.isNotBlank() &&
                BackupPaths.normalizeIdForComparison(it.workID) in workIds
        }
            .groupBy { Triple(BackupPaths.normalizeIdForComparison(it.workID), it.kindRaw, it.locatorString) }
        for (group in groups.values.filter { it.size > 1 }) {
            val ranked = group.sortedWith(compareByDescending<ReadingAnnotation> { it.effectiveLastModifiedAt }
                .thenBy { BackupPaths.normalizeIdForComparison(it.id) })
            var winner = ranked.first()
            for (loser in ranked.drop(1)) {
                if (loser.note.isNotEmpty() && loser.note != winner.note) {
                    if (winner.note.isEmpty()) {
                        winner = winner.copy(note = loser.note, lastModifiedAt = now)
                        byId[BackupPaths.normalizeIdForComparison(winner.id)] = winner
                    } else {
                        parkDisplacedNote(loser, loser.workID, byId, now)
                    }
                }
                mintImmediateTombstone(loser.id, SyncTombstoneRecordType.READING_ANNOTATION,
                    "samePassageDeduped", now, tombstonesById)
                val id = BackupPaths.normalizeIdForComparison(loser.id)
                if (id in preexistingIds) {
                    byId[id] = loser.copy(isPendingDeletion = true, deletedAt = now, lastModifiedAt = now)
                } else {
                    byId.remove(id)
                }
            }
        }
    }

    /** A view with normalized keys: `mapKeys` would read every value of a lazily read archive. */
    private fun Map<String, ByteArray>.normalizedWorkFileMap(): Map<String, ByteArray> {
        val source = this
        return LazyByteMap(source.keys.associate { key -> BackupPaths.normalizeIdForComparison(key) to { source[key] } })
    }

    private fun mergeStringLists(a: List<String>, b: List<String>): List<String> {
        return (a + b).normalizedNames()
    }

    private fun parseOptionalInstant(raw: String?, exportedAt: Instant? = null): Instant? {
        val value = raw?.takeIf { it.isNotBlank() } ?: return null
        return runCatching { BackupValidator.parseInstant(value, "timestamp", exportedAt) }.getOrNull()
    }

    /**
     * Ledger companion: `min(value, exportedAt)`, and drop timestamps more than
     * 24h in the future so a forged clock cannot win LWW. [parseInstant] already
     * rejects `> now+24h` at the decode boundary; this remains a second filter
     * for callers that swallow [BackupError.InvalidDate].
     */
    internal fun sanitizeArchivedLastModifiedAt(
        raw: String?,
        exportedAt: Instant?,
        now: Instant
    ): Instant? {
        val value = parseOptionalInstant(raw, exportedAt) ?: return null
        if (value.isAfter(now.plus(FUTURE_CLOCK_SKEW))) return null
        return if (exportedAt != null && value.isAfter(exportedAt)) exportedAt else value
    }

    /**
     * Prefer a sanitized `lastModifiedAt`. A present-but-rejected future clock
     * does not fall back to `dateAdded` (that would still let the attacker win).
     * A missing `lastModifiedAt` falls back to `dateAdded` so existing archives
     * keep their previous LWW behaviour.
     */
    private fun resolveIncomingLastModifiedAt(
        lastModifiedAt: String?,
        dateAdded: String?,
        exportedAt: Instant?,
        now: Instant
    ): Instant? {
        if (!lastModifiedAt.isNullOrBlank()) {
            return sanitizeArchivedLastModifiedAt(lastModifiedAt, exportedAt, now)
        }
        return sanitizeArchivedLastModifiedAt(dateAdded, exportedAt, now)
            ?: parseOptionalInstant(dateAdded, exportedAt)
    }

    private fun minInstant(a: Instant, b: Instant): Instant = if (a.isBefore(b)) a else b

    private fun minNullableInstant(a: Instant?, b: Instant?): Instant? = when {
        a == null -> b
        b == null -> a
        else -> minInstant(a, b)
    }

    private fun maxInstant(a: Instant?, b: Instant?): Instant? {
        return when {
            a == null -> b
            b == null -> a
            a.isAfter(b) -> a
            else -> b
        }
    }

    private data class MergeItems<T>(
        val items: List<T>,
        val created: Int,
        val updated: Int
    )

    private data class FontMerge(
        val items: List<CustomFont>,
        val filesToWrite: Map<String, ByteArray>,
        val created: Int,
        val updated: Int
    )

    private data class QueueMerge(
        /** Archived queue id to the local one (Saved for Later is matched by kind), both normalized. */
        val queueIdRemap: Map<String, String>,
        val queues: List<ReadingQueue>,
        val memberships: List<ReadingQueueMembership>,
        val queueTagNamesByQueueId: Map<String, List<String>>,
        val queuesCreated: Int,
        val queuesUpdated: Int,
        val membershipsCreated: Int,
        val membershipsUpdated: Int,
        val membershipsSuppressed: Int,
        val suppressedQueues: Int,
        val revivedQueues: Int,
        val ambiguousQueueConflicts: Int
    )

    private data class AnnotationMerge(
        val items: List<ReadingAnnotation>,
        val created: Int,
        val updated: Int,
        val suppressed: Int
    )

    /** Maximum future clock skew allowed on backup/sync timestamps (iOS `maxFutureTimestampSkew`). */
    val FUTURE_CLOCK_SKEW: Duration = Duration.ofHours(24)

    /**
     * Queued-work half of Apple `ReadingQueueService.normalize`. A membership
     * sets `isQueuedForLater`. A queued work whose EPUB is in this restore
     * becomes `preserved` (and gains `preservedAt` only when the archive had
     * none). Unknown metadata that still needs an AO3 refresh becomes
     * `pending`. Works with no membership are left alone so a pass-through
     * preservation status is not rewritten to `notPreserved`.
     *
     * ponytail: iOS's second pass is not ported. iOS also clears the flag of a
     * work that claims it and is in no queue, so a work taken out of its last
     * queue on another device stops being queued. Older Android data holds
     * queued works that carry the flag and no membership at all
     * (`restoreKeepsAQueueOnlyWorkOutOfTheLibrary`); cleared, they would be in
     * neither the library nor a queue. Port it once those have memberships.
     */
    private fun normalizeQueuedWorks(
        worksById: MutableMap<String, SavedWork>,
        memberships: List<ReadingQueueMembership>,
        epubIds: Set<String>,
        now: Instant,
        reconcilePreservation: Boolean
    ) {
        val queuedIds = memberships.mapTo(mutableSetOf()) {
            BackupPaths.normalizeIdForComparison(it.workID)
        }
        for ((id, work) in worksById) {
            if (BackupPaths.normalizeIdForComparison(id) !in queuedIds) continue
            if (!reconcilePreservation) {
                worksById[id] = work.copy(isQueuedForLater = true)
                continue
            }
            val hasFile = work.hasEpub &&
                BackupPaths.normalizeIdForComparison(work.id) in epubIds
            var status = work.epubPreservationStatusRaw
            var preservedAt = work.preservedAt
            if (hasFile) {
                if (status != "preserving") status = "preserved"
                if (preservedAt == null) preservedAt = now
            } else if (status == null || status == "notPreserved") {
                status = "queued"
            }
            var metadata = work.metadataSyncStatusRaw
            if ((metadata == null || metadata == "unknown") && work.needsAO3Refresh(now)) {
                metadata = "pending"
            }
            worksById[id] = work.copy(
                isQueuedForLater = true,
                epubPreservationStatusRaw = status,
                preservedAt = preservedAt,
                metadataSyncStatusRaw = metadata
            )
        }
    }

    /**
     * Apple restore derives `lastMembershipChangedAt` from membership clocks
     * and pins Saved for Later at [ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER].
     */
    private fun finishRestoredQueues(
        queues: List<ReadingQueue>,
        memberships: List<ReadingQueueMembership>
    ): List<ReadingQueue> {
        val byQueue = memberships.groupBy { BackupPaths.normalizeIdForComparison(it.queueID) }
        return queues.map { queue ->
            val pinned = if (queue.kindRaw == ReadingQueueKind.SAVED_FOR_LATER) {
                val sort = minOf(queue.sortOrder, ReadingQueueKind.SAVED_FOR_LATER_SORT_ORDER)
                if (sort == queue.sortOrder) queue else queue.copy(sortOrder = sort)
            } else {
                queue
            }
            val times = byQueue[BackupPaths.normalizeIdForComparison(pinned.id)]
                .orEmpty()
                .map { it.lastModifiedAt ?: it.queuedAt }
            val bumped = (listOfNotNull(pinned.lastMembershipChangedAt) + times).maxOrNull()
            if (bumped != null && bumped != pinned.lastMembershipChangedAt) {
                pinned.copy(lastMembershipChangedAt = bumped)
            } else {
                pinned
            }
        }.sortedBy { it.sortOrder }
    }
}

/** Apple `SyncMerge` helpers used by backup restore. */
object SyncMerge {
    fun chosenColor(
        local: Pair<Double?, String?>,
        incoming: Pair<Double?, String?>,
        incomingWins: Boolean
    ): Pair<Double?, String?> {
        val incomingHue = incoming.first ?: return local
        if (!incomingWins && local.first != null) return local
        if (incoming.second == null && local.second != null && local.first != null &&
            kotlin.math.abs(local.first!! - incomingHue) < 0.01) return local
        return incomingHue to incoming.second
    }

    fun shouldApplyIncoming(localModifiedAt: Instant?, incomingModifiedAt: Instant?): Boolean {
        if (incomingModifiedAt == null) return false
        if (localModifiedAt == null) return true
        return !incomingModifiedAt.isBefore(localModifiedAt)
    }

    fun effectiveQueueModifiedAt(
        queueUpdatedAt: Instant?,
        lastMembershipChangedAt: Instant?,
        membershipModifiedAts: List<Instant>
    ): Instant? {
        return (listOfNotNull(queueUpdatedAt, lastMembershipChangedAt) + membershipModifiedAts)
            .maxOrNull()
    }

    fun tombstoneResolution(
        incomingModifiedAt: Instant?,
        tombstoneDeletedAt: Instant?
    ): TombstoneResolution {
        if (tombstoneDeletedAt == null) return TombstoneResolution.NO_TOMBSTONE
        if (incomingModifiedAt == null) return TombstoneResolution.PRESERVE_AMBIGUOUS
        return if (incomingModifiedAt.isAfter(tombstoneDeletedAt)) {
            TombstoneResolution.REVIVE_NEWER
        } else {
            TombstoneResolution.SUPPRESS_STALE
        }
    }
}

enum class TombstoneResolution {
    NO_TOMBSTONE,
    SUPPRESS_STALE,
    REVIVE_NEWER,
    PRESERVE_AMBIGUOUS
}

/**
 * Adoption of signed deletion markers, following iOS `KudosBackupService.restore`: one marker per
 * `recordTypeRaw|recordID` (both inside the signed payload), and the newest deletion wins, a tie
 * going to a permanent reason (`SyncTombstones.replaces`). A later deletion is carried onto the row
 * already on file, with every signed field, so the device keeps one row per record and that row
 * keeps verifying.
 *
 * DATA-1 used this for markers of a kind this build does not apply ([adoptPassThrough]); DATA-7
 * (X-7) uses the same key for every kind ([place]). Before, a known kind replaced a held row only
 * when it had the same row id and the same AO3 id and URL, and only when strictly later.
 */
internal class TombstoneAdoption(local: List<SyncTombstone>) {
    /** `recordTypeRaw|recordID` to the normalized row id that holds it. */
    private val heldIdByRecord = linkedMapOf<String, String>()

    init {
        // iOS keys the local set the same way and keeps the later of two rows; a tie keeps the first.
        val rows = linkedMapOf<String, SyncTombstone>()
        local.forEach { row ->
            val key = recordKey(row)
            val prior = rows[key]
            if (prior == null || row.lastModifiedAt.isAfter(prior.lastModifiedAt)) rows[key] = row
        }
        rows.forEach { (key, row) -> heldIdByRecord[key] = BackupPaths.normalizeIdForComparison(row.id) }
    }

    /** DATA-1: a kind this build does not apply. Signed and trusted, or dropped. */
    fun adoptPassThrough(
        archived: BackupTombstone,
        exportedAt: Instant?,
        now: Instant,
        trustedPublicKeys: Set<String>,
        tombstonesById: MutableMap<String, SyncTombstone>,
        adopted: MutableList<SyncTombstone>,
        unknownSignerIds: MutableSet<String>
    ) {
        val incoming = archived.toPassThroughSyncTombstone(exportedAt, now) ?: return
        if (!TombstoneSigning.verify(incoming)) return
        if (!TombstoneSigning.isTrustedSigner(incoming.signerPublicKey, trustedPublicKeys)) {
            unknownSignerIds += BackupPaths.normalizeIdForComparison(incoming.id)
            return
        }
        place(incoming, tombstonesById, adopted)
    }

    /** Puts a verified, trusted marker into [tombstonesById] by its record, as iOS does. */
    fun place(
        incoming: SyncTombstone,
        tombstonesById: MutableMap<String, SyncTombstone>,
        adopted: MutableList<SyncTombstone>
    ) {
        val key = recordKey(incoming)
        val heldId = heldIdByRecord[key]
        val held = heldId?.let { tombstonesById[it] }
        if (heldId != null && held != null) {
            if (!replaces(incoming, held)) return
            // iOS carries the later deletion onto the row already on file. Every signed field
            // travels with the signature, so the row keeps verifying; only the unsigned id stays.
            val updated = held.copy(
                createdAt = incoming.createdAt,
                lastModifiedAt = incoming.lastModifiedAt,
                deletionReason = incoming.deletionReason,
                signerPublicKey = incoming.signerPublicKey,
                signature = incoming.signature,
                sourceURL = incoming.sourceURL,
                ao3WorkID = incoming.ao3WorkID,
                deletedOnDeviceID = incoming.deletedOnDeviceID
            )
            tombstonesById[heldId] = updated
            adopted += updated
            return
        }
        val incomingId = BackupPaths.normalizeIdForComparison(incoming.id)
        // `id` is not signed: an incoming marker never overwrites another record's row.
        if (incomingId in tombstonesById) return
        tombstonesById[incomingId] = incoming
        heldIdByRecord[key] = incomingId
        adopted += incoming
    }

    companion object {
        /** iOS `SyncTombstones.isPermanent` reasons. */
        val PERMANENT_REASONS = setOf("workPermanentlyDeleted", "collectionPermanentlyDeleted", "queuePermanentlyDeleted")

        fun recordKey(tombstone: SyncTombstone): String =
            "${tombstone.recordTypeRaw.trim()}|${BackupPaths.normalizeIdForComparison(tombstone.recordID)}"

        /** iOS `SyncTombstones.replaces`: newer wins; on a tie a permanent reason beats one that is not. */
        fun replaces(incoming: SyncTombstone, held: SyncTombstone): Boolean =
            incoming.lastModifiedAt.isAfter(held.lastModifiedAt) ||
                (incoming.lastModifiedAt == held.lastModifiedAt &&
                    incoming.deletionReason in PERMANENT_REASONS && held.deletionReason !in PERMANENT_REASONS)
    }
}

/**
 * Indexes local + archive tombstones for suppress/revive decisions.
 * Newest tombstone wins when several share an identity.
 */
internal class TombstoneIndex(
    tombstones: List<SyncTombstone>,
    private val exportedAt: Instant? = null,
    private val now: Instant = Instant.now()
) {
    private val workById = mutableMapOf<String, SyncTombstone>()
    private val workByAo3Id = mutableMapOf<Int, SyncTombstone>()
    private val workBySourceUrl = mutableMapOf<String, SyncTombstone>()
    private val queueById = mutableMapOf<String, SyncTombstone>()
    private val membershipById = mutableMapOf<String, SyncTombstone>()
    private val annotationById = mutableMapOf<String, SyncTombstone>()
    private val collectionById = mutableMapOf<String, SyncTombstone>()
    private val collectionMembershipById = mutableMapOf<String, SyncTombstone>()
    private val bookmarkById = mutableMapOf<String, SyncTombstone>()
    private val savedSearchById = mutableMapOf<String, SyncTombstone>()
    private val readingSessionById = mutableMapOf<String, SyncTombstone>()
    private val readingFavoriteById = mutableMapOf<String, SyncTombstone>()
    private val fandomReadWatermarkById = mutableMapOf<String, SyncTombstone>()
    private val followedTagById = mutableMapOf<String, SyncTombstone>()
    private val tagAliasById = mutableMapOf<String, SyncTombstone>()
    private val queueSourceById = mutableMapOf<String, SyncTombstone>()

    init {
        tombstones.forEach { tombstone ->
            val type = tombstone.recordTypeRaw
            val recordId = BackupPaths.normalizeIdForComparison(tombstone.recordID)
            when (type) {
                // DATA-7 (X-7): iOS indexes works, collections and queues with
                // `SyncTombstones.replaces`, so on an equal date a permanent delete wins.
                SyncTombstoneRecordType.SAVED_WORK -> {
                    indexNewest(workById, recordId, tombstone, permanentWinsTie = true)
                    tombstone.ao3WorkID?.let { indexNewest(workByAo3Id, it, tombstone, permanentWinsTie = true) }
                    canonicalSourceUrl(tombstone.sourceURL)?.let { url ->
                        indexNewest(workBySourceUrl, url, tombstone, permanentWinsTie = true)
                    }
                }
                SyncTombstoneRecordType.READING_QUEUE ->
                    indexNewest(queueById, recordId, tombstone, permanentWinsTie = true)
                SyncTombstoneRecordType.READING_QUEUE_MEMBERSHIP ->
                    indexNewest(membershipById, recordId, tombstone)
                SyncTombstoneRecordType.READING_ANNOTATION ->
                    indexNewest(annotationById, recordId, tombstone)
                SyncTombstoneRecordType.WORK_COLLECTION ->
                    indexNewest(collectionById, recordId, tombstone, permanentWinsTie = true)
                SyncTombstoneRecordType.WORK_COLLECTION_MEMBERSHIP -> {
                    // android-v0.2.1-alpha stored "$collectionId:$workId"; rewrite
                    // to the XOR-UUID key so legacy rows still suppress resurrection.
                    val membershipKey = try {
                        BackupPaths.normalizeIdForComparison(
                            canonicalizeCollectionMembershipRecordId(tombstone.recordID)
                        )
                    } catch (_: IllegalArgumentException) {
                        recordId
                    }
                    indexNewest(collectionMembershipById, membershipKey, tombstone)
                }
                SyncTombstoneRecordType.BOOKMARK ->
                    indexNewest(bookmarkById, recordId, tombstone)
                SyncTombstoneRecordType.SAVED_SEARCH ->
                    indexNewest(savedSearchById, recordId, tombstone)
                SyncTombstoneRecordType.READING_SESSION ->
                    indexNewest(readingSessionById, recordId, tombstone)
                SyncTombstoneRecordType.READING_FAVORITE ->
                    indexNewest(readingFavoriteById, recordId, tombstone)
                SyncTombstoneRecordType.FANDOM_READ_WATERMARK ->
                    indexNewest(fandomReadWatermarkById, recordId, tombstone)
                SyncTombstoneRecordType.FOLLOWED_TAG ->
                    indexNewest(followedTagById, recordId, tombstone)
                SyncTombstoneRecordType.TAG_ALIAS ->
                    indexNewest(tagAliasById, recordId, tombstone)
                // DATA-4: the record id is derived from the queue and the source's identity
                // (iOS `QueueSourceDraft.tombstoneID`), never a row id.
                SyncTombstoneRecordType.QUEUE_SOURCE ->
                    indexNewest(queueSourceById, recordId, tombstone)
                // Insights-event markers are read by TagAndInsightsRecords straight from the held
                // set (iOS `TombstoneIndex.insightsEvents`), so Replace sees them too.
                else -> Unit
            }
        }
    }

    fun suppressesWorkResurrection(archived: BackupWork): Boolean {
        // iOS `suppressesResurrection`: the AO3 id the record carries, else the one its URL names.
        val byAo3 = (archived.ao3WorkID ?: iosAo3WorkIdFromUrl(archived.sourceURL))?.let { workByAo3Id[it] }
        val byUrl = canonicalSourceUrl(archived.sourceURL)?.let { workBySourceUrl[it] }
        val byId = workById[BackupPaths.normalizeIdForComparison(archived.id)]
        val tombstone = byAo3 ?: byUrl ?: byId ?: return false
        val archivedModified = if (!archived.lastModifiedAt.isNullOrBlank()) {
            BackupMergeService.sanitizeArchivedLastModifiedAt(
                archived.lastModifiedAt,
                exportedAt,
                now
            ) ?: Instant.EPOCH
        } else {
            BackupMergeService.sanitizeArchivedLastModifiedAt(
                archived.dateAdded,
                exportedAt,
                now
            ) ?: Instant.EPOCH
        }
        if (isRecentlyDeletedCopy(
                archived.isDeleted, archived.deletedAt, archived.permanentDeletionScheduledAt,
                archivedModified, tombstone, WORK_PERMANENTLY_DELETED
            )
        ) {
            return false
        }
        return !tombstone.lastModifiedAt.isBefore(archivedModified)
    }

    /**
     * DATA-7 (X-6), iOS T-541 (`suppressesResurrection` and `isRecentlyDeletedCopy`). Moving a
     * record to Recently Deleted stamps it and records its tombstone in the same moment, so the
     * archive's own copy of it always looks "older than its deletion". That copy is the deletion,
     * not something it predates: it is restored into Recently Deleted while its recovery window is
     * open (the archive's schedule, else `deletedAt` + 90 days, still ahead of [now]) and the
     * tombstone is no more than 120 seconds after the copy's own clock. Never for a permanent delete,
     * which a delete right after the move would otherwise look like.
     */
    private fun isRecentlyDeletedCopy(
        isDeleted: Boolean?,
        deletedAtRaw: String?,
        scheduledAtRaw: String?,
        modifiedAt: Instant?,
        tombstone: SyncTombstone?,
        permanentReason: String
    ): Boolean {
        if (isDeleted != true || tombstone == null || tombstone.deletionReason == permanentReason) return false
        val deletedAt = BackupValidator.parseClampedOptionalInstant(deletedAtRaw, now) ?: return false
        val scheduled = BackupValidator.parseClampedOptionalInstant(scheduledAtRaw, now)
            ?: deletedAt.plus(WorkRepository.RECOVERY_WINDOW)
        val reference = maxOf(modifiedAt ?: deletedAt, deletedAt)
        return scheduled.isAfter(now) && !tombstone.lastModifiedAt.isAfter(reference.plus(RECENTLY_DELETED_GRACE))
    }

    fun queueResolution(
        id: String,
        incomingModifiedAt: Instant?,
        archived: BackupReadingQueue? = null
    ): TombstoneResolution {
        val tombstone = queueById[BackupPaths.normalizeIdForComparison(id)]
        if (archived != null && isRecentlyDeletedCopy(
                archived.isDeleted, archived.deletedAt, archived.permanentDeletionScheduledAt,
                incomingModifiedAt, tombstone, QUEUE_PERMANENTLY_DELETED
            )
        ) {
            return TombstoneResolution.NO_TOMBSTONE
        }
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = tombstone?.lastModifiedAt
        )
    }

    fun membershipResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = membershipById[BackupPaths.normalizeIdForComparison(id)]
                ?.lastModifiedAt
        )
    }

    fun annotationResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = annotationById[BackupPaths.normalizeIdForComparison(id)]
                ?.lastModifiedAt
        )
    }

    /**
     * [id] is the XOR-UUID membership id from [collectionMembershipRecordId]
     * (iOS `collectionMembershipID`). Legacy colon-form tombstones are rewritten
     * to this key when the index is built.
     */
    fun collectionMembershipResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = collectionMembershipById[BackupPaths.normalizeIdForComparison(id)]
                ?.lastModifiedAt
        )
    }

    fun collectionResolution(
        id: String,
        incomingModifiedAt: Instant?,
        archived: BackupCollection? = null
    ): TombstoneResolution {
        val tombstone = collectionById[BackupPaths.normalizeIdForComparison(id)]
        if (archived != null && isRecentlyDeletedCopy(
                archived.isDeleted, archived.deletedAt, archived.permanentDeletionScheduledAt,
                incomingModifiedAt, tombstone, COLLECTION_PERMANENTLY_DELETED
            )
        ) {
            return TombstoneResolution.NO_TOMBSTONE
        }
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = tombstone?.lastModifiedAt
        )
    }

    fun bookmarkResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = bookmarkById[BackupPaths.normalizeIdForComparison(id)]
                ?.lastModifiedAt
        )
    }

    fun savedSearchResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt = incomingModifiedAt,
            tombstoneDeletedAt = savedSearchById[BackupPaths.normalizeIdForComparison(id)]
                ?.lastModifiedAt
        )
    }

    fun readingSessionResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            readingSessionById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )
    }

    fun readingFavoriteResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            readingFavoriteById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )
    }

    fun fandomReadWatermarkResolution(
        id: String,
        incomingModifiedAt: Instant?
    ): TombstoneResolution {
        return SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            fandomReadWatermarkById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )
    }

    fun followedTagResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution =
        SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            followedTagById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )

    /** iOS `hasTagAliasTombstones`. */
    val hasTagAliasTombstones: Boolean get() = tagAliasById.isNotEmpty()

    fun tagAliasResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution =
        SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            tagAliasById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )

    /** DATA-4, iOS `queueSourceResolution`: [id] is [QueueSourceRules.tombstoneId]. */
    fun queueSourceResolution(id: String, incomingModifiedAt: Instant?): TombstoneResolution =
        SyncMerge.tombstoneResolution(
            incomingModifiedAt,
            queueSourceById[BackupPaths.normalizeIdForComparison(id)]?.lastModifiedAt
        )

    private fun canonicalSourceUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        return WorkTags.canonicalAO3WorkURL(trimmed) ?: trimmed.lowercase()
    }

    private fun <K> indexNewest(
        map: MutableMap<K, SyncTombstone>,
        key: K,
        tombstone: SyncTombstone,
        permanentWinsTie: Boolean = false
    ) {
        val existing = map[key]
        if (existing != null) {
            val replaces = if (permanentWinsTie) {
                TombstoneAdoption.replaces(tombstone, existing)
            } else {
                tombstone.lastModifiedAt.isAfter(existing.lastModifiedAt)
            }
            if (!replaces) return
        }
        map[key] = tombstone
    }

    private companion object {
        const val WORK_PERMANENTLY_DELETED = "workPermanentlyDeleted"
        const val COLLECTION_PERMANENTLY_DELETED = "collectionPermanentlyDeleted"
        const val QUEUE_PERMANENTLY_DELETED = "queuePermanentlyDeleted"
        /** iOS: a tombstone up to 120 seconds after the copy's clock is the move to Recently Deleted. */
        val RECENTLY_DELETED_GRACE: java.time.Duration = java.time.Duration.ofSeconds(120)
    }
}

/**
 * iOS `KudosBackupService.mayReplaceEPUB`: whether a restore may overwrite a local work's EPUB
 * with an archived one. A new record has nothing to lose and a work with no file can always be
 * filled in. A preserved work that still has its file is never replaced: preservation is the
 * promise that this exact copy is kept, often of a work that no longer exists upstream.
 * Otherwise only a newer archive replaces it.
 */
internal fun mayReplaceEpub(
    hasLocalFile: Boolean,
    isPreserved: Boolean,
    isNewRecord: Boolean,
    incomingIsNewer: Boolean
): Boolean = isNewRecord || !hasLocalFile || (!isPreserved && incomingIsNewer)

/** Shared merge/install policy, including iOS File Merge's add-only overlap rule. */
internal fun mayRestoreEpub(
    local: SavedWork?,
    hasLocalFile: Boolean,
    mode: BackupImportMode,
    incomingModifiedAt: Instant?
): Boolean = if (mode == BackupImportMode.MERGE && local != null && !local.isDeleted) {
    !hasLocalFile
} else {
    mayReplaceEpub(
        hasLocalFile = hasLocalFile,
        isPreserved = local?.epubPreservationStatusRaw == "preserved",
        isNewRecord = local == null || mode == BackupImportMode.REPLACE_LIBRARY,
        incomingIsNewer = local != null && SyncMerge.shouldApplyIncoming(
            local.effectiveLastModifiedAt, incomingModifiedAt
        )
    )
}

/**
 * iOS `WorkTags.ao3WorkID(from:)`: the path component after `works`, read as a whole integer.
 * Stricter than [WorkTags.ao3WorkIdFromUrl] (`/works/12abc` is no id here), as iOS is.
 */
internal fun iosAo3WorkIdFromUrl(urlString: String): Int? {
    val path = runCatching { java.net.URI(urlString.trim()).path }.getOrNull() ?: return null
    val parts = path.split('/').filter { it.isNotEmpty() }
    val index = parts.indexOf("works")
    if (index < 0 || index + 1 >= parts.size) return null
    return parts[index + 1].toIntOrNull()
}

/** iOS `KudosBackupService.mergedText`: blank incoming text never overwrites; otherwise a winning record or an empty local value takes it. */
internal fun iosMergedText(current: String, incoming: String, incomingWins: Boolean): String {
    if (incoming.isBlank()) return current
    return if (current.isEmpty() || incomingWins) incoming else current
}

/** iOS `KudosBackupService.mergedPositive`: a zero or negative incoming count is no value. */
internal fun iosMergedPositive(current: Int, incoming: Int, incomingWins: Boolean): Int {
    if (incoming <= 0) return current
    return if (current == 0 || incomingWins) incoming else current
}

/** [iosMergedPositive] for Android's optional counters, where `null` is iOS's `0`. */
internal fun iosMergedPositive(current: Int?, incoming: Int?, incomingWins: Boolean): Int? {
    if (incoming == null || incoming <= 0) return current
    return if (current == null || current == 0 || incomingWins) incoming else current
}
