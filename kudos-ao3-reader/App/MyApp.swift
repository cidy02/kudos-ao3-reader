import SwiftData
import SwiftUI

@main struct MyApp: App {
    #if os(iOS)
    /// Only reason for a delegate: iOS asks it which interface orientations are
    /// supported, which is how the reader's rotation lock takes effect.
    @UIApplicationDelegateAdaptor(KudosAppDelegate.self) private var appDelegate
    #endif

    /// Built explicitly (rather than via the `.modelContainer(for:)` scene-modifier
    /// convenience) so the same container can also be handed to
    /// `FolderSyncBackgroundTask.register(container:)`, which — per Apple's
    /// documented requirement — must happen during `init()`, before the scene
    /// attaches, not from inside `body`. A store this build cannot read stays
    /// closed: the window shows `LibraryNewerVersionScreen`, and the background
    /// task is registered with no container, so it ends without the library.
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

    static let libraryLaunch = openLaunchStore()

    /// Registers the background task for every outcome, also when the library stayed
    /// closed: iOS can launch the app for a request an earlier launch submitted, and an
    /// identifier with no handler may then stop the app. `register` gets nil then. Tests
    /// pass their own `register`.
    static func registerBackgroundTask(
        for outcome: LibraryStoreOpenOutcome,
        register: (ModelContainer?) -> Void
    ) {
        register(outcome.container)
    }

    static var sharedModelContainer: ModelContainer {
        if case .opened(let container) = libraryLaunch {
            return container
        }
        return LibraryStoreOpener.memoryContainerForSchemaAccess()
    }

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        #if os(iOS)
        Self.registerBackgroundTask(for: Self.libraryLaunch) {
            FolderSyncBackgroundTask.register(container: $0)
        }
        // iOS-only: `Kudos-iOS.entitlements` carries the KVS identifier,
        // `Kudos.entitlements` (macOS) does not. Constructing the real store
        // without that entitlement logs "BUG IN CLIENT OF KVS" and breaks
        // Keychain access in-process — see `TombstoneTrustStore.iCloudStore`.
        TombstoneTrustStore.iCloudStore = NSUbiquitousKeyValueStore.default
        #endif
    }

    var body: some Scene {
        WindowGroup {
            LibraryStoreOpener.root(Self.libraryLaunch)
        }
    }
}
