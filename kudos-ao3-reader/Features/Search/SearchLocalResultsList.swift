import SwiftData
import SwiftUI

/// Search's on-device matches, shown live as the user types: works, fandoms,
/// tags and collections from the library, plus an explicit "Search AO3" action
/// (no AO3 request fires until the user taps it or submits). Split out of
/// `SearchView` for its file length; the selection state stays there because
/// the toolbar acts on it.
struct SearchLocalResultsList: View {
    let query: String
    let matches: SearchView.LocalMatches
    /// The matched works, already stripped of invalidated models.
    let works: [SavedWork]
    var chips: [SearchLocalChip] = []
    @Binding var isSelecting: Bool
    @Binding var selection: Set<UUID>
    let onSearchAO3: () -> Void
    let onSearchFandom: (String) -> Void

    @Environment(AppRouter.self) private var router
    private var privacy = WorkPresentationPrivacy()
    @State private var pendingDelete: PendingLibraryDelete?
    @State private var pendingRemoval: PendingLibraryRemoval?

    var body: some View {
        // A deletion re-keys the compute task via the record counts, but a render
        // can land in the gap before the debounce fires — drop invalidated models
        // rather than touching them (SwiftData asserts on invalidated access).
        let matchedCollections = matches.collections.filter { $0.modelContext != nil }
        List {
            Section {
                Button(action: onSearchAO3) {
                    Label("Search AO3 for “\(query)”", systemImage: "magnifyingglass")
                }
            } header: {
                sectionHeader("Archive of Our Own")
            }

            if !works.isEmpty {
                Section {
                    // `SensitiveWorkRow`, as Library's lists: the privacy gate, the
                    // shared long-press menu, and selection (T-339).
                    ForEach(works) { work in
                        let isSelected = allowsSelection(work) && selection.contains(work.id)
                        SensitiveWorkRow(
                            work: work,
                            onSelect: { select(work) },
                            isSelecting: isSelecting,
                            isSelected: isSelected,
                            onToggleSelection: { toggle(work) },
                            leadingSelection: isSelecting,
                            // The hold menu offers what the swipe does for a queue-only work.
                            scopedRemoval: .libraryShelf(work, kind: .readingNow, isFavoritesList: false) {
                                pendingRemoval = $0
                            },
                            localSearchQuery: query
                        )
                        .cardRow(isSelected: isSelecting && isSelected, chrome: .plain)
                        // Any kind but History takes the swipes' default branch.
                        .libraryWorkSwipeActions(
                            work,
                            kind: .readingNow,
                            isFavoritesList: false,
                            pendingDelete: $pendingDelete,
                            pendingRemoval: $pendingRemoval
                        )
                    }
                } header: {
                    sectionHeader("In your library", count: works.count)
                }
            }
            if !chips.isEmpty {
                Section {
                    SearchLocalChipsView(
                        chips: chips,
                        collections: matchedCollections,
                        onTagTap: { router.filterLibrary(.userTag, $0) },
                        onFandomTap: { router.filterLibrary(.fandom, $0) }
                    )
                    .pageBodyRow(top: 6, gutter: SubjectMetrics.gutter)
                } header: {
                    sectionHeader(SearchCombinedResultsLogic.chipsSectionTitle)
                }
            }
            if !matches.ao3Fandoms.isEmpty {
                Section {
                    ForEach(Array(matches.ao3Fandoms.enumerated()), id: \.element.id) { index, fandom in
                        SearchAO3FandomRow(
                            fandom: fandom,
                            showsTopSeparator: index > 0,
                            onSearchFandom: onSearchFandom
                        )
                        .cardRow(chrome: .plain)
                    }
                } header: {
                    sectionHeader(SearchCombinedResultsLogic.ao3FandomsSectionTitle)
                }
            }
        }
        .cardList()
        .appScreenSurface(.content)
        .libraryWorkRemovalConfirmations(pendingDelete: $pendingDelete, pendingRemoval: $pendingRemoval)
    }

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        SectionRuleHeader(title: title, count: count)
            .textCase(nil)
            .listRowInsets(EdgeInsets())
    }

    private func allowsSelection(_ work: SavedWork) -> Bool {
        privacy.allows(.work(CanonicalWork(local: work, remote: nil)))
    }

    private func select(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        isSelecting = true
        selection = [work.id]
    }

    private func toggle(_ work: SavedWork) {
        guard allowsSelection(work) else { return }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }
}

enum SearchLocalResultNotes {
    static func lines(for work: SavedWork, query: String) -> [String] {
        var lines = [String]()
        let terms = WorkSearchIndex.terms(from: query)
        if !terms.isEmpty, WorkSearchIndex.matches(work, terms: terms), let tag = matchedTag(for: work, terms: terms) {
            lines.append("Tag: \(tag)")
        }
        if work.isDownloaded { lines.append("Downloaded") }
        return lines
    }

    private static func matchedTag(for work: SavedWork, terms: [String]) -> String? {
        let title = WorkSearchIndex.normalize(work.title)
        let author = WorkSearchIndex.normalize(work.author)
        // A multi-word search can match across fields. Explain the term the byline can't account for.
        let termsOutsideByline = terms.filter { !title.contains($0) && !author.contains($0) }
        guard !termsOutsideByline.isEmpty else { return nil }
        let tags = work.tags.map(\.name) + work.workFandoms + work.workRelationships + work.workCharacters
            + work.workFreeforms + work.workWarnings + work.workCategories + work.workTags
        return tags.first { tag in
            let normalized = WorkSearchIndex.normalize(tag)
            return termsOutsideByline.contains { normalized.contains($0) }
        }
    }
}

extension SearchView {
    @ViewBuilder
    func combinedLocalWorkRows(displayCount: Int) -> some View {
        if usesTwoColumnLibraryResults {
            libraryResultsGrid(displayCount: displayCount)
                .cardRow(chrome: .plain)
        } else {
            ForEach(localWorks.prefix(displayCount)) { work in
                SensitiveWorkRow(
                    work: work,
                    scopedRemoval: .libraryShelf(work, kind: .readingNow, isFavoritesList: false) {
                        pendingRemoval = $0
                    },
                    localSearchQuery: localQuery
                )
                .cardRow(chrome: .plain)
                .libraryWorkSwipeActions(
                    work,
                    kind: .readingNow,
                    isFavoritesList: false,
                    pendingDelete: $pendingDelete,
                    pendingRemoval: $pendingRemoval
                )
            }
        }
    }

    var allLocalWorksSelected: Bool {
        let ids = Set(selectableLocalWorks.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: localSelection)
    }

    var selectedLocalWorks: [SavedWork] {
        selectableLocalWorks.filter { localSelection.contains($0.id) }
    }

    func toggleSelectAllLocal() {
        let ids = Set(selectableLocalWorks.map(\.id))
        localSelection = ids.isSubset(of: localSelection) ? [] : ids
    }

    func exitLocalSelect() {
        isSelectingLocal = false
        localSelection = []
    }
}

/// An AO3 fandom match row with name, work count, and chevron (Board 11).
/// Shared between `SearchLocalResultsList` (live typing) and `SearchView` (combined results).
struct SearchAO3FandomRow: View {
    let fandom: AO3Fandom
    var showsTopSeparator = false
    let onSearchFandom: (String) -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func countText(for count: Int?) -> String? {
        count?.compactCount
    }

    static func accessibilityLabel(for fandom: AO3Fandom) -> String {
        guard let count = fandom.workCount else { return fandom.name }
        return "\(fandom.name), \(count.formatted()) \(count == 1 ? "work" : "works")"
    }

    var body: some View {
        Button {
            onSearchFandom(fandom.name)
        } label: {
            HStack(spacing: 8) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fandom.name)
                            .font(.body)
                            .foregroundStyle(Color.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let count = Self.countText(for: fandom.workCount) {
                            Text(count)
                                .font(.subheadline)
                                .foregroundStyle(.secondaryInk)
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 8)
                } else {
                    Text(fandom.name)
                        .font(.body)
                        .lineLimit(1)
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    if let count = Self.countText(for: fandom.workCount) {
                        Text(count)
                            .font(.subheadline)
                            .foregroundStyle(.secondaryInk)
                            .monospacedDigit()
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if showsTopSeparator {
                    Rectangle()
                        .fill(themeManager.appTheme.glassStroke(0.14))
                        .frame(height: 0.5)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.accessibilityLabel(for: fandom))
    }
}
