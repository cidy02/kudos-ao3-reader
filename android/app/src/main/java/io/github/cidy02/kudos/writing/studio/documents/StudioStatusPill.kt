package io.github.cidy02.kudos.writing.studio.documents

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme

/** The device as Studio's pills and sentences name it: iOS says "iPhone"; Android says "device" ("Device" on a pill). */
object StudioDeviceName {
    const val SENTENCE = io.github.cidy02.kudos.writing.editor.EditorThisDeviceName
    const val BADGE = "Device"
}

/** iOS `StudioTonePalette`'s draft amber and work-folder teal (`Studio-Files`, `Studio-Work-Files`). */
object StudioDocumentTones {
    fun draftAmberInk(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(0.420f, 0.227f, 0.000f)
        ReaderTheme.Sepia -> Color(0.360f, 0.195f, 0.000f)
        ReaderTheme.Dark, ReaderTheme.Oled -> theme.semanticColors.favorite
    }

    fun draftAmberFill(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(1.0f, 0.957f, 0.898f)
        ReaderTheme.Sepia -> theme.semanticColors.favorite.copy(alpha = 0.18f)
        ReaderTheme.Dark, ReaderTheme.Oled -> theme.semanticColors.favorite.copy(alpha = 0.20f)
    }

    fun workFolderInk(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(0.122f, 0.369f, 0.400f)
        ReaderTheme.Sepia -> Color(0.140f, 0.340f, 0.360f)
        ReaderTheme.Dark, ReaderTheme.Oled -> Color(0.430f, 0.800f, 0.840f)
    }

    fun workFolderFill(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(0.890f, 0.933f, 0.941f)
        ReaderTheme.Sepia -> workFolderInk(theme).copy(alpha = 0.14f)
        ReaderTheme.Dark, ReaderTheme.Oled -> workFolderInk(theme).copy(alpha = 0.22f)
    }
}

/** iOS `StudioStatusPill`: Posted (green), Draft (amber), on this device (glass), Not started (dashed). */
enum class StudioPillTone { Posted, Draft, OnDevice, NotStarted }

@Composable
fun StudioStatusPill(text: String, tone: StudioPillTone, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val theme = tokens.theme
    val shape = RoundedCornerShape(8.dp)
    val ink = when (tone) {
        StudioPillTone.Posted -> theme.semanticColors.success
        StudioPillTone.Draft -> StudioDocumentTones.draftAmberInk(theme)
        StudioPillTone.OnDevice -> tokens.primaryInk.copy(alpha = if (theme.isDarkFamily) 0.85f else 0.78f)
        StudioPillTone.NotStarted -> tokens.secondaryInk
    }
    val fill = when (tone) {
        StudioPillTone.Posted -> theme.semanticColors.success.copy(alpha = if (theme.isDarkFamily) 0.22f else 0.14f)
        StudioPillTone.Draft -> StudioDocumentTones.draftAmberFill(theme)
        StudioPillTone.OnDevice -> theme.glassFill(0.12)
        StudioPillTone.NotStarted -> Color.Transparent
    }
    val dash = theme.glassStroke(0.32)
    Text(
        text,
        color = ink,
        fontSize = 11.sp,
        lineHeight = 13.sp,
        fontWeight = FontWeight.Bold,
        maxLines = 1,
        modifier = modifier
            .background(fill, shape)
            .then(if (tone == StudioPillTone.NotStarted) Modifier.drawWithContent {
                drawContent()
                val width = 1.dp.toPx()
                drawRoundRect(dash, topLeft = Offset(width / 2, width / 2), size = Size(size.width - width, size.height - width),
                    cornerRadius = CornerRadius(8.dp.toPx()),
                    style = Stroke(width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 2.dp.toPx()))))
            } else Modifier)
            .padding(horizontal = 6.dp, vertical = 2.dp)
            .semantics { contentDescription = text },
    )
}

@Composable
fun StudioFolderBadgePill(badge: StudioFolderBadge) {
    val tone = when (badge) {
        StudioFolderBadge.Posted -> StudioPillTone.Posted
        StudioFolderBadge.AO3Draft -> StudioPillTone.Draft
        StudioFolderBadge.OnDevice -> StudioPillTone.OnDevice
    }
    StudioStatusPill(badge.title(StudioDeviceName.BADGE), tone)
}

@Composable
fun StudioChapterBadgePill(badge: StudioChapterBadgeStatus) {
    val tone = when (badge) {
        StudioChapterBadgeStatus.Posted -> StudioPillTone.Posted
        StudioChapterBadgeStatus.AO3Draft -> StudioPillTone.Draft
        StudioChapterBadgeStatus.OnDevice -> StudioPillTone.OnDevice
        StudioChapterBadgeStatus.Planned -> StudioPillTone.NotStarted
    }
    StudioStatusPill(badge.label(StudioDeviceName.BADGE), tone)
}
