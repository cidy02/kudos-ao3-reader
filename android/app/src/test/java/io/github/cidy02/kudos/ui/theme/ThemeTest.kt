package io.github.cidy02.kudos.ui.theme

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import io.github.cidy02.kudos.reader.settings.ReaderColorTheme
import io.github.cidy02.kudos.reader.settings.backgroundColor
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.contrastRatio
import io.github.cidy02.kudos.ui.subject.readableOn
import io.github.cidy02.kudos.ui.subject.withOpacity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** T-641 and T-419 token values, pinned to iOS (`KudosTests/ReaderThemeTests`, `AccentInkTests`). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ThemeTest {
    private fun hex(color: Color): String = "#%06X".format(color.toArgb() and 0xFFFFFF)

    /** iOS `ReaderThemeTests.darkAppBackgroundReusesReaderBackgroundToken` / `darkAppBackgroundIsLighterThanOLEDBlack`. */
    @Test fun darkAppBackgroundReusesReaderBackgroundToken() {
        assertEquals(SurfaceDark, ReaderColorTheme.Dark.backgroundColor())
        assertEquals(SurfaceDark, ReaderTheme.Dark.cardBackdrop)
        assertEquals("#16161B", hex(SurfaceDark))
        assertNotEquals(Color.Black, SurfaceDark)
        assertNotEquals(SurfaceDark, SurfaceDarkElevated)
        assertNotEquals(SurfaceOled, SurfaceOledElevated)
        assertEquals(Color.Black, ReaderColorTheme.Oled.backgroundColor())
        assertEquals(Color.Black, SurfaceOled)
        assertEquals(Color.Black, ReaderTheme.Oled.cardBackdrop)
    }

    /** iOS `ReaderThemeTests.appCanvasCardsAndInkMatchTheThemesBoard`. */
    @Test fun appCanvasCardsAndInkMatchTheThemesBoard() {
        data class Row(val theme: ReaderTheme, val canvas: String, val card: String, val ink: String, val muted: String)
        val rows = listOf(
            Row(ReaderTheme.Sepia, "#FBF0D9", "#F1E3C5", "#2E241B", "#6B645A"),
            Row(ReaderTheme.Dark, "#16161B", "#222228", "#F2F2F7", "#AEAEB2"),
            Row(ReaderTheme.Oled, "#000000", "#1C1C1E", "#F2F2F7", "#AEAEB2")
        )
        for (row in rows) {
            val theme = row.theme
            val tokens = KudosTokens.of(theme)
            assertEquals("$theme content", row.canvas, hex(theme.contentBackdrop))
            assertEquals("$theme canvas", row.canvas, hex(theme.cardBackdrop))
            assertEquals("$theme tokens canvas", row.canvas, hex(tokens.background))
            assertEquals("$theme tokens content", row.canvas, hex(tokens.contentBackground))
            assertEquals("$theme form sheet", row.canvas, hex(tokens.formSheetGround))
            assertEquals("$theme card", row.card, hex(theme.cardSurface))
            assertEquals("$theme tokens card", row.card, hex(tokens.cardFill))
            assertEquals("$theme ink", row.ink, hex(theme.primaryInk))
            assertEquals("$theme muted", row.muted, hex(theme.secondaryInk))
            // The board has two text tones: tertiary captions use the muted ink.
            assertEquals("$theme tertiary", theme.secondaryInk, theme.tertiaryInk)
            val separator = if (theme == ReaderTheme.Sepia) Color(0xFF3C280A).withOpacity(0.14) else Color.White.withOpacity(0.10)
            assertEquals("$theme separator", separator, theme.separator)
            // iOS `subjectPanelFill`: the card tone off Light.
            assertEquals("$theme panel", theme.cardSurface, tokens.panelFill)
            assertEquals(1f, theme.primaryInk.alpha)
            assertEquals(1f, theme.secondaryInk.alpha)
        }
    }

    /** iOS `ReaderThemeTests.lightHasNoCustomAppSurfaces`: Light keeps the system's grouped surfaces. */
    @Test fun lightKeepsTheSystemSurfaces() {
        val light = ReaderTheme.Light
        assertEquals("#F2F2F7", hex(light.cardBackdrop))
        assertEquals(Color.White, light.contentBackdrop)
        assertEquals(Color.White, light.cardSurface)
        assertEquals(Color.Black, light.primaryInk)
        assertEquals(Color(60f / 255f, 60f / 255f, 67f / 255f).withOpacity(0.6), light.secondaryInk)
        assertEquals(Color(60f / 255f, 60f / 255f, 67f / 255f).withOpacity(0.3), light.tertiaryInk)
        assertEquals(light.glassFill(0.09), KudosTokens.of(light).panelFill)
        assertNull(light.accessibleSegmentFill(Ao3Red))
    }

    /** iOS `ReaderThemeTests.appTextClearsFourPointFiveToOneOnCanvasAndCards`. */
    @Test fun appTextClearsFourPointFiveToOneOnCanvasAndCards() {
        for (theme in listOf(ReaderTheme.Sepia, ReaderTheme.Dark, ReaderTheme.Oled)) {
            val fill = requireNotNull(parseHexColorOrNull(defaultAccentHex(theme)))
            val accentInk = theme.accentInk(fill)
            for (surface in listOf(theme.contentBackdrop, theme.cardSurface)) {
                assertTrue("$theme primary", contrastRatio(theme.primaryInk, surface) >= 4.5)
                assertTrue("$theme secondary", contrastRatio(theme.secondaryInk, surface) >= 4.5)
                assertTrue("$theme accent", contrastRatio(accentInk, surface) >= 4.5)
            }
        }
    }

    /**
     * iOS `AccentInkTests.unchosenAccentUsesTheThemesBoardRedInk` and `defaultAccentIsAO3Red821019`:
     * nothing stored and the legacy #990000 read as #990000 on Sepia and AO3 Red elsewhere, with
     * the board's #FF7A70 ink on Dark and OLED. Reading never rewrites the stored string.
     */
    @Test fun unchosenAccentResolvesPerThemeAndKeepsLegacyRedOnSepia() {
        assertEquals(0xFF821019.toInt(), Ao3Red.toArgb())
        assertEquals("#821019", DefaultAccentHex)
        assertEquals("#990000", LegacyDefaultAccentHex)
        for (stored in listOf(null, "", "#990000", " #990000 ")) {
            assertEquals("#821019", readingAccentHex(stored, ReaderTheme.Light))
            assertEquals("#821019", readingAccentHex(stored, ReaderTheme.Dark))
            assertEquals("#821019", readingAccentHex(stored, ReaderTheme.Oled))
            assertEquals("#990000", readingAccentHex(stored, ReaderTheme.Sepia))
            assertEquals("#821019", resolvedAccentHex(stored))
        }
        // A malformed string is not a colour: the theme's default paints (iOS `accentColor`).
        assertEquals("#821019", resolvedAccentHex("not-a-hex"))
        assertEquals("#990000", resolvedAccentHex("not-a-hex", ReaderTheme.Sepia))
        assertEquals("#7B2D6B", resolvedAccentHex("#7B2D6B", ReaderTheme.Sepia))

        assertEquals(LegacyAccentRed, ReaderTheme.Sepia.defaultAccent)
        assertEquals(LegacyAccentRed, KudosTokens.of(ReaderTheme.Sepia).accent)
        assertEquals(LegacyAccentRed, KudosTokens.of(ReaderTheme.Sepia).accentInk)
        assertEquals(Ao3Red, KudosTokens.of(ReaderTheme.Light).accent)
        assertEquals(Ao3Red, KudosTokens.of(ReaderTheme.Light).accentInk)
        for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
            val tokens = KudosTokens.of(theme)
            assertEquals(Ao3Red, tokens.accent)
            assertEquals("#FF7A70", hex(tokens.accentInk))
        }
        // Explicit AO3 Red is a choice, distinct from unchosen: Sepia takes it.
        assertEquals(Ao3Red, accentColorFor("#821019", ReaderTheme.Sepia))
        assertEquals(LegacyAccentRed, accentColorFor(null, ReaderTheme.Sepia))
        assertEquals(LegacyAccentRed, accentColorFor("#990000", ReaderTheme.Sepia))
        assertEquals(Ao3Red, accentColorFor("#990000", ReaderTheme.Dark))
    }

    /** iOS `AccentInkTests.sepiaDefaultAccentUsesBoardRedInkOnIndependentDarkPaper`. */
    @Test fun sepiaDefaultRedTakesTheBoardInkOnDarkPaper() {
        for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
            val ink = theme.accentInk(LegacyAccentRed)
            assertEquals("#FF7A70", hex(ink))
            assertTrue(contrastRatio(ink, theme.cardBackdrop) >= 4.5)
            assertTrue(contrastRatio(ink, theme.cardSurface) >= 4.5)
            assertEquals(LegacyAccentRed, theme.appTint(LegacyAccentRed))
        }
    }

    /** iOS `AccentInkTests.eachNamedAccentKeepsItsFillAndDarkAndSepiaSteps`. */
    @Test fun eachNamedAccentKeepsItsFillAndDarkAndSepiaSteps() {
        data class Expected(val name: String, val fill: String, val dark: String, val sepia: String)
        val table = listOf(
            Expected("AO3 Red", "#821019", "#FF7A70", "#821019"),
            Expected("Plum", "#7B2D6B", "#D88BC7", "#7B2D6B"),
            Expected("Ink Blue", "#24508F", "#7FA6E8", "#24508F"),
            Expected("Deep Teal", "#11707A", "#5CC3CC", "#0F656E"),
            Expected("Forest", "#2F6B4F", "#7CC59E", "#2F6B4F"),
            Expected("Ochre", "#9A5B00", "#E7A84B", "#854E00"),
            Expected("Sepia Brown", "#9A6732", "#D4A16A", "#7D5328")
        )
        assertEquals(7, AppAccents.all.size)
        assertEquals(table.map { it.name }, AppAccents.all.map { it.name })
        for (row in table) {
            val accent = AppAccents.all.single { it.name == row.name }
            assertEquals(row.fill, accent.fillHex)
            assertEquals(row.dark, accent.darkInkHex)
            assertEquals(row.sepia, accent.sepiaInkHex)
            assertEquals(row.fill == "#821019", accent.isDefault)
            assertEquals(row.fill, hex(accent.fill))
            assertEquals(accent, AppAccents.named(row.fill.lowercase()))
            for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
                assertEquals(row.dark, hex(theme.accentInk(accent.fill)))
                val tokens = KudosTokens.of(theme, accent.fill)
                assertEquals(accent.fill, tokens.accent)
                assertEquals(accent.darkInk, tokens.accentInk)
                assertEquals(accent.darkInk, theme.scopePalette(accent.fill).controlInk)
                assertEquals(accent.fill, theme.scopePalette(accent.fill).tint)
            }
            assertEquals(row.fill, hex(ReaderTheme.Light.accentInk(accent.fill)))
            assertEquals(row.sepia, hex(ReaderTheme.Sepia.accentInk(accent.fill)))
            // Sepia applies the chosen accent: the fill as picked, its Sepia step for text.
            val sepia = KudosTokens.of(ReaderTheme.Sepia, accent.fill)
            assertEquals(accent.fill, sepia.accent)
            assertEquals(accent.sepiaInk, sepia.accentInk)
            assertEquals(accent.fill, ReaderTheme.Sepia.scopePalette(accent.fill).tint)
        }
    }

    /** iOS `AccentInkTests.everyNamedAccentClearsContrastOnSepiaDarkAndFill`. */
    @Test fun everyNamedAccentClearsContrastOnSepiaDarkAndFill() {
        val sepia = ReaderTheme.Sepia
        for (accent in AppAccents.all) {
            val sepiaInk = sepia.accentInk(accent.fill)
            assertTrue("${accent.name} on Sepia base", contrastRatio(sepiaInk, sepia.cardBackdrop) >= 4.5)
            assertTrue("${accent.name} on Sepia card", contrastRatio(sepiaInk, sepia.cardSurface) >= 4.5)
            for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
                val darkInk = theme.accentInk(accent.fill)
                assertTrue("${accent.name} on $theme", contrastRatio(darkInk, theme.cardBackdrop) >= 4.5)
                assertTrue("${accent.name} on $theme card", contrastRatio(darkInk, theme.cardSurface) >= 4.5)
            }
            assertTrue("white on ${accent.name}", contrastRatio(Color.White, accent.fill) >= 4.5)
        }
    }

    /**
     * iOS `AccentInkTests.readableWhiteMixRoundsToTheFirstLegibleByteStep` and
     * `aCustomColourUsesTheReadableStep`: a custom colour mixes toward white on the #16161B canvas.
     */
    @Test fun customColoursMixTowardWhiteOnTheNewDarkCanvas() {
        val red = Color(0xFF990000)
        assertEquals("#C26666", hex(red.readableOn(ReaderTheme.Dark.cardBackdrop)))
        assertEquals("#BD5959", hex(red.readableOn(ReaderTheme.Oled.cardBackdrop)))
        assertTrue(contrastRatio(Color(0xFFBD5959), ReaderTheme.Dark.cardBackdrop) < 4.5)

        val custom = Color(0xFF2468AC)
        assertNull(AppAccents.named(custom))
        for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
            val tokens = KudosTokens.of(theme, custom)
            assertEquals(custom, tokens.accent)
            assertEquals(custom.readableOn(theme.cardBackdrop), tokens.accentInk)
            assertTrue(contrastRatio(tokens.accentInk, theme.cardBackdrop) >= 4.5)
        }
        // iOS `lightAndSepiaKeepTheTintItself`: a custom colour stays itself on Light and Sepia.
        assertEquals(custom, ReaderTheme.Light.accentInk(custom))
        assertEquals(custom, ReaderTheme.Sepia.accentInk(custom))
        // iOS `anAlreadyReadableColourIsReturnedUnchanged`.
        assertEquals(Color.White, ReaderTheme.Dark.accentInk(Color.White))
    }

    /** iOS `AccentInkTests.aMalformedStoredHexSelectsThemeDefaultInThePicker`. */
    @Test fun pickerShowsTheThemesDefaultForUnchosenAndMalformedAccents() {
        assertEquals("#821019", AppAccents.pickerHex(null))
        assertEquals("#821019", AppAccents.pickerHex("nope"))
        assertEquals("AO3 Red", AppAccents.named(AppAccents.pickerHex("nope"))?.name)
        assertEquals("#990000", AppAccents.pickerHex("nope", ReaderTheme.Sepia))
        assertEquals("#990000", AppAccents.pickerHex(null, ReaderTheme.Sepia))
        assertEquals("#2468AC", AppAccents.pickerHex("#2468AC"))
        assertNull(AppAccents.named(AppAccents.pickerHex("#2468AC")))
        assertEquals("#821019", AppAccents.pickerHex("#821019", ReaderTheme.Sepia))
    }

    /** iOS `ReaderThemeTests.includeColorDiffersFromExcludeColorOnEveryTheme` and the `SemanticThemeColors` values. */
    @Test fun semanticColoursMatchIosAndKeepIncludeApartFromExclude() {
        val expected = mapOf(
            ReaderTheme.Light to listOf("#CC2626", "#E6A60D", "#338C40"),
            ReaderTheme.Sepia to listOf("#9E3324", "#B8851A", "#598033"),
            ReaderTheme.Dark to listOf("#F26161", "#FFC733", "#66C773"),
            ReaderTheme.Oled to listOf("#F26161", "#FFC733", "#66C773")
        )
        for ((theme, hexes) in expected) {
            val colours = theme.semanticColors
            assertEquals("$theme error", hexes[0], hex(colours.error))
            assertEquals("$theme favourite", hexes[1], hex(colours.favorite))
            assertEquals("$theme success", hexes[2], hex(colours.success))
            assertEquals(colours.success, colours.include)
            assertEquals(colours.error, colours.exclude)
            assertNotEquals(colours.include, colours.exclude)
            assertEquals(colours, KudosTokens.of(theme).semantic)
        }
    }

    /** iOS `accessibleSegmentFill(accentInk:)`: a 3:1 step of the accent ink on the card tone. */
    @Test fun accessibleSegmentFillClearsThreeToOneOnTheCard() {
        for (theme in listOf(ReaderTheme.Sepia, ReaderTheme.Dark, ReaderTheme.Oled)) {
            for (accent in AppAccents.all) {
                val ink = theme.accentInk(accent.fill)
                val fill = requireNotNull(theme.accessibleSegmentFill(ink))
                assertTrue("$theme ${accent.name}", contrastRatio(fill, theme.cardSurface) >= 3.0)
            }
        }
    }
}
