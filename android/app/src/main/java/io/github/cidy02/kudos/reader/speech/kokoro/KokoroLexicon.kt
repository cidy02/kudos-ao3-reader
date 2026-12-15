package io.github.cidy02.kudos.reader.speech.kokoro

import java.io.File
import java.io.InputStream
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject

/**
 * The Misaki word list the English frontend looks words up in.
 *
 * iOS (`KokoroAneEnglishPhonemizer`) holds two maps and this keeps the same split, because the
 * lookup order depends on it: [caseSensitive] is consulted with the word as written (`NASA`, `AI`,
 * the per-letter names `A`…`Z` that initialisms are spelled from), [lower] with the lower-cased
 * word. Values are finished Misaki phoneme strings (`wˈɑnt`); an empty value counts as a miss,
 * as an empty token list does on iOS.
 *
 * The data is not in the repository. It ships in the voice pack as Misaki's own `us_gold.json`
 * and `us_silver.json` (Apache-2.0, hexgrad/misaki), read by [fromMisaki].
 */
class KokoroLexicon(
    val lower: Map<String, String> = emptyMap(),
    val caseSensitive: Map<String, String> = emptyMap()
) {
    val isEmpty: Boolean get() = lower.isEmpty() && caseSensitive.isEmpty()

    /**
     * Drops every phoneme character the model's vocabulary cannot encode, as iOS's
     * `LexiconAssetCache.ensureLoaded(allowedTokens:)` does at load time. An entry left empty is
     * removed. [allowed] holds single characters (one per vocab key).
     */
    fun filteredTo(allowed: Set<String>): KokoroLexicon {
        fun Map<String, String>.filtered() = mapValues { (_, phonemes) ->
            KokoroText.clusters(phonemes).filter { it in allowed }.joinToString("")
        }.filterValues { it.isNotEmpty() }
        return KokoroLexicon(lower.filtered(), caseSensitive.filtered())
    }

    companion object {
        val EMPTY = KokoroLexicon()

        /**
         * Builds the lexicon from Misaki's JSON: `word -> "phonemes"` or `word -> {POS: phonemes}`.
         *
         * Gold wins over silver, as in Misaki's `Lexicon.lookup` (silver is consulted only when
         * gold has no entry). Each file is first grown the way Misaki's `grow_dictionary` grows
         * it (`hello` also answers `Hello`; `Bath` also answers `bath` when there is no `bath`).
         * A POS-keyed entry takes its `DEFAULT` reading: neither platform has a tagger, and
         * Misaki itself falls back to `DEFAULT` when the tag is missing. Keys that are entirely
         * lower-case go to [lower]; the rest go to [caseSensitive].
         */
        fun fromMisaki(gold: InputStream, silver: InputStream? = null): KokoroLexicon {
            val golds = grow(readMisaki(gold))
            val silvers = silver?.let { grow(readMisaki(it)) }.orEmpty()
            val lower = HashMap<String, String>()
            val cased = HashMap<String, String>()
            fun put(word: String, phonemes: String) {
                val target = if (word == KokoroText.lower(word)) lower else cased
                target[word] = phonemes
            }
            silvers.forEach { (word, phonemes) -> put(word, phonemes) }
            golds.forEach { (word, phonemes) -> put(word, phonemes) }
            return KokoroLexicon(lower, cased)
        }

        fun fromMisaki(gold: File, silver: File? = null): KokoroLexicon =
            gold.inputStream().buffered().use { goldStream ->
                if (silver == null) fromMisaki(goldStream) else silver.inputStream().buffered().use { fromMisaki(goldStream, it) }
            }

        /** One Misaki file as `word -> DEFAULT phonemes`. Entries with no usable reading are skipped. */
        internal fun readMisaki(input: InputStream): Map<String, String> {
            val root = json.parseToJsonElement(input.readBytes().toString(Charsets.UTF_8)).jsonObject
            val out = LinkedHashMap<String, String>(root.size * 2)
            for ((word, value) in root) {
                val phonemes = when (value) {
                    is JsonPrimitive -> if (value is JsonNull || !value.isString) null else value.contentOrNull
                    is JsonObject -> (value["DEFAULT"] as? JsonPrimitive)?.takeIf { it !is JsonNull && it.isString }?.contentOrNull
                    else -> null
                }
                if (!phonemes.isNullOrEmpty()) out[word] = phonemes
            }
            return out
        }

        /**
         * Misaki `Lexicon.grow_dictionary`: keys shorter than two characters are left alone; an
         * all-lower-case key also answers its capitalised form; a capitalised key also answers its
         * lower-case form. Existing keys always win over grown ones.
         */
        internal fun grow(entries: Map<String, String>): Map<String, String> {
            val grown = LinkedHashMap<String, String>()
            for ((word, phonemes) in entries) {
                if (word.codePointCount(0, word.length) < 2) continue
                val lowered = KokoroText.lower(word)
                if (word == lowered) {
                    val capital = capitalize(word)
                    if (word != capital) grown[capital] = phonemes
                } else if (word == capitalize(lowered)) {
                    grown[lowered] = phonemes
                }
            }
            return grown + entries
        }

        /** Python `str.capitalize()`: first character upper-cased, the rest lower-cased. */
        private fun capitalize(word: String): String {
            if (word.isEmpty()) return word
            val first = word.codePointAt(0)
            val head = String(Character.toChars(first)).uppercase()
            return head + KokoroText.lower(word.substring(Character.charCount(first)))
        }

        private val json = Json { isLenient = false }
    }
}
