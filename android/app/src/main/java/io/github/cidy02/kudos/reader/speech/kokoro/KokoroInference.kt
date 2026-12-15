package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * One Kokoro v1.0 forward pass, kept behind an interface so the runner is tested without a model
 * or ONNX Runtime ([OrtKokoroInference] is the real one).
 *
 * The v1.0 ONNX graph (kokoro-onnx release `model-files-v1.0`, `kokoro-v1.0.int8.onnx`; read
 * with onnxruntime 1.32 on 2026-12-15) takes:
 * - `tokens`: int64 `[1, T]`, the phoneme ids with a 0 before and after (`[0, *ids, 0]`);
 * - `style`: float `[1, 256]`, one row of the voice's table;
 * - `speed`: float `[1]`;
 * and returns `audio`: float `[N]`, mono PCM at 24 kHz. Other exports name the first input
 * `input_ids` or take an int32 `speed` (kokoro-onnx's v1.1-zh); [OrtKokoroInference] accepts both.
 */
interface KokoroInference : AutoCloseable {
    /** [paddedTokens] already carries BOS and EOS; [style] is 256 floats. */
    fun run(paddedTokens: LongArray, style: FloatArray, speed: Float): FloatArray

    override fun close() = Unit

    companion object {
        const val SAMPLE_RATE = 24_000
    }
}
