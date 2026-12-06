import SwiftUI

extension ReaderTheme {
    /// Mixes against `cardBackdrop` — the app's page, not the reader's ground.
    /// A named accent uses its one Dark/OLED step on both of those themes, and
    /// its `sepiaInkHex` step on Sepia (which keeps the fill itself where it
    /// already clears 4.5:1 on Sepia's surfaces). Sepia's default also uses the
    /// board's red ink on dark paper when the reader has an independent theme.
    /// A custom colour still mixes toward white on Dark/OLED and stays unchanged
    /// on Light and Sepia.
    ///
    /// Custom mixes use the iOS Dark canvas (#16161B); Android uses #0B0B0D.
    func accentInk(for tint: Color) -> Color {
        switch self {
        case .dark, .oled:
            let hex = tint.hexString
            let accent = ThemeManager.isLegacyUnchosenAccent(hex) ? AppAccent.ao3Red : AppAccent.named(hex: hex)
            if let named = accent,
               let step = Color(hex: named.darkInkHex) {
                return step
            }
            return tint.readable(on: cardBackdrop)
        case .sepia:
            if let named = AppAccent.named(hex: tint.hexString),
               let step = Color(hex: named.sepiaInkHex) {
                return step
            }
            return tint
        case .light:
            return tint
        }
    }
}

private struct AccentFillKey: EnvironmentKey {
    static let defaultValue: Color = .accentColor
}

private struct AccentInkKey: EnvironmentKey {
    static let defaultValue: Color = .accentColor
}

private struct PrimaryInkKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct SecondaryInkKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct InkColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .light
}

extension EnvironmentValues {
    /// The original accent, independently of the readable tint used by text.
    var accentFill: Color {
        get { self[AccentFillKey.self] }
        set { self[AccentFillKey.self] = newValue }
    }

    var accentInk: Color {
        get { self[AccentInkKey.self] }
        set { self[AccentInkKey.self] = newValue }
    }

    fileprivate var primaryInk: Color? {
        get { self[PrimaryInkKey.self] }
        set { self[PrimaryInkKey.self] = newValue }
    }

    /// Theme-routed secondary ink (`nil` keeps the system's `.secondary`).
    var secondaryInk: Color? {
        get { self[SecondaryInkKey.self] }
        set { self[SecondaryInkKey.self] = newValue }
    }

    fileprivate var inkColorScheme: ColorScheme {
        get { self[InkColorSchemeKey.self] }
        set { self[InkColorSchemeKey.self] = newValue }
    }
}

struct AccentInkStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color { environment.accentInk }
}

extension ShapeStyle where Self == AccentInkStyle {
    static var accentInk: AccentInkStyle { AccentInkStyle() }
}

struct AccentFillStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color { environment.accentFill }
}

extension ShapeStyle where Self == AccentFillStyle {
    static var accentFill: AccentFillStyle { AccentFillStyle() }
}

/// Secondary text ink routed through the theme, with native secondary ink in
/// Light and on surfaces that override the scheme.
struct SecondaryInkStyle: ShapeStyle {
    var fallback = AnyShapeStyle(.secondary)

    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        if let color = Self.themeInk(
            environment.secondaryInk, scheme: environment.colorScheme, inkScheme: environment.inkColorScheme
        ) {
            return AnyShapeStyle(color)
        }
        return fallback
    }

    /// Sepia's brown is measured against its cream page; a card that forces a dark
    /// scheme (the cover-wearing cards) keeps the system grey, which stays readable
    /// there (seen 2026-11-17: the brown byline measured 2.6:1 on the Resume card).
    static func themeInk(_ ink: Color?, scheme: ColorScheme, inkScheme: ColorScheme) -> Color? {
        scheme == inkScheme ? ink : nil
    }
}

extension ShapeStyle where Self == SecondaryInkStyle {
    static var secondaryInk: SecondaryInkStyle { SecondaryInkStyle() }
}

/// Like `Color.primary`, this can override a List's section header style.
/// The app and reader supply their primary ink through the same environment.
struct PrimaryInkStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        guard environment.colorScheme == environment.inkColorScheme else { return .primary }
        return environment.primaryInk ?? .primary
    }
}

extension ShapeStyle where Self == PrimaryInkStyle {
    static var primaryInk: PrimaryInkStyle { PrimaryInkStyle() }
}

private struct AccentFill: ViewModifier {
    @Environment(\.accentFill) private var fill

    func body(content: Content) -> some View { content.tint(fill) }
}

extension View {
    /// Install both roles wherever a screen or sheet chooses an accent.
    func accentTint(_ tint: Color, on theme: ReaderTheme) -> some View {
        let ink = theme.accentInk(for: tint)
        return self.tint(ink)
            .environment(\.accentInk, ink)
            .environment(\.accentFill, tint)
            .themeInk(primary: theme.appPrimaryInk, secondary: theme.appSecondaryInk, scheme: theme.colorScheme)
    }

    /// Page chrome shares the EPUB's paper and its text tones.
    func readerPaperInk(_ page: ReaderPageColors) -> some View {
        themeInk(
            primary: page.isCustom || page.appearanceTheme == .light ? nil : page.text,
            secondary: page.isCustom ? nil : page.appearanceTheme.secondaryTextColor,
            scheme: page.colorScheme
        )
    }

    private func themeInk(primary: Color?, secondary: Color?, scheme: ColorScheme) -> some View {
        // Tertiary captions also use ink2: the board has two text tones, and
        // SwiftUI's automatic opacity would make those captions too faint.
        // Keep symbols monochrome by default: a multi-style foregroundStyle
        // otherwise implies .palette and breaks UIKit bar and tab-bar tinting.
        symbolRenderingMode(.monochrome)
            .foregroundStyle(
                .primaryInk, SecondaryInkStyle(fallback: AnyShapeStyle(Color.secondary)),
                SecondaryInkStyle(fallback: AnyShapeStyle(Color.primary.tertiary))
            )
            .environment(\.primaryInk, primary)
            .environment(\.secondaryInk, secondary)
            .environment(\.inkColorScheme, scheme)
    }

    /// Opt a filled control back into the exact accent; text inherits readable tint.
    func accentFill() -> some View { modifier(AccentFill()) }
}

/// Prominent button style tinted with the app's accent fill (or an explicit
/// override) whose label ink is applied *inside* `configuration.label`.
///
/// Two reasons this cannot be `.buttonStyle(.borderedProminent)` plus an outer
/// `.prominentLabel()`:
/// 1. On iOS 26, `UINavigationBar` prominent platters ignore outer
///    `.foregroundStyle` on a `Button` and fall back to black in Dark mode (and
///    white in Light, even on a light custom accent). Styling
///    `configuration.label` places the ink inside the platter so it wins.
/// 2. `View.themeInk` installs `.foregroundStyle(.primaryInk, …)` at the root,
///    which overrides `.borderedProminent`'s automatic white label in content
///    views (black in Light, dark brown in Sepia) unless the label sets its own
///    ink from `ThemeManager.label(on:)`.
struct AccentProminentButtonStyle: PrimitiveButtonStyle {
    enum Surface {
        case bordered
        #if os(iOS)
        case glass
        #endif
    }

    var surface: Surface = .bordered
    var tint: Color?

    @Environment(\.accentFill) private var accentFill
    @Environment(\.accentInk) private var accentInk
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        switch surface {
        case .bordered:
            let fill = tint ?? accentFill
            let labelColor = Self.labelColor(on: fill, isEnabled: isEnabled)
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
                    .foregroundStyle(labelColor)
            }
            .buttonStyle(.borderedProminent)
            .tint(fill)
        #if os(iOS)
        case .glass:
            // Preserve `.glassProminent`'s inherited tint (`accentInk`) so
            // iPhone sheet confirm controls keep their exact fill across
            // themes; only the inner label ink is computed from that fill.
            let fill = tint ?? accentInk
            let labelColor = Self.labelColor(on: fill, isEnabled: isEnabled)
            let button = Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
                    .foregroundStyle(labelColor)
            }
            .buttonStyle(.glassProminent)
            if let tint {
                button.tint(tint)
            } else {
                button
            }
        #endif
        }
    }

    static func labelColor(on fill: Color, isEnabled: Bool) -> Color {
        guard isEnabled else {
            #if os(iOS)
            return Color(.secondaryLabel)
            #else
            return .secondary
            #endif
        }
        return ThemeManager.label(on: fill)
    }
}

extension PrimitiveButtonStyle where Self == AccentProminentButtonStyle {
    /// Filled `.borderedProminent` button using `@Environment(\.accentFill)`
    /// with contrasting inner label ink in toolbars and content.
    static var accentProminent: AccentProminentButtonStyle {
        AccentProminentButtonStyle()
    }

    /// Filled `.borderedProminent` button with an explicit fill colour and
    /// contrasting inner label ink.
    static func accentProminent(tint: Color) -> AccentProminentButtonStyle {
        AccentProminentButtonStyle(tint: tint)
    }

    #if os(iOS)
    /// Filled `.glassProminent` button that keeps its inherited tint
    /// (`@Environment(\.accentInk)`) and applies contrasting inner label ink
    /// computed from that fill (iPhone sheet confirm controls).
    static var accentGlassProminent: AccentProminentButtonStyle {
        AccentProminentButtonStyle(surface: .glass)
    }
    #endif
}

#if os(iOS)
/// Scope sheets choose the app palette instead of inheriting their presenter's subject colour.
struct ScopeSurfaceAccent: ViewModifier {
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        content.accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
    }
}
#endif
