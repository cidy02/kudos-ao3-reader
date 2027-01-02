import OSLog
import SwiftData
import SwiftUI

// Lint: this existing dashboard owns many stateful sections.
/// The Library tab. The reader chooses which shelves are sections (a carousel or
/// ledger rows) and which are buttons in the Shelves grid. The default is
/// Favourites, Collections, then Downloaded, as carousels. All Works stays in
/// the header. Saved for Later is the Want to Read shelf; AO3-managed lists live
/// in the On AO3 group and never become local queue membership.
///
/// Filtering (the inspector panel), Reading Insights, content privacy, and
/// multi-select bulk actions (all platforms) are kept from the previous
/// list-based Library.
struct LibraryView: View { // swiftlint:disable:this type_body_length
    @Environment(\.modelContext) private var context
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(AppRouter.self) private var router
    @Environment(AO3AuthService.self) private var auth
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @Query(sort: \Tag.name) private var tags: [Tag]
    /// Finishing sessions only (a small slice of the log): the Favourites cards' "Read ×N · date".
    @Query(filter: #Predicate<ReadingSession> { $0.didFinish })
    private var finishingSessions: [ReadingSession]
    @Query(
        filter: #Predicate<WorkCollection> { !$0.isPendingDeletion },
        sort: \WorkCollection.dateAdded, order: .reverse
    )
    private var collections: [WorkCollection]
    // Counts only — RecentlyDeletedView does its own full @Query for the actual list.
    @Query(filter: #Predicate<SavedWork> { $0.isPendingDeletion }) private var deletedWorks: [SavedWork]
    @Query(filter: #Predicate<WorkCollection> { $0.isPendingDeletion }) private var deletedCollections: [WorkCollection]
    @Query(filter: #Predicate<ReadingQueue> { $0.isPendingDeletion }) private var deletedQueues: [ReadingQueue]
    @Query(filter: #Predicate<ReadingQueue> { !$0.isPendingDeletion }) private var readingQueues: [ReadingQueue]
    @Query private var tagAliases: [TagAlias]
    /// `library.dashboard.layout` is left in UserDefaults and never read. Which
    /// shelves are sections, and carousel or list, is `pageArrangement`.
    @AppStorage(LibraryPageArrangement.storageKey) private var pageArrangement = LibraryPageArrangement.default
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    @State private var path = NavigationPath()
    @Namespace private var cardZoomNamespace
    /// The Duo rail's actions share one group, which can't mark a single button as a zoom source.
    private var toolbarZoomNamespace: Namespace.ID? {
        duoLayout.usesSingleRailActionGroup ? nil : cardZoomNamespace
    }
    @State private var filters = LibraryFilters()
    @State private var librarySearch = ""
    @State private var newCollectionAsk = SheetAsk()
    @State private var newQueueAsk = SheetAsk()
    @State private var editShelvesAsk = SheetAsk()
    @State private var isChoosingImportFiles = false
    @State private var isImportingFiles = false
    @State private var importFilesProgress: String?
    @State private var importedCache: [SavedWork] = []
    @State private var libraryHeader = LibraryHeaderFacts()
    @State private var filteredDownloadedBytes: Int64 = 0

    @ScaledMetric(relativeTo: .footnote) private var recentlyDeletedTitleSize: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) private var recentlyDeletedCountSize: CGFloat = 13

    // MARK: Section cache
    //
    // Filtering the whole library for every carousel on every body pass was
    // hitching Liquid Glass tab switches. Rebuild once when data/filters change;
    // carousels read the cache.

    @State private var sectionCache: [LibrarySectionKind: [SavedWork]] = [:]
    @State private var topFandomsCache: [String] = []
    @State private var topFandomsCachePrivacyKey = ""
    @State private var hasSectionCache = false

    // Multi-select / bulk actions — a plain cross-platform Bool, the same pattern
    // `LibrarySectionListView` already uses (its `EditMode`-free `isSelecting`
    // state works identically on iOS and macOS). This used to be a local,
    // never-bound `EditMode` on this dashboard specifically (never attached to any
    // List's `\.editMode` environment, so wrapping it in `#if os(iOS)` bought
    // nothing but an accidental macOS gap): the dashboard's own select-mode list,
    // card-selection bubbles, and toolbar "Select" entry were all `#if os(iOS)`
    // besides, so macOS had no way to enter bulk-select at all (HIG audit UI-7).
    @State private var isSelecting: Bool
    @State private var selection = Set<UUID>()
    @State private var showingSelectionList = false
    /// Only queried when `works.isEmpty`, so a user who deleted all works can
    /// still reach Reading Insights for remaining reading log history.
    @State private var hasReadingLogSessions = false
    /// Tracks the select-mode list's in-flight refresh so it can be cancelled if the
    /// user switches tabs (see `cancelRefreshOnTabChange`) — this can be the whole Library.
    @State private var refreshTask: Task<Void, Never>?

    init(initiallySelecting: Bool = false) {
        _isSelecting = State(initialValue: initiallySelecting)
    }

    /// Selection acts on what is on screen, as the queue browser and the section
    /// lists already do (L3 B2 #1). A fandom chip or the privacy toggle used during
    /// Select hid rows that stayed selected, and Delete took them unseen (audit A12-4).
    private var selectedWorks: [SavedWork] {
        selectableWorks.filter { selection.contains($0.id) }
    }

    private var visibleLibraryWorks: LazyFilterSequence<[SavedWork]> {
        Self.visibleLibraryWorks(in: works, visible: passesPrivacy)
    }

    /// The header counts the whole visible Library, independent of shelf filters.
    static func visibleLibraryWorks(
        in works: [SavedWork], visible: @escaping (SavedWork) -> Bool
    ) -> LazyFilterSequence<[SavedWork]> {
        works.lazy.filter { !$0.isQueueOnlyWork && visible($0) }
    }

    private var recentlyDeletedCount: Int {
        Self.visibleRecentlyDeletedCount(
            works: deletedWorks,
            collectionCount: deletedCollections.count,
            queueCount: deletedQueues.count,
            visible: allowsSelection
        )
    }

    private var hasRecentlyDeletedRows: Bool {
        recentlyDeletedCount > 0 || deletedWorks.contains(where: passesPrivacy)
    }

    static func visibleRecentlyDeletedCount(
        works: [SavedWork], collectionCount: Int, queueCount: Int, visible: (SavedWork) -> Bool
    ) -> Int {
        works.count(where: visible) + collectionCount + queueCount
    }

    /// Drops Mature/Explicit works in Hide mode (until revealed); Blur mode keeps them
    /// in the list but `SensitiveWorkRow` blurs them.
    private func passesPrivacy(_ work: SavedWork) -> Bool {
        !gate.isHidden(work, enabled: hideMature, mode: matureMode)
    }

    private var privacySafeFilters: LibraryFilters {
        filters.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature)
    }

    private var fandomPrivacyKey: String { "\(hideMature)|\(gate.revealGeneration)" }

    /// The user's own tag names, for the filter panel's "Your Tags" facet.
    private var userTagNames: [String] {
        tags.map(\.name)
    }

    // Extracted out of `body`'s `.navigationDestination` chain (rather than inlined
    // as trailing closures) with an explicit `some View` return type — that chain is
    // already a long compound expression, and inlining these left the compiler
    // unable to type-check it in reasonable time (a hard build failure), not just slow.
    private var collectionsIndexDestination: some View {
        LibraryCollectionIndexView(collections: collections) {
            newCollectionAsk.ask(from: toolbarOrigin("newCollection"))
        }
    }

    /// The Duo rail's shared toolbar group can't mark one of its buttons.
    private func toolbarOrigin(_ id: String) -> String? {
        duoLayout.usesSingleRailActionGroup ? nil : id
    }

    var body: some View {
        AO3SeriesNavigationStack(path: $path) {
            Group {
                if isSelecting && showingSelectionList {
                    DashboardRegionHost { selectList.dashboardLeadingRegion(fillsHeight: true) }
                } else {
                    dashboard
                }
            }
            .scrollAwayTopChrome()
            .background(themeManager.appTheme.contentBackdrop.ignoresSafeArea())
            .onChange(of: isSelecting ? selectableWorks.map(\.id) : [], initial: true) { _, ids in
                selection.formIntersection(ids)
            }
            #if os(iOS)
                // Inline titles are not drawn on this root, so the count stays
                // the large title. Switching to inline left the bar blank.
                .navigationTitle(isSelecting ? WorkSelectionTitle.text(selectedCount: selectedWorks.count) : "Library")
                .toolbarTitleDisplayMode(.inlineLarge)
            #else
                .navigationTitle(isSelecting ? WorkSelectionTitle.text(selectedCount: selectedWorks.count) : "Library")
            #endif
                .duoVerticalCompressionPrefersTabBar(duoLayout.hasVerticalBar)
                .navigationDestination(for: SavedWork.self) { WorkDetailView(work: $0) }
                .navigationDestination(for: LocalWorkDestination.self) { LocalWorkDestinationView(destination: $0) }
                .navigationDestination(for: LibrarySectionRoute.self, destination: sectionList)
                .navigationDestination(for: WorkCollection.self) { CollectionDetailView(collection: $0) }
                .navigationDestination(for: ReadingQueue.self) { ReadingQueueDetailView(queue: $0) }
                .navigationDestination(for: AO3WorkSummary.self) { WorkDetailView(remote: $0) }
                .navigationDestination(for: LibraryAO3Route.self) { route in
                    // Subscriptions is its own screen (T-505), like Account's and Home's
                    // entries; its More menu keeps the full AO3 list one tap away.
                    if route == .subscriptions {
                        SubscriptionsView()
                    } else {
                        AO3AccountWorksList(kind: route.kind, originKicker: "Library")
                    }
                }
                .ao3AuthorNavigation(path: $path, tab: .library)
                .navigationDestination(for: RecentlyDeletedDestination.self) { _ in RecentlyDeletedView() }
                .navigationDestination(for: ReadingInsightsDestination.self) { _ in
                    ReadingInsightsView(libraryWorks: works)
                }
                #if DEBUG
                .task {
                    try? await Task.sleep(for: .seconds(1.5))
                    DebugLaunchRoute.applyLibrary(to: &path, collections: collections)
                    if DebugLaunchRoute.wantsSheet("libpicker") { router.panel = .libraryFilters }
                    if DebugLaunchRoute.takeSheet("newcollection") { newCollectionAsk.ask(from: nil) }
                    if DebugLaunchRoute.takeSheet("libedit") || DebugLaunchRoute.takeSheet("editshelves") {
                        editShelvesAsk.ask(from: nil)
                    }
                    if DebugLaunchRoute.wantsSheet("bulktag") {
                        for work in works.filter({ !$0.isQueueOnlyWork }).prefix(2) {
                            selection.insert(work.id)
                        }
                        if !selection.isEmpty { isSelecting = true }
                    }
                }
                #endif
                .navigationDestination(for: AllCollectionsDestination.self) { _ in collectionsIndexDestination }
                .navigationDestination(for: AllReadingQueuesDestination.self, destination: queuesDestination)
                .navigationDestination(for: LibraryCatalogueDestination.self, destination: catalogueDestination)
                .libraryCardDestinations()
                .librarySearch($librarySearch, alwaysShown: true)
                .toolbar { toolbarContent }
                #if os(iOS)
                .modifier(LocalSelectModeActions(
                    isSelecting: isSelecting,
                    selectedWorks: selectedWorks,
                    allSelected: allSelectableSelected,
                    canSelect: !selectableWorks.isEmpty,
                    tint: themeManager.effectiveTint,
                    onSelectAll: toggleSelectAll,
                    onExit: exitSelectMode
                ))
                #endif
            #if os(iOS)
                // Select mode hides the floating tab/search glass. Bulk actions live in
                // the top bar, but the filled Done control is still accent red, and
                // Liquid Glass samples ambient color from surrounding content: solid
                // accent-red on screen bled visible red rings onto the tab icons.
                .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
            #endif
                // 1bk draws a form — name, description, colour, and a Behaviour
                // group — not the bare name alert this replaced. One sheet
                // serves both entry points, which both flip the same flag.
                .sheet(isPresented: $newCollectionAsk.isPresented) {
                    NewCollectionSheet()
                        .sheetOriginDestination(newCollectionAsk.origin)
                }
                .newQueueSheet($newQueueAsk)
                .sheet(isPresented: $editShelvesAsk.isPresented) {
                    LibraryEditShelvesSheet(
                        arrangement: $pageArrangement,
                        counts: shelfCounts,
                        allWorksCount: libraryHeader.workCount
                    )
                    .sheetOriginDestination(editShelvesAsk.origin)
                }
                // The shelf layout lives in UserDefaults, which the folder-sync
                // observer does not query. The notice it listens for marks the
                // folder dirty so the layout reaches the reader's other devices.
                .onChange(of: pageArrangement) { _, _ in
                    NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
                }
                .filterPanelPresentation(
                    isPresented: router.isShowing(.libraryFilters),
                    onDismiss: { router.panelDidDismiss() },
                    zoomNamespace: toolbarZoomNamespace
                ) {
                    // The results count follows the Library. The panel only
                    // offers named facets from uncovered results.
                    let inspectorWidth = duoLayout.inspectorWidth(rightToLeft: layoutDirection == .rightToLeft)
                    LibraryFilterPanel(
                        filters: $filters,
                        works: works.filter(passesPrivacy),
                        userTagNames: userTagNames
                    )
                        .inspectorColumnWidth(
                            min: 280, ideal: inspectorWidth ?? 320,
                            max: max(380, inspectorWidth ?? 0)
                        )
                }
                .pruneCoveredLibraryFacets($filters) { works }
                .task {
                    // ContentView already normalizes the full library at launch.
                    // Don't re-walk every SavedWork + fileExists when the Library
                    // tab first mounts — that was hitching Liquid Glass tab switches.
                    await Task.yield()
                    ReadingQueueService.ensureSavedForLaterQueue(in: context)
                    await backfillFilterMetadata()
                }
                .task(id: sectionsRevision) {
                    // Yield so the progressive tab shell (or prior frame) can paint
                    // before we spend the main actor filtering every section.
                    await Task.yield()
                    rebuildSectionCache()
                }
                .task(id: works.isEmpty) {
                    guard works.isEmpty else {
                        hasReadingLogSessions = false
                        return
                    }
                    hasReadingLogSessions = ((try? context.fetchCount(FetchDescriptor<ReadingSession>())) ?? 0) > 0
                }
                .onAppear {
                    if works.isEmpty {
                        hasReadingLogSessions = ((try? context.fetchCount(FetchDescriptor<ReadingSession>())) ?? 0) > 0
                    }
                }
                // A tag tapped on a work's detail page filters the Library to it.
                // `initial: true` catches a tag set just before this view appears.
                .onChange(of: router.pendingLibraryTag, initial: true) { _, tag in
                    guard let tag else { return }
                    var applied = LibraryFilters()
                    switch tag.field {
                    case .userTag: applied.userTags = [tag.value]
                    case .fandom: applied.fandoms = [tag.value]
                    case .character: applied.characters = [tag.value]
                    case .relationship: applied.relationships = [tag.value]
                    case .additional: applied.additionalTags = [tag.value]
                    }
                    filters = applied
                    router.pendingLibraryTag = nil
                    // The filtered dashboard lives at the stack root — if a pushed
                    // screen (e.g. the Work Detail the tag was tapped on) is still on
                    // top, applying the filter here is otherwise invisible until the
                    // user separately backs all the way out.
                    path = NavigationPath()
                }
                // Home Resume "See all" (and future Account/widget deep-links) push a
                // Library section list. Reuses the same `LibrarySectionKind` destination
                // as the carousel chevrons — `initial: true` catches a section set just
                // before this view appears.
                .onChange(of: router.pendingLibrarySection, initial: true) { _, kind in
                    guard let kind else { return }
                    // Reset first, same as `pendingLibraryTag` above — without it, a
                    // deep-link arriving while the user is already mid-navigation
                    // elsewhere in Library (e.g. left inside a Collection before
                    // switching tabs) would stack the section list under whatever was
                    // already pushed instead of landing cleanly, or double-push the
                    // same kind if it happens to already be on the stack.
                    openDeepLinkedSection(kind)
                }
                .onChange(of: router.pendingLibraryAO3Route, initial: true) { _, route in
                    guard let route else { return }
                    path = NavigationPath()
                    path.append(route)
                    router.pendingLibraryAO3Route = nil
                }
        }
        // Declared on the stack itself so the cards inside it and the screens
        // pushed from it resolve the same namespace — that pairing is what the
        // zoom transition matches on.
        .environment(\.workCardTransitionNamespace, cardZoomNamespace)
        .sheetOriginScope(cardZoomNamespace)
        .libraryShelfShortcuts(path: $path, onOpen: exitSelectMode)
        .workFileImporter(
            isPresented: $isChoosingImportFiles,
            isImporting: $isImportingFiles,
            progressText: $importFilesProgress
        )
    }

    /// Named rather than an inline closure, for the same reason as
    /// `openDeepLinkedSection` below: this body sits right at the edge of what
    /// Swift's type checker will solve, and a multi-argument closure inside the
    /// modifier chain pushed it over — the compile did not fail, it stopped
    /// terminating.
    private func sectionList(_ route: LibrarySectionRoute) -> some View {
        LibrarySectionListView(
            kind: route.kind,
            originKicker: route.originKicker,
            initialSelecting: isSelecting,
            initialSelection: selection
        )
        // A shortcut can put one section in another's place. It starts afresh, without the filters and
        // the selection of the one before.
        .id(route)
    }

    @ViewBuilder
    private func queuesDestination(_ destination: AllReadingQueuesDestination) -> some View {
        if destination.initialQueueID == nil {
            AllReadingQueuesGridView()
        } else {
            ReadingQueueBrowserView(initialQueueID: destination.initialQueueID, originKicker: "Library")
        }
    }

    private func catalogueDestination(_ destination: LibraryCatalogueDestination) -> some View {
        LibraryCatalogueListView(kind: destination.kind)
    }

    /// Extracted from the `onChange` closure: inline, the added branch tipped this
    /// view's body past what the type checker would solve in reasonable time.
    private func openDeepLinkedSection(_ kind: LibrarySectionKind) {
        path = NavigationPath()
        let origin = router.pendingLibrarySectionOrigin ?? "Library"
        path.append(LibrarySectionRoute(kind: kind, originKicker: origin))
        router.pendingLibrarySection = nil
        router.pendingLibrarySectionOrigin = nil
    }

    // MARK: Dashboard

    /// Fingerprint of everything that should rebuild section slices. Kept coarse
    /// (counts + newest stamp + filter/privacy bits) so we don't re-filter on
    /// unrelated body passes, but still refresh when the user filters or reveals.
    private var sectionsRevision: String {
        let newest = Int(works.map(\.lastModifiedAt).max()?.timeIntervalSince1970 ?? 0)
        let lifecycleBits = works.reduce(into: 0) { partial, work in
            if work.isQueuedForLater { partial += 1 }
            if work.isSaved { partial += 2 }
            if work.isFinished { partial += 4 }
            if work.isFavorite { partial += 8 }
            if work.hasEPUB { partial += 16 }
        }
        return [
            "\(works.count)",
            "\(newest)",
            "\(lifecycleBits)",
            // All of them, not a subset: see `LibraryFilters.revisionKey`.
            filters.revisionKey,
            "\(hideMature)",
            "\(matureMode.rawValue)",
            "\(gate.revealGeneration)",
            "\(gate.revealAll)",
            "\(gate.revealedIDs.count)",
            "\(gate.revealedRemoteIDs.count)",
        ].joined(separator: "|")
    }

    private func rebuildSectionCache() {
        let filters = privacySafeFilters
        var next: [LibrarySectionKind: [SavedWork]] = [:]
        let localKinds: [LibrarySectionKind] = [
            .readingNow, .savedForLater, .finished, .downloaded, .history, .favorites
        ]
        for kind in localKinds {
            next[kind] = filters.apply(
                to: kind.works(from: works, visible: passesPrivacy), gate: gate, hideMature: hideMature
            )
        }
        sectionCache = next
        let imported = works.filter { work in
            LibraryShelfID.isImported(origin: work.origin, isQueueOnly: work.isQueueOnlyWork)
                && passesPrivacy(work)
        }
        importedCache = filters.apply(to: imported, gate: gate, hideMature: hideMature)
        let libraryWorks = Array(visibleLibraryWorks)
        let downloadedWorks = libraryWorks.filter(\.isDownloaded)
        libraryHeader = LibraryHeaderFacts(
            workCount: libraryWorks.count,
            downloadedCount: downloadedWorks.count,
            downloadedBytes: downloadedWorks.reduce(0) { $0 + queueWorkFileSize($1.fileURL) }
        )
        filteredDownloadedBytes = (next[.downloaded] ?? []).reduce(0) { $0 + queueWorkFileSize($1.fileURL) }

        // One chip per fandom family. Concealed rows don't supply named filters.
        let counts: [String: Int] = gate.worksExposingMetadata(in: libraryWorks, enabled: hideMature)
            .flatMap { Set($0.workFandoms.map(FandomDisplayName.bareTitle)) }
            .reduce(into: [:]) { $0[$1, default: 0] += 1 }
        topFandomsCache = counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(10)
            .map(\.key)
        topFandomsCachePrivacyKey = fandomPrivacyKey

        hasSectionCache = true
    }

    private func cachedWorks(for kind: LibrarySectionKind) -> [SavedWork] {
        sectionCache[kind] ?? []
    }

    /// Whether Library shows its first-launch empty state instead of the shelves
    /// dashboard. A visible library work, collection, user-created queue, or visible item
    /// in Recently Deleted keeps the dashboard available so those shelves and
    /// recovery rows stay directly reachable.
    nonisolated static func showsEmptyLibraryState(
        hasVisibleWorks: Bool,
        collectionCount: Int,
        userQueueCount: Int,
        recentlyDeletedCount: Int
    ) -> Bool {
        !hasVisibleWorks && collectionCount == 0 && userQueueCount == 0 && recentlyDeletedCount == 0
    }

    enum EmptyLibraryMenuDestination: Equatable, Sendable {
        case queues
        case ao3(LibraryAO3Route)
    }

    /// Destinations kept in Library's More menu while the empty state replaces
    /// the dashboard, so Queues and On AO3 lists stay reachable.
    static func emptyLibraryMoreMenuDestinations(
        showsEmptyState: Bool
    ) -> [EmptyLibraryMenuDestination] {
        guard showsEmptyState else { return [] }
        return [.queues] + LibraryAO3Route.allCases.map { .ao3($0) }
    }

    private var showsEmptyLibrary: Bool {
        !hasRecentlyDeletedRows && Self.showsEmptyLibraryState(
            // Every work that passes privacy, queue-only (Saved for Later) included — the same list Filter uses.
            hasVisibleWorks: works.contains(where: passesPrivacy),
            collectionCount: collections.count,
            userQueueCount: shelfQueues.count,
            recentlyDeletedCount: recentlyDeletedCount
        )
    }

    private var dashboard: some View {
        DashboardRegionHost {
            // The section cache is usually ready one yield after the first paint.
            DashboardTabHandoff(
                isReady: hasSectionCache,
                title: "Library",
                sectionTitles: pageArrangement.sections.map(\.id.title)
                    + (pageArrangement.buttons.isEmpty ? [] : ["Shelves"]),
                showFilterChips: true
            ) {
                if LibrarySearch.isSearching(librarySearch) {
                    LibrarySearchResults(works: selectionRows, query: librarySearch, row: { ledgerRow($0) })
                        .dashboardLeadingRegion(fillsHeight: true)
                } else if showsEmptyLibrary {
                    emptyLibraryView
                } else {
                    realDashboard
                }
            }
        }
    }

    private var emptyLibraryView: some View {
        ContentUnavailableView {
            Label("Your library is empty", systemImage: "books.vertical")
        } description: {
            Text("Works you download from AO3 or import from Files appear here, ready to read offline.")
        } actions: {
            Button("Browse AO3") {
                router.selection = .browse
            }
            .buttonStyle(.kudosPrimary)

            Button {
                isChoosingImportFiles = true
            } label: {
                if isImportingFiles {
                    HStack(spacing: 8) {
                        ProgressView().accentFill()
                        Text(importFilesProgress ?? "Importing…")
                    }
                } else {
                    Text("Import Files")
                }
            }
            .foregroundStyle(.accentInk)
            .disabled(isImportingFiles)
            .accessibilityLabel("Import Files")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var realDashboard: some View { shelvesDashboard }

    private var shelvesDashboard: some View {
        let duoSplit = pageArrangement.duoPaneSections()
        let isDuoSplitLandscape = duoLayout.isFoldSplitLandscape(rightToLeft: layoutDirection == .rightToLeft)
        return DuoFoldAdaptiveScrollHost(onRefresh: { await refreshLibraryDashboard() }) {
            HoldMenuTipRow()
            libraryHeaderLink
                .duoScrollAnchor("libraryHeader")
            fandomFilterBar
                .duoScrollAnchor("fandomFilterBar")
            ForEach(duoSplit.leading) { section in
                arrangedSection(section)
                    .duoScrollAnchor("section:\(section.id.rawValue)")
            }
        } trailing: {
            ForEach(duoSplit.trailing) { section in
                arrangedSection(section)
                    .duoScrollAnchor("section:\(section.id.rawValue)")
            }
            if !pageArrangement.buttons.isEmpty {
                LibraryShelfButtonGrid(
                    buttons: pageArrangement.buttons,
                    counts: shelfCounts,
                    forcesCompactColumns: true,
                    onEdit: { editShelvesAsk.ask(from: LibraryShelfButtonGrid.editOrigin) },
                    onOpen: openShelf
                )
                .duoScrollAnchor("shelves")
            }
            onAO3Panel
                .duoScrollAnchor("onAO3")
            if hasRecentlyDeletedRows {
                recentlyDeletedRow
                    .duoScrollAnchor("recentlyDeleted")
            }
        } fallback: {
            HoldMenuTipRow()
                .dashboardLeadingRegion()
            libraryHeaderLink
                .duoScrollAnchor("libraryHeader")
            fandomFilterBar
                .duoScrollAnchor("fandomFilterBar")
            ForEach(pageArrangement.sections) { section in
                arrangedSection(section)
                    .duoScrollAnchor("section:\(section.id.rawValue)")
            }
            if !pageArrangement.buttons.isEmpty {
                LibraryShelfButtonGrid(
                    buttons: pageArrangement.buttons,
                    counts: shelfCounts,
                    forcesCompactColumns: isDuoSplitLandscape,
                    onEdit: { editShelvesAsk.ask(from: LibraryShelfButtonGrid.editOrigin) },
                    onOpen: openShelf
                )
                .dashboardLeadingRegion()
                .duoScrollAnchor("shelves")
            }
            onAO3Panel
                .dashboardLeadingRegion()
                .duoScrollAnchor("onAO3")
            if hasRecentlyDeletedRows {
                recentlyDeletedRow
                    .dashboardLeadingRegion()
                    .duoScrollAnchor("recentlyDeleted")
            }
        }
    }

    private var onAO3Panel: some View {
        let routes = LibraryAO3Route.allCases
        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(title: "On AO3")

            VStack(spacing: 0) {
                ForEach(Array(routes.enumerated()), id: \.element) { index, route in
                    Button {
                        path.append(route)
                    } label: {
                        LibraryAO3Row(
                            title: route.title,
                            systemImage: route.systemImage,
                            count: cachedAO3Count(route),
                            showsSeparator: index < routes.count - 1
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func cachedAO3Count(_ route: LibraryAO3Route) -> String? {
        AO3AccountListCountsCache.shared.count(
            for: route.countKind,
            authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        )?.displayText
    }

    /// Only shown once something is actually pending deletion — matches every other
    /// section's hide-when-empty convention. A plain row rather than a card carousel,
    /// since it spans three different record types rather than a list of works.
    private var recentlyDeletedRow: some View {
        Button {
            path.append(RecentlyDeletedDestination())
        } label: {
            // 1c: a subject row on the app's panel ground, not a material tile.
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondaryInk)
                Text("Recently Deleted")
                    .font(.system(size: recentlyDeletedTitleSize, weight: .semibold))
                Spacer()
                if recentlyDeletedCount > 0 {
                    Text(recentlyDeletedCount.compactCount)
                        .font(.system(size: recentlyDeletedCountSize))
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .subjectPanel()
            .padding(.horizontal, CardListMetrics.sideMargin)
        }
        .buttonStyle(.plain)
    }

    /// A purely local section carousel (Reading Now / Finished / Downloaded).
    /// Reads pre-filtered slices from `sectionCache`.
    private func localCarousel(
        _ shelf: LibraryShelfID,
        kind: LibrarySectionKind,
        countText: String? = nil,
        emptyMessage: String? = nil
    ) -> some View {
        let sectionWorks = cachedWorks(for: kind)
        return WorkCarouselSection(
            title: shelf.title,
            hasItems: !sectionWorks.isEmpty,
            itemCount: sectionWorks.count,
            countText: countText,
            visibleCount: min(sectionWorks.count, 12),
            actionTitle: "See All",
            onSeeAll: !sectionWorks.isEmpty
                ? { openShelf(shelf) }
                : nil,
            onOpen: { openShelf(shelf) }
        ) {
            ForEach(sectionWorks.prefix(12)) { work in
                localCarouselCard(
                    work: work,
                    shelf: shelf,
                    footer: footer(kind, work),
                    progress: progress(kind, work),
                    metadataStyle: kind == .downloaded ? .downloaded : .standard
                )
            }
        } emptyState: {
            SectionEmptyState(message: emptyMessage ?? kind.emptyMessage, systemImage: kind.emptyIcon)
        }
    }

    private var collectionsCarousel: some View {
        WorkCarouselSection(
            title: LibraryShelfID.collections.title,
            hasItems: !collections.isEmpty,
            itemCount: collections.count,
            cardSpacing: CarouselCardMetrics.coverStackSpacing,
            cardWidth: CarouselCardMetrics.stackWidth,
            visibleCount: min(collections.count, 12),
            actionTitle: "See All",
            onSeeAll: !collections.isEmpty ? { openShelf(.collections) } : nil,
            onOpen: { openShelf(.collections) }
        ) {
            // The "New collection" card is the toolbar's "+" now (owner,
            // 2026-10-01: global actions live in the top-right chrome).
            ForEach(collections.prefix(12)) { collection in
                let route = CollectionCardRoute(collection: collection, place: .libraryShelf)
                NavigationLink(value: route) {
                    CollectionCard(collection: collection)
                        .collectionZoomSource(route)
                        .collectionCardMenu(collection)
                }
                .buttonStyle(.plain)
            }
        } emptyState: {
            Text("Use + above to create a collection for works you want to group together.")
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
        }
    }

    @ViewBuilder
    private func arrangedSection(_ section: LibraryPageSection) -> some View {
        // AX5 board: generated cover carousels on shelves give way to vertical rows.
        let effectiveStyle: LibrarySectionStyle = ShelfAccessibilityLayout.usesVerticalRows(dynamicTypeSize)
            ? .list
            : section.style
        switch section.id {
        case .collections:
            if effectiveStyle == .list {
                collectionsList
            } else {
                collectionsCarousel
            }
        case .queues:
            if effectiveStyle == .list {
                queuesList
            } else {
                queuesCarousel
            }
        case .imported:
            importedSection(effectiveStyle)
        default:
            if let kind = shelfKind(section.id) {
                if effectiveStyle == .list {
                    workListSection(section.id, kind: kind)
                } else {
                    localCarousel(
                        section.id,
                        kind: kind,
                        countText: downloadedCountText(for: section.id),
                        emptyMessage: emptyCopy(for: section.id)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var libraryHeaderLink: some View {
        if isSelecting {
            let countText = WorkSelectionTitle.count(
                selected: selectedWorks.count,
                of: selectableWorks.count
            )
            let line = Text("\(selectedWorks.count) ")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                + Text("of \(selectableWorks.count) selected").foregroundStyle(.secondaryInk)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                line
                    .font(.subheadline)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, -20)
            .accessibilityLabel(countText)
            .dashboardLeadingRegion()
        } else {
            let bytes = LocalStorageFootprint.formatted(bytes: libraryHeader.downloadedBytes)
            let tally = LibraryPageArrangement.headerTally(
                works: libraryHeader.workCount,
                downloaded: libraryHeader.downloadedCount,
                byteText: bytes
            )
            let phrase = LibraryPageArrangement.workCountPhrase(libraryHeader.workCount)
            let line = Text(phrase).fontWeight(.semibold).foregroundStyle(.primary)
                + Text(" · \(libraryHeader.downloadedCount) downloaded · \(bytes)").foregroundStyle(.secondaryInk)
            Button {
                path.append(LibraryCatalogueDestination(kind: .allWorks))
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    line
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, -20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("All Works, \(tally)")
            .accessibilityHint("Opens every work in the library")
            .dashboardLeadingRegion()
        }
    }

    private var shelfCounts: [LibraryShelfID: Int] {
        Dictionary(uniqueKeysWithValues: LibraryShelfID.allCases.map { ($0, shelfCount($0)) })
    }

    private func shelfCount(_ shelf: LibraryShelfID) -> Int {
        switch shelf {
        case .favourites: cachedWorks(for: .favorites).count
        case .collections: collections.count
        case .downloaded: cachedWorks(for: .downloaded).count
        case .wantToRead: cachedWorks(for: .savedForLater).count
        case .readingNow: cachedWorks(for: .readingNow).count
        case .finished: cachedWorks(for: .finished).count
        case .queues: shelfQueues.count
        case .history: cachedWorks(for: .history).count
        case .imported: importedCache.count
        }
    }

    private var shelfQueues: [ReadingQueue] {
        readingQueues
            .filter(\.isUserQueue)
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
    }

    private func shelfKind(_ shelf: LibraryShelfID) -> LibrarySectionKind? {
        switch shelf {
        case .favourites: .favorites
        case .downloaded: .downloaded
        case .wantToRead: .savedForLater
        case .readingNow: .readingNow
        case .finished: .finished
        case .history: .history
        case .collections, .queues, .imported: nil
        }
    }

    private func emptyCopy(for shelf: LibraryShelfID) -> String {
        switch shelf {
        case .wantToRead:
            LibrarySectionKind.savedForLater.emptyMessage
        case .imported:
            "Works you import, or bring in from another site, appear here."
        case .queues:
            "You have no queues yet. Open Queues to add one."
        case .collections:
            "Use + above to create a collection for works you want to group together."
        default:
            shelfKind(shelf)?.emptyMessage ?? ""
        }
    }

    private func downloadedCountText(for shelf: LibraryShelfID) -> String? {
        guard shelf == .downloaded else { return nil }
        let count = cachedWorks(for: .downloaded).count
        guard count > 0 else { return nil }
        return "\(count.compactCount) · \(LocalStorageFootprint.formatted(bytes: filteredDownloadedBytes))"
    }

    private func openShelf(_ shelf: LibraryShelfID) {
        path.append(LibraryShelfDestination.destination(for: shelf))
    }

    private func workListSection(_ shelf: LibraryShelfID, kind: LibrarySectionKind) -> some View {
        let sectionWorks = cachedWorks(for: kind)
        return LibraryCollapsingShelf(
            title: shelf.title,
            count: sectionWorks.count,
            countText: downloadedCountText(for: shelf),
            actionTitle: "See All",
            onSeeAll: sectionWorks.isEmpty
                ? nil
                : { openShelf(shelf) },
            onOpen: { openShelf(shelf) }
        ) {
            if sectionWorks.isEmpty {
                SectionEmptyState(message: emptyCopy(for: shelf), systemImage: kind.emptyIcon)
                    .padding(.horizontal, 16)
            } else {
                VStack(spacing: 8) {
                    ForEach(sectionWorks.prefix(12)) { work in
                        ledgerRow(work)
                    }
                    if ShelfAccessibilityLayout.usesVerticalRows(dynamicTypeSize), sectionWorks.count > 12 {
                        ListMoreRow(
                            count: sectionWorks.count - 12,
                            sectionTitle: shelf.title,
                            leadingInset: 0,
                            action: { openShelf(shelf) }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func importedSection(_ style: LibrarySectionStyle) -> some View {
        let sectionWorks = importedCache
        return LibraryCollapsingShelf(
            title: LibraryShelfID.imported.title,
            count: sectionWorks.count,
            actionTitle: "See All",
            onSeeAll: sectionWorks.isEmpty
                ? nil
                : { openShelf(.imported) },
            onOpen: { openShelf(.imported) }
        ) {
            if sectionWorks.isEmpty {
                SectionEmptyState(message: emptyCopy(for: .imported), systemImage: "doc")
                    .padding(.horizontal, 16)
            } else if style == .list {
                VStack(spacing: 8) {
                    ForEach(sectionWorks.prefix(12)) { work in
                        ledgerRow(work)
                    }
                    if ShelfAccessibilityLayout.usesVerticalRows(dynamicTypeSize), sectionWorks.count > 12 {
                        ListMoreRow(
                            count: sectionWorks.count - 12,
                            sectionTitle: LibraryShelfID.imported.title,
                            leadingInset: 0,
                            action: { openShelf(.imported) }
                        )
                    }
                }
                .padding(.horizontal, 16)
            } else {
                DashboardCardShelf {
                    ForEach(sectionWorks.prefix(12)) { work in
                        localCarouselCard(work: work, shelf: .imported, footer: nil, progress: nil)
                    }
                }
            }
        }
    }

    private func ledgerRow(_ work: SavedWork) -> some View {
        let selected = allowsSelection(work) && selection.contains(work.id)
        let toggle: (() -> Void)? = isSelecting ? { toggleSelection(work) } : nil
        return SensitiveWorkRow(
            work: work,
            openMode: .reader,
            onSelect: selectAction(for: work),
            isSelecting: isSelecting,
            isSelected: selected,
            onToggleSelection: toggle,
            presentation: .ledger,
            showsFavoriteStar: true,
            showsFullLedgerStats: true,
            showsSummary: false,
            usesInlineNavigation: !isSelecting
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
            shape.fill(themeManager.appTheme.cardSurface)
                .overlay(
                    shape.strokeBorder(
                        selected ? AnyShapeStyle(.tint) : AnyShapeStyle(themeManager.appTheme.cardBorder),
                        lineWidth: selected ? 2 : 0.5
                    )
                )
        }
    }

    private var collectionsList: some View {
        LibraryCollapsingShelf(
            title: LibraryShelfID.collections.title,
            count: collections.count,
            actionTitle: "See All",
            onSeeAll: collections.isEmpty ? nil : { openShelf(.collections) },
            onOpen: { openShelf(.collections) }
        ) {
            if collections.isEmpty {
                Text(emptyCopy(for: .collections))
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            } else {
                VStack(spacing: 8) {
                    ForEach(collections.prefix(12)) { collection in
                        let route = CollectionCardRoute(collection: collection, place: .libraryShelf)
                        NavigationLink(value: route) {
                            CollectionLedgerRow(
                                collection: collection,
                                previewWorks: collectionPreviews(collection)
                            )
                            .collectionZoomSource(route)
                        }
                        .buttonStyle(.plain)
                        .collectionCardMenu(collection)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func collectionPreviews(_ collection: WorkCollection) -> [SavedWork] {
        collection.works.filter { work in
            !work.isPendingDeletion && !gate.isConcealed(work, enabled: hideMature)
        }
    }

    private var queuesCarousel: some View {
        let shownQueues = Array(shelfQueues.prefix(12))
        let smartSnapshot = shownQueues.contains { $0.kind == .smart }
            ? ReadingQueueService.SmartLibrarySnapshot(
                works: works,
                aliases: TagAliasResolver(models: tagAliases)
            )
            : nil
        return WorkCarouselSection(
            title: LibraryShelfID.queues.title,
            hasItems: !shelfQueues.isEmpty,
            itemCount: shelfQueues.count,
            cardSpacing: ReadingQueueCard.spacing,
            cardWidth: ReadingQueueCard.width,
            visibleCount: shownQueues.count,
            actionTitle: "See All",
            onSeeAll: !shelfQueues.isEmpty ? { openShelf(.queues) } : nil,
            onOpen: { openShelf(.queues) }
        ) {
            ForEach(shownQueues) { queue in
                NavigationLink(value: AllReadingQueuesDestination(initialQueueID: queue.id)) {
                    ReadingQueueCard(
                        queue: queue,
                        precomputedSmartWorks: queue.kind == .smart ? smartSnapshot?.matching(queue, where: passesPrivacy) : nil
                    )
                }
                .buttonStyle(.plain)
            }
        } emptyState: {
            VStack(alignment: .leading, spacing: 8) {
                Text(emptyCopy(for: .queues))
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Queues") {
                    path.append(AllReadingQueuesDestination(initialQueueID: nil))
                }
                .foregroundStyle(.accentFill)
            }
        }
    }

    private var queuesList: some View {
        let shownQueues = Array(shelfQueues.prefix(12))
        let smartSnapshot = shownQueues.contains { $0.kind == .smart }
            ? ReadingQueueService.SmartLibrarySnapshot(
                works: works,
                aliases: TagAliasResolver(models: tagAliases)
            )
            : nil
        return LibraryCollapsingShelf(
            title: LibraryShelfID.queues.title,
            count: shelfQueues.count,
            actionTitle: "See All",
            onSeeAll: shelfQueues.isEmpty ? nil : { openShelf(.queues) },
            onOpen: { openShelf(.queues) }
        ) {
            if shelfQueues.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(emptyCopy(for: .queues))
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Queues") {
                        path.append(AllReadingQueuesDestination(initialQueueID: nil))
                    }
                    .foregroundStyle(.accentFill)
                }
                .padding(.horizontal, 16)
            } else {
                VStack(spacing: 8) {
                    ForEach(shownQueues) { queue in
                        NavigationLink(value: AllReadingQueuesDestination(initialQueueID: queue.id)) {
                            LibraryQueueLedgerRow(
                                queue: queue,
                                precomputedSmartWorks: queue.kind == .smart ? smartSnapshot?.matching(queue, where: passesPrivacy) : nil
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// A light, horizontal quick-filter chip row: tap a fandom to filter every
    /// section to it (the full faceted filters stay behind the "Filters" button).
    /// A trailing Reset chip appears whenever any filter (chip or inspector) is
    /// active.
    ///
    /// Pills, not the rounded rects the results rails use. Spec 1c and 1ad draw
    /// this row round and the active-filter summary square, and the difference
    /// carries meaning: a pill here is an offer you can tap on and off, where a
    /// rect on a results page states a filter that is already in force.
    @ViewBuilder
    private var fandomFilterBar: some View {
        let fandoms = topFandomsCachePrivacyKey == fandomPrivacyKey ? topFandomsCache : []
        let selection = privacySafeFilters
        if !fandoms.isEmpty || selection.hasActiveFilters {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if !fandoms.isEmpty {
                        // The Filters panel can pick several fandoms; one fill cannot slide to two pills.
                        let glides = selection.fandoms.count <= 1
                        HStack(spacing: 8) {
                            filterChip("All", selected: selection.fandoms.isEmpty, glides: glides) {
                                filters.fandoms = []
                            }
                            ForEach(fandoms, id: \.self) { fandom in
                                filterChip(fandom, selected: selection.fandoms.contains(fandom), glides: glides) {
                                    filters.fandoms = filters.fandoms.contains(fandom) ? [] : [fandom]
                                }
                            }
                        }
                        .pillGlideRow(selection: selection.fandoms)
                    }
                    if selection.hasActiveFilters {
                        Button {
                            withAnimationUnlessReduced(.snappy, reduceMotion: reduceMotion) { filters = LibraryFilters() }
                        } label: {
                            // Quieter than the filter pills beside it — spec 1c
                            // drops its fill to 6% and its text to 50%, because
                            // undoing is not one of the choices on offer, it is
                            // the way out of them.
                            SubjectChip(text: "Reset", style: .pill(isSelected: false), systemImage: "xmark")
                                .opacity(0.7)
                        }
                        .buttonStyle(.plain)
                        .pillHitTarget()
                        .accessibilityLabel("Reset filters")
                    }
                }
                .padding(.horizontal, 16)
            }
            .horizontalScrollViewport()
            .pillRailHitMargin()
            .dashboardLeadingRegion()
        }
    }

    private func filterChip(
        _ text: String, selected: Bool, glides: Bool, action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimationUnlessReduced(.snappy, reduceMotion: reduceMotion) { action() }
        } label: {
            LibraryGlidePill(text: text, isSelected: selected, glides: glides)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .pillHitTarget()
    }

    // MARK: Card details

    private func footer(_ kind: LibrarySectionKind, _ work: SavedWork) -> String? {
        switch kind {
        case .readingNow: WorkReadingPosition.cardProgressLabel(progress: work.publicationProgress)
        case .finished: "Finished"
        case .favorites: rereadFooter(work)
        default: nil
        }
    }

    /// Board 01: "Read Aug 2" for a single finish, "Read ×2 · Oct 24" for rereads.
    /// Returns nil for an in-progress favourite so live reading progress displays instead.
    private func rereadFooter(_ work: SavedWork) -> String? {
        if !work.isFinished, (work.startedReadingProgress ?? 0) > 0 { return nil }
        let finishes = finishingSessions.filter { $0.workID == work.id }
        return LibraryFavouriteCardCopy.footer(
            finishCount: finishes.count,
            lastFinishedAt: finishes.map(\.endedAt).max()
        )
    }

    private func progress(_ kind: LibrarySectionKind, _ work: SavedWork) -> Double? {
        kind == .readingNow ? work.startedReadingProgress : nil
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            #if !os(iOS)
            ToolbarItem(placement: .confirmationAction) {
                SelectAllButton(allSelected: allSelectableSelected, action: toggleSelectAll)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                WorkBulkActionBar(selectedWorks: selectedWorks, onDeleted: exitSelectMode, onDone: exitSelectMode)
            }
            #endif
            if hideMature {
                ToolbarItem(placement: .primaryAction) {
                    MatureRevealToggle()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingSelectionList.toggle()
                } label: {
                    Label(
                        showingSelectionList ? "Show Carousels" : "Show Detailed List",
                        systemImage: showingSelectionList ? "rectangle.grid.1x2" : "list.bullet.rectangle"
                    )
                }
                .help(showingSelectionList ? "Show carousels" : "Show detailed list")
            }
        } else {
            let showsMature = hideMature
            // Keep Insights reachable in Hide mode, including for an empty Library.
            // Its presence must reveal nothing about hidden works or their reading log.
            let showsStatistics = (hideMature && matureMode == .hide)
                || HomeReadingStats.showsReadingInsightsMenuEntry(
                    liveWorkCount: works.count,
                    sessionCount: finishingSessions.count + (hasReadingLogSessions ? 1 : 0)
                )
            let showsSelect = !visibleLibraryWorks.isEmpty
            let showsFilters = works.contains(where: passesPrivacy)
            let showsMoreMenu = true
            // Gated as a whole, not just its inner pieces — an empty HStack (or a
            // WorkListMoreMenu with no items) still reserves an (empty-looking)
            // toolbar slot, which is exactly what showed a blank "..." button when
            // the Library was empty.
            // New Collection is always there — it was the collections shelf's
            // first card (owner, 2026-10-01). Edit Shelves, Privacy and Reading
            // Insights live behind "...".
            if duoLayout.usesSingleRailActionGroup {
                // Duo vertical rail (N9): all actions sit in one glass group (no spacer split).
                ToolbarItemGroup(placement: .primaryAction) {
                    if showsFilters {
                        FilterButton(filtersActive: filters.hasActiveFilters,
                                     showingFilters: router.isShowing(.libraryFilters),
                                     onClearFilters: { filters = LibraryFilters() })
                            .labelStyle(.iconOnly)
                    }
                    LibraryAddMenu(queueFirst: false, isImporting: isImportingFiles, perform: add)
                    if showsMoreMenu {
                        libraryMoreMenu(showsMature: showsMature, showsSelect: showsSelect, showsStatistics: showsStatistics)
                    }
                }
            } else {
                // The filter, + and ••• share one pill: adjacent items in one placement do.
                // Select lives in ••• (owner, 2026-11-09), in the app's menu order:
                // Mature · Select · page items.
                if showsFilters {
                    ToolbarItem(placement: .primaryAction) {
                        FilterButton(filtersActive: filters.hasActiveFilters,
                                     showingFilters: router.isShowing(.libraryFilters),
                                     onClearFilters: { filters = LibraryFilters() })
                            .labelStyle(.iconOnly)
                    }
                    .toolbarZoomSource("filters", in: cardZoomNamespace)
                }
                // Items, not a group, so the sheets the menu opens grow out of the +
                // alone (audit #4); adjacent items in one placement still share the pill.
                ToolbarItem(placement: .primaryAction) {
                    LibraryAddMenu(queueFirst: false, isImporting: isImportingFiles, perform: add)
                }
                .toolbarZoomSource("newCollection", in: cardZoomNamespace)
                if showsMoreMenu {
                    ToolbarItem(placement: .primaryAction) {
                        libraryMoreMenu(showsMature: showsMature, showsSelect: showsSelect, showsStatistics: showsStatistics)
                    }
                    // Edit Shelves' row is gone by the time its sheet opens.
                    .toolbarZoomSource("libraryMenu", in: cardZoomNamespace)
                }
            }
        }
    }

    private func add(_ action: LibraryAddAction) {
        switch action {
        case .newCollection:
            newCollectionAsk.ask(from: toolbarOrigin("newCollection"))
        case .newQueue:
            newQueueAsk.ask(from: toolbarOrigin("newCollection"))
        case .importFiles:
            isChoosingImportFiles = true
        }
    }

    private func libraryMoreMenu(showsMature: Bool, showsSelect: Bool, showsStatistics: Bool) -> some View {
        WorkListMoreMenu {
            Button {
                editShelvesAsk.ask(from: toolbarOrigin("libraryMenu"))
            } label: {
                Label("Edit Shelves", systemImage: "square.grid.2x2")
            }
            if showsMature {
                MatureRevealToggle()
            }
            if showsSelect {
                Button {
                    enterSelectMode()
                } label: {
                    Label("Select", systemImage: "checklist")
                }
            }
            // A page item, so after the shelf controls (pass2-2).
            if showsStatistics {
                NavigationLink(value: ReadingInsightsDestination()) {
                    Label("Reading Insights", systemImage: "chart.bar.xaxis")
                }
            }
            let emptyDestinations = Self.emptyLibraryMoreMenuDestinations(
                showsEmptyState: hasSectionCache && showsEmptyLibrary
            )
            if !emptyDestinations.isEmpty {
                Section {
                    if emptyDestinations.contains(.queues) {
                        Button {
                            path.append(AllReadingQueuesDestination(initialQueueID: nil))
                        } label: {
                            Label("Open Queues", systemImage: LibraryShelfID.queues.systemImage)
                        }
                    }
                }
                let ao3Routes = emptyDestinations.compactMap { destination -> LibraryAO3Route? in
                    if case let .ao3(route) = destination { return route }
                    return nil
                }
                if !ao3Routes.isEmpty {
                    Section("On AO3") {
                        ForEach(ao3Routes, id: \.self) { route in
                            Button {
                                path.append(route)
                            } label: {
                                Label(route.title, systemImage: route.systemImage)
                            }
                        }
                    }
                }
            }
        }
        .labelStyle(.iconOnly)
    }

    // MARK: Loading

    /// Fills in the filter metadata (categorized Work Tags, warnings, categories,
    /// language, word count) for any saved works that predate it. First seeds tags from
    /// each downloaded work's on-disk EPUB (pure local — so downloaded works always keep
    /// their tags, even when deleted from AO3), then refreshes from AO3 once for works
    /// that still need the categorized/extra data. Runs over *all* works — not the
    /// filtered subset — so a work isn't kept hidden by a filter it would actually match.
    /// Sequential, so it never bursts requests; each step is guarded and skips works that
    /// are already complete, have no EPUB, or no AO3 source.
    private func backfillFilterMetadata() async {
        for work in works where !work.isQueueOnlyWork {
            // A cancelled `.task` must stop here, not spin through every remaining
            // work stamping attempts it never made (T-255).
            if Task.isCancelled { break }
            await WorkTags.backfillFromEPUB(for: work, in: context)
            if work.needsAO3Refresh {
                await WorkTags.refreshFromAO3(for: work, in: context)
            }
        }
    }

    // MARK: Multi-select / bulk actions

    /// All local works visible under privacy + the active filters, for the
    /// select-mode list. Already newest-first from the query.
    private var selectableWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(selectionRows, gate: gate, hideMature: hideMature)
    }

    /// The whole Library as a list, narrowed by the page's filters and search.
    private var selectionRows: [SavedWork] {
        // A search also finds what only a shelf lists, such as Want to Read.
        let shelved = LibrarySearch.isSearching(librarySearch) ? Set(sectionCache.values.joined().map(\.id)) : []
        let held = works.filter { (!$0.isQueueOnlyWork || shelved.contains($0.id)) && passesPrivacy($0) }
        return LibrarySearch.narrow(
            privacySafeFilters.apply(to: held, gate: gate, hideMature: hideMature),
            to: librarySearch, gate: gate, hideMature: hideMature
        )
    }

    private func allowsSelection(_ work: SavedWork) -> Bool {
        LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    private var selectList: some View {
        List {
            Section {
                ForEach(selectionRows) { work in
                    SensitiveWorkRow(
                        work: work,
                        openMode: .reader,
                        isSelecting: true,
                        isSelected: allowsSelection(work) && selection.contains(work.id),
                        onToggleSelection: { toggleSelection(work) }
                    )
                    .cardRow(isSelected: allowsSelection(work) && selection.contains(work.id), chrome: .plain)
                }
            }
        }
        .cardList()
        .appScreenSurface(.content)
        .refreshable {
            let task = Task { await refreshSelectableWorks() }
            refreshTask = task
            await task.value
        }
        .cancelRefreshOnTabChange($refreshTask)
    }

    private var allSelectableSelected: Bool {
        let ids = Set(selectableWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selection)
    }

    private func toggleSelectAll() {
        selection = allSelectableSelected ? [] : Set(selectableWorks.map(\.id))
    }

    private func enterSelectMode(selecting work: SavedWork? = nil) {
        if let work {
            guard allowsSelection(work) else { return }
            selection.insert(work.id)
        }
        showingSelectionList = false
        isSelecting = true
    }

    private func selectAction(for work: SavedWork) -> (() -> Void)? {
        { enterSelectMode(selecting: work) }
    }

    private func exitSelectMode() {
        isSelecting = false
        showingSelectionList = false
        selection = []
    }

    @ViewBuilder
    private func localCarouselCard(
        work: SavedWork,
        shelf: LibraryShelfID,
        footer: String?,
        progress: Double?,
        metadataStyle: WorkCoverMetadataStyle = .standard
    ) -> some View {
        localCoverCard(
            work: work,
            shelf: shelf,
            footer: footer,
            progress: progress,
            metadataStyle: metadataStyle
        )
    }

    @ViewBuilder
    private func localCoverCard(
        work: SavedWork,
        shelf: LibraryShelfID,
        footer: String?,
        progress: Double?,
        metadataStyle: WorkCoverMetadataStyle
    ) -> some View {
        if isSelecting {
            SensitiveWorkCoverCard(
                work: work,
                footer: footer,
                progress: progress,
                metadataStyle: metadataStyle,
                isSelecting: true,
                isSelected: allowsSelection(work) && selection.contains(work.id),
                onToggleSelection: { toggleSelection(work) }
            )
            .environment(\.workZoomShelf, .library(shelf))
            .localWorkContextMenu(work: work, onSelect: selectAction(for: work), shelf: .library(shelf))
        } else {
            NavigationLink(value: LocalWorkDestination.reader(work).from(.library(shelf))) {
                SensitiveWorkCoverCard(
                    work: work,
                    footer: footer,
                    progress: progress,
                    metadataStyle: metadataStyle
                )
            }
            .buttonStyle(.cardPress)
            .environment(\.workZoomShelf, .library(shelf))
            .localWorkContextMenu(work: work, onSelect: selectAction(for: work), shelf: .library(shelf))
        }
    }

    private func toggleSelection(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }

    private func refreshLibraryDashboard() async {
        _ = await WorkMetadataRefresh.refresh(visibleDashboardWorks, in: context, auth: auth)
    }

    private func refreshSelectableWorks() async {
        _ = await WorkMetadataRefresh.refresh(selectionRows, in: context, auth: auth)
    }

    private var visibleDashboardWorks: [SavedWork] {
        var listed: [SavedWork] = []
        for section in pageArrangement.sections {
            if section.id == .imported {
                listed += importedCache.prefix(12)
            } else if let kind = shelfKind(section.id) {
                listed += dashboardWorks(for: kind)
            }
        }
        return unique(listed)
    }

    private func dashboardWorks(for kind: LibrarySectionKind) -> [SavedWork] {
        Array(cachedWorks(for: kind).prefix(12))
    }

    private func unique(_ works: [SavedWork]) -> [SavedWork] {
        var seen = Set<UUID>()
        return works.filter { seen.insert($0.id).inserted }
    }
}

/// Counts for the line under the Library title. Privacy-filtered, not narrowed
/// by the fandom chips: the header is the whole library.
private struct LibraryHeaderFacts {
    var workCount = 0
    var downloadedCount = 0
    var downloadedBytes: Int64 = 0
}

private extension LibraryAO3Route {
    var title: String {
        switch self {
        case .markedForLater: "Marked for Later"
        case .bookmarks: "Bookmarks"
        case .subscriptions: "Subscriptions"
        case .history: "AO3 History"
        }
    }

    var systemImage: String {
        switch self {
        case .markedForLater: "clock.badge"
        case .bookmarks: "bookmark"
        case .subscriptions: "bell"
        case .history: "clock.arrow.circlepath"
        }
    }

    var kind: AO3AccountWorksList.Kind {
        switch self {
        case .markedForLater: .markedForLater
        case .bookmarks: .bookmarks
        case .subscriptions: .subscriptions
        case .history: .history
        }
    }

    var countKind: AO3AccountListKind {
        switch self {
        case .markedForLater: .markedForLater
        case .bookmarks: .bookmarks
        case .subscriptions: .subscriptions
        case .history: .history
        }
    }
}
