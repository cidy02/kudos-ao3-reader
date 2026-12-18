package io.github.cidy02.kudos.onboarding

import android.app.Application
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import io.github.cidy02.kudos.auth.AO3NativeLoginScreen
import io.github.cidy02.kudos.auth.loginNetworkAllowed
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FirstRunDemoScreensTest {
    @get:Rule val compose = createComposeRule()

    @Test
    fun routesRenderTheRealScreenAndDismissWithoutAStore() {
        val route = mutableStateOf("nav:welcome")
        var closed = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Sepia) {
                FirstRunDemoDestination(
                    requireNotNull(firstRunDemoScreen(route.value, debug = true, demo = true)),
                    onClose = { closed++ }
                )
            }
        }
        compose.onNodeWithText("Welcome to\nKudos").assertIsDisplayed()
        compose.onNodeWithText("Continue").performClick()
        assertEquals(1, closed)
        compose.runOnIdle { route.value = "nav:sync-onboarding" }
        compose.onNodeWithText("Protect Your Library").assertIsDisplayed()
        compose.onNodeWithText("Choose Sync Folder").performClick()
        assertEquals(1, closed) // Preview never opens a picker or marks configured.
        compose.onNodeWithText("Don't remind me again").performClick()
        compose.onNodeWithText("Not Now").performClick()
        assertEquals(2, closed)
        compose.runOnIdle { route.value = "nav:whats-new" }
        compose.onNodeWithText("What's New").assertIsDisplayed()
        compose.onNodeWithText("Version 0.2.1").assertIsDisplayed()
        compose.onNodeWithContentDescription("Done").performClick()
        assertEquals(3, closed)
        compose.runOnIdle { route.value = "nav:login" }
        compose.onNodeWithText("Log In to AO3").assertIsDisplayed()
        compose.onNodeWithText("Cancel").performClick()
        assertEquals(4, closed)
    }

    @Test
    fun demoLoginSubmitsNothingIncludingHelpAndVisibleFallback() {
        var root: View? = null
        var completed = 0
        var opened = 0
        compose.setContent {
            root = LocalView.current.rootView
            KudosTheme(KudosThemeMode.Dark) {
                AO3NativeLoginScreen(
                    authRepository = null,
                    onLoginComplete = { completed++ },
                    onCancel = {},
                    onOpenAO3 = { opened++ },
                    demo = true
                )
            }
        }
        assertNoWebView(requireNotNull(root))
        compose.onNodeWithContentDescription("Username or email").performTextInput("reader")
        compose.onNodeWithContentDescription("Password").performTextInput("password")
        compose.onNodeWithText("Log In").performScrollTo().assertIsEnabled().performClick()
        compose.onNodeWithText("No AO3 account? Create one").performScrollTo().performClick()
        compose.onNodeWithText("Forgot your password?").performScrollTo().performClick()
        assertEquals(0, completed)
        assertEquals(0, opened)
        assertNoWebView(requireNotNull(root))
        compose.onNodeWithText("Use alternative method").performScrollTo().performClick()
        compose.onNodeWithText("Using alternative login method…").assertIsDisplayed()
        compose.onNodeWithText("Let's finish logging in on AO3's page below.").assertIsDisplayed()
        compose.onNodeWithText("Reload").performClick()
        assertEquals(0, completed)
        assertEquals(0, opened)
        assertNoWebView(requireNotNull(root))
        compose.onNodeWithText("Back to username/password").performClick()
        compose.onNodeWithText("AO3 Account").assertIsDisplayed()
        assertNoWebView(requireNotNull(root))
        assertFalse(loginNetworkAllowed(demo = false, demoNetworkActive = true))
        assertFalse(loginNetworkAllowed(demo = true, demoNetworkActive = false))
        assertTrue(loginNetworkAllowed(demo = false, demoNetworkActive = false))
    }

    @Test
    fun largeTextControlsAndCopyGrowAndScrollAcrossAllFourThemes() {
        val route = mutableStateOf("nav:welcome")
        val theme = mutableStateOf(KudosThemeMode.Light)
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(theme.value) {
                    FirstRunDemoDestination(
                        requireNotNull(firstRunDemoScreen(route.value, debug = true, demo = true)),
                        onClose = {}
                    )
                }
            }
        }
        listOf(KudosThemeMode.Light, KudosThemeMode.Dark, KudosThemeMode.Sepia, KudosThemeMode.Oled).forEach { mode ->
            compose.runOnIdle { theme.value = mode; route.value = "nav:welcome" }
            assertReadable("Welcome to\nKudos")
            assertReadable("Read anywhere")
            assertReadable("Download works and read them offline, with themes, fonts and Read Aloud.")
            assertReadable("All of AO3, native")
            assertReadable("Search, browse fandoms, leave kudos and comments, and keep up with subscriptions.")
            assertReadable("Yours, on this device")
            assertReadable("Your library, queues and history stay on your device. " +
                "Mature works can hide behind device unlock.")
            assertReadable(WelcomeBoardCopy.FOOTER)
            compose.onNodeWithContentDescription("View on GitHub. Opens the project's source code in your browser")
                .performScrollTo().assertIsDisplayed()
            assertReadable("Continue")
            compose.runOnIdle { route.value = "nav:sync-onboarding" }
            assertReadable("Protect Your Library")
            assertReadable("Optional. You can set this up any time in Settings.")
            SyncOnboardingBoardCopy.points.forEach {
                assertReadable(it.title)
                assertReadable(it.message)
            }
            assertReadable("Don't remind me again")
            assertReadable("Choose Sync Folder")
            assertReadable("Not Now")
            compose.runOnIdle { route.value = "nav:whats-new" }
            assertReadable("What's New")
            assertReadable("Version 0.2.1")
            assertReadable("Welcome to Kudos — a native Android reader for Archive of Our Own.")
            compose.runOnIdle { route.value = "nav:login" }
            assertReadable("Log In to AO3")
            assertReadable("Kudos submits these credentials only to AO3's official login page. " +
                "Your password is never saved.")
            assertReadable("No AO3 account? Create one")
            assertReadable("Forgot your password?")
            assertReadable("These open AO3 in the Browse tab. Come back here to log in afterwards.")
        }
    }

    /** SHELL-7: iOS `WelcomeView` footer order and the strapline's move out of the header. */
    @Test
    fun welcomeFooterHoldsStraplineAndDisclaimerAboveContinueAndGitHub() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) { WelcomeScreen(onContinue = {}) }
        }
        compose.onNodeWithText("Free to use • Ad-free • Built by fans").assertDoesNotExist()
        val footer = compose.onNodeWithText(WelcomeBoardCopy.FOOTER).assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot
        val continueTop = compose.onNodeWithText("Continue").fetchSemanticsNode().boundsInRoot
        val github = compose.onNodeWithContentDescription(
            "View on GitHub. Opens the project's source code in your browser"
        ).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val lastPoint = compose.onNodeWithText(WelcomeBoardCopy.points.last().message, useUnmergedTree = true)
            .fetchSemanticsNode().boundsInRoot
        assertTrue("Footer line sits under the rows", footer.top >= lastPoint.bottom)
        assertTrue("Continue sits under the footer line", continueTop.top >= footer.bottom)
        assertTrue("GitHub sits under Continue", github.top >= continueTop.bottom)
        compose.onNode(hasText("Welcome to\nKudos") and isHeading()).assertExists()
    }

    /** SHELL-7: the sync setup's rows are iOS's sentence case, and Connecting is announced. */
    @Test
    fun syncSetupShowsSentenceCaseRowsAndAnnouncesConnecting() {
        val connecting = mutableStateOf(false)
        var chosen = 0
        var notNow = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Dark) {
                SyncFolderOnboardingContent(
                    dontRemindAgain = false,
                    onDontRemindAgainChange = {},
                    isConnecting = connecting.value,
                    connectionError = if (connecting.value) null else "The folder could not be read.",
                    onChooseFolder = { chosen++ },
                    onNotNow = { notNow++ }
                )
            }
        }
        listOf("Choose a Folder", "Works Fully Offline", "Changes May Take Time", "Using More Than One Device?")
            .forEach { compose.onNodeWithText(it, useUnmergedTree = true).assertDoesNotExist() }
        listOf("Choose a folder", "Works fully offline", "Changes take a moment", "More than one device?")
            .forEach { compose.onNodeWithText(it, useUnmergedTree = true).performScrollTo().assertIsDisplayed() }
        compose.onNode(hasText("Protect Your Library") and isHeading()).assertExists()
        compose.onNodeWithText("Couldn't Connect", useUnmergedTree = true).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Choose Sync Folder").performClick()
        assertEquals(1, chosen)
        compose.runOnIdle { connecting.value = true }
        compose.onNodeWithContentDescription("Connecting sync folder", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Choose Sync Folder").assertDoesNotExist()
        compose.onNodeWithText("Not Now").assertIsNotEnabled().performClick()
        compose.onNodeWithText("Don't remind me again").assertIsNotEnabled()
        assertEquals(0, notNow)
        compose.onNodeWithText("Couldn't Connect", useUnmergedTree = true).assertDoesNotExist()
    }

    private fun assertNoWebView(view: View) {
        assertFalse("Demo must never create a WebView", view is WebView)
        if (view is ViewGroup) (0 until view.childCount).forEach { assertNoWebView(view.getChildAt(it)) }
    }

    private fun assertReadable(text: String) {
        val node = compose.onNodeWithText(text, useUnmergedTree = true)
        // What's New's title and Done sit in a fixed header above its scrolling notes (as iOS's
        // sheet), so only text inside a scrolling area is scrolled to.
        runCatching { node.performScrollTo() }
        node.assertIsDisplayed()
        val layouts = mutableListOf<TextLayoutResult>()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { assertTrue(it(layouts)) }
        val result = layouts.single()
        assertFalse("$text is clipped in height", result.didOverflowHeight)
        assertFalse("$text exceeds its line limit", result.multiParagraph.didExceedMaxLines)
        (0 until result.lineCount).forEach { assertFalse(result.isLineEllipsized(it)) }
    }
}
