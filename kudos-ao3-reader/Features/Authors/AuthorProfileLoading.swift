import SwiftUI

/// What an author page draws for the state its model is in.
enum AuthorProfileLoading {
    typealias Phase = AO3AuthorProfileModel.Phase

    /// The page itself. A refresh that fails keeps the author already on screen;
    /// `refreshFailure` says so above them.
    static func header(_ phase: Phase, hasHeader: Bool) -> LoadingHandoffPhase {
        switch phase {
        case .idle, .loading: .loading
        case .loaded: .loaded
        case .unavailable: .failed
        case .failed: hasHeader ? .loaded : .failed
        }
    }

    /// A list tab. Its skeleton starts with the page's, so when the author lands
    /// the rows under them are already drawn and go on pulsing.
    static func content(
        _ phase: Phase, isEmpty: Bool, header: LoadingHandoffPhase = .loaded
    ) -> LoadingHandoffPhase {
        guard header != .failed else { return .failed }
        guard header != .loading else { return .loading }
        return section(phase, isEmpty: isEmpty)
    }

    static func section(_ phase: Phase, isEmpty: Bool) -> LoadingHandoffPhase {
        guard isEmpty else { return .loaded }
        return switch phase {
        case .idle, .loading: .loading
        case .loaded: .empty
        case .failed, .unavailable: .failed
        }
    }

    /// An overview section below the fold has asked for nothing yet. Its row draws
    /// `.loading`, whose place is kept and invisible, but no clock runs for it.
    static func driven(_ drawn: LoadingHandoffPhase, by phase: Phase) -> LoadingHandoffPhase {
        phase == .idle && drawn == .loading ? .loaded : drawn
    }

    static func refreshFailure(_ phase: Phase, hasContent: Bool) -> String? {
        guard hasContent, case let .failed(message) = phase else { return nil }
        return message
    }
}

/// A list tab's place in its page's handoff. `AuthorProfileView` owns the model;
/// the sections only draw from it.
struct AuthorSectionHandoff {
    let model: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let count: Int
    let tab: AO3AuthorProfileTab
}

/// The three sections of the overview that make a request of their own.
struct AuthorOverviewHandoffs {
    let popular = LoadingHandoffModel()
    let series = LoadingHandoffModel()
    let bookmarks = LoadingHandoffModel()
    /// Each section reads its own page, so each knows whether that read is queued.
    let popularWait = AO3PacingWaitToken()
    let seriesWait = AO3PacingWaitToken()
    let bookmarksWait = AO3PacingWaitToken()

    /// About has none of its own: it is read with the page.
    var waitIDs: [AuthorProfileOverviewSection: UInt64] {
        [.popular: popularWait.id, .series: seriesWait.id, .bookmarks: bookmarksWait.id]
    }

    /// Runs `start`, which sends one section's request, under that section's wait.
    func request(_ section: AuthorProfileOverviewSection, _ start: () -> Void) {
        guard let id = waitIDs[section] else { return start() }
        AO3PacingWaitScope.$tokenID.withValue(id) { start() }
    }
}

extension EnvironmentValues {
    /// The author page's own wait, for the requests its list rows send. Nil in Account.
    @Entry var authorPageWait: AO3PacingWaitToken?
}

/// Fades a row in over a tab's skeleton. Nil leaves the row alone: Account shows
/// the same sections without a handoff.
struct AuthorSectionFade: ViewModifier {
    let handoff: AuthorSectionHandoff?
    let index: Int

    func body(content: Content) -> some View {
        if let handoff {
            content.handoffRow(
                handoff.model, phase: handoff.phase, index: index, count: handoff.count
            ) { AuthorTabRowSkeleton(tab: handoff.tab) }
        } else {
            content
        }
    }
}

/// A tab's skeleton rows, in the row chrome its real rows wear.
struct AuthorTabSkeletonRows: View {
    let handoff: AuthorSectionHandoff
    let landed: Int

    var body: some View {
        LoadingHandoffSkeletonRows(
            handoff.model, phase: handoff.phase, sectionName: handoff.tab.rawValue,
            count: handoff.count, landed: landed
        ) { _ in AuthorTabRowSkeleton(tab: handoff.tab).authorTabSkeletonCard(for: handoff.tab) }
            .skeletonListRows()
    }
}

private extension View {
    /// `cardRow()`'s card and insets, drawn by the row itself: `cardRow` around a
    /// group of skeleton rows makes one list row of them all, and a blank one when
    /// there are none. Drawn here, the card also waits and fades with its bars.
    @ViewBuilder
    func authorTabSkeletonCard(for tab: AO3AuthorProfileTab) -> some View {
        if AuthorTabRowSkeleton.chrome(for: tab) == .card {
            modifier(AuthorTabSkeletonCard())
        } else {
            self
        }
    }
}

private struct AuthorTabSkeletonCard: ViewModifier {
    @Environment(ThemeManager.self) private var theme

    func body(content: Content) -> some View {
        let spacing = CardListMetrics.interCardSpacing
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        content
            .padding(CardListMetrics.rowInsets(
                verticalPadding: CardListMetrics.innerVertical, interCardSpacing: spacing
            ))
            .background {
                shape.fill(theme.appTheme.cardSurface)
                    .overlay(shape.strokeBorder(theme.appTheme.cardBorder, lineWidth: 0.5))
                    .padding(CardListMetrics.cardInsets(interCardSpacing: spacing))
            }
    }
}

// MARK: - Skeletons

/// One loading row of a list tab.
struct AuthorTabRowSkeleton: View {
    let tab: AO3AuthorProfileTab

    static func chrome(for tab: AO3AuthorProfileTab) -> ListRowChrome {
        tab == .works || tab == .gifts ? .plain : .card
    }

    /// One row at the default text size, for how many fill the screen.
    static func rowHeight(for tab: AO3AuthorProfileTab) -> CGFloat {
        tab == .series ? 190 : 200
    }

    var body: some View {
        switch tab {
        case .works, .gifts, .bookmarks: AO3WorkRowSkeleton(hasWaitingSlot: true)
        case .series: AuthorSeriesRowSkeleton()
        case .about: AuthorAboutSkeleton()
        }
    }
}

/// `AO3SeriesRow`'s standard body: title, creator, fandom, summary, figures.
private struct AuthorSeriesRowSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SkeletonWaitingSlot { SkeletonLineBox(font: .headline, height: 15, width: 190) }
            VStack(alignment: .leading, spacing: 7) {
                SkeletonLineBox(font: .subheadline, height: 12, width: 110)
                SkeletonLineBox(font: .caption, height: 10, width: 170)
                SkeletonLineBox(font: .subheadline, height: 12)
                SkeletonLineBox(font: .subheadline, height: 12, width: 220)
                Divider()
                SkeletonLineBox(font: .caption2, height: 10, width: 200)
            }
            .skeletonShimmer()
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AuthorAboutSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SkeletonWaitingSlot { SkeletonLineBox(font: .body, height: 13, width: 240) }
            VStack(alignment: .leading, spacing: 9) {
                SkeletonLineBox(font: .body, height: 13)
                SkeletonLineBox(font: .body, height: 13)
                SkeletonLineBox(font: .body, height: 13, width: 160)
            }
            .skeletonShimmer()
        }
    }
}

/// Covers have no line as wide as "Waiting on AO3…", so it takes their whole place.
private struct CoverWaitingSlot: ViewModifier {
    @Environment(\.skeletonWaitingLine) private var line

    func body(content: Content) -> some View {
        let opacity = line?.opacity ?? 0
        let fade = line?.fadeDuration.map { Animation.easeOut(duration: $0) }
        content
            .animation(fade) { $0.opacity(1 - opacity) }
            // Around nothing: the covers shimmer themselves.
            .overlay { SkeletonWaitingSlot { Color.clear } }
    }
}

/// The Most Kudos shelf while its page is read.
struct AuthorPopularShelfSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // One cover's place, and two at the accessibility sizes.
        let waiting = dynamicTypeSize.isAccessibilitySize ? 2 : 1
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                covers(waiting).modifier(CoverWaitingSlot())
                covers(4 - waiting)
            }
            .padding(.horizontal, SubjectMetrics.accountGutter)
        }
        .scrollDisabled(true)
    }

    private func covers(_ count: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in WorkCoverCardSkeleton() }
        }
    }
}

/// Two of `AuthorProfileSeriesCard`, or one column of them at the accessibility
/// sizes, as the real grid lays them out.
struct AuthorSeriesCardsSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var titleSize: CGFloat = 16

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            card
            card.environment(\.skeletonWaitingLine, nil)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonBlock(height: 54, cornerRadius: 5).skeletonShimmer()
            VStack(alignment: .leading, spacing: 1) {
                SkeletonLineBox(font: .caption2.weight(.semibold), height: 10, width: 70).skeletonShimmer()
                SkeletonWaitingSlot {
                    SkeletonLineBox(
                        font: .system(size: titleSize, weight: .semibold, design: .serif), height: 14, width: 120
                    )
                }
                SkeletonLineBox(font: .caption, height: 10, width: 90).skeletonShimmer()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .subjectPanel()
    }
}

/// `AuthorProfileBookmarkNoteCard`: a note over the work it is about.
struct AuthorBookmarkCardsSkeleton: View {
    @ScaledMetric(relativeTo: .body) private var noteSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 262

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                card
                card.environment(\.skeletonWaitingLine, nil)
            }
            .padding(.horizontal, SubjectMetrics.accountGutter)
        }
        .scrollDisabled(true)
    }

    private var card: some View {
        let note = Font.system(size: noteSize, design: .serif)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                SkeletonWaitingSlot { SkeletonLineBox(font: note, height: 13) }
                SkeletonLineBox(font: note, height: 13, width: 150).skeletonShimmer()
            }
            HStack(spacing: 10) {
                SkeletonBlock(height: 38, width: 28, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 1) {
                    SkeletonLineBox(font: .subheadline.weight(.semibold), height: 12, width: 130)
                    SkeletonLineBox(font: .caption, height: 10, width: 100)
                }
            }
            .padding(.top, 10)
            .skeletonShimmer()
        }
        .padding(14)
        .frame(width: cardWidth, alignment: .leading)
        .subjectPanel()
    }
}

/// Your Works as Grid, while its page is read.
struct AuthorWorksGridSkeleton: View {
    var body: some View {
        CarouselCardGrid(uniformHeights: true) {
            // The first column's width: the columns grow with the text, the cover does not.
            WorkCoverCardSkeleton()
                .frame(maxWidth: .infinity)
                .modifier(CoverWaitingSlot())
            ForEach(1..<6, id: \.self) { _ in WorkCoverCardSkeleton() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

/// An author page while its first request is out, in the shape of the page that
/// will land.
struct AO3AuthorProfileSkeleton: View {
    enum Shape: Equatable {
        case overview(showsActions: Bool)
        /// Your own lists: facts and the Works / Series / Drafts control, no avatar.
        case account
        /// Someone else's lists, under the avatar card.
        case hero
    }

    var shape: Shape
    var tab: AO3AuthorProfileTab = .works

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var usernameSize: CGFloat = 24

    var body: some View {
        List {
            switch shape {
            case let .overview(showsActions): overview(showsActions: showsActions)
            case .account: account
            case .hero: hero
            }
        }
        .cardList()
    }

    @ViewBuilder
    private func overview(showsActions: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    SkeletonBlock(height: 72, width: 72, cornerRadius: 36).skeletonShimmer()
                    VStack(alignment: .leading, spacing: 2) {
                        SkeletonWaitingSlot {
                            SkeletonLineBox(font: .system(size: usernameSize, weight: .bold), height: 20, width: 150)
                        }
                        SkeletonLineBox(font: .subheadline, height: 12, width: 170).skeletonShimmer()
                    }
                }
                if showsActions { actions }
            }
            .pageBodyRow(top: 16, gutter: SubjectMetrics.accountGutter)
        }
        Section {
            HStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(spacing: 1) {
                        SkeletonLineBox(font: .title3.weight(.bold), height: 16, width: 34, alignment: .center)
                        SkeletonLineBox(font: .caption2, height: 9, width: 48, alignment: .center)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 4)
                }
            }
            .skeletonShimmer()
            .subjectPanel()
            .pageBodyRow(top: 12, gutter: SubjectMetrics.accountGutter)
        }
        Section {
            SkeletonLineBox(font: .headline, height: 15, width: 90)
                .skeletonShimmer()
                .pageBodyRow(top: 24, gutter: SubjectMetrics.accountGutter)
            SkeletonBlock(height: 170, cornerRadius: SubjectMetrics.cornerRadius)
                .skeletonShimmer()
                .pageBodyRow(top: 10, gutter: SubjectMetrics.accountGutter)
        }
        Section {
            SkeletonLineBox(font: .headline, height: 15, width: 120)
                .skeletonShimmer()
                .pageBodyRow(top: 24, gutter: SubjectMetrics.accountGutter)
            // The author's own line above carries "Waiting on AO3…".
            AuthorPopularShelfSkeleton().environment(\.skeletonWaitingLine, nil)
                .pageBodyRow(top: 10, gutter: 0)
        }
    }

    /// Subscribe, Mute and Block: beside each other, or one under the other at the
    /// accessibility sizes.
    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(0..<3, id: \.self) { _ in SkeletonBlock(height: 36, cornerRadius: 18) }
        }
        .skeletonShimmer()
    }

    @ViewBuilder
    private var account: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonWaitingSlot { SkeletonLineBox(font: .subheadline, height: 12, width: 220) }
            SkeletonBlock(height: 36, cornerRadius: 18).skeletonShimmer()
        }
        .pageBodyRow(top: 12, gutter: SubjectMetrics.accountGutter)
        rows
    }

    @ViewBuilder
    private var hero: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                SkeletonBlock(height: 72, width: 72, cornerRadius: 8).skeletonShimmer()
                VStack(alignment: .leading, spacing: 5) {
                    SkeletonWaitingSlot {
                        SkeletonLineBox(font: .title2.weight(.semibold), height: 18, width: 150)
                    }
                    SkeletonLineBox(font: .subheadline, height: 12, width: 90).skeletonShimmer()
                    SkeletonBlock(height: 36, width: 130, cornerRadius: 18).skeletonShimmer()
                }
            }
            .padding(.vertical, 4)
            .cardRow()
        }
        rows
    }

    private var rows: some View {
        Section {
            SkeletonRows(rowHeight: AuthorTabRowSkeleton.rowHeight(for: tab)) { _ in
                // The author's own line above carries "Waiting on AO3…".
                AuthorTabRowSkeleton(tab: tab).environment(\.skeletonWaitingLine, nil)
                    .authorTabSkeletonCard(for: tab)
            }
            .skeletonListRows()
        }
    }
}
