package io.github.cidy02.kudos.reader.speech.kokoro

/** iOS `KokoroAneError.inputProcessingFailed`: empty input, or nothing in it could be resolved. */
class KokoroG2PException(message: String) : Exception(message)

/**
 * English text to Kokoro v1.0 (Misaki) phonemes, without eSpeak.
 *
 * A port of iOS's frontend: FluidAudio 0.15.6 `KokoroAneEnglishPhonemizer` with the Kudos patches
 * in `Scripts/fluidaudio-kudos.patch` (apostrophe reinsertion, de-elongation, `the`/`to` sandhi,
 * Misaki inflection stemmers), and the number pass `KokoroAneManager.phonemes(for:)` runs first.
 *
 * Word resolution order, as on iOS:
 *  1. [customLexicon] (pronunciation corrections), exact spelling then the normalised key;
 *  2. letter-name overrides for `AI` and `US`;
 *  3. the Misaki lexicon: case-sensitive as written, case-sensitive normalised, lower-cased,
 *     lower-cased normalised;
 *  4. after a full miss: apostrophe reinsertion (`dont` to `don't`), then de-elongation
 *     (`yesss` to `yes`);
 *  5. Misaki `stem_s` / `stem_ed` / `stem_ing` (possessive `X's` is the `'s` branch of
 *     `stem_s`), only when the stem itself is a lexicon hit;
 *  6. strict all-caps initialisms of 2 to 5 letters, spelled as letter names;
 *  7. hyphenated compounds, part by part;
 *  8. the [fallback] G2P, with the normalised spelling.
 *
 * Afterwards `the`/`The` and `to`/`To` take their weak forms from the next word's first phoneme
 * (Misaki `future_vowel`). Punctuation in [allowedPunctuation] attaches to the preceding word;
 * other punctuation is dropped.
 *
 * Immutable and safe to share between threads, as long as [fallback] is.
 */
class KokoroEnglishPhonemizer(
    val lexicon: KokoroLexicon,
    val fallback: KokoroG2PFallback?,
    /** Corrections by exact spelling (word to Misaki phonemes). See [KokoroCustomLexicon]. */
    val customLexicon: Map<String, String> = emptyMap(),
    /**
     * Single-character punctuation the model's vocabulary can encode. iOS takes every vocab key
     * that is not a letter, digit or whitespace; [punctuationFromVocab] does the same.
     */
    val allowedPunctuation: Set<String> = emptySet(),
    /**
     * Runs on the whole text before words are split. Defaults to the number reader iOS uses
     * when its NeMo pass leaves the text alone; see [KokoroEnglishTextNormalizer].
     */
    private val textNormalizer: (String) -> String = KokoroEnglishTextNormalizer::normalize,
    /**
     * Told every word that reaches [fallback], as iOS's `setNeuralFallbackObserver` is: the
     * words no dictionary knew, which are the ones worth offering a reader to correct.
     */
    private val fallbackObserver: ((String) -> Unit)? = null
) {
    /** The same frontend with another set of corrections (iOS `setEnglishCustomLexicon`). */
    fun withCustomLexicon(entries: Map<String, String>): KokoroEnglishPhonemizer =
        KokoroEnglishPhonemizer(lexicon, fallback, entries, allowedPunctuation, textNormalizer, fallbackObserver)

    /**
     * Text to one Misaki phoneme string: words joined by single spaces, kept punctuation glued to
     * the word before it (`Hello, world!` gives `həlˈO, wˈɜɹld!`). iOS `KokoroAneManager.phonemes(for:)`.
     *
     * @throws KokoroG2PException when the text is blank or nothing in it could be resolved.
     * Exceptions thrown by [fallback] propagate.
     */
    fun phonemize(text: String): String = phonemizeWords(textNormalizer(text))

    /**
     * The phonemizer alone, without the number pass: iOS `KokoroAneEnglishPhonemizer.phonemize`.
     */
    fun phonemizeWords(text: String): String {
        val trimmed = KokoroText.trimWhitespace(text)
        if (trimmed.isEmpty()) throw KokoroG2PException("(empty input)")

        // Typographic apostrophes fold to ASCII so `we’re` stays one word (upstream #774).
        val prepared = normalizeApostrophes(trimmed)
        val parts = ArrayList<PhonemePart>()

        for (token in splitWords(prepared)) {
            if (token.isEmpty()) continue
            val characters = KokoroText.clusters(token)
            if (characters.size == 1 && !KokoroText.isLetter(token) && !KokoroText.isNumber(token)) {
                if (token !in allowedPunctuation) continue
                // Misaki output never puts a space before punctuation.
                if (parts.isEmpty()) parts += PhonemePart("", token) else parts.last().surface += token
                continue
            }
            resolveWord(token)?.let { parts += PhonemePart(token, it) }
        }

        applyFunctionWordSandhi(parts)

        val joined = parts.joinToString(" ") { it.surface }
        if (joined.isEmpty()) throw KokoroG2PException("produced no phonemes for input '$trimmed'")
        return joined
    }

    // region `the` / `to`

    private class PhonemePart(val sourceWord: String, var surface: String)

    /**
     * Misaki (`misaki/en.py`): `the` is `ði` only when the next phoneme is known to be a vowel,
     * otherwise `ðə`; `to` is `tʊ` before a vowel, `tə` before a consonant, and keeps the
     * lexicon's `tu` when unknown. All-caps `THE`/`TO` are POS-gated in Misaki and left alone.
     */
    private fun applyFunctionWordSandhi(parts: MutableList<PhonemePart>) {
        for (index in parts.indices) {
            val word = parts[index].sourceWord
            if (word != "the" && word != "The" && word != "to" && word != "To") continue
            // A correction is tier 1 and outranks this pass too.
            if (customLexicon[word] != null || customLexicon[normalizeKey(word)] != null) continue
            val vowel = futureVowel(index, parts)
            val punctuation = splitTrailingPunctuation(parts[index].surface).second
            val rewritten = when (word) {
                "the", "The" -> if (vowel == true) "ði" else "ðə"
                else -> when (vowel) {
                    true -> "tʊ"
                    false -> "tə"
                    null -> continue
                }
            }
            parts[index].surface = rewritten + punctuation
        }
    }

    /** `null` when this word already carries non-quote punctuation, or nothing follows. */
    private fun futureVowel(index: Int, parts: List<PhonemePart>): Boolean? {
        val punctuation = splitTrailingPunctuation(parts[index].surface).second
        // Quotes stay transparent: `to “apple”` still sees the vowel.
        if (KokoroText.clusters(punctuation).any { it in misakiNonQuotePuncts }) return null
        val next = index + 1
        if (next >= parts.size) return null
        return classifyFutureVowel(parts[next].surface)
    }

    private fun splitTrailingPunctuation(surface: String): Pair<String, String> {
        val characters = KokoroText.clusters(surface)
        var end = characters.size
        while (end > 0 && characters[end - 1] in allowedPunctuation) end--
        if (end == characters.size) return surface to ""
        return characters.subList(0, end).joinToString("") to characters.subList(end, characters.size).joinToString("")
    }

    // endregion

    // region Word resolution

    private fun resolveWord(word: String): String? {
        val normalized = normalizeKey(word)
        // Hyphens intact: the only form that reaches hyphenated keys like `twenty-one`.
        val lowered = KokoroText.lower(word)

        (customLexicon[word] ?: customLexicon[normalized])?.let { return it }

        if (word in KokoroEnglishInitialisms.letterNameOverrides) {
            // Missing per-letter entries fall through to the bundled reading (iOS logs this).
            spellAsLetterNames(word)?.let { return it }
        }

        lexiconPhonemes(word)?.let { return it }

        // Fanfic recoveries, only after a complete lexicon miss: `cant` and `beer` are real
        // words and never reach them.
        (lexiconPhonemesByReinsertingApostrophe(lowered) ?: lexiconPhonemesByCollapsingElongation(lowered))
            ?.let { return it }

        // Regular inflection, gated on the stem being a lexicon hit: G2P on the whole token
        // already applies the suffix, so deriving on top of a guess would double it.
        lexiconPhonemesByStemmingInflection(word)?.let { return it }

        if (KokoroEnglishInitialisms.isCandidate(word)) spellAsLetterNames(word)?.let { return it }

        if (word.contains('-')) resolveHyphenatedCompound(word)?.let { return it }

        if (normalized.isEmpty()) return null
        val g2p = fallback ?: return null
        fallbackObserver?.invoke(normalized)
        return g2p.phonemes(normalized)?.takeIf { it.isNotEmpty() }
    }

    /** `tales-to-amaze` part by part; `null` if any part fails, so the whole token goes to G2P. */
    private fun resolveHyphenatedCompound(word: String): String? {
        val parts = word.split('-').filter { it.isNotEmpty() }
        if (parts.size < 2) return null
        val resolved = ArrayList<String>(parts.size)
        for (part in parts) {
            val phonemes = resolveWord(part)
            if (phonemes.isNullOrEmpty()) return null
            resolved += phonemes
        }
        return resolved.joinToString(" ")
    }

    // endregion

    // region Lexicon lookup and fanfic recoveries

    /**
     * The four-map lookup. As on iOS the first map that has the key decides: an empty value there
     * is a miss, not a reason to try the next map.
     */
    private fun lexiconPhonemes(candidate: String): String? {
        val normalized = normalizeKey(candidate)
        val lowered = KokoroText.lower(candidate)
        val phonemes = lexicon.caseSensitive[candidate]
            ?: lexicon.caseSensitive[normalized]
            ?: lexicon.lower[lowered]
            ?: lexicon.lower[normalized]
        return phonemes?.takeIf { it.isNotEmpty() }
    }

    /** `dont` to `don't`, `im` to `i'm`, `cmon` to `c'mon`; never a single-letter plural. */
    private fun lexiconPhonemesByReinsertingApostrophe(lowered: String): String? {
        val characters = KokoroText.clusters(lowered)
        if (characters.size < 2 || characters.size > LONGEST_RECOVERABLE_WORD || lowered.contains('\'')) return null
        for (split in 1 until characters.size) {
            val candidate = characters.subList(0, split).joinToString("") + "'" +
                characters.subList(split, characters.size).joinToString("")
            if (!isLetterPlural(candidate)) lexiconPhonemes(candidate)?.let { return it }
        }
        return null
    }

    /**
     * Collapses only the trailing run of one repeated letter (`yesss` to `yes`), trying a native
     * double before a single (`ALLL` is `all`, not `al`). Roman numerals are never collapsed.
     */
    private fun lexiconPhonemesByCollapsingElongation(lowered: String): String? {
        val letters = KokoroText.clusters(lowered).filter { KokoroText.isLetter(it) }
        if (letters.isEmpty() || letters.all { it in romanNumeralLetters }) return null
        val (letter, length) = trailingLetterRun(lowered) ?: return null
        for (target in intArrayOf(2, 1)) {
            if (target >= length) continue
            val candidate = KokoroText.dropLast(lowered, length) + letter.repeat(target)
            // A collapse to a single character is never a word recovery.
            if (KokoroText.count(candidate) < 2) continue
            lexiconPhonemes(candidate)?.let { return it }
        }
        return null
    }

    private fun lexiconPhonemesByStemmingInflection(word: String): String? =
        phonemesByStemmingS(word) ?: phonemesByStemmingEd(word) ?: phonemesByStemmingIng(word)

    /** Misaki `stem_s`. Suffix tests ignore case; the stem keeps the original spelling. */
    private fun phonemesByStemmingS(word: String): String? {
        val lowered = KokoroText.lower(word)
        val count = KokoroText.count(word)
        if (count < 3 || !KokoroText.endsWith(lowered, "s")) return null
        val dropOne = KokoroText.dropLast(word, 1)
        val dropTwo = KokoroText.dropLast(word, 2)
        val stem = when {
            !KokoroText.endsWith(lowered, "ss") && lexiconPhonemes(dropOne) != null -> dropOne
            (KokoroText.endsWith(lowered, "'s") ||
                (count > 4 && KokoroText.endsWith(lowered, "es") && !KokoroText.endsWith(lowered, "ies"))) &&
                lexiconPhonemes(dropTwo) != null -> dropTwo
            count > 4 && KokoroText.endsWith(lowered, "ies") &&
                lexiconPhonemes(KokoroText.dropLast(word, 3) + "y") != null -> KokoroText.dropLast(word, 3) + "y"
            else -> return null
        }
        return appendingSAllomorph(lexiconPhonemes(stem) ?: return null)
    }

    /** Misaki `stem_ed`. */
    private fun phonemesByStemmingEd(word: String): String? {
        val lowered = KokoroText.lower(word)
        val count = KokoroText.count(word)
        if (count < 4 || !KokoroText.endsWith(lowered, "d")) return null
        val dropOne = KokoroText.dropLast(word, 1)
        val dropTwo = KokoroText.dropLast(word, 2)
        val stem = when {
            !KokoroText.endsWith(lowered, "dd") && lexiconPhonemes(dropOne) != null -> dropOne
            count > 4 && KokoroText.endsWith(lowered, "ed") && !KokoroText.endsWith(lowered, "eed") &&
                lexiconPhonemes(dropTwo) != null -> dropTwo
            else -> return null
        }
        return appendingEdAllomorph(lexiconPhonemes(stem) ?: return null)
    }

    /** Misaki `stem_ing`, with its `([bcdgklmnprstvxz])\1ing$|cking$` doubling test. */
    private fun phonemesByStemmingIng(word: String): String? {
        val lowered = KokoroText.lower(word)
        val count = KokoroText.count(word)
        if (count < 5 || !KokoroText.endsWith(lowered, "ing")) return null
        val dropThree = KokoroText.dropLast(word, 3)
        val stem = when {
            count > 5 && lexiconPhonemes(dropThree) != null -> dropThree
            lexiconPhonemes(dropThree + "e") != null -> dropThree + "e"
            count > 5 && hasIngOrthographicDoubling(lowered) && lexiconPhonemes(KokoroText.dropLast(word, 4)) != null ->
                KokoroText.dropLast(word, 4)
            else -> return null
        }
        return appendingIngAllomorph(lexiconPhonemes(stem) ?: return null)
    }

    private fun spellAsLetterNames(word: String): String? =
        KokoroEnglishInitialisms.spell(word) { lexicon.caseSensitive[it] }

    // endregion

    companion object {
        /** iOS: the vocab keys that are not letters, digits or whitespace. */
        fun punctuationFromVocab(vocabKeys: Collection<String>): Set<String> = vocabKeys.filter { key ->
            KokoroText.clusters(key).size == 1 &&
                !KokoroText.isLetter(key) && !KokoroText.isNumber(key) && !KokoroText.isWhitespace(key)
        }.toSet()

        /** From `misaki/en.py`; the diphthong shorthands `A I O Q W Y` count as vowels. */
        private val misakiVowels = clusterSet("AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ")

        /** From `misaki/en.py`. IPA `ɡ` (U+0261), not ASCII `g`. */
        private val misakiConsonants = clusterSet("bdfhjklmnpstvwzðŋɡɹɾʃʒʤʧθ")

        /** Misaki `NON_QUOTE_PUNCTS`: `PUNCTS` without the quote marks. */
        private val misakiNonQuotePuncts = clusterSet(";:,.!?—…")

        /** Exactly five phonemes, from Misaki `_s`. */
        private val sAllomorphVoiceless = clusterSet("ptkfθ")
        private val sAllomorphSibilants = clusterSet("szʃʒʧʤ")

        /** Misaki `_ed`; `t` is absent on purpose. */
        private val edAllomorphVoiceless = clusterSet("pkfθʃsʧ")

        /** Misaki `US_TAUS`. */
        private val usTaus = clusterSet("AIOWYiuæɑəɛɪɹʊʌ")

        /** The consonant class of Misaki's `ing` doubling regex. */
        private val ingDoubleConsonants = clusterSet("bcdgklmnprstvxz")

        private val romanNumeralLetters = clusterSet("ivxlcdm")

        /**
         * Longest token apostrophe reinsertion tries. The search is quadratic and nothing longer
         * than Misaki's longest key (45 characters) can match.
         */
        private const val LONGEST_RECOVERABLE_WORD = 48

        private val knownLeadingApostropheWords = setOf("'cause", "'em", "'til", "'tis", "'twas", "'twere")

        private val smartApostrophes = setOf("’", "‘", "ʼ")

        private fun clusterSet(characters: String): Set<String> = KokoroText.clusters(characters).toSet()

        private fun classifyFutureVowel(phonemes: String): Boolean? {
            for (character in KokoroText.clusters(phonemes)) {
                if (character in misakiNonQuotePuncts) return null
                if (character in misakiVowels) return true
                if (character in misakiConsonants) return false
            }
            return null
        }

        private fun appendingSAllomorph(stem: String): String? {
            val last = KokoroText.last(stem) ?: return null
            return when (last) {
                in sAllomorphVoiceless -> stem + "s"
                in sAllomorphSibilants -> stem + "ᵻz"
                else -> stem + "z"
            }
        }

        private fun appendingEdAllomorph(stem: String): String? {
            val characters = KokoroText.clusters(stem)
            val last = characters.lastOrNull() ?: return null
            return when {
                last in edAllomorphVoiceless -> stem + "t"
                last == "d" -> stem + "ᵻd"
                last != "t" -> stem + "d"
                characters.size < 2 -> stem + "ɪd"
                characters[characters.size - 2] in usTaus -> KokoroText.dropLast(stem, 1) + "ɾᵻd"
                else -> stem + "ᵻd"
            }
        }

        private fun appendingIngAllomorph(stem: String): String? {
            val characters = KokoroText.clusters(stem)
            val last = characters.lastOrNull() ?: return null
            if (characters.size > 1 && last == "t" && characters[characters.size - 2] in usTaus) {
                return KokoroText.dropLast(stem, 1) + "ɾɪŋ"
            }
            return stem + "ɪŋ"
        }

        private fun hasIngOrthographicDoubling(lowered: String): Boolean {
            if (KokoroText.endsWith(lowered, "cking")) return true
            val characters = KokoroText.clusters(lowered)
            if (!KokoroText.endsWith(lowered, "ing") || characters.size < 5) return false
            val lastOfDouble = characters[characters.size - 4]
            val firstOfDouble = characters[characters.size - 5]
            return lastOfDouble == firstOfDouble && lastOfDouble in ingDoubleConsonants
        }

        private fun trailingLetterRun(word: String): Pair<String, Int>? {
            val characters = KokoroText.clusters(word)
            val last = characters.lastOrNull() ?: return null
            if (!KokoroText.isLetter(last)) return null
            var length = 0
            for (index in characters.indices.reversed()) {
                if (characters[index] != last) break
                length++
            }
            return if (length >= 2) last to length else null
        }

        /** `p's`, `d's`: a one-letter plural, judged on the normalised key so `P-S` cannot slip past. */
        private fun isLetterPlural(candidate: String): Boolean {
            val key = normalizeKey(candidate)
            val characters = KokoroText.clusters(key)
            return characters.size == 3 && KokoroText.endsWith(key, "'s") && KokoroText.isLetter(characters[0])
        }

        /** Folds `’` `‘` `ʼ` to the ASCII apostrophe (upstream #774). */
        internal fun normalizeApostrophes(text: String): String {
            if (smartApostrophes.none { text.contains(it) }) return text
            return KokoroText.clusters(text).joinToString("") { if (it in smartApostrophes) "'" else it }
        }

        /**
         * Lower-cased, keeping only letters, combining marks, decimal digits and the ASCII
         * apostrophe (Foundation's `letters`, `decimalDigits` and `'`), scalar by scalar.
         */
        internal fun normalizeKey(word: String): String {
            val lowered = KokoroText.lower(word)
            val out = StringBuilder(lowered.length)
            var index = 0
            while (index < lowered.length) {
                val point = lowered.codePointAt(index)
                if (point == '\''.code || isKeyScalar(point)) out.appendCodePoint(point)
                index += Character.charCount(point)
            }
            return out.toString()
        }

        private fun isKeyScalar(point: Int): Boolean = when (Character.getType(point).toByte()) {
            Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER,
            Character.MODIFIER_LETTER, Character.OTHER_LETTER,
            Character.NON_SPACING_MARK, Character.ENCLOSING_MARK, Character.COMBINING_SPACING_MARK,
            Character.DECIMAL_DIGIT_NUMBER -> true
            else -> false
        }

        /**
         * Runs of letters and digits (internal apostrophes and hyphens stay inside: `don't`,
         * `twenty-one`), each other non-space character as its own token, whitespace dropped. A
         * leading apostrophe stays only on `'cause 'em 'til 'tis 'twas 'twere`.
         */
        internal fun splitWords(text: String): List<String> {
            val characters = KokoroText.clusters(text)
            val out = ArrayList<String>()
            val current = StringBuilder()
            fun flush() {
                if (current.isNotEmpty()) {
                    out += current.toString()
                    current.setLength(0)
                }
            }
            for ((index, character) in characters.withIndex()) {
                when {
                    KokoroText.isWhitespace(character) -> flush()
                    character == "'" -> {
                        val next = characters.getOrNull(index + 1)
                        val nextIsWord = next != null && (KokoroText.isLetter(next) || KokoroText.isNumber(next))
                        if (current.isNotEmpty() && nextIsWord) {
                            current.append(character)
                        } else if (current.isEmpty() && startsKnownLeadingApostropheWord(characters, index)) {
                            current.append(character)
                        } else {
                            flush()
                            out += character
                        }
                    }
                    KokoroText.isLetter(character) || KokoroText.isNumber(character) || character == "-" ->
                        current.append(character)
                    else -> {
                        flush()
                        out += character
                    }
                }
            }
            flush()
            return out
        }

        private fun startsKnownLeadingApostropheWord(characters: List<String>, apostrophe: Int): Boolean {
            val start = apostrophe + 1
            if (start >= characters.size || !KokoroText.isLetter(characters[start])) return false
            var end = start
            while (end < characters.size && KokoroText.isLetter(characters[end])) end++
            val candidate = "'" + KokoroText.lower(characters.subList(start, end).joinToString(""))
            return candidate in knownLeadingApostropheWords
        }
    }
}
