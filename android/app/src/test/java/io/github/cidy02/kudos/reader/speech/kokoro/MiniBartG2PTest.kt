package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MiniBartG2PTest {
    private fun misaki(arpabet: String) = ArpabetToMisaki.convert(arpabet.split(' '))

    /** Expected strings are Misaki's us_gold entries for the same words. */
    @Test fun arpabetBecomesMisakiWithTheStressBeforeTheVowel() {
        assertEquals("həlˈO", misaki("HH AH0 L OW1"))
        assertEquals("θˈɔt", misaki("TH AO1 T"))
        assertEquals("fˈɑðəɹ", misaki("F AA1 DH ER0"))
        assertEquals("bˈɜɹd", misaki("B ER1 D"))
        assertEquals("ʧˈIld", misaki("CH AY1 L D"))
        assertEquals("ˌæntˈi", misaki("AE2 N T IY1"))
    }

    @Test fun anythingThatIsNotArpabetIsNotSpoken() {
        // KOKORO-G2P's table also takes the non-CMUdict AX; an unknown phone is refused.
        assertNull(misaki("HH XX0 L OW1"))
        assertNull(misaki("h ə l"))
        assertNull(ArpabetToMisaki.convert(emptyList()))
        assertNull(ArpabetToMisaki.convert(listOf(" ")))
    }

    /** A fake two-step model: ids 3, 4 and then end of sequence (2). */
    private val symbols = mapOf(3L to "HH", 4L to "AY1")
    private val tokenizer = object : MiniBartG2P.Tokenizer {
        override val decoderStartId = 0L
        override val eosId = 2L
        override fun encode(word: String) = word.map { it.code.toLong() }.toLongArray()
        override fun decode(ids: LongArray) = ids.map { symbols.getValue(it) }
    }

    private fun logitsFor(next: Int) = FloatArray(6).also { it[next] = 1f }

    @Test fun greedyDecodingReadsUntilTheEndToken() {
        val seen = mutableListOf<List<Long>>()
        val g2p = MiniBartG2P(tokenizer, { encoder, decoder ->
            seen += decoder.toList()
            assertEquals(listOf(104L, 105L), encoder.toList())
            logitsFor(listOf(3, 4, 2)[decoder.size - 1])
        })
        assertEquals("hˈI", g2p.phonemes(" hi "))
        assertEquals(listOf(listOf(0L), listOf(0L, 3L), listOf(0L, 3L, 4L)), seen)
    }

    @Test fun aDecodeThatNeverEndsOrAnEmptyWordGivesNothing() {
        val endless = MiniBartG2P(tokenizer, { _, _ -> logitsFor(3) }, maxOutputTokens = 8)
        assertNull(endless.phonemes("hi"))
        assertNull(endless.phonemes("   "))
        assertNull(MiniBartG2P(tokenizer, { _, _ -> FloatArray(0) }).phonemes("hi"))
    }
}
