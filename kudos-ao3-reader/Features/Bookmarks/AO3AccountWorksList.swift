import SwiftData
import SwiftUI

/// A login-gated list of AO3 works fetched from one of the user's account pages
/// (Marked for Later, bookmarks, …). Self-contained: signed-out prompt, loading,
/// empty, error + retry, and a paginated list reusing the search result card.
/// A work that's also saved locally renders as its richer local row instead of a
/// second, remote card. Navigates through the host's navigation stack, so the host
/// must register `AO3WorkSummary` and `SavedWork` destinations (all hosts do).
struct AO3AccountWorksList: View {
    /// Which account list to show. Holds the page's copy, URL, and fetch method so
    /// the view body is identical across lists.
    enum Kind: Hashable {
        case markedForLater
        case bookmarks
        case history
        case subscriptions
        /// Works in a named collection (the user's own collections list links here).
        case collection(name: String, title: String)

        var title: String {
            switch self {
            case .markedForLater: "Marked for Later"
            case .bookmarks: "Bookmarks"
            case .history: "History"
            case .subscriptions: "Subscriptions"
            case let .collection(_, title): title
            }
        }

        var emptyTitle: String {
            switch self {
            case .markedForLater: "Nothing marked for later"
            case .bookmarks: "No bookmarks yet"
            case .history: "No reading history"
            case .subscriptions: "No subscriptions"
            case .collection: "No works in this collection"
            }
        }

        var emptyMessage: String {
            switch self {
            case .markedForLater: "Tap “Mark for Later” on a work on AO3 to queue it up here."
            case .bookmarks: "Bookmark a work on AO3 to see it here."
            case .history: "Works you read on AO3 show up here."
            case .subscriptions: "Works you subscribe to on AO3 show up here."
            case .collection: "This collection has no works yet."
            }
        }

        /// Empty / signed-out chrome — bookmark is reserved for AO3 bookmarks only.
        var emptySymbol: String {
            switch self {
            case .markedForLater: WorkActionLabels.savedForLaterEmptySymbol
            case .bookmarks: "bookmark"
            case .history: "clock.arrow.circlepath"
            case .subscriptions: "bell"
            case .collection: "square.stack"
            }
        }

        var signedOutTitle: String {
            switch self {
            case .markedForLater: "Marked for Later"
            case .bookmarks: "AO3 Bookmarks"
            case .history: "AO3 History"
            case .subscriptions: "AO3 Subscriptions"
            case let .collection(_, title): title
            }
        }

        var signedOutMessage: String {
            switch self {
            case .markedForLater: "Log in to AO3 to see the works you've marked to read later."
            case .bookmarks: "Log in to AO3 to see the works you've bookmarked."
            case .history: "Log in to AO3 to see your reading history."
            case .subscriptions: "Log in to AO3 to see the works you subscribe to."
            case .collection: "Log in to AO3 to see this collection's works."
            }
        }

        func url(username: String, page: Int) -> URL? {
            switch self {
            case .markedForLater: AO3Client.markedForLaterURL(username: username, page: page)
            case .bookmarks: AO3Client.bookmarksURL(username: username, page: page)
            case .history: AO3Client.historyURL(username: username, page: page)
            case .subscriptions: AO3Client.subscriptionsURL(username: username, page: page)
            case let .collection(name, _): AO3Client.collectionWorksURL(name: name, page: page)
            }
        }

        func fetch(for request: URLRequest, page: Int) async throws -> AO3SearchPage {
            switch self {
            // Standard work-blurb pages; bookmarks and subscriptions need their own
            // outer selector / parser.
            // Both readings pages carry per-row visit data; a collection does not.
            case .markedForLater, .history:
                try await AO3Client.shared.readingsPage(for: request, page: page)
            case .collection:
                try await AO3Client.shared.worksPage(for: request, page: page)
            case .bookmarks:
                // The screen does not use this branch. `load` calls
                // `accountBookmarksPage` so the note, tags, privacy, and date
                // survive; folding that page into `AO3SearchPage` would drop them.
                try await AO3Client.shared.bookmarksPage(for: request, page: page)
            case .subscriptions:
                try await AO3Client.shared.subscriptionsPage(for: request, page: page)
            }
        }

        /// Where a fetched page's size lands in the account-list counts cache
        /// (nil for per-collection pages — only the whole-account lists get a
        /// count on the Account tab's Overview cards).
        var countsKind: AO3AccountListKind? {
            switch self {
            case .markedForLater: .markedForLater
            case .bookmarks: .bookmarks
            case .history: .history
            case .subscriptions: .subscriptions
            case .collection: nil
            }
        }
    }

    let kind: Kind
    /// Where the reader came from, drawn as the header's kicker.
    ///
    /// 1ag: Home's Subscriptions chevron opens *this* screen rather than a second
    /// copy, and "The path anchor follows the same source, reading Home or AO3
    /// Account to match." It was hardcoded to AO3 Account, so arriving from Home
    /// announced a tab you had not been in.
    var originKicker: String = "AO3 Account"
    /// Stands in for AO3 in tests. Nil reads the page.
    var fetchPage: ((Int) async throws -> AO3SearchPage)?

    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var theme
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    @ScaledMetric(relativeTo: .caption) private var footnoteSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption) private var smallCaptionSize: CGFloat = 11

    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var localWorks: [SavedWork]

    @State private var works: [AO3WorkSummary] = []
    @State private var currentPage = 1
    @State private var totalPages = 1
    @State private var phase: Phase = .idle
    @State private var pacingWait = AO3PacingWaitToken()
    @State private var loadToken = 0
    @State private var showLogin = false
    /// Spec 1p's "X New" badge. Loaded once per appearance rather than read from
    /// `UserDefaults` per row — a decode per row of a two-hundred row list is the
    /// kind of thing that only shows up on someone else's device.
    @State private var subscriptionWatermarks: [Int: SubscriptionWatermark] = [:]
    /// 1t's per-row visit data, keyed the way the watermarks above are. Rows for
    /// works AO3 has deleted carry no id and so are absent here — they also have
    /// no blurb to annotate.
    @State private var readingEntries: [Int: AO3ReadingEntry] = [:]
    /// 1q's per-row bookmark, keyed by the work id (`AO3AuthorBookmark.work.id`),
    /// the same way `readingEntries` is. The author's Bookmarks tab already
    /// parses the note, tags, privacy flag, and date; this list used to ask for
    /// an `AO3SearchPage` and throw them away.
    @State private var bookmarkDetails: [Int: AO3AuthorBookmark] = [:]
    @State private var expandAll = false
    /// List or Grid for Marked for Later, Bookmarks, History, and a collection.
    /// Subscriptions keeps its own rows and does not store one. Resolved once
    /// from the shared `account.displayMode` key; that key is left in place.
    @State private var arrangement: WorkListArrangement = .list
    /// Client-side refine of the loaded page — narrows the works on screen in place,
    /// contextual to this account list rather than a fresh AO3 search.
    @State private var filters = AO3SearchFilters()
    @State private var showingFilters = false
    /// 1t's Everything / In progress / Finished pills. Local reading state only;
    /// ignored by every other list kind.
    @State private var historyProgressFilter = AO3HistoryProgressFilter.everything
    /// 1o's All / Updated / Downloaded pills. Ignored by every other list kind.
    @State private var markedForLaterFilter = AO3MarkedForLaterFilter.all
    /// 1q's All / Recs / Private / With notes pills. They narrow the loaded
    /// page. Ignored by every other list kind.
    @State private var bookmarksFilter = AO3BookmarksFilter.all
    /// Subscriptions' All / Updated pills. They narrow the loaded page.
    /// Ignored by every other list kind.
    @State private var subscriptionsFilter = AO3SubscriptionsFilter.all
    @State private var subscriptionsTab = AO3SubscriptionsTab.ao3(.works)
    /// Each subscription row's unsubscribe form action, keyed by work id the
    /// way `bookmarkDetails` is. Empty for every other list.
    @State private var unsubscribePaths: [Int: String] = [:]
    /// Work-page summaries for subscription rows, same key. The index blurb's
    /// `chapters` is empty, so Updated and the chapter range read this once
    /// the row's enrichment has arrived.
    @State private var enrichedSubscriptionSummaries: [Int: AO3WorkSummary] = [:]
    /// Generation whose rows are on screen. Nil until the load task has bound
    /// one. A later run with the same generation is a reappearance and must
    /// not wipe a page that is already loaded.
    @State private var loadedSessionGeneration: Int?
    /// Marked for Later's own "since you looked" clock. Not the subscriptions
    /// map: the same work can be on both lists, and one look must not clear both.
    @State private var markedForLaterWatermarks: [Int: SubscriptionWatermark] = [:]
    /// Pages fetched during this visit. Recorded when the screen goes away, so
    /// the Updated group stays up for the visit that revealed it.
    @State private var markedForLaterSeenThisVisit: [Int: AO3WorkSummary] = [:]
    /// Set when a Marked for Later fetch succeeds. The artboard's "synced 2 min
    /// ago". Not persisted: the next open fetches again and starts a new clock.
    @State private var lastSyncedAt: Date?
    /// The row whose AO3 history entry the reader asked to remove. Setting it
    /// opens the confirm; the write runs only from that confirm.
    @State private var pendingHistoryDelete: CanonicalWork?
    @State private var confirmClearHistory = false
    @State private var historyWriteError: String?
    @State private var historyWriteInFlight = false
    /// The row whose AO3 subscription the reader asked to drop. Setting it
    /// opens the confirm; the write runs only from that confirm.
    @State private var pendingUnsubscribe: CanonicalWork?
    @State private var subscriptionWriteError: String?
    @State private var subscriptionWriteInFlight = false
    @State private var markedForLaterWriteError: String?
    @State private var markedForLaterWriteInFlight = false
    /// Chapter-count fetches for the subscriptions page on screen. Not part of
    /// `AO3AccountWorksSessionReload.cleared`: a task is not that value. A new
    /// generation cancels it from `clearLoadedAccount`, and a new page replaces it.
    @State private var subscriptionEnrichment: Task<Void, Never>?

    private typealias Phase = AccountWorksLoadPhase

    private var keepsEmptyScreen: Bool { kind == .subscriptions }

    /// The loaded page narrowed by the active refine filters. Subscriptions judges
    /// each row on its work-page summary once fetched, and keeps a row nothing is
    /// known about yet — see `AO3SubscriptionsRefine`.
    /// Nil until the load task binds a generation. The pass that sees a new
    /// one draws no rows: the task has not cleared the previous account yet.
    private var sessionOwnsRows: Bool {
        AO3CollectionSessionReload.ownsScreen(
            boundGeneration: loadedSessionGeneration,
            sessionGeneration: auth.sessionGeneration
        )
    }

    private var visibleWorks: [AO3WorkSummary] {
        guard sessionOwnsRows else { return [] }
        guard kind == .subscriptions else { return filters.apply(to: works) }
        return AO3SubscriptionsRefine.visible(
            works: works,
            enriched: enrichedSubscriptionSummaries,
            filters: filters
        ).map { enrichedSubscriptionSummaries[$0.id] ?? $0 }
    }

    /// Subscriptions rows shown but not yet judged by the facets; 0 elsewhere.
    private var refinePendingCount: Int {
        guard kind == .subscriptions else { return 0 }
        return AO3SubscriptionsRefine.pendingCount(
            works: works, enriched: enrichedSubscriptionSummaries, filters: filters
        )
    }

    /// History's progress pills, applied after the refine facets. Other lists
    /// leave the merged page alone.
    private var historyDisplayedEntries: [CanonicalWork] {
        guard kind == .history else { return visibleEntries }
        return visibleEntries.filter {
            historyProgressFilter.includes(
                isInProgress: $0.local?.readingState == .inProgress,
                isFinished: $0.local?.isFinished == true
            )
        }
    }

    /// The AO3 page for Marked for Later, Bookmarks, and History (board
    /// `AO3-Lists.dc.html`: "Open on AO3"). Subscriptions (independent tabs and
    /// pagination) and collection works are excluded.
    static func openOnAO3URL(
        kind: Kind,
        username: String?,
        page: Int
    ) -> URL? {
        guard let username else { return nil }
        switch kind {
        case .markedForLater, .bookmarks, .history:
            return kind.url(username: username, page: max(1, page))
        case .subscriptions, .collection:
            return nil
        }
    }

    /// Pair before applying privacy so a sparse subscription cannot replace its
    /// hidden local twin and briefly expose the title.
    private var visibleEntries: [CanonicalWork] {
        CanonicalWorkMerge.remoteLed(
            remote: visibleWorks,
            localLibrary: localWorks
        ).filter { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
    }

    var body: some View {
        Group {
            if auth.isLoggedIn {
                signedInContent
            } else {
                signedOutPrompt
            }
        }
        .navigationTitle(kind.title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                // Gated as a whole, not just its inner pieces — an empty HStack still
                // reserves an (empty-looking) toolbar slot, most commonly hit here
                // while signed out (no local matches to reveal, no filter/menu cluster
                // since nothing's loaded yet).
                let hasMature = hideMature
                // Series, Authors and Tags are not this page: its filter and menu act on Works.
                let hasWorks = auth.isLoggedIn && phase == .loaded && !works.isEmpty
                    && (kind != .subscriptions || subscriptionsTab == .ao3(.works))
                let ao3ListURL = auth.isLoggedIn
                    ? Self.openOnAO3URL(
                        kind: kind,
                        username: auth.username,
                        page: currentPage
                    )
                    : nil
                if hasMature || hasWorks || ao3ListURL != nil {
                    // Matches the pattern already established in LibraryView.swift's
                    // dashboard toolbar. WorkListMoreMenu's own gate widened to
                    // `hasWorks || hasMature || ao3ListURL != nil` — Privacy and
                    // Open on AO3 live inside it, so it needs a home even when empty.
                    ActionToolbar(items: [
                        hasWorks
                            ? AnyView(FilterButton(filtersActive: filters.hasActiveFilters,
                                                    showingFilters: $showingFilters,
                                                    onClearFilters: { filters = AO3SearchFilters() }))
                            : nil,
                        AnyView(WorkListMoreMenu {
                            if hasMature {
                                MatureRevealToggle()
                            }
                            if hasWorks {
                                // Subscriptions keeps the chapter range and the
                                // unsubscribe swipe. It has no List/Grid switch.
                                // The other lists are ledger rows: List or Grid,
                                // and no Expand All (the summary is on long-press).
                                if kind == .subscriptions {
                                    ExpandAllMenuItem(expandAll: $expandAll)
                                } else {
                                    ListGridMenuPicker(arrangement: $arrangement)
                                }
                                if tracksNewChapters, worksWithNewChapters > 0 {
                                    Button(action: markAllSeen) {
                                        Label("Mark All as Seen", systemImage: "bell.badge.slash")
                                    }
                                }
                                if kind == .history {
                                    Button(role: .destructive) {
                                        confirmClearHistory = true
                                    } label: {
                                        Label("Clear History", systemImage: "trash")
                                    }
                                }
                            }
                            if let ao3ListURL {
                                if hasMature || hasWorks {
                                    Divider()
                                }
                                Button {
                                    router.open(ao3ListURL)
                                } label: {
                                    Label("Open on AO3", systemImage: "safari")
                                }
                            }
                        }
                        // On the menu's button: Clear History's row is gone once it asks.
                        .destructiveConfirmation(
                            isPresented: $confirmClearHistory,
                            title: "Clear your entire history?",
                            confirmLabel: "Clear History",
                            message: "This clears your AO3 reading history. "
                                + "It doesn't delete the works and can't be undone.",
                            perform: { Task { await clearHistory() } }
                        ))
                    ].compactMap { $0 })
                }
            }
            .filterPanelPresentation(isPresented: $showingFilters) {
                AO3FilterPanel(
                    filters: $filters,
                    mode: .refine,
                    canReset: filters.hasActiveFilters,
                    onApply: { showingFilters = false },
                    onReset: { filters = AO3SearchFilters() },
                    // The same array `visibleWorks` narrows, and the count it
                    // leaves, so 1au's line and the list behind it can never
                    // disagree — Subscriptions' rule is not the panel's own.
                    // Rows kept unjudged are the list's too, named apart from
                    // the matches: matches + pending is still the list.
                    refineSource: works,
                    refineMatchCount: visibleWorks.count - refinePendingCount,
                    refinePendingCount: refinePendingCount
                )
                .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
            }
            .task(id: AO3AccountWorksLoadID.forTask(
                sessionGeneration: auth.sessionGeneration,
                isLoggedIn: auth.isLoggedIn
            )) {
                // Watermarks are a device clock, not this account's rows, so a
                // generation change does not clear them. Load them before that
                // clear so an empty check is not looking at a map the clear wiped.
                if tracksNewChapters, subscriptionWatermarks.isEmpty {
                    subscriptionWatermarks = SubscriptionWatermarks.load()
                }
                if kind == .markedForLater, markedForLaterWatermarks.isEmpty {
                    markedForLaterWatermarks = SubscriptionWatermarks.load(namespace: .markedForLater)
                }
                // A new generation means these rows belong to the previous
                // session. Drop them before the idle gate, or a sign-out and
                // sign-in refires this task, sees `.loaded`, and keeps the
                // previous account's works and unsubscribe paths.
                if AO3AccountWorksSessionReload.shouldClear(
                    boundGeneration: loadedSessionGeneration,
                    sessionGeneration: auth.sessionGeneration
                ) {
                    clearLoadedAccount()
                    loadedSessionGeneration = auth.sessionGeneration
                }
                if auth.isLoggedIn, phase == .idle {
                    await load(page: 1)
                } else if kind == .subscriptions, phase == .loaded,
                          subscriptionEnrichment?.isCancelled != false {
                    // Reappearing after the walk was cancelled. The same
                    // generation keeps the page, so this is not a new load.
                    enrichLoadedSubscriptionPage(works, generation: auth.sessionGeneration)
                }
            }
            .onAppear(perform: loadArrangement)
            .onChange(of: arrangement) { _, newValue in
                persistArrangement(newValue)
            }
            .onDisappear { subscriptionEnrichment?.cancel() }
            .sheet(isPresented: $showLogin) { AO3LoginView() }
            .destructiveConfirmation(
                for: $pendingHistoryDelete,
                title: "Delete from History?",
                confirmLabel: "Delete from History",
                message: { entry in
                    let title = entry.title
                    if title.isEmpty {
                        return "This removes the work from your AO3 reading history. "
                            + "The work stays on AO3."
                    }
                    return "“\(title)” will be removed from your AO3 reading history. "
                        + "The work stays on AO3."
                },
                perform: { entry in Task { await deleteHistoryEntry(entry) } }
            )
            .alert(
                "Couldn't update history",
                isPresented: Binding(
                    get: { historyWriteError != nil },
                    set: { if !$0 { historyWriteError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { historyWriteError = nil }
            } message: {
                Text(historyWriteError ?? "")
            }
            .destructiveConfirmation(
                for: $pendingUnsubscribe,
                title: "Unsubscribe?",
                confirmLabel: "Unsubscribe",
                message: { entry in
                    let title = entry.title
                    if title.isEmpty {
                        return "This removes the work from your AO3 subscriptions. "
                            + "The work stays on AO3."
                    }
                    return "“\(title)” will be removed from your AO3 subscriptions. "
                        + "The work stays on AO3."
                },
                perform: { entry in Task { await unsubscribe(entry) } }
            )
            .alert(
                "Couldn't unsubscribe",
                isPresented: Binding(
                    get: { subscriptionWriteError != nil },
                    set: { if !$0 { subscriptionWriteError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { subscriptionWriteError = nil }
            } message: {
                Text(subscriptionWriteError ?? "")
            }
            .alert(
                "Couldn't unmark",
                isPresented: Binding(
                    get: { markedForLaterWriteError != nil },
                    set: { if !$0 { markedForLaterWriteError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { markedForLaterWriteError = nil }
            } message: {
                Text(markedForLaterWriteError ?? "")
            }
    }

    // MARK: Signed in

    @ViewBuilder
    private var signedInContent: some View {
        // The first page fades in. A page already loaded stays, including while
        // the next one is asked for: the pager says it is busy.
        LoadingHandoff(
            phase: sessionOwnsRows
                ? AccountWorksLoading.handoffPhase(
                    phase, hasWorks: !works.isEmpty, keepsEmptyScreen: keepsEmptyScreen
                )
                : .loading,
            sectionName: kind.title,
            layout: .list,
            waitingOnAO3: pacingWait.isWaiting,
            countKey: AccountWorksLoading.countKey(kind),
            rowCount: sessionOwnsRows ? works.count : 0,
            refreshWaiting: { pacingWait.refresh() },
            skeleton: { accountWorksSkeleton },
            content: { worksKeepingRows },
            failure: { accountWorksFailure },
            empty: { accountWorksEmpty }
        )
    }

    private var accountWorksSkeleton: some View {
        List {
            SkeletonRows(rowHeight: AccountWorksLoading.rowHeight) { _ in
                AO3WorkRowSkeleton(hasWaitingSlot: true)
            }
            .skeletonListRows()
        }
        .cardList()
    }

    /// Subscriptions keeps its screen when the page is empty: Series and Authors
    /// are its own pills. Every other list fades into this.
    private var accountWorksEmpty: some View {
        headedState {
            ContentUnavailableView {
                Label(kind.emptyTitle, systemImage: kind.emptySymbol)
            } description: {
                Text(kind.emptyMessage)
            }
        }
    }

    private var accountWorksFailure: some View {
        headedState {
            ContentUnavailableView {
                Label("Couldn't load your list", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failureMessage)
            } actions: {
                Button("Try Again") { Task { await load(page: currentPage) } }
            }
        }
    }

    private var failureMessage: String {
        if case let .failed(message) = phase { return message }
        return ""
    }

    /// Rows stay up through a refresh. A failed one is a notice, not a new page.
    private var worksKeepingRows: some View {
        worksList.safeAreaInset(edge: .top, spacing: 0) {
            if let message = AccountWorksLoading.refreshFailure(phase, hasWorks: !works.isEmpty) {
                RefreshFailedNotice(message: message) {
                    Task { await load(page: currentPage) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    /// 1t's reading line, under the blurb and inside the same card.
    ///
    /// Adds nothing at all on a list that is not History or Marked for Later —
    /// only `/users/:id/readings` carries this data, so every other caller of
    /// this list renders exactly as before.
    @ViewBuilder
    private func readingAnnotated<Content: View>(
        _ entry: CanonicalWork,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if let reading = readingEntry(for: entry) {
            VStack(alignment: .leading, spacing: 6) {
                content()
                readingFootnote(reading)
            }
        } else {
            content()
        }
    }

    private func readingEntry(for entry: CanonicalWork) -> AO3ReadingEntry? {
        // CanonicalWork already resolves local-or-remote to one AO3 id.
        guard let id = entry.ao3WorkID else { return nil }
        return readingEntries[id]
    }

    /// Each fact is dropped rather than zeroed when AO3 did not state it: a row
    /// that names no version status says nothing about versions.
    private func readingFootnote(_ reading: AO3ReadingEntry) -> some View {
        let facts = [
            reading.visitCountDisplay,
            reading.versionDisplay,
            reading.lastVisitedDisplay
        ].compactMap(\.self)
        return VStack(alignment: .leading, spacing: 4) {
            if !facts.isEmpty {
                Text(facts.joined(separator: " · "))
                    .font(.system(size: footnoteSize))
                    .foregroundStyle(.secondaryInk)
                    .monospacedDigit()
            }
            if reading.isMarkedForLater || reading.isFlaggedToSkip {
                HStack(spacing: 6) {
                    if reading.isMarkedForLater {
                        Label("Marked for Later", systemImage: "clock.badge")
                    }
                    if reading.isFlaggedToSkip {
                        Label("Flagged to Skip", systemImage: "eye.slash")
                    }
                }
                .font(.system(size: smallCaptionSize))
                .foregroundStyle(.secondary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var worksList: some View {
        // Compact: Library-style root ScrollView + NavigationLink grid.
        // Detailed: card List with one NavigationLink/cardNavigation per row.
        Group {
            if kind == .history {
                AO3HistoryWorksBrowser(
                    entries: historyDisplayedEntries,
                    readings: readingEntries,
                    arrangement: arrangement,
                    palette: accountPalette,
                    kicker: originKicker,
                    subtitle: headerTallyLine,
                    showPagination: showPagination,
                    currentPage: currentPage,
                    totalPages: totalPages,
                    isLoading: phase == .loading,
                    filter: $historyProgressFilter,
                    onPage: { page in Task { await load(page: page) } },
                    onRefresh: { await load(page: currentPage) },
                    onDelete: { pendingHistoryDelete = $0 }
                )
            } else if kind == .markedForLater {
                AO3MarkedForLaterWorksBrowser(
                    entries: visibleEntries,
                    watermarks: markedForLaterWatermarks,
                    arrangement: arrangement,
                    expandAll: expandAll,
                    palette: accountPalette,
                    kicker: originKicker,
                    syncedAt: lastSyncedAt,
                    showPagination: showPagination,
                    currentPage: currentPage,
                    totalPages: totalPages,
                    isLoading: phase == .loading,
                    filter: $markedForLaterFilter,
                    isUnmarking: markedForLaterWriteInFlight,
                    onPage: { page in Task { await load(page: page) } },
                    onRefresh: { await load(page: currentPage) },
                    onUnmark: startUnmark
                )
                .onDisappear { persistMarkedForLaterLook() }
            } else if kind == .bookmarks {
                AO3BookmarksWorksBrowser(
                    entries: visibleEntries,
                    bookmarks: bookmarkDetails,
                    arrangement: arrangement,
                    palette: accountPalette,
                    kicker: originKicker,
                    showPagination: showPagination,
                    currentPage: currentPage,
                    totalPages: totalPages,
                    isLoading: phase == .loading,
                    filter: $bookmarksFilter,
                    onPage: { page in Task { await load(page: page) } },
                    onRefresh: { await load(page: currentPage) }
                )
            } else if kind == .subscriptions {
                AO3SubscriptionsWorksBrowser(
                    entries: visibleEntries,
                    watermarks: subscriptionWatermarks,
                    unsubscribePaths: unsubscribePaths,
                    enrichedSummaries: enrichedSubscriptionSummaries,
                    expandAll: expandAll,
                    palette: accountPalette,
                    kicker: originKicker,
                    showPagination: showPagination,
                    currentPage: currentPage,
                    totalPages: totalPages,
                    isLoading: phase == .loading,
                    filter: $subscriptionsFilter,
                    tab: $subscriptionsTab,
                    onPage: { page in Task { await load(page: page) } },
                    onRefresh: { await load(page: currentPage) },
                    onUnsubscribe: { pendingUnsubscribe = $0 },
                    onEnriched: noteEnrichedSubscription
                )
            } else if arrangement == .grid {
                ScrollView {
                    VStack(spacing: 12) {
                        subjectHeader.padding(.top, 12)
                        if showPagination, SearchPaginationBar.showsTopPager(rowCount: visibleEntries.count) {
                            paginationBar
                        }
                        AccountWorksCompactGrid(entries: visibleEntries)
                        if showPagination { paginationBar }
                    }
                    .padding(.vertical, 8)
                }
                // The wash, not the flat backdrop: the grid is a different
                // arrangement of this list, not a different screen.
                .subjectScreenWash(palette: accountPalette, role: .content)
            } else {
                List {
                    subjectHeaderSection
                    if showPagination, SearchPaginationBar.showsTopPager(rowCount: visibleEntries.count) {
                        Section { paginationRow }
                    }
                    Section {
                        ForEach(visibleEntries) { entry in
                            if let work = entry.local {
                                // No .cardNavigation here: SensitiveWorkRow already applies
                                // it internally (MatureContent.swift) for its non-blurred,
                                // non-selecting branch — re-wrapping it stacks a second,
                                // unhidden, real-titled NavigationLink behind the blurred
                                // branch's reveal gate.
                                readingAnnotated(entry) {
                                    SensitiveWorkRow(
                                        work: work,
                                        presentation: .ledger,
                                        showsFavoriteStar: true,
                                        showsFullLedgerStats: true,
                                        showsSummary: false,
                                        badgeCount: newChapterCount(for: entry),
                                        twin: entry.remote
                                    )
                                }
                                    .cardRow(chrome: .plain)
                            } else if let remote = entry.remote {
                                let newChapters = newChapterCount(for: entry)
                                // Local and remote take the *same* presentation, so a
                                // list holding both does not change shape work by work
                                // depending on which ones happen to be in the library.
                                readingAnnotated(entry) {
                                    EnrichingAO3WorkRow(
                                        work: remote,
                                        presentation: .searchLedger,
                                        showsSummary: false,
                                        badgeCount: newChapters
                                    )
                                }
                                .cardRow(chrome: .plain)
                            }
                        }
                    }
                    if showPagination {
                        Section { paginationRow }
                    }
                }
                .cardList()
                .subjectScreenWash(palette: accountPalette, role: .content)
            }
        }
        .overlay {
            if visibleWorks.isEmpty, !works.isEmpty {
                // Everything on the page was filtered out by the refine facets.
                ContentUnavailableView {
                    Label("No matching works", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No works on this page match the current filters.")
                } actions: {
                    Button("Clear Filters") { filters = AO3SearchFilters() }
                }
            }
        }
        .refreshable { await load(page: currentPage) }
    }

    /// Per-list key. Nil for Subscriptions, which has no List/Grid switch.
    private var arrangementKey: String? {
        switch kind {
        case .markedForLater: WorkListKeys.markedForLaterArrangement
        case .bookmarks: WorkListKeys.bookmarksArrangement
        case .history: WorkListKeys.ao3HistoryArrangement
        case let .collection(name, _): WorkListKeys.ao3CollectionArrangement(name)
        case .subscriptions: nil
        }
    }

    /// Copies a stored Compact/Detailed/Ledger value onto this list's key once.
    /// A missing key stays missing and the screen draws List.
    private func loadArrangement() {
        guard let arrangementKey else { return }
        let resolved = WorkListLayoutMigration.resolve(
            arrangementKey: arrangementKey,
            legacyDisplayModeKey: WorkListKeys.accountDisplayMode
        )
        if arrangement != resolved {
            arrangement = resolved
        }
    }

    private func persistArrangement(_ value: WorkListArrangement) {
        guard let arrangementKey else { return }
        UserDefaults.standard.set(value.rawValue, forKey: arrangementKey)
    }

    // MARK: Subscriptions — what is new since you last looked (spec 1p)

    /// Only Subscriptions carries the badge. On Bookmarks or History "new chapters"
    /// would be a fact about a list that is not about following anything.
    private var tracksNewChapters: Bool { kind == .subscriptions }

    /// New chapters on this row since it was last seen, or 0 when there is nothing
    /// to say.
    private func newChapterCount(for entry: CanonicalWork) -> Int {
        guard tracksNewChapters, let remote = entry.remote else { return 0 }
        return SubscriptionWatermarks.newChapterCount(
            for: resolvedSubscriptionWork(remote), watermarks: subscriptionWatermarks
        )
    }

    /// The work-page summary when this row has one. The index blurb's
    /// `chapters` is empty, so a badge computed from it is always zero.
    private func resolvedSubscriptionWork(_ remote: AO3WorkSummary) -> AO3WorkSummary {
        AO3SubscriptionsChapterSource.summary(
            remote: remote, enrichedSummaries: enrichedSubscriptionSummaries
        )
    }

    /// Works on the page that have something new.
    private var worksWithNewChapters: Int {
        guard tracksNewChapters else { return 0 }
        return visibleEntries.filter { newChapterCount(for: $0) > 0 }.count
    }

    /// Same first-sight rule as subscriptions, on Marked for Later's own key.
    /// Adds only: a work already watermarked keeps its "updated" place through
    /// the load that is drawing it. Leaving the screen is what records the look
    /// (`persistMarkedForLaterLook`).
    private func baselineMarkedForLater(_ works: [AO3WorkSummary]) {
        guard kind == .markedForLater, !works.isEmpty else { return }
        guard let updated = SubscriptionWatermarks.baseline(works, into: markedForLaterWatermarks) else {
            return
        }
        markedForLaterWatermarks = updated
        SubscriptionWatermarks.save(updated, namespace: .markedForLater)
    }

    /// Writes this visit's pages as seen, without touching the map the screen is
    /// still drawing from. The next open loads the saved counts, so "updated"
    /// means chapters posted since the reader left — not since the row appeared.
    private func persistMarkedForLaterLook() {
        guard kind == .markedForLater, !markedForLaterSeenThisVisit.isEmpty else { return }
        let stored = SubscriptionWatermarks.load(namespace: .markedForLater)
        let updated = SubscriptionWatermarks.markSeen(
            Array(markedForLaterSeenThisVisit.values),
            in: stored
        )
        SubscriptionWatermarks.save(updated, namespace: .markedForLater)
        markedForLaterSeenThisVisit = [:]
    }

    /// Records a first sight for anything not yet watermarked, so a reader opening
    /// this screen for the first time does not meet three hundred badges — every one
    /// technically true and collectively meaningless.
    private func baselineWatermarks() {
        guard tracksNewChapters else { return }
        let remotes = visibleEntries.compactMap(\.remote).map(resolvedSubscriptionWork)
        guard !remotes.isEmpty else { return }
        if let updated = SubscriptionWatermarks.baseline(remotes, into: subscriptionWatermarks) {
            subscriptionWatermarks = updated
            SubscriptionWatermarks.save(updated)
        }
    }

    /// Clears every badge on the page. An explicit action rather than something the
    /// page load does: a list that marked itself read on sight would clear the badge
    /// before the reader had a chance to use it.
    private func markAllSeen() {
        let remotes = visibleEntries.compactMap(\.remote).map(resolvedSubscriptionWork)
        guard !remotes.isEmpty else { return }
        let updated = SubscriptionWatermarks.markSeen(remotes, in: subscriptionWatermarks)
        subscriptionWatermarks = updated
        SubscriptionWatermarks.save(updated)
    }

    private var subjectHeader: some View {
        SubjectPageFact(headerTallyLine, gutter: SubjectMetrics.accountGutter)
    }

    private var subjectHeaderSection: some View {
        Section {
            subjectHeader
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// The app accent's hue, not a work's: this page is scoped to the account,
    /// which is the rule spec 1m states outright and every account surface
    /// follows.
    private var accountPalette: SubjectPalette {
        theme.scopePalette
    }

    /// Counts what is *visible*, since the refine facets can hide part of a page
    /// and a tally that ignored them would contradict the rows underneath it.
    ///
    /// Marked for Later does not use this line. Its own header is "N works ·
    /// synced … ago" (`AO3MarkedForLaterCopy`), which needs a fetch timestamp
    /// this shared tally does not have. Everyone else still says which page
    /// you are on — the fact a nine-page list can actually use.
    private var headerTallyLine: String {
        let shown = kind == .history ? historyDisplayedEntries.count : visibleEntries.count
        var line = shown == 1 ? "1 work" : "\(shown) works"
        if kind == .history, historyProgressFilter == .everything {
            let inProgress = visibleEntries.filter { $0.local?.readingState == .inProgress }.count
            if inProgress == 1 {
                line += " · 1 in progress"
            } else if inProgress > 1 {
                line += " · \(inProgress) in progress"
            }
        }
        let newCount = worksWithNewChapters
        if newCount > 0 {
            line += " · \(newCount) with new chapters"
        }
        if totalPages > 1 {
            line += " · page \(currentPage) of \(totalPages)"
        }
        return line
    }

    private var paginationBar: some View {
        SearchPaginationBar(
            currentPage: currentPage,
            totalPages: totalPages,
            isLoading: phase == .loading
        ) { page in
            Task { await load(page: page) }
        }
        .padding(.horizontal, CardListMetrics.sideMargin)
    }

    private var showPagination: Bool {
        totalPages > 1 && !works.isEmpty
    }

    private var paginationRow: some View {
        SearchPaginationBar(
            currentPage: currentPage,
            totalPages: totalPages,
            isLoading: phase == .loading
        ) { page in
            Task { await load(page: page) }
        }
        .bareListRow()
    }

    // MARK: Signed out

    private var signedOutPrompt: some View {
        ContentUnavailableView {
            Label(kind.signedOutTitle, systemImage: kind.emptySymbol)
        } description: {
            Text(kind.signedOutMessage)
        } actions: {
            Button("Log In to AO3") { showLogin = true }
        }
    }

    // MARK: Loading

    /// AO3 history removal always asks first. `confirmBeforeDelete` gates the
    /// local trash; this write is not that trash, and a swipe must not post.
    private func deleteHistoryEntry(_ entry: CanonicalWork) async {
        guard !historyWriteInFlight else { return }
        let generation = auth.sessionGeneration
        guard let workID = entry.ao3WorkID, let readingID = readingEntries[workID]?.readingID else {
            historyWriteError = "AO3 didn't show a delete link for this row, so nothing was removed."
            return
        }
        historyWriteInFlight = true
        defer {
            if writeResultStillOwnsScreen(generation) {
                historyWriteInFlight = false
            }
        }
        do {
            _ = try await auth.deleteReading(readingID: readingID, page: currentPage)
            // The POST is generation-fenced. This list may already be the next
            // account's by the time that result comes back. The defer uses the
            // same check, so it does not drop a write that account has started.
            guard writeResultStillOwnsScreen(generation) else { return }
            works.removeAll { $0.id == workID }
            readingEntries[workID] = nil
            reloadIfPageEmptied()
        } catch is CancellationError {
            // Session changed between the form GET and the POST. Nothing landed.
        } catch {
            guard writeResultStillOwnsScreen(generation) else { return }
            historyWriteError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }

    /// The flag, the error, and the row edit for one write. A later generation
    /// has its own flag: `clearLoadedAccount` set it false, and that
    /// generation's write may have set it true. See
    /// `shouldApplyCapturedGeneration`.
    private func writeResultStillOwnsScreen(_ generation: Int) -> Bool {
        AO3AccountWorksSessionReload.shouldApplyCapturedGeneration(
            generation,
            sessionGeneration: auth.sessionGeneration
        )
    }

    /// AO3 unsubscribe always asks first. The swipe only stages the row.
    /// A flick does not post: the button sets `pendingUnsubscribe`, and the
    /// confirm is what calls this.
    private func unsubscribe(_ entry: CanonicalWork) async {
        guard !subscriptionWriteInFlight else { return }
        let generation = auth.sessionGeneration
        guard let workID = entry.ao3WorkID,
              let path = unsubscribePaths[workID],
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            subscriptionWriteError = "AO3 didn't show an unsubscribe link for this row, so nothing was changed."
            return
        }
        subscriptionWriteInFlight = true
        defer {
            if writeResultStillOwnsScreen(generation) {
                subscriptionWriteInFlight = false
            }
        }
        do {
            _ = try await auth.unsubscribe(path: path, page: currentPage)
            // The path was this session's. A switch that lands while the POST
            // is in flight must not drop that work id from the next account,
            // and must not clear the flag or show this failure on that account.
            guard writeResultStillOwnsScreen(generation) else { return }
            works.removeAll { $0.id == workID }
            unsubscribePaths[workID] = nil
            reloadIfPageEmptied()
        } catch is CancellationError {
            // Session changed between the form GET and the POST. Nothing landed.
        } catch {
            guard writeResultStillOwnsScreen(generation) else { return }
            subscriptionWriteError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }

    /// Drops every row fetched for the previous session, then leaves `phase`
    /// idle so the load gate below actually fetches. The pending confirms go
    /// too: an Unsubscribe staged for account A must not post after B signs in.
    private func clearLoadedAccount() {
        subscriptionEnrichment?.cancel()
        subscriptionEnrichment = nil
        let cleared = AO3AccountWorksSessionReload.cleared
        works = cleared.works
        currentPage = cleared.currentPage
        totalPages = cleared.totalPages
        phase = .idle
        readingEntries = cleared.readingEntries
        bookmarkDetails = cleared.bookmarkDetails
        unsubscribePaths = cleared.unsubscribePaths
        enrichedSubscriptionSummaries = cleared.enrichedSubscriptionSummaries
        markedForLaterSeenThisVisit = cleared.markedForLaterSeenThisVisit
        lastSyncedAt = cleared.lastSyncedAt
        pendingHistoryDelete = nil
        confirmClearHistory = cleared.confirmClearHistory
        historyWriteError = cleared.historyWriteError
        historyWriteInFlight = cleared.historyWriteInFlight
        pendingUnsubscribe = nil
        subscriptionWriteError = cleared.subscriptionWriteError
        subscriptionWriteInFlight = cleared.subscriptionWriteInFlight
        markedForLaterWriteError = cleared.markedForLaterWriteError
        markedForLaterWriteInFlight = cleared.markedForLaterWriteInFlight
    }

    /// Stores a subscription row's work-page summary and, the first time that
    /// summary names a posted count, baselines the watermark. An existing
    /// watermark is left alone, which is what lets a later visit show Updated.
    private func noteEnrichedSubscription(_ summary: AO3WorkSummary) {
        if enrichedSubscriptionSummaries[summary.id] != summary {
            enrichedSubscriptionSummaries[summary.id] = summary
        }
        guard let updated = SubscriptionWatermarks.baseline(
            [summary], into: subscriptionWatermarks
        ) else { return }
        subscriptionWatermarks = updated
        SubscriptionWatermarks.save(updated)
    }

    private func clearHistory() async {
        guard !historyWriteInFlight else { return }
        let generation = auth.sessionGeneration
        historyWriteInFlight = true
        defer {
            if writeResultStillOwnsScreen(generation) {
                historyWriteInFlight = false
            }
        }
        do {
            _ = try await auth.clearReadingHistory()
            guard writeResultStillOwnsScreen(generation) else { return }
            works = []
            readingEntries = [:]
            currentPage = 1
            totalPages = 1
        } catch is CancellationError {
            // Session changed between the confirm-page GET and the POST.
        } catch {
            guard writeResultStillOwnsScreen(generation) else { return }
            historyWriteError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }

    /// Starts chapter-count fetches for this subscriptions page and stops the
    /// previous page's walk. Rows that have not been handed to the enricher
    /// yet are not fetched. A result from the old generation is not recorded.
    private func enrichLoadedSubscriptionPage(_ works: [AO3WorkSummary], generation: Int) {
        guard kind == .subscriptions else { return }
        subscriptionEnrichment?.cancel()
        subscriptionEnrichment = Task {
            await AO3SubscriptionsPageEnrichment.enrichPage(
                works,
                generation: generation,
                sessionGeneration: { auth.sessionGeneration },
                note: noteEnrichedSubscription
            )
        }
    }
}

// Out of the struct body only for its length; `private` state is file-scoped.
extension AO3AccountWorksList {
    /// 1o.4's Unmark tap. The generation is read here, in the tap, not when
    /// the task starts: a sign-in change queued ahead of that task must not
    /// hand this account's write to the next one.
    private func startUnmark(_ entry: CanonicalWork) {
        let generation = auth.sessionGeneration
        Task { await unmarkForLater(entry, generation: generation) }
    }

    /// 1o.4's Unmark. No confirm, like AO3's own button: the work is only
    /// taken off a reading list, and Mark for Later puts it back. The row
    /// goes only on AO3's confirmed success; `.unconfirmed` keeps it and
    /// says so.
    private func unmarkForLater(_ entry: CanonicalWork, generation: Int) async {
        // A stale tap must not raise the next account's in-flight flag: its
        // `defer` would never lower it.
        guard writeResultStillOwnsScreen(generation), !markedForLaterWriteInFlight,
              let workID = entry.ao3WorkID
        else { return }
        markedForLaterWriteInFlight = true
        defer {
            if writeResultStillOwnsScreen(generation) {
                markedForLaterWriteInFlight = false
            }
        }
        do {
            _ = try await auth.unmarkForLater(workID: workID, expectedGeneration: generation)
            guard writeResultStillOwnsScreen(generation) else { return }
            works.removeAll { $0.id == workID }
            reloadIfPageEmptied()
        } catch is CancellationError {
            // Session changed between the form GET and the POST. Nothing landed.
        } catch {
            guard writeResultStillOwnsScreen(generation) else { return }
            markedForLaterWriteError = UserFacingError.message(for: error)
        }
    }

    /// A write took the last row off this page. AO3's later rows move up and
    /// a last page can disappear, so load the page that now has rows rather
    /// than the empty state, which would strand the pages around it.
    private func reloadIfPageEmptied() {
        guard works.isEmpty,
              let page = AO3AccountWorksPaging.pageAfterEmptying(
                  currentPage: currentPage, totalPages: totalPages
              )
        else { return }
        phase = .loading // the skeleton, not a frame of the empty state
        Task { await load(page: page) }
    }
}

/// Where an account list goes when a write empties the page on screen.
enum AO3AccountWorksPaging {
    /// Nil when there was one page: the list really is empty. Otherwise the
    /// same page while later pages exist (their rows move up into it), else
    /// the page before (the last page is gone).
    static func pageAfterEmptying(currentPage: Int, totalPages: Int) -> Int? {
        guard totalPages > 1 else { return nil }
        return currentPage < totalPages ? max(currentPage, 1) : totalPages - 1
    }
}

/// An AO3 work row that fills itself in when the listing it came from was sparse.
///
/// AO3's subscriptions page lists only title, id and author, so those cards would
/// otherwise show no tags, no stats and no summary. This task runs when the row
/// appears, which is what paints the card. The subscriptions list also asks for
/// the rest of the loaded page (`AO3SubscriptionsPageEnrichment`) after the page
/// is on screen, so a chapter count does not wait for the row to appear. Both
/// calls share `AO3SparseWorkEnricher`, so a visible row is not a second request.
///
/// A row that is already complete — every other list in the app — does no work at
/// all; `enrich` returns nil immediately and this stays exactly `AO3WorkRow`.
/// Internal rather than file-private: `AO3CollectionDetailView` renders the same
/// remote row, and a second copy of the enrich-on-appear logic is exactly the kind
/// of duplication that drifts.
struct EnrichingAO3WorkRow: View {
    let work: AO3WorkSummary
    var expandAll: Bool = false
    var presentation: AO3WorkRow.Presentation = .standard
    /// 1q: a bookmark turns the row into the bookmark card (note, tags, date).
    var bookmark: AO3AuthorBookmark?
    /// Detailed rows. Off hides the summary paragraph only. A ledger row still
    /// shows its summary.
    var showsSummary = true
    var badgeCount = 0
    var wide = false
    var showsSeparator = true
    /// Fired when enrichment produced a summary. Nil for every caller except
    /// the subscriptions list, which needs the work page's chapter count for
    /// grouping. The row's own card still uses `enriched` either way.
    var onEnriched: ((AO3WorkSummary) -> Void)?

    @State private var enriched: AO3WorkSummary?

    private var displayed: AO3WorkSummary { enriched ?? work }

    var body: some View {
        SensitiveWorkRow(
            work: displayed,
            expandAll: expandAll,
            presentation: presentation,
            bookmark: bookmark,
            showsSummary: showsSummary,
            badgeCount: badgeCount,
            wide: wide,
            showsSeparator: showsSeparator
        )
        .task(id: work.id) {
            // `.task(id:)` so recycling this row onto a different work cancels
            // the previous fetch instead of writing its result into the new row.
            let result = await AO3SparseWorkEnricher.shared.enrich(work)
            enriched = result
            if let result {
                onEnriched?(result)
            }
        }
    }
}

extension AO3AccountWorksList {
    /// An empty or failed list keeps its wash so the screen does not turn into a
    /// bare page (T-317); the inline navigation bar already carries `kind.title`.
    private func headedState<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content().padding(.top, 60)
        }
        .subjectScreenWash(palette: accountPalette, role: .content)
    }
}

/// Outside the struct's body only to keep that body within the length the linter allows.
extension AO3AccountWorksList {
    fileprivate func load(page: Int) async {
        let expectedSessionGeneration = auth.sessionGeneration
        // Only the newest load may write to the screen. A pull to refresh while Next was on
        // its way left whichever page answered last (audit A20-2).
        loadToken += 1
        let token = loadToken
        guard let username = auth.username,
              let url = kind.url(username: username, page: page)
        else {
            phase = .failed("You need to be logged in to AO3.")
            return
        }
        phase = .loading
        do {
            // One scope for the request this screen is waiting on, so "Waiting on
            // AO3…" is this page and not some other fetch.
            let loaded = try await pacingWait.scoped { () async throws -> (
                AO3SearchPage, [Int: AO3AuthorBookmark], [Int: String]
            ) in
                if let fetchPage { return (try await fetchPage(page), [:], [:]) }
                let request = try auth.authenticatedRequest(for: url)
                if kind == .bookmarks {
                    // 1q: a bookmark row is the work plus a note, tags, a privacy
                    // flag, and a date. One `accountBookmarksPage` feeds both.
                    let parsed = try await AO3Client.shared.accountBookmarksPage(for: request, page: page)
                    return (
                        AO3SearchPage(
                            works: parsed.bookmarks.map(\.work),
                            currentPage: parsed.currentPage,
                            totalPages: parsed.totalPages
                        ),
                        Dictionary(parsed.bookmarks.map { ($0.work.id, $0) }, uniquingKeysWith: { first, _ in first }),
                        [:]
                    )
                }
                if kind == .subscriptions {
                    // The unsubscribe action is the `<dd><form>` beside each work.
                    let parsed = try await AO3Client.shared.subscriptionsIndex(for: request, page: page)
                    return (parsed.page, [:], parsed.unsubscribePaths)
                }
                return (try await kind.fetch(for: request, page: page), [:], [:])
            }
            let (result, details, paths) = loaded
            guard auth.sessionGeneration == expectedSessionGeneration, token == loadToken else { return }
            works = result.works
            readingEntries = Dictionary(
                result.readingEntries.compactMap { entry in
                    entry.workID.map { ($0, entry) }
                },
                uniquingKeysWith: { first, _ in first }
            )
            bookmarkDetails = details
            unsubscribePaths = paths
            currentPage = result.currentPage
            totalPages = result.totalPages
            if kind == .markedForLater {
                lastSyncedAt = Date()
                for work in result.works {
                    markedForLaterSeenThisVisit[work.id] = work
                }
            }
            phase = .loaded
            // First sight baselines rather than badges. Runs after `works` is
            // replaced so it sees the page that just arrived, and only ever adds
            // entries — a work already watermarked keeps its badge through the load
            // that displayed it.
            baselineWatermarks()
            baselineMarkedForLater(result.works)
            // After the page is stored, so the list is not held empty while
            // chapter counts arrive. No-op for every kind but subscriptions.
            enrichLoadedSubscriptionPage(result.works, generation: expectedSessionGeneration)
            if let countsKind = kind.countsKind {
                // Bookmarks' rows are only the bookmarks that parse as works, so
                // its page is a floor under AO3's count (1m.3; see the init).
                AO3AccountListCountsCache.shared.record(
                    AO3AccountListCount(
                        itemsOnPage: result.works.count,
                        totalPages: result.totalPages,
                        mayOmitRows: kind == .bookmarks
                    ),
                    kind: countsKind,
                    authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
                )
            }
        } catch AO3Error.authenticationRequired {
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration) else { return }
            works = []
            readingEntries = [:]
            bookmarkDetails = [:]
            unsubscribePaths = [:]
            phase = .idle // back to the signed-out prompt
        } catch is CancellationError {
            // This view's load task restarts (cancelling whatever load was in
            // flight) when the session generation or the signed-in flag
            // changes. That's not a failure the user caused or can fix with
            // "Try Again": the restarted task loads again, or the view is
            // already gone and nothing is watching `phase`. Leaving `phase`
            // alone (instead of surfacing the raw system error) avoids a
            // permanent-looking "Swift.CancellationError" card for what is,
            // from the user's side, nothing happening at all.
        } catch let urlError as URLError where urlError.code == .cancelled {
            // Same reasoning as the CancellationError case above.
        } catch let error as AO3Error {
            guard auth.sessionGeneration == expectedSessionGeneration, token == loadToken else { return }
            phase = .failed(error.errorDescription ?? "Something went wrong.")
        } catch {
            guard auth.sessionGeneration == expectedSessionGeneration, token == loadToken else { return }
            phase = .failed(UserFacingError.message(for: error))
        }
    }
}
