package io.github.cidy02.kudos

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.mutableStateOf
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import io.github.cidy02.kudos.app.DemoLibrary
import io.github.cidy02.kudos.app.KudosApp
import io.github.cidy02.kudos.app.LaunchSplashHold
import io.github.cidy02.kudos.app.MatureContentSnapshotCover
import io.github.cidy02.kudos.network.ao3.DemoNetwork
import io.github.cidy02.kudos.ui.subject.DebugRoutes
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.app.toAppTheme
import io.github.cidy02.kudos.works.ExternalFileImport
import kotlinx.coroutines.launch
import java.util.Locale

// FragmentActivity (not bare ComponentActivity) so Readium's Fragment-based EPUB
// navigator can be hosted via supportFragmentManager (see ReadiumNavigatorHost).
class MainActivity : FragmentActivity() {
    private val debugRoute = mutableStateOf<String?>(null)
    private val debugRouteRequest = mutableStateOf(0)

    // iOS MatureContentSnapshotCover: no recents thumbnail while a mature work is revealed.
    private val snapshotCover = MatureContentSnapshotCover(::setRecentsThumbnailCovered)

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before super, and before the startup metadata refresh can leave the device.
        if (BuildConfig.DEBUG && DemoNetwork.isRequested(intent)) {
            DemoNetwork.activate(
                applicationContext.assets,
                signedIn = isShotIntent(intent) || intent?.getBooleanExtra(DemoNetwork.SIGNED_IN_EXTRA, false) == true
            )
        } else {
            DemoNetwork.markNotDemo()
        }
        io.github.cidy02.kudos.reader.readium.ReaderFragmentRestore.before(this)
        // SHELL-10: the launch screen (Theme.Kudos.Starting), then Theme.Kudos, before super.onCreate.
        // It stays until KudosApp has a first page to draw (LaunchSplashHold).
        val splashHold = LaunchSplashHold(SystemClock.uptimeMillis())
        installSplashScreen().setKeepOnScreenCondition { splashHold.keepsSplash(SystemClock.uptimeMillis()) }
        super.onCreate(savedInstanceState)
        io.github.cidy02.kudos.reader.readium.ReaderFragmentRestore.after(this, savedInstanceState)
        enableEdgeToEdge()
        // A restored window must start outside immersion until a resumed reader takes ownership.
        androidx.core.view.WindowCompat.getInsetsController(window, window.decorView)
            .show(androidx.core.view.WindowInsetsCompat.Type.systemBars())
        // "Open with Kudos" / "Share to Kudos" — the manifest advertises these
        // mime types, so something has to actually read the incoming Intent.
        // Once: a restart hands the same Intent back, and the file was offered a second time.
        // Nor from Recents, which hands back the intent that first opened the task (SHELL-13).
        if (ExternalFileImport.offersLaunchIntent(intent, restoring = savedInstanceState != null)) {
            ExternalFileImport.offer(this, intent)
        }
        DemoNetwork.applyCachedPagesExtra(intent)
        publishDebugRoute(intent)
        val container = (application as KudosApplication).container
        lifecycleScope.launch {
            container.privacyGate.state.collect { snapshotCover.onRevealsChanged(it.hasActiveReveals) }
        }

        var sessionTheme: KudosThemeMode? = null
        var skipOnboarding = false

        if (BuildConfig.DEBUG) {
            val isDemoRequested = DemoNetwork.isRequested(intent)

            val themeExtra = intent?.getStringExtra("kudosTheme")
            sessionTheme = when (themeExtra?.lowercase(Locale.ROOT)) {
                "dark" -> KudosThemeMode.Dark
                "light" -> KudosThemeMode.Light
                "sepia" -> KudosThemeMode.Sepia
                "oled" -> KudosThemeMode.Oled
                else -> null
            }
            // The screenshot pairs set a theme per launch. Saving it as well lets the screens that
            // read the stored theme follow it (the reader with Match on, Settings' Appearance row),
            // as `-appTheme` does on iOS (A71: the reader stayed Light in every column).
            sessionTheme?.let { mode ->
                (application as KudosApplication).launchIo {
                    container.settingsRepository.updateAppTheme(mode.toAppTheme())
                }
            }

            val onboardingExtra = intent?.getBooleanExtra("hasCompletedOnboarding", false) == true ||
                intent?.getStringExtra("hasCompletedOnboarding").equals("true", ignoreCase = true) ||
                intent?.getStringExtra("hasCompletedOnboarding").equals("YES", ignoreCase = true)

            val syncOnboardingExtra = intent?.getBooleanExtra("hasPermanentlyDismissedSyncFolderOnboarding", false) == true ||
                intent?.getStringExtra("hasPermanentlyDismissedSyncFolderOnboarding").equals("true", ignoreCase = true) ||
                intent?.getStringExtra("hasPermanentlyDismissedSyncFolderOnboarding").equals("YES", ignoreCase = true)

            if (isDemoRequested || onboardingExtra || syncOnboardingExtra) {
                skipOnboarding = true
            }

            if (isDemoRequested || onboardingExtra || syncOnboardingExtra) {
                (application as KudosApplication).launchIo {
                    if (isDemoRequested) {
                        DemoLibrary.seed(container, applicationContext)
                    }
                    if (isDemoRequested || onboardingExtra) {
                        container.settingsRepository.setHasCompletedOnboarding(true)
                    }
                    if (isDemoRequested || syncOnboardingExtra) {
                        container.settingsRepository.setHasPermanentlyDismissedSyncFolderOnboarding(true)
                    }
                }
            }
        }

        setContent {
            KudosApp(
                container = container,
                sessionTheme = sessionTheme,
                skipOnboarding = skipOnboarding,
                debugRoute = debugRoute.value,
                debugRouteRequest = debugRouteRequest.value,
                onFirstPageReady = splashHold::release
            )
        }
    }

    override fun onStart() {
        super.onStart()
        snapshotCover.onStarted()
    }

    override fun onStop() {
        // First: super.onStop() reports the background that clears the reveals
        // (KudosApplication), and the cover must stay up through that.
        snapshotCover.onStopped()
        super.onStop()
    }

    private fun setRecentsThumbnailCovered(covered: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!covered)
        } else if (covered) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    // Only when this instance is reused (a sender that sets FLAG_ACTIVITY_SINGLE_TOP or
    // CLEAR_TOP while it is on top). With the standard launch mode, "Open with" from another app
    // usually starts a new MainActivity in that app's task, which offers the file in onCreate;
    // the queue is process-wide (ExternalFileImport), so whichever instance is on screen and
    // free takes it, and each instance runs its own pass.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        ExternalFileImport.offer(this, intent)
        DemoNetwork.applyCachedPagesExtra(intent)
        publishDebugRoute(intent)
        if (BuildConfig.DEBUG) {
            val isDemoRequested = DemoNetwork.isRequested(intent)
            val hasThemeExtra = intent.hasExtra("kudosTheme")
            if (isDemoRequested) {
                DemoNetwork.activate(applicationContext.assets, signedIn = isShotIntent(intent))
                val container = (application as KudosApplication).container
                (application as KudosApplication).launchIo {
                    DemoLibrary.seed(container, applicationContext)
                    container.settingsRepository.setHasCompletedOnboarding(true)
                    container.settingsRepository.setHasPermanentlyDismissedSyncFolderOnboarding(true)
                }
            }
            if (hasThemeExtra) {
                recreate()
            }
        }
    }

    private fun isShotIntent(intent: Intent?): Boolean = BuildConfig.DEBUG &&
        intent?.getStringExtra(DebugRoutes.EXTRA)?.startsWith("shot:") == true

    private fun publishDebugRoute(intent: Intent?) {
        // A second request for the same preview should reopen it after dismissal.
        if (BuildConfig.DEBUG) {
            io.github.cidy02.kudos.app.DebugShotRequests.clear()
            debugRouteRequest.value++
        }
        debugRoute.value = if (BuildConfig.DEBUG) intent?.getStringExtra(DebugRoutes.EXTRA) else null
    }
}
