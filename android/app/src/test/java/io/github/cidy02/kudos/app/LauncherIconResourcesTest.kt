package io.github.cidy02.kudos.app

import android.app.Application
import android.content.Context
import android.graphics.drawable.AdaptiveIconDrawable
import android.util.TypedValue
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * SHELL-10: the packaged resources, as the framework reads them: the adaptive launcher icon with its
 * themed layer (Android 13+) and the launch theme, light and dark. iOS has no counterpart test.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], application = Application::class)
class LauncherIconResourcesTest {
    private val context: Context get() = ApplicationProvider.getApplicationContext()

    @Test fun launcherIconsAreAdaptiveWithAThemedLayer() {
        for (id in listOf(R.mipmap.ic_launcher, R.mipmap.ic_launcher_round)) {
            val icon = context.getDrawable(id)
            assertTrue("$icon", icon is AdaptiveIconDrawable)
            icon as AdaptiveIconDrawable
            assertNotNull(icon.foreground)
            assertNotNull(icon.background)
            assertNotNull(icon.monochrome)
        }
    }

    @Test fun theMarkAndTheLayersInflate() {
        for (id in listOf(R.drawable.ic_kudos_mark, R.drawable.ic_launcher_foreground, R.drawable.ic_launcher_monochrome)) {
            val drawable = context.getDrawable(id)
            assertNotNull(drawable)
            assertEquals(108f * context.resources.displayMetrics.density, drawable!!.intrinsicWidth.toFloat(), 1f)
        }
    }

    private fun launchTheme(): android.content.res.Resources.Theme =
        context.resources.newTheme().apply { applyStyle(R.style.Theme_Kudos_Starting, true) }

    @Test fun launchThemeHandsOverToTheAppTheme() {
        val value = TypedValue()
        assertTrue(launchTheme().resolveAttribute(androidx.core.splashscreen.R.attr.postSplashScreenTheme, value, true))
        assertEquals(R.style.Theme_Kudos, value.resourceId)
        assertTrue(launchTheme().resolveAttribute(androidx.core.splashscreen.R.attr.windowSplashScreenAnimatedIcon, value, true))
        assertEquals(R.drawable.ic_launcher_foreground, value.resourceId)
    }

    @Test fun launchScreenIsWhiteInLightMode() {
        val value = TypedValue()
        assertTrue(launchTheme().resolveAttribute(androidx.core.splashscreen.R.attr.windowSplashScreenBackground, value, true))
        assertEquals(0xFFFFFFFF.toInt(), value.data)
        assertTrue(context.resources.getBoolean(R.bool.kudos_launch_light_bars))
    }

    @Config(qualifiers = "night")
    @Test fun launchScreenIsBlackInDarkMode() {
        val value = TypedValue()
        assertTrue(launchTheme().resolveAttribute(androidx.core.splashscreen.R.attr.windowSplashScreenBackground, value, true))
        assertEquals(0xFF000000.toInt(), value.data)
        assertTrue(!context.resources.getBoolean(R.bool.kudos_launch_light_bars))
    }
}
