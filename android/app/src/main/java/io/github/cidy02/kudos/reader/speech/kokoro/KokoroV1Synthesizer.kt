package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Kokoro v1.0 from reader text to PCM, with no audio output and no Android types, so all of it
 * runs in unit tests against a fake [KokoroInference] and a fake [KokoroPhonemizer].
 *
 * iOS: `CoreMLKokoroTTSService.prepareClip` and FluidAudio `KokoroAneManager.runChain`: phonemes
 * (split as [KokoroUtteranceSplitter] says), then `[0, ids…, 0]`, then the voice's style row
 * chosen by token count, then one inference per piece at the live speed.
 *
 * Not ported: iOS's `KokoroPauseAssembler` (edge-silence trimming and per-boundary pauses) and its
 * utterance packer; Android reads the reader's [io.github.cidy02.kudos.reader.speech.TextChunker]
 * stretches as the sherpa engine did.
 */
class KokoroV1Synthesizer(
    private val vocab: KokoroVocab,
    private val phonemizer: KokoroPhonemizer,
    private val inference: KokoroInference,
    splitThreshold: Int = KokoroUtteranceSplitter.SPLIT_THRESHOLD
) : AutoCloseable {
    private val splitter = KokoroUtteranceSplitter(phonemizer, splitThreshold)

    /** The pieces one stretch of text is read as, in order. */
    fun pieces(text: String): List<KokoroUtteranceSplitter.Piece> = splitter.split(text)

    /** Model input for one piece: padded ids and the style row its token count selects. */
    data class Input(val paddedTokens: LongArray, val style: FloatArray) {
        val tokenCount: Int get() = paddedTokens.size - 2
        override fun equals(other: Any?) = other is Input &&
            paddedTokens.contentEquals(other.paddedTokens) && style.contentEquals(other.style)
        override fun hashCode() = 31 * paddedTokens.contentHashCode() + style.contentHashCode()
    }

    /** Null when none of the piece's symbols are in the vocabulary: nothing to say. */
    fun input(piece: KokoroUtteranceSplitter.Piece, voice: KokoroVoiceStyle): Input? {
        var tokens = vocab.tokenize(piece.phonemes)
        if (tokens.isEmpty()) return null
        // The splitter keeps symbols within the limit and tokens never outnumber symbols; this
        // only guards a vocabulary that maps one symbol to several ids, which none does.
        if (tokens.size > KokoroUtteranceSplitter.MODEL_LIMIT) tokens = tokens.copyOf(KokoroUtteranceSplitter.MODEL_LIMIT)
        return Input(vocab.encode(tokens), voice.row(tokens.size))
    }

    fun synthesize(piece: KokoroUtteranceSplitter.Piece, voice: KokoroVoiceStyle, speed: Float): FloatArray {
        val input = input(piece, voice) ?: return FloatArray(0)
        return inference.run(input.paddedTokens, input.style, clampSpeed(speed))
    }

    override fun close() = inference.close()

    companion object {
        /** iOS `CoreMLKokoroTTSService.setRate`: 0.5–2.0, also kokoro-onnx's accepted range. */
        fun clampSpeed(speed: Float): Float = if (speed.isFinite()) speed.coerceIn(0.5f, 2.0f) else 1.0f
    }
}
