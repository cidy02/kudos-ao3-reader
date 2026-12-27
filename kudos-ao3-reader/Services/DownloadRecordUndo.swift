import Foundation
import SwiftData

/// What starting a download did to the library before any copy came: a record made for
/// it, or one brought back from Recently Deleted. When no copy comes, `undo` takes
/// exactly that back, and nothing the reader did to the work meanwhile.
@MainActor
struct DownloadRecordUndo {
    private let isNew: Bool
    private let priorDeletion: (deletedAt: Date?, scheduledAt: Date?)?
    private var baseline: RevivedWorkBaseline?

    /// Call before the record is made or brought back. `existing` is nil for a work the
    /// library doesn't have.
    init(existing: SavedWork?) {
        isNew = existing == nil
        priorDeletion = existing.flatMap {
            $0.isPendingDeletion ? (deletedAt: $0.deletedAt, scheduledAt: $0.permanentDeletionScheduledAt) : nil
        }
    }

    /// True when the download put something in the library that wasn't there before.
    var changedLibrary: Bool { isNew || priorDeletion != nil }

    /// Call once the record is in place, before the download starts: what the reader
    /// changes from here on is theirs to keep.
    mutating func begin(_ work: SavedWork, in context: ModelContext) {
        if priorDeletion != nil { baseline = RevivedWorkBaseline.capture(work, in: context) }
    }

    /// Call when the download ended without a copy. A new record nothing uses is dropped.
    /// One from Recently Deleted goes back there with its own dates, as the swipe's Undo
    /// does it, unless the reader has favorited, queued, tagged or read it since.
    func undo(_ work: SavedWork, in context: ModelContext) {
        guard work.modelContext != nil, !work.isPendingDeletion,
              !WorkReaderPreparation.hasReadableCopy(for: work) else { return }
        if let priorDeletion {
            guard let baseline, !baseline.hasChanges(on: work, in: context) else { return }
            PreservedWorkService.softDelete(
                work,
                priorDates: (
                    priorDeletion.deletedAt,
                    RemoteWorkSelectionController.revivedUndoSchedule(priorDeletion.scheduledAt)
                ),
                in: context
            )
        } else if isNew {
            ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
        }
    }
}
