import SwiftData
import SwiftUI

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
    /// task that runs meanwhile finds no container.
    ///
    /// `libraryLaunch` is `openLaunchStore()` on the default file. Tests call
    /// `openLaunchStore` with a temporary URL, so putting `fatalError` back
    /// in that function traps them.
    /// Synchronous, so a test can open one file on the calling thread. Launch uses
    /// `loadLaunchStore`, which runs this off the main thread.
    nonisolated static func openLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) -> LibraryStoreOpenOutcome {
        LibraryStoreOpener.open(storeURL: storeURL, inMemory: inMemory)
    }

    /// One check for the real library. A second call waits for it instead of
    /// opening the file again.
    private static var firstLaunch: Task<LibraryStoreOpenOutcome, Never>?

    static func loadLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) async -> LibraryStoreOpenOutcome {
        // Only the real library is single-flight. A test passes its own file.
        if storeURL == nil, !inMemory, let firstLaunch { return await firstLaunch.value }
        let task = Task.detached {
            openLaunchStore(storeURL: storeURL, inMemory: inMemory)
        }
        if storeURL == nil, !inMemory { firstLaunch = task }
        return await task.value
    }

    /// Placeholder until `loadLaunchStore` finishes. `.container` is nil, so a
    /// background task that runs meanwhile does not read the store.
    private static var libraryLaunch: LibraryStoreOpenOutcome = .notOpened

    /// What the windows show. Nil, and `isOpening`, while the check runs.
    @State private var launch: LibraryStoreOpenOutcome?
    @State private var isOpening = true

    private func retryLaunch() {
        isOpening = true
    }

    private func finishOpening() async {
        let outcome: LibraryStoreOpenOutcome
        if launch == nil {
            outcome = await Self.loadLaunchStore()
        } else {
            let previous = Self.libraryLaunch
            outcome = await Task.detached {
                previous.retried { Self.openLaunchStore() }
            }.value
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
        #if os(iOS)
        FolderSyncBackgroundTask.register(library: { Self.libraryLaunch.container })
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
            } else if let launch {
                LibraryStoreOpener.root(launch, retry: retryLaunch)
            }
        }
    }
}
