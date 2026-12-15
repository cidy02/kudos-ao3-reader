package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors `KudosTests/KokoroAneEnglishPhonemizerTests.swift`
 * (suite "Kokoro English fanfic recoveries"), case by case.
 */
class KokoroEnglishRecoveryTest {
    private val words = mapOf(
        "don't" to "dˈOnt",
        "i'm" to "aɪm",
        "you're" to "jʊɹ",
        "he's" to "hiz",
        "c'mon" to "kəmˈɑn",
        "ain't" to "ˈeɪnt",
        "yes" to "jˈɛs",
        "yay" to "jˈA",
        "him" to "hˈɪm",
        "you" to "jˈu",
        "me" to "mˈi",
        "cant" to "kˈænt",
        "can't" to "kˈɑnt",
        "beer" to "bˈɪɹ",
        "p's" to "pˈiz",
        "b's" to "bˈiz",
        "i" to "ˈI",
        "l" to "ˈɛl",
        "xi" to "zˈaɪ",
        "good" to "ɡˈʊd", "god" to "ɡˈɑd",
        "soon" to "sˈun", "son" to "sˈʌn",
        "all" to "ˈɔl", "al" to "ˈæl"
    )

    private val letters = mapOf(
        "A" to "ˈA", "C" to "sˈi", "D" to "dˈi", "E" to "ˈi", "F" to "ˈɛf", "G" to "dʒˈi",
        "H" to "ˈAtʃ", "I" to "ˈI", "M" to "ˈɛm", "N" to "ˈɛn", "O" to "ˈO", "P" to "pˈi",
        "R" to "ˈɑɹ", "S" to "ˈɛs", "T" to "tˈi", "U" to "jˈu", "B" to "bˈi", "L" to "ˈɛl",
        "V" to "vˈi", "X" to "ˈɛks", "Y" to "wˈaɪ"
    )

    private fun phonemize(text: String, recorder: FallbackRecorder) =
        phonemizer(words, letters, fallback = recorder).phonemize(text)

    // strippedContractionsResolveAsContractionsNotLetterNames
    @Test fun strippedContractionsResolveAsContractionsNotLetterNames() {
        val recorder = FallbackRecorder()
        val cases = listOf("DONT" to "don't", "IM" to "i'm", "YOURE" to "you're", "HES" to "he's", "CMON" to "c'mon", "AINT" to "ain't")
        for ((token, contraction) in cases) {
            val recovered = phonemize(token, recorder)
            assertEquals("$token should read as $contraction", phonemize(contraction, recorder), recovered)
            assertFalse("$token must not be spelled as letter names ($recovered)", recovered.contains(" "))
        }
        assertTrue("contractions must not reach G2P: ${recorder.words}", recorder.words.isEmpty())
    }

    // lowercaseStrippedContractionAlsoRecovers
    @Test fun lowercaseStrippedContractionAlsoRecovers() {
        val recorder = FallbackRecorder()
        assertEquals("dˈOnt", phonemize("dont", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // elongatedWordsResolveToTheBaseWord
    @Test fun elongatedWordsResolveToTheBaseWord() {
        val recorder = FallbackRecorder()
        val cases = listOf("YESSS" to "yes", "YAYYY" to "yay", "HIMMM" to "him", "YOUU" to "you", "MEE" to "me")
        for ((token, base) in cases) {
            val recovered = phonemize(token, recorder)
            assertEquals("$token should read as $base", phonemize(base, recorder), recovered)
            assertFalse(recovered.contains(" "))
        }
        assertTrue("de-elongated words must not reach G2P: ${recorder.words}", recorder.words.isEmpty())
    }

    // lowercaseElongationAlsoRecovers
    @Test fun lowercaseElongationAlsoRecovers() {
        val recorder = FallbackRecorder()
        assertEquals("jˈɛs", phonemize("yesss", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // genuineInitialismsStillSpellAsLetterNames
    @Test fun genuineInitialismsStillSpellAsLetterNames() {
        val recorder = FallbackRecorder()
        val cases = listOf("PDF" to "pˈi dˈi ˈɛf", "TG" to "tˈi dʒˈi", "DNA" to "dˈi ˈɛn ˈA", "TV" to "tˈi vˈi")
        for ((token, expected) in cases) assertEquals(token, expected, phonemize(token, recorder))
        assertTrue("initialisms must not reach G2P: ${recorder.words}", recorder.words.isEmpty())
    }

    // cantStaysTheOrdinaryWordNotTheContraction
    @Test fun cantStaysTheOrdinaryWordNotTheContraction() {
        val recorder = FallbackRecorder()
        val result = phonemize("cant", recorder)
        assertEquals("kˈænt", result)
        assertNotEquals(phonemize("can't", recorder), result)
        assertTrue(recorder.words.isEmpty())
    }

    // beerIsUnchangedByDeElongation
    @Test fun beerIsUnchangedByDeElongation() {
        val recorder = FallbackRecorder()
        assertEquals("bˈɪɹ", phonemize("beer", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // singleLetterPluralsAreNotTreatedAsContractions
    @Test fun singleLetterPluralsAreNotTreatedAsContractions() {
        val recorder = FallbackRecorder()
        for (token in listOf("PS", "BS")) {
            val actual = phonemize(token, recorder)
            assertTrue("$token must stay letter-spelled, not become a plural ($actual)", actual.contains(" "))
        }
    }

    // romanNumeralsAreNotDeElongated
    @Test fun romanNumeralsAreNotDeElongated() {
        val recorder = FallbackRecorder()
        for (token in listOf("II", "III", "XXXII", "LL")) {
            val actual = phonemize(token, recorder)
            assertTrue("$token is a numeral and must stay letter-spelled ($actual)", actual.contains(" "))
        }
    }

    // guardsDoNotBlockGenuineRecoveries
    @Test fun guardsDoNotBlockGenuineRecoveries() {
        val recorder = FallbackRecorder()
        assertEquals(phonemize("yes", recorder), phonemize("YESSS", recorder))
        assertEquals(phonemize("me", recorder), phonemize("MEE", recorder))
    }

    // elongationDoesNotFlattenAWordsOwnDoubleLetter
    @Test fun elongationDoesNotFlattenAWordsOwnDoubleLetter() {
        val recorder = FallbackRecorder()
        for ((token, word) in listOf("GOODD" to "good", "SOONN" to "soon", "ALLL" to "all")) {
            assertEquals("$token should read as $word", phonemize(word, recorder), phonemize(token, recorder))
        }
    }

    // hyphenDoesNotSmuggleALetterPluralPastTheGuard
    @Test fun hyphenDoesNotSmuggleALetterPluralPastTheGuard() {
        val recorder = FallbackRecorder()
        assertNotEquals(phonemize("p's", recorder), phonemize("P-S", recorder))
    }

    // decoratedRomanNumeralsStayNumerals
    @Test fun decoratedRomanNumeralsStayNumerals() {
        val recorder = FallbackRecorder()
        assertNotEquals(phonemize("xi", recorder), phonemize("XXX-II", recorder))
    }

    // veryLongTokensSkipTheApostropheSearch
    @Test fun veryLongTokensSkipTheApostropheSearch() {
        val recorder = FallbackRecorder()
        val keysmash = "asdfghjkl".repeat(12)
        val actual = phonemize(keysmash, recorder)
        assertTrue("long token should reach G2P, got $actual", actual.contains("<g2p:"))
        assertEquals(listOf(keysmash), recorder.words)
    }
}
