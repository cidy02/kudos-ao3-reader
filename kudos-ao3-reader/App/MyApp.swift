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

/// The one open of a library, off the main thread. The windows, Try Again and the
/// background sync all wait for the same one. The app has `shared`; a test makes its own.
@MainActor final class LibraryLaunch {
    static let shared = LibraryLaunch { MyApp.openLaunchStore() }

    private let open: @Sendable () -> LibraryStoreOpenOutcome
    private var flight: Task<LibraryStoreOpenOutcome, Never>?
    /// What the last open found. Nil while `flight` runs, and set in the step that
    /// ends it, before anyone who waits for it goes on.
    private var outcome: LibraryStoreOpenOutcome?

    init(open: @escaping @Sendable () -> LibraryStoreOpenOutcome) {
        self.open = open
    }

    /// Joins the open that is running, or the one that is done. `retrying` tries a
    /// finished one again; `retried` decides whether that opens anything, so an open
    /// library is never opened twice. `flight` is set before anything is awaited.
    @discardableResult
    func start(retrying: Bool = false) -> Task<LibraryStoreOpenOutcome, Never> {
        if let flight, !retrying || outcome == nil { return flight }
        let previous = outcome
        let open = open
        outcome = nil
        let task = Task {
            let found = await Task.detached { previous?.retried(open) ?? open() }.value
            outcome = found
            return found
        }
        flight = task
        return task
    }

    func load(retrying: Bool = false) async -> LibraryStoreOpenOutcome {
        await start(retrying: retrying).value
    }

    /// What a background task waits for. Nil when the library stayed closed.
    func container() async -> ModelContainer? {
        await load().container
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
    /// `LibraryLaunch`, which runs the check off the main thread.
    nonisolated static func openLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) -> LibraryStoreOpenOutcome {
        LibraryStoreOpener.open(storeURL: storeURL, inMemory: inMemory)
    }

    /// What the windows show. Nil, and `isOpening`, while the check runs.
    @State private var launch: LibraryStoreOpenOutcome?
    @State private var isOpening = true

    private func retryLaunch() {
        isOpening = true
    }

    /// Tries again only after an open that ended: `launch` is nil until the first is in.
    private func finishOpening() async {
        launch = await LibraryLaunch.shared.load(retrying: launch != nil)
        isOpening = false
    }

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        LibraryLaunch.shared.start()
        #if os(iOS)
        FolderSyncBackgroundTask.register(library: { await LibraryLaunch.shared.container() })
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
