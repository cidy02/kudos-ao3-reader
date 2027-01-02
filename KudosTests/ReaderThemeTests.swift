import SwiftUI
import Testing
@testable import Kudos

struct ReaderThemeTests {
    @Test func allFourAppearancesArePresent() {
        #expect(ReaderTheme.allCases == [.light, .sepia, .dark, .oled])
    }

    @Test func oledIsTruePitchBlack() {
        #expect(ReaderTheme.oled.backgroundHex == "#000000")
        #expect(ReaderTheme.oled.backgroundColor == .black)
        #expect(ReaderTheme.oled.appBaseBackground == .black)
        #expect(ReaderTheme.oled.colorScheme == .dark)
    }

    /// The app shell's Dark background must be the exact same token as the reader's
    /// Dark background — not a separately hand-typed value that could drift.
    @Test func darkAppBackgroundReusesReaderBackgroundToken() {
        #expect(ReaderTheme.dark.appBaseBackground == ReaderTheme.dark.backgroundColor)
    }

    /// Dark's app background must no longer be the system's near-black default —
    /// it should be the reader's lighter background instead, and match `backgroundHex`.
    @Test func darkAppBackgroundIsLighterThanOLEDBlack() {
        #expect(ReaderTheme.dark.appBaseBackground != .black)
        #expect(ReaderTheme.dark.backgroundHex == "#16161B")
        #expect(ReaderTheme.dark.backgroundColor.hexString == ReaderTheme.dark.backgroundHex)
    }

    /// Cards/rows must stay visually distinct from their backdrop in both dark
    /// appearances, so content never reads as an undifferentiated black rectangle.
    @Test func darkAndOLEDKeepElevatedSurfacesDistinctFromTheBase() {
        for theme in [ReaderTheme.dark, .oled] {
            #expect(theme.appElevatedBackground != nil)
            #expect(theme.appElevatedBackground != theme.appBaseBackground)
        }
    }

    @Test func lightHasNoCustomAppSurfaces() {
        #expect(ReaderTheme.light.appBaseBackground == nil)
        #expect(ReaderTheme.light.appElevatedBackground == nil)
        #expect(ReaderTheme.light.appPrimaryInk == nil)
        // The one Light ink of its own: the system grey is too faint on white.
        #expect(ReaderTheme.light.appSecondaryInk?.hexString == "#636366")
        #expect(ReaderTheme.light.appSeparator == nil)
    }

    @Test func appCanvasCardsAndInkMatchTheThemesBoard() throws {
        let expected: [(theme: ReaderTheme, canvas: String, card: String, ink: String, muted: String)] = [
            (.sepia, "#FBF0D9", "#F1E3C5", "#2E241B", "#6B645A"),
            (.dark, "#16161B", "#222228", "#F2F2F7", "#AEAEB2"),
            (.oled, "#000000", "#1C1C1E", "#F2F2F7", "#AEAEB2"),
        ]
        let sepiaSeparator = try #require(Color(hex: "#3C280A"))
        for row in expected {
            let theme = row.theme
            #expect(theme.contentBackdrop.hexString == row.canvas)
            #expect(theme.cardBackdrop.hexString == row.canvas)
            #expect(theme.appBaseBackground?.hexString == row.canvas)
            #expect(theme.cardSurface.hexString == row.card)
            #expect(theme.appElevatedBackground?.hexString == row.card)
            #expect(theme.appPrimaryInk?.hexString == row.ink)
            #expect(theme.appSecondaryInk?.hexString == row.muted)
            let separator = theme == .sepia ? sepiaSeparator.opacity(0.14) : Color.white.opacity(0.10)
            #expect(theme.appSeparator == separator)
        }
    }

    @Test func lightGreyTextClearsFourPointFiveToOne() throws {
        let grey = try #require(ReaderTheme.light.appSecondaryInk)
        // White cards, the grouped page behind them, and a quaternary fill.
        for hex in ["#FFFFFF", "#F2F2F7", "#E9E9EB"] {
            let surface = try #require(Color(hex: hex))
            #expect(grey.contrastRatio(on: surface) >= 4.5, "\(hex)")
        }
    }

    @Test func sepiaSwitchHasADarkerTrackAndReadableWords() throws {
        let track = try #require(Color(hex: ReaderTheme.sepiaSegmentTrackHex))
        let chosen = try #require(ReaderTheme.sepia.appBaseBackground)
        let words = try #require(ReaderTheme.sepia.appPrimaryInk)
        #expect(words.contrastRatio(on: track) >= 4.5)
        #expect(ReaderTheme.sepia.textColor.contrastRatio(on: track) >= 4.5)
        #expect(words.contrastRatio(on: chosen) >= words.contrastRatio(on: track))
    }

    @Test func appTextClearsFourPointFiveToOneOnCanvasAndCards() throws {
        for theme in [ReaderTheme.sepia, .dark, .oled] {
            let primary = try #require(theme.appPrimaryInk)
            let secondary = try #require(theme.appSecondaryInk)
            let fill = try #require(Color(hex: ThemeManager.defaultAccentHex(for: theme)))
            let accentInk = theme.accentInk(for: fill)
            for surface in [theme.contentBackdrop, theme.cardSurface] {
                #expect(primary.contrastRatio(on: surface) >= 4.5, "\(theme) primary")
                #expect(secondary.contrastRatio(on: surface) >= 4.5, "\(theme) secondary")
                #expect(accentInk.contrastRatio(on: surface) >= 4.5, "\(theme) accent")
            }
        }
    }

    @Test func readerPageAndInkMatchTheThemesBoardAndClearContrast() throws {
        let expected: [(theme: ReaderTheme, page: String, ink: String, muted: String)] = [
            (.sepia, "#FBF0D9", "#5B4636", "#7A6A58"),
            (.dark, "#16161B", "#CFCFD4", "#9A9AA2"),
            (.oled, "#000000", "#CFCFD4", "#9A9AA2"),
        ]
        for row in expected {
            let page = ReaderPageColors.resolve(theme: row.theme, paperHex: nil)
            let muted = try #require(page.appearanceTheme.secondaryTextColor)
            #expect(page.backgroundHex == row.page)
            #expect(page.background.hexString == row.page)
            #expect(page.textHex == row.ink)
            #expect(page.text.hexString == row.ink)
            #expect(muted.hexString == row.muted)
            #expect(page.text.contrastRatio(on: page.background) >= 4.5)
            #expect(muted.contrastRatio(on: page.background) >= 4.5)
        }
    }

    /// Include and exclude must stay distinct even when the app accent is red —
    /// they resolve through success vs error, not `.tint`.
    @Test func includeColorDiffersFromExcludeColorOnEveryTheme() {
        for theme in ReaderTheme.allCases {
            #expect(theme.includeColor == theme.statusSuccessColor)
            #expect(theme.excludeColor == theme.errorColor)
            #expect(theme.includeColor != theme.excludeColor)
            #expect(theme.statusSuccessColor != theme.errorColor)
        }
    }

    // MARK: - Letter-spacing clamp (UI-9)

    /// Readium (iOS) only accepts non-negative letter-spacing
    /// (`ReadiumReaderStyleMapper.preferences` clamps with `max(0, ...)`), and
    /// `letterSpacingRange` is now non-negative too — so a negative value can only
    /// reach the CSS renderer from a legacy/hand-edited backup, which
    /// `KudosBackupSettings` restores without range validation. The renderer must
    /// still clamp it, or macOS would render what iOS structurally cannot.
    @Test func negativeLetterSpacingIsClampedOutOfRenderedCSS() {
        let style = ReaderTextStyle(customize: true, letterSpacing: -0.02)
        let css = ReaderStylesheet.css(theme: .light, font: ReaderFontOption.builtIns[0], style: style)
        #expect(!css.contains("letter-spacing"))
    }

    @Test func zeroLetterSpacingEmitsNoRule() {
        let style = ReaderTextStyle(customize: true, letterSpacing: 0)
        let css = ReaderStylesheet.css(theme: .light, font: ReaderFontOption.builtIns[0], style: style)
        #expect(!css.contains("letter-spacing"))
    }

    @Test func positiveLetterSpacingStillRenders() {
        let style = ReaderTextStyle(customize: true, letterSpacing: 0.04)
        let css = ReaderStylesheet.css(theme: .light, font: ReaderFontOption.builtIns[0], style: style)
        #expect(css.contains("letter-spacing: 0.04em !important;"))
    }

    /// The slider range must not advertise a half the renderers structurally
    /// discard — otherwise the control moves and nothing changes.
    @Test func letterSpacingRangeOffersOnlyValuesThatCanRender() {
        #expect(ReaderTextStyle.letterSpacingRange.lowerBound == 0)
    }
}
