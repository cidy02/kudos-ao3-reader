import SwiftUI

/// The redesign's shared visual language, in one file.
///
/// Every screen in the redesign spec is built from the same six parts, and each
/// of them is derived from ONE number — the subject's hue (a fandom, a queue's
/// stored colour, a scope). Keeping them here means a screen picks a subject and
/// gets the whole treatment, rather than each surface re-deriving near-miss
/// colours of its own:
///
///   1. `SubjectPalette`      — hue → wash / accent / chip / border colours
///   2. `subjectWash()`       — the full-bleed gradient behind a subject's own page
///   3. `SubjectPageHeading`  — own-heading subject title that shrinks into the bar on scroll
///   4. `SectionRuleHeader`   — bold Title 3 · sentence case · grey count · See All link
///   5. `SubjectStatStrip`    — the four-cell divided figure strip
///   6. `WorkProgressRing`    — the 68pt read-progress ring
///
/// Values are the spec's own, converted from CSS: a `158deg` linear gradient is
/// `.topLeading → .bottomTrailing` here (SwiftUI has no angle on `LinearGradient`
/// without a `UnitPoint` pair, and the diagonal is what the spec is drawing);
/// `#D9B26A` and its siblings are the same hue at different saturation and
/// brightness, which is why they are computed rather than listed.
///
/// The spec is a Dark-only iPhone reference. Dark/OLED follow it literally.
/// Light and Sepia take the same *structure* with their own tonal range, since
/// the app ships four themes and a hard-coded dark palette would break three.

// MARK: - Palette

/// Every colour a subject-scoped surface needs, derived from one hue.
///
/// Construct it from the theme rather than reaching for `Color(hue:…)` at a call
/// site: the saturation/brightness pairs below are what keep a gold fandom and a
/// violet queue reading as the same design at the same weight.
struct SubjectPalette {
    let hue: Double
    let theme: ReaderTheme
    /// The colour this subject actually *is*, when someone chose it — the app
    /// accent behind every tab-scoped screen (`ThemeManager.scopePalette`).
    ///
    /// Nil for a subject whose colour is derived rather than chosen: a fandom's
    /// hue comes from its name, a queue's from its title. Those have no "actual
    /// colour" to be faithful to, and the saturation/brightness pairs below are
    /// exactly what keeps a gold fandom and a violet queue reading at the same
    /// weight — so they keep taking them.
    ///
    /// Where it is set, the *backgrounds* are drawn as this colour at reduced
    /// alpha instead. Alpha takes away how much of a colour is present without
    /// changing which colour it is; substituting a saturation/brightness pair
    /// changes the colour itself, which is how a chosen dusty rose used to come
    /// back as a vivid one. Text and stroke roles (`accent`, `chipStroke`,
    /// borders) deliberately keep the derived values: those need guaranteed
    /// contrast against the page, and a chosen colour carries no such promise —
    /// a very dark accent as label text on a dark wash is unreadable.
    private let picked: Color?

    init(hue: Double, theme: ReaderTheme) {
        self.hue = hue
        self.theme = theme
        self.picked = nil
    }

    /// For a subject that is a colour someone picked, rather than a hue derived
    /// from a name.
    init(color: Color, theme: ReaderTheme) {
        self.hue = color.hueComponent
        self.theme = theme
        self.picked = color
    }

    /// What every app control on this screen is tinted with — a toggle, a
    /// prominent button, a selected pill, or floating chrome. Subject colours
    /// remain visible in washes, artwork, labels and rules, but controls keep the
    /// reader's accent. This reads the stored accent
    /// at call time; a view that must refresh when it changes uses
    /// `ThemeManager.effectiveTint`.
    var tint: Color { ThemeManager.appTint(for: theme) }

    /// A chosen colour as a control colour: the colour itself, on every theme.
    /// Dark and OLED used to take it halfway to white (the dark artboards'
    /// #E39B9B for crimson), which kept a deep accent off the near-black ground
    /// but read as a washed-out version of the reader's colour; the owner wants
    /// their colour as picked (2026-10-01). Labels on a filled control still
    /// pick black or white by contrast (`labelOnAccent`).
    static func controlColor(_ color: Color, on theme: ReaderTheme) -> Color {
        color
    }

    /// The subject's identity colour, including labels drawn on its card.
    var accent: Color {
        switch theme {
        case .dark, .oled: Color(hue: hue, saturation: 0.48, brightness: 0.86)
        // Light and Sepia put this on a pale surface, so it has to darken rather
        // than brighten to keep its contrast against the page.
        case .light: Color(hue: hue, saturation: 0.72, brightness: 0.52)
        case .sepia:
            Color(hue: hue, saturation: 0.60, brightness: 0.48)
                .legible(on: theme.cardSurface)
        }
    }

    /// Small identity labels use the Themes board's text tones at the subject's hue.
    var kickerInk: Color {
        switch theme {
        case .light: accent
        case .sepia:
            CoverArt.hsl(hue: hue * 360, saturation: 0.43, lightness: 0.30)
                .legible(on: theme.cardSurface)
        case .dark, .oled:
            CoverArt.hsl(hue: hue * 360, saturation: 0.60, lightness: 0.65)
                .legible(on: theme.cardSurface)
        }
    }

    /// Text on a SOLID `accent` fill (a filled confirm button): black or white
    /// at the WCAG crossover. `accentOnFill` is for the 24%-alpha fill; on the
    /// solid Dark-theme accent it put near-white on a light fill (T-323's bug).
    var labelOnAccent: Color { ThemeManager.label(on: accent) }

    /// The same identity at text weight on a filled chip or a glass button —
    /// spec `#F4E4C6`, a much lighter tint of `accent` so it stays legible on
    /// the accent's own 24%-alpha fill.
    var accentOnFill: Color {
        switch theme {
        case .dark, .oled: Color(hue: hue, saturation: 0.18, brightness: 0.97)
        case .light, .sepia: Color(hue: hue, saturation: 0.86, brightness: 0.38)
        }
    }

    /// The page wash behind a subject's own page, falling to the plain content
    /// ground by the end of its 380-point header region.
    var wash: LinearGradient {
        LinearGradient(
            stops: washStops,
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Internal, not private: `SubjectPaletteTests` reads these to check that a
    /// picked colour reaches the wash as itself. A `LinearGradient` cannot be
    /// introspected, so the stops are the only testable seam.
    var washStops: [Gradient.Stop] {
        // The boards draw one muted colour in every theme (Skin-Dark and friends
        // leave it alone), so this is not `accent`, which lightens on dark pages.
        let washColor = picked ?? Color(hue: hue, saturation: 0.72, brightness: 0.52)
        return zip(SubjectWashGeometry.opacities(for: theme), SubjectWashGeometry.locations).map {
            .init(color: washColor.opacity($0.0), location: $0.1)
        }
    }

    /// A subject page's own diagonal wash (fandom, author, series, work). Generated
    /// work covers and the Resume card do not use this: they share
    /// `CoverArt.workGradient`, the dark two-stop art, in every theme. This wash
    /// stays theme-aware on purpose. One hue at two brightnesses — a hue shift
    /// here made adjacent subject cards read as two fandoms.
    var cardWash: LinearGradient {
        if let picked {
            return LinearGradient(
                colors: theme.isDarkFamily
                    ? [picked.opacity(0.55), picked.opacity(0.25)]
                    : [picked.opacity(0.22), picked.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        let colors: [Color]
        switch theme {
        case .dark, .oled:
            colors = [
                Color(hue: hue, saturation: 0.54, brightness: 0.36),
                Color(hue: hue, saturation: 0.52, brightness: 0.155),
            ]
        case .light:
            colors = [
                Color(hue: hue, saturation: 0.26, brightness: 0.99),
                Color(hue: hue, saturation: 0.14, brightness: 0.93),
            ]
        case .sepia:
            colors = [
                Color(hue: hue, saturation: 0.24, brightness: 0.93),
                Color(hue: hue, saturation: 0.13, brightness: 0.85),
            ]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The quieter wash a full-width ledger row takes, so a list of ten of them
    /// stays a list rather than ten posters. Spec 1k:
    /// `linear-gradient(140deg,#5B4A2A66,#2A21134D)` composited over the page.
    var rowWash: LinearGradient {
        if let picked {
            return LinearGradient(
                colors: theme.isDarkFamily
                    ? [picked.opacity(0.30), picked.opacity(0.14)]
                    : [picked.opacity(0.18), picked.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        let colors: [Color]
        switch theme {
        case .dark, .oled:
            colors = [
                Color(hue: hue, saturation: 0.53, brightness: 0.36).opacity(0.40),
                Color(hue: hue, saturation: 0.53, brightness: 0.16).opacity(0.30),
            ]
        case .light:
            colors = [
                Color(hue: hue, saturation: 0.30, brightness: 1.0).opacity(0.42),
                Color(hue: hue, saturation: 0.22, brightness: 0.96).opacity(0.30),
            ]
        case .sepia:
            colors = [
                Color(hue: hue, saturation: 0.30, brightness: 0.95).opacity(0.40),
                Color(hue: hue, saturation: 0.22, brightness: 0.88).opacity(0.30),
            ]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The quietest of the three washes: a panel grouping other content, rather
    /// than a card that *is* the content. Spec 1g tints a whole category block
    /// `linear-gradient(140deg, hue26, hue0F)` — roughly a third of `rowWash` —
    /// because chips sit inside it and have to stay readable against it.
    var panelWash: LinearGradient {
        if let picked {
            return LinearGradient(
                colors: theme.isDarkFamily
                    ? [picked.opacity(0.15), picked.opacity(0.06)]
                    : [picked.opacity(0.14), picked.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        let colors: [Color]
        switch theme {
        case .dark, .oled:
            colors = [
                Color(hue: hue, saturation: 0.50, brightness: 0.60).opacity(0.15),
                Color(hue: hue, saturation: 0.50, brightness: 0.60).opacity(0.06),
            ]
        case .light, .sepia:
            colors = [
                Color(hue: hue, saturation: 0.55, brightness: 0.70).opacity(0.14),
                Color(hue: hue, saturation: 0.55, brightness: 0.70).opacity(0.05),
            ]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// A compact cover card takes no hairline on the dark themes — spec 1b gives
    /// it a drop shadow and nothing else, and the wash is opaque enough to hold
    /// its own edge. Light and Sepia still need one to separate the card from a
    /// pale page.
    var cardBorder: Color {
        theme.isDarkFamily ? .clear : accent.opacity(0.16)
    }

    /// Hairline on a washed row — spec `#D9B26A38`, the accent at 22%. A row is
    /// wide and low-contrast where a card is small and saturated, so unlike
    /// `cardBorder` this one is drawn on every theme.
    var rowBorder: Color { accent.opacity(theme.isDarkFamily ? 0.22 : 0.18) }

    /// Superseded by `KudosButtonStyle` (T-485, rule I-9).
    @available(*, deprecated, message: "Use KudosButtonStyle")
    var solidButtonFill: Color {
        theme.isDarkFamily ? .white : accent
    }

    /// Superseded by `KudosButtonStyle` (T-485, rule I-9).
    @available(*, deprecated, message: "Use KudosButtonStyle")
    var solidButtonLabel: Color {
        theme.isDarkFamily ? Color(hue: hue, saturation: 0.52, brightness: 0.155) : .white
    }

    /// Fill and stroke for a chip carrying the subject's own tint (an active
    /// filter, a selected tag). Spec: `#D9B26A3D` over `#D9B26A80`.
    var chipFill: Color { accent.opacity(theme.isDarkFamily ? 0.24 : 0.16) }
    var chipStroke: Color { accent.opacity(theme.isDarkFamily ? 0.50 : 0.40) }
}

extension ReaderTheme {
    /// True for the two themes that render on a near-black page. Their token
    /// values differ from Light/Sepia in kind (translucent white vs. translucent
    /// black), not just in degree, so most switches here fork on this rather
    /// than listing four cases that pair up two and two.
    var isDarkFamily: Bool {
        switch self {
        case .dark, .oled: true
        case .light, .sepia: false
        }
    }

    /// The translucent fill used by every piece of floating chrome and every
    /// signal tray: white on a dark page, black on a pale one. Spec
    /// `rgba(255,255,255,.12)` / `rgba(255,255,255,.10)`.
    func glassFill(_ opacity: Double = 0.12) -> Color {
        isDarkFamily ? Color.white.opacity(opacity) : Color.black.opacity(opacity * 0.55)
    }

    /// The hairline that goes with `glassFill`. Spec `rgba(255,255,255,.16)`.
    func glassStroke(_ opacity: Double = 0.16) -> Color {
        isDarkFamily ? Color.white.opacity(opacity) : Color.black.opacity(opacity * 0.55)
    }

    /// `pickedHex` is a queue's or collection's exact "+" colour (`colorHex`):
    /// when present the palette is that colour (`init(color:)`), not the hue's.
    func subjectPalette(hue: Double, pickedHex: String? = nil) -> SubjectPalette {
        if let picked = pickedHex.flatMap(Color.init(hex:)) {
            return SubjectPalette(color: picked, theme: self)
        }
        return SubjectPalette(hue: hue, theme: self)
    }
}

// MARK: - Metrics

/// The spec's own numbers. Named so a screen asks for the role, not the value —
/// and so changing the language is one edit rather than a grep for `16`.
///
/// The Rules board's "Shape and space" is the members down to `controlShape`,
/// and nowhere else (T-484): they absorbed `CardRadius` and the per-surface
/// radii and gutters that had drifted to 8, 12, 14, 18, 20, 22 and 26.
enum SubjectMetrics {
    /// The screen edge: 16pt on every screen, for prose, headers and panels
    /// alike (Rules: "16 pt edge on every screen").
    static let gutter: CGFloat = 16
    /// The same edge under the name the account's pushed lists have always
    /// spelled it with. Not a second number — a hundred call sites say this, and
    /// renaming them would only churn.
    static let accountGutter: CGFloat = gutter
    /// Between two sections of a content screen (Home, Library). Grouped
    /// screens keep the system's own section spacing.
    static let sectionSpacing: CGFloat = 26
    /// Every card, tile, cover and panel (Rules: "16 pt corner radius
    /// everywhere"). Not a Settings-style icon tile, which keeps the system's
    /// proportional corner, and not the four-tag tile (`WorkStatusIconGrid`).
    static let cornerRadius: CGFloat = 16
    /// Chips and buttons are capsules. SwiftUI clamps a corner radius to half
    /// the shape's shorter side, so a `RoundedRectangle` given this one draws a
    /// capsule — and, unlike `AnyShape(Capsule())`, still takes `strokeBorder`.
    static let capsuleRadius: CGFloat = .infinity

    /// A chip's or button's shape. A capsule, until an accessibility size lets
    /// the label wrap: its round ends would then cut into the words, so it
    /// takes the card corner instead.
    static func controlShape(_ size: DynamicTypeSize) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: size.isAccessibilitySize ? cornerRadius : capsuleRadius, style: .continuous)
    }

    /// Floating glass chrome buttons — spec's 34px circles.
    static let chromeButton: CGFloat = 34
    /// The short rule under a kicker: 22×2.5 on a card, 26×2.5 on a page header.
    static let kickerRuleWidth: CGFloat = 22
    static let pageRuleWidth: CGFloat = 26
    static let kickerRuleHeight: CGFloat = 2.5
    /// Read-progress ring, and the stroke it is drawn with.
    static let ringDiameter: CGFloat = 68
    static let ringStroke: CGFloat = 5
}

// MARK: - Washed card

/// The tinted card the spec draws wherever a block of content carries a
/// subject's hue: a ledger row (1k, 1c), a Library ledger row, and each of
/// artboard 1bi's three statistics cards. Radius 16, the opaque card surface, a
/// `rowWash` over it, and the accent hairline.
///
/// Made shared at the third inline copy rather than the second. Two were a
/// coincidence; three is a shape, and three copies of a four-line background is
/// exactly how a radius or an alpha ends up different on one screen and nobody
/// notices for a release.
struct SubjectCardBackground: ViewModifier {
    let palette: SubjectPalette
    var cornerRadius: CGFloat = SubjectMetrics.cornerRadius

    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // One `.background` holding a surface with the wash overlaid on it, not
        // two chained `.background`s: chaining stacks *backwards*, so the second
        // would land behind the opaque surface and the wash would never draw.
        // That is precisely the bug `ed3eacb` fixed on five screens, where it
        // was invisible because the result still looked like a card.
        return content
            .background(
                shape
                    .fill(themeManager.appTheme.cardSurface)
                    .overlay(shape.fill(palette.rowWash))
            )
            .overlay(shape.strokeBorder(palette.rowBorder, lineWidth: 0.5))
    }
}

extension View {
    /// A block of content on the subject's own tinted card.
    func subjectCard(
        palette: SubjectPalette,
        cornerRadius: CGFloat = SubjectMetrics.cornerRadius
    ) -> some View {
        modifier(SubjectCardBackground(palette: palette, cornerRadius: cornerRadius))
    }
}

// MARK: - Kicker

/// The uppercase subject label and its short rule — the redesign's single most
/// repeated unit. It names what the surface is scoped to (a fandom on a work
/// card, "SEARCH RESULTS" on a results page, a queue's name in its details).
///
/// `trailingCount` renders the spec's dimmed `+3` for the fandoms a collapsed
/// card is not showing; it is deliberately a separate, quieter run rather than
/// part of the accent-coloured label.
struct SubjectKicker: View {
    let text: String
    let palette: SubjectPalette
    /// Additional subjects hidden by the collapsed state (0 shows nothing).
    var trailingCount: Int = 0
    /// 9pt on a compact cover, 10pt on a ledger row and page header (spec).
    var size: CGFloat = 10
    /// 22pt on a card, 26pt on a page header.
    var ruleWidth: CGFloat = SubjectMetrics.kickerRuleWidth
    /// Space between the label and its rule (spec `6px` on cards).
    var ruleSpacing: CGFloat = 6
    /// One line on a card, whose height is fixed. A work header has the room, and gives the
    /// accessibility sizes more (see `SubjectPageHeading`).
    var lineLimit = 1

    @ScaledMetric(relativeTo: .caption2) private var scale: CGFloat = 1

    var body: some View {
        // Where it may wrap, a name of one word shrinks instead: it has nowhere to break but
        // the middle ("WINTER_EXCHANG / E").
        let shrinks = lineLimit > 1 && !text.contains(where: \.isWhitespace)
        let ink = palette.kickerInk
        return VStack(alignment: .leading, spacing: ruleSpacing) {
            HStack(spacing: 4) {
                Text(text.uppercased())
                    .foregroundStyle(ink)
                if trailingCount > 0 {
                    Text("+\(trailingCount)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: size * scale, weight: .bold))
            .tracking(size * 0.11)
            .lineLimit(shrinks ? 1 : lineLimit)
            .minimumScaleFactor(shrinks ? 0.5 : 1)
            // A Button label centres its lines; a kicker that wraps stays flush left.
            .multilineTextAlignment(.leading)

            Capsule()
                .fill(ink)
                .frame(width: ruleWidth, height: SubjectMetrics.kickerRuleHeight)
        }
        .combinedAccessibilityRow(
            trailingCount > 0 ? "\(text), plus \(trailingCount) more" : text
        )
    }
}

// MARK: - Page header

/// In-page heading for a subject page (work, fandom, collection, queue, or
/// challenge) that starts straight under the navigation bar and shrinks into
/// the `.inline` bar on scroll (Rules › "Let iOS do it"; boards 04, 06, 15, 18,
/// 19, 24, 45).
///
/// Only a work's page supplies `fandomKicker` (board 19, rule I-18: fandom label
/// and short 16×2 rule in the fandom colour); all other caps-kicker header
/// blocks are retired.
struct SubjectPageHeading<Trailing: View>: View {
    enum Size {
        /// Large Title (34pt bold) when the heading stands alone.
        case standalone
        /// Title 1 (28pt bold) when artwork/avatar sits beside it or on condensed Work Detail (`WD-E-Mix`).
        case besideArtwork

        var font: Font {
            switch self {
            case .standalone: .largeTitle.bold()
            case .besideArtwork: .title.bold()
            }
        }
    }

    var fandomKicker: String?
    var fandomExtraCount: Int = 0
    var onFandomTap: (() -> Void)?
    /// Plain secondary label above the title when a subject names its kind
    /// without a caps-kicker rule (e.g. "Gift exchange" on board 45).
    var overline: String?
    let title: String
    var subtitle: String?
    var palette: SubjectPalette?
    var size: Size = .standalone
    var gutter: CGFloat = SubjectMetrics.gutter
    var hasTrailing = true
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fandomKicker, !fandomKicker.isEmpty, let palette {
                let kicker = SubjectKicker(
                    text: fandomKicker,
                    palette: palette,
                    trailingCount: fandomExtraCount,
                    size: 13,
                    ruleWidth: 16,
                    ruleSpacing: 6,
                    lineLimit: dynamicTypeSize.isAccessibilitySize ? 3 : 2
                )
                if let onFandomTap {
                    Button(action: onFandomTap) { kicker }
                        .buttonStyle(.plain)
                        .layoutFreeHitTarget(action: onFandomTap)
                        .accessibilityHint("Search this fandom on AO3")
                } else {
                    kicker
                }
            } else if let overline, !overline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(overline)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let isOneWord = !title.contains(where: \.isWhitespace)
            Text(title)
                .font(size.font)
                .monospacedDigit()
                .lineLimit(isOneWord ? 1 : nil)
                .minimumScaleFactor(isOneWord ? 0.6 : 1.0)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .subjectOwnHeadingScrollEffect()

            let trimmed = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, hasTrailing {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        subtitleText(trimmed).fixedSize()
                        Circle()
                            .fill(Color.secondary.opacity(0.4))
                            .frame(width: 4, height: 4)
                        trailing()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        subtitleText(trimmed).fixedSize(horizontal: false, vertical: true)
                        trailing()
                    }
                }
            } else if !trimmed.isEmpty {
                subtitleText(trimmed)
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasTrailing {
                trailing()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, gutter)
    }

    private func subtitleText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

extension SubjectPageHeading where Trailing == EmptyView {
    init(
        fandomKicker: String? = nil,
        fandomExtraCount: Int = 0,
        onFandomTap: (() -> Void)? = nil,
        overline: String? = nil,
        title: String,
        subtitle: String? = nil,
        palette: SubjectPalette? = nil,
        size: Size = .standalone,
        gutter: CGFloat = SubjectMetrics.gutter
    ) {
        self.init(
            fandomKicker: fandomKicker,
            fandomExtraCount: fandomExtraCount,
            onFandomTap: onFandomTap,
            overline: overline,
            title: title,
            subtitle: subtitle,
            palette: palette,
            size: size,
            gutter: gutter,
            hasTrailing: false,
            trailing: { EmptyView() }
        )
    }
}

/// Secondary fact row at the top of a pushed page whose title lives in the
/// system `.inline` navigation bar (boards 08, 38–41, 44). Renders nothing when
/// both `text` and `trailing` are empty.
struct SubjectPageFact<Trailing: View>: View {
    let text: String?
    var gutter: CGFloat = SubjectMetrics.gutter
    var hasTrailing = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, hasTrailing {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    factText(trimmed).fixedSize()
                    Spacer(minLength: 0)
                    trailing()
                }
                VStack(alignment: .leading, spacing: 6) {
                    factText(trimmed).fixedSize(horizontal: false, vertical: true)
                    trailing()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, gutter)
        } else if !trimmed.isEmpty {
            factText(trimmed)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, gutter)
        } else if hasTrailing {
            trailing()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, gutter)
        }
    }

    private func factText(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

extension SubjectPageFact where Trailing == EmptyView {
    init(
        _ text: String?,
        gutter: CGFloat = SubjectMetrics.gutter
    ) {
        self.init(
            text: text,
            gutter: gutter,
            hasTrailing: false,
            trailing: { EmptyView() }
        )
    }
}

// MARK: - Section header

/// Content screen section header (T-483): bold Title 3, sentence case, with a grey
/// count beside it and a trailing See All or action link ("Organise") only when
/// appropriate per the See All rule.
///
/// `onSeeAll` nil drops the trailing action link.
struct SectionRuleHeader: View {
    let title: String
    var count: Int?
    /// A count that is not a bare number: 1bn's "3 / 12", 1bv's "2,140 words", "98 · 2.1 GB".
    /// Wins over `count` when both are set.
    var countText: String?
    /// A quiet phrase after the count — 1i's "All queues 5 · Drag to reorder".
    var note: String?
    /// Optional subtle symbol after the count (e.g. `pin.fill` on Home's pinned collections).
    var trailingSymbol: String? = nil
    var trailingSymbolLabel: String? = nil
    /// Custom link title when everything fits or a specific action is provided, e.g. "Organise", "Edit".
    /// When nil and `onSeeAll` is non-nil, defaults to "See All".
    var actionTitle: String?
    var onSeeAll: (() -> Void)?
    /// A section with a page of its own (Home, Library): the title and a small grey
    /// chevron become one button that opens it. The trailing link stays as it was.
    var onOpen: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    if let onSeeAll {
                        actionButton(onSeeAll)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    heading
                    Spacer(minLength: 8)
                    if let onSeeAll {
                        actionButton(onSeeAll)
                    }
                }
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
    }

    @ViewBuilder
    private var heading: some View {
        if let onOpen {
            Button(action: onOpen) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    titleBlock
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SecondaryInkStyle(fallback: AnyShapeStyle(Color.secondary)))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutFreeHitTarget(action: onOpen)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("Opens this section")
        } else {
            titleBlock
        }
    }

    @ViewBuilder
    private var titleBlock: some View {
        // layoutPriority keeps a title that fits the proposal on one line beside
        // the count. "Summary" plus "6 words" at AX5 is that case, and a second
        // line is the writing editor's text viewport. A title wider than the
        // proposal still wraps — "Reading Queues" does not widen Home.
        let wraps = SectionHeaderLayout.titleWraps(dynamicTypeSize)
        let detailInk = SecondaryInkStyle(fallback: AnyShapeStyle(Color.secondary))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(wraps ? AccessibilitySoftBreak.opportunities(in: title) : title)
                .font(.title3.weight(.bold))
                // A List section header can supply its own grey foreground.
                .foregroundStyle(.primaryInk)
                .lineLimit(wraps ? nil : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)

            if let countText {
                Text(countText)
                    .font(.subheadline)
                    .foregroundStyle(detailInk)
                    .lineLimit(1)
            } else if let count {
                Text(count.formatted())
                    .font(.subheadline)
                    .foregroundStyle(detailInk)
                    .lineLimit(1)
            }

            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.footnote)
                    .foregroundStyle(detailInk)
                    .accessibilityLabel(trailingSymbolLabel ?? "")
                    .accessibilityHidden(trailingSymbolLabel == nil)
            }

            if let note {
                Text("· " + note)
                    .font(.subheadline)
                    .foregroundStyle(detailInk)
                    .lineLimit(1)
            }
        }
    }

    private func actionButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(actionTitle ?? "See All")
                .font(.body)
                .foregroundStyle(.accentInk)
        }
        .buttonStyle(.plain)
        .layoutFreeHitTarget(action: action)
        .accessibilityLabel("\(actionTitle ?? "See all") \(title)")
    }
}

// MARK: - Field label

/// The quiet uppercase label over a group of chips or rows — ON AO3,
/// RELATIONSHIP, CHARACTERS, TAGS, STATUS, QUEUES, MY TAGS. Spec 1a uses it a
/// dozen times.
///
/// Deliberately not `SubjectKicker`, which it resembles: a kicker is the
/// *subject's own name* in the subject's accent, under a rule, and there is one
/// per surface. This names a field, takes no colour, and repeats down the page.
/// Making them one type would mean the accent either leaking onto every field
/// heading or vanishing from the one place it means something.
struct SubjectFieldLabel: View {
    /// The spec draws this label at two sizes, and the difference is which side
    /// of a panel edge it sits on. Keeping them as one type with two
    /// calibrations rather than two near-identical types: they are the same
    /// element doing the same job, and a third uppercase label in this file
    /// would make choosing between them a coin toss.
    enum Style {
        /// Over a cluster of chips on the page — `600 10px`, `.1em` (spec 1a).
        case field
        /// Over a group of form rows — `600 11px`, `.07em`, and the wider
        /// leading it needs above a panel (spec 1ao and the ~50 form artboards).
        case formGroup

        var size: CGFloat {
            switch self {
            case .field: 10
            case .formGroup: 11
            }
        }

        /// CSS tracking is a fraction of the font size, so both of these are the
        /// spec's own em values resolved against `size`.
        var tracking: CGFloat {
            switch self {
            case .field: 10 * 0.10
            case .formGroup: 11 * 0.07
            }
        }
    }

    let text: String
    var style: Style = .field
    /// How many items the group holds, drawn as the spec's dimmer trailing
    /// figure. Shown only where the count is not obvious from the chips
    /// themselves — seven tags, say, rather than one relationship.
    var count: Int?
    /// A word qualifying the field rather than counting it ("private", on the
    /// user's own tags).
    var note: String?
    /// The hairline running to the trailing edge. Spec draws it on the sheet's
    /// stacked sections and leaves it off the chip clusters, which already read
    /// as separate blocks because their chips do.
    var hasRule = false

    var body: some View {
        HStack(spacing: 8) {
            Text(text.uppercased())
                .font(.system(size: style.size, weight: .semibold))
                .tracking(style.tracking)
                .foregroundStyle(.secondary)
            if let count {
                Text(count.compactCount)
                    .font(.system(size: style.size))
                    .monospacedDigit()
                    .foregroundStyle(Color.secondary.opacity(0.6))
            }
            if let note {
                Text(note)
                    .font(.system(size: style.size))
                    .foregroundStyle(Color.secondary.opacity(0.6))
            }
            if hasRule {
                Rectangle()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(height: 0.5)
                    .frame(maxWidth: .infinity)
            }
        }
        .lineLimit(1)
        .combinedAccessibilityRow(accessibilityText)
    }

    private var accessibilityText: String {
        var spoken = text
        if let count {
            spoken += ", \(count.formatted())"
        }
        if let note {
            spoken += ", \(note)"
        }
        return spoken
    }
}

// MARK: - Stat strip

/// The four-cell divided figure strip under a page header — works, filters,
/// pages, current page on search results; read/unread/hours elsewhere. One
/// cell is optionally highlighted in the subject accent (spec: the live page).
struct SubjectStatStrip: View {
    struct Cell: Identifiable {
        let id = UUID()
        let value: String
        let label: String
        /// Takes the subject's accent — for the one cell that answers "where am
        /// I" rather than "how big is this" (the live page, in spec 1k).
        var isHighlighted: Bool = false
        /// A colour of the cell's own, overriding both the default and the
        /// highlight. Spec 1a tints Rating and Warnings by what they *say* —
        /// green for General and No Warnings, red for Explicit — which is a
        /// different axis from the subject's hue and cannot come from it.
        var tint: Color?
        /// What VoiceOver reads instead of the printed value and label. The
        /// default reading is the two run together, which is right while both
        /// are words ("3,216 works"). It is useless where the cell abbreviates
        /// to fit — "G RATING", "F/M CATEGORY" — so a cell that shortens its
        /// value states the long form here.
        var accessibilityText: String?
        /// What the cell does when tapped, for the one cell in a strip that is
        /// a way in rather than a figure. Spec 1a's COMMENTS cell is accented
        /// and carries a glyph for exactly this reason; the other three in that
        /// strip are counts and stay inert.
        var action: (() -> Void)?

        init(
            value: String,
            label: String,
            isHighlighted: Bool = false,
            tint: Color? = nil,
            accessibilityText: String? = nil,
            action: (() -> Void)? = nil
        ) {
            self.value = value
            self.label = label
            self.isHighlighted = isHighlighted
            self.tint = tint
            self.accessibilityText = accessibilityText
            self.action = action
        }
    }

    let cells: [Cell]
    let palette: SubjectPalette

    var body: some View {
        SubjectStatStripContent(cells: cells, palette: palette)
            .dynamicTypeSize(.xSmall ... .accessibility2)
    }
}

private struct SubjectStatStripContent: View {
    let cells: [SubjectStatStrip.Cell]
    let palette: SubjectPalette

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var valueSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 9

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize, cells.count > 2 {
                // Four across cut the labels at the accessibility sizes ("WARNIN…", "CATEGO…",
                // "COMME…"): two to a row.
                VStack(spacing: 0) {
                    ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { start in
                        if start > 0 {
                            Rectangle()
                                .fill(themeManager.appTheme.glassStroke(0.13))
                                .frame(height: 0.5)
                        }
                        row(Array(cells[start ..< min(start + 2, cells.count)]))
                    }
                }
            } else {
                row(cells)
            }
        }
        // The same ground the form panels use — shape #13 in the inventory, 35
        // artboards. One definition so a figure strip and a form card on the
        // same screen cannot end up half a point apart.
        .subjectPanel()
    }

    private func row(_ cells: [SubjectStatStrip.Cell]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.element.id) { index, cell in
                if index > 0 {
                    Rectangle()
                        .fill(themeManager.appTheme.glassStroke(0.13))
                        .frame(width: 0.5)
                }
                cellBody(cell)
            }
        }
    }

    /// A cell with an action becomes a real button; the rest stay inert text, so
    /// a strip of four counts does not announce four buttons to VoiceOver.
    @ViewBuilder
    private func cellBody(_ cell: SubjectStatStrip.Cell) -> some View {
        // 1a: the one cell that goes somewhere looks it — app-colour label and a
        // chevron on the figure; the counts beside it stay plain. A tap target is
        // the app colour, not the subject's.
        let opens = cell.action != nil
        let figure = VStack(spacing: 5) {
            HStack(spacing: 3) {
                Text(cell.value)
                    .font(.system(size: valueSize, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if opens {
                    Image(systemName: "chevron.right")
                        .font(.system(size: labelSize, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(
                cell.tint ?? (opens ? themeManager.accentInk : cell.isHighlighted ? palette.accentOnFill : Color.primary)
            )
            Text(cell.label.uppercased())
                .font(.system(size: labelSize))
                .tracking(labelSize * 0.07)
                .foregroundStyle(opens ? AnyShapeStyle(themeManager.accentInk) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())

        if let action = cell.action {
            Button(action: action) { figure }
                .buttonStyle(.plain)
                .combinedAccessibilityRow(cell.accessibilityText ?? "\(cell.value) \(cell.label)")
                .accessibilityAddTraits(.isButton)
        } else {
            figure
                .combinedAccessibilityRow(cell.accessibilityText ?? "\(cell.value) \(cell.label)")
        }
    }
}

// MARK: - Progress ring

/// The read-progress ring: 68pt, 5pt stroke, percentage over a state word.
/// Replaces the bar-plus-label pair on every work surface — the spec puts it in
/// the middle of a cover card, against the chapter line on the Home hero, and
/// at the leading edge of a ledger row, at three sizes but always this shape.
struct WorkProgressRing: View {
    /// 0…1. Values outside the range are clamped by the caller's own accessor.
    let progress: Double
    /// The word under the percentage — "Reading", "Finished". Nil drops it, for
    /// a ring with no reading to report and for sizes too small to set two lines
    /// of type inside.
    var state: String?
    var diameter: CGFloat = SubjectMetrics.ringDiameter
    /// Drawn in the subject's accent on a neutral surface; white on a card that
    /// already carries the subject's wash (which is most of them).
    var tint: Color?

    @Environment(ThemeManager.self) private var themeManager

    private var clamped: Double { min(1, max(0, progress)) }
    private var percent: Int { Int((clamped * 100).rounded()) }
    private var stroke: CGFloat { max(2.5, diameter * SubjectMetrics.ringStroke / SubjectMetrics.ringDiameter) }

    private var trackColor: Color {
        themeManager.appTheme.isDarkFamily ? Color.black.opacity(0.30) : Color.black.opacity(0.12)
    }

    private var progressColor: Color {
        if let tint { return tint }
        return themeManager.appTheme.isDarkFamily ? .white : Color.primary.opacity(0.8)
    }

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(trackColor, lineWidth: stroke)
            Circle()
                .inset(by: stroke / 2)
                .trim(from: 0, to: clamped)
                .stroke(progressColor, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(unlessReduced: .smooth, value: clamped)
            VStack(spacing: 1) {
                // An unread work has nothing to report: an empty ring, not a
                // "0%" that reads like a session that never happened.
                if percent > 0 || state != nil {
                    Text("\(percent)%")
                        .font(.system(size: diameter * 15 / 68, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                if let state {
                    Text(state.uppercased())
                        .font(.system(size: diameter * 8 / 68, weight: .semibold))
                        .tracking(diameter * 0.09 * 8 / 68)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(stroke + 2)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reading progress")
        .accessibilityValue(
            state.map { "\(percent) percent, \($0)" } ?? (percent > 0 ? "\(percent) percent" : "Not started")
        )
    }
}

extension View {
    /// Greys a work's card while it downloads, the way the Home Screen dims an
    /// app that is installing (owner, 2026-10-01). The cover bar or Resume ring
    /// inside shows how far it has got. Nil (no library copy) does nothing.
    func downloadDimmed(_ work: SavedWork?) -> some View {
        modifier(DownloadDimming(work: work))
    }
}

private struct DownloadDimming: ViewModifier {
    let work: SavedWork?
    @Environment(DownloadQueue.self) private var downloads

    func body(content: Content) -> some View {
        let dimmed = work.map(downloads.isDownloading) ?? false
        content
            .saturation(dimmed ? 0 : 1)
            .brightness(dimmed ? -0.12 : 0)
            .animation(unlessReduced: .easeInOut(duration: 0.25), value: dimmed)
    }
}

// MARK: - Chips

/// The redesign's chip. There are two shapes and they mean different things —
/// getting them the same way round is the whole point of this type:
///
/// - **Rounded rect** (`.neutral` / `.tinted` / `.dashed`, radius 8) *states*
///   something: an active filter, a tag on an expanded row. Spec 1k.
/// - **Pill** (`.pill`, fully round) *offers* something: a quick filter you can
///   tap on and off. Spec 1c and 1ad.
///
/// So a Library quick-filter row is pills and a results filter summary is rects,
/// and neither should be "fixed" to match the other.
///
/// `.dashed` is the spec's "add one" affordance (`+ Tag`, `Filter`) — the only
/// chip that is an invitation rather than a statement.
struct SubjectChip: View {
    enum Style: Equatable {
        case neutral
        case tinted
        case dashed
        /// A tappable quick filter. Selected takes the app colour as a solid
        /// fill, per spec 1ad's "All 4" chip.
        case pill(isSelected: Bool)
    }

    let text: String
    var style: Style = .neutral
    var systemImage: String?
    /// A trailing glyph the caller can tap through — the × on an active filter.
    var trailingImage: String?
    var palette: SubjectPalette?
    var fontWeight: Font.Weight?
    var horizontalPadding: CGFloat?
    var verticalPadding: CGFloat?

    @Environment(\.accentFill) private var fill
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var leadingImageSize: CGFloat = 11
    @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption2) private var trailingImageSize: CGFloat = 10

    private var theme: ReaderTheme { themeManager.appTheme }

    /// A chip is something the user taps or sets, so its colour is the app's — a
    /// `palette` here only says which subject the chip sits on, never what colour
    /// it is. `effectiveTint` (not `palette.tint`) so a change of accent redraws.
    private var controlFill: Color { palette == nil ? fill : themeManager.effectiveTint }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: leadingImageSize, weight: .semibold))
            }
            Text(text)
                .font(.system(size: textSize, weight: fontWeight ?? (style == .tinted ? .medium : .regular)))
                .monospacedDigit()
                // A tag is read whole or not at all: at the accessibility sizes one line cut
                // "No Archive Warnings Apply" to "No Archive Warnin…".
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            if let trailingImage {
                Image(systemName: trailingImage)
                    .font(.system(size: trailingImageSize, weight: .semibold))
                    .opacity(0.75)
            }
        }
        .padding(.horizontal, horizontalPadding ?? (isPill ? 14 : 11))
        .padding(.vertical, verticalPadding ?? (isPill ? 7 : 6))
        .foregroundStyle(foreground)
        .background(background)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(style == .pill(isSelected: true) ? .isSelected : [])
    }

    private var isPill: Bool {
        if case .pill = style { return true }
        return false
    }

    private var foreground: Color {
        switch style {
        case .neutral: .primary
        case .tinted: theme.accentInk(for: controlFill)
        case .dashed: .secondary
        case .pill(let isSelected):
            // A filled pill needs a foreground picked for its own fill, not for
            // the page — `onEffectiveTint`'s problem, solved the same way: from
            // the fill's luminance rather than from a per-theme case.
            isSelected
                ? ThemeManager.label(on: controlFill)
                : .primary
        }
    }

    @ViewBuilder
    private var background: some View {
        let shape = SubjectMetrics.controlShape(dynamicTypeSize)
        switch style {
        case .neutral:
            shape
                .fill(theme.glassFill(0.09))
                .overlay(shape.strokeBorder(theme.glassStroke(0.14), lineWidth: 0.5))
        case .tinted:
            shape
                .fill(controlFill.opacity(theme.isDarkFamily ? 0.24 : 0.16))
                .overlay(
                    shape.strokeBorder(
                        controlFill.opacity(theme.isDarkFamily ? 0.50 : 0.40),
                        lineWidth: 0.5
                    )
                )
        case .dashed:
            shape
                .strokeBorder(
                    theme.glassStroke(0.26),
                    style: StrokeStyle(lineWidth: 0.5, dash: [3, 3])
                )
        case .pill(let isSelected):
            Capsule()
                .fill(isSelected
                    ? AnyShapeStyle(controlFill)
                    : AnyShapeStyle(theme.glassFill()))
        }
    }
}

// MARK: - Floating chrome

/// A 34pt circular glass button — the redesign's back, filter, select and
/// overflow controls, which float over the wash rather than sitting in a bar.
///
/// `isAccented` gives it the reader's accent, for the one control on a screen
/// that is the point of it (Filter on results, + on a queue).
struct GlassCircleButton<Label: View>: View {
    var isAccented: Bool = false
    /// Rides the top-trailing corner — the active-filter count in spec 1k.
    var badge: String?
    /// Spoken name for the control. Carried as a parameter rather than left to
    /// the call site, because attaching `.accessibilityLabel` outside the button
    /// changes its concrete view type.
    /// Named `accessibilityName` rather than `accessibilityLabel` so it never
    /// reads as a shadow of the view modifier of that name.
    var accessibilityName: String
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentFill) private var fill
    @Environment(\.accentInk) private var ink
    @ScaledMetric(relativeTo: .caption2) private var badgeFontSize: CGFloat = 9.5

    var body: some View {
        let theme = themeManager.appTheme
        let accent = fill
        Button(action: action) {
            label()
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isAccented ? ink : Color.primary)
                .frame(width: SubjectMetrics.chromeButton, height: SubjectMetrics.chromeButton)
                .background {
                    Circle()
                        .fill(isAccented ? accent.opacity(0.30) : theme.glassFill())
                        .overlay(
                            Circle().strokeBorder(
                                isAccented ? accent.opacity(0.60) : theme.glassStroke(),
                                lineWidth: 0.5
                            )
                        )
                }
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Text(badge)
                            .font(.system(size: badgeFontSize, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(theme.cardBackdrop)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(accent))
                            .overlay(Capsule().strokeBorder(theme.cardBackdrop, lineWidth: 1.5))
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .buttonStyle(.plain)
        .minimumHitTarget()
        .accessibilityLabel(accessibilityName)
    }
}

// MARK: - Wash background

/// The one wash geometry shared by every page entitled to an identity wash.
enum SubjectWashGeometry {
    static let height: CGFloat = 380
    static let locations: [Double] = [0, 0.35, 0.65, 1]

    static func opacities(for theme: ReaderTheme) -> [Double] {
        switch theme {
        case .light: [0.20, 0.12, 0.05, 0]
        case .sepia: [0.14, 0.10, 0.05, 0]
        case .dark: [0.36, 0.24, 0.12, 0]
        case .oled: [0.40, 0.28, 0.14, 0]
        }
    }

    struct ScrollSample: Equatable {
        let offset: CGFloat
        let hasTopInset: Bool
    }

    static func scrollSample(from geometry: ScrollGeometry) -> ScrollSample? {
        guard geometry.contentSize.width <= geometry.containerSize.width + 1 else {
            return nil
        }
        return ScrollSample(
            offset: max(0, geometry.contentOffset.y + geometry.contentInsets.top),
            hasTopInset: geometry.contentInsets.top > 0
        )
    }

    static func resolvedOffset(from old: ScrollSample?, to new: ScrollSample?) -> CGFloat? {
        guard let new else { return nil }
        let movedVertically = if let old { old.offset != new.offset } else { false }
        guard movedVertically || new.offset > 0 || new.hasTopInset else { return nil }
        return new.offset
    }
}

private struct SubjectWashedScreenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ScreenTintKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// True anywhere inside a screen whose background is a subject wash.
    ///
    /// `cardList()` reads it and stops painting its own flat `cardBackdrop`.
    /// Every washed `List` on this branch applies `.cardList()` first and the
    /// wash second, which puts that opaque fill *closer to the list* than the
    /// wash — `.background` stacks backwards — so it covered the wash outright.
    /// The screen then looked exactly as it had before the wash was added,
    /// which is why five of them shipped that way without anyone noticing.
    var isOnSubjectWash: Bool {
        get { self[SubjectWashedScreenKey.self] }
        set { self[SubjectWashedScreenKey.self] = newValue }
    }

    /// The washed screen's tint as a concrete colour, for the few places that
    /// cannot inherit `.tint` — swipe action buttons are grey without an
    /// explicit one. Nil off a washed screen: fall back to the app tint.
    var screenTint: Color? {
        get { self[ScreenTintKey.self] }
        set { self[ScreenTintKey.self] = newValue }
    }

    /// Reports vertical scroll distance from top to the enclosing `SubjectWash`.
    /// Cleared on secondary panes and inside `CardList` so only the primary
    /// vertical scroll container drives the wash.
    @Entry var subjectWashScroll: ((CGFloat) -> Void)?
}

/// Paints the one subject wash behind a screen's content, full-bleed under the
/// status bar. It always resolves to the plain content ground at 380 points.
private struct SubjectWash: ViewModifier {
    let palette: SubjectPalette
    /// How far the page has moved: the boards draw the wash in the page, so it
    /// leaves with the content and the title shrinks into a plain bar.
    @State private var scrolled: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(alignment: .top) {
                palette.wash
                    .frame(height: SubjectWashGeometry.height)
                    .offset(y: -scrolled)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea()
            }
            .background(palette.theme.contentBackdrop.ignoresSafeArea())
            // Announced downwards, not just painted: the content this wraps is
            // usually a `cardList()` List, whose own opaque backdrop would sit
            // in front of everything here. Reaching it needs the environment —
            // a modifier cannot look at what it has already been applied to.
            .environment(\.isOnSubjectWash, true)
            .environment(\.subjectWashScroll) { scrolled = max(0, $0) }
            .screenTint(palette)
    }
}

extension View {
    /// The full-bleed gradient a subject's own screen sits on.
    func subjectWash(_ palette: SubjectPalette) -> some View {
        modifier(SubjectWash(palette: palette))
    }

    /// Reinforces the app-control tint inside a subject wash. The concrete
    /// environment colour remains necessary for swipe actions, which otherwise
    /// render grey instead of inheriting SwiftUI's tint. The fill is the reader's
    /// accent, observed from `ThemeManager`, never the subject's identity colour.
    func screenTint(_ palette: SubjectPalette) -> some View {
        modifier(ScreenControlTint(theme: palette.theme))
    }

    /// The label on a `.borderedProminent` / `.glassProminent` button: black or
    /// white against the tint the fill actually uses (the screen's, else the
    /// app's), instead of the system's white on every fill.
    func prominentLabel() -> some View {
        modifier(ProminentLabel())
    }

    /// The filled Done control used by iPhone sheets.
    func sheetConfirmStyle() -> some View {
        #if os(iOS)
        buttonStyle(.accentGlassProminent)
        #else
        self
        #endif
    }
}

private struct ScreenControlTint: ViewModifier {
    let theme: ReaderTheme
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let fill = themeManager.effectiveTint
        content
            .accentTint(fill, on: theme)
            .environment(\.screenTint, fill)
    }
}

private struct ProminentLabel: ViewModifier {
    @Environment(\.accentFill) private var fill
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.foregroundStyle(AccentProminentButtonStyle.labelColor(on: fill, isEnabled: isEnabled))
    }
}
