package io.github.cidy02.kudos.onboarding

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.R
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonSize
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.theme.KudosType
import io.github.cidy02.kudos.ui.theme.weight

/**
 * Welcome's words (iOS `WelcomeBoardCopy` and the literals in `WelcomeView`), kept pure so tests
 * can pin them to iOS's `SystemBoardCopyTests`. Android adaptations: "device" where iOS names the
 * iPhone, and "device unlock" (BiometricPrompt, strong or device credential) where iOS names
 * Face ID.
 */
object WelcomeBoardCopy {
    /** The title's two lines; iOS colours the second in the accent ink. */
    const val TITLE_LEAD = "Welcome to"
    const val TITLE_NAME = "Kudos"

    /** iOS's iOS-platform line: Android has Read Aloud too. */
    const val READ_ANYWHERE = "Download works and read them offline, with themes, fonts and Read Aloud."

    const val ALL_OF_AO3 =
        "Search, browse fandoms, leave kudos and comments, and keep up with subscriptions."

    /** iOS `localLibrary(deviceName: "iPhone")`, with the Android device and lock named. */
    const val LOCAL_LIBRARY =
        "Your library, queues and history stay on your device. Mature works can hide behind device unlock."

    /** The footer line above Continue (iOS moved the strapline here from under the title). */
    const val FOOTER =
        "Free to use · Ad-free · Built by fans. Kudos is open source and not affiliated with the OTW or AO3."

    const val CONTINUE = "Continue"
    const val GITHUB = "View on GitHub"
    const val GITHUB_HINT = "Opens the project's source code in your browser"

    data class Point(val icon: ImageVector, val title: String, val message: String)

    /** iOS's three rows in order: book, heart, lock.shield. */
    val points: List<Point> = listOf(
        Point(Icons.AutoMirrored.Outlined.MenuBook, "Read anywhere", READ_ANYWHERE),
        Point(Icons.Outlined.FavoriteBorder, "All of AO3, native", ALL_OF_AO3),
        Point(Icons.Outlined.Shield, "Yours, on this device", LOCAL_LIBRARY)
    )

    /** "Welcome to" in the primary ink, a line break, "Kudos" in [accentInk] (iOS's two `Text`s). */
    fun title(primaryInk: Color, accentInk: Color): AnnotatedString = buildAnnotatedString {
        withStyle(SpanStyle(color = primaryInk)) { append(TITLE_LEAD) }
        append("\n")
        withStyle(SpanStyle(color = accentInk)) { append(TITLE_NAME) }
    }
}

/**
 * First-launch welcome screen (iOS `WelcomeView`). A warm introduction, not a legal wall of text;
 * the full disclaimer and credits live in Account → About. Host persists completion via
 * [onContinue].
 */
@Composable
fun WelcomeScreen(
    onContinue: () -> Unit,
    modifier: Modifier = Modifier,
    onBack: () -> Unit = {}
) {
    androidx.activity.compose.BackHandler(onBack = onBack)
    val context = LocalContext.current
    val tokens = LocalKudosTokens.current

    // iOS: OnboardingScaffold(introSpacing: 48, topInset: 18, bottomInset: 6).
    OnboardingScaffold(
        modifier = modifier,
        introSpacing = 48.dp,
        topInset = 18.dp,
        bottomInset = 6.dp,
        content = {
            WelcomeHeader()
            WelcomePoints()
        },
        footer = {
            Text(
                text = WelcomeBoardCopy.FOOTER,
                style = KudosType.footnote,
                color = tokens.secondaryInk,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth()
            )
            KudosButton(
                onClick = onContinue,
                variant = KudosButtonVariant.Primary,
                size = KudosButtonSize.Confirm,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(WelcomeBoardCopy.CONTINUE)
            }
            TextButton(
                onClick = {
                    runCatching {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(RepositoryUrl)))
                    }
                },
                colors = ButtonDefaults.textButtonColors(contentColor = tokens.accentInk),
                modifier = Modifier.semantics {
                    contentDescription = "${WelcomeBoardCopy.GITHUB}. ${WelcomeBoardCopy.GITHUB_HINT}"
                }
            ) {
                Text(WelcomeBoardCopy.GITHUB, style = KudosType.subheadline, textAlign = TextAlign.Center)
            }
        }
    )
}

@Composable
private fun WelcomeHeader() {
    val tokens = LocalKudosTokens.current
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(20.dp)
    ) {
        // iOS WelcomeView: AppIconArt, the launcher icon's art on its white ground (SHELL-10).
        Image(
            painter = painterResource(R.drawable.ic_kudos_mark),
            contentDescription = null,
            modifier = Modifier
                .size(96.dp)
                .shadow(8.dp, RoundedCornerShape(24.dp))
                .clip(RoundedCornerShape(24.dp))
        )
        Text(
            text = WelcomeBoardCopy.title(tokens.primaryInk, tokens.accentInk),
            // iOS `.largeTitle.weight(.heavy)`.
            style = KudosType.largeTitle.weight(FontWeight.ExtraBold),
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() }
        )
    }
}

@Composable
private fun WelcomePoints() {
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(28.dp)
    ) {
        WelcomeBoardCopy.points.forEach { point ->
            OnboardingPoint(icon = point.icon, title = point.title, body = point.message)
        }
    }
}

private const val RepositoryUrl = "https://github.com/cidy02/kudos-ao3-reader"
