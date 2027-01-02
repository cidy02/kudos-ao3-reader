import SwiftData
import SwiftUI

/// Navigation route for the Collections carousel's "See all" destination.
struct AllCollectionsDestination: Hashable {}

// MARK: - Cards

/// A Library Collections carousel card: the collection's cover pile
/// (`StackedWorkCover`, `.collection`), its name, and a work count.
struct CollectionCard: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(PrivacyGate.self) private var gate
    let collection: WorkCollection

    /// Scales width and height together so the card grows proportionally at
    /// large Dynamic Type sizes instead of only getting taller.
    var cardSize = ScaledCarouselCardSize(
        width: CarouselCardMetrics.stackWidth,
        height: CarouselCardMetrics.stackHeight
    )

    /// Explicit, non-defaulted init — see `ReadingQueueCard.init` in
    /// ReadingQueues.swift for why this matters here.
    init(collection: WorkCollection) {
        self.collection = collection
    }

    // Works sitting in Recently Deleted don't count toward the card's size or the stack.
    private var works: [SavedWork] {
        collection.works.filter { !$0.isPendingDeletion }.sorted { $0.dateAdded > $1.dateAdded }
    }

    private var workCount: Int {
        Self.displayedCount(for: works, gate: gate, hideMature: hideMature, mode: matureMode)
    }

    /// Matches the collection page (`CollectionWorkPicker.listed`): soft-deleted works
    /// never count, blurred placeholders stay in the count, and Hide-mode works are
    /// omitted because the page does not draw them.
    static func displayedCount(
        for works: [SavedWork], gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode
    ) -> Int {
        CollectionWorkPicker.listed(
            works.filter { !$0.isPendingDeletion },
            gate: gate,
            hideMature: hideMature,
            mode: mode
        ).count
    }

    /// Artwork behind the collection's cover uses only uncovered works so blurred or
    /// hidden mature covers never peek out of the stack.
    private var previewWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(works, gate: gate, hideMature: hideMature)
    }

    private var scale: CGFloat { cardSize.width / CarouselCardMetrics.stackWidth }
    /// Board 01 draws the pile 150×140; the card keeps that shape at its own width.
    private var tileHeight: CGFloat { cardSize.width * 140 / 150 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            // T-461: the collection's own card with the newest works tilted behind it.
            // An empty collection is its own card alone.
            StackedWorkCover(
                kind: .collection,
                name: collection.name,
                identity: collection.id,
                hue: collection.hue,
                pickedHex: collection.colorHex,
                backs: Array(previewWorks.prefix(CoverStackLayout.maxBacks)),
                size: CGSize(width: cardSize.width, height: tileHeight)
            )
            VStack(alignment: .leading, spacing: 1 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(collection.name)
                        .font(.system(size: 15 * scale, weight: .semibold))
                        .lineLimit(2)
                        .foregroundStyle(.primary)
                    if collection.showsOnHome {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(.secondaryInk)
                            .accessibilityHidden(true)
                    }
                }
                Text("\(workCount) work\(workCount == 1 ? "" : "s")")
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
            }
        }
        .frame(width: cardSize.width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens collection.")
    }

    private var accessibilityText: String {
        let countText = "\(workCount) work\(workCount == 1 ? "" : "s")"
        return collection.showsOnHome
            ? "\(collection.name), \(countText), pinned to Home"
            : "\(collection.name), \(countText)"
    }
}

// MARK: - Collection detail

/// The works in a collection. Rows open the reader; Work Details remains in the
/// long-press menu. Swipe removes a work from the collection (it isn't deleted). The
/// menu renames or deletes the collection itself.
struct CollectionDetailView: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    let collection: WorkCollection

    @Environment(\.modelContext) private var context
    @Environment(PrivacyGate.self) private var gate
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager
    @Environment(AO3AuthService.self) private var auth
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @AppStorage("confirmBeforeDelete") private var confirmBeforeDelete = true
    @State private var showingRename = false
    @State private var showingDetails = false
    /// The details sheet writes on every change; this holds whether the last one stuck.
    @State private var detailsSaveFailed = false
    @State private var showingDetailsSaveAlert = false
    @State private var showingReorder = false
    @State private var renameText = ""
    @State private var confirmDelete = false
    @Namespace private var sheetZoom
    @State private var addWorksAsk = SheetAsk()
    @Environment(\.duoLayout) private var duoLayout
    /// List or Grid for this collection. The shared `collection.displayMode`
    /// key migrates the first time this collection opens and is left in place.
    /// Reorder stays a sheet; the grid does not show the list.
    @State private var arrangement: WorkListArrangement = .list

    /// The collection's own colour: wash, tint and row accents, as a queue's
    /// page takes its queue's (1h) — the sibling it should read like.
    private var palette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: collection.displayHue, pickedHex: collection.colorHex)
    }

    /// The reading time of what the page lists, only while none of it is covered: in a one-work collection the
    /// estimate would describe the covered work (T-616; REDESIGN_DECISIONS: the count stays, the estimate goes).
    static func knownTotalWordCount(
        for listedWorks: [SavedWork], gate: PrivacyGate, hideMature: Bool
    ) -> Int? {
        guard !listedWorks.isEmpty, listedWorks.allSatisfy({
            $0.wordCount > 0 && !gate.isConcealed($0, enabled: hideMature)
        }) else { return nil }
        return listedWorks.reduce(0) { $0 + $1.wordCount }
    }

    /// Counts what the page lists: Hide mode leaves hidden works out (counting them would show they exist, T-609),
    /// Blur keeps their placeholders in the count (T-612 + T-616).
    static func tallyLine(
        works: [SavedWork],
        hasCustomOrder: Bool,
        gate: PrivacyGate,
        hideMature: Bool,
        mode: MaturePrivacyMode
    ) -> String {
        let listed = CollectionWorkPicker.listed(works, gate: gate, hideMature: hideMature, mode: mode)
        return CollectionBoardCopy.subtitle(
            workCount: listed.count,
            totalWordCount: knownTotalWordCount(for: listed, gate: gate, hideMature: hideMature),
            hasCustomOrder: hasCustomOrder
        )
    }

    private var tallyLine: String {
        Self.tallyLine(
            works: works,
            hasCustomOrder: !collection.workOrderRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            gate: gate,
            hideMature: hideMature,
            mode: matureMode
        )
    }

    /// Works whose cover art may peek behind the collection's stack — blurred or
    /// hidden mature works stay off the stack, matching `CollectionCard`.
    private var previewWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(works, gate: gate, hideMature: hideMature)
    }

    private var trimmedDescription: String? {
        let trimmed = collection.collectionDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
    @State private var pendingRemoval: SavedWork?
    /// Filters scoped to this one collection, applied live to its works.
    @State private var filters = LibraryFilters()
    @State private var search = ""
    @State private var showingFilters = false
    @State private var isSelecting = false
    @State private var selection = Set<UUID>()
    /// Tracks the in-flight refresh so it can be cancelled if the user switches tabs
    /// (see `cancelRefreshOnTabChange`) — a collection can hold a large number of works.
    @State private var refreshTask: Task<Void, Never>?

    // A soft-deleted work stays linked to the collection (restore brings it back
    // here) but renders only in Recently Deleted until then.
    private var works: [SavedWork] {
        collection.inReadingOrder(collection.works.filter { !$0.isPendingDeletion })
    }

    private var privacySafeFilters: LibraryFilters {
        filters.keepingUncoveredWorkFacets(in: listedWorks, gate: gate, hideMature: hideMature)
    }

    /// The collection's works after the active filters. With no filter set, the default
    /// newest-first order is kept rather than re-sorted by the filter's default sort.
    private var visibleWorks: [SavedWork] {
        let filtered = privacySafeFilters.apply(to: listedWorks, gate: gate, hideMature: hideMature)
        return LibrarySearch.narrow(filtered, to: search, gate: gate, hideMature: hideMature)
    }

    private var reorderTitle: String {
        if filters.hasActiveFilters { return "Clear Filters to Reorder" }
        return LibrarySearch.isSearching(search) ? "Clear Search to Reorder" : "Reorder Works"
    }

    /// Filtered or searched: the list is not the whole collection.
    private var isNarrowed: Bool {
        filters.hasActiveFilters || LibrarySearch.isSearching(search)
    }

    /// Hide mode drops Mature/Explicit works here, as every other works list does — the
    /// row wrappers only blur, they never remove. This page used to show them in full.
    private var listedWorks: [SavedWork] {
        CollectionWorkPicker.listed(works, gate: gate, hideMature: hideMature, mode: matureMode)
    }

    /// Writes straight through to the model, like Rename beside it — there is no
    /// Save on this screen and never was.
    ///
    /// 1bk's create sheet (`NewCollectionSheet`) has two groups, Collection and
    /// Behaviour, and every field in both was editable exactly once: at
    /// creation. Colour had its own sheet already; description and the two
    /// behaviour toggles had no edit path at all — set once, permanent. This is
    /// that sheet widened to cover the rest of what creation asks for, rather
    /// than a fourth single-purpose one next to Rename/Colour/Reorder/Delete.
    // Split out of `detailsSheet` one section at a time — three sections'
    // worth of inline Bindings in one `Form` timed out the type checker.
    private var detailsColourSection: some View {
        Section {
            SubjectHueSwatchRow(
                selection: Binding(
                    get: { collection.hue },
                    set: { newValue in
                        collection.hue = newValue
                        // Not `markMembershipChanged` — a colour is not a
                        // choice about contents, and stamping that clock here
                        // would make recolouring a collection override a
                        // removal made on another device.
                        collection.markModified()
                        saveDetails(reason: "Saving collection colour failed")
                    }
                ),
                // The row writes this after `selection`, every time.
                pickedHex: Binding(
                    get: { collection.colorHex },
                    set: { newValue in
                        guard collection.colorHex != newValue else { return }
                        collection.colorHex = newValue
                        collection.markModified()
                        saveDetails(reason: "Saving collection colour failed")
                    }
                )
            )
        } header: {
            SubjectFieldLabel(text: "Colour", style: .formGroup)
        } footer: {
            Text(collection.hue == nil
                ? "Kudos picks this colour from the collection name. Renaming it may change the colour."
                : "Your chosen colour stays the same if you rename the collection.")
        }
        .appThemedRows()
    }

    private var detailsDescriptionSection: some View {
        Section {
            TextField(
                "Optional",
                text: Binding(
                    get: { collection.collectionDescription ?? "" },
                    set: { newValue in
                        collection.collectionDescription = newValue
                        collection.markModified()
                        saveDetails(reason: "Saving collection description failed")
                    }
                ),
                axis: .vertical
            )
        } header: {
            SubjectFieldLabel(text: "Description", style: .formGroup)
        }
        .appThemedRows()
    }

    private var showOnHomeBinding: Binding<Bool> {
        Binding(
            get: { collection.showsOnHome },
            set: { newValue in
                collection.showsOnHome = newValue
                collection.markModified()
                saveDetails(reason: "Saving collection behaviour failed")
            }
        )
    }

    private var keepDownloadsBinding: Binding<Bool> {
        Binding(
            get: { collection.keepsWorksOffline ?? false },
            set: { newValue in
                collection.keepsWorksOffline = newValue
                collection.markModified()
                saveDetails(reason: "Saving collection behaviour failed")
                // T-276: on fetches the works still missing their EPUB,
                // through the paced download queue. Only this tap starts it.
                if newValue {
                    WorkDownload.enqueue(collection.works, in: context, queue: downloadQueue) { work in
                        allows(work) && KeepOffline.collectionKeeps(collection.keepsWorksOffline)
                            && work.activeCollections.contains { $0.id == collection.id }
                    }
                }
            }
        )
    }

    private var detailsBehaviourSection: some View {
        Section {
            Toggle("Show on Home", isOn: showOnHomeBinding)
                .accentFill()
            Toggle("Keep downloads", isOn: keepDownloadsBinding)
                .accentFill()
        } header: {
            SubjectFieldLabel(text: "Behaviour", style: .formGroup)
        } footer: {
            // 1bk's copy, as at creation (`NewCollectionSheet.behaviourFootnote`).
            Text(NewCollectionSheet.behaviourFootnote)
        }
        .appThemedRows()
    }

    private var detailsSheet: some View {
        NavigationStack {
            Form {
                detailsColourSection
                detailsDescriptionSection
                detailsBehaviourSection
            }
            .appThemedScroll()
            .navigationTitle(collection.name)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: closeDetails)
                    }
                }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        // Unsaved changes can't be swiped away; Done says what happened.
        .interactiveDismissDisabled(detailsSaveFailed)
        .alert("Could not save", isPresented: $showingDetailsSaveAlert) {
            Button("Try Again", action: closeDetails)
            Button("Discard Changes", role: .destructive, action: discardDetails)
        } message: { Text("Your changes to this collection weren't saved. Try again.") }
    }

    private func saveDetails(reason: StaticString) { detailsSaveFailed = !context.saveBestEffort(reason: reason) }
    private func discardDetails() { context.rollback(); detailsSaveFailed = false; showingDetails = false }

    /// Done: closes when everything written is saved. After a failed write it tries once
    /// more, and keeps the sheet open if that fails too.
    private func closeDetails() {
        if detailsSaveFailed { saveDetails(reason: "Saving collection details failed") }
        if detailsSaveFailed { showingDetailsSaveAlert = true } else { showingDetails = false }
    }

    /// Board `Collection`: 96×96 stacked collection cover beside the 28pt title and
    /// reading-time / order subtitle. Stacks vertically at accessibility sizes.
    private var collectionHeader: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                StackedWorkCover(
                    kind: .collection,
                    name: collection.name,
                    identity: collection.id,
                    hue: collection.hue,
                    pickedHex: collection.colorHex,
                    backs: Array(previewWorks.prefix(CoverStackLayout.maxBacks)),
                    size: CGSize(width: 96, height: 96)
                )
                SubjectPageHeading(
                    title: collection.name,
                    subtitle: tallyLine,
                    palette: palette,
                    size: .besideArtwork,
                    gutter: 0
                )
            }
            if let description = trimmedDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
    }

    /// Board `Collection`: inline Show on Home and Keep downloads card directly
    /// under the header, reusing the same write bindings as `detailsSheet`.
    private var inlineBehaviourCard: some View {
        VStack(spacing: 0) {
            SubjectFormRow(label: "Show on Home", arrangement: .control) {
                Toggle("Show on Home", isOn: showOnHomeBinding)
                    .labelsHidden()
                    .accentFill()
            }
            SubjectRowSeparator()
            SubjectFormRow(label: "Keep downloads", arrangement: .control) {
                Toggle("Keep downloads", isOn: keepDownloadsBinding)
                    .labelsHidden()
                    .accentFill()
            }
        }
        .subjectPanel()
    }

    /// Covers. Swipe-to-remove stays on the list; reorder is already a sheet.
    private var collectionGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                collectionHeader
                    .padding(.top, 16)
                inlineBehaviourCard
                    .padding(.horizontal, SubjectMetrics.gutter)
                CarouselCardGrid {
                    ForEach(visibleWorks) { work in
                        NavigationLink(value: LocalWorkDestination.reader(work)) {
                            SensitiveWorkCoverCard(work: work)
                        }
                        .buttonStyle(.cardPress)
                        .localWorkContextMenu(work: work, scopedRemoval: removal(of: work))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SubjectMetrics.gutter)
                .padding(.bottom, 16)
            }
        }
        .refreshable {
            let task = Task { _ = await WorkMetadataRefresh.refresh(visibleWorks, in: context, auth: auth) }
            refreshTask = task
            await task.value
        }
        .cancelRefreshOnTabChange($refreshTask)
    }

    private func loadArrangement() {
        arrangement = WorkListLayoutMigration.resolve(
            arrangementKey: WorkListKeys.collectionArrangement(collection.id),
            legacyDisplayModeKey: WorkListKeys.collectionDisplayMode
        )
    }

    /// The swipe's removal, which the row's and the card's hold menus share.
    private func askToRemove(_ work: SavedWork) {
        guard allows(work) else { return }
        if confirmBeforeDelete {
            pendingRemoval = work
        } else {
            remove(work)
        }
    }

    private func removal(of work: SavedWork) -> ScopedRemoval {
        ScopedRemoval(title: "Remove from Collection") { askToRemove(work) }
    }

    @ViewBuilder
    private var workRows: some View {
        ForEach(visibleWorks) { work in
            let canAct = allows(work)
            SensitiveWorkRow(
                work: work,
                openMode: .reader,
                isSelecting: isSelecting,
                isSelected: canAct && selection.contains(work.id),
                onToggleSelection: { toggleSelection(work) },
                presentation: .ledger,
                showsFavoriteStar: true,
                showsFullLedgerStats: true,
                showsSummary: false,
                scopedRemoval: removal(of: work)
            )
            .swipeActions(edge: .trailing) {
                if !isSelecting && canAct {
                    Button(role: .destructive) {
                        askToRemove(work)
                    } label: {
                        Label("Remove from Collection", systemImage: "minus.circle")
                    }
                }
            }
            .cardRow(
                isSelected: isSelecting && canAct && selection.contains(work.id),
                chrome: .plain
            )
        }
    }

    var body: some View {
        Group {
            if works.isEmpty {
                ContentUnavailableView {
                    Label(collection.name, systemImage: "square.stack")
                } description: {
                    Text("Add works from your Library here, or choose Add to Collection on a work's page.")
                } actions: {
                    Button {
                        addWorksAsk.ask(from: "addWorksEmpty")
                    } label: {
                        Label("Add Works", systemImage: "plus")
                    }
                    .sheetOrigin("addWorksEmpty")
                }
            } else if arrangement == .grid, !isSelecting {
                collectionGrid
            } else {
                List {
                    Section {
                        collectionHeader
                            .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        if !isSelecting {
                            inlineBehaviourCard
                                .pageBodyRow(top: 12, gutter: SubjectMetrics.gutter)
                        }
                    }
                    if isNarrowed {
                        Section {
                            workRows
                        } header: {
                            SectionRuleHeader(title: "Works", count: visibleWorks.count)
                                .textCase(nil)
                                .listRowInsets(EdgeInsets())
                                .padding(.bottom, 10)
                        }
                    } else {
                        Section {
                            workRows
                        }
                    }
                }
                .cardList()
                .refreshable {
                    let task = Task { _ = await WorkMetadataRefresh.refresh(visibleWorks, in: context, auth: auth) }
                    refreshTask = task
                    await task.value
                }
                .cancelRefreshOnTabChange($refreshTask)
                .overlay {
                    // Collection has works, but Hide mode or the active filters hid them all.
                    if listedWorks.isEmpty {
                        ContentUnavailableView {
                            Label("Mature works are hidden", systemImage: "eye.slash")
                        } description: {
                            Text("Hide Mature is hiding every work in this collection.")
                        } actions: {
                            MatureRevealToggle()
                        }
                    } else if visibleWorks.isEmpty, !LibrarySearch.isSearching(search) {
                        ContentUnavailableView {
                            Label("No matching works", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("Your filters don't match any works in this collection.")
                        } actions: {
                            Button("Clear Filters") { filters = LibraryFilters() }
                        }
                    }
                }
            }
        }
        .subjectScreenWash(palette: palette, role: .content)
        .subjectOwnHeadingChrome(
            title: collection.name,
            overrideInlineTitle: isSelecting
                ? WorkSelectionTitle.text(selectedCount: selectedWorks.count)
                : (works.isEmpty ? collection.name : nil),
            isActive: !works.isEmpty
        )
        .onAppear(perform: loadArrangement)
        .onChange(of: selectableWorks.map(\.id), initial: true) { _, ids in
            selection.formIntersection(ids)
        }
        .onChange(of: arrangement) { _, arrangement in
            UserDefaults.standard.set(
                arrangement.rawValue,
                forKey: WorkListKeys.collectionArrangement(collection.id)
            )
        }
            .pruneCoveredLibraryFacets($filters) { listedWorks }
            .librarySearch($search, noMatches: !listedWorks.isEmpty && visibleWorks.isEmpty)
            .filterPanelPresentation(isPresented: $showingFilters) {
                LibraryFilterPanel(
                    filters: $filters, works: listedWorks, userTagNames: allTags.map(\.name)
                )
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .confirmationAction) {
                        SelectAllButton(allSelected: allSelected, action: toggleSelectAll)
                    }
                    #if os(iOS)
                    ToolbarItemGroup(placement: .bottomBar) {
                        ScopedRemovalBulkActionBar(
                            selectedWorks: selectedWorks,
                            removeLabel: "Remove from Collection",
                            scopeName: "collection",
                            onRemove: bulkRemove,
                            onDone: exitSelectMode
                        )
                    }
                    #else
                    ToolbarItemGroup(placement: .primaryAction) {
                        ScopedRemovalBulkActionBar(
                            selectedWorks: selectedWorks,
                            removeLabel: "Remove from Collection",
                            scopeName: "collection",
                            onRemove: bulkRemove,
                            onDone: exitSelectMode
                        )
                    }
                    #endif
                } else {
                    ActionToolbar(items: [
                        AnyView(ToolbarIconButton(title: "Add Works", systemImage: "plus") {
                            // The Duo rail's shared toolbar group can't mark one button.
                            addWorksAsk.ask(from: duoLayout.usesSingleRailActionGroup ? nil : "addWorks")
                        }),
                        !works.isEmpty
                            ? AnyView(FilterButton(filtersActive: filters.hasActiveFilters,
                                                    showingFilters: $showingFilters,
                                                    filterHelp: "Filter the works in this collection",
                                                    onClearFilters: { filters = LibraryFilters() }))
                            : nil,
                        AnyView(WorkListMoreMenu {
                            if hideMature {
                                MatureRevealToggle()
                            }
                            // The app's order: Mature · Select · Reorder · Expand ·
                            // page items · destructive last.
                            if !works.isEmpty {
                                Button {
                                    isSelecting = true
                                } label: {
                                    Label("Select", systemImage: "checklist")
                                }
                            }
                            if previewWorks.count > 1 {
                                Button {
                                    guard !isNarrowed, selectableWorks.count > 1 else { return }
                                    showingReorder = true
                                } label: {
                                    Label(reorderTitle, systemImage: "arrow.up.arrow.down")
                                }
                                .disabled(isNarrowed || selectableWorks.count < 2)
                            }
                            if !works.isEmpty {
                                ListGridMenuPicker(arrangement: $arrangement)
                                Divider()
                            }
                            Button {
                                renameText = collection.name
                                showingRename = true
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            // 1bk: "editing is the same sheet with the values
                            // filled". Rename stays its own quick alert — a name
                            // is the one field worth changing without leaving
                            // this screen — but colour, description and the two
                            // behaviour toggles are `detailsSheet`, which is
                            // creation's own Collection/Behaviour shape, filled.
                            Button {
                                showingDetails = true
                            } label: {
                                Label("Details", systemImage: "paintpalette")
                            }
                            // 1bk's "Remove works" is Select by another name — this
                            // screen already removes through selection.
                            Divider()
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Delete Collection…", systemImage: "trash")
                            }
                        }
                        // On the ••• that asks it.
                        .collectionDeleteConfirmation(
                            collection, style: .dialog, isPresented: $confirmDelete
                        ) { dismiss() })
                    ].compactMap { $0 }, firstItemZoom: ("addWorks", sheetZoom))
                }
            }
            #if os(iOS)
                // Select mode owns the bottom edge with its bulk-action bar (matches
                // LibraryView's own selection-mode tab-bar hide).
                .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
            #endif
            .sheet(isPresented: $addWorksAsk.isPresented) {
                AddLibraryWorksSheet(
                    destinationName: collection.name,
                    scopeName: "collection",
                    candidates: { CollectionWorkPicker.candidates(from: $0, notIn: collection) },
                    onAdd: { chosen in
                        let targets = chosen.filter(allows)
                        guard !targets.isEmpty else { return }
                        CollectionWorkPicker.add(targets, to: collection, in: context)
                        // T-276: a Keep-downloads collection fetches what it just gained.
                        if KeepOffline.collectionKeeps(collection.keepsWorksOffline) {
                            WorkDownload.enqueue(targets, in: context, queue: downloadQueue, allowsWork: allows)
                        }
                    }
                )
                .sheetOriginDestination(addWorksAsk.origin)
            }
            .sheetOriginScope(sheetZoom)
            .sheet(isPresented: $showingDetails) { detailsSheet }
            #if DEBUG
            .task {
                if DebugLaunchRoute.takeSheet("collectiondetails") { showingDetails = true }
                if DebugLaunchRoute.takeSheet("collectionreorder") { showingReorder = true }
                if DebugLaunchRoute.takeSheet("collectionaddworks") || DebugLaunchRoute.takeSheet("addworks") {
                    addWorksAsk.ask(from: nil)
                }
            }
            #endif
            .sheet(isPresented: $showingReorder) {
                CollectionReorderSheet(collection: collection, works: selectableWorks)
            }
            .alert("Rename Collection", isPresented: $showingRename) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        collection.name = trimmed
                        // A rename says nothing about membership — see the
                        // colour setter above.
                        collection.markModified()
                        try? context.save()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .destructiveConfirmation(
                for: confirmableRemoval,
                title: "Remove this work?",
                confirmLabel: "Remove",
                message: { work in
                    guard allows(work) else { return "" }
                    return "“\(work.title)” will no longer be in “\(collection.name)”. "
                        + "The work itself stays in your Library."
                },
                perform: { bulkRemove([$0]) }
            )
            .onChange(of: confirmableRemoval.wrappedValue == nil) { _, refused in
                if refused { pendingRemoval = nil }
            }
            .screenTint(palette)
    }

    private var confirmableRemoval: Binding<SavedWork?> {
        Binding(
            get: { LibraryWorkSwipePrivacy.confirmableWork(pendingRemoval, gate: gate, hideMature: hideMature) },
            set: { pendingRemoval = LibraryWorkSwipePrivacy.confirmableWork($0, gate: gate, hideMature: hideMature) }
        )
    }

    private func remove(_ work: SavedWork) {
        bulkRemove([work])
    }

    // MARK: Multi-select / bulk actions

    private func allows(_ work: SavedWork) -> Bool {
        LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    /// Selection is scoped to the filtered, uncovered members on this page.
    private var selectableWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(visibleWorks, gate: gate, hideMature: hideMature)
    }

    private var selectedWorks: [SavedWork] {
        selectableWorks.filter { selection.contains($0.id) }
    }

    private var allSelected: Bool {
        let ids = Set(selectableWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selection)
    }

    private func toggleSelectAll() {
        let eligible = CollectionWorkPicker.selectAllIDs(visibleWorks, gate: gate, hideMature: hideMature)
        selection = eligible.isSubset(of: selection) ? [] : eligible
    }

    private func toggleSelection(_ work: SavedWork) {
        guard allows(work) else { return }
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

    private func bulkRemove(_ targets: [SavedWork]) {
        CollectionWorkPicker.remove(targets, from: collection, in: context, gate: gate, hideMature: hideMature)
    }
}

/// Pure board-copy formatting for `CollectionDetailView` (`Collection.dc.html`).
enum CollectionBoardCopy {
    /// `"12 works · about 14 h · custom order"` — omits reading time when word counts
    /// are unavailable and omits `"custom order"` until a custom order has been saved.
    static func subtitle(
        workCount: Int,
        totalWordCount: Int?,
        hasCustomOrder: Bool
    ) -> String {
        var parts = ["\(workCount) \(workCount == 1 ? "work" : "works")"]
        if let totalWordCount,
           let estimate = ReadingQueueFacts.readingTimeEstimate(wordCount: totalWordCount) {
            parts.append(estimate)
        }
        if hasCustomOrder {
            parts.append("custom order")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Add to collection

/// A sheet to add/remove a work from collections, and create new ones. Presented
/// from a work's detail page.
struct AddToCollectionView: View {
    let works: [SavedWork]
    private let remoteWorks: [AO3WorkSummary]
    private var privacy = WorkPresentationPrivacy()

    private var privacyTarget: WorkPrivacyTarget {
        .works(works, twins: remoteWorks)
    }

    init(work: SavedWork, remote: AO3WorkSummary? = nil) {
        works = [work]
        remoteWorks = remote.map { [$0] } ?? []
    }

    init(works: [SavedWork], remoteWorks: [AO3WorkSummary] = []) {
        self.works = works
        self.remoteWorks = remoteWorks
    }

    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(\.dismiss) private var dismiss
    @Query(
        filter: #Predicate<WorkCollection> { !$0.isPendingDeletion },
        sort: \WorkCollection.dateAdded, order: .reverse
    )
    private var collections: [WorkCollection]
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("New Collection", text: $newName)
                            .onSubmit(create)
                        Button("Add", action: create)
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .appThemedRows()

                if collections.isEmpty {
                    Section {
                        Text("You have no collections yet. Create one above to group works together.")
                            .foregroundStyle(.secondaryInk)
                    }
                    .appThemedRows()
                } else {
                    Section("Collections") {
                        ForEach(collections) { collection in
                            Button {
                                toggle(collection)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(collection.name).foregroundStyle(.primary)
                                        Text(BrowseBoardCopy.workCount(
                                            CollectionCard.displayedCount(
                                                for: collection.works,
                                                gate: gate,
                                                hideMature: hideMature,
                                                mode: matureMode
                                            )
                                        ))
                                        .font(.footnote)
                                        .foregroundStyle(.secondaryInk)
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 8)
                                    if isMember(collection) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .accessibilityLabel("In this collection")
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .appThemedRows()
                }
            }
            .formStyle(.grouped)
            .appThemedScroll()
            .navigationTitle("Add to Collection")
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark")
                        }
                        .sheetConfirmStyle()
                        .accessibilityLabel("Done")
                    }
                }
        }
        .workPrivacyBoundary(privacyTarget)
        .presentationDragIndicator(.visible)
        .onDisappear {
            // A metadata-only work opened for this picker may never join a queue or collection.
            for work in works {
                ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
            }
        }
    }

    private func isMember(_ collection: WorkCollection) -> Bool {
        works.allSatisfy { work in work.collections.contains { $0.id == collection.id } }
    }

    private func toggle(_ collection: WorkCollection) {
        guard !works.isEmpty, privacy.allows(privacyTarget) else { return }
        Haptics.selection()
        let now = Date()
        if isMember(collection) {
            for work in works {
                SyncTombstones.recordCollectionMembershipRemoval(work: work, collection: collection, in: context)
                work.collections.removeAll { $0.id == collection.id }
                work.markModified(now)
            }
        } else {
            for work in works where !work.collections.contains(where: { $0.id == collection.id }) {
                work.collections.append(collection)
                work.markModified(now)
            }
            // T-276: a Keep-downloads collection fetches what it just gained.
            if KeepOffline.collectionKeeps(collection.keepsWorksOffline) {
                WorkDownload.enqueue(works, in: context, queue: downloadQueue) { work in
                    privacy.allows(.works([work], twins: remoteWorks))
                }
            }
        }
        collection.markMembershipChanged(now)
        try? context.save()
    }

    private func create() {
        guard !works.isEmpty, privacy.allows(privacyTarget) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let collection = WorkCollection(name: trimmed)
        context.insert(collection)
        let now = Date()
        for work in works {
            work.collections.append(collection)
            work.markModified(now)
        }
        try? context.save()
        newName = ""
    }
}

// MARK: - Add works to a collection (from inside the collection)

/// The membership rules and mutations shared by the collection's pickers and rows.
enum CollectionWorkPicker {
    /// Library works eligible to be added to `collection`: real works only (queue-only
    /// EPUB-preservation records are excluded) that aren't already members.
    /// What a collection's page lists, and what its filter panel draws its tags from.
    static func listed(
        _ works: [SavedWork], gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode
    ) -> [SavedWork] {
        works.filter { !gate.isHidden($0, enabled: hideMature, mode: mode) }
    }

    static func candidates(from works: [SavedWork], notIn collection: WorkCollection) -> [SavedWork] {
        works.filter { work in
            !work.isQueueOnlyWork && !work.collections.contains { $0.id == collection.id }
        }
    }

    static func selectAllIDs(_ works: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> Set<UUID> {
        Set(LibraryWorkSwipePrivacy.actionableWorks(works, gate: gate, hideMature: hideMature).map(\.id))
    }

    static func remove(
        _ proposed: [SavedWork], from collection: WorkCollection, in context: ModelContext,
        gate: PrivacyGate, hideMature: Bool
    ) {
        guard collection.modelContext != nil, !collection.isPendingDeletion else { return }
        let members = proposed.filter { work in
            work.modelContext != nil && !work.isPendingDeletion && work.collections.contains { $0.id == collection.id }
        }
        let targets = LibraryWorkSwipePrivacy.actionableWorks(members, gate: gate, hideMature: hideMature)
        guard !targets.isEmpty else { return }
        let now = Date()
        for work in targets {
            SyncTombstones.recordCollectionMembershipRemoval(work: work, collection: collection, in: context)
            work.collections.removeAll { $0.id == collection.id }
            work.markModified(now)
        }
        collection.markMembershipChanged(now)
        try? context.save()
    }

    /// Adds `works` to `collection`, idempotently (already-members are skipped), stamping
    /// both sides modified for sync and saving. Mirrors `AddToCollectionView`'s add
    /// branch; adds never record a tombstone (only removals do).
    static func add(_ works: [SavedWork], to collection: WorkCollection,
                    in context: ModelContext, now: Date = Date()) {
        for work in works where !work.collections.contains(where: { $0.id == collection.id }) {
            work.collections.append(collection)
            work.markModified(now)
        }
        collection.markMembershipChanged(now)
        try? context.save()
    }
}

extension View {
    /// The one ask before a local collection goes to Recently Deleted — from its
    /// page or from its card.
    func collectionDeleteConfirmation(
        _ collection: WorkCollection,
        style: DestructiveConfirmationStyle,
        isPresented: Binding<Bool>,
        onDeleted: @escaping () -> Void = {}
    ) -> some View {
        modifier(CollectionDeleteConfirmation(
            collection: collection, style: style, isPresented: isPresented, onDeleted: onDeleted
        ))
    }

    /// A collection card's long-press menu: Delete, so a collection can leave the
    /// list that shows it (pass2-10) — cards are not List rows, so no swipe.
    func collectionCardMenu(_ collection: WorkCollection) -> some View {
        modifier(CollectionCardMenu(collection: collection))
    }
}

private struct CollectionDeleteConfirmation: ViewModifier {
    let collection: WorkCollection
    let style: DestructiveConfirmationStyle
    @Binding var isPresented: Bool
    let onDeleted: () -> Void
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content.destructiveConfirmation(
            isPresented: $isPresented,
            style: style,
            title: "Delete “\(collection.name)”?",
            message: "Kudos will move this collection to Recently Deleted for "
                + "\(PreservedWorkService.recoveryWindowText). Its works will stay in your Library."
        ) {
            PreservedWorkService.softDelete(collection, in: context)
            onDeleted()
        }
    }
}

private struct CollectionCardMenu: ViewModifier {
    let collection: WorkCollection
    @State private var confirmDelete = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete Collection…", systemImage: "trash")
                }
            }
            // Centred: a press-and-hold leaves no button to open from.
            .collectionDeleteConfirmation(collection, style: .alert, isPresented: $confirmDelete)
    }
}
