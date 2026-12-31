import OSLog
import SwiftData
import SwiftUI

// The canonical detail screen stays cohesive; section builders live in
// WorkDetailOverviewSections.swift / WorkDetailSections.swift.
// swiftlint:disable file_length

enum LinkedChapterTarget {
    static func spineIndex(
        chapterID: Int, chapters: [AO3ChapterRef], sections: [ReaderSection]
    ) -> Int? {
        guard let position = chapters.first(where: { $0.id == chapterID })?.position else { return nil }
        return sections.spineIndex(forStoryChapter: position)
    }
}

/// The single, canonical work-detail screen — used for **every** work the app can open,
/// whether it's a locally saved work or a remote AO3 summary (Home, Library, Browse,
/// Search, Bookmarks, AO3 lists, …). There is no separate "compact" remote detail.
///
/// Identity, Read/Resume and actions sit beside summary and details when the
/// iOS container fits two independently scrolling regions; narrow containers
/// keep the continuous page. Local state lives in the My copy sheet.
///
/// `Read` always opens the reader; it never pushes another detail page. A remote work
/// is resolved to a local `SavedWork` lazily — only when the reader or a management
/// action actually needs it — so merely browsing never imports a work. Once resolved
/// (or if the work is already in the library), the screen reflects its real local state.
struct WorkDetailView: View { // swiftlint:disable:this type_body_length
    /// Where the work came from. A `.remote` summary is resolved to a local record on
    /// demand; a `.saved` work is already local.
    enum Source: Hashable {
        case saved(SavedWork)
        case remote(AO3WorkSummary)
    }

    let source: Source
    let linkedChapterID: Int?
    /// True only for the title-pill sheet the reader itself presents (A2).
    /// That sheet's `WorkDetailView` is always the reader's *own* work, so
    /// `read()` has nothing useful to push — it dismisses back to the live
    /// reader underneath instead of stacking a second reader on top of it.
    private let openedFromReader: Bool
    private let isLibraryPane: Bool
    private let showsToolbarActions: Bool
    private let savedTwin: AO3WorkSummary?
    private var presentsMyCopyDirectly = false
    private var privacy = WorkPresentationPrivacy()
    @State private var recordedSeriesView = false

    init(
        work: SavedWork,
        remote: AO3WorkSummary? = nil,
        openedFromReader: Bool = false,
        linkedChapterID: Int? = nil,
        isLibraryPane: Bool = false,
        showsToolbarActions: Bool = true
    ) {
        source = .saved(work)
        savedTwin = remote
        self.openedFromReader = openedFromReader
        self.linkedChapterID = linkedChapterID
        self.isLibraryPane = isLibraryPane
        self.showsToolbarActions = showsToolbarActions
        if isLibraryPane {
            _storedLocalWork = State(initialValue: work)
            _localWorkWasStored = State(initialValue: work.modelContext != nil)
        }
    }

    init(remote: AO3WorkSummary, linkedChapterID: Int? = nil) {
        source = .remote(remote)
        savedTwin = nil
        openedFromReader = false
        isLibraryPane = false
        showsToolbarActions = true
        self.linkedChapterID = linkedChapterID
    }

    /// Hosts the My Copy sheet without putting Work Detail's own privacy cover in front of it.
    init(myCopyFor work: SavedWork) {
        self.init(work: work, isLibraryPane: true)
        presentsMyCopyDirectly = true
    }

    @Environment(\.modelContext) var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workCardTransitionNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.layoutDirection) var detailLayoutDirection
    @Environment(AppRouter.self) var router
    @Environment(PrivacyGate.self) var gate
    @AppStorage("hideMatureContent") var hideMature = true
    @AppStorage("matureContentMode") var matureMode: MaturePrivacyMode = .obscure
    @Environment(ThemeManager.self) private var themeManager
    @Environment(AO3AuthService.self) var auth
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Environment(\.queueMembershipOrigin) private var queueOrigin
    @Environment(\.duoLayout) private var duoLayout
    @Query(sort: \Tag.name) var allTags: [Tag]
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var allWorks: [SavedWork]

    @ScaledMetric(relativeTo: .subheadline) var myCopyRowTitleSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .footnote) var myCopyValueSize: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) var myCopyActionSize: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) var tagChipSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .body) private var myCopyTitleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .caption) private var myCopySubtitleSize: CGFloat = 12

    /// The resolved local record: the saved work itself, an existing library match for
    /// a remote summary, or the record created when a remote work is imported on tap.
    @State private var storedLocalWork: SavedWork?
    @State private var localWorkWasStored = false
    @State private var linkedChapterIsMissing = false
    /// The library record on show. Nil once something else dropped it (a series download
    /// that got no copy for a work opened meanwhile): reading a deleted model is a crash.
    var localWork: SavedWork? {
        get { localWorkWasStored && storedLocalWork?.modelContext == nil ? nil : storedLocalWork }
        nonmutating set {
            storedLocalWork = newValue
            localWorkWasStored = newValue?.modelContext != nil
        }
    }
    /// Own taps only: opening a favorite, or a sync changing it, plays no haptic.
    @State private var favoriteToggles = 0
    @State private var refreshedRemote: AO3WorkSummary?
    /// Published date parsed by a remote pull-to-refresh. `AO3WorkSummary`
    /// doesn't carry it, so it's kept screen-local rather than widening the
    /// shared summary model (no extra request — same fetched work page).
    @State private var refreshedPublished: String?
    @State private var resolvedExisting = false
    @State private var loadedLocalMetadata = false
    /// T-573: whether the EPUB has art of its own; the Cover choice is offered only then.
    @State private var hasEmbeddedArt = false
    @AppStorage("useEmbeddedCoverArt") private var useEmbeddedCoverArt = true

    /// Drives artboard 1a screen 2 — everything this device holds about the
    /// work, behind the My copy row at the foot of the page.
    @State var showingMyCopy = false
    @State var showingDownloadedDateEditor = false
    /// The same editor, opened from the page's My copy card. A separate flag from
    /// the sheet's own: both presenters would otherwise answer to one value.
    @State var showingPageDateEditor = false
    /// The My copy card's "Your tags · Add".
    @State var showingAddTag = false
    /// Long summaries start collapsed; this is the Show More toggle.
    @State var summaryExpanded = false
    @State var summaryClampedHeight: CGFloat = 0
    @State var summaryFullHeight: CGFloat = 0
    @AppStorage("workDetailTagsExpanded") var tagsExpanded = false
    @AppStorage("workDetailSeriesExpanded") var seriesExpanded = false
    @AppStorage("workDetailMyCopyExpanded") var myCopyExpanded = false

    @State var newTagName = ""
    @State var showingAddToCollection = false
    @State private var showingEPUBExport = false
    /// Insights-Stopped's sheet, from the ••• menu (T-610).
    @State private var showingStopped = false
    /// Which control asked for each sheet, so it grows out of that one.
    @State var sheetAskers = SheetAskers<WorkDetailSheet, WorkDetailSheetOrigin>()
    @Namespace private var sheetOriginSpace
    @State var working = false // a download / import is in flight
    @State var loadError: String?
    /// After an Update from inside the open book, which stays as it was opened.
    @State private var openBookNote: String?
    /// Ready on the first frame unless a Debug launch is holding the skeleton.
    @State private var detailHandoffPhase = WorkDetailDebugDelay.phase(
        forDelay: WorkDetailDebugDelay.seconds
    )
    #if os(iOS)
    @State var seriesLoadError: String?
    #else
    // macOS retains its existing single status channel.
    var seriesLoadError: String? {
        get { loadError }
        nonmutating set { loadError = newValue }
    }
    #endif
    @State private var readerWork: SavedWork? // non-nil → push the reader
    @State private var readerInitialSpineIndex: Int?
    /// A chapter link's chapter number, for the HTML reader (phone test build).
    @State private var readerInitialHTMLChapter: Int?
    /// Redraws the copy menu: the choice is kept outside SwiftData.
    @State private var copyChoiceRevision = 0
    /// The speaker button's push: the reader starts Read Aloud once the book is ready.
    @State private var readerStartsReadAloud = false
    /// The HTML reader (phone test build) opens on its Contents for the Contents button.
    @State private var readerOpensContents = false
    @State var queuingSeries = false
    @State var showingAddToQueue = false
    /// A sheet one of My copy's own rows asked for. My copy covers the page, and a page
    /// that already presents a sheet can't present a second one: those rows did nothing.
    @State var sheetOverMyCopy: WorkDetailSheet?
    @State private var pendingDelete: SavedWork?
    @State private var confirmingRedundantRebuild = false
    @State private var showingSeriesQueuePrompt = false
    @State var preservingSeries = false
    @State private var seriesPreservationTask: Task<Void, Never>?
    @State private var seriesPreservationProgress: ReadingQueueService.SeriesPreservationResult?
    @State private var seriesPrompt: ReadingQueueService.SeriesPreservationPrompt?
    @State var queueNotice: String?
    // Non-private: the Overview section's ON AO3 chips drive the same model
    // the toolbar menu does, so both surfaces share one in-flight state.
    @State var workActions = AO3WorkActionsModel()

    @AppStorage("autoPreserveSmallSeriesOnSaveForLater")
    private var autoPreserveSmallSeriesOnSaveForLater = false
    @AppStorage("autoPreserveSeriesWorkThreshold")
    private var autoPreserveSeriesWorkThreshold = 5
    /// 1ab's Downloads toggle. Set in Settings; read here, the one place a
    /// subscribe can turn into a download.
    @AppStorage("downloadOnSubscribe") private var downloadOnSubscribe = false
    @AppStorage("confirmBeforeDelete") private var confirmBeforeDelete = true

    // MARK: - Source helpers

    /// The original remote summary, when this detail was opened from an AO3 listing.
    var privacyRemote: AO3WorkSummary? { remote ?? savedTwin }

    private var sourceRemote: AO3WorkSummary? {
        if case let .remote(summary) = source { return summary }
        return nil
    }

    /// The currently displayed remote summary. Pull-to-refresh can replace this
    /// value in memory without importing/saving a browsed work.
    var remote: AO3WorkSummary? {
        refreshedRemote ?? sourceRemote
    }

    /// Set once, on this view's genuine first `.onAppear` — never updated again, so a
    /// later re-appearance (e.g. Back from a pushed Author Profile revealing this view)
    /// is never mistaken for a fresh, possibly-spurious push.
    @State private var appearedAt: Date?
    #if DEBUG
    @State private var didApplyDebugLaunchSheets = false
    #endif

    private func dismissIfAuthorBylineConflict() {
        guard !isLibraryPane, router.shouldSuppressCardNavigation else { return }
        // Only a same-touch race at this view's own genuine push can make it the
        // spurious duplicate `cardNavigationSuppressed` guards against. Without this,
        // tapping this already-settled screen's own author byline flips the same
        // global flag and this handler dismissed the very screen the user is on.
        guard let appearedAt, Date().timeIntervalSince(appearedAt) < 0.5 else { return }
        Task { @MainActor in
            await Task.yield()
            guard router.shouldSuppressCardNavigation else { return }
            dismiss()
        }
    }

    /// A remote work grows out of the cover card it was opened from, as a saved
    /// work already does through `LocalWorkDestinationView` (audit #3). Saved
    /// works pass no namespace here so the transition is never applied twice.
    private var remoteZoom: (key: WorkZoomKey, namespace: Namespace.ID?) {
        switch source {
        case let .remote(summary): (summary.zoomKey, zoomNamespace)
        case let .saved(work): (work.pushedZoomKey, nil)
        }
    }

    @ViewBuilder
    private var detailSurface: some View {
        LoadingHandoff(
            phase: detailHandoffPhase,
            sectionName: "Work",
            waitingOnAO3: false,
            skeleton: { WorkDetailSkeleton() },
            content: { settledDetailSurface },
            failure: { EmptyView() },
            empty: { EmptyView() }
        )
    }

    /// The page once its data is in hand. A saved or already-fetched work takes
    /// the pass-through path, so this is what the screen has always drawn.
    @ViewBuilder
    private var settledDetailSurface: some View {
        let surface = detailContent
            // Rows at their own padding, not the List minimum (L3-FORM-1).
            .environment(\.defaultMinListRowHeight, 0)
            .subjectScreenWash(palette: workPalette, role: .subjectWash)
        if isLibraryPane {
            surface
        } else {
            surface.subjectOwnHeadingChrome(title: displayTitle)
        }
    }

    private var privacyTarget: WorkPrivacyTarget {
        switch source {
        case let .saved(work):
            let live = work.modelContext == nil ? nil : work
            return .work(CanonicalWork(local: live, remote: refreshedRemote ?? savedTwin))
        case let .remote(summary):
            let match = localWork ?? existingWork(forSource: summary.workURL, in: context)
            return .work(CanonicalWork(
                local: match?.isPendingDeletion == true ? nil : match,
                remote: refreshedRemote ?? summary
            ))
        }
    }

    private var isWorkConcealed: Bool { !privacy.allows(privacyTarget) }

    private var savedSource: SavedWork? {
        if case let .saved(work) = source { return work }
        return nil
    }

    @ViewBuilder
    var body: some View {
        if presentsMyCopyDirectly {
            protectedMyCopySheet
        } else {
            workDetailBody
        }
    }

    private var workDetailBody: some View {
        revealedBody
            .workPrivacyBoundary(
                privacyTarget,
                showsClose: !isLibraryPane,
                onConceal: clearPendingWorkActions
            )
        .workCardZoomDestination(remoteZoom.key, in: remoteZoom.namespace)
        .holdsWorkRecords([savedSource, storedLocalWork].compactMap { $0 })
        // Same-touch author byline on a List card can also activate the row's work
        // NavigationLink. Dismiss async — in-transaction dismiss() is often ignored.
        // Only the first appearance can be that spurious push, so only it sets
        // `appearedAt` / runs the check — a later re-appearance (Back from a child)
        // must never re-trigger it.
        .onAppear {
            resolveExistingIfNeeded()
            if !isLibraryPane, appearedAt == nil {
                appearedAt = Date()
                dismissIfAuthorBylineConflict()
            }
        }
        .onChange(of: router.cardNavigationSuppressed) { _, suppressed in
            if suppressed { dismissIfAuthorBylineConflict() }
        }
        // BookReaderView routes to the Readium navigator on iOS, the legacy reader on
        // macOS — so the unified detail opens the right reader on this branch. Kept
        // outside the conceal switch so locking in the background lets BookReaderView
        // conceal itself rather than tearing the pushed reader down.
        .navigationDestination(item: $readerWork) { work in
            BookReaderView(
                work: work, startsReadAloud: readerStartsReadAloud, initialSpineIndex: readerInitialSpineIndex,
                initialStoryChapter: readerInitialHTMLChapter, opensContents: readerOpensContents,
                remote: privacyRemote
            )
        }
    }

    private func clearPendingWorkActions() {
        pendingDelete = nil
        confirmingRedundantRebuild = false
        showingAddTag = false
        showingStopped = false
        workActions.clearBookmarkComposer()
        workActions.showingCommentsScreen = false
        seriesPreservationTask?.cancel()
    }

    private var revealedBody: some View {
        detailSurface
        .refreshable { await refreshDetails() }
        .onAppear {
            #if DEBUG
            if !didApplyDebugLaunchSheets {
                didApplyDebugLaunchSheets = true
                if DebugLaunchRoute.pageRoute?.hasPrefix("mycopy:") == true { showingMyCopy = true }
                if DebugLaunchRoute.takeSheet("addtoqueue") { showingAddToQueue = true }
                if DebugLaunchRoute.takeSheet("addtocollection") { showingAddToCollection = true }
                if DebugLaunchRoute.takeSheet("downloaddate") {
                    showingMyCopy = true
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        showingDownloadedDateEditor = true
                    }
                }
                if DebugLaunchRoute.takeSheet("seriespreserve") {
                    seriesPrompt = ReadingQueueService.seriesPrompt(
                        for: nil, threshold: autoPreserveSeriesWorkThreshold, previewFailed: true
                    )
                    showingSeriesQueuePrompt = true
                }
            }
            #endif
        }
        .task(id: embeddedArtKey) {
            guard let work = localWork, let artURL = work.coverArtURL else { hasEmbeddedArt = false; return }
            let hasArt = await GeneratedCoverArtLoader.shared.image(workID: work.id, fileURL: artURL) != nil
            guard !Task.isCancelled else { return }
            hasEmbeddedArt = hasArt
        }
        #if DEBUG
        .task {
            // `-KudosDebugWorkDetailDelay <seconds>`: the demo library's works are
            // already local, and the network is blocked, so nothing else holds
            // this page on its skeleton. Release builds omit this task.
            let delay = WorkDetailDebugDelay.seconds
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            detailHandoffPhase = .loaded
        }
        #endif
        .task {
            // Resolve an existing library record once (so a browsed work already in the
            // library shows its real saved state), then run the same Work Tags refresh
            // the local detail always did — only when we actually have a local record,
            // so merely viewing a remote work adds no AO3 request. Runs once per open;
            // switching sections re-renders from this already-loaded state without
            // re-fetching anything.
            resolveExistingIfNeeded()
            // The shelf selects its first work on entry. Previewing or changing
            // that selection must use saved metadata and never trigger AO3 traffic.
            guard !isLibraryPane else { return }
            if !openedFromReader, !recordedSeriesView {
                recordedSeriesView = true
                SavedSeriesWeeklyCheck.recordView(
                    seriesID: localWork?.ao3SeriesID ?? ReadingQueueService.ao3SeriesID(from: displaySeriesURL),
                    in: context
                )
            }
            #if DEBUG
            if let workID = ao3WorkID, DebugLaunchRoute.takeSheet("bookmarkform") {
                workActions.startBookmark(workID: workID, auth: auth)
            }
            #endif
            guard !loadedLocalMetadata, let work = localWork else { return }
            loadedLocalMetadata = true
            ReadingQueueService.normalize(work)
            await WorkTags.backfillFromEPUB(for: work, in: context)
            await WorkTags.refreshFromAO3(for: work, in: context)
        }
        // Each closure captures its id, so the page re-reads it when a control asks.
        .sheet(isPresented: $showingAddToCollection) { [origin = sheetAskers[.addToCollection]] in
            addToCollectionSheet.sheetOriginDestination(origin?.rawValue)
        }
        #if os(iOS)
        .sheet(isPresented: $showingEPUBExport) { [origin = sheetAskers[.epubExport]] in
            if let work = localWork {
                WorkEPUBExportSheet(works: [work], remote: privacyRemote)
                    .sheetOriginDestination(origin?.rawValue)
            }
        }
        #endif
        .sheet(isPresented: $showingAddToQueue) { [origin = sheetAskers[.addToQueue]] in
            addToQueueSheet.sheetOriginDestination(origin?.rawValue)
        }
        .sheet(isPresented: $showingMyCopy, onDismiss: { sheetOverMyCopy = nil }) { [origin = sheetAskers[.myCopy]] in
            protectedMyCopySheet
                .sheetOriginDestination(origin?.rawValue)
        }
        .sheet(isPresented: $showingPageDateEditor) { [origin = sheetAskers[.downloadedDate]] in
            if let work = localWork {
                DownloadedDateEditor(work: work, remote: privacyRemote)
                    .sheetOriginDestination(origin?.rawValue)
            }
        }
        .sheet(isPresented: $showingStopped) { [origin = sheetAskers[.stopped]] in
            if let work = localWork {
                Self.stoppedSheet(for: work, remote: privacyRemote)
                    .sheetOriginDestination(origin?.rawValue)
            }
        }
        .alert("Add a tag", isPresented: $showingAddTag) {
            TextField("Tag name", text: $newTagName)
            Button("Add") { addTypedTag() }
            Button("Cancel", role: .cancel) { newTagName = "" }
        } message: {
            Text("Tags are private to this device.")
        }
        .sheet(isPresented: $showingSeriesQueuePrompt) { [origin = sheetAskers[.seriesPrompt]] in
            seriesPromptSheet.sheetOriginDestination(origin?.rawValue)
        }
        .deleteConfirmation(
            for: $pendingDelete,
            title: isWorkConcealed ? "Delete this work?" :
                pendingDelete.map { BrowseBoardCopy.deleteWorkTitle($0.title) } ?? "Delete this work?",
            confirmLabel: "Delete",
            message: { isWorkConcealed ? "" : PreservedWorkService.deleteConfirmationMessage(for: $0) },
            perform: deleteFromLibrary
        )
        .ao3WorkActions(
            workActions, workID: ao3WorkID, auth: auth,
            privacyTarget: privacyTarget, bookmarkContext: bookmarkContext
        )
        .sensoryFeedback(.selection, trigger: favoriteToggles)
        .toolbar {
            if showsToolbarActions { detailToolbar }
        }
        .sheetOriginScope(sheetOriginSpace)
        .screenTint(workPalette)
    }

    @ViewBuilder
    private var detailContent: some View {
        #if os(iOS)
        adaptiveDetailContent
        #else
        List {
            heroSection
            statusSection(error: loadError)
            pageSections
        }
        .cardList()
        #endif
    }

    /// Changes when the EPUB appears, is replaced or removed, so the art check runs again.
    private var embeddedArtKey: String {
        guard let work = localWork else { return "" }
        // `replaceEPUB` rewrites the digest with every file it writes, so no file read is needed here.
        let pictures = work.hasEPUB ? 0 : AO3HTMLLibraryActivity.shared.picturesRevision
        return "\(work.id)|\(work.coverArtURL?.lastPathComponent ?? "")|\(pictures)|\(work.epubDigest)"
    }

    /// T-573: Follow Settings / Work's Art / Generated, saved on the work and applied to every
    /// surface that draws its cover. Offered only when the EPUB has art of its own.
    @ViewBuilder
    private func coverArtChoice(for work: SavedWork) -> some View {
        let following = useEmbeddedCoverArt ? "Work's Art" : "Generated"
        Picker("Cover Art", selection: Binding(
            get: { CoverArtPreference.resolved(work.coverArtPreferenceRaw) },
            set: {
                work.setCoverArtPreference($0)
                context.saveBestEffort(reason: "Saving cover art choice failed")
            }
        )) {
            Text("Follow Settings (\(following))").tag(CoverArtPreference?.none)
            Text("Work's Art").tag(CoverArtPreference?.some(.embedded))
            Text("Generated").tag(CoverArtPreference?.some(.generated))
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .accessibilityHint("Chooses the cover this work uses everywhere in Kudos.")
    }

    // MARK: - Identity and page sections

    /// The work's own hue, the way every other work surface in the app derives
    /// it — primary fandom, else the title. A work page is scoped to a work, so
    /// it takes the work's colour and not `ThemeManager.scopePalette`, which is
    /// what the tab-scoped and account-scoped screens use.
    var workPalette: SubjectPalette {
        themeManager.appTheme.subjectPalette(
            hue: CoverArt.workHue(fandoms: displayFandoms, title: displayTitle)
        )
    }

    /// Version E's identity block: header, the four icon-only symbols, resume card.
    /// Each is its own row on the wash rather than one card, at the page's
    /// 16pt edge.
    var heroSection: some View {
        Section {
            WorkDetailIdentityHeader(
                title: displayTitle,
                authors: displayAuthorList,
                identities: displayAuthorIdentities,
                fandoms: displayFandoms,
                palette: workPalette
            )
            .pageBodyRow(top: WorkDetailPresentation.headingTopInset, gutter: 0)

            // Home's icon-only strip at standard sizes; at accessibility sizes
            // the four symbols become a labelled vertical list (AX5 board).
            if WorkStatusIconGrid.workDetailArrangement(for: dynamicTypeSize) == .verticalList {
                WorkStatusIconGrid(
                    rating: displayRating,
                    categories: displayCategories,
                    warnings: displayWarnings,
                    completion: displayCompletionStatus,
                    tileSize: 22,
                    announcesToVoiceOver: true,
                    arrangement: .verticalList
                )
                .pageBodyRow(top: 14)
            } else {
                WorkStatusIconGrid(
                    rating: displayRating,
                    categories: displayCategories,
                    warnings: displayWarnings,
                    completion: displayCompletionStatus,
                    tileSize: 22,
                    announcesToVoiceOver: true,
                    arrangement: .strip
                )
                .fixedSize(horizontal: true, vertical: false)
                .pageBodyRow(top: 14)
            }

            resumeCardRow
        }
    }

    /// The resume card carries the screen's primary action, so the quick-action
    /// grid no longer opens with a Read tile — two controls for one action, a
    /// thumb-length apart, is a coin toss the reader should not have to make.
    private var resumeCardModel: ResumeCardModel {
        // An HTML place lives outside SwiftData: redraw when it moves (phone test build).
        let _ = AO3HTMLLibraryActivity.shared.revision
        let coverRecipe: GeneratedCoverRecipe = switch source {
        case .saved(let work) where work.modelContext != nil: work.generatedCoverRecipe
        // Deleted for good in another window.
        case .saved:
            savedTwin?.generatedCoverRecipe ?? GeneratedCoverRecipe(id: nil, title: "", author: "", fandoms: [])
        case .remote(let work): localWork?.generatedCoverRecipe ?? work.generatedCoverRecipe
        }
        let opened = localWork?.shelfLastReadDate?.formatted(.relative(presentation: .named))
        // An HTML copy's place has no EPUB locator; an old one would name the wrong chapter.
        let htmlPlace = localWork?.htmlResumePlace
        let epubPlace = localWork.flatMap { $0.usesHTMLPlace ? nil : $0.readiumLocator }
        let chapterProgress: Double? = htmlPlace != nil
            ? htmlPlace?.chapterProgress : epubPlace.flatMap { WorkReadingPosition.chapterProgress(from: $0) }
        let chapterName = htmlPlace?.chapterName ?? epubPlace.flatMap { WorkReadingPosition.title(from: $0) }
        let freshChapters = localWork?.newChapterCount ?? 0
        return ResumeCardModel(
            coverRecipe: coverRecipe,
            title: displayTitle,
            authors: displayAuthorList,
            authorIdentities: displayAuthorIdentities,
            fandoms: displayFandoms,
            rating: displayRating,
            categories: displayCategories,
            warnings: displayWarnings,
            completion: displayCompletionStatus,
            words: displayWords,
            kudos: displayKudos,
            chapters: displayChapters,
            progress: resumeCardReadingProgress,
            chapterProgress: chapterProgress,
            chapterName: chapterName,
            published: displayPublishedDate,
            updated: displayUpdatedDate,
            newChapterCount: freshChapters,
            lastReadLabel: opened
        )
    }

    var resumeCard: some View {
        let label = WorkDetailPresentation.readAction(
            working: working,
            continueReading: WorkDetailPresentation.continuesReading(localWork)
        )
        return WorkDetailResumeCard(
            actionTitle: label.title,
            model: resumeCardModel,
            localWork: localWork,
            isBusy: working,
            action: read,
            // The card shows the speaker on iOS only (macOS has no TTS).
            readAloud: readAloud,
            contents: openContents,
            updateDownload: resumeUpdate
        )
        .downloadDimmed(localWork)
    }

    private var resumeCardRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            resumeCard
            copyChoiceMenu
            if let openBookNote {
                Text(openBookNote).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .pageBodyRow(top: 14)
    }

    /// Phone test build: which copy Read opens, offered only when the work has both an
    /// EPUB and an HTML copy (owner, Dec 25). Each copy keeps its own place.
    @ViewBuilder var copyChoiceMenu: some View {
        let _ = copyChoiceRevision
        // Not over an open reader: Read there goes back to the copy already open.
        if AO3HTMLLibraryGate.isEnabled, !isWorkConcealed, !openedFromReader, let work = localWork,
           work.hasEPUB, FileManager.default.fileExists(atPath: work.fileURL.path),
           AO3HTMLLibraryStore.hasReadableHTML(for: work) {
            let opensHTML = AO3HTMLLibraryStore.opensHTML(forWorkID: work.id)
            Menu {
                Picker("Copy to Open", selection: Binding(
                    get: { opensHTML },
                    set: { chooseCopy(opensHTML: $0, for: work) }
                )) {
                    Text("EPUB copy").tag(false)
                    Text("HTML copy").tag(true)
                }
            } label: {
                Label("Opens: " + (opensHTML ? "HTML copy" : "EPUB copy"), systemImage: "doc.on.doc")
                    .font(.subheadline)
            }
            // Not while a copy is being written: the download checks which copy opens.
            .disabled(working || downloadQueue.isDownloadingCopy(of: work.id))
            .accessibilityLabel("Copy to open")
            .accessibilityValue(opensHTML ? "HTML copy" : "EPUB copy")
            .accessibilityHint("Chooses which downloaded copy Read opens.")
        }
    }

    private func chooseCopy(opensHTML: Bool, for work: SavedWork) {
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        AO3HTMLLibraryStore.setOpensHTML(opensHTML, forWorkID: work.id)
        AO3HTMLLibraryActivity.shared.noteChange()
        copyChoiceRevision &+= 1
    }

    private func openContents() {
        read(openingContents: true)
    }

    private var resumeUpdate: (() -> Void)? {
        guard let work = localWork, work.hasUpdate,
              WorkReaderPreparation.hasReadableEPUB(for: work) || AO3HTMLLibraryStore.hasReadableHTML(for: work)
        else { return nil }
        return updateDownloadedWork
    }

    /// `WorkDetailPresentation.resumeProgress`. A missing in-chapter locator
    /// progression stays nil so the card omits that half.
    private var resumeCardReadingProgress: Double? {
        WorkDetailPresentation.resumeProgress(localWork)
    }

    /// Board 19 is one continuous page; this is the whole of it below the
    /// identity block, in the board's order. (iOS assembles the same blocks in
    /// `WorkDetailLayout`; this is macOS's single list.)
    @ViewBuilder
    private var pageSections: some View {
        statsSection
        summarySection
        tagSections
        seriesSection
        // Provenance lives in the My copy sheet: the page keeps the work itself
        // and the rows of this device's copy that fit on a line.
        myCopySection
        commentsSection
    }

    /// Primary-action feedback follows Read/Resume. In two regions, a series
    /// download error instead follows the series action in the trailing list.
    @ViewBuilder
    func statusSection(error: String?, includesQueueStatus: Bool = true) -> some View {
        let notice = includesQueueStatus ? queueNotice : nil
        let preserving = includesQueueStatus && preservingSeries
        if error != nil || notice != nil || preserving {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if preserving,
                       let progress = seriesPreservationProgress,
                       progress.total > 0 {
                        ProgressView(
                            value: Double(progress.completed),
                            total: Double(progress.total)
                        )
                        .accentFill()
                    }

                    if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                        // An error names its way back, as every other state does.
                        if error.hasPrefix("Refresh failed") {
                            Button("Try Again") { Task { await refreshDetails() } }
                                .font(.footnote.weight(.semibold))
                                .disabled(working)
                        }
                    } else if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                    }

                    if preserving {
                        Button(role: .cancel) {
                            cancelSeriesPreservation()
                        } label: {
                            Label("Cancel Series Preservation", systemImage: "xmark.circle")
                                .font(.footnote)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .cardRow()
            }
        }
    }

    /// My copy covers this page, or stands alone: a sheet its rows ask for opens over it.
    var myCopyIsUp: Bool { presentsMyCopyDirectly || showingMyCopy }

    /// The page and the My copy sheet both present these three, whichever is on top.
    @ViewBuilder
    private var addToCollectionSheet: some View {
        if let work = localWork {
            AddToCollectionView(work: work, remote: privacyRemote)
            #if os(iOS)
                .modifier(ScopeSurfaceAccent())
            #endif
        }
    }

    @ViewBuilder
    private var addToQueueSheet: some View {
        if let work = localWork {
            AddToQueueView(
                work: work,
                origin: queueOrigin ?? ReadingQueueMembershipOrigin(kind: .manual),
                remote: privacyRemote
            )
            #if os(iOS)
                .modifier(ScopeSurfaceAccent())
            #endif
        }
    }

    @ViewBuilder
    private var seriesPromptSheet: some View {
        if let seriesPrompt {
            SeriesPreservationPromptSheet(
                prompt: seriesPrompt,
                autoPreserveSmallSeries: $autoPreserveSmallSeriesOnSaveForLater,
                threshold: autoPreserveSeriesWorkThreshold,
                onOnlyThisWork: closeSeriesPrompt,
                onPreserveSeries: {
                    closeSeriesPrompt()
                    guard !isWorkConcealed else { return }
                    preserveSeriesForLater()
                }
            )
            .workPrivacyBoundary(privacyTarget)
            #if os(iOS)
                .modifier(ScopeSurfaceAccent())
            #endif
        } else {
            ProgressView("Checking series size…")
                .padding()
                .accentFill()
        }
    }

    private func closeSeriesPrompt() {
        showingSeriesQueuePrompt = false
        sheetOverMyCopy = nil
    }

    private var protectedMyCopySheet: some View {
        myCopySheet.workPrivacyBoundary(privacyTarget)
    }

    static func stoppedSheet(for work: SavedWork, remote: AO3WorkSummary?) -> InsightsStoppedSheet {
        InsightsStoppedSheet(work: work, remote: remote) {}
    }

    /// Artboard 1a screen 2. The spec draws it as a sheet over the dimmed page,
    /// titled "My copy · Private to this device" — the distinction the whole
    /// screen turns on, since everything above it on the page is AO3's and
    /// everything in here is this device's.
    ///
    /// Its content is `librarySections`, drawn in 1a's own language: a figure
    /// strip, then small-caps groups of plain rows rather than a card per row.
    private var myCopySheet: some View {
        NavigationStack {
            List { librarySections }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
                // 1a: the sheet names itself, says whose it is, and closes from a
                // round glass x — no bar title, no Done.
                .safeAreaInset(edge: .top, spacing: 0) { myCopyHeaderBar }
                .background(themeManager.appTheme.cardBackdrop.ignoresSafeArea())
            #if !os(macOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        // The work's colour for the checks, links and chips, as on its page.
        .screenTint(workPalette)
        .sheet(isPresented: $showingDownloadedDateEditor) {
            if let work = localWork {
                DownloadedDateEditor(work: work, remote: privacyRemote)
                    .sheetOriginDestination(WorkDetailSheetOrigin.downloaded.rawValue)
            }
        }
        .sheet(item: $sheetOverMyCopy) { sheet in
            switch sheet {
            case .addToCollection: addToCollectionSheet
            case .addToQueue: addToQueueSheet
            case .seriesPrompt: seriesPromptSheet
            case .epubExport, .myCopy, .downloadedDate, .stopped: EmptyView()
            }
        }
        // Its own scope: the page underneath has a Downloaded button with the same id.
        .sheetOriginScope()
        #if !os(macOS)
        .presentationDragIndicator(.visible)
        #endif
    }

    private var myCopyHeaderBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("My copy")
                    .font(.system(size: myCopyTitleSize, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Private to this device")
                    .font(.system(size: myCopySubtitleSize))
                    .foregroundStyle(.secondaryInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: closeMyCopy) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondaryInk)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(themeManager.appTheme.glassFill()))
            }
            .buttonStyle(.plain)
            .layoutFreeHitTarget(action: closeMyCopy)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.top, 21)
        .padding(.bottom, 14)
    }

    private func closeMyCopy() {
        if presentsMyCopyDirectly {
            dismiss()
        } else {
            showingMyCopy = false
        }
    }

    private var bookmarkContext: BrowseBoardWorkContext {
        BrowseBoardWorkContext(
            title: displayTitle,
            kicker: displayFandoms.first,
            fandoms: displayFandoms,
            metadata: BrowseBoardCopy.bookmarkMeta(author: displayAuthor, words: displayWords, chapters: displayChapters)
        )
    }

    // MARK: - Toolbar (favorite + more)

    /// What a sheet asked for by a ••• row grows out of.
    var menuSheetOrigin: WorkDetailSheetOrigin? {
        .menu(onRail: duoLayout.usesSingleRailActionGroup)
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        let fav = localWork?.isFavorite ?? false
        WorkDetailToolbar(
            favorite: AnyView(
                ToolbarIconButton(
                    title: fav ? "Unfavorite" : "Favorite",
                    systemImage: fav ? "star.fill" : "star",
                    // Never nil: a nil tint builds a different button, so the star
                    // could only snap. One button lets it morph (audit #7).
                    tint: fav ? .yellow : themeManager.effectiveTint
                ) {
                    withLocalWork { work in
                        work.isFavorite.toggle()
                        favoriteToggles += 1
                        work.markModified()
                        context.saveBestEffort(reason: "Saving favorite state failed")
                    }
                }
            ),
            more: AnyView(
                Menu {
                    if let id = ao3WorkID {
                        AO3WorkActionsTopRow(
                            workID: id, actions: workActions,
                            onSubscribeSuccess: downloadIfSubscribedWithoutEPUB,
                            onKudosSuccess: markKudosGiven,
                            showsKudosFailure: true,
                            shareURL: ao3URL,
                            hasGivenKudos: localWork?.hasGivenKudos ?? false,
                            bookmarkOrigin: menuSheetOrigin?.rawValue
                        )
                    } else {
                        localWorkTopRow(share: ao3URL ?? localWork.flatMap { WorkShareLink.url(for: $0) })
                    }

                    Section("Library") {
                        localWorkMenuItems(includesQuickToggles: ao3WorkID != nil)
                        if let work = localWork, InsightsStoppedSheet.canOfferStoppedReading(for: work) {
                            Button {
                                guard !isWorkConcealed, InsightsStoppedSheet.canOfferStoppedReading(for: work)
                                else { return }
                                sheetAskers.ask(.stopped, from: menuSheetOrigin)
                                showingStopped = true
                            } label: {
                                Label(InsightsStoppedSheet.menuTitle(for: work), systemImage: "xmark.circle")
                            }
                        }
                        #if os(iOS)
                        if let work = localWork, work.hasEPUB {
                            Button {
                                sheetAskers.ask(.epubExport, from: menuSheetOrigin)
                                showingEPUBExport = true
                            } label: {
                                Label("Export EPUB…", systemImage: "square.and.arrow.up")
                            }
                            .disabled(working)
                        }
                        #endif
                    }

                    if let work = localWork {
                        Section("Cover") {
                            if hasEmbeddedArt { coverArtChoice(for: work) }
                            Button("Shuffle Cover", systemImage: "shuffle") {
                                work.pinCover(salt: work.generatedCoverRecipe.salt + 1)
                                context.saveBestEffort(reason: "Saving shuffled cover failed")
                            }
                            Button("Reset Cover", systemImage: "arrow.counterclockwise") {
                                work.pinCover(salt: 0)
                                context.saveBestEffort(reason: "Resetting cover failed")
                            }
                        }
                    }

                    if let id = ao3WorkID {
                        AO3WorkActionsMenu(
                            workID: id, actions: workActions,
                            workContext: commentsWorkContext,
                            onSubscribeSuccess: downloadIfSubscribedWithoutEPUB,
                            shareURL: ao3URL,
                            hasGivenKudos: localWork?.hasGivenKudos ?? false,
                            showsTopRow: false,
                            commentCount: displayComments
                        )
                    } else if let sourceURL = ao3URL {
                        Button {
                            router.open(sourceURL)
                        } label: {
                            Label("Open Original Source", systemImage: "safari")
                        }
                    }

                    if let work = localWork,
                       let candidate = WorkReconversion.candidate(for: work) {
                        Button {
                            if candidate.isStale {
                                Task { await rebuildFromMenu(work) }
                            } else {
                                confirmingRedundantRebuild = true
                            }
                        } label: {
                            Label("Rebuild from Original", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(working)
                    }

                    if let work = localWork {
                        Button(role: .destructive) {
                            if PreservedWorkService.shouldConfirmDelete(
                                work, settingOn: confirmBeforeDelete
                            ) {
                                pendingDelete = work
                            } else {
                                deleteFromLibrary(work)
                            }
                        } label: {
                            Label("Delete from Library", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("More Actions", systemImage: "ellipsis")
                }
                // Neutral, as every other "…" in the app (`WorkListMoreMenu`).
                .tint(Color.primary)
                // On the button, not the page: its menu's row asked, so the question opens here.
                .confirmationDialog(
                    "Rebuild this work?",
                    isPresented: $confirmingRedundantRebuild,
                    titleVisibility: .visible
                ) {
                    Button("Rebuild") {
                        if let work = localWork { Task { await rebuildFromMenu(work) } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This work already uses the latest way Kudos builds imported files, so rebuilding "
                        + "will probably not change it. Your progress, tags, and collections are kept.")
                }
            ),
            namespace: sheetOriginSpace
        )
    }

    private func rebuildFromMenu(_ work: SavedWork) async {
        guard !isWorkConcealed else { return }
        working = true
        loadError = nil
        queueNotice = nil
        defer { working = false }
        do {
            try await WorkReconversion.reconvert(work, in: context)
            queueNotice = "Rebuilt from original."
        } catch {
            loadError = UserFacingError.message(for: error)
        }
    }

    private func deleteFromLibrary(_ work: SavedWork) {
        guard !isWorkConcealed else { return }
        let outcome = WorkActionUndo.softDelete(work, in: context)
        toastCenter?.show(outcome, in: context)
        Haptics.deleted()
        if !isLibraryPane { dismiss() }
    }

    private func markKudosGiven() {
        guard let work = localWork, work.modelContext != nil else { return }
        work.hasGivenKudos = true
        work.markModified()
        context.saveBestEffort(reason: "Saving kudos state failed")
    }

    // MARK: - Display values (local record first, remote summary fallback)

    var displayTitle: String {
        localWork?.title ?? remote?.title ?? "Untitled"
    }

    var displayAuthor: String {
        if let author = localWork?.author, !author.isEmpty { return author }
        return remote?.authorText ?? ""
    }

    /// Individual author names (for the hero byline and the comments screen's
    /// "Author" badge).
    var displayAuthorList: [String] {
        if let authors = remote?.authors, !authors.isEmpty { return authors }
        if let identities = localWork?.verifiedAuthorIdentities, !identities.isEmpty {
            return identities.map(\.displayName)
        }
        return displayAuthor.isEmpty ? [] : [displayAuthor]
    }

    var displayAuthorIdentities: [AO3AuthorIdentity] {
        if let identities = remote?.authorIdentities, !identities.isEmpty { return identities }
        return localWork?.verifiedAuthorIdentities ?? []
    }

    var displaySummary: String {
        if let summary = localWork?.summary, !summary.isEmpty { return summary.strippingHTML() }
        return remote?.summary ?? ""
    }

    var displayRating: String {
        firstNonEmpty(localWork?.rating, remote?.rating)
    }

    var displayLanguage: String {
        firstNonEmpty(localWork?.language, remote?.language)
    }

    var displayPublishedDate: String {
        firstNonEmpty(localWork?.datePublished, refreshedPublished)
    }

    var displayUpdatedDate: String {
        firstNonEmpty(localWork?.dateUpdated, remote?.dateUpdated)
    }

    /// Warnings / categories / status / stats: prefer the local record's stored values
    /// (canonical once refreshed), falling back to the remote summary while unsaved.
    var displayWarnings: [String] {
        if let warnings = localWork?.workWarnings, !warnings.isEmpty { return warnings }
        return remote?.warnings ?? []
    }

    var displayCategories: [String] {
        if let categories = localWork?.workCategories, !categories.isEmpty { return categories }
        return remote?.categories ?? []
    }

    /// Categorized tag chips: prefer the local record's per-type lists (once the AO3
    /// refresh has run), else the remote summary's (the blurb is grouped too).
    var displayFandoms: [String] {
        if let fandoms = localWork?.workFandoms, !fandoms.isEmpty { return fandoms }
        return remote?.fandoms ?? []
    }

    var displayRelationships: [String] {
        if let relationships = localWork?.workRelationships, !relationships.isEmpty { return relationships }
        return remote?.relationships ?? []
    }

    var displayCharacters: [String] {
        if let characters = localWork?.workCharacters, !characters.isEmpty { return characters }
        return remote?.characters ?? []
    }

    var displayFreeforms: [String] {
        if let freeforms = localWork?.workFreeforms, !freeforms.isEmpty { return freeforms }
        return remote?.tags ?? []
    }

    /// The completion chip. A saved copy uses `SavedWork.completionStatus`, the rule Home and
    /// Library draw, so a complete import with no AO3 id shows the check here too; the remote
    /// flag answers only when the copy can't say.
    var displayCompletionStatus: WorkCompletionStatus {
        WorkDetailPresentation.completionChip(work: localWork, remoteIsComplete: remote?.isComplete)
    }

    // The fresher remote figure first — see `WorkDetailFigures`.
    var displayKudos: Int? {
        WorkDetailFigures.preferred(local: localWork?.kudos, remote: remote?.kudos)
    }

    var displayComments: Int? {
        WorkDetailFigures.preferred(local: localWork?.comments, remote: remote?.comments)
    }

    var displayBookmarks: Int? {
        WorkDetailFigures.preferred(local: localWork?.bookmarks, remote: remote?.bookmarks)
    }

    var displayHits: Int? {
        WorkDetailFigures.preferred(local: localWork?.hits, remote: remote?.hits)
    }

    var displayWords: Int? {
        if let count = localWork?.wordCount, count > 0 { return count }
        return remote?.words
    }

    var displayChapters: String {
        firstNonEmpty(localWork?.chapters, remote?.chapters)
    }

    private func firstNonEmpty(_ first: String?, _ second: String?) -> String {
        if let first, !first.isEmpty { return first }
        return second ?? ""
    }

    /// The AO3 URL for "Open on AO3" / web fallback (local source URL or remote work URL).
    var ao3URL: URL? {
        if let work = localWork, let url = URL(string: work.sourceURL), !work.sourceURL.isEmpty {
            return url
        }
        return remote?.workURL
    }

    /// The AO3 numeric work id (for comments and the More-actions web menu).
    var ao3WorkID: Int? {
        if let id = remote?.id { return id }
        if let id = localWork?.ao3WorkID { return id }
        return WorkTags.ao3WorkID(from: localWork?.sourceURL ?? "")
    }

    /// Work context handed to the native comments screen (Discussion section and
    /// the toolbar's On-AO3 menu share it).
    var commentsWorkContext: AO3CommentsWorkContext {
        AO3CommentsWorkContext(
            title: displayTitle,
            authors: displayAuthorList,
            authorIdentities: displayAuthorIdentities,
            fandoms: displayFandoms, rating: privacyRemote?.rating ?? displayRating, chapters: displayChapters
        )
    }

    // MARK: - Series values

    /// Other downloaded works in the same series, ordered by series position.
    var seriesWorks: [SavedWork] {
        guard let work = localWork, !work.seriesTitle.isEmpty else { return [] }
        // Hide mode leaves a mature work out of this list as out of every other (audit A20-4).
        return allWorks
            .filter { $0.seriesTitle == work.seriesTitle && $0.id != work.id }
            .filter { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
            .sorted { $0.seriesPosition < $1.seriesPosition }
    }

    var displaySeriesTitle: String {
        if let title = localWork?.seriesTitle, !title.isEmpty { return title }
        return remote?.seriesTitle ?? ""
    }

    var displaySeriesPosition: Int {
        localWork?.seriesPosition ?? remote?.seriesPosition ?? 0
    }

    /// Cached AO3 series metadata (part count, word count, completion), populated
    /// once the reader has opened the series page (T-519) — zero extra network traffic.
    var displaySeriesSnapshot: SavedSeriesSnapshot? {
        guard let id = localWork?.ao3SeriesID ?? ReadingQueueService.ao3SeriesID(from: displaySeriesURL),
              let saved = SavedSeriesStore.series(for: id, in: context) else { return nil }
        return saved.snapshot
    }

    /// AO3's part count for this work's series, once the reader has opened the series page (T-519).
    var displaySeriesPartCount: Int? {
        displaySeriesSnapshot?.effectivePartCount
    }

    var displaySeriesURL: String {
        if let url = localWork?.seriesURL, !url.isEmpty { return url }
        return remote?.seriesURL ?? ""
    }

    // MARK: - Library state helpers

    var preservingStatusIsBusy: Bool {
        working || preservingSeries || localWork.map(ReadingQueueService.isPreservingNow) == true
            || localWork.map(ReadingQueueService.isWaitingInRun) == true
    }

    var statusFooter: String {
        guard let work = localWork else {
            if AO3HTMLLibraryStore.mentionsHTMLCopies {
                return "Reading keeps a copy on your device. An HTML copy stays until you delete the work; "
                    + "an EPUB copy is removed after you finish unless you download, favorite, or queue it."
            }
            return "Reading keeps a copy on your device for now. After you finish, it's removed "
                + "unless you download, favorite, or queue the work."
        }
        // Phone test build: an HTML copy is offline whatever the EPUB status says.
        let hasHTMLOnly = !WorkReaderPreparation.hasReadableEPUB(for: work)
            && AO3HTMLLibraryStore.hasReadableHTML(for: work)
        if work.isInSavedForLaterQueue, hasHTMLOnly {
            return "Want to Read. A downloaded HTML copy stays on your device for reading without internet."
        }
        if work.isInSavedForLaterQueue {
            switch work.epubPreservationStatus {
            case .preserved:
                if WorkReaderPreparation.hasReadableEPUB(for: work) {
                    return "Want to Read. A downloaded copy stays on your device for reading "
                        + "without internet."
                }
                return "Want to Read, but its downloaded copy needs to be restored."
            case .preserving where ReadingQueueService.isPreservingNow(work):
                return "Adding to Want to Read. A downloaded copy is being kept on your device."
            case .failed, .missingFile:
                return "Want to Read, but its downloaded copy needs to be restored."
            case .queued, .preserving:
                // Waiting its turn in a live run, or left by one that stopped (pushback,
                // or the app was closed), which only Retry picks up again.
                return preservingStatusIsBusy
                    ? "Want to Read. Its download is waiting to be kept on your device."
                    : "Want to Read. Its download stopped before it finished. "
                        + "Tap Retry Queue Preservation to try again."
            case .notPreserved:
                return "Want to Read."
            }
        }
        if work.isQueuedForLater {
            return "This work is in a Reading Queue. Its copy stays on your device if one of its "
                + "queues has Keep works offline turned on."
        }
        if work.isSaved {
            // A copy saved as HTML on another device doesn't sync (phone test build).
            return work.hasLocalCopy
                ? "Downloaded. Its copy stays on this device."
                : "Downloaded, but its copy isn't on this device. Download it again to read without internet."
        }
        if work.ao3WorkID == nil, WorkTags.ao3WorkID(from: work.sourceURL) == nil {
            return "Imported work. Its copy stays on this device for reading without internet."
        }
        switch work.readingState {
        case .finished:
            return work.hasLocalCopy
                ? "Finished."
                : "Finished. Its copy was removed to save space, and Kudos gets it again when "
                    + "you read it."
        case .freedHistory where work.neverHadCopy:
            return "Not downloaded. Kudos gets a copy when you read or download it."
        case .freedHistory:
            // Freed without being finished — don't call it "Finished."
            return "In your reading history. Its copy was removed to save space, and Kudos gets "
                + "it again when you read it."
        case .inProgress, .unread:
            if work.isFavorite {
                return "This work is a favorite, so its copy stays after you finish."
            }
            // An HTML copy (phone test build) is never freed on finishing.
            if !WorkReaderPreparation.hasReadableEPUB(for: work), AO3HTMLLibraryStore.hasReadableHTML(for: work) {
                return "Reading. Its HTML copy stays until you delete the work."
            }
            return "Reading. After you finish, its copy is removed unless you download, favorite, "
                + "or queue it."
        }
    }

    // MARK: - Resolving a local record (lazy import)

    /// On first appearance, adopt an existing library record so a browsed work that's
    /// already saved shows its real local state. Doesn't import anything.
    private func resolveExistingIfNeeded() {
        guard !resolvedExisting else { return }
        resolvedExisting = true
        switch source {
        case let .saved(work):
            localWork = work
        case let .remote(summary):
            // A match sitting in Recently Deleted is deliberately not adopted: the
            // page keeps showing remote state (with Save), and saving revives the
            // hidden record through importEPUB's Recently Deleted reuse.
            let match = existingWork(forSource: summary.workURL, in: context)
            localWork = match?.isPendingDeletion == true ? nil : match
        }
    }

    private func refreshDetails() async {
        loadError = nil
        seriesLoadError = nil
        queueNotice = nil
        resolveExistingIfNeeded()
        do {
            if let work = localWork {
                let metadata = try await WorkMetadataRefresh.refresh(work, in: context, auth: auth)
                // Opened from a listing, the figures come from the remote
                // snapshot first (`WorkDetailFigures.preferred`), so it has to
                // move with the save or the stale listing figures stay up.
                if sourceRemote != nil { refreshedRemote = metadata.summaryValue }
            } else if let summary = remote {
                let metadata = try await WorkMetadataRefresh.remoteMetadata(workID: summary.id, auth: auth)
                refreshedRemote = metadata.summaryValue
                refreshedPublished = metadata.datePublished
            } else {
                return
            }
            queueNotice = "Details refreshed."
        } catch {
            loadError = "Refresh failed; existing details were left unchanged. "
                + WorkMetadataRefresh.message(for: error, signedIn: auth.isLoggedIn)
        }
    }

    /// Ensures a local `SavedWork` exists, then runs `action`.
    ///
    /// - Parameter requireEPUB: When `false` (default for Queue/Collection sheets and
    ///   flag toggles), uses metadata-only localization so UI never waits on a download.
    ///   When `true` (Read), falls through to full EPUB import if needed.
    func withLocalWork(requireEPUB: Bool = false, _ action: @escaping (SavedWork) -> Void) {
        guard !isWorkConcealed else { return }
        resolveExistingIfNeeded()
        if let work = localWork {
            // Removing the last queue membership can soft-delete a queue-only
            // work while this screen stays bound to it. Acquiring/mutating a
            // Recently Deleted record must revive it first, never touch it
            // while hidden (docs/DATA_AND_PERSISTENCE_INVARIANTS.md).
            if work.isPendingDeletion {
                PreservedWorkService.restore(work, in: context)
            }
            action(work)
            return
        }
        // A remote work needs localizing; ignore re-taps while one is already in flight.
        guard let summary = remote, !working else { return }

        if !requireEPUB {
            // Instant path — mirrors Android `saveMetadataOnly` / card Add to Queue.
            do {
                let saved = try ReadingQueueService.ensureLocalMetadata(
                    for: summary, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin, in: context
                )
                localWork = saved
                if !isWorkConcealed { action(saved) }
            } catch let error as AO3Error {
                loadError = error.errorDescription
            } catch {
                loadError = "Couldn't prepare this work."
            }
            return
        }

        Task {
            working = true
            loadError = nil
            defer { working = false }
            do {
                let saved = try await ReadingQueueService.resolveLocalWork(
                    for: summary, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin, in: context,
                    allowsWork: { local in
                        privacy.allows(.work(CanonicalWork(local: local, remote: refreshedRemote ?? summary)))
                    }
                )
                localWork = saved
                if !isWorkConcealed { action(saved) }
            } catch is CancellationError {
                return
            } catch let error as AO3Error {
                loadError = error.errorDescription
            } catch {
                loadError = "The download couldn't be saved."
            }
        }
    }

    // MARK: - Lifecycle toggles (Quick Actions + Library rows)

    /// Download fetches the EPUB and keeps it; on a downloaded work this is
    /// Remove Download (`WorkDownload`). A remote work is localized with its EPUB.
    func toggleSaved() {
        guard !isWorkConcealed else { return }
        resolveExistingIfNeeded()
        guard let work = localWork else {
            guard AO3HTMLLibraryGate.isEnabled else {
                withLocalWork(requireEPUB: true) { WorkLifecycle.setSaved($0, true, in: context) }
                return
            }
            // Phone test build: save the metadata now, then fetch EPUB or HTML from
            // the work's download menu (the EPUB-only path fails while AO3 has EPUB off).
            // When no copy comes, a record this tap made is dropped, and one it brought
            // back from Recently Deleted goes back there, unless the reader has kept it.
            guard let remote else { return }
            var recordUndo = DownloadRecordUndo(existing: ReadingQueueService.existingWork(for: remote, in: context))
            withLocalWork(requireEPUB: false) { saved in
                recordUndo.begin(saved, in: context)
                let started = recordUndo
                Task {
                    guard !(await performDownload(.download, on: saved)) else { return }
                    started.undo(saved, in: context)
                    if saved.modelContext == nil, storedLocalWork === saved { localWork = nil }
                }
            }
            return
        }
        // Back to Recently Deleted, as the first try did, when no copy comes.
        var recordUndo = DownloadRecordUndo(existing: work)
        if work.isPendingDeletion { PreservedWorkService.restore(work, in: context) }
        guard let action = WorkDownload.action(for: work) else { return }
        recordUndo.begin(work, in: context)
        let started = recordUndo
        Task {
            guard work.modelContext != nil, !work.isPendingDeletion else { return }
            guard !(await performDownload(action, on: work)) else { return }
            started.undo(work, in: context)
        }
    }

    /// Phone test build: a failed download says why in the status section, since
    /// the gate skips the queue's banner.
    @discardableResult
    private func performDownload(_ action: WorkDownload.Action, on work: SavedWork) async -> Bool {
        loadError = nil
        do {
            try await WorkDownload.perform(action, on: work, in: context, queue: downloadQueue, allowsWork: {
                $0.modelContext != nil && !isWorkConcealed
            })
            return true
        } catch is CancellationError {
            return false
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
            return false
        }
    }

    func toggleFinished() {
        guard !isWorkConcealed else { return }
        withLocalWork { work in
            if work.isFinished {
                WorkLifecycle.markStillReading(work, in: context)
            } else {
                WorkLifecycle.markFinished(work, in: context)
            }
        }
    }

    // MARK: - Reading Queues

    /// `origin` is the control that asked, kept for the series question that can follow.
    func saveForLater(from origin: WorkDetailSheetOrigin?) {
        resolveExistingIfNeeded()
        queueNotice = nil
        loadError = nil

        let resolvedOrigin = queueOrigin ?? ReadingQueueMembershipOrigin(kind: .manual)
        if let work = localWork {
            Task {
                working = true
                _ = await ReadingQueueService.addToSavedForLater(
                    work,
                    state: .inLine,
                    origin: resolvedOrigin,
                    in: context,
                    // One work the user asked for: their session can see a restricted work.
                    fetchMetadata: WorkAvailability.signedInFetch,
                    signedInDownload: true
                )
                working = false
                queueNotice = "Added to Want to Read."
                maybeOfferSeriesPreservation(for: work, from: origin)
            }
            return
        }

        guard let summary = remote, !working else { return }
        Task {
            working = true
            loadError = nil
            do {
                let work = try await ReadingQueueService.addToSavedForLater(
                    summary,
                    state: .inLine,
                    origin: resolvedOrigin,
                    in: context,
                    // One work the user asked for: their session can see a restricted work.
                    fetchMetadata: WorkAvailability.signedInFetch,
                    signedInDownload: true
                )
                localWork = work
                working = false
                queueNotice = "Added to Want to Read."
                maybeOfferSeriesPreservation(for: work, from: origin)
            } catch let error as AO3Error {
                loadError = error.errorDescription
                working = false
            } catch {
                loadError = "The work couldn't be added to Want to Read."
                working = false
            }
        }
    }

    /// The same command the work-card context menus run for "Remove from Saved for
    /// Later" — a queue-only record moves to Recently Deleted (90-day recovery).
    /// Work Details stays open whenever we can still show the work (as a live local
    /// record, or as an AO3 summary). Dismiss only when the soft-deleted record is
    /// the only representation (pure local import with no AO3 id) — otherwise
    /// removing from Later felt like deleting the work.
    func removeFromSavedForLater() {
        guard !isWorkConcealed else { return }
        guard let work = localWork else { return }
        queueNotice = nil
        loadError = nil
        let outcome = WorkActionUndo.removeFromQueue(
            work,
            from: ReadingQueueService.ensureSavedForLaterQueue(in: context),
            deleteIfQueueOnly: true,
            in: context
        )
        let canShowRemote = remote != nil
            || WorkDetailPresentation.summaryFromLocal(work) != nil
        switch WorkDetailPresentation.postRemovalAction(
            isPendingDeletion: work.isPendingDeletion,
            hasRemoteSource: canShowRemote
        ) {
        case .keepLocal:
            queueNotice = "Removed from Want to Read."
            toastCenter?.show(outcome, in: context) {
                queueNotice = nil
            }
        case .showRemote:
            // Prefer the original remote payload; otherwise rebuild a blurb from
            // the local fields so the page doesn't slam shut on Library opens.
            if remote == nil, let fallback = WorkDetailPresentation.summaryFromLocal(work) {
                refreshedRemote = fallback
            }
            localWork = nil
            queueNotice = work.isPendingDeletion
                ? "Removed from Want to Read. Offline copy is in Recently Deleted "
                    + "for \(PreservedWorkService.recoveryWindowText)."
                : "Removed from Want to Read."
            toastCenter?.show(outcome, in: context) {
                if work.modelContext != nil, !work.isPendingDeletion {
                    localWork = work
                }
                queueNotice = nil
            }
        case .dismiss:
            // No AO3 identity and the local record is soft-deleted — nothing left
            // to display without mutating a hidden row.
            toastCenter?.show(outcome, in: context)
            if !isLibraryPane { dismiss() }
        }
    }

    func retryPreservation(_ work: SavedWork) {
        guard !isWorkConcealed else { return }
        Task {
            queueNotice = nil
            let outcome: ReadingQueueService.PreservationOutcome
            do {
                outcome = try await ReadingQueueService.preserve(
                    work, in: context, fetchMetadata: WorkAvailability.signedInFetch, signedInDownload: true
                )
            } catch is CancellationError {
                queueNotice = "Preservation was cancelled."
                return
            } catch {
                loadError = AO3HTMLLibraryGate.isEnabled
                    ? "The work couldn't be downloaded right now. Try again later."
                    : "The EPUB couldn't be preserved right now."
                return
            }
            if work.epubPreservationStatus == .preserved {
                queueNotice = "The queued EPUB is available offline."
            } else if outcome == .preserved, WorkReaderPreparation.hasReadableCopy(for: work) {
                // Phone test build: an HTML copy leaves the EPUB status queued.
                queueNotice = "An offline copy is saved on this device."
            } else {
                loadError = ReadingQueueService.preservationFailureMessage(for: outcome)
            }
        }
    }

    private func maybeOfferSeriesPreservation(for work: SavedWork, from origin: WorkDetailSheetOrigin?) {
        guard !work.seriesURL.isEmpty else { return }
        Task {
            await prepareSeriesPreservationPrompt(for: work, from: origin)
        }
    }

    private func prepareSeriesPreservationPrompt(
        for work: SavedWork, from origin: WorkDetailSheetOrigin?
    ) async {
        func present() {
            guard !myCopyIsUp else {
                sheetOverMyCopy = .seriesPrompt
                return
            }
            sheetAskers.ask(.seriesPrompt, from: origin)
            showingSeriesQueuePrompt = true
        }
        guard let url = URL(string: work.seriesURL) else {
            seriesPrompt = ReadingQueueService.seriesPrompt(
                for: nil,
                threshold: autoPreserveSeriesWorkThreshold,
                previewFailed: true
            )
            present()
            return
        }
        queueNotice = "Checking series size…"
        do {
            let preview = try await AO3Client.shared.seriesPreview(seriesURL: url)
            let prompt = ReadingQueueService.seriesPrompt(
                for: preview,
                threshold: autoPreserveSeriesWorkThreshold
            )
            if autoPreserveSmallSeriesOnSaveForLater, prompt.canAutoPreserve {
                startSeriesPreservation(with: preview.works)
            } else {
                queueNotice = "Added to Want to Read."
                seriesPrompt = prompt
                present()
            }
        } catch {
            queueNotice = "Added to Want to Read."
            seriesPrompt = ReadingQueueService.seriesPrompt(
                for: nil,
                threshold: autoPreserveSeriesWorkThreshold,
                previewFailed: true
            )
            present()
        }
    }

    private func preserveSeriesForLater() {
        guard !isWorkConcealed else { return }
        let previewWorks = seriesPrompt?.canUsePreviewForPreservation == true
            ? seriesPrompt?.preview?.works
            : nil
        startSeriesPreservation(with: previewWorks)
    }

    private func startSeriesPreservation(with summaries: [AO3WorkSummary]? = nil) {
        guard let work = localWork, seriesPreservationTask == nil else { return }
        preservingSeries = true
        queueNotice = "Preserving series…"
        seriesPreservationProgress = nil
        let resolvedOrigin = queueOrigin ?? ReadingQueueMembershipOrigin(kind: .manual)
        seriesPreservationTask = Task { @MainActor in
            let result: ReadingQueueService.SeriesPreservationResult = if let summaries {
                await ReadingQueueService.preserveSeries(
                    summaries,
                    state: .new,
                    origin: resolvedOrigin,
                    in: context,
                    progress: {
                        seriesPreservationProgress = $0
                        queueNotice = seriesProgressText($0)
                    }
                )
            } else {
                await ReadingQueueService.preserveSeries(
                    anchoredAt: work,
                    state: .new,
                    origin: resolvedOrigin,
                    in: context,
                    progress: {
                        seriesPreservationProgress = $0
                        queueNotice = seriesProgressText($0)
                    }
                )
            }
            preservingSeries = false
            seriesPreservationTask = nil
            seriesPreservationProgress = nil
            queueNotice = seriesCompletionText(result)
        }
    }

    private func cancelSeriesPreservation() {
        seriesPreservationTask?.cancel()
        queueNotice = "Cancelling series preservation…"
    }

    private func seriesProgressText(_ result: ReadingQueueService.SeriesPreservationResult) -> String {
        guard result.total > 0 else { return "Preserving series…" }
        return "Preserving series \(result.completed) of \(result.total)…"
    }

    private func seriesCompletionText(_ result: ReadingQueueService.SeriesPreservationResult) -> String {
        if result.cancelled > 0 {
            return "Series preservation cancelled. Preserved "
                + "\(result.preserved) work\(result.preserved == 1 ? "" : "s")."
        }
        if result.total == 0 { return "No other series works were found." }
        let parts = result.summaryParts(verb: "preserved")
        if parts.isEmpty {
            return "Series works are already preserved for later."
        }
        if let reason = result.stopReason {
            return "Series preservation stopped: " + parts.joined(separator: ", ") + ". " + reason
        }
        return "Series preservation complete: " + parts.joined(separator: ", ") + "."
    }

    // MARK: - Reading

    /// Opens the reader for this work. Imports a remote work first, and re-downloads a
    /// freed history entry, before pushing the reader — it never opens another detail.
    func read() {
        read(openingContents: false)
    }

    /// Opens the reader and starts Read Aloud there, through the reader's own start
    /// path (`BookReaderView.startsReadAloud`), as Home's speaker does.
    private func readAloud() {
        read(openingContents: false, startsReadAloud: true)
    }

    /// `openingContents` arms the reader's chapter sheet only after the reader
    /// itself exists. A failed download must not leave `.readerChapters`
    /// selected. Dismissing onto the reader this detail was opened from does:
    /// that reader is already there.
    private func read(openingContents: Bool, startsReadAloud: Bool = false) {
        guard !isWorkConcealed else { return }
        readerStartsReadAloud = startsReadAloud
        readerOpensContents = openingContents
        if openedFromReader {
            // Already reading this exact work one screen down — reopening it
            // here would stack a second reader over the live one (A2).
            if openingContents { router.panel = .readerChapters }
            dismiss()
            return
        }
        readerInitialHTMLChapter = nil
        // As for Download: a record made for this tap goes again when no copy comes.
        var recordUndo = remote.map {
            DownloadRecordUndo(existing: ReadingQueueService.existingWork(for: $0, in: context))
        }
        withLocalWork { work in
            if !WorkReaderPreparation.hasReadableEPUB(for: work), AO3HTMLLibraryStore.hasReadableHTML(for: work) {
                if opensLinkedChapter {
                    Task { await openLinkedHTMLChapter(in: work) }
                } else {
                    readerWork = work
                }
                return
            }
            if WorkReaderPreparation.hasReadableEPUB(for: work) {
                if opensLinkedChapter {
                    Task { await openLinkedChapter(in: work, openingContents: openingContents) }
                } else {
                    if openingContents { router.panel = .readerChapters }
                    readerWork = work
                }
                return
            }
            // Freed history entry: re-download into the existing record, keeping its id
            // (so progress/tags stay attached), then open.
            recordUndo?.begin(work, in: context)
            let started = recordUndo
            @MainActor func takeBackRecord() {
                started?.undo(work, in: context)
                if work.modelContext == nil, storedLocalWork === work { localWork = nil }
            }
            Task {
                working = true
                loadError = nil
                do {
                    try await WorkReaderPreparation.restoreReadableEPUB(for: work, in: context)
                    working = false
                    if opensLinkedChapter, WorkReaderPreparation.hasReadableEPUB(for: work) {
                        await openLinkedChapter(in: work, openingContents: openingContents)
                    } else if opensLinkedChapter, AO3HTMLLibraryStore.hasReadableHTML(for: work) {
                        await openLinkedHTMLChapter(in: work)
                    } else {
                        // The HTML reader (phone test build) has no chapter sheet to arm.
                        if openingContents, WorkReaderPreparation.hasReadableEPUB(for: work) {
                            router.panel = .readerChapters
                        }
                        readerWork = work
                    }
                } catch is CancellationError {
                    // Left or hidden while it downloaded: nothing to report.
                    working = false
                    takeBackRecord()
                } catch let error as AO3Error {
                    loadError = error.errorDescription
                    working = false
                    takeBackRecord()
                } catch {
                    loadError = UserFacingError.message(for: error)
                    working = false
                    takeBackRecord()
                }
            }
        }
    }

    /// Read goes to the linked chapter, until the copy here turns out not to hold it: after
    /// that it opens the copy where the reader left it.
    private var opensLinkedChapter: Bool { linkedChapterID != nil && !linkedChapterIsMissing }

    /// The linked chapter is newer than the copy: keep AO3's count, so Update shows.
    private func noteLinkedChapterMissing(in work: SavedWork, postedChapters: Int) {
        linkedChapterIsMissing = true
        if work.modelContext != nil, !work.isPendingDeletion, postedChapters > work.postedChapterCount {
            work.notePostedChapters(postedChapters)
            context.saveBestEffort(reason: "Saving a linked work's chapter count failed")
        }
        loadError = "This chapter isn't in your downloaded copy yet. "
            + (work.hasUpdate ? "Tap Update to get it, or Read to open the copy you have."
                : "Tap Read to open the copy you have.")
    }

    private func openLinkedChapter(in work: SavedWork, openingContents: Bool) async {
        guard let linkedChapterID, let workID = ao3WorkID else { return }
        working = true
        loadError = nil
        defer { working = false }
        do {
            let generation = auth.sessionGeneration
            let request = auth.isLoggedIn
                ? try auth.authenticatedRequest(for: AO3Client.chapterIndexURL(workID: workID)) : nil
            let chapters = try await AO3RequestCoordinator.shared.withSlot {
                try await AO3Client.shared.chapterIndex(workID: workID, request: request)
            }
            guard auth.sessionGeneration == generation, work.modelContext != nil else { throw CancellationError() }
            let fileURL = work.fileURL
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("linked-chapter-\(UUID().uuidString)", isDirectory: true)
            let sections = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let document = try EPUBDocument.open(epubURL: fileURL, into: directory)
                return ReaderSectionBuilder.build(
                    tocEntries: document.chapters.map {
                        ReaderSectionBuilder.RawTOCEntry(title: $0.title, spineIndex: $0.spineIndex)
                    }, spineHrefs: document.spineURLs.map(\.absoluteString)
                )
            }.value
            guard auth.sessionGeneration == generation, !Task.isCancelled, work.modelContext != nil else {
                throw CancellationError()
            }
            guard let spineIndex = LinkedChapterTarget.spineIndex(
                chapterID: linkedChapterID, chapters: chapters, sections: sections
            ) else {
                noteLinkedChapterMissing(in: work, postedChapters: chapters.count)
                return
            }
            readerInitialSpineIndex = spineIndex
            if openingContents { router.panel = .readerChapters }
            readerWork = work
        } catch is CancellationError {
            return
        } catch {
            loadError = WorkMetadataRefresh.message(for: error, signedIn: auth.isLoggedIn)
        }
    }

    /// Phone test build: a chapter link into an HTML copy. AO3's chapter list gives the
    /// linked chapter's number, and the HTML reader opens at its top.
    private func openLinkedHTMLChapter(in work: SavedWork) async {
        guard let linkedChapterID, let workID = ao3WorkID else { return }
        working = true
        loadError = nil
        defer { working = false }
        do {
            let generation = auth.sessionGeneration
            let request = auth.isLoggedIn
                ? try auth.authenticatedRequest(for: AO3Client.chapterIndexURL(workID: workID)) : nil
            let chapters = try await AO3RequestCoordinator.shared.withSlot {
                try await AO3Client.shared.chapterIndex(workID: workID, request: request)
            }
            guard auth.sessionGeneration == generation, !Task.isCancelled, work.modelContext != nil else {
                throw CancellationError()
            }
            guard let position = chapters.first(where: { $0.id == linkedChapterID })?.position,
                  position <= (AO3HTMLLibraryStore.copyChapters(forWorkID: work.id)?.count ?? Int.max) else {
                noteLinkedChapterMissing(in: work, postedChapters: chapters.count)
                return
            }
            readerInitialHTMLChapter = position
            readerWork = work
        } catch is CancellationError {
            return
        } catch {
            loadError = WorkMetadataRefresh.message(for: error, signedIn: auth.isLoggedIn)
        }
    }

    /// Replaces the preserved EPUB only when AO3 reports new chapters.
    /// Position and finished state stay; the watermark moves inside
    /// `updateDownloadedEPUB`. The circle reads the fraction off the queue.
    private func updateDownloadedWork() {
        guard !isWorkConcealed else { return }
        guard let work = localWork, work.hasUpdate, !working else { return }
        let workID = work.id
        let queue = downloadQueue
        let token = UUID()
        // One update per work. The view that finds an entry already there
        // does not start a second request or clear the first.
        guard queue.beginUpdateDownload(for: workID, token: token) else { return }
        working = true
        loadError = nil
        Task {
            do {
                if !WorkReaderPreparation.hasReadableEPUB(for: work), AO3HTMLLibraryStore.hasReadableHTML(for: work) {
                    // Phone test build: an HTML copy gets its new chapters by downloading again.
                    let updated = try await WorkReaderPreparation.updateHTMLCopy(for: work, in: context)
                    if updated { linkedChapterIsMissing = false }
                    queue.noteUpdateDownloadProgress(1, for: workID)
                    copyChoiceRevision &+= 1
                    if updated {
                        noteOpenBookIsBehind(work)
                    } else if WorkReaderPreparation.hasEPUBFile(for: work) {
                        let note = "AO3 sent the new chapters as an EPUB this time. "
                        if openedFromReader {
                            openBookNote = note + "Close the book and choose the EPUB under Opens to read them."
                        } else {
                            toastCenter?.showNotice(note + "Choose it under Opens to read them.")
                        }
                    }
                } else {
                    let wasHTML = AO3HTMLLibraryStore.opensHTML(forWorkID: workID)
                    let cameAsHTML = try await WorkReaderPreparation.updateDownloadedEPUB(
                        for: work,
                        in: context,
                        onProgress: { fraction in
                            Task { @MainActor in
                                queue.noteUpdateDownloadProgress(fraction, for: workID)
                            }
                        }
                    )
                    copyChoiceRevision &+= 1
                    linkedChapterIsMissing = false
                    if openedFromReader {
                        // No Opens menu here, and a notice would be under this sheet. An EPUB the
                        // reader chose over an HTML copy opens again next time.
                        noteOpenBookIsBehind(
                            work, inOtherCopy: cameAsHTML && !AO3HTMLLibraryStore.opensHTML(forWorkID: workID)
                        )
                    } else if cameAsHTML, !wasHTML, AO3HTMLLibraryStore.opensHTML(forWorkID: workID) {
                        toastCenter?.showNotice(
                            "New chapters saved. AO3 sent them as HTML, so Read opens the HTML copy now. "
                                + "The EPUB is still here: choose it under Opens."
                        )
                    } else if cameAsHTML {
                        toastCenter?.showNotice(
                            "New chapters saved in the HTML copy. Choose it under Opens to read them."
                        )
                    }
                }
            } catch is CancellationError {
                // Left or deleted while it downloaded: nothing to report.
            } catch let error as AO3Error {
                loadError = error.errorDescription
            } catch {
                loadError = UserFacingError.message(for: error)
            }
            queue.endUpdateDownload(for: workID, token: token)
            working = false
        }
    }

    private func noteOpenBookIsBehind(_ work: SavedWork, inOtherCopy: Bool = false) {
        guard openedFromReader, work.modelContext != nil, !work.hasUpdate else { return }
        openBookNote = inOtherCopy
            ? "New chapters saved in the HTML copy. Close the book, then choose that copy under Opens in Work Details."
            : "New chapters saved. Close the book and open it again to read them."
    }

    /// Subscribing to a work already in the library, but without its EPUB, reads
    /// as "keep this and keep it updated" once the reader has opted in — so a
    /// successful subscribe also queues the download, through the same
    /// `DownloadQueue` a saved series uses.
    ///
    /// A work that was never saved here is left alone even if this fires:
    /// subscribing on AO3 is not the same gesture as choosing to add
    /// something to this library, and turning one into the other would be a
    /// bigger surprise than a Settings toggle should cause. Nothing else
    /// needs guarding — `DownloadQueue.enqueue` already skips a work that is
    /// already in flight or already has its EPUB.
    func downloadIfSubscribedWithoutEPUB() {
        guard !isWorkConcealed else { return }
        guard let work = localWork,
              let item = Self.downloadItem(
                  for: work, downloadOnSubscribe: downloadOnSubscribe
              )
        else { return }
        downloadQueue.enqueue([item], into: context, allowsItem: { _ in
            work.modelContext != nil && !work.isPendingDeletion && !isWorkConcealed
        })
    }

    /// Pure decision seam for `downloadIfSubscribedWithoutEPUB`, split out
    /// because that method's guards live behind `@Environment`/`@AppStorage`
    /// values a test cannot construct — this is the part worth a test.
    /// `DownloadQueue.Item.id` is the AO3 work id `AO3Client.downloadEPUB`
    /// fetches by: `work.ao3WorkID` when parsed from the source URL, else a
    /// fresh parse for an older or hand-edited record where that never ran.
    static func downloadItem(
        for work: SavedWork, downloadOnSubscribe: Bool
    ) -> DownloadQueue.Item? {
        guard downloadOnSubscribe, !work.hasLocalCopy,
              let url = URL(string: work.sourceURL)
        else { return nil }
        return DownloadQueue.Item(
            id: work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) ?? 0,
            title: work.title,
            sourceURL: url,
            isComplete: work.isComplete,
            seriesURL: "", rating: work.rating
        )
    }

    /// Fetches every work in this work's series from AO3 and hands them to the download
    /// queue (already-saved works are skipped). Surfaces failures in the status area.
    func downloadSeries() async {
        guard !isWorkConcealed else { return }
        guard let work = localWork, let url = URL(string: work.seriesURL) else { return }
        queuingSeries = true
        seriesLoadError = nil
        do {
            let works = try await AO3Client.shared.seriesWorks(seriesURL: url)
            let items = works.map {
                DownloadQueue.Item(
                    id: $0.id, title: $0.title, sourceURL: $0.workURL,
                    isComplete: $0.isComplete ?? false, seriesURL: work.seriesURL,
                    rating: $0.rating, importSource: .series, summary: $0
                )
            }
            downloadQueue.enqueue(items, into: context)
        } catch let error as AO3Error {
            seriesLoadError = error.errorDescription
        } catch {
            seriesLoadError = "Couldn't load the series from AO3."
        }
        queuingSeries = false
    }

    // MARK: - My Tags editing

    /// Quick-add suggestions for My Tags: the user's other tags plus this work's own
    /// AO3 tags, minus any already applied (case-insensitive, de-duplicated).
    var suggestions: [String] {
        let applied = Set((localWork?.tags ?? []).map { $0.name.lowercased() })
        let workTags = localWork?.workTags ?? remote?.tags ?? []
        var seen = Set<String>()
        var result: [String] = []
        for name in allTags.map(\.name) + workTags {
            let key = name.lowercased()
            guard !applied.contains(key), seen.insert(key).inserted else { continue }
            result.append(name)
        }
        return result
    }

    func addTypedTag() {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        apply(named: trimmed)
        newTagName = ""
    }

    func apply(named name: String) {
        withLocalWork { work in
            if Self.assign(tag(named: name), to: work) {
                context.saveBestEffort(reason: "Saving tag assignment failed")
            }
        }
    }

    /// Adds the tag unless the work has it. Stamps the work modified so folder sync
    /// uploads it, and reindexes: user tags are part of the derived search text (v2).
    /// Returns whether anything changed.
    @discardableResult
    static func assign(_ tag: Tag, to work: SavedWork) -> Bool {
        guard !work.tags.contains(where: { $0.name == tag.name }) else { return false }
        work.tags.append(tag)
        work.markModified()
        WorkSearchIndex.reindex(work)
        return true
    }

    func removeTag(_ tag: Tag) {
        guard !isWorkConcealed, let work = localWork else { return }
        work.tags.removeAll { $0.name == tag.name }
        work.markModified()
        WorkSearchIndex.reindex(work)
        context.saveBestEffort(reason: "Saving tag removal failed")
    }

    /// Returns an existing tag with this name (case-insensitive) or creates one.
    private func tag(named name: String) -> Tag {
        if let existing = allTags.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return existing
        }
        let created = Tag(name: name)
        context.insert(created)
        return created
    }
}

private struct SeriesPreservationPromptSheet: View {
    @Environment(\.dismiss) private var dismiss

    let prompt: ReadingQueueService.SeriesPreservationPrompt
    @Binding var autoPreserveSmallSeries: Bool
    let threshold: Int
    let onOnlyThisWork: () -> Void
    let onPreserveSeries: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Text(prompt.message)
                        Text("Kudos saves the series one work at a time, with the usual pause between "
                            + "visits to AO3.")
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                    }

                    Section {
                        Toggle(prompt.autoPreserveLabel, isOn: $autoPreserveSmallSeries).accentFill()
                        Text("Kudos saves a series automatically only when the first AO3 page shows "
                            + "the full series and it has \(threshold) works or fewer.")
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                    }

                    Section {
                        Button {
                            dismiss()
                            onPreserveSeries()
                        } label: {
                            Label("Preserve Entire Series", systemImage: "square.stack.3d.up")
                        }

                        Button(role: .cancel) {
                            dismiss()
                            onOnlyThisWork()
                        } label: {
                            Label("Only This Work", systemImage: "bookmark")
                        }
                    }
                }
                .appThemedRows()
            }
            .formStyle(.grouped)
            .appThemedScroll()
            .navigationTitle("Preserve Series?")
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                            onOnlyThisWork()
                        }
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }
}
