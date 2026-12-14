package io.github.cidy02.kudos.app

import android.app.Application
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.test.junit4.createComposeRule
import io.github.cidy02.kudos.ui.subject.*
import io.github.cidy02.kudos.ui.theme.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** 3hk: Material primary on Dark and OLED is the accent's readable text step (accentInk). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class Parity3hkThemeTest {
    @get:Rule val compose = createComposeRule()

    @Test fun darkAndOledMaterialPrimaryUsesReadableAccentInk() {
        var mode by mutableStateOf(KudosThemeMode.Dark)
        var accentHex by mutableStateOf(DefaultAccentHex)
        var primary = Color.Unspecified
        lateinit var tokens: KudosTokens
        compose.setContent { KudosTheme(mode, accentColorHex = accentHex) {
            tokens = LocalKudosTokens.current
            primary = MaterialTheme.colorScheme.primary
        } }
        for (hex in listOf(DefaultAccentHex, "#7B2D6B", "#2468AC")) {
            for (theme in listOf(KudosThemeMode.Dark, KudosThemeMode.Oled)) {
                compose.runOnIdle {
                    accentHex = hex
                    mode = theme
                }
                compose.waitForIdle()
                assertEquals("Material primary in $theme ($hex)", tokens.accentInk, primary)
                assertTrue(
                    "Contrast in $theme ($hex): ${contrastRatio(primary, tokens.background)}",
                    contrastRatio(primary, tokens.background) >= 4.5
                )
            }
        }
        compose.runOnIdle {
            accentHex = DefaultAccentHex
            mode = KudosThemeMode.Dark
        }
        compose.waitForIdle()
        assertEquals(AppAccents.Ao3Red.darkInk, primary)
        assertTrue("Primary in Dark is red, not cream: $primary", primary.red - primary.green > 0.2f)
    }

    /**
     * T-641 through [KudosTheme], iOS `AccentInkTests.unchosenAccentUsesTheThemesBoardRedInk` and
     * `sepiaFollowsStoredPlumAO3RedAndSepiaBrown`: nothing stored and the legacy #990000 are
     * #990000 on Sepia and AO3 Red elsewhere; any stored choice applies on Sepia too.
     */
    @Test fun sepiaAppliesTheChosenAccentAndKeepsLegacyRedWhenUnchosen() {
        var mode by mutableStateOf(KudosThemeMode.Sepia)
        var stored by mutableStateOf<String?>(null)
        var primary = Color.Unspecified
        var background = Color.Unspecified
        var onBackground = Color.Unspecified
        var paletteTint = Color.Unspecified
        lateinit var tokens: KudosTokens
        compose.setContent { KudosTheme(mode, accentColorHex = stored) {
            tokens = LocalKudosTokens.current
            primary = MaterialTheme.colorScheme.primary
            background = MaterialTheme.colorScheme.background
            onBackground = MaterialTheme.colorScheme.onBackground
            paletteTint = LocalSubjectPalette.current.tint
        } }
        data class Case(val stored: String?, val mode: KudosThemeMode, val fill: Long, val ink: Long)
        val cases = listOf(
            Case(null, KudosThemeMode.Sepia, 0xFF990000, 0xFF990000),
            Case("#990000", KudosThemeMode.Sepia, 0xFF990000, 0xFF990000),
            Case(null, KudosThemeMode.Light, 0xFF821019, 0xFF821019),
            Case(null, KudosThemeMode.Dark, 0xFF821019, 0xFFFF7A70),
            Case("#990000", KudosThemeMode.Oled, 0xFF821019, 0xFFFF7A70),
            Case("#821019", KudosThemeMode.Sepia, 0xFF821019, 0xFF821019),
            Case("#7B2D6B", KudosThemeMode.Sepia, 0xFF7B2D6B, 0xFF7B2D6B),
            Case("#9A6732", KudosThemeMode.Sepia, 0xFF9A6732, 0xFF7D5328),
            Case("#9A6732", KudosThemeMode.Dark, 0xFF9A6732, 0xFFD4A16A),
            Case("#9A6732", KudosThemeMode.Light, 0xFF9A6732, 0xFF9A6732)
        )
        for (case in cases) {
            compose.runOnIdle {
                stored = case.stored
                mode = case.mode
            }
            compose.waitForIdle()
            compose.runOnIdle {
                val label = "${case.mode} (${case.stored})"
                assertEquals("fill $label", Color(case.fill), tokens.accent)
                assertEquals("ink $label", Color(case.ink), tokens.accentInk)
                assertEquals("primary $label", tokens.accentInk, primary)
                assertEquals("palette $label", tokens.accent, paletteTint)
                assertEquals("active $label", tokens.accent, ActiveAppAccent.value)
                if (case.mode != KudosThemeMode.Light) {
                    assertEquals("canvas $label", tokens.background, background)
                    assertEquals("ink $label", tokens.primaryInk, onBackground)
                }
            }
        }
    }
}
