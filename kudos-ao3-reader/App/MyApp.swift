import OSLog
import SwiftData
import SwiftUI

@main struct MyApp: App {
    #if os(iOS)
    /// Only reason for a delegate: iOS asks it which interface orientations are
    /// supported, which is how the reader's rotation lock takes effect.
    @UIApplicationDelegateAdaptor(KudosAppDelegate.self) private var appDelegate
    #endif

    /// The open library, for what can't do without it, such as the tests.
    static var sharedModelContainer: ModelContainer {
        guard let container = LibraryAtLaunch.shared.container else { fatalError("The library isn't open") }
        return container
    }

    /// Opens the reader's library, or for a test the one at `place`.
    ///
    /// Built explicitly (rather than via the `.modelContainer(for:)` scene-modifier
    /// convenience) so the same container can also be used by
    /// `FolderSyncBackgroundTask.register(container:)`, which — per Apple's
    /// documented requirement — must happen during `init()`, before the scene
    /// attaches, not from inside `body`.
    static func openLibrary(at place: ModelConfiguration? = nil) throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
            ChapterUpdateEvent.self, OwnAO3ActionEvent.self, FollowedTag.self,
            TagAlias.self, SavedSeries.self
        ])
        let store = (place ?? ModelConfiguration(schema: schema)).url
        // Neither may keep a library from opening that can be opened: what goes wrong here is tried again next time.
        var obstacle: (any Error)?
        do {
            try OlderSavedSearches.setAside(from: store)
        } catch {
            obstacle = error
            Log.library.error("Older saved searches weren't set aside: \(error.localizedDescription, privacy: .public)")
        }
        let container: ModelContainer
        do {
            container = try place.map { try ModelContainer(for: schema, configurations: [$0]) }
                ?? ModelContainer(for: schema)
        } catch {
            throw obstacle ?? error
        }
        do {
            try OlderSavedSearches.putBack(into: container, from: store)
        } catch {
            Log.library.error("Older saved searches weren't put back: \(error.localizedDescription, privacy: .public)")
        }
        return container
    }

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        #if os(iOS)
        FolderSyncBackgroundTask.register(container: { LibraryAtLaunch.shared.container })
        // iOS-only: `Kudos-iOS.entitlements` carries the KVS identifier,
        // `Kudos.entitlements` (macOS) does not. Constructing the real store
        // without that entitlement logs "BUG IN CLIENT OF KVS" and breaks
        // Keychain access in-process — see `TombstoneTrustStore.iCloudStore`.
        TombstoneTrustStore.iCloudStore = NSUbiquitousKeyValueStore.default
        #endif
    }

    var body: some Scene {
        WindowGroup {
            if let container = LibraryAtLaunch.shared.container {
                ContentView().modelContainer(container)
            } else {
                LibraryCantOpenView(library: .shared)
            }
        }
    }
}
