import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// T-652: every collection count surface follows the same rule as `CollectionCard`
/// and `CollectionDetailView` (`CollectionCard.displayedCount`): soft-deleted works
/// never count, blurred works stay in the count, Hide-mode works do not count.
@MainActor
@Suite(.serialized)
struct T652CollectionCountPrivacyTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self,
            ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self,
            QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
    }

    private func makeWork(
        _ title: String, rating: String, ao3ID: Int? = nil, pendingDeletion: Bool = false
    ) -> SavedWork {
        let work = SavedWork(title: title, author: "Author")
        work.rating = rating
        work.ao3WorkID = ao3ID
        work.isPendingDeletion = pendingDeletion
        return work
    }

    private func savePrivacyDefaults() -> () -> Void {
        let defaults = UserDefaults.standard
        let hideKey = "hideMatureContent"
        let modeKey = "matureContentMode"
        let previousHide = defaults.object(forKey: hideKey)
        let previousMode = defaults.object(forKey: modeKey)
        return {
            if let previousHide {
                defaults.set(previousHide, forKey: hideKey)
            } else {
                defaults.removeObject(forKey: hideKey)
            }
            if let previousMode {
                defaults.set(previousMode, forKey: modeKey)
            } else {
                defaults.removeObject(forKey: modeKey)
            }
        }
    }

    private func setPrivacy(hideMature: Bool, mode: MaturePrivacyMode) {
        let defaults = UserDefaults.standard
        defaults.set(hideMature, forKey: "hideMatureContent")
        defaults.set(mode.rawValue, forKey: "matureContentMode")
    }

    // MARK: Shared helper

    @Test func displayedCountExcludesPendingDeletionAndHiddenWorks() {
        let gate = PrivacyGate()
        let general = makeWork("Safe", rating: "General Audiences")
        let explicit = makeWork("Secret", rating: "Explicit")
        let deleted = makeWork("Trashed", rating: "General Audiences", pendingDeletion: true)
        let unknown = makeWork("Unrated AO3", rating: "", ao3ID: 9952)
        let mixed = [general, explicit, deleted]

        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .obscure) == 2)
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .hide) == 1)
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: false, mode: .hide) == 2)

        #expect(CollectionCard.displayedCount(for: [explicit, deleted], gate: gate, hideMature: true, mode: .obscure) == 1)
        #expect(CollectionCard.displayedCount(for: [explicit, deleted], gate: gate, hideMature: true, mode: .hide) == 0)
        #expect(CollectionCard.displayedCount(for: [explicit, deleted], gate: gate, hideMature: false, mode: .hide) == 1)

        // Undetermined AO3 ratings render blurred even in Hide mode, so they stay counted.
        #expect(CollectionCard.displayedCount(
            for: [general, unknown, deleted], gate: gate, hideMature: true, mode: .hide
        ) == 2)
    }

    #if os(iOS)
    private func makeMixedFixture(
        collectionName: String
    ) throws -> (container: ModelContainer, collection: WorkCollection, general: SavedWork) {
        let container = try makeContainer()
        let context = ModelContext(container)
        let collection = WorkCollection(name: collectionName)
        let general = makeWork("Safe", rating: "General Audiences")
        let explicit = makeWork("Secret", rating: "Explicit")
        let deleted = makeWork("Trashed", rating: "General Audiences", pendingDeletion: true)
        context.insert(collection)
        context.insert(general)
        context.insert(explicit)
        context.insert(deleted)
        CollectionWorkPicker.add([general, explicit, deleted], to: collection, in: context)
        try context.save()
        return (container, collection, general)
    }

    private func makeExplicitOnlyFixture(
        collectionName: String
    ) throws -> (container: ModelContainer, collection: WorkCollection, callerWork: SavedWork) {
        let container = try makeContainer()
        let context = ModelContext(container)
        let collection = WorkCollection(name: collectionName)
        let explicit = makeWork("Secret", rating: "Explicit")
        let callerWork = makeWork("Caller", rating: "General Audiences")
        context.insert(collection)
        context.insert(explicit)
        context.insert(callerWork)
        CollectionWorkPicker.add([explicit], to: collection, in: context)
        try context.save()
        return (container, collection, callerWork)
    }

    private func expectSurfaceCount(
        root: AnyView,
        title: String,
        expected: String,
        forbidden: [String]
    ) async throws {
        let host = try SweepWindow(root: root)
        defer { host.close() }
        let surface = try await host.read(until: title, alsoContaining: expected, attempts: 16)
        #expect(surface.contains(expected))
        for text in forbidden {
            #expect(!surface.contains(text))
        }
    }

    // MARK: 1. CollectionLedgerRow

    @Test func collectionLedgerRowMatchesRuleAcrossBlurHideAndPrivacyOff() async throws {
        let restoreDefaults = savePrivacyDefaults()
        defer { restoreDefaults() }

        let fixture = try makeMixedFixture(collectionName: "T652 Ledger")
        let gate = PrivacyGate()
        let themeManager = ThemeManager()
        func makeView(_ collection: WorkCollection, previews: [SavedWork]) -> AnyView {
            AnyView(
                CollectionLedgerRow(collection: collection, previewWorks: previews)
                    .environment(gate)
                    .environment(themeManager)
            )
        }

        // Blur mixed: blurred work counts, pending-deletion work does not.
        setPrivacy(hideMature: true, mode: .obscure)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, previews: [fixture.general]),
            title: "T652 Ledger",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        // Hide mixed: hidden work is omitted from the count.
        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, previews: [fixture.general]),
            title: "T652 Ledger",
            expected: "1 work",
            forbidden: ["2 works", "3 works"]
        )

        // Privacy off: all non-deleted works count even with mode stored as Hide.
        setPrivacy(hideMature: false, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, previews: [fixture.general]),
            title: "T652 Ledger",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        // Explicit-only collection in Hide mode must report 0 works so existence never leaks.
        let secret = try makeExplicitOnlyFixture(collectionName: "T652 Secret Ledger")
        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(secret.collection, previews: []),
            title: "T652 Secret Ledger",
            expected: "0 works",
            forbidden: ["1 work"]
        )
    }

    // MARK: 2. LibraryCollectionIndexView

    @Test func libraryCollectionIndexViewMatchesRuleAcrossBlurHideAndPrivacyOff() async throws {
        let restoreDefaults = savePrivacyDefaults()
        defer { restoreDefaults() }

        let fixture = try makeMixedFixture(collectionName: "T652 Index")
        let gate = PrivacyGate()
        let themeManager = ThemeManager()
        func makeView(_ collection: WorkCollection, container: ModelContainer) -> AnyView {
            AnyView(
                NavigationStack {
                    LibraryCollectionIndexView(collections: [collection], onNew: {})
                }
                .modelContainer(container)
                .environment(gate)
                .environment(themeManager)
            )
        }

        setPrivacy(hideMature: true, mode: .obscure)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, container: fixture.container),
            title: "T652 Index",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, container: fixture.container),
            title: "T652 Index",
            expected: "1 work",
            forbidden: ["2 works", "3 works"]
        )

        setPrivacy(hideMature: false, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(fixture.collection, container: fixture.container),
            title: "T652 Index",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        let secret = try makeExplicitOnlyFixture(collectionName: "T652 Secret Index")
        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(secret.collection, container: secret.container),
            title: "T652 Secret Index",
            expected: "0 works",
            forbidden: ["1 work"]
        )
    }

    // MARK: 3. AddToCollectionView

    @Test func addToCollectionViewMatchesRuleAcrossBlurHideAndPrivacyOff() async throws {
        let restoreDefaults = savePrivacyDefaults()
        defer { restoreDefaults() }

        let fixture = try makeMixedFixture(collectionName: "T652 Picker")
        let gate = PrivacyGate()
        let themeManager = ThemeManager()
        let downloadQueue = DownloadQueue()
        func makeView(work: SavedWork, container: ModelContainer) -> AnyView {
            AnyView(
                AddToCollectionView(work: work)
                    .modelContainer(container)
                    .environment(gate)
                    .environment(themeManager)
                    .environment(downloadQueue)
            )
        }

        setPrivacy(hideMature: true, mode: .obscure)
        try await expectSurfaceCount(
            root: makeView(work: fixture.general, container: fixture.container),
            title: "T652 Picker",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(work: fixture.general, container: fixture.container),
            title: "T652 Picker",
            expected: "1 work",
            forbidden: ["2 works", "3 works"]
        )

        setPrivacy(hideMature: false, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(work: fixture.general, container: fixture.container),
            title: "T652 Picker",
            expected: "2 works",
            forbidden: ["1 work", "3 works"]
        )

        let secret = try makeExplicitOnlyFixture(collectionName: "T652 Secret Picker")
        setPrivacy(hideMature: true, mode: .hide)
        try await expectSurfaceCount(
            root: makeView(work: secret.callerWork, container: secret.container),
            title: "T652 Secret Picker",
            expected: "0 works",
            forbidden: ["1 work"]
        )
    }
    #endif
}
