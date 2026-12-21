import CoreData
import Foundation
import OSLog
import SwiftData
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// What `MyApp` does with the on-disk library. `.newerVersion` is a store this
/// build will not open: a downgrade onto a library a newer Kudos wrote, or any
/// other store that cannot be read. Neither path traps, and neither one is
/// handed to SwiftData's migrator.
enum LibraryStoreOpenOutcome {
    case opened(ModelContainer)
    case newerVersion
}

/// The one store open. `MyApp`, the SwiftUI preview, and tests all call `open`
/// so a second `ModelContainer` construction cannot skip the downgrade refusal.
enum LibraryStoreOpener {
    static let modelTypes: [any PersistentModel.Type] = [
        SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
        WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
        SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
        ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
        ChapterUpdateEvent.self, OwnAO3ActionEvent.self, FollowedTag.self,
        TagAlias.self, SavedSeries.self
    ]

    static let schema = Schema(modelTypes)

    /// `storeURL == nil` is the app's default library file. `inMemory` is the
    /// preview and any caller that must not touch a file. An existing store this
    /// schema cannot read returns `.newerVersion` before `ModelContainer` runs,
    /// so the migrator never rewrites it.
    static func open(storeURL: URL? = nil, inMemory: Bool = false) -> LibraryStoreOpenOutcome {
        let configuration = configuration(storeURL: storeURL, inMemory: inMemory)
        if refusesExistingStore(configuration) {
            return refused()
        }
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            return .opened(container)
        } catch {
            return refused()
        }
    }

    /// The window contents for `outcome`. The newer-version screen is not given
    /// a container, so it cannot read or write the library.
    @ViewBuilder
    static func root(_ outcome: LibraryStoreOpenOutcome) -> some View {
        switch outcome {
        case .opened(let container):
            ContentView()
                .modelContainer(container)
        case .newerVersion:
            LibraryNewerVersionScreen()
        }
    }

    /// Used only when something asks for `MyApp.sharedModelContainer` after the
    /// on-disk library was refused. It is not attached to the window.
    static func memoryContainerForSchemaAccess() -> ModelContainer {
        if case .opened(let container) = open(inMemory: true) {
            return container
        }
        preconditionFailure("In-memory library container failed")
    }

    private static func configuration(storeURL: URL?, inMemory: Bool) -> ModelConfiguration {
        if inMemory {
            return ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        }
        if let storeURL {
            return ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        }
        // Same defaults `ModelContainer(for:)` uses when no configuration is passed:
        // the Application Support store, CloudKit automatic.
        return ModelConfiguration(schema: schema)
    }

    /// True when a file is already at the store URL and this schema must not
    /// open it. A missing file is a first launch, not a refusal.
    private static func refusesExistingStore(_ configuration: ModelConfiguration) -> Bool {
        guard !configuration.isStoredInMemoryOnly else { return false }
        let url = configuration.url
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        // A directory is not a store file. Opening it would create one inside.
        if isDirectory.boolValue { return true }
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: schema) else {
            return true
        }
        do {
            let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: NSSQLiteStoreType, at: url
            )
            // False when the store is newer than `model` (lightweight migration
            // cannot open it). True for this schema and for an older one.
            return !model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        } catch {
            // Unreadable metadata. Do not hand the file to the migrator.
            return true
        }
    }

    /// The replacement for `fatalError` in `MyApp`. Returns; it does not trap,
    /// delete, or migrate.
    private static func refused() -> LibraryStoreOpenOutcome {
        Log.library.error("Library store did not open. Leaving it unchanged.")
        return .newerVersion
    }
}

/// Blocking launch screen for a library this build will not open. No delete,
/// no retry, no other control: the only action leaves the app without writing.
struct LibraryNewerVersionScreen: View {
    static let title = "This library was written by a newer version of Kudos"
    static let explanation = """
    Kudos will not open this library and will not change it. \
    Quit, then open the version that wrote it.
    """
    static let quitButtonTitle = "Quit Kudos"
    static let quitHint = "Quits Kudos and does not change the library"

    @State private var theme = ThemeManager()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(Self.title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.explanation)
                    .font(.body)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button(Self.quitButtonTitle, action: Self.quit)
                    .buttonStyle(.accentProminent)
                    .accessibilityHint(Self.quitHint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accentTint(theme.effectiveTint, on: theme.appTheme)
        .preferredColorScheme(theme.appTheme.colorScheme)
        .appScreenSurface(.content)
        .environment(theme)
    }

    /// iOS has no supported quit API. `exit` is the one way off this screen,
    /// and it does not open the store. macOS uses the normal terminate.
    static func quit() {
        #if os(macOS)
        NSApplication.shared.terminate(nil)
        #else
        exit(0)
        #endif
    }
}
