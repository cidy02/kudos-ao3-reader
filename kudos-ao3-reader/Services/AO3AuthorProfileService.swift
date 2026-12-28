import Foundation

@MainActor
enum AO3AuthorProfileFetcher {
    struct Page {
        let html: String
        let isStale: Bool
    }

    static func authenticationScope(for auth: AO3AuthService) -> String {
        auth.isLoggedIn ? "signed-in:\(auth.username ?? "unknown")" : "anonymous"
    }

    /// A private-cache key that also splits two sessions of the *same* signed-in
    /// username: `AO3AuthService.sessionGeneration` bumps on every login/restore/
    /// logout/session-clear (and on a successful on-demand `verifySession()`), so
    /// logging out and back in as the same user gets a fresh scope here even
    /// though `authenticationScope(for:)`'s string alone is unchanged. Any private,
    /// per-account cache (Inbox HTML/forms, account-list page HTML, cached list
    /// counts, cross-remount pagination snapshots) should key on this rather than
    /// on the bare scope string, so a same-username relogin can never resurface
    /// the prior session's cached content (T91-RF3/RF5).
    static func sessionScopedCacheScope(for auth: AO3AuthService) -> String {
        "\(authenticationScope(for: auth))#session-\(auth.sessionGeneration)"
    }

    /// Reads an own-profile avatar from an already-cached dashboard page. This
    /// never falls through to `page(at:)`, so Home chrome cannot cause AO3 traffic.
    static func cachedDashboardAvatarURL(
        for route: AO3AuthorRoute,
        auth: AO3AuthService
    ) async -> URL? {
        let scopes = [
            sessionScopedCacheScope(for: auth),
            authenticationScope(for: auth)
        ]
        for scope in scopes {
            let key = AO3AuthorPageCache.Key(
                url: route.dashboardURL,
                authenticationScope: scope
            )
            guard let html = await AO3AuthorPageCache.shared.staleValue(for: key) else { continue }
            let header = try? await AO3Client.parseOffMainActor(
                label: "AO3AuthorProfileFetcher.parseAuthorDashboard"
            ) {
                try AO3Client.parseAuthorDashboard(html, route: route)
            }
            guard let avatarURL = header?.identity.avatarURL else { continue }
            return avatarURL
        }
        return nil
    }

    static func page(
        at url: URL,
        auth: AO3AuthService,
        cacheScope: String? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        bypassCache: Bool = false,
        client: AO3Client = .shared
    ) async throws -> Page {
        let key = AO3AuthorPageCache.Key(
            url: url,
            authenticationScope: cacheScope ?? authenticationScope(for: auth)
        )
        guard isCurrent() else { throw CancellationError() }
        if !bypassCache, let cached = await AO3AuthorPageCache.shared.value(for: key) {
            guard isCurrent() else { throw CancellationError() }
            return Page(html: cached, isStale: false)
        }

        // Capture the cookie-bearing request before another await. A later
        // session change must never make an old cache key fetch/insert the new
        // account's private HTML.
        guard isCurrent() else { throw CancellationError() }
        let request = auth.isLoggedIn ? try auth.authenticatedRequest(for: url) : nil
        do {
            let html = try await AO3RequestCoordinator.shared.withSlot {
                if let request {
                    try await client.authenticatedPageHTML(for: request)
                } else {
                    try await client.getHTML(url)
                }
            }
            guard isCurrent() else { throw CancellationError() }
            await AO3AuthorPageCache.shared.insert(html, for: key)
            guard isCurrent() else { throw CancellationError() }
            return Page(html: html, isStale: false)
        } catch is CancellationError {
            throw CancellationError()
        } catch AO3Error.authenticationRequired {
            // Never hide an expired session behind cached authenticated markup.
            guard isCurrent() else { throw CancellationError() }
            throw AO3Error.authenticationRequired
        } catch {
            guard isCurrent() else { throw CancellationError() }
            // An error that is not an `AO3Error` is the connection's, so it counts as
            // "could not reach AO3".
            if (error as? AO3Error)?.allowsStalePage ?? true,
               let stale = await AO3AuthorPageCache.shared.staleValue(for: key) {
                guard isCurrent() else { throw CancellationError() }
                return Page(html: stale, isStale: true)
            }
            throw error
        }
    }

    static func invalidate(
        _ url: URL,
        auth: AO3AuthService,
        cacheScope: String? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard isCurrent() else { return }
        let key = AO3AuthorPageCache.Key(
            url: url,
            authenticationScope: cacheScope ?? authenticationScope(for: auth)
        )
        await AO3AuthorPageCache.shared.removeValue(for: key)
    }

    static func invalidateAuthorDashboards(
        username: String,
        authenticationScope: String
    ) async {
        await AO3AuthorPageCache.shared.removeAuthorDashboards(
            username: username,
            authenticationScope: authenticationScope
        )
    }

    static func invalidateInbox(
        username: String,
        cacheScope: String,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard isCurrent() else { return }
        guard let inboxPath = AO3Client.inboxURL(username: username, page: 1)?.path else {
            return
        }
        await AO3AuthorPageCache.shared.removePages(
            path: inboxPath,
            authenticationScope: cacheScope
        )
    }
}

@MainActor
@Observable
final class AO3AuthorProfileModel {
    typealias PageLoader = @MainActor (
        _ url: URL,
        _ auth: AO3AuthService,
        _ bypassCache: Bool
    ) async throws -> AO3AuthorProfileFetcher.Page

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
        case unavailable
    }

    private(set) var route: AO3AuthorRoute
    var selectedTab: AO3AuthorProfileTab = .works
    private(set) var selectedFandom: AO3AuthorFandom?
    private(set) var header: AO3AuthorHeader?
    private(set) var about: AO3AuthorAbout?
    private(set) var works: [AO3WorkSummary] = []
    private(set) var series: [AO3SeriesSummary] = []
    private(set) var bookmarks: [AO3AuthorBookmark] = []
    /// Kudos-sorted works for the overview carousel. Independent of `works`
    /// so opening Most Kudos never clobbers the default works index.
    private(set) var popularWorks: [AO3WorkSummary] = []
    private(set) var popularPhase: Phase = .idle
    private(set) var popularHasMore = false
    private(set) var seriesPhase: Phase = .idle
    private(set) var bookmarksPhase: Phase = .idle
    private(set) var headerPhase: Phase = .idle
    private(set) var headerFailureSystemImage = "exclamationmark.triangle"
    private(set) var contentPhase: Phase = .idle
    private(set) var isLoadingMore = false
    private(set) var loadMoreError: String?
    private(set) var isShowingStaleCache = false
    private(set) var isPerformingSubscription = false
    private(set) var isPerformingModeration = false
    /// Set after a successful confirm-page fetch; the UI presents a native dialog.
    private(set) var pendingModerationForm: AO3AuthorModerationForm?
    /// Snapshot for submit — SwiftUI alert dismiss clears `pendingModerationForm`
    /// before the confirm button's `Task` runs, so submit must read this instead.
    /// Internal getter so tests can assert it survives `moderationAlertDidDismiss()`.
    private(set) var moderationFormForSubmit: AO3AuthorModerationForm?
    private(set) var actionMessage: String?

    /// 1u's three segments. `.works` is what this screen has always shown;
    /// `.collectedWorks` is AO3's own "Works in Collections", and `.gifts` is
    /// works given TO this user. All three render the standard work blurb, so
    /// `parseAuthorWorksPage` reads every one of them.
    private(set) var worksScope: AO3AuthorRoute.Content = .works
    /// 1v's sheet. AO3 sorts this index server-side, so a change here is a
    /// refetch rather than a resort of what is already loaded — sorting only
    /// the rows on screen would reorder page 1 and call it the whole list.
    private(set) var worksSort: AO3WorksSort = .default
    /// The rest of 1v's sheet — the facets AO3 will not re-query for this index.
    /// Deliberately separate from `worksSort`: that one maps to AO3's own query
    /// parameters and so costs a refetch, while these narrow the pages already
    /// parsed, in place and offline. Same sheet, two different costs.
    private(set) var worksFilters = AO3SearchFilters()
    /// 1u's hero totals. `nil` until fetched, and it stays `nil` for anyone but
    /// the signed-in account — otwarchive's `StatsController` sets
    /// `@user = current_user` behind `users_only`, so there is no stats page for
    /// another author and asking for one would just 403.
    private(set) var stats: AO3UserStats?

    private var worksPage = 0
    private var worksTotalPages = 1
    private var seriesPage = 0
    private var seriesTotalPages = 1
    private var bookmarksPage = 0
    private var bookmarksTotalPages = 1
    private var loadedTabs = Set<AO3AuthorProfileTab>()
    private var authenticationScope = ""
    private var activeTask: Task<Void, Never>?
    private var sectionTasks: [AuthorProfileOverviewSection: Task<Void, Never>] = [:]
    private var requestedOverviewSections = Set<AuthorProfileOverviewSection>()
    /// The screen went away with its page or rows still loading.
    @ObservationIgnored private var wasInterrupted = false
    /// Whose "Waiting on AO3…" each overview section's reload lights. Set by the page.
    @ObservationIgnored var overviewWaitIDs: [AuthorProfileOverviewSection: UInt64] = [:]
    typealias ModerationSubmitter = @MainActor (AO3AuthorModerationForm, AO3AuthService) async throws -> String

    private let pageLoader: PageLoader
    private let moderationSubmitter: ModerationSubmitter
    private let dashboardOnly: Bool
    private let overviewMode: Bool
    private let reloadsHeaderAfterModeration: Bool
    /// Optional anonymous page-1 works HTML fetched by queue-source counts,
    /// consumed once when opening Works signed out.
    private var pendingPreloadedWorksHTML: String?
    /// True once the Works list was drawn from the queue's own page-1 fetch, so
    /// a failing (offline) dashboard request cannot hide those works.
    private var servedPreloadedWorks = false
    private let onWorksPageOneLoaded: (@MainActor () -> Void)?
    private var didNotifyWorksPageOneLoaded = false
    private let userIDStoreDefaults: UserDefaults

    init(
        route: AO3AuthorRoute,
        dashboardOnly: Bool = false,
        overviewMode: Bool = false,
        reloadsHeaderAfterModeration: Bool = true,
        pageLoader: PageLoader? = nil,
        moderationSubmitter: ModerationSubmitter? = nil,
        // After the closures above so existing trailing-closure callers still bind `pageLoader`.
        preloadedWorksHTML: String? = nil,
        onWorksPageOneLoaded: (@MainActor () -> Void)? = nil,
        userIDStoreDefaults: UserDefaults = .standard
    ) {
        self.route = route
        self.dashboardOnly = dashboardOnly
        self.overviewMode = overviewMode
        self.reloadsHeaderAfterModeration = reloadsHeaderAfterModeration
        pendingPreloadedWorksHTML = preloadedWorksHTML
        self.onWorksPageOneLoaded = onWorksPageOneLoaded
        self.userIDStoreDefaults = userIDStoreDefaults
        self.moderationSubmitter = moderationSubmitter ?? { form, auth in
            try await auth.submitAuthorModeration(form)
        }
        self.pageLoader = pageLoader ?? { url, auth, bypassCache in
            try await AO3AuthorProfileFetcher.page(
                at: url,
                auth: auth,
                cacheScope: dashboardOnly ? AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth) : nil,
                bypassCache: bypassCache
            )
        }
    }

    func applyInitialTab(_ tab: AO3AuthorProfileTab) {
        selectedTab = tab
        if tab == .gifts { worksScope = .gifts }
    }

    func applyInitialWorksSort(_ sort: AO3WorksSort) {
        worksSort = sort
    }

    var hasMore: Bool {
        switch selectedTab {
        case .works, .gifts: worksPage < worksTotalPages
        case .series: seriesPage < seriesTotalPages
        case .bookmarks: bookmarksPage < bookmarksTotalPages
        case .about: false
        }
    }

    var currentPage: Int {
        switch selectedTab {
        case .works, .gifts: worksPage
        case .series: seriesPage
        case .bookmarks: bookmarksPage
        case .about: 1
        }
    }

    var totalPages: Int {
        switch selectedTab {
        case .works, .gifts: worksTotalPages
        case .series: seriesTotalPages
        case .bookmarks: bookmarksTotalPages
        case .about: 1
        }
    }

    var latestWork: AO3WorkSummary? {
        header?.recentWorks?.first ?? works.first
    }

    var overviewSeries: [AO3SeriesSummary] {
        header?.recentSeries ?? series
    }

    var overviewBookmarks: [AO3AuthorBookmark] {
        header?.recentBookmarks ?? bookmarks
    }

    var overviewPopularWorks: [AO3WorkSummary] {
        if !popularWorks.isEmpty { return popularWorks }
        if case .failed = popularPhase {
            return (header?.recentWorks ?? []).sorted { ($0.kudos ?? 0) > ($1.kudos ?? 0) }
        }
        return []
    }

    func activate(auth: AO3AuthService) {
        let scope = dashboardOnly
            ? AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
            : AO3AuthorProfileFetcher.authenticationScope(for: auth)
        if authenticationScope != scope {
            // The first activation only learns the scope; resetting then would
            // throw away an initial tab, scope or sort the destination just
            // applied (Most Kudos > See All lost its kudos sort, R468).
            let isFirstActivation = authenticationScope.isEmpty
            authenticationScope = scope
            if !isFirstActivation { resetForAuthenticationChange() }
        }
        let needsContent = !dashboardOnly && !overviewMode && !loadedTabs.contains(selectedTab)
        guard headerPhase != .loaded || needsContent else { return }
        launch {
            if self.pendingPreloadedWorksHTML != nil, !self.dashboardOnly, !self.overviewMode,
               self.selectedTab == .works {
                // The works page is already in hand: draw it before (and whatever
                // happens to) the dashboard request that opening an author makes.
                self.headerPhase = .loaded
                await self.loadSelectedTab(auth: auth)
            }
            await self.loadHeader(auth: auth)
            guard self.headerPhase == .loaded else { return }
            if self.overviewMode {
                self.requestedOverviewSections.insert(.about)
                await self.loadAbout(auth: auth)
                await self.reloadRequestedOverviewSections(auth: auth)
                return
            }
            await self.loadSelectedTab(auth: auth)
            await self.loadOwnStats(auth: auth)
        }
    }

    func selectTab(_ tab: AO3AuthorProfileTab, auth: AO3AuthService) {
        guard selectedTab != tab else { return }
        let previous = selectedTab
        selectedTab = tab
        loadMoreError = nil
        if previous == .gifts || tab == .gifts {
            worksScope = tab == .gifts ? .gifts : .works
            works = []
            worksPage = 0
            worksTotalPages = 1
            loadedTabs.remove(.works)
            loadedTabs.remove(.gifts)
        }
        if loadedTabs.contains(tab) {
            activeTask?.cancel()
            contentPhase = .loaded
            return
        }
        launch { await self.loadSelectedTab(auth: auth) }
    }

    func selectScope(_ route: AO3AuthorRoute, auth: AO3AuthService) {
        guard self.route != route else { return }
        let keepsAccountAbout = self.route.username.localizedCaseInsensitiveCompare(route.username)
            == .orderedSame
        self.route = route
        selectedFandom = nil
        stats = nil
        resetWorksScoping()
        if !keepsAccountAbout { about = nil }
        resetScopedContent(keepingAbout: keepsAccountAbout)
        cancelSectionTasks()
        launch {
            await self.loadHeader(auth: auth)
            guard self.headerPhase == .loaded else { return }
            if self.overviewMode {
                self.requestedOverviewSections.insert(.about)
                await self.loadAbout(auth: auth)
                await self.reloadRequestedOverviewSections(auth: auth)
                return
            }
            await self.loadSelectedTab(auth: auth)
            await self.loadOwnStats(auth: auth)
        }
    }

    /// The fandom facet belongs to the plain works index — AO3 offers it there
    /// and not on the other two — so a scope change drops it rather than
    /// carrying a filter the new page cannot honour.
    private var worksBaseURL: URL {
        if worksScope == .works, let fandomURL = selectedFandom?.url {
            return AO3WorksSort.appending(worksSort, filters: worksFilters, to: fandomURL)
        }
        return route.contentURL(worksScope, sort: worksSort, filters: worksFilters)
    }

    func selectWorksScope(_ scope: AO3AuthorRoute.Content, auth: AO3AuthService) {
        guard selectedTab == .works, worksScope != scope else { return }
        worksScope = scope
        selectedFandom = nil
        reloadWorks(auth: auth)
    }

    func applyWorksSort(_ sort: AO3WorksSort, auth: AO3AuthService) {
        guard selectedTab == .works, worksSort != sort else { return }
        worksSort = sort
        reloadWorks(auth: auth)
    }

    /// No refetch, unlike `applyWorksSort`: these facets are read off blurbs the
    /// app has already parsed, so re-asking AO3 would spend a request to receive
    /// the same page back.
    func applyWorksFilters(_ filters: AO3SearchFilters) {
        guard selectedTab == .works, worksFilters != filters else { return }
        worksFilters = filters
    }

    /// A new author or authentication scope keeps the visible tab, but resets
    /// that tab to AO3's own ordering. Gifts must stay paired with its Gifts scope;
    /// otherwise the title says Gifts while the model requests Works.
    private func resetWorksScoping() {
        worksScope = selectedTab == .gifts ? .gifts : .works
        worksSort = .default
        // Same reason as the sort: a narrowed list carried onto another author
        // would hide works the reader never asked to hide, and the emptiness
        // would look like that author having nothing.
        worksFilters = AO3SearchFilters()
    }

    /// Fetched beside the header rather than with the works page, because it is
    /// one figure set for the account and does not change when the scope, the
    /// sort or the page does.
    ///
    /// Failure is silent on purpose: the hero simply keeps the works count it
    /// already had. A stats page that 403s or changes shape should not put an
    /// error on a screen whose list loaded perfectly well.
    private func loadOwnStats(auth: AO3AuthService) async {
        guard stats == nil, ownsThisRoute(auth: auth),
              let url = AO3Client.userStatsURL(username: route.username)
        else { return }
        let expectedRoute = route
        let loaded = try? await parsedPage(
            at: url, auth: auth, bypassCache: false, label: "AO3AuthorProfileModel.parseUserStats"
        ) {
            try AO3Client.parseUserStats(from: $0)
        }
        guard let loaded, route == expectedRoute, !loaded.value.isEmpty else { return }
        stats = loaded.value
    }

    /// Stats belong to the account, not a pseud, so a pseud route has none.
    private func ownsThisRoute(auth: AO3AuthService) -> Bool {
        route.pseud == nil
            && auth.isLoggedIn
            && auth.username?.localizedCaseInsensitiveCompare(route.username) == .orderedSame
    }

    private func reloadWorks(auth: AO3AuthService) {
        works = []
        worksPage = 0
        worksTotalPages = 1
        loadedTabs.remove(.works)
        launch { await self.loadWorks(auth: auth, page: 1, replace: true) }
    }

    func selectFandom(_ fandom: AO3AuthorFandom?, auth: AO3AuthService) {
        guard selectedTab == .works, selectedFandom != fandom else { return }
        selectedFandom = fandom
        reloadWorks(auth: auth)
    }

    func loadMore(auth: AO3AuthService) {
        guard hasMore, !isLoadingMore else { return }
        let nextPage = currentPage + 1
        loadMoreError = nil
        isLoadingMore = true
        launch {
            defer { self.isLoadingMore = false }
            do {
                switch self.selectedTab {
                case .works, .gifts:
                    try await self.fetchWorks(auth: auth, page: nextPage, replace: false)
                case .series:
                    try await self.fetchSeries(auth: auth, page: nextPage, replace: false)
                case .bookmarks:
                    try await self.fetchBookmarks(auth: auth, page: nextPage, replace: false)
                case .about:
                    break
                }
            } catch is CancellationError {
                return
            } catch {
                self.loadMoreError = Self.message(for: error)
            }
        }
    }

    func retry(auth: AO3AuthService) {
        launch {
            if self.headerPhase != .loaded {
                await self.loadHeader(auth: auth, bypassCache: true)
            }
            guard self.headerPhase == .loaded else {
                await self.finishInterruptedLoads(auth: auth)
                return
            }
            if self.overviewMode {
                await self.loadAbout(auth: auth, bypassCache: true)
                await self.reloadRequestedOverviewSections(auth: auth, bypassCache: true, onlyInterrupted: true)
                return
            }
            await self.loadSelectedTab(auth: auth, force: true, bypassCache: true)
        }
    }

    func refresh(auth: AO3AuthService) async {
        // `bypassCache: true` below skips `AO3AuthorPageCache` only. Signed out,
        // the fetch beneath it lands in the session's `URLCache`, and AO3 serves
        // `/users/<n>/works` and `/users/<n>/bookmarks` as `max-age=600, public`
        // — so without this the gesture re-renders the same bytes for ten minutes
        // on exactly the screen where "has this author posted since?" is the point.
        await AO3Client.shared.invalidateCachedResponses()
        let task = launch {
            await self.loadHeader(auth: auth, bypassCache: true)
            guard !Task.isCancelled else { return }
            guard self.headerPhase == .loaded else {
                await self.finishInterruptedLoads(auth: auth)
                return
            }
            if self.overviewMode {
                self.cancelSectionTasks()
                self.requestedOverviewSections.insert(.about)
                await self.loadAbout(auth: auth, bypassCache: true)
                await self.reloadRequestedOverviewSections(auth: auth, bypassCache: true)
                return
            }
            await self.loadSelectedTab(auth: auth, force: true, bypassCache: true)
        }
        await task.value
    }

    func toggleSubscription(auth: AO3AuthService) async {
        guard let form = header?.subscriptionForm, !isPerformingSubscription else { return }
        isPerformingSubscription = true
        actionMessage = nil
        defer { isPerformingSubscription = false }
        await performFencedAuthorAction(auth: auth) { actionRoute, actionAuthenticationScope in
            let message = try await auth.submitAuthorSubscription(form)
            await AO3AuthorProfileFetcher.invalidateAuthorDashboards(
                username: actionRoute.username,
                authenticationScope: actionAuthenticationScope
            )
            return message
        } onSuccess: { message in
            actionMessage = message
            if reloadsHeaderAfterModeration {
                await reloadHeaderTracked(auth: auth)
            }
        }
    }

    /// Fetches AO3's block/mute confirm page, parses the form, and stages it for a
    /// native confirmation screen — never opens the in-app browser. Signed-out taps
    /// set `actionMessage` to "Log in to AO3 first." (same alert as Subscribe).
    func beginModeration(action: AO3AuthorWebAction, auth: AO3AuthService) async {
        guard action.kind == .block || action.kind == .mute,
              !isPerformingModeration else { return }
        guard auth.isLoggedIn else {
            actionMessage = AO3WriteError.notSignedIn.localizedDescription
            return
        }
        isPerformingModeration = true
        actionMessage = nil
        pendingModerationForm = nil
        moderationFormForSubmit = nil
        defer { isPerformingModeration = false }
        await performFencedAuthorAction(auth: auth) { actionRoute, _ in
            let page = try await pageLoader(action.url, auth, true)
            let html = page.html
            let referer = action.url
            let webKind = action.kind
            let targetUsername = actionRoute.username
            return try await AO3Client.parseOffMainActor(
                label: "AO3AuthorProfileModel.parseAuthorModerationForm"
            ) {
                try AO3Client.parseAuthorModerationForm(
                    html,
                    referer: referer,
                    webKind: webKind,
                    targetUsername: targetUsername
                )
            }
        } onSuccess: { form in
            // Keep a submit snapshot; the alert binding may clear `pending` on dismiss.
            moderationFormForSubmit = form
            pendingModerationForm = form
        }
    }

    func confirmPendingModeration(auth: AO3AuthService) async {
        // Prefer the snapshot — alert dismiss often nils `pendingModerationForm` first.
        guard let form = moderationFormForSubmit ?? pendingModerationForm,
              !isPerformingModeration else { return }
        isPerformingModeration = true
        actionMessage = nil
        pendingModerationForm = nil
        moderationFormForSubmit = nil
        defer { isPerformingModeration = false }
        await performFencedAuthorAction(auth: auth) { actionRoute, actionAuthenticationScope in
            let message = try await moderationSubmitter(form, auth)
            await AO3AuthorProfileFetcher.invalidateAuthorDashboards(
                username: actionRoute.username,
                authenticationScope: actionAuthenticationScope
            )
            return message
        } onSuccess: { message in
            actionMessage = message
            if reloadsHeaderAfterModeration {
                await reloadHeaderTracked(auth: auth)
            }
        }
    }

    /// The stale-response fence shared by the three authenticated author actions
    /// (Subscribe, block/mute begin, block/mute confirm): captures the route /
    /// authentication scope / session generation *before* `operation`'s await,
    /// and only lets `onSuccess` touch model state when all three still match
    /// afterward. Both failure paths re-check scope + generation (deliberately
    /// not route, matching the original per-method catch blocks — an error's
    /// only side effects are session-wide, not route-scoped):
    /// `AO3Error.authenticationRequired` reports expiry against the *captured*
    /// generation so an old response can never log out a replacement session;
    /// any other failure surfaces through `actionMessage`. `operation` receives
    /// the captured route + scope so cache invalidation and form parsing use the
    /// values the action started with, never post-switch state. Internal (not
    /// private) so the fence itself is unit-testable without a live AO3 submit.
    func performFencedAuthorAction<Value>(
        auth: AO3AuthService,
        operation: (_ actionRoute: AO3AuthorRoute, _ actionAuthenticationScope: String)
            async throws -> Value,
        onSuccess: (Value) async -> Void
    ) async {
        let actionRoute = route
        let actionAuthenticationScope = AO3AuthorProfileFetcher.authenticationScope(for: auth)
        let actionSessionGeneration = auth.sessionGeneration
        do {
            let value = try await operation(actionRoute, actionAuthenticationScope)
            guard route.username.localizedCaseInsensitiveCompare(actionRoute.username)
                    == .orderedSame,
                  AO3AuthorProfileFetcher.authenticationScope(for: auth)
                    == actionAuthenticationScope,
                  auth.sessionGeneration == actionSessionGeneration else { return }
            await onSuccess(value)
        } catch AO3Error.authenticationRequired {
            guard AO3AuthorProfileFetcher.authenticationScope(for: auth)
                == actionAuthenticationScope,
                  auth.sessionGeneration == actionSessionGeneration
            else { return }
            await auth.sessionDidExpire(expectedGeneration: actionSessionGeneration)
        } catch {
            guard AO3AuthorProfileFetcher.authenticationScope(for: auth)
                == actionAuthenticationScope,
                  auth.sessionGeneration == actionSessionGeneration
            else { return }
            actionMessage = Self.message(for: error)
        }
    }

    /// The confirm alert's `isPresented` write-back. SwiftUI sets the binding to
    /// `false` *before* the tapped button's action runs, so this clears only the
    /// presentation state — `moderationFormForSubmit` must survive dismiss or
    /// `confirmPendingModeration` finds nothing to submit and silently returns
    /// (the live "Block/Mute confirm does nothing" bug). The snapshot never
    /// leaks: Cancel clears it, Confirm consumes it, and `beginModeration`
    /// replaces it.
    func moderationAlertDidDismiss() {
        pendingModerationForm = nil
    }

    /// Explicit user cancel (the alert's Cancel button): drop the presentation
    /// state *and* the submit snapshot so nothing is left to submit.
    func cancelPendingModeration() {
        pendingModerationForm = nil
        moderationFormForSubmit = nil
    }

    func clearActionMessage() {
        actionMessage = nil
    }

    func cancel() {
        wasInterrupted = headerPhase == .loading || contentPhase == .loading
        activeTask?.cancel()
        activeTask = nil
        cancelSectionTasks()
        if popularPhase == .loading {
            popularPhase = popularWorks.isEmpty ? .idle : .loaded
        }
        if seriesPhase == .loading {
            seriesPhase = series.isEmpty ? .idle : .loaded
        }
        if bookmarksPhase == .loading {
            bookmarksPhase = bookmarks.isEmpty ? .idle : .loaded
        }
        if overviewMode, contentPhase == .loading {
            contentPhase = about == nil ? .idle : .loaded
        }
        requestedOverviewSections.removeAll()
    }

    /// Leaving the screen stopped its load (`cancel()`). Coming back goes on with it: nothing
    /// else would, and its skeleton would stay up. The overview's other sections ask again
    /// for themselves as their rows appear.
    func resumeInterruptedLoad(auth: AO3AuthService) {
        guard wasInterrupted else { return }
        wasInterrupted = false
        if overviewMode, headerPhase == .loaded {
            ensureSectionVisible(.about, auth: auth)
        } else {
            activate(auth: auth)
        }
    }

    /// Lets deterministic tests await the model's current load without changing
    /// the view-facing fire-and-forget API used by tab and scope controls.
    func waitForActiveLoad() async {
        await activeTask?.value
        let pending = Array(sectionTasks.values)
        for task in pending { await task.value }
    }

    /// Overview lazy sections. Each keeps its own Task so scrolling Most Kudos
    /// into view cannot cancel the header/about load still in flight.
    func ensureSectionVisible(_ section: AuthorProfileOverviewSection, auth: AO3AuthService) {
        // A refresh that failed leaves the author, and the sections below them, on screen.
        guard overviewMode, headerPhase == .loaded || header != nil,
              !requestedOverviewSections.contains(section) else { return }
        switch section {
        case .about:
            guard about == nil, !loadedTabs.contains(.about), sectionTasks[.about] == nil else { return }
            requestedOverviewSections.insert(.about)
            startSection(.about) { await self.loadAbout(auth: auth) }
        case .popular:
            guard popularPhase == .idle, sectionTasks[.popular] == nil else { return }
            requestedOverviewSections.insert(.popular)
            startSection(.popular) { await self.loadPopular(auth: auth) }
        case .series:
            guard header?.recentSeries == nil, !loadedTabs.contains(.series),
                  sectionTasks[.series] == nil else { return }
            requestedOverviewSections.insert(.series)
            startSection(.series) { await self.loadSeries(auth: auth, page: 1, replace: true) }
        case .bookmarks:
            guard header?.recentBookmarks == nil, !loadedTabs.contains(.bookmarks),
                  sectionTasks[.bookmarks] == nil else { return }
            requestedOverviewSections.insert(.bookmarks)
            startSection(.bookmarks) { await self.loadBookmarks(auth: auth, page: 1, replace: true) }
        }
    }

    func retrySection(_ section: AuthorProfileOverviewSection, auth: AO3AuthService) {
        guard overviewMode, sectionTasks[section] == nil else { return }
        switch section {
        case .about:
            guard case .failed = contentPhase else { return }
            startSection(.about) { await self.loadAbout(auth: auth, bypassCache: true) }
        case .popular:
            guard case .failed = popularPhase else { return }
            startSection(.popular) { await self.loadPopular(auth: auth, bypassCache: true) }
        case .series:
            guard case .failed = seriesPhase else { return }
            startSection(.series) {
                await self.loadSeries(auth: auth, page: 1, replace: true, bypassCache: true)
            }
        case .bookmarks:
            guard case .failed = bookmarksPhase else { return }
            startSection(.bookmarks) {
                await self.loadBookmarks(auth: auth, page: 1, replace: true, bypassCache: true)
            }
        }
    }

    private func startSection(
        _ section: AuthorProfileOverviewSection,
        operation: @escaping @MainActor () async -> Void
    ) {
        sectionTasks[section]?.cancel()
        let task = Task {
            await operation()
            // A cancelled section must not nil a replacement started after
            // `cancel()`; otherwise Most Kudos can hang on `.loading`.
            if !Task.isCancelled {
                self.sectionTasks[section] = nil
            }
        }
        sectionTasks[section] = task
    }

    private func cancelSectionTasks() {
        for task in sectionTasks.values { task.cancel() }
        sectionTasks.removeAll()
    }

    @discardableResult
    private func launch(
        _ operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        activeTask?.cancel()
        let task = Task { await operation() }
        activeTask = task
        return task
    }

    /// Reloads the header through the same tracked `activeTask` every other load
    /// uses — a bare `await loadHeader(...)` here would run un-cancellable (survives
    /// `cancel()`/`onDisappear`) and could race a scope/tab change's own in-flight
    /// fetch of the same page instead of superseding it. Superseding stops a list still on
    /// its way: it is finished afterwards, and the caller waits for the header only.
    /// Internal for tests.
    func reloadHeaderTracked(auth: AO3AuthService) async {
        await withCheckedContinuation { (headerLoaded: CheckedContinuation<Void, Never>) in
            launch {
                await self.loadHeader(auth: auth, bypassCache: true)
                headerLoaded.resume()
                await self.finishInterruptedLoads(auth: auth)
            }
        }
    }

    private func loadHeader(
        auth: AO3AuthService,
        bypassCache: Bool = false
    ) async {
        let expectedRoute = route
        let expectedSessionGeneration = auth.sessionGeneration
        headerPhase = header == nil && !servedPreloadedWorks ? .loading : .loaded
        do {
            let page = try await parsedPage(
                at: expectedRoute.dashboardURL,
                auth: auth,
                bypassCache: bypassCache,
                label: "AO3AuthorProfileModel.parseAuthorDashboard"
            ) {
                try AO3Client.parseAuthorDashboard($0, route: expectedRoute)
            }
            guard !Task.isCancelled,
                  route == expectedRoute,
                  auth.sessionGeneration == expectedSessionGeneration
            else { return }
            header = page.value
            if let userID = page.value.identity.userID, userID > 0 {
                AO3AuthorUserIDStore.record(
                    userID,
                    forUsername: expectedRoute.username,
                    defaults: userIDStoreDefaults
                )
            }
            // The dashboard nav just parsed carries the account's own list sizes.
            // Only for the signed-in user's own account page: another user's
            // numbers are not theirs, and a pseud sub-route's are the pseud's.
            if auth.isLoggedIn, expectedRoute.pseud == nil,
               auth.username?.localizedCaseInsensitiveCompare(expectedRoute.username) == .orderedSame {
                AO3AccountListCountsCache.shared.record(
                    dashboardActions: page.value.actions,
                    username: expectedRoute.username,
                    authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
                )
            }
            // A fresh dashboard parse doesn't repeat pseud aliases the About tab
            // already found (e.g. ones only listed on the profile page, not the
            // dashboard) — reapply them so a reload doesn't quietly drop pseuds
            // the user could already see and select.
            mergeAboutPseudsIntoHeader(about?.pseuds ?? [])
            isShowingStaleCache = page.isStale
            headerPhase = .loaded
        } catch is CancellationError {
            return
        } catch AO3Error.authenticationRequired {
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration),
                  route == expectedRoute
            else { return }
            header = nil
            headerPhase = .idle
        } catch AO3Error.notFound {
            guard route == expectedRoute,
                  auth.sessionGeneration == expectedSessionGeneration
            else { return }
            header = nil
            headerPhase = .unavailable
        } catch {
            guard route == expectedRoute,
                  auth.sessionGeneration == expectedSessionGeneration
            else { return }
            if servedPreloadedWorks, header == nil { return }
            headerFailureSystemImage = UserFacingError.systemImage(for: error)
            headerPhase = .failed(UserFacingError.message(for: error))
        }
    }

    private func loadSelectedTab(
        auth: AO3AuthService,
        force: Bool = false,
        bypassCache: Bool = false
    ) async {
        // 1y uses the recent groups from loadHeader's single dashboard request.
        // Full lists remain lazy destinations; don't fetch Works just to draw it.
        guard !dashboardOnly else { return }
        let tab = selectedTab
        if !force, loadedTabs.contains(tab) {
            contentPhase = .loaded
            return
        }
        switch tab {
        case .works, .gifts:
            await loadWorks(auth: auth, page: 1, replace: true, bypassCache: bypassCache)
        case .series:
            await loadSeries(auth: auth, page: 1, replace: true, bypassCache: bypassCache)
        case .bookmarks:
            await loadBookmarks(auth: auth, page: 1, replace: true, bypassCache: bypassCache)
        case .about:
            await loadAbout(auth: auth, bypassCache: bypassCache)
        }
    }

    private func loadWorks(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async {
        contentPhase = works.isEmpty ? .loading : .loaded
        do {
            try await fetchWorks(
                auth: auth,
                page: page,
                replace: replace,
                bypassCache: bypassCache
            )
            loadedTabs.insert(selectedTab == .gifts ? .gifts : .works)
            contentPhase = .loaded
        } catch is CancellationError {
            return
        } catch {
            contentPhase = .failed(Self.message(for: error))
        }
    }

    private func fetchWorks(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async throws {
        let isDefaultFirstWorksPage = page == 1 && replace && worksScope == .works
            && worksSort == .default && selectedFandom == nil && worksFilters == AO3SearchFilters()
        let cached: (value: AO3SearchPage, isStale: Bool)
        if isDefaultFirstWorksPage, !bypassCache, auth.status == .signedOut,
           let preloadedHTML = pendingPreloadedWorksHTML {
            pendingPreloadedWorksHTML = nil
            let parsed = try await AO3Client.parseOffMainActor(
                label: "AO3AuthorProfileModel.parseAuthorWorksPage.preloaded"
            ) {
                try AO3Client.parseAuthorWorksPage(preloadedHTML, page: 1)
            }
            servedPreloadedWorks = true
            cached = (parsed, false)
        } else {
            pendingPreloadedWorksHTML = nil
            let url = Self.pageURL(worksBaseURL, page: page)
            cached = try await parsedPage(
                at: url, auth: auth, bypassCache: bypassCache, label: "AO3AuthorProfileModel.parseAuthorWorksPage"
            ) {
                try AO3Client.parseAuthorWorksPage($0, page: page)
            }
        }
        try Task.checkCancellation()
        works = replace
            ? cached.value.works
            : Self.appendingUnique(works, cached.value.works, id: \.id)
        worksPage = cached.value.currentPage
        worksTotalPages = cached.value.totalPages
        isShowingStaleCache = isShowingStaleCache || cached.isStale
        if isDefaultFirstWorksPage, !cached.isStale, !didNotifyWorksPageOneLoaded {
            didNotifyWorksPageOneLoaded = true
            onWorksPageOneLoaded?()
        }
    }

    private func loadPopular(auth: AO3AuthService, bypassCache: Bool = false) async {
        popularPhase = popularWorks.isEmpty ? .loading : .loaded
        let expectedRoute = route
        do {
            let url = expectedRoute.contentURL(.works, sort: .mostKudos)
            let cached = try await parsedPage(
                at: url, auth: auth, bypassCache: bypassCache,
                label: "AO3AuthorProfileModel.parseAuthorWorksPage.popular"
            ) { try AO3Client.parseAuthorWorksPage($0, page: 1) }
            try Task.checkCancellation()
            guard route == expectedRoute else { return }
            popularWorks = cached.value.works
            popularHasMore = cached.value.currentPage < cached.value.totalPages
            isShowingStaleCache = isShowingStaleCache || cached.isStale
            popularPhase = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard route == expectedRoute else { return }
            popularPhase = .failed(Self.message(for: error))
        }
    }

    private func loadSeries(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async {
        if overviewMode {
            seriesPhase = series.isEmpty ? .loading : .loaded
        } else {
            contentPhase = series.isEmpty ? .loading : .loaded
        }
        do {
            try await fetchSeries(
                auth: auth,
                page: page,
                replace: replace,
                bypassCache: bypassCache
            )
            loadedTabs.insert(.series)
            if overviewMode { seriesPhase = .loaded } else { contentPhase = .loaded }
        } catch is CancellationError {
            return
        } catch {
            if overviewMode {
                seriesPhase = .failed(Self.message(for: error))
            } else {
                contentPhase = .failed(Self.message(for: error))
            }
        }
    }

    private func fetchSeries(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async throws {
        let url = route.contentURL(.series, page: page)
        let cached = try await parsedPage(
            at: url, auth: auth, bypassCache: bypassCache, label: "AO3AuthorProfileModel.parseAuthorSeriesPage"
        ) {
            try AO3Client.parseAuthorSeriesPage($0, page: page)
        }
        try Task.checkCancellation()
        series = replace
            ? cached.value.series
            : Self.appendingUnique(series, cached.value.series, id: \.id)
        seriesPage = cached.value.currentPage
        seriesTotalPages = cached.value.totalPages
        isShowingStaleCache = isShowingStaleCache || cached.isStale
    }

    private func loadBookmarks(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async {
        if overviewMode {
            bookmarksPhase = bookmarks.isEmpty ? .loading : .loaded
        } else {
            contentPhase = bookmarks.isEmpty ? .loading : .loaded
        }
        do {
            try await fetchBookmarks(
                auth: auth,
                page: page,
                replace: replace,
                bypassCache: bypassCache
            )
            loadedTabs.insert(.bookmarks)
            if overviewMode { bookmarksPhase = .loaded } else { contentPhase = .loaded }
        } catch is CancellationError {
            return
        } catch {
            if overviewMode {
                bookmarksPhase = .failed(Self.message(for: error))
            } else {
                contentPhase = .failed(Self.message(for: error))
            }
        }
    }

    private func fetchBookmarks(
        auth: AO3AuthService,
        page: Int,
        replace: Bool,
        bypassCache: Bool = false
    ) async throws {
        let url = route.contentURL(.bookmarks, page: page)
        let cached = try await parsedPage(
            at: url, auth: auth, bypassCache: bypassCache, label: "AO3AuthorProfileModel.parseAuthorBookmarksPage"
        ) {
            try AO3Client.parseAuthorBookmarksPage($0, page: page)
        }
        try Task.checkCancellation()
        bookmarks = replace
            ? cached.value.bookmarks
            : Self.appendingUnique(bookmarks, cached.value.bookmarks, id: \.id)
        bookmarksPage = cached.value.currentPage
        bookmarksTotalPages = cached.value.totalPages
        isShowingStaleCache = isShowingStaleCache || cached.isStale
    }

    private func loadAbout(
        auth: AO3AuthService,
        bypassCache: Bool = false
    ) async {
        contentPhase = about == nil ? .loading : .loaded
        do {
            let expectedRoute = route
            let profileURL = expectedRoute.profileURL
            let cached = try await parsedPage(
                at: profileURL,
                auth: auth,
                bypassCache: bypassCache,
                label: "AO3AuthorProfileModel.parseAuthorAbout"
            ) {
                try AO3Client.parseAuthorAbout($0, route: expectedRoute)
            }
            try Task.checkCancellation()
            about = cached.value
            if let userID = cached.value.userID, userID > 0 {
                AO3AuthorUserIDStore.record(
                    userID,
                    forUsername: expectedRoute.username,
                    defaults: userIDStoreDefaults
                )
            }
            mergeAboutPseudsIntoHeader(cached.value.pseuds)
            loadedTabs.insert(.about)
            isShowingStaleCache = isShowingStaleCache || cached.isStale
            contentPhase = .loaded
        } catch is CancellationError {
            return
        } catch {
            contentPhase = .failed(Self.message(for: error))
        }
    }

    private func mergeAboutPseudsIntoHeader(_ pseuds: [AO3AuthorPseud]) {
        guard var header, !pseuds.isEmpty else { return }
        var known = Set(header.pseuds.map(\.route.id))
        header.pseuds += pseuds.filter { known.insert($0.route.id).inserted }
        header.pseuds.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.header = header
    }

    private func resetForAuthenticationChange() {
        // A section load started under the old account would otherwise land its
        // page in the reset profile (R468).
        cancelSectionTasks()
        header = nil
        headerFailureSystemImage = "exclamationmark.triangle"
        about = nil
        selectedFandom = nil
        stats = nil
        resetWorksScoping()
        resetScopedContent(keepingAbout: false)
        isShowingStaleCache = false
        actionMessage = nil
    }

    private func resetScopedContent(keepingAbout: Bool) {
        // A pseud switch or an account change must never show the queue's page for another scope.
        pendingPreloadedWorksHTML = nil
        servedPreloadedWorks = false
        header = nil
        headerPhase = .idle
        works = []
        series = []
        bookmarks = []
        popularWorks = []
        popularPhase = .idle
        popularHasMore = false
        seriesPhase = .idle
        bookmarksPhase = .idle
        worksPage = 0
        seriesPage = 0
        bookmarksPage = 0
        worksTotalPages = 1
        seriesTotalPages = 1
        bookmarksTotalPages = 1
        contentPhase = .idle
        loadMoreError = nil
        loadedTabs = keepingAbout && about != nil ? [.about] : []
    }
}

private extension AO3AuthorProfileModel {
    /// A refresh or a retry whose author page failed goes no further, but it had already
    /// stopped the load before it. What that one had begun is finished here, or fails and
    /// says so, instead of keeping its skeleton for good.
    func finishInterruptedLoads(auth: AO3AuthService) async {
        guard !Task.isCancelled, header != nil else { return }
        if overviewMode {
            if contentPhase == .loading { await loadAbout(auth: auth) }
            await reloadRequestedOverviewSections(auth: auth, onlyInterrupted: true)
        } else if contentPhase == .loading {
            await loadSelectedTab(auth: auth)
        }
    }

    /// `onlyInterrupted`: those asked for with no answer and no load of their own under way.
    func reloadRequestedOverviewSections(
        auth: AO3AuthService,
        bypassCache: Bool = false,
        onlyInterrupted: Bool = false
    ) async {
        func wants(_ section: AuthorProfileOverviewSection, _ phase: Phase) -> Bool {
            requestedOverviewSections.contains(section)
                && (!onlyInterrupted || ([.idle, .loading].contains(phase) && sectionTasks[section] == nil))
        }
        if wants(.popular, popularPhase) {
            await underOwnWait(.popular) {
                await self.loadPopular(auth: auth, bypassCache: bypassCache)
            }
        }
        if wants(.series, seriesPhase) {
            await underOwnWait(.series) {
                await self.loadSeries(auth: auth, page: 1, replace: true, bypassCache: bypassCache)
            }
        }
        if wants(.bookmarks, bookmarksPhase) {
            await underOwnWait(.bookmarks) {
                await self.loadBookmarks(auth: auth, page: 1, replace: true, bypassCache: bypassCache)
            }
        }
    }

    /// One task reloads every section, so each read is handed its section's token here.
    func underOwnWait(
        _ section: AuthorProfileOverviewSection, _ load: () async -> Void
    ) async {
        await AO3PacingWaitScope.$tokenID.withValue(
            overviewWaitIDs[section] ?? AO3PacingWaitScope.tokenID, operation: load
        )
    }

    static func appendingUnique<Value, ID: Hashable>(
        _ current: [Value],
        _ incoming: [Value],
        id: KeyPath<Value, ID>
    ) -> [Value] {
        var seen = Set(current.map { $0[keyPath: id] })
        return current + incoming.filter { seen.insert($0[keyPath: id]).inserted }
    }

    func parsedPage<Value: Sendable>(
        at url: URL,
        auth: AO3AuthService,
        bypassCache: Bool,
        label: String,
        parse: @escaping @Sendable (String) throws -> Value
    ) async throws -> (value: Value, isStale: Bool) {
        let page = try await pageLoader(url, auth, bypassCache)
        do {
            let html = page.html
            let value = try await AO3Client.parseOffMainActor(label: label) {
                try parse(html)
            }
            return (value, page.isStale)
        } catch {
            if let ao3Error = error as? AO3Error, case .parse = ao3Error {
                await AO3AuthorProfileFetcher.invalidate(
                    url, auth: auth,
                    cacheScope: dashboardOnly ? AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth) : nil
                )
            }
            throw error
        }
    }

    static func pageURL(_ url: URL, page: Int) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items = (components.queryItems ?? []).filter { $0.name != "page" }
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url ?? url
    }

    static func message(for error: Error) -> String {
        if let ao3 = error as? AO3Error, let description = ao3.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}

extension AO3AuthService {
    /// Submits the exact user-subscription form AO3 exposed on this profile. The
    /// endpoint, hidden fields, method override, and CSRF token all come from that
    /// fetched page; no action is synthesized and the POST remains single-shot.
    func submitAuthorSubscription(_ form: AO3AuthorSubscriptionForm) async throws -> String {
        defer { AO3SubscriptionWrites.note() }
        return try await submitScrapedHTMLForm(
            actionURL: form.actionURL,
            fields: form.fields,
            csrfToken: form.csrfToken,
            referer: form.referer,
            successMessage: form.isSubscribed ? "Unsubscribed." : "Subscribed.",
            failureFallback: "AO3 didn't accept the subscription change."
        )
    }

    /// Submits the exact block/mute (or undo) form from AO3's confirm page —
    /// same `writeRequest` / `submitWrite` path as subscription.
    func submitAuthorModeration(_ form: AO3AuthorModerationForm) async throws -> String {
        try await submitScrapedHTMLForm(
            actionURL: form.actionURL,
            fields: form.fields,
            csrfToken: form.csrfToken,
            referer: form.referer,
            successMessage: form.kind.successMessage,
            failureFallback: "AO3 didn't accept the \(form.kind.rawValue) action."
        )
    }

    /// Shared single-shot POST for scraped AO3 forms (subscribe, block/mute, …).
    /// Reuses `writeRequest`, `formEncoded`, `submitWrite`, and `writeErrorMessage`.
    private func submitScrapedHTMLForm(
        actionURL: URL,
        fields: [AO3FormField],
        csrfToken: String,
        referer: URL,
        successMessage: String,
        failureFallback: String
    ) async throws -> String {
        guard isLoggedIn else { throw AO3WriteError.notSignedIn }
        var pairs = fields.map { ($0.name, $0.value) }
        if !pairs.contains(where: { $0.0 == "authenticity_token" }) {
            pairs.append(("authenticity_token", csrfToken))
        }
        // Rails may put ids only on the form action query string (block/mute).
        if let items = URLComponents(url: actionURL, resolvingAgainstBaseURL: false)?.queryItems {
            for item in items {
                guard let value = item.value,
                      !pairs.contains(where: { $0.0 == item.name }) else { continue }
                pairs.append((item.name, value))
            }
        }
        let request = try writeRequest(
            to: actionURL,
            body: Self.formEncoded(pairs),
            csrf: csrfToken,
            referer: referer,
            ajax: false
        )
        let (status, body) = try await submitWrite(request)
        let writeError = await AO3Client.parseOffMainActor(
            label: "AO3AuthService.submitScrapedHTMLForm.writeErrorMessage"
        ) {
            AO3Client.writeErrorMessage(in: body)
        }
        if let error = writeError {
            throw AO3WriteError.rejected(error)
        }
        guard (200 ... 399).contains(status) else {
            throw AO3WriteError.rejected(failureFallback)
        }
        return successMessage
    }
}
