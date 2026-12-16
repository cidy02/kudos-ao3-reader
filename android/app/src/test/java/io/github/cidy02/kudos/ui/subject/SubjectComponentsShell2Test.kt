package io.github.cidy02.kudos.ui.subject

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.isHeading
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.hasText
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * SHELL-2's drawn components: chips switch to the card corner at accessibility text sizes (T-484),
 * the wash sits on the content ground, panels use the theme's panel fill, and the page heading
 * keeps its subtitle and trailing view on one line only when they fit.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h900dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SubjectComponentsShell2Test {
    @get:Rule val compose = createComposeRule()

    private lateinit var view: View

    // Drawing the Compose view into a bitmap works in Robolectric's native graphics mode.
    private fun pixel(point: Offset): Color {
        var result = Color.Unspecified
        compose.runOnIdle {
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            result = Color(bitmap.getPixel(point.x.toInt(), point.y.toInt()))
            bitmap.recycle()
        }
        return result
    }

    private fun bounds(tag: String): Rect = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot

    private fun Rect.inset(dp: Dp): Offset = with(compose.density) { Offset(left + dp.toPx(), top + dp.toPx()) }

    private fun assertColor(expected: Color, actual: Color) {
        assertEquals(expected.red, actual.red, 0.012f)
        assertEquals(expected.green, actual.green, 0.012f)
        assertEquals(expected.blue, actual.blue, 0.012f)
    }

    @Test fun chipsTakeTheCardCornerOnlyAtAccessibilitySizesAndPillsStayCapsules() {
        var scale by mutableFloatStateOf(1.8f)
        val words = "No Archive Warnings Apply to this long tag"
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                view = LocalView.current
                val density = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
                    Column(Modifier.background(Color.White).width(170.dp)) {
                        SubjectChip(words, style = SubjectChipStyle.Tinted, maxLines = 3, modifier = Modifier.testTag("tinted"))
                        SubjectChip(words, style = SubjectChipStyle.Pill(isSelected = true), maxLines = 3, modifier = Modifier.testTag("pill"))
                    }
                }
            }
        }
        compose.waitForIdle()
        // Tall enough that a capsule's ends (half the height) are far rounder than the card corner.
        assertTrue(bounds("tinted").height > with(compose.density) { 60.dp.toPx() })
        // 6dp in from the corner lies inside a 16dp corner and outside a capsule's end.
        val tinted = pixel(bounds("tinted").inset(6.dp))
        assertTrue("card corner is filled: $tinted", tinted.green < 0.95f)
        assertColor(Color.White, pixel(bounds("pill").inset(6.dp)))
        // The selected pill is filled with the accent: its top padding, away from the label.
        val pill = bounds("pill")
        val pillTop = with(compose.density) { Offset(pill.center.x, pill.top + 2.dp.toPx()) }
        assertTrue(pixel(pillTop).green < 0.5f)

        // At 1.3 (iOS xxxLarge) the same wrapped chip is still a capsule.
        compose.runOnIdle { scale = 1.3f }
        compose.waitForIdle()
        assertTrue(bounds("tinted").height > with(compose.density) { 40.dp.toPx() })
        assertColor(Color.White, pixel(bounds("tinted").inset(6.dp)))
    }

    @Test fun theWashResolvesIntoTheContentGroundWhiteOnLight() {
        var mode by mutableStateOf(KudosThemeMode.Light)
        compose.setContent {
            KudosTheme(mode) {
                view = LocalView.current
                val palette = LocalKudosTokens.current.scopePalette
                Box(Modifier.size(200.dp, 400.dp).testTag("page").subjectWash(palette, 100.dp))
            }
        }
        for ((theme, ground) in listOf(
            KudosThemeMode.Light to ReaderTheme.Light.contentBackdrop,
            KudosThemeMode.Sepia to ReaderTheme.Sepia.contentBackdrop,
            KudosThemeMode.Dark to ReaderTheme.Dark.contentBackdrop
        )) {
            compose.runOnIdle { mode = theme }
            compose.waitForIdle()
            val page = bounds("page")
            val below = with(compose.density) { Offset(page.center.x, page.top + 300.dp.toPx()) }
            assertColor(ground, pixel(below))
        }
        assertColor(Color.White, ReaderTheme.Light.contentBackdrop)
    }

    @Test fun panelsUseTheThemesPanelFill() {
        var mode by mutableStateOf(KudosThemeMode.Dark)
        compose.setContent {
            KudosTheme(mode) {
                view = LocalView.current
                Box(Modifier.background(LocalKudosTokens.current.background)) {
                    Box(Modifier.size(120.dp, 60.dp).subjectPanel().testTag("panel"))
                }
            }
        }
        for (theme in listOf(KudosThemeMode.Sepia, KudosThemeMode.Dark, KudosThemeMode.Oled)) {
            compose.runOnIdle { mode = theme }
            compose.waitForIdle()
            val expected = when (theme) {
                KudosThemeMode.Sepia -> ReaderTheme.Sepia.cardSurface
                KudosThemeMode.Dark -> ReaderTheme.Dark.cardSurface
                else -> ReaderTheme.Oled.cardSurface
            }
            assertColor(expected, pixel(bounds("panel").center))
        }
    }

    @Test fun headingKeepsSubtitleAndTrailingOnOneLineOnlyWhenTheyFit() {
        var width by mutableStateOf(411.dp)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                view = LocalView.current
                Box(Modifier.width(width)) {
                    SubjectPageHeading(
                        title = "Reading statistics",
                        subtitle = "12 works this month",
                        trailing = { Text("Edit", Modifier.testTag("trailing")) }
                    )
                }
            }
        }
        compose.onNode(isHeading() and hasText("Reading statistics")).assertExists()
        val subtitle = compose.onNodeWithText("12 works this month").fetchSemanticsNode().boundsInRoot
        val trailing = bounds("trailing")
        assertEquals(subtitle.center.y, trailing.center.y, 2f)
        assertTrue(trailing.left > subtitle.right)

        compose.runOnIdle { width = 140.dp }
        compose.waitForIdle()
        val narrowSubtitle = compose.onNodeWithText("12 works this month").fetchSemanticsNode().boundsInRoot
        val narrowTrailing = bounds("trailing")
        assertTrue(narrowTrailing.top >= narrowSubtitle.bottom)
        // T-484's 16 edge.
        val edge = with(compose.density) { 16.dp.toPx() }
        assertEquals(edge, narrowSubtitle.left, 1f)
    }
}
