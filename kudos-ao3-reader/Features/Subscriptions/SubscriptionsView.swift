import SwiftData
import SwiftUI

/// Value route for pushing `SubscriptionsView` inside a path-backed `NavigationStack`
/// (Home's section header, See All, and unroutable-update row fallback).
struct SubscriptionsRoute: Hashable {
    /// The tab the rows on Home were showing: updates → Waiting, followed works → Following.
    var tab: SubscriptionsView.Tab = .waiting
    var kind: SubscriptionsView.FollowingKind = .works
}

/// One destination for subscription updates, followed works, and cleanup (boards
/// Subs-Main, Subs-MainMail, Subs-Works): Waiting · Following · Tidy up, and under
/// Following the kind of follow — works, series, authors or tags.
struct SubscriptionsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case waiting = "Waiting"
        case following = "Following"
        case tidyUp = "Tidy up"

        var id: String { rawValue }
    }

    /// Following's pills. Tags are followed in Kudos through AO3's public feeds;
    /// the other three are AO3 subscriptions.
    enum FollowingKind: String, CaseIterable, Identifiable {
        case works = "Works"
        case series = "Series"
        case authors = "Authors"
        case tags = "Tags"

        var id: String { rawValue }
    }

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)

        var failure: String? {
            if case let .failed(message) = self { return message }
            return nil
        }
    }

    private struct LoadKey: Hashable {
        let username: String?
        let isLoggedIn: Bool
        let reloadToken: Int
    }

    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var theme
    @Environment(AppRouter.self) private var router
    @Environment(SubscriptionScanService.self) private var scan
    @Environment(FollowedTagUpdateStore.self) private var tagUpdates
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(MailSubscriptionDriver.self) private var mailDriver
    #endif

    @Query(sort: \FollowedTag.followedAt) private var followedTags: [FollowedTag]

    @State private var selectedTab: Tab
    @State private var followingKind: FollowingKind
    @State private var isScreenVisible = false
    @State private var hostTab: AppTab?
    @State private var tagCheckTask: Task<Void, Never>?
    @State private var worksPagingTask: Task<Void, Never>?

    /// Home opens Following when it showed followed works rather than updates, and
    /// its Tags when followed tags were all it had.
    init(initialTab: Tab = .waiting, initialKind: FollowingKind = .works) {
        _selectedTab = State(initialValue: initialTab)
        _followingKind = State(initialValue: initialKind)
    }
    /// Session-only. Not stored: a new visit loads the AO3 page again.
    @State private var unfollowed = Set<Int>()
    @State private var followed = FollowedListPages()
    @State private var listsMoreError: String?
    @State private var phase = Phase.idle
    /// Series and author pages. Separate from `phase` so Tidy up still shows works
    /// if this load fails, and so a failure is an error rather than an empty group.
    @State private var listsPhase = Phase.idle
    @State private var reloadToken = 0
    @State private var worksLoadedFor: LoadKey?
    @State private var worksRevision = 0
    /// The session whose series and author pages are loaded, so a pill switch keeps them.
    @State private var listsLoadedFor: String?
    /// The account whose series and authors are on screen. Survives a reload, which
    /// clears `listsLoadedFor`.
    @State private var listsShownFor: String?
    @State private var worksWait = AO3PacingWaitToken()
    @State private var listsWait = AO3PacingWaitToken()
    /// `AO3SubscriptionWrites.revision` when the lists last loaded.
    @State private var listsRevision = 0
    @State private var showingLogin = false
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    private var loadKey: LoadKey {
        LoadKey(
            username: auth.username,
            isLoggedIn: auth.isLoggedIn,
            reloadToken: reloadToken
        )
    }

    /// Series and authors load when Following opens on a kind that shows them or
    /// counts them, not on Waiting, Tidy up or Following › Tags; once loaded for this
    /// session they stay (a visit to Tags must not throw away a second page).
    private var followedListsSession: String {
        "\(auth.username ?? "")|\(auth.isLoggedIn)|\(auth.sessionGeneration)|\(reloadToken)"
    }

    private var followedListsKey: String { "\(followedListsSession)|\(wantsFollowedLists)" }

    private var wantsFollowedLists: Bool { selectedTab == .following && followingKind != .tags }

    private var showsFollowedWorks: Bool { selectedTab == .following && followingKind == .works }

    private var isTagCheckActive: Bool {
        isScreenVisible && scenePhase == .active && (hostTab == nil || router.selection == hostTab)
    }

    private var visibleTagUpdates: [SubscriptionUpdate] {
        tagUpdates.visibleUpdates(for: followedTags, homeOnly: false)
    }

    private func startTagCheckIfNeeded() {
        guard isTagCheckActive else { return }
        tagCheckTask?.cancel()
        tagCheckTask = Task {
            await tagUpdates.checkIfNeeded(
                screen: .subscriptions,
                in: modelContext,
                ignoringCooldown: false,
                isScreenActive: { isTagCheckActive }
            )
        }
    }

    private func cancelTagCheck() {
        tagCheckTask?.cancel()
        tagCheckTask = nil
        tagUpdates.cancelCheck()
    }

    private func refreshFollowedTags() async {
        guard isTagCheckActive else { return }
        cancelTagCheck()
        await AO3Client.shared.invalidateCachedResponses()
        await tagUpdates.checkIfNeeded(
            screen: .subscriptions,
            in: modelContext,
            ignoringCooldown: true,
            isScreenActive: { isTagCheckActive }
        )
    }

    /// A count only where it is a real one: AO3's own figure for works, a whole
    /// list for series and authors ("4", or "20+" while pages remain), the local
    /// list for tags.
    private func kindTitle(_ kind: FollowingKind) -> String {
        let count: String? = switch kind {
        case .works:
            followedWorksCount
        case .series:
            hasFollowedLists
                ? SubscriptionsBoardCopy.pagedCount(followed.series.count, more: followed.seriesPage < followed.seriesTotal)
                : nil
        case .authors:
            hasFollowedLists
                ? SubscriptionsBoardCopy.pagedCount(followed.authors.count, more: followed.authorsPage < followed.authorsTotal)
                : nil
        case .tags:
            followedTags.isEmpty ? nil : followedTags.count.formatted()
        }
        return SubscriptionsBoardCopy.kindTitle(kind.rawValue, count: count)
    }

    private var followedWorksCount: String? {
        // After an Unfollow here the cached count is stale.
        guard unfollowed.isEmpty else { return nil }
        if worksLoadedFor == loadKey, !followed.worksHasMore {
            return followed.works.count.formatted()
        }
        return AO3AccountListCountsCache.shared.count(
            for: .subscriptions,
            authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
        )?.displayText
    }

    static func managementURL(username: String?) -> URL? {
        guard let username, let url = AO3Client.subscriptionsURL(username: username, page: 1),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        // Send the reader to the whole AO3 index, including series and authors.
        components.query = nil
        return components.url
    }

    private func pill(_ label: String, isSelected: Bool, select: @escaping () -> Void) -> some View {
        Button(action: select) {
            SubjectChip(
                text: label,
                style: .pill(isSelected: isSelected),
                palette: theme.scopePalette,
                fontWeight: .semibold,
                horizontalPadding: 13,
                verticalPadding: 7
            )
        }
        .buttonStyle(.plain)
        .minimumHitTarget(34)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The board's three-way switch. At accessibility sizes the segments could not
    /// hold their words, so the same choice wraps as pills.
    @ViewBuilder private var switcher: some View {
        if dynamicTypeSize.isAccessibilitySize {
            AccessibilityChipRail(horizontalPadding: CardListMetrics.sideMargin) {
                ForEach(Tab.allCases) { tab in
                    pill(tab.rawValue, isSelected: selectedTab == tab) { selectedTab = tab }
                }
            }
        } else {
            Picker("Show", selection: $selectedTab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, CardListMetrics.sideMargin)
        }
    }

    @ViewBuilder private var kindPills: some View {
        if dynamicTypeSize.isAccessibilitySize {
            AccessibilityChipRail(horizontalPadding: CardListMetrics.sideMargin) {
                ForEach(FollowingKind.allCases) { kind in
                    pill(kindTitle(kind), isSelected: followingKind == kind) { followingKind = kind }
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FollowingKind.allCases) { kind in
                        pill(kindTitle(kind), isSelected: followingKind == kind) { followingKind = kind }
                    }
                }
                .padding(.horizontal, CardListMetrics.sideMargin)
            }
            .horizontalScrollViewport()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                switcher
                if selectedTab == .following {
                    kindPills
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 6)

            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .appScreenSurface(.content)
        .navigationTitle("Subscriptions")
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ToolbarMenu(
                        items: moreMenuItems,
                        label: Label("More", systemImage: "ellipsis.circle")
                    )
                }
            }
            .onAppear {
                if hostTab == nil { hostTab = router.selection }
                // Back from a page that subscribed or unsubscribed: the lists load again.
                // Plain navigation and pill switches keep their loaded pages.
                if worksLoadedFor != nil, worksRevision != AO3SubscriptionWrites.revision { reloadToken += 1 }
                if listsRevision != AO3SubscriptionWrites.revision { listsLoadedFor = nil }
                isScreenVisible = true
                startTagCheckIfNeeded()
            }
            .onDisappear {
                isScreenVisible = false
                cancelTagCheck()
                worksPagingTask?.cancel()
            }
            .onChange(of: showsFollowedWorks) { _, showsWorks in
                if !showsWorks { worksPagingTask?.cancel() }
            }
            .onChange(of: followedListsSession) { _, _ in worksPagingTask?.cancel() }
            .onChange(of: router.selection) { _, _ in
                if isTagCheckActive {
                    startTagCheckIfNeeded()
                } else {
                    cancelTagCheck()
                }
                if router.selection != hostTab { worksPagingTask?.cancel() }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active, isTagCheckActive {
                    startTagCheckIfNeeded()
                } else {
                    cancelTagCheck()
                }
                if newPhase != .active { worksPagingTask?.cancel() }
            }
            .task(id: loadKey) {
                guard auth.isLoggedIn else {
                    worksPagingTask?.cancel()
                    followed.replaceWorks(with: nil)
                    worksLoadedFor = nil
                    unfollowed = []
                    followed.series = []
                    followed.authors = []
                    listsLoadedFor = nil
                    listsShownFor = nil
                    phase = .idle
                    listsPhase = .idle
                    return
                }
                guard worksLoadedFor != loadKey else { return }
                worksPagingTask?.cancel()
                await loadFollowing()
            }
            .task(id: followedListsKey) {
                guard wantsFollowedLists, auth.isLoggedIn, listsLoadedFor != followedListsSession else { return }
                await loadFollowedLists()
            }
            .sheet(isPresented: $showingLogin) { AO3LoginView() }
            .alert(
                "AO3",
                isPresented: Binding(
                    get: { listsMoreError != nil },
                    set: { if !$0 { listsMoreError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(listsMoreError ?? "")
            }
    }

    @ViewBuilder
    private var moreMenuItems: some View {
        // The app's one "…" order (pass2-1, T-284): Mature first.
        if hideMature {
            MatureRevealToggle()
        }
        if !visibleTagUpdates.isEmpty {
            Button {
                tagUpdates.markAllSeen()
            } label: {
                Label("Mark Tag Updates Seen", systemImage: "checkmark.circle")
            }
        }
        NavigationLink {
            SubscriptionsSourcesView()
        } label: {
            Label("Update sources", systemImage: "antenna.radiowaves.left.and.right")
        }
        NavigationLink {
            newToYouDestination
        } label: {
            Label("New to you", systemImage: "sparkles")
        }
        NavigationLink {
            AO3AccountWorksList(kind: .subscriptions)
        } label: {
            Label("All AO3 subscriptions", systemImage: "list.bullet")
        }
        if auth.isLoggedIn, let url = Self.managementURL(username: auth.username) {
            Button {
                router.open(url)
            } label: {
                Label("Manage on AO3", systemImage: "safari")
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .waiting:
            waitingContent
        case .following:
            switch followingKind {
            case .works: followingContent(scope: .works)
            case .series: followingContent(scope: .series)
            case .authors: followingContent(scope: .authors)
            case .tags:
                FollowedTagsListView(
                    showsStandaloneHeader: true,
                    onRefresh: { await refreshFollowedTags() }
                )
            }
        case .tidyUp:
            followingContent(scope: .tidyUp)
        }
    }

    /// An empty deck would read as "Nothing new to you", which is a loaded result,
    /// so a missing source keeps its own explanation on top of a blank deck.
    @ViewBuilder
    private var newToYouDestination: some View {
        #if os(iOS)
        if mailDriver.isConnected {
            NewToYouMailDeck()
        } else {
            disconnectedNewToYou
        }
        #else
        disconnectedNewToYou
        #endif
    }

    private var disconnectedNewToYou: some View {
        NewToYouCardsView(cards: [], showsEmptyState: false)
            .overlay {
                ContentUnavailableView {
                    Label("Source not connected", systemImage: "sparkles")
                } description: {
                    Text("Kudos has no new works to show until a source is connected.")
                } actions: {
                    NavigationLink("Update sources") {
                        SubscriptionsSourcesView()
                    }
                }
            }
    }

    @ViewBuilder
    private var waitingContent: some View {
        let localTagUpdates = visibleTagUpdates
        #if os(iOS)
        if mailDriver.isConnected {
            WaitingListView(
                updates: mailDriver.updates + localTagUpdates,
                showsEmptyState: false,
                mailSince: mailDriver.since,
                unverifiedCount: mailDriver.unverifiedCount,
                refreshError: mailDriver.errorMessage
            )
            .task { await mailDriver.refreshIfNeeded() }
            .refreshable {
                await mailDriver.refresh()
                await refreshFollowedTags()
            }
        } else {
            scanOrDisconnectedWaiting(tagUpdates: localTagUpdates)
        }
        #else
        scanOrDisconnectedWaiting(tagUpdates: localTagUpdates)
        #endif
    }

    /// Mail wins while it is connected. Otherwise a scan that has already looked
    /// at follows or locally followed tags show those rows; a cold account keeps
    /// the source prompt.
    @ViewBuilder
    private func scanOrDisconnectedWaiting(tagUpdates localTagUpdates: [SubscriptionUpdate]) -> some View {
        if showsScanWaiting {
            WaitingListView(
                updates: scan.updates + localTagUpdates,
                showsPosition: true,
                showsEmptyState: false,
                scanStatus: scanStatus,
                baselines: scan.partialBaselines,
                // The note describes a first look's alphabetical prefix, not a rescan's old rows.
                // Only when every row shown is this run's own: the note describes the
                // alphabetical prefix a first look has reached, not older snapshots.
                alphabeticalNote: showsAlphabeticalNote ? SubscriptionScanCopy.alphabeticalHonesty : nil,
                onCheck: canStartScan ? { startScan() } : nil
            )
            .refreshable { await refreshFollowedTags() }
        } else if !localTagUpdates.isEmpty || !followedTags.isEmpty {
            WaitingListView(
                updates: localTagUpdates,
                showsEmptyState: true
            )
            .refreshable { await refreshFollowedTags() }
        } else {
            disconnectedWaiting
        }
    }

    private var showsScanWaiting: Bool {
        scan.phase != .idle
            || !scan.file.followedWorkIDs.isEmpty
            || !scan.snapshots.isEmpty
            || !scan.updates.isEmpty
    }

    private var canStartScan: Bool {
        scan.phase != .running && scan.phase != .paused
    }

    private var scanStatus: WaitingScanStatus {
        let follows = scan.file.followedWorkIDs.count
        let followWord = follows == 1 ? "follow" : "follows"
        return WaitingScanStatus(
            checkedLabel: scan.latestCheckedAt.map {
                "Checked \($0.formatted(.relative(presentation: .named)))"
            },
            followsLine: "\(follows) \(followWord) · \(checkedFollows) checked",
            checkTitle: scan.dueCount > 0 ? "Check \(scan.dueCount)" : "Scan AO3",
            note: scan.statusNote,
            // Only the first look at every follow: a rescan keeps the waiting summary.
            coldStart: isFirstLook && !(scan.partialBaselines.isEmpty && !(scan.isActive && scan.snapshots.isEmpty))
                ? WaitingScanStatus.ColdStart(account: auth.username, follows: follows, checked: checkedFollows)
                : nil
        )
    }

    /// The note says the rows are the start of the alphabet: true only when every row
    /// shown is among the follows this run has already processed, in index order.
    private var showsAlphabeticalNote: Bool {
        let shown = scan.partialBaselines
        guard !shown.isEmpty, scan.checked > 0 else { return false }
        let processed = Set(scan.file.followedWorkIDs.prefix(scan.checked))
        return shown.allSatisfy { processed.contains($0.workID) }
    }

    /// Some follow has never been looked at.
    private var isFirstLook: Bool {
        let checked = Set(scan.snapshots.map(\.workID))
        return scan.file.followedWorkIDs.isEmpty || scan.file.followedWorkIDs.contains { !checked.contains($0) }
    }

    private var checkedFollows: Int {
        switch scan.phase {
        case .running, .paused, .stopped:
            return scan.checked
        case .idle, .finished:
            return scan.snapshots.filter { scan.file.followedWorkIDs.contains($0.workID) }.count
        }
    }

    private func startScan() {
        SubscriptionScanLaunch.start(scan: scan, auth: auth, modelContext: modelContext)
    }

    private var disconnectedWaiting: some View {
        WaitingListView(updates: [], showsEmptyState: false)
            .overlay {
                ContentUnavailableView {
                    Label("Mail source not connected", systemImage: "envelope")
                } description: {
                    Text("Kudos has no Waiting updates to show until a mail source is connected.")
                } actions: {
                    NavigationLink("Update sources") {
                        SubscriptionsSourcesView()
                    }
                }
            }
    }

    @ViewBuilder
    private func followingContent(scope: FollowingListView.Scope) -> some View {
        if !auth.isLoggedIn {
            ContentUnavailableView {
                Label("AO3 Subscriptions", systemImage: "bell")
            } description: {
                Text("Log in to AO3 to see the works, series, and authors you subscribe to.")
            } actions: {
                Button("Log In to AO3") { showingLogin = true }
            }
        } else {
            // Works, and series with authors, load on their own: neither waits for the
            // other or fails with it.
            let isWorks = scope == .works || scope == .tidyUp
            let error = isWorks ? phase.failure : listsPhase.failure
            let waiting = isWorks ? worksWait : listsWait
            LoadingHandoff(
                phase: SubscriptionsLoading.phase(
                    hasList: isWorks ? hasWorks : hasFollowedLists, failed: error != nil
                ),
                sectionName: "Subscriptions",
                layout: .list,
                waitingOnAO3: waiting.isWaiting,
                countKey: SubscriptionsLoading.countKey(scope, hidesMature: hideMature && matureMode == .hide),
                rowCount: followedRowCount(scope),
                refreshWaiting: { waiting.refresh() },
                skeleton: { FollowingSkeletonList(scope: scope) },
                content: {
                    if isWorks {
                        followedWorksList(scope: scope, refreshError: error)
                    } else {
                        followedLists(scope: scope, refreshError: error)
                    }
                },
                failure: { subscriptionFailure(error ?? "") },
                empty: { EmptyView() }
            )
        }
    }

    /// The works on screen are this account's. A reload keeps them.
    private var hasWorks: Bool {
        worksLoadedFor != nil && worksLoadedFor?.username == auth.username
    }

    private var hasFollowedLists: Bool {
        listsShownFor != nil && listsShownFor == auth.username
    }

    /// Rows to remember for the next skeleton.
    private func followedRowCount(_ scope: FollowingListView.Scope) -> Int? {
        switch scope {
        case .works: followed.works.filter { !unfollowed.contains($0.id) }.count
        case .series: followed.series.count
        case .authors: followed.authors.count
        case .tidyUp: nil
        }
    }

    private var snapshotsByWork: [Int: SubscriptionScanSnapshot] {
        Dictionary(scan.snapshots.map { ($0.workID, $0) }, uniquingKeysWith: { _, newer in newer })
    }

    private func followedWorksList(scope: FollowingListView.Scope, refreshError: String?) -> some View {
        FollowingListView(
            works: followed.works.map { scan.applying($0) },
            deletedIDs: scan.goneWorkIDs,
            snapshots: snapshotsByWork,
            scope: scope,
            sourceNote: scope == .tidyUp && followed.worksHasMore
                ? "Tidy up includes works loaded so far. Load more in Following to include more works."
                : nil,
            unfollowed: $unfollowed,
            worksHasMore: followed.worksHasMore,
            isLoadingMoreWorks: followed.loadingMoreWorks,
            // `startLoadingMoreWorks` adds only to the current load's page 1, so the button
            // is off while that page is on its way or has failed.
            onLoadMoreWorks: worksLoadedFor == loadKey ? { startLoadingMoreWorks() } : nil,
            refreshError: refreshError,
            onRetryRefresh: { Task { await loadFollowing() } }
        )
    }

    private func followedLists(scope: FollowingListView.Scope, refreshError: String?) -> some View {
        // Page 1 is on its way again: a page added now would leave a gap after it.
        let isReloading = listsPhase == .loading
        return FollowingListView(
            works: [],
            scope: scope,
            unfollowed: $unfollowed,
            series: followed.series,
            authors: followed.authors,
            seriesHasMore: followed.seriesPage < followed.seriesTotal,
            authorsHasMore: followed.authorsPage < followed.authorsTotal,
            isLoadingMoreSeries: followed.loadingMoreSeries,
            isLoadingMoreAuthors: followed.loadingMoreAuthors,
            onLoadMoreSeries: isReloading ? nil : { Task { await loadMore(.series) } },
            onLoadMoreAuthors: isReloading ? nil : { Task { await loadMore(.users) } },
            refreshError: refreshError,
            onRetryRefresh: { Task { await loadFollowedLists() } }
        )
    }

    private func subscriptionFailure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't load subscriptions", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { reloadToken += 1 }
        }
    }

    private func loadFollowing() async {
        phase = .loading
        // A response from an earlier login must not land here or expire a newer one.
        let expectedSessionGeneration = auth.sessionGeneration
        do {
            let loaded = try await worksWait.scoped {
                try await auth.accountSubscriptionIndex(type: .works, page: 1)
            }
            guard !Task.isCancelled, auth.sessionGeneration == expectedSessionGeneration else {
                // Not this session's answer. Still signed in (Verify Session moved the
                // session on): nothing else would ask again, as on Home (audit A20-6).
                if !Task.isCancelled, auth.isLoggedIn { await loadFollowing() }
                return
            }
            followed.replaceWorks(with: loaded)
            worksLoadedFor = loadKey
            worksRevision = AO3SubscriptionWrites.revision
            phase = .loaded
        } catch is CancellationError {
            return
        } catch AO3Error.authenticationRequired {
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration) else {
                if !Task.isCancelled, auth.isLoggedIn { await loadFollowing() }
                return
            }
            followed.replaceWorks(with: nil)
            worksLoadedFor = nil
            phase = .idle
        } catch {
            phase = .failed(UserFacingError.message(for: error))
        }
    }

    /// Page 1 of series, then page 1 of authors. Later pages wait for Load more.
    private func loadFollowedLists() async {
        listsPhase = .loading
        listsMoreError = nil
        let expectedSessionGeneration = auth.sessionGeneration
        do {
            let seriesLoaded = try await listsWait.scoped {
                try await auth.accountSubscriptionIndex(type: .series, page: 1)
            }
            guard !Task.isCancelled, auth.sessionGeneration == expectedSessionGeneration else {
                if !Task.isCancelled, auth.isLoggedIn { await loadFollowedLists() }
                return
            }
            let authorsLoaded = try await listsWait.scoped {
                try await auth.accountSubscriptionIndex(type: .users, page: 1)
            }
            guard !Task.isCancelled, auth.sessionGeneration == expectedSessionGeneration else {
                if !Task.isCancelled, auth.isLoggedIn { await loadFollowedLists() }
                return
            }
            followed.series = seriesLoaded.series
            followed.seriesPage = seriesLoaded.currentPage
            followed.seriesTotal = seriesLoaded.totalPages
            followed.authors = authorsLoaded.authors
            followed.authorsPage = authorsLoaded.currentPage
            followed.authorsTotal = authorsLoaded.totalPages
            listsPhase = .loaded
            listsShownFor = auth.username
            listsLoadedFor = followedListsSession
            listsRevision = AO3SubscriptionWrites.revision
        } catch is CancellationError {
            return
        } catch AO3Error.authenticationRequired {
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration) else {
                if !Task.isCancelled, auth.isLoggedIn { await loadFollowedLists() }
                return
            }
            followed.series = []
            followed.authors = []
            listsLoadedFor = nil
            listsShownFor = nil
            listsPhase = .idle
        } catch {
            listsPhase = .failed(UserFacingError.message(for: error))
        }
    }

    private func startLoadingMoreWorks() {
        guard showsFollowedWorks, isScreenVisible, scenePhase == .active,
              auth.isLoggedIn, worksLoadedFor == loadKey, followed.worksHasMore,
              worksPagingTask == nil else { return }
        let scope = followedListsSession
        worksPagingTask = Task {
            defer { worksPagingTask = nil }
            guard !Task.isCancelled, followedListsSession == scope else { return }
            await loadMore(.works)
        }
    }

    /// The page is dropped if its session or reload scope changed while in flight.
    private func loadMore(_ kind: AO3SubscriptionListType) async {
        let expectedSessionGeneration = auth.sessionGeneration
        let expectedScope = followedListsSession
        do {
            try await followed.loadMore(kind, scope: { followedListsSession }) { page in
                try await auth.accountSubscriptionIndex(type: kind, page: page)
            }
        } catch is CancellationError {
            return
        } catch AO3Error.authenticationRequired {
            guard !Task.isCancelled, followedListsSession == expectedScope else { return }
            await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration)
        } catch {
            guard !Task.isCancelled, followedListsSession == expectedScope else { return }
            listsMoreError = UserFacingError.message(for: error)
        }
    }
}

/// Board copy helpers for `SubscriptionsView` (board Subs-Works's "Works 18" pills).
enum SubscriptionsBoardCopy {
    /// "Works 18", or just "Works" when no honest count is known.
    static func kindTitle(_ name: String, count: String?) -> String {
        count.map { "\(name) \($0)" } ?? name
    }

    /// A list read a page at a time: its size once every page is in, a floor before.
    static func pagedCount(_ loaded: Int, more: Bool) -> String {
        more ? "\(loaded.formatted())+" : loaded.formatted()
    }
}

private struct SubscriptionsSourcesView: View {
    @Environment(AO3AuthService.self) private var auth
    @Environment(SubscriptionScanService.self) private var scan
    @Environment(\.modelContext) private var modelContext
    @State private var showingScan = false
    #if os(iOS)
    @Environment(MailSubscriptionDriver.self) private var mailDriver
    #endif

    var body: some View {
        updateSources
            .navigationDestination(isPresented: $showingScan) {
                ColdStartScanView(
                    progress: ColdStartScanView.Progress(scan),
                    unavailableReason: auth.isLoggedIn
                        ? nil
                        : "Log in to AO3 to scan subscriptions.",
                    notice: scan.statusNote,
                    onStart: { startScan() },
                    onPause: { scan.pause() },
                    onResume: { scan.resume() },
                    onCancel: { scan.cancel() }
                )
            }
    }

    private func startScan() {
        guard auth.isLoggedIn else { return }
        SubscriptionScanLaunch.start(scan: scan, auth: auth, modelContext: modelContext)
    }

    @ViewBuilder
    private var updateSources: some View {
        #if os(iOS)
        UpdateSourcesView(
            onScanAO3: {
                startScan()
                showingScan = true
            },
            mailConnected: mailDriver.isConnected,
            onConnectMail: { address, password in
                try await mailDriver.connect(address: address, appPassword: password)
            },
            onDisconnectMail: { try mailDriver.disconnect() }
        )
        #else
        UpdateSourcesView(onScanAO3: {
            startScan()
            showingScan = true
        })
        #endif
    }
}

#Preview {
    let view = NavigationStack { SubscriptionsView() }
        .environment(AO3AuthService())
        .environment(ThemeManager())
        .environment(AppRouter())
        .environment(SubscriptionScanService())
        .environment(FollowedTagUpdateStore())
    #if os(iOS)
    view.environment(MailSubscriptionDriver())
    #else
    view
    #endif
}

/// Reads a library snapshot at the moment the user starts a scan. The scan
/// never writes these works back.
@MainActor
private enum SubscriptionScanLaunch {
    static func start(
        scan: SubscriptionScanService,
        auth: AO3AuthService,
        modelContext: ModelContext
    ) {
        scan.start(
            username: auth.username ?? "",
            fetcher: LiveSubscriptionScanFetcher(auth: auth),
            library: libraryHints(in: modelContext),
            insightsModelContainer: modelContext.container
        )
    }

    private static func libraryHints(
        in modelContext: ModelContext
    ) -> [Int: SubscriptionScanLibraryHint] {
        let works = (try? modelContext.fetch(FetchDescriptor<SavedWork>())) ?? []
        var hints: [Int: SubscriptionScanLibraryHint] = [:]
        for work in works where !work.isPendingDeletion {
            guard let id = InsightsEventIdentity.ao3ID(for: work) else { continue }
            hints[id] = merged(
                hints[id],
                posted: SubscriptionScanWorkFacts.chapterCounts(work.chapters).posted,
                checked: work.lastUpdateCheck
            )
        }
        return hints
    }

    private static func merged(
        _ current: SubscriptionScanLibraryHint?,
        posted: Int?,
        checked: Date?
    ) -> SubscriptionScanLibraryHint {
        guard let current else {
            return SubscriptionScanLibraryHint(postedChapters: posted, lastChecked: checked)
        }
        let lastChecked: Date? = switch (current.lastChecked, checked) {
        case let (old?, new?): max(old, new)
        case let (old?, nil): old
        case let (nil, new?): new
        case (nil, nil): nil
        }
        return SubscriptionScanLibraryHint(
            postedChapters: posted ?? current.postedChapters,
            lastChecked: lastChecked
        )
    }
}
