package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Port of FluidAudio's `EnglishInitialisms` (issue #710 upstream): which upper-case tokens are read
 * as letter names, and how they are spelled from the per-letter lexicon entries.
 */
internal object KokoroEnglishInitialisms {
    /**
     * Exact upper-case spellings whose Misaki entry is not the letter-name reading (`AI` is the
     * blended `ˈAˌI`, `US` the pronoun `ʌs`). Lower-case `ai`/`us` are deliberately absent.
     */
    val letterNameOverrides: Set<String> = setOf("AI", "US")

    private val lengthRange = 2..5

    /**
     * A strict ASCII all-caps token (`FBI`, `ATP`) of 2 to 5 letters. Anything with a digit,
     * hyphen, apostrophe or non-ASCII letter is excluded.
     */
    fun isCandidate(word: String): Boolean {
        val characters = KokoroText.clusters(word)
        if (characters.size !in lengthRange) return false
        return characters.all { it.length == 1 && it[0] in 'A'..'Z' }
    }

    /**
     * Spells [word] letter by letter with [letterPhonemes] (`F` to `ˈɛf`), joining letters with
     * [separator]. Returns `null` when any letter is missing or empty, so the caller falls
     * through instead of speaking part of the word.
     */
    fun spell(
        word: String,
        separator: String = " ",
        render: (String) -> String = { it },
        letterPhonemes: (String) -> String?
    ): String? {
        val letters = ArrayList<String>()
        for (character in KokoroText.clusters(word)) {
            val phonemes = letterPhonemes(character)
            if (phonemes.isNullOrEmpty()) return null
            letters += render(phonemes)
        }
        if (letters.isEmpty()) return null
        return letters.joinToString(separator)
    }
}
