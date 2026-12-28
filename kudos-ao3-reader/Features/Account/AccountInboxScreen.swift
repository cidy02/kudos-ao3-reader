import SwiftUI

/// Pure copy and filter-state rules for `AccountInboxScreen` (`Inbox` board).
nonisolated enum AccountInboxCopy {
    static func isFilterActive(
        currentValues: [String: String],
        filterForm: AO3InboxFilterForm?
    ) -> Bool {
        if let selected = AO3InboxPill.selected(in: currentValues), selected != .all {
            return true
        }
        if currentValues[AO3InboxPill.readField] == "true" {
            return true
        }
        if let dateField = filterForm?.fields.first(where: { $0.name == "filters[date]" }),
           let selected = currentValues[dateField.name],
           selected != "desc" {
            return true
        }
        return false
    }

    static func filterAccessibilityLabel(
        currentValues: [String: String],
        filterForm: AO3InboxFilterForm?
    ) -> String {
        if let selected = AO3InboxPill.selected(in: currentValues), selected != .all {
            return "Filter, on: \(selected.title)"
        }
        if isFilterActive(currentValues: currentValues, filterForm: filterForm) {
            return "Filter, active"
        }
        return "Filter"
    }
}

/// Artboard 1l: the Inbox as its own pushed screen.
///
/// It used to render inline under the Account hub's Activity scope, which meant
/// its filter, Select and bulk-action controls lived on the hub's toolbar behind
/// an `isInboxVisible` gate — hub furniture that existed only for this one
/// subsection. With the hub flattened into a single sectioned list there is no
/// scope left to select, so the Inbox needs somewhere of its own to be, and its
/// controls come with it.
///
/// The navigation bar is kept here rather than swapped for floating chrome, and
/// that is deliberate: selection mode puts Select All in `.confirmationAction`
/// and the bulk actions in `.bottomBar`, and neither has anywhere to live
/// without a bar. The hub around it has no bar; this screen does.
///
/// Every write this screen can start — mark read, mark unread, delete from the
/// inbox — still belongs to `AO3InboxModel`. Nothing about that moved.
struct AccountInboxScreen: View {
    var model: AO3InboxModel
    var onOpen: (AO3InboxItem) -> Void
    var onReply: (AO3InboxItem) -> Void
    var onOpenChapter: (AO3InboxItem) -> Void
    var workContext: (AO3InboxItem) -> AO3CommentsWorkContext
    /// The hub owns the enrichment because it owns the caches it seeds from.
    var metadataTaskID: String
    var onEnrichVisible: () async -> Void

    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var theme
    @State private var showingFilters = false
    @State private var showingPreferences = false
    @State private var showingLogin = false
    @State private var handoffModel = LoadingHandoffModel()
    @ScaledMetric(relativeTo: .subheadline) private var skeletonRowHeight = InboxMessageRowSkeleton.defaultHeight

    var body: some View {
        let handoff = handoff
        let staleRows = model.isShowingStaleCache ? 1 : 0
        List {
            Section {
                // Not while loading: over a new filter's skeleton it would still
                // count the last one's messages.
                if let tallyParts, handoff.phase != .loading {
                    inboxTallyRow(tallyParts)
                        // Not the list's first row: that one carries the waiting
                        // line and VoiceOver's focus.
                        .handoffRow(handoffModel, phase: handoff.phase, index: 1, count: 2) { tallySkeleton }
                        .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if handoffModel.keepsPlaceholder(for: handoff.phase) {
                    // Its place is kept, so the rows do not move when it arrives.
                    HandoffPlaceholderLine(handoff: handoffModel, phase: handoff.phase) { tallySkeleton }
                        .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            Section {
                // The ForEach has to sit in this List. A view that returned
                // every comment from its own body was one row, and a swipe on
                // a comment inside it does not attach.
                if handoff.phase == .loaded {
                    if let failure = failureAboveRows {
                        RefreshFailedNotice(title: failure.title, message: failure.message) {
                            model.retry(auth: auth)
                        }
                        .accountControlCardRow()
                    }
                    if model.isShowingStaleCache {
                        AccountInboxStaleCacheRow(isLast: model.items.isEmpty, handoff: handoff)
                            .id("inbox-stale-\(model.items.isEmpty)")
                    }
                    ForEach(commentSegments) { segment in
                        AccountInboxCommentListRow(
                            model: model,
                            item: segment.item,
                            workContext: workContext(segment.item),
                            isSelecting: model.isSelecting,
                            isFirst: segment.isFirst,
                            isLast: segment.isLast,
                            onOpen: { onOpen(segment.item) },
                            onOpenChapter: { onOpenChapter(segment.item) },
                            onReply: { onReply(segment.item) },
                            handoff: handoff,
                            index: segment.index + staleRows
                        )
                    }
                }
                AccountInboxSkeletonRows(handoff: handoff, landed: max(1, model.items.count + staleRows))
                if handoff.phase == .loaded {
                    if let onSeeAll = inboxStatus.onSeeAll, !model.items.isEmpty {
                        AccountInboxSeeAllRow(
                            unreadCount: model.unreadCount,
                            action: onSeeAll
                        )
                    }
                } else if isSignedOut {
                    signedOutRow
                } else if handoff.phase != .loading {
                    inboxStatus
                }
                if AccountInboxHandoff.showsPager(handoff.phase, totalPages: model.totalPages) {
                    SearchPaginationBar(
                        currentPage: model.currentPage,
                        totalPages: model.totalPages
                    ) { page in
                        model.goToPage(page, auth: auth)
                    }
                    // The pill floats, as on every other paged list; a
                    // card behind it read as a second, empty panel.
                    .bareListRow()
                    .disabled(model.isPerformingBulkAction)
                }
                if handoff.phase == .loaded, case .paginationFailed = model.phase, failureAboveRows == nil {
                    inboxStatus
                }
            }
        }
        .cardList()
        .loadingHandoff(
            handoffModel,
            phase: handoff.phase,
            sectionName: "Inbox",
            waitingOnAO3: model.pacingWait.isWaiting,
            countKey: countKey,
            rowCount: model.items.count,
            refreshWaiting: { model.pacingWait.refresh() }
        )
        .refreshable {
            await model.refresh(auth: auth)
        }
        .subjectScreenWash(title: "Inbox", palette: theme.scopePalette)
        .toolbar { toolbarContent }
        #if os(iOS)
        .toolbar(model.isSelecting ? .hidden : .automatic, for: .tabBar)
        #endif
        .sheet(isPresented: $showingFilters) {
            AccountInboxFilterSheet(model: model)
            #if os(iOS)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            #endif
        }
        .navigationDestination(isPresented: $showingPreferences) {
            AO3PreferencesView()
        }
        .alert("Couldn't update Inbox", isPresented: actionErrorBinding) {
            Button("OK") { model.clearActionError() }
        } message: {
            Text(model.actionError ?? "AO3 couldn't update your Inbox.")
        }
        .task(id: metadataTaskID) { await onEnrichVisible() }
        .sheet(isPresented: $showingLogin) { AO3LoginView() }
        // Signed in again from here: the hub under this screen does not ask for it.
        // The new session starts before AO3 is ready for requests under it, so the sign-in
        // itself counts too.
        .onChange(of: auth.sessionGeneration) { _, _ in model.activate(auth: auth) }
        .onChange(of: auth.isLoggedIn) { _, _ in model.activate(auth: auth) }
    }

    /// AO3 can end the session with this screen open.
    private var isSignedOut: Bool {
        switch auth.status {
        case .signedOut, .usingFallback: true
        case .restoring, .signingIn, .signedIn: false
        }
    }

    private var signedOutRow: some View {
        AO3ProfileMessageRow(
            title: "Not signed in",
            systemImage: "person.crop.circle.badge.questionmark",
            message: "Log in to AO3 to see your Inbox.",
            actionTitle: "Log In",
            action: { showingLogin = true }
        )
        .accountControlCardRow()
    }

    private var availablePills: [AO3InboxPill] {
        AO3InboxPill.available(in: model.filterForm)
    }

    /// A pill waits while a page is on its way: the checked one names the rows shown.
    private var isLoadingPage: Bool {
        if case .loading = model.phase { return true }
        return false
    }

    /// Board 40: the All / Unread / Awaiting reply / Replied choice lives in the
    /// filter button's menu (AO3's own server-side filters, so a pick reloads
    /// page 1); "More Filters…" opens the full sheet.
    private var filterMenu: some View {
        let selected = AO3InboxPill.selected(in: model.currentFilterValues)
        let filterActive = AccountInboxCopy.isFilterActive(
            currentValues: model.currentFilterValues,
            filterForm: model.filterForm
        )
        return Menu {
            if !availablePills.isEmpty {
                Picker("Show", selection: Binding(
                    get: { selected },
                    set: { if let pill = $0 { model.applyFilters(pill.values, auth: auth) } }
                )) {
                    ForEach(availablePills) { pill in
                        Text(pill.title).tag(Optional(pill))
                    }
                }
                .disabled(model.isPerformingBulkAction || isLoadingPage)
            }
            Button { showingFilters = true } label: {
                Label("More Filters…", systemImage: "slider.horizontal.3")
            }
        } label: {
            Label(
                AccountInboxCopy.filterAccessibilityLabel(
                    currentValues: model.currentFilterValues,
                    filterForm: model.filterForm
                ),
                systemImage: "line.3.horizontal.decrease"
            )
        }
        .tint(filterActive ? theme.effectiveTint : Color.primary)
        .labelStyle(.iconOnly)
    }

    /// 1l / Board 40 summary line: total, unread and awaiting-reply counts with the
    /// active filter name highlighted in accent ink ("… · showing Unread").
    private var tallyParts: (base: String, filterTitle: String?, spoken: String)? {
        guard let total = model.totalComments else { return nil }
        let awaiting = AO3InboxTally.awaitingReplyCount(model.items)
        let showing = AO3InboxPill.selected(in: model.currentFilterValues)
        let base = AO3InboxTally.headerLine(
            total: total,
            unread: model.unreadCount,
            awaitingOnPage: awaiting,
            totalPages: model.totalPages
        )
        let spoken = AO3InboxTally.summaryLine(
            total: total,
            unread: model.unreadCount,
            awaitingOnPage: awaiting,
            totalPages: model.totalPages,
            showing: showing
        )
        let filterTitle = showing.flatMap { $0 == .all ? nil : $0.title }
        return (base: base, filterTitle: filterTitle, spoken: spoken)
    }

    private func inboxTallyRow(_ parts: (base: String, filterTitle: String?, spoken: String)) -> some View {
        Group {
            if let filterTitle = parts.filterTitle {
                Text(parts.base)
                    + Text(" · showing ")
                    + Text(filterTitle).foregroundStyle(theme.accentInk)
            } else {
                Text(parts.base)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SubjectMetrics.accountGutter)
        .accessibilityLabel(parts.spoken)
    }

    private var tallySkeleton: some View {
        SkeletonLineBox(font: .subheadline, height: 12, width: 200)
            .skeletonShimmer()
            .padding(.horizontal, SubjectMetrics.accountGutter)
    }

    private var handoff: AccountInboxHandoff {
        AccountInboxHandoff(
            model: handoffModel,
            phase: AccountInboxHandoff.phase(
                model.phase, isEmpty: model.items.isEmpty, isChangingFilter: model.isChangingFilter,
                isSignedOut: isSignedOut
            ),
            count: handoffModel.skeletonCount(key: countKey, rowHeight: skeletonRowHeight)
        )
    }

    /// Each filter remembers its own length: the one asked for while it loads.
    private var countKey: String {
        let values = model.isChangingFilter ? model.filterValues : model.currentFilterValues
        return "inbox.\((AO3InboxPill.selected(in: values) ?? .all).rawValue)"
    }

    /// A failed refresh or filter change, said where the reader who asked is looking.
    private var failureAboveRows: (title: String, message: String)? {
        guard case let .paginationFailed(requestedPage, message) = model.phase else { return nil }
        let sameFilter = model.filterValues == model.currentFilterValues
        guard AccountInboxHandoff.failsAboveRows(
            requestedPage: requestedPage, currentPage: model.currentPage, sameFilter: sameFilter
        ) else { return nil }
        return (sameFilter ? "Couldn't refresh" : "Couldn't load page \(requestedPage)", message)
    }

    private var commentSegments: [AccountInboxPanelSegment] {
        AccountInboxPanelSegment.rows(
            items: model.items,
            hasStaleBanner: model.isShowingStaleCache
        )
    }

    private var inboxStatus: AccountInboxRows {
        AccountInboxRows(
            model: model,
            limit: nil,
            onOpen: onOpen,
            onReply: onReply,
            onOpenChapter: onOpenChapter,
            workContext: workContext,
            handoff: handoff
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.isSelecting {
            ToolbarItem(placement: .confirmationAction) {
                SelectAllButton(
                    allSelected: model.allCurrentPageSelected,
                    action: model.toggleSelectAllCurrentPage
                )
            }
            #if os(iOS)
                ToolbarItemGroup(placement: .bottomBar) {
                    AccountInboxBulkActionBar(model: model)
                }
            #else
                ToolbarItemGroup(placement: .primaryAction) {
                    AccountInboxBulkActionBar(model: model)
                }
            #endif
        } else {
            // Board 40: filter and "…" share one glass pill (no spacer between
            // them). Select lives in the "…", as on every other list.
            ToolbarItemGroup(placement: .primaryAction) {
                if model.canFilter { filterMenu }
                WorkListMoreMenu {
                    if model.canSelectItems {
                        Button(action: model.beginSelection) {
                            Label("Select", systemImage: "checklist")
                        }
                    }
                    Button {
                        showingPreferences = true
                    } label: {
                        Label("Inbox Settings on AO3", systemImage: "gearshape")
                    }
                }
                .labelStyle(.iconOnly)
            }
        }
    }

    private var actionErrorBinding: Binding<Bool> {
        Binding(
            get: { model.actionError != nil },
            set: { if !$0 { model.clearActionError() } }
        )
    }
}
