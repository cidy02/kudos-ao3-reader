package io.github.cidy02.kudos.reader.speech

import android.app.Application
import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.WorkManager
import io.github.cidy02.kudos.reader.ReaderSpeechSource
import io.github.cidy02.kudos.reader.ReaderSpeechUnit
import java.util.Locale
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.withContext
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowTextToSpeech
import org.readium.r2.shared.publication.Locator

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@OptIn(ExperimentalCoroutinesApi::class)
class ReaderSpeechControllerTest {
    private lateinit var context: Context

    @Before fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        try {
            WorkManager.getInstance(context)
        } catch (_: IllegalStateException) {
            WorkManager.initialize(context, Configuration.Builder().build())
        }
    }

    @After fun tearDown() {
        ShadowTextToSpeech.reset()
        Dispatchers.resetMain()
    }

    @Test fun enginePreparationRunsOffMain() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        try {
            controller.startReading(listOf("Freshly downloaded pack."))
            val call = engine.calls.receive()
            assertSame(Dispatchers.Default, call.dispatcher)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun playerAndMediaSessionDispatchTheSameChapterActions() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val controller = ReaderSpeechController(context, tts = Engine())
        val calls = mutableListOf<String>()
        try {
            controller.onSkipNext = { calls += "next chapter" }
            controller.onSkipPrevious = { calls += "previous chapter" }
            controller.skipForward()
            controller.skipBackward()
            val session = org.robolectric.util.ReflectionHelpers.getField<android.media.session.MediaSession>(
                controller, "mediaSession"
            )
            val handler = org.robolectric.util.ReflectionHelpers.getField<Any>(session, "mCallback")
            val remote = org.robolectric.util.ReflectionHelpers.getField<android.media.session.MediaSession.Callback>(
                handler, "mCallback"
            )
            remote.onSkipToNext()
            remote.onSkipToPrevious()
            assertEquals(listOf("next chapter", "previous chapter", "next chapter", "previous chapter"), calls)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun chapterTapDuringAPullReplacesTheOldSourceAndCannotSpeakItsLateParagraph() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        val pulling = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val ioPool = java.util.concurrent.Executors.newSingleThreadExecutor()
        val io = ioPool.asCoroutineDispatcher()
        val source = ReaderSpeechSource {
            withContext(io) {
                pulling.complete(Unit)
                release.await()
                ReaderSpeechUnit("Late paragraph from the old chapter.")
            }
        }
        try {
            controller.onSkipNext = {
                controller.beginSeeking()
                controller.endSeeking(ReaderSpeechSource { ReaderSpeechUnit("New chapter start.") })
            }
            controller.startReading(source)
            runCurrent()
            pulling.await()
            controller.skipForward()
            assertEquals("New chapter start.", engine.calls.receive().text)
            release.complete(Unit)
            runCurrent()
            assertTrue(engine.calls.tryReceive().isFailure)
        } finally {
            release.complete(Unit)
            controller.shutdownAndJoin()
            ioPool.shutdown()
            ioPool.awaitTermination(5, java.util.concurrent.TimeUnit.SECONDS)
            advanceUntilIdle()
        }
    }

    @Test fun lateOldChapterPullCannotClearTheNewPullsPauseGuard() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        val oldRelease = CompletableDeferred<Unit>()
        val newRelease = CompletableDeferred<Unit>()
        try {
            controller.startReading(ReaderSpeechSource {
                // Models file IO that cannot return to Main immediately on cancellation.
                withContext(kotlinx.coroutines.NonCancellable) { oldRelease.await(); ReaderSpeechUnit("Old chapter.") }
            })
            runCurrent()
            controller.onSkipNext = {
                controller.beginSeeking()
                controller.endSeeking(ReaderSpeechSource { newRelease.await(); ReaderSpeechUnit("New chapter.") })
            }
            controller.skipForward()
            runCurrent()
            oldRelease.complete(Unit)
            runCurrent()
            controller.pause()
            newRelease.complete(Unit)
            runCurrent()
            assertEquals(SpeechStatus.PAUSED, controller.status.value)
            assertTrue(engine.calls.tryReceive().isFailure)
            controller.resume()
            assertEquals("New chapter.", engine.calls.receive().text)
        } finally {
            oldRelease.complete(Unit)
            newRelease.complete(Unit)
            controller.shutdownAndJoin()
            runCurrent()
        }
    }

    @Test fun lateOldChapterEndCannotStopTheNewChapterPull() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        val oldRelease = CompletableDeferred<Unit>()
        val newRelease = CompletableDeferred<Unit>()
        try {
            controller.startReading(ReaderSpeechSource {
                withContext(kotlinx.coroutines.NonCancellable) { oldRelease.await(); null }
            })
            runCurrent()
            controller.onSkipNext = {
                controller.beginSeeking()
                controller.endSeeking(ReaderSpeechSource { newRelease.await(); ReaderSpeechUnit("New chapter.") })
            }
            controller.skipForward()
            runCurrent()
            oldRelease.complete(Unit)
            runCurrent()
            assertEquals(SpeechStatus.PLAYING, controller.status.value)
            assertTrue(engine.calls.tryReceive().isFailure)
            newRelease.complete(Unit)
            assertEquals("New chapter.", engine.calls.receive().text)
            assertEquals(SpeechStatus.PLAYING, controller.status.value)
        } finally {
            oldRelease.complete(Unit)
            newRelease.complete(Unit)
            controller.shutdownAndJoin()
            runCurrent()
        }
    }

    @Test fun chapterTapWhilePausedWaitsForPlayAtTheNewChapter() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        var pulls = 0
        try {
            controller.onSkipPrevious = {
                controller.beginSeeking()
                controller.endSeeking(ReaderSpeechSource { pulls++; ReaderSpeechUnit("Previous chapter start.") })
            }
            controller.startReading(listOf("Current chapter."))
            engine.calls.receive()
            controller.pause()
            controller.skipBackward()
            runCurrent()
            assertEquals(SpeechStatus.PAUSED, controller.status.value)
            assertEquals(0, pulls)
            assertTrue(engine.calls.tryReceive().isFailure)
            controller.resume()
            assertEquals("Previous chapter start.", engine.calls.receive().text)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun holdReleaseReanchorsPlayingSpeechAtTheNewSource() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        try {
            controller.startReading(listOf("Old locator.", "Old queue."))
            assertEquals("Old locator.", engine.calls.receive().text)
            controller.beginSeeking()
            controller.endSeeking(ReaderSpeechSource { ReaderSpeechUnit("New locator.") })
            assertEquals("New locator.", engine.calls.receive().text)
            assertEquals(SpeechStatus.PLAYING, controller.status.value)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun holdReleaseKeepsPausedSpeechPausedUntilPlayAtTheNewSource() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        var pulls = 0
        try {
            controller.startReading(listOf("Old locator.", "Old queue."))
            engine.calls.receive()
            controller.pause()
            controller.beginSeeking()
            controller.endSeeking(ReaderSpeechSource { pulls++; ReaderSpeechUnit("New paused locator.") })
            runCurrent()
            assertEquals(SpeechStatus.PAUSED, controller.status.value)
            assertEquals(0, pulls)
            assertTrue(engine.calls.tryReceive().isFailure)
            controller.resume()
            assertEquals("New paused locator.", engine.calls.receive().text)
            assertEquals(1, pulls)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun controllerStaysResolvingUntilLateTtsResolvesWithVoiceAndWithoutVoice() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        TTSDownloadWorker.modelDirectory(context).deleteRecursively()

        val lateWithVoice = Engine(SpeechStatus.RESOLVING)
        val controllerWithVoice = ReaderSpeechController(context, tts = lateWithVoice)
        val lateWithoutVoice = Engine(SpeechStatus.RESOLVING)
        val controllerWithoutVoice = ReaderSpeechController(context, tts = lateWithoutVoice)
        try {
            assertEquals(SpeechStatus.RESOLVING, controllerWithVoice.status.value)
            assertEquals(SpeechStatus.RESOLVING, controllerWithoutVoice.status.value)
            runCurrent()
            assertEquals(SpeechStatus.RESOLVING, controllerWithVoice.status.value)
            assertEquals(SpeechStatus.RESOLVING, controllerWithoutVoice.status.value)

            controllerWithVoice.startReading(listOf("Too early."))
            controllerWithVoice.stop()
            assertEquals(SpeechStatus.RESOLVING, controllerWithVoice.status.value)
            assertTrue(lateWithVoice.calls.tryReceive().isFailure)

            lateWithVoice.status.value = SpeechStatus.STOPPED
            runCurrent()
            assertEquals(SpeechStatus.STOPPED, controllerWithVoice.status.value)
            controllerWithVoice.startReading(listOf("Ready now."))
            assertEquals("Ready now.", lateWithVoice.calls.receive().text)

            lateWithoutVoice.status.value = SpeechStatus.UNAVAILABLE
            runCurrent()
            assertEquals(SpeechStatus.MODEL_NOT_DOWNLOADED, controllerWithoutVoice.status.value)
            controllerWithoutVoice.stop()
            assertEquals(SpeechStatus.MODEL_NOT_DOWNLOADED, controllerWithoutVoice.status.value)
        } finally {
            controllerWithVoice.shutdownAndJoin()
            controllerWithoutVoice.shutdownAndJoin()
        }
    }

    @Test fun systemTtsServiceStartsResolvingUntilInitFinishesWithOrWithoutVoice() {
        ShadowTextToSpeech.addVoice(
            Voice("local", Locale.getDefault(), Voice.QUALITY_NORMAL, Voice.LATENCY_NORMAL, false, emptySet())
        )
        val withVoice = SystemTTSService(context)
        assertEquals(SpeechStatus.RESOLVING, withVoice.status.value)
        assertFalse(withVoice.ensureReady())
        shadowOf(ShadowTextToSpeech.getLastTextToSpeechInstance()).onInitListener.onInit(TextToSpeech.SUCCESS)
        assertEquals(SpeechStatus.STOPPED, withVoice.status.value)
        assertTrue(withVoice.ensureReady())
        withVoice.shutdown()

        ShadowTextToSpeech.reset()
        ShadowTextToSpeech.addVoice(
            Voice("cloud", Locale.getDefault(), Voice.QUALITY_NORMAL, Voice.LATENCY_NORMAL, true, emptySet())
        )
        val withoutVoice = SystemTTSService(context)
        assertEquals(SpeechStatus.RESOLVING, withoutVoice.status.value)
        assertFalse(withoutVoice.ensureReady())
        shadowOf(ShadowTextToSpeech.getLastTextToSpeechInstance()).onInitListener.onInit(TextToSpeech.SUCCESS)
        assertEquals(SpeechStatus.UNAVAILABLE, withoutVoice.status.value)
        assertFalse(withoutVoice.ensureReady())
        withoutVoice.shutdown()
    }

    // READ-4: page-follow. iOS ReaderSpeechController `handleAudible` is THE commit point:
    // the page moves, the place is saved and the stretch is marked only once audio is heard
    // (REGRESSION_TEST_MATRIX "Reader TTS (iOS)": `resumeLocator` / page-follow / manual
    // chapter haptics commit only once the replacement engine produces playable output;
    // InsightsReadAloudReview4Tests, ReadAloudRacesAndInsightsDigestTests).
    private class Follower {
        val advances = mutableListOf<Locator>()
        val stretches = mutableListOf<Locator>()
        val ranges = mutableListOf<Locator>()
        val saves = mutableListOf<Locator>()
        var ended = 0
        var skipsCommitted = 0

        fun attach(controller: ReaderSpeechController) = controller.attachReader(
            onAdvance = { advances += it },
            onStretch = { stretches += it },
            onSpokenRange = { ranges += it },
            onSessionEnded = { ended++ },
            onSavePosition = { saves += it },
            onChapterSkipCommitted = { skipsCommitted++ }
        )
    }

    private fun place(href: String, quote: String): Locator = Locator.fromJSON(org.json.JSONObject(
        """{"href":"$href","type":"application/xhtml+xml","text":{"highlight":"$quote"}}"""
    ))!!

    private fun units(vararg units: ReaderSpeechUnit): ReaderSpeechSource {
        val iterator = units.iterator()
        return ReaderSpeechSource { if (iterator.hasNext()) iterator.next() else null }
    }

    @Test fun thePageFollowsAndThePlaceIsSavedOnlyOnceTheEngineIsHeard() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine(reportsAudio = false)
        val controller = ReaderSpeechController(context, tts = engine)
        val follower = Follower()
        val first = place("one.xhtml", "First half.")
        val rest = place("one.xhtml", "Second half.")
        val next = place("one.xhtml", "Next paragraph.")
        try {
            follower.attach(controller)
            controller.startReading(units(
                ReaderSpeechUnit("First half.", first),
                ReaderSpeechUnit("Second half.", rest, startsParagraph = false),
                ReaderSpeechUnit("Next paragraph.", next)
            ))
            val opening = engine.calls.receive()
            runCurrent()
            // Queued and handed to the engine, not yet heard: nothing moves or is saved.
            assertTrue(follower.advances.isEmpty())
            assertTrue(follower.saves.isEmpty())
            assertTrue(follower.ranges.isEmpty())
            assertNull(controller.resumeLocator)

            opening.heard()
            runCurrent()
            assertEquals(listOf(first), follower.advances)
            assertEquals(listOf(first), follower.ranges)
            assertEquals(listOf(first), follower.saves)
            assertEquals(first, controller.resumeLocator)

            engine.finish()
            engine.calls.receive().heard()
            runCurrent()
            // The rest of a paragraph is a stretch: the reader decides whether it turns a page.
            assertEquals(listOf(first), follower.advances)
            assertEquals(listOf(rest), follower.stretches)
            assertEquals(listOf(first, rest), follower.ranges)
            assertEquals(listOf(first, rest), follower.saves)

            engine.finish()
            engine.calls.receive().heard()
            runCurrent()
            assertEquals(listOf(first, next), follower.advances)
            assertEquals(next, controller.resumeLocator)

            engine.finish()
            controller.status.first { it == SpeechStatus.STOPPED }
            // The work ended: the mark goes and no place is left to follow.
            assertEquals(1, follower.ended)
            assertNull(controller.resumeLocator)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun audioFromSpeechThatWasCutOffMovesNothingAndASkipIsConfirmedWhenHeard() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine(reportsAudio = false)
        val controller = ReaderSpeechController(context, tts = engine)
        val follower = Follower()
        val old = place("one.xhtml", "Old chapter.")
        val skipped = place("two.xhtml", "New chapter.")
        try {
            follower.attach(controller)
            controller.startReading(units(ReaderSpeechUnit("Old chapter.", old)))
            val late = engine.calls.receive()
            controller.beginSeeking()
            controller.endSeeking(units(ReaderSpeechUnit("New chapter.", skipped)), chapterSkip = true)
            val replacement = engine.calls.receive()
            // The old chapter's engine reports its audio after the skip replaced it.
            late.heard()
            runCurrent()
            assertTrue(follower.advances.isEmpty())
            assertTrue(follower.saves.isEmpty())
            assertEquals(0, follower.skipsCommitted)
            assertEquals(0, follower.ended)

            replacement.heard()
            runCurrent()
            assertEquals(listOf(skipped), follower.advances)
            assertEquals(1, follower.skipsCommitted)
            replacement.heard()
            runCurrent()
            assertEquals(1, follower.skipsCommitted)

            controller.stop()
            assertEquals(1, follower.ended)
            assertNull(controller.resumeLocator)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    @Test fun theSameBoundaryIsSavedOnceAndAReattachedReaderCatchesUp() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val engine = Engine()
        val controller = ReaderSpeechController(context, tts = engine)
        val follower = Follower()
        // A paragraph whose stretches could not be told apart keeps one locator for each.
        val paragraph = place("one.xhtml", "A paragraph.")
        try {
            follower.attach(controller)
            controller.startReading(units(
                ReaderSpeechUnit("A para", paragraph),
                ReaderSpeechUnit("graph.", paragraph, startsParagraph = false)
            ))
            engine.calls.receive()
            engine.finish()
            engine.calls.receive()
            runCurrent()
            assertEquals(listOf(paragraph), follower.saves)
            assertEquals(listOf(paragraph, paragraph), follower.ranges)

            val reopened = Follower()
            reopened.attach(controller)
            assertEquals(listOf(paragraph), reopened.advances)
            assertEquals(listOf(paragraph), reopened.ranges)
            controller.detachReader()
            engine.finish()
            runCurrent()
            assertEquals(0, reopened.ended)
        } finally {
            controller.shutdownAndJoin()
        }
    }

    private suspend fun ReaderSpeechController.shutdownAndJoin() {
        val scope = org.robolectric.util.ReflectionHelpers.getField<CoroutineScope>(this, "scope")
        val job = scope.coroutineContext.job
        shutdown()
        assertTrue("Shutdown must cancel the controller's scope", job.isCancelled)
        // runTest does not own this scope; Default may still be dispatching cancellation to Main.
        job.join()
        assertTrue(job.isCompleted)
    }

    private data class Call(
        val text: String,
        val done: CompletableDeferred<Unit>,
        val dispatcher: ContinuationInterceptor?,
        /** The engine's audio report for this stretch (iOS `onAudible`). */
        val heard: () -> Unit = {}
    )

    /** [reportsAudio] false: the test says when each stretch is heard, with [Call.heard]. */
    private class Engine(
        initialStatus: SpeechStatus = SpeechStatus.STOPPED,
        private val reportsAudio: Boolean = true
    ) : TTSService {
        override val status = MutableStateFlow(initialStatus)
        override val spokenText = MutableStateFlow("")
        override val availableVoices = MutableStateFlow(emptyList<TTSVoice>())
        val calls = Channel<Call>(Channel.UNLIMITED)
        @Volatile private var active: CompletableDeferred<Unit>? = null

        override suspend fun speak(text: String) = speak(text) {}

        override suspend fun speak(text: String, onAudible: () -> Unit) {
            val done = CompletableDeferred<Unit>()
            active = done
            status.value = SpeechStatus.PLAYING
            spokenText.value = text
            if (reportsAudio) onAudible()
            try {
                calls.send(Call(text, done, coroutineContext[ContinuationInterceptor], onAudible))
                done.await()
            } finally {
                if (active === done) status.value = SpeechStatus.STOPPED
            }
        }

        fun finish() { active?.complete(Unit) }
        override fun stop() { finish(); status.value = SpeechStatus.STOPPED }
        override fun pause() { status.value = SpeechStatus.PAUSED }
        override fun resume() { status.value = SpeechStatus.PLAYING }
        override fun setVoice(id: String) = Unit
        override fun setRate(rate: Float) = Unit
        override fun setPitch(pitch: Float) = Unit
    }
}
