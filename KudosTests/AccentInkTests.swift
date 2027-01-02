import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

@Suite(.serialized)
struct AccentInkTests {
    @Test func sepiaDefaultAccentUsesBoardRedInkOnIndependentDarkPaper() throws {
        let red = try #require(Color(hex: ThemeManager.defaultAccentHex(for: .sepia)))
        for theme in [ReaderTheme.dark, .oled] {
            let ink = theme.accentInk(for: red)
            #expect(ink.hexString == "#FF7A70")
            #expect(ink.contrastRatio(on: theme.cardBackdrop) >= 4.5)
            #expect(ink.contrastRatio(on: theme.cardSurface) >= 4.5)
            #expect(SubjectPalette.controlColor(red, on: theme) == red)
        }
    }

    @Test func anAlreadyReadableColourIsReturnedUnchanged() {
        let readable = Color.white
        for theme in [ReaderTheme.dark, .oled] {
            #expect(readable.readable(on: theme.cardBackdrop) == readable)
            #expect(theme.accentInk(for: readable) == readable)
        }
    }

    @Test func lightAndSepiaKeepTheTintItself() throws {
        let tint = try #require(Color(hex: "#821019"))
        for theme in [ReaderTheme.light, .sepia] {
            #expect(theme.accentInk(for: tint) == tint)
        }
    }

    @Test func readableWhiteMixRoundsToTheFirstLegibleByteStep() throws {
        let red = try #require(Color(hex: "#990000"))
        // Android readableOn: original RGB + (1 - original RGB) * step / 20f,
        // rounded to sRGB bytes by Compose Color. Dark stops at step 8; OLED at 7.
        // Named accents use their own ink. AO3 Red uses the Themes board's red.
        // The dark page is now the one `appBaseBackground` colour (was #0B0B0D). The
        // step below is unchanged by that: #C26666 still clears 4.5:1 on #16161B, so
        // Android's step-8 parity holds.
        #expect(ReaderTheme.dark.cardBackdrop.hexString == "#16161B")
        #expect(red.readable(on: ReaderTheme.dark.cardBackdrop).hexString == "#C26666")
        #expect(red.readable(on: ReaderTheme.oled.cardBackdrop).hexString == "#BD5959")
        let previousDarkStep = try #require(Color(hex: "#BD5959"))
        #expect(previousDarkStep.contrastRatio(on: ReaderTheme.dark.cardBackdrop) < 4.5)
    }

    @Test func eachNamedAccentKeepsItsFillAndDarkAndSepiaSteps() throws {
        // Literals from the Accent-Options board plus Sepia Brown and Sepia ink steps.
        struct ExpectedAccent {
            let name: String
            let fill: String
            let dark: String
            let sepia: String
        }
        let table: [ExpectedAccent] = [
            ExpectedAccent(name: "AO3 Red", fill: "#821019", dark: "#FF7A70", sepia: "#821019"),
            ExpectedAccent(name: "Plum", fill: "#7B2D6B", dark: "#D88BC7", sepia: "#7B2D6B"),
            ExpectedAccent(name: "Ink Blue", fill: "#24508F", dark: "#7FA6E8", sepia: "#24508F"),
            ExpectedAccent(name: "Deep Teal", fill: "#11707A", dark: "#5CC3CC", sepia: "#0F656E"),
            ExpectedAccent(name: "Forest", fill: "#2F6B4F", dark: "#7CC59E", sepia: "#2F6B4F"),
            ExpectedAccent(name: "Ochre", fill: "#9A5B00", dark: "#E7A84B", sepia: "#854E00"),
            ExpectedAccent(name: "Sepia Brown", fill: "#9A6732", dark: "#D4A16A", sepia: "#7D5328"),
        ]
        #expect(AppAccent.all.count == 7)
        #expect(AppAccent.all.map(\.name) == table.map(\.name))
        #expect(ThemeManager.ao3Red == "#821019")
        for row in table {
            let accent = try #require(AppAccent.all.first { $0.name == row.name })
            #expect(accent.fillHex == row.fill)
            #expect(accent.darkInkHex == row.dark)
            #expect(accent.sepiaInkHex == row.sepia)
            #expect(accent.isDefault == (row.fill == "#821019"))
            let fill = try #require(Color(hex: row.fill))
            #expect(fill.hexString == row.fill)
            #expect(AppAccent.named(hex: row.fill.lowercased())?.fillHex == row.fill)
            for theme in [ReaderTheme.dark, .oled] {
                #expect(theme.accentInk(for: fill).hexString == row.dark)
            }
            #expect(ReaderTheme.light.accentInk(for: fill).hexString == row.fill)
            #expect(ReaderTheme.sepia.accentInk(for: fill).hexString == row.sepia)
        }
    }

    @Test func everyNamedAccentClearsContrastOnSepiaDarkAndFill() throws {
        let sepiaBase = try #require(ReaderTheme.sepia.appBaseBackground)
        let sepiaElevated = try #require(ReaderTheme.sepia.appElevatedBackground)
        for accent in AppAccent.all {
            let fill = try #require(Color(hex: accent.fillHex))
            let sepiaInk = ReaderTheme.sepia.accentInk(for: fill)
            #expect(sepiaInk.contrastRatio(on: sepiaBase) >= 4.5, "\(accent.name) on Sepia base")
            #expect(sepiaInk.contrastRatio(on: sepiaElevated) >= 4.5, "\(accent.name) on Sepia elevated")
            #expect(
                sepiaInk.contrastRatio(on: ReaderTheme.sepia.backgroundColor) >= 4.5,
                "\(accent.name) on Sepia backgroundColor"
            )

            for theme in [ReaderTheme.dark, .oled] {
                let darkInk = theme.accentInk(for: fill)
                #expect(darkInk.contrastRatio(on: theme.cardBackdrop) >= 4.5, "\(accent.name) on \(theme)")
                let darkElevated = try #require(theme.appElevatedBackground)
                #expect(darkInk.contrastRatio(on: darkElevated) >= 4.5, "\(accent.name) on \(theme) elevated")
            }

            let label = ThemeManager.label(on: fill)
            #expect(label.contrastRatio(on: fill) >= 4.5, "label on \(accent.name)")
            #expect(Color.white.contrastRatio(on: fill) >= 4.5, "white on \(accent.name)")
        }
    }

    @Test func aMalformedStoredHexSelectsThemeDefaultInThePicker() {
        #expect(AppAccent.pickerHex(for: "nope") == "#821019")
        #expect(AppAccent.named(hex: AppAccent.pickerHex(for: "nope"))?.name == "AO3 Red")
        #expect(AppAccent.pickerHex(for: "nope", on: .sepia) == "#990000")
        #expect(AppAccent.pickerHex(for: "#2468AC") == "#2468AC")
        #expect(AppAccent.named(hex: AppAccent.pickerHex(for: "#2468AC")) == nil)
    }

    @MainActor @Test func accentPickerSelectsEachThemeDefaultAndKeepsCustomChoices() throws {
        for theme in ReaderTheme.allCases {
            for stored in [ThemeManager.readingAccentHex(nil, for: theme), "nope"] {
                let selection = AccentColourPicker.Selection(accentHex: stored, theme: theme)
                #expect(selection.customHex == nil)
                if theme == .sepia {
                    let swatch = try #require(selection.defaultSwatch)
                    #expect(swatch.hex == "#990000")
                    #expect(swatch.label == "Default accent colour")
                    #expect(swatch.isSelected)
                    #expect(selection.title == "Default")
                    #expect(selection.namedFill == nil)
                } else {
                    #expect(selection.defaultSwatch == nil)
                    #expect(selection.namedFill == AppAccent.ao3Red.fillHex)
                    #expect(selection.title == "AO3 Red")
                    #expect(selection.showsDefaultCaption)
                }
            }

            let custom = AccentColourPicker.Selection(accentHex: "#2468AC", theme: theme)
            #expect(custom.customHex == "#2468AC")
            #expect(custom.title == "Custom")
            #expect(custom.defaultSwatch?.isSelected != true)
            #expect(!custom.showsDefaultCaption)
        }
        let explicitRed = AccentColourPicker.Selection(accentHex: AppAccent.ao3Red.fillHex, theme: .sepia)
        #expect(explicitRed.namedFill == AppAccent.ao3Red.fillHex)
        #expect(explicitRed.defaultSwatch?.isSelected == false)
    }

    @Test func aCustomColourUsesTheReadableStep() throws {
        let custom = try #require(Color(hex: "#2468AC"))
        #expect(AppAccent.named(hex: custom.hexString) == nil)
        for theme in [ReaderTheme.dark, .oled] {
            let ink = theme.accentInk(for: custom)
            #expect(ink.hexString == custom.readable(on: theme.cardBackdrop).hexString)
            #expect(ink.contrastRatio(on: theme.cardBackdrop) >= 4.5)
        }
    }

    @MainActor @Test func subjectPalettesKeepTheirIdentityOutOfControlTint() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "accentColorHex")
        defaults.removeObject(forKey: "accentColorHex")
        defer {
            if let previous {
                defaults.set(previous, forKey: "accentColorHex")
            } else {
                defaults.removeObject(forKey: "accentColorHex")
            }
        }
        let subject = try #require(Color(hex: "#356A72"))
        for theme in ReaderTheme.allCases {
            let palette = SubjectPalette(color: subject, theme: theme)
            #expect(palette.tint == ThemeManager.appTint(for: theme))
            if theme == .sepia {
                #expect(palette.tint.hexString == "#990000")
            } else {
                #expect(palette.tint.hexString == ThemeManager.ao3Red)
            }
        }
    }

    @MainActor @Test func themeManagerSeparatesInkFromTheExactFill() throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        defaults.set("#2468AC", forKey: "accentColorHex")
        let manager = ThemeManager()
        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            #expect(manager.accentInk == theme.accentInk(for: manager.effectiveTint))
            #expect(manager.effectiveTint.hexString == "#2468AC")
            if theme == .dark || theme == .oled {
                let custom = try #require(Color(hex: "#2468AC"))
                #expect(manager.accentInk.hexString == custom.readable(on: theme.cardBackdrop).hexString)
                #expect(manager.accentInk.contrastRatio(on: theme.cardBackdrop) >= 4.5)
            } else {
                #expect(manager.accentInk == manager.effectiveTint)
            }
        }
    }

    @MainActor @Test func unchosenAccentUsesTheThemesBoardRedInk() {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defaults.removeObject(forKey: "appTheme")
        defaults.removeObject(forKey: "accentColorHex")
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        #expect(ThemeManager.appTint(for: .sepia).hexString == "#990000")
        #expect(ThemeManager.appTint(for: .light).hexString == "#821019")
        #expect(ThemeManager.appTint(for: .dark).hexString == "#821019")
        #expect(ThemeManager.appTint(for: .oled).hexString == "#821019")

        let manager = ThemeManager()
        manager.appTheme = .light
        #expect(manager.accentHex == "#821019")
        #expect(manager.effectiveTint.hexString == "#821019")
        #expect(manager.accentInk.hexString == "#821019")

        manager.appTheme = .sepia
        #expect(manager.accentHex == "#990000")
        #expect(manager.effectiveTint.hexString == "#990000")
        #expect(manager.accentInk.hexString == "#990000")
        for theme in [ReaderTheme.dark, .oled] {
            manager.appTheme = theme
            #expect(manager.effectiveTint.hexString == "#821019")
            #expect(manager.accentInk.hexString == "#FF7A70")
        }
        #expect(defaults.string(forKey: "accentColorHex") == nil)
    }

    @MainActor @Test func sepiaFollowsStoredPlumAO3RedAndSepiaBrown() {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defaults.removeObject(forKey: "appTheme")
        defaults.removeObject(forKey: "accentColorHex")
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        // Explicit Plum stored → Sepia gets Plum.
        defaults.set(AppAccent.plum.fillHex, forKey: "accentColorHex")
        #expect(ThemeManager.appTint(for: .sepia).hexString == "#7B2D6B")
        let plumManager = ThemeManager()
        plumManager.appTheme = .sepia
        #expect(plumManager.accentHex == "#7B2D6B")
        #expect(plumManager.effectiveTint.hexString == "#7B2D6B")
        #expect(plumManager.accentInk.hexString == "#7B2D6B")

        // Explicit AO3 Red stored (distinct from unchosen) → Sepia gets AO3 Red.
        plumManager.accentHex = AppAccent.ao3Red.fillHex
        #expect(defaults.string(forKey: "accentColorHex") == "#821019")
        #expect(ThemeManager.appTint(for: .sepia).hexString == "#821019")
        #expect(plumManager.effectiveTint.hexString == "#821019")
        #expect(plumManager.accentInk.hexString == "#821019")

        // Explicit Sepia Brown stored → works across every theme.
        plumManager.accentHex = AppAccent.sepiaBrown.fillHex
        for theme in ReaderTheme.allCases {
            plumManager.appTheme = theme
            #expect(plumManager.effectiveTint.hexString == "#9A6732")
            switch theme {
            case .light:
                #expect(plumManager.accentInk.hexString == "#9A6732")
            case .sepia:
                #expect(plumManager.accentInk.hexString == "#7D5328")
            case .dark, .oled:
                #expect(plumManager.accentInk.hexString == "#D4A16A")
            }
        }
    }

    #if os(iOS)
    @MainActor @Test func ao3FilterRootKeepsTheScopeAccentOutsideItsNavigationStack() {
        let panel = AO3FilterPanel(
            filters: .constant(AO3SearchFilters()), canReset: false,
            onApply: {}, onReset: {}
        )
        // Inspect only the root modifier chain, not the stack's lazy pages.
        // The rendering test below checks the modifier's ink/fill behavior.
        var root: Any = panel.body
        var hasScopeAccent = false
        while true {
            let children = Mirror(reflecting: root).children
            if children.contains(where: { $0.label == "modifier" && $0.value is ScopeSurfaceAccent }) {
                hasScopeAccent = true
                break
            }
            guard let content = children.first(where: { $0.label == "content" }) else { break }
            root = content.value
        }
        #expect(hasScopeAccent)
    }

    @MainActor @Test func sectionFiltersChooseAppAccentOverAnInheritedHeroAccent() throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        defaults.set("#356A72", forKey: "accentColorHex")
        let manager = ThemeManager()
        let heroTint = Color.purple

        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            var received: (fill: Color, ink: Color)?
            let probe = SectionFilterAccentProbe { received = ($0, $1) }
                .modifier(ScopeSurfaceAccent())
                .accentTint(heroTint, on: theme)
                .environment(manager)
            _ = ImageRenderer(content: Color.clear.frame(width: 1, height: 1)).cgImage
            let renderer = ImageRenderer(content: probe)
            _ = renderer.cgImage

            let actual = try #require(received)
            #expect(actual.fill == manager.effectiveTint)
            #expect(actual.ink == manager.accentInk)
            #expect(actual.fill != heroTint)
            #expect(actual.fill.hexString == "#356A72")
        }
    }

    @MainActor @Test func selectedPillsRenderTheExactTintAndItsContrastingLabel() throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        defaults.set("#EEDDBB", forKey: "accentColorHex")
        let manager = ThemeManager()
        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            for usePalette in [true, false] {
                let tint = manager.effectiveTint
                let expected = try renderedPixels(tint.frame(width: 1, height: 1))
                    .pixel(x: 0, y: 0)
                let label = try renderedPixels(ThemeManager.label(on: tint).frame(width: 1, height: 1))
                    .pixel(x: 0, y: 0)
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let pill = SubjectChip(
                        text: "All", style: .pill(isSelected: true),
                        palette: usePalette ? manager.scopePalette : nil
                    )
                    .fixedSize()
                    .dynamicTypeSize(size)
                    .accentTint(tint, on: theme)
                    .environment(manager)
                    .environment(\.colorScheme, theme.colorScheme)
                    let pixels = try renderedPixels(pill)
                    #expect(pixels.pixel(x: pixels.width / 2, y: 2) == expected)
                    #expect(pixels.countContrastingInkPixels(on: expected, toward: label) > 4)
                }
            }
        }
    }

    /// A chip is a control: whatever subject it sits on, its selected pill and its
    /// tinted fill are the app colour, never that subject's `accent`/`chipFill`.
    @MainActor @Test func selectedChipsTakeTheAppTintNotTheSubjectsColour() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "appTheme")
        defer { defaults.set(previous, forKey: "appTheme") }
        let manager = ThemeManager()
        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            let tint = manager.effectiveTint
            // A teal fandom: nowhere near AO3 red or Sepia's brown.
            let subject = SubjectPalette(hue: 0.5, theme: theme)
            let tintPixel = try renderedPixels(tint.frame(width: 1, height: 1)).pixel(x: 0, y: 0)
            let subjectPixel = try renderedPixels(subject.accent.frame(width: 1, height: 1)).pixel(x: 0, y: 0)
            #expect(tintPixel != subjectPixel)

            func rendered(_ style: SubjectChip.Style) throws -> AccentRenderedPixels {
                try renderedPixels(
                    SubjectChip(text: "All", style: style, palette: subject)
                        .fixedSize()
                        .accentTint(tint, on: theme)
                        .background(theme.cardBackdrop)
                        .environment(manager)
                        .environment(\.colorScheme, theme.colorScheme)
                )
            }

            let pill = try rendered(.pill(isSelected: true))
            #expect(pill.pixel(x: pill.width / 2, y: 2) == tintPixel)

            // The tinted chip is the app tint at the theme's chip strength over the page.
            let strength = theme.isDarkFamily ? 0.24 : 0.16
            let expected = try renderedPixels(
                tint.opacity(strength).frame(width: 1, height: 1).background(theme.cardBackdrop)
            ).pixel(x: 0, y: 0)
            let tinted = try rendered(.tinted)
            let actual = tinted.pixel(x: tinted.width / 2, y: 2)
            for channel in 0 ..< 3 {
                #expect(abs(Int(actual[channel]) - Int(expected[channel])) <= 2)
            }
            let oldFill = try renderedPixels(
                subject.chipFill.frame(width: 1, height: 1).background(theme.cardBackdrop)
            ).pixel(x: 0, y: 0)
            #expect(actual != oldFill)
        }
    }

    @MainActor @Test func defaultAccentIsAO3Red821019() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "accentColorHex")
        let previousTheme = defaults.object(forKey: "appTheme")
        defaults.removeObject(forKey: "accentColorHex")
        defaults.removeObject(forKey: "appTheme")
        defer {
            if let previous {
                defaults.set(previous, forKey: "accentColorHex")
            } else {
                defaults.removeObject(forKey: "accentColorHex")
            }
            if let previousTheme {
                defaults.set(previousTheme, forKey: "appTheme")
            } else {
                defaults.removeObject(forKey: "appTheme")
            }
        }
        let manager = ThemeManager()
        #expect(manager.accentHex == "#821019")
        #expect(defaults.string(forKey: "accentColorHex") == nil)
        manager.appTheme = .light
        #expect(manager.effectiveTint.hexString == "#821019")
    }

    @MainActor @Test func storedLegacyRedIsReadAsAO3RedAndNotRewritten() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "accentColorHex")
        let previousTheme = defaults.object(forKey: "appTheme")
        defaults.removeObject(forKey: "appTheme")
        defer {
            if let previous {
                defaults.set(previous, forKey: "accentColorHex")
            } else {
                defaults.removeObject(forKey: "accentColorHex")
            }
            if let previousTheme {
                defaults.set(previousTheme, forKey: "appTheme")
            } else {
                defaults.removeObject(forKey: "appTheme")
            }
        }
        defaults.set("#990000", forKey: "accentColorHex")
        let manager = ThemeManager()
        // The picker selects AppAccent.named(hex: accentHex).
        let selected = AppAccent.named(hex: manager.accentHex)
        #expect(manager.accentHex == "#821019")
        #expect(selected?.name == "AO3 Red")
        #expect(selected?.fillHex == "#821019")
        #expect(defaults.string(forKey: "accentColorHex") == "#990000")
        manager.appTheme = .light
        #expect(manager.effectiveTint.hexString == "#821019")
        #expect(ThemeManager.appTint(for: .light).hexString == "#821019")
        manager.appTheme = .sepia
        #expect(manager.accentHex == "#990000")
        #expect(manager.effectiveTint.hexString == "#990000")
        #expect(ThemeManager.appTint(for: .sepia).hexString == "#990000")
        #expect(defaults.string(forKey: "accentColorHex") == "#990000")
    }

    @Test func presentAccentIsCapturedAndApplied() throws {
        let suite = "AccentInkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("#112233", forKey: "accentColorHex")
        var settings = KudosBackupSettings.capture(defaults: defaults)
        #expect(settings.accentColorHex == "#112233")
        let data = try JSONEncoder().encode(settings)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["accentColorHex"] as? String == "#112233")

        defaults.set("#445566", forKey: "accentColorHex")
        settings.apply(to: defaults)
        #expect(defaults.string(forKey: "accentColorHex") == "#112233")
    }

    @Test func applyWritesPlumAndACustomHex() throws {
        let suite = "AccentInkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for chosen in ["#7B2D6B", "#2468AC"] {
            defaults.set("#111111", forKey: "accentColorHex")
            var settings = KudosBackupSettings.capture(defaults: defaults)
            settings.accentColorHex = chosen
            settings.apply(to: defaults)
            #expect(defaults.string(forKey: "accentColorHex") == chosen)
        }
    }

    @Test func absentAccentLeavesTheLocalValue() throws {
        let suite = "AccentInkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("#445566", forKey: "accentColorHex")
        let captured = KudosBackupSettings.capture(defaults: defaults)
        let data = try JSONEncoder().encode(captured)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "accentColorHex")
        let missing = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(KudosBackupSettings.self, from: missing)
        #expect(decoded.accentColorHex == nil)
        decoded.apply(to: defaults)
        #expect(defaults.string(forKey: "accentColorHex") == "#445566")

        object["accentColorHex"] = NSNull()
        let nullKey = try JSONSerialization.data(withJSONObject: object)
        let fromNull = try JSONDecoder().decode(KudosBackupSettings.self, from: nullKey)
        #expect(fromNull.accentColorHex == nil)
        fromNull.apply(to: defaults)
        #expect(defaults.string(forKey: "accentColorHex") == "#445566")
    }

    @Test func applySkipsLegacyUnchosenRed() throws {
        let suite = "AccentInkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for incoming in ["#990000", "#990000".lowercased()] {
            defaults.set("#7B2D6B", forKey: "accentColorHex")
            var settings = KudosBackupSettings.capture(defaults: defaults)
            settings.accentColorHex = incoming
            settings.apply(to: defaults)
            #expect(defaults.string(forKey: "accentColorHex") == "#7B2D6B")
        }
    }

    @Test func captureOmitsTheAccentKeyWhenNothingIsStored() throws {
        let suite = "AccentInkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.removeObject(forKey: "accentColorHex")
        let settings = KudosBackupSettings.capture(defaults: defaults)
        #expect(settings.accentColorHex == nil)
        let data = try JSONEncoder().encode(settings)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["accentColorHex"] == nil)
    }

    @Test func folderSyncRestoreFromAnUnchosenDeviceLeavesLocalPlum() throws {
        let remoteName = "AccentInkTests.remote.\(UUID().uuidString)"
        let remote = try #require(UserDefaults(suiteName: remoteName))
        defer { remote.removePersistentDomain(forName: remoteName) }
        remote.removeObject(forKey: "accentColorHex")
        let captured = KudosBackupSettings.capture(defaults: remote)
        let data = try JSONEncoder().encode(captured)
        let decoded = try JSONDecoder().decode(KudosBackupSettings.self, from: data)
        #expect(decoded.accentColorHex == nil)

        let localName = "AccentInkTests.local.\(UUID().uuidString)"
        let local = try #require(UserDefaults(suiteName: localName))
        defer { local.removePersistentDomain(forName: localName) }
        local.set("#7B2D6B", forKey: "accentColorHex")
        // FolderSyncService.restore ends in KudosBackupSettings.apply.
        decoded.apply(to: local)
        #expect(local.string(forKey: "accentColorHex") == "#7B2D6B")
    }

    @MainActor @Test func worksFilterHeaderGroundIsSepiaAndOtherThemesKeepTheirGround() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "appTheme")
        defer { defaults.set(previous, forKey: "appTheme") }
        let manager = ThemeManager()
        let inheritedGround = Color(red: 1, green: 0, blue: 1)
        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            let header = Color.clear.frame(width: 40, height: 40)
                .modifier(WorksFilterSheetGround())
                .background(inheritedGround)
                .environment(manager)
            let pixels = try renderedPixels(header)
            let ground = theme == .sepia ? theme.cardBackdrop : inheritedGround
            let expected = try renderedPixels(ground.frame(width: 1, height: 1))
            #expect(pixels.pixel(x: 20, y: 20) == expected.pixel(x: 0, y: 0))
        }
    }

    @MainActor @Test func subjectPanelsRenderThemeCardsOverTheWashAndKeepLightGlass() throws {
        let defaults = UserDefaults.standard
        let previousTheme = defaults.object(forKey: "appTheme")
        let previousPaper = defaults.object(forKey: ThemeManager.paperKey)
        defer {
            defaults.set(previousTheme, forKey: "appTheme")
            defaults.set(previousPaper, forKey: ThemeManager.paperKey)
        }
        let manager = ThemeManager()
        let wash = Color(red: 0.25, green: 0.5, blue: 0.75)
        let probe = Color.clear.frame(width: 40, height: 40)
        let expected: [(theme: ReaderTheme, fill: Color)] = [
            (.light, Color.black.opacity(0.0495)),
            (.sepia, try #require(Color(hex: "#F1E3C5"))),
            (.dark, try #require(Color(hex: "#222228"))),
            (.oled, try #require(Color(hex: "#1C1C1E"))),
        ]
        let washPixel = try renderedPixels(wash.frame(width: 1, height: 1)).pixel(x: 0, y: 0)
        for (theme, fill) in expected {
            manager.appTheme = theme
            let ground = try renderedPixels(fill.frame(width: 1, height: 1).background(wash))
            let filled = try renderedPixels(probe.subjectPanel().background(wash).environment(manager))
            let outlined = try renderedPixels(probe.subjectPanel(isFilled: false).background(wash).environment(manager))
            #expect(filled.pixel(x: 20, y: 20) == ground.pixel(x: 0, y: 0), "\(theme) ground")
            #expect(outlined.pixel(x: 20, y: 20) == washPixel, "\(theme) outline")
            #expect(outlined.pixel(x: 0, y: 20) != washPixel, "\(theme) hairline")
            for role in [SubjectScreenRole.content, .subjectWash, .grouped] {
                let segment = SubjectPanelSegmentRow.resolvedFill(nil, theme: theme, role: role)
                let expectedFill = theme == .light && role == .grouped ? theme.cardSurface : fill
                let segmentPixel = try renderedPixels(segment.frame(width: 1, height: 1).background(wash))
                let expectedPixel = try renderedPixels(expectedFill.frame(width: 1, height: 1).background(wash))
                #expect(segmentPixel.pixel(x: 0, y: 0) == expectedPixel.pixel(x: 0, y: 0), "\(theme) \(role)")
                #expect(SubjectPanelSegmentRow.resolvedFill(.blue, theme: theme, role: role) == .blue)
            }

            let statsCard = WorkDetailStatsCard(cells: [.init(label: "Words", value: "2", accessibilityText: "2 words")])
                .frame(width: 80)
                .background(wash)
                .environment(manager)
                .environment(\.dynamicTypeSize, .large)
            let stats = try renderedPixels(statsCard)
            let edge = theme == .light ? filled.pixel(x: 0, y: 20) : ground.pixel(x: 0, y: 0)
            #expect(stats.pixel(x: 0, y: stats.height / 2) == edge, "\(theme) stats edge")
        }
    }

    @MainActor @Test func bugReportLabelDimsBothRolesOnlyWhenDisabled() throws {
        for theme in ReaderTheme.allCases {
            for enabled in [true, false] {
                // Solid shapes stand in for the label's text and symbol so both
                // roles can be sampled without depending on font rasterization.
                let label = Label {
                    Rectangle().frame(width: 12, height: 12)
                } icon: {
                    Rectangle().frame(width: 12, height: 12)
                }
                .labelStyle(BugReportContinueLabelStyle())
                .fixedSize()
                .environment(\.isEnabled, enabled)
                .accentTint(Color.red, on: theme)
                .background(theme.cardSurface)
                .environment(\.colorScheme, theme.colorScheme)
                let pixels = try renderedPixels(label)
                let disabledInk = AnyShapeStyle(.secondary)
                let titleInk = enabled ? AnyShapeStyle(Color.primary) : disabledInk
                let iconInk = enabled ? AnyShapeStyle(theme.accentInk(for: .red)) : disabledInk
                let title = try renderedPixels(
                    Rectangle().fill(titleInk).frame(width: 1, height: 1)
                        .accentTint(.red, on: theme).background(theme.cardSurface)
                        .environment(\.colorScheme, theme.colorScheme)
                )
                let icon = try renderedPixels(
                    Rectangle().fill(iconInk).frame(width: 1, height: 1)
                        .accentTint(.red, on: theme).background(theme.cardSurface)
                        .environment(\.colorScheme, theme.colorScheme)
                )
                #expect(pixels.pixel(x: 3, y: pixels.height / 2) == icon.pixel(x: 0, y: 0))
                #expect(pixels.pixel(x: pixels.width - 4, y: pixels.height / 2) == title.pixel(x: 0, y: 0))
            }
        }
    }

    @Test func sepiaInkGivesWayToSystemGreyOnADarkCard() throws {
        let sepia = try #require(ReaderTheme.sepia.appSecondaryInk)
        #expect(SecondaryInkStyle.themeInk(sepia, scheme: .light, inkScheme: .light) == sepia)
        #expect(SecondaryInkStyle.themeInk(sepia, scheme: .dark, inkScheme: .light) == nil)
    }

    @MainActor @Test func accentTintRoutesPrimaryAndSecondaryInkOnTheAppSurface() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "appTheme")
        defer { defaults.set(previous, forKey: "appTheme") }

        for theme in ReaderTheme.allCases {
            defaults.set(theme.rawValue, forKey: "appTheme")
            let manager = ThemeManager()
            #expect(manager.secondaryInk == (theme.appSecondaryInk ?? .secondary))

            let routed = try renderedPixels(
                inkSwatches.accentTint(manager.effectiveTint, on: theme)
                    .background(theme.cardSurface)
                    .environment(\.colorScheme, theme.colorScheme)
            )
            try expectSwatches(
                routed, primary: theme.appPrimaryInk ?? .primary, secondary: theme.appSecondaryInk ?? .secondary,
                background: theme.cardSurface, scheme: theme.colorScheme
            )
            let tertiary: AnyShapeStyle
            if let ink = theme.appSecondaryInk {
                tertiary = AnyShapeStyle(ink)
            } else {
                tertiary = AnyShapeStyle(Color.primary.tertiary)
            }
            let expected = try renderedPixels(
                Rectangle().fill(tertiary).frame(width: 1, height: 1)
                    .background(theme.cardSurface).environment(\.colorScheme, theme.colorScheme)
            )
            #expect(routed.pixel(x: 35, y: 5) == expected.pixel(x: 0, y: 0))
        }
    }

    @MainActor @Test func homeStatsWordsDrawBoardInk() throws {
        let stats = HomeReadingStats(durationSeconds: 15_000, finishedCount: 2, streakDays: 9)
        let scale = 3
        // At the default text size, these columns sit inside "this week" for 4 h 10 min.
        let wordColumns = (85 * scale) ..< (110 * scale)
        let themes: [(ReaderTheme, [Int])] = [
            (.sepia, [107, 100, 90]), (.dark, [174, 174, 178]), (.oled, [174, 174, 178])
        ]
        for (theme, expected) in themes {
            let pixels = try homeStatsPixels(HomeView.statsText(stats), theme: theme, scale: CGFloat(scale))
            try #require(pixels.width >= wordColumns.upperBound)
            let ink = try #require((0 ..< pixels.height).flatMap { y in
                wordColumns.map { pixels.pixel(x: $0, y: y) }
            }.max { first, second in
                // The most opaque stroke is darkest on Sepia and lightest on dark paper.
                theme == .sepia ? first[0] > second[0] : first[0] < second[0]
            })
            let channelErrors = zip(ink, expected).map { abs(Int($0) - $1) }
            #expect(channelErrors.allSatisfy { $0 <= 3 }, "\(theme) drew \(ink), expected \(expected)")
        }
    }

    @MainActor @Test func homeStatsWordsUseTheLightThemeGrey() throws {
        let stats = HomeReadingStats(durationSeconds: 15_000, finishedCount: 2, streakDays: 9)
        // Light's quiet words are the app's darker grey: the system's is too faint on white.
        let grey = try #require(ReaderTheme.light.appSecondaryInk)
        let native = (
            Text(stats.formattedDuration).fontWeight(.semibold).foregroundStyle(.primary)
            + Text(" this week · ").foregroundStyle(grey)
            + Text("\(stats.finishedCount)").fontWeight(.semibold).foregroundStyle(.primary)
            + Text(" finished").foregroundStyle(grey)
        )
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)

        let actual = try homeStatsPixels(HomeView.statsText(stats), theme: .light, scale: 3)
        let expected = try homeStatsPixels(native, theme: .light, scale: 3)
        #expect(actual.bytes.elementsEqual(expected.bytes))
    }

    @MainActor private func homeStatsPixels(
        _ label: some View, theme: ReaderTheme, scale: CGFloat
    ) throws -> AccentRenderedPixels {
        try renderedPixels(
            label
                .accentTint(ThemeManager.appTint(for: theme), on: theme)
                .background(theme.contentBackdrop)
                .environment(\.colorScheme, theme.colorScheme)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.locale, Locale(identifier: "en_US")),
            scale: scale
        )
    }

    @MainActor @Test func sectionHeaderUsesThemeInkEvenWithAnInheritedForeground() throws {
        for theme in ReaderTheme.allCases {
            let header = SectionRuleHeader(title: "MMMM", countText: "8888")
                .frame(width: 330)
                .foregroundStyle(Color.pink)
                .accentTint(.red, on: theme)
                .background(theme.cardSurface)
                .environment(\.colorScheme, theme.colorScheme)
                .environment(\.dynamicTypeSize, .accessibility2)
            let pixels = try renderedPixels(header)
            for ink in [theme.appPrimaryInk ?? Color.primary, theme.appSecondaryInk ?? Color.secondary] {
                let expected = try renderedPixels(
                    ink.frame(width: 1, height: 1)
                        .background(theme.cardSurface)
                        .environment(\.colorScheme, theme.colorScheme)
                ).pixel(x: 0, y: 0)
                #expect(stride(from: 0, to: pixels.bytes.count, by: 4).contains { offset in
                    pixels.bytes[offset ..< offset + 4].elementsEqual(expected)
                }, "\(theme)")
            }
        }
    }

    @MainActor @Test func workResumeBylineKeepsItsArtworkInkAcrossAppThemes() throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        let manager = ThemeManager()
        let model = ResumeCardModel(work: SavedWork(title: "Salt Road", author: "Winter Wren"))
        let card = WorkResumeCard(
            model: model, variant: .home, primaryLabel: "Resume", isInteractive: false,
            onPrimary: {}, onReadAloud: {}
        )
        .frame(width: 330)
        .environment(manager)
        .environment(AppRouter())
        .environment(DownloadQueue())
        .environment(\.dynamicTypeSize, .large)

        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            let tint = manager.effectiveTint
            let actual = try renderedPixels(card.accentTint(tint, on: theme))
            let artwork = try renderedPixels(card.environment(\.secondaryInk, nil).accentTint(tint, on: theme))
            #expect(actual.bytes.elementsEqual(artwork.bytes), "\(theme)")
        }
    }

    @MainActor @Test func subjectKickerRendersTheKickerInk() throws {
        for theme in ReaderTheme.allCases {
            let palette = SubjectPalette(hue: 188.0 / 360, theme: theme)
            let kicker = SubjectKicker(text: "Original Work", palette: palette)
                .fixedSize()
                .environment(\.dynamicTypeSize, .large)
            let pixels = try renderedPixels(kicker)
            try #require(pixels.height > 3 && pixels.width > 11)
            let expected = try renderedPixels(palette.kickerInk.frame(width: 1, height: 1)).pixel(x: 0, y: 0)
            #expect((pixels.height - 3 ..< pixels.height).contains { y in
                pixels.pixel(x: 11, y: y) == expected
            }, "\(theme)")
        }
    }

    @MainActor @Test func readerPaperInkUsesPageTextOverAppText() throws {
        for theme in [ReaderTheme.sepia, .dark, .oled] {
            let page = ReaderPageColors.resolve(theme: theme, paperHex: nil)
            let secondary = try #require(theme.secondaryTextColor)
            let routed = try renderedPixels(
                inkSwatches.readerPaperInk(page)
                    .accentTint(.red, on: theme)
                    .background(page.background)
                    .environment(\.colorScheme, page.colorScheme)
            )
            try expectSwatches(
                routed, primary: page.text, secondary: secondary,
                background: page.background, scheme: page.colorScheme
            )
        }
    }

    @MainActor @Test func accentTintAndReaderPaperInkKeepSymbolsMonochromeUnlessPaletteIsRequested() throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "accentColorHex", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defaults.removeObject(forKey: "accentColorHex")
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        let manager = ThemeManager()
        for theme in ReaderTheme.allCases {
            manager.appTheme = theme
            let tint = manager.effectiveTint
            for symbol in [AppTab.browse.symbol, "ellipsis.circle"] {
                let actual = try symbolPixels(
                    Image(systemName: symbol), tint: tint, theme: theme, background: theme.cardBackdrop
                )
                let monochrome = try symbolPixels(
                    Image(systemName: symbol).symbolRenderingMode(.monochrome),
                    tint: tint, theme: theme, background: theme.cardBackdrop
                )
                let palette = try symbolPixels(
                    Image(systemName: symbol).symbolRenderingMode(.palette),
                    tint: tint, theme: theme, background: theme.cardBackdrop
                )
                #expect(actual.bytes.elementsEqual(monochrome.bytes), "\(theme) \(symbol)")
                #expect(!actual.bytes.elementsEqual(palette.bytes), "\(theme) \(symbol) palette leak")
            }

            let explicitPalette = try symbolPixels(
                Image(systemName: "arrow.down.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .accentFill),
                tint: tint, theme: theme, background: theme.cardBackdrop
            )
            let forcedMonochrome = try symbolPixels(
                Image(systemName: "arrow.down.circle.fill")
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white, .accentFill),
                tint: tint, theme: theme, background: theme.cardBackdrop
            )
            #expect(!explicitPalette.bytes.elementsEqual(forcedMonochrome.bytes), "\(theme) explicit palette")
        }

        for theme in [ReaderTheme.sepia, .dark, .oled] {
            let page = ReaderPageColors.resolve(theme: theme, paperHex: nil)
            let actual = try renderedPixels(
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 24))
                    .readerPaperInk(page)
                    .accentTint(.red, on: theme)
                    .background(page.background)
                    .environment(\.colorScheme, page.colorScheme),
                scale: 2
            )
            let monochrome = try renderedPixels(
                Image(systemName: "ellipsis.circle")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 24))
                    .readerPaperInk(page)
                    .accentTint(.red, on: theme)
                    .background(page.background)
                    .environment(\.colorScheme, page.colorScheme),
                scale: 2
            )
            #expect(actual.bytes.elementsEqual(monochrome.bytes), "\(theme) readerPaperInk")
        }
    }

    @Test func accentProminentLabelColorTracksFillContrastAndDisabledState() throws {
        let ao3Red = try #require(Color(hex: "#821019"))
        let sepiaRed = try #require(Color(hex: "#990000"))
        let liftedDarkRed = try #require(Color(hex: AppAccent.ao3Red.darkInkHex))
        let cream = try #require(Color(hex: "#EEDDBB"))
        #expect(AccentProminentButtonStyle.labelColor(on: ao3Red, isEnabled: true) == .white)
        #expect(AccentProminentButtonStyle.labelColor(on: sepiaRed, isEnabled: true) == .white)
        #expect(AccentProminentButtonStyle.labelColor(on: liftedDarkRed, isEnabled: true) == .black)
        #expect(AccentProminentButtonStyle.labelColor(on: cream, isEnabled: true) == .black)
        let disabledOnRed = AccentProminentButtonStyle.labelColor(on: ao3Red, isEnabled: false)
        let disabledOnCream = AccentProminentButtonStyle.labelColor(on: cream, isEnabled: false)
        #expect(disabledOnRed == disabledOnCream)
        #expect(disabledOnRed != .white)
        #expect(disabledOnRed != .black)
    }

    @MainActor @Test func hostedToolbarAndTabBarGlyphsFollowAppThemeAcrossAppearances() async throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "readerTheme", "matchAppReaderTheme", "accentColorHex", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defaults.removeObject(forKey: "accentColorHex")
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        for theme in ReaderTheme.allCases {
            try await assertHostedBarChrome(for: theme)
        }
    }

    @MainActor @Test func hostedAccentProminentButtonsReadOnTheirFillAcrossThemes() async throws {
        let defaults = UserDefaults.standard
        let keys = ["appTheme", "readerTheme", "matchAppReaderTheme", "accentColorHex", ThemeManager.paperKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        defaults.removeObject(forKey: "accentColorHex")
        for theme in ReaderTheme.allCases {
            try await assertHostedProminentButtons(for: theme, expectsLightInk: true, tag: "default-\(theme)")
        }

        defaults.set("#EEDDBB", forKey: "accentColorHex")
        for theme in [ReaderTheme.light, .dark] {
            try await assertHostedProminentButtons(for: theme, expectsLightInk: false, tag: "cream-\(theme)")
        }
    }

    @MainActor private var inkSwatches: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.primary)
            Rectangle().fill(.secondaryInk)
            Rectangle().fill(.secondary)
            Rectangle().fill(.tertiary)
        }
        .frame(width: 40, height: 10)
    }

    @MainActor private func expectSwatches(
        _ routed: AccentRenderedPixels, primary: Color, secondary: Color, background: Color, scheme: ColorScheme
    ) throws {
        let primaryPixels = try renderedPixels(
            primary.frame(width: 1, height: 1).background(background).environment(\.colorScheme, scheme)
        )
        let secondaryPixels = try renderedPixels(
            secondary.frame(width: 1, height: 1).background(background).environment(\.colorScheme, scheme)
        )
        #expect(routed.pixel(x: 5, y: 5) == primaryPixels.pixel(x: 0, y: 0))
        #expect(routed.pixel(x: 15, y: 5) == secondaryPixels.pixel(x: 0, y: 0))
        #expect(routed.pixel(x: 25, y: 5) == secondaryPixels.pixel(x: 0, y: 0))
    }
    #endif
}

#if os(iOS)
private struct SectionFilterAccentProbe: View {
    @Environment(\.accentFill) private var fill
    @Environment(\.accentInk) private var ink
    let report: (Color, Color) -> Void

    var body: some View {
        report(fill, ink)
        return Color.clear.frame(width: 1, height: 1)
    }
}

private struct AccentRenderedPixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    func pixel(x: Int, y: Int) -> [UInt8] {
        let offset = (y * width + x) * 4
        return Array(bytes[offset ..< offset + 4])
    }

    func countContrastingInkPixels(on fill: [UInt8], toward label: [UInt8]) -> Int {
        let fillSum = fill.prefix(3).reduce(0) { $0 + Int($1) }
        let labelSum = label.prefix(3).reduce(0) { $0 + Int($1) }
        // Small glyphs can be entirely antialiased: require visible ink in the
        // correct direction, not a font-dependent number of pure-white pixels.
        return stride(from: 0, to: bytes.count, by: 4).filter { offset in
            guard bytes[offset + 3] == 255 else { return false }
            let sum = (0..<3).reduce(0) { $0 + Int(bytes[offset + $1]) }
            return labelSum > fillSum ? sum > fillSum + 60 : sum < fillSum - 60
        }.count
    }
}

@MainActor
private func renderedPixels(_ content: some View, scale: CGFloat = 1) throws -> AccentRenderedPixels {
    // ImageRenderer's first pass can be blank. Warm it before taking the image.
    _ = ImageRenderer(content: Color.clear.frame(width: 1, height: 1)).cgImage
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    _ = renderer.cgImage
    let image = try #require(renderer.cgImage)
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
            data: buffer.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    return AccentRenderedPixels(width: width, height: height, bytes: bytes)
}

@MainActor
private func symbolPixels(
    _ image: some View, tint: Color, theme: ReaderTheme, background: Color
) throws -> AccentRenderedPixels {
    try renderedPixels(
        image
            .font(.system(size: 24))
            .accentTint(tint, on: theme)
            .background(background)
            .environment(\.colorScheme, theme.colorScheme),
        scale: 2
    )
}

private struct HostedSelectDoneProbeView: View {
    @Environment(ThemeManager.self) private var themeManager
    let onBodyButtonFrame: (CGRect) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Button("Continue") {}
                    .fontWeight(.semibold)
                    .buttonStyle(.accentProminent)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onBodyButtonFrame($0) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(themeManager.appTheme.contentBackdrop.ignoresSafeArea())
            .navigationTitle("2 Selected")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(LocalSelectModeActions(
                isSelecting: true,
                selectedWorks: [],
                allSelected: false,
                canSelect: true,
                tint: themeManager.effectiveTint,
                onSelectAll: {},
                onExit: {}
            ))
        }
        .preferredColorScheme(themeManager.appTheme.colorScheme)
        .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
    }
}

private struct HostedSheetConfirmProbeView: View {
    @Environment(ThemeManager.self) private var themeManager
    let onBodyConfirmFrame: (CGRect) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Button {} label: {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .sheetConfirmStyle()
                .buttonBorderShape(.circle)
                .accessibilityLabel("Done")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onBodyConfirmFrame($0) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(themeManager.appTheme.contentBackdrop.ignoresSafeArea())
            .navigationTitle("Sheet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {} label: {
                        Image(systemName: "checkmark")
                    }
                    .sheetConfirmStyle()
                    .accessibilityLabel("Done")
                }
            }
        }
        .preferredColorScheme(themeManager.appTheme.colorScheme)
        .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
    }
}

@MainActor
private func assertHostedProminentButtons(
    for theme: ReaderTheme, expectsLightInk: Bool, tag: String
) async throws {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    let manager = ThemeManager()
    manager.appTheme = theme
    let fill = manager.effectiveTint
    let expectedFill = try renderedPixels(fill.frame(width: 1, height: 1)).pixel(x: 0, y: 0)

    // 1. LocalSelectModeActions trailing Done pill + content `.accentProminent` button.
    var bodyButtonRect = CGRect.zero
    let selectRoot = HostedSelectDoneProbeView { bodyButtonRect = $0 }
        .environment(manager)
        .environment(PrivacyGate())
        .environment(DownloadQueue())
    let selectSnapshot = try await hostAndSnapshot(
        selectRoot, in: scene, windowTint: manager.accentInk, previousKeyWindow: previousKeyWindow
    ) { window in
        let navBar = try #require(firstView(of: UINavigationBar.self, in: window))
        return navBar.convert(navBar.bounds, to: window).intersection(window.bounds)
    }

    let trailingDoneSearch = CGRect(
        x: selectSnapshot.navFrame.maxX - 108,
        y: selectSnapshot.navFrame.minY,
        width: 100,
        height: selectSnapshot.navFrame.height
    )
    let donePill = try #require(
        selectSnapshot.pixels.filledPillBounds(in: trailingDoneSearch, matching: expectedFill, scale: 2),
        "\(tag): trailing Done pill not found with fill \(fill.hexString)"
    )
    try #require(donePill.width >= 40 && donePill.height >= 24, "\(tag): Done pill too small \(donePill)")
    let doneStats = selectSnapshot.pixels.regionStats(in: pillInterior(donePill), scale: 2)
    assertContrastingInk(doneStats, expectsLightInk: expectsLightInk, label: "\(tag) toolbar Done")

    try #require(bodyButtonRect.width >= 40 && bodyButtonRect.height >= 24, "\(tag): body button frame missing")
    let bodyStats = selectSnapshot.pixels.regionStats(in: pillInterior(bodyButtonRect), scale: 2)
    assertContrastingInk(bodyStats, expectsLightInk: expectsLightInk, label: "\(tag) body .accentProminent")

    // 2. `.sheetConfirmStyle()` keeps `.glassProminent`'s inherited `accentInk`
    // fill and computes contrasting inner label ink from that fill (both in a
    // navigation bar and in content, e.g. SettingsView's panel header).
    let sheetFill = manager.accentInk
    let expectedSheetFill = try renderedPixels(sheetFill.frame(width: 1, height: 1)).pixel(x: 0, y: 0)
    let expectsSheetLightInk = ThemeManager.label(on: sheetFill) == .white
    var sheetBodyRect = CGRect.zero
    let sheetRoot = HostedSheetConfirmProbeView { sheetBodyRect = $0 }.environment(manager)
    let sheetSnapshot = try await hostAndSnapshot(
        sheetRoot, in: scene, windowTint: manager.accentInk, previousKeyWindow: previousKeyWindow
    ) { window in
        let navBar = try #require(firstView(of: UINavigationBar.self, in: window))
        return navBar.convert(navBar.bounds, to: window).intersection(window.bounds)
    }
    let confirmSearch = CGRect(
        x: sheetSnapshot.navFrame.maxX - 88,
        y: sheetSnapshot.navFrame.minY,
        width: 80,
        height: sheetSnapshot.navFrame.height
    )
    let confirmPill = try #require(
        sheetSnapshot.pixels.filledPillBounds(in: confirmSearch, matching: expectedSheetFill, scale: 2),
        "\(tag): sheetConfirmStyle toolbar button did not keep accentInk fill \(sheetFill.hexString)"
    )
    let confirmStats = sheetSnapshot.pixels.regionStats(in: pillInterior(confirmPill), scale: 2)
    assertContrastingInk(
        confirmStats, expectsLightInk: expectsSheetLightInk, label: "\(tag) sheetConfirmStyle toolbar"
    )

    try #require(sheetBodyRect.width >= 30 && sheetBodyRect.height >= 30, "\(tag): body sheetConfirmStyle frame missing")
    let sheetBodyPill = try #require(
        sheetSnapshot.pixels.filledPillBounds(in: sheetBodyRect.insetBy(dx: -4, dy: -4), matching: expectedSheetFill, scale: 2),
        "\(tag): sheetConfirmStyle body button did not keep accentInk fill \(sheetFill.hexString)"
    )
    let sheetBodyStats = sheetSnapshot.pixels.regionStats(in: pillInterior(sheetBodyPill), scale: 2)
    assertContrastingInk(
        sheetBodyStats, expectsLightInk: expectsSheetLightInk, label: "\(tag) sheetConfirmStyle body"
    )
}

/// Insets a capsule or circle bounding rect so all four corners sit strictly
/// inside its rounded fill (avoiding page-backdrop pixels at the corners).
private func pillInterior(_ rect: CGRect) -> CGRect {
    let inset = min(rect.width, rect.height) * 0.24
    return rect.insetBy(dx: inset, dy: inset)
}

private func assertContrastingInk(
    _ stats: AccentRenderedPixels.RegionStats, expectsLightInk: Bool, label: String
) {
    if expectsLightInk {
        #expect(stats.maxSum > 600, "\(label) expected white ink on dark fill, got \(stats)")
        #expect(stats.minSum > 60, "\(label) drew dark ink on dark fill, got \(stats)")
    } else {
        #expect(stats.minSum < 120, "\(label) expected black ink on light fill, got \(stats)")
    }
}

@MainActor
private func hostAndSnapshot(
    _ rootView: some View,
    in scene: UIWindowScene,
    windowTint: Color,
    previousKeyWindow: UIWindow?,
    measureNav: (UIWindow) throws -> CGRect
) async throws -> (pixels: AccentRenderedPixels, navFrame: CGRect) {
    let controller = UIHostingController(rootView: rootView)
    let window = UIWindow(windowScene: scene)
    window.tintColor = UIColor(windowTint)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
        window.isHidden = true
        previousKeyWindow?.makeKey()
    }
    window.layoutIfNeeded()
    for _ in 0 ..< 4 { await Task.yield() }
    try await Task.sleep(for: .milliseconds(80))
    window.layoutIfNeeded()
    let navFrame = try measureNav(window)
    let pixels = try snapshotWindowPixels(window, scale: 2)
    return (pixels, navFrame)
}

private struct HostedChromeProbeView: View {
    @Environment(ThemeManager.self) private var themeManager
    @State private var selectedTab: AppTab = .library
    @State private var showingFilters = false

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach([AppTab.home, .library, .browse]) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    NavigationStack {
                        themeManager.appTheme.contentBackdrop
                            .ignoresSafeArea()
                            .navigationTitle(tab.title)
                            .toolbar {
                                ToolbarItem(placement: .primaryAction) {
                                    FilterButton(filtersActive: false, showingFilters: $showingFilters)
                                        .labelStyle(.iconOnly)
                                }
                                ToolbarSpacer(.fixed, placement: .primaryAction)
                                ToolbarItem(placement: .primaryAction) {
                                    ToolbarIconButton(title: "New Collection", systemImage: "plus") {}
                                        .labelStyle(.iconOnly)
                                }
                                ToolbarItem(placement: .primaryAction) {
                                    WorkListMoreMenu {
                                        Button("Select") {}
                                    }
                                }
                            }
                    }
                }
            }
        }
        .preferredColorScheme(themeManager.appTheme.colorScheme)
        .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
    }
}

@MainActor
private func assertHostedBarChrome(for theme: ReaderTheme) async throws {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    let manager = ThemeManager()
    manager.matchAppAndReader = false
    manager.appTheme = theme
    manager.readerTheme = theme.isDarkFamily ? .light : .dark

    let controller = UIHostingController(rootView: HostedChromeProbeView().environment(manager))
    let window = UIWindow(windowScene: scene)
    window.tintColor = UIColor(manager.accentInk)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
        window.isHidden = true
        previousKeyWindow?.makeKey()
    }

    window.layoutIfNeeded()
    for _ in 0 ..< 4 { await Task.yield() }
    try await Task.sleep(for: .milliseconds(80))
    window.layoutIfNeeded()

    let expectedStyle: UIUserInterfaceStyle = theme.colorScheme == .dark ? .dark : .light
    let navBar = try #require(firstView(of: UINavigationBar.self, in: window))
    let tabBar = try #require(firstView(of: UITabBar.self, in: window))
    #expect(window.traitCollection.userInterfaceStyle == expectedStyle || controller.traitCollection.userInterfaceStyle == expectedStyle, "\(theme) host scheme")
    #expect(navBar.traitCollection.userInterfaceStyle == expectedStyle, "\(theme) navBar scheme")
    #expect(tabBar.traitCollection.userInterfaceStyle == expectedStyle, "\(theme) tabBar scheme")

    let snapshot = try snapshotWindowPixels(window, scale: 2)
    let barControls = topBarLeafControls(in: window)
    #expect(barControls.count == 3, "\(theme) expected Filter, +, More controls; got \(barControls)")
    for (index, rect) in barControls.enumerated() {
        let stats = snapshot.regionStats(in: rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.18), scale: 2)
        if theme.isDarkFamily {
            #expect(stats.maxSum > 450, "\(theme) nav control \(index) invisible on dark glass: \(stats)")
        } else {
            #expect(stats.minSum < 420, "\(theme) nav control \(index) invisible on light glass: \(stats)")
        }
        if index == 1 {
            #expect(stats.maxRedMinusBlue > 60, "\(theme) + button lost accent ink: \(stats)")
        }
    }

    let tabFrame = tabBar.convert(tabBar.bounds, to: window).intersection(window.bounds)
    try #require(!tabFrame.isEmpty)
    for tabIndex in 0 ..< 3 {
        let thirdWidth = tabFrame.width / 3
        let iconRect = CGRect(
            x: tabFrame.minX + thirdWidth * CGFloat(tabIndex) + thirdWidth * 0.2,
            y: tabFrame.minY + 4,
            width: thirdWidth * 0.6,
            height: tabFrame.height * 0.52
        )
        let stats = snapshot.regionStats(in: iconRect, scale: 2)
        if theme.isDarkFamily {
            #expect(stats.maxSum > 450, "\(theme) tab \(tabIndex) dark on dark glass: \(stats)")
        } else {
            #expect(stats.minSum < 380, "\(theme) tab \(tabIndex) missing dark/accent ink: \(stats)")
        }
        if tabIndex == 1 {
            #expect(stats.maxRedMinusBlue > 60, "\(theme) selected tab icon lost accent ink: \(stats)")
        }
    }
}

private func firstView<T: UIView>(of type: T.Type, in root: UIView) -> T? {
    if let match = root as? T, !match.isHidden, match.alpha > 0.01 {
        return match
    }
    for child in root.subviews {
        if let found = firstView(of: type, in: child) {
            return found
        }
    }
    return nil
}

private func topBarLeafControls(in window: UIWindow) -> [CGRect] {
    func collect(_ view: UIView) -> [CGRect] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        let descendants = view.subviews.flatMap(collect)
        if !descendants.isEmpty {
            return descendants
        }
        guard view is UIControl else { return [] }
        let rect = view.convert(view.bounds, to: window)
        guard rect.width >= 18, rect.height >= 18,
              rect.minY >= 0, rect.maxY < 160,
              rect.intersects(window.bounds) else {
            return []
        }
        return [rect]
    }
    return collect(window).sorted { $0.minX < $1.minX }
}

@MainActor
private func snapshotWindowPixels(_ window: UIWindow, scale: CGFloat) throws -> AccentRenderedPixels {
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
    var didDraw = false
    let uiImage = renderer.image { _ in
        didDraw = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    try #require(didDraw)
    let image = try #require(uiImage.cgImage)
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
            data: buffer.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    return AccentRenderedPixels(width: width, height: height, bytes: bytes)
}

private extension AccentRenderedPixels {
    struct RegionStats: CustomStringConvertible {
        let minSum: Int
        let maxSum: Int
        let maxRedMinusBlue: Int

        var description: String {
            "minSum=\(minSum) maxSum=\(maxSum) maxR-B=\(maxRedMinusBlue)"
        }
    }

    func regionStats(in rect: CGRect, scale: CGFloat) -> RegionStats {
        let minX = max(0, Int((rect.minX * scale).rounded(.down)))
        let maxX = min(width - 1, Int((rect.maxX * scale).rounded(.up)))
        let minY = max(0, Int((rect.minY * scale).rounded(.down)))
        let maxY = min(height - 1, Int((rect.maxY * scale).rounded(.up)))
        guard minX <= maxX, minY <= maxY else {
            return RegionStats(minSum: 765, maxSum: 0, maxRedMinusBlue: 0)
        }
        var minSum = Int.max
        var maxSum = 0
        var maxRedMinusBlue = Int.min
        for y in minY ... maxY {
            for x in minX ... maxX {
                let rgba = pixel(x: x, y: y)
                let sum = Int(rgba[0]) + Int(rgba[1]) + Int(rgba[2])
                minSum = min(minSum, sum)
                maxSum = max(maxSum, sum)
                maxRedMinusBlue = max(maxRedMinusBlue, Int(rgba[0]) - Int(rgba[2]))
            }
        }
        return RegionStats(minSum: minSum, maxSum: maxSum, maxRedMinusBlue: maxRedMinusBlue)
    }

    /// Bounding box (in points) of pixels in `rect` whose RGB sits close to `fill`.
    /// Liquid Glass prominent platters blend slightly with the backdrop, so a 45-unit
    /// per-channel tolerance matches the tinted pill while rejecting the neutral bar
    /// and any lighter lifted `accentInk` (e.g. #FF7A70 vs #821019 differs by >100).
    func filledPillBounds(in rect: CGRect, matching fill: [UInt8], scale: CGFloat) -> CGRect? {
        let minX = max(0, Int((rect.minX * scale).rounded(.down)))
        let maxX = min(width - 1, Int((rect.maxX * scale).rounded(.up)))
        let minY = max(0, Int((rect.minY * scale).rounded(.down)))
        let maxY = min(height - 1, Int((rect.maxY * scale).rounded(.up)))
        guard minX <= maxX, minY <= maxY else { return nil }
        var left = Int.max
        var right = Int.min
        var top = Int.max
        var bottom = Int.min
        var count = 0
        for y in minY ... maxY {
            for x in minX ... maxX {
                let rgba = pixel(x: x, y: y)
                if abs(Int(rgba[0]) - Int(fill[0])) <= 45,
                   abs(Int(rgba[1]) - Int(fill[1])) <= 45,
                   abs(Int(rgba[2]) - Int(fill[2])) <= 45 {
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = max(bottom, y)
                    count += 1
                }
            }
        }
        guard count >= 100 else { return nil }
        return CGRect(
            x: CGFloat(left) / scale,
            y: CGFloat(top) / scale,
            width: CGFloat(right - left + 1) / scale,
            height: CGFloat(bottom - top + 1) / scale
        )
    }
}
#endif
