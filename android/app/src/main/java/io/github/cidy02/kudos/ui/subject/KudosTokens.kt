package io.github.cidy02.kudos.ui.subject

import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import io.github.cidy02.kudos.ui.theme.Ao3Red
import io.github.cidy02.kudos.ui.theme.AppAccents
import io.github.cidy02.kudos.ui.theme.LegacyAccentRed
import io.github.cidy02.kudos.ui.theme.SemanticColors
import io.github.cidy02.kudos.ui.theme.SurfaceDark
import io.github.cidy02.kudos.ui.theme.SurfaceDarkElevated
import io.github.cidy02.kudos.ui.theme.SurfaceOled
import io.github.cidy02.kudos.ui.theme.SurfaceOledElevated
import io.github.cidy02.kudos.ui.theme.accentColorFor

/**
 * The four app themes iOS calls `ReaderTheme`. Android's System mode resolves to
 * Light or Dark before a palette is built; it is not a fifth visual theme.
 *
 * Surface and ink values are T-641's (iOS `Features/Reader/ReaderStyle.swift` app-surface tokens,
 * `UIComponents/AppThemeSurface.swift`): Sepia, Dark and OLED draw the reader's page as the app
 * canvas with one card tone above it; Light keeps the system's grouped surfaces.
 */
enum class ReaderTheme {
    Light,
    Sepia,
    Dark,
    Oled;

    val isDarkFamily: Boolean
        get() = this == Dark || this == Oled

    /**
     * Page behind grouped content and cards (`cardBackdrop`): iOS `appBaseBackground`, which is the
     * reader page for Sepia (#FBF0D9), Dark (#16161B) and OLED (black). Light's is nil, so iOS uses
     * `systemGroupedBackground`, resolved #F2F2F7.
     */
    val cardBackdrop: Color
        get() = when (this) {
            Light -> Color(0xFFF2F2F7)
            Sepia -> Color(0xFFFBF0D9)
            Dark -> SurfaceDark
            Oled -> SurfaceOled
        }

    /** The plain ground of a content screen (`contentBackdrop`): white in Light, [cardBackdrop] elsewhere. */
    val contentBackdrop: Color
        get() = if (this == Light) Color.White else cardBackdrop

    /** The one card tone (`cardSurface` / `appElevatedBackground`). Light is the system's white. */
    val cardSurface: Color
        get() = when (this) {
            Light -> Color.White
            Sepia -> Color(0xFFF1E3C5)
            Dark -> SurfaceDarkElevated
            Oled -> SurfaceOledElevated
        }

    /** The theme's default accent when none was chosen: #990000 on Sepia, AO3 Red elsewhere. */
    val defaultAccent: Color
        get() = accentColorFor(null, this)

    /**
     * The control fill for a chosen accent: the colour itself, on every theme (iOS
     * `SubjectPalette.controlColor`; Sepia applies the chosen accent too).
     */
    fun appTint(userAccent: Color): Color = userAccent

    /** iOS 26 system red; destructive buttons and Material `error` ignore the picked accent. */
    val destructive: Color
        get() = if (isDarkFamily) Color(0xFFFF4245) else Color(0xFFFF383C)

    /** Per-theme status colours (iOS `SemanticThemeColors.swift`). */
    val semanticColors: SemanticColors
        get() = SemanticColors.of(this)

    /** `appPrimaryInk`: Sepia #2E241B, Dark/OLED #F2F2F7; Light's is the system label, black. */
    val primaryInk: Color
        get() = when (this) {
            Light -> Color.Black
            Sepia -> Color(0xFF2E241B)
            Dark, Oled -> Color(0xFFF2F2F7)
        }

    /**
     * `appSecondaryInk`: Sepia #6B645A, Dark/OLED #AEAEB2. Light keeps UIKit's `secondaryLabel`,
     * rgba(60, 60, 67, 0.6).
     */
    val secondaryInk: Color
        get() = when (this) {
            Light -> Color(red = 60f / 255f, green = 60f / 255f, blue = 67f / 255f).withOpacity(0.6)
            Sepia -> Color(0xFF6B645A)
            Dark, Oled -> Color(0xFFAEAEB2)
        }

    /**
     * Tertiary captions. The board has two text tones, so the themed pages use [secondaryInk]
     * (iOS `themeInk` routes tertiary through the secondary ink); Light keeps rgba(60, 60, 67, 0.3).
     */
    val tertiaryInk: Color
        get() = if (this == Light) {
            Color(red = 60f / 255f, green = 60f / 255f, blue = 67f / 255f).withOpacity(0.3)
        } else {
            secondaryInk
        }

    /**
     * Hairline (`appSeparator`): Sepia #3C280A at 14%, Dark/OLED white at 10%. Light keeps the
     * resolved UIKit separator.
     */
    val separator: Color
        get() = when (this) {
            Sepia -> Color(0xFF3C280A).withOpacity(0.14)
            Dark, Oled -> Color.White.withOpacity(0.10)
            Light -> Color(red = 60f / 255f, green = 60f / 255f, blue = 67f / 255f).withOpacity(0.29)
        }

    /** iOS `subjectPanelFill`: the card tone, or Light's glass. */
    val subjectPanelFill: Color
        get() = if (this == Light) glassFill(0.09) else cardSurface

    /**
     * iOS `accessibleSegmentFill(accentInk:)`: the large-text picker's selected tile, a legible
     * step of the accent ink at 3:1 on the card tone. Null in Light, which keeps the system tile.
     */
    fun accessibleSegmentFill(accentInk: Color): Color? =
        if (this == Light) null else accentInk.legibleOn(cardSurface, minimum = 3.0)

    fun glassFill(opacity: Double = 0.12): Color = glass(opacity)

    fun glassStroke(opacity: Double = 0.16): Color = glass(opacity)

    /** Scope palette: the chosen accent (iOS `ThemeManager.scopePalette`). */
    fun scopePalette(userAccent: Color = defaultAccent): SubjectPalette =
        SubjectPalette.fromColor(appTint(userAccent), this, userAccent)

    /**
     * Readable glyph/text ink (iOS `ReaderTheme.accentInk(for:)`, UIComponents/AccentInk.swift);
     * filled controls keep the supplied colour. Dark and OLED take a named accent's dark step (the
     * legacy #990000 reads as AO3 Red's) and mix a custom colour toward white on the canvas; Sepia
     * takes a named accent's Sepia step and keeps a custom colour; Light keeps the colour.
     */
    fun accentInk(color: Color): Color = when (this) {
        Dark, Oled -> {
            val named = if (color == LegacyAccentRed) AppAccents.Ao3Red else AppAccents.named(color)
            named?.darkInk ?: color.readableOn(cardBackdrop)
        }
        Sepia -> AppAccents.named(color)?.sepiaInk ?: color
        Light -> color
    }

    private fun glass(opacity: Double): Color =
        if (isDarkFamily) Color.White.withOpacity(opacity) else Color.Black.withOpacity(opacity * 0.55)
}

/**
 * The theme's tokens, provided by [io.github.cidy02.kudos.ui.theme.KudosTheme].
 * Material error colours share the destructive token; existing screens keep reading those.
 */
data class KudosTokens(
    val theme: ReaderTheme,
    /** Exact app-control fill: the chosen accent, or the theme's default when none was chosen. */
    val accent: Color,
    /** Grouped ground behind cards ([ReaderTheme.cardBackdrop]). */
    val background: Color,
    /** iOS `subjectPanelFill`: the card tone, or Light's glass. */
    val panelFill: Color,
    val cardFill: Color,
    val primaryInk: Color,
    val secondaryInk: Color,
    val tertiaryInk: Color,
    val separator: Color,
    /** A screen's own subject colour for everything under it (a collection's challenge pages). */
    val scopePaletteOverride: SubjectPalette? = null,
    /**
     * [accent] for text and icons (owner Q19, 2026-10-20, both apps; T-419): on Dark and OLED a
     * named accent's dark step, or a custom colour lifted toward white until it reads at 4.5:1 on
     * the page; on Sepia a named accent's Sepia step. Fills and filled controls keep [accent]
     * exactly (T-348). Light uses [accent] as it is.
     */
    val accentInk: Color = accent
) {
    val destructive: Color get() = theme.destructive

    /** Per-theme status colours: error, exclude, include, favourite, success. */
    val semantic: SemanticColors get() = theme.semanticColors

    /** Plain content-screen ground ([ReaderTheme.contentBackdrop]): white in Light, [background] elsewhere. */
    val contentBackground: Color get() = theme.contentBackdrop

    /**
     * The favourite star as the existing work cards draw it. New code reads [semantic]'s
     * `favorite`; call sites move over in their own areas' packages.
     */
    val favoriteGold: Color get() = Color(0xFFFFC107)

    /** A system-style sheet's ground: white in Light, as iOS's sheets; the page's own elsewhere (A92). */
    val sheetGround: Color get() = if (theme == ReaderTheme.Light) cardFill else background

    /**
     * iOS `.appThemedScroll()` form sheets: `appBaseBackground`, which is [background] for Sepia,
     * Dark and OLED since T-641 made Dark's page #16161B; Light's grouped (242, 242, 247), not
     * [sheetGround]'s white, as measured on the iPhone.
     */
    val formSheetGround: Color
        get() = background

    /** The large-text picker's selected tile ([ReaderTheme.accessibleSegmentFill]). */
    val accessibleSegmentFill: Color?
        get() = theme.accessibleSegmentFill(accentInk)

    val scopePalette: SubjectPalette
        get() = scopePaletteOverride ?: theme.scopePalette(accent)

    fun glassFill(opacity: Double = 0.12): Color = theme.glassFill(opacity)

    fun glassStroke(opacity: Double = 0.16): Color = theme.glassStroke(opacity)

    companion object {
        /** [userAccent] is the chosen fill; null takes [theme]'s default (#990000 on Sepia, AO3 Red elsewhere). */
        fun of(theme: ReaderTheme, userAccent: Color? = null): KudosTokens {
            val accent = theme.appTint(userAccent ?: theme.defaultAccent)
            return KudosTokens(
                theme = theme,
                accent = accent,
                accentInk = theme.accentInk(accent),
                background = theme.cardBackdrop,
                panelFill = theme.subjectPanelFill,
                cardFill = theme.cardSurface,
                primaryInk = theme.primaryInk,
                secondaryInk = theme.secondaryInk,
                tertiaryInk = theme.tertiaryInk,
                separator = theme.separator
            )
        }
    }
}

val LocalKudosTokens = staticCompositionLocalOf { KudosTokens.of(ReaderTheme.Light, Ao3Red) }

val LocalSubjectPalette = staticCompositionLocalOf { ReaderTheme.Light.scopePalette(Ao3Red) }

/** The app's palette, preserved when the shell gives a page its hero's tint. */
val LocalAppPalette = staticCompositionLocalOf { ReaderTheme.Light.scopePalette(Ao3Red) }
