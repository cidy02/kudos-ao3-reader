package io.github.cidy02.kudos.writing.rich

import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import java.io.File
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private class FakePrewarmHost(backgroundColor: Int) : RichEditorPrewarmableHost {
    override var hasStartedLoading = false
        private set
    var startLoadCount = 0
        private set
    val appliedColors = mutableListOf(backgroundColor)
    var teardownCount = 0
        private set

    override fun startLoadingIfNeeded() {
        if (hasStartedLoading) return
        hasStartedLoading = true
        startLoadCount += 1
    }

    override fun applyNativeBackgroundColor(color: Int) { appliedColors += color }
    override fun teardown() { teardownCount += 1 }
}

/** Mirrors iOS `KudosTests/RichEditorPrewarmAndMirrorTests.swift` (`RichEditorPrewarmPoolTests`). */
class RichEditorPrewarmPoolTests {
    private val white = 0xFFFFFFFF.toInt()
    private val black = 0xFF000000.toInt()

    // iOS: prewarmPoolPreparesSingleHiddenHostReusesOnOpenAndDropsOnMemoryWarning
    @Test fun prewarmPoolPreparesSingleHiddenHostReusesOnOpenAndDropsOnMemoryWarning() {
        var now = 0L
        val created = mutableListOf<FakePrewarmHost>()
        val pool = RichEditorPrewarmPool(clock = { now }) { color -> FakePrewarmHost(color).also { created += it } }

        // Flag off: never allocates a hidden WebView.
        pool.prewarmIfNeeded(white, isFeatureEnabled = false)
        assertTrue(created.isEmpty())
        assertFalse(pool.hasWarmHost)

        // A Writing screen appears with the flag on: one host, loading.
        pool.prewarmIfNeeded(white, isFeatureEnabled = true)
        assertEquals(1, created.size)
        assertTrue(pool.hasWarmHost)
        assertTrue(created[0].hasStartedLoading)
        assertEquals(1, created[0].startLoadCount)

        // Repeated appearances reuse the warm slot, updating the colour only.
        pool.prewarmIfNeeded(black, isFeatureEnabled = true)
        assertEquals(1, created.size)
        assertEquals(black, created[0].appliedColors.last())

        // Opening the editor claims the warm host with no extra load.
        val claimed = pool.takeOrCreateHost(white)
        assertSame(created[0], claimed)
        assertEquals(1, pool.reuseCount)
        assertFalse(pool.hasWarmHost)
        assertEquals(1, created[0].startLoadCount)

        // Re-warming fills a fresh slot; W4 tears it down and starts the 60 s cooldown.
        pool.prewarmIfNeeded(white, isFeatureEnabled = true)
        assertEquals(2, created.size)
        assertTrue(pool.hasWarmHost)
        pool.handleMemoryWarning()
        assertFalse(pool.hasWarmHost)
        assertEquals(1, created[1].teardownCount)
        assertEquals(1, pool.memoryWarningDropCount)
        assertTrue(pool.isWithinMemoryWarningCooldown)

        // Still blocked at 59 s; allowed again at 60 s.
        now += 59_000
        pool.prewarmIfNeeded(white, isFeatureEnabled = true)
        assertEquals(2, created.size)
        now += 1_000
        assertFalse(pool.isWithinMemoryWarningCooldown)
        pool.prewarmIfNeeded(white, isFeatureEnabled = true)
        assertEquals(3, created.size)
    }

    /** Android: turning the flag off drops the warm host at once. */
    @Test fun turningTheFlagOffDropsTheWarmHost() {
        val created = mutableListOf<FakePrewarmHost>()
        val pool = RichEditorPrewarmPool(clock = { 0L }) { color -> FakePrewarmHost(color).also { created += it } }
        pool.prewarmIfNeeded(white, isFeatureEnabled = true)
        pool.prewarmIfNeeded(white, isFeatureEnabled = false)
        assertFalse(pool.hasWarmHost)
        assertEquals(1, created.single().teardownCount)
        // A claim with nothing warm builds a new host.
        pool.takeOrCreateHost(white)
        assertEquals(2, created.size)
        assertEquals(0, pool.reuseCount)
    }
}

/** iOS `RichEditorFeatureFlag.isEnabled(in:)`: off by default, device-local, untouched by a backup restore. */
class RichEditorFeatureFlagStorageTests {
    @get:Rule val tmp: TemporaryFolder = TemporaryFolder.builder().assureDeletion().build()

    @Test fun theFlagIsOffByDefaultPersistsAndSurvivesARestore() = runTest {
        val repository = SettingsRepository(PreferenceDataStoreFactory.create(produceFile = { File(tmp.root, "f.preferences_pb") }))
        assertFalse(repository.experimentalRichTextEditorEnabled.first())
        repository.setExperimentalRichTextEditorEnabled(true)
        assertTrue(repository.experimentalRichTextEditorEnabled.first())
        repository.replaceAll(KudosSettings())
        assertTrue(repository.experimentalRichTextEditorEnabled.first())
        repository.setExperimentalRichTextEditorEnabled(false)
        assertFalse(repository.experimentalRichTextEditorEnabled.first())
    }
}
