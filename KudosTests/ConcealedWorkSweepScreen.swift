#if os(iOS)

import SwiftUI
@testable import Kudos

/// Production roots for the work routes in DemoLibrary and the presentations in
/// T-600. Load fixture data directly so these arguments work in a plain test host.
enum ConcealedWorkSweepScreen: String, CaseIterable, Sendable {
    case home, homeReadingNow, newChapters, library, readingNow, finished, downloaded, wantToRead
    case libraryFilters, sharedFacetCount, libraryQueueCard, libraryQueueLedger
    case queueOrganizer, queueOrganizerSearch, addToQueueList, editQueue, queueSources
    case history, favorites, favoriteAuthors, favoriteFandoms, favoriteTags, recentlyDeleted, queueStorage
    case queue, queueSortNew, collection, collectionReorder, insights
    case localSearch, localSearchQueries, localFandomChips, browseRoot, browseFandomList, tagWorks, remoteResultsRow, remoteCover
    case waiting, waitingPush, following, followingPush, homeSubscriptionsPreview, newToYou
    case localDetails, pairedDetails, remoteDetails, linkedWork, myCopy
    case reader, linkedReader, restoreReader, remoteReader
    case readerContents, readerDisplay, readerFind
    case comments, commentsSheet, commentsChapterPicker, commentThread, commentComposer, commentFormatting
    case addToQueue, addToCollection, downloadedDate, export, exportShare, stoppedReading, readerResponse
    case downloadAccessory, importResult
    case bookmarkComposer
    case workEdit, chapterList, chapterEdit, editTags, editTagValues, orphan
    case seriesReorder, seriesRemove
    case studioDetails, studioFiles, studioStoryNote, studioEditor, studioNotes, studioComment
    case studioPostChapter, studioPostDraft, studioChapterPreview, studioDraftPreview

    enum Origin { case local, linked, remote }

    static let queueScreens: [Self] = [
        .queue, .queueSortNew, .libraryQueueCard, .libraryQueueLedger, .queueOrganizer, .addToQueue,
        .addToQueueList, .editQueue, .queueSources, .queueStorage
    ]

    static let independentlyDrivenScreens: [Self] = [
        .libraryFilters, .sharedFacetCount, .localFandomChips, .localSearchQueries,
        .queueOrganizerSearch, .browseRoot, .browseFandomList
    ]

    var favoriteScope: LibrarySectionListView.FavoriteScope? {
        switch self {
        case .favoriteAuthors: .authors
        case .favoriteFandoms: .fandoms
        case .favoriteTags: .tags
        default: nil
        }
    }

    var origin: Origin {
        switch self {
        case .remoteDetails, .tagWorks, .remoteResultsRow, .remoteCover, .newToYou,
             .waiting, .waitingPush, .following, .followingPush, .homeSubscriptionsPreview,
             .readerResponse, .comments, .commentsSheet, .commentsChapterPicker, .commentThread,
             .commentComposer, .commentFormatting,
             .bookmarkComposer, .studioComment:
            .remote
        case .newChapters, .insights, .pairedDetails, .linkedWork, .linkedReader, .remoteReader, .workEdit, .chapterList,
             .downloadAccessory, .importResult,
             .chapterEdit, .editTags, .editTagValues, .orphan, .seriesReorder, .seriesRemove, .studioDetails,
             .studioFiles, .studioStoryNote, .studioEditor, .studioNotes, .studioPostChapter, .studioPostDraft,
             .studioChapterPreview, .studioDraftPreview:
            .linked
        default:
            .local
        }
    }

    @MainActor
    var openingAttempts: Int {
        switch self {
        case .exportShare: 24
        case .readerContents, .readerDisplay, .readerFind: 12
        default: control == nil ? 3 : 12
        }
    }

    var opensReaderChapter: Bool {
        switch self {
        case .reader, .linkedReader, .remoteReader: true
        default: false
        }
    }

    var isSheet: Bool {
        switch self {
        case .linkedWork, .myCopy, .commentsSheet, .commentComposer, .commentFormatting, .collectionReorder,
             .queueSortNew, .addToQueue, .addToQueueList, .editQueue, .queueSources,
             .addToCollection, .downloadedDate, .export, .exportShare,
             .stoppedReading, .readerResponse,
             .orphan, .studioPostChapter, .studioPostDraft, .studioChapterPreview, .studioDraftPreview, .importResult:
            true
        default:
            false
        }
    }

    var hasCoverPlaceholder: Bool {
        switch self {
        case .home, .homeReadingNow, .newChapters, .library, .readingNow, .finished, .downloaded, .wantToRead,
             .libraryFilters, .sharedFacetCount, .libraryQueueCard, .libraryQueueLedger,
             .queueOrganizer, .queueOrganizerSearch, .addToQueueList, .editQueue, .queueSources,
             .history, .favorites, .recentlyDeleted, .queueStorage, .queue, .queueSortNew, .collection, .localSearch, .tagWorks,
             .favoriteAuthors, .favoriteFandoms, .favoriteTags, .localFandomChips, .localSearchQueries,
             .browseRoot, .browseFandomList,
             .remoteResultsRow, .remoteCover, .waiting, .following, .newToYou, .insights, .downloadAccessory,
             // T-612: the reorder sheet lists only works that can be acted on; a covered one keeps its slot unlisted.
             .collectionReorder: false
        default: true
        }
    }

    @MainActor
    var revealedText: String {
        switch self {
        case .reader, .linkedReader, .remoteReader, .commentThread, .chapterEdit, .studioEditor:
            ConcealedWorkSweepFixture.chapter
        case .restoreReader: "Couldn't Open Reader"
        case .remoteCover, .studioDetails: ConcealedWorkSweepFixture.compactTitle
        case .readerDisplay: "Themes & Settings"
        case .readerFind: "Find in Work"
        case .export: "Include Cover"
        case .addToCollection: "Add to Collection"
        case .addToQueue: "Add to Queue"
        case .libraryQueueCard, .libraryQueueLedger, .queueOrganizer, .addToQueueList, .editQueue, .queueSources:
            ConcealedWorkSweepFixture.queueName
        case .favoriteAuthors: ConcealedWorkSweepFixture.author
        case .favoriteFandoms: ConcealedWorkSweepFixture.fandom
        case .favoriteTags: ConcealedWorkSweepFixture.tag
        case .editTags: "Edit Tags"
        case .workEdit: "Edit Work"
        case .orphan: "Orphan"
        case .insights: "Reading Insights"
        case .studioPostChapter: "Post Chapter"
        case .studioPostDraft: "Post a New Work"
        case .commentComposer: ConcealedWorkSweepFixture.summary
        case .commentFormatting: "Formatting"
        case .commentsChapterPicker: "Browse Comments by Chapter"
        case .myCopy: "Private to this device"
        case .exportShare: ConcealedWorkSweepFixture.title
        case .studioNotes: "Story Notes"
        case .studioStoryNote: "New Story Note"
        case .editTagValues: ConcealedWorkSweepFixture.fandom
        case .studioChapterPreview, .studioDraftPreview: ConcealedWorkSweepFixture.summary
        default: ConcealedWorkSweepFixture.title
        }
    }

    @MainActor
    var queueSummaryAnchor: String? {
        switch self {
        case .libraryQueueCard, .libraryQueueLedger, .queueOrganizer, .addToQueueList, .editQueue, .queueSources:
            ConcealedWorkSweepFixture.queueName
        default: nil
        }
    }

    @MainActor
    var opensNestedSheet: Bool {
        self != .editTagValues && self != .waitingPush && self != .followingPush && control != nil
    }

    @MainActor
    var matchesControlSubstring: Bool { self == .waitingPush }

    @MainActor
    var additionalRevealedText: String? {
        switch self {
        case .libraryQueueLedger: "1 in progress"
        // The parent also shows the fandom. Only the pushed editor has this count.
        case .editTagValues: "1 chosen"
        case .myCopy: ConcealedWorkSweepFixture.myCopyQueue
        case .localSearch: "Tag: \(ConcealedWorkSweepFixture.tag)"
        case .downloadAccessory: "paced for AO3"
        case .importResult: "Read Now"
        case .waitingPush, .followingPush: "More Actions"
        case .homeSubscriptionsPreview: "Subscriptions"
        default: nil
        }
    }

    @MainActor
    var control: String? {
        switch self {
        case .commentsChapterPicker: "Browse comments by chapter"
        case .commentFormatting: CommentFormatBar.moreFormattingLabel
        case .exportShare: "Export"
        case .studioNotes: "Notes"
        case .studioStoryNote: "New story note for \(ConcealedWorkSweepFixture.title)"
        case .editTagValues: "Add Fandoms"
        case .waitingPush, .followingPush: ConcealedWorkSweepFixture.title
        default: nil
        }
    }

    @MainActor
    // A case-to-view table. Each switch branch instantiates one production entry point.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func makeView(fixture: ConcealedWorkSweepFixture) -> AnyView {
        switch self {
        case .home:
            AnyView(HomeView())
        case .homeReadingNow:
            push(HomeSectionListView(kind: .readingNow))
        case .newChapters:
            push(HomeSectionListView(kind: .recentlyUpdated))
        case .library, .libraryQueueCard, .libraryQueueLedger, .libraryFilters, .sharedFacetCount:
            AnyView(LibraryView())
        case .readingNow:
            push(LibrarySectionListView(kind: .readingNow))
        case .finished:
            push(LibrarySectionListView(kind: .finished))
        case .downloaded:
            push(LibrarySectionListView(kind: .downloaded))
        case .wantToRead:
            push(LibrarySectionListView(kind: .savedForLater))
        case .history:
            push(LibrarySectionListView(kind: .history))
        case .favorites, .favoriteAuthors, .favoriteFandoms, .favoriteTags:
            push(LibrarySectionListView(kind: .favorites))
        case .recentlyDeleted:
            push(RecentlyDeletedView())
        case .queueStorage:
            push(ReadingQueueStorageView())
        case .queue:
            push(ReadingQueueDetailView(queue: fixture.queue))
        case .queueOrganizer, .queueOrganizerSearch:
            push(AllReadingQueuesGridView())
        case .editQueue:
            AnyView(EditReadingQueueSheet(queue: fixture.queue))
        case .queueSources:
            AnyView(QueueSourcesSheet(queue: fixture.queue, works: [fixture.work], preservedCount: 0) { _ in })
        case .queueSortNew:
            AnyView(QueueSortNewView(
                queue: fixture.queue,
                request: .init(queueID: fixture.queue.id, membershipIDs: fixture.queue.memberships.map(\.id))
            ))
        case .collection:
            push(CollectionDetailView(collection: fixture.collection))
        case .insights:
            push(ReadingInsightsView(libraryWorks: [fixture.work]))
        case .collectionReorder:
            AnyView(CollectionReorderSheet(collection: fixture.collection, works: [fixture.work]))
        case .localSearch:
            push(SearchLocalResultsList(
                query: "cealed tag", matches: .init(works: [fixture.work]), works: [fixture.work],
                isSelecting: .constant(false), selection: .constant([]), onSearchAO3: {}, onSearchFandom: { _ in }
            ))
        case .localSearchQueries, .localFandomChips:
            AnyView(SearchView())
        case .browseRoot:
            push(MediaBrowserView(preloadedCategories: [fixture.browseCategory(for: .browseRoot)]) { _, _ in })
        case .browseFandomList:
            push(FandomListView(
                category: fixture.browseCategory(for: .browseFandomList),
                preloadedFandoms: fixture.browseCategory(for: .browseFandomList).fandoms
            ) { _, _ in })
        case .tagWorks:
            push(TagWorksView(
                request: .init(url: fixture.tagListingURL, title: "Privacy test tag"),
                preloadedPage: .init(works: [fixture.remote], currentPage: 1, totalPages: 1)
            ))
        case .remoteResultsRow:
            push(List { EnrichingAO3WorkRow(work: fixture.remote) })
        case .remoteCover:
            push(CanonicalWorkCoverCard(entry: CanonicalWork(local: nil, remote: fixture.remote)))
        case .waiting:
            push(WaitingListView(updates: [fixture.update], mailSince: nil, unverifiedCount: 0))
        case .waitingPush:
            push(
                WaitingListView(updates: [fixture.update], mailSince: nil, unverifiedCount: 0)
                    .navigationDestination(for: AO3WorkSummary.self) { WorkDetailView(remote: $0) }
            )
        case .following:
            push(FollowingListView(works: [fixture.remote], unfollowed: .constant([])))
        case .followingPush:
            push(
                FollowingListView(works: [fixture.remote], unfollowed: .constant([]))
                    .navigationDestination(for: AO3WorkSummary.self) { WorkDetailView(remote: $0) }
            )
        case .homeSubscriptionsPreview:
            AnyView(HomeView())
        case .newToYou:
            push(NewToYouCardsView(cards: [.init(preview: fixture.remote, source: .author("Privacy test source"))]))
        case .localDetails, .pairedDetails:
            push(LocalWorkDestinationView(destination: .detail(fixture.work, remote: fixture.twin)))
        case .myCopy:
            AnyView(WorkDetailView(myCopyFor: fixture.work))
        case .remoteDetails:
            push(WorkDetailView(remote: fixture.remote))
        case .linkedWork:
            AnyView(LinkedWorkLandingView(workID: fixture.remote.id))
        case .reader, .linkedReader, .restoreReader:
            push(LocalWorkDestinationView(destination: .reader(fixture.work, remote: fixture.twin)))
        case .remoteReader:
            push(RemoteWorkReaderDestination(summary: fixture.remote))
        case .readerContents:
            readerPanel(.readerChapters, fixture: fixture)
        case .readerDisplay:
            readerPanel(.readerDisplay, fixture: fixture)
        case .readerFind:
            readerPanel(.readerFind, fixture: fixture)
        case .comments, .commentsSheet, .commentsChapterPicker:
            push(CommentsView(
                workID: fixture.remote.id, context: fixture.commentsContext,
                isModal: self == .commentsSheet
            ))
        case .commentThread:
            push(fixture.commentThread())
        case .commentComposer, .commentFormatting:
            AnyView(fixture.commentComposer())
        case .addToQueue:
            AnyView(AddToQueueView(work: fixture.work))
        case .addToQueueList:
            AnyView(AddToQueueView(work: fixture.publicWork))
        case .addToCollection:
            AnyView(AddToCollectionView(work: fixture.work))
        case .downloadedDate:
            AnyView(DownloadedDateEditor(work: fixture.work))
        case .downloadAccessory:
            AnyView(DownloadQueueProgressView())
        case .importResult:
            AnyView(fixture.importResult())
        case .export, .exportShare:
            AnyView(WorkEPUBExportSheet(works: [fixture.work]))
        case .stoppedReading:
            AnyView(InsightsStoppedSheet(
                work: fixture.work, discreetMode: false, discreetMasker: .empty, onChanged: {}
            ))
        case .readerResponse:
            AnyView(QualityResponseSheet(work: fixture.remote))
        case .bookmarkComposer:
            fixture.bookmarkComposer()
        case .workEdit:
            push(WorkEditView(form: fixture.workForm))
        case .chapterList:
            push(WritingChaptersView(
                workID: fixture.remote.id, workTitle: fixture.remote.title, workRating: fixture.remote.rating
            ))
        case .chapterEdit:
            push(AddChapterView(
                form: fixture.chapterForm, workTitle: fixture.remote.title, workRating: fixture.remote.rating
            ))
        case .editTags, .editTagValues:
            push(EditTagsView(form: fixture.tagsForm, workTitle: fixture.remote.title))
        case .orphan:
            AnyView(OrphanSheet(target: .work(fixture.remote.id), fallbackTitles: [fixture.remote.title],
                                workRating: fixture.remote.rating, onOrphaned: { _ in }))
        case .seriesReorder:
            push(SeriesReorderView(seriesID: 42, seriesTitle: "Fixture series", rows: [fixture.seriesRow]))
        case .seriesRemove:
            push(SeriesRemoveWorksView(
                seriesID: 42, seriesTitle: "Fixture series", rows: [fixture.seriesRow], onChanged: { _ in }
            ))
        case .studioComment:
            push(StudioCommentsThreadView(commentID: 9001, model: StudioCommentsModel()))
        case .studioDetails:
            push(StudioWorkDetailsView(form: fixture.workForm))
        case .studioFiles, .studioStoryNote:
            push(fixture.studioFiles())
        case .studioEditor, .studioNotes:
            push(fixture.studioEditor())
        case .studioPostChapter, .studioChapterPreview:
            AnyView(fixture.studioPostChapter(showsPreview: self == .studioChapterPreview))
        case .studioPostDraft, .studioDraftPreview:
            AnyView(fixture.studioPostDraft(showsPreview: self == .studioDraftPreview))
        }
    }

    @MainActor
    private func readerPanel(_ panel: AppRouter.Panel, fixture: ConcealedWorkSweepFixture) -> AnyView {
        // Mount the actual presenter so a mounted reader's panel has to conceal
        // itself. BookReaderView would conceal the whole presenter and could
        // hide a regression in the panel's own privacy boundary.
        fixture.router.panel = panel
        return push(ReadiumReaderView(work: fixture.work))
    }

    @MainActor
    private func push(_ content: some View) -> AnyView {
        AnyView(NavigationStack { content })
    }
}

#endif
