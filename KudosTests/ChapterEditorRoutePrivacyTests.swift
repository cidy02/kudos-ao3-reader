import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct ChapterEditorRoutePrivacyTests {
    @Test(arguments: ["Explicit", "General Audiences", ""])
    func continueOpensWithTheMatchingPostedRating(_ rating: String) async throws {
        let fixture = try await Fixture.make(rating: rating)
        defer { fixture.removeDocuments() }
        // Overview shows at most five posted cards but can use any summary it already has.
        let otherWorks = (1...5).map { AO3WorkSummary.subscription(id: $0, title: "Other", authors: []) }
        var opened: StudioLocalDocumentTarget?
        let postedWorks = rating.isEmpty ? otherWorks : otherWorks + [fixture.listing]
        let overview = fixture.overview(postedWorks: postedWorks) { opened = $0 }
        let item = try #require(overview.continueTarget(isSignedIn: true))
        overview.openContinue(item, isSignedIn: true)

        let target = try #require(opened)
        #expect(target.ao3WorkID == fixture.listing.id)
        try await fixture.expectFirstPrivacyDecision(LocalChapterEditorScreen(target: target, store: fixture.store))
    }

    @Test(arguments: ["Explicit", "General Audiences", ""])
    func recentOpensWithTheMatchingDraftRating(_ rating: String) async throws {
        let fixture = try await Fixture.make(rating: rating)
        defer { fixture.removeDocuments() }
        let drafts = AO3DraftsPage(
            page: AO3SearchPage(works: [fixture.listing], currentPage: 1, totalPages: 1), deletionDates: [:]
        )
        let overview = fixture.overview(drafts: rating.isEmpty ? nil : drafts)
        let entry = try #require(overview.recentEntries(isSignedIn: true).first)
        guard case let .local(target) = entry.action else {
            Issue.record("Expected the local manuscript's Recent route")
            return
        }
        #expect(target.ao3WorkID == fixture.listing.id)
        try await fixture.expectFirstPrivacyDecision(LocalChapterEditorScreen(target: target, store: fixture.store))
    }

    @Test(arguments: ["Explicit", "General Audiences", ""], [true, false])
    func documentsOpensWithTheSnapshotIdentityAndListingRating(_ rating: String, hasChapter: Bool) async throws {
        let fixture = try await Fixture.make(rating: rating, hasChapter: hasChapter)
        defer { fixture.removeDocuments() }
        let catalog = StudioDocumentsCatalog.build(
            localWorks: [.init(work: fixture.work, chapters: fixture.chapter.map { [$0] } ?? [])],
            ao3PostedWorks: rating.isEmpty ? [] : [fixture.listing], ao3DraftWorks: []
        )
        let pages = StudioDocumentsPagesView(
            snapshot: catalog, store: fixture.store, selectedChip: .constant(.all), searchQuery: .constant(""),
            isLoadingAO3: false, ao3Error: nil
        )
        let item = try #require(catalog.recent.first)
        let editor = try #require(pages.localRecentEditor(for: item))
        #expect(editor.initialChapterID == fixture.chapter?.id)
        try await fixture.expectFirstPrivacyDecision(editor)
    }

    @Test(arguments: [true, false])
    func signedOutContinueAllowsAManuscriptWithNoKnownRating(_ isLinked: Bool) async throws {
        let fixture = try await Fixture.make(rating: "", linked: isLinked)
        defer { fixture.removeDocuments() }
        var opened: StudioLocalDocumentTarget?
        let overview = fixture.overview { opened = $0 }
        let item = try #require(overview.continueTarget(isSignedIn: false))
        overview.openContinue(item, isSignedIn: false)
        let target = try #require(opened)
        try await fixture.expectFirstPrivacyDecision(LocalChapterEditorScreen(target: target, store: fixture.store))
    }

    @Test func aLibraryCopySuppliesTheRatingWhenTheRouteHasNoListing() async throws {
        let fixture = try await Fixture.make(rating: "")
        defer { fixture.removeDocuments() }
        let editor = LocalChapterEditorScreen(workID: fixture.work.id, store: fixture.store)
        try await fixture.expectFirstPrivacyDecision(editor, libraryRating: "Explicit")
    }

    private struct Fixture {
        let store: WritingDocumentStore
        let work: WritingWork
        let chapter: WritingChapter?
        let listing: AO3WorkSummary
        let documents: [StudioLocalDocumentSummary]

        static func make(rating: String, linked: Bool = true, hasChapter: Bool = true) async throws -> Fixture {
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let store = WritingDocumentStore(root: root, deviceID: "test")
            var listing = AO3WorkSummary.subscription(id: 618, title: "Manuscript", authors: ["Writer"])
            listing.rating = rating
            let work = try await store.createWork(title: listing.title, ao3WorkID: linked ? listing.id : nil)
            let chapter = hasChapter ? try await store.addChapter(workID: work.id, title: "Chapter") : nil
            let documents = try await StudioLocalLibraryLoader.loadRecent(from: store)
            return Fixture(store: store, work: work, chapter: chapter, listing: listing, documents: documents)
        }

        func overview(
            postedWorks: [AO3WorkSummary] = [],
            drafts: AO3DraftsPage? = nil,
            onOpen: @escaping (StudioLocalDocumentTarget) -> Void = { _ in }
        ) -> StudioOverviewView {
            WritingStudioView().overviewSection(
                profileWorks: postedWorks, documents: documents, drafts: drafts, onOpenLocalDocument: onOpen
            )
        }

        func expectFirstPrivacyDecision(_ route: LocalChapterEditorScreen, libraryRating: String? = nil) async throws {
            let bridge = ChapterEditorDocumentBridge(store: store)
            let snapshot = try #require(await route.openDocument(using: bridge))
            if let chapter { #expect(snapshot.activeChapter.id == chapter.id) }
            // Construct the same editor as the view before its appearance task runs.
            let editor = route.loadedEditor(
                using: bridge, workID: snapshot.work.id, chapterID: snapshot.activeChapter.id
            )
            let schema = Schema([
                SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
                WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
                SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
            ])
            let container = try ModelContainer(
                for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
            defer { withExtendedLifetime(container) {} }
            let context = container.mainContext
            if let libraryRating {
                let work = SavedWork(title: listing.title, author: "Writer", sourceURL: listing.workURL.absoluteString)
                work.rating = libraryRating
                context.insert(work)
                try context.save()
            }
            let gate = PrivacyGate()
            #expect(editor.localWorkAO3ID == work.ao3WorkID)
            let target = editor.privacyTarget(in: context)
            guard case let .works(works) = target else {
                Issue.record("Expected the chapter editor's work privacy target")
                return
            }
            if !listing.rating.isEmpty || libraryRating != nil {
                #expect(works.first?.remote?.id == work.ao3WorkID)
                #expect(works.first?.remote?.rating == listing.rating)
            } else {
                #expect(works.isEmpty)
            }
            let covered = (libraryRating ?? listing.rating) == "Explicit"
            #expect((target.concealedTarget(gate: gate, enabled: true) != nil) == covered)
        }

        func removeDocuments() {
            try? FileManager.default.removeItem(at: store.root)
        }
    }
}
