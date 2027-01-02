import SwiftData
import SwiftUI
import TipKit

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
    /// attaches, not from inside `body`.
    static let sharedModelContainer: ModelContainer = {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
            ChapterUpdateEvent.self, OwnAO3ActionEvent.self, FollowedTag.self,
            TagAlias.self, SavedSeries.self
        ])
        do {
            return try ModelContainer(for: schema)
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    init() {
        #if DEBUG
        // First thing: nothing may reach AO3 in a demo-library run.
        DemoNetworkBlock.installGlobally()
        #endif
        // The hold-menu tip remembers that it was shown.
        try? Tips.configure()
        #if os(iOS)
        FolderSyncBackgroundTask.register(container: Self.sharedModelContainer)
        // iOS-only: `Kudos-iOS.entitlements` carries the KVS identifier,
        // `Kudos.entitlements` (macOS) does not. Constructing the real store
        // without that entitlement logs "BUG IN CLIENT OF KVS" and breaks
        // Keychain access in-process — see `TombstoneTrustStore.iCloudStore`.
        TombstoneTrustStore.iCloudStore = NSUbiquitousKeyValueStore.default
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(Self.sharedModelContainer)
    }
}
