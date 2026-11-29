package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.works.EMBEDDED_COVER_ART_IMAGE_TAG

/** Wordless cover ground and scrim shared by the Home and Work Detail reading cards. */
@Composable
internal fun WorkReadingCardBackground(
    recipe: GeneratedCoverRecipe,
    coverArt: ImageBitmap?,
    modifier: Modifier,
    generatedModifier: Modifier = Modifier,
    showsArt: Boolean = true,
    artOpacity: Float = 1f
) {
    BoxWithConstraints(modifier) {
        val hasEmbeddedArt = coverArt != null && showsArt
        if (!hasEmbeddedArt || artOpacity < 1f) {
            GeneratedCoverView(
                recipe = recipe,
                width = maxWidth,
                height = maxHeight,
                modifier = if (hasEmbeddedArt) Modifier else generatedModifier,
                showsWords = false,
                showsArt = showsArt && !hasEmbeddedArt,
                cornerRadius = 0.dp,
                artOpacity = artOpacity
            )
        }
        if (coverArt != null && hasEmbeddedArt) {
            Image(
                bitmap = coverArt,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                alpha = artOpacity,
                modifier = Modifier.fillMaxSize().testTag(EMBEDDED_COVER_ART_IMAGE_TAG)
            )
        }
        Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = 0.60f)))
    }
}
