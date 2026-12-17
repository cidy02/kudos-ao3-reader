package io.github.cidy02.kudos.reader.speech

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.SystemClock
import androidx.work.WorkInfo
import androidx.work.WorkManager
import io.github.cidy02.kudos.reader.ReaderPlaybackClock
import io.github.cidy02.kudos.reader.ReaderSpeechSource
import io.github.cidy02.kudos.reader.ReaderSpeechUnit
import io.github.cidy02.kudos.reader.ReaderTimeEstimate
import io.github.cidy02.kudos.reader.settings.ReaderPreferences
import io.github.cidy02.kudos.reader.speech.kokoro.KokoroEngineSwitch
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.readium.r2.shared.publication.Locator

enum class SpeechStatus {
    RESOLVING,
    UNAVAILABLE,
    STOPPED,
    PLAYING,
    PAUSED,
    MODEL_NOT_DOWNLOADED
}

/**
 * Android Text-to-Speech read-aloud with MediaSession lock-screen / notification
 * transport. Port of Apple `ReaderSpeechController` + `MPRemoteCommandCenter`.
 */
class ReaderSpeechController(
    private val context: Context,
    private val onUtteranceStart: ((String) -> Unit)? = null,
    private val tts: TTSService = AutomaticTTSService(context.applicationContext)
) {
    private val appContext = context.applicationContext
    
    private val scope = CoroutineScope(Dispatchers.Main + Job())

    private fun resolveStatus(ttsStatus: SpeechStatus): SpeechStatus =
        if (ttsStatus == SpeechStatus.UNAVAILABLE && !KokoroEngineSwitch.isPackInstalled(appContext)) {
            SpeechStatus.MODEL_NOT_DOWNLOADED
        } else {
            ttsStatus
        }

    private val _status = MutableStateFlow(resolveStatus(tts.status.value))
    val status: StateFlow<SpeechStatus> = _status.asStateFlow()

    private val seekPreview = MutableStateFlow<String?>(null)
    val spokenText: StateFlow<String> = combine(tts.spokenText, seekPreview) { spoken, preview -> preview ?: spoken }
        .stateIn(scope, SharingStarted.Eagerly, "")

    val availableVoices: StateFlow<List<TTSVoice>> = tts.availableVoices

    private val _downloadProgress = MutableStateFlow<Float?>(null)
    val downloadProgress: StateFlow<Float?> = _downloadProgress.asStateFlow()

    private val _downloadFailure = MutableStateFlow<String?>(null)
    val downloadFailure: StateFlow<String?> = _downloadFailure.asStateFlow()

    private val currentQueue = mutableListOf<ReaderSpeechUnit>()
    private var source: ReaderSpeechSource? = null
    private var pausedAtQueuePosition = false
    private var seekWasPlaying = false
    private var pullingParagraph = false
    private var currentIndex = 0
    private var currentPreferences = ReaderPreferences()
    private var workTitle: String = "Kudos"
    private var currentSpeakJob: Job? = null
    private var totalPositions = 0
    private var currentPosition: Int? = null
    private var playbackState = PlaybackState.STATE_STOPPED
    private val playbackClock = ReaderPlaybackClock()

    /**
     * iOS `resumeLocator`: where the voice was last heard. Set only when an engine reports
     * audio (`onAudible`), never when a paragraph is queued; ⏭/⏮ count from it while playing.
     */
    var resumeLocator: Locator? = null
        private set
    /** Bumped whenever speech is cut off, so a late audio report from it commits nothing. */
    private var playback = 0
    /** A ⏭/⏮ waits for its first audio to confirm it (iOS `onChapterSkipCommitted`). */
    private var chapterSkipPending = false
    private val positionSaves = ReaderSpeechPositionSaveThrottle()
    private var onAdvance: ((Locator) -> Unit)? = null
    private var onStretch: ((Locator) -> Unit)? = null
    private var onSpokenRange: ((Locator) -> Unit)? = null
    private var onSessionEnded: (() -> Unit)? = null
    private var onSavePosition: ((Locator) -> Unit)? = null
    private var onChapterSkipCommitted: (() -> Unit)? = null

    val isSessionActive: Boolean
        get() = _status.value == SpeechStatus.PLAYING || _status.value == SpeechStatus.PAUSED

    private val mediaSession: MediaSession = MediaSession(appContext, "kudos.reader.tts").apply {
        setCallback(object : MediaSession.Callback() {
            override fun onPlay() {
                if (_status.value == SpeechStatus.PAUSED) resume()
            }

            override fun onPause() {
                pause()
            }

            override fun onStop() {
                stop()
            }

            override fun onSkipToNext() {
                skipForward()
            }

            override fun onSkipToPrevious() {
                skipBackward()
            }
        })
        isActive = true
    }

    init {
        scope.launch {
            tts.status.collect { ttsStatus ->
                // No voice at all, neither the device's nor a downloaded one: the reader offers
                // the Kokoro pack. It used to be offered, and reading refused, whenever the pack
                // was missing, however good the device's own voice.
                if (pausedAtQueuePosition ||
                    (ttsStatus == SpeechStatus.STOPPED && currentSpeakJob?.isActive == true)) return@collect
                _status.value = resolveStatus(ttsStatus)
            }
        }
        
        scope.launch {
            WorkManager.getInstance(appContext)
                .getWorkInfosForUniqueWorkFlow(KokoroEngineSwitch.downloadWorkName)
                .collectLatest { infos ->
                    val info = infos.firstOrNull()
                    if (info != null && info.state == WorkInfo.State.RUNNING) {
                        val p = info.progress.getFloat(TTSDownloadWorker.KEY_PROGRESS, -1f)
                        _downloadProgress.value = if (p >= 0f) p else 0f
                        _downloadFailure.value = null
                    } else if (info?.state == WorkInfo.State.ENQUEUED || info?.state == WorkInfo.State.BLOCKED) {
                        _downloadProgress.value = 0f
                        _downloadFailure.value = null
                    } else if (info != null && info.state.isFinished) {
                        _downloadProgress.value = null
                        _downloadFailure.value = if (info.state == WorkInfo.State.FAILED)
                            info.outputData.getString(TTSDownloadWorker.KEY_ERROR) ?: "Could not download the voice pack." else null
                        // Only a player waiting for the pack is ready now; a reading under way
                        // goes on (A49 F3: it was marked stopped while the device spoke).
                        if (KokoroEngineSwitch.isPackInstalled(appContext) &&
                            _status.value == SpeechStatus.MODEL_NOT_DOWNLOADED) {
                            _status.value = SpeechStatus.STOPPED
                        }
                    }
                }
        }
    }

    fun setPronunciationScope(fandom: String?, workID: String?) = tts.setPronunciationScope(fandom, workID)

    fun enqueueDownload() {
        _downloadFailure.value = null
        _downloadProgress.value = 0f
        KokoroEngineSwitch.enqueueDownload(appContext)
    }

    fun cancelDownload() {
        KokoroEngineSwitch.cancelDownload(appContext)
    }

    fun configure(preferences: ReaderPreferences, title: String = workTitle) {
        currentPreferences = preferences
        workTitle = title.ifBlank { "Kudos" }
        tts.applySpeechPreferences(preferences)
        updateMetadata()
        publishPlaybackState(playbackState)
    }

    fun updateReadingPosition(total: Int, position: Int?) {
        totalPositions = total.coerceAtLeast(0)
        currentPosition = position
        playbackClock.reset()
        updateMetadata()
        publishPlaybackState(playbackState)
    }

    private fun timing() = ReaderTimeEstimate.ttsNowPlayingTiming(
        totalPositions = totalPositions,
        remainingPositions = totalPositions - (currentPosition ?: 0).coerceIn(0, totalPositions),
        rate = currentPreferences.speechRate.toDouble()
    )

    fun startReading(paragraphs: List<String>) {
        val iterator = paragraphs.iterator()
        startReading(ReaderSpeechSource { if (iterator.hasNext()) ReaderSpeechUnit(iterator.next()) else null })
    }

    /**
     * iOS `attachReader`: installs the open reader's page-follow callbacks. [onAdvance] moves
     * the page to a paragraph the voice has reached, [onStretch] to a later stretch of the
     * same paragraph, [onSpokenRange] marks the stretch being heard, [onSessionEnded] clears
     * that mark, [onSavePosition] saves the voice's place (once per boundary, as iOS's
     * `ReaderSpeechPositionSaveThrottle`), and [onChapterSkipCommitted] confirms a ⏭/⏮ once
     * its chapter is heard. Every one runs only from an engine's audio report, on the main
     * thread. A session already under way catches the page and its mark up at once.
     */
    fun attachReader(
        onAdvance: (Locator) -> Unit,
        onStretch: (Locator) -> Unit,
        onSpokenRange: (Locator) -> Unit,
        onSessionEnded: () -> Unit,
        onSavePosition: (Locator) -> Unit,
        onChapterSkipCommitted: () -> Unit = {}
    ) {
        this.onAdvance = onAdvance
        this.onStretch = onStretch
        this.onSpokenRange = onSpokenRange
        this.onSessionEnded = onSessionEnded
        this.onSavePosition = onSavePosition
        this.onChapterSkipCommitted = onChapterSkipCommitted
        val locator = resumeLocator
        if (isSessionActive && locator != null) {
            onAdvance(locator)
            onSpokenRange(locator)
        }
    }

    fun detachReader() {
        onAdvance = null
        onStretch = null
        onSpokenRange = null
        onSessionEnded = null
        onSavePosition = null
        onChapterSkipCommitted = null
    }

    fun startReading(paragraphs: ReaderSpeechSource) {
        if (_status.value == SpeechStatus.MODEL_NOT_DOWNLOADED ||
            _status.value == SpeechStatus.RESOLVING ||
            _status.value == SpeechStatus.UNAVAILABLE) return
        // A session already running ends (its mark goes); a fresh start has nothing to end.
        val wasActive = isSessionActive
        halt()
        if (wasActive) endSession() else forgetSession()
        currentQueue.clear()
        source = paragraphs
        currentIndex = 0
        playbackClock.reset()
        updateMetadata()
        speakCurrent()
    }

    // Both the mini-player and MediaSession use the reader's chapter navigation.
    var onSkipNext: () -> Unit = {}
    var onSkipPrevious: () -> Unit = {}

    fun skipForward() = onSkipNext()

    fun skipBackward() = onSkipPrevious()

    fun beginSeeking() {
        seekWasPlaying = _status.value == SpeechStatus.PLAYING
        pausedAtQueuePosition = true
        // The voice being cut off cannot move the page under the reader's hold.
        playback++
        // Let an in-flight paragraph pull finish so seeking cannot drop its text.
        tts.stop()
        seekPreview.value = currentQueue.getOrNull(currentIndex)?.text
        _status.value = SpeechStatus.PAUSED
        publishPlaybackState(PlaybackState.STATE_PAUSED)
    }

    /**
     * Re-anchor to the reader's release locator, preserving a paused session as on iOS. The
     * page is not moved here: the voice moves it once the new place is heard, and a
     * [chapterSkip] is confirmed then (iOS `goToSpineChapterStart`).
     */
    fun endSeeking(paragraphs: ReaderSpeechSource, chapterSkip: Boolean = false) {
        if (!pausedAtQueuePosition) return
        val resumePlaying = seekWasPlaying
        halt()
        currentQueue.clear()
        source = paragraphs
        currentIndex = 0
        chapterSkipPending = chapterSkip
        pausedAtQueuePosition = true
        _status.value = SpeechStatus.PAUSED
        publishPlaybackState(PlaybackState.STATE_PAUSED)
        if (resumePlaying) speakCurrent()
    }

    private suspend fun nextParagraph(): ReaderSpeechUnit? {
        val pullJob = currentSpeakJob
        pullingParagraph = true
        return try {
            source?.next()
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } finally {
            // A cancelled old chapter can finish IO after the new chapter started pulling.
            if (currentSpeakJob === pullJob) pullingParagraph = false
        }
    }

    private fun speakCurrent() {
        currentSpeakJob?.cancel()
        playback++
        tts.stop()
        pausedAtQueuePosition = false
        seekPreview.value = null
        _status.value = SpeechStatus.PLAYING
        // This job's audio reports count only until speech is cut off again.
        val generation = playback
        currentSpeakJob = scope.launch {
            while (true) {
                while (currentIndex >= currentQueue.size) {
                    val next = nextParagraph()
                    // Non-cancellable IO may return after a chapter change; discard its result.
                    ensureActive()
                    if (next == null) {
                        source = null
                        if (pausedAtQueuePosition) return@launch
                        _status.value = SpeechStatus.STOPPED
                        publishPlaybackState(PlaybackState.STATE_STOPPED)
                        endSession()
                        return@launch
                    }
                    currentQueue.add(next)
                    if (pausedAtQueuePosition) return@launch
                }
                if (pausedAtQueuePosition) return@launch
                val unit = currentQueue[currentIndex]
                val utterance = "utt_$currentIndex"
                tts.setRate(currentPreferences.speechRate)
                tts.setPitch(currentPreferences.speechPitch)
                publishPlaybackState(PlaybackState.STATE_PLAYING)
                // Pack checks and a newly downloaded Kokoro model may perform blocking IO.
                // The engine reports its audio from its own thread; it is handled on Main.
                withContext(Dispatchers.Default) {
                    tts.speak(unit.text) { scope.launch { audible(unit, utterance, generation) } }
                }
                if (pausedAtQueuePosition) return@launch
                currentIndex++
            }
        }
    }

    fun pause() {
        if (_status.value == SpeechStatus.PLAYING) {
            if (pullingParagraph) {
                // No engine owns the next paragraph yet; park it before it can start speaking.
                pausedAtQueuePosition = true
                tts.stop()
            } else {
                tts.pause()
            }
            _status.value = SpeechStatus.PAUSED
            publishPlaybackState(PlaybackState.STATE_PAUSED)
        }
    }

    fun resume() {
        if (_status.value == SpeechStatus.PAUSED) {
            if (pausedAtQueuePosition) {
                val seeking = currentSpeakJob
                scope.launch {
                    seeking?.join()
                    if (pausedAtQueuePosition && _status.value == SpeechStatus.PAUSED) speakCurrent()
                }
                return
            }
            tts.resume()
            _status.value = SpeechStatus.PLAYING
            publishPlaybackState(PlaybackState.STATE_PLAYING)
        }
    }

    /**
     * iOS `handleAudible`, THE commit point: the engine's audio for [unit] is heard now. Only
     * here does the voice note reading activity, save its place, move the page and mark the
     * spoken range. A report from speech that has since been cut off commits nothing.
     */
    private fun audible(unit: ReaderSpeechUnit, utterance: String, generation: Int) {
        if (generation != playback) return
        onUtteranceStart?.invoke(utterance)
        unit.locator?.let { locator ->
            resumeLocator = locator
            if (positionSaves.shouldSave(locator.toJSON().toString(), ReaderSpeechPositionSaveThrottle.Event.UTTERANCE_BOUNDARY)) {
                onSavePosition?.invoke(locator)
                positionSaves.didSave(ReaderSpeechPositionSaveThrottle.Event.UTTERANCE_BOUNDARY)
            }
            if (unit.startsParagraph) onAdvance?.invoke(locator) else onStretch?.invoke(locator)
            onSpokenRange?.invoke(locator)
        }
        if (chapterSkipPending) {
            chapterSkipPending = false
            onChapterSkipCommitted?.invoke()
        }
    }

    /** Read Aloud ended: nothing is being heard, so the spoken-range mark goes. */
    private fun endSession() {
        forgetSession()
        onSessionEnded?.invoke()
    }

    private fun forgetSession() {
        resumeLocator = null
        chapterSkipPending = false
        positionSaves.reset()
    }

    fun stop() {
        halt()
        endSession()
    }

    /** Cuts speech off, keeping the session's place for a re-anchor (seek, chapter skip). */
    private fun halt() {
        playback++
        currentSpeakJob?.cancel()
        currentSpeakJob = null
        pullingParagraph = false
        tts.stop()
        source = null
        pausedAtQueuePosition = false
        seekWasPlaying = false
        seekPreview.value = null
        if (_status.value == SpeechStatus.PLAYING || _status.value == SpeechStatus.PAUSED) {
            _status.value = SpeechStatus.STOPPED
        }
        publishPlaybackState(PlaybackState.STATE_STOPPED)
    }

    fun shutdown() {
        playback++
        currentSpeakJob?.cancel()
        detachReader()
        scope.cancel()
        (tts as? AutomaticTTSService)?.shutdown()
        onSkipNext = {}
        onSkipPrevious = {}
        mediaSession.isActive = false
        mediaSession.release()
    }

    private fun updateMetadata() {
        val builder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, workTitle)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, workTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, "Kudos")
        timing()?.let { builder.putLong(MediaMetadata.METADATA_KEY_DURATION, (it.duration * 1000).toLong()) }
        mediaSession.setMetadata(builder.build())
    }

    private fun publishPlaybackState(state: Int) {
        playbackState = state
        val timing = playbackClock.update(timing(), state == PlaybackState.STATE_PLAYING, SystemClock.elapsedRealtime())
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_STOP or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS
        val playback = PlaybackState.Builder()
            .setActions(actions)
            .setState(
                state,
                timing?.let { (it.elapsed * 1000).toLong() } ?: PlaybackState.PLAYBACK_POSITION_UNKNOWN,
                if (state == PlaybackState.STATE_PLAYING) 1f else 0f
            )
            .build()
        mediaSession.setPlaybackState(playback)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            mediaSession.setPlaybackToLocal(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
        }
    }
}
