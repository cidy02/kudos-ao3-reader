package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mirrors `KudosTests/KokoroAneEnglishWeakFormTests.swift` (suite "Kokoro English the/to
 * sandhi"), case by case. `the` is the sentinel `ðX` so any `ði`/`ðə` proves the pass ran.
 */
class KokoroEnglishWeakFormTest {
    private val words = mapOf(
        "the" to "ðX",
        "to" to "tu",
        "book" to "bˈʊk",
        "apple" to "ˈæpəl",
        "go" to "ɡˈO",
        "eat" to "ˈit",
        "hour" to "ˈaʊɚ",
        "university" to "jˌunəvˈɜɹsəti",
        "yes" to "jˈɛs",
        "him" to "hˈɪm",
        "a" to "A"
    )

    private fun phonemize(
        text: String,
        recorder: FallbackRecorder,
        custom: Map<String, String> = emptyMap(),
        punctuation: Set<String> = emptySet()
    ) = phonemizer(words, custom = custom, punctuation = punctuation, fallback = recorder).phonemize(text)

    // theBookTakesTheSchwa
    @Test fun theBookTakesTheSchwa() {
        val recorder = FallbackRecorder()
        assertEquals("ðə bˈʊk", phonemize("the book", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // theAppleTakesTheVowelForm
    @Test fun theAppleTakesTheVowelForm() {
        val recorder = FallbackRecorder()
        assertEquals("ði ˈæpəl", phonemize("the apple", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // theHourTakesTheVowelForm
    @Test fun theHourTakesTheVowelForm() {
        val recorder = FallbackRecorder()
        assertEquals("ði ˈaʊɚ", phonemize("the hour", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // theUniversityTakesTheSchwa
    @Test fun theUniversityTakesTheSchwa() {
        val recorder = FallbackRecorder()
        assertEquals("ðə jˌunəvˈɜɹsəti", phonemize("the university", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // theAtEndOfInputTakesTheSchwa
    @Test fun theAtEndOfInputTakesTheSchwa() {
        val recorder = FallbackRecorder()
        assertEquals("ðə", phonemize("the", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // theWithTrailingCommaTakesTheSchwaEvenBeforeAVowel
    @Test fun theWithTrailingCommaTakesTheSchwaEvenBeforeAVowel() {
        val recorder = FallbackRecorder()
        assertEquals("ðə, ˈæpəl", phonemize("the, apple", recorder, punctuation = setOf(",")))
        assertTrue(recorder.words.isEmpty())
    }

    // capitalisedTheBehavesLikeThe
    @Test fun capitalisedTheBehavesLikeThe() {
        val recorder = FallbackRecorder()
        assertEquals("ðə bˈʊk", phonemize("The book", recorder))
        assertEquals("ði ˈæpəl", phonemize("The apple", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // allCapsTHEIsNotRewritten
    @Test fun allCapsTheIsNotRewritten() {
        val recorder = FallbackRecorder()
        assertEquals("ðX bˈʊk", phonemize("THE book", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // toGoTakesTheSchwa
    @Test fun toGoTakesTheSchwa() {
        val recorder = FallbackRecorder()
        assertEquals("tə ɡˈO", phonemize("to go", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // toEatTakesTheLaxVowel
    @Test fun toEatTakesTheLaxVowel() {
        val recorder = FallbackRecorder()
        assertEquals("tʊ ˈit", phonemize("to eat", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // toAtEndOfInputKeepsTheLexiconForm
    @Test fun toAtEndOfInputKeepsTheLexiconForm() {
        val recorder = FallbackRecorder()
        assertEquals("tu", phonemize("to", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // toWithTrailingCommaKeepsTheLexiconFormEvenBeforeAVowel
    @Test fun toWithTrailingCommaKeepsTheLexiconFormEvenBeforeAVowel() {
        val recorder = FallbackRecorder()
        assertEquals("tu, ˈit", phonemize("to, eat", recorder, punctuation = setOf(",")))
        assertTrue(recorder.words.isEmpty())
    }

    // capitalisedToBehavesLikeTo
    @Test fun capitalisedToBehavesLikeTo() {
        val recorder = FallbackRecorder()
        assertEquals("tə ɡˈO", phonemize("To go", recorder))
        assertEquals("tʊ ˈit", phonemize("To eat", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // allCapsTOIsNotRewritten
    @Test fun allCapsToIsNotRewritten() {
        val recorder = FallbackRecorder()
        assertEquals("tu ɡˈO", phonemize("TO go", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // indefiniteArticleIsNotRewritten
    @Test fun indefiniteArticleIsNotRewritten() {
        val recorder = FallbackRecorder()
        assertEquals("A bˈʊk", phonemize("a book", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // textWithNoTheOrToIsUnchanged
    @Test fun textWithNoTheOrToIsUnchanged() {
        val recorder = FallbackRecorder()
        assertEquals("jˈɛs hˈɪm bˈʊk ˈæpəl", phonemize("yes him book apple", recorder))
        assertTrue(recorder.words.isEmpty())
    }

    // aCustomPronunciationIsNotOverwritten
    @Test fun aCustomPronunciationIsNotOverwritten() {
        val recorder = FallbackRecorder()
        assertEquals("CUSTOM ˈæpəl", phonemize("to apple", recorder, custom = mapOf("to" to "CUSTOM")))
    }

    // aQuoteDoesNotHideTheFollowingVowel
    @Test fun aQuoteDoesNotHideTheFollowingVowel() {
        val recorder = FallbackRecorder()
        val actual = phonemize("to “apple”", recorder, punctuation = setOf("“", "”"))
        assertTrue("a quote must not end the vowel context, got $actual", actual.startsWith("tʊ"))
    }

    // aCommaDoesEndTheVowelContext
    @Test fun aCommaDoesEndTheVowelContext() {
        val recorder = FallbackRecorder()
        val actual = phonemize("to, apple", recorder, punctuation = setOf(","))
        assertTrue("a comma should leave the gold form, got $actual", actual.startsWith("tu,"))
    }
}
