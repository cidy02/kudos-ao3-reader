import os
import SwiftData
import SwiftUI

/// A file or link that arrived while the library was still opening. `ContentView`
/// is not in the window yet, so its `onOpenURL` cannot see it. Held here and
/// drained once that view exists.
enum LaunchIncomingURL {
    private static let held = OSAllocatedUnfairLock(initialState: [URL]())

    static func hold(_ url: URL) {
        held.withLock { $0.append(url) }
    }

    static func drain() -> [URL] {
        held.withLock { urls in
            let copy = urls
            urls.removeAll()
            return copy
        }
    }
}

@main struct MyApp: App {
    #if os(iOS)
    /// Only reason for a delegate: iOS asks it which interface orientations are
    /// supported, which is how the reader's rotation lock takes effect.
    @UIApplicationDelegateAdaptor(KudosAppDelegate.self) private var appDelegate
    #endif

    /// Built explicitly (rather than via the `.modelContainer(for:)` scene-modifier
    /// convenience) so `FolderSyncBackgroundTask` can use the same container. A
    /// store this build cannot read stays closed: the window shows
    /// `LibraryNewerVersionScreen` or `LibraryNotOpenedScreen`, and a background
    /// task that runs meanwhile waits for this open and then finds no container.
    ///
    /// Synchronous, so a test can open one file on the calling thread. Launch uses
    /// `loadLaunchStore`, which runs the check off the main thread.
    nonisolated static func openLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) -> LibraryStoreOpenOutcome {
        LibraryStoreOpener.open(storeURL: storeURL, inMemory: inMemory)
    }

    /// The one open of the real library. A second caller, first launch or retry,
    /// waits for it. A `storeURL` is a test file and does not join this.
    @MainActor private static var generation: Task<LibraryStoreOpenOutcome, Never>?

    /// Placeholder until the launch open finishes. `.container` is nil.
    @MainActor private static var libraryLaunch: LibraryStoreOpenOutcome = .notOpened

    /// The real library, off the main thread. `open` defaults to `openLaunchStore`.
    /// `retrying` starts another open only after the one already running finishes,
    /// and two retries share that next open. A caller that is not retrying joins
    /// the open already started, including one that has already finished.
    @MainActor static func loadLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        retrying: Bool = false,
        open: (@Sendable () -> LibraryStoreOpenOutcome)? = nil
    ) async -> LibraryStoreOpenOutcome {
        let opener: @Sendable () -> LibraryStoreOpenOutcome = open ?? {
            openLaunchStore(storeURL: storeURL, inMemory: inMemory)
        }
        if storeURL != nil || inMemory {
            return await Task.detached { opener() }.value
        }
        if let current = generation {
            if !retrying { return await current.value }
            _ = await current.value
            if generation == current {
                return await start(opener, publish: open == nil)
            }
            // The other window already started this retry. Joining it is the one open.
            if let next = generation { return await next.value }
            return await loadLaunchStore(retrying: true, open: open)
        }
        return await start(opener, publish: open == nil)
    }

    /// What a background task and a window await. Nil until the library is open.
    @MainActor static func openedContainer() async -> ModelContainer? {
        await loadLaunchStore().container
    }

    @MainActor private static func start(
        _ open: @escaping @Sendable () -> LibraryStoreOpenOutcome,
        publish: Bool
    ) async -> LibraryStoreOpenOutcome {
        let task = Task.detached { open() }
        generation = task
        let outcome = await task.value
        if publish, generation == task { libraryLaunch = outcome }
        return outcome
    }

    /// Starts the one open. A test process does not: its own files must not join
    /// the library on this Mac, and `XCTestConfigurationFilePath` is set only then.
    @MainActor private static func startLaunch() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard generation == nil else { return }
        let task = Task.detached { openLaunchStore() }
        generation = task
        Task { @MainActor in
            let outcome = await task.value
            if Self.generation == task { Self.libraryLaunch = outcome }
        }
    }

    /// What the windows show. Nil, and `isOpening`, while the check runs.
    @State private var launch: LibraryStoreOpenOutcome?
    @State private var isOpening = true

    private func retryLaunch() {
        isOpening = true
    }

    private func finishOpening() async {
        let retrying = launch != nil
        let outcome = await Self.loadLaunchStore(retrying: retrying) {
            if retrying {
                return Self.libraryLaunch.retried { Self.openLaunchStore() }
            }
            return Self.openLaunchStore()
        }
        Self.libraryLaunch = outcome
        launch = outcome
        isOpening = false
    }

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        Self.startLaunch()
        #if os(iOS)
        FolderSyncBackgroundTask.register(library: { await Self.openedContainer() })
        // iOS-only: `Kudos-iOS.entitlements` carries the KVS identifier,
        // `Kudos.entitlements` (macOS) does not. Constructing the real store
        // without that entitlement logs "BUG IN CLIENT OF KVS" and breaks
        // Keychain access in-process — see `TombstoneTrustStore.iCloudStore`.
        TombstoneTrustStore.iCloudStore = NSUbiquitousKeyValueStore.default
        #endif
        _launch = State(initialValue: nil)
    }

    var body: some Scene {
        WindowGroup {
            if isOpening {
                LibraryOpeningScreen()
                    .task { await finishOpening() }
                    .onOpenURL { LaunchIncomingURL.hold($0) }
            } else if let launch {
                LibraryStoreOpener.root(launch, retry: retryLaunch)
            }
        }
    }
}
