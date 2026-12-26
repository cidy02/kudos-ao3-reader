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
    static func openLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) -> LibraryStoreOpenOutcome {
        LibraryStoreOpener.open(storeURL: storeURL, inMemory: inMemory)
    }

    private static var libraryLaunch = openLaunchStore()

    /// Registers the background task on every launch, also when the library stayed
    /// closed: iOS can launch the app for a request an earlier launch submitted, and an
    /// identifier with no handler may then stop the app. `register` gets a closure that
    /// reads `launch` when a task runs, so a library opened by Try Again is found, and
    /// nil while it is closed. Tests pass their own `launch` and `register`.
    static func registerBackgroundTask(
        launch: @escaping @MainActor () -> LibraryStoreOpenOutcome,
        register: (@escaping @MainActor () -> ModelContainer?) -> Void
    ) {
        register { launch().container }
    }

    /// What the windows show. Changes only when a failed open is tried again.
    @State private var launch: LibraryStoreOpenOutcome

    private func retryLaunch() {
        Self.libraryLaunch = Self.libraryLaunch.retried { Self.openLaunchStore() }
        launch = Self.libraryLaunch
    }

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        #if os(iOS)
        Self.registerBackgroundTask(launch: { Self.libraryLaunch }) {
            FolderSyncBackgroundTask.register(library: $0)
        }
        // iOS-only: `Kudos-iOS.entitlements` carries the KVS identifier,
        // `Kudos.entitlements` (macOS) does not. Constructing the real store
        // without that entitlement logs "BUG IN CLIENT OF KVS" and breaks
        // Keychain access in-process — see `TombstoneTrustStore.iCloudStore`.
        TombstoneTrustStore.iCloudStore = NSUbiquitousKeyValueStore.default
        #endif
        _launch = State(initialValue: Self.libraryLaunch)
    }

    var body: some Scene {
        WindowGroup {
            LibraryStoreOpener.root(launch, retry: retryLaunch)
        }
    }
}
