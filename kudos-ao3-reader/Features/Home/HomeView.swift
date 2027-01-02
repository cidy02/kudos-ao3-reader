import Combine
import Dispatch
import Foundation
import OSLog
import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The Home tab: a personal launchpad. Tapping a local work opens the reader;
/// long-press opens its management actions, including Work Details.
/// Phone sections, in order: weekly stats, Resume with Also Reading, Subscriptions,
/// New Chapters, Queues, then collections flagged Show on Home. Open and Book Duo
/// place New Chapters below Resume and the Reading Now shelf above Reading Queues.
struct HomeView: View { // swiftlint:disable:this type_body_length
    @Environment(\.modelContext) private var context
    @Environment(AppRouter.self) private var router
    @Environment(AO3AuthService.self) private var auth
    @Environment(AO3InboxModel.self) private var inboxModel
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @AppStorage(InsightsOptions.Keys.hideReadingTime) private var hideReadingTime = false
    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue
    @Environment(SubscriptionScanService.self) private var subscriptionScan
    @Environment(FollowedTagUpdateStore.self) private var followedTagUpdates
    #if os(iOS)
    @Environment(MailSubscriptionDriver.self) private var mailDriver
    #endif

    /// What the Subscriptions screen's Waiting tab considers: mail while it is
    /// connected, otherwise the scan's, plus any followed tag flagged Show on Home.
    /// Returned unfiltered so `subscriptionsSection` indexes adult ratings across
    /// every update of a work before Hide mode omits rows.
    private var recentSubscriptionUpdates: [SubscriptionUpdate] {
        var updates = subscriptionScan.updates
        #if os(iOS)
        if mailDriver.isConnected { updates = mailDriver.updates }
        #endif
        updates += followedTagUpdates.visibleUpdates(for: followedTags, homeOnly: true)
        return updates
    }

    /// Filters Home's subscription update candidates through Waiting's shared privacy rule
    /// (per-row, cross-row same-work, and saved-copy ratings), returning sorted rows and
    /// the work-level adult map each `WaitingRow` needs for Blur mode and navigation.
    static func visibleSubscriptionUpdates(
        from candidates: [SubscriptionUpdate],
        library: [Int: SubscriptionLibraryFacts],
        gate: PrivacyGate,
        enabled: Bool,
        mode: MaturePrivacyMode
    ) -> (updates: [SubscriptionUpdate], adultRatingsByWork: [UInt64: String]) {
        WaitingListView.visibleUpdates(
            from: candidates,
            library: library,
            gate: gate,
            enabled: enabled,
            mode: mode
        )
    }

    /// New Chapters and Subscriptions dividers: under the 2×2 (79, as before), or at the
    /// screen inset when the symbols sit under the title.
    private var newChapterRowInset: CGFloat {
        symbolPlacement == .underTitle ? WorkRowMetrics.screenInset : 79
    }
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @Query(filter: #Predicate<ReadingQueue> { !$0.isPendingDeletion }, sort: \ReadingQueue.sortOrder)
    private var readingQueues: [ReadingQueue]
    @Query(filter: #Predicate<WorkCollection> { $0.showsOnHome && !$0.isPendingDeletion })
    private var homeCollections: [WorkCollection]
    @Query(sort: \FollowedTag.followedAt)
    private var followedTags: [FollowedTag]
    @Query private var tagAliases: [TagAlias]
    @State private var readingStats = HomeReadingStats()
    @State private var path = NavigationPath()
    @State private var isHomeVisible = false
    @State private var followedTagCheckTask: Task<Void, Never>?
    @Namespace private var cardZoomNamespace
    @Environment(\.accountZoomNamespace) private var accountZoomNamespace
    @State private var subscriptions = HomeSubscriptionsLoader()
    @State private var accountAvatarURL: URL?
    @State private var subscriptionsHandoff = LoadingHandoffModel()
    @State private var subscriptionsPacing = AO3PacingWaitToken()
    @State private var newQueueAsk = SheetAsk()
    @State private var newCollectionAsk = SheetAsk()
    @State private var isChoosingImportFiles = false
    @State private var isImportingFiles = false
    @State private var importFilesProgress: String?
    @State private var newQueueName = ""
    /// 1j's colour swatch for the queue being created.
    @State private var newQueueHue: Double?

    // Multi-select / bulk actions, mirroring LibraryView's carousel selection.
    // Scoped to local works (Resume, Reading Now and New Chapters) — Subscriptions
    // merges in remote entries via CanonicalWorkCoverCard, a different card type
    // not wired for selection here.
    @State private var isSelecting: Bool
    @State private var selection = Set<UUID>()

    // Section cache — same rationale as LibraryView: don't re-filter every
    // carousel on every body pass while Liquid Glass is mid-morph.
    @State private var sectionCache: [HomeSectionKind: [SavedWork]] = [:]
    @State private var hasSectionCache = false

    init(initiallySelecting: Bool = false) {
        _isSelecting = State(initialValue: initiallySelecting)
    }

    private var selectableWorks: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(allLocalSectionWorks, gate: gate, hideMature: hideMature)
    }

    private var selectedWorks: [SavedWork] {
        // Reading Now and New Chapters can list the same work. The count and
        // the bulk actions are works, not rows.
        unique(selectableWorks.filter { selection.contains($0.id) })
    }

    private func allowsSelection(_ work: SavedWork) -> Bool {
        LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    private func toggleSelection(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }

    private func enterSelectMode(selecting work: SavedWork? = nil) {
        guard work.map(allowsSelection) ?? true else { return }
        if isShowingAccountInspector {
            router.isPresentingAccount = false
        }
        if let work { selection.insert(work.id) }
        isSelecting = true
        syncHomeInspectorReadiness()
    }

    private func selectAction(for work: SavedWork) -> (() -> Void)? {
        { enterSelectMode(selecting: work) }
    }

    private func exitSelectMode() {
        isSelecting = false
        selection = []
        syncHomeInspectorReadiness()
    }

    private func syncHomeInspectorReadiness() {
        router.isHomeReadyForAccountInspector = path.isEmpty && !isSelecting
    }

    private var allLocalSelected: Bool {
        let ids = Set(selectableWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selection)
    }

    private func toggleSelectAll() {
        selection = allLocalSelected ? [] : Set(selectableWorks.map(\.id))
    }

    private func passesPrivacy(_ work: SavedWork) -> Bool {
        !gate.isHidden(work, enabled: hideMature, mode: matureMode)
    }

    private func section(_ kind: HomeSectionKind) -> [SavedWork] {
        sectionCache[kind] ?? []
    }

    private var readingNow: [SavedWork] { section(.readingNow) }
    private var recentlyUpdated: [SavedWork] { section(.recentlyUpdated) }

    /// The union of every local section, untruncated, for the Privacy button's
    /// visibility check — a `.prefix(12)`-truncated set could hide the button even
    /// though an adult work is sitting further down a section.
    private var allLocalSectionWorks: [SavedWork] {
        readingNow + recentlyUpdated
    }

    private var homeSectionsRevision: String {
        let newest = Int(works.map(\.lastModifiedAt).max()?.timeIntervalSince1970 ?? 0)
        let bits = works.reduce(into: 0) { partial, work in
            if work.isFavorite { partial += 1 }
            if work.isFinished { partial += 2 }
            if work.hasUpdate { partial += 4 }
            if work.hasStartedReading { partial += 8 }
        }
        return [
            "\(works.count)",
            "\(newest)",
            "\(bits)",
            "\(hideMature)",
            "\(matureMode.rawValue)",
            "\(gate.revealAll)",
            "\(gate.revealedIDs.count)"
        ].joined(separator: "|")
    }

    private func rebuildHomeSectionCache() {
        var next: [HomeSectionKind: [SavedWork]] = [:]
        for kind in HomeSectionKind.allCases {
            next[kind] = kind.works(from: works, visible: passesPrivacy)
        }
        sectionCache = next
        hasSectionCache = true
    }

    private func updateReadingStats() {
        let counted = HomeReadingStats.countedWorkIDs(from: works, gate: gate, hideMature: hideMature)
        if let next = try? HomeReadingStats.calculate(in: context, counting: counted) {
            readingStats = next
        }
    }

    private var accountInspectorGeometry: DuoInspectorSplitGeometry? {
        duoLayout.accountPresentation(rightToLeft: layoutDirection == .rightToLeft).inspectorGeometry
    }

    private var isShowingAccountInspector: Bool {
        accountInspectorGeometry != nil
            && router.selection == .home
            && router.isHomeReadyForAccountInspector
            && router.isPresentingAccount
    }

    var body: some View {
        #if os(iOS)
        // Keep `homeNavigationStack` full-width so its toolbar (`×` Close / Profile) stays
        // attached to the vertical rail on Open/Book Duo; inset Home's scroll content to
        // the leading pane while Account occupies the trailing pane from fold to screen edge
        // (with trailing safe-area padding clearing the rail so its wash bleeds seamlessly
        // behind the vertical bar, N5 / Duo-Open-Account).
        ZStack(alignment: .trailing) {
            homeNavigationStack
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let split = accountInspectorGeometry, isShowingAccountInspector {
                // Span from the fold centre to the physical trailing edge so the hairline
                // sits squarely on the fold and Account's wash bleeds seamlessly behind the
                // vertical rail while `safeAreaPadding` keeps its cards clear of the rail.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    AccountView(inInspector: true)
                        .safeAreaPadding(.trailing, split.trailingRailReserve)
                        .frame(width: split.fullFoldHalfWidth)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.14))
                                .frame(width: 0.5)
                                .ignoresSafeArea(edges: [.top, .bottom])
                        }
                }
                .ignoresSafeArea(edges: .trailing)
                .transition(.move(edge: .trailing))
            }
        }
        .animation(
            accountInspectorGeometry != nil ? .snappy(duration: 0.25) : nil,
            value: isShowingAccountInspector
        )
        #else
        homeNavigationStack
        #endif
    }

    private func shelfWorkPage(_ route: ShelfWorkRoute) -> some View {
        LocalWorkDestinationView(
            destination: route.destination, zoomShelf: route.shelf, onReaderOpen: markUpdateSeen
        )
    }

    private var homeNavigationStack: some View {
        AO3SeriesNavigationStack(path: $path) {
            DashboardTabHandoff(
                isReady: hasSectionCache,
                title: "Home",
                sectionTitles: [
                    HomeBoardCopy.alsoReadingTitle, "Subscriptions", "New Chapters",
                    HomeBoardCopy.queuesTitle
                ],
                showsResumeHero: true
            ) {
                DashboardRegionHost {
                    ScrollViewReader { proxy in
                        DuoFoldAdaptiveScrollHost(
                            onRefresh: { await refreshHome() },
                            allowsSplit: !dynamicTypeSize.isAccessibilitySize
                        ) {
                            duoLeadingHomeSections
                        } trailing: {
                            duoTrailingHomeSections
                        } fallback: {
                            if !isBare {
                                statsLine
                                    .duoScrollAnchor("stats")
                            }
                            resumeSection
                                .duoScrollAnchor("resume")
                            if showsSubscriptions {
                                subscriptionsSection
                                    .duoScrollAnchor("subscriptions")
                            }
                            if !isBare {
                                newChaptersSection
                                    .duoScrollAnchor("chapters")
                            }
                            if showsQueues {
                                readingQueuesSection()
                                    .duoScrollAnchor("queues")
                            }
                            pinnedCollectionShelves
                        }
                        #if os(iOS)
                        .task { await mailDriver.refreshIfNeeded() }
                        #endif
                        .scrollAwayTopChrome()
                        #if DEBUG
                        .task {
                            guard let anchor = DebugLaunchRoute.homeAnchor else { return }
                            try? await Task.sleep(for: .seconds(1.5))
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                        #endif
                    }
                }
            }
            .padding(.trailing, isShowingAccountInspector ? (accountInspectorGeometry?.foldHalfWidth ?? 0) : 0)
            .background(themeManager.appTheme.contentBackdrop.ignoresSafeArea())
            #if os(iOS)
                .closesHomeDrawerUnderAnotherPage()
                // Inline titles are not drawn on this root, so the count stays
                // the large title. Switching to inline left the bar blank.
                .navigationTitle(isSelecting ? WorkSelectionTitle.text(selectedCount: selectedWorks.count) : "Home")
                .toolbarTitleDisplayMode(.inlineLarge)
            #else
                .navigationTitle(isSelecting ? WorkSelectionTitle.text(selectedCount: selectedWorks.count) : "Home")
            #endif
                .duoVerticalCompressionPrefersTabBar(duoLayout.hasVerticalBar)
                .navigationDestination(for: SavedWork.self) { HomeWorkDestination(work: $0) }
                .navigationDestination(for: ReadingInsightsDestination.self) { _ in
                    ReadingInsightsView(libraryWorks: works)
                }
                .navigationDestination(for: LocalWorkDestination.self) { destination in
                    LocalWorkDestinationView(destination: destination, onReaderOpen: markUpdateSeen)
                }
                .navigationDestination(for: ShelfWorkRoute.self, destination: shelfWorkPage)
                .whatFitsDestination()
                // Reading Now opens over Home, on Library's own Reading Now page
                // (`openReadingNow`). The HomeSectionKind destination below is still
                // live for New Chapters; `.readingNow` stays a valid kind for the
                // section cache and empty copy.
                .navigationDestination(for: LibrarySectionRoute.self, destination: librarySectionPage)
                .navigationDestination(for: HomeSectionKind.self) { kind in
                    HomeSectionListView(kind: kind, initialSelecting: isSelecting, initialSelection: selection)
                }
                .navigationDestination(for: AO3WorkSummary.self) { WorkDetailView(remote: $0) }
                .navigationDestination(for: WorkCollection.self) { CollectionDetailView(collection: $0) }
                .navigationDestination(for: SubscriptionsRoute.self) { route in
                    SubscriptionsView(initialTab: route.tab, initialKind: route.kind)
                }
                .navigationDestination(for: AllReadingQueuesDestination.self) { destination in
                    // Chevron passes nil → stack grid (owns its own New Queue sheet).
                    // A specific queue id opens the Safari-style browser.
                    if destination.initialQueueID == nil {
                        AllReadingQueuesGridView()
                    } else {
                        ReadingQueueBrowserView(initialQueueID: destination.initialQueueID, originKicker: "Home")
                    }
                }
                .ao3AuthorNavigation(path: $path, tab: .home)
                #if DEBUG
                .task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if let destination = DebugLaunchRoute.homeDestination(queues: readingQueues) {
                        path.append(destination)
                    } else if let kind = DebugLaunchRoute.homeSection() {
                        path.append(kind)
                    } else if let route = DebugLaunchRoute.authorRoute {
                        path.append(route)
                    } else if let work = DebugLaunchRoute.homeWork(in: works) {
                        if DebugLaunchRoute.wantsSheet("readerend") {
                            work.lastSpineIndex = DebugLaunchRoute.readerEndSeed(for: work).spineIndex
                            work.readiumLocator = DebugLaunchRoute.readerEndSeed(for: work).locator
                            work.isFinished = true
                        }
                        path.append(DebugLaunchRoute.opensReader ? .reader(work) : LocalWorkDestination.detail(work))
                        if let comments = DebugLaunchRoute.commentsRoute(for: work) { path.append(comments) }
                    }
                }
                #endif
                .task(id: homeSectionsRevision) {
                    await Task.yield()
                    rebuildHomeSectionCache()
                    updateReadingStats()
                }
                .task(id: ReadingInsights.currentReadingDay(at: Date(), calendar: .current)) {
                    updateReadingStats()
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: ModelContext.didSave)
                        .receive(on: DispatchQueue.main)
                ) { notification in
                    if ReadingLogService.saveAffectsSessions(notification) {
                        updateReadingStats()
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        updateReadingStats()
                        startHomeTagCheckIfNeeded()
                    } else {
                        cancelHomeTagCheck()
                    }
                }
                .onAppear {
                    isHomeVisible = true
                    startHomeTagCheckIfNeeded()
                }
                .onDisappear {
                    isHomeVisible = false
                    subscriptions.cancelRetry()
                    cancelHomeTagCheck()
                }
                .onChange(of: isSelecting ? selectableWorks.map(\.id) : [], initial: true) { _, ids in
                    selection.formIntersection(ids)
                }
                #if os(iOS)
                .modifier(LocalSelectModeActions(
                    isSelecting: isSelecting,
                    selectedWorks: selectedWorks,
                    allSelected: allLocalSelected,
                    canSelect: !selectableWorks.isEmpty,
                    tint: themeManager.effectiveTint,
                    onSelectAll: toggleSelectAll,
                    onExit: exitSelectMode
                ))
                #endif
                .onChange(of: router.selection) { _, selection in
                    if selection == .home {
                        startHomeTagCheckIfNeeded()
                    } else {
                        cancelHomeTagCheck()
                    }
                }
                .onChange(of: path.isEmpty, initial: true) { _, isEmpty in
                    if !isEmpty, isShowingAccountInspector {
                        router.isPresentingAccount = false
                    }
                    syncHomeInspectorReadiness()
                    if isEmpty {
                        startHomeTagCheckIfNeeded()
                    } else {
                        cancelHomeTagCheck()
                    }
                }
                .task(id: auth.isLoggedIn) {
                    await Task.yield()
                    await subscriptions.load(from: subscriptionsSource)
                }
                .task(id: accountAvatarCacheKey) { await loadCachedAccountAvatar() }
                .onChange(of: auth.sessionGeneration, initial: true) { _, _ in
                    // Keep a previous account's loaded count out of Home without
                    // activating Inbox or issuing a request for the new session.
                    inboxModel.syncAuthenticationContext(auth: auth)
                    subscriptions.sessionChanged(source: subscriptionsSource)
                }
                .task {
                    // Defer network/update polling until after the Home tab paints —
                    // don't compete with tab-switch Liquid Glass for the main actor.
                    await Task.yield()
                    await WorkUpdateChecker.checkForUpdates(
                        among: works,
                        in: context,
                        mailCoveredWorkIDs: { mailCoveredWorkIDs }
                    )
                }
            #if os(iOS)
                // Select mode hides the floating tab bar, matching LibraryView: the
                // filled Done control is accent red and still tints the glass.
                .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
            #endif
                .toolbar {
                    if isSelecting {
                        #if !os(iOS)
                        ToolbarItem(placement: .confirmationAction) {
                            SelectAllButton(allSelected: allLocalSelected, action: toggleSelectAll)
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
                    } else if duoLayout.hasVerticalBar {
                        // Duo rail (N4 / N5): only the profile button sits at the top of the rail
                        // (replaced by Close while Account's trailing inspector is open). Home has
                        // no other toolbar items; New Queue stays in Reading Queues › Organise / New
                        // Queue, Select on card context menus, Mature reveal inline or in Library.
                        #if os(iOS)
                        if isShowingAccountInspector {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    router.isPresentingAccount = false
                                } label: {
                                    Label("Close Account", systemImage: "xmark")
                                        .labelStyle(.iconOnly)
                                }
                                .tint(Color.primary)
                            }
                            .duoVerticalPreferredAxis()
                        } else {
                            ToolbarItem(placement: .topBarLeading) {
                                profileButton
                            }
                            .sharedBackgroundVisibility(.hidden)
                            .duoVerticalPreferredAxis()
                        }
                        #endif
                    } else if duoLayout.hidesHomeSecondaryToolbarActions {
                        // Duo upright portrait (N8 / Duo-Portrait-Home): large title "Home" with
                        // only the profile button at the top right (no +, no …).
                        ToolbarItem(placement: .primaryAction) {
                            profileButton
                        }
                        .toolbarZoomSource("account", in: accountZoomNamespace)
                    } else {
                        #if os(iOS)
                        HomeDrawerToolbarItem()
                        #endif
                        homePageActions
                        // The Account button is the right-most control (owner, 2026-11-02),
                        // alone: the page's own buttons share the capsule before it.
                        ToolbarSpacer(.fixed, placement: .primaryAction)
                        ToolbarItem(placement: .primaryAction) {
                            profileButton
                        }
                        .toolbarZoomSource("account", in: accountZoomNamespace)
                    }
                }
                // Sheet for the toolbar's New Queue (it was the carousel's card).
                //
                // This was a third inline copy of the same plain `Form`, which is
                // exactly what `NewReadingQueueSheet` was extracted to replace — the
                // organizer and the browser were migrated to it and Home was not, so
                // Home quietly missed 1j's colour swatches when they landed. One
                // sheet, three entry points.
                .sheet(isPresented: $newQueueAsk.isPresented) {
                    NewReadingQueueSheet(
                        name: $newQueueName,
                        hue: $newQueueHue,
                        onCreate: createQueue,
                        onCancel: {
                            newQueueName = ""
                            newQueueHue = nil
                            newQueueAsk.isPresented = false
                        }
                    )
                    // Grows out of the toolbar's + (audit #4), or on the Duo out of the
                    // Reading Queues header, which holds New Queue there.
                    .sheetOriginDestination(newQueueAsk.origin)
                }
                .sheet(isPresented: $newCollectionAsk.isPresented) {
                    NewCollectionSheet()
                        .sheetOriginDestination(newCollectionAsk.origin)
                }
                .workFileImporter(
                    isPresented: $isChoosingImportFiles,
                    isImporting: $isImportingFiles,
                    progressText: $importFilesProgress
                )
        }
        .sheetOriginScope(cardZoomNamespace)
        // Declared on the stack itself so the cards inside it and the screens
        // pushed from it resolve the same namespace — that pairing is what the
        // zoom transition matches on.
        .environment(\.workCardTransitionNamespace, cardZoomNamespace)
    }

    /// T-460 replaces the Account tab with this persistent Home identity control.
    /// Its badge shares the Inbox model with the sheet, so reads clear immediately.
    private var profileButton: some View {
        let onRail = duoLayout.hasVerticalBar
        let avatarSize: CGFloat = onRail ? 46 : 30
        let targetSize: CGFloat = onRail ? 48 : 44
        return Button {
            router.showAccount()
        } label: {
            ZStack(alignment: .topTrailing) {
                Group {
                    HomeProfileAvatar(
                        url: accountAvatarURL,
                        username: auth.username,
                        identity: auth.username.map {
                            themeManager.appTheme.subjectPalette(hue: CoverArt.hue(for: $0))
                        },
                        size: avatarSize
                    )
                }
                .frame(width: avatarSize, height: avatarSize)

                if let unreadCount = inboxModel.unreadCount, unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, unreadCount > 9 ? 4 : 3)
                        .frame(minWidth: onRail ? 18 : 15, minHeight: onRail ? 18 : 15)
                        .background(.accentFill, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(themeManager.appTheme.contentBackdrop, lineWidth: 2)
                        }
                        .offset(x: onRail ? 3 : 7, y: onRail ? -3 : -6)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: targetSize, height: targetSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(auth.isLoggedIn ? "Account" : "Log in to AO3")
        .accessibilityValue(inboxModel.unreadCount.map { "\($0) unread Inbox comments" } ?? "")
    }

    private var accountAvatarCacheKey: String {
        "\(auth.sessionGeneration)|\(auth.username ?? "")|\(router.isPresentingAccount)"
    }

    private func loadCachedAccountAvatar() async {
        guard let username = auth.username, let route = AO3AuthorRoute(username: username) else {
            accountAvatarURL = nil
            return
        }
        accountAvatarURL = nil
        let generation = auth.sessionGeneration
        let avatarURL = await AO3AuthorProfileFetcher.cachedDashboardAvatarURL(for: route, auth: auth)
        guard !Task.isCancelled,
              generation == auth.sessionGeneration,
              auth.username?.localizedCaseInsensitiveCompare(username) == .orderedSame
        else { return }
        accountAvatarURL = avatarURL
    }

    // MARK: Sections

    #if DEBUG
    /// How often the dashboard was built. A pull of the sidebar must not build it (`HomeDrawerStageTests`).
    static var dashboardBuilds = 0
    #endif

    @ViewBuilder
    private var statsLine: some View {
        #if DEBUG
        let _ = Self.dashboardBuilds += 1
        #endif
        NavigationLink(value: LibrarySectionRoute(kind: .history, originKicker: "Home", opensOnWeek: true)) {
            HStack(spacing: 4) {
                Self.statsText(readingStats, hidingTime: hideReadingTime)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, -20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardLeadingRegion()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(readingStats.accessibilityLabel(hidingTime: hideReadingTime))
            .accessibilityHint("Opens reading history")
        }
        .buttonStyle(.plain)
    }

    static func statsText(_ stats: HomeReadingStats, hidingTime: Bool = false) -> some View {
        // The Text overload derives hierarchical run ink from the primary colour.
        // The explicit style reads ink2 from the theme and falls back to .secondary in Light.
        let detailInk = SecondaryInkStyle()
        let finished = Text("\(stats.finishedCount)").fontWeight(.semibold).foregroundStyle(.primary)
        let line: Text
        if hidingTime {
            line = finished + Text(" finished this week").foregroundStyle(detailInk)
        } else {
            let time = Text(stats.formattedDuration).fontWeight(.semibold).foregroundStyle(.primary)
            let lead = time + Text(" this week · ").foregroundStyle(detailInk)
            line = lead + finished + Text(" finished").foregroundStyle(detailInk)
        }
        return line
            .font(.subheadline)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var duoLeadingHomeSections: some View {
        ForEach(HomeFoldSections.leading, id: \.self) { duoHomeSection($0) }
    }

    private var duoTrailingHomeSections: some View {
        ForEach(HomeFoldSections.trailing, id: \.self) { duoHomeSection($0) }
    }

    @ViewBuilder
    private func duoHomeSection(_ section: HomeFoldSections.Section) -> some View {
        switch section {
        case .stats: if !isBare { statsLine.duoScrollAnchor("stats") }
        case .resume: duoResumeSection.duoScrollAnchor("resume")
        case .newChapters: if !isBare { newChaptersSection.duoScrollAnchor("chapters") }
        case .readingNow: duoReadingNowSection.duoScrollAnchor("readingNow")
        case .readingQueues:
            if showsQueues { readingQueuesSection(inFoldPane: true).duoScrollAnchor("queues") }
        case .pinnedCollections: pinnedCollectionShelves
        case .subscriptions:
            if showsSubscriptions { subscriptionsSection.duoScrollAnchor("subscriptions") }
        }
    }

    /// No work saved at all on an iPhone: Home offers a start instead of empty sections.
    private var isBare: Bool {
        #if os(iOS)
        works.isEmpty
        #else
        false
        #endif
    }

    /// Want to Read's own queue is made at launch, so only the reader's queues count.
    private var showsQueues: Bool { !isBare || readingQueues.contains(where: \.isUserQueue) }

    /// Signed out with nothing followed and no updates to show, Subscriptions would
    /// only ask for a log in, which the empty shelf already does.
    private var showsSubscriptions: Bool {
        #if os(iOS)
        if mailDriver.isConnected { return true }
        #endif
        return !isBare || auth.isLoggedIn || !followedTags.isEmpty || !recentSubscriptionUpdates.isEmpty
    }

    @ViewBuilder
    private var duoResumeSection: some View {
        if isBare {
            HomeEmptyShelf()
        } else if let heroWork = readingNow.first {
            HomeResumeHero(
                work: heroWork,
                isSelecting: isSelecting,
                isSelected: allowsSelection(heroWork) && selection.contains(heroWork.id),
                onToggleSelection: { toggleSelection(heroWork) },
                onSelect: selectAction(for: heroWork),
                onPrimary: { path.append(LocalWorkDestination.reader(heroWork).from(.homeReading)) },
                onReadAloud: {
                    path.append(LocalWorkDestination.readerReadAloud(heroWork).from(.homeReading))
                }
            )
            .downloadDimmed(heroWork)
            .padding(.horizontal, 16)
        } else {
            resumeEmptySection
        }
    }

    @ViewBuilder
    private var duoReadingNowSection: some View {
        let carouselWorks = Array(readingNow.dropFirst().prefix(HomeReadingNowCount.carouselLimit))
        let counts = HomeReadingNowCount.shelfCounts(total: readingNow.count)
        if !carouselWorks.isEmpty {
            // AX sizes use the host's single-column fallback and its vertical rows.
            // Overflow is based on the carousel alone; its preview never repeats Resume.
            WorkCarouselSection(
                title: HomeSectionKind.readingNow.title,
                hasItems: true,
                itemCount: counts.sectionCount,
                countText: HomeReadingNowCount.duoHeaderCount(
                    readingNow, gate: gate, hideMature: hideMature, mode: matureMode).formatted(),
                visibleCount: counts.visibleCount,
                onSeeAll: openReadingNow,
                onOpen: openReadingNow
            ) {
                readingNowCarouselCards(carouselWorks)
            } emptyState: {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var pinnedCollectionShelves: some View {
        let shelves = HomeCollectionShelves.shelves(homeCollections)
        ForEach(Array(shelves.enumerated()), id: \.element.id) { index, collection in
            HomeCollectionShelf(
                collection: collection,
                works: HomeCollectionShelves.works(in: collection, visible: passesPrivacy),
                onSeeAll: { path.append(collection) }
            )
            .duoScrollAnchor(index == 0 ? "collections" : "collection:\(collection.id)")
        }
    }

    private var resumeEmptySection: some View {
        // Strong empty state (Synthesis v2): section chrome + CTAs, not a
        // dead hero-shaped hole. Same header weight as other Home rows.
        VStack(alignment: .leading, spacing: 11) {
            SectionRuleHeader(title: "Continue Reading", onOpen: openReadingNow)
                .dashboardLeadingRegion()

            SectionEmptyState(
                message: HomeSectionKind.readingNow.emptyMessage,
                systemImage: HomeSectionKind.readingNow.emptyIcon
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .dashboardLeadingRegion()

            HStack(spacing: 12) {
                Button("Browse AO3") {
                    router.selection = .browse
                }
                .buttonStyle(.kudosPrimary)

                Button("Open Library") {
                    router.selection = .library
                }
                .buttonStyle(.kudosSecondary)
            }
            .padding(.horizontal, 16)
            .dashboardLeadingRegion()
        }
    }

    @ViewBuilder
    private func readingNowCarouselCards(_ carouselWorks: [SavedWork]) -> some View {
        ForEach(carouselWorks) { work in
            if isSelecting {
                SensitiveWorkCoverCard(
                    work: work,
                    footer: footer(.readingNow, work),
                    progress: progress(.readingNow, work),
                    isSelecting: true,
                    isSelected: allowsSelection(work) && selection.contains(work.id),
                    onToggleSelection: { toggleSelection(work) }
                )
                .environment(\.workZoomShelf, .homeReading)
                .localWorkContextMenu(work: work, onSelect: selectAction(for: work), shelf: .homeReading)
            } else if gate.isBlurred(work, enabled: hideMature, mode: matureMode) {
                SensitiveWorkCoverCard(
                    work: work,
                    footer: footer(.readingNow, work),
                    progress: progress(.readingNow, work)
                )
                // Covered again while its page was open: the page still closes into this card.
                .environment(\.workZoomShelf, .homeReading)
            } else {
                NavigationLink(value: LocalWorkDestination.reader(work).from(.homeReading)) {
                    SensitiveWorkCoverCard(
                        work: work,
                        footer: footer(.readingNow, work),
                        progress: progress(.readingNow, work)
                    )
                }
                .buttonStyle(.cardPress)
                .environment(\.workZoomShelf, .homeReading)
                .localWorkContextMenu(work: work, onSelect: selectAction(for: work), shelf: .homeReading)
            }
        }
    }

    private var resumeSection: some View {
        Group {
            if isBare {
                HomeEmptyShelf()
                    .dashboardLeadingRegion()
            } else if readingNow.isEmpty {
                resumeEmptySection
            } else {
                let heroWork = readingNow[0]
                let carouselWorks = Array(readingNow.dropFirst().prefix(HomeReadingNowCount.carouselLimit))
                let counts = HomeReadingNowCount.shelfCounts(total: readingNow.count)
                if ShelfAccessibilityLayout.usesVerticalRows(dynamicTypeSize) {
                    VStack(alignment: .leading, spacing: 18) {
                        HomeResumeHero(
                            work: heroWork,
                            isSelecting: isSelecting,
                            isSelected: allowsSelection(heroWork) && selection.contains(heroWork.id),
                            onToggleSelection: { toggleSelection(heroWork) },
                            onSelect: selectAction(for: heroWork),
                            onPrimary: { path.append(LocalWorkDestination.reader(heroWork).from(.homeReading)) },
                            onReadAloud: {
                                path.append(LocalWorkDestination.readerReadAloud(heroWork).from(.homeReading))
                            }
                        )
                        .downloadDimmed(heroWork)
                        .padding(.horizontal, 16)

                        if !carouselWorks.isEmpty {
                            alsoReadingAccessibilitySection(carouselWorks, counts: counts)
                        }
                    }
                } else {
                    HomeResumeComposition(
                        hasNext: !carouselWorks.isEmpty,
                        nextSectionTitle: HomeBoardCopy.alsoReadingTitle,
                        nextSectionCount: counts.sectionCount,
                        nextSectionVisibleCount: counts.visibleCount,
                        onSeeAll: openReadingNow,
                        onOpen: openReadingNow
                    ) {
                        HomeResumeHero(
                            work: heroWork,
                            isSelecting: isSelecting,
                            isSelected: allowsSelection(heroWork) && selection.contains(heroWork.id),
                            onToggleSelection: { toggleSelection(heroWork) },
                            onSelect: selectAction(for: heroWork),
                            onPrimary: { path.append(LocalWorkDestination.reader(heroWork).from(.homeReading)) },
                            onReadAloud: {
                                path.append(LocalWorkDestination.readerReadAloud(heroWork).from(.homeReading))
                            }
                        )
                        .downloadDimmed(heroWork)
                    } next: {
                        readingNowCarouselCards(carouselWorks)
                    }
                }
            }
        }
    }

    /// AX5 board: generated cover carousels on Home shelves give way to vertical `WorkRow` lists.
    private func alsoReadingAccessibilitySection(
        _ carouselWorks: [SavedWork],
        counts: (sectionCount: Int, visibleCount: Int)
    ) -> some View {
        let decision = SectionSeeAllDecision(
            totalCount: counts.sectionCount,
            visibleCount: counts.visibleCount
        )
        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(
                title: HomeBoardCopy.alsoReadingTitle,
                count: counts.sectionCount,
                actionTitle: decision.headerLinkLabel,
                onSeeAll: decision.headerLinkLabel != nil ? { openReadingNow() } : nil,
                onOpen: openReadingNow
            )
            .dashboardLeadingRegion()

            VStack(spacing: 0) {
                ForEach(Array(carouselWorks.enumerated()), id: \.element.id) { index, work in
                    SensitiveWorkRow(
                        work: work,
                        openMode: .reader,
                        onSelect: selectAction(for: work),
                        isSelecting: isSelecting,
                        isSelected: allowsSelection(work) && selection.contains(work.id),
                        onToggleSelection: isSelecting ? { toggleSelection(work) } : nil,
                        presentation: .ledger,
                        showsFavoriteStar: true,
                        showsFullLedgerStats: true,
                        showsSummary: false,
                        showsSeparator: index < carouselWorks.count - 1 || decision.showsListMoreRow,
                        usesInlineNavigation: !isSelecting
                    )
                }

                if decision.showsListMoreRow {
                    ListMoreRow(
                        count: decision.hiddenCount,
                        sectionTitle: HomeBoardCopy.alsoReadingTitle,
                        leadingInset: WorkRowMetrics.screenInset,
                        action: openReadingNow
                    )
                }
            }
            .dashboardLeadingRegion()
        }
    }

    private var newChaptersSection: some View {
        let sectionWorks = recentlyUpdated
        let visibleWorks = Array(sectionWorks.prefix(3))
        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(
                title: "New Chapters",
                count: sectionWorks.count,
                actionTitle: sectionWorks.count > 3 ? "See All" : nil,
                onSeeAll: sectionWorks.isEmpty ? nil : { path.append(HomeSectionKind.recentlyUpdated) },
                onOpen: { path.append(HomeSectionKind.recentlyUpdated) }
            )
            .dashboardLeadingRegion()

            if sectionWorks.isEmpty {
                SectionEmptyState(
                    message: HomeSectionKind.recentlyUpdated.emptyMessage,
                    systemImage: HomeSectionKind.recentlyUpdated.emptyIcon
                )
                .padding(.horizontal, 16)
                .dashboardLeadingRegion()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visibleWorks.enumerated()), id: \.element.id) { index, work in
                        if index > 0 {
                            Divider()
                                .padding(.leading, newChapterRowInset)
                        }
                        HomeNewChapterRow(
                            work: work,
                            isSelecting: isSelecting,
                            isSelected: allowsSelection(work) && selection.contains(work.id),
                            onToggleSelection: { toggleSelection(work) },
                            onSelect: selectAction(for: work)
                        )
                    }

                    if sectionWorks.count > 3 {
                        Divider()
                            .padding(.leading, newChapterRowInset)
                        ListMoreRow(
                            count: sectionWorks.count - 3,
                            sectionTitle: "New Chapters",
                            leadingInset: newChapterRowInset,
                            label: HomeBoardCopy.moreUpdatesLabel(sectionWorks.count - 3),
                            action: { path.append(HomeSectionKind.recentlyUpdated) }
                        )
                    }
                }
                .dashboardLeadingRegion()
            }
        }
    }

    private func readingQueuesSection(inFoldPane: Bool = false) -> some View {
        let title = inFoldPane ? "Reading Queues" : HomeBoardCopy.queuesTitle
        let allQueuesTitle = inFoldPane ? HomeBoardCopy.duoQueuesActionTitle : HomeBoardCopy.queuesActionTitle
        let customQueues = readingQueues
            .filter(\.isUserQueue)
            .sorted { $0.sortOrder < $1.sortOrder }
        let usesTwoColumns = HomeUprightDuoLayout.usesTwoColumnQueues(
            duoLayout: duoLayout,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        let queueLimit = HomeUprightDuoLayout.visibleQueueLimit(
            duoLayout: duoLayout,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        let visibleQueues = Array(customQueues.prefix(queueLimit))
        let smartSnapshot = visibleQueues.contains { $0.kind == .smart }
            ? ReadingQueueService.SmartLibrarySnapshot(
                works: works,
                aliases: TagAliasResolver(models: tagAliases)
            )
            : nil

        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(
                title: title,
                count: nil,
                actionTitle: customQueues.isEmpty && duoLayout.hidesHomeSecondaryToolbarActions
                    ? "New Queue"
                    : allQueuesTitle,
                onSeeAll: !customQueues.isEmpty
                    ? { path.append(AllReadingQueuesDestination(initialQueueID: nil)) }
                    : (duoLayout.hidesHomeSecondaryToolbarActions
                        ? {
                            newQueueName = ""
                            newQueueAsk.ask(from: "queuesHeader")
                        }
                        : nil),
                onOpen: { path.append(AllReadingQueuesDestination(initialQueueID: nil)) }
            )
            .sheetOrigin("queuesHeader")
            .dashboardLeadingRegion()

            if customQueues.isEmpty {
                SectionEmptyState(message: "No reading queues yet.", systemImage: "rectangle.stack")
                    .padding(.horizontal, 16)
                    .dashboardLeadingRegion()
            } else {
                VStack(spacing: 0) {
                    if usesTwoColumns {
                        let columns = Array(
                            repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
                            count: 2
                        )
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                            ForEach(visibleQueues) { queue in
                                HomeQueueRow(
                                    queue: queue,
                                    precomputedSmartWorks: queue.kind == .smart
                                        ? smartSnapshot?.matching(queue, where: passesPrivacy)
                                        : nil,
                                    horizontalPadding: 0,
                                    onOpenQueue: { path.append(AllReadingQueuesDestination(initialQueueID: queue.id)) },
                                    onStartWork: { path.append(LocalWorkDestination.reader($0)) }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                    } else {
                        ForEach(Array(visibleQueues.enumerated()), id: \.element.id) { index, queue in
                            if index > 0 {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                            HomeQueueRow(
                                queue: queue,
                                precomputedSmartWorks: queue.kind == .smart
                                    ? smartSnapshot?.matching(queue, where: passesPrivacy)
                                    : nil,
                                onOpenQueue: { path.append(AllReadingQueuesDestination(initialQueueID: queue.id)) },
                                onStartWork: { path.append(LocalWorkDestination.reader($0)) }
                            )
                        }
                    }

                    if customQueues.count > queueLimit {
                        Divider()
                            .padding(.horizontal, 16)
                        ListMoreRow(
                            count: customQueues.count - queueLimit,
                            sectionTitle: title,
                            leadingInset: 80,
                            label: HomeBoardCopy.moreQueuesLabel(customQueues.count - queueLimit),
                            action: { path.append(AllReadingQueuesDestination(initialQueueID: nil)) }
                        )
                    }
                }
                .dashboardLeadingRegion()
            }
        }
    }

    private var subscriptionsSection: some View {
        let merged = CanonicalWorkMerge.remoteLed(
            remote: subscriptions.works,
            localLibrary: works
        )
        let visibleEntries = merged.filter {
            !gate.isHidden($0, enabled: hideMature, mode: matureMode)
        }
        let limit = HomeBoardCopy.subscriptionVisibleRowLimit
        let visibleRows = Array(visibleEntries.prefix(limit))
        // Owner, canvas 2026-11-08: "update this section to look like subscriptions do
        // now" — when Kudos knows what changed, the newest updates in Waiting's own rows.
        let candidates = recentSubscriptionUpdates
        let libraryFacts = SubscriptionLibraryFacts.index(
            works, ids: Set(candidates.compactMap(WaitingListView.libraryID))
        )
        let visible = Self.visibleSubscriptionUpdates(
            from: candidates, library: libraryFacts, gate: gate, enabled: hideMature, mode: matureMode
        )
        let updates = visible.updates
        let adultRatings = visible.adultRatingsByWork
        let updateRows = Array(updates.prefix(limit))
        let rowCount = updateRows.isEmpty ? visibleRows.count : updateRows.count
        let headingRoute = HomeSubscriptionsDestination.route(
            hasUpdates: !updates.isEmpty,
            hasEntries: !visibleEntries.isEmpty,
            hasFollowedTags: !followedTags.isEmpty
        )
        let handoff = subscriptionsHandoff
        let phase = HomeSubscriptionsHandoff.phase(
            isLoggedIn: auth.isLoggedIn, hasRows: rowCount > 0,
            hasAnswer: subscriptions.hasAnswer, loadFailed: subscriptions.loadFailed
        )
        let totalCount = phase == .loading
            ? nil
            : HomeSubscriptionsCount.itemCount(shown: visibleEntries.count, recorded: subscriptions.listCount)
        let skeletonCount = HomeSubscriptionsHandoff.skeletonCount()

        return VStack(alignment: .leading, spacing: 4) {
            SectionRuleHeader(
                title: "Subscriptions",
                count: updates.isEmpty ? totalCount : nil,
                countText: updates.isEmpty ? nil : HomeBoardCopy.subscriptionsNewCountText(updates.count),
                actionTitle: (updates.isEmpty ? visibleEntries.count : updates.count) > limit
                    ? "See All"
                    : (!followedTags.isEmpty && updates.isEmpty && visibleEntries.isEmpty ? "Tags" : nil),
                onSeeAll: visibleEntries.isEmpty && updates.isEmpty && followedTags.isEmpty
                    ? nil
                    : { path.append(headingRoute) },
                onOpen: { path.append(headingRoute) }
            )
            .dashboardLeadingRegion()

            // The rows on screen are older than the reader asked for.
            if let failure = HomeSubscriptionsHandoff.refreshNotice(
                failure: subscriptions.refreshFailure, rowCount: rowCount
            ) {
                HStack(spacing: 12) {
                    RefreshFailedNotice(
                        title: "Couldn't refresh subscriptions", message: failure, retry: retrySubscriptions
                    )
                    .disabled(subscriptions.isRetrying)
                    subscriptionsRetryProgress
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                .dashboardLeadingRegion()
            }

            VStack(spacing: 0) {
                if !updateRows.isEmpty {
                    ForEach(Array(updateRows.enumerated()), id: \.element.id) { index, update in
                        WaitingRow(
                            update: update,
                            position: index + 1,
                            showsPosition: false,
                            // The saved copy speaks only for a work AO3 pinned.
                            library: WaitingListView.libraryID(update).flatMap { libraryFacts[$0] },
                            opensSubscriptionsForUnroutableUpdates: true,
                            adultRatingsByWork: adultRatings
                        )
                        .padding(.horizontal, 16)
                        .handoffRow(handoff, phase: phase, index: index, count: skeletonCount) {
                            subscriptionSkeleton(at: index)
                        }
                    }

                    if updates.count > limit {
                        subscriptionsMoreRow(
                            hidden: updates.count - limit,
                            label: HomeBoardCopy.moreUpdatesLabel(updates.count - limit),
                            tab: .waiting
                        )
                        .handoffRow(handoff, phase: phase, index: limit, count: skeletonCount) { EmptyView() }
                    }
                } else if !visibleRows.isEmpty {
                    ForEach(Array(visibleRows.enumerated()), id: \.element.id) { index, entry in
                        VStack(spacing: 0) {
                            if index > 0 {
                                Divider()
                                    .padding(.leading, newChapterRowInset)
                            }
                            subscriptionRow(entry)
                        }
                        .handoffRow(handoff, phase: phase, index: index, count: skeletonCount) {
                            subscriptionSkeleton(at: index)
                        }
                    }

                    if visibleEntries.count > limit {
                        subscriptionsMoreRow(hidden: visibleEntries.count - limit, label: nil, tab: .following)
                            .handoffRow(handoff, phase: phase, index: limit, count: skeletonCount) { EmptyView() }
                    }
                } else if phase != .loading {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionEmptyState(
                            message: HomeSubscriptionsCopy.emptyMessage(
                                isLoggedIn: auth.isLoggedIn,
                                loadFailed: subscriptions.loadFailed,
                                failure: subscriptions.refreshFailure
                            ),
                            systemImage: "bell"
                        )
                        if phase == .failed {
                            HStack(spacing: 12) {
                                Button("Try Again", action: retrySubscriptions)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.accentInk)
                                    .buttonStyle(.borderless)
                                    .minimumHitTarget()
                                    .disabled(subscriptions.isRetrying)
                                subscriptionsRetryProgress
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .handoffRow(handoff, phase: phase, index: 0, count: skeletonCount) {
                        subscriptionSkeleton(at: 0)
                    }
                }

                HomeSubscriptionsSkeletonRows(
                    handoff: handoff, phase: phase, count: skeletonCount, landed: max(rowCount, 1)
                ) { subscriptionSkeleton(at: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardLeadingRegion()
            // One view in a scroll view, not a List section, so the driver runs once here.
            // Home's primary content is Resume: this section is never announced.
            .loadingHandoff(
                handoff, phase: phase, sectionName: "Subscriptions",
                waitingOnAO3: subscriptionsPacing.isWaiting, announces: false,
                // A signed-out visit says nothing about how long the list is.
                countKey: auth.isLoggedIn ? HomeSubscriptionsHandoff.countKey : nil,
                rowCount: rowCount, refreshWaiting: { subscriptionsPacing.refresh() }
            )
        }
    }

    private func subscriptionsMoreRow(hidden: Int, label: String?, tab: SubscriptionsView.Tab) -> some View {
        VStack(spacing: 0) {
            Divider()
                .padding(.leading, newChapterRowInset)
            ListMoreRow(
                count: hidden,
                sectionTitle: "Subscriptions",
                leadingInset: newChapterRowInset,
                label: label,
                action: { path.append(SubscriptionsRoute(tab: tab)) }
            )
        }
    }

    private func subscriptionSkeleton(at index: Int) -> some View {
        VStack(spacing: 0) {
            if index > 0 {
                Divider()
                    .padding(.leading, newChapterRowInset)
            }
            HomeUpdateRowSkeleton()
        }
    }

    @ViewBuilder
    private func subscriptionRow(_ entry: CanonicalWork) -> some View {
        if let work = entry.local {
            HomeNewChapterRow(
                work: work,
                isSelecting: isSelecting,
                isSelected: allowsSelection(work) && selection.contains(work.id),
                onToggleSelection: { toggleSelection(work) },
                onSelect: selectAction(for: work)
            )
        } else if let remote = entry.remote {
            HomeNewChapterRow(remote: remote, onEnriched: noteEnrichedSubscription)
        }
    }

    private func noteEnrichedSubscription(_ enriched: AO3WorkSummary) {
        guard let index = subscriptions.works.firstIndex(where: { $0.id == enriched.id }) else { return }
        subscriptions.works[index] = enriched
    }

    private var subscriptionsSource: HomeSubscriptionsLoader.Source {
        let auth = auth
        let pacing = subscriptionsPacing
        return HomeSubscriptionsLoader.Source(
            session: { auth.isLoggedIn ? auth.sessionGeneration : nil },
            fetch: { try await pacing.scoped { try await auth.accountSubscriptions() } },
            count: {
                AO3AccountListCountsCache.shared.count(
                    for: .subscriptions,
                    authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
                )
            }
        )
    }

    private func retrySubscriptions() {
        subscriptions.retry(from: subscriptionsSource)
    }

    @ViewBuilder
    private var subscriptionsRetryProgress: some View {
        if subscriptions.isRetrying {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Trying again")
        }
    }

    private var mailCoveredWorkIDs: Set<Int> {
        #if os(iOS)
        let mailConnected = mailDriver.isConnected
        let mailUpdates = mailDriver.updates
        #else
        let mailConnected = false
        let mailUpdates: [SubscriptionUpdate] = []
        #endif
        return WorkUpdateChecker.mailCoveredWorkIDs(
            mailConnected: mailConnected,
            loadedSubscriptions: subscriptions.works,
            scanFollowedWorkIDs: subscriptionScan.file.followedWorkIDs,
            mailUpdates: mailUpdates
        )
    }

    private var isHomeCheckActive: Bool {
        isHomeVisible && router.selection == .home && path.isEmpty && scenePhase == .active
    }

    private func startHomeTagCheckIfNeeded() {
        guard isHomeCheckActive else { return }
        followedTagCheckTask?.cancel()
        followedTagCheckTask = Task {
            await followedTagUpdates.checkIfNeeded(
                screen: .home,
                in: context,
                ignoringCooldown: false,
                isScreenActive: { isHomeCheckActive }
            )
            await SavedSeriesWeeklyCheck.run(
                in: context,
                mail: {
                    #if os(iOS)
                    (mailDriver.isConnected, mailDriver.updates)
                    #else
                    (false, [])
                    #endif
                },
                isScreenActive: { isHomeCheckActive }
            )
        }
    }

    private func cancelHomeTagCheck() {
        followedTagCheckTask?.cancel()
        followedTagCheckTask = nil
        followedTagUpdates.cancelCheck()
    }

    private func refreshHome() async {
        // Pull to refresh lifts any maintenance hold for a single probe.
        await AO3Client.shared.invalidateCachedResponses()
        _ = await WorkMetadataRefresh.refresh(visibleHomeWorks, in: context, auth: auth)
        await subscriptions.load(from: subscriptionsSource)
        #if os(iOS)
        // The Subscriptions rows above can come from mail; reading it asks AO3 for nothing.
        await mailDriver.refresh()
        #endif
        cancelHomeTagCheck()
        await followedTagUpdates.checkIfNeeded(
            screen: .home,
            in: context,
            ignoringCooldown: true,
            isScreenActive: { isHomeCheckActive }
        )
    }

    private var visibleHomeWorks: [SavedWork] {
        unique(
            Array(readingNow.prefix(4))
                + Array(recentlyUpdated.prefix(3))
        )
    }

    private func unique(_ works: [SavedWork]) -> [SavedWork] {
        var seen = Set<UUID>()
        return works.filter { seen.insert($0.id).inserted }
    }

    /// The + and ••• of Home, one capsule. The + was New Queue alone (the Reading Queues
    /// shelf's first card, owner 2026-10-01); it is a menu now. The ••• is gated as a
    /// whole, not just its inner pieces: an empty slot showed a blank button when the
    /// Library was empty, and Privacy lives inside it, so it needs a home with no works.
    @ToolbarContentBuilder
    private var homePageActions: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            LibraryAddMenu(queueFirst: true, isImporting: isImportingFiles, perform: add)
        }
        .toolbarZoomSource("homeAdd", in: cardZoomNamespace)
        if !allLocalSectionWorks.isEmpty || hideMature {
            ToolbarItem(placement: .primaryAction) {
                WorkListMoreMenu {
                    if hideMature {
                        MatureRevealToggle()
                    }
                    if !allLocalSectionWorks.isEmpty {
                        Button {
                            enterSelectMode()
                        } label: {
                            Label("Select", systemImage: "checklist")
                        }
                    }
                }
                .labelStyle(.iconOnly)
            }
        }
    }

    private func add(_ action: LibraryAddAction) {
        switch action {
        case .newQueue:
            newQueueName = ""
            newQueueAsk.ask(from: "homeAdd")
        case .newCollection:
            newCollectionAsk.ask(from: "homeAdd")
        case .importFiles:
            isChoosingImportFiles = true
        }
    }

    private func librarySectionPage(_ route: LibrarySectionRoute) -> some View {
        LibrarySectionListView(
            kind: route.kind,
            originKicker: route.originKicker,
            initialSelecting: isSelecting,
            initialSelection: selection,
            opensOnWeek: route.opensOnWeek
        )
        .id(route)
    }

    /// Reading Now, over Home rather than on the Library tab.
    private func openReadingNow() {
        path.append(LibrarySectionRoute(kind: .readingNow, originKicker: "Home"))
    }

    private func markUpdateSeen(_ work: SavedWork) {
        guard work.hasUpdate else { return }
        work.knownChapterCount = work.postedChapterCount
        try? context.save()
    }

    /// False keeps the sheet open: the queue did not save (`NewReadingQueueSheet` says so).
    private func createQueue(_ options: NewQueueOptions) -> Bool {
        guard NewQueueSaving.create(named: newQueueName, hue: newQueueHue, options: options, in: context) else {
            return false
        }
        newQueueName = ""
        newQueueHue = nil
        newQueueAsk.isPresented = false
        return true
    }

    // MARK: Card details

    private func footer(_ kind: HomeSectionKind, _ work: SavedWork) -> String? {
        switch kind {
        case .readingNow:
            return WorkReadingPosition.cardProgressLabel(progress: work.publicationProgress)
        case .recentlyUpdated:
            let new = work.postedChapterCount - work.knownChapterCount
            return new > 0 ? "+\(new) new" : "Updated"
        }
    }

    /// Reading progress (0…1) for Reading Now cards: position over the work's AO3
    /// chapter count, falling back to the in-chapter scroll fraction.
    private func progress(_ kind: HomeSectionKind, _ work: SavedWork) -> Double? {
        kind == .readingNow ? work.readingProgress : nil
    }
}

private struct HomeProfileAvatar: View {
    let url: URL?
    let username: String?
    /// The account's identity colour (board 56: a solid circle). Nil keeps the tinted fallback.
    let identity: SubjectPalette?
    var size: CGFloat = 30

    @Environment(\.accentFill) private var accentFill
    @Environment(\.accentInk) private var accentInk
    @State private var cachedImage: Image?

    var body: some View {
        Group {
            if let cachedImage {
                cachedImage.resizable().scaledToFill()
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .background(identity?.accent ?? accentFill.opacity(0.16))
        .clipShape(Circle())
        .task(id: url) { cachedImage = Self.cachedImage(for: url) }
    }

    /// Home chrome is cache-only: if the profile screen's image load is not in
    /// URLCache, initials are more honest than issuing a decorative request.
    private static func cachedImage(for url: URL?) -> Image? {
        guard let url,
              let data = URLCache.shared.cachedResponse(for: URLRequest(url: url))?.data
        else { return nil }
        #if os(iOS)
        return UIImage(data: data).map(Image.init(uiImage:))
        #elseif os(macOS)
        return NSImage(data: data).map(Image.init(nsImage:))
        #else
        return nil
        #endif
    }

    @ViewBuilder
    private var fallback: some View {
        if let initial = username?.first {
            Text(String(initial).uppercased())
                .font(.system(size: size >= 40 ? 20 : 15, weight: .bold, design: .rounded))
                // Black or white by contrast: Dark/OLED's identity accent is a light tint.
                .foregroundStyle(identity?.labelOnAccent ?? accentInk)
        } else {
            Image(systemName: "person.crop.circle")
                .font(.system(size: size >= 40 ? 34 : 27, weight: .regular))
                .foregroundStyle(.primary)
        }
    }
}

struct HomeNewChapterRow: View {
    var work: SavedWork?
    var remote: AO3WorkSummary?
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)?
    var onSelect: (() -> Void)?
    var onEnriched: ((AO3WorkSummary) -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @Environment(DownloadQueue.self) private var downloads
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure
    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue

    @State private var enrichedRemote: AO3WorkSummary?
    /// Measured chapter lengths for a downloaded work (word-count bar heights).
    @State private var chapterLengths: ChapterLengths?

    init(
        work: SavedWork,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil,
        onSelect: (() -> Void)? = nil
    ) {
        self.work = work
        self.remote = nil
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.onSelect = onSelect
        self.onEnriched = nil
    }

    init(
        remote: AO3WorkSummary,
        onSelect: (() -> Void)? = nil,
        onEnriched: ((AO3WorkSummary) -> Void)? = nil
    ) {
        self.work = nil
        self.remote = remote
        self.isSelecting = false
        self.isSelected = false
        self.onToggleSelection = nil
        self.onSelect = onSelect
        self.onEnriched = onEnriched
    }

    private var displayedRemote: AO3WorkSummary? {
        enrichedRemote ?? remote
    }

    private var blurred: Bool {
        if let work {
            return gate.isBlurred(work, enabled: hideMature, mode: mode)
        }
        return displayedRemote.map { gate.isBlurred($0, enabled: hideMature, mode: mode) } ?? false
    }

    private var isHidden: Bool {
        if let work {
            return gate.isHidden(work, enabled: hideMature, mode: mode)
        }
        return displayedRemote.map { gate.isHidden($0, enabled: hideMature, mode: mode) } ?? false
    }

    private var newCount: Int {
        if let work {
            return max(0, work.postedChapterCount - work.knownChapterCount)
        }
        if let displayedRemote {
            return SubscriptionWatermarks.newChapterCount(
                for: displayedRemote,
                watermarks: SubscriptionWatermarks.load()
            )
        }
        return 0
    }

    private var rowTitle: String {
        work?.title ?? displayedRemote?.title ?? ""
    }

    private var downloadStatus: String? {
        guard let work, !gate.isConcealed(work, enabled: hideMature) else { return nil }
        return downloads.rowStatus(for: work)
    }

    private var rowRating: String? {
        if let rating = work?.rating, !rating.isEmpty { return rating }
        if let rating = displayedRemote?.rating, !rating.isEmpty { return rating }
        return nil
    }

    private var rowCategories: [String] {
        work?.workCategories ?? displayedRemote?.categories ?? []
    }

    private var rowWarnings: [String] {
        work?.workWarnings ?? displayedRemote?.warnings ?? []
    }

    private var rowCompletion: WorkCompletionStatus {
        if let status = work?.completionStatus { return status }
        if let displayedRemote {
            return WorkCompletionStatus(isComplete: displayedRemote.isComplete)
        }
        return .unknown
    }

    private var metaText: String {
        if let work {
            let author = work.author.trimmingCharacters(in: .whitespacesAndNewlines)
            let fandom = work.workFandoms.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(FandomDisplayName.bareTitle)
            let storedDate = work.dateUpdated.trimmingCharacters(in: .whitespacesAndNewlines)
            let when = storedDate.isEmpty ? nil : WorkStat.displayDate(storedDate)
            return [author.isEmpty ? nil : author, fandom, when]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        if let remote = displayedRemote {
            let author = remote.authorText.trimmingCharacters(in: .whitespacesAndNewlines)
            let fandom = remote.fandoms.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(FandomDisplayName.bareTitle)
            let storedDate = remote.dateUpdated.trimmingCharacters(in: .whitespacesAndNewlines)
            let when = storedDate.isEmpty ? nil : WorkStat.displayDate(storedDate)
            return [author.isEmpty ? nil : author, fandom, when]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        return ""
    }

    private var chapterBarLayout: ChapterBarLayout {
        if let work {
            return Self.chapterBarLayout(for: work, chapterLengths: chapterLengths, newCount: newCount)
        }
        if let remote = displayedRemote {
            return ChapterBarModel.layout(
                chapters: remote.chapters,
                progress: nil,
                weights: nil,
                newChapterCount: newCount,
                scale: .row
            )
        }
        return ChapterBarLayout()
    }

    static func chapterBarLayout(
        for work: SavedWork,
        chapterLengths: ChapterLengths? = nil,
        newCount: Int = 0
    ) -> ChapterBarLayout {
        ChapterBarModel.layout(
            chapters: work.chapters,
            progress: work.startedReadingProgress,
            isFinished: work.isFinished,
            weights: chapterLengths?.positions,
            heights: chapterLengths?.words,
            newChapterCount: newCount,
            scale: .row
        )
    }

    var body: some View {
        Group {
            if isHidden {
                EmptyView()
            } else if let work {
                localBody(work: work)
            } else if let remote = displayedRemote {
                remoteBody(remote: remote)
            }
        }
        .task(id: remote?.id) {
            if let remote {
                let result = await AO3SparseWorkEnricher.shared.enrich(remote)
                enrichedRemote = result
                if let result { onEnriched?(result) }
            }
        }
    }

    @ViewBuilder
    private func localBody(work: SavedWork) -> some View {
        Group {
            if blurred {
                obscuredBody { gate.reveal(work) }
            } else if isSelecting {
                Button { onToggleSelection?() } label: { rowContent }
                    .buttonStyle(.plain)
                    .localWorkContextMenu(work: work, onSelect: onSelect)
                    .accessibilityLabel([work.title, downloadStatus].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                    .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                NavigationLink(value: LocalWorkDestination.reader(work)) {
                    rowContent
                }
                .buttonStyle(.plain)
                .localWorkContextMenu(work: work, onSelect: onSelect)
            }
        }
        .downloadDimmed(work)
        .task(id: ChapterLengthCache.taskKey(for: work)) {
            chapterLengths = await ChapterLengthCache.lengths(for: work)
        }
    }

    @ViewBuilder
    private func remoteBody(remote: AO3WorkSummary) -> some View {
        if blurred {
            obscuredBody { gate.reveal(remote) }
        } else {
            NavigationLink(value: remote) {
                rowContent
            }
            .buttonStyle(.plain)
            .remoteWorkContextMenu(work: remote)
        }
    }

    @ViewBuilder
    private func obscuredBody(reveal: @escaping () -> Void) -> some View {
        rowContent.concealedForPrivacy(true, reveal: reveal)
    }

    private func rowSymbols(_ arrangement: WorkStatusIconGrid.Arrangement) -> some View {
        WorkStatusIconGrid(
            rating: rowRating,
            categories: rowCategories,
            warnings: rowWarnings,
            completion: rowCompletion,
            tileSize: arrangement == .row ? 18 : 24,
            announcesToVoiceOver: true,
            arrangement: arrangement,
            backed: true
        )
    }

    private var rowContent: some View {
        HStack(alignment: .center, spacing: 12) {
            if isSelecting {
                WorkSelectionBubble(isSelected: isSelected)
                    .opacity(blurred ? 0 : 1)
            }

            if symbolPlacement == .beside {
                rowSymbols(.grid)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: rowTitle)
                    : rowTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if symbolPlacement == .underTitle {
                    rowSymbols(.row)
                }

                ChapterBars(
                    layout: chapterBarLayout,
                    scale: .row,
                    height: 16
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: metaText)
                    : metaText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if let downloadStatus {
                    Text(downloadStatus).font(.caption.weight(.medium)).foregroundStyle(.accentInk)
                }
                if let preservation = work?.preservationState.badgeLabel {
                    WorkStateBadge(text: preservation, symbol: work?.preservationState.badgeSymbol ?? "")
                        .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            WorkPlusBadge(count: newCount)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

struct HomeQueueRow: View {
    let queue: ReadingQueue
    var precomputedSmartWorks: [SavedWork]?
    var horizontalPadding: CGFloat = 16
    let onOpenQueue: () -> Void
    let onStartWork: (SavedWork) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(\.accentFill) private var accentFill

    init(
        queue: ReadingQueue,
        precomputedSmartWorks: [SavedWork]? = nil,
        horizontalPadding: CGFloat = 16,
        onOpenQueue: @escaping () -> Void,
        onStartWork: @escaping (SavedWork) -> Void
    ) {
        self.queue = queue
        self.precomputedSmartWorks = precomputedSmartWorks
        self.horizontalPadding = horizontalPadding
        self.onOpenQueue = onOpenQueue
        self.onStartWork = onStartWork
    }

    /// The up-next work's measured chapters, so its "Ch N" matches its bars elsewhere.
    @State private var upNextLengths: ChapterLengths?

    private struct ResolvedState {
        let upNextWork: SavedWork?
        let worksBehind: [SavedWork]
        let emptyUpNextLabel: String
        let leftCount: Int
        let queueProgress: ReadingQueueFacts.Progress
        let queueFills: [Double]

        var isResume: Bool {
            // Not `readingProgress`: it guesses 1/N from AO3's chapter count for a work never opened.
            QueueUpNextAction.continues(upNextWork)
        }

        var actionTitle: String {
            QueueUpNextAction.title(for: upNextWork)
        }
    }

    private func resolveState() -> ResolvedState {
        let memberships = queue.kind == .smart ? [] : ReadingQueueService.orderedMemberships(in: queue)
        let queuedWorks: [SavedWork] = if queue.kind == .smart {
            precomputedSmartWorks ?? ReadingQueueService.orderedWorks(in: queue)
        } else {
            memberships.compactMap(\.work)
        }
        let visibleWorks = LibraryWorkSwipePrivacy.actionableWorks(queuedWorks, gate: gate, hideMature: hideMature)
        let visibleIDs = Set(visibleWorks.map(\.id))
        let visibleMemberships = memberships.filter { $0.work.map { visibleIDs.contains($0.id) } ?? false }
        let upNextWork: SavedWork?
        let worksBehind: [SavedWork]
        let emptyLabel: String
        let noVisibleWorks = visibleWorks.isEmpty ? ReadingQueueFacts.noVisibleWorksLabel(
            kind: queue.kind, works: queuedWorks, gate: gate, hideMature: hideMature, mode: matureMode
        ) : nil
        if queue.kind == .smart {
            upNextWork = visibleWorks.first { !$0.isFinished }
            if let first = upNextWork {
                let rest = visibleWorks.filter { $0.id != first.id }
                worksBehind = Array(([first] + rest).prefix(CoverStackLayout.maxBacks))
            } else {
                worksBehind = Array(visibleWorks.prefix(CoverStackLayout.maxBacks))
            }
            emptyLabel = noVisibleWorks ?? "All finished"
        } else {
            let split = ReadingQueueFacts.upNext(inMemberships: visibleMemberships)
            upNextWork = split.upNext
            var ordered = split.inLine
            if let upNext = split.upNext { ordered.insert(upNext, at: 0) }
            worksBehind = Array(ordered.prefix(CoverStackLayout.maxBacks))
            if let noVisibleWorks {
                emptyLabel = noVisibleWorks
            } else {
                let partition = ReadingQueueFacts.partition(memberships: visibleMemberships)
                if !partition.new.isEmpty {
                    emptyLabel = partition.new.count == 1
                        ? "1 new to sort"
                        : "\(partition.new.count) new to sort"
                } else if !partition.waiting.isEmpty {
                    emptyLabel = "Waiting for new chapters"
                } else {
                    emptyLabel = "All finished"
                }
            }
        }
        return ResolvedState(
            upNextWork: upNextWork,
            worksBehind: worksBehind,
            emptyUpNextLabel: emptyLabel,
            leftCount: visibleWorks.count { !$0.isFinished },
            queueProgress: ReadingQueueFacts.progress(of: visibleWorks.map(\.readingState)),
            queueFills: visibleWorks.map {
                ReadingQueueFacts.segmentFill(state: $0.readingState, progress: $0.readingProgress)
            }
        )
    }

    private func metaLine(for state: ResolvedState) -> String {
        guard let work = state.upNextWork else { return "No works" }
        var parts: [String] = []
        let author = work.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !author.isEmpty { parts.append(author) }
        if state.isResume {
            if let progress = work.readingProgress, progress > 0 {
                parts.append(WorkCoverMetadata.reading(
                    chapters: work.chapters, progress: progress, weights: upNextLengths?.positions
                ))
            } else if !work.chapters.isEmpty {
                parts.append("Ch \(work.chapters)")
            }
        } else {
            if work.wordCount > 0 {
                parts.append("\(work.wordCount.formatted()) words")
                if let estimate = ReadingQueueFacts.readingTimeEstimate(wordCount: work.wordCount) {
                    parts.append(estimate)
                }
            }
            if !work.hasEPUB {
                parts.append("not downloaded")
            }
        }
        return parts.joined(separator: " · ")
    }

    private var palette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
    }

    var body: some View {
        let state = resolveState()
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        coverButton(worksBehind: state.worksBehind)
                        detailsButton(state: state)
                    }
                    if state.upNextWork != nil {
                        HStack {
                            Spacer(minLength: 0)
                            startButton(state: state)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    coverButton(worksBehind: state.worksBehind)
                    detailsButton(state: state)
                    startButton(state: state)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 11)
        .modifier(QueueCardMenu(queue: queue))
        .task(id: ChapterLengthCache.taskKey(for: state.upNextWork)) {
            guard let upNextWork = state.upNextWork else { upNextLengths = nil; return }
            upNextLengths = await ChapterLengthCache.lengths(for: upNextWork)
        }
    }

    private func coverButton(worksBehind: [SavedWork]) -> some View {
        Button(action: onOpenQueue) {
            StackedWorkCover(
                kind: .queue,
                name: queue.displayName,
                identity: queue.id,
                hue: queue.hue,
                pickedHex: queue.colorHex,
                backs: worksBehind,
                size: CGSize(width: 52, height: 52)
            )
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }

    private func detailsButton(state: ResolvedState) -> some View {
        Button(action: onOpenQueue) {
            VStack(alignment: .leading, spacing: 1) {
                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: queue.displayName)
                    : queue.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if let work = state.upNextWork {
                    Text(dynamicTypeSize.isAccessibilitySize
                        ? AccessibilitySoftBreak.opportunities(in: work.title)
                        : work.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    HStack(spacing: 8) {
                        QueueProgressStrip(
                            progress: state.queueProgress,
                            palette: palette,
                            fills: state.queueFills,
                            height: 4,
                            gap: 3
                        )
                        .frame(maxWidth: .infinity)

                        Text("\(state.leftCount) to go")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                    }
                    .padding(.vertical, 2)

                    Text(metaLine(for: state))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                } else {
                    Text(state.emptyUpNextLabel)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func startButton(state: ResolvedState) -> some View {
        if let work = state.upNextWork {
            Button {
                guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else { return }
                onStartWork(work)
            } label: {
                Text(state.actionTitle)
                    .font(.subheadline.weight(.semibold))
                    // The theme's app colour (Sepia brown), not the fixed asset red.
                    .foregroundStyle(.accentInk)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(accentFill.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(state.actionTitle) \(work.title)")
        }
    }
}

/// The same section order in Open and Book pose.
nonisolated enum HomeFoldSections {
    enum Section: Hashable {
        case stats, resume, newChapters, readingNow, readingQueues, pinnedCollections, subscriptions
    }

    static let leading: [Section] = [.stats, .resume, .newChapters, .pinnedCollections]
    static let trailing: [Section] = [.readingNow, .readingQueues, .subscriptions]
}

/// Pure layout decision for Home's upright Duo two-column Reading Queues grid (`Duo-Portrait-Home`).
nonisolated enum HomeUprightDuoLayout {
    static let minimumTwoColumnWidth: CGFloat = 560
    static let singleColumnQueueLimit = 3
    static let twoColumnQueueLimit = 4

    static func usesTwoColumnQueues(duoLayout: DuoLayoutSignal, accessibilitySize: Bool) -> Bool {
        duoLayout.isUprightFold && !accessibilitySize && duoLayout.width >= minimumTwoColumnWidth
    }

    static func visibleQueueLimit(duoLayout: DuoLayoutSignal, accessibilitySize: Bool) -> Int {
        usesTwoColumnQueues(duoLayout: duoLayout, accessibilitySize: accessibilitySize)
            ? twoColumnQueueLimit
            : singleColumnQueueLimit
    }
}
