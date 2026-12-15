package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Mirrors FluidAudio 0.15.6 `Tests/FluidAudioTests/TTS/KokoroAne/KokoroAneEnglishPhonemizerTests.swift`
 * (the upstream suite behind the iOS frontend), case by case. Each test names its Swift original.
 */
class KokoroEnglishPhonemizerTest {
    private val lexicon = mapOf(
        "'em" to "əm",
        "'til" to "tˈIl",
        "'twas" to "twˈɑz",
        "to" to "tu",
        "i" to "ˈI",
        "want" to "wˈɑnt",
        "go" to "ɡˈO",
        "hello" to "həlˈO",
        "there's" to "ðɛɹz",
        "world" to "wˈɜɹld",
        "us" to "ˌʌs"
    )

    private val caseSensitive = mapOf(
        "AI" to "ˈAˌI",
        "US" to "ˌʌs",
        "A" to "ˈA",
        "I" to "ˈI",
        "U" to "jˈu",
        "S" to "ˈɛs",
        "F" to "ˈɛf",
        "B" to "bˈi",
        "T" to "tˈi",
        "P" to "pˈi",
        "NASA" to "nˈæsə",
        "OK" to "ˌOkˈA"
    )

    private val punctuation = setOf(",", ".", "!", "?", ";", ":", "…")

    /** G2P stand-in that, like BART, gives `to` the stressed citation form. */
    private fun recorder() = FallbackRecorder { if (it == "to") "tˈO" else "<g2p:$it>" }

    private fun make(custom: Map<String, String> = emptyMap(), fallback: KokoroG2PFallback? = null) =
        phonemizer(lexicon, caseSensitive, custom, punctuation, fallback)

    // testFunctionWordToUsesLexiconWeakFormNotG2P. Upstream expects `tu`; Kudos patch 6 (the
    // `the`/`to` sandhi, KokoroEnglishWeakFormTest) then rewrites it before the consonant `ɡ`, and
    // that patched string is what iOS speaks. Kudos does not run the upstream suite.
    @Test fun functionWordToUsesLexiconWeakFormNotG2P() {
        val recorder = recorder()
        val result = make(fallback = recorder).phonemize("I want to go")
        assertEquals("ˈI wˈɑnt tə ɡˈO", result)
        assertFalse(result.contains("tˈO"))
        assertTrue(recorder.words.isEmpty())
    }

    // testUppercaseToStillResolvesWeakForm
    @Test fun uppercaseToStillResolvesWeakForm() {
        val recorder = recorder()
        assertEquals("tu", make(fallback = recorder).phonemize("TO"))
        assertTrue(recorder.words.isEmpty())
    }

    // testCaseSensitiveLexiconWinsForProperNouns
    @Test fun caseSensitiveLexiconWinsForProperNouns() {
        assertEquals("nˈæsə", make().phonemize("NASA"))
    }

    // testAIOverrideSpellsLetterNamesNotBlendedShape
    @Test fun aiOverrideSpellsLetterNamesNotBlendedShape() {
        assertEquals("ˈA ˈI", make().phonemize("AI"))
    }

    // testUSOverrideSpellsLetterNamesNotPronoun
    @Test fun usOverrideSpellsLetterNamesNotPronoun() {
        assertEquals("jˈu ˈɛs", make().phonemize("US"))
    }

    // testLowercaseUsStaysPronoun
    @Test fun lowercaseUsStaysPronoun() {
        assertEquals("ˌʌs", make().phonemize("us"))
    }

    // testUnknownAllCapsInitialismSpelledAsLetterNames
    @Test fun unknownAllCapsInitialismSpelledAsLetterNames() {
        val recorder = recorder()
        assertEquals("ˈɛf bˈi ˈI", make(fallback = recorder).phonemize("FBI"))
        assertEquals("ˈA tˈi pˈi", make(fallback = recorder).phonemize("ATP"))
        assertTrue(recorder.words.isEmpty())
    }

    // testKnownAcronymStaysLexiconBackedNotSpelled
    @Test fun knownAcronymStaysLexiconBackedNotSpelled() {
        assertEquals("ˌOkˈA", make().phonemize("OK"))
    }

    // testInitialismSpellOutFallsThroughToG2PWithoutLetterEntries
    @Test fun initialismSpellOutFallsThroughToG2PWithoutLetterEntries() {
        val recorder = recorder()
        val result = phonemizer(punctuation = punctuation, fallback = recorder).phonemize("FBI")
        assertEquals("<g2p:fbi>", result)
        assertEquals(listOf("fbi"), recorder.words)
    }

    // testOverrideFallsBackToLexiconWhenLettersMissing
    @Test fun overrideFallsBackToLexiconWhenLettersMissing() {
        val recorder = recorder()
        val result = phonemizer(caseSensitive = mapOf("US" to "ˌʌs"), punctuation = punctuation, fallback = recorder)
            .phonemize("US")
        assertEquals("ˌʌs", result)
        assertTrue(recorder.words.isEmpty())
    }

    // testLongAllCapsWordIsNotSpelledButReachesG2P
    @Test fun longAllCapsWordIsNotSpelledButReachesG2P() {
        val recorder = recorder()
        assertEquals("<g2p:abcdef>", make(fallback = recorder).phonemize("ABCDEF"))
        assertEquals(listOf("abcdef"), recorder.words)
    }

    // testOOVWordFallsBackToG2PWithNormalizedSpelling
    @Test fun oovWordFallsBackToG2PWithNormalizedSpelling() {
        val recorder = recorder()
        assertEquals("ˈI wˈɑnt <g2p:zorblax>", make(fallback = recorder).phonemize("I want Zorblax"))
        assertEquals(listOf("zorblax"), recorder.words)
    }

    // testCustomLexiconOverridesEverything
    @Test fun customLexiconOverridesEverything() {
        assertEquals("ˈI wˈɑnt tə ɡˈO", make(custom = mapOf("to" to "tə")).phonemize("I want to go"))
    }

    // testCustomLexiconExactSpellingBeatsLowercased
    @Test fun customLexiconExactSpellingBeatsLowercased() {
        val phonemizer = make(custom = mapOf("to" to "tə", "TO" to "tˈu"))
        assertEquals("tˈu", phonemizer.phonemize("TO"))
        assertEquals("tə", phonemizer.phonemize("to"))
    }

    // testSupportedPunctuationAttachesToPrecedingWord
    @Test fun supportedPunctuationAttachesToPrecedingWord() {
        assertEquals("həlˈO, wˈɜɹld!", make().phonemize("Hello, world!"))
    }

    // testUnsupportedPunctuationIsDropped
    @Test fun unsupportedPunctuationIsDropped() {
        assertEquals("həlˈO wˈɜɹld", make().phonemize("hello # world"))
    }

    // testApostropheWordsStayIntactForLexiconLookup
    @Test fun apostropheWordsStayIntactForLexiconLookup() {
        val result = phonemizer(words = mapOf("don't" to "dˈOnt"), punctuation = punctuation).phonemize("don't")
        assertEquals("dˈOnt", result)
    }

    // testSingleQuotesAreDelimitersNotPartOfLexiconKey
    @Test fun singleQuotesAreDelimitersNotPartOfLexiconKey() {
        val recorder = recorder()
        assertEquals("tu", make(fallback = recorder).phonemize("'to'"))
        assertTrue(recorder.words.isEmpty())
    }

    // testQuotedSentenceKeepsContractionsIntact
    @Test fun quotedSentenceKeepsContractionsIntact() {
        val recorder = recorder()
        assertEquals("ðɛɹz tu", make(fallback = recorder).phonemize("'there's to'"))
        assertTrue(recorder.words.isEmpty())
    }

    // testKnownLeadingApostropheWordsStayIntactForLexiconLookup
    @Test fun knownLeadingApostropheWordsStayIntactForLexiconLookup() {
        val recorder = recorder()
        assertEquals("twˈɑz əm tˈIl tu", make(fallback = recorder).phonemize("'twas 'em 'til 'to'"))
        assertTrue(recorder.words.isEmpty())
    }

    // testG2PNilSkipsWordButKeepsRest
    @Test fun g2pNilSkipsWordButKeepsRest() {
        val result = make(fallback = { if (it == "zzz") null else "x" }).phonemize("want zzz go")
        assertEquals("wˈɑnt ɡˈO", result)
    }

    // testG2PErrorPropagates
    @Test fun g2pErrorPropagates() {
        val boom = IllegalStateException("boom")
        try {
            make(fallback = { throw boom }).phonemize("Zorblax")
            fail("expected the fallback's exception")
        } catch (error: IllegalStateException) {
            assertSame(boom, error)
        }
    }

    // testEmptyInputThrows
    @Test(expected = KokoroG2PException::class)
    fun emptyInputThrows() {
        make(fallback = { null }).phonemize("   ")
    }

    // testNothingResolvedThrows
    @Test(expected = KokoroG2PException::class)
    fun nothingResolvedThrows() {
        make(fallback = { null }).phonemize("zzz")
    }

    // testSmartApostropheContractionStaysIntact
    @Test fun smartApostropheContractionStaysIntact() {
        val recorder = recorder()
        val result = phonemizer(words = mapOf("we're" to "wɪɹ"), punctuation = punctuation, fallback = recorder)
            .phonemize("we’re here")
        assertEquals("wɪɹ <g2p:here>", result)
        assertFalse(recorder.words.contains("re"))
    }

    // testNormalizeApostrophesFoldsTypographicForms
    @Test fun normalizeApostrophesFoldsTypographicForms() {
        assertEquals("we're", KokoroEnglishPhonemizer.normalizeApostrophes("we’re"))
        assertEquals("'tis", KokoroEnglishPhonemizer.normalizeApostrophes("‘tis"))
        assertEquals("we're", KokoroEnglishPhonemizer.normalizeApostrophes("weʼre"))
        assertEquals("plain", KokoroEnglishPhonemizer.normalizeApostrophes("plain"))
    }

    // testHyphenatedLexiconKeyResolvesWithHyphenIntact
    @Test fun hyphenatedLexiconKeyResolvesWithHyphenIntact() {
        val recorder = recorder()
        val result = phonemizer(words = mapOf("twenty-one" to "twˈɛntiwˈʌn"), punctuation = punctuation, fallback = recorder)
            .phonemize("twenty-one")
        assertEquals("twˈɛntiwˈʌn", result)
        assertTrue(recorder.words.isEmpty())
    }

    // testHyphenatedCompoundMissSplitsIntoParts
    @Test fun hyphenatedCompoundMissSplitsIntoParts() {
        val recorder = recorder()
        assertEquals("<g2p:tales> tu <g2p:amaze>", make(fallback = recorder).phonemize("tales-to-amaze"))
        assertEquals(listOf("tales", "amaze"), recorder.words)
    }

    // testHyphenatedCompoundFallsBackToWholeWordWhenPartUnresolved
    @Test fun hyphenatedCompoundFallsBackToWholeWordWhenPartUnresolved() {
        val result = make(fallback = { if (it == "zzz") null else "<g2p:$it>" }).phonemize("go-zzz")
        assertEquals("<g2p:gozzz>", result)
    }

    // testEmptyLexiconFallsBackToG2PForEveryWord. Upstream then expects the citation `tˈO`; with
    // the Kudos sandhi the G2P `to` is rewritten like a lexicon one (`<g2p:go>` starts with no
    // Misaki vowel before the consonant `p`), so iOS speaks `tə`.
    @Test fun emptyLexiconFallsBackToG2PForEveryWord() {
        val recorder = recorder()
        val result = phonemizer(punctuation = punctuation, fallback = recorder).phonemize("I want to go")
        assertEquals(listOf("i", "want", "to", "go"), recorder.words)
        assertEquals("<g2p:i> <g2p:want> tə <g2p:go>", result)
    }

    // Android only: no fallback at all behaves like a G2P that returns nil for every word.
    @Test fun missingFallbackSkipsUnknownWords() {
        assertEquals("wˈɑnt ɡˈO", make().phonemize("want zzz go"))
    }

    // Android only: the observer sees exactly the words handed to G2P (iOS setNeuralFallbackObserver).
    @Test fun fallbackObserverSeesOnlyGuessedWords() {
        val seen = mutableListOf<String>()
        val phonemizer = KokoroEnglishPhonemizer(
            KokoroLexicon(lexicon, caseSensitive), { "<g2p:$it>" }, fallbackObserver = { seen += it }
        )
        phonemizer.phonemize("I want Zorblax and FBI")
        assertEquals(listOf("zorblax", "and"), seen)
    }

    // Android only: a combining accent stays inside its word, as a Swift Character keeps it.
    @Test fun combiningMarksStayInsideTheWord() {
        val recorder = recorder()
        make(fallback = recorder).phonemize("café go")
        assertEquals(listOf("café"), recorder.words)
    }

    // Android only: withCustomLexicon swaps corrections without touching the rest.
    @Test fun withCustomLexiconReplacesOnlyTheCorrections() {
        val base = make()
        val corrected = base.withCustomLexicon(mapOf("NASA" to "CUSTOM"))
        assertEquals("nˈæsə", base.phonemize("NASA"))
        assertEquals("CUSTOM", corrected.phonemize("NASA"))
    }

    // Android only: punctuation from a vocab follows iOS's rule (not letter, digit or whitespace).
    @Test fun punctuationFromVocabKeepsOnlyMarks() {
        val keys = listOf(";", ":", ",", ".", "!", "?", "—", "…", "\"", "(", ")", "“", "”", " ", "ˈ", "ˌ", "ː", "a", "ɡ", "1")
        assertEquals(
            setOf(";", ":", ",", ".", "!", "?", "—", "…", "\"", "(", ")", "“", "”"),
            KokoroEnglishPhonemizer.punctuationFromVocab(keys)
        )
    }
}
