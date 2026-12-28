import Foundation
import Testing
@testable import Kudos

/// Work Details' Discussion entries carry explicit initial intents into the
/// existing comments implementation: "Chapter Comments" opens By Chapter on the
/// first chapter, and "Write a Comment" opens the composer once the first page
/// has loaded. These lock in the intent handling at the CommentsModel level.
@Suite(.serialized)
@MainActor
struct CommentsInitialIntentTests {
    private static let workContext = AO3CommentsWorkContext(
        title: "Intent Work", authors: ["Creator"]
    )

    private static func makeAuth() -> AO3AuthService {
        AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    private static func makeModel(
        focusesChapter: Bool = false, composes: Bool = false,
        chapters: [AO3ChapterRef] = []
    ) -> CommentsModel {
        CommentsModel(
            workID: 95_001,
            workContext: workContext,
            initialFocusesChapter: focusesChapter,
            initialComposes: composes,
            pageLoader: { _, _, _, _ in
                AO3CommentsPage(comments: [AO3Comment(id: 1, author: "Reader", isGuest: false)])
            },
            chapterLoader: { _, _ in chapters },
            pageCache: CommentsPageCache()
        )
    }

    /// Spec 1f: "the default sort is Newest". AO3's own pages open oldest-first,
    /// so this is a deliberate divergence from the site and easy to undo by
    /// accident — the ordering itself is well covered elsewhere, but nothing
    /// pinned which way a freshly opened sheet starts.
    @Test func commentsOpenNewestFirstByDefault() {
        #expect(Self.makeModel().newestFirst)
    }

    @Test func chapterIntentOpensByChapterOnTheFirstChapter() async {
        let auth = Self.makeAuth()
        await auth.login(username: "alice", password: "password")
        let chapters = [
            AO3ChapterRef(id: 11, position: 1, title: "One"),
            AO3ChapterRef(id: 12, position: 2, title: "Two")
        ]
        let model = Self.makeModel(focusesChapter: true, chapters: chapters)

        await model.loadInitial(auth: auth)

        #expect(model.scope == .byChapter)
        #expect(model.selectedChapter?.id == 11)
        #expect(model.phase == .loaded)
    }

    /// The reader picks All Comments while the chapter the screen opens on is on its way. The
    /// pick is no change of the load's own, and what was on its way must not undo it.
    @Test(arguments: [true, false])
    func aPickDuringTheOpeningLoadWins(duringTheIndex: Bool) async throws {
        let auth = Self.makeAuth()
        await auth.login(username: "alice", password: "password")
        let chapters = [
            AO3ChapterRef(id: 11, position: 1, title: "One"), AO3ChapterRef(id: 12, position: 2, title: "Two")
        ]
        var held: CheckedContinuation<Void, Never>?
        var holds = true
        func hold() async {
            guard holds else { return }
            holds = false
            await withCheckedContinuation { held = $0 }
        }
        let model = CommentsModel(
            workID: 95_010,
            workContext: AO3CommentsWorkContext(title: "Fixture", authors: ["Creator"]),
            initialFocusesChapter: true,
            pageLoader: { _, chapter, number, _ in
                if !duringTheIndex { await hold() }
                return AO3CommentsPage(
                    comments: [AO3Comment(id: chapter ?? 1, author: "Root", isGuest: false)],
                    currentPage: number, totalPages: 1
                )
            },
            chapterLoader: { _, _ in
                if duringTheIndex { await hold() }
                return chapters
            },
            pageCache: CommentsPageCache()
        )
        let opening = Task { await model.loadInitial(auth: auth) }
        for _ in 0 ..< 200 where held == nil { try await Task.sleep(for: .milliseconds(10)) }
        let answer = try #require(held)
        #expect(model.isApplyingInitialContext)

        // What the screen does when its picker changes.
        let picked: CommentsModel.Scope = duringTheIndex ? .byChapter : .all
        model.scope = picked
        model.selectedChapter = duringTheIndex ? chapters[1] : nil
        #expect(!model.isApplyingInitialContext)
        model.takeOverOpeningLoad()
        model.resetForContextChange()
        await model.load(auth: auth)
        let shown = model.displayThreads.map(\.id)
        #expect(!shown.isEmpty)

        answer.resume()
        await opening.value
        #expect(model.scope == picked)
        #expect(model.selectedChapter?.id == (duringTheIndex ? 12 : nil))
        #expect(model.displayThreads.map(\.id) == shown)
        #expect(model.phase == .loaded)
    }

    @Test func chapterIntentFallsBackToAllWhenTheIndexIsEmpty() async {
        let auth = Self.makeAuth()
        await auth.login(username: "alice", password: "password")
        let model = Self.makeModel(focusesChapter: true, chapters: [])

        await model.loadInitial(auth: auth)

        #expect(model.scope == .all)
        #expect(model.selectedChapter == nil)
        #expect(model.phase == .loaded)
    }

    @Test func composeIntentOpensTheComposerForASignedInSession() async {
        let auth = Self.makeAuth()
        await auth.login(username: "alice", password: "password")
        let model = Self.makeModel(composes: true)

        await model.loadInitial(auth: auth)

        #expect(model.phase == .loaded)
        #expect(model.composerContext != nil)
        // The intent is one-shot: a later manual reload must not re-open it.
        model.closeComposer()
        await model.load(auth: auth, forceRefresh: true)
        #expect(model.composerContext == nil)
    }

    @Test func composeIntentIsInertWhenSignedOut() async {
        let auth = Self.makeAuth()
        let model = Self.makeModel(composes: true)

        await model.loadInitial(auth: auth)

        #expect(model.phase == .loaded)
        #expect(model.composerContext == nil)
    }
}
