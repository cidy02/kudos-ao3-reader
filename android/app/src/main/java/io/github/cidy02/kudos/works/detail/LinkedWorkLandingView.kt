package io.github.cidy02.kudos.works.detail

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.comments.ContentUnavailableView
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.works.LinkedWorkLanding

/**
 * What a work link shows in place of the work when it can't be read (iOS
 * `LinkedWorkLandingView`): "Log In to AO3" for a work only registered users may see, or
 * "Work Not Found" / "Couldn't Open Work" with Retry. Close sits in the toolbar, as iOS's
 * cancellation button does.
 */
@Composable
internal fun LinkedWorkLandingView(
    landing: LinkedWorkLanding.State,
    palette: SubjectPalette?,
    onLogin: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
    /** The handoff's arrival mark: TalkBack lands here if it was on the skeleton (T-SKEL). */
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    ProvidePushedShellChrome(
        hasSubjectHeader = false,
        trailingContent = {
            ToolbarCircleButton(onClick = onClose, accessibilityName = LinkedWorkLanding.CLOSE, palette = palette) {
                Icon(Icons.Filled.Close, contentDescription = null, tint = tokens.secondaryInk)
            }
        }
    )
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        when (landing) {
            LinkedWorkLanding.State.NeedsLogin -> ContentUnavailableView(
                title = LinkedWorkLanding.LOG_IN_TITLE,
                description = LinkedWorkLanding.RESTRICTED_WORK_MESSAGE,
                icon = Icons.Filled.Lock,
                actionLabel = LinkedWorkLanding.LOG_IN_ACTION,
                onAction = onLogin,
                palette = palette,
                modifier = modifier
            )
            is LinkedWorkLanding.State.Failed -> ContentUnavailableView(
                title = if (landing.isNotFound) LinkedWorkLanding.NOT_FOUND_TITLE else LinkedWorkLanding.FAILED_TITLE,
                description = landing.message,
                icon = Icons.Filled.Warning,
                actionLabel = LinkedWorkLanding.RETRY,
                onAction = onRetry,
                palette = palette,
                modifier = modifier
            )
        }
    }
}
