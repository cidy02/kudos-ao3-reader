package io.github.cidy02.kudos.ui.components

import android.content.Context
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.createFontFamilyResolver
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import java.io.ByteArrayOutputStream
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * The generated cover as a picture, for a copy of a work exported with "Include Cover" (iOS
 * `EPUBCoverExport.generatedJPEG(recipe:)`, which renders `GeneratedCoverView` at 1600 × 2400 points,
 * scale 1, with art and words and no corner radius).
 *
 * Compose cannot lay out a composable without a window, so this draws the same art
 * ([drawGeneratedCoverArt]) and lays out [GeneratedCoverView]'s words by hand with a [TextMeasurer]:
 * the same sizes, fonts, opacities, padding (10 % of the width), spacing (3.5 %) and the three
 * placements. One unit is one pixel (density 1, font scale 1), as iOS's scale 1.
 */
object GeneratedCoverBitmap {
    fun render(context: Context, recipe: GeneratedCoverRecipe, widthPx: Int, heightPx: Int): Bitmap? {
        if (widthPx <= 0 || heightPx <= 0) return null
        val image = ImageBitmap(widthPx, heightPx)
        val density = Density(1f, 1f)
        val measurer = TextMeasurer(
            defaultFontFamilyResolver = createFontFamilyResolver(context),
            defaultDensity = density,
            defaultLayoutDirection = LayoutDirection.Ltr
        )
        val size = Size(widthPx.toFloat(), heightPx.toFloat())
        CanvasDrawScope().draw(density, LayoutDirection.Ltr, Canvas(image), size) {
            drawGeneratedCoverArt(recipe, widthPx.toDouble(), heightPx.toDouble())
            drawCoverWords(recipe, measurer)
        }
        return image.asAndroidBitmap()
    }

    /** JPEG at [quality], or null when the cover could not be drawn or encoded. */
    fun jpeg(context: Context, recipe: GeneratedCoverRecipe, widthPx: Int, heightPx: Int, quality: Int): ByteArray? {
        val bitmap = runCatching { render(context, recipe, widthPx, heightPx) }.getOrNull() ?: return null
        return try {
            val out = ByteArrayOutputStream()
            if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) out.toByteArray() else null
        } finally {
            bitmap.recycle()
        }
    }

    private fun DrawScope.drawCoverWords(recipe: GeneratedCoverRecipe, measurer: TextMeasurer) {
        val width = size.width
        val padding = width * 0.1f
        val contentWidth = max(0f, width - padding * 2).roundToInt()
        val contentHeight = max(0f, size.height - padding * 2)
        val spacing = width * 0.035f
        val alignEnd = recipe.placement == 2
        val textAlign = if (alignEnd) TextAlign.End else TextAlign.Start

        val titleCount = GeneratedCoverRecipe.graphemeCount(recipe.title)
        val base = when {
            titleCount <= 12 && !recipe.title.contains(" ") -> 22f
            titleCount <= 32 -> 15f
            titleCount <= 64 -> 13f
            else -> 12f
        }
        val titleSize = (width / 112f * if (recipe.titleStyle == 2) base * 0.8f else base).sp
        val titleTracking = if (recipe.titleStyle == 2) (width / 112f * 0.6f).sp else TextUnit.Unspecified
        val title = measurer.measure(
            text = if (recipe.titleStyle == 2) recipe.title.uppercase(Locale.ROOT) else recipe.title,
            style = TextStyle(
                color = Color.White,
                fontSize = titleSize,
                lineHeight = titleSize * 1.15f,
                fontWeight = if (recipe.titleStyle == 2) FontWeight.Bold else FontWeight.SemiBold,
                fontFamily = if (recipe.titleStyle == 2) FontFamily.SansSerif else FontFamily.Serif,
                fontStyle = if (recipe.titleStyle == 1) FontStyle.Italic else FontStyle.Normal,
                letterSpacing = titleTracking,
                textAlign = textAlign,
                platformStyle = PlatformTextStyle(includeFontPadding = false)
            ),
            overflow = TextOverflow.Ellipsis,
            maxLines = 3,
            constraints = Constraints.fixedWidth(contentWidth)
        )
        val bylineInk = Color.White.copy(alpha = GeneratedCoverMath.BYLINE_OPACITY.toFloat())
        val bylineSize = (width * 0.09f).sp
        val subtitle = recipe.subtitle.takeIf { it.isNotEmpty() }?.let { text ->
            measurer.measure(
                text = text,
                style = TextStyle(
                    color = bylineInk,
                    fontSize = bylineSize,
                    lineHeight = bylineSize * 1.15f,
                    fontFamily = FontFamily.Serif,
                    fontStyle = FontStyle.Italic,
                    textAlign = textAlign,
                    platformStyle = PlatformTextStyle(includeFontPadding = false)
                ),
                overflow = TextOverflow.Ellipsis,
                maxLines = 2,
                constraints = Constraints.fixedWidth(contentWidth)
            )
        }
        val author = measurer.measure(
            text = recipe.author,
            style = TextStyle(
                color = bylineInk,
                fontSize = bylineSize,
                lineHeight = bylineSize * 1.15f,
                fontFamily = FontFamily.SansSerif,
                fontStyle = FontStyle.Italic,
                textAlign = textAlign,
                platformStyle = PlatformTextStyle(includeFontPadding = false)
            ),
            overflow = TextOverflow.Ellipsis,
            maxLines = 1,
            constraints = Constraints.fixedWidth(contentWidth)
        )
        val fandom = measureFandomRow(recipe, measurer, contentWidth, width)

        // GeneratedCoverView's Column: each child, spaced by `spacing`, with weighted spacers sharing
        // what is left.
        val stack = mutableListOf<ColumnChild>()
        fun text(layout: TextLayoutResult) {
            stack += ColumnChild(layout.size.height.toFloat()) { y -> drawText(layout, topLeft = Offset(padding, y)) }
        }
        fun fandomRow() {
            stack += ColumnChild(fandom.height) { y -> fandom.draw(this, padding, y) }
        }
        if (recipe.placement != 1) fandomRow()
        if (recipe.placement == 0) stack += ColumnChild.Weighted
        if (recipe.placement == 2) stack += ColumnChild(width * 0.08f)
        text(title)
        subtitle?.let(::text)
        text(author)
        if (recipe.placement == 1) {
            stack += ColumnChild.Weighted
            fandomRow()
        }
        if (recipe.placement == 2) stack += ColumnChild.Weighted

        val fixed = stack.sumOf { (it.height ?: 0f).toDouble() }.toFloat() + spacing * (stack.size - 1)
        val weighted = stack.count { it.height == null }
        val share = if (weighted == 0) 0f else max(0f, contentHeight - fixed) / weighted
        var y = padding
        for (child in stack) {
            child.draw?.invoke(this, y)
            y += (child.height ?: share) + spacing
        }
    }

    /** One child of the words column; a null [height] is a `Spacer(Modifier.weight(1f))`. */
    private class ColumnChild(val height: Float?, val draw: (DrawScope.(Float) -> Unit)? = null) {
        companion object {
            val Weighted = ColumnChild(null)
        }
    }

    private class FandomRow(
        val label: TextLayoutResult,
        val part: TextLayoutResult?,
        val partX: Float,
        val height: Float
    ) {
        fun draw(scope: DrawScope, x: Float, y: Float) = with(scope) {
            drawText(label, topLeft = Offset(x, y + (height - label.size.height) / 2f))
            part?.let { drawText(it, topLeft = Offset(x + partX, y + (height - it.size.height) / 2f)) }
        }
    }

    /** `FandomLabel`: the fandom fills the row; "PART N" keeps its own width, 3 + 2 + 3 units after it. */
    private fun measureFandomRow(
        recipe: GeneratedCoverRecipe,
        measurer: TextMeasurer,
        rowWidth: Int,
        coverWidth: Float
    ): FandomRow {
        val fontSize = (coverWidth * 0.076f).sp
        val tracking = (coverWidth / 112f * 0.6f).sp
        val part = if (recipe.part > 0) {
            val numeral = if (recipe.part <= 5) listOf("", "I", "II", "III", "IV", "V")[recipe.part] else recipe.part.toString()
            measurer.measure(
                text = "PART $numeral",
                style = TextStyle(
                    color = Color.White,
                    fontSize = fontSize,
                    lineHeight = fontSize * 1.15f,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = tracking,
                    platformStyle = PlatformTextStyle(includeFontPadding = false)
                ),
                maxLines = 1,
                softWrap = false
            )
        } else null
        val labelWidth = if (part == null) rowWidth else max(0, rowWidth - part.size.width - 8)
        val label = measurer.measure(
            text = recipe.fandom.uppercase(Locale.ROOT),
            style = TextStyle(
                color = Color.White.copy(alpha = GeneratedCoverMath.FANDOM_OPACITY.toFloat()),
                fontSize = fontSize,
                lineHeight = fontSize * 1.15f,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = tracking,
                platformStyle = PlatformTextStyle(includeFontPadding = false)
            ),
            overflow = TextOverflow.Ellipsis,
            maxLines = 1,
            constraints = Constraints.fixedWidth(labelWidth)
        )
        val height = max(label.size.height, part?.size?.height ?: 0).toFloat()
        return FandomRow(label, part, partX = (rowWidth - (part?.size?.width ?: 0)).toFloat(), height = height)
    }
}
