import SwiftUI

/// Navigation value for a collection's manage-items screen.
/// `slug == nil` is the account-wide page, `GET /users/:login/collection_items`.
struct AO3CollectionItemsDestination: Hashable {
    var slug: String?
    var title: String
}

/// Artboard **1s** — AO3's manage-collection-items screen, one card per item
/// instead of a table row.
///
/// The collection is the eyebrow with the item's role beside it, the work is the
/// title, and the four settings AO3 stacks in a control strip become labelled rows:
/// creator and moderator approval as chips you tap to change, Unrevealed and
/// Anonymous as switches. A control AO3 rendered `disabled` is a fact, not a
/// control, and is left out of the POST. Remove is destructive and explicit.
///
/// **Changes stage rather than apply.** AO3 takes the whole items form in one POST,
/// so four settings across a dozen works would otherwise be a dozen round trips,
/// each able to fail on its own. The toolbar counts what is staged and the
/// checkmark submits. The rules for what counts as a change live in
/// `AO3CollectionItemStaging`.
struct AO3CollectionItemsView: View {
    /// Nil opens every collection's items for the signed-in user.
    let slug: String?
    let title: String
    /// Stands in for AO3 in tests. Nil reads the page.
    var fetchItems: ((AO3CollectionItemTab, Int) async throws -> AO3CollectionItemsPage)?

    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var theme
    @Environment(\.dismiss) private var dismiss

    @ScaledMetric(relativeTo: .headline) private var stateTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var bodySize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .footnote) private var failureBodySize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var stagedCountSize: CGFloat = 12

    @State private var tab: AO3CollectionItemTab
    @State private var items: [AO3CollectionItem] = []
    @State private var currentPage = 1
    @State private var totalPages = 1
    @State private var staging = AO3CollectionItemStaging()
    /// The phase and the skeleton. Which answer may land is `loadGeneration`'s to say.
    @State private var board = ChallengeBoardLoad("Collection items", style: .list)
    @State private var isSubmitting = false
    /// What "Try Again" asks for: the page that failed, not the one still on screen.
    @State private var lastRequestedPage = 1
    @State private var loadGeneration = 0
    /// Generation whose rows and drafts are stored. Nil until the load task
    /// binds one. A tab change keeps this value; a new session does not.
    @State private var loadedSessionGeneration: Int?
    /// Tab whose page was last requested. Nil after a session clear, so the
    /// next signed-in run cannot treat another account's tab as settled.
    @State private var loadedTab: AO3CollectionItemTab?
    @State private var submitError: String?

    /// AO3's own default differs by which page this is. A single collection's
    /// items page defaults to "awaiting the collection" (`unreviewed`); the
    /// account-wide page (`slug == nil`) defaults to "awaiting you" (`invited`)
    /// — `AO3CollectionURL.userItems` already encodes this in its own query,
    /// but a `@State` var with one fixed initial value never asked it, so the
    /// account-wide screen opened on the collection-scoped default regardless.
    static func defaultTab(slug: String?) -> AO3CollectionItemTab {
        slug == nil ? .invited : .unreviewed
    }

    static func startingTab(
        slug: String?, initialTab: AO3CollectionItemTab?
    ) -> AO3CollectionItemTab {
        initialTab ?? defaultTab(slug: slug)
    }

    /// Reset returns to `defaultTab`, so it has nothing to do while on it.
    static func resetIsDisabled(slug: String?, tab: AO3CollectionItemTab) -> Bool {
        tab == defaultTab(slug: slug)
    }

    /// Each card in its collection's own hue — the rule `AO3CollectionCard` uses.
    static func cardHue(for item: AO3CollectionItem) -> Double {
        CoverArt.workHue(fandoms: [], title: item.collectionTitle)
    }

    init(slug: String?, title: String, initialTab: AO3CollectionItemTab? = nil) {
        self.slug = slug
        self.title = title
        _tab = State(initialValue: Self.startingTab(slug: slug, initialTab: initialTab))
    }

    private var isAccountWide: Bool { slug == nil }

    private var orderedTabs: [AO3CollectionItemTab] {
        isAccountWide
            ? [.invited, .unreviewed, .approved, .rejected]
            : [.unreviewed, .invited, .approved, .rejected]
    }

    /// Stored rows and drafts belong to one generation. A newer session renders
    /// neither, in the same body pass that observes the change.
    private var sessionOwnsScreen: Bool {
        AO3CollectionSessionReload.ownsScreen(
            boundGeneration: loadedSessionGeneration,
            sessionGeneration: auth.sessionGeneration
        )
    }

    private var displayedItems: [AO3CollectionItem] {
        sessionOwnsScreen ? items : []
    }

    /// Drafts AO3 will actually store. A field the page disables does not count,
    /// and does not get cleared off another page when this one submits.
    private var submittableDrafts: [AO3CollectionItemDraft] {
        staging.pendingDrafts(for: displayedItems).compactMap { draft in
            guard let item = displayedItems.first(where: { $0.id == draft.itemID }) else { return nil }
            let stored = AO3CollectionItemSubmission.draftAO3WillStore(draft, item: item)
            return AO3CollectionItemSubmission.isSubmittable(stored) ? stored : nil
        }
    }

    private var pendingCount: Int { submittableDrafts.count }

    private var itemsPhase: AO3CollectionSessionReload.ItemsPhase {
        switch board.phase {
        case .idle: .idle
        case .loading: .loading
        case .loaded, .failed: .settled
        }
    }

    private var showPagination: Bool { totalPages > 1 }

    var body: some View {
        List {
            Section {
                pageHeader.pageBodyRow(top: 10, gutter: SubjectMetrics.accountGutter)
                tabStrip.pageBodyRow(top: 12, gutter: 0)
                if sessionOwnsScreen, let submitError {
                    errorCard(submitError).pageBodyRow(top: 12, gutter: SubjectMetrics.accountGutter)
                }
            }

            if !auth.isLoggedIn {
                Section {
                    errorCard(AO3CollectionSessionReload.signedOutItemsMessage)
                        .pageBodyRow(top: 14, gutter: SubjectMetrics.accountGutter)
                }
            } else {
                ChallengeBoardLoadSections(
                    load: board,
                    ownsRows: sessionOwnsScreen,
                    retry: { await load(page: lastRequestedPage, replacing: false) },
                    content: {
                        itemSections
                        if showPagination {
                            Section {
                                paginationBar.pageBodyRow(top: 14, gutter: SubjectMetrics.accountGutter)
                            }
                        }
                    },
                    failure: { failureCard($0) }
                )
            }
        }
        .cardList()
        .challengeBoardLoading(board)
        .environment(\.defaultMinListRowHeight, 0)
        .subjectScreenWash(
            title: ChallengesBoardCopy.collectionItemsTitle(slug: slug),
            palette: palette,
            role: .content
        )
        .toolbar {
            if pendingCount > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Text("\(pendingCount) staged")
                        .font(.system(size: stagedCountSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(
                            "\(pendingCount) staged change\(pendingCount == 1 ? "" : "s")"
                        )
                }
            }
            ToolbarItem(placement: .primaryAction) {
                // A word, like every other commit button (pass2-26).
                Button("Submit") {
                    Task { await submit() }
                }
                .disabled(pendingCount == 0 || isSubmitting)
                .accessibilityLabel(
                    pendingCount == 0
                        ? "Submit staged changes"
                        : "Submit \(pendingCount) staged change\(pendingCount == 1 ? "" : "s")"
                )
            }
            if pendingCount > 0 {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard") { staging.clearAll() }
                }
            }
        }
        .task(id: AO3CollectionItemsLoadID.forTask(
            sessionGeneration: auth.sessionGeneration,
            isLoggedIn: auth.isLoggedIn,
            tab: tab
        )) {
            let decision = AO3CollectionSessionReload.itemsTask(
                boundGeneration: loadedSessionGeneration,
                loadedTab: loadedTab,
                phase: itemsPhase,
                session: AO3AccountWorksLoadID(
                    sessionGeneration: auth.sessionGeneration,
                    isLoggedIn: auth.isLoggedIn
                ),
                tab: tab
            )
            if decision.clearAccountState {
                clearLoadedAccount()
                loadedSessionGeneration = auth.sessionGeneration
            }
            if !auth.isLoggedIn {
                // The signed-out card is on screen: nothing is on its way.
                board.phase = .failed(AO3CollectionSessionReload.signedOutItemsMessage)
            }
            if decision.loadPageOne {
                loadedTab = tab
                await load(page: 1, replacing: true)
            }
        }
        .refreshable { await load(page: currentPage, replacing: false) }
        .onReceive(NotificationCenter.default.publisher(for: .ao3CollectionDeleted)) { notification in
            guard notification.deletesCollection(slug: slug) else { return }
            loadGeneration = AO3CollectionSessionReload.nextLoadGeneration(loadGeneration)
            staging.clearAll()
            dismiss()
        }
    }

    // MARK: Header

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ChallengesBoardCopy.collectionItemsTitle(slug: slug))
                .font(.title.bold())
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(headerSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerSubtitle: String {
        if isAccountWide {
            return ChallengesBoardCopy.collectionItemsAccountSubtitle(
                items: displayedItems,
                currentPage: currentPage,
                totalPages: sessionOwnsScreen ? totalPages : 1
            )
        }
        return tallyLine
    }

    private var tallyLine: String {
        let scope = slug == nil ? "Your works in AO3 collections" : title
        let decisions = AO3CollectionItemSubmission.decisionsNeeded(displayedItems)
        if let phrase = AO3CollectionItemSubmission.decisionPhrase(for: decisions), !displayedItems.isEmpty {
            return pageSuffix("\(scope) · \(phrase)")
        }
        let count = displayedItems.count
        return pageSuffix("\(scope) · \(count) item\(count == 1 ? "" : "s")")
    }

    private func pageSuffix(_ line: String) -> String {
        guard sessionOwnsScreen, totalPages > 1 else { return line }
        return "\(line) · page \(currentPage) of \(totalPages)"
    }

    private var tabStrip: some View {
        let resetIsDisabled = Self.resetIsDisabled(slug: slug, tab: tab)
        return AccessibilityChipRail(horizontalPadding: SubjectMetrics.accountGutter) {
            ForEach(orderedTabs, id: \.self) { option in
                let selected = tab == option
                let label = ChallengesBoardCopy.collectionItemsActiveChipLabel(
                    tab: option,
                    isAccountWide: isAccountWide,
                    count: displayedItems.count,
                    totalPages: totalPages,
                    isSelected: selected
                )
                Button {
                    tab = option
                } label: {
                    ChallengeBoardChipLabel(text: label, isSelected: selected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if !resetIsDisabled {
                Button {
                    let resetTab = Self.defaultTab(slug: slug)
                    if tab != resetTab {
                        tab = resetTab
                    }
                } label: {
                    ChallengeBoardChipLabel(text: "Reset", isSelected: false, systemImage: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset filters")
            }
        }
    }

    private var paginationBar: some View {
        SearchPaginationBar(
            currentPage: currentPage,
            totalPages: totalPages,
            isLoading: board.phase == .loading,
            palette: palette
        ) { page in
            Task { await load(page: page, replacing: false) }
        }
    }

    private var palette: SubjectPalette {
        theme.scopePalette
    }

    // MARK: Items

    @ViewBuilder
    private var itemSections: some View {
        if displayedItems.isEmpty {
            Section {
                emptyCard
                    .loadingArrivalFocus(board.handoff)
                    .pageBodyRow(top: 14, gutter: SubjectMetrics.accountGutter)
            }
        } else {
            Section {
                ChallengeBoardListSectionHeader(
                    title: ChallengesBoardCopy.collectionItemsTabTitle(tab, isAccountWide: isAccountWide),
                    count: totalPages == 1 ? displayedItems.count : nil,
                    countText: totalPages > 1 ? "\(displayedItems.count) on this page" : nil
                )
                .loadingArrivalFocus(board.handoff)
                .pageBodyRow(top: 16, gutter: SubjectMetrics.accountGutter)

                ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
                    VStack(spacing: 0) {
                        if index > 0 { SubjectRowSeparator(inset: 0) }
                        AO3CollectionItemCard(
                            item: item,
                            staging: $staging,
                            palette: theme.appTheme.subjectPalette(hue: Self.cardHue(for: item)),
                            isAccountWide: isAccountWide
                        )
                    }
                    .pageBodyRow(top: 0, gutter: SubjectMetrics.accountGutter)
                }
            }
        }
    }

    private var emptyCard: some View {
        Text(ChallengesBoardCopy.collectionItemsEmptyMessage(tab: tab, isAccountWide: isAccountWide))
            .font(.system(size: bodySize))
            .foregroundStyle(.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .subjectPanel()
    }

    /// The challenge screens' failure card: the page keeps its chrome and offers
    /// "Try Again" (T-320).
    private func failureCard(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text("Couldn't load collection items")
                .font(.system(size: stateTitleSize, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.system(size: failureBodySize))
                .foregroundStyle(.secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") {
                Task { await load(page: currentPage, replacing: true) }
            }
            .buttonStyle(.kudosSecondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .subjectPanel()
    }

    private func errorCard(_ message: String) -> some View {
        Text(message)
            .font(.system(size: bodySize))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .subjectPanel()
    }

    // MARK: Loading and submitting

    /// Drops the previous session's rows, paging, staged drafts, and submit
    /// error, and retires its in-flight load. A tab or page change does not
    /// call this: those keep drafts for rows that are not on the page.
    private func clearLoadedAccount() {
        loadGeneration = AO3CollectionSessionReload.nextLoadGeneration(loadGeneration)
        let cleared = AO3CollectionSessionReload.clearedItems
        items = cleared.items
        currentPage = cleared.currentPage
        totalPages = cleared.totalPages
        staging = cleared.staging
        submitError = cleared.submitError
        isSubmitting = false
        loadedTab = nil
        board.forget()
    }

    /// `replacing` clears the rows first. A tab change must not keep the previous
    /// tab's works on screen. A page change keeps them until the next page arrives.
    /// Staging is left alone either way: a draft for a row that is not on this
    /// page is not submitted (`pendingDrafts` drops it) and is not discarded.
    private func load(page requestedPage: Int, replacing: Bool) async {
        guard auth.isLoggedIn else {
            board.phase = .failed(AO3CollectionSessionReload.signedOutItemsMessage)
            return
        }
        let expectedSessionGeneration = auth.sessionGeneration
        let requestedTab = tab
        // A page change (unlike a tab change) keeps the prior page's rows on
        // screen while the next page loads, per the doc comment above. Setting
        // `currentPage` before the fetch resolves let the pagination bar claim
        // a page number the visible rows did not match on failure. Restored on
        // every failure branch below; only a success moves it for real.
        let displayedPage = currentPage
        loadGeneration = AO3CollectionSessionReload.nextLoadGeneration(loadGeneration)
        let generation = loadGeneration
        if replacing {
            items = []
            totalPages = 1
            // Another tab's rows are not this one's to keep: the skeleton again.
            board.forget()
        }
        currentPage = requestedPage
        lastRequestedPage = requestedPage
        board.phase = .loading
        do {
            let fetched = try await board.pacingWait.scoped {
                try await fetchPage(requestedPage, of: requestedTab)
            }
            guard AO3CollectionSessionReload.shouldApplyLoad(
                capturedLoadGeneration: generation,
                loadGeneration: loadGeneration,
                capturedSessionGeneration: expectedSessionGeneration,
                sessionGeneration: auth.sessionGeneration
            ), tab == requestedTab else { return }
            items = fetched.items
            currentPage = fetched.currentPage
            totalPages = max(fetched.totalPages, 1)
            board.phase = .loaded
        } catch AO3Error.authenticationRequired {
            guard generation == loadGeneration else { return }
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration) else { return }
            items = []
            currentPage = displayedPage
            board.forget()
            board.phase = .failed(AO3CollectionSessionReload.signedOutItemsMessage)
        } catch is CancellationError {
        } catch let urlError as URLError where urlError.code == .cancelled {
        } catch let error as AO3Error {
            guard AO3CollectionSessionReload.shouldApplyLoad(
                capturedLoadGeneration: generation,
                loadGeneration: loadGeneration,
                capturedSessionGeneration: expectedSessionGeneration,
                sessionGeneration: auth.sessionGeneration
            ) else { return }
            currentPage = displayedPage
            board.phase = .failed(error.errorDescription ?? "Something went wrong.")
        } catch {
            guard AO3CollectionSessionReload.shouldApplyLoad(
                capturedLoadGeneration: generation,
                loadGeneration: loadGeneration,
                capturedSessionGeneration: expectedSessionGeneration,
                sessionGeneration: auth.sessionGeneration
            ) else { return }
            currentPage = displayedPage
            board.phase = .failed(UserFacingError.message(for: error))
        }
    }

    /// One read of AO3 for this tab and page.
    private func fetchPage(_ page: Int, of tab: AO3CollectionItemTab) async throws -> AO3CollectionItemsPage {
        if let fetchItems { return try await fetchItems(tab, page) }
        if let slug {
            let request = try auth.authenticatedRequest(
                for: AO3CollectionURL.items(slug: slug, tab: tab, page: page)
            )
            return try await AO3Client.shared.collectionItems(slug: slug, tab: tab, page: page, request: request)
        }
        guard let username = auth.username,
              let url = AO3CollectionURL.userItems(username: username, tab: tab, page: page)
        else { throw AO3Error.network(AO3CollectionSessionReload.signedOutItemsMessage) }
        let request = try auth.authenticatedRequest(for: url)
        return try await AO3Client.shared.userCollectionItems(
            username: username, tab: tab, page: page, request: request
        )
    }

    /// Sends everything staged in one POST, then reloads.
    ///
    /// **The staging is only cleared after a successful send.** A failure that
    /// discarded the edits would lose work the reader cannot see anywhere else, so
    /// a failed submit leaves every change exactly where it was and says why.
    private func submit() async {
        let generation = auth.sessionGeneration
        // The rows and drafts on screen have to be this generation's before
        // the POST is built. A tap in the gap before the load task rebinds
        // would otherwise send the previous account's drafts with the new cookie.
        guard AO3CollectionSessionReload.ownsScreen(
            boundGeneration: loadedSessionGeneration,
            sessionGeneration: generation
        ) else { return }
        let drafts = submittableDrafts
        guard !drafts.isEmpty else { return }
        isSubmitting = true
        submitError = nil
        do {
            if let slug {
                try await auth.updateCollectionItems(slug: slug, drafts: drafts)
            } else if let username = auth.username {
                try await auth.updateUserCollectionItems(username: username, drafts: drafts)
            } else {
                throw AO3CollectionWriteError.notSignedIn
            }
            guard submitStillOwnsScreen(generation) else { return }
            staging.clear(itemIDs: drafts.map(\.itemID))
            isSubmitting = false
            await load(page: currentPage, replacing: false)
        } catch let error as AO3CollectionWriteError {
            guard submitStillOwnsScreen(generation) else { return }
            submitError = error.errorDescription ?? "Those changes could not be sent."
            isSubmitting = false
        } catch {
            guard submitStillOwnsScreen(generation) else { return }
            submitError = UserFacingError.message(for: error)
            isSubmitting = false
        }
    }

    /// A submit that started under `generation` may change this screen only
    /// while that generation is still current. The replacement account's
    /// staging, error, phase, and rows are not this call's to clear.
    private func submitStillOwnsScreen(_ generation: Int) -> Bool {
        AO3AccountWorksSessionReload.shouldApplyCapturedGeneration(
            generation,
            sessionGeneration: auth.sessionGeneration
        )
    }
}

/// One item row aligned to `AO3-Collection-Items.dc.html` while preserving all
/// editable AO3 staging controls on both account-wide and collection-scoped pages.
struct AO3CollectionItemCard: View {
    let item: AO3CollectionItem
    @Binding var staging: AO3CollectionItemStaging
    let palette: SubjectPalette
    var isAccountWide: Bool = false

    @Environment(ThemeManager.self) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var subtitleSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var kickerSize: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var settingsLabelSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var actionSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var roleSize: CGFloat = 10.5

    private var isRemoved: Bool { staging.isRemoved(item) }

    /// Account-wide rows only allow creator approval and removal — matching
    /// `AO3-Collection-Items.dc.html`'s compact approve/decline or "Waiting" presentation.
    private var usesCompactAccountRow: Bool {
        isAccountWide
            && !item.moderatorApprovalIsEditable
            && !item.unrevealedIsEditable
            && !item.anonymousIsEditable
    }

    /// Beside chips and a button that do not shrink, a row's words had a column a letter
    /// wide and the card ran off both sides of the screen at the accessibility sizes:
    /// there each row stacks.
    private func row(spacing: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: spacing))
        return layout { content() }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                ChallengeBoardCoverTile(seed: item.workTitle)
                    .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                headerRow

                Text(item.workTitle)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .strikethrough(isRemoved)

                if isAccountWide, let statusLine = ChallengesBoardCopy.collectionItemAccountStatusLine(for: item) {
                    Text(statusLine)
                        .font(.system(size: subtitleSize))
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if isRemoved {
                    removalNotice
                } else if usesCompactAccountRow {
                    compactAccountControls
                } else {
                    settingsRows
                }

                footerRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if usesCompactAccountRow, !isRemoved, !item.creatorApprovalIsEditable,
               item.moderatorApproval == .unreviewed, !dynamicTypeSize.isAccessibilitySize {
                ChallengeBoardBadge(text: "Waiting", style: .neutral)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 12)
        .opacity(isRemoved ? 0.7 : 1)
    }

    /// The collection is the kicker, with optional role and staged-change dot beside it.
    private var headerRow: some View {
        row(spacing: 8) {
            Text(item.collectionTitle.uppercased())
                .font(.system(size: kickerSize, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(palette.accent)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                .fixedSize(horizontal: false, vertical: true)

            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 6)
            }

            HStack(spacing: 6) {
                if !item.role.isEmpty {
                    Text(item.role)
                        .font(.system(size: roleSize, weight: .semibold))
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(1)
                        .fixedSize()
                }
                if staging.hasChanges(for: item) {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("Has unsent changes")
                }
            }
        }
    }

    @ViewBuilder
    private var compactAccountControls: some View {
        if item.creatorApprovalIsEditable {
            let stagedApproval = staging.creatorApproval(for: item)
            FlowLayout(spacing: 8, rowSpacing: 8) {
                ChallengeBoardInlineActionButton(
                    title: stagedApproval == .approved ? "Approved" : "Approve",
                    role: .primary
                ) {
                    staging.setCreatorApproval(
                        stagedApproval == .approved ? item.creatorApproval : .approved,
                        for: item
                    )
                }

                ChallengeBoardInlineActionButton(
                    title: stagedApproval == .rejected ? "Declined" : "Decline",
                    role: .secondary
                ) {
                    staging.setCreatorApproval(
                        stagedApproval == .rejected ? item.creatorApproval : .rejected,
                        for: item
                    )
                }
            }
            .padding(.top, 2)
        } else if item.moderatorApproval == .unreviewed, dynamicTypeSize.isAccessibilitySize {
            ChallengeBoardBadge(text: "Waiting", style: .neutral)
                .padding(.top, 2)
        } else if item.moderatorApproval != .unreviewed {
            let modTitle = Self.approvalTitle(item.moderatorApproval)
            ChallengeBoardBadge(
                text: modTitle,
                style: item.moderatorApproval == .approved
                    ? .tinted(
                        foreground: ChallengeBoardColors.successBadge(for: theme.appTheme).foreground,
                        background: ChallengeBoardColors.successBadge(for: theme.appTheme).background
                    )
                    : .tinted(
                        foreground: ChallengeBoardColors.destructiveBadge(for: theme.appTheme).foreground,
                        background: ChallengeBoardColors.destructiveBadge(for: theme.appTheme).background
                    )
            )
            .padding(.top, 2)
        }
    }

    private var settingsRows: some View {
        VStack(spacing: 0) {
            if item.creatorApprovalIsEditable {
                approvalRow(
                    "Approved by Creator",
                    value: staging.creatorApproval(for: item),
                    set: { staging.setCreatorApproval($0, for: item) }
                )
            } else {
                readOnlyApproval("Approved by Creator", value: item.creatorApproval)
            }
            SubjectRowSeparator(inset: 0)
            if item.moderatorApprovalIsEditable {
                approvalRow(
                    "Approved by Moderators",
                    value: staging.moderatorApproval(for: item),
                    set: { staging.setModeratorApproval($0, for: item) }
                )
            } else {
                readOnlyApproval("Approved by Moderators", value: item.moderatorApproval)
            }
            SubjectRowSeparator(inset: 0)
            flagRow(
                "Unrevealed",
                isOn: staging.isUnrevealed(for: item),
                isEditable: item.unrevealedIsEditable,
                set: { staging.setUnrevealed($0, for: item) }
            )
            SubjectRowSeparator(inset: 0)
            flagRow(
                "Anonymous",
                isOn: staging.isAnonymous(for: item),
                isEditable: item.anonymousIsEditable,
                set: { staging.setAnonymous($0, for: item) }
            )
        }
    }

    /// Approval is three states on AO3, not a switch, so it is a menu of three
    /// rather than a toggle that would have to pretend Unreviewed is Rejected.
    /// Spec 1s draws it as a status chip that opens the choice.
    private func approvalRow(
        _ label: String,
        value: AO3CollectionItemApproval,
        set: @escaping (AO3CollectionItemApproval) -> Void
    ) -> some View {
        row(spacing: 12) {
            settingsLabel(label)
            Menu {
                Picker(label, selection: Binding(get: { value }, set: set)) {
                    ForEach([AO3CollectionItemApproval.unreviewed, .approved, .rejected], id: \.self) {
                        Text(Self.approvalTitle($0)).tag($0)
                    }
                }
            } label: {
                approvalChip(value, showsChevron: true)
            }
            // 44pt tap area without a taller row (the chip is ~22pt).
            .contentShape(Rectangle().inset(by: -11))
            .accessibilityLabel(label)
            .accessibilityValue(Self.approvalTitle(value))
        }
        .padding(.vertical, 9)
    }

    private func readOnlyApproval(
        _ label: String,
        value: AO3CollectionItemApproval
    ) -> some View {
        row(spacing: 12) {
            settingsLabel(label)
            approvalChip(value, showsChevron: false)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    /// Spec 1s: 600 11.5pt in the status colour over its 15% fill, padding 5×9,
    /// radius 8, with a down chevron when it opens a choice.
    private func approvalChip(_ value: AO3CollectionItemApproval, showsChevron: Bool) -> some View {
        let color: Color = switch value {
        case .unreviewed: ChallengeBoardColors.warningInk(for: theme.appTheme)
        case .approved: theme.appTheme.statusSuccessColor
        case .rejected: theme.appTheme.errorColor
        }
        return HStack(spacing: 5) {
            Text(Self.approvalTitle(value))
                .font(.system(size: captionSize, weight: .semibold))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(color.opacity(0.15))
                .strokeBorder(color.opacity(0.35), lineWidth: 0.5)
        )
        .fixedSize()
    }

    private func flagRow(
        _ label: String,
        isOn: Bool,
        isEditable: Bool,
        set: @escaping (Bool) -> Void
    ) -> some View {
        row(spacing: 12) {
            settingsLabel(label)
            if isEditable {
                Toggle(label, isOn: Binding(get: { isOn }, set: set))
                    .labelsHidden()
                    .accentFill()
            } else {
                Text(isOn ? "On" : "Off")
                    .font(.system(size: actionSize, weight: .semibold))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 9)
    }

    private func settingsLabel(_ label: String) -> some View {
        Text(label)
            .font(.system(size: settingsLabelSize))
            .foregroundStyle(.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func approvalTitle(_ approval: AO3CollectionItemApproval) -> String {
        switch approval {
        case .unreviewed: "Awaiting"
        case .approved: "Approved"
        case .rejected: "Rejected"
        }
    }

    private var removalNotice: some View {
        Text("This work will leave the collection when you submit your changes. It stays on AO3.")
            .font(.system(size: actionSize))
            .foregroundStyle(.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footerRow: some View {
        // The byline on a line of its own: beside Remove and the date it had what was
        // left of the row and was cut to "AO3_Reader…", the "(Member)" lost with it.
        VStack(alignment: .leading, spacing: 6) {
            if !item.creatorByline.isEmpty {
                Text(item.creatorByline)
                    .font(.system(size: captionSize))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actionRow
        }
    }

    private var actionRow: some View {
        row(spacing: 12) {
            if item.removeIsEditable || isRemoved {
                Button {
                    staging.setRemoved(!isRemoved, for: item)
                } label: {
                    Text(isRemoved ? "Keep" : "Remove from collection")
                        .font(.system(size: actionSize, weight: .semibold))
                        .foregroundStyle(isRemoved ? AnyShapeStyle(.tint) : AnyShapeStyle(.red))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 6)
            if !isAccountWide, !item.itemDateText.isEmpty {
                Text(item.itemDateText)
                    .font(.system(size: captionSize))
                    .foregroundStyle(.secondaryInk)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
