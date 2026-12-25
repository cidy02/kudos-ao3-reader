import SwiftUI

/// Artboard **1u**'s scope pills: Works, In collections, Gifts.
///
/// "In collections" is AO3's own wording — its subnav on `/works/collected`
/// reads "Works in Collections" — rather than a name invented here. Gifts are
/// works given TO this person, which is why the segment sits third rather than
/// beside the two lists that are theirs.
struct WorksScopeSegments: View {
    @Binding var scope: AO3AuthorRoute.Content

    private static let scopes: [(AO3AuthorRoute.Content, String)] = [
        (.works, "Works"),
        (.collectedWorks, "In collections"),
        (.gifts, "Gifts")
    ]

    @Environment(ThemeManager.self) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13

    /// 1u draws three pills, the selected one filled in the scope accent — the
    /// same grammar as 1v's completion chips. Scrolls rather than clipping when
    /// Refine and Sort beside it leave too little width (large text, iPhone SE).
    /// Accessibility sizes wrap: a scroll row cut "Gifts".
    var body: some View {
        AccessibilityChipRail {
            ForEach(Self.scopes, id: \.0) { option, title in
                Button {
                    // A re-tap would refetch and drop select mode for nothing.
                    if scope != option { scope = option }
                } label: {
                    pill(title, isSelected: scope == option)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(scope == option ? [.isSelected] : [])
            }
        }
        .pillGlideRow(selection: scope)
    }

    /// `SubjectChip(.pill)`'s measures. That chip draws its selected fill inside
    /// itself, where it cannot slide to the next one.
    private func pill(_ title: String, isSelected: Bool) -> some View {
        Text(title)
            .font(.system(size: textSize))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? ThemeManager.label(on: theme.effectiveTint) : Color.primary)
            .pillGlideSelection(isSelected: isSelected) { Capsule().fill(theme.effectiveTint) }
            .background { Capsule().fill(theme.appTheme.glassFill()) }
            .contentShape(Capsule())
    }
}

/// 1u's segment control and 1v's sort funnel, as a section that sits above the
/// works list.
///
/// A sibling of `AO3AuthorFandomFilterSection` rather than something the host
/// assembles: both hosts of `AO3AuthorWorksSection` would otherwise need the
/// same sheet state, and one of them is `AccountView`, whose type checker
/// already struggles.
///
/// `showsScopes` is off by default. AO3 serves all three indexes for any user,
/// but 1u is the *own* works screen, so the control appears where a host opts
/// in — the same way `showsPerformance` and `onOwnWorkAction` already gate the
/// own-profile extras on the section below this one.
struct AO3AuthorWorksScopeSection: View {
    var model: AO3AuthorProfileModel
    var layout: AccountWorksLayout = .list
    var showsScopes: Bool = false
    /// Runs before a change refetches (hosts use it to exit select mode).
    var onWillChange: () -> Void = {}
    /// The host draws the funnel in its toolbar and presents
    /// `AO3AuthorWorksFilterPanel` itself (`AuthorProfileView`; owner,
    /// 2026-10-01: global actions live in the top-right chrome), so this row
    /// keeps only the scope pills.
    var usesToolbarFilter = false

    @Environment(AO3AuthService.self) private var auth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingFilters = false

    var body: some View {
        if usesToolbarFilter {
            if model.selectedTab == .works, showsScopes {
                if layout == .scroll {
                    WorksScopeSegments(scope: scopeBinding)
                        .padding(.horizontal, SubjectMetrics.gutter)
                } else {
                    Section {
                        WorksScopeSegments(scope: scopeBinding)
                            .listRowInsets(EdgeInsets(top: 4, leading: SubjectMetrics.gutter,
                                                      bottom: 4, trailing: SubjectMetrics.gutter))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        } else if model.selectedTab == .works {
            if layout == .scroll {
                VStack(alignment: .leading, spacing: 8) {
                    controls
                        .padding(.horizontal, CardListMetrics.sideMargin
                            + CardListMetrics.innerHorizontal)
                }
                .filterPanelPresentation(isPresented: $showingFilters) { sortAndFilterSheet }
            } else {
                // 1u: the scope chips sit on the wash, not in a panel — the
                // same rail as every other page's filter chips.
                Section {
                    controls
                        .listRowInsets(EdgeInsets(top: 4, leading: SubjectMetrics.gutter,
                                                  bottom: 4, trailing: SubjectMetrics.gutter))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .filterPanelPresentation(isPresented: $showingFilters) { sortAndFilterSheet }
            }
        }
    }

    /// At accessibility sizes the segments take the row. Beside the funnel they
    /// were given a strip a few letters wide and "Gifts" was cut.
    @ViewBuilder
    private var controls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                if showsScopes {
                    WorksScopeSegments(scope: scopeBinding)
                }
                sortAndFilterButton
            }
        } else {
            HStack(spacing: 10) {
                if showsScopes {
                    WorksScopeSegments(scope: scopeBinding)
                }
                Spacer(minLength: 0)
                sortAndFilterButton
            }
        }
    }

    /// One funnel. The badge counts both halves: the sort, which refetches, and
    /// the facets, which narrow the loaded page. Clear still drops only the
    /// facets — the sort has no clear of its own, and a long-press that reset
    /// it would refetch a list the reader had not asked to put back.
    private var sortAndFilterButton: some View {
        FilterButton(
            filtersActive: sheetActiveCount > 0,
            showingFilters: $showingFilters,
            filterHelp: "Sort and filter the works on this page",
            onClearFilters: model.worksFilters.refineActiveCount > 0
                ? { model.applyWorksFilters(AO3SearchFilters()) }
                : nil,
            badgeCount: sheetActiveCount
        )
        .accessibilityLabel("Sort and filter")
    }

    private var sheetActiveCount: Int { Self.activeCount(model) }

    /// The funnel's badge: the sort, which refetches, and the facets, which
    /// narrow the loaded page.
    static func activeCount(_ model: AO3AuthorProfileModel) -> Int {
        model.worksSort.activeCount + model.worksFilters.refineActiveCount
    }

    private var sortAndFilterSheet: some View {
        AO3AuthorWorksFilterPanel(model: model, onWillChange: onWillChange) { showingFilters = false }
    }

    private var scopeBinding: Binding<AO3AuthorRoute.Content> {
        Binding(
            get: { model.worksScope },
            set: { scope in
                onWillChange()
                model.selectWorksScope(scope, auth: auth)
            }
        )
    }
}

/// 1v's sort-and-refine panel over an author's works, for whichever control
/// opens it: the scope row's funnel, or the profile's toolbar Filter.
struct AO3AuthorWorksFilterPanel: View {
    var model: AO3AuthorProfileModel
    var onWillChange: () -> Void = {}
    var onDone: () -> Void

    @Environment(AO3AuthService.self) private var auth

    var body: some View {
        AO3FilterPanel(
            filters: filtersBinding,
            mode: .refine,
            canReset: model.worksFilters.refineActiveCount > 0,
            onApply: onDone,
            onReset: { model.applyWorksFilters(AO3SearchFilters()) },
            // The same array `AO3AuthorWorksSection` narrows, so 1au's match line
            // and the list behind it cannot disagree.
            refineSource: model.works,
            worksSort: model.worksSort,
            onApplyWorksSort: { sort in
                onWillChange()
                model.applyWorksSort(sort, auth: auth)
            }
        )
        .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
    }

    /// Writes straight through to the model. No draft copy, unlike the sort
    /// half of the same sheet: applying a facet costs no request, so the match
    /// line and the list can both move as the reader taps.
    private var filtersBinding: Binding<AO3SearchFilters> {
        Binding(
            get: { model.worksFilters },
            set: { filters in
                onWillChange()
                model.applyWorksFilters(filters)
            }
        )
    }
}
