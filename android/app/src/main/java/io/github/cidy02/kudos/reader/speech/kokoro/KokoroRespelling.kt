package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * A plain-English respelling (`her-MY-oh-nee`) turned into the IPA a correction stores.
 *
 * Port of iOS `KokoroRespelling`. It invents no phoneme table: each syllable goes through the
 * same frontend the reader speaks with, so the result is in the model's own phoneme inventory.
 * The capitalised syllable carries primary stress, placed before its first vowel as Misaki writes
 * it (`hɜɹmˈIoni`). Nothing on Android calls this yet; it waits for the editor to offer
 * respelling once the Kokoro v1.0 engine ships.
 */
object KokoroRespelling {
    const val PRIMARY_STRESS = 'ˈ'
    const val SECONDARY_STRESS = 'ˌ'

    /** Stress marks or any non-ASCII character: already phonemes, not a respelling. */
    fun looksLikeIpa(text: String): Boolean =
        text.contains(PRIMARY_STRESS) || text.contains(SECONDARY_STRESS) || text.any { it.code > 127 }

    /** Syllables split on `-`, en dash and em dash, trimmed, empties dropped. */
    fun syllables(respelling: String): List<String> =
        respelling.split('-', '–', '—').map { trimSpaces(it) }.filter { it.isNotEmpty() }

    /**
     * Index of the one capitalised syllable. All-capitals means no marked stress, not stress
     * everywhere, so `ANNA` never gets two primaries.
     */
    fun stressedIndex(syllables: List<String>): Int? {
        val capitalised = syllables.indices.filter { index ->
            val letters = KokoroText.clusters(syllables[index]).filter { KokoroText.isLetter(it) }
            letters.isNotEmpty() && letters.all { isUppercase(it) }
        }
        if (capitalised.isEmpty() || capitalised.size >= syllables.size) return null
        return capitalised.first()
    }

    /** Primary stress before the first vowel (`wˈɑnt`); a syllable with no vowel stays unmarked. */
    fun stressing(phonemes: String): String {
        val characters = KokoroText.clusters(phonemes)
        val index = characters.indexOfFirst { it in vowels }
        if (index < 0) return phonemes
        return characters.subList(0, index).joinToString("") + PRIMARY_STRESS + characters.subList(index, characters.size).joinToString("")
    }

    fun removingStress(phonemes: String): String = phonemes.filter { it != PRIMARY_STRESS && it != SECONDARY_STRESS }

    /**
     * `her-MY-oh-nee` to `hɜɹmˈIoni`. [phonemize] resolves one lower-cased syllable; a syllable it
     * cannot resolve is skipped. Returns `null` when nothing resolved.
     */
    fun ipa(respelling: String, phonemize: (String) -> String?): String? {
        val parts = syllables(respelling)
        if (parts.isEmpty()) return null
        val stressed = stressedIndex(parts)
        val out = StringBuilder()
        for ((index, syllable) in parts.withIndex()) {
            // Lower-cased: capitals are stress notation, and an all-caps token would be spelled
            // out as an initialism.
            val resolved = phonemize(KokoroText.lower(syllable))
            if (resolved.isNullOrEmpty()) continue
            val bare = removingStress(resolved)
            if (bare.isEmpty()) continue
            out.append(if (index == stressed) stressing(bare) else bare)
        }
        return out.toString().ifEmpty { null }
    }

    /**
     * iOS's editor preview: each syllable through the whole frontend (`phonemes(for:)`), with a
     * failed syllable skipped.
     */
    fun ipa(respelling: String, phonemizer: KokoroEnglishPhonemizer): String? =
        ipa(respelling) { syllable -> runCatching { phonemizer.phonemize(syllable) }.getOrNull() }

    private val vowels = KokoroText.clusters("AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ").toSet()

    /** Swift `Character.isUppercase` for a letter. */
    private fun isUppercase(cluster: String): Boolean {
        val point = cluster.codePointAt(0)
        return Character.isUpperCase(point)
    }

    /** Swift `trimmingCharacters(in: .whitespaces)`: tab and space separators (Zs), not newlines. */
    private fun trimSpaces(text: String): String =
        text.trim { it == '\t' || Character.getType(it) == Character.SPACE_SEPARATOR.toInt() }
}
