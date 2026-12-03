import SwiftUI

enum LibraryFilterFacet: String, Identifiable, Sendable {
    case userTags = "Your Tags"
    case fandoms = "Fandoms"
    case characters = "Characters"
    case relationships = "Relationships"
    case additionalTags = "Additional Tags"
    case excludeTags = "Exclude Tags"

    var id: Self { self }

    var selection: WritableKeyPath<LibraryFilters, Set<String>> {
        switch self {
        case .userTags: \.userTags
        case .fandoms: \.fandoms
        case .characters: \.characters
        case .relationships: \.relationships
        case .additionalTags: \.additionalTags
        case .excludeTags: \.excludeTags
        }
    }
}

/// A host may drive the same picker presentation used by the facet rows and
/// wait for SwiftUI to finish dismissing it.
struct LibraryFilterPickerPresentation {
    let facet: Binding<LibraryFilterFacet?>
    let onDismiss: () -> Void
}

extension EnvironmentValues {
    @Entry var libraryFilterPicker: LibraryFilterPickerPresentation?
}

/// The Library's filter panel — parity with the Search filters, but the options
/// are drawn from the user's own saved works and filtering is applied live to the
/// local collection. Presented as a sheet on iPhone and as an inspector sidebar
/// on iPad/macOS through `filterPanelPresentation`.
struct LibraryFilterPanel: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.filterPanelInInspector) private var inInspector
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var theme
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.libraryFilterPicker) private var hostedPicker
    @AppStorage("hideMatureContent") private var hideMature = true
    @Binding var filters: LibraryFilters
    /// The population used for the results count, including Blur placeholders.
    let works: [SavedWork]
    /// The user's own tag names, for the "Your Tags" facet.
    let userTagNames: [String]
    @State private var presentedFacet: LibraryFilterFacet?

    private var picker: Binding<LibraryFilterFacet?> { hostedPicker?.facet ?? $presentedFacet }

    private var isDark: Bool {
        theme.appTheme == .dark || theme.appTheme == .oled
    }

    private var matchingCount: Int {
        works.filter(filters.matches).count
    }

    private var facetWorks: [SavedWork] {
        works.filter { !gate.isConcealed($0, enabled: hideMature) }
    }

    var body: some View {
        let bookLeadingInset: CGFloat = (inInspector && duoLayout.isVerticalFoldActive)
            ? DuoLayoutSignal.bookFoldInset
            : 0
        NavigationStack {
            form
                .padding(.leading, bookLeadingInset)
                .filterPanelChrome(title: "Filters")
                .safeAreaInset(edge: .bottom) {
                    FilterResultsBar(
                        buttonTitle: "Show \(matchingCount.formatted()) \(matchingCount == 1 ? "Work" : "Works")",
                        onConfirm: { dismiss() }
                    )
                    .padding(.leading, bookLeadingInset)
                }
        }
        .sheet(item: picker, onDismiss: hostedPicker?.onDismiss) { facet in
            LibraryOptionPicker(
                title: facet.rawValue,
                availableOptions: { options(for: facet) },
                selection: $filters[dynamicMember: facet.selection]
            )
        }
        #if DEBUG
        // From the panel: the Fandoms row sits below the fold, and a row a Form has not drawn
        // never runs its task.
        .task {
            guard DebugLaunchRoute.takeSheet("libpicker") else { return }
            try? await Task.sleep(for: .seconds(1))
            picker.wrappedValue = .fandoms
        }
        #endif
    }

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondaryInk)
            .textCase(nil)
    }

    /// Two columns per `Library-Filters` board, falling back to one column at accessibility sizes.
    private var categoryColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : Array(repeating: GridItem(.flexible()), count: 2)
    }

    /// A dense card's fixed parts (padding, 22 pt symbol, indicator, spacing) around a one-word label.
    private static let denseCardChrome: CGFloat = 68
    private static let gridSpacing: CGFloat = 8

    /// Three across when each card can hold its chrome plus a one-word label, else two. `gridWidth`
    /// is the grid's own width, after the Form's margins.
    static func categoryColumnCount(gridWidth: CGFloat, labelWidth: CGFloat) -> Int {
        let three = 3 * (denseCardChrome + labelWidth) + 2 * gridSpacing
        return gridWidth < three ? 2 : 3
    }

    /// Warnings: two columns (AO3 filter sheet), one at accessibility sizes.
    private var warningColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : Array(repeating: GridItem(.flexible()), count: 2)
    }

    /// Label over the value at accessibility sizes. Beside the icon, the
    /// selection shares the line and clips.
    @ViewBuilder
    private var sortRow: some View {
        let tile = SettingsIconTile(
            color: Color(red: 0x1E / 255.0, green: 0x63 / 255.0, blue: 0xC8 / 255.0),
            systemImage: "arrow.up.arrow.down"
        )
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    tile
                    Text("Sort by")
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityHidden(true)
                }
                sortPicker.labelsHidden()
            }
        } else {
            HStack(spacing: 12) {
                tile
                sortPicker
            }
        }
    }

    private var sortPicker: some View {
        LibrarySortPicker(sort: $filters.sort)
    }

    private var form: some View {
        Form {
            if !activeFilterItems.isEmpty {
                Section {
                    ActiveFiltersBlock(items: activeFilterItems) {
                        filters = LibraryFilters()
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Group {
                // MARK: Sort & Rating
                Section {
                    sortRow
                    HStack(spacing: 12) {
                        SettingsIconTile(
                            color: Color(red: 0xE0 / 255.0, green: 0xA1 / 255.0, blue: 0x00 / 255.0),
                            systemImage: "shield.fill"
                        )
                        Picker("Rating", selection: $filters.rating) {
                            ForEach(AO3SearchFilters.Rating.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }

                // MARK: Categories
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Categories")
                            .font(.body)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)

                        LazyVGrid(columns: categoryColumns, spacing: 8) {
                            ForEach(AO3SearchFilters.Category.allCases) { category in
                                FilterSymbolChipCard(
                                    title: category.title,
                                    symbol: WorkSymbolTile.category([category.title], dark: isDark),
                                    state: categoryState(category),
                                    dense: false,
                                    sitsOnBackdrop: false
                                ) {
                                    cycle(category)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // MARK: Warnings
                Section {
                    // `Library-Filters` board groups warnings into Overall (2) and Content (4);
                    // VoiceOver still reads AO3's full warning name.
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Warnings")
                            .font(.body)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)

                        warningSubgroupLabel("Overall")
                        LazyVGrid(columns: warningColumns, spacing: 8) {
                            warningCard(.noWarnings, title: "No Warnings Apply")
                            warningCard(.chooseNotTo, title: "Creator Chose Not To Use")
                        }

                        warningSubgroupLabel("Content")
                            .padding(.top, 2)
                        LazyVGrid(columns: warningColumns, spacing: 8) {
                            warningCard(.violence, title: "Graphic Violence")
                            warningCard(.death, title: "Major Character Death")
                            warningCard(.nonCon, title: "Rape/Non-Con")
                            warningCard(.underage, title: "Underage Sex")
                        }
                    }
                    .padding(.vertical, 4)
                }

                // MARK: Tags and creators
                Section {
                    if !userTagNames.isEmpty {
                        facetField(.userTags)
                    }
                    facetField(.fandoms)
                    facetField(.characters)
                    facetField(.relationships)
                    facetField(.additionalTags)
                    facetField(.excludeTags)
                } header: {
                    groupLabel("Tags and creators")
                }

                // MARK: Length and status
                Section {
                    HStack(spacing: 12) {
                        SettingsIconTile(
                            color: Color(red: 0x2F / 255.0, green: 0x8F / 255.0, blue: 0x3A / 255.0),
                            systemImage: "checkmark.circle"
                        )
                        Picker("Completion", selection: $filters.completion) {
                            ForEach(AO3SearchFilters.Completion.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    if !languageOptions.isEmpty {
                        HStack(spacing: 12) {
                            SettingsIconTile(
                                color: Color(red: 0x1E / 255.0, green: 0x63 / 255.0, blue: 0xC8 / 255.0),
                                systemImage: "globe"
                            )
                            Picker("Language", selection: $filters.language) {
                                Text("Any").tag("")
                                ForEach(languageOptions, id: \.self) { Text($0).tag($0) }
                            }
                        }
                    }

                    FilterLengthSection(wordsFrom: $filters.wordsFrom, wordsTo: $filters.wordsTo)
                } header: {
                    groupLabel("Length and status")
                }

                // MARK: Reset row
                Section {
                    Button(role: .destructive) {
                        filters = LibraryFilters()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Reset All Filters")
                                .foregroundStyle(
                                    filters.hasActiveFilters
                                        ? AnyShapeStyle(theme.appTheme.errorColor)
                                        : AnyShapeStyle(.secondaryInk)
                                )
                            Spacer()
                        }
                    }
                    .disabled(!filters.hasActiveFilters)
                }
            }
            .appThemedRows()
        }
        .formStyle(.grouped)
        .appThemedScroll()
    }

    // MARK: - Symbol card helper

    private func warningSubgroupLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.5)
            .foregroundStyle(.secondaryInk)
            .accessibilityAddTraits(.isHeader)
    }

    private func warningCard(_ warning: AO3SearchFilters.Warning, title: String) -> some View {
        let symbol: WorkSymbolTile = switch warning {
        case .noWarnings:
            WorkSymbolTile.warnings(.none, dark: isDark)
        case .chooseNotTo:
            WorkSymbolTile.warnings(.undisclosed, dark: isDark)
        case .violence, .death, .nonCon, .underage:
            WorkSymbolTile.warnings(.present(count: 1), dark: isDark)
        }
        return FilterSymbolChipCard(
            title: title,
            fullTitle: warning.title,
            symbol: symbol,
            state: warningState(warning),
            sitsOnBackdrop: false
        ) {
            cycle(warning)
        }
    }

    // MARK: - Facet option lists

    private func facetField(_ facet: LibraryFilterFacet) -> some View {
        LibraryMultiSelectField(
            title: facet.rawValue,
            selection: filters[keyPath: facet.selection],
            isExcluded: facet == .excludeTags,
            onOpen: { picker.wrappedValue = facet }
        )
    }

    private func options(for facet: LibraryFilterFacet) -> [String] {
        switch facet {
        case .userTags: userTagNames
        case .fandoms: distinct(\.workFandoms)
        case .characters: distinct(\.workCharacters)
        case .relationships: distinct(\.workRelationships)
        case .additionalTags: distinct(\.workFreeforms)
        case .excludeTags: distinct(\.workTags)
        }
    }

    /// Distinct, sorted values of a string-array field across uncovered works.
    private func distinct(_ keyPath: KeyPath<SavedWork, [String]>) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for work in facetWorks {
            for value in work[keyPath: keyPath] where seen.insert(value).inserted {
                result.append(value)
            }
        }
        return result.sorted()
    }

    private var languageOptions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for work in facetWorks where !work.language.isEmpty && seen.insert(work.language).inserted {
            result.append(work.language)
        }
        return result.sorted()
    }

    // MARK: - Selection helpers

    private func warningState(_ warning: AO3SearchFilters.Warning) -> FilterSelectionState {
        if filters.warnings.contains(warning) { return .included }
        if filters.excludedWarnings.contains(warning) { return .excluded }
        return .clear
    }

    private func cycle(_ warning: AO3SearchFilters.Warning) {
        switch warningState(warning).next {
        case .included:
            filters.warnings.insert(warning)
            filters.excludedWarnings.remove(warning)
        case .excluded:
            filters.warnings.remove(warning)
            filters.excludedWarnings.insert(warning)
        case .clear:
            filters.warnings.remove(warning)
            filters.excludedWarnings.remove(warning)
        }
    }

    private func categoryState(_ category: AO3SearchFilters.Category) -> FilterSelectionState {
        if filters.categories.contains(category) { return .included }
        if filters.excludedCategories.contains(category) { return .excluded }
        return .clear
    }

    private func cycle(_ category: AO3SearchFilters.Category) {
        switch categoryState(category).next {
        case .included:
            filters.categories.insert(category)
            filters.excludedCategories.remove(category)
        case .excluded:
            filters.categories.remove(category)
            filters.excludedCategories.insert(category)
        case .clear:
            filters.categories.remove(category)
            filters.excludedCategories.remove(category)
        }
    }

    // MARK: - Active Filter Items

    private var activeFilterItems: [ActiveFilterItem] {
        var items: [ActiveFilterItem] = []

        if filters.sort != .natural {
            items.append(ActiveFilterItem(
                id: "sort",
                label: "Sort: \(filters.sort.title)",
                kind: .facetValue,
                onRemove: { filters.sort = .natural }
            ))
        }

        if filters.rating != .any {
            items.append(ActiveFilterItem(
                id: "rating",
                label: filters.rating.title,
                kind: .facetValue,
                onRemove: { filters.rating = .any }
            ))
        }

        for cat in AO3SearchFilters.Category.allCases {
            if filters.categories.contains(cat) {
                items.append(ActiveFilterItem(
                    id: "cat-\(cat.rawValue)",
                    label: cat.title,
                    kind: .included,
                    onRemove: { filters.categories.remove(cat) }
                ))
            } else if filters.excludedCategories.contains(cat) {
                items.append(ActiveFilterItem(
                    id: "cat-ex-\(cat.rawValue)",
                    label: cat.title,
                    kind: .excluded,
                    onRemove: { filters.excludedCategories.remove(cat) }
                ))
            }
        }

        for warning in AO3SearchFilters.Warning.allCases {
            if filters.warnings.contains(warning) {
                items.append(ActiveFilterItem(
                    id: "warn-\(warning.rawValue)",
                    label: warning.title,
                    kind: .included,
                    onRemove: { filters.warnings.remove(warning) }
                ))
            } else if filters.excludedWarnings.contains(warning) {
                items.append(ActiveFilterItem(
                    id: "warn-ex-\(warning.rawValue)",
                    label: warning.title,
                    kind: .excluded,
                    onRemove: { filters.excludedWarnings.remove(warning) }
                ))
            }
        }

        for tag in filters.userTags.sorted() {
            items.append(ActiveFilterItem(
                id: "user-\(tag)",
                label: tag,
                kind: .included,
                onRemove: { filters.userTags.remove(tag) }
            ))
        }
        for tag in filters.fandoms.sorted() {
            items.append(ActiveFilterItem(
                id: "fandom-\(tag)",
                label: tag,
                kind: .included,
                onRemove: { filters.fandoms.remove(tag) }
            ))
        }
        for tag in filters.characters.sorted() {
            items.append(ActiveFilterItem(
                id: "char-\(tag)",
                label: tag,
                kind: .included,
                onRemove: { filters.characters.remove(tag) }
            ))
        }
        for tag in filters.relationships.sorted() {
            items.append(ActiveFilterItem(
                id: "rel-\(tag)",
                label: tag,
                kind: .included,
                onRemove: { filters.relationships.remove(tag) }
            ))
        }
        for tag in filters.additionalTags.sorted() {
            items.append(ActiveFilterItem(
                id: "add-\(tag)",
                label: tag,
                kind: .included,
                onRemove: { filters.additionalTags.remove(tag) }
            ))
        }
        for tag in filters.excludeTags.sorted() {
            items.append(ActiveFilterItem(
                id: "ex-\(tag)",
                label: tag,
                kind: .excluded,
                onRemove: { filters.excludeTags.remove(tag) }
            ))
        }

        if filters.completion != .any {
            items.append(ActiveFilterItem(
                id: "completion",
                label: filters.completion.title,
                kind: .facetValue,
                onRemove: { filters.completion = .any }
            ))
        }

        if !filters.language.isEmpty {
            items.append(ActiveFilterItem(
                id: "language",
                label: filters.language,
                kind: .facetValue,
                onRemove: { filters.language = "" }
            ))
        }

        if let label = Self.wordRangeActiveLabel(from: filters.wordsFrom, to: filters.wordsTo) {
            items.append(ActiveFilterItem(
                id: "words",
                label: label,
                kind: .facetValue,
                onRemove: {
                    filters.wordsFrom = ""
                    filters.wordsTo = ""
                }
            ))
        }

        return items
    }

    /// Formats the active word-range chip compactly per `Library-Filters` ("10k–150k words").
    static func wordRangeActiveLabel(from: String, to: String) -> String? {
        let wf = from.trimmingCharacters(in: .whitespaces)
        let wt = to.trimmingCharacters(in: .whitespaces)
        guard !wf.isEmpty || !wt.isEmpty else { return nil }
        let compactFrom = compactWordBound(wf)
        let compactTo = compactWordBound(wt)
        if !wf.isEmpty && !wt.isEmpty {
            return "\(compactFrom)–\(compactTo) words"
        } else if !wf.isEmpty {
            return "≥ \(compactFrom) words"
        } else {
            return "≤ \(compactTo) words"
        }
    }

    private static func compactWordBound(_ raw: String) -> String {
        guard let value = FilterTextMatching.bound(raw) else { return raw }
        return value.compactCount.lowercased()
    }
}

struct LibrarySortPicker: View {
    @Binding var sort: LibrarySort

    var body: some View {
        Picker("Sort by", selection: $sort) {
            ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
        }
    }
}

// MARK: - Multi-select facet field

/// A filter row that opens a searchable, multi-select list of the given options
/// (drawn from the library, not AO3). Cross-platform: the picker is a sheet on
/// every platform. Shows "Add" when empty, or selected tag pills inline (`Library-Filters` board).
private struct LibraryMultiSelectField: View {
    let title: String
    let selection: Set<String>
    let isExcluded: Bool
    let onOpen: () -> Void
    @Environment(ThemeManager.self) private var theme

    private var sortedSelection: [String] {
        selection.sorted()
    }

    private var pillForeground: Color {
        isExcluded ? theme.appTheme.excludeColor : theme.appTheme.includeColor
    }

    private var pillBackground: Color {
        isExcluded
            ? theme.appTheme.excludeColor.opacity(0.08)
            : theme.appTheme.includeColor.opacity(0.12)
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if selection.isEmpty {
                        Text("Add")
                            .foregroundStyle(.secondaryInk)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                if !sortedSelection.isEmpty {
                    FlowLayout(spacing: 6, rowSpacing: 6) {
                        ForEach(sortedSelection, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Image(systemName: isExcluded ? "minus" : "checkmark")
                                    .font(.caption2.weight(.bold))
                                Text(tag)
                                    .font(.footnote.weight(.semibold))
                                    .strikethrough(isExcluded, color: pillForeground)
                            }
                            .foregroundStyle(pillForeground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(pillBackground, in: Capsule())
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            sortedSelection.isEmpty
                ? "\(title), Add"
                : "\(title), \(sortedSelection.joined(separator: ", "))"
        )
        .accessibilityHint("Opens \(title) filter options")
    }
}

private struct LibraryOptionPicker: View {
    let title: String
    let availableOptions: () -> [String]
    @Binding var selection: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private func filtered(_ options: [String]) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return options }
        let normalizedQuery = WorkSearchIndex.normalize(trimmed)
        return options.filter { WorkSearchIndex.normalize($0).contains(normalizedQuery) }
    }

    var body: some View {
        let options = availableOptions()
        NavigationStack {
            List {
                let matches = filtered(options)
                if options.isEmpty {
                    Text("Your Library has no \(title.lowercased()) yet.")
                        .foregroundStyle(.secondaryInk)
                } else if matches.isEmpty {
                    Text("None of your options match “\(query)”.")
                        .foregroundStyle(.secondaryInk)
                } else {
                    ForEach(matches, id: \.self) { value in
                        Button {
                            if selection.contains(value) {
                                selection.remove(value)
                            } else {
                                selection.insert(value)
                            }
                        } label: {
                            HStack {
                                Text(value).foregroundStyle(.primary)
                                Spacer()
                                if selection.contains(value) {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .appThemedRows()
                }
            }
            .appThemedScroll()
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .searchable(text: $query, prompt: "Filter \(title)")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark")
                        }
                        .sheetConfirmStyle()
                        .accessibilityLabel("Done")
                    }
                }
        }
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}
