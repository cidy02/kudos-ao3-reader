import Combine
import SwiftData
import SwiftUI

/// Owns the folder-sync dirty tracking and automatic up/down sync.
///
/// Kept out of `ContentView` on purpose: seven live `@Query`s there re-rendered
/// the entire `TabView` on every library mutation, which froze the tab bar's
/// Liquid Glass morph mid-flight. It no longer holds those queries either: they
/// refetched every row of seven tables after each save (79 ms per save at 2,000
/// works, measured 2026-11-30, audit #9). It reads `changeToken` after each save.
struct FolderSyncObserver: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    /// The library fingerprint at the last save; nil until the first reading.
    @State private var lastChangeToken: String?


    @State private var folderSyncUpTask: Task<Void, Never>?
    @State private var lastForegroundFolderSyncAt: Date?

    /// Automatic sync triggers only run more than once a minute when the scene keeps
    /// flipping active (Control Center, quick app-switches); an explicit dirty change
    /// or a manual Sync Now still goes through immediately regardless of this gate.
    private static let foregroundSyncThrottle: TimeInterval = 60

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task {
                lastChangeToken = Self.changeToken(in: modelContext)
                // T-541. Learn every synced setting's current value before anything can change
                // one, so the first change after an upgrade is stamped and uploaded like any
                // other. Values seen here for the first time get no stamp.
                let observed = KudosBackupSettings.observedKeys(in: .standard)
                SyncedSettingsClock.noteLocalChanges(keys: observed.keys, mapKeys: observed.maps, in: .standard)
                await Task.yield()
                guard FolderSyncService.snapshot().autoSyncEnabled else { return }
                lastForegroundFolderSyncAt = Date()
                _ = try? await FolderSyncService.syncDown(in: modelContext)
                // Catches up anything a prior session's debounce lost to a force-quit —
                // the dirty flag is durable across launches, unlike the debounce Task.
                if FolderSyncService.snapshot().isDirty {
                    _ = try? await FolderSyncService.syncUp(in: modelContext)
                }
                #if os(iOS)
                FolderSyncBackgroundTask.scheduleNext()
                #endif
            }
            .onChange(of: scenePhase) { _, phase in
                guard FolderSyncService.snapshot().autoSyncEnabled else { return }
                // The import would refuse a sync, and Settings would call that an error.
                if PersistenceOperationGate.active == .backupImport {
                    if phase == .active, FolderSyncService.snapshot().isDirty { scheduleFolderSyncUp() }
                    return
                }
                switch phase {
                case .active:
                    let now = Date()
                    if let last = lastForegroundFolderSyncAt,
                       now.timeIntervalSince(last) < Self.foregroundSyncThrottle,
                       !FolderSyncService.snapshot().isDirty {
                        return
                    }
                    lastForegroundFolderSyncAt = now
                    Task { @MainActor in
                        _ = try? await FolderSyncService.syncDown(in: modelContext)
                    }
                case .inactive, .background:
                    folderSyncUpTask?.cancel()
                    #if os(iOS)
                    // Submitting right before backgrounding is the pattern most
                    // likely to actually get honored by the OS soon.
                    FolderSyncBackgroundTask.scheduleNext()
                    #endif
                    guard FolderSyncService.snapshot().isDirty else { return }
                    Task { @MainActor in
                        _ = try? await FolderSyncService.syncUp(in: modelContext)
                    }
                @unknown default:
                    break
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)
            ) { notification in
                if WorkIdentityBatch.save(notification, affects: [
                    Schema.entityName(for: ChapterUpdateEvent.self), Schema.entityName(for: OwnAO3ActionEvent.self)
                ]), FolderSyncService.snapshot().isDirty {
                    scheduleFolderSyncUp()
                }
                let token = Self.changeToken(in: modelContext)
                guard let last = lastChangeToken else { lastChangeToken = token; return }
                guard token != last else { return }
                lastChangeToken = token
                FolderSyncService.markDirty()
                scheduleFolderSyncUp()
            }
            // Settings that ship in the backup manifest (reader/privacy prefs) live in
            // SettingsView's own @AppStorage bindings — it marks sync dirty itself via
            // NotificationCenter since it isn't always mounted while ContentView is.
            .onReceive(NotificationCenter.default.publisher(for: .kudosSyncRelevantSettingChanged)) { _ in
                FolderSyncService.markDirty()
                scheduleFolderSyncUp()
            }
            // T-541. Every synced setting, wherever its control lives: stamp it when it
            // changes, so a sync can tell this device's newer choice from the folder's older
            // one, and upload it. Before this, most settings never marked sync dirty, so a
            // changed setting sat here until another device's write came down over it.
            // Debounced onto the main run loop, so a restore's own writes are adopted first.
            .onReceive(
                NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                    .debounce(for: .seconds(1), scheduler: RunLoop.main)
            ) { _ in
                let observed = KudosBackupSettings.observedKeys(in: .standard)
                guard SyncedSettingsClock.stampChanges(
                    keys: observed.keys, mapKeys: observed.maps, in: .standard
                ) else { return }
                FolderSyncService.markDirty()
                scheduleFolderSyncUp()
            }
    }

    /// Fingerprint of library content that should mark the sync folder dirty:
    /// each synced table's row count and newest stamp. Two small fetches per table
    /// rather than every row.
    ///
    /// Quantizes timestamps to whole seconds so high-frequency progress stamps
    /// (if any path still advances `lastModifiedAt` mid-read) cannot reschedule
    /// a full package `syncUp` many times per second. Debounced Readium writes
    /// deliberately leave `lastModifiedAt` alone; this is a second line of defense.
    ///
    /// Only stamps up to `now` count: a row dated ahead of this clock (another device's, or a
    /// backup's) would stay the newest and hide every local edit until that time came.
    static func changeToken(in context: ModelContext, now: Date = Date()) -> String {
        [
            stamp(\SavedWork.lastModifiedAt, #Predicate { $0.lastModifiedAt <= now }, in: context),
            stamp(\Bookmark.dateAdded, #Predicate { $0.dateAdded <= now }, in: context),
            stamp(\CustomFont.dateAdded, #Predicate { $0.dateAdded <= now }, in: context),
            stamp(\WorkCollection.lastModifiedAt, #Predicate { $0.lastModifiedAt <= now }, in: context),
            stamp(\ReadingQueue.dateUpdated, #Predicate { $0.dateUpdated <= now }, in: context),
            stamp(\ReadingQueueMembership.lastModifiedAt, #Predicate { $0.lastModifiedAt <= now }, in: context),
            stamp(\SyncTombstone.lastModifiedAt, #Predicate { $0.lastModifiedAt <= now }, in: context)
        ].joined(separator: "|")
    }

    private static func stamp<Model: PersistentModel>(
        _ date: KeyPath<Model, Date>, _ notAhead: Predicate<Model>, in context: ModelContext
    ) -> String {
        let count = (try? context.fetchCount(FetchDescriptor<Model>())) ?? 0
        var newest = FetchDescriptor<Model>(predicate: notAhead, sortBy: [SortDescriptor(date, order: .reverse)])
        newest.fetchLimit = 1
        let seconds = (try? context.fetch(newest))?.first.map { floor($0[keyPath: date].timeIntervalSince1970) } ?? 0
        return "\(count):\(seconds)"
    }

    private func scheduleFolderSyncUp() {
        let snapshot = FolderSyncService.snapshot()
        guard snapshot.isConnected, snapshot.autoSyncEnabled else { return }
        folderSyncUpTask?.cancel()
        folderSyncUpTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            // A backup file goes on being imported for a while after its first save.
            while !Task.isCancelled, PersistenceOperationGate.active == .backupImport {
                try? await Task.sleep(for: .seconds(2))
            }
            // A sync that ran meanwhile has uploaded this change already.
            guard !Task.isCancelled, FolderSyncService.snapshot().isDirty else { return }
            _ = try? await FolderSyncService.syncUp(in: modelContext)
        }
    }
}
