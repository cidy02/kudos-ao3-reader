package io.github.cidy02.kudos.ui.theme

import androidx.compose.ui.graphics.Color
import io.github.cidy02.kudos.ui.subject.ReaderTheme

internal fun parseHexColorOrNull(hex: String): Color? {
    val trimmed = hex.trim()
    if (!trimmed.startsWith("#")) return null
    val raw = trimmed.substring(1)
    if (raw.length != 6) return null
    val rgb = raw.toLongOrNull(16) ?: return null
    return Color(
        red = ((rgb shr 16) and 0xFF) / 255f,
        green = ((rgb shr 8) and 0xFF) / 255f,
        blue = (rgb and 0xFF) / 255f,
        alpha = 1f
    )
}

/**
 * One named Appearance accent (iOS `AppAccent`, App/ThemeManager.swift): its exact control fill,
 * the text step Dark and OLED share, and the text step Sepia uses where the fill reads under
 * 4.5:1 on Sepia's surfaces (the fill itself everywhere else).
 */
data class AppAccent(
    val name: String,
    val fillHex: String,
    val darkInkHex: String,
    val sepiaInkHex: String = fillHex
) {
    val fill: Color = requireNotNull(parseHexColorOrNull(fillHex)) { fillHex }
    val darkInk: Color = requireNotNull(parseHexColorOrNull(darkInkHex)) { darkInkHex }
    val sepiaInk: Color = requireNotNull(parseHexColorOrNull(sepiaInkHex)) { sepiaInkHex }
    val isDefault: Boolean get() = fillHex.equals(DefaultAccentHex, ignoreCase = true)
}

/**
 * The seven Appearance accents, in iOS's picker order. Their fill hex is what `accentColorHex`
 * stores on both platforms, so a backup made on either restores the same named accent.
 */
object AppAccents {
    val Ao3Red = AppAccent("AO3 Red", "#821019", "#FF7A70")
    val Plum = AppAccent("Plum", "#7B2D6B", "#D88BC7")
    val InkBlue = AppAccent("Ink Blue", "#24508F", "#7FA6E8")
    val DeepTeal = AppAccent("Deep Teal", "#11707A", "#5CC3CC", sepiaInkHex = "#0F656E")
    val Forest = AppAccent("Forest", "#2F6B4F", "#7CC59E")
    val Ochre = AppAccent("Ochre", "#9A5B00", "#E7A84B", sepiaInkHex = "#854E00")
    val SepiaBrown = AppAccent("Sepia Brown", "#9A6732", "#D4A16A", sepiaInkHex = "#7D5328")
    val all = listOf(Ao3Red, Plum, InkBlue, DeepTeal, Forest, Ochre, SepiaBrown)

    /** Case-insensitive `#RRGGBB` match against the fill, not a text step. */
    fun named(hex: String): AppAccent? = all.firstOrNull { it.fillHex.equals(hex.trim(), ignoreCase = true) }
    fun named(color: Color): AppAccent? = all.firstOrNull { it.fill == color }

    /**
     * Hex shown in the Appearance picker for a stored accent (iOS `AppAccent.pickerHex`, read through
     * `ThemeManager.readingAccentHex`): a named fill or a custom hex shows itself; nothing stored,
     * legacy #990000 and malformed strings show [theme]'s default (#990000 on Sepia, AO3 Red elsewhere).
     */
    fun pickerHex(stored: String?, theme: ReaderTheme = ReaderTheme.Light): String =
        resolvedAccentHex(stored, theme)
}

/** Default app accent (AO3 Red). An unchosen accent resolves to this on Light, Dark and OLED. */
val Ao3Red = Color(0xFF821019)
/** The pre-2026-10-29 default, still Sepia's default when no accent was chosen (T-641, owner 2026-12-03). */
val LegacyAccentRed = Color(0xFF990000)
val Ink = Color(0xFF23201D)
val InkMuted = Color(0xFF6F6960)
val Paper = Color(0xFFFFFBF5)
val PaperWarm = Color(0xFFF4E8D7)
/** Shared app and reader Dark page (iOS `ReaderTheme.dark.backgroundHex`, T-641). */
val SurfaceDark = Color(0xFF16161B)
/** Dark's one card tone (iOS `ReaderTheme.dark.appElevatedBackground`). */
val SurfaceDarkElevated = Color(0xFF222228)
val SurfaceOled = Color(0xFF000000)
/** OLED's one card tone (iOS `ReaderTheme.oled.appElevatedBackground`). */
val SurfaceOledElevated = Color(0xFF1C1C1E)
val AccentBlue = Color(0xFF356C8C)
