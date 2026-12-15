package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Text to Misaki phonemes for Kokoro v1.0, the role FluidAudio's `KokoroAneEnglishPhonemizer` has
 * on iOS. The engine owns only this seam: the English frontend (`KokoroEnglishPhonemizer`, with
 * its `KokoroG2PFallback` for words outside the lexicon) is built in package KOKORO-G2P and
 * joined here by [KokoroV1EnglishFrontend] (KOKORO-JOIN), which [KokoroV1Frontend] builds.
 *
 * The output is a phoneme string whose characters are Kokoro vocabulary symbols; anything else
 * is dropped when it is tokenised, as Kokoro's own Python reference and FluidAudio do. An empty
 * string means "nothing to say", and the piece is skipped.
 */
fun interface KokoroPhonemizer {
    fun phonemize(text: String): String

    /**
     * The pronunciation corrections to speak with from now on. The engine sets them once before
     * each reading, off the main thread, as iOS `CoreMLKokoroTTSService` calls
     * `setEnglishCustomLexicon` at each playback start. A frontend without corrections ignores them.
     */
    fun useCorrections(corrections: KokoroCustomLexicon.Resolved) = Unit

    /**
     * Blocks until [phonemize] can answer, for a frontend that loads its data in the background
     * (the Misaki lexicon). The engine calls it off the main thread before a reading, where it can
     * be interrupted. Throws when the frontend can never be ready, and the engine then reports
     * itself unavailable.
     */
    fun awaitReady() = Unit
}
