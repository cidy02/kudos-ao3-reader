package io.github.cidy02.kudos.ui.subject

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import io.github.cidy02.kudos.reader.settings.ReaderColorTheme
import io.github.cidy02.kudos.reader.settings.skeletonFill
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** WORK-16: skeleton bar colours, mirroring the fill tests in iOS `SkeletonHandoffTests.swift`. */
class SkeletonFillTest {
    private fun hex(color: Color) = String.format("#%06X", color.toArgb() and 0xFFFFFF)

    // iOS skeletonBlocksUseTheThemeFillAndStepForContrast
    @Test fun skeletonBlocksUseTheThemeFillAndStepForContrast() {
        val expected = mapOf(
            ReaderTheme.Light to ("#E9E9EE" to "#D1D1D6"),
            ReaderTheme.Sepia to ("#E4D0B0" to "#CDB892"),
            ReaderTheme.Dark to ("#2C2C2E" to "#3A3A3C"),
            ReaderTheme.Oled to ("#3A3A3C" to "#48484A")
        )
        for (theme in ReaderTheme.entries) {
            val resting = hex(SkeletonFill.color(theme, increaseContrast = false))
            val stepped = hex(SkeletonFill.color(theme, increaseContrast = true))
            assertEquals(expected.getValue(theme).first, resting)
            assertEquals(expected.getValue(theme).second, stepped)
            assertNotEquals(resting, stepped)
        }
        // Sepia is warm: more red than blue.
        val sepia = SkeletonFill.color(ReaderTheme.Sepia, false)
        assertTrue(sepia.red > sepia.blue)
        val oled = SkeletonFill.color(ReaderTheme.Oled, false)
        val dark = SkeletonFill.color(ReaderTheme.Dark, false)
        assertNotEquals("#000000", hex(oled))
        assertTrue(oled.relativeLuminance() > dark.relativeLuminance())
        assertTrue(
            SkeletonFill.color(ReaderTheme.Light, true).relativeLuminance() <
                SkeletonFill.color(ReaderTheme.Light, false).relativeLuminance()
        )
        assertTrue(
            SkeletonFill.color(ReaderTheme.Dark, true).relativeLuminance() >
                SkeletonFill.color(ReaderTheme.Dark, false).relativeLuminance()
        )
        // A reader preset keeps its own step whatever the app theme is.
        val presets = mapOf(
            ReaderColorTheme.Light to ReaderTheme.Light, ReaderColorTheme.Sepia to ReaderTheme.Sepia,
            ReaderColorTheme.Dark to ReaderTheme.Dark, ReaderColorTheme.Oled to ReaderTheme.Oled
        )
        for ((reader, app) in presets) {
            assertEquals(hex(SkeletonFill.color(app, false)), hex(reader.skeletonFill(customPaper = null, increaseContrast = false)))
        }
    }

    // iOS skeletonBarsStandOffAnyCustomPaper: every preset's own fill as the paper, then the ends of
    // the range, both sides of the light/dark split, and strong colours.
    @Test fun skeletonBarsStandOffAnyCustomPaper() {
        val papers = listOf(
            0xFFE9E9EE, 0xFFD1D1D6, 0xFFE4D0B0, 0xFFCDB892, 0xFF2C2C2E, 0xFF3A3A3C, 0xFF48484A,
            0xFFFFFFFF, 0xFF000000, 0xFF757575, 0xFF777777, 0xFFBBBBBB, 0xFFBDBDBD, 0xFF0000FF, 0xFFD00000, 0xFFFFFF00
        )
        for (value in papers) {
            val paper = Color(value)
            for (theme in ReaderColorTheme.entries) {
                val resting = theme.skeletonFill(paper, increaseContrast = false)
                val stepped = theme.skeletonFill(paper, increaseContrast = true)
                assertTrue("${hex(paper)} resting", contrastRatio(resting, paper) >= 1.3)
                assertTrue("${hex(paper)} stepped", contrastRatio(stepped, paper) >= 1.6)
            }
        }
    }
}
