package io.github.cidy02.kudos.comments

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.components.CommentAvatar
import io.github.cidy02.kudos.ui.components.commentAvatarTint
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.contrastRatio
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CommentAvatarPresentationTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: View

    @Test fun initialsUseTheSameNameTintAndStayReadableAcrossThemesAtLargestText() {
        val theme = mutableStateOf(ReaderTheme.Light)
        compose.setContent {
            view = LocalView.current
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.valueOf(theme.value.name)) {
                    Row(Modifier.background(LocalKudosTokens.current.background)) {
                        CommentAvatar(null, false, Modifier.testTag("ada"), 30.dp, "Ada")
                        CommentAvatar(null, false, Modifier.testTag("ada-reply"), 22.dp, " Ada ")
                        CommentAvatar(null, false, Modifier.testTag("zora"), 30.dp, "Zora")
                    }
                }
            }
        }
        for (mode in ReaderTheme.entries) {
            compose.runOnIdle { theme.value = mode }
            val ada = commentAvatarTint("Ada", mode.isDarkFamily)
            val zora = commentAvatarTint("Zora", mode.isDarkFamily)
            assertEquals(ada, commentAvatarTint(" Ada ", mode.isDarkFamily))
            assertNotEquals(ada, zora)
            assertInitial("ada", ada.initial)
            assertInitial("ada-reply", ada.initial)
            assertInitial("zora", zora.initial)
            for (index in 0..359) {
                val tint = commentAvatarTint("Reader $index", mode.isDarkFamily)
                assertTrue(contrastRatio(tint.initial, tint.background.compositeOver(mode.cardBackdrop)) >= 4.5)
            }
        }
    }

    private fun assertInitial(tag: String, expected: Color) {
        val bounds = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot
        compose.runOnIdle {
            val pixels = Bitmap.createBitmap(bounds.width.toInt(), bounds.height.toInt(), Bitmap.Config.ARGB_8888)
            val canvas = Canvas(pixels)
            canvas.translate(-bounds.left, -bounds.top)
            view.draw(canvas)
            val background = Color(pixels.getPixel(pixels.width / 4, pixels.height / 2))
            // At 22dp a glyph can be entirely antialiased, with no fully opaque ink pixel.
            val inkTolerance = colorDistance(background, expected) / 4f
            assertTrue(
                "$tag has no readable initial ink in the center",
                (pixels.height / 4 until 3 * pixels.height / 4).any { y ->
                    (pixels.width / 4 until 3 * pixels.width / 4).any { x ->
                        val actual = Color(pixels.getPixel(x, y))
                        colorDistance(actual, expected) <= inkTolerance && contrastRatio(actual, background) >= 4.5
                    }
                }
            )
        }
    }

    private fun colorDistance(a: Color, b: Color): Float =
        abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue)
}
