package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Out-of-vocabulary pronunciation for one word, after every lexicon tier and recovery missed.
 *
 * iOS hands these words to FluidAudio's BART G2P Core ML model. Android's engine package
 * implements this with `cisco-ai/mini-bart-g2p` on ONNX Runtime, whose ARPABET output goes
 * through [ArpabetToMisaki].
 *
 * [word] is the normalised spelling: lower-cased, with everything but letters, digits and the
 * ASCII apostrophe removed (iOS `normalizeKey`). Return Misaki phonemes, or `null` (or an empty
 * string) to skip the word, as iOS does when its G2P returns nil. A thrown exception aborts the
 * whole `phonemize` call, as a thrown error does on iOS.
 *
 * Called on whichever thread calls `phonemize`; implementations must be safe for that.
 */
fun interface KokoroG2PFallback {
    fun phonemes(word: String): String?
}
