package io.github.cidy02.kudos.ui.subject

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import io.github.cidy02.kudos.ui.theme.Ao3Red
import io.github.cidy02.kudos.ui.theme.AppAccents
import io.github.cidy02.kudos.ui.theme.LegacyAccentRed
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubjectPaletteTest {
    @Test
    fun hsbMatchesThePrimaryColours() {
        assertClose(Color.Red, hsb(0.0, 1.0, 1.0))
        assertClose(Color.Green, hsb(1.0 / 3.0, 1.0, 1.0))
        assertClose(Color.Blue, hsb(2.0 / 3.0, 1.0, 1.0))
        val darkenedRed = hsb(0.0, 0.48, 0.86)
        assertEquals(0.86f, darkenedRed.red, 0.01f)
        assertEquals(0.4472f, darkenedRed.green, 0.01f)
        assertEquals(0.4472f, darkenedRed.blue, 0.01f)
    }

    @Test
    fun hueComponentMatchesTheWheelAndGreyIsZero() {
        assertEquals(0.0, Color.Red.hueComponent(), 0.001)
        assertEquals(2.0 / 3.0, Color.Blue.hueComponent(), 0.01)
        assertEquals(0.0, Color.Gray.hueComponent(), 0.0001)
    }

    @Test
    fun aDerivedHueUsesTheSaturationTable() {
        val hue = 38.0 / 360.0
        val dark = SubjectPalette.fromHue(hue, ReaderTheme.Dark)
        assertClose(hsb(hue, 0.48, 0.86), dark.accent)
        assertClose(hsb(hue, 0.18, 0.97), dark.accentOnFill)
        assertClose(hsb(hue, 0.72, 0.52, 0.36), dark.washStops[0].color)
        assertClose(hsb(hue, 0.72, 0.52, 0.24), dark.washStops[1].color)
        assertClose(dark.accent.withOpacity(0.24), dark.chipFill)
        assertClose(dark.accent.withOpacity(0.50), dark.chipStroke)
        assertClose(Ao3Red.withOpacity(0.24), dark.controlChipFill)
        assertClose(Ao3Red.withOpacity(0.50), dark.controlChipStroke)
        assertClose(hsb(hue, 0.54, 0.36), dark.cardWashColors[0])
        assertClose(hsb(hue, 0.52, 0.155), dark.cardWashColors[1])
        assertEquals(1f, dark.cardWashColors[0].alpha, 0.001f)
        assertClose(hsb(hue, 0.53, 0.36, 0.40), dark.rowWashColors[0])
        assertClose(hsb(hue, 0.50, 0.60, 0.15), dark.panelWashColors[0])
        assertEquals(0f, dark.cardBorder.alpha, 0.001f)

        val light = SubjectPalette.fromHue(hue, ReaderTheme.Light)
        assertClose(hsb(hue, 0.72, 0.52), light.accent)
        assertClose(hsb(hue, 0.72, 0.52, 0.20), light.washStops[0].color)
        assertClose(light.accent.withOpacity(0.16), light.chipFill)
        assertClose(light.accent.withOpacity(0.40), light.chipStroke)
        assertClose(Ao3Red.withOpacity(0.16), light.controlChipFill)
        assertClose(Ao3Red.withOpacity(0.40), light.controlChipStroke)
        assertClose(light.accent.withOpacity(0.16), light.cardBorder)

        val sepia = SubjectPalette.fromHue(hue, ReaderTheme.Sepia)
        // A hue whose Sepia accent already reads on Sepia's card keeps the table value.
        assertClose(hsb(hue, 0.60, 0.48), sepia.accent)
        assertClose(hsb(hue, 0.72, 0.52, 0.14), sepia.washStops[0].color)
    }

    /** iOS `SubjectPaletteTests.bothPathsUseTheSameStopPositions` and `theWashEndsTransparentOnBothPaths`. */
    @Test
    fun bothPathsUseTheSameStopPositionsAndEndTransparent() {
        val expected = listOf(0f, 0.35f, 0.65f, 1f)
        assertEquals(expected, SubjectWashGeometry.locations)
        for (theme in ReaderTheme.entries) {
            val picked = SubjectPalette.fromColor(Color(0xFF5C8C99), theme).washStops
            val derived = SubjectPalette.fromHue(0.1, theme).washStops
            assertEquals(expected, picked.map { it.location })
            assertEquals(expected, derived.map { it.location })
            assertEquals(0f, picked.last().color.alpha, 0.0001f)
            assertEquals(0f, derived.last().color.alpha, 0.0001f)
        }
    }

    /** iOS `SubjectPaletteTests.pickedAndDerivedWashesReachTheBoardStops`: one colour, per-theme strength. */
    @Test
    fun pickedAndDerivedWashesReachTheBoardStops() {
        val picked = Color(0xFF257784)
        val hue = 188.0 / 360
        val derived = hsb(hue, 0.72, 0.52)
        val expected = mapOf(
            ReaderTheme.Light to floatArrayOf(0.20f, 0.12f, 0.05f, 0f),
            ReaderTheme.Sepia to floatArrayOf(0.14f, 0.10f, 0.05f, 0f),
            ReaderTheme.Dark to floatArrayOf(0.36f, 0.24f, 0.12f, 0f),
            ReaderTheme.Oled to floatArrayOf(0.40f, 0.28f, 0.14f, 0f)
        )
        for ((theme, alphas) in expected) {
            val pickedStops = SubjectPalette.fromColor(picked, theme).washStops
            val derivedStops = SubjectPalette.fromHue(hue, theme).washStops
            assertEquals(alphas.map { it.toDouble() }, SubjectWashGeometry.opacities(theme).map { it.toFloat().toDouble() })
            alphas.forEachIndexed { index, alpha ->
                assertSameRgb("$theme picked wash $index", picked, pickedStops[index].color, alpha)
                if (alpha > 0f) assertSameRgb("$theme derived wash $index", derived, derivedStops[index].color, alpha)
            }
        }
    }

    /** iOS `SubjectPaletteTests.boardKickerTonesKeepTheSubjectHue`. */
    @Test
    fun boardKickerTonesKeepTheSubjectHue() {
        val hue = 188.0 / 360
        val light = SubjectPalette.fromHue(hue, ReaderTheme.Light)
        assertEquals(light.accent, light.kickerInk)
        val expected = mapOf(
            ReaderTheme.Sepia to 0xFF2C656D.toInt(),
            ReaderTheme.Dark to 0xFF70CDDB.toInt(),
            ReaderTheme.Oled to 0xFF70CDDB.toInt()
        )
        for ((theme, argb) in expected) {
            val ink = SubjectPalette.fromHue(hue, theme).kickerInk
            assertEquals("$theme kicker", argb, ink.toArgb())
            assertTrue(contrastRatio(ink, theme.contentBackdrop) >= 4.5)
            assertTrue(contrastRatio(ink, theme.cardSurface) >= 4.5)
        }
    }

    /** iOS `SubjectPaletteTests.yellowOnSepiaAndBlueOnDarkKeepSmallLabelsLegible`. */
    @Test
    fun yellowOnSepiaAndBlueOnDarkKeepSmallLabelsLegible() {
        for ((theme, hue) in listOf(ReaderTheme.Sepia to 60.0, ReaderTheme.Dark to 240.0, ReaderTheme.Oled to 240.0)) {
            val ink = SubjectPalette.fromHue(hue / 360, theme).kickerInk
            assertTrue("$theme $hue", contrastRatio(ink, theme.cardSurface) >= 4.5)
        }
    }

    /** iOS `SubjectPaletteTests.sepiaSubjectAccentTextClearsContrastForYellowHues`. */
    @Test
    fun sepiaSubjectAccentTextClearsContrastForYellowHues() {
        for (hue in listOf(60.0, 65.0, 75.0)) {
            val accent = SubjectPalette.fromHue(hue / 360, ReaderTheme.Sepia).accent
            assertTrue("$hue", contrastRatio(accent, ReaderTheme.Sepia.cardSurface) >= 4.5)
        }
    }

    /** `hsl` matches iOS `CoverArt.hsl`, and `legibleOn` darkens on a pale page and lifts on a dark one. */
    @Test
    fun hslAndLegibleMatchIos() {
        assertClose(Color.Red, hsl(0.0, 1.0, 0.5))
        assertClose(Color(0xFF00FF00), hsl(120.0, 1.0, 0.5))
        assertClose(Color.Blue, hsl(240.0, 1.0, 0.5))
        assertClose(Color(0xFF808080), hsl(30.0, 0.0, 0.5))
        val yellow = Color(0xFFFFE000)
        val onPaper = yellow.legibleOn(Color.White)
        assertTrue(onPaper.relativeLuminance() < yellow.relativeLuminance())
        assertTrue(contrastRatio(onPaper, Color.White) >= 4.5)
        val navy = Color(0xFF101850)
        assertEquals(navy.readableOn(Color.Black), navy.legibleOn(Color.Black))
        assertEquals(Color.Black, Color.Black.legibleOn(Color.White))
    }

    @Test
    fun aPickedColourReachesBackgroundsAsItselfAtAlpha() {
        val picked = Color(0xFF5C8C99)
        val washAlphas = mapOf(
            ReaderTheme.Dark to floatArrayOf(0.36f, 0.24f, 0.12f, 0f),
            ReaderTheme.Oled to floatArrayOf(0.40f, 0.28f, 0.14f, 0f),
            ReaderTheme.Light to floatArrayOf(0.20f, 0.12f, 0.05f, 0f),
            ReaderTheme.Sepia to floatArrayOf(0.14f, 0.10f, 0.05f, 0f)
        )
        for ((theme, alphas) in washAlphas) {
            val palette = SubjectPalette.fromColor(picked, theme)
            alphas.forEachIndexed { index, alpha ->
                assertSameRgb("$theme wash $index", picked, palette.washStops[index].color, alpha)
            }
            val card = if (theme.isDarkFamily) floatArrayOf(0.55f, 0.25f) else floatArrayOf(0.22f, 0.10f)
            val row = if (theme.isDarkFamily) floatArrayOf(0.30f, 0.14f) else floatArrayOf(0.18f, 0.10f)
            val panel = if (theme.isDarkFamily) floatArrayOf(0.15f, 0.06f) else floatArrayOf(0.14f, 0.05f)
            card.forEachIndexed { index, alpha ->
                assertSameRgb("$theme card $index", picked, palette.cardWashColors[index], alpha)
            }
            row.forEachIndexed { index, alpha ->
                assertSameRgb("$theme row $index", picked, palette.rowWashColors[index], alpha)
            }
            panel.forEachIndexed { index, alpha ->
                assertSameRgb("$theme panel $index", picked, palette.panelWashColors[index], alpha)
            }
        }
    }

    @Test
    fun twoAccentsSharingAHueDoNotWashTheSame() {
        val muted = hsb(0.95, 0.22, 0.62)
        val vivid = hsb(0.95, 1.0, 1.0)
        for (theme in ReaderTheme.entries) {
            val mutedStop = SubjectPalette.fromColor(muted, theme).washStops.first().color
            val vividStop = SubjectPalette.fromColor(vivid, theme).washStops.first().color
            assertNotEquals(mutedStop, vividStop)
        }
        val derived = SubjectPalette.fromHue(0.58, ReaderTheme.Dark).washStops.first().color
        val asPicked = SubjectPalette.fromColor(hsb(0.58, 1.0, 1.0), ReaderTheme.Dark).washStops.first().color
        assertNotEquals(derived, asPicked)
    }

    /** iOS `AccentInkTests.sepiaFollowsStoredPlumAO3RedAndSepiaBrown` / `subjectPalettesKeepTheirIdentityOutOfControlTint`. */
    @Test
    fun controlsUseTheChosenAppColourOnEveryThemeAndSubjectsKeepTheirIdentity() {
        val subject = Color(0xFF336699)
        for (chosen in listOf(AppAccents.Plum.fill, Ao3Red, AppAccents.SepiaBrown.fill)) {
            for (theme in ReaderTheme.entries) {
                assertEquals(chosen.toArgb(), SubjectPalette.controlColor(chosen, theme).toArgb())
                assertEquals(chosen.toArgb(), SubjectPalette.fromColor(subject, theme, appAccent = chosen).tint.toArgb())
                assertEquals(chosen.toArgb(), theme.scopePalette(chosen).tint.toArgb())
                val tokens = KudosTokens.of(theme, chosen)
                assertEquals(chosen.toArgb(), tokens.accent.toArgb())
                assertEquals(chosen.toArgb(), tokens.scopePalette.tint.toArgb())
            }
        }
        val dark = SubjectPalette.fromColor(subject, ReaderTheme.Dark, appAccent = AppAccents.Plum.fill)
        assertNotEquals(dark.accent.toArgb(), dark.tint.toArgb())
        // Sepia Brown's text step on Sepia; its fill elsewhere on light grounds.
        assertEquals(0xFF7D5328.toInt(), KudosTokens.of(ReaderTheme.Sepia, AppAccents.SepiaBrown.fill).accentInk.toArgb())
        assertEquals(0xFF9A6732.toInt(), KudosTokens.of(ReaderTheme.Light, AppAccents.SepiaBrown.fill).accentInk.toArgb())
        assertEquals(0xFFD4A16A.toInt(), KudosTokens.of(ReaderTheme.Dark, AppAccents.SepiaBrown.fill).accentInk.toArgb())

        // With no app accent and none chosen, a palette's controls take its theme's default.
        assertEquals(LegacyAccentRed.toArgb(), SubjectPalette.fromHue(0.3, ReaderTheme.Sepia).tint.toArgb())
        assertEquals(Ao3Red.toArgb(), SubjectPalette.fromHue(0.3, ReaderTheme.Dark).tint.toArgb())

        assertEquals(Color.White, SubjectPalette.label(Color(0xFF821019)))
        assertEquals(Color.Black, SubjectPalette.label(Color.White))
        assertTrue(Color(0xFF821019).relativeLuminance() < 0.179)
        assertEquals(1.0, Color.White.relativeLuminance(), 0.001)
        assertEquals(0.0, Color.Black.relativeLuminance(), 0.001)
    }

    @Test
    fun glassAndPageColoursFollowTheTheme() {
        val dark = KudosTokens.of(ReaderTheme.Dark, Ao3Red)
        assertEquals(0x16 / 255f, dark.background.red, 0.001f)
        assertEquals(0x1B / 255f, dark.background.blue, 0.001f)
        assertEquals(ReaderTheme.Dark.cardSurface, dark.panelFill)
        assertEquals(0.09f, dark.glassFill(0.09).alpha, 0.001f)
        assertEquals(1f, dark.glassFill(0.09).red, 0.001f)
        val stroke = dark.glassStroke(0.16)
        assertEquals(0.16f, stroke.alpha, 0.001f)
        assertEquals(1f, stroke.red, 0.001f)

        val light = KudosTokens.of(ReaderTheme.Light, Ao3Red)
        // Compose packs sRGB into 8 bits, so 0.16 * 0.55 lands one level off 0.088.
        assertEquals(0.16 * 0.55, light.glassStroke(0.16).alpha.toDouble(), 1.0 / 255.0)
        assertEquals(0f, light.glassFill().red, 0.001f)
        assertEquals(242f / 255f, light.background.red, 0.001f)

        assertEquals(0f, ReaderTheme.Oled.cardBackdrop.red, 0.001f)
        assertEquals(0xFFFBF0D9.toInt(), ReaderTheme.Sepia.cardBackdrop.toArgb())
        assertEquals(0xFFF1E3C5.toInt(), ReaderTheme.Sepia.cardSurface.toArgb())
    }

    private fun assertClose(expected: Color, actual: Color) {
        assertEquals(expected.alpha, actual.alpha, 0.002f)
        assertEquals(expected.red, actual.red, 0.002f)
        assertEquals(expected.green, actual.green, 0.002f)
        assertEquals(expected.blue, actual.blue, 0.002f)
    }

    private fun assertSameRgb(message: String, expected: Color, actual: Color, alpha: Float) {
        assertEquals("$message alpha", alpha, actual.alpha, 0.002f)
        assertEquals("$message red", expected.red, actual.red, 0.002f)
        assertEquals("$message green", expected.green, actual.green, 0.002f)
        assertEquals("$message blue", expected.blue, actual.blue, 0.002f)
    }

    @Test
    fun namedAccentsMatchTheAccentOptionsBoardAndEveryInkHoldsFourPointFiveToOneOnDark() {
        val expected = listOf(
            Triple("AO3 Red", "#821019", "#FF7A70"),
            Triple("Plum", "#7B2D6B", "#D88BC7"),
            Triple("Ink Blue", "#24508F", "#7FA6E8"),
            Triple("Deep Teal", "#11707A", "#5CC3CC"),
            Triple("Forest", "#2F6B4F", "#7CC59E"),
            Triple("Ochre", "#9A5B00", "#E7A84B"),
            Triple("Sepia Brown", "#9A6732", "#D4A16A")
        )
        assertEquals(expected, AppAccents.all.map { Triple(it.name, it.fillHex, it.darkInkHex) })
        assertTrue(AppAccents.Ao3Red.isDefault)
        assertTrue(AppAccents.all.drop(1).none { it.isDefault })

        for (accent in AppAccents.all) {
            for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
                val tokens = KudosTokens.of(theme, accent.fill)
                assertEquals(accent.fill, tokens.accent)
                assertEquals(accent.darkInk, tokens.accentInk)
                val ratio = contrastRatio(tokens.accentInk, theme.cardBackdrop)
                assertTrue(
                    "${accent.name} on $theme contrast $ratio < 4.5",
                    ratio >= 4.5
                )
            }
            val light = KudosTokens.of(ReaderTheme.Light, accent.fill)
            assertEquals(light.accent, light.accentInk)
            val sepia = KudosTokens.of(ReaderTheme.Sepia, accent.fill)
            assertEquals(accent.sepiaInk, sepia.accentInk)
        }

        // Custom colours lift via readableOn on Dark and OLED while fills stay exact.
        for (custom in listOf(Color(0xFF001166), Color(0xFF2468AC), Color(0xFFFFD54F))) {
            for (theme in listOf(ReaderTheme.Dark, ReaderTheme.Oled)) {
                val tokens = KudosTokens.of(theme, custom)
                assertEquals(custom, tokens.accent)
                assertEquals(custom.readableOn(theme.cardBackdrop), tokens.accentInk)
                assertTrue(contrastRatio(tokens.accentInk, theme.cardBackdrop) >= 4.5)
            }
        }

        assertEquals("#821019", AppAccents.pickerHex(null))
        assertEquals("#821019", AppAccents.pickerHex(""))
        assertEquals("#821019", AppAccents.pickerHex("#990000"))
        assertEquals("#821019", AppAccents.pickerHex("not-a-hex"))
        assertEquals("#2468ac", AppAccents.pickerHex(" #2468ac "))
        assertNull(AppAccents.named("#990000"))
        assertEquals(AppAccents.Plum, AppAccents.named(" #7b2d6b "))
    }
}
