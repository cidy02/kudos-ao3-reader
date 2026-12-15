package io.github.cidy02.kudos.reader.speech.kokoro

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class KokoroVoiceStyleTest {
    /** FluidAudio `KokoroAneVoicePack.slice(for:)`: `max(min(phonemeCount - 1, 509), 0)`. */
    @Test fun rowIsTokenCountLessOneClampedToTheTable() {
        assertEquals(0, KokoroVoiceStyle.rowIndex(0, 510))
        assertEquals(0, KokoroVoiceStyle.rowIndex(1, 510))
        assertEquals(41, KokoroVoiceStyle.rowIndex(42, 510))
        assertEquals(509, KokoroVoiceStyle.rowIndex(510, 510))
        assertEquals(509, KokoroVoiceStyle.rowIndex(900, 510))
    }

    @Test fun readsLittleEndianRowsAndTakesTheRowCountFromTheFile() {
        val rows = 3
        val columns = 4
        val buffer = ByteBuffer.allocate(rows * columns * 4).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until rows * columns) buffer.putFloat(i.toFloat())
        val style = KokoroVoiceStyle.fromBytes(buffer.array(), columns)
        assertEquals(3, style.rows)
        assertArrayEquals(floatArrayOf(0f, 1f, 2f, 3f), style.row(1), 0f)
        assertArrayEquals(floatArrayOf(4f, 5f, 6f, 7f), style.row(2), 0f)
        assertArrayEquals(floatArrayOf(8f, 9f, 10f, 11f), style.row(99), 0f)
    }

    @Test fun aShippedVoiceIs510RowsOf256() {
        val style = KokoroVoiceStyle.fromBytes(ByteArray(522_240))
        assertEquals(KokoroVoiceStyle.ROWS, style.rows)
        assertEquals(256, style.row(100).size)
    }

    @Test(expected = IllegalArgumentException::class)
    fun aPartialRowIsRefused() {
        KokoroVoiceStyle.fromBytes(ByteArray(256 * 4 + 4))
    }
}
