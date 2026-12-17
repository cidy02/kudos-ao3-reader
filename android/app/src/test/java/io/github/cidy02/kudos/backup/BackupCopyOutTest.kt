package io.github.cidy02.kudos.backup

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * DATA-8 second review: a finished export copied out to the user's document. A copy that fails after
 * the document was opened removes it, so no truncated archive is left under the user's chosen name
 * (iOS's exporter writes the whole file or nothing).
 */
class BackupCopyOutTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test
    fun aCompleteCopyKeepsTheDocument() {
        val source = temporary.newFile().apply { writeBytes(ByteArray(200_000) { it.toByte() }) }
        val target = ByteArrayOutputStream()
        var discarded = false

        BackupStagingFiles.copyOut(source, open = { target }, discard = { discarded = true })

        assertFalse(discarded)
        assertArrayEquals(source.readBytes(), target.toByteArray())
    }

    @Test
    fun aCopyThatFailsPartWayRemovesTheDocument() {
        val source = temporary.newFile().apply { writeBytes(ByteArray(300_000)) }
        var written = 0
        val failing = object : OutputStream() {
            override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)
            override fun write(b: ByteArray, off: Int, len: Int) {
                if (written > 100_000) throw IOException("No space left on the provider")
                written += len
            }
        }
        var discarded = 0

        assertThrows(IOException::class.java) {
            BackupStagingFiles.copyOut(source, open = { failing }, discard = { discarded++ })
        }
        assertEquals(1, discarded)
    }

    @Test
    fun aDocumentThatFailsToCommitOnCloseIsRemoved() {
        val source = temporary.newFile().apply { writeBytes(ByteArray(10)) }
        val failsOnClose = object : OutputStream() {
            override fun write(b: Int) = Unit
            override fun close() = throw IOException("Upload failed")
        }
        var discarded = false

        assertThrows(IOException::class.java) {
            BackupStagingFiles.copyOut(source, open = { failsOnClose }, discard = { discarded = true })
        }
        assertTrue(discarded)
    }

    @Test
    fun aDocumentThatCannotBeOpenedIsLeftAlone() {
        val source = temporary.newFile()
        var discarded = false

        assertThrows(IOException::class.java) {
            BackupStagingFiles.copyOut(source, open = { null }, discard = { discarded = true })
        }
        assertFalse(discarded)
    }

    @Test
    fun aDiscardThatFailsStillReportsTheCopyError() {
        val source = temporary.newFile().apply { writeBytes(ByteArray(10)) }
        val failing = object : OutputStream() {
            override fun write(b: Int) = throw IOException("copy failed")
            override fun write(b: ByteArray, off: Int, len: Int) = throw IOException("copy failed")
        }

        val error = assertThrows(IOException::class.java) {
            BackupStagingFiles.copyOut(source, open = { failing }, discard = { throw IllegalStateException("gone") })
        }
        assertEquals("copy failed", error.message)
    }
}
