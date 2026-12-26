package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadParser.ChapterIndexEntry
import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.expectThrows
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.passageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS `KudosTests/AO3HTMLDownloadParserTests.swift` (T-676), one test per iOS test, named alike. */
class AO3HTMLDownloadParserTest {
    private fun rawFixture(name: String) = HTMLDownloadFixtures.string(name)
    private fun sanitizedFixture(name: String) = AO3HTMLDownloadSanitizer.sanitize(rawFixture(name))

    /**
     * iOS `realDownloadBytesAndIndexesMatchBeforeRebuild`: the byte counts and SHA-256 iOS pinned with SwiftSoup
     * 2.13.5. Android's sanitised file is the same bytes as iOS's for each shared fixture.
     */
    @Test
    fun realDownloadBytesAndIndexesMatchBeforeRebuild() {
        val fixtures = listOf(
            Triple("ao3_download_one_chapter", 2669 to "e0780a6bd2d0d7e57b2ca76cde8d855b0ff6371f8248f09f7293638cfa943607",
                listOf(ChapterIndexEntry(1, "Sodium Lamp", "8c1a6dbdf55a288b8b60b55f6bb5b58316cc3b03f98abc201a67d996129c3fd3"))),
            Triple("ao3_download_multi_chapter", 4619 to "6a4d18c7281474dfffba8cb0d273f2093c216753c2511a38e3eb5d2ab14407e9",
                listOf(
                    ChapterIndexEntry(1, "Chapter 1: The First Night", "84c2847325d22b6a4db27fbf05eb6b53b2b94e9ee47fc5b6f46f141126aff693"),
                    ChapterIndexEntry(2, "Chapter 2: Morning", "8900586a0aba903f1d57b1798ae99b4e806a9b65d0f7c4426259e307d0f47247")
                )),
            Triple("ao3_download_no_chapters", 2018 to "db938af98c08445840f490790ab3a19ef055797e13fc287225236d6be88903b2",
                emptyList()),
            Triple("ao3_download_inline_image", 2439 to "de5651282e8fdc3dd44dc9208118402b942ef8fbea80f6dd444aa145fe3cd5d3",
                listOf(ChapterIndexEntry(1, "Glass Negative", "09d7092c12f80086f47a2ad2e61139614f0cc89e0f9f04351ccec31dbfa8804a"))),
            Triple("ao3_download_wip_one_chapter", 3076 to "a4ec22e57dbd3f95659ed71dbda7e59f0d5b2daebf190adc0d7954904d47a96a",
                listOf(ChapterIndexEntry(1, "Chapter 1: The Lamp", "8351eeae7fa8991aa3427e4301c0b81b0b712b460d3075498a622763055ba13a")))
        )
        for ((name, size, entries) in fixtures) {
            val raw = rawFixture(name)
            val bytes = AO3HTMLDownloadSanitizer.sanitize(raw.encodeToByteArray())
            assertEquals(name, size.first, bytes.size)
            val fingerprint = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
                .joinToString("") { String.format(java.util.Locale.ROOT, "%02x", it.toInt() and 0xFF) }
            assertEquals(name, size.second, fingerprint)
            assertEquals(name, entries, AO3HTMLDownloadParser.chapterIndex(bytes))
            assertEquals(name, entries, AO3HTMLDownloadParser.chapterIndex(raw))
        }
    }

    @Test
    fun parsesOneChapterFixtureWithWorkTitleAndProseOnly() {
        val chapters = AO3HTMLDownloadParser.chapters(sanitizedFixture("ao3_download_one_chapter"))
        assertEquals(1, chapters.size)
        val expectedProse = "The lamp at the end of the pier stayed lit after the town went dark. " +
            "Riley counted twelve boats and wrote the number in the margin."
        assertEquals(1, chapters[0].position)
        assertEquals("Sodium Lamp", chapters[0].title)
        assertEquals(expectedProse, chapters[0].proseText)
        assertTrue(chapters[0].missingImageAltTexts.isEmpty())
        assertEquals(passageDigest(expectedProse), chapters[0].contentHash)
        assertTrue(chapters[0].isReadable)
    }

    @Test
    fun parsesMultiChapterFixtureAndExcludesSummariesAndNotes() {
        val sanitized = sanitizedFixture("ao3_download_multi_chapter")
        val chapters = AO3HTMLDownloadParser.chapters(sanitized)
        assertEquals(2, chapters.size)
        val expectedFirst = "The first night on the pier, the lamp hummed and the water took the light. " +
            "Riley stayed until the tide covered the lowest step."
        val expectedSecond = "By morning the lamp was cold. " +
            "Riley copied the count into a clean notebook and closed it."

        assertEquals(1, chapters[0].position)
        assertEquals("Chapter 1: The First Night", chapters[0].title)
        assertEquals(expectedFirst, chapters[0].proseText)
        assertEquals(passageDigest(expectedFirst), chapters[0].contentHash)
        assertNotEquals(chapters[1].contentHash, chapters[0].contentHash)

        assertEquals(2, chapters[1].position)
        assertEquals("Chapter 2: Morning", chapters[1].title)
        assertEquals(expectedSecond, chapters[1].proseText)
        assertEquals(passageDigest(expectedSecond), chapters[1].contentHash)

        // The notes are still in the saved document. A sanitiser that deletes `#endnotes`, `#endnotesN`, or the
        // afterword would otherwise leave the "not in chapter prose" checks green.
        assertTrue(sanitized.contains("id=\"endnotes1\""))
        assertTrue(sanitized.contains("The step was still there in the morning."))
        assertTrue(sanitized.contains("id=\"endnotes2\""))
        assertTrue(sanitized.contains("The notebook stayed shut."))
        assertTrue(sanitized.contains("id=\"endnotes\""))
        assertTrue(sanitized.contains("That is the whole pier."))
        for (chapter in chapters) {
            assertFalse(chapter.proseText.contains("Tide times are invented."))
            assertFalse(chapter.proseText.contains("The step was still there in the morning."))
            assertFalse(chapter.proseText.contains("The notebook stayed shut."))
            assertFalse(chapter.proseText.contains("That is the whole pier."))
        }
    }

    @Test
    fun parsesInlineImageFixtureExcludingMissingImageSpanFromProseAndHash() {
        val chapters = AO3HTMLDownloadParser.chapters(sanitizedFixture("ao3_download_inline_image"))
        assertEquals(1, chapters.size)
        val expectedProse = "The plate shows the lamp as a pale column against a dark street. " +
            "The caption is scratched into the glass."
        assertEquals(1, chapters[0].position)
        assertEquals("Glass Negative", chapters[0].title)
        assertEquals(expectedProse, chapters[0].proseText)
        assertFalse(chapters[0].proseText.contains("A glass plate negative of a street lamp"))
        assertEquals(listOf("A glass plate negative of a street lamp"), chapters[0].missingImageAltTexts)
        assertEquals(passageDigest(expectedProse), chapters[0].contentHash)
    }

    @Test
    fun parsesWIPOneOfUnknownFixtureFollowingChapterPartialMarkupAndExcludingNotes() {
        val sanitized = sanitizedFixture("ao3_download_wip_one_chapter")
        val chapters = AO3HTMLDownloadParser.chapters(sanitized)
        assertEquals(1, chapters.size)
        val expectedProse = "The lamp stayed lit while the next chapter was still unwritten."
        assertEquals(1, chapters[0].position)
        assertEquals("Chapter 1: The Lamp", chapters[0].title)
        assertEquals(expectedProse, chapters[0].proseText)
        assertEquals(passageDigest(expectedProse), chapters[0].contentHash)
        assertTrue(sanitized.contains("id=\"endnotes1\""))
        assertTrue(sanitized.contains("The rest is not written yet."))
        assertTrue(sanitized.contains("id=\"endnotes\""))
        assertTrue(sanitized.contains("More when the tide turns."))
        assertTrue(sanitized.contains("Posted as far as the lamp."))
        assertFalse(chapters[0].proseText.contains("Posted as far as the lamp."))
        assertFalse(chapters[0].proseText.contains("The rest is not written yet."))
        assertFalse(chapters[0].proseText.contains("More when the tide turns."))
    }

    @Test
    fun nestedChapterMarkupInsideProseOrNotesDoesNotAddAChapterOrMoveLaterProse() {
        val baseMulti = rawFixture("ao3_download_multi_chapter")
        val originalChapters = AO3HTMLDownloadParser.chapters(AO3HTMLDownloadSanitizer.sanitize(baseMulti))
        assertEquals(2, originalChapters.size)

        val targetNeedle = "<p>The first night on the pier, the lamp hummed and the water took the light. " +
            "Riley stayed until the tide covered the lowest step.</p>"
        val injectedProse = """
$targetNeedle
<div class="meta group">
  <h2 class="heading">Chapter 99: Nested Decoy</h2>
</div>
<div class="userstuff">
  <p>Quoted meta block inside chapter one.</p>
</div>
<p>Trailing sentence still inside chapter one.</p>
""".removePrefix("\n").removeSuffix("\n")
        val endnoteNeedle = "<blockquote class=\"userstuff\">" +
            "<p>The step was still there in the morning.</p></blockquote>"
        val injectedEndnote = """
$endnoteNeedle
<div class="meta group"><h2 class="heading">Chapter 100: Endnote Decoy</h2></div>
<div class="userstuff"><p>Decoy inside endnotes1.</p></div>
""".removePrefix("\n").removeSuffix("\n")

        val modified = baseMulti.replace(targetNeedle, injectedProse).replace(endnoteNeedle, injectedEndnote)
        assertNotEquals(baseMulti, modified)

        val chapters = AO3HTMLDownloadParser.chapters(AO3HTMLDownloadSanitizer.sanitize(modified))
        assertEquals(2, chapters.size)
        assertEquals(1, chapters[0].position)
        assertEquals("Chapter 1: The First Night", chapters[0].title)
        assertTrue(chapters[0].proseText.contains("The first night on the pier"))
        assertTrue(chapters[0].proseText.contains("Quoted meta block inside chapter one."))
        assertTrue(chapters[0].proseText.contains("Trailing sentence still inside chapter one."))
        assertFalse(chapters[0].proseText.contains("Decoy inside endnotes1."))
        // Chapter 2 must retain its exact title, position, prose, and hash.
        assertEquals(originalChapters[1], chapters[1])
        assertNotEquals(chapters[1].contentHash, chapters[0].contentHash)
        assertEquals(passageDigest(chapters[1].proseText), chapters[1].contentHash)
    }

    /** iOS `onlyLiteralASCIIEndnoteIDsCanHideAChapter`, one run per argument. */
    @Test
    fun onlyLiteralASCIIEndnoteIDsCanHideAChapter() {
        for (id in listOf("endnotes１", " endnotes1", "endnotes1 ")) {
            val fixture = rawFixture("ao3_download_one_chapter")
            val body = """<div class="userstuff">"""
            assertTrue(fixture.contains(body))
            val raw = fixture.replace(body, "<div class=\"userstuff\" id=\"$id\">")
            val scanned = AO3HTMLDownloadParser.chapters(raw)
            val sanitized = AO3HTMLDownloadParser.chaptersInRawDownload(raw.encodeToByteArray())
            assertEquals(id, 1, scanned.size)
            assertEquals(id, scanned, sanitized)
            assertTrue(id, scanned[0].proseText.contains("Riley counted"))
        }
    }

    @Test
    fun endnoteIDsAreNotPostedChaptersEvenWhenClassesLookLikeOne() {
        val raw = """
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Notes - Author - Fandom</title></head>
<body>
<div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
<div id="chapters" class="userstuff">
  <div class="meta group" id="endnotes1">
    <h2 class="heading">Chapter 9: Not a chapter</h2>
  </div>
  <div class="userstuff"><p>Body beside a note header.</p></div>
  <div class="meta group"><h2 class="heading">Heading beside a note body</h2></div>
  <div class="userstuff" id="endnotes2">
    <p>This note must not be indexed as a chapter.</p>
  </div>
  <div class="meta group">
    <h2 class="heading">Chapter 1: Real</h2>
  </div>
  <div class="userstuff">
    <p>Real chapter prose.</p>
  </div>
</div>
<div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
</body>
</html>
""".removePrefix("\n").removeSuffix("\n")
        val sanitized = AO3HTMLDownloadSanitizer.sanitize(raw)
        assertTrue(sanitized.contains("id=\"endnotes1\""))
        assertTrue(sanitized.contains("id=\"endnotes2\""))
        assertTrue(sanitized.contains("This note must not be indexed as a chapter."))
        assertTrue(sanitized.contains("Body beside a note header."))
        val chapters = AO3HTMLDownloadParser.chapters(sanitized)
        assertEquals(1, chapters.size)
        assertEquals("Chapter 1: Real", chapters[0].title)
        assertEquals("Real chapter prose.", chapters[0].proseText)
        assertFalse(chapters[0].proseText.contains("This note must not be indexed"))
        assertEquals(passageDigest("Real chapter prose."), chapters[0].contentHash)
    }

    @Test
    fun skeletonHasEmptyIndexAndEncodedIndexOmitsPlainText() {
        assertTrue(AO3HTMLDownloadParser.chapters(sanitizedFixture("ao3_download_no_chapters")).isEmpty())

        val entries = AO3HTMLDownloadParser.chapterIndex(sanitizedFixture("ao3_download_multi_chapter"))
        assertEquals(2, entries.size)
        val json = AO3HTMLDownloadParser.encodeChapterIndex(entries)
        assertFalse(json.contains("lamp hummed"))
        assertFalse(json.contains("proseText"))
        assertEquals(entries, AO3HTMLDownloadParser.decodeChapterIndex(json))
    }

    /** Android only: the stored JSON is Foundation's `JSONEncoder` with `.sortedKeys`, slashes escaped. */
    @Test
    fun encodedIndexMatchesFoundationSortedKeysJSON() {
        val json = AO3HTMLDownloadParser.encodeChapterIndex(
            listOf(ChapterIndexEntry(1, "Alex/Blake \"night\" é", "ab"), ChapterIndexEntry(2, "Two", "cd"))
        )
        assertEquals(
            """[{"contentHash":"ab","position":1,"title":"Alex\/Blake \"night\" é"},""" +
                """{"contentHash":"cd","position":2,"title":"Two"}]""",
            json
        )
        assertEquals(emptyList<ChapterIndexEntry>(), AO3HTMLDownloadParser.decodeChapterIndex(""))
        assertEquals("[]", AO3HTMLDownloadParser.encodeChapterIndex(emptyList()))
    }

    @Test
    fun parserRejectsAHundredSelfClosingDivsBeforeBuildingTheDOM() {
        val divs = "<div/>".repeat(100)
        val raw = """
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Deep - Author - Fandom</title></head>
<body>
<div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
<div id="chapters" class="userstuff">
  <h2 class="toc-heading">Deep</h2>
  <div class="userstuff">$divs</div>
</div>
<div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
</body>
</html>
""".removePrefix("\n").removeSuffix("\n")
        expectThrows(SanitizeError.InvalidMarkup) { AO3HTMLDownloadParser.chapters(raw) }
    }

    private fun unterminatedChapterPrefix(): String {
        val raw = rawFixture("ao3_download_one_chapter")
        val marker = "<div id=\"chapters\" class=\"userstuff\">"
        val index = raw.indexOf(marker)
        assertTrue(index >= 0)
        return raw.substring(0, index + marker.length)
    }

    @Test
    fun refusesMoreThan65536ChapterRegions() {
        val prefix = unterminatedChapterPrefix()
        val suffix = "</div><div id='afterword'></div></body></html>"
        val regions = "<div></div>".repeat(65_535)
        val atLimit = prefix + regions + "<div></div>" + suffix
        val layout = AO3HTMLDownloadRegionScanner.scanDocument(atLimit.encodeToByteArray())
        assertEquals(65_536, layout.chapterRegions.size)
        for (extra in listOf("<div></div><div></div>", "<h2 class='toc-heading'></h2><div></div>")) {
            val input = prefix + regions + extra + suffix
            expectThrows(SanitizeError.InvalidMarkup, extra) {
                AO3HTMLDownloadRegionScanner.scanDocument(input.encodeToByteArray())
            }
        }
    }

    @Test
    fun manyUnterminatedOpeningTagsFailAsInvalidMarkup() {
        val raw = unterminatedChapterPrefix() + "<a ".repeat(100_000)
        expectThrows(SanitizeError.InvalidMarkup) { AO3HTMLDownloadParser.chapters(raw) }
    }

    /** One pass. The same input rescanned from every `<` does not finish in a minute. */
    @Test(timeout = 60_000)
    fun unterminatedOpeningTagsAreOnePass() {
        val raw = unterminatedChapterPrefix() + "<a ".repeat(1_000_000)
        expectThrows(SanitizeError.InvalidMarkup) { AO3HTMLDownloadParser.chapters(raw) }
    }

    @Test
    fun scannerCapsItsOwnStackBeforeAnyFragmentChecks() {
        val raw = rawFixture("ao3_download_one_chapter")
        fun nested(count: Int): ByteArray {
            val tree = "<i>".repeat(count) + "x" + "</i>".repeat(count)
            return raw.replace("Riley counted", tree).encodeToByteArray()
        }
        // html/body/chapters/userstuff/p are five open elements.
        assertEquals(1, AO3HTMLDownloadRegionScanner.scanDocument(nested(67)).chapterRegions.size)
        expectThrows(SanitizeError.MarkupTooDeep(64)) { AO3HTMLDownloadRegionScanner.scanDocument(nested(68)) }
        val unmatched = unterminatedChapterPrefix() + "<div class='userstuff'>" +
            "<i>".repeat(1_000) + "</b>".repeat(1_000)
        expectThrows(SanitizeError.MarkupTooDeep(64)) {
            AO3HTMLDownloadRegionScanner.scanDocument(unmatched.encodeToByteArray())
        }
    }

    @Test
    fun parserEnforcesTheSmallerRegionDepthIndependently() {
        val raw = rawFixture("ao3_download_one_chapter")
        val deep = "<i>".repeat(63) + "x" + "</i>".repeat(63)
        val changed = raw.replace("Riley counted", deep)
        AO3HTMLDownloadRegionScanner.scanDocument(changed.encodeToByteArray())
        expectThrows(SanitizeError.MarkupTooDeep(64)) { AO3HTMLDownloadParser.chapters(changed) }
    }

    @Test
    fun requiresACompleteHTMLRootAndClosingLandmarks() {
        val raw = rawFixture("ao3_download_one_chapter")
        for (close in listOf("</html", "</html.foo>", "</html/>", "</1>", "", "</html><html></html>")) {
            val changed = raw.replace("</html>", close)
            val expected = if (close == "</html><html></html>") SanitizeError.InvalidDocumentShape else SanitizeError.InvalidMarkup
            expectThrows(expected, close) { AO3HTMLDownloadRegionScanner.scanDocument(changed.encodeToByteArray()) }
        }
        for (token in listOf("<html ", "<body>", "</head>", "id=\"preface\"", "id=\"afterword\"", "id=\"chapters\"")) {
            val changed = raw.replace(token, "")
            val expected = if (token == "<html ") SanitizeError.InvalidMarkup else SanitizeError.InvalidDocumentShape
            expectThrows(expected, token) { AO3HTMLDownloadRegionScanner.scanDocument(changed.encodeToByteArray()) }
        }
    }

    @Test
    fun unquotedSlashCannotTruncateTheSecondChapter() {
        val raw = rawFixture("ao3_download_multi_chapter")
        val original = AO3HTMLDownloadParser.chaptersInRawDownload(raw.encodeToByteArray())
        val paragraph = "<p>The first night"
        assertTrue(raw.contains(paragraph))
        val bad = raw.replace(paragraph, "<div title=path/>inside</div>$paragraph")
        expectThrows(SanitizeError.InvalidMarkup) { AO3HTMLDownloadParser.chapters(bad) }
        val good = raw.replace(paragraph, "<div title='path/'>inside</div>$paragraph")
        val chapters = AO3HTMLDownloadParser.chaptersInRawDownload(good.encodeToByteArray())
        assertEquals(2, chapters.size)
        assertEquals(original[1], chapters[1])
        assertTrue(chapters[0].proseText.contains("inside"))
    }

    @Test
    fun rawProseAndManyImageAltsHaveSeparateProvenance() {
        val raw = rawFixture("ao3_download_one_chapter")
        val images = (1..2_000).joinToString("") { "<img alt='Diagram $it' />" }
        val change = "<span class='Kudos-Missing-Image'>Riley</span>$images counted"
        val modified = raw.replace("Riley counted", change)
        val chapters = AO3HTMLDownloadParser.chaptersInRawDownload(modified.encodeToByteArray())
        val original = AO3HTMLDownloadParser.chaptersInRawDownload(raw.encodeToByteArray())
        assertEquals(1, chapters.size)
        assertEquals(original[0].proseText, chapters[0].proseText)
        assertEquals(original[0].contentHash, chapters[0].contentHash)
        assertEquals((1..2_000).map { "Diagram $it" }, chapters[0].missingImageAltTexts)
    }
}
