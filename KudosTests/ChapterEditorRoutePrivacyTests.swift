import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct ChapterEditorRoutePrivacyTests {
    @Test(arguments: ["Explicit", "General Audiences"])
    func continueOpensWithTheMatchingPostedRating(_ rating: String) async throws {
        let fixture = try await Fixture.make(rating: rating)
        defer { fixture.removeDocuments() }
        // Overview shows at most five posted cards but can use any summary it already has.
        let otherWorks = (1...5).map { AO3WorkSummary.subscription(id: $0, title: "Other", authors: []) }
        var opened: StudioLocalDocumentTarget?
        let overview = fixture.overview(postedWorks: otherWorks + [fixture.listing]) { opened = $0 }
        let item = try #require(overview.continueTarget(isSignedIn: true))
        overview.openContinue(item, isSignedIn: true)

        let target = try #require(opened)
        #expect(target.ao3WorkID == fixture.listing.id)
        try await fixture.expectFirstPrivacyDecision(LocalChapterEditorScreen(target: target, store: fixture.store))
    }

    @Test(arguments: ["Explicit", "General Audiences"])
    func recentOpensWithTheMatchingDraftRating(_ rating: String) async throws {
        let fixture = try await Fixture.make(rating: rating)
        defer { fixture.removeDocuments() }
        let drafts = AO3DraftsPage(
            page: AO3SearchPage(works: [fixture.listing], currentPage: 1, totalPages: 1), deletionDates: [:]
        )
        let overview = fixture.overview(drafts: drafts)
        let entry = try #require(overview.recentEntries(isSignedIn: true).first)
        guard case let .local(target) = entry.action else {
            Issue.record("Expected the local manuscript's Recent route")
            return
        }
        #expect(target.ao3WorkID == fixture.listing.id)
        try await fixture.expectFirstPrivacyDecision(LocalChapterEditorScreen(target: target, store: fixture.store))
    }

    @Test(arguments: ["Explicit", "General Audiences"])
    func documentsOpensWithTheSnapshotIdentityAndListingRating(_ rating: String) async throws {
        let fixture = try await Fixture.make(rating: rating)
        defer { fixture.removeDocuments() }
        let catalog = StudioDocumentsCatalog.build(
            localWorks: [.init(work: fixture.work, chapters: [fixture.chapter])],
            ao3PostedWorks: [fixture.listing], ao3DraftWorks: []
        )
        let pages = StudioDocumentsPagesView(
            snapshot: catalog, store: fixture.store, selectedChip: .constant(.all), searchQuery: .constant(""),
            isLoadingAO3: false, ao3Error: nil
        )
        let item = try #require(catalog.recent.first)
        let editor = try #require(pages.localRecentEditor(for: item))
        try await fixture.expectFirstPrivacyDecision(editor)
    }

    @Test func continueCoversAnUnratedLinkButAllowsAnUnlinkedManuscript() async throws {
        for isLinked in [true, false] {
            let fixture = try await Fixture.make(rating: "", linked: isLinked)
            defer { fixture.removeDocuments() }
            var opened: StudioLocalDocumentTarget?
            let overview = fixture.overview { opened = $0 }
            let item = try #require(overview.continueTarget(isSignedIn: false))
            overview.openContinue(item, isSignedIn: false)
            let target = try #require(opened)
            try await fixture.expectFirstPrivacyDecision(
                LocalChapterEditorScreen(target: target, store: fixture.store)
            )
        }
    }

    private struct Fixture {
        let store: WritingDocumentStore
        let work: WritingWork
        let chapter: WritingChapter
        let listing: AO3WorkSummary
        let documents: [StudioLocalDocumentSummary]

        static func make(rating: String, linked: Bool = true) async throws -> Fixture {
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let store = WritingDocumentStore(root: root, deviceID: "test")
            var listing = AO3WorkSummary.subscription(id: 618, title: "Manuscript", authors: ["Writer"])
            listing.rating = rating
            let work = try await store.createWork(title: listing.title, ao3WorkID: linked ? listing.id : nil)
            let chapter = try await store.addChapter(workID: work.id, title: "Chapter")
            let documents = try await StudioLocalLibraryLoader.loadRecent(from: store)
            return Fixture(store: store, work: work, chapter: chapter, listing: listing, documents: documents)
        }

        func overview(
            postedWorks: [AO3WorkSummary] = [],
            drafts: AO3DraftsPage? = nil,
            onOpen: @escaping (StudioLocalDocumentTarget) -> Void = { _ in }
        ) -> StudioOverviewView {
            StudioOverviewView(
                daySnapshot: .empty, localDocuments: documents, drafts: drafts, isLoadingDrafts: false,
                draftsError: nil, stats: nil, statsHistory: [], isLoadingStats: false, statsError: nil,
                postedWorks: postedWorks, cachedCount: { _ in nil }, now: .now,
                onTapGoal: {}, onStartNewDocument: {}, onOpenLocalDocument: onOpen, onOpenAO3Draft: { _ in },
                onOpenAO3Work: { _ in }, onSelectSection: { _ in }, onOpenRequests: {}, onOpenSeries: {},
                onOpenCollections: {}, onOpenGifts: {}, onRetryDrafts: {}, onRetryStats: {}, onSignIn: {},
                onRefresh: {}
            )
        }

        func expectFirstPrivacyDecision(_ route: LocalChapterEditorScreen) async throws {
            let bridge = ChapterEditorDocumentBridge(store: store)
            let snapshot = try #require(await route.openDocument(using: bridge))
            #expect(snapshot.activeChapter.id == chapter.id)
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
            let gate = PrivacyGate()
            let target = editor.privacyTarget(in: container.mainContext)
            if case let .works(works) = target {
                #expect(works.first?.remote?.id == work.ao3WorkID)
                if work.ao3WorkID != nil { #expect(works.first?.remote?.rating == listing.rating) }
            } else {
                Issue.record("Expected the chapter editor's work privacy target")
            }
            let covered = work.ao3WorkID != nil && listing.rating != "General Audiences"
            #expect((target.concealedTarget(gate: gate, enabled: true) != nil) == covered)
        }

        func removeDocuments() {
            try? FileManager.default.removeItem(at: store.root)
        }
    }
}
