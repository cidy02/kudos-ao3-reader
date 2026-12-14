package io.github.cidy02.kudos.ui.theme

import android.app.Activity
import android.view.View
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.LocalAppPalette
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.LocalSubjectPalette
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectPalette

enum class KudosThemeMode(val label: String) {
    System("System"),
    Light("Light"),
    Dark("Dark"),
    Oled("OLED"),
    Sepia("Sepia");

    fun next(): KudosThemeMode {
        return when (this) {
            System -> Light
            Light -> Dark
            Dark -> Oled
            Oled -> Sepia
            Sepia -> System
        }
    }
}

private fun lightScheme(accent: Color) = lightColorScheme(
    error = ReaderTheme.Light.destructive,
    onError = SubjectPalette.label(ReaderTheme.Light.destructive),
    primary = accent,
    onPrimary = Paper,
    secondary = AccentBlue,
    onSecondary = Paper,
    background = Paper,
    onBackground = Ink,
    surface = Paper,
    onSurface = Ink,
    surfaceVariant = PaperWarm,
    onSurfaceVariant = InkMuted
)

/**
 * Dark and OLED: the T-641 canvas, one card tone and the board's two inks. Material primary is
 * the readable text step (3hk) so TextButtons, links and AlertDialog actions stay legible;
 * filled controls draw `tokens.accent`.
 */
private fun darkFamilyScheme(theme: ReaderTheme, accent: Color): androidx.compose.material3.ColorScheme {
    val ink = theme.accentInk(accent)
    return darkColorScheme(
        error = theme.destructive,
        onError = SubjectPalette.label(theme.destructive),
        primary = ink,
        onPrimary = SubjectPalette.label(ink),
        secondary = AccentBlue,
        onSecondary = Paper,
        background = theme.cardBackdrop,
        onBackground = theme.primaryInk,
        surface = theme.cardBackdrop,
        onSurface = theme.primaryInk,
        surfaceVariant = theme.cardSurface,
        onSurfaceVariant = theme.secondaryInk
    )
}

/**
 * Sepia follows the chosen accent like every other theme (iOS `SubjectPalette.controlColor`);
 * Material primary is its Sepia text step. Canvas #FBF0D9 under #F1E3C5 cards (T-641).
 */
private fun sepiaScheme(accent: Color): androidx.compose.material3.ColorScheme {
    val theme = ReaderTheme.Sepia
    val ink = theme.accentInk(accent)
    return lightColorScheme(
        error = theme.destructive,
        onError = SubjectPalette.label(theme.destructive),
        primary = ink,
        onPrimary = SubjectPalette.label(ink),
        secondary = ink,
        onSecondary = SubjectPalette.label(ink),
        background = theme.cardBackdrop,
        onBackground = theme.primaryInk,
        surface = theme.cardBackdrop,
        onSurface = theme.primaryInk,
        surfaceVariant = theme.cardSurface,
        onSurfaceVariant = theme.secondaryInk,
        // Left unset, these are Material's lavender-white baseline: stark white cards on Sepia.
        surfaceContainerLowest = theme.cardBackdrop,
        surfaceContainerLow = theme.cardBackdrop,
        surfaceContainer = theme.cardSurface,
        surfaceContainerHigh = theme.cardSurface,
        surfaceContainerHighest = theme.cardSurface
    )
}

/** Dark icons in the status and navigation bars when the ground drawn behind them is light. */
internal fun View.setLightSystemBars(light: Boolean) {
    val window = (context as? Activity)?.window ?: return
    WindowCompat.getInsetsController(window, this).apply {
        isAppearanceLightStatusBars = light
        isAppearanceLightNavigationBars = light
    }
}

/** A sheet owns a dialog window; leave the activity's reading-page bars underneath it. */
@Composable
internal fun SheetSystemBars(tokens: KudosTokens) {
    val view = LocalView.current
    val window = (view.parent as? DialogWindowProvider)?.window ?: return
    SideEffect {
        WindowCompat.getInsetsController(window, view).apply {
            isAppearanceLightStatusBars = !tokens.theme.isDarkFamily
            isAppearanceLightNavigationBars = !tokens.theme.isDarkFamily
        }
    }
}

/**
 * The app's exact control fill for the app theme (iOS `ThemeManager.effectiveTint`). Screens that
 * build tokens outside [KudosTheme] (the reader's chrome) fall back to it.
 */
internal val ActiveAppAccent = androidx.compose.runtime.mutableStateOf(Ao3Red)

/** The accent the reader chose, raw (null or #990000 when never chosen), for per-theme defaults. */
internal val ActiveAccentChoice = androidx.compose.runtime.mutableStateOf<String?>(null)

/**
 * @param accentColorHex the stored accent, raw: `AppSettings.chosenAccentColorHex`. Null and the
 * legacy #990000 mean "never chosen" and resolve per theme (#990000 on Sepia, AO3 Red elsewhere);
 * any other value, an explicit #821019 included, applies on all four themes.
 */
@Composable
fun KudosTheme(
    themeMode: KudosThemeMode,
    accentColorHex: String? = null,
    content: @Composable () -> Unit
) {
    val systemDark = isSystemInDarkTheme()
    // System dark follows Dark, not OLED — the same split the Material schemes use.
    val readerTheme = when (themeMode) {
        KudosThemeMode.System -> if (systemDark) ReaderTheme.Dark else ReaderTheme.Light
        KudosThemeMode.Light -> ReaderTheme.Light
        KudosThemeMode.Dark -> ReaderTheme.Dark
        KudosThemeMode.Oled -> ReaderTheme.Oled
        KudosThemeMode.Sepia -> ReaderTheme.Sepia
    }
    val accent = remember(accentColorHex, readerTheme) { accentColorFor(accentColorHex, readerTheme) }
    val previousAccent = remember { ActiveAppAccent.value }
    val previousChoice = remember { ActiveAccentChoice.value }
    SideEffect {
        ActiveAppAccent.value = accent
        ActiveAccentChoice.value = accentColorHex
    }
    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose {
            ActiveAppAccent.value = previousAccent
            ActiveAccentChoice.value = previousChoice
        }
    }
    val colorScheme = when (readerTheme) {
        ReaderTheme.Light -> lightScheme(accent)
        ReaderTheme.Dark, ReaderTheme.Oled -> darkFamilyScheme(readerTheme, accent)
        ReaderTheme.Sepia -> sepiaScheme(accent)
    }
    val tokens = remember(readerTheme, accent) {
        KudosTokens.of(readerTheme, accent)
    }
    val scopePalette = remember(readerTheme, accent) {
        readerTheme.scopePalette(accent)
    }

    // The bars' icons follow the app's theme, not the phone's. `enableEdgeToEdge()` alone leaves
    // a dark clock on a Dark or OLED page whenever the phone is in light mode, and the reverse.
    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect { view.setLightSystemBars(!readerTheme.isDarkFamily) }
    }

    CompositionLocalProvider(
        LocalKudosTokens provides tokens,
        LocalAppPalette provides scopePalette,
        LocalSubjectPalette provides scopePalette
    ) {
        MaterialTheme(colorScheme = colorScheme, typography = KudosTypography) {
            // Screens draw on a wash, not on a Material Surface, so nothing else sets the colour
            // of an untinted icon: it stayed black, invisible on Dark and OLED.
            CompositionLocalProvider(LocalContentColor provides colorScheme.onBackground, content = content)
        }
    }
}

const val DefaultAccentHex = "#821019"
const val LegacyDefaultAccentHex = "#990000"

fun isLegacyUnchosenAccentHex(hex: String?): Boolean =
    hex != null && hex.trim().equals(LegacyDefaultAccentHex, ignoreCase = true)

/**
 * iOS `ThemeManager.defaultAccentHex(for:)`: the Themes board's #990000 on Sepia, AO3 Red on
 * Light, Dark and OLED.
 */
fun defaultAccentHex(theme: ReaderTheme): String =
    if (theme == ReaderTheme.Sepia) LegacyDefaultAccentHex else DefaultAccentHex

/**
 * iOS `ThemeManager.readingAccentHex`: null, blank and the legacy #990000 mean "never chose" and
 * read as [theme]'s default; anything else is a choice and is returned trimmed. Never writes.
 */
fun readingAccentHex(stored: String?, theme: ReaderTheme = ReaderTheme.Light): String {
    val trimmed = stored?.trim()
    return if (trimmed.isNullOrEmpty() || isLegacyUnchosenAccentHex(trimmed)) defaultAccentHex(theme) else trimmed
}

/**
 * Read compatibility only: [readingAccentHex], with a string that is not a colour also showing
 * [theme]'s default (iOS `accentColor`'s fallback). Storage is never rewritten.
 */
fun resolvedAccentHex(stored: String?, theme: ReaderTheme = ReaderTheme.Light): String {
    val reading = readingAccentHex(stored, theme)
    return if (parseHexColorOrNull(reading) != null) reading else defaultAccentHex(theme)
}

/** The control fill for a stored accent on [theme] (iOS `ThemeManager.accentColor`). */
fun accentColorFor(stored: String?, theme: ReaderTheme): Color =
    parseHexColorOrNull(resolvedAccentHex(stored, theme)) ?: Ao3Red

/** Light-theme reading of a stored accent: the legacy #990000 and malformed strings give AO3 Red. */
fun parseAccentColor(hex: String): Color =
    parseHexColorOrNull(resolvedAccentHex(hex)) ?: Ao3Red
