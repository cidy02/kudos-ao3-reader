package io.github.cidy02.kudos.ui.theme

import androidx.compose.ui.graphics.Color
import io.github.cidy02.kudos.ui.subject.ReaderTheme

/**
 * Status and role colours keyed by theme, ported from iOS `UIComponents/SemanticThemeColors.swift`
 * (`ReaderTheme.errorColor`, `excludeColor`, `includeColor`, `favoriteColor`, `statusSuccessColor`).
 *
 * Call sites read a role here instead of `Color.Red`, a gold literal or a system green, so the
 * colour can follow Sepia's warm paper and the dark pages. Values are iOS's own RGB fractions.
 * Destructive *buttons* keep [ReaderTheme.destructive] (the system red of a `.destructive` role).
 */
data class SemanticColors(
    /** Failed session, validation error, delete confirmation text. */
    val error: Color,
    /** Search's "exclude" filter state. Its own role, so it can part from [error] later. */
    val exclude: Color,
    /** Search's "include" filter state. Resolves through [success], never the accent, so a red
     *  accent can't paint include and exclude the same colour. */
    val include: Color,
    /** The favourite star (Library, Work Detail). */
    val favorite: Color,
    /** Healthy session, replied-to comment, saved confirmation. */
    val success: Color
) {
    companion object {
        fun of(theme: ReaderTheme): SemanticColors {
            val error = when (theme) {
                ReaderTheme.Light -> Color(red = 0.80f, green = 0.15f, blue = 0.15f)
                ReaderTheme.Sepia -> Color(red = 0.62f, green = 0.20f, blue = 0.14f)
                ReaderTheme.Dark, ReaderTheme.Oled -> Color(red = 0.95f, green = 0.38f, blue = 0.38f)
            }
            val success = when (theme) {
                ReaderTheme.Light -> Color(red = 0.20f, green = 0.55f, blue = 0.25f)
                ReaderTheme.Sepia -> Color(red = 0.35f, green = 0.50f, blue = 0.20f)
                ReaderTheme.Dark, ReaderTheme.Oled -> Color(red = 0.40f, green = 0.78f, blue = 0.45f)
            }
            val favorite = when (theme) {
                ReaderTheme.Light -> Color(red = 0.90f, green = 0.65f, blue = 0.05f)
                ReaderTheme.Sepia -> Color(red = 0.72f, green = 0.52f, blue = 0.10f)
                ReaderTheme.Dark, ReaderTheme.Oled -> Color(red = 1.00f, green = 0.78f, blue = 0.20f)
            }
            return SemanticColors(
                error = error,
                exclude = error,
                include = success,
                favorite = favorite,
                success = success
            )
        }
    }
}
