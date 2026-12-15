package io.github.cidy02.kudos.reader.speech.kokoro

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** FluidAudio `KokoroAneManager.runChain`'s inputs, with a fake model in place of ONNX Runtime. */
class KokoroV1SynthesizerTest {
    private val vocab = KokoroVocab.parse("""{"a": 43, "b": 44, " ": 16, ".": 4}""")

    /** Row r of the table is filled with r, so the row chosen shows in the style it hands over. */
    private val voice = KokoroVoiceStyle(FloatArray(10 * 4) { (it / 4).toFloat() }, columns = 4)

    private class RecordingModel : KokoroInference {
        val calls = mutableListOf<Triple<LongArray, FloatArray, Float>>()
        var closed = false
        override fun run(paddedTokens: LongArray, style: FloatArray, speed: Float): FloatArray {
            calls += Triple(paddedTokens, style, speed)
            return FloatArray(paddedTokens.size) { 0.5f }
        }
        override fun close() { closed = true }
    }

    @Test fun piecesBecomePaddedIdsWithTheStyleRowForTheirTokenCount() {
        val model = RecordingModel()
        val synthesizer = KokoroV1Synthesizer(vocab, KokoroPhonemizer { it }, model)
        val piece = synthesizer.pieces("ab ba.").single()
        val audio = synthesizer.synthesize(piece, voice, 1.25f)

        val (tokens, style, speed) = model.calls.single()
        assertArrayEquals(longArrayOf(0, 43, 44, 16, 44, 43, 4, 0), tokens)
        // Six tokens: row 5 (FluidAudio `phonemeCount - 1`).
        assertArrayEquals(floatArrayOf(5f, 5f, 5f, 5f), style, 0f)
        assertEquals(1.25f, speed)
        assertEquals(8, audio.size)
    }

    @Test fun symbolsOutsideTheVocabularyDoNotCountTowardTheRow() {
        val synthesizer = KokoroV1Synthesizer(vocab, KokoroPhonemizer { it }, RecordingModel())
        val input = synthesizer.input(KokoroUtteranceSplitter.Piece("x", "a?b!"), voice)!!
        assertEquals(2, input.tokenCount)
        assertArrayEquals(floatArrayOf(1f, 1f, 1f, 1f), input.style, 0f)
    }

    @Test fun aLongerInputThanTheTableHasRowsUsesTheLastRow() {
        val synthesizer = KokoroV1Synthesizer(vocab, KokoroPhonemizer { it }, RecordingModel())
        val input = synthesizer.input(KokoroUtteranceSplitter.Piece("x", "a".repeat(50)), voice)!!
        assertArrayEquals(floatArrayOf(9f, 9f, 9f, 9f), input.style, 0f)
    }

    @Test fun nothingSayableRunsNoModel() {
        val model = RecordingModel()
        val synthesizer = KokoroV1Synthesizer(vocab, KokoroPhonemizer { it }, model)
        assertEquals(0, synthesizer.synthesize(KokoroUtteranceSplitter.Piece("x", "?!"), voice, 1f).size)
        assertTrue(model.calls.isEmpty())
    }

    @Test fun speedIsClampedToKokorosRange() {
        // iOS `CoreMLKokoroTTSService.setRate`: `max(0.5, min(2.0, rate))`.
        assertEquals(0.5f, KokoroV1Synthesizer.clampSpeed(0.1f))
        assertEquals(2.0f, KokoroV1Synthesizer.clampSpeed(3f))
        assertEquals(1.0f, KokoroV1Synthesizer.clampSpeed(Float.NaN))
        assertEquals(1.1f, KokoroV1Synthesizer.clampSpeed(1.1f))
    }

    @Test fun closingTheSynthesizerClosesTheModel() {
        val model = RecordingModel()
        KokoroV1Synthesizer(vocab, KokoroPhonemizer { it }, model).close()
        assertTrue(model.closed)
    }
}
