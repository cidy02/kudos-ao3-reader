import SwiftData
import SwiftUI

// Lint: this existing screen coordinates local and remote search state.
/// Native AO3 work search. A search field with an adjacent filter button, results
/// paged through explicitly, and a filter sidebar for
/// fandom, rating, sort, and completion.
struct SearchView: View { // swiftlint:disable:this type_body_length
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.modelContext) private var context
    @Environment(\.duoLayout) var duoLayout
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(AppRouter.self) var router
    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var themeManager
    #if os(iOS)
    @State private var savedSearchesEditMode: EditMode = .inactive
    #endif
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    // Local-first search sources (Global Search, Phase 2): matched on-device, live.
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var savedWorks: [SavedWork]
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @Query(
        filter: #Predicate<WorkCollection> { !$0.isPendingDeletion },
        sort: \WorkCollection.dateAdded, order: .reverse
    )
    private var collections: [WorkCollection]
    @Query(sort: \SavedSearch.dateAdded, order: .reverse) private var savedSearches: [SavedSearch]

    @State var filters = AO3SearchFilters()
    /// Unapplied draft edits in the Duo's Filters pane.
    @State private var dockedDraftFilters = AO3SearchFilters()
    @State private var showsDockedFilters = true
    /// Bumped when a result filter chip is tapped while docked, returning a docked
    /// Sort By / Language subpage to the root Filters pane without claiming `router.panel`.
    @State private var dockedFiltersRevealToken = 0
    /// T-473: how the loaded results are ranked (Filters › Sort By) and Momentum's
    /// baseline. Kept for the session beside `filters`; none of it is sent to AO3.
    @State var ranking = SearchRankingSession()
    /// Name-entry alert for saving the current search.
    @State private var showingSaveDialog = false
    @State private var showingResultsSaveDialog = false
    @State private var saveName = ""
    @State var results: [AO3WorkSummary] = []
    @State var rankTop100 = RankTop100Controller()
    @State private(set) var rankTop100Pages: [Int: AO3SearchPage] = [:]
    @State private var showsRankedResults = false
    @State var libraryIndex = WorkIdentityIndex([])
    @State var currentPage = 1
    /// The page the latest load asked for, until it lands — so Try Again after a
    /// failed next-page request retries that page instead of `runSearch`'s page 1.
    @State var requestedPage: Int?
    @State private var failedPage: Int?
    /// The filters the results on screen were loaded with; nil while a new
    /// search has none yet. The panel edits the live `filters` before Apply, so
    /// they can differ from what is showing.
    @State private var loadedFilters: AO3SearchFilters?
    /// The filters of the last request sent, set before its answer. `loadedFilters` is only
    /// set by an answer, so during the very first search there was nothing to put back when
    /// the filter panel was closed without Apply (audit A30-8).
    @State private(set) var requestedFilters: AO3SearchFilters?
    @State var totalPages = 1
    /// AO3's own result-count heading for the current results, when it sent one.
    @State private var resultSummary: AO3ResultSummary?
    /// Sidebar facets from the page just loaded. Insights reads these; nothing fetches them again.
    @State private var facets = AO3SearchFacets()
    @State private var showingInsights = false
    @State var phase: Phase = .idle
    @State var lastAppendError: String?
    @State private var path = NavigationPath()
    /// Drives the toolbar "expand/collapse all" toggle for the result cards.
    @State var expandAllCards = false
    @AppStorage(WorkListKeys.searchShowSummaries) var showSummaries = true
    /// Bumped on every search load and when backing out to Browse; a load whose
    /// token is stale (superseded by a newer search, or by returning to Browse
    /// before it finished) discards its result instead of re-showing results.
    @State private var loadToken = 0
    struct ActiveSavedSearch: Equatable {
        let id: UUID
        let name: String
        let filters: AO3SearchFilters
    }

    /// A saved search whose page 1 has not loaded yet: Try Again and pull to refresh still
    /// record its open when they succeed, so its "new" badge clears (T-526 third review).
    @State private var pendingSavedSearchOpen: (id: UUID, filters: AO3SearchFilters)?
    /// The saved search currently displayed in results (when launched from Saved Searches
    /// or a Queue's "Find more" action) so queue adds stamp `originSearchID` + `originLabel`.
    @State private var activeSavedSearch: ActiveSavedSearch?
    /// The in-flight search, so a superseded one is actually cancelled rather
    /// than left to finish and have its result thrown away. Without this the
    /// pacer serializes the doomed request's start slot ahead of the one the
    /// user is waiting for.
    @State var loadTask: Task<Void, Never>?
    typealias PageFetch = @MainActor (AO3SearchFilters, Int, URLRequest?) async throws -> AO3SearchPage
    var fetchSearchPage: PageFetch = { filters, page, request in
        try await AO3RequestCoordinator.shared.withSlot {
            try await AO3Client.shared.search(filters: filters, page: page, request: request)
        }
    }
    var rememberSearchPage: @MainActor (AO3SearchPage, RankTop100PageRequest) async -> Void = { result, request in
        await RankTop100Store.shared.remember(result, for: request, at: Date())
    }
    #if DEBUG
    // A hosted test uses the installed state and the panel's real button callbacks.
    var didMountForTests: ((SearchView) -> Void)?
    #endif
    /// One entry per tag-tap drill-down (tag A → tag B → …), so Back can restore the
    /// previous filter level instead of losing it to applyTagSearch's overwrite.
    /// Manual typed searches don't push here — only the tag-tap chain does.
    @State private var filterHistory: [FilterHistoryEntry] = []
    /// The debounced on-device match snapshot the local results list renders from.
    /// Computed once per settled query by `refreshLocalMatches()` — previously five
    /// computed properties re-scanned the library and the whole cached AO3 fandom
    /// catalog twice per keystroke render, which is what made typing hang.
    @State var localMatches = LocalMatches()

    /// On-device matches for the current query — works (via `WorkSearchIndex`),
    /// library fandoms, cached AO3 fandoms, user tags, and collections. Arrays are
    /// already capped to what the list shows.
    struct LocalMatches {
        var works: [SavedWork] = []
        var libraryFandoms: [String] = []
        var ao3Fandoms: [AO3Fandom] = []
        var tags: [Tag] = []
        var collections: [WorkCollection] = []
    }

    /// Everything the debounced local-match compute depends on. A change to any
    /// field restarts the `.task(id:)`: the query as the user types; record counts
    /// so an addition/deletion refreshes a visible result list (and a deleted
    /// model drops out of the snapshot); and the catalog revision so AO3 fandom
    /// matches appear once the disk cache finishes loading mid-typing.
    private struct LocalMatchKey: Equatable {
        let query: String
        let workCount: Int
        let tagCount: Int
        let collectionCount: Int
        let catalogRevision: Int
        /// Hide mode and what has been revealed: both change which works may be listed.
        let privacy: String
    }

    private var localMatchKey: LocalMatchKey {
        LocalMatchKey(
            query: localQuery,
            workCount: savedWorks.count,
            tagCount: allTags.count,
            collectionCount: collections.count,
            catalogRevision: FandomCatalog.shared.revision,
            privacy: "\(hideMature)|\(matureMode.rawValue)|\(gate.revealAll)"
                + "|\(gate.revealedIDs.count)|\(gate.revealedRemoteIDs.count)"
        )
    }

    private struct FilterHistoryEntry {
        let filters: AO3SearchFilters
        let page: Int
        /// The results (and paging) that were on screen at this level, captured when
        /// we drilled deeper. Restored verbatim on Back so returning to a level never
        /// re-hits AO3 — a re-fetch would occasionally come back empty or rate-limited
        /// and strand the user on a blank "no results" page for a level that had works.
        let results: [AO3WorkSummary]
        let totalPages: Int
        /// Captured with the results for the same reason: Back restores this level
        /// verbatim, and a hero card left over from the level we're leaving would
        /// state a total that belongs to a different search.
        let summary: AO3ResultSummary?
        let facets: AO3SearchFacets
    }

    // Multi-select / bulk actions over AO3 search results — the same shared
    // selection shell as Browse's FandomWorksView/TagWorksView.
    @State var bulkSelection = RemoteWorkSelectionController()
    // Select over the live library matches — Library's own local selection
    // shell, so the bulk bar, swipes and menu match its section lists (T-339).
    @State var isSelectingLocal = false
    @State var localSelection: Set<UUID> = []
    @State var isLibraryExpanded = false
    @State var pendingDelete: PendingLibraryDelete?
    @State var pendingRemoval: PendingLibraryRemoval?

    enum Phase: Equatable {
        case idle, loading, loaded, failed(String)
    }

    var isRightToLeft: Bool { layoutDirection == .rightToLeft }

    private var duoInspectorSplit: DuoInspectorSplitGeometry? {
        duoLayout.inspectorSplit(rightToLeft: isRightToLeft)
    }

    /// On the open/Book iPhone Duo, Search splits into results on the leading pane
    /// and a dockable Filters pane on the trailing pane (`Duo-Open-Search`).
    var isFiltersDocked: Bool {
        duoInspectorSplit != nil && path.isEmpty && !bulkSelection.isSelecting && !isSelectingLocal
    }

    private var filterPanelPresented: Binding<Bool> {
        guard isFiltersDocked else { return router.isShowing(.searchFilters) }
        return Binding(get: { showsDockedFilters }, set: { showing in
            if showing && !showsDockedFilters { dockedDraftFilters = filters }
            showsDockedFilters = showing
        })
    }

    /// Trailing inset keeping Search's leading pane clear of the fold both while Filters
    /// is docked and while bulk selection hides the inspector.
    private var searchLeadingTrailingInset: CGFloat {
        guard path.isEmpty else { return 0 }
        return duoLayout.searchLeadingFoldClearance(
            rightToLeft: isRightToLeft,
            inspectorVisible: isFiltersDocked && showsDockedFilters
        )
    }

    private var dockedDraftBinding: Binding<AO3SearchFilters> {
        Binding(
            get: { SearchDockedFilterDraft.syncedDraft(dockedDraftFilters, query: filters.query) },
            set: { dockedDraftFilters = $0 }
        )
    }

    private var panelFiltersForSave: AO3SearchFilters {
        isFiltersDocked
            ? SearchDockedFilterDraft.syncedDraft(dockedDraftFilters, query: filters.query)
            : filters
    }

    private var searchBackdrop: Color {
        phase == .idle && localQuery.isEmpty && savedSearches.isEmpty
            ? themeManager.appTheme.cardBackdrop
            : themeManager.appTheme.contentBackdrop
    }

    var body: some View {
        AO3SeriesNavigationStack(path: $path) {
            content
                // On the open/Book Duo, host the search field at the top of the leading
                // pane instead of the full-width navigation bar so it never spans the fold.
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isFiltersDocked {
                        dockedSearchBar
                    }
                }
                // Shares the inner bottom inset with the queue toast inside NavigationStack so
                // neither draws over the other (a stack-outer inset never reduced the inner safe area).
                // Applied inside the leading fold inset & before `.filterPanelPresentation` so
                // the pagination pill stays centred in the leading pane and never crosses the fold.
                .remoteWorkSelectionChrome(bulkSelection, showsBottomAccessory: showsResultsBottomAccessory) {
                    resultsBottomAccessory
                }
                .padding(.trailing, searchLeadingTrailingInset)
                .background(
                    (showsCompactResultsChrome ? themeManager.appTheme.cardBackdrop : searchBackdrop)
                        .ignoresSafeArea()
                )
                .searchScrollAwayChrome(keepsBar: showsCompactResultsChrome)
                .searchResultsTopBar {
                    if showsCompactResultsChrome {
                        SearchResultsControlRow(
                            sort: resultsSort,
                            sortOptions: SearchSortByView.displayedColumns(allowsRelevanceSort: true),
                            chips: resultFilterChips,
                            showsClear: showsClearFilters,
                            onOpenFilters: openResultsFilters,
                            onClear: clearFiltersKeepingSubject
                        )
                    }
                }
                .task { await FandomCatalog.shared.warmCache() }
                #if DEBUG
                .task {
                    try? await Task.sleep(for: .seconds(2))
                    if DebugLaunchRoute.opensSearchFilters,
                       SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: isFiltersDocked) {
                        router.panel = .searchFilters
                    }
                    if let query = DebugLaunchRoute.searchQuery, filters.query.isEmpty {
                        // `-KudosDebugRank <LoadedWorksRank>`: shots of ranked results (FID40).
                        if let raw = UserDefaults.standard.string(forKey: "KudosDebugRank"),
                           let rank = LoadedWorksRank(rawValue: raw) {
                            ranking.settings.rank = rank
                        }
                        filters.query = query
                        runSearch()
                    }
                }
                #endif
                .onChange(of: isSelectingLocal ? selectableLocalWorks.map(\.id) : [], initial: true) { _, ids in
                    localSelection.formIntersection(ids)
                }
                .task(id: localMatchKey) { await refreshLocalMatches() }
                // A tapped tag chip elsewhere (work detail / search results) routes here to
                // run an AO3 search for that tag. `initial` catches a request that arrived
                // before this view existed (first visit to Search).
                .onChange(of: router.pendingTagSearch, initial: true) { _, request in
                    guard let request else { return }
                    applyTagSearch(request)
                    router.pendingTagSearch = nil
                    // A new tag search always replaces the visible results at Search's
                    // root — collapse any pushed work/author screen so the request
                    // (from a chip tapped on a work already pushed inside Search's own
                    // stack, or from another tab entirely) is never silently applied
                    // behind a still-visible, unrelated screen.
                    path = NavigationPath()
                }
                .onChange(of: router.pendingQueueSearch?.id, initial: true) { _, _ in
                    consumeQueueSearch()
                }
                .onChange(of: savedSearches.map(\.id)) { _, _ in consumeQueueSearch() }
                .navigationTitle(showsCompactResultsChrome || isFiltersDocked ? "" : "Search")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .duoVerticalCompressionPrefersTabBar(duoLayout.hasVerticalBar)
                .navigationDestination(for: AO3WorkSummary.self) { work in
                    WorkDetailView(remote: work)
                }
                .navigationDestination(for: SavedWork.self) { work in
                    WorkDetailView(work: work)
                }
                .navigationDestination(for: LocalWorkDestination.self) { destination in
                    LocalWorkDestinationView(destination: destination)
                }
                .navigationDestination(for: WorkCollection.self) { collection in
                    CollectionDetailView(collection: collection)
                }
                #if DEBUG
                .navigationDestination(for: SearchResultsPathProbe.self) { _ in Color.clear }
                #endif
                .ao3AuthorNavigation(path: $path, tab: .search)
                .toolbar {
                    if bulkSelection.isSelecting {
                        RemoteWorkSelectionToolbar(controller: bulkSelection, selectable: { results }) {
                            bulkSelection.selected(in: results)
                        }
                    } else if isSelectingLocal {
                        ToolbarItem(placement: .principal) {
                            Text(WorkSelectionTitle.text(selectedCount: selectedLocalWorks.count))
                                .font(.headline)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            SelectAllButton(
                                allSelected: allLocalWorksSelected,
                                action: toggleSelectAllLocal
                            )
                        }
                        #if os(iOS)
                        ToolbarItemGroup(placement: .bottomBar) {
                            WorkBulkActionBar(
                                selectedWorks: selectedLocalWorks, onDeleted: exitLocalSelect, onDone: exitLocalSelect
                            )
                        }
                        #else
                        ToolbarItemGroup(placement: .primaryAction) {
                            WorkBulkActionBar(
                                selectedWorks: selectedLocalWorks, onDeleted: exitLocalSelect, onDone: exitLocalSelect
                            )
                        }
                        #endif
                    } else {
                        #if os(iOS)
                        // Search is a focused, full-screen mode. Results replace the
                        // Browse-by-fandom view in place (no navigation push), so Back steps
                        // back through that: results → Browse, then Browse → previous tab —
                        // landing on the page the user actually came from, not skipping it.
                        ToolbarItem(placement: .topBarLeading) {
                            Button(action: goBack) {
                                Image(systemName: "chevron.backward")
                            }
                            // Neutral like every system back button in the app,
                            // not the accent (LOOP-v3 B4).
                            .tint(Color.primary)
                            .accessibilityLabel(phase != .idle && filterHistory.isEmpty ? "Back to Search" : "Back")
                        }
                        #endif
                        if showsCompactResultsChrome {
                            ToolbarItem(placement: .principal) { compactResultsTitle }
                        } else if !isFiltersDocked {
                            ToolbarItem(placement: .principal) { searchField }
                        }
                        // Save and Filter sit directly visible after the search field —
                        // everything else (Select, Expand/Collapse) lives behind "...".
                        // Compact results move Save Search into that menu (one item, so it
                        // can move again) and put the title where the field was.
                        ActionToolbar(items: [
                            (!showsCompactResultsChrome && !results.isEmpty
                                && (phase == .loaded || phase == .loading))
                                ? AnyView(ToolbarIconButton(
                                    title: "Save Search",
                                    // Board 18's bookmark glyph. ("bookmark.badge.plus" is not an SF
                                    // Symbol, so the toolbar fell back to the "Save Search" title.)
                                    systemImage: "bookmark",
                                    action: presentResultsSaveDialog
                                ))
                                : nil,
                            // The toolbar owns the one filter control and its active count;
                            // hidden while the Duo's Filters pane is already open.
                            isFiltersDocked && showsDockedFilters
                                ? nil
                                : AnyView(FilterButton(filtersActive: resultsFilterButtonIsActive,
                                                       showingFilters: filterPanelPresented,
                                                       onClearFilters: clearAllFilters,
                                                       badgeCount: resultsFilterBadgeCount)),
                            (!results.isEmpty && (phase == .loaded || phase == .loading))
                                ? AnyView(WorkListMoreMenu {
                                    // Insights is its own group, then Save Search (compact only —
                                    // iPad and Mac keep the bookmark). Today's items stay below.
                                    if let insightsMenuTitle {
                                        Button {
                                            showingInsights = true
                                        } label: {
                                            Label(insightsMenuTitle, systemImage: "chart.bar")
                                        }
                                        Divider()
                                    }
                                    if let saveSearchMenuTitle {
                                        Button(action: presentResultsSaveDialog) {
                                            Label(saveSearchMenuTitle, systemImage: "bookmark")
                                        }
                                        Divider()
                                    }
                                    if hideMature {
                                        MatureRevealToggle()
                                    }
                                    Button {
                                        if router.panel == .searchFilters { router.panel = .none }
                                        bulkSelection.isSelecting = true
                                    } label: {
                                        Label("Select", systemImage: "checklist")
                                    }
                                    ShowSummariesMenuItem(isOn: $showSummaries)
                                    ExpandAllMenuItem(expandAll: $expandAllCards)
                                    RankTop100MenuItems(
                                        controller: rankTop100,
                                        totalPages: totalPages,
                                        isPageLoading: phase == .loading,
                                        start: startRankTop100
                                    )
                                })
                                : (showsLocalResults && !localWorks.isEmpty)
                                    ? AnyView(WorkListMoreMenu {
                                        if hideMature {
                                            MatureRevealToggle()
                                        }
                                        Button {
                                            if router.panel == .searchFilters { router.panel = .none }
                                            isSelectingLocal = true
                                        } label: {
                                            Label("Select", systemImage: "checklist")
                                        }
                                    })
                                    : nil
                        ].compactMap { $0 })
                    }
                }
            #if os(iOS)
                .toolbar(hidesSearchTabBar ? .hidden : .automatic, for: .tabBar)
                // Focused Search has a custom Back button (results → Browse → previous
                // tab, not a navigation pop), so mirror it with a left-edge swipe.
                // Only at the root — pushed detail pages use the normal swipe-to-pop.
                .edgeSwipeToGoBack(isActive: path.isEmpty) { goBack() }
            #endif
                .onChange(of: isFiltersDocked, initial: true) { _, docked in
                    dockedDraftFilters = filters
                    guard docked else { return }
                    if router.panel == .searchFilters { router.panel = .none }
                    // A link queued while the sheet was still dismissing opens now (no-op if none).
                    router.panelDidDismiss()
                }
                .onChange(of: filters.query) { _, newQuery in
                    dockedDraftFilters.query = newQuery
                }
                .onChange(of: router.panel == .searchFilters) { _, showing in
                    // Closed without Apply while results are on screen: the panel's edits are
                    // dropped (the typed search text is not the panel's, and stays). The next
                    // next-page load used to run them as a new search (audit A20-3). Whatever the
                    // phase: during a page load or after a failed one the edits were kept
                    // (A27-10), and during the first search there was nothing to restore
                    // (A30-8). Apply clears `loadedFilters` and sends its own request first,
                    // so it is not undone here.
                    guard !showing, !isFiltersDocked, let restored = SearchPanelClose.restored(
                        live: filters, loaded: loadedFilters, requested: requestedFilters,
                        isIdle: phase == .idle
                    ) else { return }
                    if filters != restored { filters = restored }
                }
                .filterPanelPresentation(
                    isPresented: filterPanelPresented,
                    isDocked: isFiltersDocked,
                    presentsUprightDuoAsForm: true,
                    detents: [.medium, .large],
                    onDismiss: { router.panelDidDismiss() }
                ) {
                    // Width applies on iPad/macOS, where this is a real inspector;
                    // iPhone gets a sheet, and its grabber, from the modifier.
                    filterPanel
                        .inspectorColumnWidth(
                            min: 280, ideal: duoInspectorSplit?.inspectorWidth ?? 320,
                            max: max(380, duoInspectorSplit?.inspectorWidth ?? 0)
                        )
                        // Artboard 1ax. The alert this replaced could take a name and
                        // nothing else, so it asked for a commitment to "the current
                        // search and its filters" while showing neither.
                        // On the panel, not on this screen: on iPhone the panel is
                        // itself a sheet of this screen, which cannot present a second
                        // one over it, so "Save Search…" did nothing there.
                        #if DEBUG
                        .task { if DebugLaunchRoute.takeSheet("savesearch") { presentSaveDialog() } }
                        #endif
                        .sheet(isPresented: $showingSaveDialog, onDismiss: { saveName = "" }) {
                            SaveSearchSheet(
                                filters: panelFiltersForSave,
                                name: $saveName,
                                totalWorks: panelFiltersForSave == loadedFilters ? resultSummary?.total : nil,
                                onSave: { commitSavedSearch(panelFiltersForSave) }
                            )
                            // 1ax: a part-height sheet with its grabber.
                            .presentationDetents([.medium, .large])
                            .presentationDragIndicator(.visible)
                        }
                }
                .sheet(isPresented: $showingResultsSaveDialog, onDismiss: { saveName = "" }) {
                    SaveSearchSheet(
                        filters: filters,
                        name: $saveName,
                        totalWorks: filters == loadedFilters ? resultSummary?.total : nil,
                        onSave: { commitSavedSearch(filters) }
                    )
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $showingInsights) {
                    SearchInsightsSheet(facets: facets, onSelect: addInsightFilter)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
                .environment(\.queueMembershipOrigin, bulkSelection.origin)
                .onChange(of: router.selection) { _, selection in
                    if selection != .search {
                        rankTop100.cancel()
                        if router.panel == .searchFilters { router.panel = .none }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { rankTop100.cancel() }
                }
                .onChange(of: auth.sessionGeneration) { _, _ in
                    resetRankTop100()
                }
                .onDisappear { rankTop100.cancel() }
                #if DEBUG
                .onAppear { didMountForTests?(self) }
                #endif
                .task { await rankTop100.refreshAvailability() }
                .onChange(of: savedWorks.map(\.id), initial: true) { _, _ in
                    libraryIndex = WorkIdentityIndex(savedWorks)
                }
        }
    }

    /// Local-first Global Search: with no query, the Media Browser fills the idle
    /// state; as the user types, on-device matches (works, fandoms, tags,
    /// collections) appear live plus an explicit "Search AO3" action; once an AO3
    /// search runs, the results list (with its loading / empty / error overlay)
    /// takes over.
    @ViewBuilder
    private var content: some View {
        if Self.showsBrowse(phase: phase, query: localQuery) {
            idleScreen
        } else if phase == .idle {
            localResultsList
        } else if phase == .loading, results.isEmpty, !hasLibrarySections {
            // First load of an AO3 search without library matches: show the shape of the incoming results.
            AO3WorkRowSkeletonList(count: 7)
        } else if usesUprightTwoColumnResults {
            uprightCombinedResultsView
        } else {
            List {
                if hasLibrarySections {
                    libraryMatchesSections
                }

                // The total is context for the whole list rather than one loaded page.
                if let heroSummary, !showsCompactResultsChrome {
                    Section {
                        resultsHeroView(heroSummary)
                            // Its own gutters, like every page header: bareListRow's
                            // card insets on top of them pushed it 26pt right of the cards.
                            .pageBodyRow(top: 8, gutter: 0)
                    }
                } else if phase == .loading && hasLibrarySections && showsCompactResultsChrome {
                    Section {
                        ForEach(0 ..< 5, id: \.self) { _ in AO3WorkRowSkeleton() }
                            .cardRow(chrome: .plain)
                    } header: {
                        compactAO3Heading
                    }
                } else if phase == .loading && hasLibrarySections {
                    Section("On AO3") {
                        ForEach(0 ..< 5, id: \.self) { _ in AO3WorkRowSkeleton() }
                            .cardRow(chrome: .plain)
                    }
                }

                if phase == .loading && results.isEmpty {
                    if heroSummary != nil {
                        Section {
                            ForEach(0 ..< 5, id: \.self) { _ in AO3WorkRowSkeleton() }
                                .cardRow(chrome: .plain)
                        }
                    }
                } else if phase == .loaded && results.isEmpty && hasLibrarySections {
                    Section {
                        ContentUnavailableView.search(text: filters.query)
                            .bareListRow()
                    } header: {
                        compactAO3Heading
                    }
                } else if case let .failed(message) = phase, hasLibrarySections {
                    Section {
                        ContentUnavailableView {
                            Label("Search failed", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(message)
                        } actions: {
                            Button("Try Again", action: retryFailedLoad)
                        }
                        .bareListRow()
                    } header: {
                        compactAO3Heading
                    }
                } else {
                    if compactAO3SectionTitle != nil {
                        Section {
                            compactAO3Heading
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    if rankTop100.showsStatusLine {
                        Section {
                            RankTop100ProgressCard(
                                controller: rankTop100,
                                totalPages: totalPages
                            )
                            .bareListRow()
                        }
                    }

                    let partition = ranking.partitioned(results)

                    if let line = ReaderResponseCopy.rankedWorksLine(
                        loaded: partition.ranked.count,
                        rank: ranking.settings.rank,
                        seenBeforeLine: partition.seenBeforeLine
                    ) {
                        Section {
                            RankedWorksCaption(text: line)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    Section {
                        // Ranked from whatever is loaded, so it re-ranks as `results` changes.
                        ForEach(partition.ranked) { entry in
                            SelectableAO3WorkRow(
                                work: entry.work,
                                expandAll: expandAllCards,
                                controller: bulkSelection,
                                presentation: .fandomTop,
                                signal: ranking.signal(for: entry),
                                qualitySignal: ranking.qualitySignal(for: entry),
                                rankedContext: entry,
                                badgeTitle: AO3WorkRow.localStatus(
                                    for: libraryIndex.existingWork(for: entry.work)
                                ),
                                showsSummary: showSummaries,
                                wide: true
                            )
                            .cardRow(
                                isSelected: bulkSelection.isSelecting && bulkSelection.selection.contains(entry.id),
                                chrome: .plain
                            )
                        }
                    }

                    if !partition.unranked.isEmpty {
                        Section {
                            ForEach(partition.unranked) { entry in
                                SelectableAO3WorkRow(
                                    work: entry.work,
                                    expandAll: expandAllCards,
                                    controller: bulkSelection,
                                    presentation: .fandomTop,
                                    signal: ranking.signal(for: entry),
                                    qualitySignal: ranking.qualitySignal(for: entry),
                                    rankedContext: entry,
                                    badgeTitle: AO3WorkRow.localStatus(
                                        for: libraryIndex.existingWork(for: entry.work)
                                    ),
                                    showsSummary: showSummaries,
                                    wide: true
                                )
                                .cardRow(
                                    isSelected: bulkSelection.isSelecting && bulkSelection.selection.contains(entry.id),
                                    chrome: .plain
                                )
                            }
                        } header: {
                            combinedHeader("Not ranked", count: partition.unranked.count)
                        }
                    }

                    if (phase == .loading && !results.isEmpty) || lastAppendError != nil {
                        Section {
                            AO3ResultListEndFooter(
                                currentPage: currentPage,
                                totalPages: totalPages,
                                isLoading: phase == .loading,
                                targetPage: requestedPage,
                                errorMessage: lastAppendError,
                                loadNextPage: retryFailedPage
                            )
                            .bareListRow()
                        }
                    }
                }
            }
            // Card-based list: each result is a fully-rounded card with ~12pt
            // spacing, over the themed backdrop (replaces the grouped style).
            .cardList()
            .environment(\.resultsListCanvas, compactResultsCanvas)
            .appScreenSurface(.content)
            .refreshable { await refreshCurrentResults() }
            // The other half of the cancellation story: `TabView` keeps this
            // tab's hierarchy — and its `.refreshable` task — alive when the
            // user switches away, so SwiftUI never cancels it and the handler
            // in `refreshCurrentResults` never fires. Search is a tab root, so
            // this is the likeliest way a refresh gets abandoned.
            .cancelRefreshOnTabChange($loadTask)
            .overlay { statusOverlay }
            .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
        }
    }

    // MARK: Local-first results

    /// The empty-query idle state: the user's Saved Searches when they have any,
    /// otherwise the plain prompt. Fandom/category exploration lives in Browse.
    @ViewBuilder
    private var idleScreen: some View {
        if savedSearches.isEmpty {
            searchPrompt
        } else {
            let list = List {
                Section {
                    ForEach(savedSearches) { saved in
                        savedSearchRow(saved)
                    }
                    .onDelete(perform: deleteSavedSearches)
                    .cardRow()
                } header: {
                    savedSearchesHeader
                }
                // A row, not the section's footer: a plain list paints a footer on a white
                // band, which stood out under Sepia (and Dark's would be the system's).
                Text("Search above for works in your Library or on AO3. "
                    + "To explore by fandom, use the Browse tab.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .bareListRow()
            }
            .cardList()
            #if os(iOS)
            list
                .environment(\.editMode, $savedSearchesEditMode)
                .onDisappear { savedSearchesEditMode = .inactive }
                .onChange(of: savedSearches.isEmpty) { _, isEmpty in
                    if isEmpty { savedSearchesEditMode = .inactive }
                }
            #else
            list
            #endif
        }
    }

    private var savedSearchesHeader: some View {
        #if os(iOS)
        let isEditing = savedSearchesEditMode == .active
        return SectionRuleHeader(
            title: "Saved Searches",
            countText: SavedSearchRowPresentation.countSubtitle(savedSearches.count),
            actionTitle: isEditing ? "Done" : "Edit",
            onSeeAll: {
                withAnimationUnlessReduced(reduceMotion: reduceMotion) {
                    savedSearchesEditMode = isEditing ? .inactive : .active
                }
            }
        )
        .textCase(nil)
        .listRowInsets(EdgeInsets())
        #else
        return SectionRuleHeader(
            title: "Saved Searches",
            countText: SavedSearchRowPresentation.countSubtitle(savedSearches.count)
        )
        .textCase(nil)
        .listRowInsets(EdgeInsets())
        #endif
    }

    @ViewBuilder
    private func savedSearchRow(_ saved: SavedSearch) -> some View {
        let count = QueueSourceChecks.displayedCount(
            saved.queueLinks.compactMap(\.newResultCount).max(),
            filters: saved.filters
        )
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        Button { runSaved(saved) } label: {
            HStack(alignment: .center, spacing: 12) {
                SettingsIconTile(
                    color: themeManager.effectiveTint,
                    systemImage: SavedSearchRowPresentation.symbol(for: saved.filters)
                )
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(saved.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = SavedSearchRowPresentation.subtitle(for: saved.filters) {
                            Text(subtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 4) }
                    if let count {
                        Text(QueueSourceChecks.badge(count))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(themeManager.accentInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(themeManager.effectiveTint.opacity(0.12), in: Capsule())
                    }
                }
                // Stacked at AX sizes there is no Spacer: the whole row stays tappable (third review).
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .contextMenu {
            Button("Delete", role: .destructive) {
                deleteSavedSearch(saved)
            }
        }
        #endif
        .accessibilityLabel(SavedSearchRowPresentation.accessibilityLabel(
            name: saved.name,
            filters: saved.filters,
            newCount: saved.queueLinks.compactMap(\.newResultCount).max(),
            isLinked: !saved.queueLinks.isEmpty
        ))
    }

    /// Shown when nothing's typed yet and there are no saved searches.
    private var searchPrompt: some View {
        ContentUnavailableView {
            Label("Search Kudos", systemImage: "magnifyingglass")
        } description: {
            Text("Search your Library or AO3 by title, author, or tag. "
                + "You can browse fandoms and categories in the Browse tab.")
        }
        // The theme's backdrop, as the saved searches' list has from `.cardList()`.
        // Alone on the page the prompt had none: plain white under Sepia, the
        // system's black under Dark.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(themeManager.appTheme.cardBackdrop.ignoresSafeArea())
    }

    var localQuery: String {
        filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Debounced local-match refresh: coalesces a burst of keystrokes so the match
    /// scan (library index + fandom catalog) runs once per pause, not once per
    /// letter. An emptied query clears instantly — the idle screen must not lag.
    private func refreshLocalMatches() async {
        if localQuery.isEmpty {
            localMatches = LocalMatches()
            return
        }
        // Sleep throws when a newer keystroke restarts the task — just stop.
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        localMatches = computeLocalMatches()
    }

    /// One pass over the local sources for the current query, every list stopping
    /// at its display cap. Work matching runs on the precomputed
    /// `WorkSearchIndex` text — case- and diacritic-insensitive over title,
    /// author, series, user tags, AO3 tags, rating, language, and summary — with
    /// AND-across-terms, so multi-word queries can span fields; results keep the
    /// library query's newest-first order. Fandom/tag/collection name matching
    /// shares the same normalization.
    private func computeLocalMatches() -> LocalMatches {
        var matches = LocalMatches()
        let query = localQuery
        guard !query.isEmpty else { return matches }
        let terms = WorkSearchIndex.terms(from: query)
        let normalizedQuery = WorkSearchIndex.normalize(query)

        let eligibleWorks = savedWorks.lazy.filter(canExposeLocalMatch)
        matches.works = Array(eligibleWorks.filter { WorkSearchIndex.matches($0, terms: terms) }.prefix(20))

        var seenFandoms = Set<String>()
        outer: for work in gate.worksExposingMetadata(in: savedWorks, enabled: hideMature) {
            for fandom in work.workFandoms {
                let key = WorkSearchIndex.normalize(fandom)
                guard key.contains(normalizedQuery), seenFandoms.insert(key).inserted else { continue }
                matches.libraryFandoms.append(fandom)
                if matches.libraryFandoms.count >= 12 { break outer }
            }
        }

        // Cached AO3 fandoms (from the on-disk catalog), minus any already shown
        // under the user's own library fandoms. Instant, no scraping; tapping one
        // runs the real AO3 search, which corrects any stale cached counts.
        matches.ao3Fandoms = FandomCatalog.shared.cachedFandoms(matching: query)
            .filter { !seenFandoms.contains(WorkSearchIndex.normalize($0.name)) }

        matches.tags = Array(
            allTags.lazy.filter { WorkSearchIndex.normalize($0.name).contains(normalizedQuery) }.prefix(12)
        )
        matches.collections = Array(
            collections.lazy.filter { WorkSearchIndex.normalize($0.name).contains(normalizedQuery) }.prefix(12)
        )
        return matches
    }

    /// On-device matches shown live as the user types (`SearchLocalResultsList`).
    @ViewBuilder
    private var localResultsList: some View {
        if usesTwoColumnLibraryResults {
            duoLocalResultsView
        } else {
            SearchLocalResultsList(
                query: localQuery,
                matches: localMatches,
                works: localWorks,
                chips: localChips,
                isSelecting: $isSelectingLocal,
                selection: $localSelection,
                onSearchAO3: { runSearch() },
                onSearchFandom: { setIncludedFandom($0); runSearch() }
            )
            // Leaving the live matches (an AO3 search, or a cleared query) ends a
            // selection over them.
            .onChange(of: showsLocalResults) { _, isShowing in
                if !isShowing { exitLocalSelect() }
            }
        }
    }

    /// Recheck the snapshot for deletions and relock before the debounce catches up.
    var localWorks: [SavedWork] {
        localMatches.works.filter(canExposeLocalMatch)
    }

    /// A search hit would reveal that covered text matched, even through a blurred row.
    private func canExposeLocalMatch(_ work: SavedWork) -> Bool {
        work.modelContext != nil && !gate.isConcealed(work, enabled: hideMature)
    }

    var localChips: [SearchLocalChip] {
        let validTags = localMatches.tags
            .filter { $0.modelContext != nil }
            .map { tag in
                let count = tag.works.filter { $0.modelContext != nil && !$0.isPendingDeletion }.count
                return (name: tag.name, workCount: count)
            }
        let validCollections = localMatches.collections
            .filter { $0.modelContext != nil && !$0.isPendingDeletion }
            .map { col in
                let count = col.works.filter { $0.modelContext != nil && !$0.isPendingDeletion }.count
                return (id: col.id, name: col.name, workCount: count)
            }
        // Recheck against the live gate while the debounced search snapshot
        // still holds the results from before a relock.
        let validFandoms: [(name: String, workCount: Int)]
        if localMatches.libraryFandoms.isEmpty {
            validFandoms = []
        } else {
            let uncovered = gate.worksExposingMetadata(in: savedWorks, enabled: hideMature)
            validFandoms = localMatches.libraryFandoms.compactMap { fandom in
                let count = uncovered.count { $0.workFandoms.contains(fandom) }
                return count > 0 ? (name: fandom, workCount: count) : nil
            }
        }
        return SearchLocalChip.makeChips(
            tags: validTags,
            collections: validCollections,
            fandoms: validFandoms
        )
    }

    var hasLibrarySections: Bool {
        SearchCombinedResultsLogic.hasLibrarySections(
            worksCount: localWorks.count,
            chipsCount: localChips.count,
            ao3FandomsCount: localMatches.ao3Fandoms.count
        )
    }

    @ViewBuilder
    private var libraryMatchesSections: some View {
        if !localWorks.isEmpty {
            Section {
                let displayCount = SearchCombinedResultsLogic.displayedWorksCount(
                    total: localWorks.count,
                    isExpanded: isLibraryExpanded
                )
                combinedLocalWorkRows(displayCount: displayCount)
                if SearchCombinedResultsLogic.showsSeeAllRow(total: localWorks.count, isExpanded: isLibraryExpanded) {
                    Button {
                        withAnimationUnlessReduced(reduceMotion: reduceMotion) { isLibraryExpanded = true }
                    } label: {
                        HStack {
                            Text(SearchCombinedResultsLogic.seeAllRowTitle(total: localWorks.count))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.accentInk)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .cardRow(chrome: .plain)
                }
            } header: {
                combinedHeader("In your library", count: localWorks.count)
            }
        }

        if !localChips.isEmpty {
            Section {
                SearchLocalChipsView(
                    chips: localChips,
                    collections: localMatches.collections,
                    onTagTap: { name in router.filterLibrary(.userTag, name) },
                    onFandomTap: { name in router.filterLibrary(.fandom, name) }
                )
                .pageBodyRow(top: 6, gutter: SubjectMetrics.gutter)
            } header: {
                combinedHeader(SearchCombinedResultsLogic.chipsSectionTitle)
            }
        }

        if !localMatches.ao3Fandoms.isEmpty {
            Section {
                ForEach(Array(localMatches.ao3Fandoms.enumerated()), id: \.element.id) { index, fandom in
                    SearchAO3FandomRow(
                        fandom: fandom,
                        showsTopSeparator: index > 0,
                        onSearchFandom: { name in
                            setIncludedFandom(name)
                            runSearch()
                        }
                    )
                    .cardRow(chrome: .plain)
                }
            } header: {
                combinedHeader(SearchCombinedResultsLogic.ao3FandomsSectionTitle)
            }
        }
    }

    /// The same bold section title "On AO3" and every other list section uses; a plain
    /// `Section("…")` title draws small and grey.
    private func combinedHeader(_ title: String, count: Int? = nil) -> some View {
        SectionRuleHeader(title: title, count: count)
            .textCase(nil)
            .listRowInsets(EdgeInsets())
    }

    static func showsBrowse(phase: Phase, query: String) -> Bool {
        phase == .idle && query.isEmpty
    }

    var showsLocalResults: Bool { phase == .idle && !localQuery.isEmpty }

    var selectableLocalWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(localWorks, gate: gate, hideMature: hideMature)
    }

    // MARK: Search bar + filter button

    private var dockedSearchBar: some View {
        searchField
            .frame(maxWidth: .infinity, minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.vertical, 8)
    }

    private var searchField: some View {
        GlassFieldBar(text: $filters.query, placeholder: "Library and AO3", onSubmit: { runSearch() }) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondaryInk)
        } trailing: {
            if !filters.query.isEmpty {
                Button(action: clearQuery) {
                    Image(systemName: "xmark.circle.fill").font(.caption)
                }
                .accessibilityLabel("Clear search")
                .buttonStyle(.plain)
                .foregroundStyle(.secondaryInk)
            }
        }
    }

    /// Clears the query, falling back to the Media Browser if nothing's left to search.
    private func clearQuery() {
        resetRankTop100()
        isLibraryExpanded = false
        filters.query = ""
        dockedDraftFilters.query = ""
        if !filters.hasActiveFilters {
            filterHistory.removeAll()
            results = []
            phase = .idle
            forgetSearch()
        }
    }

    /// A search thrown away takes its filter snapshots with it. Back to Browse left both, so
    /// closing the filter panel there put the abandoned search's filters back for the next
    /// search, and a tag tap saved them as a level to go Back to (review A32-12).
    private func forgetSearch() {
        resetRankTop100()
        loadedFilters = nil
        requestedFilters = nil
        facets = AO3SearchFacets()
    }

    /// Resets every filter (keeping the query) and refreshes — the long-press
    /// on Filters, mirroring the sidebar's "Reset Filters".
    func clearAllFilters() {
        applyCleared(AO3SearchFilters(query: filters.query))
    }

    /// The pinned row's Clear: keeps what the title names.
    func clearFiltersKeepingSubject() {
        applyCleared(SearchResultsChrome.clearedFilters(keepingSubjectOf: filters))
    }

    private func applyCleared(_ next: AO3SearchFilters) {
        filterHistory.removeAll()
        isLibraryExpanded = false
        filters = next
        dockedDraftFilters = filters
        if filters.isSearchable {
            runSearch()
        } else {
            results = []
            phase = .idle
            forgetSearch()
            router.panel = .none
        }
    }

    var showsAO3Results: Bool { phase != .idle }

    /// Phone results, including while a work is pushed on top. Docked Duo filters
    /// keep the in-list heading. The tab bar is the part that comes back on a push.
    var showsCompactResultsChrome: Bool {
        SearchResultsChrome.usesCompactTop(
            isPhone: SearchResultsChrome.isPhone,
            isFiltersDocked: isFiltersDocked,
            showsAO3Results: showsAO3Results
        )
    }

    var hidesSearchTabBar: Bool {
        SearchResultsChrome.hidesTabBar(
            showsCompactResults: showsCompactResultsChrome,
            pathIsEmpty: path.isEmpty,
            isSelectingLocal: isSelectingLocal,
            isSelectingRemote: bulkSelection.isSelecting
        )
    }

    var resultFilterChips: [AO3SearchFilters.SummaryLabel] {
        SearchResultsChrome.chips(for: filters)
    }

    var showsClearFilters: Bool {
        SearchResultsChrome.showsClear(filters)
    }

    var resultsFilterBadgeCount: Int {
        SearchFilterBadge.count(for: filters)
    }

    var resultsFilterButtonIsActive: Bool {
        SearchResultsChrome.filterButtonIsActive(count: resultsFilterBadgeCount)
    }

    var compactAO3SectionTitle: String? {
        SearchResultsChrome.ao3SectionTitle(
            showsCompactResults: showsCompactResultsChrome,
            hasLibrarySections: hasLibrarySections
        )
    }

    @ViewBuilder
    var compactAO3Heading: some View {
        if let title = compactAO3SectionTitle {
            combinedHeader(title)
        }
    }

    #if DEBUG
    /// A hosted test pushes and pops this so the results list stays mounted.
    func probeResultsPath() {
        if path.isEmpty {
            path.append(SearchResultsPathProbe())
        } else {
            path = NavigationPath()
        }
    }
    #endif

    var insightsMenuTitle: String? {
        SearchResultsChrome.insightsTitle(hasFacets: !facets.isEmpty)
    }

    var saveSearchMenuTitle: String? {
        SearchResultsChrome.saveSearchMenuTitle(usesCompactTop: showsCompactResultsChrome)
    }

    /// Nil off the compact results list, so other card lists keep their own ground.
    var compactResultsCanvas: Color? {
        showsCompactResultsChrome ? themeManager.appTheme.cardSurface : nil
    }

    var uprightResultsBackdrop: Color {
        showsCompactResultsChrome
            ? themeManager.appTheme.cardSurface
            : themeManager.appTheme.contentBackdrop
    }

    var resultsSort: Binding<AO3SearchFilters.Sort> {
        Binding(
            get: { filters.sort },
            set: { sort in
                guard filters.sort != sort else { return }
                filters.sort = sort
                dockedDraftFilters = filters
                bulkSelection.selection.removeAll()
                runSearch()
            }
        )
    }

    func openResultsFilters() {
        if SearchDockedFilterDraft.shouldOpenRouterPanel(isFiltersDocked: isFiltersDocked) {
            router.panel = .searchFilters
        } else {
            filterPanelPresented.wrappedValue = true
            dockedFiltersRevealToken &+= 1
        }
    }

    /// A tapped Insights chip. Same include the Filters sheet would set, then the
    /// search the user just asked for — the facets themselves were already loaded.
    func addInsightFilter(_ entry: AO3FacetEntry, _ kind: AO3SearchFacets.Kind) {
        guard phase != .loading else { return }
        let updated = filters.including(entry, as: kind)
        guard updated != filters else { return }
        filters = updated
        dockedDraftFilters = filters
        bulkSelection.selection.removeAll()
        showingInsights = false
        runSearch()
    }

    private var showsCompactBottomChrome: Bool {
        showsCompactResultsChrome && !bulkSelection.isSelecting && !isSelectingLocal
    }

    var showsResultsBottomAccessory: Bool {
        showPagination || showsCompactBottomChrome
    }

    @ViewBuilder
    var resultsBottomAccessory: some View {
        VStack(spacing: 8) {
            if showPagination {
                paginationBar.padding(.horizontal, SubjectMetrics.gutter)
            }
            if showsCompactBottomChrome {
                compactBottomChrome
            }
        }
    }

    /// Browse returns to the idle screen, which is when the tab bar comes back.
    /// The same glass capsule as the field. At accessibility sizes the word is
    /// hidden (VoiceOver still says it) so the two stay on one line.
    @ViewBuilder
    private var compactBottomChrome: some View {
        let symbolOnly = dynamicTypeSize.isAccessibilitySize
        let browse = Button(action: returnToBrowse) {
            HStack(spacing: 6) {
                Image(systemName: "safari")
                if !symbolOnly {
                    Text("Browse")
                        .lineLimit(1)
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, symbolOnly ? 0 : 14)
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .tint(Color.primary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Browse")
        .accessibilityHint("Leaves these results and shows the tab bar")
        let field = searchField
            .frame(maxWidth: .infinity, minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        HStack(spacing: 8) {
            browse
            field
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.bottom, 8)
    }

    /// Title and "1–20 of N works" the compact bar shows and speaks.
    var compactResultsHeading: (title: String, count: String?, spoken: String) {
        let title = SearchResultsChrome.barTitle(
            subject: heroSummary?.subject ?? filters.searchSubject.text,
            query: filters.query
        )
        let count = SearchResultsChrome.barCount(
            total: heroSummary?.total,
            range: heroSummary?.range,
            rankedCount: showsRankedResults ? results.count : nil
        )
        return (title, count, SearchResultsChrome.spokenTitle(title, count: count))
    }

    private var compactResultsTitle: some View {
        let heading = compactResultsHeading
        return VStack(spacing: 0) {
            Text(heading.title)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let count = heading.count {
                Text(count)
                    .font(.caption2)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .layoutPriority(-1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(heading.spoken)
    }

    func resultsHeroView(_ heroSummary: AO3ResultSummary) -> some View {
        SearchResultsHero(
            summary: heroSummary,
            // The heading already names the subject; the chips must not say it a second time.
            filterLabels: filters.summaryLabels(excluding: filters.searchSubject.text),
            // The field the user actually searched, when there is one — exact, where matching
            // the subject back against the results is a guess a free-text query would get wrong.
            subjectField: filters.searchSubject.field ?? heroSummary.subjectField(inAnyOf: results),
            // On the Duo, open the pane's root without setting `.searchFilters` (which would
            // leave `AppRouter.openAO3Link` waiting for a dismissal).
            onEditFilters: openResultsFilters,
            presentation: .subjectPage,
            // This menu applies immediately; the filter panel keeps its separate Apply action.
            sortSelection: resultsSort,
            // Same column order as Sort By. The hero's own default is `Sort.allCases`,
            // which lists Creator before the dates.
            sortOptions: SearchSortByView.displayedColumns(allowsRelevanceSort: true),
            query: filters.query,
            showsOnAO3Header: hasLibrarySections,
            rankedResultCount: showsRankedResults ? results.count : nil
        )
    }

    // MARK: Results states

    @ViewBuilder
    var statusOverlay: some View {
        // First-load (loading + empty) is handled upstream by the skeleton list, so it
        // never reaches this overlay; only the empty/failed result states do.
        switch phase {
        case .loaded where results.isEmpty && !hasLibrarySections:
            ContentUnavailableView.search(text: filters.query)
        case let .failed(message) where !hasLibrarySections:
            ContentUnavailableView {
                Label("Search failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again", action: retryFailedLoad)
            }
        default:
            EmptyView()
        }
    }

    // MARK: Filter sidebar

    var filterPanel: AO3FilterPanel {
        let isDocked = isFiltersDocked
        let panelFilters = isDocked ? dockedDraftFilters : filters
        let actions = SearchFilterPanelActions(
            isDocked: isDocked,
            filters: $filters,
            draft: $dockedDraftFilters,
            showsDockedFilters: $showsDockedFilters,
            resetSearch: resetSearch,
            runSearch: { runSearch() }
        )
        return AO3FilterPanel(
            filters: isDocked ? dockedDraftBinding : $filters,
            canReset: panelFilters.hasActiveFilters,
            onApply: actions.apply,
            onSave: presentSaveDialog,
            onReset: actions.reset,
            ranking: $ranking.settings,
            totalWorks: resultSummary?.total ?? (results.isEmpty ? nil : results.count),
            appliedFilters: loadedFilters,
            revealRootTrigger: dockedFiltersRevealToken,
            loadedWorks: results,
            previousKudos: ranking.previousKudos
        )
    }

    private func resetSearch() {
        if filters.isSearchable {
            filterHistory.removeAll()
            resetRankTop100()
        } else {
            returnToBrowse()
            router.panel = .none
        }
    }

    // MARK: Navigation

    /// Back action for the focused Search tab. A tag-tap drill-down (tag A → tag B)
    /// pops one filter level at a time before falling through to the real history:
    /// results → Browse, then (already on Browse) → the previous tab.
    func goBack() {
        if let previous = filterHistory.popLast() {
            // Restore the level's captured results instead of re-fetching — the
            // bump discards any load still in flight from the level we're leaving so
            // it can't overwrite what we just restored. Selection is cleared because
            // the works (and their IDs) change wholesale, mirroring loadPage.
            loadToken += 1
            resetRankTop100()
            bulkSelection.selection.removeAll()
            filters = previous.filters
            dockedDraftFilters = previous.filters
            loadedFilters = previous.filters
            results = previous.results
            currentPage = previous.page
            totalPages = previous.totalPages
            resultSummary = previous.summary
            facets = previous.facets
            phase = .loaded
        } else if phase == .idle {
            router.exitSearch()
        } else {
            returnToBrowse()
        }
    }

    /// Restores the Browse-by-fandom idle state, clearing the search the results
    /// came from (a typed query or a tapped fandom chip) so Browse shows fresh.
    private func returnToBrowse() {
        loadToken += 1 // discard any in-flight load so it can't re-show results
        loadTask?.cancel()
        filterHistory.removeAll()
        filters = AO3SearchFilters()
        dockedDraftFilters = AO3SearchFilters()
        results = []
        currentPage = 1
        requestedPage = nil
        totalPages = 1
        resultSummary = nil
        expandAllCards = false
        phase = .idle
        forgetSearch()
    }

    // MARK: Searching

    func setIncludedFandom(_ name: String) {
        filters.fandom = name
        filters.excludedFandoms = filters.excludedFandoms.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.caseInsensitiveCompare(name) != .orderedSame }
            .joined(separator: ", ")
        dockedDraftFilters = filters
    }

    /// The failed overlay's Try Again: the page that failed when results are on
    /// screen, a fresh search when the first load itself failed.
    func retryFailedLoad() {
        if let page = SearchRetry.page(
            requested: requestedPage,
            current: currentPage,
            hasResults: !results.isEmpty
        ) {
            load(page: page, recordingOpenOf: pendingSavedSearchID)
        } else {
            runSearch(recordingOpenOf: pendingSavedSearchID)
        }
    }

    /// The pending saved search's ID while the filters on screen are still its own.
    private var pendingSavedSearchID: UUID? {
        guard let pending = pendingSavedSearchOpen, pending.filters == filters else { return nil }
        return pending.id
    }

    func runSearch(recordingOpenOf savedSearchID: UUID? = nil) {
        if let url = URL(string: localQuery), AO3Link(url).kind != .notAO3 {
            filters.query = ""
            router.openAO3Link(url)
            return
        }
        guard filters.isSearchable else { return }
        // Any other search replaces the pending saved one.
        if savedSearchID == nil { pendingSavedSearchOpen = nil }
        // Close the filters panel — the other AO3FilterPanel call sites
        // (NativeBrowseView's applyFilters, AO3AccountWorksList) already dismiss
        // on apply; this was the one left open after running the search.
        router.panel = .none
        phase = .loading
        results = []
        loadedFilters = nil
        lastAppendError = nil
        currentPage = 1
        totalPages = 1
        resultSummary = nil
        facets = AO3SearchFacets()
        isLibraryExpanded = false
        localMatches = computeLocalMatches()
        resetRankTop100()
        load(page: 1, recordingOpenOf: savedSearchID)
    }

    /// Runs a fresh AO3 search for a single tag (from a tapped chip), placing it in the
    /// matching filter field so AO3 returns works with that tag.
    private func applyTagSearch(_ request: AO3TagSearch) {
        var newFilters = AO3SearchFilters()
        switch request.field {
        case .fandom: newFilters.fandom = request.value
        case .character: newFilters.characters = request.value
        case .relationship: newFilters.relationships = request.value
        case .freeform: newFilters.additionalTags = request.value
        case .warning:
            // Map the warning's display text to AO3's structured warning filter.
            if let warning = AO3SearchFilters.Warning.allCases.first(where: { $0.title == request.value }) {
                newFilters.warnings = [warning]
            } else {
                newFilters.additionalTags = request.value
            }
        }
        pushFilters(newFilters, isFreshTabJump: request.isFreshTabJump)
    }

    /// Pushes the current filters onto the history stack before overwriting them —
    /// the "overwrite" → "push" change that makes each tag-tap drill-down reversible
    /// one step at a time via `goBack()`. Skipped when the current filters aren't
    /// searchable (the very first tag tap into a fresh Search, e.g. from Browse) —
    /// there's no real prior search to return to, and pushing that empty state
    /// anyway just forced an extra Back tap through a blank results screen before
    /// `goBack()`'s own idle/Browse fallback ever got a chance to run.
    ///
    /// `isFreshTabJump` marks a request that switched the user into Search from a
    /// different tab: whatever filters/history Search still had from an earlier,
    /// unrelated session must not be kept — otherwise the first `goBack()` after this
    /// new search restores that stale, unrelated prior search instead of returning to
    /// wherever the user actually came from.
    private func pushFilters(_ new: AO3SearchFilters, isFreshTabJump: Bool) {
        isLibraryExpanded = false
        if isFreshTabJump {
            filterHistory.removeAll()
        } else if filters.isSearchable {
            filterHistory.append(FilterHistoryEntry(
                // What the saved results were loaded with, not an un-applied panel
                // edit: Back restores these as `loadedFilters` too.
                filters: loadedFilters ?? filters,
                page: currentPage,
                results: results,
                totalPages: totalPages,
                summary: resultSummary,
                facets: facets
            ))
        }
        filters = new
        dockedDraftFilters = new
        runSearch()
    }

    // MARK: Saved searches

    /// Opens the name-entry alert for saving the current filter set, seeding a sensible
    /// default name. Invoked from the filter panel's "Save Search…" action.
    private func presentSaveDialog() {
        saveName = Self.defaultSavedSearchName(for: panelFiltersForSave)
        showingSaveDialog = true
    }

    private func presentResultsSaveDialog() {
        saveName = Self.defaultSavedSearchName(for: filters)
        showingResultsSaveDialog = true
    }

    /// A default name for a search: its subject, the same name the results
    /// heading shows (1ax: "seeded from the search subject", which the sheet's
    /// own caption promises). That is the one tag when exactly one tag field holds
    /// exactly one name, else the query. It used to take the query first and then
    /// the *first* of several fandoms, naming a two-fandom search after one of them.
    static func defaultSavedSearchName(for filters: AO3SearchFilters) -> String {
        let subject = filters.searchSubject.text
        return subject == AO3SearchFilters.searchResultsFallback ? "Saved Search" : subject
    }

    /// Computes the membership origin for the search results currently on screen.
    static func queueOrigin(
        filters: AO3SearchFilters,
        activeSavedSearch: ActiveSavedSearch?,
        savedSearches: [SavedSearch]
    ) -> ReadingQueueMembershipOrigin? {
        if let activeSavedSearch, activeSavedSearch.filters == filters {
            return ReadingQueueMembershipOrigin(
                kind: .search,
                searchID: activeSavedSearch.id,
                label: activeSavedSearch.name
            )
        }
        if let matching = savedSearches.first(where: { $0.filters == filters }) {
            return ReadingQueueMembershipOrigin(
                kind: .search,
                searchID: matching.id,
                label: matching.name
            )
        }
        guard filters.isSearchable else { return nil }
        let subject = filters.searchSubject
        let label: String = if subject.text != AO3SearchFilters.searchResultsFallback {
            subject.field == nil ? "“\(subject.text)”" : subject.text
        } else {
            filters.summaryLabels().first?.text ?? "Search"
        }
        return ReadingQueueMembershipOrigin(kind: .search, searchID: nil, label: label)
    }

    private func refreshBulkSelectionOrigin(for activeFilters: AO3SearchFilters) {
        bulkSelection.origin = Self.queueOrigin(
            filters: activeFilters,
            activeSavedSearch: activeSavedSearch,
            savedSearches: savedSearches
        )
    }

    /// Persists the chosen filter set under the entered name.
    private func commitSavedSearch(_ savedFilters: AO3SearchFilters) {
        let name = saveName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, savedFilters.isSearchable else { return }
        let search = SavedSearch(name: name, filters: savedFilters)
        search.lastOpenedAt = Date()
        context.insert(search)
        if savedFilters == filters {
            activeSavedSearch = ActiveSavedSearch(id: search.id, name: search.name, filters: search.filters)
            refreshBulkSelectionOrigin(for: filters)
        }
        FolderSyncService.markDirty()
        try? context.save()
        saveName = ""
    }

    /// Loads a saved search's filters and runs it.
    private func consumeQueueSearch() {
        guard let route = router.pendingQueueSearch,
              let saved = savedSearches.first(where: { $0.id == route.searchID })
        else { return }
        _ = router.consumeQueueSearchRoute()
        runSaved(saved, cachedPage: route.page)
        path = NavigationPath()
    }

    private func runSaved(_ saved: SavedSearch, cachedPage: AO3SearchPage? = nil) {
        filterHistory.removeAll()
        isLibraryExpanded = false
        activeSavedSearch = ActiveSavedSearch(id: saved.id, name: saved.name, filters: saved.filters)
        filters = saved.filters
        dockedDraftFilters = saved.filters
        router.panel = .none
        refreshBulkSelectionOrigin(for: saved.filters)
        if QueueSourceChecks.recordsOpenImmediately(hasCachedPage: cachedPage != nil),
           let cachedPage {
            recordSavedSearchOpen(saved)
            loadTask?.cancel()
            loadToken += 1
            results = cachedPage.works
            showsRankedResults = false
            bulkSelection.selection.removeAll()
            rankTop100Pages = [:]
            currentPage = cachedPage.currentPage
            totalPages = AO3ResultListPaging.clampedTotalPages(cachedPage.totalPages)
            resultSummary = cachedPage.summary
            facets = cachedPage.facets
            loadedFilters = saved.filters
            requestedFilters = saved.filters
            requestedPage = nil
            failedPage = nil
            lastAppendError = nil
            phase = .loaded
        } else {
            pendingSavedSearchOpen = (saved.id, saved.filters)
            runSearch(recordingOpenOf: saved.id)
        }
    }

    private func recordSavedSearchOpen(_ saved: SavedSearch) {
        if pendingSavedSearchOpen?.id == saved.id { pendingSavedSearchOpen = nil }
        saved.lastOpenedAt = Date()
        for link in saved.queueLinks { link.newResultCount = 0 }
        FolderSyncService.markDirty()
        try? context.save()
    }

    private func deleteSavedSearches(at offsets: IndexSet) {
        for index in offsets {
            let search = savedSearches[index]
            SyncTombstones.recordDeletion(of: search, in: context)
            context.delete(search)
        }
        try? context.save()
    }

    #if os(macOS)
    private func deleteSavedSearch(_ search: SavedSearch) {
        SyncTombstones.recordDeletion(of: search, in: context)
        context.delete(search)
        try? context.save()
    }
    #endif

    func retryFailedPage() {
        let page = failedPage ?? (currentPage + 1)
        guard phase != .loading, page <= totalPages else { return }
        lastAppendError = nil
        load(page: page)
    }

    private func loadPage(_ page: Int) {
        guard phase != .loading, page >= 1, page <= totalPages, page != currentPage else { return }
        bulkSelection.selection.removeAll()
        lastAppendError = nil
        load(page: page)
    }

    private func load(page: Int, recordingOpenOf savedSearchID: UUID? = nil) {
        rankTop100.cancel()
        // A next-page load, refresh or Try Again after an un-applied filter edit
        // would otherwise ask for page N of a query whose page 1 never loaded.
        // Here, so all three callers get it: the edited query starts at page 1.
        if page != 1, filters != loadedFilters {
            runSearch()
            return
        }
        phase = .loading
        failedPage = nil
        requestedPage = page
        loadToken += 1
        let token = loadToken
        let current = filters
        let cacheScope = rankTop100Scope
        let authenticatedRequest = auth.authenticatedRequest()
        requestedFilters = current
        loadTask?.cancel()
        loadTask = Task {
            do {
                let result = try await fetchSearchPage(current, page, authenticatedRequest)
                // Backed out to Browse (or a newer search started) while this was in
                // flight — drop the result so it can't yank the user back to results.
                // Cancellation is cooperative, so this token check still matters as a
                // second line of defence when a cancel loses the race.
                guard token == loadToken else { return }
                // Noted in Momentum's record on the way in (T-473).
                let newWorks = ranking.noting(result.works)
                results = newWorks
                showsRankedResults = false
                rankTop100Pages[result.currentPage] = result
                currentPage = result.currentPage
                totalPages = AO3ResultListPaging.clampedTotalPages(result.totalPages)
                resultSummary = result.summary
                facets = result.facets
                loadedFilters = current
                requestedPage = nil
                failedPage = nil
                lastAppendError = nil
                if let url = RankTop100URLSource.search(filters: current, additionalQueryClause: nil)
                    .url(page: result.currentPage) {
                    let request = RankTop100PageRequest(page: result.currentPage, url: url, scope: cacheScope)
                    await rememberSearchPage(result, request)
                }
                // The reader may have cleared the search while the cache was updated.
                guard token == loadToken else { return }
                phase = .loaded
                refreshBulkSelectionOrigin(for: current)
                if let savedSearchID,
                   QueueSourceChecks.shouldRecordOpen(
                    page: page, loadToken: token, expectedToken: loadToken
                   ),
                   let saved = savedSearches.first(where: { $0.id == savedSearchID }) {
                    recordSavedSearchOpen(saved)
                }
                #if DEBUG
                // `shot:remoteselect` (board 15): select mode with two works picked.
                if DebugLaunchRoute.takeSheet("remoteselect") {
                    bulkSelection.isSelecting = true
                    results.prefix(2).forEach(bulkSelection.toggle)
                }
                #endif
            } catch is CancellationError {
                // Superseded on purpose — the newer load owns the UI now.
                return
            } catch let error as AO3Error {
                guard token == loadToken else { return }
                if results.isEmpty {
                    phase = .failed(error.errorDescription ?? "Something went wrong.")
                    failedPage = nil
                } else {
                    phase = .loaded
                    lastAppendError = error.errorDescription ?? "Something went wrong."
                    failedPage = page
                }
                requestedPage = nil
            } catch {
                guard token == loadToken else { return }
                let msg = UserFacingError.message(for: error)
                if results.isEmpty {
                    phase = .failed(msg)
                    failedPage = nil
                } else {
                    phase = .loaded
                    lastAppendError = msg
                    failedPage = page
                }
                requestedPage = nil
            }
        }
    }

    private var rankTop100Scope: String {
        auth.isLoggedIn ? "auth:\(auth.sessionGeneration)" : "anonymous"
    }

    private func resetRankTop100() {
        rankTop100.cancel()
        rankTop100Pages = [:]
        showsRankedResults = false
    }

    private func startRankTop100() {
        let source = RankTop100URLSource.search(
            filters: loadedFilters ?? filters,
            additionalQueryClause: nil
        )
        let requests = source.requests(through: totalPages, scope: rankTop100Scope)
        guard !requests.isEmpty else { return }
        let authenticatedRequest = auth.authenticatedRequest()
        rankTop100.start(
            requests: requests,
            existingPages: rankTop100Pages,
            load: { request in
                try await AO3Client.shared.rankTop100Page(
                    request,
                    authenticatedRequest: authenticatedRequest
                )
            },
            onPages: { pages in
                rankTop100Pages = pages
                results = ranking.noting(RankTop100Pages.works(in: pages))
                showsRankedResults = true
            }
        )
    }

    /// No subject: unlike a fandom or tag list, a Search can have several fandoms
    /// and tags active at once, so there is no one thing these results are "in" —
    /// naming any single filter would be a lie. The range is safe though, and AO3's
    /// search heading never states it.
    /// The results screen takes the searched subject's own hue, so a fandom's
    /// results page and the cards on it read as one surface. A free-text search
    /// names no subject and falls back to the app accent.
    private var resultsPalette: SubjectPalette {
        guard let subject = heroSummary?.subject else { return themeManager.scopePalette }
        return themeManager.appTheme.subjectPalette(hue: CoverArt.hue(for: subject))
    }

    var heroSummary: AO3ResultSummary? {
        // `/works/search` sends no scope clause at all — the card was a bare
        // "202,439 works" with nothing saying what of. The screen knows.
        resultSummary?.completing(
            subject: filters.searchSubject.text,
            page: currentPage,
            onPageCount: min(results.count, AO3ResultSummary.worksPerPage)
        )
    }

    private var showPagination: Bool {
        totalPages > 1 && !results.isEmpty && phase != .idle
    }

    private var paginationBar: some View {
        SearchPaginationBar(
            currentPage: currentPage,
            totalPages: totalPages,
            isLoading: phase == .loading,
            palette: resultsPalette,
            onSelect: loadPage
        )
    }

    func refreshCurrentResults() async {
        guard filters.isSearchable, phase != .idle else { return }
        // AO3 serves search results `max-age=600, public`, so without this the
        // pull would re-render the cached page and visibly do nothing.
        await AO3Client.shared.invalidateCachedResponses()
        phase = .loading
        // Reuses `load(page:)` rather than repeating it: that keeps the refresh in
        // the *same* `loadTask` slot, so paging mid-refresh cancels the
        // refresh instead of leaving it to finish and spend a paced request slot
        // ahead of the page the user is actually waiting for. Awaiting the task
        // holds the pull-to-refresh spinner until the load it started is done.
        load(page: 1, recordingOpenOf: pendingSavedSearchID)
        // `loadTask` is unstructured, so awaiting it plainly would drop the
        // cancellation edge this function used to get for free when it awaited the
        // AO3 request directly: SwiftUI cancels the `.refreshable` task when the
        // gesture is abandoned, and without this that cancellation stops reaching
        // the request — leaving the refresh to run to completion and spend a
        // `pace()` slot ahead of whatever the user is actually waiting for. This
        // restores that edge without giving up the shared-slot behaviour above; the
        // two are not exclusive, and the task body already treats `CancellationError`
        // as a clean return. Bound to a local because `onCancel` runs off the main
        // actor — `Task` is `Sendable`, the view is not.
        let task = loadTask
        await withTaskCancellationHandler {
            await task?.value
        } onCancel: {
            task?.cancel()
        }
    }
}

/// Which page Try Again reloads after a failed search load. With results on
/// screen the failure was a next-page load or refresh, so the page asked for (or,
/// failing that, the one showing) is retried; `runSearch` would drop the reader
/// back on page 1. With nothing on screen the first load failed, and nil tells
/// the caller to run the search again from the top.
/// What closing the filter panel without Apply puts back: the filters of the results on
/// screen or, during a search's first load, of the request on its way. The typed query is
/// not the panel's, and stays. In Browse there is no search to go back to, so the panel's
/// edits stand: nil.
enum SearchPanelClose {
    static func restored(
        live: AO3SearchFilters, loaded: AO3SearchFilters?, requested: AO3SearchFilters?,
        isIdle: Bool
    ) -> AO3SearchFilters? {
        guard !isIdle, var restored = loaded ?? requested else { return nil }
        restored.query = live.query
        return restored
    }
}

enum SearchRetry {
    static func page(requested: Int?, current: Int, hasResults: Bool) -> Int? {
        guard hasResults else { return nil }
        return requested ?? current
    }
}

#if DEBUG
/// Pushed by `SearchView.probeResultsPath`. Not a work, so the results list stays
/// the screen underneath and a test can read its scroll position on the way back.
struct SearchResultsPathProbe: Hashable {}
#endif

/// Pure rules separating the docked Duo Filters draft from the applied search on screen:
/// panel edits stay in `draft` until Show Works commits them, while results, pagination,
/// refresh and results-toolbar Save remain bound to `applied`.
enum SearchDockedFilterDraft {
    static func syncedDraft(_ draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var updated = draft
        updated.query = query
        return updated
    }

    static func committed(draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var committed = draft
        committed.query = query
        return committed
    }

    static func resetDraft(query: String) -> AO3SearchFilters {
        AO3SearchFilters(query: query)
    }

    /// Result filter chips open `.searchFilters` when Filters is presented on demand,
    /// but never claim router panel ownership in the Duo's docked layout
    /// (which would leave `AppRouter.openAO3Link` waiting for a dismissal).
    static func shouldOpenRouterPanel(isFiltersDocked: Bool) -> Bool {
        !isFiltersDocked
    }
}
