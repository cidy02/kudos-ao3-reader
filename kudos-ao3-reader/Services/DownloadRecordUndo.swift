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
        if isNew { Self.noteNew(work.id) }
    }

    // MARK: An app closed in the middle

    private static let newRecordsKey = "downloads.newRecords"
    private static var hasDroppedLeftovers = false

    private static func noteNew(_ id: UUID) {
        let noted = UserDefaults.standard.stringArray(forKey: newRecordsKey) ?? []
        UserDefaults.standard.set(Array((noted + [id.uuidString]).suffix(1_000)), forKey: newRecordsKey)
    }

    /// Records that downloads made before the app was closed, and that got no copy and no
    /// other use since. Once at launch, before anything new is noted.
    static func dropLeftovers(in context: ModelContext, isFirst: Bool = !hasDroppedLeftovers) {
        guard isFirst, AO3HTMLLibraryGate.isEnabled, PersistenceOperationGate.active == nil else { return }
        hasDroppedLeftovers = true
        let ids = (UserDefaults.standard.stringArray(forKey: newRecordsKey) ?? []).compactMap(UUID.init)
        guard !ids.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: newRecordsKey)
        let found = FetchDescriptor<SavedWork>(predicate: #Predicate<SavedWork> { ids.contains($0.id) })
        for work in (try? context.fetch(found)) ?? [] {
            ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
        }
    }

    /// Call when the download ended without a copy. A new record nothing uses is dropped.
    /// One from Recently Deleted goes back there with its own dates, as the swipe's Undo
    /// does it, unless the reader has favorited, queued, tagged or read it since.
    func undo(_ work: SavedWork, in context: ModelContext) {
        guard work.modelContext != nil, !work.isPendingDeletion,
              !WorkReaderPreparation.hasReadableCopy(for: work) else { return }
        if let priorDeletion {
            // The reader opened it meanwhile, and that Read is fetching the copy now.
            guard !WorkReaderPreparation.isFetchingCopy(forWorkID: work.id) else { return }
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
