package io.github.cidy02.kudos.files

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class ImportedFileFormatTest {

    private fun zip(vararg entries: String): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zos ->
            entries.forEach { name ->
                zos.putNextEntry(ZipEntry(name))
                zos.write("x".toByteArray())
                zos.closeEntry()
            }
        }
        return out.toByteArray()
    }

    @Test
    fun `renamed epub is rescued by its container entry`() {
        // The case this exists for: a real EPUB that arrived as fic.epub.zip.
        val bytes = zip("mimetype", "META-INF/container.xml", "OEBPS/content.opf")
        assertEquals(ImportedFileFormat.EPUB, ImportedFileFormat.sniff(bytes, "fic.epub.zip"))
    }

    @Test
    fun `plain zip without a container is not an epub`() {
        val bytes = zip("notes.txt", "photo.jpg")
        assertEquals(ImportedFileFormat.ZIP, ImportedFileFormat.sniff(bytes, "bundle.zip"))
    }

    @Test
    fun `a file named epub stays epub even when structurally bogus`() {
        // Structure is validated downstream; sniffing must not pre-empt that,
        // or WorkImporter's "not a valid EPUB" message never fires.
        val bogus = byteArrayOf(0x50, 0x4B, 0x03, 0x04, 1, 2, 3)
        assertEquals(ImportedFileFormat.EPUB, ImportedFileFormat.sniff(bogus, "story.epub"))
    }

    @Test
    fun `pdf is detected by magic bytes regardless of name`() {
        val bytes = "%PDF-1.7\nnonsense".toByteArray(Charsets.ISO_8859_1)
        assertEquals(ImportedFileFormat.PDF, ImportedFileFormat.sniff(bytes, "story.txt"))
    }

    @Test
    fun `html is detected by content not extension`() {
        val bytes = "<!DOCTYPE html><html><body>hi</body></html>".toByteArray()
        assertEquals(ImportedFileFormat.HTML, ImportedFileFormat.sniff(bytes, "chapter.txt"))
    }

    @Test
    fun `unsupported office and archive formats are named rather than imported as prose`() {
        assertEquals(ImportedFileFormat.RTF, ImportedFileFormat.sniff("{\\rtf1 control words}".toByteArray(), "renamed.txt"))
        assertEquals(ImportedFileFormat.DOCX, ImportedFileFormat.sniff(zip("word/document.xml"), "renamed.zip"))
        val odt = ByteArrayOutputStream().also { out ->
            ZipOutputStream(out).use { zip ->
                zip.putNextEntry(ZipEntry("mimetype"))
                zip.write("application/vnd.oasis.opendocument.text".toByteArray())
                zip.closeEntry()
            }
        }.toByteArray()
        assertEquals(ImportedFileFormat.ODT, ImportedFileFormat.sniff(odt, "renamed.zip"))
        val mobi = ByteArray(68).also { "BOOKMOBI".toByteArray().copyInto(it, 60) }
        assertEquals(ImportedFileFormat.MOBI, ImportedFileFormat.sniff(mobi, "renamed.bin"))
        assertEquals(ImportedFileFormat.RAR, ImportedFileFormat.sniff("Rar!".toByteArray(), "renamed.bin"))
        assertEquals(ImportedFileFormat.SEVEN_ZIP, ImportedFileFormat.sniff(
            byteArrayOf(0x37, 0x7A, 0xBC.toByte(), 0xAF.toByte(), 0x27, 0x1C), "renamed.bin"))
    }
}
