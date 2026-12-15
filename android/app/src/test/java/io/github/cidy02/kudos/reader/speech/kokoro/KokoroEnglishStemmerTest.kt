package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors `KudosTests/KokoroAneEnglishStemmerTests.swift` (suite "Kokoro English inflection
 * stemmers"), case by case.
 */
class KokoroEnglishStemmerTest {
    private val words = mapOf(
        "cat" to "kˈæt",
        "bus" to "bˈʌs",
        "dog" to "dˈɔɡ",
        "company" to "kˈʌmpəni",
        "that" to "ðˈæt",
        "anna" to "ˈɑnə",
        "character" to "kˈɛɹəktɚ",
        "characters" to "Q",
        "ask" to "ˈæsk",
        "need" to "nˈid",
        "open" to "ˈOpən",
        "notice" to "nˈOɾəs",
        "wait" to "wˈAt",
        "want" to "wˈɑnt",
        "walk" to "wˈɔk",
        "make" to "mˈAk",
        "run" to "ɹˈʌn",
        "panic" to "pˈænɪk",
        "sit" to "sˈɪt"
    )

    private fun check(text: String, expected: String) {
        val recorder = FallbackRecorder()
        assertEquals(expected, phonemizer(words, fallback = recorder).phonemize(text))
        assertTrue("$text must not reach G2P: ${recorder.words}", recorder.words.isEmpty())
    }

    // voicelessStemTakesS
    @Test fun voicelessStemTakesS() = check("cats", "kˈæts")

    // sibilantEsTakesEpentheticVowel
    @Test fun sibilantEsTakesEpentheticVowel() = check("buses", "bˈʌsᵻz")

    // voicedStemTakesZ
    @Test fun voicedStemTakesZ() = check("dogs", "dˈɔɡz")

    // iesRewritesToY
    @Test fun iesRewritesToY() = check("companies", "kˈʌmpəniz")

    // thatsTakesSFromThat
    @Test fun thatsTakesSFromThat() = check("that's", "ðˈæts")

    // possessiveStillDerivesFromStemS
    @Test fun possessiveStillDerivesFromStemS() = check("Anna's", "ˈɑnəz")

    // voicelessEdTakesT
    @Test fun voicelessEdTakesT() = check("asked", "ˈæskt")

    // dFinalEdTakesEpentheticVowel
    @Test fun dFinalEdTakesEpentheticVowel() = check("needed", "nˈidᵻd")

    // otherwiseEdTakesD
    @Test fun otherwiseEdTakesD() = check("opened", "ˈOpənd")

    // noticedKeepsStemFlapAndAddsT
    @Test fun noticedKeepsStemFlapAndAddsT() = check("noticed", "nˈOɾəst")

    // tFinalStemAfterTausTakesFlap
    @Test fun tFinalStemAfterTausTakesFlap() {
        check("waited", "wˈAɾᵻd")
        assertFalse(phonemizer(words).phonemize("waited").contains("tᵻ"))
    }

    // tFinalStemOtherwiseTakesEpenthetic
    @Test fun tFinalStemOtherwiseTakesEpenthetic() {
        check("wanted", "wˈɑntᵻd")
        assertFalse(phonemizer(words).phonemize("wanted").contains("ɾ"))
    }

    // plainIngAppendsIng
    @Test fun plainIngAppendsIng() = check("walking", "wˈɔkɪŋ")

    // eDropIngRestoresE
    @Test fun eDropIngRestoresE() = check("making", "mˈAkɪŋ")

    // doubledConsonantIngDropsTheDouble
    @Test fun doubledConsonantIngDropsTheDouble() = check("running", "ɹˈʌnɪŋ")

    // ckingIngDropsCk
    @Test fun ckingIngDropsCk() = check("panicking", "pˈænɪkɪŋ")

    // sittingTakesFlapIng
    @Test fun sittingTakesFlapIng() {
        check("sitting", "sˈɪɾɪŋ")
        assertFalse(phonemizer(words).phonemize("sitting").contains("tɪŋ"))
    }

    // unknownStemFallsThroughToG2PWithTheWholeToken
    @Test fun unknownStemFallsThroughToG2PWithTheWholeToken() {
        val recorder = FallbackRecorder()
        val phonemizer = phonemizer(words, fallback = recorder)
        assertEquals("<g2p:blorps>", phonemizer.phonemize("blorps"))
        assertEquals("<g2p:fnorded>", phonemizer.phonemize("fnorded"))
        assertEquals("<g2p:xyzzying>", phonemizer.phonemize("xyzzying"))
        assertEquals(listOf("blorps", "fnorded", "xyzzying"), recorder.words)
    }

    // lexiconInflectedFormIsReturnedAsIs
    @Test fun lexiconInflectedFormIsReturnedAsIs() {
        val recorder = FallbackRecorder()
        val actual = phonemizer(words, fallback = recorder).phonemize("characters")
        assertEquals("Q", actual)
        assertNotEquals("kˈɛɹəktɚz", actual)
        assertTrue(recorder.words.isEmpty())
    }
}
