package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * The out-of-vocabulary fallback's runner: one word in, Misaki phonemes out, or null. Its
 * `phonemes(word)` has the shape of KOKORO-G2P's `KokoroG2PFallback`, so the adapter in
 * [KokoroV1Frontend] wraps it in one line; this package does not define that interface.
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
 * the tokenizer files, and ship them in the pack's `g2p/` folder (build-kokoro-v1-pack.sh,
 * KOKORO_G2P_DIR). Nothing GPL/LGPL or eSpeak-trained may stand in for it.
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

/**
 * ARPABET (CMUdict, stress digits on vowels) to Misaki's American phoneme set, the one Kokoro
 * v1.0 was trained on: Misaki's diphthong letters (A, I, O, W, Y), `ɹ`, `ɡ`, `ʤ`/`ʧ`, and the stress
 * mark right before the vowel (`hello` is `həlˈO` in Misaki's us_gold). Unstressed AH and ER
 * reduce to `ə` and `əɹ`. Misaki's context rules (flapped `ɾ`, `ᵊ`, weak forms) are the
 * frontend's, not this table's.
 */
object ArpabetToMisaki {
    private val vowels = mapOf(
        "AA" to "ɑ", "AE" to "æ", "AO" to "ɔ", "AW" to "W", "AY" to "I", "EH" to "ɛ", "EY" to "A",
        "IH" to "ɪ", "IY" to "i", "OW" to "O", "OY" to "Y", "UH" to "ʊ", "UW" to "u"
    )
    private val consonants = mapOf(
        "B" to "b", "CH" to "ʧ", "D" to "d", "DH" to "ð", "F" to "f", "G" to "ɡ", "HH" to "h",
        "JH" to "ʤ", "K" to "k", "L" to "l", "M" to "m", "N" to "n", "NG" to "ŋ", "P" to "p",
        "R" to "ɹ", "S" to "s", "SH" to "ʃ", "T" to "t", "TH" to "θ", "V" to "v", "W" to "w",
        "Y" to "j", "Z" to "z", "ZH" to "ʒ"
    )

    /** Null when any symbol is not ARPABET, so a garbled guess is never spoken. */
    fun convert(symbols: List<String>): String? {
        if (symbols.isEmpty()) return null
        val out = StringBuilder()
        for (raw in symbols) {
            val symbol = raw.trim().uppercase(java.util.Locale.ROOT)
            if (symbol.isEmpty()) continue
            val consonant = consonants[symbol] // "Y" and "W" are consonants.
            if (consonant != null) {
                out.append(consonant)
                continue
            }
            val stress = symbol.last().takeIf { it in "012" }
            val base = if (stress != null) symbol.dropLast(1) else symbol
            val mark = when (stress) { '1' -> "ˈ"; '2' -> "ˌ"; else -> "" }
            val vowel = when (base) {
                "AH" -> if (stress == '0') "ə" else "ʌ"
                "ER" -> if (stress == '0') "əɹ" else "ɜɹ"
                else -> vowels[base]
            } ?: return null
            out.append(if (vowel == "əɹ" || vowel == "ə") vowel else mark + vowel)
        }
        return out.toString().ifEmpty { null }
    }
}
