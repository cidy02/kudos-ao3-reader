import Foundation
import OSLog
import SwiftData

@MainActor
enum InsightsEventStore {
    static func snapshot<Record: InsightsEventRecord>(
        _ type: Record.Type, in context: ModelContext
    ) throws -> [Record.Snapshot]? {
        guard context.container.schema.entitiesByName[Schema.entityName(for: type)] != nil else { return nil }
        return try context.fetch(FetchDescriptor<Record>()).map(\.snapshot)
    }

    static func restore<Record: InsightsEventRecord>(
        _ type: Record.Type, archived: [Record.Snapshot]?, tombstones: [UUID: SyncTombstone],
        mode: BackupImportMode, in context: ModelContext
    ) throws {
        guard context.container.schema.entitiesByName[Schema.entityName(for: type)] != nil,
              archived != nil || !tombstones.isEmpty else { return }

        let replaces = mode == .replaceLibrary && archived != nil
        var rows = Dictionary(
            try context.fetch(FetchDescriptor<Record>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        if !replaces {
            // Remove a suppressed local observation before merging a newer incarnation.
            for (id, row) in rows where isSuppressed(row.snapshot, by: tombstones[id]) {
                context.delete(row)
                rows.removeValue(forKey: id)
            }
        }
        let now = Date()
        var incoming = Set<UUID>()
        for var observation in archived ?? [] where observation.isValid {
            let id = observation.id
            observation.lastModifiedAt = KudosBackupContents.clampedArchiveDate(observation.lastModifiedAt, now: now)
            guard replaces || !isSuppressed(observation, by: tombstones[id]) else { continue }
            incoming.insert(id)
            if replaces, let deleted = tombstones[id]?.lastModifiedAt, observation.lastModifiedAt <= deleted {
                observation.lastModifiedAt = max(now, deleted.addingTimeInterval(0.002))
            }
            if let row = rows[id] {
                let candidate = replaces
                    ? row.snapshot.replacing(with: observation)
                    : row.snapshot.merged(with: observation)
                if candidate != row.snapshot { row.apply(candidate) }
            } else {
                let row = Record(observation)
                rows[id] = row
                context.insert(row)
            }
        }
        for (id, row) in rows where !incoming.contains(id) {
            if replaces {
                SyncTombstones.recordInsightsDeletion(id: id, type: type.tombstoneType, in: context)
                context.delete(row)
            }
        }
    }

    private static func isSuppressed(
        _ snapshot: some InsightsEventSnapshot, by tombstone: SyncTombstone?
    ) -> Bool {
        SyncMerge.tombstoneResolution(
            incomingModifiedAt: snapshot.lastModifiedAt, tombstoneDeletedAt: tombstone?.lastModifiedAt
        ) == .suppressStaleData
    }

    /// Remote snapshots and mail may be useful before the user saves the work.
    static func recordChapters(
        ao3WorkID: Int, workID: UUID? = nil, previous: Int, posted: Int,
        detectedAt: Date, postedDate: Date?, in container: ModelContainer
    ) {
        let observation = ChapterUpdateObservation(
            workID: workID, ao3WorkID: ao3WorkID, previousChapterCount: previous,
            chapterCount: posted, detectedAt: detectedAt,
            postedDate: postedDate.flatMap { $0 <= detectedAt ? $0 : nil },
            lastModifiedAt: detectedAt
        )
        guard observation.isValid else { return }
        recordChapterObservations(in: container) { context in
            try upsertChapter(observation, in: context)
        }
    }

    private static func upsertChapter(_ observation: ChapterUpdateObservation, in context: ModelContext) throws {
        guard observation.isValid else { return }
        let id = observation.id
        var fetch = FetchDescriptor<ChapterUpdateEvent>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        if let row = try context.fetch(fetch).first {
            let prior = row.snapshot
            var merged = prior.merged(with: observation)
            // Checking the same count again isn't a new edit.
            merged.lastModifiedAt = prior.lastModifiedAt
            guard merged != prior else { return }
            merged.lastModifiedAt = max(prior.lastModifiedAt, observation.lastModifiedAt)
            row.apply(merged)
        } else {
            context.insert(ChapterUpdateEvent(observation))
        }
    }

    static func recordAction(
        _ kind: OwnAO3ActionKind, ao3WorkID: Int, username: String?, bookmarkIsPrivate: Bool? = nil,
        at: Date = Date(), observed: Bool = false, in context: ModelContext
    ) {
        guard let account = InsightsEventIdentity.account(username) else { return }
        let observation = OwnAO3ActionObservation(
            ao3WorkID: ao3WorkID, account: account, kindRaw: kind.rawValue,
            bookmarkIsPrivate: bookmarkIsPrivate, lastModifiedAt: at
        )
        guard observation.isValid,
              context.container.schema.entitiesByName[Schema.entityName(for: OwnAO3ActionEvent.self)] != nil
        else { return }
        let id = observation.id
        var fetch = FetchDescriptor<OwnAO3ActionEvent>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        do {
            if let row = try context.fetch(fetch).first {
                let prior = row.snapshot
                if kind == .kudos || (observed && prior.bookmarkIsPrivate == bookmarkIsPrivate) { return }
                let merged = prior.merged(with: observation)
                guard merged != prior else { return }
                row.apply(merged)
            } else {
                context.insert(OwnAO3ActionEvent(observation))
            }
            try context.save()
            FolderSyncService.markDirty()
        } catch {
            // A local Insights failure cannot turn an accepted AO3 write into a retry.
            context.rollback()
            Log.library.error("Could not save an AO3 action observation")
        }
    }

    static func recordScan(
        ao3WorkID: Int, previous: Int?, localPosted: Int?, facts: SubscriptionScanWorkFacts,
        detectedAt: Date, in container: ModelContainer
    ) {
        // First look may use a trustworthy count already held by the library.
        guard let baseline = [previous, localPosted].compactMap({ $0 }).max(),
              let posted = facts.chaptersPosted, posted > baseline else { return }
        recordChapters(
            ao3WorkID: ao3WorkID, previous: baseline, posted: posted, detectedAt: detectedAt,
            postedDate: facts.updatedAt, in: container
        )
    }

    static func recordMail(_ updates: [SubscriptionUpdate], detectedAt: Date, in container: ModelContainer) {
        guard !updates.isEmpty else { return }
        recordChapterObservations(in: container) { context in
            for update in updates {
                guard update.certainty == .confirmed, case let .newChapter(number) = update.change,
                      let id = Int(exactly: update.workID) else { continue }
                let singleChapterCount = update.extraCreations == 0 ? update.chaptersPosted.map(Int.init) : nil
                guard let chapter = number ?? singleChapterCount, chapter > 1 else { continue }
                // The message date isn't AO3's posting date. The first observed time is the fallback.
                let observation = ChapterUpdateObservation(
                    workID: nil, ao3WorkID: id, previousChapterCount: chapter - 1, chapterCount: chapter,
                    detectedAt: detectedAt, postedDate: nil, lastModifiedAt: detectedAt
                )
                try upsertChapter(observation, in: context)
            }
        }
    }

    /// Call after saving the source data. Only the observation is rolled back on failure.
    private static func recordChapterObservations(
        in container: ModelContainer, apply: (ModelContext) throws -> Void
    ) {
        guard container.schema.entitiesByName[Schema.entityName(for: ChapterUpdateEvent.self)] != nil else { return }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            try apply(context)
            guard context.hasChanges else { return }
            if context.commitNow(reason: "Saving a chapter update observation failed") {
                FolderSyncService.markDirty()
            } else {
                context.rollback()
            }
        } catch {
            context.rollback()
            let reason = error.localizedDescription
            Log.library.error("Could not record a chapter update observation: \(reason, privacy: .private)")
        }
    }
}
