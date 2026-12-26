import SwiftData
import SwiftUI

// The Works / Bookmarks tab content of an author profile, extracted from
// `AuthorProfileView` so the Account tab can embed the same rows (scoped to the
// signed-in user's own profile) without the profile's hero card and
// Works/Series/Bookmarks/About segmented Picker shell. `AuthorProfileView` still
// renders these for arbitrary authors; Account supplies its own chrome around the
// same single implementation. All state and fetch logic stays on
// `AO3AuthorProfileModel` — these views are projections of it.

/// Skeleton placeholder rows shown while a profile content tab loads.
struct AO3AuthorLoadingRows: View {
    var body: some View {
        ForEach(0..<4, id: \.self) { _ in
            AO3WorkRowSkeleton().cardRow(chrome: .plain)
        }
    }
}

/// The empty-or-failed message row for a profile content tab. A failed load gets
/// the retry affordance; a genuinely empty AO3 list gets the tab's empty copy.
struct AO3AuthorContentMessage: View {
    var model: AO3AuthorProfileModel
    let emptyTitle: String
    let emptyMessage: String
    let emptySymbol: String
    /// Set where this row takes a skeleton's place.
    var handoff: AuthorSectionHandoff?

    @Environment(AO3AuthService.self) private var auth
    @Environment(\.authorPageWait) private var pageWait

    var body: some View {
        if case let .failed(message) = model.contentPhase {
            AO3ProfileMessageRow(
                title: "Couldn't load \(model.selectedTab.rawValue.lowercased())",
                systemImage: "exclamationmark.triangle",
                message: message,
                actionTitle: "Try Again",
                action: {
                    AO3PacingWaitScope.$tokenID.withValue(pageWait?.id) { model.retry(auth: auth) }
                }
            )
            .modifier(AuthorSectionFade(handoff: handoff, index: 0))
            .cardRow()
        } else {
            AO3ProfileMessageRow(
                title: emptyTitle,
                systemImage: emptySymbol,
                message: emptyMessage
            )
            .modifier(AuthorSectionFade(handoff: handoff, index: 0))
            .cardRow()
        }
    }
}

/// A tab's refresh failed and its rows were kept: the notice sits above them.
struct AuthorContentRefreshNotice: View {
    var model: AO3AuthorProfileModel
    let message: String

    @Environment(AO3AuthService.self) private var auth

    var body: some View {
        RefreshFailedNotice(message: message) { model.retry(auth: auth) }
            .cardRow()
    }
}

/// A non-blocking error banner above already-loaded rows (e.g. a refresh that
/// failed after the first page rendered).
struct AO3AuthorInlineErrorRow: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardRow()
    }
}

/// The Load More / retry-pagination rows for a paginated tab. Purely
/// presentational — any paginated source (an `AO3AuthorProfileModel` tab, or a
/// view's own local `@State`) supplies its current values and a load-more action.
struct AO3AuthorPaginationRows: View {
    var loadMoreError: String?
    var hasMore: Bool
    var isLoadingMore: Bool
    var currentPage: Int
    var totalPages: Int
    var loadMore: () -> Void

    var body: some View {
        if let loadMoreError {
            VStack(alignment: .leading, spacing: 8) {
                Label(loadMoreError, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                Button("Try Loading More", action: loadMore)
                    .frame(minHeight: 44)
            }
            .cardRow()
        } else if hasMore || isLoadingMore {
            Button(action: loadMore) {
                HStack {
                    if isLoadingMore { ProgressView().controlSize(.small).accentFill() }
                    Text(isLoadingMore ? "Loading…" : "Load More")
                    Spacer()
                    Text("Page \(max(1, currentPage)) of \(totalPages)")
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                }
                .frame(minHeight: 44)
            }
            .disabled(isLoadingMore)
            .cardRow()
        }
    }
}

extension AO3AuthorPaginationRows {
    /// Convenience for the common case: drive directly off an `AO3AuthorProfileModel`.
    init(model: AO3AuthorProfileModel, auth: AO3AuthService) {
        self.init(
            loadMoreError: model.loadMoreError,
            hasMore: model.hasMore,
            isLoadingMore: model.isLoadingMore,
            currentPage: model.currentPage,
            totalPages: model.totalPages,
            loadMore: { model.loadMore(auth: auth) }
        )
    }
}

/// The horizontal fandom-filter chip strip for the Works tab. Renders nothing
/// unless the Works tab is selected and the profile lists fandoms.
struct AO3AuthorFandomFilterSection: View {
    var model: AO3AuthorProfileModel
    /// Runs before a chip changes the filter (hosts use it to exit select mode).
    var onWillChange: () -> Void = {}
    /// `.list` → List `Section` + `.cardRow()` (detailed Account / author profile).
    /// `.scroll` → same card chrome as compact Account scope menu (aligned insets).
    var layout: AccountWorksLayout = .list

    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        // The facet is parsed from the plain works index and AO3 offers it only
        // there — `collected` renders its own `_collection_filters` and gifts
        // has no facet at all. Left up, it would offer a stranger's fandoms as
        // filters over a list they do not describe.
        if model.selectedTab == .works,
           model.worksScope == .works,
           let fandoms = model.header?.fandoms,
           !fandoms.isEmpty {
            if layout == .scroll {
                VStack(alignment: .leading, spacing: 8) {
                    SectionRuleHeader(title: "Fandom")
                    chipStrip(fandoms: fandoms)
                        .padding(.horizontal, SubjectMetrics.gutter)
                }
            } else {
                // The app's section header, chips on the wash (no panel).
                Section {
                    chipStrip(fandoms: fandoms)
                        .listRowInsets(EdgeInsets(top: 0, leading: SubjectMetrics.gutter,
                                                  bottom: 0, trailing: SubjectMetrics.gutter))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } header: {
                    SectionRuleHeader(title: "Fandom")
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                }
            }
        }
    }

    private func chipStrip(fandoms: [AO3AuthorFandom]) -> some View {
        // A scroll row cut "The Locked Tomb (3)". The 44pt target is the
        // chip's layout height, so a wrapped row does not cover the next.
        AccessibilityChipRail {
            allFandomChip
            ForEach(fandoms) { fandom in
                fandomChip(fandom)
            }
        }
    }

    private var allFandomChip: some View {
        Button {
            onWillChange()
            model.selectFandom(nil, auth: auth)
        } label: {
            // The same pill as the scope chips above it.
            SubjectChip(text: "All", style: .pill(isSelected: model.selectedFandom == nil),
                        palette: theme.scopePalette)
        }
        .buttonStyle(.plain)
        // 44pt (not the 28pt dense-flow floor used elsewhere in Wave 2): on the
        // ordinary scroll row a full 44pt box can't overlap an adjacent row the
        // way it could in a dense tag cloud — and 44pt is what this bar already
        // had before Wave 2 (a hand-rolled .frame(minHeight: 44)), so this
        // restores rather than grows it. Accessibility sizes wrap, and this
        // floor is layout height, so one row still cannot paint over the next.
        .minimumHitTarget()
        .accessibilityAddTraits(model.selectedFandom == nil ? .isSelected : [])
    }

    private func fandomChip(_ fandom: AO3AuthorFandom) -> some View {
        Button {
            onWillChange()
            model.selectFandom(fandom, auth: auth)
        } label: {
            let count = fandom.workCount.map { " (\($0.compactCount))" } ?? ""
            SubjectChip(
                text: FandomDisplayName.bareTitle(fandom.name) + count,
                style: .pill(isSelected: model.selectedFandom == fandom),
                palette: theme.scopePalette
            )
        }
        .buttonStyle(.plain)
        // See the "All" chip above: 44pt restores this bar's pre-Wave-2 size.
        .minimumHitTarget()
        .accessibilityAddTraits(model.selectedFandom == fandom ? .isSelected : [])
    }
}

/// The Works rows of an author profile: loading skeletons, empty/failed copy,
/// work cards merged against the local library, optional select mode, and
/// pagination. Extracted verbatim from `AuthorProfileView.worksRows`.
/// Artboard **1u**'s swipe actions on your own works: "Swipe exposes AO3's real
/// actions — Edit, Tags, Delete". The mock also swipes a Chapter action, and all
/// four already have destinations or endpoints in the app.
///
/// A value rather than four closures, so the row only has to say *what* was
/// asked for and the profile decides how to open it — pushing from inside a
/// swipe button does not work, so the host turns this into a navigation.
nonisolated enum AO3OwnWorkAction: Identifiable, Hashable, Sendable {
    case edit(workID: Int)
    case tags(workID: Int, title: String)
    case chapter(workID: Int, title: String, rating: String)
    case delete(workID: Int, title: String)

    var id: String {
        switch self {
        case let .edit(id): "edit-\(id)"
        case let .tags(id, _): "tags-\(id)"
        case let .chapter(id, _, _): "chapter-\(id)"
        case let .delete(id, _): "delete-\(id)"
        }
    }
}

struct AO3AuthorWorksSection: View {
    var model: AO3AuthorProfileModel
    var expandAll: Bool
    /// Nil is an author list: the detailed row. List and Grid are Your Works.
    var arrangement: WorkListArrangement? = nil
    /// Author lists. Your Works ledger rows ignore it and hide the summary.
    var showsSummary = true
    /// `.scroll` hosts compact grids the Library way (outside a List).
    var layout: AccountWorksLayout = .list
    var isSelecting: Bool = false
    var selection: Set<Int> = []
    var onToggleSelection: (AO3WorkSummary) -> Void = { _ in }
    /// Own-profile hosts opt into the same in-card strip as Dashboard (1y).
    var showsPerformance: Bool = false
    /// 1u's swipe actions. `nil` on someone else's works, where AO3 would refuse
    /// every one of them — the swipe simply does not exist rather than failing.
    var onOwnWorkAction: ((AO3OwnWorkAction) -> Void)?
    /// The host's Refine panel, applied to the rows this section draws. Empty by
    /// default, so every caller that does not offer refining is unchanged.
    ///
    /// Narrowing happens where `model.works` enters the merge, so the filtered
    /// set is what the rows, the adult-content check and the host's own count
    /// line all see — they cannot disagree about what is on screen.
    var filters = AO3SearchFilters()
    var handoff: AuthorSectionHandoff?

    @Environment(AO3AuthService.self) private var auth
    @Environment(PrivacyGate.self) private var gate
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var localWorks: [SavedWork]
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    private var isGiftsList: Bool {
        model.selectedTab == .gifts || model.worksScope == .gifts
    }

    private var worksEmptyTitle: String { isGiftsList ? "No gifts" : "No works" }

    private var worksEmptyMessage: String {
        isGiftsList
            ? "No gifts for this user are visible to you on AO3."
            : "No works by this author are visible to you on AO3."
    }

    var body: some View {
        Group {
            if (arrangement == .grid || layout == .scroll), !isSelecting {
                scrollCompactBody
            } else {
                listBody
            }
        }
    }

    private var scrollCompactBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isGiftsList ? "Gifts" : "Works")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondaryInk)
                .padding(.horizontal, CardListMetrics.sideMargin + CardListMetrics.innerHorizontal)
            if isLoading {
                if let handoff {
                    gridSkeleton(handoff)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding()
                        .accentFill()
                }
            } else if model.works.isEmpty {
                AccountScrollChromeCard {
                    AO3AuthorContentMessage(
                        model: model,
                        emptyTitle: worksEmptyTitle,
                        emptyMessage: worksEmptyMessage,
                        emptySymbol: "books.vertical"
                    )
                }
                .modifier(AuthorGridFade(handoff: handoff))
            } else {
                if case let .failed(message) = model.contentPhase {
                    AccountScrollChromeCard {
                        AuthorContentRefreshNotice(model: model, message: message)
                    }
                }
                AccountWorksCompactGrid(entries: workEntries)
                    .modifier(AuthorGridFade(handoff: handoff))
                AO3AuthorPaginationRows(model: model, auth: auth)
                    .padding(.horizontal, CardListMetrics.sideMargin + CardListMetrics.innerHorizontal)
            }
        }
    }

    private var isLoading: Bool {
        AuthorProfileLoading.section(model.contentPhase, isEmpty: model.works.isEmpty) == .loading
    }

    /// The whole grid is one row of its handoff.
    private func gridSkeleton(_ handoff: AuthorSectionHandoff) -> some View {
        LoadingHandoffSkeletonRows(
            handoff.model, phase: handoff.phase, sectionName: handoff.tab.rawValue, count: 1
        ) { _ in AuthorWorksGridSkeleton() }
    }

    private var listBody: some View {
        Section {
            if isLoading {
                if handoff == nil { AO3AuthorLoadingRows() }
            } else if model.works.isEmpty {
                AO3AuthorContentMessage(
                    model: model,
                    emptyTitle: worksEmptyTitle,
                    emptyMessage: worksEmptyMessage,
                    emptySymbol: "books.vertical",
                    handoff: handoff
                )
            } else {
                if case let .failed(message) = model.contentPhase {
                    AuthorContentRefreshNotice(model: model, message: message)
                }
                if isSelecting {
                    ForEach(model.works) { work in
                        selectableWorkRow(work)
                            .cardRow(isSelected: selection.contains(work.id), chrome: .plain)
                    }
                } else {
                    ForEach(IndexedRows(rows: workEntries), id: \.element.id) { index, entry in
                        workRow(entry, index: index)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                ownWorkSwipeActions(entry)
                            }
                    }
                }
            }
            if let handoff {
                AuthorTabSkeletonRows(handoff: handoff, landed: max(1, workEntries.count))
            }
            if !model.works.isEmpty {
                AO3AuthorPaginationRows(model: model, auth: auth)
            }
        } header: {
            // 1bn: "Your works 3 / 12". "Your" only where these are. The rule
            // header every other list of works uses (pass2-16).
            SectionRuleHeader(
                title: isSelecting && onOwnWorkAction != nil ? "Your works" : "Works",
                count: isSelecting || model.works.isEmpty ? nil : model.works.count,
                countText: isSelecting ? Self.selectionCountText(selection: selection, works: model.works) : nil
            )
            .textCase(nil)
            .listRowInsets(EdgeInsets())
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private func workRow(_ entry: CanonicalWork, index: Int) -> some View {
        let card = AO3AuthorWorkCard(
            entry: entry,
            expandAll: expandAll,
            usesLedger: arrangement == .list,
            showsSummary: showsSummary,
            showsFullLedgerStats: arrangement == .list,
            showsPerformance: showsPerformance
        )
        if let handoff {
            // The card sets its own row traits, inside the fade. They are set again
            // outside it, where the List is sure to read them.
            card
                .modifier(AuthorSectionFade(handoff: handoff, index: index))
                .cardRow(chrome: .plain)
        } else {
            card
        }
    }

    /// 1bn's "3 / 12": chosen of loaded. Counted against the loaded works, so a
    /// selection left over from a refetch cannot claim more than is listed.
    static func selectionCountText(selection: Set<Int>, works: [AO3WorkSummary]) -> String {
        "\(works.filter { selection.contains($0.id) }.count) / \(works.count)"
    }

    private var workEntries: [CanonicalWork] {
        canonicalEntries(localLibrary: localWorks)
            .filter { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
    }

    private func canonicalEntries(localLibrary: [SavedWork]) -> [CanonicalWork] {
        CanonicalWorkMerge.remoteLed(
            remote: filters.apply(to: model.works),
            localLibrary: localLibrary
        )
    }

    /// 1u: "Add Chapter on a work in progress". Unknown completion still offers
    /// it — AO3 printing no chapter total is not proof the work is finished.
    static func offersAddChapter(_ work: AO3WorkSummary) -> Bool {
        work.isComplete != true
    }

    /// 1u's four. Empty when these are not your works, which leaves the row with
    /// no trailing swipe at all.
    @ViewBuilder
    private func ownWorkSwipeActions(_ entry: CanonicalWork) -> some View {
        if let onOwnWorkAction, let remote = entry.remote,
           !gate.isConcealed(entry, enabled: hideMature) {
            Button(role: .destructive) {
                onOwnWorkAction(.delete(workID: remote.id, title: remote.title))
            } label: {
                Label("Delete", systemImage: "trash")
            }

            if Self.offersAddChapter(remote) {
                Button {
                    onOwnWorkAction(.chapter(workID: remote.id, title: remote.title, rating: remote.rating))
                } label: {
                    Label("Chapter", systemImage: "text.append")
                }
                .tint(.indigo)
            }

            Button {
                onOwnWorkAction(.tags(workID: remote.id, title: remote.title))
            } label: {
                Label("Tags", systemImage: "tag")
            }
            .tint(.teal)

            Button {
                onOwnWorkAction(.edit(workID: remote.id))
            } label: {
                Label("Edit", systemImage: "square.and.pencil")
            }
            .tint(.blue)
        }
    }

    private func selectableWorkRow(_ work: AO3WorkSummary) -> some View {
        SensitiveWorkRow(
            work: work,
            expandAll: expandAll,
            isSelecting: true,
            isSelected: selection.contains(work.id),
            onToggleSelection: { onToggleSelection(work) },
            presentation: arrangement == nil ? .standard : .searchLedger,
            showsSummary: arrangement == nil && showsSummary
        )
    }
}

/// Series rows of an author profile (title, work count, navigation into series
/// detail). Extracted so Account › Writing can embed the same list for the
/// signed-in user.
struct AO3AuthorSeriesSection: View {
    var model: AO3AuthorProfileModel
    /// The signed-in user's own series list can offer "New series on AO3" (Safari).
    /// Other authors get the existing empty copy. Creating a series is an AO3 write
    /// this screen does not implement.
    var showsNewSeriesOnAO3: Bool = false
    var layout: AccountWorksLayout = .list

    @Environment(AO3AuthService.self) private var auth
    /// 1w's Edit and Reorder, pushed. A `NavigationLink` inside a swipe action
    /// does not reliably push, which is the same reason the series detail page
    /// opens Edit from a button rather than a link in a menu. Owned by
    /// `AuthorProfileView`, which registers their destinations outside the `List`.
    @Binding var editingSeries: AO3SeriesSummary?
    @Binding var reorderingSeries: AO3SeriesSummary?
    var handoff: AuthorSectionHandoff?
    #if DEBUG
    @State private var debugSeriesDetail: AO3SeriesSummary?
    #endif

    @ScaledMetric(relativeTo: .body) private var emptyTitleSize: CGFloat = 18
    @ScaledMetric(relativeTo: .footnote) private var emptyBodySize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .caption) private var emptyFootnoteSize: CGFloat = 11.5

    var body: some View {
        Section {
            if AuthorProfileLoading.section(model.contentPhase, isEmpty: model.series.isEmpty) == .loading {
                if handoff == nil { AO3AuthorLoadingRows() }
            } else if model.series.isEmpty {
                if case .failed = model.contentPhase {
                    AO3AuthorContentMessage(
                        model: model,
                        emptyTitle: "No series",
                        emptyMessage: "No series by this author are visible to you on AO3.",
                        emptySymbol: "square.stack",
                        handoff: handoff
                    )
                } else if showsNewSeriesOnAO3 {
                    // 1az's own copy, verbatim. The generic empty message said
                    // nothing about what a series is FOR, which is the half that
                    // earns the trip to AO3 underneath it.
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("You have not made a series.")
                                .font(.system(size: emptyTitleSize, weight: .semibold))
                            Text("A series groups your works in reading order. Create one on AO3, "
                                + "then refresh this page to see it here.")
                                .font(.system(size: emptyBodySize))
                                .foregroundStyle(.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            // 1az says "in Safari" and "Posting is not something the app
                            // does". Neither holds here: AO3 links open in Browse, and the
                            // app does post works. What stays true is where series are made.
                            AccountExternalNavCard(
                                title: "New series on AO3",
                                systemImage: "rectangle.stack.badge.plus",
                                // Site-wide: AO3's New Series form is `/series/new`
                                // (`AO3Client.newSeriesURL`), not under /users/<you>/.
                                sitePath: "/series/new",
                                isFormRow: true
                            )
                            .padding(.horizontal, -14)
                            Text("This opens AO3 in Browse, where you can create the series.")
                                .font(.system(size: emptyFootnoteSize))
                                .foregroundStyle(.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(AuthorSectionFade(handoff: handoff, index: 0))
                    .cardRow()
                } else {
                    AO3AuthorContentMessage(
                        model: model,
                        emptyTitle: "No series",
                        emptyMessage: "No series by this author are visible to you on AO3.",
                        emptySymbol: "square.stack",
                        handoff: handoff
                    )
                }
            } else {
                if case let .failed(message) = model.contentPhase {
                    AuthorContentRefreshNotice(model: model, message: message)
                }
                ForEach(IndexedRows(rows: model.series), id: \.element.id) { index, series in
                    AO3SeriesRow(series: series, presentation: .standard)
                        .cardNavigation(to: series, accessibilityLabel: series.title)
                        .modifier(AuthorSectionFade(handoff: handoff, index: index))
                        .cardRow()
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            seriesSwipeActions(series)
                        }
                }
            }
            if let handoff {
                AuthorTabSkeletonRows(handoff: handoff, landed: max(1, model.series.count))
            }
            if !model.series.isEmpty {
                AO3AuthorPaginationRows(model: model, auth: auth)
            }
        } header: {
            // Edit and Reorder register on AuthorProfileView, outside the List
            // (BUG-15): a lazy header scrolled away drops its destinations. The
            // debug route stays here: a modifier on a Section folds it into one
            // plain row, which dropped every series card to a white panel.
            SectionRuleHeader(title: "Series", count: model.series.isEmpty ? nil : model.series.count)
                #if DEBUG
                .navigationDestination(item: $debugSeriesDetail) { series in
                    AO3SeriesDetailView(series: series)
                }
                .onChange(of: model.series.first?.id) { _, _ in
                    if DebugLaunchRoute.pageRoute == "acct:seriesedit", editingSeries == nil {
                        editingSeries = model.series.first
                    }
                    if DebugLaunchRoute.takeSheet("seriesreorder"), reorderingSeries == nil {
                        reorderingSeries = model.series.first
                    }
                    if DebugLaunchRoute.takePush("seriesdetail"), debugSeriesDetail == nil {
                        debugSeriesDetail = model.series.first
                    }
                }
                #endif
                .textCase(nil)
                .listRowInsets(EdgeInsets())
                .padding(.bottom, 10)
        }
    }

    /// Only a creator of this series. The same gate as the detail page's Edit:
    /// the byline is a pseud, so the match is the registered username.
    @ViewBuilder
    private func seriesSwipeActions(_ series: AO3SeriesSummary) -> some View {
        if auth.isLoggedIn, series.isCreator(username: auth.username) {
            // Trailing actions: the first button sits at the screen edge.
            // 1w draws Edit nearer the card and Reorder at the edge.
            Button {
                reorderingSeries = series
            } label: {
                Label("Reorder", systemImage: "list.number")
            }
            .tint(.gray)

            Button {
                editingSeries = series
            } label: {
                Label("Edit", systemImage: "square.and.pencil")
            }
            .tint(.blue)
        }
    }
}

/// The Bookmarks rows of an author profile — the rich bookmark cards
/// (notes/tags/private/recommendation) with pagination. Extracted verbatim from
/// `AuthorProfileView.bookmarkRows`.
struct AO3AuthorBookmarksSection: View {
    var model: AO3AuthorProfileModel
    var expandAll: Bool
    var layout: AccountWorksLayout = .list
    var handoff: AuthorSectionHandoff?

    @Environment(AO3AuthService.self) private var auth

    var body: some View {
        if layout == .scroll {
            scrollCompactBody
        } else {
            listBody
        }
    }

    private var scrollCompactBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bookmarks")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondaryInk)
                .padding(.horizontal, CardListMetrics.sideMargin + CardListMetrics.innerHorizontal)
            if model.contentPhase == .loading, model.bookmarks.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
                    .accentFill()
            } else if model.bookmarks.isEmpty {
                AccountScrollChromeCard {
                    AO3AuthorContentMessage(
                        model: model,
                        emptyTitle: "No visible bookmarks",
                        emptyMessage: "No bookmarks by this author are visible to you on AO3.",
                        emptySymbol: "bookmark"
                    )
                }
            } else {
                if case let .failed(message) = model.contentPhase {
                    AccountScrollChromeCard {
                        AuthorContentRefreshNotice(model: model, message: message)
                    }
                }
                AccountBookmarksCompactGrid(bookmarks: model.bookmarks)
                AO3AuthorPaginationRows(model: model, auth: auth)
                    .padding(.horizontal, CardListMetrics.sideMargin + CardListMetrics.innerHorizontal)
            }
        }
    }

    private var listBody: some View {
        Section("Bookmarks") {
            if AuthorProfileLoading.section(model.contentPhase, isEmpty: model.bookmarks.isEmpty) == .loading {
                if handoff == nil { AO3AuthorLoadingRows() }
            } else if model.bookmarks.isEmpty {
                AO3AuthorContentMessage(
                    model: model,
                    emptyTitle: "No visible bookmarks",
                    emptyMessage: "No bookmarks by this author are visible to you on AO3.",
                    emptySymbol: "bookmark",
                    handoff: handoff
                )
            } else {
                if case let .failed(message) = model.contentPhase {
                    AuthorContentRefreshNotice(model: model, message: message)
                }
                ForEach(IndexedRows(rows: model.bookmarks), id: \.element.id) { index, bookmark in
                    AO3AuthorBookmarkRow(bookmark: bookmark, expandAll: expandAll)
                        .modifier(AuthorSectionFade(handoff: handoff, index: index))
                        .cardRow()
                }
            }
            if let handoff {
                AuthorTabSkeletonRows(handoff: handoff, landed: max(1, model.bookmarks.count))
            }
            if !model.bookmarks.isEmpty {
                AO3AuthorPaginationRows(model: model, auth: auth)
            }
        }
    }
}

/// Each row with its place, read off the array where it is: `Array(enumerated())`
/// copied the whole list on every body pass.
private nonisolated struct IndexedRows<Row>: RandomAccessCollection {
    let rows: [Row]
    var startIndex: Int { rows.startIndex }
    var endIndex: Int { rows.endIndex }
    subscript(position: Int) -> (offset: Int, element: Row) { (position, rows[position]) }
}

/// The grid page's one row: the covers, or what stands in for them.
private struct AuthorGridFade: ViewModifier {
    let handoff: AuthorSectionHandoff?

    func body(content: Content) -> some View {
        if let handoff {
            content.handoffRow(
                handoff.model, phase: handoff.phase, index: 0, count: 1
            ) { AuthorWorksGridSkeleton() }
        } else {
            content
        }
    }
}
