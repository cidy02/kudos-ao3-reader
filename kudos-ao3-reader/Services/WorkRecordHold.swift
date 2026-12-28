import SwiftData
import SwiftUI

/// Keeps a library record that a screen shows. A download makes its record first and drops it
/// when no copy came (`discardUnattachedMetadataIfNeeded`), and a screen that still shows the
/// work would then read a deleted model, which is a crash. While one of these is alive the drop
/// waits; it happens once the last screen is gone, unless the reader has kept the work by then.
final class WorkRecordHold {
    private static var counts: [UUID: Int] = [:]
    private static var waitingDrops: [UUID: ModelContext] = [:]

    private let ids: [UUID]

    init(_ works: [SavedWork]) {
        ids = works.filter { $0.modelContext != nil }.map(\.id)
        for id in ids { Self.counts[id, default: 0] += 1 }
    }

    deinit {
        let ids = ids
        Task { @MainActor in WorkRecordHold.release(ids) }
    }

    /// True while a screen shows the record. It is then dropped when that screen goes.
    static func postponesDrop(of work: SavedWork, in context: ModelContext) -> Bool {
        guard counts[work.id] != nil else { return false }
        waitingDrops[work.id] = context
        return true
    }

    private static func release(_ ids: [UUID]) {
        for id in ids {
            let left = (counts[id] ?? 0) - 1
            counts[id] = left > 0 ? left : nil
            guard left <= 0, let context = waitingDrops.removeValue(forKey: id) else { continue }
            let found = FetchDescriptor<SavedWork>(predicate: #Predicate<SavedWork> { $0.id == id })
            guard let work = try? context.fetch(found).first else { continue }
            ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
        }
    }
}

private struct WorkRecordHolder: ViewModifier {
    let works: [SavedWork]
    let isSheet: Bool
    /// Lives as long as the screen does, also under a page pushed over it.
    @State private var hold: WorkRecordHold?

    private var ids: [UUID] { works.filter { $0.modelContext != nil }.map(\.id) }

    func body(content: Content) -> some View {
        content
            .onAppear { if hold == nil { hold = WorkRecordHold(works) } }
            .onChange(of: ids) { hold = WorkRecordHold(works) }
            .onDisappear { if isSheet { hold = nil } }
    }
}

extension View {
    /// For a screen that keeps these records while it is up. See `WorkRecordHold`. A sheet's
    /// root view goes only when the sheet does; a page also goes when another covers it.
    func holdsWorkRecords(_ works: [SavedWork], isSheet: Bool = false) -> some View {
        modifier(WorkRecordHolder(works: works, isSheet: isSheet))
    }
}
