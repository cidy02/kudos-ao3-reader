import SwiftUI
import Testing
@testable import Kudos

struct SubjectPaletteTests {
    /// The bug this exists for: every tab-scoped screen used to hand the palette
    /// `effectiveTint.hueComponent` and nothing else, so two accents that shared a
    /// hue — a dusty rose and a hot pink — produced byte-identical washes. Spec
    /// 1m's rule is that the wash *is* the chosen colour, so they must not.
    @Test func twoAccentsSharingAHueDoNotWashTheSame() {
        let muted = Color(hue: 0.95, saturation: 0.22, brightness: 0.62)
        let vivid = Color(hue: 0.95, saturation: 1.0, brightness: 1.0)

        for theme in [ReaderTheme.dark, .oled, .light, .sepia] {
            let mutedStops = SubjectPalette(color: muted, theme: theme).washStops
            let vividStops = SubjectPalette(color: vivid, theme: theme).washStops
            #expect(mutedStops.first?.color != vividStops.first?.color, "\(theme)")
        }
    }

    /// And what reaches the wash is the colour itself at reduced alpha, rather
    /// than a saturation/brightness pair sharing its hue. Alpha subtracts how
    /// much of a colour is present; substitution changes which colour it is.
    @Test func pickedAndDerivedWashesReachTheBoardStops() throws {
        let picked = try #require(Color(hex: "#257784"))
        let hue = 188.0 / 360
        let derived = Color(hue: hue, saturation: 0.72, brightness: 0.52)
        let expected: [(ReaderTheme, [Double])] = [
            (.light, [0.20, 0.12, 0.05, 0]),
            (.sepia, [0.14, 0.10, 0.05, 0]),
            (.dark, [0.36, 0.24, 0.12, 0]),
            (.oled, [0.40, 0.28, 0.14, 0]),
        ]
        for (theme, opacities) in expected {
            let pickedStops = SubjectPalette(color: picked, theme: theme).washStops
            let derivedStops = SubjectPalette(hue: hue, theme: theme).washStops
            #expect(pickedStops.map(\.color) == opacities.map { picked.opacity($0) }, "\(theme)")
            #expect(derivedStops.map(\.color) == opacities.map { derived.opacity($0) }, "\(theme)")
            #expect(pickedStops.map(\.location) == [0, 0.35, 0.65, 1])
        }
    }

    @Test func boardKickerTonesKeepTheSubjectHue() {
        let hue = 188.0 / 360
        let light = SubjectPalette(hue: hue, theme: .light)
        #expect(light.kickerInk == light.accent)

        let expected: [(ReaderTheme, String)] = [
            (.sepia, "#2C656D"), (.dark, "#70CDDB"), (.oled, "#70CDDB"),
        ]
        for (theme, hex) in expected {
            let ink = SubjectPalette(hue: hue, theme: theme).kickerInk
            #expect(ink.hexString == hex)
            #expect(ink.contrastRatio(on: theme.contentBackdrop) >= 4.5)
            #expect(ink.contrastRatio(on: theme.cardSurface) >= 4.5)
        }
    }

    @Test func yellowOnSepiaAndBlueOnDarkKeepSmallLabelsLegible() {
        let examples: [(ReaderTheme, Double)] = [(.sepia, 60), (.dark, 240), (.oled, 240)]
        for (theme, hue) in examples {
            let ink = SubjectPalette(hue: hue / 360, theme: theme).kickerInk
            #expect(ink.contrastRatio(on: theme.cardSurface) >= 4.5)
        }
    }

    @Test func sepiaSubjectAccentTextClearsContrastForYellowHues() {
        for hue in [60.0, 65, 75] {
            let accent = SubjectPalette(hue: hue / 360, theme: .sepia).accent
            #expect(accent.contrastRatio(on: ReaderTheme.sepia.cardSurface) >= 4.5)
        }
    }

    /// The final transparent stop lets a wash resolve into whichever page ground
    /// the owning screen selected.
    @Test func theWashEndsTransparentOnBothPaths() {
        for theme in [ReaderTheme.dark, .oled, .light, .sepia] {
            let picked = SubjectPalette(color: .purple, theme: theme).washStops
            let derived = SubjectPalette(hue: 0.75, theme: theme).washStops
            #expect(picked.last?.color == Color.purple.opacity(0), "\(theme)")
            #expect(derived.last?.location == 1)
            #expect(picked.last?.location == 1)
        }
    }

    /// A fandom or a queue has no chosen colour — its hue comes from its name —
    /// so those keep the tuned saturation/brightness table that makes a gold
    /// fandom and a violet queue read at the same weight.
    @Test func aDerivedHueKeepsTheTunedTable() {
        let stops = SubjectPalette(hue: 0.58, theme: .dark).washStops
        let asPicked = SubjectPalette(
            color: Color(hue: 0.58, saturation: 1, brightness: 1), theme: .dark
        ).washStops
        #expect(stops.first?.color != asPicked.first?.color)
    }

    /// Both paths lay their stops at the spec's own positions.
    @Test func bothPathsUseTheSameStopPositions() {
        let picked = SubjectPalette(color: .orange, theme: .dark).washStops.map(\.location)
        let derived = SubjectPalette(hue: 0.1, theme: .dark).washStops.map(\.location)
        #expect(picked == derived)
        #expect(picked.map(Double.init) == SubjectWashGeometry.locations)
    }
}
