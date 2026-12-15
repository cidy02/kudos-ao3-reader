package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * The out-of-vocabulary fallback's runner: one word in, Misaki phonemes out, or null. Its
 * `phonemes(word)` has the shape of KOKORO-G2P's [KokoroG2PFallback]; [KokoroV1G2P] wraps it as
 * the frontend's fallback when the pack carries `g2p/` files (KOKORO-JOIN).
 *
 * The model is to be `cisco-ai/mini-bart-g2p` (Apache-2.0 per its model card, about 4M
 * parameters, CMUdict-trained, ARPABET out), the same kind of model as iOS's FluidAudio BART G2P.
 * It lives on Hugging Face, which this project does not download from, so it was not fetched or
 * run here.
 *
 * TODO(KOKORO-ENGINE, owner): a person fetches mini-bart-g2p's ONNX export and tokenizer files,
 * confirms the licence of the weights and of their training data (CMUdict, BSD-style; the
 * LibriSpeech alignment set), and records the exact graph inputs/outputs. Then implement
 * [Step] on ONNX Runtime (for an optimum export: `encoder_model.onnx` takes `input_ids` and
 * `attention_mask` and gives `last_hidden_state`; `decoder_model.onnx` takes `input_ids`,
 * `encoder_hidden_states` and `encoder_attention_mask` and gives `logits`) and [Tokenizer] from
 * the tokenizer files, build them in [KokoroV1G2P.openMiniBart], and ship them in the pack's
 * `g2p/` folder (build-kokoro-v1-pack.sh, KOKORO_G2P_DIR). Nothing GPL/LGPL or eSpeak-trained may
 * stand in for it.
 */
class MiniBartG2P(
    private val tokenizer: Tokenizer,
    private val step: Step,
    private val maxOutputTokens: Int = 32
) {
    /** Word to encoder ids, and decoder ids back to ARPABET symbols ("HH", "AH0", …). */
    interface Tokenizer {
        val decoderStartId: Long
        val eosId: Long
        fun encode(word: String): LongArray
        fun decode(ids: LongArray): List<String>
    }

    /** One decoder step: the logits over the output vocabulary for the next token. */
    fun interface Step {
        fun nextLogits(encoderIds: LongArray, decoderIds: LongArray): FloatArray
    }

    /** Greedy decoding, as a seq2seq G2P with no beam; null when nothing usable comes out. */
    fun phonemes(word: String): String? {
        val trimmed = word.trim()
        if (trimmed.isEmpty()) return null
        val encoderIds = tokenizer.encode(trimmed)
        if (encoderIds.isEmpty()) return null
        val decoded = ArrayList<Long>(maxOutputTokens + 1).apply { add(tokenizer.decoderStartId) }
        repeat(maxOutputTokens) {
            val logits = step.nextLogits(encoderIds, decoded.toLongArray())
            if (logits.isEmpty()) return null
            var best = 0
            for (index in 1 until logits.size) if (logits[index] > logits[best]) best = index
            if (best.toLong() == tokenizer.eosId) {
                return ArpabetToMisaki.convert(tokenizer.decode(decoded.drop(1).toLongArray()))
            }
            decoded += best.toLong()
        }
        return null // Never ended: not a word's pronunciation.
    }
}
