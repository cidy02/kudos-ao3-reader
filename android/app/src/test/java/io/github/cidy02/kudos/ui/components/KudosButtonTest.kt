package io.github.cidy02.kudos.ui.components

import android.app.Application
import androidx.compose.foundation.layout.Column
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Port of iOS `KudosButtonStyleTests` (KudosTests/KudosButtonStyleTests.swift), plus the colours and the composable. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h900dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class KudosButtonTest {
    @get:Rule val compose = createComposeRule()

    // iOS KudosButtonStyleTests.buttonSizesFollowRuleI9
    @Test fun buttonSizesFollowRuleI9() {
        assertEquals(44.dp, KudosButtonSize.Regular.minHeight)
        assertEquals(50.dp, KudosButtonSize.Confirm.minHeight)
    }

    // iOS KudosButtonStyleTests.explicitVariantAndSizeArePreserved: the four variants exist.
    @Test fun theFourVariantsOfRuleI9() {
        assertEquals(
            listOf("Primary", "Secondary", "SecondaryCircle", "OnGradient"),
            KudosButtonVariant.entries.map { it.name }
        )
    }

    @Test fun primaryIsTheAccentWithAReadableLabelAndDestructiveIsRed() {
        val red = Color(0xFF821019)
        val mint = Color(0xFFA8E6CF)
        for (theme in ReaderTheme.entries) {
            val primary = KudosButtonDefaults.colors(KudosButtonVariant.Primary, theme, red)
            assertEquals(red, primary.container)
            assertEquals(Color.White, primary.content)
            assertEquals(Color.Black, KudosButtonDefaults.colors(KudosButtonVariant.Primary, theme, mint).content)
            assertEquals(SubjectPalette.label(mint), KudosButtonDefaults.colors(KudosButtonVariant.Primary, theme, mint).content)
            val destructive = KudosButtonDefaults.colors(KudosButtonVariant.Primary, theme, red, destructive = true)
            assertEquals(theme.destructive, destructive.container)
            assertEquals(Color.White, destructive.content)
        }
    }

    @Test fun secondaryIsTheSystemGreyWithPrimaryInkNeverTheAccent() {
        for (theme in ReaderTheme.entries) {
            for (variant in listOf(KudosButtonVariant.Secondary, KudosButtonVariant.SecondaryCircle)) {
                val colors = KudosButtonDefaults.colors(variant, theme, Color(0xFF821019))
                assertEquals(KudosButtonDefaults.neutralFill(theme), colors.container)
                assertEquals(theme.primaryInk, colors.content)
                val destructive = KudosButtonDefaults.colors(variant, theme, Color(0xFF821019), destructive = true)
                assertEquals(theme.destructive, destructive.content)
                assertEquals(0.12f, destructive.container.alpha, 0.001f)
            }
        }
        // tertiarySystemFill: rgb(118, 118, 128) at 12 % light, 24 % dark.
        val light = KudosButtonDefaults.neutralFill(ReaderTheme.Light)
        assertEquals(118f / 255f, light.red, 0.002f)
        assertEquals(128f / 255f, light.blue, 0.002f)
        assertEquals(0.12f, light.alpha, 0.003f)
        assertEquals(light, KudosButtonDefaults.neutralFill(ReaderTheme.Sepia))
        assertEquals(0.24f, KudosButtonDefaults.neutralFill(ReaderTheme.Dark).alpha, 0.003f)
        assertEquals(0.24f, KudosButtonDefaults.neutralFill(ReaderTheme.Oled).alpha, 0.003f)
    }

    @Test fun onGradientIsWhiteWithAnAccentLabel() {
        val accent = Color(0xFF3B5BDB)
        val colors = KudosButtonDefaults.colors(KudosButtonVariant.OnGradient, ReaderTheme.Dark, accent)
        assertEquals(Color.White, colors.container)
        assertEquals(accent, colors.content)
    }

    @Test fun disabledFadesMoreGentlyOnSepiaAndLabelsFollowTheSizes() {
        assertEquals(0.45f, KudosButtonDefaults.disabledAlpha(ReaderTheme.Light))
        assertEquals(0.45f, KudosButtonDefaults.disabledAlpha(ReaderTheme.Dark))
        assertEquals(0.45f, KudosButtonDefaults.disabledAlpha(ReaderTheme.Oled))
        assertEquals(0.7f, KudosButtonDefaults.disabledAlpha(ReaderTheme.Sepia))
        assertEquals(18.dp, KudosButtonDefaults.sidePadding(KudosButtonSize.Regular, dense = false))
        assertEquals(22.dp, KudosButtonDefaults.sidePadding(KudosButtonSize.Confirm, dense = false))
        assertEquals(10.dp, KudosButtonDefaults.sidePadding(KudosButtonSize.Confirm, dense = true))
        assertEquals(17f, KudosButtonDefaults.labelStyle(dense = false).fontSize.value)
        assertEquals(FontWeight.SemiBold, KudosButtonDefaults.labelStyle(dense = false).fontWeight)
        assertEquals(15f, KudosButtonDefaults.labelStyle(dense = true).fontSize.value)
        assertEquals(FontWeight.SemiBold, KudosButtonDefaults.labelStyle(dense = true).fontWeight)
    }

    @Test fun buttonsKeepTheirMinimumHeightsAndActOnlyWhenEnabled() {
        var taps = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Column {
                    KudosButton("Resume", onClick = { taps++ }, size = KudosButtonSize.Confirm)
                    KudosButton("Later", onClick = { taps++ }, variant = KudosButtonVariant.Secondary)
                    KudosButton("Off", onClick = { taps++ }, enabled = false)
                    KudosButton(
                        onClick = { taps++ },
                        variant = KudosButtonVariant.SecondaryCircle,
                        accessibilityLabel = "Close"
                    ) {
                        Icon(Icons.Filled.Close, contentDescription = null)
                    }
                }
            }
        }
        compose.onNodeWithText("Resume").assertHeightIsAtLeast(50.dp).assertHasClickAction().performClick()
        compose.onNodeWithText("Later").assertHeightIsAtLeast(44.dp).assertIsEnabled().performClick()
        compose.onNodeWithText("Off").assertIsNotEnabled().performClick()
        val close = compose.onNodeWithContentDescription("Close")
        close.assertHeightIsAtLeast(44.dp).assertWidthIsAtLeast(44.dp).performClick()
        val bounds = close.getBoundsInRoot()
        // A circle: as wide as it is tall, not Material's 58dp-wide pill.
        assertEquals((bounds.bottom - bounds.top).value, (bounds.right - bounds.left).value, 1f)
        compose.runOnIdle { assertEquals(3, taps) }
    }
}
