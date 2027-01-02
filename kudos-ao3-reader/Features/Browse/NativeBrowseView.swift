import SwiftData
import SwiftUI

/// Native AO3 discovery (Part 6): browse categories → fandoms → works, all in the
/// app's own card/list system. The AO3 website is a secondary "Open AO3 Website"
/// fallback (`AO3WebBrowserView`), not the primary experience. Architecture is kept
/// extensible (Tags / Collections / People can become sibling sections later).
/// What Browse's zoom pairs are matched on.
///
/// Browse pushes twice down one stack — category card → fandom list → works —
/// and both hops share the single namespace BrowseView declares, so both keys
/// live in one id space. Raw Strings would put a category name and a fandom name
/// in that space together, and AO3 has no rule against a fandom tag reading
/// exactly like a media category ("Theater"). That collision would not fail
/// loudly; it would zoom out of the wrong card. Tagging the case keeps the hops
/// disjoint. Same lesson as `WorkZoomKey`, which exists because two raw `id`s in
/// one namespace could never match — this is the mirror case, where two could
/// match when they should not.
enum BrowseZoomKey: Hashable {
    case category(String)
    case fandom(String)
}

struct BrowseView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var modelContext
    @Environment(\.duoLayout) private var duoLayout

    @State private var path = NavigationPath()
    @Namespace private var cardZoomNamespace

    /// A pushed fandom (or sibling family) → its native work results.
    /// `names` are the raw original tags included in the search; `title` is
    /// display only and is never sent as a filter.
    struct FandomRoute: Hashable {
        let names: [String]
        let title: String
        /// The reader's visit before this one, for the "New since" divider.
        let previousVisit: Date?
    }

    // ponytail: a sibling family records only its first tag; give families their
    // own Jump Back In card if that reads wrong.
    /// Records the visit, which orders Jump Back In, and returns the page to push.
    /// Search's Jump Back In opens the same page.
    static func visiting(_ names: [String], _ title: String, in context: ModelContext) -> FandomRoute {
        var previousVisit: Date?
        if let first = names.first {
            previousVisit = ReadingLogService.lastVisit(fandom: first, in: context)
            ReadingLogService.markVisited(fandom: first, newestWork: nil, in: context)
        }
        return FandomRoute(names: names, title: title, previousVisit: previousVisit)
    }

    private func openFandom(_ names: [String], _ title: String) {
        path.append(Self.visiting(names, title, in: modelContext))
    }

    var body: some View {
        AO3SeriesNavigationStack(path: $path) {
            MediaBrowserView(onSelectFandom: openFandom)
                .scrollAwayTopChrome()
                .navigationTitle("Browse")
            #if os(iOS)
                .toolbarTitleDisplayMode(.inlineLarge)
            #endif
                .duoVerticalCompressionPrefersTabBar(duoLayout.hasVerticalBar)
                .navigationDestination(for: AO3MediaCategory.self) { category in
                    FandomListView(category: category, onSelect: openFandom)
                }
                .navigationDestination(for: FandomRoute.self) { route in
                    FandomWorksView(
                        fandom: route.title, includedFandoms: route.names, previousVisit: route.previousVisit
                    )
                }
                .navigationDestination(for: AO3WorkSummary.self) { work in
                    WorkDetailView(remote: work)
                }
                // An author profile's rows for works saved here push these (BUG-15).
                .navigationDestination(for: SavedWork.self) { WorkDetailView(work: $0) }
                .navigationDestination(for: LocalWorkDestination.self) { LocalWorkDestinationView(destination: $0) }
                .ao3AuthorNavigation(path: $path, tab: .browse)
                // A tapped AO3 tag link (e.g. in a work's preface) → native tag works.
                .onChange(of: router.pendingTagWorks, initial: true) { _, request in
                    if let request {
                        path.append(request)
                        router.pendingTagWorks = nil
                    }
                }
                #if DEBUG
                .task {
                    for step in DebugLaunchRoute.takeBrowse() {
                        switch step {
                        case let .media(name, fandomsURL):
                            path.append(AO3MediaCategory(name: name, fandoms: [], fandomsURL: fandomsURL))
                        case let .fandom(names, title):
                            try? await Task.sleep(for: .seconds(1))
                            openFandom(names, title)
                        case let .tag(url, title):
                            if let parsed = URL(string: url) {
                                path.append(AO3TagWorksRequest(url: parsed, title: title))
                            }
                        }
                    }
                }
                #endif
        }
        // On the NavigationStack itself, not inside its content: views built by
        // `navigationDestination` are hosted by the stack, so a value injected
        // into the root content's subtree never reaches them — the category card
        // would advertise a source the fandom list could not see, and the pair
        // would degrade to a plain push. Same placement as HomeView. The
        // `workCard`-prefixed helpers are generic over any Hashable id and are
        // reused here rather than duplicated for categories.
        .environment(\.workCardTransitionNamespace, cardZoomNamespace)
    }
}

/// Native AO3 work results for a fandom (Browse → Category → Fandom → Works).
/// A sibling-family tap passes every raw original name as included fandom
/// filters; a single tag still uses AO3's tag listing. Reuses `AO3WorkRow`,
/// `SearchPaginationBar`, and the polite `AO3Client.search`.
struct FandomWorksView: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    /// Display title — parsed family title, or the raw tag for a single fandom.
    let fandom: String
    /// Raw original tag names included in the search. Identity lives here.
    let includedFandoms: [String]
    /// When the reader last opened this fandom, read before this visit overwrote it.
    let previousVisit: Date?

    /// The other half of the fandom-row zoom — set by BrowseView on the stack.
    @Environment(\.workCardTransitionNamespace) private var zoomNamespace

    @Environment(\.modelContext) private var modelContext
    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    #endif
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var savedWorks: [SavedWork]
    @Query(sort: \FollowedTag.followedAt) private var followedTags: [FollowedTag]
    @State private var results: [AO3WorkSummary] = []
    @State private var feedTagID: Int?
    @State private var showingFollowSheet = false
    @State private var ranking = SearchRankingSession()
    @State private var rankTop100 = RankTop100Controller()
    @State private var rankTop100Pages: [Int: AO3SearchPage] = [:]
    @State private var showsRankedResults = false
    @State private var libraryIndex = WorkIdentityIndex([])
    @State private var rankTop100Source: RankTop100URLSource?
    @State private var currentPage = 1
    @State private var requestedPage: Int?
    @State private var failedPage: Int?
    @State private var totalPages = 1
    @State private var lastAppendError: String?
    /// AO3's own result-count heading for these results, when it sent one.
    @State private var resultSummary: AO3ResultSummary?
    /// The sidebar's most-used tags for these results, for the Insights row.
    @State private var facets = AO3SearchFacets()
    @State private var phase: Phase = .loading
    /// Each load takes the next number; only the newest may write to the screen. A sort
    /// change or a pull to refresh while a page was on its way used to leave whichever
    /// answer came last, which could be the other query's works (audit A19-4; Search's
    /// `loadToken` is the same guard).
    @State private var loadToken = 0
    @State private var expandAll = false
    @AppStorage(WorkListKeys.fandomWorksShowSummaries) private var showSummaries = true
    /// The active filters for this fandom's works — seeded to just the fandom, then
    /// refined via the same filter panel the Search tab uses.
    @State private var filters: AO3SearchFilters
    @State private var showingFilters = false
    /// The filters the results on screen were asked for. The panel edits `filters` itself, so
    /// closing it without Apply left edits that the next page or a refresh then sent to AO3:
    /// page 7 of a filter nobody applied (audit A20-3).
    @State private var loadedFilters: AO3SearchFilters?
    @State private var bulkSelection = RemoteWorkSelectionController()

    private enum Phase: Equatable { case loading, loaded, failed(String) }

    init(
        fandom: String,
        includedFandoms: [String]? = nil,
        previousVisit: Date? = nil
    ) {
        self.fandom = fandom
        self.previousVisit = previousVisit
        let names = includedFandoms ?? [fandom]
        self.includedFandoms = names
        _filters = State(initialValue: Self.baseline(for: names))
    }

    /// Filters scoped to this page's included fandoms — also the reset baseline.
    ///
    /// **A family page cannot currently express its own union, and says so by not
    /// claiming a total.**
    ///
    /// `work_search[fandom_names]` ANDs, so joining the siblings asks for works
    /// tagged with *every* era of Doctor Who at once. An attempt to replace it
    /// with `fandom: (A OR B)` was worse — AO3 has no indexed `fandom` field, so
    /// that matches nothing at all. The union AO3 does support goes through
    /// resolved tag ids in `filter_ids`, and the app now resolves them — see
    /// `AO3FandomUnion` for the live measurements that settled it.
    ///
    /// A page that resolved every sibling's id ran a real union and may cache its
    /// total. One that could not falls back to the `fandom_names` join, which
    /// returns the intersection — some real works, but a fraction of the family —
    /// and keeps the row's tilde rather than caching a figure derived from it.
    static let exactCountIsTrustworthy = true

    private static func baseline(for fandoms: [String]) -> AO3SearchFilters {
        var filters = AO3SearchFilters()
        filters.fandom = fandoms.joined(separator: ", ")
        // Date Updated, not the app-wide `.relevance` default: this screen reads
        // AO3's tag listing, which has no relevance ordering and sorts by
        // `revised_at` unless told otherwise (verified live). Seeding it here means
        // the sort is sent explicitly and the panel shows the order actually in
        // effect, rather than "Best Match" over date-ordered results.
        filters.sort = .dateUpdated
        filters.sortDirection = AO3SearchFilters.Sort.dateUpdated.naturalDirection
        return filters
    }

    /// True once the reader has set any filter beyond the page's fixed fandoms.
    private var hasExtraFilters: Bool {
        filters != Self.baseline(for: includedFandoms)
    }

    private var zoomKey: String {
        includedFandoms.count == 1
            ? includedFandoms[0]
            : FandomFamily.id(originalNames: includedFandoms)
    }

    var body: some View {
        Group {
            if phase == .loading, results.isEmpty {
                // First load of this fandom's works — show the shape of the results.
                AO3WorkRowSkeletonList(count: 6)
            } else {
                List {
                    // The total describes the whole list, not one loaded page.
                    if let heroSummary {
                        Section {
                            // Spec 1k, as the Search tab draws it: the page head
                            // with its figure strip and sort, not the old card.
                            SearchResultsHero(
                                summary: heroSummary,
                                filterLabels: filters.summaryLabels(excluding: heroSummary.subject),
                                subjectField: heroSummary.subjectField(inAnyOf: results),
                                onEditFilters: { showingFilters = true },
                                presentation: .subjectPage,
                                sortSelection: sortSelection,
                                sortOptions: AO3SearchFilters.Sort.allCases.filter { $0 != .relevance },
                                appliedWayToFind: SearchWaysToFind.applied(in: filters),
                                onToggleWayToFind: toggleWayToFind,
                                query: nil,
                                rankedResultCount: showsRankedResults ? results.count : nil,
                                followTagLabel: canFollowTag
                                    ? (followedTag != nil ? "Following" : "Follow")
                                    : nil,
                                isFollowingTag: followedTag != nil,
                                onFollowTag: canFollowTag ? { showingFollowSheet = true } : nil,
                                selectionFact: selectionFact
                            )
                            .pageBodyRow(top: 8, gutter: 0)
                        }
                    }
                    if !facets.isEmpty {
                        Section {
                            InsightsRow(facets: facets, palette: resultsPalette, onSelect: addInsightFilter)
                                .pageBodyRow(top: 8, gutter: 0)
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
                    // Once per render: each call re-parses every date on the page.
                    let dividerID = dividerAfterWorkID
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
                        ForEach(partition.ranked) { entry in
                            SelectableAO3WorkRow(
                                work: entry.work,
                                expandAll: expandAll,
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
                                isSelected: bulkSelection.isSelecting
                                    && bulkSelection.selection.contains(entry.id),
                                chrome: .plain
                            )
                            if let previousVisit, entry.work.id == dividerID {
                                NewSinceLastVisitDivider(previousVisit: previousVisit, palette: resultsPalette)
                                    .bareListRow()
                            }
                        }
                    }
                    if !partition.unranked.isEmpty {
                        Section {
                            ForEach(partition.unranked) { entry in
                                SelectableAO3WorkRow(
                                    work: entry.work,
                                    expandAll: expandAll,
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
                                    isSelected: bulkSelection.isSelecting
                                        && bulkSelection.selection.contains(entry.id),
                                    chrome: .plain
                                )
                            }
                        } header: {
                            NotRankedSectionHeader(count: partition.unranked.count)
                                .listRowInsets(EdgeInsets())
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
                .cardList()
                .refreshable {
                    await AO3Client.shared.invalidateCachedResponses()
                    await load(page: 1)
                }
                .overlay { statusOverlay }
            }
        }
        .subjectScreenWash(palette: resultsPalette, role: .subjectWash)
        .subjectOwnHeadingChrome(
            title: fandom,
            overrideInlineTitle: bulkSelection.isSelecting
                ? WorkSelectionTitle.text(selectedCount: bulkSelection.selected(in: results).count)
                : (heroSummary == nil ? fandom : nil),
            isActive: !(phase == .loading && results.isEmpty)
        )
        .screenTint(resultsPalette)
            // Zooms out of the fandom row that pushed it.
            .workCardZoomDestination(BrowseZoomKey.fandom(zoomKey), in: zoomNamespace)
            .toolbar { toolbarContent }
            .onChange(of: showingFilters) { _, showing in
                // Closed without Apply: the edits are dropped.
                if !showing, let loaded = loadedFilters, filters != loaded { filters = loaded }
            }
            .filterPanelPresentation(isPresented: $showingFilters, detents: [.medium, .large]) {
                AO3FilterPanel(
                    filters: $filters,
                    allowsRelevanceSort: false,
                    showFandomPicker: false,
                    canReset: hasExtraFilters,
                    onApply: applyFilters,
                    onReset: resetFilters,
                    ranking: $ranking.settings,
                    totalWorks: resultSummary?.total ?? (results.isEmpty ? nil : results.count)
                )
                .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .remoteWorkSelectionChrome(bulkSelection, showsBottomAccessory: showPagination) {
                paginationBar.padding(.horizontal, SubjectMetrics.gutter)
            }
            .environment(\.queueMembershipOrigin, bulkSelection.origin)
            .onAppear {
                if bulkSelection.origin == nil {
                    bulkSelection.origin = ReadingQueueMembershipOrigin(
                        kind: .search, searchID: nil, label: fandom, importSourceHint: .fandom
                    )
                }
            }
            // Insights D9: the fandom's size, already loaded, travels with the save. Only while
            // the list is the fandom's own (no extra filters), so the total describes it.
            // A reload clears the summary, so a filter change also clears a total loaded before it.
            .onChange(of: resultSummary?.total) { _, total in updateFandomTotal(total) }
            .onChange(of: loadedFilters) { _, _ in updateFandomTotal(resultSummary?.total) }
            .task { await load(page: 1) }
            .task { await rankTop100.refreshAvailability() }
            .onChange(of: savedWorks.map(\.id), initial: true) { _, _ in
                libraryIndex = WorkIdentityIndex(savedWorks)
            }
            .onDisappear { rankTop100.cancel() }
            .onChange(of: router.selection) { _, selection in
                if selection != .browse { rankTop100.cancel() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { rankTop100.cancel() }
            }
            .onChange(of: auth.sessionGeneration) { _, _ in
                rankTop100.cancel()
                rankTop100Pages = [:]
                showsRankedResults = false
            }
            .sheet(isPresented: $showingFollowSheet) {
                if let resolvedID = feedTagID ?? followedTag?.ao3TagID, includedFandoms.count == 1 {
                    FollowTagSheet(
                        ao3TagID: resolvedID,
                        tagName: includedFandoms[0],
                        tagCategoryRaw: "Fandom",
                        tagURLString: AO3Client.tagWorksURL(tagName: includedFandoms[0])?.absoluteString,
                        existingTag: followedTag
                    )
                }
            }
    }

    private var selectionFact: String? {
        guard bulkSelection.isSelecting else { return nil }
        let applied = loadedFilters ?? filters
        let filterNames = applied.summaryLabels(includesSort: false).filter { label in
            label.symbol != AO3TagSearch.Field.fandom.symbol || !includedFandoms.contains(label.text)
        }.map(\.text)
        let sort = showsRankedResults || ranking.settings.isActive ? nil : applied.sort.title.lowercased()
        return BrowseBoardCopy.selectionFact(
            selectedCount: bulkSelection.selected(in: results).count, sort: sort, filters: filterNames
        )
    }

    private func retryFailedPage() {
        let page = failedPage ?? (currentPage + 1)
        guard phase != .loading, page <= totalPages else { return }
        lastAppendError = nil
        Task { await load(page: page) }
    }

    /// A tapped Insights chip: the same include filter the Filters sheet would set.
    private func addInsightFilter(_ entry: AO3FacetEntry, _ kind: AO3SearchFacets.Kind) {
        guard phase != .loading else { return }
        let updated = filters.including(entry, as: kind)
        guard updated != filters else { return }
        filters = updated
        bulkSelection.selection.removeAll()
        reload()
    }

    private func loadPage(_ page: Int) {
        guard phase != .loading, page >= 1, page <= totalPages, page != currentPage else { return }
        bulkSelection.selection.removeAll()
        lastAppendError = nil
        Task { await load(page: page) }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        // First-load (loading + empty) is handled upstream by the skeleton list, so it
        // never reaches this overlay; only the empty/failed result states do.
        switch phase {
        case .loaded where results.isEmpty && hasExtraFilters:
            // Over-filtered to nothing — the toolbar's hidden with no results, so offer
            // the reset here (re-runs the fandom search with just the fandom).
            ContentUnavailableView {
                Label("No matching works", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No works in this fandom match your filters.")
            } actions: {
                Button("Clear Filters", action: resetFilters)
            }
        case .loaded where results.isEmpty:
            ContentUnavailableView(
                "No works found",
                systemImage: "books.vertical",
                description: Text("AO3 has no works for this fandom right now.")
            )
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't load works", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await load(page: currentPage) } }
            }
        default:
            EmptyView()
        }
    }

    /// The work the "New since your last visit" divider follows, if any.
    private var dividerAfterWorkID: Int? {
        let applied = loadedFilters ?? filters
        guard !showsRankedResults, !ranking.settings.isActive,
              let index = NewSinceLastVisit.dividerIndex(
                  updatedDates: results.map(\.dateUpdated),
                  previousVisit: previousVisit,
                  page: currentPage,
                  newestFirstByUpdated: applied.sort == .dateUpdated && applied.sortDirection == .descending
              ) else { return nil }
        return results[index].id
    }

    /// `FandomWorksView` runs a `/works/search`, whose heading is a bare count —
    /// but this screen *is* this fandom's works list, so it can name its own
    /// subject and work out which slice of the total is on screen.
    private var heroSummary: AO3ResultSummary? {
        resultSummary?.completing(
            subject: fandom,
            page: currentPage,
            onPageCount: min(results.count, AO3ResultSummary.worksPerPage)
        )
    }

    /// The subject's colour, as Search derives it for its own results.
    private var resultsPalette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: CoverArt.hue(for: heroSummary?.subject ?? fandom))
    }

    private var showPagination: Bool {
        totalPages > 1 && !results.isEmpty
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

    /// The hero's sort menu applies at once and starts again from page 1, like
    /// the Search tab's; the filter panel keeps its own Apply.
    private var sortSelection: Binding<AO3SearchFilters.Sort> {
        Binding(
            get: { filters.sort },
            set: { sort in
                guard filters.sort != sort else { return }
                filters.sort = sort
                filters.sortDirection = sort.naturalDirection
                bulkSelection.selection.removeAll()
                reload()
            }
        )
    }

    /// Every sibling's numeric filter id, or nil if any one of them cannot be
    /// resolved. All-or-nothing on purpose: a union missing one era of Doctor Who
    /// is a different, smaller answer presented as the family's.
    ///
    /// One cached request per sibling through the shared coordinator. A family is
    /// two to a handful of tags and ids never change, so this costs nothing after
    /// the first visit.
    private func unionQueryClause() async throws -> String? {
        var ids: [Int] = []
        for name in includedFandoms {
            guard let id = try await AO3Client.shared.fandomFilterID(for: name) else { return nil }
            ids.append(id)
        }
        return AO3FandomUnion.queryClause(filterIDs: ids)
    }

    private func load(page: Int) async {
        rankTop100.cancel()
        let cacheScope = rankTop100Scope
        let authenticatedRequest = auth.authenticatedRequest()
        phase = .loading
        failedPage = nil
        requestedPage = page
        if loadedFilters == nil { loadedFilters = filters }
        // Pagination fetches with the applied filters, never the inspector's unapplied draft (D9 eligibility reads `loadedFilters`).
        let requestFilters = loadedFilters ?? filters
        loadToken += 1
        let token = loadToken
        do {
            // A single fandom still reads AO3's tag listing so the heading names
            // the tag. A sibling family has no one path, so it goes to
            // `/works/search` — as a real union when every sibling's filter id
            // resolves, and as the old intersection when one does not.
            let result: AO3SearchPage
            var unionApplied = false
            let source: RankTop100URLSource
            if includedFandoms.count == 1 {
                source = .fandom(includedFandoms[0], filters: requestFilters)
                result = try await AO3RequestCoordinator.shared.withSlot {
                    try await AO3Client.shared.fandomWorksPage(
                        fandom: includedFandoms[0],
                        filters: requestFilters,
                        page: page,
                        request: authenticatedRequest
                    )
                }
            } else if let clause = try await unionQueryClause() {
                // `fandom` is cleared for this request: left in, AO3 would AND
                // `fandom_names` against the union and hand back the
                // intersection again, which is the bug this replaces.
                var unionFilters = requestFilters
                unionFilters.fandom = ""
                unionApplied = true
                source = .search(filters: unionFilters, additionalQueryClause: clause)
                result = try await AO3RequestCoordinator.shared.withSlot {
                    try await AO3Client.shared.search(
                        filters: unionFilters,
                        page: page,
                        request: authenticatedRequest,
                        additionalQueryClause: clause
                    )
                }
            } else {
                source = .search(filters: requestFilters, additionalQueryClause: nil)
                result = try await AO3RequestCoordinator.shared.withSlot {
                    try await AO3Client.shared.search(
                        filters: requestFilters,
                        page: page,
                        request: authenticatedRequest
                    )
                }
            }
            guard token == loadToken else { return }
            if let learnedAlias = result.learnedTagAlias {
                TagAliasStore.upsert(learnedAlias, in: modelContext)
            }
            let newWorks = ranking.noting(result.works)
            results = newWorks
            showsRankedResults = false
            rankTop100Pages[result.currentPage] = result
            rankTop100Source = source
            currentPage = result.currentPage
            totalPages = AO3ResultListPaging.clampedTotalPages(result.totalPages)
            resultSummary = result.summary
            facets = result.facets
            if includedFandoms.count == 1, let id = result.feedTagID {
                feedTagID = id
            }
            requestedPage = nil
            failedPage = nil
            lastAppendError = nil
            if let url = source.url(page: result.currentPage) {
                await RankTop100Store.shared.remember(
                    result,
                    for: RankTop100PageRequest(
                        page: result.currentPage,
                        url: url,
                        scope: cacheScope
                    ),
                    at: Date()
                )
            }
            phase = .loaded
            // Only a real union may be cached as the family's exact total. The
            // intersection is wrong in the same direction every time, so a
            // fallback page leaves the tilde alone.
            if unionApplied,
               Self.exactCountIsTrustworthy,
               includedFandoms.count > 1,
               requestFilters == Self.baseline(for: includedFandoms),
               let total = result.summary?.total {
                FandomFamilyExactCountCache.shared.store(
                    total,
                    for: FandomFamily.id(originalNames: includedFandoms)
                )
            }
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

    private func updateFandomTotal(_ total: Int?) {
        guard var origin = bulkSelection.origin else { return }
        origin.fandomWorks = ReadingQueueMembershipOrigin.fandomTotal(
            total, applied: loadedFilters, draft: filters, baseline: Self.baseline(for: includedFandoms),
            fandomCount: includedFandoms.count
        )
        bulkSelection.origin = origin
    }

    /// Clear the current page (so the first-load skeleton shows) and re-run the fandom
    /// search with whatever filters are now set — the same single request, just newly
    /// parameterised.
    private func reload() {
        rankTop100.cancel()
        rankTop100Pages = [:]
        showsRankedResults = false
        rankTop100Source = nil
        loadedFilters = filters
        lastAppendError = nil
        phase = .loading
        results = []
        currentPage = 1
        totalPages = 1
        resultSummary = nil
        Task { await load(page: 1) }
    }

    private var rankTop100Scope: String {
        auth.isLoggedIn ? "auth:\(auth.sessionGeneration)" : "anonymous"
    }

    private func startRankTop100() {
        guard let source = rankTop100Source else { return }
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

    /// Apply the chosen filters and close the panel.
    private func applyFilters() {
        showingFilters = false
        reload()
    }

    /// Ways to Find from the sort menu; off puts back the listing's own order.
    private func toggleWayToFind(_ preset: SearchWaysToFind) {
        SearchWaysToFind.toggle(preset, in: &filters, defaultSort: .dateUpdated)
        bulkSelection.selection.removeAll()
        reload()
    }

    /// Reset back to the page's fandom-only filters (keeping the panel open).
    private func resetFilters() {
        filters = Self.baseline(for: includedFandoms)
        reload()
    }

    // MARK: Multi-select / bulk actions

    private var followedTag: FollowedTag? {
        guard includedFandoms.count == 1, let id = feedTagID else { return nil }
        return followedTags.first { $0.ao3TagID == id }
    }

    private var canFollowTag: Bool {
        includedFandoms.count == 1 && (feedTagID != nil || followedTag != nil)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if bulkSelection.isSelecting {
            RemoteWorkSelectionToolbar(controller: bulkSelection, selectable: { results }) {
                bulkSelection.selected(in: results)
            }
        } else if (!results.isEmpty || canFollowTag || hasExtraFilters) && (phase == .loaded || phase == .loading) {
            let followItem: AnyView? = canFollowTag ? AnyView(
                ToolbarIconButton(
                    title: followedTag != nil ? "Following Tag" : "Follow Tag",
                    systemImage: followedTag != nil ? "bell.fill" : "bell",
                    tint: followedTag != nil ? themeManager.effectiveTint : nil,
                    help: followedTag != nil ? "Edit followed tag settings" : "Follow this tag on AO3"
                ) {
                    showingFollowSheet = true
                }
            ) : nil
            let filterItem: AnyView? = (!results.isEmpty || hasExtraFilters) ? AnyView(
                FilterButton(filtersActive: hasExtraFilters,
                             showingFilters: $showingFilters,
                             filterHelp: "Filter works in this fandom",
                             onClearFilters: resetFilters,
                             badgeCount: SearchFilterBadge.count(for: filters, excludingFandoms: includedFandoms))
            ) : nil
            let menuItem: AnyView? = !results.isEmpty ? AnyView(
                WorkListMoreMenu {
                    if hideMature {
                        MatureRevealToggle()
                    }
                    if canFollowTag {
                        Button { showingFollowSheet = true } label: {
                            Label(
                                followedTag != nil ? "Follow Settings…" : "Follow Tag…",
                                systemImage: followedTag != nil ? "bell.fill" : "bell"
                            )
                        }
                    }
                    Button { bulkSelection.isSelecting = true } label: {
                        Label("Select", systemImage: "checklist")
                    }
                    ShowSummariesMenuItem(isOn: $showSummaries)
                    ExpandAllMenuItem(expandAll: $expandAll)
                    RankTop100MenuItems(
                        controller: rankTop100,
                        totalPages: totalPages,
                        isPageLoading: phase == .loading,
                        start: startRankTop100
                    )
                }
            ) : nil
            ActionToolbar(items: [followItem, filterItem, menuItem].compactMap(\.self))
        }
    }

}

/// A tag's works, loaded natively from an AO3 `/tags/<name>/works` URL (e.g. a tag
/// link tapped in a work's preface). Reuses the search result row, explicit paging, and
/// first-load skeleton, and filters through AO3 exactly as `FandomWorksView` does.
///
/// **This screen used to filter the fetched page in memory**, which is why its
/// panel offered only a third of the controls: you cannot sort 20 works out of
/// 142,000, and a blurb does not say whether a work is a crossover. Worse, the
/// header and paging footer went on reporting AO3's *unfiltered* totals while the list
/// showed the survivors — "142,362 works, page 1 of 5,000" above three cards.
///
/// AO3 honours every `work_search[...]` parameter on a tag listing (23 of 23
/// measured, `docs/reports/filter-parity-2026-08-07.md`), so the filters are sent
/// with the request instead. The counts are AO3's answer to the actual question,
/// the full panel applies, and sorting works across the whole tag.
struct TagWorksView: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    let request: AO3TagWorksRequest
    /// Optional anonymous page-1 payload fetched by queue-source counts, reused
    /// once on initial load when signed out so Find More makes no second request.
    var preloadedPage: AO3SearchPage?
    var initialOrigin: ReadingQueueMembershipOrigin?
    var onPageOneLoaded: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    #endif
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var savedWorks: [SavedWork]
    @Query(sort: \FollowedTag.followedAt) private var followedTags: [FollowedTag]
    @State private var results: [AO3WorkSummary] = []
    @State private var feedTagID: Int?
    @State private var showingFollowSheet = false
    @State private var ranking = SearchRankingSession()
    @State private var rankTop100 = RankTop100Controller()
    @State private var rankTop100Pages: [Int: AO3SearchPage] = [:]
    @State private var showsRankedResults = false
    @State private var libraryIndex = WorkIdentityIndex([])
    @State private var currentPage = 1
    @State private var requestedPage: Int?
    @State private var failedPage: Int?
    @State private var totalPages = 1
    @State private var lastAppendError: String?
    /// AO3's own result-count heading for these results, when it sent one.
    @State private var resultSummary: AO3ResultSummary?
    /// The sidebar's most-used tags for these results, for the Insights row.
    @State private var facets = AO3SearchFacets()
    @State private var phase: Phase = .loading
    /// Each load takes the next number; only the newest may write to the screen. A sort
    /// change or a pull to refresh while a page was on its way used to leave whichever
    /// answer came last, which could be the other query's works (audit A19-4; Search's
    /// `loadToken` is the same guard).
    @State private var loadToken = 0
    @State private var expandAll = false
    @AppStorage(WorkListKeys.tagWorksShowSummaries) private var showSummaries = true
    @State private var filters = Self.baseline
    @State private var showingFilters = false
    /// The filters the results on screen were asked for. The panel edits `filters` itself, so
    /// closing it without Apply left edits that the next page or a refresh then sent to AO3:
    /// page 7 of a filter nobody applied (audit A20-3).
    @State private var loadedFilters: AO3SearchFilters?
    @State private var bulkSelection = RemoteWorkSelectionController()
    @State private var didConsumePreloaded = false
    @State private var didNotifyPageOneLoaded = false

    private enum Phase: Equatable { case loading, loaded, failed(String) }

    /// Date Updated, not the app-wide `.relevance` default — same reasoning as
    /// `FandomWorksView.baseline(for:)`: a tag listing has no relevance ordering
    /// and sorts by `revised_at` unless told otherwise, so seeding it means the
    /// panel names the order actually in effect.
    private static var baseline: AO3SearchFilters {
        var filters = AO3SearchFilters()
        filters.sort = .dateUpdated
        filters.sortDirection = AO3SearchFilters.Sort.dateUpdated.naturalDirection
        return filters
    }

    /// Anything set beyond the baseline. Not `hasActiveFilters`, which counts the
    /// seeded sort and would leave the filter button lit on an untouched screen.
    private var hasExtraFilters: Bool {
        filters != Self.baseline
    }

    var body: some View {
        Group {
            if phase == .loading, results.isEmpty {
                AO3WorkRowSkeletonList(count: 6)
            } else {
                List {
                    // The total describes the whole list, not one loaded page.
                    if let heroSummary {
                        Section {
                            // Spec 1k, as the Search tab draws it: the page head
                            // with its figure strip and sort, not the old card.
                            SearchResultsHero(
                                summary: heroSummary,
                                filterLabels: filters.summaryLabels(),
                                subjectField: heroSummary.subjectField(inAnyOf: results),
                                onEditFilters: { showingFilters = true },
                                presentation: .subjectPage,
                                sortSelection: sortSelection,
                                sortOptions: AO3SearchFilters.Sort.allCases.filter { $0 != .relevance },
                                appliedWayToFind: SearchWaysToFind.applied(in: filters),
                                onToggleWayToFind: toggleWayToFind,
                                query: nil,
                                rankedResultCount: showsRankedResults ? results.count : nil,
                                followTagLabel: canFollowTag
                                    ? (followedTag != nil ? "Following" : "Follow")
                                    : nil,
                                isFollowingTag: followedTag != nil,
                                onFollowTag: canFollowTag ? { showingFollowSheet = true } : nil
                            )
                            .pageBodyRow(top: 8, gutter: 0)
                        }
                    }
                    if !facets.isEmpty {
                        Section {
                            InsightsRow(facets: facets, palette: resultsPalette, onSelect: addInsightFilter)
                                .pageBodyRow(top: 8, gutter: 0)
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
                        ForEach(partition.ranked) { entry in
                            SelectableAO3WorkRow(
                                work: entry.work,
                                expandAll: expandAll,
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
                                isSelected: bulkSelection.isSelecting
                                    && bulkSelection.selection.contains(entry.id),
                                chrome: .plain
                            )
                        }
                    }
                    if !partition.unranked.isEmpty {
                        Section {
                            ForEach(partition.unranked) { entry in
                                SelectableAO3WorkRow(
                                    work: entry.work,
                                    expandAll: expandAll,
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
                                    isSelected: bulkSelection.isSelecting
                                        && bulkSelection.selection.contains(entry.id),
                                    chrome: .plain
                                )
                            }
                        } header: {
                            NotRankedSectionHeader(count: partition.unranked.count)
                                .listRowInsets(EdgeInsets())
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
                .cardList()
                .refreshable {
                    didConsumePreloaded = true
                    await AO3Client.shared.invalidateCachedResponses()
                    await load(page: 1)
                }
                .overlay { statusOverlay }
            }
        }
        .subjectScreenWash(palette: resultsPalette, role: .subjectWash)
        .subjectOwnHeadingChrome(
            title: request.title,
            overrideInlineTitle: bulkSelection.isSelecting
                ? WorkSelectionTitle.text(selectedCount: bulkSelection.selected(in: results).count)
                : (heroSummary == nil ? request.title : nil),
            isActive: !(phase == .loading && results.isEmpty)
        )
        .screenTint(resultsPalette)
            .toolbar { toolbarContent }
            .onChange(of: showingFilters) { _, showing in
                // Closed without Apply: the edits are dropped.
                if !showing, let loaded = loadedFilters, filters != loaded { filters = loaded }
            }
            .filterPanelPresentation(isPresented: $showingFilters, detents: [.medium, .large]) {
                AO3FilterPanel(
                    filters: $filters,
                    allowsRelevanceSort: false,
                    canReset: hasExtraFilters,
                    onApply: applyFilters,
                    onReset: resetFilters,
                    ranking: $ranking.settings,
                    totalWorks: resultSummary?.total ?? (results.isEmpty ? nil : results.count)
                )
                .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .remoteWorkSelectionChrome(bulkSelection, showsBottomAccessory: showPagination) {
                paginationBar.padding(.horizontal, SubjectMetrics.gutter)
            }
            .environment(\.queueMembershipOrigin, bulkSelection.origin)
            .onAppear {
                if bulkSelection.origin == nil {
                    bulkSelection.origin = initialOrigin ?? ReadingQueueMembershipOrigin(
                        kind: .search,
                        searchID: nil,
                        label: request.title,
                        importSourceHint: .browse
                    )
                }
            }
            .task { await load(page: 1) }
            .task { await rankTop100.refreshAvailability() }
            .onChange(of: savedWorks.map(\.id), initial: true) { _, _ in
                libraryIndex = WorkIdentityIndex(savedWorks)
            }
            .onDisappear { rankTop100.cancel() }
            .onChange(of: router.selection) { oldSelection, newSelection in
                if oldSelection != newSelection { rankTop100.cancel() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { rankTop100.cancel() }
            }
            .onChange(of: auth.sessionGeneration) { _, _ in
                rankTop100.cancel()
                rankTop100Pages = [:]
                showsRankedResults = false
            }
            .sheet(isPresented: $showingFollowSheet) {
                if let resolvedID = feedTagID ?? followedTag?.ao3TagID {
                    FollowTagSheet(
                        ao3TagID: resolvedID,
                        tagName: heroSummary?.subject ?? request.title,
                        tagCategoryRaw: inferredTagCategory,
                        tagURLString: request.url.absoluteString,
                        existingTag: followedTag
                    )
                }
            }
    }

    private var followedTag: FollowedTag? {
        guard let id = feedTagID else { return nil }
        return followedTags.first { $0.ao3TagID == id }
    }

    private var canFollowTag: Bool {
        feedTagID != nil || followedTag != nil
    }

    private var inferredTagCategory: String? {
        let title = (heroSummary?.subject ?? request.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title == "F/F" { return "Category" }
        switch heroSummary?.subjectField(inAnyOf: results) {
        case .fandom: return "Fandom"
        case .character: return "Character"
        case .relationship: return "Relationship"
        case .warning, .freeform, nil: return nil
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if bulkSelection.isSelecting {
            RemoteWorkSelectionToolbar(controller: bulkSelection, selectable: { results }) {
                bulkSelection.selected(in: results)
            }
        } else if (!results.isEmpty || canFollowTag || hasExtraFilters) && (phase == .loaded || phase == .loading) {
            let followItem: AnyView? = canFollowTag ? AnyView(
                ToolbarIconButton(
                    title: followedTag != nil ? "Following Tag" : "Follow Tag",
                    systemImage: followedTag != nil ? "bell.fill" : "bell",
                    tint: followedTag != nil ? themeManager.effectiveTint : nil,
                    help: followedTag != nil ? "Edit followed tag settings" : "Follow this tag on AO3"
                ) {
                    showingFollowSheet = true
                }
            ) : nil
            let filterItem: AnyView? = (!results.isEmpty || hasExtraFilters) ? AnyView(
                FilterButton(filtersActive: hasExtraFilters,
                             showingFilters: $showingFilters,
                             onClearFilters: resetFilters,
                             badgeCount: SearchFilterBadge.count(forTagWorks: filters))
            ) : nil
            let menuItem: AnyView? = !results.isEmpty ? AnyView(
                WorkListMoreMenu {
                    if hideMature {
                        MatureRevealToggle()
                    }
                    if canFollowTag {
                        Button { showingFollowSheet = true } label: {
                            Label(
                                followedTag != nil ? "Follow Settings…" : "Follow Tag…",
                                systemImage: followedTag != nil ? "bell.fill" : "bell"
                            )
                        }
                    }
                    Button { bulkSelection.isSelecting = true } label: {
                        Label("Select", systemImage: "checklist")
                    }
                    ShowSummariesMenuItem(isOn: $showSummaries)
                    ExpandAllMenuItem(expandAll: $expandAll)
                    RankTop100MenuItems(
                        controller: rankTop100,
                        totalPages: totalPages,
                        isPageLoading: phase == .loading,
                        start: startRankTop100
                    )
                }
            ) : nil
            ActionToolbar(items: [followItem, filterItem, menuItem].compactMap(\.self))
        }
    }

    private func retryFailedPage() {
        let page = failedPage ?? (currentPage + 1)
        guard phase != .loading, page <= totalPages else { return }
        lastAppendError = nil
        Task { await load(page: page) }
    }

    /// A tapped Insights chip: the same include filter the Filters sheet would set.
    private func addInsightFilter(_ entry: AO3FacetEntry, _ kind: AO3SearchFacets.Kind) {
        guard phase != .loading else { return }
        let updated = filters.including(entry, as: kind)
        guard updated != filters else { return }
        filters = updated
        bulkSelection.selection.removeAll()
        reload()
    }

    private func loadPage(_ page: Int) {
        guard phase != .loading, page >= 1, page <= totalPages, page != currentPage else { return }
        bulkSelection.selection.removeAll()
        lastAppendError = nil
        Task { await load(page: page) }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch phase {
        case .loaded where results.isEmpty && hasExtraFilters:
            // Over-filtered to nothing. AO3 searched the whole tag and found none,
            // so this is the real answer rather than "none on this page".
            ContentUnavailableView {
                Label("No matching works", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No works with this tag match your filters.")
            } actions: {
                Button("Clear Filters", action: resetFilters)
            }
        case .loaded where results.isEmpty:
            ContentUnavailableView(
                "No works found",
                systemImage: "tag",
                description: Text("AO3 has no works for this tag right now.")
            )
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't load works", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await load(page: currentPage) } }
            }
        default:
            EmptyView()
        }
    }

    /// A `/tags/<t>/works` heading already names its tag and its range, so
    /// `completing` normally changes nothing here — it matters when this request
    /// resolves to a URL whose heading is a bare count.
    private var heroSummary: AO3ResultSummary? {
        resultSummary?.completing(
            subject: request.title,
            page: currentPage,
            onPageCount: min(results.count, AO3ResultSummary.worksPerPage)
        )
    }

    /// The subject's colour, as Search derives it for its own results.
    private var resultsPalette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: CoverArt.hue(for: heroSummary?.subject ?? request.title))
    }

    private var showPagination: Bool {
        totalPages > 1 && !results.isEmpty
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

    /// The hero's sort menu applies at once and starts again from page 1, like
    /// the Search tab's; the filter panel keeps its own Apply.
    private var sortSelection: Binding<AO3SearchFilters.Sort> {
        Binding(
            get: { filters.sort },
            set: { sort in
                guard filters.sort != sort else { return }
                filters.sort = sort
                filters.sortDirection = sort.naturalDirection
                bulkSelection.selection.removeAll()
                reload()
            }
        )
    }

    /// Apply the chosen filters and close the panel. Back to page 1: page 7 of the
    /// old result set is not page 7 of the new one, and AO3 would answer a page
    /// number past the filtered end with nothing at all.
    private func applyFilters() {
        showingFilters = false
        reload()
    }

    /// Ways to Find from the sort menu; off puts back this listing's own order.
    private func toggleWayToFind(_ preset: SearchWaysToFind) {
        SearchWaysToFind.toggle(preset, in: &filters, defaultSort: .dateUpdated)
        reload()
    }

    /// Back to the tag's own listing, keeping the panel open.
    private func resetFilters() {
        guard hasExtraFilters else { return }
        filters = Self.baseline
        reload()
    }

    private func reload() {
        rankTop100.cancel()
        rankTop100Pages = [:]
        showsRankedResults = false
        loadedFilters = filters
        lastAppendError = nil
        phase = .loading
        results = []
        currentPage = 1
        totalPages = 1
        resultSummary = nil
        bulkSelection.selection.removeAll()
        Task { await load(page: 1) }
    }

    private func load(page: Int) async {
        rankTop100.cancel()
        let cacheScope = rankTop100Scope
        let authenticatedRequest = auth.authenticatedRequest()
        phase = .loading
        failedPage = nil
        requestedPage = page
        if loadedFilters == nil { loadedFilters = filters }
        loadToken += 1
        let token = loadToken
        do {
            let result: AO3SearchPage
            if page == 1, !didConsumePreloaded, filters == Self.baseline,
               let cached = QueueSourceChecks.cachedPageForFindMore(preloadedPage, isSignedOut: auth.status == .signedOut) {
                didConsumePreloaded = true
                result = cached
            } else {
                didConsumePreloaded = true
                result = try await AO3RequestCoordinator.shared.withSlot {
                    try await AO3Client.shared.worksPage(
                        at: request.url, filters: filters, page: page, request: authenticatedRequest
                    )
                }
            }
            guard token == loadToken else { return }
            if let learnedAlias = result.learnedTagAlias {
                TagAliasStore.upsert(learnedAlias, in: modelContext)
            }
            let newWorks = ranking.noting(result.works)
            results = newWorks
            showsRankedResults = false
            rankTop100Pages[result.currentPage] = result
            currentPage = result.currentPage
            totalPages = AO3ResultListPaging.clampedTotalPages(result.totalPages)
            resultSummary = result.summary
            facets = result.facets
            if let id = result.feedTagID {
                feedTagID = id
            }
            requestedPage = nil
            failedPage = nil
            lastAppendError = nil
            let source = RankTop100URLSource.tag(request.url, filters: filters)
            if let url = source.url(page: result.currentPage) {
                await RankTop100Store.shared.remember(
                    result,
                    for: RankTop100PageRequest(
                        page: result.currentPage,
                        url: url,
                        scope: cacheScope
                    ),
                    at: Date()
                )
            }
            phase = .loaded
            if page == 1, filters == Self.baseline, !didNotifyPageOneLoaded {
                didNotifyPageOneLoaded = true
                onPageOneLoaded?()
            }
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

    private var rankTop100Scope: String {
        auth.isLoggedIn ? "auth:\(auth.sessionGeneration)" : "anonymous"
    }

    private func startRankTop100() {
        let source = RankTop100URLSource.tag(request.url, filters: loadedFilters ?? filters)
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
}
