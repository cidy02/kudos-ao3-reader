package io.github.cidy02.kudos.app

/**
 * Port of iOS `MatureContentSnapshotCover` (App/MatureContentSnapshotCover.swift): keeps the
 * recents (app switcher) thumbnail from showing a mature work the person revealed.
 *
 * iOS lays an opaque cover over the window when the scene deactivates with reveals active and
 * removes it once the scene is active again. Android cannot draw over the snapshot at the moment
 * it is taken, so the Activity turns the thumbnail off ([setCovered] true) for as long as any
 * reveal is active: `setRecentsScreenshotEnabled(false)` on API 33+, `FLAG_SECURE` below.
 *
 * Like iOS, the cover stays up while Kudos is in the background, even though going to the
 * background clears the reveals ([PrivacyGate.handleScenePhase]): it comes off only when the
 * Activity is started again with nothing revealed, so no later snapshot can catch a frame that
 * still shows revealed content. Re-hiding while Kudos is on screen removes it at once.
 *
 * Not thread-safe: call every method on the main thread.
 */
class MatureContentSnapshotCover(private val setCovered: (Boolean) -> Unit) {
    private var hasActiveReveals = false
    private var started = false

    /** Whether the thumbnail is currently turned off. */
    var isCovered = false
        private set

    fun onRevealsChanged(hasActiveReveals: Boolean) {
        this.hasActiveReveals = hasActiveReveals
        update()
    }

    fun onStarted() {
        started = true
        update()
    }

    /** Call before the Activity's own stop work, so a reveal cleared while stopping keeps the cover. */
    fun onStopped() {
        started = false
    }

    private fun update() {
        val covered = when {
            hasActiveReveals -> true
            started -> false
            else -> isCovered // In the background: iOS removes the cover only on didActivate.
        }
        if (covered == isCovered) return
        isCovered = covered
        setCovered(covered)
    }
}
