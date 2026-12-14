package io.github.cidy02.kudos.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-6: the recents thumbnail is off while any reveal is active, and stays off through the
 * background until Kudos is started again (iOS `MatureContentSnapshotCover`, which installs the
 * cover on deactivate/background and removes it only on didActivate).
 */
class MatureContentSnapshotCoverTest {
    private val calls = mutableListOf<Boolean>()
    private val cover = MatureContentSnapshotCover { calls += it }

    @Test
    fun nothingRevealedNeverTouchesTheWindow() {
        cover.onStarted()
        cover.onRevealsChanged(false)
        cover.onStopped()
        cover.onStarted()
        assertTrue(calls.isEmpty())
        assertFalse(cover.isCovered)
    }

    @Test
    fun aRevealCoversAtOnceAndReHidingOnScreenUncovers() {
        cover.onStarted()
        cover.onRevealsChanged(true)
        assertTrue(cover.isCovered)
        cover.onRevealsChanged(true)
        cover.onRevealsChanged(false)
        assertFalse(cover.isCovered)
        assertEquals(listOf(true, false), calls)
    }

    /** The background clears the reveals while the Activity is stopping; the cover must hold. */
    @Test
    fun revealsClearedInTheBackgroundKeepTheCoverUntilStartedAgain() {
        cover.onStarted()
        cover.onRevealsChanged(true)
        cover.onStopped()
        cover.onRevealsChanged(false) // PrivacyGate.handleScenePhase(Background)
        assertTrue(cover.isCovered)
        assertEquals(listOf(true), calls)

        cover.onStarted()
        assertFalse(cover.isCovered)
        assertEquals(listOf(true, false), calls)
    }

    /** A configuration-change recreate keeps reveals; the new Activity covers from creation. */
    @Test
    fun aRevealActiveBeforeTheFirstStartCovers() {
        cover.onRevealsChanged(true)
        assertTrue(cover.isCovered)
        cover.onStarted()
        assertTrue(cover.isCovered)
        assertEquals(listOf(true), calls)
    }

    @Test
    fun aRevealStillActiveOnReturnStaysCovered() {
        cover.onStarted()
        cover.onRevealsChanged(true)
        cover.onStopped()
        cover.onStarted()
        assertTrue(cover.isCovered)
        assertEquals(listOf(true), calls)
    }
}
