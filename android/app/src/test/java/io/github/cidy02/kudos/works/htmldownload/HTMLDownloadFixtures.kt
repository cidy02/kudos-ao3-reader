package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import java.io.File
import java.security.MessageDigest
import java.util.zip.CRC32
import org.junit.Assert.assertEquals
import org.junit.Assert.fail

/**
 * Shared helpers for the HTML-1 tests (iOS `AO3HTMLDownload*Tests`, `AO3DownloadGuardTests`).
 *
 * The `ao3_download_*` fixtures are iOS T-673's invented downloads (`KudosTests/Fixtures/`, merge b8478ebd), copied
 * byte for byte into `src/test/resources/ao3/html-download/` because this branch's `KudosTests/` predates them.
 * `ao3_maintenance.html` and editor-core's sanitiser goldens are read in place from the repository.
 */
internal object HTMLDownloadFixtures {
    fun bytes(name: String): ByteArray =
        requireNotNull(HTMLDownloadFixtures::class.java.getResource("/ao3/html-download/$name.html")) {
            "missing fixture $name"
        }.readBytes()

    fun string(name: String): String = bytes(name).decodeToString()

    val repositoryRoot: File by lazy {
        var candidate: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (candidate != null) {
            if (File(candidate, "editor-core/test/golden/sanitize.golden.json").isFile &&
                File(candidate, "KudosTests/Fixtures/ao3_maintenance.html").isFile
            ) return@lazy candidate
            candidate = candidate.parentFile
        }
        error("The repository root was not found above ${System.getProperty("user.dir")}")
    }

    /** iOS `KudosTests/Fixtures/ao3_maintenance.html`, the live maintenance page, read in place. */
    fun liveMaintenancePage(): ByteArray = File(repositoryRoot, "KudosTests/Fixtures/ao3_maintenance.html").readBytes()

    /** iOS `AO3HTMLDownloadSanitizerTests.wrapDownload`, the same text. */
    fun wrapDownload(
        headExtra: String = "",
        title: String = "Secret Title - Secret Author - Secret Fandom",
        chaptersInnerHTML: String
    ): String = """
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
<head>
  <meta charset="utf-8" />
  $headExtra
  <title>$title</title>
  <style type="text/css">
    body { background-image: url(https://tracker.example/head.png); }
  </style>
</head>
<body>
<div id="preface">
  <h2 class="toc-heading">Preface</h2>
  <p class="message">Posted originally at <a href="https://archiveofourown.org/works/900000001">work</a>.</p>
</div>
<div id="chapters" class="userstuff">
  $chaptersInnerHTML
</div>
<div id="afterword">
  <h2 class="toc-heading">Afterword</h2>
  <p class="message">Comment link.</p>
</div>
</body>
</html>
""".removePrefix("\n").removeSuffix("\n")

    /** Independent of [AO3HTMLDownloadParser.sha256Hex], so a constant hash cannot pass. */
    fun passageDigest(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { String.format(java.util.Locale.ROOT, "%02x", it.toInt() and 0xFF) }

    fun fragment(html: String): String = AO3HTMLDownloadTokenizer.fragment(html.encodeToByteArray())

    /** Swift `#expect(throws: expected)`: the block throws exactly [expected]. */
    fun expectThrows(expected: SanitizeError, message: String = "", block: () -> Unit) {
        try {
            block()
        } catch (error: SanitizeError) {
            assertEquals(message, expected, error)
            return
        }
        fail("$message: expected $expected, nothing was thrown")
    }

    fun occurrences(haystack: String, needle: String): Int = haystack.split(needle).size - 1

    // ---- EPUB bytes (iOS HostileZipFixture) ----

    class ZipEntry(val name: String, val payload: ByteArray)

    /** iOS `HostileZipFixture.minimalValidEPUBEntries`. */
    val minimalValidEPUBEntries: List<ZipEntry> = listOf(
        ZipEntry("mimetype", "application/epub+zip".encodeToByteArray()),
        ZipEntry(
            "META-INF/container.xml",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.trimIndent().encodeToByteArray()
        ),
        ZipEntry(
            "OEBPS/content.opf",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="bookid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:title>Minimal Fixture</dc:title>
              </metadata>
              <manifest>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="ch1"/>
              </spine>
            </package>
            """.trimIndent().encodeToByteArray()
        ),
        ZipEntry("OEBPS/ch1.xhtml", "<html><body><p>Hello.</p></body></html>".encodeToByteArray())
    )

    /**
     * iOS `HostileZipFixture.build`: stored entries, local headers, central directory and end record, by hand. Written
     * into one array of the exact size, so the 65 MiB EPUB case holds its payload once plus the archive once.
     */
    fun zip(entries: List<ZipEntry>): ByteArray {
        val names = entries.map { it.name.encodeToByteArray() }
        val total = entries.indices.sumOf { 30 + 46 + 2 * names[it].size + entries[it].payload.size } + 22
        val bytes = ByteArray(total)
        var at = 0
        fun u16(value: Int) = repeat(2) { bytes[at++] = (value ushr (it * 8) and 0xff).toByte() }
        fun u32(value: Int) = repeat(4) { bytes[at++] = (value ushr (it * 8) and 0xff).toByte() }
        fun raw(data: ByteArray) {
            data.copyInto(bytes, at)
            at += data.size
        }
        val crcs = entries.map { CRC32().apply { update(it.payload) }.value.toInt() }
        val offsets = entries.indices.map { index ->
            val offset = at
            u32(0x04034b50); u16(20); u16(0); u16(0); u16(0); u16(0)
            u32(crcs[index]); u32(entries[index].payload.size); u32(entries[index].payload.size)
            u16(names[index].size); u16(0)
            raw(names[index]); raw(entries[index].payload)
            offset
        }
        val directory = at
        entries.indices.forEach { index ->
            u32(0x02014b50); u16(20); u16(20); u16(0); u16(0); u16(0); u16(0)
            u32(crcs[index]); u32(entries[index].payload.size); u32(entries[index].payload.size)
            u16(names[index].size); u16(0); u16(0); u16(0); u16(0); u32(0); u32(offsets[index]); raw(names[index])
        }
        val directorySize = at - directory
        u32(0x06054b50); u16(0); u16(0); u16(entries.size); u16(entries.size)
        u32(directorySize); u32(directory); u16(0)
        check(at == total)
        return bytes
    }
}
