package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore
import io.github.cidy02.kudos.reader.speech.PronunciationCorrections
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android-only: Misaki JSON loading (iOS reads FluidAudio's preprocessed cache instead), the
 * ARPABET map for the fallback model, and how pronunciation corrections reach the phonemizer.
 * Fixtures are invented words in Misaki's format, not Misaki data.
 */
class KokoroLexiconTest {
    private val gold = """
        {
          "zorb": "zˈɔɹb",
          "the": "ði",
          "Quillon": "kwˈɪlən",
          "blen": {"DEFAULT": "blˈɛn", "NOUN": null, "VERB": "blɛn"},
          "FTZ": "ˌɛftˌizˈi",
          "x": "ˈɛks",
          "gone": null,
          "nodefault": {"NOUN": "nˈO"}
        }
    """.trimIndent()

    private val silver = """
        {
          "zorb": "WRONG",
          "plimth": "plˈɪmθ",
          "Quillon": "WRONG"
        }
    """.trimIndent()

    private fun load() = KokoroLexicon.fromMisaki(gold.byteInputStream(), silver.byteInputStream())

    @Test fun goldWinsOverSilverAndSilverFillsGaps() {
        val lexicon = load()
        assertEquals("zˈɔɹb", lexicon.lower["zorb"])
        assertEquals("plˈɪmθ", lexicon.lower["plimth"])
        assertEquals("kwˈɪlən", lexicon.caseSensitive["Quillon"])
    }

    @Test fun posEntriesTakeTheirDefaultReadingAndNullsAreSkipped() {
        val lexicon = load()
        assertEquals("blˈɛn", lexicon.lower["blen"])
        assertNull(lexicon.lower["gone"])
        assertNull(lexicon.lower["nodefault"])
    }

    @Test fun keysSplitByCaseAndGrowLikeMisaki() {
        val lexicon = load()
        // grow_dictionary: `zorb` also answers `Zorb`; `Quillon` also answers `quillon`.
        assertEquals("zˈɔɹb", lexicon.caseSensitive["Zorb"])
        assertEquals("kwˈɪlən", lexicon.lower["quillon"])
        // All-caps and one-letter keys are not grown.
        assertEquals("ˌɛftˌizˈi", lexicon.caseSensitive["FTZ"])
        assertNull(lexicon.lower["ftz"])
        assertNull(lexicon.caseSensitive["X"])
        assertEquals("ˈɛks", lexicon.lower["x"])
    }

    @Test fun grownKeysNeverOverwriteRealOnes() {
        val grown = KokoroLexicon.grow(mapOf("Bath" to "CAPITAL", "bath" to "lower"))
        assertEquals("lower", grown["bath"])
        assertEquals("CAPITAL", grown["Bath"])
    }

    @Test fun loadsFromFiles() {
        val folder = Files.createTempDirectory("misaki").toFile()
        try {
            val goldFile = File(folder, "us_gold.json").apply { writeText(gold) }
            val lexicon = KokoroLexicon.fromMisaki(goldFile)
            assertEquals("zˈɔɹb", lexicon.lower["zorb"])
            assertNull(lexicon.lower["plimth"])
        } finally {
            folder.deleteRecursively()
        }
    }

    @Test fun phonemizerReadsAMisakiLexicon() {
        val recorder = FallbackRecorder()
        val result = KokoroEnglishPhonemizer(load(), recorder).phonemize("Quillon zorbs the plimth, FTZ")
        assertEquals("kwˈɪlən zˈɔɹbz ðə plˈɪmθ ˌɛftˌizˈi", result)
        assertTrue(recorder.words.isEmpty())
    }

    @Test fun filteringToAVocabDropsUnknownCharactersAndEmptiedEntries() {
        val lexicon = KokoroLexicon(lower = mapOf("ab" to "aXb", "x" to "XX"), caseSensitive = mapOf("A" to "a"))
            .filteredTo(setOf("a", "b"))
        assertEquals("ab", lexicon.lower["ab"])
        assertFalse(lexicon.lower.containsKey("x"))
        assertEquals("a", lexicon.caseSensitive["A"])
    }

    // ARPABET from the fallback model.
    @Test fun arpabetMapsToMisakiWithStressBeforeTheVowel() {
        assertEquals("həlˈO", ArpabetToMisaki.convert("HH AH0 L OW1"))
        assertEquals("wˈɑnt", ArpabetToMisaki.convert("W AA1 N T"))
        assertEquals("bˈʌtəɹ", ArpabetToMisaki.convert("B AH1 T ER0"))
        assertEquals("ʧˈɜɹʧ", ArpabetToMisaki.convert("CH ER1 CH"))
        assertEquals("ʤˈAmz", ArpabetToMisaki.convert("JH EY1 M Z"))
        assertEquals("ðˈIˌWj", ArpabetToMisaki.convert("dh ay1 aw2 y"))
        assertEquals("ɡˈYŋ", ArpabetToMisaki.convert("G OY1 NG"))
    }

    @Test fun arpabetRejectsUnknownPhonesAndEmptyInput() {
        assertNull(ArpabetToMisaki.convert("HH XX1"))
        assertNull(ArpabetToMisaki.convert("   "))
    }

    @Test fun arpabetFallbackPlugsIntoThePhonemizer() {
        val fallback = KokoroG2PFallback { word -> if (word == "zyx") ArpabetToMisaki.convert("Z IH1 K S") else null }
        assertEquals("zˈɪks", KokoroEnglishPhonemizer(KokoroLexicon.EMPTY, fallback).phonemize("Zyx"))
    }

    // Pronunciation corrections (READ-8).
    private val corrections = PronunciationCorrections(
        global = mapOf("Liv" to "lˈɪv", "Sam" to "sˈæm"),
        fandoms = mapOf("Fandom" to mapOf("Sam" to "FANDOM")),
        works = mapOf("42" to mapOf("Sam" to "WORK"))
    )

    @Test fun correctionsMergeWorkOverFandomOverGlobal() {
        assertEquals("sˈæm", KokoroCustomLexicon.resolve(corrections).lexicon["Sam"])
        assertEquals("FANDOM", KokoroCustomLexicon.resolve(corrections, fandom = "Fandom").lexicon["Sam"])
        assertEquals("WORK", KokoroCustomLexicon.resolve(corrections, "Fandom", "42").lexicon["Sam"])
    }

    @Test fun revisionCoversKeysAndValues() {
        val base = KokoroCustomLexicon.revision(mapOf("Liv" to "lˈɪv"))
        assertEquals(64, base.length)
        assertEquals(base, KokoroCustomLexicon.revision(linkedMapOf("Liv" to "lˈɪv")))
        assertNotEquals(base, KokoroCustomLexicon.revision(mapOf("Liv" to "lˈiv")))
        assertNotEquals(base, KokoroCustomLexicon.revision(mapOf("liv" to "lˈɪv")))
        // Order-independent: sorted by key before hashing.
        assertEquals(
            KokoroCustomLexicon.revision(linkedMapOf("a" to "1", "b" to "2")),
            KokoroCustomLexicon.revision(linkedMapOf("b" to "2", "a" to "1"))
        )
        // SHA-256 of the empty string for no corrections.
        assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", KokoroCustomLexicon.revision(emptyMap()))
    }

    @Test fun correctionsAreTierOneAndKeepTheirCase() {
        val lexicon = KokoroLexicon(lower = mapOf("liv" to "LEXICON", "sam" to "LEXICON"))
        val phonemizer = KokoroEnglishPhonemizer(lexicon, null)
            .withCustomLexicon(KokoroCustomLexicon.resolve(corrections).lexicon)
        // Exact spelling first; lower-case `liv` has no correction and stays the lexicon word.
        assertEquals("lˈɪv sˈæm", phonemizer.phonemize("Liv Sam"))
        assertEquals("LEXICON", phonemizer.phonemize("liv"))
    }

    @Test fun storeFeedsTheCustomLexiconAndAnUnreadableFileReadsAsEmpty() {
        val folder = Files.createTempDirectory("pronunciations").toFile()
        try {
            val store = KokoroPronunciationStore(folder)
            store.setOverride("Liv", "lˈɪv")
            assertEquals(mapOf("Liv" to "lˈɪv"), KokoroCustomLexicon.resolve(store).lexicon)
            store.file.writeText("{broken")
            assertTrue(KokoroCustomLexicon.resolve(store).lexicon.isEmpty())
            assertEquals("{broken", store.file.readText())
        } finally {
            folder.deleteRecursively()
        }
    }
}
