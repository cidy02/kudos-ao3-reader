import Foundation
import OSLog
import SwiftData

nonisolated enum PersistenceMigrationState: String, Codable, CaseIterable {
    case notStarted
    case inProgress
    case metadataMigrated
    case assetsQueuedOrMigrated
    case completed
    case failedRecoverable

    var title: String {
        switch self {
        case .notStarted: "Not Started"
        case .inProgress: "Preparing"
        case .metadataMigrated: "Metadata Ready"
        case .assetsQueuedOrMigrated: "Assets Checked"
        case .completed: "Ready"
        case .failedRecoverable: "Needs Retry"
        }
    }
}

struct PersistenceStatusSnapshot: Equatable {
    var migrationState: PersistenceMigrationState
    var lastMigrationAttempt: Date?
    var lastError: String

    var detail: String {
        if !lastError.isEmpty { return lastError }
        switch migrationState {
        case .completed:
            return "Local metadata is ready for folder sync."
        case .failedRecoverable:
            return "The local sync-prep migration can be retried safely."
        default:
            return "Preparing local metadata for folder sync."
        }
    }
}

enum PersistenceStatusStore {
    static let migrationStateKey = "persistenceMigrationState"
    static let lastMigrationAttemptKey = "persistenceMigrationLastAttempt"
    static let lastMigrationErrorKey = "persistenceMigrationLastError"

    static func snapshot(defaults: UserDefaults = .standard) -> PersistenceStatusSnapshot {
        let raw = defaults.string(forKey: migrationStateKey) ?? PersistenceMigrationState.notStarted.rawValue
        return PersistenceStatusSnapshot(
            migrationState: PersistenceMigrationState(rawValue: raw) ?? .notStarted,
            lastMigrationAttempt: defaults.object(forKey: lastMigrationAttemptKey) as? Date,
            lastError: defaults.string(forKey: lastMigrationErrorKey) ?? ""
        )
    }

    static func setState(
        _ state: PersistenceMigrationState,
        defaults: UserDefaults = .standard,
        error: String = ""
    ) {
        defaults.set(state.rawValue, forKey: migrationStateKey)
        defaults.set(Date(), forKey: lastMigrationAttemptKey)
        defaults.set(error, forKey: lastMigrationErrorKey)
    }
}

nonisolated enum PersistenceOperationKind: String, Equatable {
    case migration
    case backupImport
    case folderSync

    var title: String {
        switch self {
        case .migration: "metadata preparation"
        case .backupImport: "backup import"
        case .folderSync: "folder sync"
        }
    }
}

@MainActor
enum PersistenceOperationGate {
    private static var activeOperation: PersistenceOperationKind?

    static var active: PersistenceOperationKind? {
        activeOperation
    }

    static func begin(_ operation: PersistenceOperationKind) -> Bool {
        guard activeOperation == nil else { return false }
        activeOperation = operation
        return true
    }

    static func end(_ operation: PersistenceOperationKind) {
        if activeOperation == operation {
            activeOperation = nil
        }
    }
}

enum PersistenceDevice {
    private static let deviceIDKey = "persistenceSyncDeviceID"

    static func currentID(defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: deviceIDKey), !id.isEmpty {
            return id
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: deviceIDKey)
        return id
    }
}

@MainActor
enum PersistenceMigrationService {
    /// Yield to the run loop every N records so a large library doesn't freeze the UI
    /// for the whole migration and a caller's loading indicator gets a chance to render.
    private static let yieldInterval = 50

    /// How many books get their content identity computed per reconcile pass.
    ///
    /// `epubDigest` is filled in when a book is written, so a library that
    /// predates the field has none — and sync then falls back to comparing
    /// byte counts for those, which is the weaker check that let an
    /// equal-sized correction go unnoticed. Hashing a whole library at once
    /// would stall a launch, so a bounded number converge per pass and the
    /// rest follow on later ones.
    private static let digestBackfillPerPass = 100

    @discardableResult
    static func runIfNeeded(
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) async -> PersistenceMigrationState {
        // Independent of the SwiftData prep flag: first Phase 2 launch re-signs
        // local unsigned tombstones even when metadata migration already completed.
        TombstoneSigning.resignLocalUnsignedIfNeeded(in: context, defaults: defaults)
        // Runs whatever the migration state says, and before the guard below.
        // `epubDigest` arrived after migration did: every installation upgrading
        // into it is already `.completed`, so a backfill living inside the
        // migration would never run on a single existing library — the only
        // libraries that have anything to hash. It also caps each pass, so a
        // large library needs several launches to finish, which a one-shot
        // migration cannot give it.
        // Safe: UserDefaults is documented thread-safe; Foundation just does not mark it Sendable.
        nonisolated(unsafe) let backfillDefaults = defaults
        do {
            try await ReadingSessionSnapshotBackfill(modelContainer: context.container).run(defaults: backfillDefaults)
        } catch {
            // Retry on the next launch; never mark an incomplete pass done.
        }
        try? await SavedWorkChapterWordCountBackfill(modelContainer: context.container).run()
        await backfillEPUBDigests(in: context)
        let current = PersistenceStatusStore.snapshot(defaults: defaults).migrationState
        if current == .completed {
            await backfillCoverRecipes(in: context, defaults: defaults)
            return current
        }
        let result = await run(in: context, defaults: defaults)
        if result == .completed { await backfillCoverRecipes(in: context, defaults: defaults) }
        return result
    }

    static func backfillCoverRecipes(in context: ModelContext, defaults _: UserDefaults = .standard) async {
        guard PersistenceOperationGate.begin(.migration) else { return }
        defer { PersistenceOperationGate.end(.migration) }
        do {
            let descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.coverRecipeJSON == nil })
            var processed = 0
            var changed = false
            for work in try context.fetch(descriptor) {
                guard work.modelContext != nil, work.coverRecipeJSON == nil else { continue }
                work.pinCover(salt: 0, automatic: true)
                changed = true
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
            }
            if changed { try context.save() }
        } catch {
            Log.library.error("Cover recipe backfill failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Gives content identities to books that have none, a bounded number per
    /// launch, repeating on later launches until nothing is left. Needs no
    /// completion flag: once every EPUB is hashed the fetch below returns
    /// nothing and this costs one query.
    static func backfillEPUBDigests(in context: ModelContext) async {
        var descriptor = FetchDescriptor<SavedWork>(
            predicate: #Predicate { $0.hasEPUB && $0.epubDigest == "" }
        )
        descriptor.fetchLimit = digestBackfillPerPass
        guard let works = try? context.fetch(descriptor), !works.isEmpty else { return }
        var changed = false
        for work in works {
            guard work.modelContext != nil else { continue }
            let fileURL = work.fileURL
            // Off the main actor: this reads whole EPUBs while the reader is
            // looking at the app.
            let digest = await Task.detached(priority: .utility) {
                Storage.fileDigest(at: fileURL)
            }.value
            // `isEmpty` re-checked for the same reason as in `reconcileAssets`:
            // a write that landed during the hash knows better than this does.
            if let digest, work.epubDigest.isEmpty {
                work.epubDigest = digest
                changed = true
            }
        }
        if changed {
            context.saveBestEffort(reason: "Saving backfilled EPUB digests failed")
        }
    }

    @discardableResult
    static func run(
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) async -> PersistenceMigrationState {
        guard PersistenceOperationGate.begin(.migration) else {
            return PersistenceStatusStore.snapshot(defaults: defaults).migrationState
        }
        defer { PersistenceOperationGate.end(.migration) }
        do {
            TombstoneSigning.resignLocalUnsignedIfNeeded(in: context, defaults: defaults)
            PersistenceStatusStore.setState(.inProgress, defaults: defaults)
            try await migrateMetadata(in: context, stage: "metadata migration")
            PersistenceStatusStore.setState(.metadataMigrated, defaults: defaults)
            try await reconcileAssets(in: context, stage: "asset reconciliation")
            PersistenceStatusStore.setState(.assetsQueuedOrMigrated, defaults: defaults)
            try context.save()
            PersistenceStatusStore.setState(.completed, defaults: defaults)
            return .completed
        } catch let error as MigrationStageError {
            PersistenceStatusStore.setState(.failedRecoverable, defaults: defaults, error: error.message)
            let stage = error.stage
            let message = error.message
            Log.library.error("Persistence migration failed (\(stage, privacy: .public)): \(message, privacy: .public)")
            return .failedRecoverable
        } catch {
            let message = error.localizedDescription
            PersistenceStatusStore.setState(.failedRecoverable, defaults: defaults, error: message)
            Log.library.error("Persistence migration failed while saving: \(message, privacy: .public)")
            return .failedRecoverable
        }
    }

    private struct MigrationStageError: Error {
        let stage: String
        let message: String
    }

    // Migration touches every sync-ready model type in one idempotent pass.
    // swiftlint:disable:next cyclomatic_complexity
    private static func migrateMetadata(in context: ModelContext, stage: String) async throws {
        let now = Date()
        do {
            var processed = 0
            for work in try context.fetch(FetchDescriptor<SavedWork>()) {
                // The fetched array is a snapshot; a record deleted during a yield has
                // no context anymore and must not be touched.
                guard work.modelContext != nil else { continue }
                if work.assetIdentifier.isEmpty {
                    work.assetIdentifier = Storage.defaultEPUBAssetIdentifier(for: work.id)
                }
                if work.ao3WorkID == nil {
                    work.ao3WorkID = WorkTags.ao3WorkID(from: work.sourceURL)
                }
                if work.createdAt > work.dateAdded {
                    work.createdAt = work.dateAdded
                }
                if work.lastModifiedAt < work.createdAt {
                    work.lastModifiedAt = max(work.lastReadDate ?? work.createdAt, work.createdAt)
                }
                // Synced reading evidence only: an HTML place (phone test build) stays
                // on this device and must not start a sync progress clock.
                let hasSyncedProgress = work.lastReadDate != nil || !work.readiumLocator.isEmpty
                    || work.lastSpineIndex > 0 || work.lastScrollFraction > 0
                if hasSyncedProgress, work.progressModifiedAt == nil {
                    work.progressModifiedAt = work.lastReadDate ?? work.lastModifiedAt
                }
                if work.syncStatus == .localOnly {
                    work.syncStatus = .pending
                }
                backfillPermanentDeletionScheduledAt(work)
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
            }

            for collection in try context.fetch(FetchDescriptor<WorkCollection>()) {
                guard collection.modelContext != nil else { continue }
                if collection.createdAt > collection.dateAdded {
                    collection.createdAt = collection.dateAdded
                }
                if collection.lastModifiedAt < collection.createdAt {
                    collection.lastModifiedAt = collection.createdAt
                }
                if collection.syncStatus == .localOnly {
                    collection.syncStatus = .pending
                }
                backfillPermanentDeletionScheduledAt(collection)
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
            }

            for queue in try context.fetch(FetchDescriptor<ReadingQueue>()) {
                guard queue.modelContext != nil else { continue }
                if queue.dateUpdated < queue.dateCreated {
                    queue.dateUpdated = queue.dateCreated
                }
                let newestMembershipChange = queue.memberships
                    .map(\.lastModifiedAt)
                    .max()
                let membershipChangedAt = max(
                    queue.lastMembershipChangedAt,
                    newestMembershipChange ?? queue.dateCreated
                )
                if membershipChangedAt > queue.lastMembershipChangedAt {
                    queue.lastMembershipChangedAt = membershipChangedAt
                }
                if queue.syncStatus == .localOnly {
                    queue.syncStatus = .pending
                }
                backfillPermanentDeletionScheduledAt(queue)
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
            }

            for membership in try context.fetch(FetchDescriptor<ReadingQueueMembership>()) {
                guard membership.modelContext != nil else { continue }
                if membership.lastModifiedAt < membership.queuedAt {
                    membership.lastModifiedAt = membership.queuedAt
                }
                if membership.syncStatus == .localOnly {
                    membership.syncStatus = .pending
                }
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
            }
        } catch {
            throw MigrationStageError(stage: stage, message: error.localizedDescription)
        }

        Log.library.info(
            "Persistence metadata migration checked at \(now.formatted(.iso8601), privacy: .public)"
        )
    }

    /// Backfills `permanentDeletionScheduledAt` for a record only a pre-v7 backup
    /// restore could have left in this state: soft-deleted but with no recovery
    /// deadline set. Never runs for records deleted by the current app, which always
    /// sets both fields together in `PreservedWorkService.softDelete`. Three concrete
    /// overloads rather than one generic function, matching the plain per-type
    /// functions `PreservedWorkService` uses for the same reason.
    private static func backfillPermanentDeletionScheduledAt(_ work: SavedWork) {
        guard work.isPendingDeletion, work.permanentDeletionScheduledAt == nil else { return }
        let deletedAt = work.deletedAt ?? Date()
        work.permanentDeletionScheduledAt = deletedAt.addingTimeInterval(PreservedWorkService.recoveryWindow)
    }

    private static func backfillPermanentDeletionScheduledAt(_ collection: WorkCollection) {
        guard collection.isPendingDeletion, collection.permanentDeletionScheduledAt == nil else { return }
        let deletedAt = collection.deletedAt ?? Date()
        collection.permanentDeletionScheduledAt = deletedAt.addingTimeInterval(PreservedWorkService.recoveryWindow)
    }

    private static func backfillPermanentDeletionScheduledAt(_ queue: ReadingQueue) {
        guard queue.isPendingDeletion, queue.permanentDeletionScheduledAt == nil else { return }
        let deletedAt = queue.deletedAt ?? Date()
        queue.permanentDeletionScheduledAt = deletedAt.addingTimeInterval(PreservedWorkService.recoveryWindow)
    }

    private static func reconcileAssets(in context: ModelContext, stage: String) async throws {
        do {
            var processed = 0
            var backfilled = 0
            for work in try context.fetch(FetchDescriptor<SavedWork>()) {
                processed += 1
                if processed.isMultiple(of: yieldInterval) { await Task.yield() }
                guard work.modelContext != nil, work.hasEPUB else { continue }
                if FileManager.default.fileExists(atPath: work.fileURL.path) {
                    // The book is here and has no content identity yet, so give
                    // it one. Hashed off the main actor: this walks the whole
                    // library and the reader is looking at the app while it does.
                    if work.epubDigest.isEmpty, backfilled < digestBackfillPerPass {
                        let fileURL = work.fileURL
                        let digest = await Task.detached(priority: .utility) {
                            Storage.fileDigest(at: fileURL)
                        }.value
                        // Re-checked after the await: hashing suspends the main
                        // actor, and an import finishing in that window writes
                        // the digest of the bytes it actually installed. This
                        // one describes the file as it was before that.
                        if let digest, work.epubDigest.isEmpty {
                            work.epubDigest = digest
                            backfilled += 1
                        }
                    }
                    continue
                }
                work.hasEPUB = false
                work.syncStatus = .assetsMissing
                if work.epubPreservationStatus == .preserved {
                    work.epubPreservationStatus = .missingFile
                }
                Log.library.notice(
                    "EPUB asset missing for work \(work.id.uuidString, privacy: .public)"
                )
            }
        } catch {
            throw MigrationStageError(stage: stage, message: error.localizedDescription)
        }
    }
}

@MainActor
enum SyncTombstones {
    /// The reason a work's tombstone carries when it is gone for good, not moved to Recently
    /// Deleted (T-541). Restore reads it for one thing only: an archive's Recently Deleted copy
    /// of such a work is not restored. Not part of the signed payload and not written by
    /// Android, so nothing destructive is ever decided on it (Codex's fourth review); a signed
    /// marker on both platforms is T-541b.
    nonisolated static let workPermanentlyDeletedReason = "workPermanentlyDeleted"
    /// The same, for a collection or a reading queue (fifth T-541 review).
    nonisolated static let collectionPermanentlyDeletedReason = "collectionPermanentlyDeleted"
    nonisolated static let queuePermanentlyDeletedReason = "queuePermanentlyDeleted"

    static func isPermanent(_ tombstone: SyncTombstone) -> Bool {
        [workPermanentlyDeletedReason, collectionPermanentlyDeletedReason, queuePermanentlyDeletedReason]
            .contains(tombstone.deletionReason)
    }

    /// The newer tombstone wins; on a tie, "deleted for good" beats "moved to Recently Deleted".
    static func replaces(_ incoming: SyncTombstone, _ existing: SyncTombstone) -> Bool {
        incoming.lastModifiedAt > existing.lastModifiedAt
            || (incoming.lastModifiedAt == existing.lastModifiedAt && isPermanent(incoming) && !isPermanent(existing))
    }

    static func recordDeletion(of work: SavedWork, in context: ModelContext, permanently: Bool = false) {
        insertSigned(
            SyncTombstone(
                recordID: work.id,
                recordType: .savedWork,
                sourceURL: WorkTags.canonicalAO3WorkURL(from: work.sourceURL) ?? work.sourceURL,
                ao3WorkID: work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL),
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: permanently ? workPermanentlyDeletedReason : "workDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of collection: WorkCollection, in context: ModelContext, permanently: Bool = false) {
        insertSigned(
            SyncTombstone(
                recordID: collection.id,
                recordType: .workCollection,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: permanently ? collectionPermanentlyDeletedReason : "collectionDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of queue: ReadingQueue, in context: ModelContext, permanently: Bool = false) {
        insertSigned(
            SyncTombstone(
                recordID: queue.id,
                recordType: .readingQueue,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: permanently ? queuePermanentlyDeletedReason : "queueDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of membership: ReadingQueueMembership, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: membership.id,
                recordType: .readingQueueMembership,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "queueMembershipRemoved"
            ),
            in: context
        )
    }

    static func recordDeletion(
        of annotation: ReadingAnnotation, in context: ModelContext, reason: String = "workDeleted"
    ) {
        insertSigned(
            SyncTombstone(
                recordID: annotation.id,
                recordType: .readingAnnotation,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: reason
            ),
            in: context
        )
    }

    static func recordDeletion(of bookmark: Bookmark, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: bookmark.id,
                recordType: .bookmark,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "bookmarkDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of savedSearch: SavedSearch, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: savedSearch.id,
                recordType: .savedSearch,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "savedSearchDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of session: ReadingSession, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: session.id,
                recordType: .readingSession,
                sourceURL: session.sourceURL,
                ao3WorkID: session.ao3WorkID,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "readingSessionDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of favorite: ReadingFavorite, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: favorite.id,
                recordType: .readingFavorite,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "readingFavoriteDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of watermark: FandomReadWatermark, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: watermark.id,
                recordType: .fandomReadWatermark,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "fandomReadWatermarkDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of followedTag: FollowedTag, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: followedTag.id,
                recordType: .followedTag,
                sourceURL: followedTag.tagURLString ?? "",
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "followedTagDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of source: QueueSavedSearchLink, in queue: ReadingQueue, context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: QueueSourceDraft.tombstoneID(queue: queue, dedupKey: source.dedupKey),
                recordType: .queueSource,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "queueSourceDeleted"
            ),
            in: context
        )
    }

    static func recordDeletion(of tagAlias: TagAlias, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: tagAlias.id,
                recordType: .tagAlias,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "tagAliasDeleted"
            ),
            in: context
        )
    }

    /// Records that `work` was explicitly removed from `collection`, so a stale sync
    /// file (an older manifest that still lists this work in the collection) can't
    /// silently re-add it on the next merge — the same class of bug tombstones already
    /// prevent for deleted works/queues/queue memberships.
    static func recordCollectionMembershipRemoval(
        work: SavedWork,
        collection: WorkCollection,
        in context: ModelContext
    ) {
        insertSigned(
            SyncTombstone(
                recordID: SyncTombstone.collectionMembershipID(collectionID: collection.id, workID: work.id),
                recordType: .workCollectionMembership,
                createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(),
                deletionReason: "collectionMembershipRemoved"
            ),
            in: context
        )
    }

    static func recordInsightsDeletion(id: UUID, type: SyncTombstoneRecordType, in context: ModelContext) {
        insertSigned(
            SyncTombstone(
                recordID: id, recordType: type, createdAt: TombstoneSigning.now(),
                deletedOnDeviceID: PersistenceDevice.currentID(), deletionReason: "insightsEventDeleted"
            ),
            in: context
        )
    }

    private static func insertSigned(_ tombstone: SyncTombstone, in context: ModelContext) {
        context.insert(tombstone)
        TombstoneSigning.sign(tombstone)
    }
}

nonisolated enum SyncMerge {
    enum TombstoneResolution: Equatable {
        case noTombstone
        case suppressStaleData
        case reviveNewerData
        case preserveAmbiguous
    }

    struct ProgressSnapshot: Equatable {
        var lastSpineIndex: Int
        var lastScrollFraction: Double
        /// nil means the source carried no position at all — an older backup,
        /// or one written on macOS, where this used to be serialized as absent.
        /// An empty string is a different thing: an explicit "no position".
        /// Only the latter may clear a locator the reader already has.
        var readiumLocator: String?
        var lastReadDate: Date?
        var modifiedAt: Date?
        /// The macOS reader's card percent. Like the locator, absent (nil) is not a
        /// reset; `.some(nil)` — a snapshot that carried the key as null — clears it.
        var legacyReaderProgress: Double??
        /// Digest of the EPUB bytes on the exporting device when the snapshot was made.
        var epubDigest: String?
    }

    /// A queue's or collection's chosen colour: `hue`, plus `hex` when it was
    /// picked exactly with "+". The hue keeps its rule — it only ever fills a
    /// colour in, never clears one, because an archive written before `hue`
    /// existed (or by Android, which does not write it) carries nil. The hex
    /// travels with the hue that wins, with one exception: an archive that
    /// carries the same hue but no hex was written by a build that does not
    /// know `colorHex` and dropped it on the way through, so the local exact
    /// colour is kept rather than flattened to a hue.
    static func chosenColor(
        local: (hue: Double?, hex: String?),
        incoming: (hue: Double?, hex: String?),
        incomingWins: Bool
    ) -> (hue: Double?, hex: String?) {
        guard let incomingHue = incoming.hue, incomingWins || local.hue == nil else { return local }
        if incoming.hex == nil, local.hex != nil, let localHue = local.hue, abs(localHue - incomingHue) < 0.01 {
            return local
        }
        return (incomingHue, incoming.hex)
    }

    static func shouldApplyIncoming(localModifiedAt: Date?, incomingModifiedAt: Date?) -> Bool {
        guard let incomingModifiedAt else { return false }
        guard let localModifiedAt else { return true }
        return incomingModifiedAt >= localModifiedAt
    }

    static func shouldApplyIncomingProgress(
        localModifiedAt: Date?,
        incomingModifiedAt: Date?,
        localEPUBDigest: String = "",
        incomingEPUBDigest: String? = nil
    ) -> Bool {
        guard let incomingModifiedAt else { return false }
        guard let localModifiedAt else { return true }
        if incomingModifiedAt == localModifiedAt,
           let incomingEPUBDigest,
           !localEPUBDigest.isEmpty,
           !incomingEPUBDigest.isEmpty,
           localEPUBDigest != incomingEPUBDigest {
            return false
        }
        return incomingModifiedAt >= localModifiedAt
    }

    // Deliberately does NOT take a "restore/import/export wall-clock time" parameter:
    // when a backup file was written or imported has no bearing on whether the
    // queue's own content changed, and folding it in here previously let a
    // content-stale backup revive an explicitly-deleted queue just because the file
    // itself happened to be newer than the tombstone.
    static func effectiveQueueModifiedAt(
        queueUpdatedAt: Date?,
        lastMembershipChangedAt: Date?,
        membershipModifiedAts: [Date]
    ) -> Date? {
        ([queueUpdatedAt, lastMembershipChangedAt].compactMap { $0 }
            + membershipModifiedAts).max()
    }

    @MainActor
    static func effectiveQueueModifiedAt(_ queue: ReadingQueue) -> Date {
        effectiveQueueModifiedAt(
            queueUpdatedAt: queue.dateUpdated,
            lastMembershipChangedAt: queue.lastMembershipChangedAt,
            membershipModifiedAts: queue.memberships.map(\.lastModifiedAt)
        ) ?? queue.dateUpdated
    }

    static func tombstoneResolution(
        incomingModifiedAt: Date?,
        tombstoneDeletedAt: Date?
    ) -> TombstoneResolution {
        guard let tombstoneDeletedAt else { return .noTombstone }
        guard let incomingModifiedAt else { return .preserveAmbiguous }
        return incomingModifiedAt > tombstoneDeletedAt ? .reviveNewerData : .suppressStaleData
    }

    /// `force` is Replace's snapshot semantics: the file wins even when this
    /// device read further since. Without it a Replace kept the newer local
    /// position, which made Replace neither a snapshot nor a merge.
    ///
    /// It deliberately does NOT override the two other guards. An incoming
    /// snapshot carrying no progress at all still leaves local progress alone,
    /// and a nil locator still means "this archive carried no position" rather
    /// than "reset it" — that distinction is what stopped a backup written on
    /// macOS wiping every reading position.
    @MainActor
    static func applyProgress(
        _ incoming: ProgressSnapshot, to work: SavedWork, force: Bool = false
    ) {
        let localModifiedAt = work.progressModifiedAt ?? work.lastReadDate
        let incomingModifiedAt = incoming.modifiedAt ?? incoming.lastReadDate
        let incomingHasProgress = incoming.lastReadDate != nil
            || incoming.lastSpineIndex > 0
            || incoming.lastScrollFraction > 0
            || !(incoming.readiumLocator ?? "").isEmpty
        guard incomingHasProgress else { return }
        if !force, work.hasStartedReading {
            guard shouldApplyIncomingProgress(
                localModifiedAt: localModifiedAt,
                incomingModifiedAt: incomingModifiedAt,
                localEPUBDigest: work.epubDigest,
                incomingEPUBDigest: incoming.epubDigest
            ) else { return }
        }

        work.lastSpineIndex = incoming.lastSpineIndex
        work.lastScrollFraction = incoming.lastScrollFraction
        // Absent is not a reset. A snapshot that never carried a locator must
        // not wipe the precise position this device already has — that is how a
        // backup round-tripped through macOS cost every work its exact page.
        // No local locator (a Mac-only read) compares against the Mac percent,
        // so another device reading on still moves the card.
        let localProgression = work.readiumProgress ?? work.legacyReaderProgress
        if let locator = incoming.readiumLocator {
            work.readiumLocator = locator
        }
        if let percent = incoming.legacyReaderProgress {
            work.legacyReaderProgress = percent
        } else if Self.keylessLocatorMoved(incoming.readiumLocator, from: localProgression)
            || Self.isClearedPlace(incoming) {
            // No Mac-percent key. A locator that actually moved — an older
            // build or Android that read on — must not leave the card on the
            // stale percent. An unmoved locator still keeps it.
            work.legacyReaderProgress = nil
        }
        work.lastReadDate = incoming.lastReadDate
        work.progressModifiedAt = incomingModifiedAt
        work.markModified(work.progressModifiedAt ?? Date())
    }

    /// Clear Reading Positions as another app hands it on (Android rewrites the manifest and
    /// drops the percent's key): a locator that is there and empty, at the very start. The
    /// percent goes with the place, or the card would go on showing it.
    private static func isClearedPlace(_ incoming: ProgressSnapshot) -> Bool {
        incoming.readiumLocator == "" && incoming.lastSpineIndex == 0 && incoming.lastScrollFraction == 0
    }

    /// Key absent is not a clear unless the incoming locator's progression
    /// moved by at least the reader's own delta from this device's locator.
    private static func keylessLocatorMoved(_ locator: String?, from local: Double?) -> Bool {
        guard let locator, let local,
              let incoming = SavedWork.totalProgression(in: locator)
        else { return false }
        return abs(incoming - local) >= ReadiumProgressPersistence.minProgressionDelta
    }
}

/// SwiftData work stays on a model actor, off the launch/UI actor. A completion
/// flag is written only after the whole pass saves, so an interrupted pass retries.
@ModelActor
actor ReadingSessionSnapshotBackfill {
    func run(defaults: UserDefaults = .standard) async throws {
        let key = "readingSessionMetadataSnapshotBackfilled"
        guard !defaults.bool(forKey: key) else { return }
        guard await MainActor.run(body: { PersistenceOperationGate.begin(.migration) }) else { return }
        do {
            let works = try modelContext.fetch(FetchDescriptor<SavedWork>())
            let byID = Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var offset = 0
            while true {
                var descriptor = FetchDescriptor<ReadingSession>(sortBy: [SortDescriptor(\.id)])
                descriptor.fetchLimit = 100
                descriptor.fetchOffset = offset
                let sessions = try modelContext.fetch(descriptor)
                guard !sessions.isEmpty else { break }
                for session in sessions where !session.hasMetadataSnapshot {
                    guard let work = byID[session.workID] else { continue }
                    session.snapshot(from: work)
                }
                try modelContext.save()
                offset += sessions.count
            }
            defaults.set(true, forKey: key)
        } catch {
            await MainActor.run { PersistenceOperationGate.end(.migration) }
            throw error
        }
        await MainActor.run { PersistenceOperationGate.end(.migration) }
    }
}

/// Lazily populates `SavedWork.chapterWordCountsJSON` and `wordUnitRaw` from
/// existing local EPUBs (D3) in bounded batches off the main actor. Never calls
/// `markModified()` so derived backfill never triggers Folder Sync uploads.
@ModelActor
actor SavedWorkChapterWordCountBackfill {
    private static let worksPerPass = 50

    func run(limit: Int = worksPerPass) async throws {
        guard await MainActor.run(body: { PersistenceOperationGate.begin(.migration) }) else { return }
        do {
            var descriptor = FetchDescriptor<SavedWork>(
                predicate: #Predicate {
                    $0.hasEPUB && !$0.isPendingDeletion && $0.chapterWordCountsJSON == ""
                },
                sortBy: [SortDescriptor(\.lastReadDate, order: .reverse)]
            )
            descriptor.fetchLimit = limit
            let pending = try modelContext.fetch(descriptor)
            var changed = false
            for work in pending {
                await Task.yield()
                let fileURL = work.fileURL
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                guard let analysis = try? AO3EPUBChapterWordCounter.analyze(
                    epubURL: fileURL,
                    language: work.language
                ) else { continue }
                work.applyChapterWordAnalysis(analysis)
                changed = true
            }
            if changed {
                try modelContext.save()
            }
        } catch {
            await MainActor.run { PersistenceOperationGate.end(.migration) }
            throw error
        }
        await MainActor.run { PersistenceOperationGate.end(.migration) }
    }
}
