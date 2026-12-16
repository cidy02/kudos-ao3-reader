package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.files.WorkFileStore
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class WorkConversionRecordTest {
    @Test fun aRecordWithoutAConversionDateCannotClaimToBeNewer() {
        val undated = """{"converterVersion":10,"format":"html","originalFileName":"story.html"}"""
        assertNull(WorkConversionRecord.decode(undated.encodeToByteArray()))
    }

    @Test fun onlyOlderAndroidStampsAreStale() {
        assertFalse(WorkConversionRecord.isStale(null))
        val local = WorkConversionRecord(format = "plainText", originalFileName = "story.txt", converterPlatform = "android")
        assertFalse(local.isStale)
        assertTrue(local.copy(converterVersion = 0).isStale)
        assertFalse(local.copy(converterVersion = WorkConversionRecord.CURRENT_VERSION + 1).isStale)
        val ios = WorkConversionRecord.decode("""{"converterVersion":999,"format":"pdf","originalFileName":"story.pdf","convertedAt":0}""".encodeToByteArray())!!
        assertFalse("Android must not judge iOS's converter scale", ios.isStale)
        assertFalse(ios.copy(converterVersion = 0).isStale)
        assertFalse(local.copy(converterPlatform = "ios", converterVersion = 0).isStale)
        assertFalse(local.copy(converterPlatform = "other", converterVersion = 0).isStale)
        assertFalse(WorkConversionRecord.isStale(WorkConversionRecord.decode("invalid".encodeToByteArray())))
    }

    // READ-3 changed HTML, text and ZIP output but not PDF's, so only those offer a rebuild.
    @Test fun onlyFormatsWhoseOutputChangedAfterTheStampAreStale() {
        fun record(format: String, version: Int) =
            WorkConversionRecord(version, format, "story", converterPlatform = "android")
        for (format in listOf("html", "plainText", "zip")) {
            assertTrue(format, record(format, 2).isStale)
            assertFalse(format, record(format, 3).isStale)
        }
        assertFalse(record("pdf", 2).isStale)
        assertTrue(record("pdf", 1).isStale)
        assertTrue(record("somethingNew", WorkConversionRecord.CURRENT_VERSION - 1).isStale)
        assertFalse(WorkConversionRecord(2, "html", "story.html", converterPlatform = "ios").isStale)
    }

    @Test fun sidecarRoundTripsBesideTheOriginalWithSwiftsDateShape() = runBlocking {
        val root = Files.createTempDirectory("conversion-stamp")
        try {
            val id = "5b00abcd-0000-4000-8000-00000000000a"
            val files = WorkFileStore(root)
            files.writeOriginal(id, "txt", "Original words".encodeToByteArray())
            val record = WorkConversionRecord(format = "plainText", originalFileName = "story.txt",
                convertedAt = WorkConversionRecord.appleDate(Instant.parse("2001-01-01T00:00:00.125Z")),
                converterPlatform = "android")
            assertTrue(files.writeConversionRecord(id, record.encode()))
            assertEquals(record, WorkConversionRecord.decode(files.readConversionRecord(id)))
            assertEquals(0.125, record.convertedAt, 0.0)
            assertTrue(Files.exists(root.resolve("originals/$id.conversion.json")))
            assertEquals("txt", files.readOriginal(id)!!.first)
        } finally {
            root.toFile().deleteRecursively()
        }
    }
}
