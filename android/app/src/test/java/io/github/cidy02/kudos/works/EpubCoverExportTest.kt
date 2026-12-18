package io.github.cidy02.kudos.works

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CancellationException
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Ports iOS `KudosTests/EPUBCoverExportTests.swift` (the archive and package cases). */
class EpubCoverExportTest {
    private val directory = Files.createTempDirectory("kudos-cover-export").toFile()
    private val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())
    private val sample: ByteArray =
        javaClass.getResourceAsStream("/epub/sample-source-less.epub").use { requireNotNull(it).readBytes() }

    @After fun tearDown() {
        directory.deleteRecursively()
    }

    private fun file(): File = File(directory, java.util.UUID.randomUUID().toString() + ".epub")

    private fun entries(bytes: ByteArray): List<Pair<String, ByteArray>> {
        val result = mutableListOf<Pair<String, ByteArray>>()
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                result += entry.name to zip.readBytes()
            }
        }
        return result
    }

    private fun archive(entries: List<Pair<String, ByteArray>>): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            for ((name, data) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(data)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }

    private fun write(bytes: ByteArray): File = file().also { it.writeBytes(bytes) }

    private val sampleOpf: String
        get() = String(entries(sample).first { it.first == "OEBPS/content.opf" }.second, Charsets.UTF_8)

    private fun variant(
        mimetypeLast: Boolean = false,
        extra: List<Pair<String, ByteArray>> = emptyList(),
        chapter: ((String) -> String)? = null,
        change: (String) -> String
    ): File {
        var list = entries(sample).map { (name, data) ->
            when {
                name == "OEBPS/content.opf" -> name to change(String(data, Charsets.UTF_8)).toByteArray(Charsets.UTF_8)
                name == "OEBPS/ch1.xhtml" && chapter != null -> name to chapter(String(data, Charsets.UTF_8)).toByteArray(Charsets.UTF_8)
                else -> name to data
            }
        }
        if (mimetypeLast) list = list.filter { it.first != "mimetype" } + list.filter { it.first == "mimetype" }
        return write(archive(list + extra))
    }

    private fun exported(source: File): List<Pair<String, ByteArray>> {
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = jpeg)
        return entries(target.readBytes())
    }

    private fun List<Pair<String, ByteArray>>.named(name: String): ByteArray? = firstOrNull { it.first == name }?.second

    private fun opf(zip: List<Pair<String, ByteArray>>) = requireNotNull(zip.named("OEBPS/content.opf"))

    /** iOS `addsCoverDeclarationAndReadableFirstPage`. */
    @Test fun addsCoverDeclarationAndReadableFirstPage() {
        val source = write(sample)
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = jpeg)
        assertArrayEquals(sample, source.readBytes())
        val before = requireNotNull(EpubCoverExport.parsePackage(sampleOpf.toByteArray()))
        assertNull(before.coverMetaId)
        val zip = entries(target.readBytes())
        val after = requireNotNull(EpubCoverExport.parsePackage(opf(zip)))
        assertEquals("kudos-export-cover-image", after.coverMetaId)
        assertNull(after.manifestProperties["kudos-export-cover-image"]) // EPUB 2 uses the cover meta
        assertEquals("kudos-export-cover-page", after.spine.first())
        assertEquals(before.spine.size + 1, after.spine.size)
        assertEquals("kudos-export-cover.xhtml", after.manifest[after.spine.first()])
        assertArrayEquals(jpeg, zip.named("OEBPS/kudos-export-cover.jpg"))
        val page = String(requireNotNull(zip.named("OEBPS/kudos-export-cover.xhtml")), Charsets.UTF_8)
        assertTrue(page.contains("<!DOCTYPE html>"))
        assertTrue(page.contains("max-width:100%"))
        assertTrue(page.contains("max-height:100%"))
        // Every chapter the original listed is still there, byte for byte.
        for ((name, data) in entries(sample).filter { it.first != "OEBPS/content.opf" }) {
            assertArrayEquals(name, data, zip.named(name))
        }
    }

    /** iOS `existingDeclaredCoverIsKeptByteForByte`. */
    @Test fun existingDeclaredCoverIsKeptByteForByte() {
        val declared = sampleOpf.replace("</metadata>", "<meta name=\"cover\" content=\"existing\"/></metadata>")
        assertNotEquals(sampleOpf, declared)
        val source = variant { declared }
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = byteArrayOf(1))
        assertArrayEquals(source.readBytes(), target.readBytes())
    }

    /** iOS `disabledCoverPreservesOriginalBytes`. */
    @Test fun disabledCoverPreservesOriginalBytes() {
        val source = write(sample)
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = false)
        assertArrayEquals(sample, target.readBytes())
    }

    /** iOS `cancelledCopyLeavesNoExport`. */
    @Test fun cancelledCopyLeavesNoExport() {
        val source = write(sample)
        val target = file()
        try {
            EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = byteArrayOf(1)) {
                throw CancellationException("cancelled")
            }
            fail("Expected cancellation before any export was written")
        } catch (_: CancellationException) {
            assertFalse(target.exists())
        }
        // Cancelled between entries, after the file was opened: still nothing left behind.
        var calls = 0
        try {
            EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = byteArrayOf(1)) {
                if (++calls == 3) throw CancellationException("cancelled")
            }
            fail("Expected cancellation part-way through")
        } catch (_: CancellationException) {
            assertFalse(target.exists())
        }
    }

    /** iOS `inlineImageOrCommentNeverLeavesCoverPageOutOfSpine`. */
    @Test fun inlineImageOrCommentNeverLeavesCoverPageOutOfSpine() {
        for (snippet in listOf("<img src='art.jpg'/>", "<!-- <img src='art.jpg'> -->")) {
            val source = variant(chapter = { it.replace("</body>", "$snippet</body>") }) { it }
            val zip = exported(source)
            val parsed = requireNotNull(EpubCoverExport.parsePackage(opf(zip)))
            val pageId = parsed.spine.first()
            assertEquals("kudos-export-cover.xhtml", parsed.manifest[pageId])
            assertNotNull(zip.named("OEBPS/kudos-export-cover.xhtml"))
        }
    }

    /** iOS `existingManifestIDsAreUniqued`. */
    @Test fun existingManifestIDsAreUniqued() {
        val source = variant {
            it.replace("</manifest>", """
                <item id="kudos-export-cover-image" href="ch1.xhtml" media-type="application/xhtml+xml"/>
                <item id="kudos-export-cover-page" href="ch2.xhtml" media-type="application/xhtml+xml"/>
                </manifest>
            """.trimIndent())
        }
        val parsed = requireNotNull(EpubCoverExport.parsePackage(opf(exported(source))))
        assertEquals("kudos-export-cover-image-1", parsed.coverMetaId)
        assertEquals("kudos-export-cover-page-1", parsed.spine.first())
    }

    /** iOS `prefixedPackageCommentsAndEmptySpineRemainParseable`. */
    @Test fun prefixedPackageCommentsAndEmptySpineRemainParseable() {
        val source = variant {
            it.replace("<package ", "<opf:package xmlns:opf=\"http://www.idpf.org/2007/opf\" ")
                .replace("</package>", "</opf:package>")
                .replace("  <metadata ", "  <!-- </metadata><spine -->\n  <opf:metadata ")
                .replace("</metadata>", "</opf:metadata>")
                .replace("<manifest>", "<opf:manifest>")
                .replace("</manifest>", "</opf:manifest>")
                .replace(Regex("<spine toc=\"ncx\">[\\s\\S]*?</spine>"), "<opf:spine/>")
        }
        val opf = opf(exported(source))
        val parsed = requireNotNull(EpubCoverExport.parsePackage(opf))
        assertNotNull(parsed.coverMetaId)
        assertEquals(1, parsed.spine.size)
        val text = String(opf, Charsets.UTF_8)
        assertTrue(text.contains("<opf:itemref"))
        assertTrue(text.contains("</opf:spine>"))
        // The comment that looked like a closing tag keeps its place; no edit landed inside it.
        assertTrue(text.contains("<!-- </opf:metadata><spine -->"))
    }

    /** iOS `emptyCoverMetaGetsRealCoverAndMimetypeIsFirst`. */
    @Test fun emptyCoverMetaGetsRealCoverAndMimetypeIsFirst() {
        val source = variant(mimetypeLast = true) {
            it.replace("</metadata>", "<meta name=\"cover\" content=\"\"/></metadata>")
        }
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = jpeg)
        val zip = entries(target.readBytes())
        assertEquals("mimetype", zip.first().first)
        assertEquals("application/epub+zip", String(zip.first().second, Charsets.US_ASCII))
        // Stored, not deflated, so a reader can find it at a fixed offset.
        assertEquals("mimetype", String(target.readBytes(), 30, 8, Charsets.US_ASCII))
        assertEquals(1, zip.count { it.first == "mimetype" })
        val parsed = requireNotNull(EpubCoverExport.parsePackage(opf(zip)))
        assertEquals("kudos-export-cover-image", parsed.coverMetaId)
        assertNull(parsed.manifestProperties["kudos-export-cover-image"]) // EPUB 2
    }

    /** iOS `guideOnlyCoverPreservesOriginalBytes`. */
    @Test fun guideOnlyCoverPreservesOriginalBytes() {
        val source = variant {
            it.replace("</package>", "<guide><reference type=\"cover\" href=\"ch1.xhtml\"/></guide></package>")
        }
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = byteArrayOf(1))
        assertArrayEquals(source.readBytes(), target.readBytes())
    }

    /** iOS `epub3CoverImagePropertyPreservesOriginalBytes`. */
    @Test fun epub3CoverImagePropertyPreservesOriginalBytes() {
        val source = variant {
            it.replace("version=\"2.0\"", "version=\"3.0\"")
                .replace("id=\"ch1\" href=", "id=\"ch1\" properties=\"nav&#10;&#9;cover-image\" href=")
        }
        val target = file()
        EpubCoverExport.copy(source, target, includeCover = true, coverJpeg = byteArrayOf(1))
        assertArrayEquals(source.readBytes(), target.readBytes())
    }

    /** EPUB 3 without a declaration gets `properties="cover-image"` as well as the meta. */
    @Test fun epub3PackageGetsTheCoverImageProperty() {
        val source = variant { it.replace("version=\"2.0\"", "version=\"3.0\"") }
        val parsed = requireNotNull(EpubCoverExport.parsePackage(opf(exported(source))))
        assertEquals("cover-image", parsed.manifestProperties["kudos-export-cover-image"])
        assertEquals("kudos-export-cover-image", parsed.coverMetaId)
    }

    /** iOS `caseFoldedResourceNameGetsNewBasename`. */
    @Test fun caseFoldedResourceNameGetsNewBasename() {
        val source = variant(extra = listOf("OEBPS/Kudos-Export-Cover.jpg" to byteArrayOf(1))) { it }
        val zip = exported(source)
        assertArrayEquals(byteArrayOf(1), zip.named("OEBPS/Kudos-Export-Cover.jpg"))
        assertNotNull(zip.named("OEBPS/kudos-export-cover-1.jpg"))
    }

    /** iOS `utf16PackageGetsUtf8Declaration`. */
    @Test fun utf16PackageGetsUtf8Declaration() {
        val text = sampleOpf.replace("encoding=\"UTF-8\"", "encoding=\"UTF-16\"")
        val list = entries(sample).map { (name, data) ->
            if (name == "OEBPS/content.opf") name to text.toByteArray(Charsets.UTF_16) else name to data
        }
        val opf = opf(exported(write(archive(list))))
        assertTrue(String(opf, Charsets.UTF_8).contains("encoding=\"utf-8\""))
        assertNotNull(EpubCoverExport.parsePackage(opf))
    }

    /** iOS `nonUtf8PackageWithoutUtf16MarkerFailsAndBomlessUtf16WithDeclarationSucceeds`. */
    @Test fun nonUtf8PackageWithoutUtf16MarkerFailsAndBomlessUtf16WithDeclarationSucceeds() {
        val latin1 = sampleOpf.replace("encoding=\"UTF-8\"", "encoding=\"ISO-8859-1\"")
            .replace("A Test Work", "A Caf\u00E9 Work")
        val latin1Source = write(archive(entries(sample).map { (name, data) ->
            if (name == "OEBPS/content.opf") name to latin1.toByteArray(Charsets.ISO_8859_1) else name to data
        }))
        val latin1Target = file()
        try {
            EpubCoverExport.copy(latin1Source, latin1Target, includeCover = true, coverJpeg = byteArrayOf(1))
            fail("Expected a malformed package for a non-UTF-8 OPF without UTF-16 markers")
        } catch (expected: EpubCoverExport.ExportException) {
            assertEquals(EpubCoverExport.MALFORMED_PACKAGE, expected.message)
            assertFalse(latin1Target.exists())
        }

        val bomless = sampleOpf.replace("encoding=\"UTF-8\"", "encoding=\"UTF-16\"")
        val bomlessSource = write(archive(entries(sample).map { (name, data) ->
            if (name == "OEBPS/content.opf") name to bomless.toByteArray(Charsets.UTF_16LE) else name to data
        }))
        val opf = opf(exported(bomlessSource))
        assertTrue(String(opf, Charsets.UTF_8).contains("encoding=\"utf-8\""))
        assertNotNull(EpubCoverExport.parsePackage(opf))
    }

    /** No cover art could be made: the work's line says so and nothing is written. */
    @Test fun missingCoverArtFailsWithoutWriting() {
        val target = file()
        try {
            EpubCoverExport.copy(write(sample), target, includeCover = true, coverJpeg = null)
            fail("Expected coverUnavailable")
        } catch (expected: EpubCoverExport.ExportException) {
            assertEquals(EpubCoverExport.COVER_UNAVAILABLE, expected.message)
        }
        assertFalse(target.exists())
    }

    /** A file that is not an archive is reported, not copied with a cover. */
    @Test fun notAnArchiveIsReported() {
        val target = file()
        try {
            EpubCoverExport.copy(write("not a zip".toByteArray()), target, includeCover = true, coverJpeg = jpeg)
            fail("Expected malformedArchive")
        } catch (expected: EpubCoverExport.ExportException) {
            assertEquals(EpubCoverExport.MALFORMED_ARCHIVE, expected.message)
        }
        assertFalse(target.exists())
    }
}
