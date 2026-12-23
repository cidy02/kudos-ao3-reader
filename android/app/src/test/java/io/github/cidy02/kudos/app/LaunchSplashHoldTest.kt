package io.github.cidy02.kudos.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-10: the launch screen stays until the first page is ready, never longer than the limit.
 * iOS has no test for its launch screen (a generated one); this covers Android's own hold.
 */
class LaunchSplashHoldTest {
    @Test fun keepsTheLaunchScreenUntilTheFirstPageIsReady() {
        val hold = LaunchSplashHold(installedAtMillis = 1_000, limitMillis = 2_500)
        assertTrue(hold.keepsSplash(1_000))
        assertTrue(hold.keepsSplash(3_499))
        hold.release()
        assertFalse(hold.keepsSplash(1_001))
    }

    @Test fun letsTheLaunchScreenGoAtTheLimitEvenWithoutAFirstPage() {
        val hold = LaunchSplashHold(installedAtMillis = 1_000, limitMillis = 2_500)
        assertFalse(hold.keepsSplash(3_500))
        assertFalse(hold.keepsSplash(60_000))
    }

    @Test fun releaseIsFinalAndRepeatable() {
        val hold = LaunchSplashHold(installedAtMillis = 0)
        hold.release()
        hold.release()
        assertFalse(hold.keepsSplash(0))
    }

    @Test fun defaultLimitOutlastsKudosAppsTwoSecondSessionWait() {
        assertTrue(LaunchSplashHold.DEFAULT_LIMIT_MILLIS > 2_000)
        val hold = LaunchSplashHold(installedAtMillis = 0)
        assertTrue(hold.keepsSplash(2_000))
        assertFalse(hold.keepsSplash(LaunchSplashHold.DEFAULT_LIMIT_MILLIS))
    }
}
