package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors FluidAudio 0.15.6 `Tests/FluidAudioTests/TTS/Shared/EnglishTextNormalizerTests.swift`
 * and `EnglishInitialismsTests.swift`, case by case, plus the number words they rely on.
 */
class KokoroEnglishTextNormalizerTest {
    private fun normalize(text: String) = KokoroEnglishTextNormalizer.normalize(text)

    // testCardinalInteger
    @Test fun cardinalInteger() {
        assertEquals("I am twenty six years old.", normalize("I am 26 years old."))
        assertEquals("one hundred", normalize("100"))
    }

    // testOrdinal
    @Test fun ordinal() {
        assertEquals("Today is June thirteenth.", normalize("Today is June 13th."))
        assertEquals("the twenty first", normalize("the 21st"))
    }

    // testDecimal
    @Test fun decimal() {
        assertEquals("The score is three point one four.", normalize("The score is 3.14."))
        assertEquals("zero point five", normalize("0.5"))
    }

    // testLeadingZeroDigitString
    @Test fun leadingZeroDigitString() {
        assertEquals("Agent zero zero seven", normalize("Agent 007"))
    }

    // testTwelveHourMeridiemTime
    @Test fun twelveHourMeridiemTime() {
        assertEquals("The current time is one forty nine p m.", normalize("The current time is 1:49 PM."))
        assertEquals("one forty nine p m", normalize("1:49 p.m."))
        assertEquals("meet at nine o'clock a m", normalize("meet at 9:00 AM"))
        assertEquals("three oh five p m", normalize("3:05 pm"))
    }

    // testDecadeForms
    @Test fun decadeForms() {
        assertEquals("in the seventeen seventies it began", normalize("in the 1770s it began"))
        assertEquals("the nineteen nineties", normalize("the 1990s"))
        assertEquals("the twenty twenties", normalize("the 2020s"))
        assertEquals("the nineteen hundreds", normalize("the 1900s"))
        assertEquals("the two thousands", normalize("the 2000s"))
        assertEquals("music from the nineties", normalize("music from the '90s"))
        assertEquals("the eighties sound", normalize("the 80s sound"))
    }

    // testDecadeTrailingPunctuationPreserved
    @Test fun decadeTrailingPunctuationPreserved() {
        assertEquals("born in the nineteen eighties.", normalize("born in the 1980s."))
    }

    // testNonZeroDecadeUnchanged
    @Test fun nonZeroDecadeUnchanged() {
        assertEquals("1995s", normalize("1995s"))
    }

    // testAllZeroDecadeUnchanged
    @Test fun allZeroDecadeUnchanged() {
        assertEquals("music from the '00s", normalize("music from the '00s"))
        assertEquals("the 00s", normalize("the 00s"))
    }

    // testBareYear
    @Test fun bareYear() {
        assertEquals("it began in seventeen seventy", normalize("it began in 1770"))
        assertEquals("the year twenty twenty six", normalize("the year 2026"))
        assertEquals("back in nineteen oh five", normalize("back in 1905"))
        assertEquals("since two thousand five", normalize("since 2005"))
        assertEquals("in two thousand", normalize("in 2000"))
    }

    // testFourDigitOutsideYearRangeUsesCardinal
    @Test fun fourDigitOutsideYearRangeUsesCardinal() {
        assertEquals("two thousand one hundred", normalize("2100"))
        assertEquals("nine thousand nine hundred ninety nine", normalize("9999"))
    }

    // testMultipleFormsInOneSentence
    @Test fun multipleFormsInOneSentence() {
        assertEquals(
            "At one forty nine p m on the thirteenth I scored three point one four in twenty six tries.",
            normalize("At 1:49 PM on the 13th I scored 3.14 in 26 tries.")
        )
    }

    // testVersionStringUnchanged
    @Test fun versionStringUnchanged() = assertEquals("Install 1.2.3 now", normalize("Install 1.2.3 now"))

    // testGroupedNumberUnchanged
    @Test fun groupedNumberUnchanged() = assertEquals("It costs 1,234 dollars", normalize("It costs 1,234 dollars"))

    // testEmbeddedDigitsUnchanged
    @Test fun embeddedDigitsUnchanged() = assertEquals("word26 and 26word", normalize("word26 and 26word"))

    // testLooseColonNumberUnchanged
    @Test fun looseColonNumberUnchanged() = assertEquals("ratio 1:49 here", normalize("ratio 1:49 here"))

    // testInvalidTimeUnchanged
    @Test fun invalidTimeUnchanged() = assertEquals("1:99 PM", normalize("1:99 PM"))

    // testTwentyFourHourTimeUnchanged
    @Test fun twentyFourHourTimeUnchanged() {
        assertEquals("13:49", normalize("13:49"))
        assertEquals("13:49 PM", normalize("13:49 PM"))
    }

    // testInvalidOrdinalSuffixUnchanged
    @Test fun invalidOrdinalSuffixUnchanged() {
        assertEquals("1th", normalize("1th"))
        assertEquals("2th", normalize("2th"))
    }

    // testTrailingSentencePunctuationPreserved
    @Test fun trailingSentencePunctuationPreserved() {
        assertEquals("I scored twenty six.", normalize("I scored 26."))
        assertEquals("pi is three point one four, roughly", normalize("pi is 3.14, roughly"))
    }

    // testDecimalNotConfusedWithVersionPrefix
    @Test fun decimalNotConfusedWithVersionPrefix() = assertEquals("v3.14.2", normalize("v3.14.2"))

    // testNoDigitsIsUnchanged
    @Test fun noDigitsIsUnchanged() = assertEquals("Hello world", normalize("Hello world"))

    // testEmptyStringIsUnchanged
    @Test fun emptyStringIsUnchanged() = assertEquals("", normalize(""))

    // Number words: Foundation `.spellOut` (ICU en %spellout-numbering) shapes.
    @Test fun cardinalWordsMatchFoundationSpellOut() {
        assertEquals("zero", KokoroNumberReader.cardinal(0))
        assertEquals("forty-two", KokoroNumberReader.cardinal(42))
        assertEquals("one hundred one", KokoroNumberReader.cardinal(101))
        assertEquals("one thousand one hundred", KokoroNumberReader.cardinal(1100))
        assertEquals(
            "one million two hundred thirty-four thousand five hundred sixty-seven",
            KokoroNumberReader.cardinal(1_234_567)
        )
        assertEquals(
            "nine hundred ninety-nine quadrillion nine hundred ninety-nine trillion nine hundred ninety-nine billion " +
                "nine hundred ninety-nine million nine hundred ninety-nine thousand nine hundred ninety-nine",
            KokoroNumberReader.cardinal(999_999_999_999_999_999)
        )
        assertNull(KokoroNumberReader.cardinal(1_000_000_000_000_000_000))
    }

    // Beyond what words exist for, and past 64 bits, digits stay as written (iOS: overflow, then
    // the digit check refuses the spelling).
    @Test fun hugeNumbersAreLeftAsDigits() {
        assertEquals("1000000000000000000", normalize("1000000000000000000"))
        assertEquals("99999999999999999999", normalize("99999999999999999999"))
    }

    @Test fun ordinalWordsFollowTheInterpreter() {
        assertEquals("zeroth", KokoroNumberReader.ordinal(0))
        assertEquals("twentieth", KokoroNumberReader.ordinal(20))
        assertEquals("twenty-second", KokoroNumberReader.ordinal(22))
        assertEquals("one hundredth", KokoroNumberReader.ordinal(100))
        assertEquals("one hundred eleventh", KokoroNumberReader.ordinal(111))
        assertEquals("one hundred thirteenth", KokoroNumberReader.ordinal(113))
        assertEquals("ninety-ninth", KokoroNumberReader.ordinal(99))
        assertEquals("one thousandth", KokoroNumberReader.ordinal(1000))
    }

    // Deliberate difference: iOS's fallback interpreter says `twelveth`; its NeMo pass, which is
    // what iOS actually speaks for `112th`, says `twelfth`.
    @Test fun twelveTakesTwelfth() {
        assertEquals("one hundred twelfth", KokoroNumberReader.ordinal(112))
        assertEquals("the one hundred twelfth", normalize("the 112th"))
    }

    // The number pass runs before words are split, as KokoroAneManager.phonemes(for:) does.
    @Test fun phonemizeReadsNumbersAsWords() {
        val recorder = FallbackRecorder()
        val words = mapOf("twenty" to "twˈɛnti", "six" to "sˈɪks", "point" to "pˈYnt", "one" to "wˈʌn", "four" to "fˈɔɹ")
        val result = phonemizer(words, fallback = recorder).phonemize("26 1.4")
        assertEquals("twˈɛnti sˈɪks wˈʌn pˈYnt fˈɔɹ", result)
        assertTrue(recorder.words.isEmpty())
    }

    // EnglishInitialismsTests.testCandidateLengthRange
    @Test fun candidateLengthRange() {
        assertTrue(KokoroEnglishInitialisms.isCandidate("FBI"))
        assertTrue(KokoroEnglishInitialisms.isCandidate("US"))
        assertTrue(KokoroEnglishInitialisms.isCandidate("ABCDE"))
        assertFalse(KokoroEnglishInitialisms.isCandidate("A"))
        assertFalse(KokoroEnglishInitialisms.isCandidate("ABCDEF"))
    }

    // EnglishInitialismsTests.testCandidateRejectsNonStrictAllCaps
    @Test fun candidateRejectsNonStrictAllCaps() {
        assertFalse(KokoroEnglishInitialisms.isCandidate("MP3"))
        assertFalse(KokoroEnglishInitialisms.isCandidate("iOS"))
        assertFalse(KokoroEnglishInitialisms.isCandidate("A-B"))
        assertFalse(KokoroEnglishInitialisms.isCandidate("ÉÀ"))
    }

    private val letters = mapOf("F" to "ˈɛf", "B" to "bˈi", "I" to "ˈI")

    // EnglishInitialismsTests.testSpellJoinsLetterNamesWithSpaces
    @Test fun spellJoinsLetterNamesWithSpaces() {
        assertEquals("ˈɛf bˈi ˈI", KokoroEnglishInitialisms.spell("FBI") { letters[it] })
    }

    // EnglishInitialismsTests.testSpellReturnsNilWhenAnyLetterMissing
    @Test fun spellReturnsNullWhenAnyLetterMissing() {
        assertNull(KokoroEnglishInitialisms.spell("FXB") { letters[it] })
    }

    // EnglishInitialismsTests.testSpellHonorsCustomRenderAndSeparator
    @Test fun spellHonorsCustomRenderAndSeparator() {
        assertEquals("[ˈɛf]-[bˈi]", KokoroEnglishInitialisms.spell("FB", "-", { "[$it]" }) { letters[it] })
    }

    // EnglishInitialismsTests.testLetterNameOverridesAreUppercaseOnly
    @Test fun letterNameOverridesAreUppercaseOnly() {
        assertTrue("AI" in KokoroEnglishInitialisms.letterNameOverrides)
        assertTrue("US" in KokoroEnglishInitialisms.letterNameOverrides)
        assertFalse("ai" in KokoroEnglishInitialisms.letterNameOverrides)
        assertFalse("us" in KokoroEnglishInitialisms.letterNameOverrides)
    }
}
