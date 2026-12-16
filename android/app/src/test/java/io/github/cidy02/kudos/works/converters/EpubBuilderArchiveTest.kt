package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.works.EpubImportMetadata
import java.io.ByteArrayInputStream
import java.time.Instant
import java.util.zip.ZipInputStream
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.xml.sax.InputSource

/** Mirrors iOS `KudosTests/EPUBBuilderTests.swift` for [EpubBuilder.archive]. Invented content only. */
class EpubBuilderArchiveTest {

    private fun sampleArchive(
        title: String = "Converted Work",
        author: String = "Some Writer",
        summary: String = "A summary.",
        sourceUrl: String = "",
        subjects: List<String> = emptyList(),
        language: String = "en",
        chapters: List<EpubBuilder.Chapter> = listOf(
            EpubBuilder.Chapter("Chapter 1", "<p>First.</p>"),
            EpubBuilder.Chapter("Chapter 2", "<p>Second.</p>")
        ),
        modified: Instant = Instant.parse("2026-01-02T03:04:05Z")
    ): ByteArray = EpubBuilder.archive(
        EpubBuilder.Metadata(
            title = title, author = author, summary = summary, language = language,
            sourceUrl = sourceUrl, subjects = subjects, identifier = "pinned-identifier"
        ),
        chapters,
        modified
    )

    @Test fun mimetypeIsTheFirstEntryAndStoredUncompressed() {
        for (modified in listOf(Instant.parse("2026-01-02T03:04:05Z"), Instant.EPOCH)) {
            // A ZIP local file header is a fixed 30 bytes, then the name, then (with no
            // extra field, as OCF requires) the payload.
            val bytes = sampleArchive(modified = modified).copyOfRange(0, 58)
            assertArrayEquals(byteArrayOf(0x50, 0x4B, 0x03, 0x04), bytes.copyOfRange(0, 4))
            assertEquals(0, bytes[8].toInt())
            assertEquals(0, bytes[9].toInt())
            assertEquals(0, bytes[28].toInt())
            assertEquals(0, bytes[29].toInt())
            assertEquals("mimetype", String(bytes, 30, 8, Charsets.UTF_8))
            assertEquals("application/epub+zip", String(bytes, 38, 20, Charsets.UTF_8))
        }
    }

    @Test fun archiveCarriesEveryExpectedEntry() {
        val names = entries(sampleArchive()).keys
        assertEquals(
            listOf(
                "mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml",
                "OEBPS/style.css", "OEBPS/chapter-1.xhtml", "OEBPS/chapter-2.xhtml"
            ),
            names.toList()
        )
    }

    @Test fun metadataRoundTripsThroughTheAppsOwnParser() {
        val meta = EpubImportMetadata.inspect(
            sampleArchive(sourceUrl = "https://archiveofourown.org/works/424242", subjects = listOf("Fluff", "Angst"))
        )
        assertEquals("Converted Work", meta.title)
        assertEquals("Some Writer", meta.author)
        assertEquals("A summary.", meta.summary)
        assertEquals("English", meta.language)
        assertTrue(meta.subjects.containsAll(listOf("Fluff", "Angst")))
        assertEquals("https://archiveofourown.org/works/424242", meta.sourceUrl)
    }

    @Test fun spineIsReadableAndInOrder() {
        val epub = sampleArchive()
        assertTrue(EpubImportMetadata.isReadablePackage(epub))
        assertEquals(2, EpubImportMetadata.inspect(epub).localChapterCount)
        val entries = entries(epub)
        val opf = parse(entries.getValue("OEBPS/content.opf"))
        val spine = opf.getElementsByTagName("itemref")
        assertEquals("chapter-1", spine.item(0).attributes.getNamedItem("idref").nodeValue)
        assertEquals("chapter-2", spine.item(1).attributes.getNamedItem("idref").nodeValue)
        val nav = parse(entries.getValue("OEBPS/nav.xhtml"))
        val links = nav.getElementsByTagName("a")
        assertEquals(listOf("Chapter 1", "Chapter 2"), (0 until links.length).map { links.item(it).textContent })
        assertEquals(listOf("chapter-1.xhtml", "chapter-2.xhtml"),
            (0 until links.length).map { links.item(it).attributes.getNamedItem("href").nodeValue })
        // The chapter heading is written into its own document.
        assertTrue(entries.getValue("OEBPS/chapter-2.xhtml").contains("<h1>Chapter 2</h1>"))
    }

    @Test fun metadataNeedingEscapesStaysWellFormedXML() {
        val epub = sampleArchive(
            title = "Fish & <Chips> \"Quoted\"",
            author = "A & B",
            summary = "5 < 6 & 7 > 3",
            subjects = listOf("Tag <with> markup"),
            chapters = listOf(EpubBuilder.Chapter("Ch & 1", "<p>Body.</p>"))
        )
        val entries = entries(epub)
        listOf("OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/chapter-1.xhtml", "META-INF/container.xml")
            .forEach { assertNotNull(it, parse(entries.getValue(it))) }
        val meta = EpubImportMetadata.inspect(epub)
        assertEquals("Fish & <Chips> \"Quoted\"", meta.title)
        assertEquals("A & B", meta.author)
        assertEquals("5 < 6 & 7 > 3", meta.summary)
        assertTrue(meta.subjects.contains("Tag <with> markup"))
    }

    @Test fun chapterTitlesNeedingEscapesSurviveInTheTOC() {
        val nav = parse(entries(sampleArchive(
            chapters = listOf(EpubBuilder.Chapter("Ch 1: A & B <c>", "<p>Body.</p>"))
        )).getValue("OEBPS/nav.xhtml"))
        assertEquals("Ch 1: A & B <c>", nav.getElementsByTagName("a").item(0).textContent)
    }

    @Test fun theArchiveStatesItsOwnWordCount() {
        val epub = sampleArchive(chapters = listOf(
            EpubBuilder.Chapter("One", "<p>One two three four five.</p>"),
            EpubBuilder.Chapter("Two", "<p>Six seven</p><p>eight nine ten.</p>")
        ))
        assertEquals(10, EpubImportMetadata.inspect(epub).wordCount)
    }

    @Test fun markupDoesNotInflateTheWordCount() {
        val epub = sampleArchive(chapters = listOf(EpubBuilder.Chapter("One", "<p><em>Two</em> <strong>words</strong></p>")))
        assertEquals(2, EpubImportMetadata.inspect(epub).wordCount)
    }

    @Test fun emptyChapterListIsRejected() {
        assertThrows(EpubBuilder.NoChaptersException::class.java) {
            EpubBuilder.archive(EpubBuilder.Metadata(title = "Empty"), emptyList())
        }
    }

    @Test fun pinnedInputsProduceIdenticalBytes() {
        assertArrayEquals(sampleArchive(), sampleArchive())
    }

    @Test fun missingLanguageFallsBackToEnglish() {
        val entries = entries(sampleArchive(language = ""))
        assertTrue(entries.getValue("OEBPS/content.opf").contains("<dc:language>en</dc:language>"))
        assertTrue(entries.getValue("OEBPS/chapter-1.xhtml").contains("""xml:lang="en""""))
    }

    @Test fun modifiedIsAUtcTimestampWithoutFractions() {
        val opf = entries(sampleArchive(modified = Instant.parse("2026-01-02T03:04:05.678Z"))).getValue("OEBPS/content.opf")
        assertTrue(opf.contains("""<meta property="dcterms:modified">2026-01-02T03:04:05Z</meta>"""))
    }

    private fun entries(epub: ByteArray): LinkedHashMap<String, String> =
        ZipInputStream(ByteArrayInputStream(epub)).use { zip ->
            val result = LinkedHashMap<String, String>()
            generateSequence { zip.nextEntry }.forEach { result[it.name] = zip.readBytes().toString(Charsets.UTF_8) }
            result
        }

    private fun parse(xml: String): org.w3c.dom.Document {
        val builder = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }.newDocumentBuilder()
        builder.setErrorHandler(object : org.xml.sax.ErrorHandler {
            override fun warning(exception: org.xml.sax.SAXParseException) = Unit
            override fun error(exception: org.xml.sax.SAXParseException) = throw exception
            override fun fatalError(exception: org.xml.sax.SAXParseException) = throw exception
        })
        return builder.parse(InputSource(xml.reader()))
    }
}
