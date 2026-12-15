package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight

/**
 * The four button looks of iOS `KudosButtonStyle` (UIComponents/CapsuleButtonStyle.swift, T-485,
 * rule I-9).
 */
enum class KudosButtonVariant {
    /** The one main action: a filled capsule in the app accent, label black or white for contrast. */
    Primary,

    /** Any other action: a neutral grey capsule with the primary ink (T-545: the accent is for one action). */
    Secondary,

    /** An icon-only secondary action: a neutral circle. */
    SecondaryCircle,

    /** On a coloured gradient: a white capsule with an accent label. */
    OnGradient
}

/** iOS `KudosButtonStyle.Size`: a minimum height, never a fixed one, so the label grows with text size. */
enum class KudosButtonSize(val minHeight: Dp) {
    /** 44: inline and toolbar buttons. */
    Regular(44.dp),

    /** 50: a full-width or sheet confirm (sign in, end of work, onboarding, Resume). */
    Confirm(50.dp)
}

/** A button's fill and label colour. */
data class KudosButtonColors(val container: Color, val content: Color)

/** The values behind [KudosButton], kept pure so tests can pin them to iOS. */
object KudosButtonDefaults {
    /**
     * iOS `Color(.tertiarySystemFill)`, the system's bordered-button grey, which reads on a page,
     * on a card and in every theme: rgb(118, 118, 128) at 12 % in the light schemes (Light, Sepia),
     * 24 % in the dark ones.
     */
    fun neutralFill(theme: ReaderTheme): Color =
        Color(red = 118, green = 118, blue = 128, alpha = if (theme.isDarkFamily) 61 else 31)

    /**
     * Fill and label per variant. [accent] is the app's control fill (`effectiveTint`), never a
     * subject's colour; [destructive] is iOS's destructive role, which keeps the system red.
     */
    fun colors(
        variant: KudosButtonVariant,
        theme: ReaderTheme,
        accent: Color,
        destructive: Boolean = false
    ): KudosButtonColors = when (variant) {
        KudosButtonVariant.Primary ->
            if (destructive) KudosButtonColors(theme.destructive, Color.White)
            else KudosButtonColors(accent, SubjectPalette.label(accent))
        KudosButtonVariant.Secondary, KudosButtonVariant.SecondaryCircle ->
            if (destructive) KudosButtonColors(theme.destructive.copy(alpha = 0.12f), theme.destructive)
            else KudosButtonColors(neutralFill(theme), theme.primaryInk)
        KudosButtonVariant.OnGradient ->
            KudosButtonColors(Color.White, if (destructive) theme.destructive else accent)
    }

    /**
     * A disabled button's opacity: 0.45, and 0.7 on Sepia, where white on tan at 0.45 reads about
     * 2:1. Android has no pressed fade (iOS 0.78): Material's ripple shows the press.
     */
    fun disabledAlpha(theme: ReaderTheme): Float = if (theme == ReaderTheme.Sepia) 0.7f else 0.45f

    /** Side padding: 18, 22 for a confirm, 10 for [dense]. Vertical padding is 8 on every size. */
    fun sidePadding(size: KudosButtonSize, dense: Boolean): Dp = when {
        dense -> 10.dp
        size == KudosButtonSize.Confirm -> 22.dp
        else -> 18.dp
    }

    /** Headline (17 semibold); [dense] is Subheadline semibold (15), for three labelled buttons in a row. */
    fun labelStyle(dense: Boolean): TextStyle =
        if (dense) KudosType.subheadline.weight(FontWeight.SemiBold) else KudosType.headline
}

/**
 * The shared Kudos button (iOS `KudosButtonStyle`), drawn as a Material button so it keeps
 * Android's ripple, focus and touch target: [KudosButtonVariant.Primary] is Material's filled
 * button in the app accent; the secondary variants are tonal buttons in the neutral grey;
 * [KudosButtonVariant.OnGradient] is a white button.
 *
 * Shape is the T-484 control shape: a capsule, or the 16 card corner at accessibility text sizes
 * where the label wraps. Height is at least [size]'s minimum and grows with the text.
 * [KudosButtonVariant.SecondaryCircle] is for an icon: give it [accessibilityLabel].
 *
 * Wave-1 screens replace raw `Button` / `OutlinedButton` / `FilledTonalButton` calls with this.
 */
@Composable
fun KudosButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: KudosButtonVariant = KudosButtonVariant.Primary,
    size: KudosButtonSize = KudosButtonSize.Regular,
    dense: Boolean = false,
    destructive: Boolean = false,
    enabled: Boolean = true,
    accessibilityLabel: String? = null,
    content: @Composable RowScope.() -> Unit
) {
    val tokens = LocalKudosTokens.current
    val colors = KudosButtonDefaults.colors(variant, tokens.theme, tokens.accent, destructive)
    val fade = if (enabled) Modifier else Modifier.alpha(KudosButtonDefaults.disabledAlpha(tokens.theme))
    val labelled = if (accessibilityLabel != null) Modifier.semantics { contentDescription = accessibilityLabel } else Modifier

    if (variant == KudosButtonVariant.SecondaryCircle) {
        // Material's Button keeps a 58dp minimum width, which would draw an oval; a Material
        // Surface with a click is the same control without it.
        Surface(
            onClick = onClick,
            enabled = enabled,
            shape = CircleShape,
            color = colors.container,
            contentColor = colors.content,
            modifier = modifier
                .then(fade)
                .defaultMinSize(minWidth = size.minHeight, minHeight = size.minHeight)
                .then(labelled)
        ) {
            Box(Modifier.padding(6.dp), contentAlignment = Alignment.Center) {
                CompositionLocalProvider(
                    LocalContentColor provides colors.content,
                    LocalTextStyle provides KudosType.headline
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        content = content
                    )
                }
            }
        }
        return
    }

    Button(
        onClick = onClick,
        enabled = enabled,
        shape = subjectControlShape(),
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.container,
            contentColor = colors.content,
            // The whole button fades instead (iOS `.opacity`), so its colours stay as they are.
            disabledContainerColor = colors.container,
            disabledContentColor = colors.content
        ),
        elevation = null,
        contentPadding = PaddingValues(
            horizontal = if (variant == KudosButtonVariant.OnGradient) {
                KudosButtonDefaults.sidePadding(size, dense = false)
            } else {
                KudosButtonDefaults.sidePadding(size, dense)
            },
            vertical = 8.dp
        ),
        modifier = modifier
            .then(fade)
            .heightIn(min = size.minHeight)
            .then(labelled)
    ) {
        val style = if (variant == KudosButtonVariant.OnGradient) KudosType.headline else KudosButtonDefaults.labelStyle(dense)
        CompositionLocalProvider(LocalTextStyle provides style.copy(textAlign = TextAlign.Center)) {
            content()
        }
    }
}

/** [KudosButton] with a text label: the common case. */
@Composable
fun KudosButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: KudosButtonVariant = KudosButtonVariant.Primary,
    size: KudosButtonSize = KudosButtonSize.Regular,
    dense: Boolean = false,
    destructive: Boolean = false,
    enabled: Boolean = true
) {
    KudosButton(
        onClick = onClick,
        modifier = modifier,
        variant = variant,
        size = size,
        dense = dense,
        destructive = destructive,
        enabled = enabled
    ) {
        Text(text)
    }
}
