package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/** No iOS test covers FluidAudio's `KokoroAneVocab`; these pin its `encode` and Kokoro's Python reference. */
class KokoroVocabTest {
    // A slice of Kokoro v1.0's real vocabulary (kokoro-onnx config.json).
    private val vocab = KokoroVocab.parse(
        """{"vocab": {";": 1, ".": 4, " ": 16, "̃": 17, "h": 50, "l": 54, "O": 31, "ə": 83, "ˈ": 156}, "n_token": 178}"""
    )

    @Test fun symbolsOutsideTheVocabularyAreDroppedAndOrderKept() {
        // "x" and "!" are not in this slice: dropped, as `filter(lambda i: i is not None, …)`.
        assertArrayEquals(longArrayOf(50, 83, 54, 156, 31, 4), vocab.tokenize("həxlˈO!."))
    }

    @Test fun encodePadsWithTokenZeroAtBothEnds() {
        // FluidAudio `KokoroAneVocab.encode` and kokoro-onnx `[[0, *tokens, 0]]`.
        assertArrayEquals(longArrayOf(0, 50, 83, 0), vocab.encode(longArrayOf(50, 83)))
        assertArrayEquals(longArrayOf(0, 0), vocab.encode(longArrayOf()))
    }

    @Test fun combiningTildeIsItsOwnSymbolAsInPython() {
        // U+0303 is a vocabulary entry; walking grapheme clusters would fold it into the "ə".
        assertArrayEquals(longArrayOf(83, 17), vocab.tokenize("ə̃"))
    }

    @Test fun readsTheBareTableTheyPackCarriesAndSkipsMultiSymbolKeys() {
        val bare = KokoroVocab.parse("""{"a": 43, "ab": 99, "": 3, "b": 44}""")
        assertEquals(2, bare.size)
        assertArrayEquals(longArrayOf(43, 44), bare.tokenize("ab"))
    }

    @Test(expected = IllegalArgumentException::class)
    fun anEmptyVocabularyIsRefused() {
        KokoroVocab.parse("{}")
    }
}
