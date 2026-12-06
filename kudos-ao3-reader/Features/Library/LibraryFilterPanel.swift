import SwiftUI

enum LibraryFilterFacet: String, Identifiable, Sendable {
    case userTags = "Your Tags"
    case authors = "Authors"
    case fandoms = "Fandoms"
    case characters = "Characters"
    case relationships = "Relationships"
    case additionalTags = "Additional Tags"
    case excludeTags = "Exclude Tags"

    var id: Self { self }

    var selection: WritableKeyPath<LibraryFilters, Set<String>> {
        switch self {
        case .userTags: \.userTags
        case .authors: \.authors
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

private struct PruneCoveredLibraryFacets: ViewModifier {
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @Binding var filters: LibraryFilters
    let works: () -> [SavedWork]

    func body(content: Content) -> some View {
        content
            .onChange(of: gate.revealGeneration) { _, _ in prune(includingRevealed: false) }
            .onChange(of: hideMature) { _, enabled in
                if enabled { prune(includingRevealed: true) }
            }
    }

    private func prune(includingRevealed: Bool) {
        guard hideMature, filters.hasWorkFacets else { return }
        // A page may observe a relock after another screen has already
        // revealed a work. Prune against what was public at the lock.
        let uncovered = gate.worksExposingMetadata(
            in: works(), enabled: hideMature, includingRevealed: includingRevealed
        )
        filters = filters.keepingWorkFacets(from: uncovered)
    }
}

extension View {
    /// Mounted on the presenting page so a relock also clears selections
    /// while its Filters panel is closed.
    func pruneCoveredLibraryFacets(
        _ filters: Binding<LibraryFilters>, works: @escaping () -> [SavedWork]
    ) -> some View {
        modifier(PruneCoveredLibraryFacets(filters: filters, works: works))
    }
}

extension Binding where Value == LibraryFilters {
    func keepingUncoveredWorkFacets(in works: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> Self {
        // A presentation can outlive the host's last body pass. Always read
        // current privacy when reusing a binding in its nested picker.
        Binding(
            get: { wrappedValue.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature) },
            set: { wrappedValue = $0.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature) }
        )
    }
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
    /// The page population before filtering, including any Blur placeholders.
    let works: [SavedWork]
    /// The user's own tag names, for the "Your Tags" facet.
    let userTagNames: [String]
    @State private var presentedFacet: LibraryFilterFacet?
    /// Seeded at the width `categoryColumnCount` treats as three columns, then replaced by the grid's own width.
    @State private var categoryGridWidth: CGFloat = 358
    @State private var categoryLabelWidth: CGFloat = 38

    private var picker: Binding<LibraryFilterFacet?> { hostedPicker?.facet ?? $presentedFacet }

    private var isDark: Bool {
        theme.appTheme == .dark || theme.appTheme == .oled
    }

    private var facetWorks: [SavedWork] {
        gate.worksExposingMetadata(in: works, enabled: hideMature)
    }

    var body: some View {
        let selection = filters.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature)
        let matchingCount = selection.matchingPopulation(in: works, gate: gate, hideMature: hideMature)
            .count(where: selection.matches)
        let bookLeadingInset: CGFloat = (inInspector && duoLayout.isVerticalFoldActive)
            ? DuoLayoutSignal.bookFoldInset
            : 0
        NavigationStack {
            form(selection: selection)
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

    private var categoryColumnCountForGrid: Int {
        Self.categoryColumnCount(
            gridWidth: categoryGridWidth,
            labelWidth: categoryLabelWidth,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    private var categoryColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: Self.gridSpacing),
            count: categoryColumnCountForGrid
        )
    }

    /// A dense card's fixed parts (padding, 22 pt symbol, indicator, spacing) around a one-word label.
    private static let denseCardChrome: CGFloat = 68
    private static let gridSpacing: CGFloat = 8

    /// Three columns when each card fits; one column at accessibility sizes, where a three-across
    /// card clips the one-word label.
    static func categoryColumnCount(
        gridWidth: CGFloat, labelWidth: CGFloat, accessibilitySize: Bool
    ) -> Int {
        if accessibilitySize { return 1 }
        return categoryColumnCount(gridWidth: gridWidth, labelWidth: labelWidth)
    }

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

    private var ratingOptions: [AO3SearchFilters.Rating] {
        LibraryFilters.offeredRatings(in: facetWorks)
    }

    private func ratingRow(selection: LibraryFilters) -> some View {
        let summary = LibraryFilters.ratingSummary(selection.ratings)
        return HStack(spacing: 12) {
            SettingsIconTile(
                color: Color(red: 0xE0 / 255.0, green: 0xA1 / 255.0, blue: 0x00 / 255.0),
                systemImage: "shield.fill"
            )
            NavigationLink {
                LibraryRatingOptions(
                    availableRatings: { ratingOptions },
                    selection: $filters.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature).ratings
                )
            } label: {
                HStack {
                    Text("Rating")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(summary)
                        .foregroundStyle(theme.accentInk)
                        .multilineTextAlignment(.trailing)
                }
            }
            .accessibilityLabel("Rating, \(summary)")
            .accessibilityHint("Opens rating filter options")
        }
    }

    /// Width of the widest one-word category title in the chip's font, so `categoryColumnCount` can decide.
    private var categoryLabelMeasure: some View {
        ZStack {
            ForEach(AO3SearchFilters.Category.allCases) { category in
                Text(category.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize()
                    .hidden()
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: CategoryLabelWidthKey.self, value: proxy.size.width)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func form(selection: LibraryFilters) -> some View {
        let items = activeFilterItems(for: selection)
        return Form {
            if !items.isEmpty {
                Section {
                    ActiveFiltersBlock(items: items) {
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
                    ratingRow(selection: selection)
                }

                Section {
                    facetField(.authors, filters: selection)
                } header: {
                    groupLabel("Authors")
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
                                    dense: categoryColumnCountForGrid == 3,
                                    sitsOnBackdrop: false
                                ) {
                                    cycle(category)
                                }
                            }
                        }
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: CategoryGridWidthKey.self, value: proxy.size.width)
                            }
                        }
                        .overlay { categoryLabelMeasure }
                    }
                    .padding(.vertical, 4)
                    .onPreferenceChange(CategoryGridWidthKey.self) { width in
                        if width > 0 { categoryGridWidth = width }
                    }
                    .onPreferenceChange(CategoryLabelWidthKey.self) { width in
                        if width > 0 { categoryLabelWidth = width }
                    }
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
                        facetField(.userTags, filters: selection)
                    }
                    facetField(.fandoms, filters: selection)
                    facetField(.characters, filters: selection)
                    facetField(.relationships, filters: selection)
                    facetField(.additionalTags, filters: selection)
                    facetField(.excludeTags, filters: selection)
                } header: {
                    groupLabel("Tags and creators")
                }

                lengthAndStatusSection(selection: selection)

                resetSection(isActive: selection.hasActiveFilters)
            }
            .appThemedRows()
        }
        .formStyle(.grouped)
        .appThemedScroll()
    }

    private func resetSection(isActive: Bool) -> some View {
        Section {
            Button(role: .destructive) {
                filters = LibraryFilters()
            } label: {
                HStack {
                    Spacer()
                    Text("Reset All Filters")
                        .foregroundStyle(
                            isActive
                                ? AnyShapeStyle(theme.appTheme.errorColor)
                                : AnyShapeStyle(.secondaryInk)
                        )
                    Spacer()
                }
            }
            .disabled(!isActive)
        }
    }

    private func lengthAndStatusSection(selection: LibraryFilters) -> some View {
        let languages = languageOptions
        return Section {
            HStack(spacing: 12) {
                SettingsIconTile(
                    color: Color(red: 0x2F / 255.0, green: 0x8F / 255.0, blue: 0x3A / 255.0),
                    systemImage: "checkmark.circle"
                )
                Picker("Completion", selection: $filters.completion) {
                    ForEach(AO3SearchFilters.Completion.allCases) { Text($0.title).tag($0) }
                }
            }
            if !languages.isEmpty {
                HStack(spacing: 12) {
                    SettingsIconTile(
                        color: Color(red: 0x1E / 255.0, green: 0x63 / 255.0, blue: 0xC8 / 255.0),
                        systemImage: "globe"
                    )
                    Picker("Language", selection: Binding(
                        get: { selection.language },
                        set: { language in
                            if language.isEmpty || languageOptions.contains(language) { filters.language = language }
                        }
                    )) {
                        Text("Any").tag("")
                        ForEach(languages, id: \.self) { Text($0).tag($0) }
                    }
                }
            }

            FilterLengthSection(wordsFrom: $filters.wordsFrom, wordsTo: $filters.wordsTo)
        } header: {
            groupLabel("Length and status")
        }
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

    private func facetField(_ facet: LibraryFilterFacet, filters: LibraryFilters) -> some View {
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
        case .authors: LibraryFilters.authorNames(in: facetWorks)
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

    private func activeFilterItems(for selection: LibraryFilters) -> [ActiveFilterItem] {
        var items: [ActiveFilterItem] = []

        if selection.sort != .natural {
            items.append(ActiveFilterItem(
                id: "sort",
                label: "Sort: \(selection.sort.title)",
                kind: .facetValue,
                onRemove: { filters.sort = .natural }
            ))
        }

        for rating in AO3SearchFilters.Rating.allCases where selection.ratings.contains(rating) {
            items.append(ActiveFilterItem(
                id: "rating-\(rating.rawValue)",
                label: rating.title,
                kind: .facetValue,
                onRemove: { filters.ratings.remove(rating) }
            ))
        }

        for cat in AO3SearchFilters.Category.allCases {
            if selection.categories.contains(cat) {
                items.append(ActiveFilterItem(
                    id: "cat-\(cat.rawValue)",
                    label: cat.title,
                    kind: .included,
                    onRemove: { filters.categories.remove(cat) }
                ))
            } else if selection.excludedCategories.contains(cat) {
                items.append(ActiveFilterItem(
                    id: "cat-ex-\(cat.rawValue)",
                    label: cat.title,
                    kind: .excluded,
                    onRemove: { filters.excludedCategories.remove(cat) }
                ))
            }
        }

        for warning in AO3SearchFilters.Warning.allCases {
            if selection.warnings.contains(warning) {
                items.append(ActiveFilterItem(
                    id: "warn-\(warning.rawValue)",
                    label: warning.title,
                    kind: .included,
                    onRemove: { filters.warnings.remove(warning) }
                ))
            } else if selection.excludedWarnings.contains(warning) {
                items.append(ActiveFilterItem(
                    id: "warn-ex-\(warning.rawValue)",
                    label: warning.title,
                    kind: .excluded,
                    onRemove: { filters.excludedWarnings.remove(warning) }
                ))
            }
        }

        let tagFacets: [(LibraryFilterFacet, String)] = [
            (.userTags, "user"), (.authors, "author"), (.fandoms, "fandom"), (.characters, "char"),
            (.relationships, "rel"), (.additionalTags, "add"), (.excludeTags, "ex")
        ]
        for (facet, prefix) in tagFacets {
            for tag in selection[keyPath: facet.selection].sorted() {
                items.append(ActiveFilterItem(
                    id: "\(prefix)-\(tag)",
                    label: tag,
                    kind: facet == .excludeTags ? .excluded : .included,
                    onRemove: { filters[keyPath: facet.selection].remove(tag) }
                ))
            }
        }

        if selection.completion != .any {
            items.append(ActiveFilterItem(
                id: "completion",
                label: selection.completion.title,
                kind: .facetValue,
                onRemove: { filters.completion = .any }
            ))
        }

        if !selection.language.isEmpty {
            items.append(ActiveFilterItem(
                id: "language",
                label: selection.language,
                kind: .facetValue,
                onRemove: { filters.language = "" }
            ))
        }

        if let label = Self.wordRangeActiveLabel(from: selection.wordsFrom, to: selection.wordsTo) {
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
        .accessibilityAddTraits(.isButton)
        // children: .ignore replaces the button, so Activate would do nothing.
        .accessibilityAction { onOpen() }
        .accessibilityLabel(
            sortedSelection.isEmpty
                ? "\(title), Add"
                : "\(title), \(sortedSelection.joined(separator: ", "))"
        )
        .accessibilityHint("Opens \(title) filter options")
    }
}

private struct CategoryGridWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CategoryLabelWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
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
        let selected = selection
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
                            guard availableOptions().contains(value) else { return }
                            if selection.contains(value) {
                                selection.remove(value)
                            } else {
                                selection.insert(value)
                            }
                        } label: {
                            HStack {
                                Text(value).foregroundStyle(.primary)
                                Spacer()
                                if selected.contains(value) {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(value) ? .isSelected : [])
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

private struct LibraryRatingOptions: View {
    let availableRatings: () -> [AO3SearchFilters.Rating]
    @Binding var selection: Set<AO3SearchFilters.Rating>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let options = availableRatings()
        List {
            Section {
                if options.isEmpty {
                    Text("No ratings in your Library")
                        .foregroundStyle(.secondaryInk)
                }
                ForEach(options) { rating in
                    Toggle(rating.title, isOn: isSelected(rating))
                        .accentFill()
                }
            }
            .appThemedRows()
        }
        .appThemedScroll()
        .navigationTitle("Rating")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
    }

    private func isSelected(_ rating: AO3SearchFilters.Rating) -> Binding<Bool> {
        Binding(
            get: { availableRatings().contains(rating) && selection.contains(rating) },
            set: { isOn in
                guard availableRatings().contains(rating) else { return }
                if isOn {
                    selection.insert(rating)
                } else {
                    selection.remove(rating)
                }
            }
        )
    }
}
