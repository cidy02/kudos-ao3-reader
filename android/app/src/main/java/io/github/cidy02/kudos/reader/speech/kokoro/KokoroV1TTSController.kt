package io.github.cidy02.kudos.reader.speech.kokoro

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Log
import io.github.cidy02.kudos.reader.settings.ReaderSpeechPreferences
import io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore
import io.github.cidy02.kudos.reader.speech.SpeechStatus
import io.github.cidy02.kudos.reader.speech.TTSService
import io.github.cidy02.kudos.reader.speech.TTSVoice
import io.github.cidy02.kudos.reader.speech.TextChunker
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext

/**
 * Kokoro v1.0 on ONNX Runtime, the engine iOS 27 runs through FluidAudio
 * (`CoreMLKokoroTTSService`), behind [KokoroEngineSwitch]. Playback is the sherpa engine's own
 * path ([io.github.cidy02.kudos.reader.speech.KokoroTTSController]): the reader's
 * [TextChunker] stretches, one streaming 24 kHz float [AudioTrack], the same pause, resume and
 * stop rules, and the same status flow, so the reader and Automatic see no difference.
 *
 * What differs is synthesis: [KokoroV1Synthesizer] (phonemes from [KokoroPhonemizer], `[0, ids…, 0]`,
 * the voice's style row by token count) on [KokoroInference]. The frontend is KOKORO-G2P's English
 * phonemizer over the pack's Misaki lexicon ([KokoroV1Frontend]); a pack without it, or whose
 * lexicon will not load, makes the engine unavailable.
 *
 * Pronunciation corrections (READ-8) are read from [KokoroPronunciationStore] before each reading
 * and handed to the frontend ([KokoroPhonemizer.useCorrections]): global, the reader's fandom and
 * the reader's work, as Android's sherpa engine passes them (iOS speaks global only; see
 * docs/android/parity-reviews/KOKORO-JOIN.md).
 */
class KokoroV1TTSController(
    private val context: Context,
    private val frontend: (File, KokoroV1Pack.Manifest) -> KokoroPhonemizer? = KokoroV1Frontend::create,
    private val inferenceFactory: (File) -> KokoroInference = { OrtKokoroInference(it) }
) : TTSService {
    private val pronunciations = KokoroPronunciationStore(context.filesDir)
    private val scope = CoroutineScope(Dispatchers.Default + SupervisorJob())
    private val engineLock = Any()
    @Volatile private var synthesizer: KokoroV1Synthesizer? = null
    @Volatile private var phonemizer: KokoroPhonemizer? = null
    @Volatile private var packDirectory: File? = null
    /** The voice whose table is loaded; one at a time (each is 522 KB). */
    private var loadedVoice: Pair<String, KokoroVoiceStyle>? = null
    @Volatile private var disposed = false
    /** The pack is here but would not open: not tried again for every stretch (A49 F4). */
    @Volatile private var failedToOpen = false
    /** The reader's fandom and work, whose corrections are spoken with the global ones (READ-8). */
    @Volatile var pronunciationScope: Pair<String?, String?> = null to null
        private set

    private val _status = MutableStateFlow(SpeechStatus.UNAVAILABLE)
    override val status: StateFlow<SpeechStatus> = _status.asStateFlow()
    private val _spokenText = MutableStateFlow("")
    override val spokenText: StateFlow<String> = _spokenText.asStateFlow()
    private val _availableVoices = MutableStateFlow<List<TTSVoice>>(emptyList())
    override val availableVoices: StateFlow<List<TTSVoice>> = _availableVoices.asStateFlow()

    private val audioLock = Any()
    private var audioTrack: AudioTrack? = null
    private var synthesisJob: Job? = null
    @Volatile private var currentRate: Float = 1.0f
    @Volatile private var requestedVoice: String? = null

    init {
        initEngine()
    }

    override fun setPronunciationScope(fandom: String?, workID: String?) {
        pronunciationScope = fandom to workID
    }

    // Kudos logs with android.util.Log; Timber comes in only as another library's dependency.
    @android.annotation.SuppressLint("LogNotTimber")
    private fun initEngine(): Unit = synchronized(engineLock) {
        if (synthesizer != null || disposed || failedToOpen) return
        if (!KokoroV1Pack.isInstalled(context)) {
            _status.value = SpeechStatus.UNAVAILABLE
            return
        }
        var inference: KokoroInference? = null
        try {
            val dir = KokoroV1Pack.directory(context)
            val manifest = KokoroV1Pack.Manifest.parse(File(dir, KokoroV1Pack.MANIFEST).readText())
            val phonemizer = frontend(dir, manifest)
            if (phonemizer == null) {
                Log.w(TAG, "The Kokoro v1.0 pack has no English lexicon")
                failedToOpen = true
                _status.value = SpeechStatus.UNAVAILABLE
                return
            }
            val vocab = KokoroVocab.parse(File(dir, manifest.vocab).readText())
            inference = inferenceFactory(File(dir, manifest.model))
            synthesizer = KokoroV1Synthesizer(vocab, phonemizer, inference)
            this.phonemizer = phonemizer
            packDirectory = dir
            _availableVoices.value = KokoroV1Voices.installed(manifest.voices)
            _status.value = SpeechStatus.STOPPED
        } catch (e: Exception) {
            // The kind of failure only: no paths or text in logcat (audit A21).
            Log.e(TAG, "Failed to open Kokoro v1.0: ${e.javaClass.simpleName}")
            runCatching { inference?.close() }
            failedToOpen = true
            _status.value = SpeechStatus.UNAVAILABLE
        }
    }

    override fun ensureReady(): Boolean {
        if (disposed || failedToOpen) return false
        if (synthesizer == null) initEngine()
        return synthesizer != null
    }

    /** Called under [engineLock]. iOS `setVoice`: a voice the pack lacks reads with the default. */
    private fun voiceStyle(): KokoroVoiceStyle {
        val voices = _availableVoices.value
        val wanted = KokoroV1Voices.migrate(requestedVoice)?.takeIf { id -> voices.any { it.id == id } }
            ?: KokoroV1Voices.defaultIdentifier(voices)
        loadedVoice?.takeIf { it.first == wanted }?.let { return it.second }
        val dir = packDirectory ?: throw IllegalStateException("Kokoro v1.0 is not open")
        val style = KokoroVoiceStyle.load(File(dir, KokoroV1Pack.Manifest.voicePath(wanted)))
        loadedVoice = wanted to style
        return style
    }

    @android.annotation.SuppressLint("LogNotTimber")
    override suspend fun speak(text: String) = speak(text) {}

    override suspend fun speak(text: String, onAudible: () -> Unit) {
        if (!ensureReady()) return
        val previous = synthesisJob
        stop()
        previous?.join() // Never run two syntheses together.
        if (disposed || synthesizer == null) return
        val frontend = phonemizer ?: return
        // iOS reads its corrections once per playback (`resolved()` then `setEnglishCustomLexicon`).
        withContext(Dispatchers.IO) { frontend.useCorrections(corrections()) }

        _status.value = SpeechStatus.PLAYING
        synthesisJob = scope.launch {
            // The Misaki lexicon loads in the background on first open; wait for it here, off
            // the main thread and cancellable, rather than inside the engine lock.
            try {
                runInterruptible { frontend.awaitReady() }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                frontendFailed(e)
                return@launch
            }
            val chunks = TextChunker.chunk(text)
            val sampleRate = KokoroInference.SAMPLE_RATE
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(
                    AudioTrack.getMinBufferSize(sampleRate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_FLOAT) * 4
                )
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            synchronized(audioLock) {
                audioTrack = track
                track.play()
            }
            var heard = false
            try {
                for (chunk in chunks) {
                    if (!isActive) break
                    _spokenText.value = chunk
                    try {
                        val pieces = synchronized(engineLock) { synthesizer?.pieces(chunk) }.orEmpty()
                        for (piece in pieces) {
                            if (!isActive) break
                            // Speed is read per piece, so a rate change lands on the next one (iOS).
                            val samples = synchronized(engineLock) {
                                synthesizer?.synthesize(piece, voiceStyle(), currentRate)
                            }
                            if (samples == null || samples.isEmpty() || !isActive) continue
                            // iOS: Kokoro commits when its player has the clip, never when it is queued.
                            if (!heard) { heard = true; onAudible() }
                            track.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING)
                        }
                    } catch (e: Exception) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        if (e is KokoroV1FrontendException) {
                            frontendFailed(e)
                            break
                        }
                        Log.e(TAG, "Error synthesizing chunk: ${e.javaClass.simpleName}")
                    }
                }
            } finally {
                synchronized(audioLock) {
                    track.stop()
                    track.release()
                    if (audioTrack == track) {
                        audioTrack = null
                        if (_status.value == SpeechStatus.PLAYING) _status.value = SpeechStatus.STOPPED
                    }
                }
            }
        }
        synthesisJob?.join()
    }

    /** The corrections for the reader's scope; an unreadable file reads as none. */
    private fun corrections(): KokoroCustomLexicon.Resolved {
        val (fandom, workID) = pronunciationScope
        return KokoroCustomLexicon.resolve(pronunciations, fandom, workID)
    }

    /**
     * The pack's lexicon will not load: unavailable, as a pack that will not open (A49 F4), so
     * Automatic reads the rest with the device's voice instead of skipping silently.
     */
    @android.annotation.SuppressLint("LogNotTimber")
    private fun frontendFailed(e: Exception) {
        Log.e(TAG, "Kokoro v1.0 frontend unavailable: ${(e.cause ?: e).javaClass.simpleName}")
        failedToOpen = true
        _status.value = SpeechStatus.UNAVAILABLE
    }

    override fun pause() {
        if (_status.value == SpeechStatus.PLAYING) {
            synchronized(audioLock) { audioTrack?.pause() }
            _status.value = SpeechStatus.PAUSED
        }
    }

    override fun resume() {
        if (_status.value == SpeechStatus.PAUSED) {
            synchronized(audioLock) { audioTrack?.play() }
            _status.value = SpeechStatus.PLAYING
        }
    }

    override fun stop() {
        synthesisJob?.cancel()
        synchronized(audioLock) {
            audioTrack?.stop()
            // The synthesis job's finally owns release.
            audioTrack = null
        }
        if (_status.value != SpeechStatus.UNAVAILABLE) _status.value = SpeechStatus.STOPPED
        _spokenText.value = ""
    }

    override fun shutdown() {
        if (disposed) return
        disposed = true
        val job = synthesisJob
        stop()
        scope.launch {
            job?.cancelAndJoin()
            try {
                synchronized(engineLock) {
                    synthesizer?.close()
                    synthesizer = null
                    loadedVoice = null
                }
            } finally {
                scope.cancel()
            }
        }
    }

    /** A stored sherpa index ("0"–"10") still finds its v1.0 voice (KokoroV1Voices.migrate). */
    override fun setVoice(id: String) {
        requestedVoice = id
    }

    override fun setRate(rate: Float) {
        currentRate = ReaderSpeechPreferences.clampRate(rate)
    }

    /** No-op, as iOS `CoreMLKokoroTTSService.setPitch`: Kokoro has no pitch input. */
    override fun setPitch(pitch: Float) = Unit

    private companion object {
        const val TAG = "KokoroV1TTS"
    }
}
