import SwiftData
import SwiftUI

/// The full, vertically scrolling list behind a Home section's header ("See all").
/// Reuses the Library's privacy-aware `SensitiveWorkRow`; rows open works the same
/// way the dashboard cards do (straight into the reader).
struct HomeSectionListView: View {
    let kind: HomeSectionKind

    @Environment(\.modelContext) private var context
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    /// List or Grid, remembered per Home shelf.
    @AppStorage private var arrangement: WorkListArrangement

    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @Query(sort: \Tag.name) private var allTags: [Tag]
    /// Tracks the in-flight refresh so it can be cancelled if the user switches tabs
    /// (see `cancelRefreshOnTabChange`) — this section can list a large number of works.
    @State private var refreshTask: Task<Void, Never>?
    /// Filters scoped to this one section, applied live to the works on the page.
    @State private var filters = LibraryFilters()
    /// 1ae's All · Unread · Offline pills (Recently Updated only).
    @State private var updatePill: HomeUpdatePill = .all
    @State private var showingFilters = false
    @State private var isSelecting: Bool
    /// The shared Library swipes' asks, which carry the privacy guard (T-609).
    @State private var pendingDelete: PendingLibraryDelete?
    @State private var pendingRemoval: PendingLibraryRemoval?
    @State private var selection: Set<UUID>
    #if os(iOS)
    /// Hosted outside the select-mode menu. A sheet from inside that menu does not present.
    @State private var showingEPUBExport = false
    #endif

    /// Seeded from the dashboard's own selection so tapping a carousel's "see all"
    /// chevron mid-selection doesn't strand the works you'd already picked — without
    /// this, the expanded list always opened with a fresh, empty selection.
    init(kind: HomeSectionKind, initialSelecting: Bool = false, initialSelection: Set<UUID> = []) {
        self.kind = kind
        let resolved = WorkListLayoutMigration.resolve(
            arrangementKey: WorkListKeys.homeShelfArrangement(kind.rawValue),
            legacyDisplayModeKey: WorkListKeys.homeShelfDisplayMode(kind.rawValue)
        )
        _arrangement = AppStorage(wrappedValue: resolved, WorkListKeys.homeShelfArrangement(kind.rawValue))
        _isSelecting = State(initialValue: initialSelecting)
        _selection = State(initialValue: initialSelection)
    }

    private var privacySafeFilters: LibraryFilters {
        filters.keepingUncoveredWorkFacets(in: items, gate: gate, hideMature: hideMature)
    }

    private var filterPanelSelection: Binding<LibraryFilters> {
        $filters.keepingUncoveredWorkFacets(in: items, gate: gate, hideMature: hideMature)
    }

    private func passesPrivacy(_ work: SavedWork) -> Bool {
        !gate.isHidden(work, enabled: hideMature, mode: matureMode)
    }

    private var items: [SavedWork] {
        kind.works(from: works, visible: passesPrivacy)
    }

    /// This page is scoped to a Home section, not to one work, so its wash uses
    /// the reader's accent (Sepia keeps its warm brown), not a fandom colour.
    private var scopePalette: SubjectPalette {
        themeManager.scopePalette
    }

    /// The line under the hero: how many works, and what order they are in.
    private var headerTallyLine: String {
        if filters.hasActiveFilters || updatePill != .all, visibleItems.isEmpty, !items.isEmpty {
            let count = items.count
            return "\(count) \(count == 1 ? "work" : "works") · none match the current filters"
        }
        let workCount = visibleItems.count
        let noun = workCount == 1 ? "work" : "works"
        return "\(workCount) \(noun) · \(kind.orderDescription)"
    }

    private var filterCollisionCard: some View {
        LibraryFilterCollisionCard(
            sectionTitle: kind.title,
            hiddenCount: items.count,
            filters: filterPanelSelection,
            works: gate.worksExposingMetadata(in: items, enabled: hideMature),
            palette: scopePalette,
            onEdit: { showingFilters = true }
        )
    }

    /// This section's works after the active filters. With no filter set, the section's
    /// own ordering is kept rather than re-sorted by the filter's default sort.
    private var filteredItems: [SavedWork] {
        privacySafeFilters.apply(to: items, gate: gate, hideMature: hideMature)
    }

    /// `filteredItems` narrowed by the quick pill.
    private var visibleItems: [SavedWork] {
        let base = filteredItems
        let eligible = updatePill == .all ? base : gate.worksExposingMetadata(in: base, enabled: hideMature)
        return updatePill.apply(to: eligible)
    }

    private var selectableWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(visibleItems, gate: gate, hideMature: hideMature)
    }

    private var selectedWorks: [SavedWork] {
        selectableWorks.filter { selection.contains($0.id) }
    }

    private func allowsSelection(_ work: SavedWork) -> Bool {
        LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    private func select(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        isSelecting = true
        selection = [work.id]
    }

    private func toggleSelection(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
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

    private var allVisibleSelected: Bool {
        let ids = Set(selectableWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selection)
    }

    private func toggleSelectAll() {
        selection = allVisibleSelected ? [] : Set(selectableWorks.map(\.id))
    }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing here yet", systemImage: "books.vertical")
                } description: {
                    Text("Works you read or save will show up here.")
                } actions: {
                    Button("Browse AO3") { router.selection = .browse }
                        .buttonStyle(.kudosPrimary)
                }
            } else {
                Group {
                    if arrangement == .grid {
                        compactGrid
                    } else {
                        detailedList
                    }
                }
                .refreshable {
                    let task = Task { _ = await WorkMetadataRefresh.refresh(visibleItems, in: context, auth: auth) }
                    refreshTask = task
                    await task.value
                }
                .cancelRefreshOnTabChange($refreshTask)
            }
        }
        .background((themeManager.appTheme.appBaseBackground ?? Color.clear).ignoresSafeArea())
        .onChange(of: selectableWorks.map(\.id), initial: true) { _, ids in
            selection.formIntersection(ids)
            #if os(iOS)
            if selectedWorks.isEmpty { showingEPUBExport = false }
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: $showingEPUBExport) {
            WorkEPUBExportSheet(works: selectedWorks.filter(\.hasEPUB))
        }
        #endif
        .navigationTitle(kind.title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                if isSelecting {
                    // The wash empties the navigation title, so the count takes the
                    // principal slot instead (1af).
                    ToolbarItem(placement: .principal) {
                        Text(WorkSelectionTitle.text(selectedCount: selectedWorks.count))
                            .font(.headline)
                    }
                    #if os(iOS)
                    LocalSelectModeActions(
                        selectedWorks: selectedWorks,
                        allSelected: allVisibleSelected,
                        canSelect: !selectableWorks.isEmpty,
                        tint: themeManager.effectiveTint,
                        onSelectAll: toggleSelectAll,
                        onExit: exitSelectMode,
                        onExportEPUB: { showingEPUBExport = true }
                    )
                    #else
                    ToolbarItem(placement: .confirmationAction) {
                        SelectAllButton(allSelected: allVisibleSelected, action: toggleSelectAll)
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        WorkBulkActionBar(selectedWorks: selectedWorks, onDeleted: exitSelectMode, onDone: exitSelectMode)
                    }
                    #endif
                } else {
                    let hasMature = hideMature
                    // Gated as a whole, not just its inner pieces — an empty HStack
                    // still reserves an (empty-looking) toolbar slot when the section
                    // has no works and no mature works to reveal.
                    //
                    // Matches the pattern already established in LibraryView.swift's
                    // dashboard toolbar. WorkListMoreMenu's own gate widened to
                    // `!items.isEmpty || hasMature` (was `!items.isEmpty` alone) —
                    // Privacy now lives inside it, so it needs a home even when the
                    // section itself is empty but has mature works to reveal.
                    if !items.isEmpty || hasMature {
                        ActionToolbar(items: [
                            !items.isEmpty
                                ? AnyView(FilterButton(
                                    filtersActive: privacySafeFilters.hasActiveFilters,
                                    showingFilters: $showingFilters,
                                    filterHelp: "Filter the works in this section",
                                    onClearFilters: { filters = LibraryFilters() },
                                    badgeCount: privacySafeFilters.summaryLabels(includesSort: false).count
                                ))
                                : nil,
                            AnyView(WorkListMoreMenu {
                                if hasMature {
                                    MatureRevealToggle()
                                }
                                if !items.isEmpty {
                                    Button {
                                        isSelecting = true
                                    } label: {
                                        Label("Select", systemImage: "checklist")
                                    }
                                    ListGridMenuPicker(arrangement: $arrangement)
                                }
                            })
                        ].compactMap { $0 })
                    }
                }
            }
        #if os(iOS)
            // Select mode hides the floating tab bar, matching HomeView. This page
            // is pushed past the dashboard, which used to keep the tab bar up
            // underneath the old bulk bar.
            .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        #endif
            .pruneCoveredLibraryFacets($filters) { items }
            .filterPanelPresentation(isPresented: $showingFilters) {
                LibraryFilterPanel(
                    filters: $filters, works: items, userTagNames: allTags.map(\.name)
                )
                    #if os(iOS)
                    .modifier(ScopeSurfaceAccent())
                    #endif
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
    }

    private var detailedList: some View {
        List {
            subjectHeaderSection

            if !visibleItems.isEmpty {
                Section {
                    ForEach(visibleItems) { work in
                        SensitiveWorkRow(
                            work: work,
                            openMode: .reader,
                            onSelect: isSelecting ? nil : { select(work) },
                            isSelecting: isSelecting,
                            isSelected: allowsSelection(work) && selection.contains(work.id),
                            onToggleSelection: { toggleSelection(work) },
                            presentation: .ledger,
                            showsFavoriteStar: true,
                            showsFullLedgerStats: true,
                            showsSummary: false
                        )
                        .cardRow(
                            isSelected: isSelecting && allowsSelection(work) && selection.contains(work.id),
                            chrome: .plain
                        )
                        // The same local actions Library's rows carry, so a row means
                        // the same thing wherever it is drawn, covered rows included.
                        .libraryWorkSwipeActions(
                            work,
                            kind: .readingNow,
                            isFavoritesList: false,
                            pendingDelete: $pendingDelete,
                            pendingRemoval: $pendingRemoval
                        )
                    }
                } header: {
                    SectionRuleHeader(title: kind.groupTitle, count: visibleItems.count)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                        .padding(.bottom, 10)
                }
            } else if updatePill != .all, !filteredItems.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No \(updatePill.title.lowercased()) works", systemImage: updatePill.symbol)
                    } actions: {
                        Button("Show All") { updatePill = .all }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else if filters.hasActiveFilters {
                Section {
                    filterCollisionCard
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 16, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .cardList()
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    private var subjectHeader: some View {
        SubjectPageFact(headerTallyLine)
    }

    private var subjectHeaderSection: some View {
        Section {
            subjectHeader
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if hasFilterRailContent {
                filterChipRail
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }

    /// What is currently filtering this page, as chips, with the way to change
    /// them pinned at the trailing edge (spec 1ad, 1k).
    ///
    /// The count on the dashed chip excludes sort: sort is always set to
    /// something, so counting it would mean the button never reads as "no
    /// filters" even on a page showing everything.
    /// Counted over the works the Filter panel leaves, like `LibraryCompletionPills`.
    @ViewBuilder
    private var updatePills: some View {
        let base = filteredItems
        let uncovered = gate.worksExposingMetadata(in: base, enabled: hideMature)
        ForEach(HomeUpdatePill.allCases) { pill in
            let isSelected = updatePill == pill
            let count = pill.apply(to: pill == .all ? base : uncovered).count
            Button {
                updatePill = pill
            } label: {
                SubjectChip(
                    text: "\(pill.title) \(count.compactCount)",
                    style: .pill(isSelected: isSelected),
                    palette: scopePalette
                )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }
    }

    /// The quick pills, or an active filter's chips. With neither the rail
    /// would be an empty row: the toolbar Filter is the way in.
    private var hasFilterRailContent: Bool {
        kind == .readingNow || kind == .recentlyUpdated
            || !privacySafeFilters.summaryLabels(includesInProgress: kind != .readingNow).isEmpty
    }

    private var filterChipRail: some View {
        SubjectFilterRail {
            if kind == .readingNow {
                LibraryCompletionPills(filters: $filters, works: items, palette: scopePalette)
            } else if kind == .recentlyUpdated {
                updatePills
            }
            // A selected WIP pill already says "In Progress"; no second chip.
            ForEach(privacySafeFilters.summaryLabels(includesInProgress: kind != .readingNow), id: \.self) { label in
                SubjectChip(
                    text: label.text,
                    style: .tinted,
                    systemImage: label.symbol,
                    palette: scopePalette
                )
            }
        }
    }

    /// Apple Books-style grid — the same cover cards every carousel already uses,
    /// wrapping down the page instead of scrolling horizontally.
    private var compactGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                subjectHeader.padding(.top, 20)
                if hasFilterRailContent { filterChipRail }
                SectionRuleHeader(title: kind.groupTitle, count: visibleItems.count)
                if visibleItems.isEmpty, filters.hasActiveFilters {
                    filterCollisionCard.padding(.horizontal, 16)
                } else {
                    workGrid
                }
            }
        }
        .subjectScreenWash(palette: scopePalette, role: .content)
    }

    private var workGrid: some View {
        CarouselCardGrid {
            ForEach(visibleItems) { work in
                if isSelecting {
                    SensitiveWorkCoverCard(
                        work: work,
                        footer: updateFooter(for: work),
                        isSelecting: true,
                        isSelected: allowsSelection(work) && selection.contains(work.id),
                        onToggleSelection: { toggleSelection(work) }
                    )
                    .localWorkContextMenu(work: work)
                } else {
                    NavigationLink(value: LocalWorkDestination.reader(work)) {
                        SensitiveWorkCoverCard(work: work, footer: updateFooter(for: work))
                    }
                    .buttonStyle(.plain)
                    .localWorkContextMenu(
                        work: work,
                        onSelect: { select(work) }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
    /// 1ae's per-cover badge: "+2 CH", not "+2 new". Home's carousel keeps the
    /// longer "+N new" footer, which is what 1b draws there — the grid tile has
    /// less room and the spec abbreviates it for exactly that reason.
    ///
    /// Always at least +1: `.recentlyUpdated` filters on `hasUpdate`, which is
    /// `postedChapterCount > knownChapterCount`.
    private func updateFooter(for work: SavedWork) -> String? {
        guard kind == .recentlyUpdated else { return nil }
        return "+\(work.postedChapterCount - work.knownChapterCount) ch"
    }

}

/// Spec 1ae's quick pills. Unread is "new chapters not yet seen" (`hasUpdate`),
/// which is every work on Recently Updated — the artboard's "All 5 · Unread 5".
enum HomeUpdatePill: String, CaseIterable, Identifiable {
    case all, unread, offline

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .offline: "Offline"
        }
    }

    var symbol: String {
        switch self {
        case .all: "books.vertical"
        case .unread: "sparkles"
        case .offline: "arrow.down.circle"
        }
    }

    @MainActor
    func apply(to works: [SavedWork]) -> [SavedWork] {
        switch self {
        case .all: works
        case .unread: works.filter(\.hasUpdate)
        case .offline: works.filter { WorkReaderPreparation.hasReadableEPUB(for: $0) }
        }
    }
}
