package io.github.cidy02.kudos.ui.subject

import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import io.github.cidy02.kudos.ui.theme.ActiveAccentChoice
import io.github.cidy02.kudos.ui.theme.accentColorFor

/** One stop of a subject wash, at one of [SubjectWashGeometry.locations]. */
data class WashStop(val color: Color, val location: Float)

/**
 * The one wash geometry every page entitled to an identity wash shares (iOS `SubjectWashGeometry`,
 * UIComponents/SubjectSurface.swift): one colour at four opacities, ending transparent so the wash
 * resolves into whichever ground the screen drew underneath.
 */
object SubjectWashGeometry {
    val locations: List<Float> = listOf(0f, 0.35f, 0.65f, 1f)

    /** Wash strength per theme (T-641). */
    fun opacities(theme: ReaderTheme): List<Double> = when (theme) {
        ReaderTheme.Light -> listOf(0.20, 0.12, 0.05, 0.0)
        ReaderTheme.Sepia -> listOf(0.14, 0.10, 0.05, 0.0)
        ReaderTheme.Dark -> listOf(0.36, 0.24, 0.12, 0.0)
        ReaderTheme.Oled -> listOf(0.40, 0.28, 0.14, 0.0)
    }
}

/**
 * Hue-derived, or picked-colour, colours for one subject.
 * Ported from `SubjectPalette` in `UIComponents/SubjectSurface.swift`.
 *
 * Backgrounds of a picked colour are that colour at an alpha. Text and stroke
 * roles stay on the saturation/brightness table so they keep contrast.
 */
class SubjectPalette private constructor(
    val hue: Double,
    val theme: ReaderTheme,
    private val picked: Color?,
    private val appAccent: Color?
) {
    // Value equality: screens build the same palette afresh on every pass.
    override fun equals(other: Any?): Boolean =
        other is SubjectPalette && hue == other.hue && theme == other.theme &&
            picked == other.picked && appAccent == other.appAccent

    override fun hashCode(): Int = 31 * (31 * (31 * hue.hashCode() + theme.hashCode()) +
        (picked?.hashCode() ?: 0)) + (appAccent?.hashCode() ?: 0)

    fun withAppAccent(accent: Color): SubjectPalette = SubjectPalette(hue, theme, picked, accent)

    /**
     * App-control tint. Subject colours stay in washes, artwork and identity labels. Without an
     * app accent this reads the reader's stored choice for this palette's theme (iOS
     * `ThemeManager.appTint(for:)`), so an unchosen accent is #990000 on Sepia.
     */
    val tint: Color
        get() = theme.appTint(appAccent ?: accentColorFor(ActiveAccentChoice.value, theme))

    /** Text, icons, links, spinners and text-button labels on a control: the app colour's readable ink. */
    val controlInk: Color
        get() = theme.accentInk(tint)

    /** A label or glyph on a control filled with [tint]. */
    val labelOnTint: Color
        get() = label(tint)

    /** The subject's identity colour (kickers, rules, covers). Never a control's colour; use [tint]/[controlInk]. */
    val accent: Color
        get() = when (theme) {
            ReaderTheme.Dark, ReaderTheme.Oled -> hsb(hue, 0.48, 0.86)
            ReaderTheme.Light -> hsb(hue, 0.72, 0.52)
            // A yellow hue at Sepia's brightness misses 4.5:1 on Sepia's cards; take a darker step.
            ReaderTheme.Sepia -> hsb(hue, 0.60, 0.48).legibleOn(theme.cardSurface)
        }

    /**
     * Small identity labels (kickers) in the Themes board's text tones at the subject's hue
     * (iOS `kickerInk`): Light uses [accent]; Sepia HSL(hue, 43%, 30%) and Dark/OLED HSL(hue, 60%, 65%),
     * each stepped until it reads at 4.5:1 on the card tone.
     */
    val kickerInk: Color
        get() = when (theme) {
            ReaderTheme.Light -> accent
            ReaderTheme.Sepia -> hsl(hue * 360, 0.43, 0.30).legibleOn(theme.cardSurface)
            ReaderTheme.Dark, ReaderTheme.Oled -> hsl(hue * 360, 0.60, 0.65).legibleOn(theme.cardSurface)
        }

    val labelOnAccent: Color
        get() = label(accent)

    val accentOnFill: Color
        get() = when (theme) {
            ReaderTheme.Dark, ReaderTheme.Oled -> hsb(hue, 0.18, 0.97)
            ReaderTheme.Light, ReaderTheme.Sepia -> hsb(hue, 0.86, 0.38)
        }

    /**
     * The page wash behind a subject's own page (iOS `washStops`): one muted colour in every theme,
     * the picked colour itself or HSB(hue, 0.72, 0.52) for a derived hue, at
     * [SubjectWashGeometry.opacities] and [SubjectWashGeometry.locations], ending transparent.
     */
    val washStops: List<WashStop>
        get() {
            val washColor = picked ?: hsb(hue, 0.72, 0.52)
            return SubjectWashGeometry.opacities(theme).zip(SubjectWashGeometry.locations) { opacity, location ->
                WashStop(washColor.withOpacity(opacity), location)
            }
        }

    /** The wash over [height] px. Give the height: drawRect sizes a gradient by the whole canvas. */
    fun wash(height: Float): Brush = Brush.verticalGradient(
        *washStops.map { it.location to it.color }.toTypedArray(),
        endY = height
    )

    val cardWashColors: List<Color>
        get() {
            val chosen = picked
            if (chosen != null) {
                val alphas = if (theme.isDarkFamily) listOf(0.55, 0.25) else listOf(0.22, 0.10)
                return alphas.map { chosen.withOpacity(it) }
            }
            return when (theme) {
                ReaderTheme.Dark, ReaderTheme.Oled -> listOf(hsb(hue, 0.54, 0.36), hsb(hue, 0.52, 0.155))
                ReaderTheme.Light -> listOf(hsb(hue, 0.26, 0.99), hsb(hue, 0.14, 0.93))
                ReaderTheme.Sepia -> listOf(hsb(hue, 0.24, 0.93), hsb(hue, 0.13, 0.85))
            }
        }

    val cardWash: Brush
        get() = Brush.linearGradient(cardWashColors)

    val rowWashColors: List<Color>
        get() {
            val chosen = picked
            if (chosen != null) {
                val alphas = if (theme.isDarkFamily) listOf(0.30, 0.14) else listOf(0.18, 0.10)
                return alphas.map { chosen.withOpacity(it) }
            }
            return when (theme) {
                ReaderTheme.Dark, ReaderTheme.Oled -> listOf(
                    hsb(hue, 0.53, 0.36, 0.40),
                    hsb(hue, 0.53, 0.16, 0.30)
                )
                ReaderTheme.Light -> listOf(
                    hsb(hue, 0.30, 1.0, 0.42),
                    hsb(hue, 0.22, 0.96, 0.30)
                )
                ReaderTheme.Sepia -> listOf(
                    hsb(hue, 0.30, 0.95, 0.40),
                    hsb(hue, 0.22, 0.88, 0.30)
                )
            }
        }

    val rowWash: Brush
        get() = Brush.linearGradient(rowWashColors)

    val panelWashColors: List<Color>
        get() {
            val chosen = picked
            if (chosen != null) {
                val alphas = if (theme.isDarkFamily) listOf(0.15, 0.06) else listOf(0.14, 0.05)
                return alphas.map { chosen.withOpacity(it) }
            }
            return when (theme) {
                ReaderTheme.Dark, ReaderTheme.Oled -> listOf(
                    hsb(hue, 0.50, 0.60, 0.15),
                    hsb(hue, 0.50, 0.60, 0.06)
                )
                ReaderTheme.Light, ReaderTheme.Sepia -> listOf(
                    hsb(hue, 0.55, 0.70, 0.14),
                    hsb(hue, 0.55, 0.70, 0.05)
                )
            }
        }

    val panelWash: Brush
        get() = Brush.linearGradient(panelWashColors)

    val cardBorder: Color
        get() = if (theme.isDarkFamily) Color.Transparent else accent.withOpacity(0.16)

    val rowBorder: Color
        get() = accent.withOpacity(if (theme.isDarkFamily) 0.22 else 0.18)

    val solidButtonFill: Color
        get() = if (theme.isDarkFamily) Color.White else accent

    val solidButtonLabel: Color
        get() = if (theme.isDarkFamily) hsb(hue, 0.52, 0.155) else Color.White

    val chipFill: Color
        get() = accent.withOpacity(if (theme.isDarkFamily) 0.24 else 0.16)

    val chipStroke: Color
        get() = accent.withOpacity(if (theme.isDarkFamily) 0.50 else 0.40)

    val controlChipFill: Color
        get() = tint.withOpacity(if (theme.isDarkFamily) 0.24 else 0.16)

    val controlChipStroke: Color
        get() = tint.withOpacity(if (theme.isDarkFamily) 0.50 else 0.40)

    companion object {
        fun fromHue(hue: Double, theme: ReaderTheme, appAccent: Color? = null) =
            SubjectPalette(hue, theme, null, appAccent)

        fun fromColor(color: Color, theme: ReaderTheme, appAccent: Color? = null) =
            SubjectPalette(color.hueComponent(), theme, color, appAccent)

        /** Controls take the chosen colour as picked, on every theme (iOS `controlColor`). */
        fun controlColor(color: Color, theme: ReaderTheme): Color = theme.appTint(color)

        /** Black or white, whichever clears WCAG's 0.179 luminance crossover. */
        fun label(on: Color): Color =
            if (on.relativeLuminance() > 0.179) Color.Black else Color.White
    }
}
