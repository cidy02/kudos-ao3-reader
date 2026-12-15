package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Text to Misaki phonemes for Kokoro v1.0, the role FluidAudio's `KokoroAneEnglishPhonemizer` has
 * on iOS. The engine owns only this seam: the English frontend (`KokoroEnglishPhonemizer`, with
 * its `KokoroG2PFallback` for words outside the lexicon) is built in package KOKORO-G2P, and a
 * one-line adapter joins the two once both have landed (see KokoroV1Frontend).
 *
 * The output is a phoneme string whose characters are Kokoro vocabulary symbols; anything else
 * is dropped when it is tokenised, as Kokoro's own Python reference and FluidAudio do.
 */
fun interface KokoroPhonemizer {
    fun phonemize(text: String): String
}
