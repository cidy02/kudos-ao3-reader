package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * iOS `CoreMLKokoroTTSService.prepareClip`'s splitting (no iOS unit test covers it directly;
 * `ReaderSpeechTuningTests` pins its threshold, 400). The fake phonemizer returns the text, so
 * phoneme counts are character counts.
 */
class KokoroUtteranceSplitterTest {
    private val identity = KokoroPhonemizer { it }
    private fun splitter(threshold: Int, phonemizer: KokoroPhonemizer = identity) =
        KokoroUtteranceSplitter(phonemizer, threshold)

    @Test fun shippedThresholdAndModelLimitMatchIOS() {
        // ReaderSpeechTuningTests: `tuning.splitThreshold == 400`; FluidAudio `maxPhonemeLength` 510.
        assertEquals(400, KokoroUtteranceSplitter.SPLIT_THRESHOLD)
        assertEquals(510, KokoroUtteranceSplitter.MODEL_LIMIT)
    }

    @Test fun aStretchWithinTheThresholdIsOnePiece() {
        val pieces = splitter(400).split("  Short and sweet.  ")
        assertEquals(listOf(KokoroUtteranceSplitter.Piece("Short and sweet.", "Short and sweet.")), pieces)
    }

    @Test fun overTheThresholdItHalvesAtTheMiddleSentenceFirst() {
        val text = "Aaaa bbbb cc. Dddd eeee ff. Gggg hhhh ii."
        val pieces = splitter(20).split(text).map { it.text }
        assertEquals(listOf("Aaaa bbbb cc.", "Dddd eeee ff.", "Gggg hhhh ii."), pieces)
    }

    @Test fun oneLongSentenceHalvesAtItsMiddleWord() {
        val text = "aaaa bbbb cccc dddd eeee ffff gggg hhhh"
        val pieces = splitter(20).split(text).map { it.text }
        assertEquals(listOf("aaaa bbbb cccc dddd", "eeee ffff gggg hhhh"), pieces)
        assertEquals(text, pieces.joinToString(" "))
    }

    @Test fun noSentenceOrWordToCutOnHalvesTheRawText() {
        val text = "abcdefghijklmnopqrstuvwxyz0123456789"
        val pieces = splitter(20).split(text).map { it.text }
        assertEquals(listOf("abcdefghijklmnopqr", "stuvwxyz0123456789"), pieces)
    }

    @Test fun textWithNoPhonemesIsSkipped() {
        val silentDigits = KokoroPhonemizer { text -> text.filter { !it.isDigit() } }
        assertEquals(emptyList<KokoroUtteranceSplitter.Piece>(), splitter(400, silentDigits).split("12345"))
        assertEquals(emptyList<KokoroUtteranceSplitter.Piece>(), splitter(400).split("   "))
    }

    @Test fun phonemesThatCannotBeCutByTextStillStayWithinTheModelLimit() {
        // One character that phonemizes to 1,200 symbols: nothing in the text to halve.
        val explosive = KokoroPhonemizer { "ab. cd, ef gh ".repeat(100) }
        val pieces = splitter(400, explosive).split("x")
        assertTrue(pieces.size > 1)
        pieces.forEach { assertTrue(it.phonemes.length in 1..510) }
    }

    @Test fun phonemeLimitCutsAtSentenceThenClauseThenSpaceThenAnywhere() {
        // kokoro-onnx `split_phonemes`' boundary order, punctuation staying with the text before it.
        assertEquals(
            listOf("aaa.", "bbb,", "ccc", "ddd"),
            KokoroUtteranceSplitter.limitPhonemes("aaa. bbb, ccc ddd", 5)
        )
        assertEquals(listOf("abcde", "fghij", "kl"), KokoroUtteranceSplitter.limitPhonemes("abcdefghijkl", 5))
        assertEquals(listOf("ab cd"), KokoroUtteranceSplitter.limitPhonemes(" ab cd ", 5))
    }

    @Test fun aLongChapterNeverHandsTheModelMoreThanItsLimit() {
        val text = (1..200).joinToString(" ") { "Sentence number $it goes on for a little while." }
        val pieces = splitter(KokoroUtteranceSplitter.SPLIT_THRESHOLD).split(text)
        pieces.forEach { assertTrue(it.phonemes.length <= KokoroUtteranceSplitter.SPLIT_THRESHOLD) }
        assertEquals(text, pieces.joinToString(" ") { it.text })
    }
}
