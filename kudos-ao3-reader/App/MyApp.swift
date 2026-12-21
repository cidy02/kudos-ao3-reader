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
    /// closed: the window shows `LibraryNewerVersionScreen` and nothing registers
    /// a task that would write the library.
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
        if case .opened(let container) = Self.libraryLaunch {
            FolderSyncBackgroundTask.register(container: container)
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
