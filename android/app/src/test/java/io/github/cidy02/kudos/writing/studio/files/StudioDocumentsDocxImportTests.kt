package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.writing.docx.DocxReader
import io.github.cidy02.kudos.writing.docx.DocxReadingError
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/** Builds a zip the way iOS's tests use `MiniZip.archiveData`. */
internal fun zipArchive(vararg entries: Pair<String, ByteArray>): ByteArray {
    val output = ByteArrayOutputStream()
    ZipOutputStream(output).use { zip ->
        for ((name, data) in entries) {
            zip.putNextEntry(ZipEntry(name))
            zip.write(data)
            zip.closeEntry()
        }
    }
    return output.toByteArray()
}

/**
 * Port of iOS `KudosTests/StudioDocumentsDocxImportTests.swift`: Word (`.docx`) → AO3 HTML, hand-zipped XML. No
 * network, no AO3. iOS's `theBetaWritersOwnDocxImportsBack` waits for the beta package's `.docx` writer (WRITE-12).
 */
class StudioDocumentsDocxImportTests {
    private lateinit var root: Path

    @Before
    fun setUp() {
        root = Files.createTempDirectory("studio-docx")
    }

    @After
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    private val namespaces = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" " +
        "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\""

    private fun documentXML(body: String) =
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:document $namespaces><w:body>$body</w:body></w:document>"

    private fun docx(body: String, relationships: String? = null, extra: List<Pair<String, ByteArray>> = emptyList()): ByteArray {
        val entries = mutableListOf("word/document.xml" to documentXML(body).toByteArray())
        if (relationships != null) {
            val xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" +
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">$relationships</Relationships>"
            entries += "word/_rels/document.xml.rels" to xml.toByteArray()
        }
        return zipArchive(*(entries + extra).toTypedArray())
    }

    private fun html(body: String, relationships: String? = null): String =
        StudioDocxImport.convertToHTML(docx(body, relationships), "File Name").bodyHTML

    private fun store() = WritingDocumentStore(root.resolve("Writing"), deviceID = "test-device", now = { Instant.now() })

    // region Content

    /** iOS `paragraphsHeadingsFormattingLinksAndBreaksBecomeHTML`. */
    @Test
    fun paragraphsHeadingsFormattingLinksAndBreaksBecomeHTML() {
        val body = """
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Slack Water</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Part two</w:t></w:r></w:p>
            <w:p><w:r><w:t xml:space="preserve">Ines &amp; </w:t></w:r><w:r><w:t xml:space="preserve">Marta saw </w:t></w:r><w:r><w:rPr><w:i/></w:rPr><w:t>italic</w:t></w:r><w:r><w:t xml:space="preserve">, </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>bold</w:t></w:r><w:r><w:t xml:space="preserve">, </w:t></w:r><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>underlined</w:t></w:r><w:r><w:t xml:space="preserve">, </w:t></w:r><w:r><w:rPr><w:strike/></w:rPr><w:t>struck</w:t></w:r><w:r><w:t xml:space="preserve"> and </w:t></w:r><w:hyperlink r:id="rId9"><w:r><w:t>the chart</w:t></w:r></w:hyperlink><w:r><w:t>.</w:t></w:r></w:p>
            <w:p><w:r><w:t>Low</w:t></w:r><w:r><w:br/></w:r><w:r><w:t>tide</w:t></w:r></w:p>
            <w:p><w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>Not bold.</w:t></w:r></w:p>
            <w:p><w:r><w:t xml:space="preserve">   </w:t></w:r></w:p>
            <w:p/>
        """.trimIndent()
        val relationships = "<Relationship Id=\"rId9\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" " +
            "Target=\"https://example.com/tide?a=1&amp;b=2\" TargetMode=\"External\"/>"
        val result = StudioDocxImport.convertToHTML(docx(body, relationships), "File Name")

        assertEquals("Slack Water", result.title)
        val html = result.bodyHTML
        assertTrue(html.contains("<h1>Slack Water</h1>"))
        assertTrue(html.contains("<h2>Part two</h2>"))
        assertTrue(html.contains("Ines &amp; Marta saw <em>italic</em>, <strong>bold</strong>, "))
        assertTrue(html.contains("<u>underlined</u>, <s>struck</s> and "))
        assertTrue(html.contains("<a href=\"https://example.com/tide?a=1&amp;b=2\">the chart</a>."))
        assertTrue(html.contains("<p>Low<br>tide</p>"))
        assertTrue(html.contains("<p>Not bold.</p>"))
        // The blank paragraphs are spacing: three `<p>` blocks, none of them empty.
        assertEquals(3, html.split("<p>").size - 1)
        assertFalse(html.contains("<p></p>"))
    }

    /** iOS `unsafeLinkTargetsStayPlainText`. */
    @Test
    fun unsafeLinkTargetsStayPlainText() {
        val body = """
            <w:p><w:hyperlink r:id="rId1"><w:r><w:t>click</w:t></w:r></w:hyperlink></w:p>
            <w:p><w:hyperlink w:anchor="top"><w:r><w:t>jump</w:t></w:r></w:hyperlink></w:p>
            <w:p><w:hyperlink r:id="rId2"><w:r><w:t>split</w:t></w:r></w:hyperlink></w:p>
            <w:p><w:hyperlink r:id="rId3"><w:r><w:t>quoted</w:t></w:r></w:hyperlink></w:p>
        """.trimIndent()
        val relationships = "<Relationship Id=\"rId1\" Type=\"x/hyperlink\" Target=\"javascript:alert(1)\" TargetMode=\"External\"/>" +
            "<Relationship Id=\"rId2\" Type=\"x/hyperlink\" Target=\"https://example.com/a&#10;b\" TargetMode=\"External\"/>" +
            "<Relationship Id=\"rId3\" Type=\"x/hyperlink\" Target=\"https://example.com/a&quot;onclick=&quot;alert(1)\" TargetMode=\"External\"/>"
        val html = html(body, relationships)
        assertTrue(html.contains("<p>click</p>"))
        assertTrue(html.contains("<p>jump</p>"))
        assertTrue(html.contains("<p>split</p>"))
        assertTrue(html.contains("<p><a href=\"https://example.com/a&quot;onclick=&quot;alert(1)\">quoted</a></p>"))
        assertFalse(html.contains("javascript:"))
        assertFalse(html.contains("onclick=\""))
    }

    /** iOS `titleFallsBackToTheFileNameWithoutALeadingHeading`. */
    @Test
    fun titleFallsBackToTheFileNameWithoutALeadingHeading() {
        val result = StudioDocxImport.convertToHTML(docx("<w:p><w:r><w:t>Just prose.</w:t></w:r></w:p>"), "File Name")
        assertEquals("File Name", result.title)
        assertEquals("<p>Just prose.</p>", result.bodyHTML)
    }

    // endregion

    // region Tracked changes and comments

    /** iOS `trackedDeletionsAreDroppedInsertionsKeptAndCommentsIgnored`. */
    @Test
    fun trackedDeletionsAreDroppedInsertionsKeptAndCommentsIgnored() {
        val body = "<w:p><w:commentRangeStart w:id=\"0\"/><w:r><w:t xml:space=\"preserve\">Keep </w:t></w:r>" +
            "<w:del w:id=\"1\" w:author=\"Lark\"><w:r><w:delText xml:space=\"preserve\">gone </w:delText></w:r></w:del>" +
            "<w:ins w:id=\"2\" w:author=\"Lark\"><w:r><w:t xml:space=\"preserve\">added </w:t></w:r></w:ins>" +
            "<w:r><w:t>end</w:t></w:r><w:commentRangeEnd w:id=\"0\"/>" +
            "<w:r><w:commentReference w:id=\"0\"/></w:r></w:p>\n" +
            "<w:p><w:del w:id=\"3\" w:author=\"Lark\"><w:r><w:delText>Whole deleted paragraph</w:delText></w:r></w:del></w:p>"
        val comments = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:comments $namespaces><w:comment w:id=\"0\" w:author=\"Lark\">" +
            "<w:p><w:r><w:t>Lovely comment text</w:t></w:r></w:p></w:comment></w:comments>"
        val data = docx(body, extra = listOf("word/comments.xml" to comments.toByteArray()))
        val html = StudioDocxImport.convertToHTML(data, "T").bodyHTML

        assertEquals("<p>Keep added end</p>", html)
        assertFalse(html.contains("gone"))
        assertFalse(html.contains("Whole deleted"))
        assertFalse(html.contains("Lovely comment"))
    }

    /** iOS `formattingChangeRecordsDoNotOverrideTheCurrentFormatting`. */
    @Test
    fun formattingChangeRecordsDoNotOverrideTheCurrentFormatting() {
        val body = "<w:p><w:r><w:rPr><w:b/><w:rPrChange w:id=\"1\" w:author=\"Lark\"><w:rPr><w:i/></w:rPr></w:rPrChange></w:rPr>" +
            "<w:t>now bold</w:t></w:r></w:p>"
        assertEquals("<p><strong>now bold</strong></p>", html(body))
    }

    /** iOS `oneRunCanCarryEveryMarkAndRepeatedRunsMerge`. */
    @Test
    fun oneRunCanCarryEveryMarkAndRepeatedRunsMerge() {
        val both = "<w:p><w:r><w:rPr><w:b/><w:i/><w:u w:val=\"single\"/><w:strike/></w:rPr><w:t>x</w:t></w:r></w:p>"
        assertEquals("<p><strong><em><u><s>x</s></u></em></strong></p>", html(both))

        val runs = "<w:r><w:rPr><w:b/></w:rPr><w:t>a</w:t></w:r>".repeat(400)
        assertEquals("<p><strong>${"a".repeat(400)}</strong></p>", html("<w:p>$runs</w:p>"))
    }

    /** iOS `smartQuotesSurviveAndStraightQuotesAreEscaped`. */
    @Test
    fun smartQuotesSurviveAndStraightQuotesAreEscaped() {
        val body = "<w:p><w:r><w:t>\u2018Hi\u2019 and \u201Cthere\u201D</w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:t>say \"hi\"</w:t></w:r></w:p>"
        val html = html(body)
        assertTrue(html.contains("\u2018Hi\u2019 and \u201Cthere\u201D"))
        assertTrue(html.contains("say &quot;hi&quot;"))
        assertFalse(html.contains("say \"hi\""))
    }

    /** iOS `tabsBreaksAndOutlineLevel`. */
    @Test
    fun tabsBreaksAndOutlineLevel() {
        val body = """
            <w:p><w:r><w:t>A</w:t><w:tab/><w:t>B</w:t><w:br/><w:t>C</w:t></w:r></w:p>
            <w:p><w:r><w:t>Hello</w:t></w:r><w:r><w:br w:type="page"/></w:r><w:r><w:t>world</w:t></w:r></w:p>
            <w:p><w:r><w:t>Next</w:t></w:r><w:r><w:br w:type="column"/></w:r></w:p>
            <w:p><w:pPr><w:outlineLvl w:val="1"/></w:pPr><w:r><w:t>Section</w:t></w:r></w:p>
            <w:p><w:pPr><w:outlineLvl w:val="9"/></w:pPr><w:r><w:t>Body</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading3"/><w:outlineLvl w:val="0"/></w:pPr><w:r><w:t>Kept</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Slack</w:t><w:br/><w:t>Water</w:t></w:r></w:p>
        """.trimIndent()
        val result = StudioDocxImport.convertToHTML(docx(body), "   ")
        assertEquals(
            listOf("<p>A B<br>C</p>", "<p>Hello world</p>", "<p>Next</p>", "<h2>Section</h2>", "<p>Body</p>",
                "<h3>Kept</h3>", "<h1>Slack<br>Water</h1>").joinToString("\n"),
            result.bodyHTML,
        )
        // The first block is not a heading, and the file name was blank.
        assertEquals("Untitled", result.title)

        val brokenHeading = "<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr><w:r><w:t>Slack</w:t><w:br/><w:t>Water</w:t></w:r></w:p>"
        val titled = StudioDocxImport.convertToHTML(docx(brokenHeading), "File")
        assertEquals("Slack Water", titled.title)
        assertEquals("<h1>Slack<br>Water</h1>", titled.bodyHTML)
    }

    /** iOS `hyperlinkFieldsKeepTheVisibleTextAndTheURL`. */
    @Test
    fun hyperlinkFieldsKeepTheVisibleTextAndTheURL() {
        val body = "<w:p><w:r><w:t xml:space=\"preserve\">See </w:t></w:r>" +
            "<w:fldSimple w:instr=\" HYPERLINK &quot;https://example.com/chart&quot; \\o &quot;tip&quot; \">" +
            "<w:r><w:t>the chart</w:t></w:r></w:fldSimple><w:r><w:t xml:space=\"preserve\"> and </w:t></w:r>" +
            "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>" +
            "<w:r><w:instrText xml:space=\"preserve\"> HYPERLINK \"https://example.org/log\" </w:instrText></w:r>" +
            "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>" +
            "<w:r><w:t>the log</w:t></w:r>" +
            "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r><w:r><w:t>.</w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>" +
            "<w:r><w:instrText xml:space=\"preserve\"> PAGE </w:instrText></w:r>" +
            "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>" +
            "<w:r><w:t>12</w:t></w:r>" +
            "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>\n" +
            "<w:p><w:fldSimple w:instr=\" HYPERLINK &quot;javascript:alert(1)&quot; \">" +
            "<w:r><w:t>nope</w:t></w:r></w:fldSimple></w:p>\n" +
            "<w:p><w:r><w:t xml:space=\"preserve\">Keep </w:t></w:r>" +
            "<w:del w:id=\"1\" w:author=\"Lark\"><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>" +
            "<w:r><w:delInstrText> HYPERLINK \"https://evil.example/secret\" </w:delInstrText></w:r>" +
            "<w:r><w:delText>gone</w:delText></w:r></w:del><w:r><w:t>end</w:t></w:r></w:p>"
        val html = html(body)
        assertTrue(html, html.contains(
            "<p>See <a href=\"https://example.com/chart\">the chart</a> and <a href=\"https://example.org/log\">the log</a>.</p>"
        ))
        assertTrue(html.contains("<p>12</p>"))
        assertFalse(html.contains("PAGE"))
        assertFalse(html.contains("tip"))
        assertTrue(html.contains("<p>nope</p>"))
        assertFalse(html.contains("javascript:"))
        assertFalse(html.contains("evil.example"))
        assertFalse(html.contains("gone"))
        assertTrue(html.contains("<p>Keep end</p>"))
    }

    /** iOS `deletedParagraphMarksJoinAndMovesDoNotDuplicate`. */
    @Test
    fun deletedParagraphMarksJoinAndMovesDoNotDuplicate() {
        val body = "<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/><w:rPr><w:del w:id=\"1\" w:author=\"Lark\"/></w:rPr></w:pPr>" +
            "<w:r><w:t xml:space=\"preserve\">Slack </w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:t>Water</w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:t xml:space=\"preserve\">The </w:t></w:r>" +
            "<w:moveFrom w:id=\"11\" w:author=\"Lark\"><w:r><w:t xml:space=\"preserve\">cold </w:t></w:r></w:moveFrom>" +
            "<w:r><w:t>wind</w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:t xml:space=\"preserve\">The </w:t></w:r>" +
            "<w:moveTo w:id=\"13\" w:author=\"Lark\"><w:r><w:t xml:space=\"preserve\">cold </w:t></w:r></w:moveTo>" +
            "<w:r><w:t>water</w:t></w:r></w:p>\n" +
            "<w:tbl><w:tr>" +
            "<w:tc><w:p><w:pPr><w:rPr><w:del w:id=\"2\" w:author=\"Lark\"/></w:rPr></w:pPr><w:r><w:t>One</w:t></w:r></w:p></w:tc>" +
            "<w:tc><w:p><w:r><w:t>Two</w:t></w:r></w:p></w:tc>" +
            "</w:tr></w:tbl>\n" +
            "<w:p><w:pPr><w:rPr><w:del w:id=\"4\" w:author=\"Lark\"/></w:rPr></w:pPr><w:r><w:t xml:space=\"preserve\">Keep </w:t></w:r></w:p>\n" +
            "<w:p><w:pPr><w:pStyle w:val=\"Heading2\"/></w:pPr><w:r><w:t>style</w:t></w:r></w:p>\n" +
            "<w:p><w:pPr><w:rPr><w:del w:id=\"9\" w:author=\"Lark\"/></w:rPr></w:pPr><w:r><w:t>Last</w:t></w:r></w:p>"
        val result = StudioDocxImport.convertToHTML(docx(body), "File")
        assertEquals("Slack Water", result.title)
        assertEquals(
            listOf("<h1>Slack Water</h1>", "<p>The wind</p>", "<p>The cold water</p>", "<p>One</p>", "<p>Two</p>",
                "<p>Keep style</p>", "<p>Last</p>").joinToString("\n"),
            result.bodyHTML,
        )
    }

    /** iOS `scriptsDrawingsAndExternalEntitiesStayOutOfTheChapter`. */
    @Test
    fun scriptsDrawingsAndExternalEntitiesStayOutOfTheChapter() {
        val secret = "EXTERNAL_ENTITY_SECRET_9f3c"
        val file = Files.createTempFile(root, "studio-docx-xxe", ".txt")
        Files.writeString(file, secret)

        val drawing = "<w:p><w:r><w:drawing><w:t>hidden caption</w:t></w:drawing><w:t>Caption</w:t></w:r></w:p>\n" +
            "<w:p><w:r><w:t>&lt;script&gt;alert(1)&lt;/script&gt;</w:t></w:r></w:p>"
        val drawn = html(drawing, "<Relationship Id=\"rId4\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" " +
            "Target=\"https://evil.example/pixel.png\" TargetMode=\"External\"/>")
        assertTrue(drawn.contains("<p>Caption</p>"))
        assertTrue(drawn.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        assertFalse(drawn.contains("<script"))
        assertFalse(drawn.contains("<img"))
        assertFalse(drawn.contains("evil.example"))
        assertFalse(drawn.contains("hidden caption"))

        val system = file.toUri().toString().replace("&", "&amp;").replace("\"", "&quot;")
        val xml = "<?xml version=\"1.0\"?><!DOCTYPE document [<!ENTITY xxe SYSTEM \"$system\">]>" +
            "<document><p><r><t>before &xxe; after</t></r></p></document>"
        val data = zipArchive("word/document.xml" to xml.toByteArray())
        try {
            val html = StudioDocxImport.convertToHTML(data, "T").bodyHTML
            assertFalse(html.contains(secret))
        } catch (error: Exception) {
            assertFalse(error.toString().contains(secret))
            assertFalse(error.message.orEmpty().contains(secret))
        }
    }

    // endregion

    // region Through the importer

    /** iOS `importFileCreatesADocumentFromADocx`. */
    @Test
    fun importFileCreatesADocumentFromADocx() = runBlocking {
        val store = store()
        val data = docx("<w:p><w:r><w:rPr><w:i/></w:rPr><w:t>Hello</w:t></w:r></w:p>")
        val imported = StudioDocumentImporter.importFile("Slack_Water.DOCX", ByteArrayInputStream(data), data.size.toLong(), store)
        assertEquals(StudioImportableFormat.Docx, imported.format)
        assertEquals("Slack Water", imported.work.title)
        assertTrue(store.loadChapter(imported.work.id, imported.chapter.id).bodyHTML.contains("<em>Hello</em>"))
    }

    // endregion

    // region Refusals

    /** iOS `brokenOversizedAndEmptyFilesAreRefusedWithAMessageAndNothingIsCreated`. */
    @Test
    fun brokenOversizedAndEmptyFilesAreRefusedWithAMessageAndNothingIsCreated() = runBlocking {
        val store = store()
        suspend fun import(name: String, data: ByteArray, reported: Long? = data.size.toLong()) =
            StudioDocumentImporter.importFile(name, ByteArrayInputStream(data), reported, store)

        val refused = listOf(
            "garbage.docx" to "definitely not a zip".toByteArray(),
            "truncated.docx" to byteArrayOf(0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00),
            "nobody.docx" to zipArchive("word/styles.xml" to "<w:styles/>".toByteArray()),
            "badxml.docx" to zipArchive("word/document.xml" to "<w:document><w:body><w:p>".toByteArray()),
            "entities.docx" to zipArchive("word/document.xml" to (
                "<?xml version=\"1.0\"?><!DOCTYPE document [<!ENTITY a \"ENTITY_PAYLOAD_SHOULD_NOT_APPEAR\">]>" +
                    "<document><p><r><t>&a;</t></r></p></document>").toByteArray()),
        )
        for ((name, data) in refused) {
            try {
                import(name, data)
                fail("$name should have been refused")
            } catch (error: DocxReadingError) {
                val message = error.message.orEmpty()
                assertTrue(message.isNotEmpty())
                if (name == "entities.docx") {
                    assertTrue(message, message.contains("entity", ignoreCase = true))
                    assertFalse(message.contains("ENTITY_PAYLOAD_SHOULD_NOT_APPEAR"))
                }
            }
        }

        // Reported over the cap: refused before reading. Under-reported: refused one byte past the cap.
        val oversized = ByteArray(DocxReader.MAX_FILE_BYTES + 1)
        for (reported in listOf<Long?>(oversized.size.toLong(), 10L, null)) {
            try {
                import("huge.docx", oversized, reported)
                fail("an oversized file should have been refused")
            } catch (error: DocxReadingError) {
                assertEquals(DocxReadingError.FileTooLarge(DocxReader.MAX_FILE_BYTES), error)
                assertEquals("That file is too large to import (limit is 20 MB).", error.message)
            }
        }

        for ((name, data) in listOf(
            "blank.docx" to docx("<w:p/><w:p><w:r><w:t> </w:t></w:r></w:p>"),
            "empty.docx" to ByteArray(0),
        )) {
            try {
                import(name, data)
                fail("$name should have been refused")
            } catch (error: StudioDocumentImportError) {
                assertEquals(StudioDocumentImportError.EmptyDocument, error)
            }
        }
        assertTrue(store.listWorks().isEmpty())
    }

    /** iOS `theOldDocFormatIsStillRefusedWithAMessage`. */
    @Test
    fun theOldDocFormatIsStillRefusedWithAMessage() = runBlocking {
        val data = byteArrayOf(0xD0.toByte(), 0xCF.toByte(), 0x11, 0xE0.toByte(), 0xA1.toByte(), 0xB1.toByte(), 0x1A,
            0xE1.toByte(), 0x00)
        try {
            StudioDocumentImporter.importFile("old.doc", ByteArrayInputStream(data), data.size.toLong(), store())
            fail("a .doc should have been refused")
        } catch (error: StudioDocumentImportError) {
            assertTrue(error.message.orEmpty().contains(".docx"))
        }
    }

    /** Android: a zip bomb is refused from its central directory (iOS `docxLimits`: 200:1, 25 MB an entry). */
    @Test
    fun aHostileZipIsRefusedByTheDocxLimits() {
        val bomb = zipArchive("word/document.xml" to ByteArray(2 * 1024 * 1024))
        try {
            StudioDocxImport.convertToHTML(bomb, "T")
            fail("a 1000:1 entry should have been refused")
        } catch (error: DocxReadingError.InvalidDocx) {
            assertEquals("Couldn’t open that Word document: An entry's compression ratio is implausibly high.", error.message)
        }
        val traversal = zipArchive("../word/document.xml" to documentXML("<w:p/>").toByteArray())
        try {
            StudioDocxImport.convertToHTML(traversal, "T")
            fail("an unsafe path should have been refused")
        } catch (error: DocxReadingError.InvalidDocx) {
            assertEquals("Couldn’t open that Word document: The archive contains an entry with an unsafe path.", error.message)
        }
    }

    // endregion
}
