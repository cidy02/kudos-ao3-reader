package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors `KudosTests/KokoroAneEnglishPossessiveTests.swift` (suite "Kokoro English possessive
 * allomorphs"), case by case.
 */
class KokoroEnglishPossessiveTest {
    private val words = mapOf(
        "pat" to "pˈæt",
        "alice" to "ˈælɪs",
        "anna" to "ˈɑnə",
        "mitch" to "mˈɪʧ",
        "ridge" to "ɹˈɪʤ",
        "james" to "ʤˈAmz",
        "cecil" to "sˈɛsəl",
        "cecil's" to "Q",
        "wasn't" to "wˈʌzənt",
        "don't" to "dˈOnt",
        "he's" to "hiz",
        "he" to "hˈi"
    )

    private fun phonemize(text: String, recorder: FallbackRecorder) =
        phonemizer(words, fallback = recorder).phonemize(text)

    // voicelessStemTakesS
    @Test fun voicelessStemTakesS() {
        val recorder = FallbackRecorder()
        assertEquals("pˈæts", phonemize("Pat's", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // sibilantStemTakesEpentheticVowel
    @Test fun sibilantStemTakesEpentheticVowel() {
        val recorder = FallbackRecorder()
        assertEquals("ˈælɪsᵻz", phonemize("Alice's", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // vowelStemTakesZ
    @Test fun vowelStemTakesZ() {
        val recorder = FallbackRecorder()
        assertEquals("ˈɑnəz", phonemize("Anna's", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // affricateStemTakesEpentheticVowel
    @Test fun affricateStemTakesEpentheticVowel() {
        val recorder = FallbackRecorder()
        assertEquals("mˈɪʧᵻz", phonemize("Mitch's", recorder))
        assertEquals("ɹˈɪʤᵻz", phonemize("Ridge's", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // capitalisationDoesNotChangeTheAllomorph
    @Test fun capitalisationDoesNotChangeTheAllomorph() {
        val recorder = FallbackRecorder()
        assertEquals("ˈɑnəz", phonemize("Anna's", recorder))
        assertEquals("ˈɑnəz", phonemize("anna's", recorder))
        assertEquals("ˈɑnəz", phonemize("ANNA'S", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // unknownStemFallsThroughToG2PWithTheWholeToken
    @Test fun unknownStemFallsThroughToG2PWithTheWholeToken() {
        val recorder = FallbackRecorder()
        assertEquals("<g2p:liv's>", phonemize("Liv's", recorder))
        assertEquals(listOf("liv's"), recorder.words)
    }

    // lexiconPossessiveIsReturnedAsIs
    @Test fun lexiconPossessiveIsReturnedAsIs() {
        val recorder = FallbackRecorder()
        val actual = phonemize("Cecil's", recorder)
        assertEquals("Q", actual)
        assertNotEquals("sˈɛsəlz", actual)
        assertTrue(recorder.words.isEmpty())
    }

    // apostropheOnlyPossessiveIsNotDerived
    @Test fun apostropheOnlyPossessiveIsNotDerived() {
        val recorder = FallbackRecorder()
        assertEquals("ʤˈAmz", phonemize("James", recorder))
        val apostropheOnly = phonemize("James'", recorder)
        assertEquals("ʤˈAmz", apostropheOnly)
        assertEquals("ʤˈAmzᵻz", phonemize("James's", recorder))
        assertFalse(apostropheOnly.contains("ᵻ"))
        assertTrue(recorder.words.isEmpty())
    }

    // contractionsStillResolveFromTheLexicon
    @Test fun contractionsStillResolveFromTheLexicon() {
        val recorder = FallbackRecorder()
        assertEquals("wˈʌzənt", phonemize("wasn't", recorder))
        assertEquals("dˈOnt", phonemize("don't", recorder))
        val hes = phonemize("he's", recorder)
        assertEquals("hiz", hes)
        assertNotEquals("hˈiz", hes)
        assertTrue(recorder.words.isEmpty())
    }
}
