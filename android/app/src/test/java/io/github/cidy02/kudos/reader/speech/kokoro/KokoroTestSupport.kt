package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * The iOS suites' `FallbackRecorder`: answers `<g2p:word>` and records every word it was asked
 * for, so a test can prove a word never reached G2P.
 */
internal class FallbackRecorder(private val answer: (String) -> String? = { "<g2p:$it>" }) : KokoroG2PFallback {
    val words = mutableListOf<String>()
    override fun phonemes(word: String): String? {
        words += word
        return answer(word)
    }
}

/** iOS fixtures are token lists; the phonemizer joins them, so the fixtures here are pre-joined. */
internal fun phonemizer(
    words: Map<String, String> = emptyMap(),
    caseSensitive: Map<String, String> = emptyMap(),
    custom: Map<String, String> = emptyMap(),
    punctuation: Set<String> = emptySet(),
    fallback: KokoroG2PFallback? = null
) = KokoroEnglishPhonemizer(
    lexicon = KokoroLexicon(lower = words, caseSensitive = caseSensitive),
    fallback = fallback,
    customLexicon = custom,
    allowedPunctuation = punctuation
)
