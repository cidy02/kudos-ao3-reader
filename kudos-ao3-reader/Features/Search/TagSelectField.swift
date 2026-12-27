import SwiftUI

/// A filter-panel row that searches AO3 tags and gives each selection three
/// states: clear → include → exclude → clear.
struct TagSelectField: View {
    let title: String
    let kind: AO3TagKind
    @Binding var included: String
    @Binding var excluded: String
    /// Fandoms currently included in the filters; lets the picker show that
    /// fandom's most popular tags by default.
    var fandomContext: [String] = []

    @State private var showPicker = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var includedTags: [String] {
        Self.tags(in: included)
    }

    private var excludedTags: [String] {
        Self.tags(in: excluded)
    }

    static func selectionSummary(includedCount: Int, excludedCount: Int) -> String? {
        (includedCount == 0 && excludedCount == 0) ? "Add" : nil
    }

    static func buttonAccessibilityLabel(
        title: String,
        included: [String],
        excluded: [String]
    ) -> String {
        if included.isEmpty, excluded.isEmpty {
            return "\(title), Add"
        }
        var parts: [String] = []
        if !included.isEmpty { parts.append("\(included.count) included") }
        if !excluded.isEmpty { parts.append("\(excluded.count) excluded") }
        return "\(title), \(parts.joined(separator: ", "))"
    }

    private var selectionSummary: String? {
        Self.selectionSummary(includedCount: includedTags.count, excludedCount: excludedTags.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showPicker = true
            } label: {
                HStack {
                    if dynamicTypeSize.isAccessibilitySize {
                        // What is chosen under the field's name: beside it the name broke by
                        // syllable at the accessibility sizes ("Rela- / tion- / ships").
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .foregroundStyle(.primary)
                            if let summary = selectionSummary {
                                Text(summary)
                                    .foregroundStyle(.secondaryInk)
                            }
                        }
                        Spacer(minLength: 8)
                    } else {
                        Text(title)
                            .foregroundStyle(.primary)
                        Spacer()
                        if let summary = selectionSummary {
                            Text(summary)
                                .foregroundStyle(.secondaryInk)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.buttonAccessibilityLabel(
                title: title, included: includedTags, excluded: excludedTags
            ))

            if !includedTags.isEmpty || !excludedTags.isEmpty {
                FlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(includedTags, id: \.self) { tag in
                        FilterTagChip(tag: tag, state: .included) {
                            cycle(tag)
                        }
                    }
                    ForEach(excludedTags, id: \.self) { tag in
                        FilterTagChip(tag: tag, state: .excluded) {
                            cycle(tag)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .sheet(isPresented: $showPicker) {
            TagPickerView(
                title: title,
                kind: kind,
                included: includedBinding,
                excluded: excludedBinding,
                fandomContext: fandomContext
            )
        }
    }

    private func cycle(_ tag: String) {
        var includedSet = Set(includedTags)
        var excludedSet = Set(excludedTags)
        let current: FilterSelectionState = includedSet.contains(tag)
            ? .included
            : excludedSet.contains(tag) ? .excluded : .clear
        switch current.next {
        case .included:
            includedSet.insert(tag)
            excludedSet.remove(tag)
        case .excluded:
            includedSet.remove(tag)
            excludedSet.insert(tag)
        case .clear:
            includedSet.remove(tag)
            excludedSet.remove(tag)
        }
        included = includedSet.sorted().joined(separator: ", ")
        excluded = excludedSet.sorted().joined(separator: ", ")
    }

    private var includedBinding: Binding<Set<String>> {
        Binding(
            get: { Set(includedTags) },
            set: { included = $0.sorted().joined(separator: ", ") }
        )
    }

    private var excludedBinding: Binding<Set<String>> {
        Binding(
            get: { Set(excludedTags) },
            set: { excluded = $0.sorted().joined(separator: ", ") }
        )
    }

    private static func tags(in value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Pure board copy helpers for `TagPickerView` (`Filter-Tags` board).
enum TagPickerCopy {
    static func resultsSectionHeader(query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Results" : "Matching “\(trimmed)”"
    }

    static func popularSectionHeader(fandom: String) -> String {
        "Popular in \(fandom)"
    }

    static func noResultsText(query: String) -> String {
        "No tags found for “\(query)”."
    }

    static func searchPromptText(title: String) -> String {
        "Type above to search AO3 \(title.lowercased())."
    }

    static func fandomSuggestionHint(title: String) -> String {
        "Choose a fandom to see its most-used \(title.lowercased()) here."
    }

    static func rowSymbol(for kind: AO3TagKind) -> String {
        switch kind {
        case .fandom: "books.vertical"
        case .character: "person"
        case .relationship: "heart"
        case .freeform, .tag: "tag"
        }
    }
}

/// Drives `TagPickerView`'s live AO3 autocomplete with a 2-character floor,
/// ≥ 300 ms debounce, and cancellation of any superseded request when the query
/// changes or the picker closes. Injectable `sleep` and `fetch` seams keep the
/// production path directly testable without real sleeps or live AO3 traffic.
@MainActor
@Observable
final class TagPickerAutocompleteController {
    static let minimumTermLength = 2
    static let debounceDuration: Duration = .milliseconds(300)

    private(set) var results: [String] = []
    private(set) var isSearching = false

    private var activeTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    /// The picker's own "Waiting on AO3…" token. Nil in a test that never shows the line.
    var pacingTokenID: UInt64?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let fetch: @Sendable (AO3TagKind, String, [String]) async throws -> [String]

    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        fetch: @escaping @Sendable (AO3TagKind, String, [String]) async throws -> [String] = { kind, term, fandoms in
            try await AO3Client.shared.autocompleteTags(kind: kind, term: term, fandoms: fandoms)
        }
    ) {
        self.sleep = sleep
        self.fetch = fetch
    }

    static func eligibleTerm(for query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumTermLength else { return nil }
        return trimmed
    }

    func update(query: String, kind: AO3TagKind, fandoms: [String]) {
        activeTask?.cancel()
        activeTask = nil
        generation &+= 1
        let requestGeneration = generation

        guard let term = Self.eligibleTerm(for: query) else {
            results = []
            isSearching = false
            return
        }

        isSearching = true
        let sleep = self.sleep
        let fetch = self.fetch
        let tokenID = pacingTokenID
        activeTask = Task { [weak self] in
            do {
                try await sleep(Self.debounceDuration)
                try Task.checkCancellation()
                let found = try await AO3PacingWaitScope.$tokenID.withValue(tokenID) {
                    try await fetch(kind, term, fandoms)
                }
                guard !Task.isCancelled, let self, self.generation == requestGeneration else { return }
                self.results = found
                self.isSearching = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.generation == requestGeneration else { return }
                self.results = []
                self.isSearching = false
            }
        }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        generation &+= 1
        isSearching = false
    }

    /// Awaits the currently scheduled search task (used by tests to avoid sleeps).
    func waitForIdle() async {
        await activeTask?.value
    }
}

/// What `TagPickerView`'s suggestion section asks `LoadingHandoff` to draw.
enum TagSuggestionLoading {
    static let countKey = "tags.suggestions"
    /// One suggestion row at the default text size.
    static let rowHeight: CGFloat = 44
    /// The four widths the placeholder rows have always used.
    static let lineWidths: [CGFloat] = [220, 160, 190, 130]

    /// A search in flight is the skeleton even when the last term's rows are still
    /// stored: those rows are not this search.
    static func phase(isLoading: Bool, rowCount: Int) -> LoadingHandoffPhase {
        if isLoading { return .loading }
        return rowCount > 0 ? .loaded : .empty
    }

    /// The message when the section has no rows. Popular tags that came back empty
    /// keep the search prompt; a field with no fandom says why; a search that
    /// matched nothing says so.
    static func placeholder(
        showsPopular: Bool, searchInactive: Bool, kind: AO3TagKind, hasFandomNamed: Bool
    ) -> TagSuggestionPlaceholder {
        if showsPopular || searchInactive {
            if showsPopular || kind == .fandom || hasFandomNamed { return .searchPrompt }
            return .needsFandom
        }
        return .noResults
    }
}

/// Which sentence `TagPickerView` shows in place of suggestion rows.
enum TagSuggestionPlaceholder: Equatable {
    case searchPrompt
    case needsFandom
    case noResults
}

/// A searchable tag picker backed by AO3 autocomplete. Repeated taps cycle a
/// result through include, exclude, and clear states.
struct TagPickerView: View {
    let title: String
    let kind: AO3TagKind
    @Binding var included: Set<String>
    @Binding var excluded: Set<String>
    /// Included fandoms used to seed the default list with popular tags and
    /// scope Character / Relationship autocomplete.
    var fandomContext: [String] = []
    /// Stands in for AO3 in tests. Nil reads the fandom's popular tags.
    var fetchPopular: ((String) async throws -> [String])?
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var theme

    @State private var query = ""
    @State private var autocomplete = TagPickerAutocompleteController()
    @State private var popular: [String] = []
    @State private var loadingPopular = false
    @State private var suggestions = LoadingHandoffModel()
    @State private var pacingWait = AO3PacingWaitToken()

    private var hasFandomContext: Bool {
        kind != .fandom && !fandomContext.isEmpty
    }

    private var activeTerm: String? {
        TagPickerAutocompleteController.eligibleTerm(for: query)
    }

    private var isSearchInactive: Bool {
        activeTerm == nil
    }

    private var sortedIncluded: [String] {
        included.sorted()
    }

    private var sortedExcluded: [String] {
        excluded.sorted()
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondaryInk)
            .textCase(nil)
    }

    var body: some View {
        NavigationStack {
            List {
                // Group so .appThemedRows() reaches every section's rows (it doesn't
                // propagate from the List container, only from a Group/Section/ForEach).
                Group {
                    if !sortedIncluded.isEmpty {
                        Section {
                            FlowLayout(spacing: 6, rowSpacing: 6) {
                                ForEach(sortedIncluded, id: \.self) { tag in
                                    FilterTagChip(tag: tag, state: .included) {
                                        cycle(tag)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        } header: {
                            sectionHeader("Included")
                        }
                    }

                    if !sortedExcluded.isEmpty {
                        Section {
                            FlowLayout(spacing: 6, rowSpacing: 6) {
                                ForEach(sortedExcluded, id: \.self) { tag in
                                    FilterTagChip(tag: tag, state: .excluded) {
                                        cycle(tag)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        } header: {
                            sectionHeader("Excluded")
                        }
                    }

                    suggestionSection
                }
                .appThemedRows()
            }
            .loadingHandoff(
                suggestions,
                phase: suggestionPhase,
                sectionName: suggestionName,
                waitingOnAO3: pacingWait.isWaiting,
                countKey: TagSuggestionLoading.countKey,
                rowCount: suggestionRows.count,
                refreshWaiting: { pacingWait.refresh() }
            )
            .appThemedScroll()
            .modifier(WorksFilterSheetGround())
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search \(title)"
                )
            #else
                .searchable(text: $query, prompt: "Search \(title)")
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark")
                        }
                        .sheetConfirmStyle()
                        .accessibilityLabel("Done")
                    }
                }
                .task {
                    autocomplete.pacingTokenID = pacingWait.id
                    await loadPopular()
                }
                .onChange(of: query) { _, newQuery in
                    autocomplete.pacingTokenID = pacingWait.id
                    autocomplete.update(query: newQuery, kind: kind, fandoms: fandomContext)
                }
                .onChange(of: fandomContext) { _, newFandoms in
                    autocomplete.update(query: query, kind: kind, fandoms: newFandoms)
                }
                .onDisappear { autocomplete.cancel() }
        }
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var searchPrompt: some View {
        Text(TagPickerCopy.searchPromptText(title: title))
            .foregroundStyle(.secondaryInk)
    }

    /// 1av's opening state when nothing has been typed yet.
    ///
    /// With a fandom set the screen opens on that fandom's popular tags, which is
    /// "the difference between a picker you can browse and one you have to already
    /// know the answer to". With none there is nothing to suggest — so this says
    /// why, rather than repeating the bare prompt, which in that position reads
    /// like the suggestions failed to load. Fandom itself has no parent to draw
    /// suggestions from, so it keeps the plain prompt.
    @ViewBuilder
    private var emptyQueryPrompt: some View {
        if kind == .fandom || !fandomContext.isEmpty {
            searchPrompt
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(TagPickerCopy.searchPromptText(title: title))
                Text(TagPickerCopy.fandomSuggestionHint(title: title))
                    .font(.footnote)
            }
            .foregroundStyle(.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Popular tags when a fandom is set and nothing is typed; the search otherwise.
    private var showsPopular: Bool { isSearchInactive && hasFandomContext }

    /// The previous term's rows are not this search, so they do not stay up.
    private var suggestionLoading: Bool {
        showsPopular ? loadingPopular : autocomplete.isSearching
    }

    private var suggestionRows: [String] {
        guard !suggestionLoading else { return [] }
        if showsPopular { return popular }
        return isSearchInactive ? [] : autocomplete.results
    }

    private var suggestionPhase: LoadingHandoffPhase {
        TagSuggestionLoading.phase(isLoading: suggestionLoading, rowCount: suggestionRows.count)
    }

    private var suggestionName: String {
        showsPopular ? "popular tags" : "suggestions"
    }

    private var suggestionSkeletonCount: Int {
        suggestions.skeletonCount(key: TagSuggestionLoading.countKey, rowHeight: TagSuggestionLoading.rowHeight)
    }

    /// The rows, or the one message, fading in over the skeleton they replace.
    /// The `ForEach` is a child of the section: behind `some View` it is one row.
    private var suggestionSection: some View {
        let phase = suggestionPhase
        let skeletonCount = suggestionSkeletonCount
        return Section {
            if phase != .loading {
                if suggestionRows.isEmpty {
                    // One message in the first skeleton's place. The rest fade out.
                    suggestionPlaceholder
                        .handoffRow(
                            suggestions, phase: phase, index: 0, count: skeletonCount
                        ) { suggestionSkeletonLine(0) }
                } else {
                    ForEach(Array(suggestionRows.enumerated()), id: \.element) { index, tag in
                        let state = state(of: tag)
                        let row = tagRow(tag)
                            .handoffRow(
                                suggestions, phase: phase, index: index, count: skeletonCount
                            ) { suggestionSkeletonLine(index) }
                        // On the row the list sees. Inside the fade it never paints.
                        if state == .included {
                            row.listRowBackground(theme.appTheme.includeColor.opacity(0.10))
                        } else {
                            row
                        }
                    }
                }
            }
            LoadingHandoffSkeletonRows(
                suggestions, phase: phase, sectionName: suggestionName,
                count: skeletonCount, landed: phase == .loading ? 0 : max(suggestionRows.count, 1)
            ) { suggestionSkeletonLine($0) }
        } header: {
            sectionHeader(
                showsPopular
                    ? TagPickerCopy.popularSectionHeader(fandom: fandomContext[0])
                    : TagPickerCopy.resultsSectionHeader(query: activeTerm ?? "")
            )
        }
    }

    @ViewBuilder
    private var suggestionPlaceholder: some View {
        switch TagSuggestionLoading.placeholder(
            showsPopular: showsPopular,
            searchInactive: isSearchInactive,
            kind: kind,
            hasFandomNamed: !fandomContext.isEmpty
        ) {
        case .searchPrompt:
            searchPrompt
        case .needsFandom:
            emptyQueryPrompt
        case .noResults:
            Text(TagPickerCopy.noResultsText(query: query))
                .foregroundStyle(.secondaryInk)
        }
    }

    /// One line of the suggestion row. The first is where "Waiting on AO3…" shows.
    private func suggestionSkeletonLine(_ index: Int) -> some View {
        let widths = TagSuggestionLoading.lineWidths
        return SkeletonWaitingSlot {
            SkeletonTextLine(height: 15, width: widths[index % widths.count])
                .padding(.vertical, 4)
        }
    }

    private func tagRow(_ tag: String) -> some View {
        let state = state(of: tag)
        return Button {
            cycle(tag)
        } label: {
            HStack(spacing: 12) {
                SettingsIconTile(color: .gray, systemImage: TagPickerCopy.rowSymbol(for: kind))
                Text(tag)
                    .foregroundStyle(
                        state == .excluded ? AnyShapeStyle(.secondaryInk) : AnyShapeStyle(Color.primary)
                    )
                    .strikethrough(state == .excluded, color: theme.appTheme.excludeColor.opacity(0.7))
                Spacer()
                selectionLabel(for: state)
            }
            .contentShape(Rectangle())
            // Same shape as AO3FilterPanel's cyclingFacetRow (a Label nested in a
            // Button splits into two VoiceOver stops instead of combining) — the
            // fix mirrors that row's.
            .combinedAccessibilityRow([tag, state.accessibilityStatus].compactMap { $0 }.joined(separator: ", "))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Tap to \(state.nextActionLabel.lowercased()) this tag")
    }

    @ViewBuilder
    private func selectionLabel(for state: FilterSelectionState) -> some View {
        switch state {
        case .clear:
            EmptyView()
        case .included:
            Label("Included", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.appTheme.includeColor)
        case .excluded:
            Label("Excluded", systemImage: "minus.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.appTheme.excludeColor)
        }
    }

    private func state(of tag: String) -> FilterSelectionState {
        if included.contains(tag) { return .included }
        if excluded.contains(tag) { return .excluded }
        return .clear
    }

    private func cycle(_ tag: String) {
        switch state(of: tag).next {
        case .included:
            included.insert(tag)
            excluded.remove(tag)
        case .excluded:
            included.remove(tag)
            excluded.insert(tag)
        case .clear:
            clear(tag)
        }
    }

    private func clear(_ tag: String) {
        included.remove(tag)
        excluded.remove(tag)
    }

    private func loadPopular() async {
        guard popular.isEmpty, hasFandomContext, let fandom = fandomContext.first else { return }
        loadingPopular = true
        popular = await pacingWait.scoped {
            if let fetchPopular { return (try? await fetchPopular(fandom)) ?? [] }
            return await (try? AO3Client.shared.popularTags(forFandom: fandom, kind: kind)) ?? []
        }
        loadingPopular = false
    }
}

/// A tappable capsule for an included or excluded filter tag. Tapping continues
/// the same Include → Exclude → Clear cycle as the result row.
private struct FilterTagChip: View {
    let tag: String
    let state: FilterSelectionState
    let onCycle: () -> Void

    @Environment(ThemeManager.self) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var color: Color {
        state == .excluded ? theme.appTheme.excludeColor : theme.appTheme.includeColor
    }

    private var symbol: String {
        state == .excluded ? "minus" : "checkmark"
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
            Text(tag)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .strikethrough(state == .excluded, color: color.opacity(0.7))
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 30)
        .foregroundStyle(color)
        .background(
            color.opacity(state == .excluded ? 0.08 : 0.12),
            in: SubjectMetrics.controlShape(dynamicTypeSize)
        )
        // A nested Button inside a Form/List row is coalesced with the row's
        // primary Button on iOS, which made tag-chip taps open the picker instead
        // of cycling. A direct tap gesture keeps the chip's action independent.
        .layoutFreeHitTarget(action: onCycle)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(state == .excluded ? "Excluded" : "Included"): \(tag)")
        .accessibilityHint("Tap to \(state.nextActionLabel.lowercased()) this tag")
        .accessibilityAction(named: Text("Cycle tag"), onCycle)
    }
}
