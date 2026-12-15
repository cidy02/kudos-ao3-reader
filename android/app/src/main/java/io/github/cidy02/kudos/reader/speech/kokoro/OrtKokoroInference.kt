package io.github.cidy02.kudos.reader.speech.kokoro

import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import java.io.File
import java.nio.FloatBuffer
import java.nio.IntBuffer
import java.nio.LongBuffer

/**
 * [KokoroInference] on ONNX Runtime's CPU provider (`com.microsoft.onnxruntime:onnxruntime-android`,
 * MIT). The only file that touches ONNX Runtime types: ONNX Runtime is a compile-only dependency
 * of the shipping build (see KokoroEngineSwitch), so nothing may load this class there, and the
 * unit tests never do.
 *
 * Two intra-op threads, as the sherpa-onnx engine was configured (`numThreads = 2`). Not
 * thread-safe: the controller runs one synthesis at a time under its engine lock.
 */
internal class OrtKokoroInference(model: File, threads: Int = 2) : KokoroInference {
    private val environment = OrtEnvironment.getEnvironment()
    private val session: OrtSession
    private val tokensInput: String
    private val intSpeed: Boolean

    init {
        val options = OrtSession.SessionOptions()
        try {
            options.setIntraOpNumThreads(threads)
            options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            session = environment.createSession(model.absolutePath, options)
        } finally {
            options.close()
        }
        val inputs = session.inputInfo
        // Older exports name it "tokens", newer ones "input_ids" (kokoro-onnx `_tokens_input`).
        tokensInput = if ("input_ids" in inputs) "input_ids" else "tokens"
        require(tokensInput in inputs && "style" in inputs && "speed" in inputs) {
            "Kokoro model inputs are not tokens/style/speed"
        }
        intSpeed = (inputs.getValue("speed").info as? TensorInfo)?.type == OnnxJavaType.INT32
    }

    override fun run(paddedTokens: LongArray, style: FloatArray, speed: Float): FloatArray {
        val tokens = OnnxTensor.createTensor(environment, LongBuffer.wrap(paddedTokens), longArrayOf(1, paddedTokens.size.toLong()))
        val styleTensor = OnnxTensor.createTensor(environment, FloatBuffer.wrap(style), longArrayOf(1, style.size.toLong()))
        val speedTensor = if (intSpeed) {
            // kokoro-onnx `_speed_value`: an integer graph gets the speed rounded, at least 1.
            OnnxTensor.createTensor(environment, IntBuffer.wrap(intArrayOf(maxOf(1, Math.round(speed)))), longArrayOf(1))
        } else {
            OnnxTensor.createTensor(environment, FloatBuffer.wrap(floatArrayOf(speed)), longArrayOf(1))
        }
        try {
            session.run(mapOf(tokensInput to tokens, "style" to styleTensor, "speed" to speedTensor)).use { result ->
                val audio = result.get(0) as OnnxTensor
                val buffer = audio.floatBuffer
                return FloatArray(buffer.remaining()).also { buffer.get(it) }
            }
        } finally {
            tokens.close()
            styleTensor.close()
            speedTensor.close()
        }
    }

    override fun close() {
        session.close()
    }
}
