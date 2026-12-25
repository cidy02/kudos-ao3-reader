package io.github.cidy02.kudos.works

import android.app.Application
import android.net.Uri
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.lifecycle.Lifecycle
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * SHELL-13 fix round 3, review N5: a window's "started" flag follows its activity's lifecycle.
 * Each window here is a real activity whose content is [TrackImportWindow], as in `KudosApp`, and
 * the activity is moved through its lifecycle by Robolectric, so the flag is set the way it is on
 * a phone (no test calls [ExternalFileImport.setStarted] by hand). Round 2 set it from an effect
 * keyed on recomposed lifecycle state, which Compose does not run while the activity is stopped.
 * Android only: iOS scenes have no stopped-but-alive window that holds a file.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class ImportWindowLifecycleTest {
    private val document = Uri.parse("content://com.example.documents/document/1234")
    private val opened = mutableListOf<ActivityController<ComponentActivity>>()

    @Before fun clear() { ExternalFileImport.resetForTest() }

    @After fun tearDown() {
        opened.forEach { controller ->
            runCatching {
                val state = controller.get().lifecycle.currentState
                if (state.isAtLeast(Lifecycle.State.RESUMED)) controller.pause()
                if (state.isAtLeast(Lifecycle.State.STARTED)) controller.stop()
                if (state != Lifecycle.State.DESTROYED) controller.destroy()
            }
        }
        idle()
        ExternalFileImport.resetForTest()
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    /** A `MainActivity`-like window, on screen (resumed and visible). */
    private fun openWindow(window: Any): ActivityController<ComponentActivity> {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).create()
        controller.get().setContent { TrackImportWindow(window) }
        controller.start().postCreate(null).resume().visible()
        idle()
        opened += controller
        return controller
    }

    @Test fun aFileReopenedWhileAStoppedWindowHoldsItIsTakenByTheVisibleWindow() {
        // Another app opens the file in a new task; that window shows its confirmation.
        val gmail = Any()
        val gmailWindow = openWindow(gmail)
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.take(gmail))

        // While that window is on screen, the same file opened again is the confirmation it shows.
        val files = Any()
        openWindow(files)
        ExternalFileImport.offer(listOf(document))
        assertTrue(ExternalFileImport.pending.value.isEmpty())

        // Home: the window is stopped with its confirmation still up.
        gmailWindow.pause().stop()
        idle()
        assertEquals(Lifecycle.State.CREATED, gmailWindow.get().lifecycle.currentState)

        // The file opened again is queued, and the visible window takes and shows it.
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.pending.value)
        assertEquals(listOf(document), ExternalFileImport.take(files))
        ExternalFileImport.release(files)

        // Back on screen, the first window counts as started again: the file is shown there.
        gmailWindow.start().resume()
        idle()
        ExternalFileImport.offer(listOf(document))
        assertTrue(ExternalFileImport.pending.value.isEmpty())
    }

    @Test fun aStoppedWindowTakesNothingAndADestroyedOneLetsGo() {
        val hidden = Any()
        val hiddenWindow = openWindow(hidden)
        hiddenWindow.pause().stop()
        idle()
        ExternalFileImport.offer(listOf(document))
        assertEquals(null, ExternalFileImport.take(hidden))
        assertEquals(listOf(document), ExternalFileImport.pending.value)

        // Started again, it takes the waiting file.
        hiddenWindow.start().resume()
        idle()
        assertEquals(listOf(document), ExternalFileImport.take(hidden))

        // Destroyed with its pass held: the file may be opened again and goes to another window.
        hiddenWindow.pause().stop().destroy()
        idle()
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.pending.value)
        val visible = Any()
        openWindow(visible)
        assertEquals(listOf(document), ExternalFileImport.take(visible))
    }
}
