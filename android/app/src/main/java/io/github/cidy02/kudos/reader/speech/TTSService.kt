package io.github.cidy02.kudos.reader.speech

import kotlinx.coroutines.flow.StateFlow
import io.github.cidy02.kudos.reader.settings.ReaderPreferences

data class TTSVoice(val id: String, val name: String)

interface TTSService {
    val status: StateFlow<SpeechStatus>
    val spokenText: StateFlow<String>
    val availableVoices: StateFlow<List<TTSVoice>>

    suspend fun speak(text: String)
    /**
     * iOS `TTSService.onAudible`, THE commit point: [onAudible] runs once, when the engine's
     * audio for [text] is first heard (the device's voice started it, Kokoro has samples for
     * its track), never on queueing, and not at all when nothing was heard. Read Aloud moves
     * the page and saves the position only from it. It may run on any thread. An engine that
     * cannot tell reports the stretch as heard when it starts.
     */
    suspend fun speak(text: String, onAudible: () -> Unit) {
        onAudible()
        speak(text)
    }
    fun pause()
    fun resume()
    fun stop()
    fun setVoice(id: String)
    fun setRate(rate: Float)
    fun setPitch(pitch: Float)
    /** Which fandom's and work's pronunciation corrections apply (Kokoro only). */
    fun setPronunciationScope(fandom: String?, workID: String?) {}
    /**
     * Settings › Listening's Engine ([io.github.cidy02.kudos.reader.settings.ReaderTTSEngineKind]
     * raw value, "" for Automatic). Only [AutomaticTTSService] has more than one engine to choose.
     */
    fun setEngine(engine: String) = Unit
    fun ensureReady(): Boolean = status.value != SpeechStatus.UNAVAILABLE && status.value != SpeechStatus.RESOLVING
    fun shutdown() = Unit
}

/** Shared application path for the reader and Settings' sample playback. */
fun TTSService.applySpeechPreferences(preferences: ReaderPreferences) {
    setEngine(preferences.speechEngine)
    setRate(preferences.speechRate)
    setPitch(preferences.speechPitch)
    setVoice(preferences.speechVoiceIdentifier ?: "0")
}
