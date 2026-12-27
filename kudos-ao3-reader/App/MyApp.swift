import SwiftData
import SwiftUI

/// The one open of a library, off the main thread. Every window shows `outcome`; the
/// background sync waits for it. The app has `shared`; a test makes its own.
@MainActor @Observable final class LibraryLaunch {
    static let shared = LibraryLaunch { MyApp.openLaunchStore() }

    private let open: @Sendable () -> LibraryStoreOpenOutcome
    @ObservationIgnored private var flight: Task<LibraryStoreOpenOutcome, Never>?
    /// What the last open found. Nil while `flight` runs, and set in the step that
    /// ends it, before anyone who waits for it goes on.
    /// A retry starts only after this write, so an earlier answer cannot arrive late.
    private(set) var outcome: LibraryStoreOpenOutcome?

    init(open: @escaping @Sendable () -> LibraryStoreOpenOutcome) {
        self.open = open
    }

    /// Joins the open that is running, or the one that is done. `retrying` opens again
    /// only after one that another try might clear, so an open library is never opened
    /// twice and stays on screen. `flight` is set before anything is awaited.
    @discardableResult
    func start(retrying: Bool = false) -> Task<LibraryStoreOpenOutcome, Never> {
        if let flight, !retrying || outcome?.offersRetry != true { return flight }
        let open = open
        outcome = nil
        let task = Task {
            let found = await Task.detached { open() }.value
            outcome = found
            return found
        }
        flight = task
        return task
    }

    /// What a background task waits for. Nil when the library stayed closed.
    func container() async -> ModelContainer? {
        await start().value.container
    }
}

/// One window. It keeps no copy of what `launch` found, so no window can be behind.
struct LibraryWindow: View {
    let launch: LibraryLaunch
    private let registerURLReceiver: ((@escaping (URL) -> Void) -> Void)?
    /// Files and links this window got before the library was open. `ContentView`,
    /// which opens them, is not there yet. No other window sees them.
    @State private var heldURLs: [URL]

    init(
        launch: LibraryLaunch,
        heldURLs: [URL] = [],
        registerURLReceiver: ((@escaping (URL) -> Void) -> Void)? = nil
    ) {
        self.launch = launch
        self.registerURLReceiver = registerURLReceiver
        _heldURLs = State(initialValue: heldURLs)
    }

    private func receiveURL(_ url: URL) {
        heldURLs.append(url)
    }

    var body: some View {
        if let outcome = launch.outcome, outcome.container != nil {
            LibraryStoreOpener.root(outcome, heldURLs: heldURLs)
        } else {
            Group {
                if let outcome = launch.outcome {
                    LibraryStoreOpener.root(outcome, retry: { launch.start(retrying: true) })
                } else {
                    LibraryOpeningScreen()
                }
            }
            .onOpenURL(perform: receiveURL)
            .onAppear { registerURLReceiver?(receiveURL) }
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
    /// `LibraryLaunch`, which runs the check off the main thread.
    nonisolated static func openLaunchStore(
        storeURL: URL? = nil,
        inMemory: Bool = false
    ) -> LibraryStoreOpenOutcome {
        LibraryStoreOpener.open(storeURL: storeURL, inMemory: inMemory)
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
    }

    var body: some Scene {
        WindowGroup {
            LibraryWindow(launch: .shared)
        }
    }
}
