package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.TTSVoice

/**
 * The 28 English Kokoro v1.0 voices, as iOS's Core ML pack carries them
 * (`Scripts/pack-kokoro-ane-github-release.sh`) and lists them (`KokoroVoiceCatalog`): sorted by
 * identifier, so American before British and female before male, each named by the part after
 * the underscore with its first letter capitalised ("af_heart" is "Heart").
 */
object KokoroV1Voices {
    /** iOS `KokoroVoiceCatalog.defaultIdentifier`. */
    const val DEFAULT = "af_heart"

    val identifiers: List<String> = listOf(
        "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole",
        "af_nova", "af_river", "af_sarah", "af_sky", "am_adam", "am_echo", "am_eric", "am_fenrir",
        "am_liam", "am_michael", "am_onyx", "am_puck", "am_santa", "bf_alice", "bf_emma",
        "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george", "bm_lewis"
    )

    /**
     * iOS `KokoroVoiceCatalog.voice(forIdentifier:)`: a two-letter prefix whose first letter is
     * `a` (American) or `b` (British) and second `f` or `m`, then a name. Null otherwise.
     */
    fun voice(identifier: String): TTSVoice? {
        val parts = identifier.split('_', limit = 2)
        if (parts.size != 2 || parts[0].length != 2 || parts[1].isEmpty()) return null
        if (parts[0][0] !in "ab" || parts[0][1] !in "fm") return null
        return TTSVoice(identifier, parts[1].replaceFirstChar { it.uppercaseChar() })
    }

    /** iOS `installedVoices`: the pack's voices, sorted, unknown names left out. */
    fun installed(identifiers: Collection<String>): List<TTSVoice> = identifiers.sorted().mapNotNull(::voice)

    /** iOS `defaultIdentifier(among:)`: af_heart when the pack has it, else the first voice. */
    fun defaultIdentifier(among: List<TTSVoice>): String =
        if (among.any { it.id == DEFAULT }) DEFAULT else among.firstOrNull()?.id ?: DEFAULT

    /**
     * The sherpa-onnx v0.19 pack's speaker order (`scripts/kokoro/v0.19/generate_voices_bin.py`,
     * `id2speaker`): Android stored the *index* of the chosen speaker as `readerSpeechVoiceID`.
     */
    val sherpaV019Speakers: List<String> = listOf(
        "af", "af_bella", "af_nicole", "af_sarah", "af_sky", "am_adam", "am_michael",
        "bf_emma", "bf_isabella", "bm_george", "bm_lewis"
    )

    /**
     * The v1.0 voice for a stored identifier (READ-15): an index "0"–"10" becomes its speaker's
     * name, which v1.0 has for ten of the eleven; the blended `af` (index 0) has none and becomes
     * af_heart, iOS's default. A v1.0 name stays. Anything else (blank, an unknown index or name)
     * is null: no stored choice, so the default voice reads.
     */
    fun migrate(stored: String?): String? {
        val value = stored?.trim().orEmpty()
        if (value.isEmpty()) return null
        if (value in identifiers) return value
        val index = value.toIntOrNull() ?: return null
        val speaker = sherpaV019Speakers.getOrNull(index) ?: return null
        return if (speaker in identifiers) speaker else DEFAULT
    }
}
