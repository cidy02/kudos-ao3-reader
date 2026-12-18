package io.github.cidy02.kudos.onboarding

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.theme.KudosType

/** iOS `OnboardingScaffold`'s shared numbers (Features/Onboarding/OnboardingComponents.swift). */
object OnboardingMetrics {
    /** Side margin of the intro and the footer. */
    val horizontalPadding: Dp = 32.dp

    /** Space under the intro, above the footer. */
    val introBottomPadding: Dp = 24.dp

    /** Space above the footer's first control. */
    val footerTopPadding: Dp = 14.dp

    /** The intro and footer never grow wider than this on a wide window. */
    val maxContentWidth: Dp = 540.dp
}

/**
 * Shared first-launch layout (iOS `OnboardingScaffold`): the intro scrolls and the actions stay
 * under it, on the theme's own ground (iOS `appBaseBackground`, the system background on Light).
 * At accessibility text sizes the intro and the actions scroll together, so a pinned footer
 * never hides the rows.
 *
 * [introSpacing], [topInset] and [bottomInset] are each screen's iOS values; the system bars'
 * insets come on top of them, as iOS's safe area does.
 */
@Composable
fun OnboardingScaffold(
    modifier: Modifier = Modifier,
    introSpacing: Dp = 28.dp,
    topInset: Dp = 44.dp,
    bottomInset: Dp = 8.dp,
    footerSpacing: Dp = 14.dp,
    content: @Composable ColumnScope.() -> Unit,
    footer: @Composable ColumnScope.() -> Unit
) {
    val tokens = LocalKudosTokens.current
    val largeType = isAccessibilityFontScale()
    Column(
        modifier.fillMaxSize().background(tokens.theme.contentBackdrop).safeDrawingPadding()
            .then(if (largeType) Modifier.verticalScroll(rememberScrollState()) else Modifier)
    ) {
        Column(
            Modifier.then(if (largeType) Modifier else Modifier.weight(1f))
                .fillMaxWidth()
                .then(if (largeType) Modifier else Modifier.verticalScroll(rememberScrollState()))
                .padding(horizontal = OnboardingMetrics.horizontalPadding)
                .padding(top = topInset, bottom = OnboardingMetrics.introBottomPadding),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Column(
                Modifier.widthIn(max = OnboardingMetrics.maxContentWidth).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(introSpacing),
                content = content
            )
        }
        Column(
            Modifier.fillMaxWidth()
                .padding(horizontal = OnboardingMetrics.horizontalPadding)
                .padding(top = OnboardingMetrics.footerTopPadding, bottom = bottomInset),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Column(
                Modifier.widthIn(max = OnboardingMetrics.maxContentWidth).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(footerSpacing),
                content = footer
            )
        }
    }
}

/**
 * One icon, title and message row of an onboarding intro (iOS `OnboardingPointRow`), shared by
 * Welcome and the sync-folder setup. TalkBack reads the row as one item. The icon defaults to the
 * accent ink (iOS `.tint`) in a fixed-width column so the titles line up; the title is Headline
 * and the message [messageStyle] in the secondary ink, 2 apart.
 */
@Composable
fun OnboardingPoint(
    icon: ImageVector,
    title: String,
    body: String,
    iconWidth: Dp = 36.dp,
    horizontalSpacing: Dp = 16.dp,
    messageStyle: TextStyle = KudosType.subheadline,
    iconColor: Color? = null
) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(horizontalSpacing)
    ) {
        Box(Modifier.width(iconWidth), contentAlignment = Alignment.TopCenter) {
            Icon(
                icon,
                contentDescription = null,
                tint = iconColor ?: tokens.accentInk,
                // A dp size, not sp: iOS caps the symbol's growth at xxxLarge.
                modifier = Modifier.size(26.dp)
            )
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = KudosType.headline, color = tokens.primaryInk)
            Text(body, style = messageStyle, color = tokens.secondaryInk)
        }
    }
}
