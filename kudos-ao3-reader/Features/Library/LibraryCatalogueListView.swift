import SwiftData
import SwiftUI

/// All Works, from the Library header, or the Imported shelf. Both are ledger
/// lists (List / Grid). Imported is every saved work that did not come from AO3.
struct LibraryCatalogueDestination: Hashable {
    enum Kind: String, Hashable {
        case allWorks
        case imported
    }

    var kind: Kind
}

struct LibraryCatalogueListView: View {
    let kind: LibraryCatalogueDestination.Kind

    @Environment(\.modelContext) private var context
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @AppStorage private var arrangement: WorkListArrangement
    @State private var pendingDelete: PendingLibraryDelete?
    @State private var pendingRemoval: PendingLibraryRemoval?
    @State private var isSelecting = false
    @State private var selection = Set<UUID>()
    /// This visit to the page, for its cards' zoom. See `WorkZoomShelf`.
    @State private var zoomPage = UUID()
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @State private var search = ""
    /// The shelves' filters and sort, scoped to this visit.
    @State private var filters = LibraryFilters()
    @State private var showingFilters = false

    init(kind: LibraryCatalogueDestination.Kind) {
        self.kind = kind
        let key = kind == .allWorks
            ? WorkListKeys.allWorksArrangement
            : WorkListKeys.importedArrangement
        let resolved = WorkListLayoutMigration.resolve(
            arrangementKey: key,
            legacyDisplayModeKey: nil
        )
        _arrangement = AppStorage(wrappedValue: resolved, key)
    }

    private var title: String {
        kind == .allWorks ? "All Works" : "Imported"
    }

    /// What the page lists: the filtered, sorted and searched works.
    private var items: [SavedWork] {
        let held = pageWorks
        let safe = filters.keepingUncoveredWorkFacets(in: held, gate: gate, hideMature: hideMature)
        let filtered = safe.apply(to: held, gate: gate, hideMature: hideMature)
        return LibrarySearch.narrow(filtered, to: search, gate: gate, hideMature: hideMature)
    }

    /// Everything the page holds, before filters and search.
    private var pageWorks: [SavedWork] {
        works.filter { work in
            guard !work.isQueueOnlyWork, passesPrivacy(work) else { return false }
            if kind == .imported {
                return LibraryShelfID.isImported(origin: work.origin, isQueueOnly: false)
            }
            return true
        }
    }

    var body: some View {
        Group {
            if pageWorks.isEmpty {
                ContentUnavailableView {
                    Label(title, systemImage: kind == .imported ? "doc" : "books.vertical")
                } description: {
                    Text(kind == .imported
                        ? "Works you import, or bring in from another site, appear here."
                        : "Works you save appear here.")
                }
            } else if items.isEmpty, !LibrarySearch.isSearching(search) {
                ContentUnavailableView {
                    Label("No works match", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No works here match the current filters.")
                } actions: {
                    Button("Clear Filters") { filters = LibraryFilters() }
                }
            } else if arrangement == .grid {
                grid
            } else {
                list
            }
        }
        .onChange(of: selectableWorks.map(\.id), initial: true) { _, ids in
            selection.formIntersection(ids)
        }
        .navigationTitle(isSelecting ? WorkSelectionTitle.text(selectedCount: selectedWorks.count) : title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .confirmationAction) {
                        SelectAllButton(allSelected: allSelected, action: toggleSelectAll)
                    }
                    #if os(iOS)
                    ToolbarItemGroup(placement: .bottomBar) {
                        WorkBulkActionBar(
                            selectedWorks: selectedWorks,
                            onDeleted: exitSelectMode,
                            onDone: exitSelectMode
                        )
                    }
                    #else
                    ToolbarItemGroup(placement: .primaryAction) {
                        WorkBulkActionBar(
                            selectedWorks: selectedWorks,
                            onDeleted: exitSelectMode,
                            onDone: exitSelectMode
                        )
                    }
                    #endif
                } else {
                    ActionToolbar(items: [
                        AnyView(filterButton),
                        AnyView(WorkListMoreMenu {
                            Menu("Sort by", systemImage: "arrow.up.arrow.down") {
                                LibrarySortPicker(sort: $filters.sort)
                            }
                            ListGridMenuPicker(arrangement: $arrangement)
                        })
                    ])
                }
            }
        #if os(iOS)
            .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        #endif
            .libraryWorkRemovalConfirmations(
                pendingDelete: $pendingDelete,
                pendingRemoval: $pendingRemoval
            )
            .pruneCoveredLibraryFacets($filters) { pageWorks }
            .filterPanelPresentation(isPresented: $showingFilters) {
                LibraryFilterPanel(filters: $filters, works: pageWorks, userTagNames: allTags.map(\.name))
                    #if os(iOS)
                    .modifier(ScopeSurfaceAccent())
                    #endif
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .librarySearch($search, noMatches: !pageWorks.isEmpty && items.isEmpty)
    }

    private var filterButton: some View {
        FilterButton(
            filtersActive: filters.hasActiveFilters,
            showingFilters: $showingFilters,
            filterHelp: "Filter the works on this page",
            onClearFilters: { filters = LibraryFilters() },
            badgeCount: filters.summaryLabels(includesSort: false).count
        )
    }

    private var list: some View {
        List {
            Section {
                Text(LibraryShelfHeaderCopy.tallyLine(
                    visibleCount: items.count,
                    totalCount: LibrarySearch.isSearching(search) ? items.count : pageWorks.count,
                    orderDescription: "newest first",
                    arrangement: .list,
                    hasActiveFilters: filters.hasActiveFilters,
                    isSelecting: isSelecting,
                    selectedCount: selectedWorks.count
                ))
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            Section {
                ForEach(items) { work in
                    SensitiveWorkRow(
                        work: work,
                        openMode: .reader,
                        onSelect: nil,
                        presentation: .ledger,
                        showsFavoriteStar: true,
                        showsFullLedgerStats: true,
                        showsSummary: false,
                        scopedRemoval: removal(of: work)
                    )
                    .libraryWorkSwipeActions(
                        work,
                        kind: .downloaded,
                        isFavoritesList: false,
                        pendingDelete: $pendingDelete,
                        pendingRemoval: $pendingRemoval
                    )
                    .cardRow(isSelected: false)
                }
            }
        }
        .cardList()
        .subjectScreenWash(palette: themeManager.scopePalette, role: .content)
    }

    private func removal(of work: SavedWork) -> ScopedRemoval? {
        .libraryShelf(work, kind: .downloaded, isFavoritesList: false) { pendingRemoval = $0 }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(LibraryShelfHeaderCopy.tallyLine(
                    visibleCount: items.count,
                    totalCount: LibrarySearch.isSearching(search) ? items.count : pageWorks.count,
                    orderDescription: "newest first",
                    arrangement: .grid,
                    hasActiveFilters: filters.hasActiveFilters,
                    isSelecting: isSelecting,
                    selectedCount: selectedWorks.count
                ))
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                CarouselCardGrid {
                    ForEach(items) { work in
                        if isSelecting {
                            SensitiveWorkCoverCard(
                                work: work,
                                isSelecting: true,
                                isSelected: allowsSelection(work) && selection.contains(work.id),
                                onToggleSelection: { toggleSelection(work) }
                            )
                            .environment(\.workZoomShelf, .page(zoomPage))
                            .localWorkContextMenu(work: work, shelf: .page(zoomPage))
                        } else {
                            NavigationLink(value: LocalWorkDestination.reader(work).from(.page(zoomPage))) {
                                SensitiveWorkCoverCard(work: work)
                            }
                            .buttonStyle(.cardPress)
                            .environment(\.workZoomShelf, .page(zoomPage))
                            .localWorkContextMenu(
                                work: work,
                                onSelect: { select(work) },
                                scopedRemoval: removal(of: work),
                                shelf: .page(zoomPage)
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .subjectScreenWash(palette: themeManager.scopePalette, role: .content)
    }

    private func passesPrivacy(_ work: SavedWork) -> Bool {
        !gate.isHidden(work, enabled: hideMature, mode: matureMode)
    }

    private var selectableWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(items, gate: gate, hideMature: hideMature)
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

    private var allSelected: Bool {
        let ids = Set(selectableWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selection)
    }

    private func toggleSelection(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }

    private func toggleSelectAll() {
        selection = allSelected ? [] : Set(selectableWorks.map(\.id))
    }

    private func exitSelectMode() {
        isSelecting = false
        selection = []
    }
}
