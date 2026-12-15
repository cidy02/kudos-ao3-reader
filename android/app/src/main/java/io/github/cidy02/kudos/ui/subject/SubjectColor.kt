package io.github.cidy02.kudos.ui.subject

import androidx.compose.ui.graphics.Color
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.pow

/**
 * sRGB hue / saturation / brightness, matching SwiftUI
 * `Color(hue:saturation:brightness:)`. [hue] is a 0…1 fraction, not degrees.
 */
fun hsb(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1.0): Color {
    val wrapped = ((hue % 1.0) + 1.0) % 1.0
    val s = saturation.coerceIn(0.0, 1.0)
    val v = brightness.coerceIn(0.0, 1.0)
    val sector = wrapped * 6.0
    val index = sector.toInt().mod(6)
    val fraction = sector - sector.toInt()
    val p = v * (1.0 - s)
    val q = v * (1.0 - fraction * s)
    val t = v * (1.0 - (1.0 - fraction) * s)
    val (red, green, blue) = when (index) {
        0 -> Triple(v, t, p)
        1 -> Triple(q, v, p)
        2 -> Triple(p, v, t)
        3 -> Triple(p, q, v)
        4 -> Triple(t, p, v)
        else -> Triple(v, p, q)
    }
    return Color(
        red = red.toFloat(),
        green = green.toFloat(),
        blue = blue.toFloat(),
        alpha = alpha.toFloat().coerceIn(0f, 1f)
    )
}

/**
 * sRGB from hue / saturation / lightness, matching iOS `CoverArt.hsl` (CarouselCardStyle.swift).
 * [hueDegrees] is in degrees (0…360), unlike [hsb]'s fraction.
 */
fun hsl(hueDegrees: Double, saturation: Double, lightness: Double): Color {
    val chroma = (1 - abs(2 * lightness - 1)) * saturation
    val sector = ((hueDegrees % 360.0) + 360.0) % 360.0 / 60.0
    val second = chroma * (1 - abs(sector % 2.0 - 1))
    val (red, green, blue) = when {
        sector < 1 -> Triple(chroma, second, 0.0)
        sector < 2 -> Triple(second, chroma, 0.0)
        sector < 3 -> Triple(0.0, chroma, second)
        sector < 4 -> Triple(0.0, second, chroma)
        sector < 5 -> Triple(second, 0.0, chroma)
        else -> Triple(chroma, 0.0, second)
    }
    val match = lightness - chroma / 2
    return Color(
        red = (red + match).toFloat().coerceIn(0f, 1f),
        green = (green + match).toFloat().coerceIn(0f, 1f),
        blue = (blue + match).toFloat().coerceIn(0f, 1f)
    )
}

/**
 * SwiftUI `Color.opacity`, which multiplies the existing alpha.
 * sRGB [Color] stores each channel in 8 bits, so the result is within 1/255 of the ideal.
 */
fun Color.withOpacity(opacity: Double): Color =
    copy(alpha = (alpha * opacity.toFloat()).coerceIn(0f, 1f))

/**
 * Hue as a 0…1 fraction, matching `Color.hueComponent`.
 * Grey has no hue; UIKit reports 0 for it, and so does this.
 */
fun Color.hueComponent(): Double {
    val r = red.toDouble()
    val g = green.toDouble()
    val b = blue.toDouble()
    val maxChannel = max(r, max(g, b))
    val minChannel = minOf(r, g, b)
    val delta = maxChannel - minChannel
    if (delta == 0.0) return 0.0
    val sector = when (maxChannel) {
        r -> ((g - b) / delta).mod(6.0)
        g -> ((b - r) / delta) + 2.0
        else -> ((r - g) / delta) + 4.0
    }
    return sector / 6.0
}

/** WCAG relative luminance. [SubjectPalette.label] crosses over at about 0.179. */
fun Color.relativeLuminance(): Double {
    fun channel(component: Float): Double {
        val value = component.toDouble()
        return if (value <= 0.03928) value / 12.92 else ((value + 0.055) / 1.055).pow(2.4)
    }
    return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
}

/** WCAG contrast ratio between two opaque colours, 1 to 21. */
fun contrastRatio(a: Color, b: Color): Double {
    val (hi, lo) = a.relativeLuminance().let { la ->
        val lb = b.relativeLuminance()
        if (la >= lb) la to lb else lb to la
    }
    return (hi + 0.05) / (lo + 0.05)
}

/**
 * This colour, mixed toward white in 5% steps until it reads at [minimum] on [page] (owner Q19,
 * 2026-10-20). Keeps the hue; returns the colour itself when it already reads.
 */
fun Color.readableOn(page: Color, minimum: Double = 4.5): Color {
    var mixed = this
    var step = 0
    while (contrastRatio(mixed, page) < minimum && step < 20) {
        step++
        val t = step / 20f
        mixed = Color(
            red = red + (1f - red) * t, green = green + (1f - green) * t,
            blue = blue + (1f - blue) * t, alpha = alpha
        )
    }
    return mixed
}

/**
 * iOS `Color.legible(on:minimum:)` (Utilities/ColorHex.swift): this colour where it already reads
 * at [minimum] on [page]; otherwise a step of it that does. [readableOn] only lifts toward white,
 * which suits a dark page and washes a colour out on a light one, so a light page (luminance
 * 0.5 or more) darkens the colour in 5% steps instead.
 */
fun Color.legibleOn(page: Color, minimum: Double = 4.5): Color {
    if (contrastRatio(this, page) >= minimum) return this
    if (page.relativeLuminance() < 0.5) return readableOn(page, minimum)
    var mixed = this
    for (step in 1..20) {
        val keep = 1f - step / 20f
        mixed = Color(red = red * keep, green = green * keep, blue = blue * keep, alpha = alpha)
        if (contrastRatio(mixed, page) >= minimum) break
    }
    return mixed
}
