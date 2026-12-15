package io.github.cidy02.kudos.reader.speech.kokoro

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject

/**
 * Kokoro v1.0's phoneme vocabulary: one symbol to one token id. It is the `vocab` of the model's
 * config (hexgrad Kokoro-82M `config.json`, as kokoro-onnx ships it), carried in the pack as
 * `vocab.json`, and FluidAudio's `KokoroAneVocab` reads the same table.
 *
 * Symbols are Unicode code points, as in Kokoro's Python reference
 * (`[vocab.get(p) for p in phonemes]`). FluidAudio walks Swift Characters instead, which would
 * fold U+0303 (a vocabulary entry) into the letter before it; English Misaki output never has it.
 */
class KokoroVocab(private val ids: Map<Int, Long>) {
    val size: Int get() = ids.size

    /**
     * Every symbol the model can encode, one code point each: the English frontend's lexicon
     * filter and its kept punctuation (iOS `LexiconAssetCache.ensureLoaded(allowedTokens:)`).
     */
    val symbols: Set<String> get() = ids.keys.mapTo(HashSet(ids.size * 2)) { String(Character.toChars(it)) }

    /** Token ids for [phonemes], symbols outside the vocabulary dropped. No BOS/EOS. */
    fun tokenize(phonemes: String): LongArray {
        val out = LongArray(phonemes.length)
        var count = 0
        var index = 0
        while (index < phonemes.length) {
            val codePoint = phonemes.codePointAt(index)
            ids[codePoint]?.let { out[count++] = it }
            index += Character.charCount(codePoint)
        }
        return out.copyOf(count)
    }

    /** `[BOS, ids…, EOS]`, both pads token 0 (FluidAudio `KokoroAneConstants.bosTokenId`). */
    fun encode(tokens: LongArray): LongArray {
        val out = LongArray(tokens.size + 2)
        tokens.copyInto(out, destinationOffset = 1)
        out[0] = PAD
        out[out.size - 1] = PAD
        return out
    }

    companion object {
        const val PAD = 0L

        /**
         * Reads either the bare `{"symbol": id}` table (the pack's `vocab.json`, as FluidAudio's
         * `ANE/vocab.json`) or a whole model config with a `vocab` object. Keys that are not one
         * code point are skipped, as `KokoroAneVocab.load` skips them.
         */
        fun parse(json: String): KokoroVocab {
            val root = Json.parseToJsonElement(json).jsonObject
            val table: JsonObject = (root["vocab"] as? JsonObject) ?: root
            val ids = HashMap<Int, Long>(table.size * 2)
            for ((key, value) in table) {
                if (key.isEmpty() || key.codePointCount(0, key.length) != 1) continue
                val id = (value as? JsonPrimitive)
                    ?.takeIf { it.contentOrNull != null }?.intOrNull ?: continue
                ids[key.codePointAt(0)] = id.toLong()
            }
            require(ids.isNotEmpty()) { "Kokoro vocabulary is empty" }
            return KokoroVocab(ids)
        }
    }
}
