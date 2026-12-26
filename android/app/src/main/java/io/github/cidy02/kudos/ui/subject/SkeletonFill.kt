package io.github.cidy02.kudos.ui.subject

import android.app.UiModeManager
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat

/**
 * Skeleton bar colours (iOS `ReaderTheme.skeletonFillHex` and `ReaderPageColors.skeletonFill`,
 * T-SKEL). One step off the surface a skeleton sits on: Light the system grey, Dark #2C2C2E, OLED a
 * step brighter so a block does not vanish into black, Sepia mixed from the warm ink into the
 * paper. Increased contrast steps again: darker on paper, lighter on a dark page.
 */
object SkeletonFill {
    fun hex(theme: ReaderTheme, increaseContrast: Boolean): Long = when (theme) {
        ReaderTheme.Light -> if (increaseContrast) 0xFFD1D1D6 else 0xFFE9E9EE
        ReaderTheme.Sepia -> if (increaseContrast) 0xFFCDB892 else 0xFFE4D0B0
        ReaderTheme.Dark -> if (increaseContrast) 0xFF3A3A3C else 0xFF2C2C2E
        ReaderTheme.Oled -> if (increaseContrast) 0xFF48484A else 0xFF3A3A3C
    }

    fun color(theme: ReaderTheme, increaseContrast: Boolean): Color = Color(hex(theme, increaseContrast))

    /**
     * A custom reader paper can be any colour, a preset's own fill included, so its bars are
     * stepped off the paper itself, about as far as Dark's are off its page.
     */
    fun onPaper(paper: Color, increaseContrast: Boolean): Color =
        paper.legibleOn(paper, minimum = if (increaseContrast) 1.6 else 1.3)
}

/**
 * The bar colour skeleton blocks under this point use. A skeleton container provides it with the
 * system contrast read once; a block with no provider uses the app theme's resting tone.
 */
val LocalSkeletonFill = compositionLocalOf<Color?> { null }

/**
 * Android's nearest setting to iOS Increase Contrast: the system "Contrast" level (Android 14+),
 * medium or high. Follows the setting live; false where the platform has none.
 */
@Composable
fun systemIncreasedContrast(): Boolean =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) systemContrastLevelIncreased() else false

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
@Composable
private fun systemContrastLevelIncreased(): Boolean {
    val context = LocalContext.current
    val manager = remember(context) { context.getSystemService(UiModeManager::class.java) }
    var increased by remember(manager) { mutableStateOf(contrastIsIncreased(manager)) }
    DisposableEffect(manager) {
        val listener = UiModeManager.ContrastChangeListener { level -> increased = level >= 0.5f }
        val added = runCatching {
            manager?.addContrastChangeListener(ContextCompat.getMainExecutor(context), listener)
        }.isSuccess
        increased = contrastIsIncreased(manager)
        onDispose { if (added) runCatching { manager?.removeContrastChangeListener(listener) } }
    }
    return increased
}

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
private fun contrastIsIncreased(manager: UiModeManager?): Boolean =
    runCatching { (manager?.contrast ?: 0f) >= 0.5f }.getOrDefault(false)
