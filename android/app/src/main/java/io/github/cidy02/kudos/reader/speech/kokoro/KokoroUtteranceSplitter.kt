package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.TextChunker

/**
 * Turns one stretch of reader text into phoneme strings Kokoro can synthesize one at a time.
 *
 * iOS: `CoreMLKokoroTTSService.prepareClip`. A stretch whose phonemes run past [splitThreshold]
 * (iOS `KokoroPhonemeBudget.splitThreshold`, 400) is cut in two and each half phonemized again:
 * at its middle sentence first, then at its middle word, and only when there is neither, in the
 * middle of the raw text. The threshold sits below Kokoro's 510-token context because Kokoro
 * rushes long inputs; 510 itself is a correctness limit (FluidAudio throws above it, kokoro-onnx
 * raises), so [MODEL_LIMIT] is enforced afterwards on the phonemes themselves, cutting at a
 * sentence mark, then a clause mark, then a space, then anywhere, as kokoro-onnx's
 * `split_phonemes` does.
 */
class KokoroUtteranceSplitter(
    private val phonemizer: KokoroPhonemizer,
    private val splitThreshold: Int = SPLIT_THRESHOLD,
    private val completeSentences: (String) -> List<String> = ::sentencesOf
) {
    /** One piece: the text it came from and its phonemes, never empty, at most [MODEL_LIMIT]. */
    data class Piece(val text: String, val phonemes: String)

    fun split(text: String): List<Piece> {
        val pieces = mutableListOf<Piece>()
        val queue = ArrayDeque<String>()
        if (text.isNotBlank()) queue.addLast(text.trim())
        while (queue.isNotEmpty()) {
            val current = queue.removeFirst()
            val phonemes = phonemizer.phonemize(current).trim()
            if (phonemes.codePointLength() > splitThreshold) {
                val halves = halve(current)
                if (halves != null) {
                    queue.addFirst(halves.second)
                    queue.addFirst(halves.first)
                    continue
                }
            }
            if (phonemes.isEmpty()) continue
            for (bounded in limitPhonemes(phonemes, MODEL_LIMIT)) pieces += Piece(current, bounded)
        }
        return pieces
    }

    /** iOS's order: the middle sentence, the middle word, the middle character; null at one character. */
    private fun halve(text: String): Pair<String, String>? {
        val sentences = completeSentences(text)
        if (sentences.size > 1) {
            val mid = maxOf(1, sentences.size / 2)
            return sentences.subList(0, mid).joinToString(" ") to sentences.subList(mid, sentences.size).joinToString(" ")
        }
        val words = text.split(WHITESPACE).filter { it.isNotEmpty() }
        if (words.size > 1) {
            val mid = maxOf(1, words.size / 2)
            return words.subList(0, mid).joinToString(" ") to words.subList(mid, words.size).joinToString(" ")
        }
        val length = text.codePointLength()
        if (length > 1) {
            val cut = text.offsetByCodePoints(0, length / 2)
            return text.substring(0, cut) to text.substring(cut)
        }
        return null
    }

    companion object {
        /** iOS `ReaderSpeechTuning.defaultSplitThreshold`. */
        const val SPLIT_THRESHOLD = 400
        /** Kokoro's context: 512 ids less BOS and EOS (FluidAudio `maxPhonemeLength`). */
        const val MODEL_LIMIT = 510

        private val WHITESPACE = Regex("\\s+")
        private const val SENTENCE_MARKS = ".!?…"
        private const val CLAUSE_MARKS = ",;:"

        /** iOS uses NLTokenizer sentences; Android's reader already splits with [TextChunker]. */
        fun sentencesOf(text: String): List<String> =
            TextChunker.sentenceChunks(text, Int.MAX_VALUE).ifEmpty { listOf(text) }

        /**
         * Phonemes within [limit] symbols, each piece non-empty. Tokens never outnumber symbols
         * (unknown ones are dropped), so a piece within the limit is within the model's limit.
         */
        fun limitPhonemes(phonemes: String, limit: Int = MODEL_LIMIT): List<String> {
            val atoms = mutableListOf<String>()
            atoms(phonemes.trim(), limit, 0, atoms)
            // Then pack neighbours back together within the limit, as kokoro-onnx's `_pack`
            // does, so a cut does not leave a run of tiny, separately voiced pieces.
            val out = mutableListOf<String>()
            for (atom in atoms) {
                val last = out.lastOrNull()
                if (last != null && last.codePointLength() + 1 + atom.codePointLength() <= limit) {
                    out[out.size - 1] = "$last $atom"
                } else {
                    out += atom
                }
            }
            return out
        }

        private fun atoms(phonemes: String, limit: Int, level: Int, out: MutableList<String>) {
            if (phonemes.codePointLength() <= limit) {
                if (phonemes.isNotEmpty()) out += phonemes
                return
            }
            for (index in level until 3) {
                val pieces = splitAfter(phonemes, index)
                if (pieces.size > 1) {
                    pieces.forEach { atoms(it.trim(), limit, index + 1, out) }
                    return
                }
            }
            // One unbroken run longer than the context: slice it rather than drop its tail.
            var start = 0
            while (start < phonemes.length) {
                val end = phonemes.offsetByCodePoints(start, minOf(limit, phonemes.codePointCount(start, phonemes.length)))
                out += phonemes.substring(start, end)
                start = end
            }
        }

        /** Splits at whitespace that follows a sentence mark (0), a clause mark (1), or any (2). */
        private fun splitAfter(phonemes: String, level: Int): List<String> {
            val pieces = mutableListOf<String>()
            var start = 0
            var index = 0
            while (index < phonemes.length) {
                if (phonemes[index].isWhitespace()) {
                    val previous = if (index > 0) phonemes[index - 1] else ' '
                    val cut = when (level) {
                        0 -> previous in SENTENCE_MARKS
                        1 -> previous in CLAUSE_MARKS
                        else -> true
                    }
                    if (cut) {
                        var end = index
                        while (end < phonemes.length && phonemes[end].isWhitespace()) end++
                        pieces += phonemes.substring(start, index)
                        start = end
                        index = end
                        continue
                    }
                }
                index++
            }
            pieces += phonemes.substring(start)
            return pieces.filter { it.isNotBlank() }
        }

        private fun String.codePointLength(): Int = codePointCount(0, length)
    }
}
