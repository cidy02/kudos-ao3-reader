#if os(iOS)
import BackgroundTasks
import OSLog
import os
import SwiftData

/// Best-effort background refresh for the Library Sync Folder feature. iOS decides
/// if/when this actually runs — it is a freshness improvement on top of the reliable
/// launch/foreground/background/debounced sync already in `FolderSyncService` and
/// `ContentView`, never a replacement for them. Requires only the standard
/// `UIBackgroundModes`/`BGTaskSchedulerPermittedIdentifiers` Info.plist capability —
/// no entitlement, no paid Apple Developer account, consistent with the rest of the
/// no-entitlement folder-sync design.
@MainActor
enum FolderSyncBackgroundTask {
    nonisolated static let identifier = "com.cidy02.Kudos.folderSyncRefresh"

    /// The system only honors a request roughly this far in the future or later —
    /// requesting sooner just wastes the app's limited submission budget.
    nonisolated private static let minimumInterval: TimeInterval = 60 * 60

    /// Registers the task handler. Must run during `MyApp.init()`, before the scene
    /// attaches — registering later is a documented no-op/crash risk with
    /// BGTaskScheduler. `library` waits for the open `init` already started, so a
    /// launch with no window still syncs. On the main queue: the open itself is
    /// off the main thread.
    static func register(library: @escaping @MainActor () async -> ModelContainer?) {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: .main
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask, library: library)
        }
    }

    /// The context one run syncs in, or nil when the library stayed closed.
    /// Nothing is scheduled then. When the library is there, the next refresh is
    /// scheduled before the caller syncs.
    static func begin(
        library: () async -> ModelContainer?,
        scheduleNext: () -> Void
    ) async -> ModelContext? {
        guard let container = await library() else { return nil }
        // Re-arm first, per Apple's documented pattern — a BGAppRefreshTask is
        // one-shot per submission, so the next opportunity must be requested now,
        // not only after this run finishes.
        scheduleNext()
        return ModelContext(container)
    }

    /// Pure/testable: whether a background refresh is worth scheduling at all, given
    /// the same connection/auto-sync state the foreground triggers already respect.
    nonisolated static func shouldSchedule(snapshot: FolderSyncSnapshot) -> Bool {
        snapshot.isConnected && snapshot.autoSyncEnabled
    }

    /// Submits (or re-submits) the next background refresh request. Safe to call
    /// repeatedly — `BGTaskScheduler` replaces any existing pending request for the
    /// same identifier rather than stacking them. From any thread: the expiration
    /// handler calls it where the system calls that.
    nonisolated static func scheduleNext(defaults: UserDefaults = .standard) {
        guard shouldSchedule(snapshot: FolderSyncService.snapshot(defaults: defaults)) else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: minimumInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Log.library.notice(
                "Could not schedule folder-sync background refresh: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private static func handle(
        _ task: BGAppRefreshTask,
        library: @escaping @MainActor () async -> ModelContainer?
    ) {
        // `BGTask` is not `Sendable`. `setTaskCompleted` is what the expiration
        // handler has to call, on the thread the system uses for that handler.
        nonisolated(unsafe) let refreshTask = task
        let expire = handleRefresh(
            library: library,
            scheduleNext: { scheduleNext() },
            sync: { context in
                guard shouldSchedule(snapshot: FolderSyncService.snapshot()) else { return }
                // A rejected sync here (e.g. the gate is held by a foreground sync that
                // started moments ago) is not an error — it completes quietly, same as
                // any other gate-contention rejection, and the next foreground trigger
                // or background window will catch up naturally.
                _ = try? await FolderSyncService.syncNow(in: context)
                // A natural piggyback point for the other local-only housekeeping pass —
                // no reason to wait for the next launch if the app is already awake.
                PreservedWorkService.sweepExpired(in: context)
            },
            complete: { success in refreshTask.setTaskCompleted(success: success) }
        )
        task.expirationHandler = expire
    }

    /// Runs one refresh. The returned function is the expiration handler: it
    /// cancels the wait and completes the task. `complete` runs once, including
    /// when expiry wins the race with the refresh finishing. `scheduleNext` runs at
    /// most once: when the library is there, or when the task expires while it is
    /// still opening. Otherwise one slow open would end background sync for good.
    /// Expiry does all of it on the thread it is called on, in one step nothing can
    /// come between: the main thread may be busy, and once the task is complete iOS
    /// may suspend the app.
    static func handleRefresh(
        library: @escaping @MainActor () async -> ModelContainer?,
        scheduleNext: @escaping @Sendable () -> Void,
        sync: @escaping @MainActor (ModelContext) async -> Void,
        complete: @escaping @Sendable (Bool) -> Void
    ) -> @Sendable () -> Void {
        let state = OSAllocatedUnfairLock(initialState: (scheduled: false, completed: false))
        let finish: @Sendable (Bool) -> Void = { success in
            let first = state.withLock { state -> Bool in
                if state.completed { return false }
                state.completed = true
                return true
            }
            if first { complete(success) }
        }
        // `scheduleNext` runs inside the lock, so expiry cannot complete the task
        // between the mark and the request.
        let scheduleOnce: @Sendable () -> Void = {
            state.withLock { state in
                if state.scheduled { return }
                state.scheduled = true
                scheduleNext()
            }
        }
        let work = Task { @MainActor in
            guard let context = await begin(library: library, scheduleNext: scheduleOnce) else {
                finish(false)
                return
            }
            if Task.isCancelled {
                finish(false)
                return
            }
            await sync(context)
            finish(true)
        }
        return {
            let first = state.withLock { state -> Bool in
                if state.completed { return false }
                if !state.scheduled {
                    state.scheduled = true
                    scheduleNext()
                }
                state.completed = true
                return true
            }
            work.cancel()
            if first { complete(false) }
        }
    }
}
#endif
