package io.github.cidy02.kudos.reader.speech.kokoro

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * One voice's style table: `rows × 256` little-endian fp32, the pack's `<voice>.bin`. This is the
 * layout FluidAudio's `KokoroAneVoicePack` reads (`[510, 256]`, 522,240 bytes) and the layout of
 * each array in kokoro-onnx's `voices-v1.0.bin` (`(510, 1, 256)`), so the row count is read from
 * the file rather than assumed.
 */
class KokoroVoiceStyle(private val values: FloatArray, val columns: Int = COLUMNS) {
    init {
        require(columns > 0 && values.isNotEmpty() && values.size % columns == 0) {
            "Kokoro voice table is not a whole number of $columns-wide rows"
        }
    }

    val rows: Int get() = values.size / columns

    /**
     * The style vector for an utterance of [tokenCount] phoneme tokens (BOS/EOS not counted):
     * row `clamp(tokenCount - 1, 0, rows - 1)`. iOS: FluidAudio `KokoroAneVoicePack.slice(for:)`
     * (`max(min(phonemeCount - 1, 509), 0)`); hexgrad's `pack[len(ps) - 1]` and kokoro-onnx's
     * `_style_for` agree. sherpa-onnx's Kokoro runner indexes row `tokenCount` instead.
     */
    fun row(tokenCount: Int): FloatArray {
        val row = rowIndex(tokenCount, rows)
        return values.copyOfRange(row * columns, (row + 1) * columns)
    }

    companion object {
        const val COLUMNS = 256
        const val ROWS = 510

        fun rowIndex(tokenCount: Int, rows: Int): Int = (tokenCount - 1).coerceIn(0, rows - 1)

        fun fromBytes(bytes: ByteArray, columns: Int = COLUMNS): KokoroVoiceStyle {
            require(bytes.size % Float.SIZE_BYTES == 0) { "Kokoro voice file is not whole floats" }
            val floats = FloatArray(bytes.size / Float.SIZE_BYTES)
            ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(floats)
            return KokoroVoiceStyle(floats, columns)
        }

        fun load(file: File): KokoroVoiceStyle = fromBytes(file.readBytes())
    }
}
