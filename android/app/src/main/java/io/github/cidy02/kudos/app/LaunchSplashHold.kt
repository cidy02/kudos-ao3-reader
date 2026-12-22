package io.github.cidy02.kudos.app

/**
 * How long the launch screen stays up (SHELL-10). Until KudosApp knows which first page to show (the
 * saved AO3 session read and the first-run state loaded), it composes an empty box, and the window
 * behind it would show between the launch screen and the first page: a light flash at a dark-mode
 * cold start. iOS keeps its launch screen until the first frame, and that frame is already a page.
 *
 * So the launch screen stays until [release], or for at most [limitMillis] after it was installed,
 * however the first page's gate behaves. KudosApp's own wait for the session is two seconds.
 * Read and written on the main thread (the pre-draw listener and a composition side effect).
 */
class LaunchSplashHold(
    private val installedAtMillis: Long,
    private val limitMillis: Long = DEFAULT_LIMIT_MILLIS
) {
    private var released = false

    fun release() {
        released = true
    }

    fun keepsSplash(nowMillis: Long): Boolean = !released && nowMillis - installedAtMillis < limitMillis

    companion object {
        const val DEFAULT_LIMIT_MILLIS = 2_500L
    }
}
