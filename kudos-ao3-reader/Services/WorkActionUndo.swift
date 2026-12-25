import Foundation
import SwiftData

/// Value snapshot of a `ReadingQueueMembership` taken right before removal so
/// Undo restores exact queue membership, position, note, state, and origin.
struct QueueMembershipUndoSnapshot: Equatable, Sendable {
    let membershipID: UUID
    let queueID: UUID
    let workID: UUID
    let queuedAt: Date
    let sortOrderInQueue: Int
    let note: String
    let stateRaw: String
    let stateWasRecorded: Bool
    let originKindRaw: String?
    let originSearchID: UUID?
    let originLabel: String?

    init?(_ membership: ReadingQueueMembership) {
        guard let queue = membership.queue, let work = membership.work else { return nil }
        membershipID = membership.id
        queueID = queue.id
        workID = work.id
        queuedAt = membership.queuedAt
        sortOrderInQueue = membership.sortOrderInQueue
        note = membership.note
        stateRaw = membership.stateRaw
        stateWasRecorded = membership.stateWasRecorded
        originKindRaw = membership.originKindRaw
        originSearchID = membership.originSearchID
        originLabel = membership.originLabel
    }
}

/// Captures exactly what a queue removal or soft delete changed so Undo reverses
/// only those mutations (without touching intervening unrelated edits).
enum WorkUndoRecord: Equatable, Sendable {
    struct PriorPreservation: Equatable, Sendable {
        let statusRaw: String
        let preservedAt: Date?
    }

    struct QueueRemoval: Equatable, Sendable {
        let memberships: [QueueMembershipUndoSnapshot]
        /// Works that transitioned from live to Recently Deleted during this removal
        /// (queue-only works). Works already in Recently Deleted are never listed.
        let softDeletedWorkIDs: [UUID]
        let priorPreservation: [UUID: PriorPreservation]
    }

    case queueRemoval(QueueRemoval)
    case softDelete(workIDs: [UUID])
}

/// Result of an undoable work removal or soft delete, ready to hand to `ActionToastCenter`.
struct WorkUndoOutcome: Equatable, Sendable {
    let message: String
    let record: WorkUndoRecord
}

/// Performs queue removals and work soft deletes while capturing a `WorkUndoRecord`,
/// and reverses them through the existing restore and membership paths.
@MainActor
enum WorkActionUndo {
    // MARK: - Perform + capture

    @discardableResult
    static func removeFromQueue(
        _ work: SavedWork,
        from queue: ReadingQueue,
        deleteIfQueueOnly: Bool = false,
        in context: ModelContext
    ) -> WorkUndoOutcome? {
        removeFromQueue([work], from: queue, deleteIfQueueOnly: deleteIfQueueOnly, in: context)
    }

    @discardableResult
    static func removeFromQueue(
        _ works: [SavedWork],
        from queue: ReadingQueue,
        deleteIfQueueOnly: Bool = false,
        in context: ModelContext
    ) -> WorkUndoOutcome? {
        guard queue.kind != .smart, !works.isEmpty else { return nil }
        var seenWorkIDs = Set<UUID>()
        let uniqueWorks = works.filter { seenWorkIDs.insert($0.id).inserted }

        var snapshots: [QueueMembershipUndoSnapshot] = []
        var affectedWorks: [SavedWork] = []
        var wasPendingDeletion: [UUID: Bool] = [:]
        var priorPreservation: [UUID: WorkUndoRecord.PriorPreservation] = [:]

        for work in uniqueWorks {
            let matches = work.queueMemberships.filter { $0.queue?.id == queue.id && !$0.isPendingDeletion }
            guard !matches.isEmpty else { continue }
            affectedWorks.append(work)
            wasPendingDeletion[work.id] = work.isPendingDeletion
            priorPreservation[work.id] = .init(
                statusRaw: work.epubPreservationStatusRaw,
                preservedAt: work.preservedAt
            )
            snapshots.append(contentsOf: matches.compactMap(QueueMembershipUndoSnapshot.init))
        }
        guard !snapshots.isEmpty else { return nil }

        if deleteIfQueueOnly {
            for work in affectedWorks {
                ReadingQueueService.removeFromQueueAndDeleteIfQueueOnly(work, from: queue, in: context)
            }
        } else if affectedWorks.count == 1, let only = affectedWorks.first {
            ReadingQueueService.removeFromQueue(only, from: queue, in: context)
        } else {
            ReadingQueueService.removeFromQueue(affectedWorks, from: queue, in: context)
        }

        let softDeletedWorks = affectedWorks.filter { work in
            wasPendingDeletion[work.id] == false && work.isPendingDeletion
        }
        let message = queueRemovalMessage(
            queueNames: [queue.displayName],
            removedWorkCount: affectedWorks.count,
            softDeletedWorks: softDeletedWorks
        )
        let record = WorkUndoRecord.queueRemoval(.init(
            memberships: snapshots,
            softDeletedWorkIDs: softDeletedWorks.map(\.id),
            priorPreservation: priorPreservation
        ))
        return WorkUndoOutcome(message: message, record: record)
    }

    @discardableResult
    static func removeFromAllQueues(
        _ work: SavedWork,
        deleteIfQueueOnly: Bool = false,
        in context: ModelContext
    ) -> WorkUndoOutcome? {
        let activeMatches = work.queueMemberships.filter { membership in
            guard let queue = membership.queue, queue.kind != .smart else { return false }
            return !membership.isPendingDeletion
        }
        let snapshots = activeMatches.compactMap(QueueMembershipUndoSnapshot.init)
        guard !snapshots.isEmpty else { return nil }

        var seenQueueIDs = Set<UUID>()
        var queueNames: [String] = []
        for membership in activeMatches {
            if let queue = membership.queue, seenQueueIDs.insert(queue.id).inserted {
                queueNames.append(queue.displayName)
            }
        }
        let wasPending = work.isPendingDeletion
        let priorPreservation: [UUID: WorkUndoRecord.PriorPreservation] = [
            work.id: .init(statusRaw: work.epubPreservationStatusRaw, preservedAt: work.preservedAt)
        ]

        if deleteIfQueueOnly {
            ReadingQueueService.removeFromAllQueuesAndDeleteIfQueueOnly(work, in: context)
        } else {
            ReadingQueueService.removeFromAllQueues(work, in: context)
        }

        let softDeletedWorks = (!wasPending && work.isPendingDeletion) ? [work] : []
        let message = queueRemovalMessage(
            queueNames: queueNames,
            removedWorkCount: 1,
            softDeletedWorks: softDeletedWorks
        )
        let record = WorkUndoRecord.queueRemoval(.init(
            memberships: snapshots,
            softDeletedWorkIDs: softDeletedWorks.map(\.id),
            priorPreservation: priorPreservation
        ))
        return WorkUndoOutcome(message: message, record: record)
    }

    @discardableResult
    static func softDelete(_ work: SavedWork, in context: ModelContext) -> WorkUndoOutcome? {
        softDelete([work], in: context)
    }

    @discardableResult
    static func softDelete(_ works: [SavedWork], in context: ModelContext) -> WorkUndoOutcome? {
        var seen = Set<UUID>()
        let targets = works.filter { !$0.isPendingDeletion && seen.insert($0.id).inserted }
        guard !targets.isEmpty else { return nil }
        for work in targets {
            PreservedWorkService.softDelete(work, in: context)
        }
        return WorkUndoOutcome(
            message: softDeleteMessage(count: targets.count),
            record: .softDelete(workIDs: targets.map(\.id))
        )
    }

    // MARK: - Undo

    /// Restores what `record` changed. Returns `true` when at least one change was
    /// reversed and persisted.
    @discardableResult
    static func undo(_ record: WorkUndoRecord, in context: ModelContext) -> Bool {
        switch record {
        case let .softDelete(workIDs):
            return undoSoftDelete(workIDs: workIDs, in: context)
        case let .queueRemoval(removal):
            return undoQueueRemoval(removal, in: context)
        }
    }

    private static func undoSoftDelete(workIDs: [UUID], in context: ModelContext) -> Bool {
        var restoredAny = false
        for workID in workIDs {
            guard let work = fetchWork(id: workID, in: context),
                  work.modelContext != nil,
                  work.isPendingDeletion else { continue }
            PreservedWorkService.restore(work, in: context, save: false)
            restoredAny = true
        }
        guard restoredAny else { return false }
        let saved = context.saveBestEffort(reason: "Undoing work deletion failed")
        if saved { FolderSyncService.markDirty() }
        return saved
    }

    private static func undoQueueRemoval(_ removal: WorkUndoRecord.QueueRemoval, in context: ModelContext) -> Bool {
        var changed = false

        for workID in removal.softDeletedWorkIDs {
            guard let work = fetchWork(id: workID, in: context),
                  work.modelContext != nil,
                  work.isPendingDeletion else { continue }
            PreservedWorkService.restore(work, in: context, save: false)
            changed = true
        }

        let now = Date()
        for snap in removal.memberships {
            guard let work = fetchWork(id: snap.workID, in: context),
                  let queue = fetchQueue(id: snap.queueID, in: context),
                  work.modelContext != nil,
                  queue.modelContext != nil,
                  queue.kind != .smart,
                  !queue.isPendingDeletion,
                  !work.isPendingDeletion else { continue }
            // Never duplicate if the work rejoined the queue in the meantime.
            guard !work.queueMemberships.contains(where: { $0.queue?.id == queue.id && !$0.isPendingDeletion }) else {
                continue
            }

            let membership = ReadingQueueMembership(
                id: snap.membershipID,
                queue: queue,
                work: work,
                queuedAt: snap.queuedAt,
                sortOrderInQueue: snap.sortOrderInQueue,
                note: snap.note
            )
            // Write stored state directly so `stateWasRecorded` stays exact rather
            // than getting forced to true by the `state` setter.
            membership.stateRaw = snap.stateRaw
            membership.stateWasRecorded = snap.stateWasRecorded
            membership.originKindRaw = snap.originKindRaw
            membership.originSearchID = snap.originSearchID
            membership.originLabel = snap.originLabel

            context.insert(membership)
            queue.memberships.append(membership)
            work.queueMemberships.append(membership)
            PreservedWorkService.retractTombstone(
                recordID: snap.membershipID,
                type: .readingQueueMembership,
                in: context
            )
            queue.markMembershipChanged(now)
            membership.markModified(now)
            work.markModified(now)
            work.isQueuedForLater = true
            ReadingQueueService.normalize(work)
            if let prior = removal.priorPreservation[work.id],
               work.epubPreservationStatusRaw == prior.statusRaw {
                work.preservedAt = prior.preservedAt
            }
            changed = true
        }

        guard changed else { return false }
        let saved = context.saveBestEffort(reason: "Undoing queue removal failed")
        if saved { FolderSyncService.markDirty() }
        return saved
    }

    // MARK: - Copy

    static func queueRemovalMessage(
        queueNames: [String],
        removedWorkCount: Int,
        softDeletedWorks: [SavedWork]
    ) -> String {
        let target: String = if queueNames.count == 1, let only = queueNames.first {
            only
        } else {
            "\(queueNames.count) queues"
        }
        let prefix = removedWorkCount == 1
            ? "Removed from \(target)."
            : "Removed \(removedWorkCount) works from \(target)."
        guard !softDeletedWorks.isEmpty else { return prefix }
        if softDeletedWorks.count == 1, let only = softDeletedWorks.first {
            return only.hasLocalCopy
                ? "\(prefix) The offline copy is in Recently Deleted."
                : "\(prefix) Moved to Recently Deleted."
        }
        return "\(prefix) \(softDeletedWorks.count) moved to Recently Deleted."
    }

    static func softDeleteMessage(count: Int) -> String {
        count == 1 ? "Moved to Recently Deleted." : "Moved \(count) works to Recently Deleted."
    }

    // MARK: - Fetch helpers

    private static func fetchWork(id: UUID, in context: ModelContext) -> SavedWork? {
        let targetID = id
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == targetID })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    private static func fetchQueue(id: UUID, in context: ModelContext) -> ReadingQueue? {
        let targetID = id
        var descriptor = FetchDescriptor<ReadingQueue>(predicate: #Predicate { $0.id == targetID })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }
}
