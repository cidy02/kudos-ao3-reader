import SwiftUI

/// Compact search-results chrome (T-683, board SR-Top-E).
///
/// iPhone results put the title and the "1–20 of N works" line in the top bar,
/// pin Sort / the active filters / Clear under it, and hide the tab bar. iPad,
/// Mac, and the Duo's docked Filters pane keep the in-list heading. The page
/// picker is not part of this type: it stays `SearchPaginationBar`.
enum SearchResultsChrome {
    /// Phone results, and not the Duo's docked Filters split. The path is not
    /// part of this: a pushed work must not take the pinned row off the list
    /// underneath, or the list is rebuilt and comes back at the top.
    static func usesCompactTop(
        isPhone: Bool,
        isFiltersDocked: Bool,
        showsAO3Results: Bool
    ) -> Bool {
        isPhone && !isFiltersDocked && showsAO3Results
    }

    /// Hidden for the whole compact results screen, and still while selecting
    /// (the selection bar occupies the bottom). A pushed work is the one path
    /// check: the bar comes back on the way in and on the way out. Leaving
    /// results (Browse, Back to the idle screen) is `showsCompactResults: false`.
    static func hidesTabBar(
        showsCompactResults: Bool,
        pathIsEmpty: Bool,
        isSelectingLocal: Bool,
        isSelectingRemote: Bool
    ) -> Bool {
        (showsCompactResults && pathIsEmpty) || isSelectingLocal || isSelectingRemote
    }

    #if os(iOS)
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    #else
    static var isPhone: Bool { false }
    #endif

    /// Active filters under the bar. Sort has its own control. The subject the
    /// heading already names is not repeated.
    static func chips(for filters: AO3SearchFilters) -> [AO3SearchFilters.SummaryLabel] {
        filters.summaryLabels(excluding: filters.searchSubject.text, includesSort: false)
    }

    /// Something other than the titled subject is set, including a non-default sort.
    static func showsClear(_ filters: AO3SearchFilters) -> Bool {
        clearedFilters(keepingSubjectOf: filters) != filters
    }

    /// Drops every filter and the sort. Keeps what the title names: the one tag,
    /// fandom or other subject, or the typed words when the title is those words.
    /// A tag page with nothing else set is unchanged, so Clear cannot remove it.
    static func clearedFilters(keepingSubjectOf filters: AO3SearchFilters) -> AO3SearchFilters {
        let subject = filters.searchSubject
        var kept = AO3SearchFilters()
        switch subject.field {
        case .fandom: kept.fandom = subject.text
        case .character: kept.characters = subject.text
        case .relationship: kept.relationships = subject.text
        case .freeform: kept.additionalTags = subject.text
        case .warning:
            if let warning = AO3SearchFilters.Warning.allCases.first(where: { $0.title == subject.text }) {
                kept.warnings = [warning]
            }
        case nil:
            if subject.text != AO3SearchFilters.searchResultsFallback {
                kept.query = filters.query
            }
        }
        return kept
    }

    /// The words in the bar. "On AO3" is a list heading, never this title.
    static func barTitle(subject: String?, query: String?) -> String {
        AO3ResultListPaging.title(subject: subject, query: query, hasLibrarySections: false)
    }

    /// "On AO3" above AO3's own results when library matches sit above them.
    /// iPad, Mac and docked filters keep the in-list hero, so they do not get this too.
    static func ao3SectionTitle(showsCompactResults: Bool, hasLibrarySections: Bool) -> String? {
        guard showsCompactResults, hasLibrarySections else { return nil }
        return SearchCombinedResultsLogic.ao3HeaderTitle(
            hasLibrarySections: true, subject: nil, query: nil
        )
    }

    /// Filled only when the badge has a number. The subject the title names is not a filter.
    static func filterButtonIsActive(count: Int) -> Bool {
        count > 0
    }

    /// "1–20 of N works". Nil until a result total exists.
    static func barCount(total: Int?, range: ClosedRange<Int>?, rankedCount: Int?) -> String? {
        guard let total else { return nil }
        let works = total == 1 ? "work" : "works"
        if let rankedCount, total > 0, rankedCount > 0 {
            let upper = min(rankedCount, total)
            return "1–\(upper.formatted()) of \(total.formatted()) \(works)"
        }
        if let range {
            return "\(range.lowerBound.formatted())–\(range.upperBound.formatted()) of "
                + "\(total.formatted()) \(works)"
        }
        return "\(total.formatted()) \(works)"
    }

    static func spokenTitle(_ title: String, count: String?) -> String {
        guard let count else { return title }
        return "\(title), \(count.replacingOccurrences(of: "–", with: " to "))"
    }

    /// Nil hides the menu item. Facets ride on the page already loaded.
    static func insightsTitle(hasFacets: Bool) -> String? {
        hasFacets ? "Insights" : nil
    }
}

/// The sort menu beside a results heading and in the pinned filter row.
/// One control so the two cannot pick different orders or a different shape.
struct SearchResultsSortMenu: View {
    @Binding var selection: AO3SearchFilters.Sort
    var options: [AO3SearchFilters.Sort]
    var title: String

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Above and below the glass, up to a 44pt tap.
    private static let tapMargin: CGFloat = 6

    var body: some View {
        Menu {
            Picker("Sort", selection: $selection) {
                ForEach(options) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondaryInk)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(themeManager.appTheme.glassFill(0.12))
            .foregroundStyle(Color.primary)
            .clipShape(SubjectMetrics.controlShape(dynamicTypeSize))
            .padding(.vertical, Self.tapMargin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The glass stays 32pt and the row its height, but the menu itself is 44pt. It is a
        // UIKit button that only gets touches inside its own frame, so a content shape
        // larger than it did nothing, and it has no action to hand to `layoutFreeHitTarget`.
        .padding(.vertical, -Self.tapMargin)
        .accessibilityLabel("Sort by: \(title)")
    }
}

/// Matches the Sort control's glass and 44-point target in both results layouts.
struct SearchResultsSaveButton: View {
    var showsTitle: Bool
    var action: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "bookmark")
                if showsTitle {
                    Text("Save Search")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 32)
            .background(themeManager.appTheme.glassFill(0.12))
            .foregroundStyle(.accentInk)
            .clipShape(SubjectMetrics.controlShape(dynamicTypeSize))
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -6)
        .accessibilityLabel("Save Search")
        .accessibilityHint("Saves the current search and its applied filters")
    }
}

/// Sort, the active-filter chips, and Clear, pinned under the top bar.
/// Grouped grey, with a hairline where the white results begin.
struct SearchResultsControlRow: View {
    @Binding var sort: AO3SearchFilters.Sort
    var sortOptions: [AO3SearchFilters.Sort]
    var chips: [AO3SearchFilters.SummaryLabel]
    var showsClear: Bool
    var onSaveSearch: () -> Void
    var onOpenFilters: () -> Void
    var onClear: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let verticalPadding: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // The ordinary line was tried first: at AX5 the chips were
                    // clipped at the trailing edge. Wrapping keeps every chip
                    // on screen; nothing here uses a fixed height. Each control
                    // is a direct child: one opaque view would not wrap.
                    FlowLayout(spacing: 8, rowSpacing: 8) {
                        sortMenu
                        saveButton(showsTitle: true)
                        ForEach(chips, id: \.self) { chip($0) }
                        clearButton
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            sortMenu
                            saveButton(showsTitle: true)
                            ForEach(chips, id: \.self) { chip($0) }
                            clearButton
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        HStack(spacing: 8) {
                            sortMenu
                            saveButton(showsTitle: false)
                            ForEach(chips, id: \.self) { chip($0) }
                            clearButton
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                sortMenu
                                saveButton(showsTitle: false)
                                ForEach(chips, id: \.self) { chip($0) }
                                clearButton
                            }
                            .padding(.vertical, Self.verticalPadding)
                        }
                        // The scroll view takes the row's own padding: it gets no
                        // touches outside its frame, and the tap areas reach there.
                        .padding(.vertical, -Self.verticalPadding)
                    }
                }
            }
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.vertical, Self.verticalPadding)
            // Claim the bar's width so the gutter stays inside it. A row that
            // only wraps its chips is placed on the leading edge, padding and all.
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
        .background(themeManager.appTheme.cardBackdrop)
    }

    private var sortMenu: some View {
        SearchResultsSortMenu(selection: $sort, options: sortOptions, title: sort.title)
    }

    private func saveButton(showsTitle: Bool) -> some View {
        SearchResultsSaveButton(showsTitle: showsTitle, action: onSaveSearch)
    }

    private func chip(_ label: AO3SearchFilters.SummaryLabel) -> some View {
        SearchResultsFilterChip(
            label: label, wraps: dynamicTypeSize.isAccessibilitySize, action: onOpenFilters
        )
    }

    @ViewBuilder
    private var clearButton: some View {
        if showsClear {
            Button(action: onClear) {
                Text("Clear")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.accentInk)
            .layoutFreeHitTarget(action: onClear)
            .accessibilityLabel("Clear all filters")
            .accessibilityHint("Removes every other filter and keeps what the title names")
        }
    }
}

/// One active filter. A tap opens Filters; there is no remove glyph.
private struct SearchResultsFilterChip: View {
    let label: AO3SearchFilters.SummaryLabel
    var wraps: Bool
    var action: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol = label.symbol {
                    Image(systemName: symbol)
                        .font(.caption2)
                }
                Text(label.text)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(wraps ? nil : 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minHeight: 30)
            .background(themeManager.appTheme.glassFill(0.12))
            .foregroundStyle(Color.primary)
            .clipShape(SubjectMetrics.controlShape(dynamicTypeSize))
        }
        .buttonStyle(.plain)
        .layoutFreeHitTarget(action: action)
        .accessibilityLabel(label.text)
        .accessibilityHint("Opens Filters")
    }
}

extension View {
    /// Always the same bar. An empty `bar` takes no height. Swapping the bar
    /// off (`if … else self`) rebuilt the list under it, so a push or the first
    /// results came back at the top.
    @ViewBuilder
    func searchResultsTopBar<Bar: View>(@ViewBuilder bar: () -> Bar) -> some View {
        #if os(iOS)
        safeAreaBar(edge: .top, spacing: 0, content: bar)
        #else
        self
        #endif
    }

    /// Compact results have no second title in the list, so the bar must stay.
    /// The flag is a value on the one modifier every other screen already uses.
    func searchScrollAwayChrome(keepsBar: Bool) -> some View {
        scrollAwayTopChrome(suppressed: keepsBar)
    }
}

/// Insights from the facets the results page already carried. No extra request.
struct SearchInsightsSheet: View {
    let facets: AO3SearchFacets
    var onSelect: (AO3FacetEntry, AO3SearchFacets.Kind) -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                InsightsRow(
                    facets: facets,
                    palette: themeManager.scopePalette,
                    onSelect: { entry, kind in
                        dismiss()
                        onSelect(entry, kind)
                    }
                )
                .padding(.vertical, 12)
            }
            .appThemedScroll()
            .navigationTitle("Insights")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }
}
