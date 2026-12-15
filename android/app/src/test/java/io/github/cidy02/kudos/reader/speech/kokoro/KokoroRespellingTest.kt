package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.KokoroInlinePronunciation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors `KudosTests/KokoroRespellingTests.swift` (suite "Kokoro respelling"), case by case. */
class KokoroRespellingTest {
    private val table = mapOf("her" to "hɜɹ", "my" to "mˈI", "oh" to "O", "nee" to "ni", "an" to "ˈæn", "na" to "nə")
    private val phonemize: (String) -> String? = { table[it] }

    // capitalisedSyllableTakesPrimaryStress
    @Test fun capitalisedSyllableTakesPrimaryStress() {
        assertEquals("hɜɹmˈIOni", KokoroRespelling.ipa("her-MY-oh-nee", phonemize))
    }

    // syllableStressIsStrippedBeforeReassembly
    @Test fun syllableStressIsStrippedBeforeReassembly() {
        val ipa = KokoroRespelling.ipa("AN-na", phonemize)
        assertEquals("ˈænnə", ipa)
        assertEquals(1, ipa!!.count { it == KokoroRespelling.PRIMARY_STRESS })
    }

    // allCapitalsMeansNoMarkedStress
    @Test fun allCapitalsMeansNoMarkedStress() {
        val ipa = KokoroRespelling.ipa("AN-NA", phonemize)
        assertEquals("ænnə", ipa)
        assertFalse(ipa!!.contains(KokoroRespelling.PRIMARY_STRESS))
    }

    // stressIndexIsNilWhenNothingIsCapitalised
    @Test fun stressIndexIsNullWhenNothingIsCapitalised() {
        assertNull(KokoroRespelling.stressedIndex(listOf("her", "my")))
        assertEquals(1, KokoroRespelling.stressedIndex(listOf("her", "MY")))
        assertNull(KokoroRespelling.stressedIndex(listOf("HER", "MY")))
    }

    // emptyAndMalformedInputIsHandled
    @Test fun emptyAndMalformedInputIsHandled() {
        assertNull(KokoroRespelling.ipa("", phonemize))
        assertNull(KokoroRespelling.ipa("---", phonemize))
        assertEquals("hɜɹmI", KokoroRespelling.ipa("her--my-", phonemize))
    }

    // unresolvableSyllablesAreSkipped
    @Test fun unresolvableSyllablesAreSkipped() {
        assertEquals("hɜɹni", KokoroRespelling.ipa("her-zzz-nee", phonemize))
    }

    // nothingResolvableReturnsNil
    @Test fun nothingResolvableReturnsNull() {
        assertNull(KokoroRespelling.ipa("zzz-qqq", phonemize))
    }

    // ipaIsRecognisedAndNotTreatedAsRespelling
    @Test fun ipaIsRecognisedAndNotTreatedAsRespelling() {
        assertTrue(KokoroRespelling.looksLikeIpa("hɜɹmˈIəni"))
        assertTrue(KokoroRespelling.looksLikeIpa("mˈI"))
        assertFalse(KokoroRespelling.looksLikeIpa("her-MY-oh-nee"))
        assertFalse(KokoroRespelling.looksLikeIpa("anna"))
    }

    // stressIsPlacedBeforeTheVowelNotTheSyllable
    @Test fun stressIsPlacedBeforeTheVowelNotTheSyllable() {
        assertEquals("wˈɑnt", KokoroRespelling.stressing("wɑnt"))
        assertEquals("ˈæn", KokoroRespelling.stressing("æn"))
        assertEquals("stɹ", KokoroRespelling.stressing("stɹ"))
    }

    // Android only: the phonemizer overload runs each syllable through the whole frontend and
    // skips one that throws (iOS `try?` around `manager.phonemes(for:)`).
    @Test fun phonemizerOverloadSkipsFailedSyllables() {
        val phonemizer = phonemizer(mapOf("her" to "hɜɹ", "my" to "mˈI"))
        assertEquals("hɜɹmˈI", KokoroRespelling.ipa("her-zzz-MY", phonemizer))
    }
}

/**
 * Mirrors `KudosTests/KokoroInlinePronunciationTests.swift` against Android's existing
 * `KokoroInlinePronunciation` (reader/speech/KokoroPronunciationStore.kt), which the settings
 * editor already uses for paste and copy. Cases the older Android test did not cover.
 */
class KokoroInlinePronunciationParityTest {
    private fun entries(text: String) = KokoroInlinePronunciation.entries(text)

    // parsesASingleEntry
    @Test fun parsesASingleEntry() = assertEquals(listOf("Worcester" to "wˈʊstəɹ"), entries("[Worcester](/wˈʊstəɹ/)"))

    // parsesEntriesEmbeddedInOtherText
    @Test fun parsesEntriesEmbeddedInOtherText() {
        val text = "Corrections for this fandom:\n[Aziraphale](/ˈæzɪɹəfeɪl/) — the angel\n[Crowley](/kɹˈoʊli/), the other one"
        assertEquals(listOf("Aziraphale", "Crowley"), entries(text).map { it.first })
    }

    // toleratesWhitespaceInsideTheBrackets
    @Test fun toleratesWhitespaceInsideTheBrackets() = assertEquals(listOf("Liv" to "lˈɪv"), entries("[ Liv ] ( / lˈɪv / )"))

    // adjacentBracketsBindToTheNearestPair
    @Test fun adjacentBracketsBindToTheNearestPair() = assertEquals(listOf("b" to "x"), entries("[a][b](/x/)"))

    // anUnterminatedEntryDoesNotSwallowTheRest
    @Test fun anUnterminatedEntryDoesNotSwallowTheRest() =
        assertEquals(listOf("Liv"), entries("[broken](/oops [Liv](/lˈɪv/)").map { it.first })

    // rejectsMalformedAndEmptyForms
    @Test fun rejectsMalformedAndEmptyForms() {
        for (text in listOf("", "[Worcester]", "[Worcester](wˈʊstəɹ)", "[](//)", "[Worcester](//)")) {
            assertTrue(text, entries(text).isEmpty())
        }
    }

    // ordinaryProseIsNotNotation (Android has no looksLikeInlineNotation; it is entries().isNotEmpty())
    @Test fun ordinaryProseIsNotNotation() {
        assertTrue(entries("She [sic] walked away (quickly).").isEmpty())
        assertTrue(entries("[Liv](/lˈɪv/)").isNotEmpty())
    }

    // renderingRoundTrips
    @Test fun renderingRoundTrips() {
        val corrections = linkedMapOf("Tobio" to "tˈoʊbioʊ", "Oikawa" to "ɔɪkˈɑwə")
        assertEquals(corrections.toList(), entries(KokoroInlinePronunciation.text(corrections)))
    }

    // duplicatesArePreservedForTheCallerToResolve
    @Test fun duplicatesArePreservedForTheCallerToResolve() =
        assertEquals(listOf("a", "b"), entries("[Sam](/a/)\n[Sam](/b/)").map { it.second })
}
