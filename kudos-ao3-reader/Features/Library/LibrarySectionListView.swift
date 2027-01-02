import OSLog
import SwiftData
import SwiftUI

/// The full, vertically scrolling list behind a Library section's `>` chevron.
/// Mirrors `HomeSectionListView`, adding the Library's per-row swipe actions.
/// Saved for Later contains only the permanent local queue. AO3 Marked for Later
/// lives in Account. Local rows open the reader or select the detail pane on Duo.
struct LibrarySectionListView: View {
    let kind: LibrarySectionKind

    @Environment(\.modelContext) private var context
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @Environment(AO3AuthService.self) private var auth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppRouter.self) private var router
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accentFill) private var accentFill
    @Environment(\.accentInk) private var accentInk
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    /// Persisted per section, matching WorkCarouselSection's collapse-state convention.
    /// Where the reader came from, drawn as the header's kicker.
    ///
    /// 1c: "Reading Now in Library and on Home are two entry points to the same
    /// destination" — one screen, reached twice — and 1ad draws that screen under
    /// a HOME kicker. Hardcoding "Library" made a Home chevron land on a page
    /// announcing a tab the reader had not opened.
    let originKicker: String
    /// History only: show Week, without changing the saved scope, until one is picked.
    @State private var opensOnWeek: Bool
    @AppStorage(InsightsOptions.Keys.hideReadingTime) private var hideReadingTime = false

    /// List or Grid, per shelf. History keeps its timeline and does not read this.
    @AppStorage private var arrangement: WorkListArrangement

    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @State private var pendingDelete: PendingLibraryDelete?
    /// A History or queue-only row waiting on its Remove ask (pass2-9): taking a
    /// work off a list asks first everywhere else, so it asks here too.
    @State private var pendingRemoval: PendingLibraryRemoval?
    /// Tracks the in-flight refresh so it can be cancelled if the user switches tabs
    /// (see `cancelRefreshOnTabChange`) — this section can list a large number of works.
    @State private var refreshTask: Task<Void, Never>?
    /// Filters scoped to this one section — applied live to the works already on the
    /// page, not the app-wide Library filter.
    @State private var filters = LibraryFilters()
    @State private var showingFilters = false
    @State private var isSelecting: Bool
    @State private var selection: Set<UUID>
    @State private var previewedWorkID: UUID?
    /// This visit to the page, for its cards' zoom. See `WorkZoomShelf`.
    @State private var zoomPage = UUID()
    /// Spec 1aj/1ak/1bc/1bd's Works / Authors / Fandoms / Tags strip, and the order
    /// its three aggregate scopes are ranked by. Favorites only.
    @AppStorage("library.favorites.scope") private var favoriteScope: FavoriteScope = .works
    @AppStorage("library.favorites.order") private var favoriteOrder: ReadingAffinities.Order = .recent
    /// 1aj's quick-filter rail over the Works scope. Single-select with All as the
    /// default, which is how the artboard draws it — All carries the solid accent
    /// and the other three are plain pills.
    @AppStorage("library.favorites.quickFilter") private var favoriteQuickFilter: FavoriteQuickFilter = .all
    @State private var search = ""
    /// 1ak's Authors-only rail. It is separate from the Works rail because an
    /// author needs a fetched newest-work answer while a saved work does not.
    @AppStorage("library.favorites.authorQuickFilter")
    private var favoriteAuthorQuickFilter: FavoriteAuthorQuickFilter = .all
    /// 1bd's Tags rail: All, or only tags with unread works in the library.
    @AppStorage("library.favorites.tagsUnreadOnly") private var tagsUnreadOnly = false
    /// `nil` until a batch settles, so "not asked yet" stays tellable from "asked,
    /// and some author never answered" — the rail draws a different chip for each.
    @State private var authorNewestWorkComplete: Bool?

    /// Finishing sessions only — the reread signal, and the whole reason this is a
    /// predicated `@Query` rather than a `ReadingLogService.summaries(in:)` call.
    /// A work is a reread when it has been *finished* more than once, so sessions
    /// that ended without finishing cannot affect the answer and are not loaded.
    ///
    /// `visibleItems` is read many times per render, so a fetch inside it would run
    /// many times per frame; a `@Query` is resolved once by SwiftUI and reused, and
    /// this one is a small slice of the log rather than all of it.
    @Query private var finishingSessions: [ReadingSession]

    #if DEBUG
    @MainActor static var onBodyEvaluationForTests: (() -> Void)?
    #endif

    /// Seeded from the dashboard's own selection so tapping a carousel's "see all"
    /// chevron mid-selection doesn't strand the works you'd already picked — without
    /// this, the expanded list always opened with a fresh, empty selection.
    init(
        kind: LibrarySectionKind,
        originKicker: String = "Library",
        initialSelecting: Bool = false,
        initialSelection: Set<UUID> = [],
        initialFilters: LibraryFilters = LibraryFilters(),
        opensOnWeek: Bool = false
    ) {
        self.kind = kind
        self.originKicker = originKicker
        _opensOnWeek = State(initialValue: opensOnWeek)
        let needsFinishingSessions = kind == .favorites
        _finishingSessions = Query(filter: #Predicate<ReadingSession> {
            needsFinishingSessions && $0.didFinish
        })
        // History is its own rows. Resolving it would write a key the page never draws.
        let resolved: WorkListArrangement = kind == .history
            ? .list
            : WorkListLayoutMigration.resolve(
                arrangementKey: WorkListKeys.libraryShelfArrangement(kind.rawValue),
                legacyDisplayModeKey: WorkListKeys.libraryShelfDisplayMode(kind.rawValue)
            )
        _arrangement = AppStorage(
            wrappedValue: resolved,
            WorkListKeys.libraryShelfArrangement(kind.rawValue)
        )
        _filters = State(initialValue: initialFilters)
        _isSelecting = State(initialValue: initialSelecting)
        _selection = State(initialValue: initialSelection)
    }

    private func passesPrivacy(_ work: SavedWork) -> Bool {
        !gate.isHidden(work, enabled: hideMature, mode: matureMode)
    }

    /// This section's works (before the filter panel narrows them further).
    private var items: [SavedWork] {
        kind.works(from: works, visible: passesPrivacy)
    }

    /// How many times each work has been *finished* — what 1aj's Rereads chip
    /// filters on.
    ///
    /// Counted from `finishingSessions` rather than read from `WorkReadingSummary`,
    /// because that is built by fetching the whole session table. The footer's own
    /// reread count comes from the summary, which it needs anyway for the duration.
    private var finishCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for session in finishingSessions {
            counts[session.workID, default: 0] += 1
        }
        return counts
    }

    private var isFoldWorkList: Bool {
        LibraryFoldLayout.isFoldWorkList(
            duoLayout: duoLayout,
            rightToLeft: layoutDirection == .rightToLeft,
            kind: kind,
            arrangement: arrangement
        )
    }

    private var usesFoldDetail: Bool {
        LibraryFoldLayout.showsDetail(
            inFoldWorkList: isFoldWorkList,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
            showingFilters: showingFilters
        )
    }

    private var usesFoldWorkListSurface: Bool {
        #if os(iOS)
        isFoldWorkList && !showsAffinityList
        #else
        false
        #endif
    }

    private func isConcealed(_ work: SavedWork) -> Bool {
        !LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    private func toggleSelection(_ work: SavedWork) {
        // A covered row asks to be revealed before it can be picked.
        guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else {
            gate.reveal(work)
            return
        }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }

    private func exitSelectMode() {
        isSelecting = false
        selection = []
    }

    private func toggleSelectAll(selectableItems: [SavedWork], allSelected: Bool) {
        selection = allSelected ? [] : Set(selectableItems.map(\.id))
    }

    /// Select mode chrome contract (FID53 / Board 09): no bottom bar, actions live in top-bar menu.
    static let usesBottomBarInSelectMode = false

    var body: some View {
        let snapshot = makeBodySnapshot()
        content(snapshot)
            .background((themeManager.appTheme.appBaseBackground ?? Color.clear).ignoresSafeArea())
            .navigationTitle(
                isSelecting ? WorkSelectionTitle.text(selectedCount: snapshot.selectedWorks.count) : kind.title
            )
            .onChange(of: snapshot.selectableItems.map(\.id), initial: true) { _, ids in
                selection.formIntersection(ids)
            }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            #if os(iOS)
            .modifier(LocalSelectModeActions(
                isSelecting: isSelecting,
                selectedWorks: snapshot.selectedWorks,
                allSelected: snapshot.allVisibleSelected,
                canSelect: !snapshot.selectableItems.isEmpty,
                tint: themeManager.effectiveTint,
                onSelectAll: {
                    toggleSelectAll(
                        selectableItems: snapshot.selectableItems,
                        allSelected: snapshot.allVisibleSelected
                    )
                },
                onExit: exitSelectMode
            ))
            #endif
            .navigationBarBackButtonHidden(isSelecting)
            .toolbar {
                if isSelecting {
                    #if !os(iOS)
                    // The wash empties the navigation title, so the count takes the
                    // principal slot instead (1af). iOS puts the count in the
                    // navigation title, including the size cap this item keeps.
                    ToolbarItem(placement: .principal) {
                        Text(WorkSelectionTitle.text(selectedCount: snapshot.selectedWorks.count))
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .contentTransition(.numericText())
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            exitSelectMode()
                        }
                        .fontWeight(.semibold)
                        .buttonStyle(.accentProminent)
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        SelectAllButton(allSelected: snapshot.allVisibleSelected) {
                            toggleSelectAll(
                                selectableItems: snapshot.selectableItems,
                                allSelected: snapshot.allVisibleSelected
                            )
                        }
                            .disabled(snapshot.selectableItems.isEmpty)
                        WorkBulkActionBar(
                            selectedWorks: snapshot.selectedWorks,
                            onDeleted: exitSelectMode,
                            onDone: exitSelectMode
                        )
                    }
                    #endif
                } else if !showsListActionsInHeader(snapshot),
                          snapshot.hasAnyContent || hideMature || kind == .history {
                    // An empty fold list still needs the toolbar's Reveal All action,
                    // and an empty History the way to Reading Insights.
                    ActionToolbar(items: [
                        snapshot.hasAnyContent ? AnyView(sectionFilterButton(snapshot)) : nil,
                        AnyView(WorkListMoreMenu { sectionListMenuItems(hasAnyContent: snapshot.hasAnyContent) })
                    ].compactMap { $0 })
                }
            }
        #if os(iOS)
            // Select mode hides the floating tab/search glass, matching LibraryView's dashboard.
            .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        #endif
            #if DEBUG
            .task {
                try? await Task.sleep(for: .seconds(1))
                if DebugLaunchRoute.opensFilters { showingFilters = true }
                if DebugLaunchRoute.takeSheet("libselect") {
                    for work in makeBodySnapshot(recordEvaluation: false).selectableItems.prefix(2) {
                        selection.insert(work.id)
                    }
                    if !selection.isEmpty { isSelecting = true }
                }
            }
            #endif
            .pruneCoveredLibraryFacets($filters) { items }
            .filterPanelPresentation(isPresented: $showingFilters) {
                LibraryFilterPanel(
                    filters: $filters, works: snapshot.items, userTagNames: allTags.map(\.name)
                )
                    #if os(iOS)
                    .modifier(ScopeSurfaceAccent())
                    #endif
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
            .librarySearch($search, noMatches: searchFoundNothing(snapshot))
    }

    @ViewBuilder
    private func content(_ snapshot: BodySnapshot) -> some View {
        #if os(iOS)
        if usesFoldWorkListSurface {
            foldDetailLayout(snapshot)
        } else {
            singleSurface(snapshot)
        }
        #else
        singleSurface(snapshot)
        #endif
    }

    @ViewBuilder
    private func singleSurface(_ snapshot: BodySnapshot) -> some View {
        if showsAffinityList {
            // Ahead of the empty-shelf branch on purpose: a reader with no starred
            // works still has authors and tags behind what they have read, and
            // `hasAnyContent` only knows about starred works.
            affinityList
        } else if kind.isPlaceholder || !snapshot.hasAnyContent {
            // The section genuinely has no works (independent of any filter).
            emptySection
        } else {
            Group {
                if kind == .history, !snapshot.visibleItems.isEmpty {
                    historyTimeline(snapshot)
                } else if kind != .history, arrangement == .grid {
                    compactGrid(snapshot)
                } else if LibraryUprightDuoLayout.usesTwoColumnWorkList(
                    duoLayout: duoLayout,
                    accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                    kind: kind,
                    arrangement: arrangement
                ) {
                    uprightTwoColumnList(snapshot)
                } else {
                    detailedList(snapshot)
                }
            }
            .refreshable { await refreshSectionList(snapshot.visibleItems) }
            .cancelRefreshOnTabChange($refreshTask)
        }
    }

    private var emptySection: some View {
        ContentUnavailableView {
            Label(kind.title, systemImage: kind.emptyIcon)
        } description: {
            Text(kind.emptyMessage)
        }
    }

    #if os(iOS)
    private func foldDetailLayout(_ snapshot: BodySnapshot) -> some View {
        GeometryReader { proxy in
            let regions = AdaptiveContentRegions(viewport: proxy)
            let viewport = regions.viewport
            let panes = foldListPanes(in: regions, globalMinX: proxy.frame(in: .global).minX)
            let showsDetail = panes.count == 2
            let works = snapshot.visibleItems
            let work = showsDetail ? (works.first { $0.id == previewedWorkID } ?? works.first) : nil

            // Keep the leading List mounted as the inspector opens and closes.
            DashboardRegionRow(panes: panes, width: viewport.width, fillsHeight: true) {
                Group {
                    if snapshot.hasAnyContent {
                        detailedList(snapshot, detailID: work?.id)
                            .refreshable { await refreshSectionList(works) }
                            .cancelRefreshOnTabChange($refreshTask)
                    } else {
                        emptySection
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(1)

                if showsDetail {
                    detailPane(for: work)
                        .disabled(isSelecting)
                        .accessibilityHidden(isSelecting)
                        .clipped()
                        .accessibilityElement(children: .contain)
                        .accessibilitySortPriority(0)
                }
            }
            .frame(width: viewport.width, height: viewport.height)
            .position(x: viewport.midX, y: viewport.midY)
            .onChange(of: work?.id, initial: true) { _, id in
                if showsDetail { previewedWorkID = id }
            }
        }
    }

    private func foldListPanes(in regions: AdaptiveContentRegions, globalMinX: CGFloat) -> [CGRect] {
        let viewport = regions.viewport
        let viewportMinX = globalMinX + viewport.minX
        let rightToLeft = layoutDirection == .rightToLeft
        let activeDivision = regions.divisionFrames.first { $0.height > $0.width }?
            .offsetBy(dx: -viewport.minX, dy: 0)
        if let panes = duoLayout.foldPanes(
            viewportWidth: viewport.width,
            viewportMinX: viewportMinX,
            viewportHeight: viewport.height,
            activeDivision: activeDivision
        ) {
            let ordered = panes.ordered(rightToLeft: rightToLeft)
            return usesFoldDetail ? [ordered.leading, ordered.trailing] : [ordered.leading]
        }
        let clearance = duoLayout.singlePaneTrailingFoldClearance(
            viewportWidth: viewport.width,
            viewportMinX: viewportMinX,
            rightToLeft: rightToLeft,
            activeDivision: activeDivision
        )
        return [CGRect(x: rightToLeft ? clearance : 0, y: 0,
                       width: viewport.width - clearance, height: viewport.height)]
    }

    @ViewBuilder
    private func detailPane(for work: SavedWork?) -> some View {
        if let work {
            if isConcealed(work) {
                Image(systemName: "book.closed")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .concealedForPrivacy(true) { gate.reveal(work) }
            } else {
                WorkDetailView(work: work, isLibraryPane: true, showsToolbarActions: !isSelecting)
                    .id(work.id)
            }
        } else {
            ContentUnavailableView("No Work Selected", systemImage: "doc.text")
        }
    }
    #endif

    /// Library's sections span every fandom in the library, so this page is
    /// scoped to the tab rather than to one work: its wash comes from the app
    /// accent (spec 1m's rule), while each row keeps its own fandom's hue.
    private var scopePalette: SubjectPalette {
        themeManager.scopePalette
    }

    private func headerTallyLine(_ snapshot: BodySnapshot) -> String {
        LibraryShelfHeaderCopy.tallyLine(
            visibleCount: isSelecting ? snapshot.selectableItems.count : snapshot.visibleItems.count,
            totalCount: LibrarySearch.isSearching(search) ? snapshot.visibleItems.count : snapshot.items.count,
            orderDescription: kind.orderDescription,
            arrangement: arrangement,
            hasActiveFilters: snapshot.safeFilters.hasActiveFilters,
            isSelecting: isSelecting,
            selectedCount: snapshot.selectedWorks.count
        )
    }

    private func filterCollisionCard(_ snapshot: BodySnapshot) -> some View {
        LibraryFilterCollisionCard(
            sectionTitle: kind.title,
            hiddenCount: snapshot.items.count,
            filters: filterPanelSelection(safeFilters: snapshot.safeFilters),
            works: gate.worksExposingMetadata(in: snapshot.items, enabled: hideMature),
            palette: scopePalette,
            onEdit: { showingFilters = true }
        )
    }

    private func showsListActionsInHeader(_ snapshot: BodySnapshot) -> Bool {
        usesFoldWorkListSurface && snapshot.hasAnyContent && !isSelecting
    }

    private func sectionFilterButton(_ snapshot: BodySnapshot) -> some View {
        FilterButton(
            filtersActive: snapshot.safeFilters.hasActiveFilters,
            showingFilters: $showingFilters,
            filterHelp: "Filter the works in this section",
            onClearFilters: { filters = LibraryFilters() },
            badgeCount: snapshot.safeFilters.summaryLabels(includesSort: false).count,
            inactiveTint: showsListActionsInHeader(snapshot) ? accentInk : .primary
        )
    }

    @ViewBuilder
    private func sectionListMenuItems(hasAnyContent: Bool) -> some View {
        if hideMature { MatureRevealToggle() }
        if hasAnyContent {
            Button {
                isSelecting = true
            } label: {
                Label("Select", systemImage: "checklist")
            }
        }
        if kind != .history { ListGridMenuPicker(arrangement: $arrangement) }
        if kind == .history {
            NavigationLink(value: ReadingInsightsDestination()) {
                Label("Reading Insights", systemImage: "chart.bar")
            }
        }
    }

    private func foldListHeaderActions(_ snapshot: BodySnapshot) -> some View {
        HStack(spacing: 4) {
            sectionFilterButton(snapshot).minimumHitTarget()
            Menu {
                Menu("Sort by", systemImage: "arrow.up.arrow.down") {
                    LibrarySortPicker(sort: $filters.sort)
                }
                sectionListMenuItems(hasAnyContent: snapshot.hasAnyContent)
            } label: {
                Label("Sort and List Options", systemImage: "arrow.up.arrow.down")
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
            }
            .tint(accentInk)
            .minimumHitTarget()
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func subjectHeader(_ snapshot: BodySnapshot) -> some View {
        if showsListActionsInHeader(snapshot) {
            SubjectPageFact(text: headerTallyLine(snapshot)) { foldListHeaderActions(snapshot) }
        } else {
            SubjectPageFact(headerTallyLine(snapshot))
        }
    }

    private func subjectHeaderSection(_ snapshot: BodySnapshot) -> some View {
        Section {
            subjectHeader(snapshot)
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if hasFilterRailContent(snapshot) {
                filterChipRail(snapshot)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// The Reading Now pills, or an active filter's chips. With neither the
    /// rail would be an empty row: the Filter button is the way in.
    private func hasFilterRailContent(_ snapshot: BodySnapshot) -> Bool {
        kind == .readingNow || !snapshot.safeFilters.summaryLabels(includesInProgress: kind != .readingNow).isEmpty
    }

    private func filterChipRail(_ snapshot: BodySnapshot) -> some View {
        SubjectFilterRail {
            if kind == .readingNow {
                LibraryCompletionPills(
                    filters: $filters,
                    works: snapshot.items,
                    safeFilters: snapshot.safeFilters
                )
            }
            // A selected WIP pill already says "In Progress"; no second chip.
            ForEach(snapshot.safeFilters.removableFilterChips(includesInProgress: kind != .readingNow)) { chip in
                Button {
                    withAnimationUnlessReduced(.snappy, reduceMotion: reduceMotion) {
                        filters = chip.removingThisFilter
                    }
                } label: {
                    SubjectChip(
                        text: chip.text,
                        style: .tinted,
                        systemImage: chip.symbol,
                        trailingImage: "xmark",
                        palette: scopePalette
                    )
                }
                .buttonStyle(.plain)
                .minimumHitTarget(28)
                .accessibilityLabel(chip.accessibilityLabel)
            }
        }
    }

    /// 1ak's Authors rows carry a fetched newest-work line; 1bc and 1bd do not, so
    /// only the Authors scope takes the wrapper that does the fetching.
    @ViewBuilder
    private func affinityRow(_ row: ReadingAffinities.Row) -> some View {
        if favoriteScope == .authors {
            FavoriteAuthorRow(row: row, palette: scopePalette, readWorkIDs: readAO3WorkIDs)
        } else {
            FavoriteAffinityRow(row: row, palette: scopePalette, scope: favoriteScope)
        }
    }

    /// AO3 ids of works the reader has opened — 1ak's UNREAD tag is the absence of
    /// the author's newest work from this set.
    private var readAO3WorkIDs: Set<Int> {
        var ids: Set<Int> = []
        for work in works where work.hasStartedReading || work.isFinished {
            if let id = work.ao3WorkID { ids.insert(id) }
        }
        return ids
    }

    private var showsFavoriteScopes: Bool { kind == .favorites }

    /// True when an aggregate scope is showing, so the work list, its filters and
    /// its select mode all stand down — none of them mean anything over a list of
    /// tag names.
    private var showsAffinityList: Bool {
        showsFavoriteScopes && favoriteScope != .works
    }

    /// Favorites' Works scope — the only one 1aj's two chips mean anything on. The
    /// aggregate scopes are lists of names, and neither "downloaded" nor "reread"
    /// is a property a fandom has.
    private var showsFavoriteWorks: Bool {
        showsFavoriteScopes && favoriteScope == .works
    }

    private func favoriteScopeStrip(authorsReady: Bool) -> some View {
        VStack(spacing: 8) {
            SubjectSegmentedControl(
                options: FavoriteScope.allCases,
                title: \.title,
                selection: $favoriteScope
            )
            if showsAffinityList {
                SubjectSegmentedControl(
                    options: ReadingAffinities.Order.allCases,
                    title: \.title,
                    selection: $favoriteOrder
                )
            }
            if favoriteScope == .authors {
                FavoriteAuthorFilterRail(
                    selection: $favoriteAuthorQuickFilter,
                    isReady: authorsReady,
                    // A batch that settled and then went stale is not "checking" —
                    // nothing is in flight — so it draws the retry chip, whose copy
                    // is accurate: leaving the scope and returning re-fires `.task`.
                    isUnavailable: authorNewestWorkComplete != nil && !authorsReady
                )
            }
            if favoriteScope == .tags {
                // 1bd's All / Unread works. Local only — "unread" is library
                // state, and the spec's Tags page makes no AO3 call.
                SubjectPillRail(
                    options: [false, true], title: { $0 ? "Unread works" : "All" },
                    selection: $tagsUnreadOnly
                )
            }
            if showsFavoriteWorks {
                // 1aj's All / Rereads / Offline / WIP. The artboard also pins a
                // dashed **Sort** chip; not rebuilt, because `filterChipRail`'s
                // dashed chip already opens the panel that owns the sort order, and
                // a second sort control would be two ways to set one value.
                SubjectPillRail(
                    options: FavoriteQuickFilter.allCases, title: \.title,
                    selection: $favoriteQuickFilter
                )
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
    }

    /// Every work the reader may see, not just the starred ones: the spec's rows say
    /// "6 works read", which is a fact about everything read, and an Authors list
    /// restricted to starred works would mostly be empty.
    ///
    /// Covered works contribute no names or activity to these aggregates.
    private var affinitySourceWorks: [SavedWork] {
        gate.worksExposingMetadata(in: works, enabled: hideMature).filter { !$0.isQueueOnlyWork }
    }

    private var affinityRows: [ReadingAffinities.Row] {
        let source = affinitySourceWorks
        let summaries = ReadingLogService.summaries(in: context)
        switch favoriteScope {
        case .works: return []
        case .authors:
            return ReadingAffinities.authors(works: source, summaries: summaries, order: favoriteOrder)
        case .fandoms:
            return ReadingAffinities.fandoms(works: source, summaries: summaries, order: favoriteOrder)
        case .tags:
            return ReadingAffinities.tags(works: source, summaries: summaries, order: favoriteOrder)
        }
    }

    private var authorNewestWorkCacheScope: String {
        AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
    }

    /// Only registered accounts have an AO3 works page to inspect. A pseud-less
    /// local/anonymous row remains in All but cannot match "With new work".
    private func authorUsernames(in rows: [ReadingAffinities.Row]) -> [String] {
        rows.compactMap(\.username)
    }

    private func displayedAffinityRows(
        from rows: [ReadingAffinities.Row], ready: Bool
    ) -> [ReadingAffinities.Row] {
        if favoriteScope == .tags, tagsUnreadOnly {
            return rows.filter { $0.unreadInLibrary > 0 }
        }
        guard favoriteScope == .authors,
              favoriteAuthorQuickFilter == .withNewWork,
              ready
        else { return rows }
        let scope = authorNewestWorkCacheScope
        return favoriteAuthorQuickFilter.apply(
            to: rows,
            newestWorkForUsername: { AuthorNewestWorkStore.cached(username: $0, scope: scope) },
            readWorkIDs: readAO3WorkIDs
        )
    }

    private func prefetchAuthorNewestWorks(rows: [ReadingAffinities.Row]) async {
        guard favoriteScope == .authors else { return }
        let scope = authorNewestWorkCacheScope
        let usernames = authorUsernames(in: rows)
        // Back to "not asked yet" for the duration: this runs only when `.task`'s
        // id changed, i.e. the author set or the session did, so the previous
        // batch's answer no longer describes this list. Already-cached authors
        // cost no request — `newestWork` returns them without one.
        authorNewestWorkComplete = nil
        let complete = await AuthorNewestWorkStore.prefetch(
            usernames: usernames,
            auth: auth,
            isCurrent: {
                !Task.isCancelled && AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth) == scope
            }
        )
        guard !Task.isCancelled,
              AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth) == scope
        else { return }
        authorNewestWorkComplete = complete
    }

    /// The aggregate scopes as their own list. Deliberately not folded into
    /// `detailedList`: that one is built around works — swipes, selection, the
    /// filter rail — and none of it applies to a row that is a tag name.
    private var affinityList: some View {
        let allRows = affinityRows
        // One value, read by both the chip and the list in the same body pass, so
        // the rail can never describe a list the rows below it do not match.
        let authorsReady = authorNewestWorkFilterReady(for: allRows)
        let rows = displayedAffinityRows(from: allRows, ready: authorsReady)
            .filter { LibrarySearch.matches(name: $0.name, query: search) }
        return List {
            Section {
                affinityHeader(count: rows.count)
                    .listRowInsets(EdgeInsets(top: 20, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                favoriteScopeStrip(authorsReady: authorsReady)
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if rows.isEmpty {
                Section {
                    FavoriteAffinityEmptyCard(
                        scope: favoriteScope, hiddenByFilter: !allRows.isEmpty,
                        someUnchecked: favoriteScope == .authors && allRows.contains { $0.username == nil }
                    )
                        .pageBodyRow(top: 14, gutter: SubjectMetrics.gutter)
                        .opacity(LibrarySearch.isSearching(search) ? 0 : 1)
                }
            } else {
                Section {
                    SectionRuleHeader(title: favoriteScope.title, count: rows.count)
                        .pageBodyRow(top: 18, gutter: 0)
                    ForEach(rows) { row in
                        affinityRow(row)
                        .pageBodyRow(top: 8, gutter: SubjectMetrics.gutter)
                    }
                }
            }
        }
        .cardList()
        .noSearchMatches(rows.isEmpty, query: search)
        .subjectScreenWash(palette: scopePalette, role: .content)
        .task(id: authorNewestWorkPrefetchKey(for: allRows)) {
            await prefetchAuthorNewestWorks(rows: allRows)
        }
    }

    /// Tallies rows rather than works — on the Tags scope "34 works" would be a
    /// count of something not on screen.
    private func affinityHeader(count: Int) -> some View {
        SubjectPageFact(
            "\(count) \(count == 1 ? favoriteScope.singularNoun : favoriteScope.title.lowercased())"
        )
    }

    /// T-462: History is the reading timeline, which replaced the Time / State /
    /// Fandom / Flat strip. Selection, the swipes and their asks stay this page's,
    /// and works the rail cannot place on a day keep this page's own row.
    private func historyTimeline(_ snapshot: BodySnapshot) -> some View {
        ReadingHistoryTimelineList(
            works: snapshot.visibleItems,
            opensOnWeek: $opensOnWeek,
            isSelecting: isSelecting,
            selection: $selection,
            pendingDelete: $pendingDelete,
            pendingRemoval: $pendingRemoval,
            onSelect: select,
            header: { subjectHeaderSection(snapshot) },
            offTimelineRow: { work, summary in
                row(work, summary: summary).cardRow(
                    isSelected: isSelecting && selection.contains(work.id) && !isConcealed(work),
                    chrome: .plain
                )
            }
        )
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    /// The visible works as one unnamed group. History draws its timeline instead.
    private func groupedItems(_ works: [SavedWork]) -> [LibraryHistoryGrouping.Bucket] {
        works.isEmpty
            ? []
            : [LibraryHistoryGrouping.Bucket(title: kind.groupTitle, workIDs: works.map(\.id))]
    }

    /// 1ai's Abandoned rows, which the timeline gathers into their own section
    /// below the rail: greyed, with the way back to In progress.
    private func isAbandonedRow(_ work: SavedWork) -> Bool {
        kind == .history && MoveBackToInProgressButton.canMoveBack(work, gate: gate, hideMature: hideMature)
    }

    /// Shelves and History both print the full ledger. History does not draw the
    /// favorite star.
    private var showsShelfLedgerFacts: Bool { kind != .history }

    private func detailedList(_ snapshot: BodySnapshot, detailID: UUID? = nil) -> some View {
        let works = snapshot.visibleItems
        let groups = groupedItems(works)
        let summaries = showsFavoriteWorks
            ? ReadingLogService.summaries(in: context)
            : [:]
        let byID = Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return List {
            subjectHeaderSection(snapshot)

            if showsFavoriteScopes {
                Section {
                    favoriteScopeStrip(authorsReady: false)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            if !works.isEmpty {
                ForEach(groups) { group in
                    if groups.count == 1, kind != .history {
                        Section {
                            sectionRows(for: group, byID: byID, summaries: summaries, detailID: detailID)
                        }
                    } else {
                        Section {
                            sectionRows(for: group, byID: byID, summaries: summaries, detailID: detailID)
                        } header: {
                            SectionRuleHeader(title: group.title, count: group.workIDs.count)
                                .textCase(nil)
                                .listRowInsets(EdgeInsets())
                                .padding(.bottom, 10)
                        }
                    }
                }
            } else if snapshot.safeFilters.hasActiveFilters, !LibrarySearch.isSearching(search) {
                Section {
                    filterCollisionCard(snapshot)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 16, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .cardList()
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    /// Apple Books-style two-up grid — the same cover cards every carousel already
    /// uses, wrapping down the page instead of scrolling horizontally.
    ///
    /// Carries Favorites' scope control as the list does: without it, choosing
    /// Compact stranded the reader in the Works scope. History has no Compact.
    private func compactGrid(_ snapshot: BodySnapshot) -> some View {
        let items = snapshot.visibleItems
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                subjectHeader(snapshot).padding(.top, 20)
                if hasFilterRailContent(snapshot) { filterChipRail(snapshot) }
                if showsFavoriteScopes {
                    favoriteScopeStrip(authorsReady: false)
                }
                if items.isEmpty, snapshot.safeFilters.hasActiveFilters, !LibrarySearch.isSearching(search) {
                    filterCollisionCard(snapshot).padding(.horizontal, 16)
                } else {
                    let groups = groupedItems(items)
                    ForEach(groups) { group in
                        if groups.count > 1 {
                            SectionRuleHeader(title: group.title, count: group.workIDs.count)
                        }
                        workGrid(Self.works(in: group, from: items))
                    }
                }
            }
        }
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    @ViewBuilder
    private func sectionRows(
        for group: LibraryHistoryGrouping.Bucket,
        byID: [UUID: SavedWork],
        summaries: [UUID: WorkReadingSummary],
        detailID: UUID?
    ) -> some View {
        ForEach(group.workIDs, id: \.self) { id in
            if let work = byID[id] {
                let concealed = isConcealed(work)
                let isPreviewed = detailID == id && !concealed
                row(work, summary: summaries[id], showsInlineDetail: detailID != nil, isPreviewed: isPreviewed).cardRow(
                    isSelected: isSelecting ? selection.contains(id) && !concealed : isPreviewed,
                    chrome: .plain
                )
            }
        }
    }

    /// A bucket's works in list order. Buckets keep the incoming order, so
    /// filtering `items` by membership reproduces it without a re-sort.
    private static func works(in group: LibraryHistoryGrouping.Bucket, from items: [SavedWork]) -> [SavedWork] {
        let ids = Set(group.workIDs)
        return items.filter { ids.contains($0.id) }
    }

    private func gridCardFooter(for work: SavedWork) -> String? {
        guard kind == .favorites else { return nil }
        if !work.isFinished, (work.startedReadingProgress ?? 0) > 0 { return nil }
        let finishes = finishingSessions.filter { $0.workID == work.id }
        return LibraryFavouriteCardCopy.footer(
            finishCount: finishes.count,
            lastFinishedAt: finishes.map(\.endedAt).max()
        )
    }

    private func workGrid(_ works: [SavedWork]) -> some View {
        CarouselCardGrid {
            ForEach(works) { work in
                if isSelecting {
                    SensitiveWorkCoverCard(
                        work: work,
                        footer: gridCardFooter(for: work),
                        metadataStyle: kind == .downloaded ? .downloaded : .standard,
                        isSelecting: true,
                        isSelected: selection.contains(work.id) && !isConcealed(work),
                        onToggleSelection: { toggleSelection(work) }
                    )
                    .environment(\.workZoomShelf, .page(zoomPage))
                    .localWorkContextMenu(work: work, shelf: .page(zoomPage))
                } else {
                    NavigationLink(value: LocalWorkDestination.reader(work).from(.page(zoomPage))) {
                        SensitiveWorkCoverCard(
                            work: work,
                            footer: gridCardFooter(for: work),
                            metadataStyle: kind == .downloaded ? .downloaded : .standard
                        )
                    }
                    .buttonStyle(.plain)
                    .environment(\.workZoomShelf, .page(zoomPage))
                    .localWorkContextMenu(
                        work: work,
                        onSelect: { select(work) },
                        shelf: .page(zoomPage)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    /// A local work row with the Library's standard swipe actions (save / favorite /
    /// delete). Tapping opens the reader or selects the work in the paired pane. In
    /// selection mode, swipe actions give way to a plain selectable row, matching
    /// LibraryView's own selectList (swipe and selection don't mix well in one row).
    @ViewBuilder
    private func row(
        _ work: SavedWork,
        summary: WorkReadingSummary?,
        showsInlineDetail: Bool = false,
        isPreviewed: Bool = false
    ) -> some View {
        if isSelecting {
            VStack(alignment: .leading, spacing: 8) {
                SensitiveWorkRow(
                    work: work,
                    openMode: .reader,
                    isSelecting: true,
                    isSelected: selection.contains(work.id) && !isConcealed(work),
                    onToggleSelection: { toggleSelection(work) },
                    presentation: .ledger,
                    showsFavoriteStar: showsShelfLedgerFacts,
                    showsFullLedgerStats: showsShelfLedgerFacts,
                    showsSummary: false,
                    leadingSelection: true,
                    showsSeparator: false
                )
                .environment(\.ledgerKickerMuted, isAbandonedRow(work))
                factsStrip(work, summary: summary)
                WorkRowSeparator(selecting: true)
            }
        } else {
            swipeableRow(work, summary: summary, showsInlineDetail: showsInlineDetail, isPreviewed: isPreviewed)
        }
    }

    /// Per-row log facts: 1ah's full set on History — time read, reread count, what
    /// is new since the last visit — and 1aj's reread count alone on Favorites.
    ///
    /// Only when the log has something to say, on either screen: a row reading
    /// "0m · Read ×0" would be three pieces of furniture saying nothing.
    @ViewBuilder
    private func factsStrip(_ work: SavedWork, summary: WorkReadingSummary?) -> some View {
        // A blurred row exposes nothing, read time and reread count included (house rule, as Queue's footnotes).
        if let summary, summary.visitCount > 0, kind == .history || showsFavoriteWorks,
           !isConcealed(work) {
            ReadingHistoryFactsStrip(
                summary: summary,
                postedChapterCount: work.postedChapterCount,
                palette: scopePalette,
                style: kind == .history ? .history : .favorites,
                hidesTime: kind == .history && hideReadingTime
            )
            .padding(.horizontal, WorkRowMetrics.horizontalPadding)
        }
    }

    @ViewBuilder
    private func swipeableRow(
        _ work: SavedWork, summary: WorkReadingSummary?, showsInlineDetail: Bool, isPreviewed: Bool
    ) -> some View {
        let concealed = isConcealed(work)
        let content = VStack(alignment: .leading, spacing: 8) {
            SensitiveWorkRow(
                work: work,
                openMode: .reader,
                onSelect: { select(work) },
                isSelected: isPreviewed,
                presentation: .ledger,
                showsFavoriteStar: showsShelfLedgerFacts,
                showsFullLedgerStats: showsShelfLedgerFacts,
                showsSummary: false,
                showsSeparator: false,
                onOpen: showsInlineDetail ? {
                    guard !isSelecting, !router.shouldSuppressCardNavigation, !isConcealed(work) else { return }
                    previewedWorkID = work.id
                } : nil
            )
            .environment(\.ledgerKickerMuted, isAbandonedRow(work))
            factsStrip(work, summary: summary)
            if isAbandonedRow(work) {
                MoveBackToInProgressButton(work: work)
                    .padding(.horizontal, WorkRowMetrics.horizontalPadding)
            }
            WorkRowSeparator()
        }
        Group {
            if showsInlineDetail, !concealed {
                content.accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isPreviewed ? .isSelected : [])
            } else {
                content
            }
        }
        .libraryWorkSwipeActions(
            work,
            kind: kind,
            isFavoritesList: showsFavoriteWorks,
            pendingDelete: $pendingDelete,
            pendingRemoval: $pendingRemoval
        )
    }

    private func refreshSectionList(_ works: [SavedWork]) async {
        let task = Task { _ = await WorkMetadataRefresh.refresh(works, in: context, auth: auth) }
        refreshTask = task
        await task.value
    }
}

// Author-filter readiness, kept out of the struct body (SwiftLint type_body_length; T-611 crossed 900 lines).
extension LibrarySectionListView {
    private func authorNewestWorkPrefetchKey(for rows: [ReadingAffinities.Row]) -> String {
        guard favoriteScope == .authors else { return favoriteScope.rawValue }
        // Sort changes the rendered order but must not cancel and restart the same
        // author batch. `prefetch` keeps the displayed order when it does run.
        let usernames = Set(authorUsernames(in: rows).map { $0.lowercased() }).sorted()
        return authorNewestWorkCacheScope + "|" + usernames.joined(separator: "\u{001F}")
    }

    /// Both halves are load-bearing, and dropping either one breaks a different way.
    ///
    /// `authorNewestWorkComplete` is what makes the transition *visible*: the store
    /// is a plain static dictionary, so filling it cannot invalidate this view, and
    /// SwiftUI does not re-render a same-value `@State` write — deriving readiness
    /// from the cache alone left the rail stuck on "Checking new work…" for the
    /// whole of the success path.
    ///
    /// The cache scan is what keeps it *honest*: entries expire on a 30-minute TTL,
    /// and a settled batch does not un-settle when they do. Trusting the flag alone
    /// would filter against a half-expired cache and silently drop the very authors
    /// this filter exists to surface — the defect it was built to fix.
    ///
    /// ponytail: an expiry while the screen is open un-filters the list and shows
    /// the retry chip rather than re-fetching on the spot. `.task(id:)`'s key is the
    /// author set, so leaving the scope and coming back is what re-fires the batch —
    /// which is exactly what the chip's copy tells the reader to do.
    private func authorNewestWorkFilterReady(for rows: [ReadingAffinities.Row]) -> Bool {
        guard authorNewestWorkComplete == true else { return false }
        let scope = authorNewestWorkCacheScope
        return authorUsernames(in: rows).allSatisfy {
            AuthorNewestWorkStore.cached(username: $0, scope: scope) != nil
        }
    }
}

private extension LibrarySectionListView {
    func select(_ work: SavedWork) {
        guard !isConcealed(work) else { return }
        selection = [work.id]
        isSelecting = true
    }

    /// Upright Duo (`Duo-Portrait-Library`) two-column `.list` arrangement using the
    /// existing `SensitiveWorkRow` / `WorkRow`. SwiftUI `LazyVGrid` cells cannot host
    /// `.swipeActions`, so the row's `.localWorkContextMenu` carries the same actions
    /// (including queue removal for queue-only works).
    func uprightTwoColumnList(_ snapshot: BodySnapshot) -> some View {
        let items = snapshot.visibleItems
        let groups = groupedItems(items)
        let summaries = showsFavoriteWorks ? ReadingLogService.summaries(in: context) : [:]
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 0, alignment: .top),
            count: 2
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                subjectHeader(snapshot).padding(.top, 20)
                if hasFilterRailContent(snapshot) { filterChipRail(snapshot) }
                if showsFavoriteScopes {
                    favoriteScopeStrip(authorsReady: false)
                }
                if items.isEmpty, snapshot.safeFilters.hasActiveFilters, !LibrarySearch.isSearching(search) {
                    filterCollisionCard(snapshot).padding(.horizontal, 16)
                } else {
                    ForEach(groups) { group in
                        if groups.count > 1 {
                            SectionRuleHeader(title: group.title, count: group.workIDs.count)
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                            ForEach(group.workIDs, id: \.self) { id in
                                if let work = byID[id] {
                                    uprightGridRow(work, summary: summaries[id])
                                }
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    func uprightGridRow(_ work: SavedWork, summary: WorkReadingSummary?) -> some View {
        let isSelected = isSelecting && !isConcealed(work) && selection.contains(work.id)
        let queueRemoval: ScopedRemoval? = !showsFavoriteWorks && work.isQueueOnlyWork
            ? ScopedRemoval(title: "Remove from Queues") {
                pendingRemoval = PendingLibraryRemoval(work: work, fromHistory: false)
            }
            : nil
        return VStack(alignment: .leading, spacing: 8) {
            SensitiveWorkRow(
                work: work,
                openMode: .reader,
                onSelect: isSelecting ? nil : { select(work) },
                isSelecting: isSelecting,
                isSelected: isSelected,
                onToggleSelection: isSelecting ? { toggleSelection(work) } : nil,
                presentation: .ledger,
                showsFavoriteStar: showsShelfLedgerFacts,
                showsFullLedgerStats: showsShelfLedgerFacts,
                showsSummary: false,
                leadingSelection: true,
                showsSeparator: false,
                usesInlineNavigation: !isSelecting,
                scopedRemoval: queueRemoval
            )
            .environment(\.ledgerKickerMuted, isAbandonedRow(work))
            factsStrip(work, summary: summary)
            WorkRowSeparator(selecting: isSelecting)
        }
        .background(
            isSelected ? accentFill.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        )
    }
}

private extension LibrarySectionListView {
    struct BodySnapshot {
        let items: [SavedWork]
        let safeFilters: LibraryFilters
        let visibleItems: [SavedWork]
        let selectableItems: [SavedWork]
        let selectedWorks: [SavedWork]
        let allVisibleSelected: Bool

        var hasAnyContent: Bool { !items.isEmpty }
    }

    func makeBodySnapshot(recordEvaluation: Bool = true) -> BodySnapshot {
        #if DEBUG
        if recordEvaluation { Self.onBodyEvaluationForTests?() }
        #endif
        let currentItems = items
        let safeFilters = filters.keepingUncoveredWorkFacets(in: currentItems, gate: gate, hideMature: hideMature)
        let filtered = safeFilters.apply(to: currentItems, gate: gate, hideMature: hideMature)
        let visibleItems = searched(applyFavoriteChips(to: filtered))
        let selectableItems = LibraryWorkSwipePrivacy.actionableWorks(visibleItems, gate: gate, hideMature: hideMature)
        let selectedWorks = LibraryWorkSwipePrivacy.actionableWorks(
            visibleItems, selectedIDs: selection, gate: gate, hideMature: hideMature
        )
        let selectableIDs = Set(selectableItems.map(\.id))
        let allVisibleSelected = !selectableIDs.isEmpty && selectableIDs.isSubset(of: selection)
        return BodySnapshot(
            items: currentItems,
            safeFilters: safeFilters,
            visibleItems: visibleItems,
            selectableItems: selectableItems,
            selectedWorks: selectedWorks,
            allVisibleSelected: allVisibleSelected
        )
    }

    func filterPanelSelection(safeFilters: LibraryFilters) -> Binding<LibraryFilters> {
        Binding(
            get: { safeFilters },
            set: { filters = $0.keepingUncoveredWorkFacets(in: items, gate: gate, hideMature: hideMature) }
        )
    }

    /// 1aj's Rereads and Offline chips, applied after the filter panel so the two
    /// narrow together rather than one replacing the other. A named method because
    /// branching inside `visibleItems` is the shape that makes this view's type
    /// checker stop terminating.
    func applyFavoriteChips(to works: [SavedWork]) -> [SavedWork] {
        // `.all` short-circuits so `finishCounts` — a walk of every finishing
        // session — is not built on the default selection.
        guard showsFavoriteWorks, favoriteQuickFilter != .all else { return works }
        let uncovered = gate.worksExposingMetadata(in: works, enabled: hideMature)
        return favoriteQuickFilter.apply(to: uncovered, finishCounts: finishCounts)
    }
}

extension LibrarySectionListView {
    private func searched(_ works: [SavedWork]) -> [SavedWork] {
        LibrarySearch.narrow(works, to: search, gate: gate, hideMature: hideMature)
    }

    /// The page has works, and the search left none of them on it.
    private func searchFoundNothing(_ snapshot: BodySnapshot) -> Bool {
        snapshot.hasAnyContent && !showsAffinityList && snapshot.visibleItems.isEmpty
    }
}

/// Pure layout decision for Library section lists on the upright Duo (`Duo-Portrait-Library`).
nonisolated enum LibraryUprightDuoLayout {
    static let minimumTwoColumnWidth: CGFloat = 560

    static func usesTwoColumnWorkList(
        duoLayout: DuoLayoutSignal,
        accessibilitySize: Bool,
        kind: LibrarySectionKind,
        arrangement: WorkListArrangement
    ) -> Bool {
        kind != .history
            && arrangement == .list
            && duoLayout.isUprightFold
            && !accessibilitySize
            && duoLayout.width >= minimumTwoColumnWidth
    }
}

nonisolated enum LibraryFoldLayout {
    static func isFoldWorkList(
        duoLayout: DuoLayoutSignal,
        rightToLeft: Bool,
        kind: LibrarySectionKind,
        arrangement: WorkListArrangement
    ) -> Bool {
        kind != .history && kind != .collections
            && arrangement == .list && duoLayout.isFoldSplitLandscape(rightToLeft: rightToLeft)
    }

    static func showsDetail(inFoldWorkList: Bool, accessibilitySize: Bool, showingFilters: Bool) -> Bool {
        inFoldWorkList && !accessibilitySize && !showingFilters
    }
}
