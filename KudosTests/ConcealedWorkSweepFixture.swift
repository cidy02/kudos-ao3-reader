#if os(iOS)

import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

@MainActor
final class ConcealedWorkSweepFixture {
    static let title = "ZZQ Concealed Title 7731"
    // Fits both the generated cover and the compact Studio title/value row.
    static let compactTitle = "ZZQ Title 7731"
    static let summary = "ZZQ Concealed Summary 7732"
    static let fandom = "ZZQ Concealed Fandom 7733"
    static let tag = "ZZQ Concealed Tag 7734"
    static let author = "ZZQ Concealed Author 7735"
    static let series = "ZZQ Concealed Series 7736"
    static let chapter = "ZZQ Concealed Chapter 7737"
    static let character = "ZZQ Concealed Character 7738"
    static let relationship = "ZZQ Concealed Relationship 7739"
    static let sharedFandom = "Public Fandom 7720"
    static let queueName = "Privacy sweep queue"
    static let myCopyQueue = "ZZQ Concealed Queue 7746"
    static let rating = "Explicit"
    // A common prefix detects truncation, and the suffixes detect a line break
    // or a rendering of just part of one field (for example, a chart label).
    static let markers = [
        "ZZQ Concealed", "ZZQ Title", "7731", "7732", "7733", "7734", "7735", "7736", "7737", "7738", "7739", "7746",
        "58,267", "58267", "2025-10-28", "28 Oct 2025", "Oct 28, 2025"
    ]

    let gate = PrivacyGate()
    let router = AppRouter()
    let auth: AO3AuthService
    let inbox: AO3InboxModel
    let scanService: SubscriptionScanService
    let tagUpdateStore: FollowedTagUpdateStore
    let work: SavedWork
    let publicWork = SavedWork(title: "Work being added", author: "Public author")
    let remote: AO3WorkSummary
    let collection = WorkCollection(name: "Privacy sweep collection")
    let queue = ReadingQueue(name: ConcealedWorkSweepFixture.queueName)
    let container: ModelContainer
    let directory: URL
    private let defaults: UserDefaults
    private let defaultsName: String
    private let hasLocal: Bool
    private let isLinked: Bool
    private let epubURL: URL?
    private let previousBiometric = UserDefaults.standard.object(forKey: "requireBiometricToReveal")
    private let reportedDownloadFraction: Double
    private let finishDownload = AsyncStream<Void>.makeStream()
    lazy var downloads: DownloadQueue = {
        let release = finishDownload.stream
        let fraction = reportedDownloadFraction
        return DownloadQueue(downloadEPUB: { _, reportProgress in
            reportProgress(fraction)
            for await _ in release {}
            throw CancellationError()
        })
    }()

    init(screen: ConcealedWorkSweepScreen, mode: MaturePrivacyMode = .obscure,
         reportedDownloadFraction: Double = 0.5,
         scanUpdates: [SubscriptionUpdate]? = nil) throws {
        self.reportedDownloadFraction = reportedDownloadFraction
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self, FollowedTag.self,
            TagAlias.self, SavedSeries.self, ChapterUpdateEvent.self, OwnAO3ActionEvent.self
        ])
        container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let id = screen == .studioComment ? 123456 : 9_616_773
        let title = screen == .remoteCover || screen == .studioDetails ? Self.compactTitle : Self.title
        var summary = AO3WorkSummary.subscription(id: id, title: title, authors: [Self.author])
        summary.rating = Self.rating
        summary.summary = Self.summary
        summary.fandoms = [Self.fandom]
        summary.tags = [Self.tag]
        summary.language = "English"
        summary.chapters = "1/2"
        summary.words = 58_267
        summary.kudos = 24
        summary.hits = 876
        summary.dateUpdated = "2025-10-28"
        summary.seriesTitle = Self.series
        summary.seriesPosition = 2
        remote = summary
        hasLocal = screen.origin != .remote
        isLinked = screen.origin == .linked
        work = SavedWork(
            title: title, author: Self.author, summary: Self.summary,
            sourceURL: isLinked ? summary.workURL.absoluteString : ""
        )
        let sessionID = UUID().uuidString
        defaultsName = "ConcealedWorkSweepTests.\(sessionID)"
        guard let defaults = UserDefaults(suiteName: defaultsName) else { throw FixtureError.defaults }
        self.defaults = defaults
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(sessionID, isDirectory: true)
        // Reading Now and Downloaded use the same file-existence predicate as
        // the reader. A metadata-only work never reaches those shelves.
        epubURL = hasLocal && screen != .restoreReader && screen != .downloadAccessory ? work.fileURL : nil

        auth = Self.makeAuth()
        inbox = try Self.makeInbox(screen: screen, summary: summary)
        let scanStore = SubscriptionScanStore(directoryURL: directory, authenticationScope: "fixture")
        let seededUpdates = scanUpdates ?? (
            screen == .homeSubscriptionsPreview
                ? [Self.makeUpdate(for: summary)]
                : []
        )
        if !seededUpdates.isEmpty {
            var scanFile = SubscriptionScanFile.empty(scope: "fixture")
            scanFile.updates = seededUpdates
            try scanStore.save(scanFile)
        }
        scanService = SubscriptionScanService(store: scanStore)
        tagUpdateStore = FollowedTagUpdateStore(directory: nil)
        defaults.set(true, forKey: "hideMatureContent")
        defaults.set(mode.rawValue, forKey: "matureContentMode")
        if screen == .library {
            let arrangement = LibraryPageArrangement.default.settingStyle(.favourites, to: .list)
            defaults.set(arrangement.rawValue, forKey: LibraryPageArrangement.storageKey)
        }
        if screen == .sharedFacetCount {
            let arrangement = LibraryPageArrangement(sections: [.init(id: .favourites, style: .list)], buttons: [])
            defaults.set(arrangement.rawValue, forKey: LibraryPageArrangement.storageKey)
        }
        if screen == .libraryQueueCard || screen == .libraryQueueLedger {
            let arrangement = LibraryPageArrangement(
                sections: [.init(id: .queues, style: screen == .libraryQueueLedger ? .list : .carousel)], buttons: []
            )
            defaults.set(arrangement.rawValue, forKey: LibraryPageArrangement.storageKey)
        }
        if let scope = screen.favoriteScope {
            defaults.set(scope.rawValue, forKey: "library.favorites.scope")
        }
        if screen == .myCopy { queue.name = Self.myCopyQueue }
        configureSavedWork(for: screen)
        let context = container.mainContext
        if hasLocal {
            context.insert(work)
            if screen == .localSearch { WorkSearchIndex.reindex(work) }
            context.insert(collection)
            collection.works = [work]
            context.insert(queue)
            let membership = ReadingQueueMembership(
                queue: queue, work: work, state: screen == .queueSortNew ? .new : .inLine
            )
            context.insert(membership)
            if screen == .sharedFacetCount || screen == .localFandomChips
                || screen == .browseRoot || screen == .browseFandomList {
                if screen != .browseRoot { work.workFandoms.append(Self.sharedFandom) }
                publicWork.workFandoms = [Self.sharedFandom]
                publicWork.workTags = [Self.sharedFandom]
                publicWork.isFavorite = screen != .browseFandomList
                publicWork.isSaved = true
                publicWork.hasEPUB = true
                publicWork.lastTagRefreshAttemptAt = .now
                if screen == .browseRoot {
                    publicWork.lastReadDate = .now.addingTimeInterval(-60)
                    publicWork.readiumLocator = work.readiumLocator
                }
                WorkSearchIndex.reindex(publicWork)
            }
            if screen == .addToQueueList || screen == .sharedFacetCount || screen == .localFandomChips
                || screen == .browseRoot || screen == .browseFandomList {
                publicWork.rating = "General Audiences"
                context.insert(publicWork)
            }
            WorkSearchIndex.reindex(work)
            if screen == .history {
                context.insert(ReadingSession(
                    workID: work.id, workTitle: Self.title,
                    startedAt: .now.addingTimeInterval(-300), endedAt: .now, durationSeconds: 300,
                    chapterTitle: Self.chapter, endingProgress: 0.25, wordCount: work.wordCount
                ))
            } else if screen == .insights {
                let started = Date()
                // Use the current reading day even when the sweep runs near 4 a.m.
                let sitting = ReadingSession(
                    workID: work.id, ao3WorkID: remote.id, sourceURL: work.sourceURL, workTitle: Self.title,
                    startedAt: started, endedAt: started.addingTimeInterval(300), durationSeconds: 300,
                    chapterTitle: Self.chapter, endingProgress: 0.25, wordCount: work.wordCount
                )
                sitting.reachedStoryChaptersJSON = ChapterTiming.encode(list: [2])
                context.insert(sitting)
            }
        }
        try context.save()
        if screen == .insights {
            let sitting = try #require(try context.fetch(FetchDescriptor<ReadingSession>()).first)
            let posted = sitting.startedAt.addingTimeInterval(-86_400)
            InsightsEventStore.recordChapters(
                ao3WorkID: remote.id, workID: work.id, previous: 1, posted: 2,
                detectedAt: posted, postedDate: posted, in: container
            )
        }

        if let epubURL {
            let data = try EPUBBuilder.archive(
                metadata: .init(
                    title: work.title, author: Self.author, summary: Self.summary,
                    sourceURL: work.sourceURL, subjects: work.workTags
                ),
                chapters: [.init(title: Self.chapter, bodyXHTML: "<h1>\(Self.chapter)</h1><p>\(Self.summary)</p>")]
            )
            try FileManager.default.createDirectory(
                at: epubURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: epubURL, options: .atomic)
        }
        UserDefaults.standard.set(false, forKey: "requireBiometricToReveal")
    }

    private func configureSavedWork(for screen: ConcealedWorkSweepScreen) {
        work.ao3WorkID = isLinked ? remote.id : nil
        work.rating = Self.rating
        work.workFandoms = [Self.fandom]
        work.workFreeforms = [Self.tag]
        work.workTags = [Self.fandom, Self.tag]
        if screen == .libraryFilters {
            work.workCharacters = [Self.character]
            work.workRelationships = [Self.relationship]
            work.workTags += [Self.character, Self.relationship]
        }
        work.workTagsFetched = true
        // Render the cached work. Opening a fixture must never fetch metadata from AO3.
        work.lastTagRefreshAttemptAt = .now
        work.language = remote.language
        work.chapters = remote.chapters
        work.wordCount = remote.words ?? 0
        work.dateUpdated = remote.dateUpdated
        work.seriesTitle = Self.series
        work.seriesPosition = 2
        work.chapterWordCounts = [work.wordCount]
        work.isSaved = true
        work.isFavorite = true
        work.isFinished = screen == .finished
        // No file is written for this screen. `hasEPUB` defaults to true, and the
        // queue then skips the work, so the concealed title never becomes current.
        if screen == .downloadAccessory { work.hasEPUB = false }
        // Queue Storage goes by the work's own mark, which adding it to a queue sets.
        if screen == .queueStorage { work.isQueuedForLater = true }
        if screen == .newChapters {
            work.chapters = "2/3"
            work.knownChapterCount = 1
        }
        work.lastReadDate = .now
        work.readiumLocator = """
        {"href":"OEBPS/chapter-1.xhtml","type":"application/xhtml+xml",
        "title":"\(Self.chapter)","locations":{"totalProgression":0.25}}
        """
        if screen == .recentlyDeleted {
            work.isPendingDeletion = true
            work.deletedAt = .now
            work.permanentDeletionScheduledAt = .now.addingTimeInterval(86_400)
        }
    }

    func readingTime(for screen: ConcealedWorkSweepScreen) -> String? {
        // With one member the collection or queue total identifies that
        // work's reading time, even while the row is covered.
        switch screen {
        case .collection, .libraryQueueCard, .libraryQueueLedger, .queueOrganizer, .addToQueueList:
            ReadingQueueFacts.readingTimeEstimate(wordCount: work.wordCount)
        case .queue, .editQueue, .queueSources:
            ReadingQueueFacts.remainingMinutes(for: [work])
                .flatMap { ReadingQueueFacts.readingTimeEstimate(minutes: $0) }
        default:
            nil
        }
    }

    func forbiddenReadingTimes(for screen: ConcealedWorkSweepScreen) -> [String] {
        switch screen {
        case .library, .libraryQueueCard, .libraryQueueLedger, .queue, .queueSortNew, .queueOrganizer,
             .addToQueue, .addToQueueList, .editQueue, .queueSources:
            return [readingTime(for: .libraryQueueCard), readingTime(for: .queue)].compactMap { $0 }
        default:
            return [readingTime(for: screen)].compactMap { $0 }
        }
    }

    private static func makeAuth() -> AO3AuthService {
        let username = "privacy-sweep-fixture"
        let session = AO3Session(username: username, cookies: [
            // The signed-in Comments path requires an authenticated request.
            // This cookie lets sign-in complete but cannot authorize a work URL.
            AO3StoredCookie(name: AO3RequestDefaults.sessionCookieName, value: "stub", path: "/privacy-sweep-fixture")
        ])
        return AO3AuthService(
            vault: MemoryAO3SessionVault(),
            loginPerformer: MockAO3LoginPerformer(result: .success(session)),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    private static func makeInbox(
        screen: ConcealedWorkSweepScreen, summary: AO3WorkSummary
    ) throws -> AO3InboxModel {
        if screen == .studioComment {
            let url = try #require(Bundle(for: BundleAnchor.self).url(
                forResource: "ao3_inbox_manage", withExtension: "html"
            ))
            let html = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "My Great Fic", with: Self.title)
            let workContext = AO3CommentsWorkContext(remote: summary)
            return AO3InboxModel(
                workContextLoader: { _, _ in workContext },
                pageLoader: { _, _, _, _, _ in .init(html: html, isStale: false) }
            )
        } else {
            return AO3InboxModel()
        }

    }

    var target: WorkPrivacyTarget {
        .work(CanonicalWork(local: hasLocal ? work : nil, remote: isLinked || !hasLocal ? remote : nil))
    }

    var twin: AO3WorkSummary? { isLinked ? remote : nil }

    func prepare(_ screen: ConcealedWorkSweepScreen) async throws {
        switch screen {
        case .downloadAccessory:
            let context = container.mainContext
            let first = DownloadQueue.Item(id: remote.id, title: work.title, sourceURL: remote.workURL,
                                           isComplete: true, seriesURL: "", rating: work.rating)
            let second = DownloadQueue.Item(id: remote.id + 1, title: "Next work", sourceURL: nil,
                                            isComplete: true, seriesURL: "", rating: "General Audiences")
            downloads.enqueue([first, second], into: context)
        case .tagWorks:
            await auth.restoreSession()
            try #require(auth.status == .signedOut)
        case .comments, .commentsSheet, .commentsChapterPicker, .studioComment:
            await auth.login(username: "privacy-sweep-fixture", password: "fixture")
            try #require(auth.isLoggedIn)
            try #require((try? auth.authenticatedRequest(for: remote.workURL)) == nil)
            if screen == .studioComment {
                inbox.syncAuthenticationContext(auth: auth)
                await inbox.refresh(auth: auth)
                try #require(inbox.items.contains { $0.id == 9001 && $0.workID == remote.id })
            }
        default: break
        }
    }

    func reveal() {
        target.reveal(using: gate)
    }

    func setHideMature(_ enabled: Bool) {
        defaults.set(enabled, forKey: "hideMatureContent")
    }

    func cleanUp() {
        downloads.cancel()
        finishDownload.continuation.finish()
        UserDefaults.standard.set(previousBiometric, forKey: "requireBiometricToReveal")
        defaults.removePersistentDomain(forName: defaultsName)
        if let epubURL { try? FileManager.default.removeItem(at: epubURL) }
        try? FileManager.default.removeItem(at: directory)
    }

    func root(for screen: ConcealedWorkSweepScreen, content override: AnyView? = nil) -> AnyView {
        let content = override ?? screen.makeView(fixture: self)
        let presentation = screen.isSheet
            ? AnyView(Color.clear.sheet(isPresented: .constant(true)) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .presentationDetents([.large])
            })
            : content
        return root(hosting: presentation)
    }

    func root(hosting content: some View) -> AnyView {
        AnyView(content
            .environment(router)
            .environment(gate)
            .environment(ThemeManager())
            .environment(auth)
            .environment(inbox)
            .environment(downloads)
            .environment(ActionToastCenter())
            .environment(ReaderSpeechController())
            .environment(scanService)
            .environment(tagUpdateStore)
            .environment(MailSubscriptionDriver(
                credentialsVault: KeychainMailCredentialsVault(service: defaultsName),
                store: FileSubscriptionUpdateStore(directoryURL: directory)
            ))
            .modelContainer(container)
            .defaultAppStorage(defaults)
            .preferredColorScheme(.light))
    }

    func importResult() -> some View {
        let notice = ExternalFileImport.successNotice(for: (.imported(work), .html))
        return ExternalImportResultView(notice: notice, onDone: {}, onRead: { _ in })
    }

    func appRoot(externalImport: ExternalFileImport) -> some View {
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: FolderSyncOnboardingState.permanentlyDismissedKey)
        return ContentView(externalImport: externalImport, auth: auth)
            .modelContainer(container)
            .defaultAppStorage(defaults)
    }

    func browseCategory(for screen: ConcealedWorkSweepScreen) -> AO3MediaCategory {
        if screen == .browseRoot {
            return AO3MediaCategory(
                name: "TV Shows",
                fandoms: [
                    AO3Fandom(name: "Catalog Alpha", workCount: 50_000),
                    AO3Fandom(name: "Catalog Beta", workCount: 40_000),
                    AO3Fandom(name: "Catalog Gamma", workCount: 30_000),
                    AO3Fandom(name: Self.sharedFandom, workCount: 200),
                    AO3Fandom(name: Self.fandom, workCount: 100),
                ]
            )
        }
        return AO3MediaCategory(
            name: "TV Shows",
            fandoms: [
                AO3Fandom(name: Self.sharedFandom, workCount: 1_000),
                AO3Fandom(name: Self.fandom, workCount: 500),
            ]
        )
    }

    var tagListingURL: URL {
        remote.workURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tags").appendingPathComponent("privacy-test-tag").appendingPathComponent("works")
    }

    var commentsContext: AO3CommentsWorkContext { .init(remote: remote) }

    var workForm: AO3WorkForm {
        AO3WorkForm(
            kind: .edit, workID: remote.id, actionURL: remote.workURL, httpMethodOverride: "patch",
            csrfToken: "privacy-test", isDraft: false, isPosted: true,
            title: remote.title, rating: Self.rating, fandoms: [Self.fandom],
            additionalTags: [Self.tag], summary: Self.summary
        )
    }

    var chapterForm: AO3ChapterForm {
        AO3ChapterForm(
            workID: remote.id, chapterID: remote.id + 1, actionURL: remote.workURL,
            httpMethodOverride: "patch", csrfToken: "privacy-test", title: Self.chapter,
            summary: Self.summary, content: Self.summary
        )
    }

    var seriesRow: AO3SeriesWorkRow {
        .init(
            workID: remote.id, serialWorkID: remote.id + 2, title: Self.title,
            position: 2, words: remote.words, dateText: remote.dateUpdated,
            rating: Self.rating, sourceWorkID: remote.id
        )
    }

    var tagsForm: AO3EditTagsForm {
        .init(
            workID: remote.id, actionURL: remote.workURL, httpMethodOverride: "patch",
            csrfToken: "privacy-test", tags: workForm.tagSet
        )
    }

    var update: SubscriptionUpdate {
        Self.makeUpdate(for: remote)
    }

    private static func makeUpdate(for remote: AO3WorkSummary) -> SubscriptionUpdate {
        .init(
            uid: 1, workID: UInt64(remote.id), chapterID: UInt64(remote.id + 1), chapterNumber: 1,
            isNewWork: false, isContested: false, isAnchoredToWork: true,
            workTitle: Self.title, author: Self.author, at: .now, source: .work, rating: Self.rating
        )
    }

    var comment: AO3Comment {
        .init(id: 1, author: Self.author, isGuest: false, chapterLabel: Self.chapter, bodyText: Self.summary)
    }

    func commentThread() -> some View {
        let model = CommentsModel(
            workID: remote.id, workContext: commentsContext,
            pageLoader: { [comment] _, _, _, _ in .init(comments: [comment]) }
        )
        return CommentThreadScreen(
            rootID: comment.id, model: model, privacyTarget: { self.target },
            handlers: .noop, onFocusOutsideSubtree: { _ in }
        )
        .task { await model.loadInitial(auth: self.auth) }
    }

    func commentComposer() -> some View {
        let model = CommentsModel(workID: remote.id, workContext: commentsContext)
        model.composerText = Self.summary
        return CommentComposerSheet(model: model, privacyTarget: { self.target })
    }

    func bookmarkComposer() -> AnyView {
        let actions = AO3WorkActionsModel()
        actions.startBookmark(workID: remote.id, auth: auth)
        return AnyView(Color.clear.ao3WorkActions(
            actions, workID: remote.id, auth: auth, privacyTarget: target,
            bookmarkContext: BrowseBoardWorkContext(
                title: remote.title, kicker: Self.fandom, fandoms: remote.fandoms, metadata: remote.authorText
            )
        ))
    }

    func studioFiles() -> some View {
        let item = StudioWorkItem(
            id: "privacy-sweep", localWork: nil, localChapters: [], storyNotes: [], chapterExcerpts: [:],
            ao3PostedWork: remote, ao3DraftWork: nil, ao3DraftDaysLeft: nil
        )
        return StudioWorkFilesView(work: item, store: WritingDocumentStore(root: directory))
    }

    func studioEditor() -> some View {
        ChapterEditorScreen(
            workTitle: Self.title, chapterNumber: 1, chapterTitle: .constant(Self.chapter),
            summary: .constant(Self.summary), notesBefore: .constant(""), notesAfter: .constant(""),
            content: .constant(Self.summary), recoveryTarget: "privacy-sweep-\(directory.lastPathComponent)",
            ao3Actions: .init(
                ao3WorkID: remote.id, ao3ChapterID: remote.id + 1, isPosted: true, workRating: Self.rating
            ),
            manuscriptRating: Self.rating, documentStore: WritingDocumentStore(root: directory)
        )
    }

    private var preview: AO3PreviewHTML {
        .init(
            html: "", workID: remote.id, chapterID: remote.id + 1, csrfToken: nil, notice: nil,
            blocks: [.heading(Self.summary)]
        )
    }

    func studioPostChapter(showsPreview: Bool) -> some View {
        StudioPostChapterSheet(
            workID: remote.id, chapterID: remote.id + 1, workTitle: Self.title,
            chapterTitle: .constant(Self.chapter), summary: .constant(Self.summary),
            notesBefore: .constant(""), notesAfter: .constant(""), content: .constant(Self.summary),
            chapterForm: chapterForm, workForm: workForm, editingGeneration: auth.sessionGeneration,
            isLoading: false, preview: showsPreview ? preview : nil
        )
    }

    func studioPostDraft(showsPreview: Bool) -> some View {
        StudioPostNewWorkSheet(
            existingDraftWorkID: remote.id, workTitle: Self.title, chapterTitle: .constant(Self.chapter),
            summary: .constant(Self.summary), notesBefore: .constant(""), notesAfter: .constant(""),
            content: .constant(Self.summary), form: workForm, loadedRating: Self.rating,
            editingGeneration: auth.sessionGeneration, isLoading: false, preview: showsPreview ? preview : nil
        )
    }

    private final class BundleAnchor {}
    private enum FixtureError: Error { case defaults }
}

#endif
