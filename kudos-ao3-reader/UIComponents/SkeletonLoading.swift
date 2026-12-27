import SwiftUI
#if os(iOS)
import UIKit
#endif

// Reusable wireframe skeletons for the first-load state of remote/AO3-backed content.
// Perceived-performance only: skeletons never trigger or change any AO3 request — they
// just show the shape of content that an *already in-flight* request will fill in.
// Each skeleton is hidden from VoiceOver, non-interactive, and its shimmer is disabled
// under Reduce Motion (see `skeletonShimmer()`).

// MARK: - Primitives

private struct SkeletonPageKey: EnvironmentKey {
    static let defaultValue: ReaderPageColors? = nil
}

extension EnvironmentValues {
    /// Set by reader skeletons so their bars follow the page the reader paints,
    /// custom paper included. Nil everywhere else, which uses the app theme.
    var skeletonPage: ReaderPageColors? {
        get { self[SkeletonPageKey.self] }
        set { self[SkeletonPageKey.self] = newValue }
    }
}

/// A rounded wireframe block. `width: nil` fills the available width.
struct SkeletonBlock: View {
    var height: CGFloat = 12
    var width: CGFloat?
    var cornerRadius: CGFloat = 6

    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @Environment(\.skeletonPage) private var skeletonPage
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // `idealWidth` + `maxWidth`, not a hard `.frame(width:)` and not a bare
        // `.frame(maxWidth:)` — this block has to answer two different layouts
        // correctly:
        //   * A layout that asks for the *ideal* size (FlowLayout does, when
        //     wrapping). A bare RoundedRectangle has no intrinsic size, so a
        //     plain `maxWidth` upper bound left the caller's width silently
        //     ignored and the block collapsed to a sliver (recently-read chip
        //     placeholders, confirmed on device). `idealWidth` answers that.
        //   * A layout that proposes a *narrower* width than was asked for — a
        //     narrow device, or the two-column masonry grid this used to sit in.
        //     A hard `width:` is a minimum as well as a maximum, so the block
        //     (and the whole card around it) rendered wider than its column and
        //     overlapped the neighbouring one. `maxWidth` with no `minWidth`
        //     lets it shrink.
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Self.fill(
                page: skeletonPage,
                theme: themeManager?.appTheme,
                increaseContrast: contrast == .increased
            ))
            .frame(height: height)
            .frame(idealWidth: width, maxWidth: width ?? .infinity, alignment: .leading)
    }

    /// A reader skeleton pins its own page. Every other surface uses the app theme's
    /// tone, or a neutral primary wash when no theme is in the environment
    /// (a sizing test renders the block on its own). Increase Contrast steps the
    /// wash the same direction as `ReaderTheme.skeletonFill`.
    static func fill(page: ReaderPageColors? = nil, theme: ReaderTheme?, increaseContrast: Bool) -> Color {
        if let page {
            return page.skeletonFill(increaseContrast: increaseContrast)
        }
        if let theme {
            return theme.skeletonFill(increaseContrast: increaseContrast)
        }
        return Color.primary.opacity(increaseContrast ? 0.22 : 0.12)
    }
}

/// A placeholder text line — a block rounded and sized like a line of text.
struct SkeletonTextLine: View {
    var height: CGFloat = 13
    var width: CGFloat?

    var body: some View {
        SkeletonBlock(height: height, width: width, cornerRadius: height / 2.5)
    }
}

/// A placeholder bar centred in the line box of the text it stands for, so the
/// skeleton is as tall as the real line at every text size.
struct SkeletonLineBox: View {
    let font: Font
    let height: CGFloat
    var width: CGFloat?
    var alignment: Alignment = .leading

    var body: some View {
        Text(verbatim: "A")
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay(alignment: alignment) { SkeletonTextLine(height: height, width: width) }
    }
}

/// Bars for text that takes more than one line. The hidden text sets the height: lines
/// of one `Text` stand further apart than single-line texts stacked, and wrap with
/// their own words.
struct SkeletonTextBox: View {
    private let text: String
    private let style: Font.TextStyle
    @ScaledMetric private var lineHeight: CGFloat

    /// `lineHeight` is the text style's at the default size.
    init(_ text: String, style: Font.TextStyle, lineHeight: CGFloat) {
        self.text = text
        self.style = style
        _lineHeight = ScaledMetric(wrappedValue: lineHeight, relativeTo: style)
    }

    var body: some View {
        Text(verbatim: text)
            .font(.system(style))
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                GeometryReader { geometry in
                    let count = max(1, Int((geometry.size.height / lineHeight).rounded()))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0 ..< count, id: \.self) { index in
                            SkeletonTextLine(
                                height: lineHeight * 0.55,
                                width: index == count - 1 ? geometry.size.width * 0.6 : nil
                            )
                            .frame(maxHeight: .infinity)
                        }
                    }
                }
            }
    }
}

// MARK: - Shimmer (Reduce-Motion aware)

private struct SkeletonShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skeletonPulseClock) private var pageClock
    @Environment(\.skeletonPulseSource) private var pulseSource
    @State private var dim = false

    @ViewBuilder
    func body(content: Content) -> some View {
        // Inside a list handoff the block asks the model itself, so the pulse
        // redraws this block and not the list.
        if let sharedClock = pageClock ?? pulseSource?.pulseClock(
            frozen: pulseSource?.resolvedAt != nil, reduceMotion: reduceMotion
        ) {
            // One clock for every block inside a handoff. The pulse stops when
            // that handoff freezes the clock. Screens not on a handoff keep the
            // per-view animation below until they move over.
            content
                .opacity(SkeletonPulse.opacity(
                    now: sharedClock.now,
                    startedAt: sharedClock.startedAt,
                    frozen: sharedClock.frozen,
                    reduceMotion: sharedClock.reduceMotion
                ))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        } else {
            content
                .opacity(reduceMotion ? 0.85 : (dim ? 0.5 : 0.9))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: SkeletonHandoffTiming.pulsePeriod)
                        .repeatForever(autoreverses: true),
                    value: dim
                )
                .onAppear { dim = true }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// A calm, subtle pulse for skeleton placeholders. Disabled under Reduce Motion;
    /// also hides the content from VoiceOver and makes it non-interactive.
    func skeletonShimmer() -> some View {
        modifier(SkeletonShimmer())
    }

    /// Collapses decorative skeleton placeholders into one VoiceOver "Loading" element.
    func skeletonLoadingContainer() -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
    }
}

// MARK: - Work skeletons

/// Wireframe roughly matching `AO3WorkRow` / `WorkRow`: title, author, fandom,
/// summary lines, and a stats row.
struct AO3WorkRowSkeleton: View {
    /// The real row's. `.fandomTop` (Search and Browse results) is measured against
    /// that row at every text size; the others share the older, looser shape.
    var presentation: AO3WorkRow.Presentation = .standard
    /// Whether the title gives way to "Waiting on AO3…". `.fandomTop` always has a
    /// place for it; a list that does not ask keeps its one pulse.
    var hasWaitingSlot = false

    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue

    var body: some View {
        if presentation == .fandomTop {
            SearchWorkRowSkeleton()
        } else if hasWaitingSlot {
            plainRow
        } else {
            plainRow.skeletonShimmer()
        }
    }

    /// Words do not pulse, so beside a waiting slot each part pulses by itself.
    @ViewBuilder
    private func pulsing(_ part: some View) -> some View {
        if hasWaitingSlot { part.skeletonShimmer() } else { part }
    }

    private var plainRow: some View {
        // Matches the plain work row: the 24 pt grid leads (or, Under the Title,
        // a row of four follows the title), then title, author, fandom, summary
        // and stats. The separator is the row's own.
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if symbolPlacement == .beside {
                    // Same backing inset as `WorkStatusIconGrid`, so this placeholder
                    // is the 63 pt column the separator is aligned to.
                    pulsing(Grid(horizontalSpacing: 2.88, verticalSpacing: 2.88) {
                        GridRow {
                            SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                            SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                        }
                        GridRow {
                            SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                            SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                        }
                    }
                    .padding(WorkStatusIconGrid.backingPadding(tileSize: 24))
                    .background(
                        RoundedRectangle(
                            cornerRadius: WorkStatusIconGrid.backingCornerRadius(tileSize: 24),
                            style: .continuous
                        )
                        .fill(.quaternary)
                    ))
                }
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonWorkRowTitle(hasWaitingSlot: hasWaitingSlot)
                    pulsing(VStack(alignment: .leading, spacing: 6) {
                        if symbolPlacement == .underTitle {
                            HStack(spacing: 2.88) {
                                ForEach(0..<4, id: \.self) { _ in
                                    SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                                }
                            }
                        }
                        SkeletonTextLine(height: 14, width: 160)
                        SkeletonTextLine(height: 13, width: 220)
                        SkeletonTextLine(height: 13, width: 180)
                        HStack(spacing: 12) {
                            SkeletonBlock(height: 11, width: 46)
                            SkeletonBlock(height: 11, width: 58)
                            SkeletonBlock(height: 11, width: 40)
                        }
                    })
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            pulsing(WorkRowSeparator(
                inset: WorkRowMetrics.separatorInset(
                    placement: symbolPlacement, stacked: false, wide: false, selectingInset: nil
                )
            ))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Wireframe matching Home's `WorkResumeCard`: progress dial + fandom/title/author
/// identity, chapter bars, and primary action row. Matches the real card's layout so
/// nothing jumps when content lands (board `States-Loading`).
struct ResumeCardSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    dialPlaceholder
                    identityLines
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    dialPlaceholder
                    identityLines
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SkeletonBlock(height: 52, cornerRadius: 10)
                SkeletonTextLine(height: 12, width: 170)
            }

            HStack(spacing: 10) {
                SkeletonBlock(height: 44, cornerRadius: 22)
                SkeletonBlock(height: 44, width: 44, cornerRadius: 22)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background {
            if let appTheme = themeManager?.appTheme {
                shape
                    .fill(appTheme.cardSurface)
                    .overlay(shape.strokeBorder(appTheme.cardBorder, lineWidth: 0.5))
            } else {
                shape.fill(Color.primary.opacity(0.05))
            }
        }
        .skeletonShimmer()
    }

    private var dialPlaceholder: some View {
        SkeletonBlock(height: 96, width: 96, cornerRadius: 48)
    }

    private var identityLines: some View {
        VStack(alignment: .leading, spacing: 7) {
            SkeletonTextLine(height: 11, width: 110)
            SkeletonTextLine(height: 18, width: 190)
            SkeletonTextLine(height: 16, width: 130)
            SkeletonTextLine(height: 12, width: 120)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Wireframe matching Subscriptions' followed series or author rows (`FollowedNameRow`).
struct FollowedEntityRowSkeleton: View {
    var isCircle: Bool = false
    var showsSubtitle: Bool = true
    var titleWidth: CGFloat = 180

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var subtitleHeight: CGFloat = 11

    var body: some View {
        let avatarSize: CGFloat = isCircle ? 40 : 36
        let cornerRadius: CGFloat = isCircle ? 20 : 10
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            SkeletonBlock(height: avatarSize, width: avatarSize, cornerRadius: cornerRadius)
                .skeletonShimmer()
            VStack(alignment: .leading, spacing: 2) {
                SkeletonWaitingSlot {
                    SkeletonLineBox(font: .headline, height: titleHeight, width: titleWidth)
                }
                if showsSubtitle {
                    SkeletonLineBox(font: .footnote, height: subtitleHeight, width: 120)
                        .skeletonShimmer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Wireframe matching the carousel cover cards (`WorkCoverCard` / `AO3WorkCoverCard`).
struct WorkCoverCardSkeleton: View {
    /// `CarouselCardMetrics.width` minus the 12 pt padding on each side. The
    /// old 132 and 140 pt lines ran past a 120 pt card.
    private var contentWidth: CGFloat { CarouselCardMetrics.width - 24 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Title, then the 2x2 tag grid (WorkStatusIconGrid) centered between
            // it and author/fandom with a flexible spacer on each side, then
            // author/fandom, then the progress bar — matches WorkCoverCard's
            // current layout (HomeCards.swift). This skeleton previously matched
            // an older card shape (author/fandom directly under the title, two
            // small tag-chip pills below that) from before that card was
            // redesigned; the mismatch was reported directly against a real
            // screenshot.
            SkeletonTextLine(height: 15, width: contentWidth * 0.94)
            SkeletonTextLine(height: 15, width: contentWidth * 0.60)

            Spacer(minLength: 4)
            // Four separate tiles in a 2x2 arrangement, not one solid square —
            // WorkStatusIconGrid renders as four individually-colored quadrants
            // (rating/category/warnings/completion), and a single block read as
            // a plain icon rather than previewing that grid shape. Sizes match
            // WorkStatusIconGrid's own tileSize 24 -> gap/cornerRadius math (see
            // WorkStatLabel.swift): gap = 24*0.12 = 2.88, cornerRadius = 24*0.24 = 5.76.
            Grid(horizontalSpacing: 2.88, verticalSpacing: 2.88) {
                GridRow {
                    SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                    SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                }
                GridRow {
                    SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                    SkeletonBlock(height: 24, width: 24, cornerRadius: 5.76)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            Spacer(minLength: 4)

            SkeletonTextLine(height: 12, width: contentWidth * 0.66) // author
            SkeletonTextLine(height: 10, width: contentWidth * 0.84) // fandom

            SkeletonTextLine(height: 10, width: contentWidth * 0.43) // "Reading"/date label
            SkeletonBlock(height: 5, width: contentWidth, cornerRadius: 3) // progress bar
        }
        .padding(12)
        .frame(width: CarouselCardMetrics.width,
               height: CarouselCardMetrics.height,
               alignment: .topLeading)
        .background(Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius,
                                         style: .continuous))
        .skeletonShimmer()
    }
}

/// Wireframe matching the Browse category card (icon + name, stats line).
struct CategoryCardSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager
    /// How many "Recently read" chip placeholders to show below the stats line —
    /// 0 matches a category with none loaded/found; a real card can show up to
    /// `MediaBrowserView.recentFandomsLimit` (5). Varying this per card is what
    /// gives the skeleton grid the same uneven-height masonry shape the real
    /// grid will settle into, rather than every placeholder being identical.
    var chipCount: Int = 0

    var body: some View {
        // Icon overlay applied to the inner content *before* the outer padding/
        // background below — same ordering as MediaBrowserView.categoryCard,
        // so the icon ends up inset from the card's edge by exactly the one
        // outer padding, not that padding plus a second one of its own.
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // The name line is the waiting slot. Only the first card keeps
                // the line; the list clears it on the rest.
                SkeletonWaitingSlot {
                    SkeletonTextLine(height: 17, width: 120)
                }
                SkeletonTextLine(height: 12, width: 80)
            }
            if chipCount > 0 {
                VStack(spacing: 6) {
                    ForEach(0 ..< min(chipCount, 3), id: \.self) { _ in
                        SkeletonBlock(height: 30, width: nil, cornerRadius: 15)
                    }
                }
            }
            SkeletonBlock(height: 14, width: 70, cornerRadius: 4)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                .fill(themeManager.appTheme.cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(themeManager.appTheme.cardBorder, lineWidth: 0.5)
                )
                .shadow(color: themeManager.appTheme.cardShadow.color,
                        radius: themeManager.appTheme.cardShadow.radius,
                        x: 0, y: themeManager.appTheme.cardShadow.y)
        )
        .skeletonShimmer()
    }
}

/// Wireframe matching the fandom-list rows (name + work count).
struct FandomRowSkeleton: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SkeletonBlock(height: 22, width: 24, cornerRadius: 6)
            SkeletonTextLine(height: 15, width: 200)
            Spacer(minLength: 24)
            HStack(spacing: 4) {
                SkeletonBlock(height: 12, width: 14, cornerRadius: 3)
                SkeletonBlock(height: 12, width: 56, cornerRadius: 4)
            }
        }
        .padding(.vertical, 8)
        .skeletonShimmer()
    }
}

// MARK: - Reader

/// A reading-page wireframe for the reader's "opening" state: a chapter heading and
/// enough paragraphs of justified-looking text lines to fill the available height,
/// so opening a work shows the shape of a full page instead of a short stub or a
/// centered spinner.
///
/// The reader host often zeroes SwiftUI safe-area regions (full-bleed page box),
/// so this skeleton pads from the **window** safe area itself — Dynamic Island /
/// status bar on top, home indicator on bottom — rather than relying on parent
/// insets that may be zero.
struct ReaderPageSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    static let headingHeight: CGFloat = 22
    static let lineHeight: CGFloat = 13
    static let lineSpacing: CGFloat = 9
    static let paragraphSpacing: CGFloat = 20
    /// Extra content margin beyond the window safe area (not a substitute for it).
    private static let contentTopPad: CGFloat = 12
    private static let contentBottomPad: CGFloat = 16
    private static let shortLineEnds: [CGFloat] = [180, 120, 210, 160, 140, 200]

    var body: some View {
        GeometryReader { proxy in
            let (safeTop, safeBottom) = Self.windowVerticalSafeInsets
            let topPad = safeTop + Self.contentTopPad
            let bottomPad = safeBottom + Self.contentBottomPad
            let contentHeight = max(0, proxy.size.height - topPad - bottomPad)
            let paragraphs = Self.paragraphs(filling: contentHeight)

            VStack(alignment: .leading, spacing: Self.paragraphSpacing) {
                SkeletonTextLine(height: Self.headingHeight, width: 220)
                    .padding(.bottom, 4)
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, widths in
                    VStack(alignment: .leading, spacing: Self.lineSpacing) {
                        ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                            SkeletonTextLine(height: Self.lineHeight, width: width)
                        }
                    }
                }
            }
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skeletonShimmer()
        .environment(\.skeletonPage, themeManager?.readerPage)
    }

    /// Window safe-area top/bottom. Parent readers may zero SwiftUI safe regions
    /// (peel host / full-bleed page), so GeometryReader insets alone are wrong.
    private static var windowVerticalSafeInsets: (top: CGFloat, bottom: CGFloat) {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        let insets = window?.safeAreaInsets ?? .zero
        return (insets.top, insets.bottom)
        #else
        return (0, 0)
        #endif
    }

    /// True height of a paragraph with `lineCount` lines (gaps only *between* lines).
    static func paragraphHeight(lineCount: Int) -> CGFloat {
        CGFloat(lineCount) * lineHeight + CGFloat(max(0, lineCount - 1)) * lineSpacing
    }

    /// Enough paragraph blocks to fill `height` (already exclusive of safe-area
    /// and content pads). Last line of each paragraph is short, like real prose.
    /// Internal (not `private`) so `ReaderPageSkeletonTests` can pin the fill
    /// arithmetic without a rendered view.
    static func paragraphs(filling height: CGFloat) -> [[CGFloat?]] {
        // Heading + its 4pt bottom pad + the VStack's own `paragraphSpacing` gap
        // beneath it all sit above the body paragraphs. That last term is easy to
        // miss — `spacingBefore` below is 0 for the first paragraph because the
        // heading, not a paragraph, is what precedes it — and omitting it made the
        // fill overshoot by 20pt and clip its own last line.
        var remaining = max(0, height - headingHeight - 4 - paragraphSpacing)
        var result: [[CGFloat?]] = []
        var shortIndex = 0
        while remaining >= lineHeight {
            let spacingBefore = result.isEmpty ? 0 : paragraphSpacing
            let budget = remaining - spacingBefore
            guard budget >= lineHeight else { break }

            // Largest 1…5 line count that fits under the true height formula.
            var lineCount = 1
            while lineCount < 5, paragraphHeight(lineCount: lineCount + 1) <= budget {
                lineCount += 1
            }

            var widths: [CGFloat?] = Array(repeating: nil, count: max(0, lineCount - 1))
            widths.append(shortLineEnds[shortIndex % shortLineEnds.count])
            result.append(widths)
            remaining -= spacingBefore + paragraphHeight(lineCount: lineCount)
            shortIndex += 1
            if result.count > 40 { break }
        }
        return result.isEmpty ? [[nil, nil, 160]] : result
    }
}

/// Full-screen reader open/restore/download placeholder: page skeleton on the
/// **reader** page colour, custom paper included (not `.systemBackground`, which
/// flashes Light/Dark OLED black under Sepia and other reader themes during the
/// push handoff).
struct ReaderOpeningSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager
    var accessibilityLabel: String = "Opening"

    private var page: ReaderPageColors { themeManager.readerPage }

    var body: some View {
        ReaderPageSkeleton()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(page.background)
            // Full-bleed on purpose. `ReaderPageSkeleton` pads from the *window*
            // safe area itself, which is right inside the reader (the peel host
            // sets `host.safeAreaRegions = []`) but would be a second inset on top
            // of this pushed screen's own — the skeleton then started ~59pt down
            // and stopped ~34pt short. Matching the reader's full-bleed page box
            // means one skeleton renders identically on both paths.
            .ignoresSafeArea()
            .preferredColorScheme(page.colorScheme)
            #if os(iOS)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .accessibilityLabel(accessibilityLabel)
    }
}

#if os(iOS)
/// Glass bottom-card wireframe so reader chrome layout is stable while the EPUB
/// opens and before the first locator arrives (page / time / work lines).
struct ReaderPositionCardSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                SkeletonTextLine(height: 15, width: 118)
                Spacer(minLength: 8)
                SkeletonTextLine(height: 12, width: 108)
            }
            SkeletonBlock(height: 5, cornerRadius: 3)
                .frame(maxWidth: .infinity)
            SkeletonTextLine(height: 12, width: 200)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.top, 13)
        .padding(.bottom, 15)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
        .skeletonShimmer()
        .environment(\.skeletonPage, themeManager?.readerPage)
        .accessibilityHidden(true)
    }
}
#endif

// MARK: - Inline rows

/// A single placeholder list row (one text line) for inline loading states inside
/// Forms/Lists — account session restore, tag suggestion fetches, etc.
struct SkeletonListRow: View {
    var width: CGFloat?
    var trailingWidth: CGFloat?

    var body: some View {
        HStack(spacing: 12) {
            SkeletonTextLine(height: 14, width: width)
            if let trailingWidth {
                Spacer(minLength: 16)
                SkeletonTextLine(height: 14, width: trailingWidth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .skeletonShimmer()
    }
}

// MARK: - Ready-made lists (match the real card lists they replace)

/// A card list of work-row skeletons — Search, Fandom works, and Account AO3 lists.
struct AO3WorkRowSkeletonList: View {
    var count: Int = 6

    var body: some View {
        List {
            Section {
                ForEach(0 ..< count, id: \.self) { _ in AO3WorkRowSkeleton() }
                    .cardRow(chrome: .plain)
            }
        }
        .cardList()
    }
}

/// A card list of category-card skeletons — the Browse root first load.
struct CategoryCardSkeletonList: View {
    // AO3's media-category taxonomy is a fixed, known set of exactly 11
    // (AO3MediaCategory.symbol's switch enumerates all of them) — matching that
    // exactly means the skeleton naturally covers the same page extent the
    // real grid will, rather than running noticeably shorter and leaving a gap
    // of empty space before the real content settles in.
    var count: Int = 11

    /// Cycles through a fixed pattern of chip counts so neighbouring
    /// placeholders land at different heights, the way the real panels do — a
    /// category's fandom cluster wraps onto one to three rows depending on how
    /// long its fandom names are. A uniform block stack would preview a screen
    /// that never arrives.
    ///
    /// Higher counts than the masonry version this replaced: those chips were
    /// the handful of "recently read" fandoms, where these are the panel's
    /// cluster of up to twelve (see `MediaBrowserView.clusterFandomLimit`).
    private static let chipCountPattern = [3, 2, 1, 3, 2, 3, 1, 2]
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    var body: some View {
        #if os(iOS)
        ScrollView {
            let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
            MasonryLayout(columns: columns, spacing: 10, rowSpacing: 10) {
                ForEach(0 ..< count, id: \.self) { index in
                    CategoryCardSkeleton(chipCount: Self.chipCountPattern[index % Self.chipCountPattern.count])
                        .transformEnvironment(\.skeletonWaitingLine) { line in
                            if index > 0 { line = nil }
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        #else
        List {
            Section {
                ForEach(0 ..< count, id: \.self) { index in
                    CategoryCardSkeleton()
                        .transformEnvironment(\.skeletonWaitingLine) { line in
                            if index > 0 { line = nil }
                        }
                }
                .cardRow()
            }
        }
        .cardList()
        #endif
    }
}

/// A card list of fandom-row skeletons — the fandom-list first load.
struct FandomRowSkeletonList: View {
    var count: Int = 10

    var body: some View {
        List {
            ForEach(0 ..< count, id: \.self) { _ in FandomRowSkeleton() }
                .cardRow()
        }
        .cardList()
    }
}

/// Wireframe matching one Inbox message (`AccountInboxItemRow`): the unread dot's
/// column left empty, sender and time, the work, two lines of the comment. The
/// row draws no avatar, so neither does this.
struct InboxMessageRowSkeleton: View {
    /// One row at the default text size with its list insets, for how many fill
    /// the screen.
    static let defaultHeight: CGFloat = 101

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear
                .frame(width: 10, height: 10)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                byline
                Group {
                    // The real line may wrap once at the accessibility sizes.
                    if dynamicTypeSize.isAccessibilitySize {
                        twoLines(first: nil, second: 120)
                    } else {
                        SkeletonLineBox(font: .subheadline, height: 12, width: 210)
                    }
                    twoLines(first: nil, second: 170)
                }
                .skeletonShimmer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var byline: some View {
        // The real row stacks the time under the name at the accessibility sizes.
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                sender
                time.skeletonShimmer()
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                sender
                time.frame(width: 44).skeletonShimmer()
            }
        }
    }

    private var sender: some View {
        SkeletonWaitingSlot { SkeletonLineBox(font: .callout, height: 13, width: 130) }
    }

    private var time: some View {
        SkeletonLineBox(font: .subheadline, height: 11, width: 36)
    }

    /// One text of two lines, not two texts: the leading between them counts.
    private func twoLines(first: CGFloat?, second: CGFloat?) -> some View {
        Text(verbatim: "A\nA")
            .font(.subheadline)
            .lineLimit(2)
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                VStack(spacing: 0) {
                    SkeletonTextLine(height: 12, width: first)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    SkeletonTextLine(height: 12, width: second)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
    }
}
