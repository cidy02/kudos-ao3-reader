import SwiftUI

extension ReaderTheme {
    var subjectPanelFill: Color { appElevatedBackground ?? glassFill(0.09) }

    /// The large-text picker's selected tile sits on the card token.
    func accessibleSegmentFill(accentInk: Color) -> Color? {
        appElevatedBackground.map { accentInk.legible(on: $0, minimum: 3) }
    }
}

// The form-and-settings family — the parts every filter, picker, editor and
// settings screen in the spec is built from. Roughly fifty artboards
// (1ao–1au, 1av–1ax, 1bk–1bm, 1bn–1bs, 1bt–1by, 1bz–1ch) draw almost nothing
// else, and `Scripts/redesign-spec-inventory.py` ranks their two row shapes
// third and fifth by artboard spread: 300 uses of one across 26 artboards, 127
// of the other across 24.
//
// The two rows differ in exactly one thing, and it is worth stating because it
// is the rule for choosing between them:
//
//   .value   — the label flexes and the value trails it, right-aligned, with an
//              optional chevron. Reading order is "this setting → its state".
//   .control — the label hugs and the *control* flexes. The control is the row;
//              the label just names it.
//
// The spec gives them different padding (12×14 against 11×14) and different
// gaps (10 against 12) for that reason: a trailing value wants air between it
// and the chevron, a stretched control wants air between it and the label.

/// The panel a group of rows sits on — shape #13, 35 artboards, and the
/// same ground `SubjectStatStrip` already draws on. One definition so a form
/// card and a figure strip on the same screen cannot end up half a point apart.
///
/// `isFilled` is off for spec 1a's grouped facts card, which is an outline over
/// the page wash rather than a panel on it: that card sits inside the work's own
/// colour and a fill would mute it.
struct SubjectPanelBackground: ViewModifier {
    var cornerRadius: CGFloat = SubjectMetrics.cornerRadius
    var isFilled: Bool = true
    var showsHairline: Bool = true

    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let theme = themeManager.appTheme
        let fill = theme.subjectPanelFill
        return content
            .background(shape.fill(isFilled ? fill : Color.clear))
            .overlay(shape.strokeBorder(showsHairline ? theme.glassStroke(0.13) : Color.clear, lineWidth: 0.5))
    }
}

extension View {
    /// Rounded panel for a group of form rows or a figure strip.
    func subjectPanel(
        cornerRadius: CGFloat = SubjectMetrics.cornerRadius, isFilled: Bool = true, showsHairline: Bool = true
    ) -> some View {
        modifier(SubjectPanelBackground(cornerRadius: cornerRadius, isFilled: isFilled, showsHairline: showsHairline))
    }
}

/// A `List` row drawn as one segment of a `subjectPanel` card.
///
/// For lists whose rows must stay real `List` rows — `.onMove` only reorders
/// those — so the card cannot be one `VStack` with `.subjectPanel()` on it.
/// The first row rounds the card's top corners, the last its bottom, and every
/// row but the last draws the panel's inset hairline under itself, so a column
/// of these reads as the single card 1br draws. Without it the reorder screens
/// drew their rows as a full-bleed opaque band, edge to edge, under a header
/// block that sat on the wash with a gutter.
///
/// ponytail: fill and hairlines only — `subjectPanel`'s 0.5pt outer stroke is
/// not drawn, because stroking each segment would put a full-width line
/// between every pair of rows. Draw an open-edged stroke if the edge is missed.
struct SubjectPanelSegmentRow: ViewModifier {
    var isFirst: Bool
    var isLast: Bool
    var gutter: CGFloat
    /// Off for a `SubjectFormRow`, which carries its own 14pt row padding — and
    /// then the trailing inset is the card's edge, not room for a drag handle.
    var padsContent: Bool = true
    var cornerRadius: CGFloat = SubjectMetrics.cornerRadius
    var fill: Color? = nil

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.subjectScreenRole) private var screenRole

    func body(content: Content) -> some View {
        let theme = themeManager.appTheme
        let top: CGFloat = isFirst ? cornerRadius : 0
        let bottom: CGFloat = isLast ? cornerRadius : 0
        let contentInset: CGFloat = padsContent ? 14 : 0
        let verticalInset: CGFloat = padsContent ? 11 : 0
        // With padded content the trailing inset is wider than the card's own
        // edge so the system's drag handle sits inside the card, not on its rim.
        let trailing: CGFloat = padsContent ? gutter + 8 : gutter
        let rowFill = Self.resolvedFill(fill, theme: theme, role: screenRole)
        return content
            .padding(.leading, contentInset)
            .padding(.vertical, verticalInset)
            .swipeLiftRow(
                insets: EdgeInsets(top: 0, leading: gutter, bottom: 0, trailing: trailing),
                radius: cornerRadius, gutter: gutter
            ) { hidden in
                // The rows beside a swiped one round towards it, as it leaves the panel.
                let top = hidden.contains(.top) ? cornerRadius : top
                let bottom = hidden.contains(.bottom) ? cornerRadius : bottom
                UnevenRoundedRectangle(
                    topLeadingRadius: top,
                    bottomLeadingRadius: bottom,
                    bottomTrailingRadius: bottom,
                    topTrailingRadius: top,
                    style: .continuous
                )
                .fill(rowFill)
                .overlay(alignment: .bottom) {
                    if !isLast { SubjectRowSeparator().hidesWhileSwiped(.bottom) }
                }
                .padding(.horizontal, gutter)
            }
            .listRowSeparator(.hidden)
    }

    static func resolvedFill(_ fill: Color?, theme: ReaderTheme, role: SubjectScreenRole) -> Color {
        fill ?? (role == .grouped ? theme.cardSurface : theme.subjectPanelFill)
    }
}

/// A row of a `SubjectPanelSegmentRow` column with the key its `ForEach` must
/// use. `List` keeps a cell's `listRowBackground` across `.onMove`, so keying
/// on the element alone left a row that stopped being first or last with its
/// old rounded corners — measured on the simulator after one drag. Folding the
/// edge position into the key rebuilds just the rows whose edge changed.
struct PanelSegment<Element> {
    let offset: Int
    let element: Element
    let key: String

    static func keyed<ID: Hashable>(_ elements: [Element], id: KeyPath<Element, ID>) -> [PanelSegment] {
        let last = elements.count - 1
        return elements.enumerated().map { offset, element in
            PanelSegment(
                offset: offset,
                element: element,
                key: "\(element[keyPath: id])|\(offset == 0)|\(offset == last)"
            )
        }
    }
}

extension View {
    /// One segment of a panel card, for a `List` row that has to stay a row.
    /// A `SubjectFormRow` as segment `index` of a `count`-row card — the
    /// shape every multi-link card needs so each link gets its own `List` row.
    func panelSegment(_ index: Int, of count: Int, gutter: CGFloat, fill: Color? = nil) -> some View {
        subjectPanelSegmentRow(
            isFirst: index == 0, isLast: index == count - 1, gutter: gutter, padsContent: false, fill: fill
        )
    }

    func subjectPanelSegmentRow(
        isFirst: Bool,
        isLast: Bool,
        gutter: CGFloat,
        padsContent: Bool = true,
        fill: Color? = nil
    ) -> some View {
        modifier(SubjectPanelSegmentRow(
            isFirst: isFirst, isLast: isLast, gutter: gutter, padsContent: padsContent, fill: fill
        ))
    }
}

/// The hairline between two rows in a panel.
///
/// Drawn by the row below it rather than placed between rows by the container.
/// A container that interleaves separators has to take its children as a list
/// it can index, which in SwiftUI means either `_VariadicView` or giving up the
/// ViewBuilder — and the row already knows whether something precedes it,
/// because its caller does. `inset` is the spec's own: 14pt on a filled panel so
/// the line starts under the label, 0 on an outlined card where it reads as a
/// division of the card itself.
struct SubjectRowSeparator: View {
    var inset: CGFloat = 14

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        Rectangle()
            .fill(themeManager.appTheme.glassStroke(0.09))
            .frame(height: 0.5)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// One row of a settings, filter or editor panel.
///
/// Both arrangements take a tap action or none. A row with no action and no
/// chevron is a statement — "Conversion · Up to date" — and must not look
/// tappable, so the chevron is a separate flag rather than something inferred
/// from the presence of an action.
struct SubjectFormRow<Trailing: View>: View {
    /// Which of the spec's two arrangements this row takes.
    enum Arrangement {
        /// Label flexes, trailing content sits at the right edge (padding 12×14,
        /// gap 10). The common settings row.
        case value
        /// Label hugs, trailing content takes the remaining width (padding
        /// 11×14, gap 12). For a row whose control *is* the row.
        case control

        var horizontalGap: CGFloat {
            switch self {
            case .value: 10
            case .control: 12
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .value: 12
            case .control: 11
            }
        }
    }

    let label: String
    var arrangement: Arrangement = .value
    /// The spec's disclosure chevron. Independent of `action`: a row can act
    /// without pushing (a toggle) and can push without a chevron never happens,
    /// but a row can very well state a fact and do nothing at all.
    var showsDisclosure: Bool = false
    /// Dims the label and trailing content without removing the row — a filter
    /// that cannot apply to the current scope still belongs in the list, saying
    /// so, rather than vanishing and changing the shape of the panel.
    var isDisabled: Bool = false
    /// Colours the label with the system's destructive red — "Remove AO3
    /// session", "Sign out", "Delete work". A flag on the row rather than a
    /// `.foregroundStyle(.red)` at the call site, because the label sets its own
    /// colour internally and would win: a caller tinting the row from outside
    /// gets a red chevron and a black label, which is worse than no red at all.
    var isDestructive: Bool = false
    /// The spec's accent asterisk after a field AO3 will not post without
    /// (1bo/1bs Title, Archive warnings, Fandoms; 1br Title). VoiceOver reads
    /// "required" rather than the glyph.
    var isRequired: Bool = false
    var action: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing

    /// The spec's 15pt, scaled with Dynamic Type: at a fixed size every form in
    /// the app stayed small at AX sizes while its section headers grew around it.
    @ScaledMetric(relativeTo: .body) private var labelSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var chevronSize: CGFloat = 12
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let action {
            Button(action: action) {
                rowContent
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
        } else {
            rowContent
        }
    }

    private var rowContent: some View {
        HStack(spacing: arrangement.horizontalGap) {
            let labelText = (isRequired ? Text("\(label) \(Text("∗").foregroundStyle(.tint))") : Text(label))
                .font(.system(size: labelSize))
                .foregroundStyle(isDestructive ? Color.red : .primary)
                .accessibilityLabel(isRequired ? "\(label), required" : label)

            if arrangement == .control {
                // `.control`'s trailing content "takes the remaining width", as
                // the arrangement promises. A hidden-label `Toggle`, a menu
                // `Picker` or a `Menu` label is intrinsically sized, so with the
                // label hugging too the whole row hugged, and a panel CENTRED it
                // (New collection's toggles) or shrank to fit (New queue's
                // Offline card). Wrapped so a multi-view `trailing` is framed as
                // one group, with the gap the outer stack gave it. The label takes
                // its natural width first and wraps only when the control leaves
                // no room — pinned to one line it ran off the panel at AX sizes.
                if dynamicTypeSize.isAccessibilitySize, !label.isEmpty {
                    // The control under its label, as a value is (below): beside it a picker
                    // was cut to "Defa…", a title field to "The Wei…", and the chapter
                    // counts ran off the panel. A switch goes under its label too, as
                    // AO3 Preferences already draws it.
                    VStack(alignment: .leading, spacing: 6) {
                        labelText
                        HStack(spacing: arrangement.horizontalGap) {
                            trailing()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    labelText
                        .layoutPriority(1)
                    HStack(spacing: arrangement.horizontalGap) {
                        trailing()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else if dynamicTypeSize.isAccessibilitySize {
                // The value under its label, as iOS Settings does at these sizes:
                // side by side, "Appearance" left "Dark" as "D…", and a picker or
                // text field was squeezed to a column one character wide.
                VStack(alignment: .leading, spacing: 2) {
                    labelText
                    trailing()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Spec: the label keeps its natural width and the value takes
                // the rest (`flex:none` / `flex:1;min-width:0`). Two flexible
                // children split the line in half instead, which cut "8 matched,
                // 4 unmatched" short beside a one-word label. A long label (a
                // user's title) still wraps rather than running off the panel.
                // The spacer keeps a row with no value (`EmptyView`, a link row)
                // full width, chevron at the edge.
                labelText
                    .layoutPriority(2)
                Spacer(minLength: 0)
                trailing()
                    .layoutPriority(1)
            }

            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.system(size: chevronSize, weight: .semibold))
                    .foregroundStyle(Color.secondary.opacity(0.7))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, arrangement.verticalPadding)
        .opacity(isDisabled ? 0.45 : 1)
        .contentShape(Rectangle())
    }
}

extension SubjectFormRow where Trailing == SubjectFormValue {
    /// The overwhelmingly common row: a label and the value it currently holds.
    init(
        label: String,
        value: String,
        arrangement: Arrangement = .value,
        showsDisclosure: Bool = false,
        isDisabled: Bool = false,
        isDestructive: Bool = false,
        isRequired: Bool = false,
        isMonospaced: Bool = false,
        // A trailing closure binds here: `{ EmptyView() }` made two pushing rows
        // no-op Buttons that swallowed the tap before their navigation link.
        action: (() -> Void)? = nil
    ) {
        self.init(
            label: label,
            arrangement: arrangement,
            showsDisclosure: showsDisclosure,
            isDisabled: isDisabled,
            isDestructive: isDestructive,
            isRequired: isRequired,
            action: action,
            trailing: { SubjectFormValue(text: value, isMonospaced: isMonospaced) }
        )
    }
}

/// A row's trailing value. `isMonospaced` is the spec's `500 11px ui-monospace`
/// (shape #32, 21 artboards) — reserved for figures the reader compares down a
/// column, dates and counts, where proportional digits make a ragged edge.
struct SubjectFormValue: View {
    let text: String
    var isMonospaced: Bool = false

    @ScaledMetric(relativeTo: .body) private var valueSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var monospacedSize: CGFloat = 11
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(text)
            .font(valueFont)
            .foregroundStyle(.secondaryInk)
            // At the accessibility sizes the value has the row to itself, under its label
            // (see `SubjectFormRow`), and one line still cut it: "Blur mature wo…".
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .truncationMode(.tail)
    }

    private var valueFont: Font {
        if isMonospaced {
            return .system(size: monospacedSize, weight: .medium, design: .monospaced)
        }
        return .system(size: valueSize)
    }
}

/// The selected background of a row of pills slides to the pill just chosen, in every custom pill row
/// (UI consensus, AGREED 5). The row owns the namespace; each pill draws its selected fill with
/// `pillGlideSelection`, over a resting fill it keeps in both states:
///
///     HStack { ForEach(options) { option in
///         Text(…)
///             .pillGlideSelection(isSelected: option == selection) { shape.fill(tint) }
///             .background { restingFill }
///     } }
///     .pillGlideRow(selection: selection)
///
/// Outside a `pillGlideRow` the fill is simply there, as under Reduce Motion.
///
/// While it slides, the highlight must lie over every resting fill and under every label, but each
/// pill holds both. So every pill draws the part of the one moving highlight that is inside its own
/// bounds, between its fill and its label, and the row draws the part that is between pills. All of
/// them follow the selected pill's frame. At rest the selected pill just draws its fill.
extension EnvironmentValues {
    @Entry var pillGlideNamespace: Namespace.ID? = nil
    /// Counts the row's slides. Animated, so it is between two whole numbers exactly while one runs.
    @Entry var pillGlideSlide: Double = 0
}

extension View {
    func pillGlideRow(selection: some Equatable) -> some View {
        modifier(PillGlideRow(selection: selection))
    }

    func pillGlideSelection<Fill: View>(
        isSelected: Bool, @ViewBuilder fill: () -> Fill
    ) -> some View {
        modifier(PillGlideSelection(isSelected: isSelected, fill: fill()))
    }
}

private struct PillGlideRow<Selection: Equatable>: ViewModifier {
    let selection: Selection
    @Namespace private var namespace
    @State private var slide: Double = 0
    @State private var selectedPill: UUID?

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(PillGlidePills.self) { pills in
                PillGlideGaps(pills: pills, namespace: namespace, slide: slide)
            }
            .onPreferenceChange(PillGlideSelectedPill.self) { pill in
                // From or to no selection there is nothing to slide between.
                if selectedPill != nil, pill != nil, pill != selectedPill { slide += 1 }
                selectedPill = pill
            }
            .environment(\.pillGlideSlide, slide)
            .environment(\.pillGlideNamespace, namespace)
            .motion(.pillGlide, value: selection)
            .motion(.pillGlide, value: slide)
    }
}

private let pillGlideID = "PillGlideSelection"

private struct PillGlideSelection<Fill: View>: ViewModifier {
    @Environment(\.pillGlideNamespace) private var namespace
    @Environment(\.pillGlideSlide) private var slide
    @State private var pill = UUID()
    let isSelected: Bool
    let fill: Fill

    func body(content: Content) -> some View {
        content.background {
            if let namespace {
                ZStack {
                    Color.clear
                        .matchedGeometryEffect(id: pillGlideID, in: namespace, isSource: isSelected)
                    fill
                        .modifier(PillGlideVisibility(slide: slide, isShown: { !$0 && isSelected }))
                    Color.clear
                        .overlay {
                            fill.matchedGeometryEffect(id: pillGlideID, in: namespace, isSource: false)
                        }
                        .clipped()
                        .modifier(PillGlideVisibility(slide: slide, isShown: { $0 }))
                    // The pill's own bounds. Not the ZStack's: its first child takes the selected
                    // pill's size, which beside a narrower pill would mask the gaps around it.
                    Color.clear
                        .anchorPreference(key: PillGlidePills.self, value: .bounds) {
                            PillGlidePills.Value(bounds: [$0], fill: isSelected ? AnyView(fill) : nil)
                        }
                }
                .preference(key: PillGlideSelectedPill.self, value: isSelected ? pill : nil)
            } else if isSelected {
                fill
            }
        }
    }
}

/// The moving highlight where it crosses the space between pills. Never drawn over a pill: that
/// would cover its label.
private struct PillGlideGaps: View {
    let pills: PillGlidePills.Value
    let namespace: Namespace.ID
    let slide: Double

    var body: some View {
        GeometryReader { proxy in
            if let fill = pills.fill {
                Color.clear
                    .overlay {
                        fill.matchedGeometryEffect(id: pillGlideID, in: namespace, isSource: false)
                    }
                    .mask {
                        ZStack {
                            Rectangle()
                            ForEach(pills.bounds.indices, id: \.self) { index in
                                let frame = proxy[pills.bounds[index]]
                                Rectangle()
                                    .frame(width: frame.width, height: frame.height)
                                    .position(x: frame.midX, y: frame.midY)
                                    .blendMode(.destinationOut)
                            }
                        }
                        .compositingGroup()
                    }
            }
        }
        .modifier(PillGlideVisibility(slide: slide, isShown: { $0 }))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shows its content only while a slide runs, or only at rest. Switches at once, never fading.
private struct PillGlideVisibility: ViewModifier, Animatable {
    var slide: Double
    let isShown: (_ isSliding: Bool) -> Bool

    var animatableData: Double {
        get { slide }
        set { slide = newValue }
    }

    func body(content: Content) -> some View {
        let opacity: Double = isShown(slide != slide.rounded()) ? 1 : 0
        content.animation(nil) { $0.opacity(opacity) }
    }
}

private struct PillGlideSelectedPill: PreferenceKey {
    static let defaultValue: UUID? = nil

    static func reduce(value: inout UUID?, nextValue: () -> UUID?) {
        value = value ?? nextValue()
    }
}

private struct PillGlidePills: PreferenceKey {
    struct Value {
        var bounds: [Anchor<CGRect>] = []
        /// The selected pill's.
        var fill: AnyView?
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.bounds += next.bounds
        value.fill = value.fill ?? next.fill
    }
}

/// The inline segmented control a `.control` row carries — spec 1ao's
/// Ascending / Descending, and the same shape wherever a form offers two or
/// three mutually exclusive words.
///
/// The system segmented control (its drag-to-select and Liquid Glass), as
/// Insights and Writing use since T-580 (owner audit #5, 2026-11-30). At
/// accessibility text sizes the system one clips its labels (`WorkDetailView`'s
/// notes), so there the options stack, one per row, at full Dynamic Type. They stack too when
/// the titles don't fit the row: the system control cut "Gift exchange" beside its label.
struct SubjectSegmentedControl<Value: Hashable>: View {
    let options: [Value]
    let title: (Value) -> String
    @Binding var selection: Value

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stack
        } else {
            ViewThatFits(in: .horizontal) {
                Picker(selection: $selection) {
                    ForEach(options, id: \.self) { option in
                        Text(title(option)).tag(option)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                stack
            }
        }
    }

    private var stack: some View {
        VStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                segment(for: option)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                .fill(themeManager.appTheme.glassFill(0.09))
        )
        .pillGlideRow(selection: selection)
    }

    private func segment(for option: Value) -> some View {
        let isSelected: Bool = option == selection
        return Button {
            withMotion(.pillGlide, reduceMotion: reduceMotion) {
                selection = option
            }
        } label: {
            Text(title(option))
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.secondaryInk))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .pillGlideSelection(isSelected: isSelected) {
                    Capsule().fill(themeManager.appTheme.glassFill(0.16))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
