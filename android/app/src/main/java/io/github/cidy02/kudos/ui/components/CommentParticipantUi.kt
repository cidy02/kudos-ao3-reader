package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import coil3.request.crossfade
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentParticipantRole
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.hsb

internal data class CommentAvatarTint(val background: Color, val initial: Color, val border: Color)

/** T-546 uses the shared cover hue, with separate ink and wash for the two theme families. */
internal fun commentAvatarTint(name: String, dark: Boolean): CommentAvatarTint {
    val hue = HomeFacts.coverHue(name.trim())
    val wash = if (dark) hsb(hue, 0.48, 0.86) else hsb(hue, 0.72, 0.52)
    return CommentAvatarTint(
        background = wash.copy(alpha = if (dark) 0.22f else 0.15f),
        initial = if (dark) hsb(hue, 0.18, 0.96) else hsb(hue, 0.85, 0.30),
        border = wash.copy(alpha = if (dark) 0.30f else 0.22f)
    )
}

/**
 * Shared role chip for native Comments and (later) Inbox notification cards.
 *
 * Product intent matches iOS `CommentParticipantBadge` (Author/Me emphasized;
 * Guest neutral) expressed in Material 3 chip idiom — not a pixel clone.
 *
 * Only a role that says something gets a chip (iOS): a plain commenter is nearly
 * everyone, so "User" on each byline said nothing and crowded the name.
 */
@Composable
fun CommentParticipantBadge(
    role: AO3CommentParticipantRole,
    modifier: Modifier = Modifier
) {
    if (role == AO3CommentParticipantRole.User) return
    val emphasized = role == AO3CommentParticipantRole.Me ||
        role == AO3CommentParticipantRole.Author
    val accessibilityLabel = when (role) {
        AO3CommentParticipantRole.Me -> "Your comment"
        AO3CommentParticipantRole.Author -> "Work author"
        AO3CommentParticipantRole.User,
        AO3CommentParticipantRole.Guest -> role.label
    }
    Surface(
        modifier = modifier.semantics { contentDescription = accessibilityLabel },
        shape = MaterialTheme.shapes.small,
        color = if (emphasized) {
            MaterialTheme.colorScheme.primary
        } else {
            MaterialTheme.colorScheme.surfaceContainerHighest
        },
        contentColor = if (emphasized) {
            MaterialTheme.colorScheme.onPrimary
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        },
        tonalElevation = 0.dp,
        border = if (emphasized) {
            null
        } else {
            BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
        }
    ) {
        Text(
            text = role.label,
            style = MaterialTheme.typography.labelSmall.copy(
                fontWeight = if (emphasized) FontWeight.SemiBold else FontWeight.Normal
            ),
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
        )
    }
}

/**
 * Circular commenter avatar (~40dp). Loads from [avatarUrl] via Coil; any load
 * failure silently falls back to a placeholder. Never shows an error state or
 * retries visibly (matches iOS `CommentAvatar`).
 *
 * The placeholder is the first letter of [name], as on iOS: most commenters have
 * no icon, and one silhouette down a whole thread told nobody apart. A guest
 * keeps the silhouette (AO3 gives a guest no identity to take a letter from).
 */
@Composable
fun CommentAvatar(
    avatarUrl: String?,
    isGuest: Boolean,
    modifier: Modifier = Modifier,
    size: Dp = 40.dp,
    name: String? = null
) {
    val initial = if (isGuest) null else avatarInitial(name)
    val imageUrl = if (isGuest) null else avatarUrl
    var imageLoaded by remember(imageUrl) { mutableStateOf(false) }
    val context = LocalContext.current
    val dark = LocalKudosTokens.current.theme.isDarkFamily
    val tint = remember(name, initial, dark) {
        if (initial != null && name != null) commentAvatarTint(name, dark) else null
    }?.takeUnless { imageLoaded }

    Surface(
        modifier = modifier.size(size),
        shape = CircleShape,
        color = tint?.background ?: MaterialTheme.colorScheme.surfaceContainerHighest.copy(alpha = 0.5f),
        border = BorderStroke(0.5.dp, tint?.border ?: MaterialTheme.colorScheme.outlineVariant),
        tonalElevation = 0.dp
    ) {
        Box(
            modifier = Modifier.fillMaxSize(),
            contentAlignment = Alignment.Center
        ) {
            if (!imageLoaded && initial != null) {
                // Part of the picture, so sized with the circle and not with the text size,
                // and not spoken: the name beside it is.
                Text(
                    text = initial,
                    color = tint?.initial ?: MaterialTheme.colorScheme.onSurfaceVariant,
                    style = TextStyle(
                        fontSize = with(LocalDensity.current) { (size * 0.42f).toSp() },
                        fontWeight = FontWeight.SemiBold
                    ),
                    maxLines = 1,
                    modifier = Modifier.clearAndSetSemantics {}
                )
            } else if (!imageLoaded) {
                Icon(
                    imageVector = Icons.Outlined.Person,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(size * 0.45f)
                )
            }
            if (imageUrl != null) {
                AsyncImage(
                    model = ImageRequest.Builder(context)
                        .data(imageUrl)
                        .crossfade(false)
                        .build(),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().clip(CircleShape),
                    onError = { imageLoaded = false },
                    onSuccess = { imageLoaded = true }
                )
            }
        }
    }
}

/**
 * The first visible character of a name, uppercased (iOS `CommentAvatar.initial`). A whole
 * character, not a code unit: AO3 names carry emoji and combining marks. Null when the name
 * has none, which leaves the silhouette.
 */
internal fun avatarInitial(name: String?): String? {
    val trimmed = name?.trim().orEmpty()
    if (trimmed.isEmpty()) return null
    val end = java.text.BreakIterator.getCharacterInstance().apply { setText(trimmed) }.next()
    return trimmed.substring(0, end).uppercase()
}
