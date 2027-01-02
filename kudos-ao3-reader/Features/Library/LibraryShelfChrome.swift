import SwiftData
import SwiftUI

/// The shelf's own glyph. The colour is identity, the same way a queue's colour
/// is, and never the colour of a control.
struct LibraryShelfGlyph: View {
    var systemImage: String
    var identityHex: String
    var diameter: CGFloat

    init(shelf: LibraryShelfID, diameter: CGFloat = 30) {
        self.systemImage = shelf.systemImage
        self.identityHex = shelf.identityHex
        self.diameter = diameter
    }

    init(systemImage: String, identityHex: String, diameter: CGFloat = 30) {
        self.systemImage = systemImage
        self.identityHex = identityHex
        self.diameter = diameter
    }

    static func allWorks(diameter: CGFloat = 30) -> LibraryShelfGlyph {
        LibraryShelfGlyph(
            systemImage: LibraryShelfID.allWorksSystemImage,
            identityHex: LibraryShelfID.allWorksIdentityHex,
            diameter: diameter
        )
    }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: diameter * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background {
                Circle().fill(Color(hex: identityHex) ?? Color.gray)
            }
            .accessibilityHidden(true)
    }
}

extension ReaderTheme {
    /// The grey 16 pt tile surface for Library shelf buttons (T-498).
    /// Grey (#F2F2F7) on Light's white content ground; elevated card surface in Sepia/Dark/OLED.
    var shelfTileSurface: Color {
        switch self {
        case .light:
            #if os(iOS)
            Color(uiColor: .systemGroupedBackground)
            #else
            Color(nsColor: .underPageBackgroundColor)
            #endif
        case .sepia, .dark, .oled:
            cardSurface
        }
    }
}

/// One 16 pt grey shelf tile on the Library dashboard (T-498).
///
/// Reminders-style layout: a 30 pt coloured circle with a solid white glyph,
/// tabular-figured count top-right, and the shelf label below.
struct LibraryShelfTile: View {
    var shelf: LibraryShelfID
    var count: Int

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                LibraryShelfGlyph(shelf: shelf)
                Spacer(minLength: 8)
                Text(count.compactCount)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 2)
            Text(shelf.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(themeManager.appTheme.shelfTileSurface)
        }
    }
}

/// The Shelves grid: one button per shelf that is not a section. The count
/// stays on the tile. Edit opens the sheet that moves shelves between the
/// page and this grid.
struct LibraryShelfButtonGrid: View {
    /// What Edit Shelves grows out of when Edit asked: the header row, which draws Edit.
    static let editOrigin = "shelvesHeader"

    var buttons: [LibraryShelfID]
    var counts: [LibraryShelfID: Int]
    /// A Duo split pane is ~355 pt wide despite `.regular` horizontal size class;
    /// keep the board's 2-column shelf tile grid (`Duo-Open-Library-Root`) while
    /// preserving the 1-column accessibility layout.
    var forcesCompactColumns: Bool = false
    var onEdit: () -> Void
    var onOpen: (LibraryShelfID) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Pure layout logic for responsive column count across compact (2 columns),
    /// accessibility size (1 column), and regular width / Duo 669 display (3 columns).
    static func columnCount(isAccessibilitySize: Bool, isRegularWidth: Bool) -> Int {
        if isAccessibilitySize { return 1 }
        return isRegularWidth ? 3 : 2
    }

    private var columns: [GridItem] {
        let isRegular: Bool
        if forcesCompactColumns {
            isRegular = false
        } else {
            #if os(iOS)
            isRegular = horizontalSizeClass == .regular
            #else
            isRegular = true
            #endif
        }
        let count = Self.columnCount(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            isRegularWidth: isRegular
        )
        return (0..<count).map { _ in GridItem(.flexible(), spacing: 10) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionRuleHeader(
                title: "Shelves",
                actionTitle: "Edit",
                onSeeAll: onEdit
            )
            .sheetOrigin(Self.editOrigin)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(buttons) { shelf in
                    Button {
                        onOpen(shelf)
                    } label: {
                        LibraryShelfTile(shelf: shelf, count: counts[shelf] ?? 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(shelf.title), \(counts[shelf] ?? 0)")
                    .accessibilityHint("Opens the \(shelf.title) shelf")
                }
            }
            .padding(.horizontal, SubjectMetrics.gutter)
        }
    }
}

/// A queue as a ledger row: the name, plan summary (shared with `ReadingQueueCard`),
/// progress legend (shared with `QueuePageHeader`), tags and note.
struct LibraryQueueLedgerRow: View {
    let queue: ReadingQueue
    var precomputedSmartWorks: [SavedWork]?

    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var detailSize: CGFloat = 13

    var body: some View {
        let works: [SavedWork] = if queue.kind == .smart {
            precomputedSmartWorks ?? ReadingQueueService.orderedWorks(in: queue) {
                !gate.isHidden($0, enabled: hideMature, mode: matureMode)
            }
        } else {
            ReadingQueueService.orderedWorks(in: queue)
        }
        let population = ReadingQueueFacts.SummaryPopulation(
            works, gate: gate, hideMature: hideMature, mode: matureMode
        )
        let count = population.counted.count
        let tags = queue.tags.map(\.name).sorted()
        let note = queue.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let identity = queue.colorHex.flatMap(Color.init(hex:))
            ?? Color(hue: queue.displayHue, saturation: 0.55, brightness: 0.72)

        return HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(identity)
                .frame(width: 10, height: 10)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(queue.displayName)
                        .font(.system(size: titleSize, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(count.compactCount)
                        .font(.system(size: detailSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondaryInk)
                }
                Text(population.planFacts())
                    .font(.system(size: detailSize))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if let legend = population.progressLegend {
                    Text(legend)
                        .font(.system(size: detailSize))
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !tags.isEmpty {
                    Text(tags.joined(separator: " · "))
                        .font(.system(size: detailSize))
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !note.isEmpty {
                    Text(note)
                        .font(.system(size: detailSize))
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                .fill(themeManager.appTheme.cardSurface)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A list-style shelf on the dashboard. Same collapse key as that shelf's
/// carousel, so folding it survives a switch between Carousel and List.
struct LibraryCollapsingShelf<Content: View>: View {
    var title: String
    var count: Int
    var countText: String?
    var actionTitle: String?
    var onSeeAll: (() -> Void)?
    var onOpen: (() -> Void)?
    @ViewBuilder var content: () -> Content

    init(
        title: String,
        count: Int,
        countText: String? = nil,
        actionTitle: String? = nil,
        onSeeAll: (() -> Void)? = nil,
        onOpen: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.count = count
        self.countText = countText
        self.actionTitle = actionTitle
        self.onSeeAll = onSeeAll
        self.onOpen = onOpen
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionRuleHeader(
                title: title,
                count: count,
                countText: countText,
                actionTitle: actionTitle ?? (onSeeAll != nil ? "See All" : nil),
                onSeeAll: onSeeAll,
                onOpen: onOpen
            )
            content()
        }
    }
}

/// Plain "On AO3" row on the Library page (`Library` board): 22 pt accent glyph,
/// body title, tabular secondary count, chevron, and hairline divider under the text column.
struct LibraryAO3Row: View {
    let title: String
    let systemImage: String
    let count: String?
    let showsSeparator: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 22

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        rowContent(showsIcon: true, oneLine: true)
                        rowContent(showsIcon: false, oneLine: false)
                    }
                } else {
                    rowContent(showsIcon: true, oneLine: false)
                }
            }
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .contentShape(Rectangle())

            if showsSeparator {
                Rectangle()
                    .fill(.separator)
                    .frame(height: 0.5)
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? SubjectMetrics.gutter : 52)
                    .padding(.trailing, SubjectMetrics.gutter)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
    }

    private func rowContent(showsIcon: Bool, oneLine: Bool) -> some View {
        HStack(spacing: 14) {
            if showsIcon {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(.accentInk)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: oneLine, vertical: !oneLine)
            Spacer(minLength: 8)
            if let count {
                Text(count)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}

/// Neutral circular step button for History's period pager (`Library-Section` board):
/// primary ink when enabled, tertiary when disabled, on `shelfTileSurface`.
struct ReadingHistoryStepButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.bold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.tertiary))
                .frame(width: 32, height: 32)
                .background(Circle().fill(themeManager.appTheme.shelfTileSurface))
        }
        .buttonStyle(.plain)
        .minimumHitTarget()
        .accessibilityLabel(label)
    }
}
