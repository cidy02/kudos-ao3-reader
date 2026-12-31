import SwiftData
import SwiftUI

private enum AuthorProfileContentDestination: Hashable {
    case tab(AO3AuthorProfileTab)
    case mostKudos

    var tab: AO3AuthorProfileTab {
        switch self {
        case let .tab(tab): tab
        case .mostKudos: .works
        }
    }

    var initialWorksSort: AO3WorksSort? {
        self == .mostKudos ? .mostKudos : nil
    }
}

struct AuthorProfileView: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(PrivacyGate.self) private var gate
    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var theme
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var model: AO3AuthorProfileModel
    @State private var pacingWait = AO3PacingWaitToken()
    /// The selected tab's rows. Their skeleton starts with the page's own.
    @State private var contentHandoff = LoadingHandoffModel()
    @State private var overviewHandoffs = AuthorOverviewHandoffs()
    @ScaledMetric(relativeTo: .body) private var skeletonScale: CGFloat = 1
    @State private var expandAll = false
    /// Your Works only. Migrated once from `authorProfile.displayMode`, which
    /// other author lists no longer read.
    @AppStorage(WorkListKeys.yourWorksArrangement) private var yourWorksArrangement: WorkListArrangement = .list
    @AppStorage(WorkListKeys.authorListsShowSummaries) private var showSummaries = true
    @State private var bulkSelection = RemoteWorkSelectionController()
    /// 1bn: pushed rather than presented, so the bulk form gets a real back stack.
    @State private var isBulkEditing = false
    /// The toolbar "+" on your own Works — Add lives there on every list of
    /// your own things (queues, collections).
    @State private var isCreatingWork = false
    @State private var isShowingStats = false
    /// Which group the bulk bar's button opens the form on.
    @State private var bulkEditFocus: EditMultipleWorksView.Focus?
    /// 1bn's bulk Delete: the works named in the alert, fixed when it opened,
    /// with the session they were selected under.
    @State private var pendingBulkDelete: (works: [AO3WorkSummary], generation: Int)?
    @State private var isBulkDeleting = false
    /// 1u's swipe actions. Edit / Tags / Chapter push; Delete confirms first.
    @State private var pendingOwnWorkAction: AO3OwnWorkAction?
    /// With the session it was asked under, as `pendingBulkDelete`.
    @State private var pendingDeleteWork: (id: Int, title: String, generation: Int)?
    @State private var deleteErrorMessage: String?
    @State private var confirmingUnsubscribe = false
    /// Haptic triggers bumped by `toggleSubscription()` from the write's outcome, never from the
    /// header's `isSubscribed` (which also changes whenever the page loads).
    @State private var subscriptionSuccesses = 0
    @State private var subscriptionFailures = 0
    /// Signed-out Mute/Block/Subscribe — same prompt for all profile write actions.
    @State private var showingLoginRequired = false
    @State private var showingLogin = false
    /// Resume after the login sheet succeeds (cleared on cancel / failed login).
    @State private var pendingAuthAction: PendingAuthAction?
    @State private var dashboardDestination: AuthorProfileContentDestination?
    /// The works sort-and-refine panel, opened from the toolbar Filter.
    @State private var showingWorksFilters = false
    @State private var isShowingDrafts = false
    /// The Series tab's swipe Edit / Reorder (BUG-15: registered here, not in the List).
    @State private var editingSeries: AO3SeriesSummary?
    @State private var reorderingSeries: AO3SeriesSummary?
    /// Nav bar title. Account's **My Dashboard** reuses this surface for the
    /// signed-in user's home (`/users/:login`) under the title "Dashboard".
    private let navigationTitle: String
    private let showsDashboard: Bool
    private let isContentDestination: Bool

    /// `initialTab` lets Account's Writing scope open this surface directly on
    /// Works (1u) or Series (1w) rather than on whichever tab the model defaults
    /// to. Without it a row named "Series" opened a screen showing works.
    init(
        route: AO3AuthorRoute,
        navigationTitle: String = "Author",
        initialTab: AO3AuthorProfileTab? = nil,
        initialWorksSort: AO3WorksSort? = nil,
        showsDashboard: Bool = false,
        preloadedWorksHTML: String? = nil,
        onWorksPageOneLoaded: (@MainActor () -> Void)? = nil,
        /// A test's pages, in place of AO3's.
        pageLoader: AO3AuthorProfileModel.PageLoader? = nil
    ) {
        isContentDestination = initialTab != nil
        let overviewMode = !showsDashboard && initialTab == nil
        let model = AO3AuthorProfileModel(
            route: route,
            dashboardOnly: showsDashboard,
            overviewMode: overviewMode,
            pageLoader: pageLoader,
            preloadedWorksHTML: preloadedWorksHTML,
            onWorksPageOneLoaded: onWorksPageOneLoaded
        )
        if let initialTab { model.applyInitialTab(initialTab) }
        if let initialWorksSort { model.applyInitialWorksSort(initialWorksSort) }
        _model = State(initialValue: model)
        self.navigationTitle = navigationTitle
        self.showsDashboard = showsDashboard
    }

    var body: some View {
        page
        .modifier(
            AuthorScreenTitleChrome(
                isOverview: isOverview,
                overviewTitle: model.route.displayName,
                pushedTitle: screenTitle,
                selectionTitle: bulkSelection.isSelecting
                    ? "\(bulkSelection.selected(in: model.works).count) selected"
                    : nil,
                isOverviewLoaded: headerLanding == .loaded
            )
        )
            .toolbar { toolbarContent }
            .navigationDestination(item: $dashboardDestination) { destination in
                AuthorProfileView(
                    route: model.route,
                    navigationTitle: destination.tab.rawValue,
                    initialTab: destination.tab,
                    initialWorksSort: destination.initialWorksSort
                )
            }
            .navigationDestination(isPresented: $isBulkEditing) { bulkEditDestination }
            #if DEBUG
            .task { await applyAuthorDebugShot() }
            #endif
            .navigationDestination(isPresented: $isCreatingWork) {
                WritingWorkDestination(workID: nil) { Task { await model.refresh(auth: auth) } }
            }
            .navigationDestination(isPresented: $isShowingStats) { WritingStatsView() }
            .navigationDestination(isPresented: $isShowingDrafts) { WritingDraftsView() }
            .navigationDestination(item: $editingSeries) { SeriesEditDestination(series: $0) }
            .navigationDestination(item: $reorderingSeries) {
                SeriesReorderDestination(seriesID: $0.id, seriesTitle: $0.title)
            }
            .navigationDestination(item: ownWorkPushBinding) { action in
                ownWorkDestination(action)
                    .environment(\.writingOtherWorks, WritingOtherWorkTags.sources(from: model.works))
            }
            // A centred alert: only a row's swipe asks this, and the swipe button is gone by then.
            .alert(
                "Delete “\(deleteQuestionTitle)”?",
                isPresented: deleteConfirmationBinding,
                // Handed to the button: the tap closes the alert, and so clears the state, first.
                presenting: pendingDeleteWork
            ) { pending in
                Button("Delete on AO3", role: .destructive) { confirmDeleteWork(pending) }
                Button("Cancel", role: .cancel) { pendingDeleteWork = nil }
            } message: { _ in
                Text("This permanently removes the work and its chapters, kudos, comments and bookmarks "
                    + "from AO3 for everyone.")
            }
            .modifier(OwnWorksBulkDelete(
                pending: $pendingBulkDelete, isDeleting: $isBulkDeleting, errorMessage: $deleteErrorMessage
            ) {
                bulkSelection.exitSelectMode()
                await model.refresh(auth: auth)
            })
            .alert("Couldn’t delete", isPresented: deleteErrorBinding) {
                Button("OK") { deleteErrorMessage = nil }
            } message: {
                Text(deleteErrorMessage ?? "AO3 refused the delete.")
            }
            .remoteWorkSelectionChrome(bulkSelection)
            .sheet(isPresented: $showingLogin, onDismiss: {
                Task { await resumePendingAuthActionIfNeeded() }
            }) {
                AO3LoginView()
            }
            .sensoryFeedback(.success, trigger: subscriptionSuccesses)
            .sensoryFeedback(.error, trigger: subscriptionFailures)
            .alert("AO3 Profile", isPresented: actionMessagePresented) {
                Button("OK", role: .cancel) { model.clearActionMessage() }
            } message: {
                Text(model.actionMessage ?? "")
            }
            .alert("Log in to AO3", isPresented: $showingLoginRequired) {
                Button("Cancel", role: .cancel) { pendingAuthAction = nil }
                Button("Log In") {
                    // Present the login sheet after the alert finishes dismissing.
                    // Simultaneous alert-dismiss + sheet-present can drop the sheet
                    // on some iOS versions before the user ever submits credentials.
                    //
                    // This sleep is deliberately NOT convertible to a completion
                    // signal, unlike the Comments sheet cases in this same wave
                    // (T-139/UI-8). `.sheet`/`.fullScreenCover` take an `onDismiss:`
                    // closure that fires when the dismiss transition genuinely
                    // finishes; `.alert` has no such parameter, and there is no
                    // other SwiftUI event for "this alert is gone". `onChange` on
                    // the alert's own `isPresented` binding is NOT a substitute —
                    // SwiftUI clears that binding to *begin* the dismissal, so the
                    // handler runs about a frame after the tap with the alert still
                    // animating away, i.e. it removes the wait rather than deriving
                    // it. That was tried here and reverted. Until a real signal
                    // exists, the tested duration stays.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        showingLogin = true
                    }
                }
            } message: {
                Text("Log in to your AO3 account to do this.")
            }
            // Centered alert (same style as "Log in to AO3"), not an action sheet.
            .alert(
                model.pendingModerationForm?.title ?? "Confirm",
                isPresented: moderationConfirmPresented
            ) {
                Button(
                    model.pendingModerationForm?.submitLabel ?? "Confirm",
                    role: (model.pendingModerationForm?.kind.isUndo ?? false) ? nil : .destructive
                ) {
                    // Snapshot is held on the model — alert dismiss clears `pending`
                    // before this Task runs.
                    Task { await model.confirmPendingModeration(auth: auth) }
                }
                Button(model.pendingModerationForm?.cancelLabel ?? "Cancel", role: .cancel) {
                    model.cancelPendingModeration()
                }
            } message: {
                if let form = model.pendingModerationForm {
                    Text(form.message)
                }
            }
            .onAppear(perform: migrateYourWorksArrangement)
            .onChange(of: authenticationScope, initial: true) { _, _ in
                bulkSelection.exitSelectMode()
                model.overviewWaitIDs = overviewHandoffs.waitIDs
                paced { model.activate(auth: auth) }
            }
            .onDisappear {
                model.cancel()
            }
            // Back from a work opened while the page was still loading.
            .onAppear { paced { model.resumeInterruptedLoad(auth: auth) } }
    }
}

/// Profile write action to continue after a successful login from the signed-out prompt.
private enum PendingAuthAction: Equatable {
    case subscribe
    case moderation(AO3AuthorWebAction.Kind)
}

private extension AuthorProfileView {
    private var authenticationScope: String {
        showsDashboard
            ? AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
            : AO3AuthorProfileFetcher.authenticationScope(for: auth)
    }

    private var isOverview: Bool { !showsDashboard && !isContentDestination }

    /// The model starts its own task, which inherits this screen's pacing token.
    private func paced(_ start: () -> Void) {
        AO3PacingWaitScope.$tokenID.withValue(pacingWait.id, operation: start)
    }

    private func selectScope(_ route: AO3AuthorRoute) {
        bulkSelection.exitSelectMode()
        paced { model.selectScope(route, auth: auth) }
    }

    private var headerLanding: LoadingHandoffPhase {
        AuthorProfileLoading.header(model.headerPhase, hasHeader: model.header != nil)
    }

    /// The dashboard and the overview draw their rows from the author's own page, so
    /// they have no list of their own to wait for.
    private var contentLanding: LoadingHandoffPhase {
        guard !showsDashboard, !isOverview else { return .loaded }
        return AuthorProfileLoading.content(
            model.contentPhase, isEmpty: currentContentIsEmpty, header: headerLanding
        )
    }

    /// Remembered for your own lists only. Another author's would each need a key.
    private var contentCountKey: String? {
        guard isOwnProfile, isContentDestination, model.selectedTab != .about else { return nil }
        return "yourWorks.\(model.selectedTab.rawValue)"
    }

    private var sectionHandoff: AuthorSectionHandoff {
        let tab = model.selectedTab
        return AuthorSectionHandoff(
            model: contentHandoff,
            phase: contentLanding,
            // One long row: AO3 bios have no usual length.
            count: tab == .about ? 1 : contentHandoff.skeletonCount(
                key: contentCountKey, rowHeight: AuthorTabRowSkeleton.rowHeight(for: tab) * skeletonScale
            ),
            tab: tab
        )
    }

    private var skeletonShape: AO3AuthorProfileSkeleton.Shape {
        if usesAccountHeader { return .account }
        return isOverview ? .overview(showsActions: !isOwnProfile && !model.route.isOrphanAccount) : .hero
    }

    /// The wash is behind the skeleton too, so the fade is between two sets of rows
    /// on one ground and not between two grounds.
    private var page: some View {
        LoadingHandoff(
            phase: headerLanding,
            sectionName: "Author",
            layout: .list,
            waitingOnAO3: pacingWait.isWaiting,
            // A list is not there until its rows are: they say so.
            announces: showsDashboard || isOverview,
            countKey: contentCountKey,
            refreshWaiting: { pacingWait.refresh() },
            skeleton: { AO3AuthorProfileSkeleton(shape: skeletonShape, tab: model.selectedTab) },
            content: { profileList },
            failure: { failurePage },
            empty: { EmptyView() }
        )
        .modifier(AuthorContentHandoffs(
            content: contentHandoff,
            contentPhase: contentLanding,
            tab: model.selectedTab,
            countKey: contentCountKey,
            rowCount: contentRowCount,
            overview: isOverview ? overviewHandoffs : nil,
            model: model,
            pacingWait: pacingWait
        ))
        .environment(\.authorPageWait, pacingWait)
        .subjectScreenWash(
            palette: washesInAuthorColor ? authorPalette : theme.scopePalette,
            role: washesInAuthorColor ? .subjectWash : .grouped
        )
    }

    private var washesInAuthorColor: Bool { isOverview && headerLanding != .failed }

    private var contentRowCount: Int {
        switch model.selectedTab {
        // Hidden works draw no row, so they are neither announced nor remembered.
        case .works, .gifts:
            model.works.count { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
        case .series: model.series.count
        case .bookmarks: model.bookmarks.count
        case .about: 1
        }
    }

    @ViewBuilder
    private var failurePage: some View {
        if case let .failed(message) = model.headerPhase {
            failedProfileView(message)
        } else {
            unavailableView
        }
    }

    /// The author's page, or on the overview their About, could not be read again.
    /// A list tab says so in its own section.
    private var refreshFailure: String? {
        AuthorProfileLoading.refreshFailure(model.headerPhase, hasContent: model.header != nil)
            ?? (isOverview
                ? AuthorProfileLoading.refreshFailure(model.contentPhase, hasContent: model.about != nil) : nil)
    }

    private var unsubscribeQuestion: AuthorUnsubscribeQuestion {
        AuthorUnsubscribeQuestion(isPresented: $confirmingUnsubscribe) {
            Task { await toggleSubscription() }
        }
    }

    /// Own works and gifts, on the pushed list. The dashboard's recent works
    /// stay an author list.
    private var isYourWorksList: Bool {
        isOwnProfile && !showsDashboard && !isOverview
            && (model.selectedTab == .works || model.selectedTab == .gifts)
    }

    private var isOwnWorksOrSeries: Bool {
        isOwnProfile && !showsDashboard && !isOverview
            && (model.selectedTab == .works || model.selectedTab == .series || model.selectedTab == .gifts)
    }

    private var showsYourWorksGrid: Bool {
        isYourWorksList && yourWorksArrangement == .grid && !bulkSelection.isSelecting
    }

    /// Copies a stored author Ledger/Detailed/Compact choice onto Your Works
    /// once. The old key stays.
    private func migrateYourWorksArrangement() {
        let resolved = WorkListLayoutMigration.resolve(
            arrangementKey: WorkListKeys.yourWorksArrangement,
            legacyDisplayModeKey: WorkListKeys.authorProfileDisplayMode
        )
        if yourWorksArrangement != resolved {
            yourWorksArrangement = resolved
        }
    }

    private var authorPalette: SubjectPalette {
        theme.appTheme.subjectPalette(hue: CoverArt.hue(for: model.route.username))
    }

    private var profileList: some View {
        Group {
            if showsYourWorksGrid {
                yourWorksGridPage
            } else {
                authorList
            }
        }
        .refreshable { await model.refresh(auth: auth) }
        .onChange(of: auth.lastSeriesWrite) { _, write in
            guard write != nil, isOwnProfile else { return }
            Task { await model.refresh(auth: auth) }
        }
        .filterPanelPresentation(isPresented: $showingWorksFilters) {
            AO3AuthorWorksFilterPanel(model: model, onWillChange: bulkSelection.exitSelectMode) {
                showingWorksFilters = false
            }
        }
    }

    /// Grid cannot host its covers inside a List cell. The header, scope and
    /// fandom rail use their scroll forms; selecting returns to the list.
    private var yourWorksGridPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                accountHeader
                if let refreshFailure {
                    RefreshFailedNotice(message: refreshFailure) { paced { model.retry(auth: auth) } }
                        .padding(.horizontal, SubjectMetrics.accountGutter)
                }
                if model.isShowingStaleCache {
                    Label("Showing cached AO3 data", systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                        .padding(.horizontal, SubjectMetrics.accountGutter)
                }
                AO3AuthorWorksScopeSection(
                    model: model,
                    layout: .scroll,
                    showsScopes: isOwnProfile,
                    onWillChange: bulkSelection.exitSelectMode,
                    usesToolbarFilter: true
                )
                AO3AuthorFandomFilterSection(
                    model: model, onWillChange: bulkSelection.exitSelectMode, layout: .scroll
                )
                contentRows
            }
            .padding(.bottom, 12)
        }
    }

    private var authorList: some View {
        List {
            if let refreshFailure {
                RefreshFailedNotice(message: refreshFailure) { paced { model.retry(auth: auth) } }
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.accountGutter)
            }
            if usesAccountHeader {
                accountHeader
            } else if isOverview {
                AuthorProfileOverviewHeader(
                    model: model,
                    isOwnProfile: isOwnProfile,
                    muteAction: muteAction,
                    blockAction: blockAction,
                    onSubscription: subscriptionTapped,
                    onModeration: moderationTapped,
                    onSelectScope: { route in paced { model.selectScope(route, auth: auth) } },
                    unsubscribe: unsubscribeQuestion
                )
            } else {
                Section {
                    if let header = model.header {
                        AO3AuthorHero(
                            header: header,
                            route: model.route,
                            profileTitle: model.about?.profileTitle ?? "",
                            isOwnProfile: isOwnProfile,
                            isPerformingSubscription: model.isPerformingSubscription,
                            isPerformingModeration: model.isPerformingModeration,
                            muteAction: muteAction,
                            blockAction: blockAction,
                            onSubscription: subscriptionTapped,
                            onModerationAction: moderationTapped,
                            unsubscribe: unsubscribeQuestion
                        )
                        .cardRow()
                    }
                }
            }

            if !usesAccountHeader, !isOverview, let header = model.header, header.pseuds.count > 1 {
                Section {
                    pseudSelector(header.pseuds)
                        .cardRow()
                }
            }

            if model.isShowingStaleCache {
                Section {
                    Label("Showing cached AO3 data", systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                        .cardRow()
                }
            }

            if showsDashboard, let header = model.header {
                AO3DashboardSections(
                    header: header,
                    route: model.route,
                    expandAll: expandAll,
                    showsSummary: showSummaries,
                    onSeeAll: { dashboardDestination = .tab($0) }
                )
            } else if isOverview {
                AuthorProfileOverviewSections(
                    model: model,
                    onSeeAll: { dashboardDestination = .tab($0) },
                    onSeeAllMostKudos: { dashboardDestination = .mostKudos },
                    onOpenFandom: { fandom in
                        if let url = fandom.url { router.open(url) }
                    },
                    handoffs: overviewHandoffs
                )
            } else {
                AO3AuthorWorksScopeSection(
                    model: model,
                    // Same gate as showsPerformance below, for the same reason:
                    // 1u is the own-works screen, and deriving this from the
                    // model rather than a host flag means no future caller can
                    // switch a stranger's profile onto their Gifts by mistake.
                    showsScopes: isOwnProfile,
                    onWillChange: bulkSelection.exitSelectMode,
                    usesToolbarFilter: true
                )
                AO3AuthorFandomFilterSection(model: model, onWillChange: bulkSelection.exitSelectMode)
                contentRows
            }
        }
        .cardList()
    }

    private var usesAccountHeader: Bool { showsDashboard || (isOwnProfile && isContentDestination) }

    private var accountHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Board 41's "Posting as" sits above the counts line, which keeps its
            // works · words · kudos facts.
            let postingLine = isOwnWorksOrSeries ? postingPseud : nil
            if let postingLine {
                Text("Posting as \(postingLine)")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .padding(.horizontal, SubjectMetrics.accountGutter)
            }
            // Before the counts load the subtitle is just the name; under "Posting as"
            // that would print the same name twice.
            if let subtitle = accountSubtitle, subtitle != postingLine {
                SubjectPageFact(subtitle, gutter: SubjectMetrics.accountGutter)
            }
            if let header = model.header, !header.pseuds.isEmpty {
                pseudSelector(header.pseuds)
                    .padding(.horizontal, SubjectMetrics.accountGutter)
            }
            if isOwnWorksOrSeries {
                YourWorksSegmentControl(
                    currentTab: model.selectedTab,
                    worksCount: yourWorksCountText,
                    seriesCount: yourSeriesCountText,
                    draftsCount: yourDraftsCountText,
                    onSelectTab: { tab in
                        paced { model.selectTab(tab, auth: auth) }
                    },
                    onSelectDrafts: {
                        isShowingDrafts = true
                    }
                )
                .padding(.horizontal, SubjectMetrics.accountGutter)
            }
        }
        .pageBodyRow(top: 12, gutter: 0)
    }

    private var postingPseud: String? {
        if let pseud = model.route.pseud, !pseud.isEmpty { return pseud }
        if let pseud = auth.preferredPostingPseudName, !pseud.isEmpty { return pseud }
        if let username = auth.username, !username.isEmpty { return username }
        return nil
    }

    private var yourWorksCountText: String? {
        if let count = model.header?.listCount(for: .works, route: model.route) {
            return count.formatted()
        }
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        if let cached = AO3AccountListCountsCache.shared.count(for: .myWorks, authenticationScope: scope)?.displayText {
            return cached
        }
        if !model.works.isEmpty {
            return model.works.count.formatted()
        }
        return nil
    }

    private var yourSeriesCountText: String? {
        if let count = model.header?.listCount(for: .series, route: model.route) {
            return count.formatted()
        }
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        if let cached = AO3AccountListCountsCache.shared.count(for: .series, authenticationScope: scope)?.displayText {
            return cached
        }
        if !model.series.isEmpty {
            return model.series.count.formatted()
        }
        if let count = model.header?.recentSeries?.count, count > 0 {
            return count.formatted()
        }
        return nil
    }

    private var yourDraftsCountText: String? {
        if let count = model.header?.draftsListCount() {
            return count.formatted()
        }
        let scope = AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        if let cached = AO3AccountListCountsCache.shared.count(for: .drafts, authenticationScope: scope)?.displayText {
            return cached
        }
        return nil
    }

    private var accountSubtitle: String? {
        if showsDashboard {
            // Joined lives on About, not this page. Don't fetch a profile just
            // for the artboard's date, or invent invitation totals. Pseuds are
            // already parsed on the dashboard header, so that count is real.
            var parts = model.route.pseud.map { _ in ["Pseud of \(model.route.username)"] } ?? []
            if let count = model.header?.pseuds.count, count > 1 {
                parts.append("\(count) pseuds")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        // AO3AccountListCountsCache holds the count for the plain works index.
        // Under "In collections" or "Gifts" the list on screen is a different
        // one, so the count would caption the wrong thing — drop it rather than
        // print a figure that does not describe what is below it.
        guard isOwnProfile, model.route.pseud == nil,
              model.worksScope == .works,
              let kind = AO3DashboardSections.listKind(for: model.selectedTab),
              let stored = AO3AccountListCountsCache.shared.count(
                  for: kind,
                  authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
              ),
              let count = stored.displayText else { return model.route.displayName }
        // 1az's hero line for an account with none: "No series yet", where a
        // count would read "0 series · <name>".
        if model.selectedTab == .series, stored.exact == 0 { return "No series yet" }
        // 1u's hero is "12 works · 248,400 words · 3,812 kudos". Words and kudos
        // come from /users/:id/stats and exist only for the signed-in account,
        // so on anyone else's page — and before the fetch lands — this stays the
        // count and the name it has always been rather than showing blanks.
        var parts = ["\(count) \(scopeNoun(stored.exact))"]
        if model.selectedTab == .series {
            parts += Self.seriesTallyParts(model.series, isPartial: model.hasMore)
        }
        if model.selectedTab == .works, let stats = model.stats {
            if let words = stats.wordCount {
                parts.append("\(words.formatted()) words")
            }
            if let kudos = stats.kudos {
                parts.append("\(kudos.formatted()) kudos")
            }
        }
        if parts.count > 1 { return parts.joined(separator: " · ") }
        return "\(parts[0]) · \(model.route.displayName)"
    }

    /// The tab's own name is always the plural — "Works", "Bookmarks" — so an
    /// account with one work read "1 works". Spelled out per case rather than
    /// trimming an "s", because "series" is both forms and would lose one.
    ///
    /// Only an exact 1 singularises: a lower bound is rendered "100+", which is
    /// never one of anything.
    private func scopeNoun(_ exact: Int?) -> String {
        switch model.selectedTab {
        case .works: exact == 1 ? "work" : "works"
        case .series: "series"
        case .bookmarks: exact == 1 ? "bookmark" : "bookmarks"
        case .gifts: exact == 1 ? "gift" : "gifts"
        case .about: "about"
        }
    }

    private func pseudSelector(_ pseuds: [AO3AuthorPseud]) -> some View {
        // The chosen pseud under the label at the accessibility sizes: beside it the label
        // broke in the middle ("Sc / ope") and the pseud was cut to "Ave…".
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label("Scope", systemImage: "person.2")
                .foregroundStyle(.secondaryInk)
            Spacer(minLength: 8)
            Menu {
                if let allPseuds = AO3AuthorRoute(username: model.route.username) {
                    Button {
                        selectScope(allPseuds)
                    } label: {
                        Label(
                            "All Pseuds",
                            systemImage: model.route.pseud == nil ? "checkmark" : "person.2"
                        )
                    }
                }
                ForEach(pseuds) { pseud in
                    Button {
                        selectScope(pseud.route)
                    } label: {
                        Label(
                            pseud.name,
                            systemImage: model.route == pseud.route ? "checkmark" : "person"
                        )
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(model.route.pseud ?? "All Pseuds")
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.tint)
                .frame(minHeight: 44)
            }
            .accessibilityLabel("Author scope")
            .accessibilityValue(model.route.pseud ?? "All Pseuds")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var contentRows: some View {
        switch model.selectedTab {
        case .works, .gifts:
            AO3AuthorWorksSection(
                model: model,
                expandAll: expandAll,
                arrangement: isYourWorksList ? yourWorksArrangement : nil,
                showsSummary: showSummaries,
                isSelecting: bulkSelection.isSelecting,
                selection: bulkSelection.selection,
                onToggleSelection: bulkSelection.toggle,
                // Artboard 1y is the Dashboard, which is this view pointed at
                // yourself. Gating on `isOwnProfile` rather than on a flag the
                // Dashboard passes means no future caller can turn a stranger's
                // per-work kudos and hits on by mistake.
                showsPerformance: isOwnProfile,
                // 1u's swipe actions, on the same gate: AO3 refuses every one of
                // them on someone else's work, so the swipe does not exist there.
                onOwnWorkAction: ownWorkActionHandler,
                // 1v's sheet edits these; the section applies them where
                // `model.works` enters the merge, so the rows, the adult-content
                // check and the count line all narrow together. Held on the model
                // rather than here because `AO3AuthorWorksScopeSection` owns the
                // sheet and this view is at the type checker's limit.
                filters: model.worksFilters,
                handoff: sectionHandoff
            )
        case .series:
            AO3AuthorSeriesSection(
                model: model,
                showsNewSeriesOnAO3: isOwnProfile,
                editingSeries: $editingSeries,
                reorderingSeries: $reorderingSeries,
                handoff: sectionHandoff
            )
        case .bookmarks:
            AO3AuthorBookmarksSection(model: model, expandAll: expandAll, handoff: sectionHandoff)
        case .about:
            aboutRows
        }
    }

    @ViewBuilder
    private var aboutRows: some View {
        let handoff = sectionHandoff
        if handoff.phase == .loading {
            // Named as the section that takes its place, so the heading stays put.
            Section("Bio") { AuthorTabSkeletonRows(handoff: handoff, landed: 1) }
        } else if let about = model.about {
            if let message = AuthorProfileLoading.refreshFailure(model.contentPhase, hasContent: true) {
                AuthorContentRefreshNotice(model: model, message: message)
            }
            Section("Bio") {
                Group {
                    if about.bio.isEmpty {
                        Text("This user has not added a bio.")
                            .foregroundStyle(.secondaryInk)
                    } else {
                        AO3RichTextView(document: about.bio)
                    }
                }
                .modifier(AuthorSectionFade(handoff: handoff, index: 0))
                .cardRow()
            }

            if !about.pseuds.isEmpty {
                Section("Pseuds") {
                    ForEach(about.pseuds) { pseud in
                        Button {
                            selectScope(pseud.route)
                        } label: {
                            HStack {
                                Label(pseud.name, systemImage: "person")
                                Spacer()
                                if model.route == pseud.route {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .cardRow()
                    }
                }
            }

            Section("Account") {
                if let pseud = model.route.pseud {
                    LabeledContent("Selected Pseud", value: pseud).cardRow()
                }
                let joined = about.displayJoinedDate()
                if !joined.isEmpty {
                    LabeledContent("Joined", value: joined).cardRow()
                }
                if let userID = about.userID {
                    LabeledContent("User ID", value: userID.formatted()).cardRow()
                }
            }
        } else {
            Section("About") {
                AO3AuthorContentMessage(
                    model: model,
                    emptyTitle: "Profile details unavailable",
                    emptyMessage: "Kudos could not read this AO3 profile page.",
                    emptySymbol: "person.text.rectangle",
                    handoff: handoff
                )
            }
        }
    }
}

private extension AuthorProfileView {

    private var isOwnProfile: Bool {
        auth.username?.localizedCaseInsensitiveCompare(model.route.username) == .orderedSame
    }

    /// 1bn is AO3's `/users/<name>/works/edit_multiple` — your own works only, and
    /// only the Works tab. Bookmarks and Series select the same way but have no
    /// bulk editor behind them.
    private var showsBulkEdit: Bool {
        isOwnProfile && auth.isLoggedIn && model.selectedTab == .works
    }

    /// Edit / Tags / Chapter push; Delete is filtered out here and routed to the
    /// confirmation instead, so a destructive swipe can never navigate straight
    /// into doing the thing.
    private var ownWorkPushBinding: Binding<AO3OwnWorkAction?> {
        Binding(
            get: {
                if case .delete = pendingOwnWorkAction { return nil }
                return pendingOwnWorkAction
            },
            set: { pendingOwnWorkAction = $0 }
        )
    }

    private var deleteConfirmationBinding: Binding<Bool> {
        Binding(
            get: { pendingDeleteWork != nil },
            set: { if !$0 { pendingDeleteWork = nil } }
        )
    }

    private var deleteErrorBinding: Binding<Bool> {
        Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )
    }

    @ViewBuilder
    private func ownWorkDestination(_ action: AO3OwnWorkAction) -> some View {
        switch action {
        case let .edit(workID):
            WritingWorkDestination(workID: workID) { Task { await model.refresh(auth: auth) } }
        case let .tags(workID, title):
            WritingTagsDestination(workID: workID, workTitle: title) {
                Task { await model.refresh(auth: auth) }
            }
        case let .chapter(workID, title, rating):
            WritingChapterDestination(workID: workID, workTitle: title, workRating: rating) {
                Task { await model.refresh(auth: auth) }
            }
        case .delete:
            // Never reached: `ownWorkPushBinding` filters delete out.
            EmptyView()
        }
    }

    /// Spelled out with its type rather than inlined as
    /// `showsBulkEdit ? handleOwnWorkAction : nil`: a ternary producing an
    /// optional closure inside that call is what made the type checker give up
    /// with "failed to produce diagnostic for expression".
    private var ownWorkActionHandler: ((AO3OwnWorkAction) -> Void)? {
        guard showsBulkEdit else { return nil }
        return handleOwnWorkAction
    }

    /// Delete forks to the confirmation; everything else becomes a push.
    private func handleOwnWorkAction(_ action: AO3OwnWorkAction) {
        if case let .delete(workID, title) = action {
            pendingDeleteWork = (id: workID, title: title, generation: auth.sessionGeneration)
        } else {
            pendingOwnWorkAction = action
        }
    }

    /// Covered again while the question is up, the work is no longer named.
    private var deleteQuestionTitle: String {
        guard let pending = pendingDeleteWork else { return "this work" }
        guard let work = model.works.first(where: { $0.id == pending.id }) else { return pending.title }
        return OwnWorksBulkBar.displayTitle(work, isConcealed: gate.isConcealed(work, enabled: hideMature))
    }

    private func confirmDeleteWork(_ pending: (id: Int, title: String, generation: Int)) {
        pendingDeleteWork = nil
        Task {
            guard auth.sessionGeneration == pending.generation else {
                deleteErrorMessage = "Your AO3 session changed, so nothing was deleted."
                return
            }
            do {
                _ = try await auth.deleteWork(workID: pending.id)
                await model.refresh(auth: auth)
            } catch {
                deleteErrorMessage = UserFacingError.message(for: error)
            }
        }
    }

    #if DEBUG
    /// Opens the author-page shot once the profile's own data is in.
    private func applyAuthorDebugShot() async {
        if DebugLaunchRoute.takeSheet("authorabout") {
            dashboardDestination = .tab(.about)
            return
        }
        if DebugLaunchRoute.takeSheet("authorbookmarks") {
            dashboardDestination = .tab(.bookmarks)
            return
        }
        if DebugLaunchRoute.takeSheet("authorworksfilter") {
            showingWorksFilters = true
            return
        }
        guard DebugLaunchRoute.wantsSheet("bulkedit") else { return }
        for _ in 0..<40 {
            if !model.works.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard !model.works.isEmpty, DebugLaunchRoute.takeSheet("bulkedit") else { return }
        for work in model.works.prefix(2) { bulkSelection.selection.insert(work.id) }
        isBulkEditing = true
    }
    #endif

    /// Resolved when the push happens, so it acts on the live selection rather
    /// than whatever was selected when the toolbar was built.
    @ViewBuilder
    private var bulkEditDestination: some View {
        let ids = bulkSelection.selected(in: model.works).map(\.id)
        if ids.isEmpty {
            ContentUnavailableView(
                "Nothing selected",
                systemImage: "square.and.pencil",
                description: Text("Choose the works to edit, then try again.")
            )
        } else {
            WritingBulkEditDestination(workIDs: ids, focus: bulkEditFocus) {
                Task { await model.refresh(auth: auth) }
            }
        }
    }

    private func subscriptionTapped() {
        guard auth.isLoggedIn else {
            pendingAuthAction = .subscribe
            showingLoginRequired = true
            return
        }
        guard let form = model.header?.subscriptionForm else { return }
        if form.isSubscribed {
            confirmingUnsubscribe = true
        } else {
            Task { await toggleSubscription() }
        }
    }

    /// Subscribe / unsubscribe, then buzz on the outcome: success when the reloaded header shows the
    /// flipped state, error when it does not.
    private func toggleSubscription() async {
        guard let before = model.header?.subscriptionForm?.isSubscribed else { return }
        await model.toggleSubscription(auth: auth)
        if model.header?.subscriptionForm?.isSubscribed == !before {
            subscriptionSuccesses += 1
        } else {
            subscriptionFailures += 1
        }
    }

    private func moderationTapped(_ action: AO3AuthorWebAction) {
        guard auth.isLoggedIn else {
            pendingAuthAction = .moderation(action.kind)
            showingLoginRequired = true
            return
        }
        Task { await model.beginModeration(action: action, auth: auth) }
    }

    /// After the login sheet closes: if the user signed in, refresh the profile
    /// (signed-in forms/actions) and continue Mute / Block / Subscribe.
    ///
    /// The login sheet can disappear while automatic sign-in is still running
    /// (SwiftUI presentation glitches). Wait briefly for that attempt so we
    /// don't drop a Mute/Block/Subscribe that the user already asked for.
    private func resumePendingAuthActionIfNeeded() async {
        guard let pending = pendingAuthAction else { return }
        if auth.status == .signingIn {
            for _ in 0..<100 where auth.status == .signingIn {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard auth.isLoggedIn else {
            pendingAuthAction = nil
            return
        }
        pendingAuthAction = nil
        // Header was loaded signed-out; pull signed-in subscription form + action URLs.
        await model.refresh(auth: auth)
        switch pending {
        case .subscribe:
            guard let form = model.header?.subscriptionForm else { return }
            if form.isSubscribed {
                confirmingUnsubscribe = true
            } else {
                await toggleSubscription()
            }
        case let .moderation(kind):
            let actions = (model.header?.actions ?? []) + (model.about?.actions ?? [])
            guard let action = actions.first(where: { $0.kind == kind }) else { return }
            await model.beginModeration(action: action, auth: auth)
        }
    }

    private var moderationConfirmPresented: Binding<Bool> {
        Binding(
            get: { model.pendingModerationForm != nil },
            // Dismiss-only: SwiftUI writes `false` here *before* running the
            // tapped button's action, so this must not clear the submit
            // snapshot — that made Confirm a silent no-op. The Cancel button
            // (and only it) calls `cancelPendingModeration()` to drop both.
            set: { if !$0 { model.moderationAlertDidDismiss() } }
        )
    }

    private var unavailableView: some View {
        ContentUnavailableView {
            Label("Author unavailable", systemImage: "person.slash")
        } description: {
            Text("AO3 could not find this user or pseud. It may have been renamed or deleted.")
        } actions: {
            Button("Open on AO3") { router.open(model.route.dashboardURL) }
        }
    }

    private func failedProfileView(_ message: String) -> some View {
        List {
            Section { failureHeader }
            Section {
                AO3ProfileMessageRow(
                    title: "Couldn't load author",
                    systemImage: model.headerFailureSystemImage,
                    message: message,
                    actionTitle: "Try Again",
                    action: { paced { model.retry(auth: auth) } }
                )
                .cardRow()
            }
        }
        .cardList()
    }

    @ViewBuilder
    private var failureHeader: some View {
        if usesAccountHeader {
            accountHeader
        } else if let pseudFact = model.route.pseud.map({ _ in "Pseud of \(model.route.username)" }) {
            SubjectPageFact(pseudFact, gutter: SubjectMetrics.accountGutter)
                .pageBodyRow(top: 12, gutter: 0)
        }
    }

    private var actionMessagePresented: Binding<Bool> {
        Binding(
            get: { model.actionMessage != nil },
            set: { if !$0 { model.clearActionMessage() } }
        )
    }

}

private extension AuthorProfileView {
    // MARK: Toolbar and actions

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if bulkSelection.isSelecting {
            // 1bn's Edit Multiple Works, beside the shared local bulk bar rather
            // than inside it: `RemoteWorkBulkActionBar` is also Search's and
            // Browse's, where the selected works belong to other people and AO3's
            // bulk editor would 404. This one is gated on the works being yours.
            //
            // Trailing rather than `.principal`, which on iOS replaces the title
            // — and the title is now 1bn's "3 selected".
            // 1bn's Select All, over the works loaded so far — AO3's later pages
            // are not on screen, so they are not selectable.
            ToolbarItem(placement: .primaryAction) {
                // Hide mode leaves hidden works out, so Select All cannot sweep them in.
                let selectable = model.works.filter { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
                Button(bulkSelection.allSelected(in: selectable) ? "Deselect All" : "Select All") {
                    bulkSelection.toggleSelectAll(in: selectable)
                }
                .disabled(model.works.isEmpty)
            }
            if showsBulkEdit {
                // 1bn's own bar — your works, AO3's bulk actions — in place of
                // the shared local one (Search's and Browse's), whose works
                // belong to other people.
                OwnWorksSelectionToolbar(controller: bulkSelection) { ownWorksBar }
            } else {
                RemoteWorkSelectionToolbar(controller: bulkSelection) {
                    bulkSelection.selected(in: model.works)
                }
            }
        } else {
            ActionToolbar(items: leadingToolbarItems)
            if !leadingToolbarItems.isEmpty, !duoLayout.usesSingleRailActionGroup {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            // Board 23: Share and "…" are one glass pill (one group shares a pill).
            // Your own works/series list (board 41) keeps Share in the menu, so the title fits.
            // On the Duo rail (N9), New Work joins this single action group instead of
            // breaking out into its own circle after a spacer.
            ToolbarItemGroup(placement: .primaryAction) {
                if !isOwnWorksOrSeries {
                    ShareLink(item: model.route.dashboardURL) {
                        Label("Share Profile", systemImage: "square.and.arrow.up")
                    }
                    .labelStyle(.iconOnly)
                }
                if showsNewWork, duoLayout.usesSingleRailActionGroup {
                    ToolbarIconButton(title: "New Work", systemImage: "plus") {
                        isCreatingWork = true
                    }
                    .labelStyle(.iconOnly)
                }
                profileMenu.labelStyle(.iconOnly)
            }
            if showsNewWork, !duoLayout.usesSingleRailActionGroup {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isCreatingWork = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .sheetConfirmStyle()
                    .accessibilityLabel("New Work")
                }
            }
        }
    }

    private var leadingToolbarItems: [AnyView] {
        [
            showsWorksFilter ? AnyView(worksFilterButton) : nil,
            showsSelectButton ? AnyView(selectButton) : nil
        ].compactMap { $0 }
    }

    /// The works funnel, moved up from the scope row (owner, 2026-10-01: global
    /// actions live in the top-right chrome). Wherever the works list is.
    private var showsWorksFilter: Bool {
        !showsDashboard && !isOverview && model.selectedTab == .works
    }

    /// The badge counts both halves: the sort, which refetches, and the facets,
    /// which narrow the loaded page. Clear drops only the facets — the sort has
    /// no clear of its own, and a long press that reset it would refetch a list
    /// the reader had not asked to put back.
    private var worksFilterButton: some View {
        let count = AO3AuthorWorksScopeSection.activeCount(model)
        return FilterButton(
            filtersActive: count > 0,
            showingFilters: $showingWorksFilters,
            filterHelp: "Sort and filter the works on this page",
            onClearFilters: model.worksFilters.refineActiveCount > 0
                ? { model.applyWorksFilters(AO3SearchFilters()) }
                : nil,
            badgeCount: count
        )
        .accessibilityLabel("Sort and filter")
    }

    private var showsNewWork: Bool {
        isOwnProfile && !isOverview && (showsDashboard || model.selectedTab == .works)
    }

    private var ownWorksBar: OwnWorksBulkBar {
        OwnWorksBulkBar(
            selectedCount: bulkSelection.selected(in: model.works).count, isBusy: isBulkDeleting,
            edit: { bulkEditFocus = $0; isBulkEditing = true },
            delete: { pendingBulkDelete = (bulkSelection.selected(in: model.works), auth.sessionGeneration) }
        )
    }

    private var screenTitle: String {
        if bulkSelection.isSelecting {
            return "\(bulkSelection.selected(in: model.works).count) selected"
        }
        if showsDashboard { return model.route.displayName }
        if isOwnWorksOrSeries, model.selectedTab == .works { return "Your Works" }
        if isContentDestination, navigationTitle == "Author" { return model.selectedTab.rawValue }
        return navigationTitle
    }

    /// 1u draws Select as its own glass button beside the overflow menu. Only
    /// where Edit Multiple waits behind it; elsewhere it stays in the menu. Not on
    /// your own works list (board 41): there the bar already carries New Work and
    /// the filter, and a fifth button pushed the "Your Works" title off the bar.
    private var showsSelectButton: Bool {
        showsBulkEdit && !showsDashboard && !model.works.isEmpty && !isOwnWorksOrSeries
    }

    private var selectButton: some View {
        Button { bulkSelection.isSelecting = true } label: {
            Label("Select Works", systemImage: "checklist")
        }
    }

    /// The app's one "…" order (pass2-1): Mature, Select, layout and Expand,
    /// then the page's own items.
    private var profileMenu: some View {
        WorkListMoreMenu {
            if !isOverview, (model.selectedTab != .about || showsDashboard) && hideMature {
                MatureRevealToggle()
            }
            if !isOverview, !showsDashboard, !showsSelectButton, model.selectedTab == .works, !model.works.isEmpty {
                Button { bulkSelection.isSelecting = true } label: {
                    Label("Select Works", systemImage: "checklist")
                }
            }
            if !isOverview, isYourWorksList, !model.works.isEmpty {
                ListGridMenuPicker(arrangement: $yourWorksArrangement)
                Divider()
            } else if !isOverview, showsDashboard
                || ((model.selectedTab == .works || model.selectedTab == .gifts) && !currentContentIsEmpty) {
                ShowSummariesMenuItem(isOn: $showSummaries)
                ExpandAllMenuItem(expandAll: $expandAll)
                Divider()
            } else if !isOverview, model.selectedTab == .bookmarks, !currentContentIsEmpty {
                ExpandAllMenuItem(expandAll: $expandAll)
                Divider()
            }
            if showsDashboard {
                Button { dashboardDestination = .tab(.about) } label: {
                    Label("About", systemImage: "person.text.rectangle")
                }
            }
            if isOwnProfile, model.route.pseud == nil,
               !showsDashboard, model.selectedTab == .works {
                Button { isShowingStats = true } label: {
                    Label("Stats", systemImage: "chart.bar")
                }
            }
            if isOwnWorksOrSeries {
                ShareLink(item: model.route.dashboardURL) {
                    Label("Share Profile", systemImage: "square.and.arrow.up")
                }
            }
            Button { router.open(model.route.dashboardURL) } label: {
                Label("Open on AO3", systemImage: "safari")
            }
            ForEach(visibleWebActions) { action in
                Button { router.open(action.url) } label: {
                    Label(action.label, systemImage: actionSymbol(action.kind))
                }
            }
        }
    }

    /// Own-profile management links only — Mute/Block live next to Subscribe in the hero.
    private var visibleWebActions: [AO3AuthorWebAction] {
        guard isOwnProfile else { return [] }
        let values = (model.header?.actions ?? []) + (model.about?.actions ?? [])
        let allowed: Set<AO3AuthorWebAction.Kind> = [
            .profile, .pseuds, .works, .preferences, .dashboard
        ]
        var seen = Set<String>()
        return values.filter {
            allowed.contains($0.kind) && seen.insert($0.url.absoluteString).inserted
        }
    }

    private var muteAction: AO3AuthorWebAction? {
        firstWebAction(kind: .mute)
    }

    private var blockAction: AO3AuthorWebAction? {
        firstWebAction(kind: .block)
    }

    private func firstWebAction(kind: AO3AuthorWebAction.Kind) -> AO3AuthorWebAction? {
        let values = (model.header?.actions ?? []) + (model.about?.actions ?? [])
        return values.first { $0.kind == kind }
    }

    private func actionSymbol(_ kind: AO3AuthorWebAction.Kind) -> String {
        switch kind {
        case .block: "hand.raised"
        case .mute: "speaker.slash"
        case .profile: "person.text.rectangle"
        case .pseuds: "person.2"
        case .works: "doc.text"
        case .gifts: "gift"
        case .preferences: "slider.horizontal.3"
        case .dashboard: "rectangle.grid.2x2"
        case .other: "safari"
        }
    }

    private var currentContentIsEmpty: Bool {
        switch model.selectedTab {
        case .works, .gifts: model.works.isEmpty
        case .series: model.series.isEmpty
        case .bookmarks: model.bookmarks.isEmpty
        case .about: model.about == nil
        }
    }

}

/// The clocks of the rows inside the page. Outside `LoadingHandoff`, so a tab's
/// skeleton starts with the page's and is already up when the author lands. A list
/// is announced when its rows land; the overview's sections are not.
private struct AuthorContentHandoffs: ViewModifier {
    let content: LoadingHandoffModel
    let contentPhase: LoadingHandoffPhase
    let tab: AO3AuthorProfileTab
    let countKey: String?
    let rowCount: Int
    /// Nil on a list or the dashboard, which have no such sections.
    let overview: AuthorOverviewHandoffs?
    let model: AO3AuthorProfileModel
    let pacingWait: AO3PacingWaitToken

    func body(content page: Content) -> some View {
        let rows = page.loadingHandoff(
            content,
            phase: contentPhase,
            sectionName: tab.rawValue,
            waitingOnAO3: pacingWait.isWaiting,
            // The dashboard and the overview have no list to load, so none is heard.
            announces: true,
            countKey: countKey,
            rowCount: rowCount,
            refreshWaiting: { pacingWait.refresh() }
        )
        if let overview {
            rows
                .loadingHandoff(
                    overview.popular,
                    phase: AuthorProfileLoading.driven(
                        AuthorProfileOverviewSections.popularPhase(model), by: model.popularPhase
                    ),
                    sectionName: "Most Kudos",
                    waitingOnAO3: overview.popularWait.isWaiting,
                    announces: false,
                    refreshWaiting: { overview.popularWait.refresh() }
                )
                .loadingHandoff(
                    overview.series,
                    phase: AuthorProfileLoading.driven(
                        AuthorProfileOverviewSections.seriesPhase(model), by: model.seriesPhase
                    ),
                    sectionName: "Series",
                    waitingOnAO3: overview.seriesWait.isWaiting,
                    announces: false,
                    refreshWaiting: { overview.seriesWait.refresh() }
                )
                .loadingHandoff(
                    overview.bookmarks,
                    phase: AuthorProfileLoading.driven(
                        AuthorProfileOverviewSections.bookmarksPhase(model), by: model.bookmarksPhase
                    ),
                    sectionName: "Bookmarks",
                    waitingOnAO3: overview.bookmarksWait.isWaiting,
                    announces: false,
                    refreshWaiting: { overview.bookmarksWait.refresh() }
                )
        } else {
            rows
        }
    }
}

private struct AuthorScreenTitleChrome: ViewModifier {
    let isOverview: Bool
    let overviewTitle: String
    let pushedTitle: String
    let selectionTitle: String?
    let isOverviewLoaded: Bool

    func body(content: Content) -> some View {
        if isOverview {
            content.subjectOwnHeadingChrome(
                title: overviewTitle,
                overrideInlineTitle: selectionTitle ?? (isOverviewLoaded ? nil : overviewTitle),
                isActive: isOverviewLoaded
            )
        } else {
            content
                .navigationTitle(pushedTitle)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
    }
}
