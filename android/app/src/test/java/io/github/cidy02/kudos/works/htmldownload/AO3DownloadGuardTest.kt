package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.works.htmldownload.AO3DownloadGuard.Failure
import io.github.cidy02.kudos.works.htmldownload.AO3DownloadGuard.Format
import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * iOS `KudosTests/AO3DownloadGuardTests.swift` (T-675), one test per iOS test, named alike. Each rejection changes one
 * field of a valid download, so deleting that one check accepts that case and leaves the others rejected.
 */
class AO3DownloadGuardTest {
    private companion object {
        const val ARCHIVE_HOST = "archiveofourown.org"
        const val WORK_ID = 900000001L
        const val UPDATED_AT = 1_712_016_000L
        const val HTML_URL = "https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        const val EPUB_URL = "https://archiveofourown.org/downloads/900000001/Sodium_Lamp.epub?updated_at=1712016000"
        /** 64 MiB. A literal, not [AO3DownloadGuard.HTML_BYTE_CAP], so a moved cap fails. */
        const val HTML_CAP = 67_108_864

        /** This work's id, so a search that ignores the preface header accepts the file. */
        const val PLANTED_WORK_MESSAGE =
            "<p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">other</a></p>"
    }

    private val roots = ArrayList<File>()

    @After
    fun removeTemporaryDirectories() {
        roots.forEach { it.deleteRecursively() }
    }

    private fun temporaryDirectory(): File =
        Files.createTempDirectory("ao3-download-guard-").toFile().also { roots.add(it) }

    private fun fixture(name: String) = HTMLDownloadFixtures.bytes(name)
    private fun oneChapter() = fixture("ao3_download_one_chapter")

    private fun assess(
        body: ByteArray,
        url: String = HTML_URL,
        status: Int = 200,
        mime: String = "text/html; charset=utf-8",
        format: Format = Format.HTML,
        workID: Long = WORK_ID,
        tempFile: File? = null
    ) = AO3DownloadGuard.assess(
        body = body,
        response = AO3DownloadGuard.Response(status, url, mime),
        format = format,
        workID = workID,
        archiveHost = ARCHIVE_HOST,
        tempFile = tempFile
    )

    private fun indexOf(body: ByteArray, needle: String, from: Int = 0): Int {
        val bytes = needle.encodeToByteArray()
        outer@ for (index in from..body.size - bytes.size) {
            for (offset in bytes.indices) if (body[index + offset] != bytes[offset]) continue@outer
            return index
        }
        return -1
    }

    private fun lastIndexOf(body: ByteArray, needle: String): Int {
        val bytes = needle.encodeToByteArray()
        outer@ for (index in body.size - bytes.size downTo 0) {
            for (offset in bytes.indices) if (body[index + offset] != bytes[offset]) continue@outer
            return index
        }
        return -1
    }

    private fun splice(body: ByteArray, start: Int, end: Int, replacement: String): ByteArray =
        body.copyOfRange(0, start) + replacement.encodeToByteArray() + body.copyOfRange(end, body.size)

    /** Insert `count - body.size` spaces immediately before `</html>`. */
    private fun padded(body: ByteArray, count: Int): ByteArray {
        val at = indexOf(body, "</html>")
        assertTrue(at >= 0)
        val pad = count - body.size
        assertTrue(pad >= 0)
        val out = ByteArray(count)
        body.copyInto(out, 0, 0, at)
        out.fill(0x20, at, at + pad)
        body.copyInto(out, at + pad, at, body.size)
        return out
    }

    /** Replaces the only occurrence. A second copy means the edit hit the wrong one. */
    private fun replacing(body: ByteArray, target: String, replacement: String): ByteArray {
        val at = indexOf(body, target)
        assertTrue("missing $target", at >= 0)
        assertEquals("second $target", -1, indexOf(body, target, at + target.encodeToByteArray().size))
        return splice(body, at, at + target.encodeToByteArray().size, replacement)
    }

    private fun replacingFirst(body: ByteArray, target: String, replacement: String): ByteArray {
        val at = indexOf(body, target)
        assertTrue("missing $target", at >= 0)
        return splice(body, at, at + target.encodeToByteArray().size, replacement)
    }

    private fun withSummaryLink(body: ByteArray, href: String) = replacing(
        body,
        "<blockquote class=\"userstuff\"><p>A lamp stays lit after the town goes dark.</p></blockquote>",
        "<blockquote class=\"userstuff\"><p>See <a href=\"$href\">another work</a>.</p></blockquote>"
    )

    /** Drops the first `<p class="message">…</p>`, the posted-on paragraph. */
    private fun withoutPostedOnParagraph(body: ByteArray): ByteArray {
        val start = indexOf(body, "<p class=\"message\">")
        val end = indexOf(body, "</p>", start)
        assertTrue(start >= 0 && end >= 0)
        return splice(body, start, end + 4, "")
    }

    /** Drops the posted-on paragraph's `</p>` and leaves the next one, in the summary. */
    private fun deletingPostedOnClose(body: ByteArray): ByteArray {
        val start = indexOf(body, "<p class=\"message\">")
        val end = indexOf(body, "</p>", start)
        assertTrue(start >= 0 && end >= 0)
        return splice(body, end, end + 4, "")
    }

    private fun expectKept(result: AO3DownloadGuard.Assessment, failure: Failure) {
        assertEquals(failure, result.failure)
        assertFalse(result.accepted)
        assertFalse(result.replacesStoredFile)
        assertFalse(result.updatesDownloadTimestamp)
        assertNull(result.downloadUpdatedAt)
    }

    private fun expectAccepted(result: AO3DownloadGuard.Assessment) {
        assertNull(result.failure)
        assertTrue(result.accepted)
        assertEquals(UPDATED_AT, result.downloadUpdatedAt)
    }

    private fun expectPath(url: String) = expectKept(assess(oneChapter(), url = url), Failure.Path)

    // MARK: - Valid HTML

    @Test
    fun oneChapterDownloadPasses() {
        val body = oneChapter()
        val temp = File(temporaryDirectory(), "download.html").apply { writeBytes(body) }
        val result = assess(body, tempFile = temp)
        assertNull(result.failure)
        assertTrue(result.accepted)
        assertTrue(result.replacesStoredFile)
        assertTrue(result.updatesDownloadTimestamp)
        assertEquals(UPDATED_AT, result.downloadUpdatedAt)
        assertTrue(temp.exists())
    }

    // MARK: - One field each

    @Test
    fun nonSuccessStatusIsRejected() = expectKept(assess(oneChapter(), status = 404), Failure.Status(404))

    @Test
    fun status418IsMaintenanceRegardlessOfBody() = expectKept(assess(oneChapter(), status = 418), Failure.Maintenance)

    /** `archiveofourown.org.evil.test` contains the archive name. */
    @Test
    fun foreignHostIsRejected() = expectKept(
        assess(oneChapter(), url = "https://archiveofourown.org.evil.test/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"),
        Failure.Host
    )

    @Test
    fun plainHTTPIsRejected() = expectKept(
        assess(oneChapter(), url = "http://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"),
        Failure.Host
    )

    @Test
    fun nonDefaultPortIsRejected() = expectKept(
        assess(oneChapter(), url = "https://archiveofourown.org:8443/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"),
        Failure.Host
    )

    @Test
    fun explicitHTTPSPortStillPasses() = expectAccepted(
        assess(oneChapter(), url = "https://archiveofourown.org:443/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000")
    )

    @Test
    fun userinfoOnTheArchiveHostIsRejected() = expectKept(
        assess(oneChapter(), url = "https://user@archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"),
        Failure.Host
    )

    /** Final URL is the work page, which is where a refused download redirects. */
    @Test
    fun workPagePathIsRejected() =
        expectKept(assess(oneChapter(), url = "https://archiveofourown.org/works/900000001"), Failure.Path)

    @Test
    fun wrongWorkIDInTheDownloadPathIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000003/Sodium_Lamp.html?updated_at=1712016000")

    @Test
    fun wrongExtensionInTheDownloadPathIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.epub?updated_at=1712016000")

    @Test
    fun downloadPathWithoutUpdatedAtIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html")

    @Test
    fun emptyUpdatedAtIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=")

    @Test
    fun nonNumericUpdatedAtIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=abc")

    @Test
    fun negativeUpdatedAtIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=-1")

    @Test
    fun signedUpdatedAtIsRejected() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=+1712016000")

    @Test
    fun trailingSlashIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html/?updated_at=1712016000")

    @Test
    fun doubledSlashIsNotTheDownloadRoute() {
        expectPath("https://archiveofourown.org/downloads//900000001/Sodium_Lamp.html?updated_at=1712016000")
        expectPath("https://archiveofourown.org/downloads/900000001//Sodium_Lamp.html?updated_at=1712016000")
    }

    @Test
    fun pathOutsideDownloadsIsRejected() =
        expectPath("https://archiveofourown.org/not-a-download/900000001/Sodium_Lamp.html?updated_at=1712016000")

    @Test
    fun upperCaseExtensionIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.HTML?updated_at=1712016000")

    @Test
    fun encodedSlashIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/foo%2f..%2fSodium_Lamp.html?updated_at=1712016000")

    @Test
    fun nullInTheFileNameIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodi%00um_Lamp.html?updated_at=1712016000")

    @Test
    fun emptyDownloadTitleIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/.html?updated_at=1712016000")

    @Test
    fun percentEncodedWorkIDIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/%3900000001/Sodium_Lamp.html?updated_at=1712016000")

    @Test
    fun percentEncodedDotIsNotTheExtension() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp%2ehtml?updated_at=1712016000")

    @Test
    fun percentEncodedExtensionIsNotTheDownloadRoute() =
        expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.%68%74%6d%6c?updated_at=1712016000")

    @Test
    fun dotDownloadTitlesAreRejected() {
        expectPath("https://archiveofourown.org/downloads/900000001/..html?updated_at=1712016000")
        expectPath("https://archiveofourown.org/downloads/900000001/...html?updated_at=1712016000")
    }

    @Test
    fun emptyBodyIsRejected() {
        expectKept(assess(ByteArray(0)), Failure.Empty)
        expectKept(assess(ByteArray(0), url = EPUB_URL, mime = "application/epub", format = Format.EPUB), Failure.Empty)
    }

    @Test
    fun plainTextMIMEIsRejected() = expectKept(assess(oneChapter(), mime = "text/plain"), Failure.ContentType)

    @Test
    fun bodyCutOffBeforeClosingHTMLIsRejected() {
        val body = oneChapter()
        val at = indexOf(body, "</html>")
        expectKept(assess(splice(body, at, at + 7, "")), Failure.Truncated)
    }

    @Test
    fun xhtmlStrictDoctypeIsRequired() {
        val body = replacing(oneChapter(), """<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN"""", "<!DOCTYPE html>")
        expectKept(assess(body), Failure.Shape)
    }

    @Test
    fun incompleteXHTMLDeclarationIsRejected() {
        val original = oneChapter()
        val systemAndAngle = " \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\">"
        val systemOnly = " \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\""
        expectKept(assess(replacing(original, systemAndAngle, "")), Failure.Shape)
        expectKept(assess(replacing(original, systemAndAngle, ">")), Failure.Shape)
        expectKept(assess(replacing(original, systemAndAngle, systemOnly)), Failure.Shape)
    }

    /** These four bytes keep the doctype inside the first 512, which a substring search accepts. */
    @Test
    fun doctypeMustBeTheStartOfTheDocument() =
        expectKept(assess(byteArrayOf(0x50, 0x4B, 0x03, 0x04) + oneChapter()), Failure.Shape)

    @Test
    fun prefaceIdIsRequired() =
        expectKept(assess(replacing(oneChapter(), """id="preface"""", """id="intro"""")), Failure.Shape)

    @Test
    fun prefaceMarkerIsTheDivTag() = expectKept(
        assess(replacing(oneChapter(), "<div id=\"preface\">", "<section id=\"preface\">")),
        Failure.Shape
    )

    @Test
    fun afterwordIdIsRequired() =
        expectKept(assess(replacing(oneChapter(), """id="afterword"""", """id="closing"""")), Failure.Shape)

    @Test
    fun afterwordMarkerIsTheDivTag() = expectKept(
        assess(replacing(oneChapter(), "<div id=\"afterword\">", "<section id=\"afterword\">")),
        Failure.Shape
    )

    @Test
    fun afterwordBeforePrefaceIsRejected() {
        val original = oneChapter()
        val start = indexOf(original, "<div id=\"afterword\">")
        val end = indexOf(original, "</div>", start) + 6
        val block = original.copyOfRange(start, end)
        val removed = original.copyOfRange(0, start) + original.copyOfRange(end, original.size)
        val at = indexOf(removed, "<div id=\"preface\">")
        val moved = removed.copyOfRange(0, at) + block + "\n\n".encodeToByteArray() + removed.copyOfRange(at, removed.size)
        expectKept(assess(moved), Failure.Shape)
    }

    @Test
    fun commentedOutLandmarksAreNotTheDownloadShape() {
        var body = oneChapter()
        body = replacing(body, "<div id=\"preface\">", "<!-- <div id=\"preface\"> --><div id=\"intro\">")
        body = replacing(
            body,
            "<div id=\"chapters\" class=\"userstuff\">",
            "<!-- id=\"chapters\" --><div id=\"sections\" class=\"userstuff\">"
        )
        body = replacing(body, "<div id=\"afterword\">", "<!-- <div id=\"afterword\"> --><div id=\"closing\">")
        expectKept(assess(body), Failure.Shape)
    }

    @Test
    fun commentedLandmarkBeforeThePrefaceStillPasses() = expectAccepted(
        assess(replacing(oneChapter(), "<div id=\"preface\">", "<!-- <div id=\"afterword\"> --><div id=\"preface\">"))
    )

    @Test
    fun chapterMessageWithoutChaptersIDIsRejected() {
        val body = replacing(
            oneChapter(),
            "<div id=\"chapters\" class=\"userstuff\">",
            "<div id=\"sections\" class=\"userstuff\">$PLANTED_WORK_MESSAGE"
        )
        expectKept(assess(body), Failure.Shape)
    }

    @Test
    fun closingTagInsideTheChapterDoesNotFinishACutOffFile() {
        var body = oneChapter()
        val spot = indexOf(body, "twelve boats")
        body = splice(body, spot, spot, "</html>")
        val closing = lastIndexOf(body, "</html>")
        body = splice(body, closing, closing + 7, "")
        expectKept(assess(body), Failure.Truncated)
    }

    @Test
    fun chapterThatQuotesClosingHTMLStillPasses() {
        val body = oneChapter()
        val spot = indexOf(body, "twelve boats")
        expectAccepted(assess(splice(body, spot, spot, "</html>")))
    }

    /**
     * The file is work 900000003; the URL is still 900000001. Rejection deletes the temp and does not replace the
     * previous file or its timestamp.
     */
    @Test
    fun swappedWorkFileKeepsThePreviousCopy() {
        val root = temporaryDirectory()
        val previous = File(root, "library.html")
        val previousBytes = "kept".encodeToByteArray()
        previous.writeBytes(previousBytes)
        assertTrue(previous.setLastModified(1_700_000_000_000L))
        val keptDate = previous.lastModified()
        val swapped = fixture("ao3_download_inline_image")
        val temp = File(root, "download.html").apply { writeBytes(swapped) }

        expectKept(assess(swapped, tempFile = temp), Failure.PrefaceMismatch)
        assertFalse(temp.exists())
        assertTrue(previous.readBytes().contentEquals(previousBytes))
        assertEquals(keptDate, previous.lastModified())
    }

    @Test
    fun summaryLinkDoesNotReplaceThePrefaceWorkLink() {
        val original = oneChapter()
        val summary = "https://archiveofourown.org/works/900000001"
        val invalidHref = withSummaryLink(
            replacing(
                original,
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"https://archiveofourown.org/works/900000001/chapters/1\""
            ),
            summary
        )
        val missingAnchor = withSummaryLink(
            replacing(
                original,
                "<a href=\"https://archiveofourown.org/works/900000001\">https://archiveofourown.org/works/900000001</a>",
                "https://archiveofourown.org/works/900000001"
            ),
            summary
        )
        expectKept(assess(invalidHref), Failure.PrefaceMismatch)
        expectKept(assess(missingAnchor), Failure.PrefaceMismatch)
    }

    @Test
    fun summaryLinkToAnotherWorkStillPasses() =
        expectAccepted(assess(withSummaryLink(oneChapter(), "https://archiveofourown.org/works/900000003")))

    @Test
    fun messageAfterChaptersDoesNotSupplyTheWorkID() {
        val renamed = replacingFirst(oneChapter(), "<p class=\"message\">", "<p class=\"posted\">")
        val body = replacing(
            renamed,
            "<div id=\"chapters\" class=\"userstuff\">",
            "<div id=\"chapters\" class=\"userstuff\"><p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">other</a></p>"
        )
        expectKept(assess(body), Failure.PrefaceMismatch)
    }

    @Test
    fun summaryMessageDoesNotSupplyTheWorkID() {
        val body = replacing(
            withoutPostedOnParagraph(oneChapter()),
            "<blockquote class=\"userstuff\"><p>A lamp stays lit after the town goes dark.</p></blockquote>",
            "<blockquote class=\"userstuff\">$PLANTED_WORK_MESSAGE</blockquote>"
        )
        expectKept(assess(body), Failure.PrefaceMismatch)
    }

    @Test
    fun messageBeforePrefaceDoesNotSupplyTheWorkID() {
        val body = replacing(
            withoutPostedOnParagraph(oneChapter()),
            "<div id=\"preface\">",
            "$PLANTED_WORK_MESSAGE\n<div id=\"preface\">"
        )
        expectKept(assess(body), Failure.PrefaceMismatch)
    }

    @Test
    fun postedOnParagraphMustCloseBeforeTheMetaDiv() =
        expectKept(assess(deletingPostedOnClose(oneChapter())), Failure.PrefaceMismatch)

    @Test
    fun prefaceWorkLinkOnPlainHTTPIsRejected() = expectKept(
        assess(
            replacing(
                oneChapter(),
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"http://archiveofourown.org/works/900000001\""
            )
        ),
        Failure.PrefaceMismatch
    )

    @Test
    fun prefaceWorkLinkToASeriesIsRejected() = expectKept(
        assess(
            replacing(
                oneChapter(),
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"https://archiveofourown.org/series/900000001\""
            )
        ),
        Failure.PrefaceMismatch
    )

    @Test
    fun prefaceWorkLinkOnAForeignHostIsRejected() = expectKept(
        assess(
            replacing(
                oneChapter(),
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"https://evil.example/works/900000001\""
            )
        ),
        Failure.PrefaceMismatch
    )

    @Test
    fun prefaceWorkLinkUnderAUserPathIsRejected() = expectKept(
        assess(
            replacing(
                oneChapter(),
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"https://archiveofourown.org/users/x/works/900000001\""
            )
        ),
        Failure.PrefaceMismatch
    )

    @Test
    fun prefaceWorkLinkWithALeadingZeroIsRejected() = expectKept(
        assess(
            replacing(
                oneChapter(),
                "href=\"https://archiveofourown.org/works/900000001\"",
                "href=\"https://archiveofourown.org/works/0900000001\""
            )
        ),
        Failure.PrefaceMismatch
    )

    @Test
    fun commentedOutWorkLinkDoesNotSupplyThePrefaceID() {
        val anchor = "<a href=\"https://archiveofourown.org/works/900000001\">https://archiveofourown.org/works/900000001</a>"
        val other = "<a href=\"https://archiveofourown.org/works/900000003\">https://archiveofourown.org/works/900000003</a>"
        expectKept(assess(replacing(oneChapter(), anchor, "<!-- $anchor --> $other")), Failure.PrefaceMismatch)
    }

    @Test
    fun commentedLinkToAnotherWorkStillPasses() {
        val anchor = "<a href=\"https://archiveofourown.org/works/900000001\">https://archiveofourown.org/works/900000001</a>"
        expectAccepted(
            assess(
                replacing(
                    oneChapter(),
                    anchor,
                    "<!-- <a href=\"https://archiveofourown.org/works/900000003\">other</a> --> $anchor"
                )
            )
        )
    }

    @Test
    fun commentedPrefaceDoesNotWidenOntoAnotherWorksLink() {
        val decoy = "<!-- <div id=\"preface\"> -->" +
            "<p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">x</a></p>\n" +
            "<div id=\"preface\">"
        expectKept(
            assess(replacing(fixture("ao3_download_inline_image"), "<div id=\"preface\">", decoy)),
            Failure.PrefaceMismatch
        )
    }

    @Test
    fun commentedMessageTagsDoNotFrameAnotherWorksLink() {
        val framed = "<!-- <p class=\"message\"> -->" +
            "<a href=\"https://archiveofourown.org/works/900000001\">x</a>" +
            "<!-- </p> -->\n<p class=\"message\">"
        expectKept(
            assess(replacingFirst(fixture("ao3_download_inline_image"), "<p class=\"message\">", framed)),
            Failure.PrefaceMismatch
        )
    }

    @Test
    fun commentedMetaBeforeThePostedOnParagraphStillPasses() = expectAccepted(
        assess(replacing(oneChapter(), "<div id=\"preface\">", "<div id=\"preface\">\n<!-- <div class=\"meta\"> -->"))
    )

    @Test
    fun commentedMessageBeforeThePostedOnParagraphStillPasses() = expectAccepted(
        assess(
            replacingFirst(
                oneChapter(),
                "<p class=\"message\">",
                "<!-- <p class=\"message\">old</p> -->\n<p class=\"message\">"
            )
        )
    )

    @Test
    fun commentedCloseBeforeTheWorkLinkStillPasses() = expectAccepted(
        assess(replacingFirst(oneChapter(), "<p class=\"message\">", "<p class=\"message\"><!-- </p> -->"))
    )

    @Test
    fun hrefBytesInTheTitleDoNotSupplyTheWorkID() = expectAccepted(
        assess(
            replacing(
                oneChapter(),
                "<b>Sodium Lamp</b>",
                "<b>href=\"https://archiveofourown.org/works/900000003\"</b>"
            )
        )
    )

    // MARK: - Size

    @Test
    fun htmlAtExactly64MiBPasses() {
        val body = padded(oneChapter(), HTML_CAP)
        assertEquals(HTML_CAP, body.size)
        expectAccepted(assess(body))
    }

    @Test
    fun htmlOneByteOver64MiBIsRejected() {
        val body = padded(oneChapter(), HTML_CAP + 1)
        assertEquals(HTML_CAP + 1, body.size)
        expectKept(assess(body), Failure.TooLarge)
    }

    /** EPUB does not use the HTML cap. The payload is 65 MiB, under the EPUB package limits. */
    @Test
    fun largeEPUBUnderPackageLimitsPasses() {
        val body = HTMLDownloadFixtures.zip(
            HTMLDownloadFixtures.minimalValidEPUBEntries +
                HTMLDownloadFixtures.ZipEntry("OEBPS/pad.txt", ByteArray(65 * 1024 * 1024))
        )
        assertTrue(body.size > HTML_CAP)
        expectAccepted(assessEPUB(body))
    }

    // MARK: - EPUB arm

    @Test
    fun epubMagicAndPackagePass() {
        val result = assessEPUB(HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries))
        assertTrue(result.accepted)
        assertNull(result.failure)
    }

    @Test
    fun htmlLabelledEPUBIsRejected() {
        val body = oneChapter()
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(body) }
        expectKept(
            assess(body, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = temp),
            Failure.NotEPUB
        )
    }

    @Test
    fun epubLabelledHTMLFailsTheHTMLArm() = expectKept(
        assess(HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries), mime = "text/html"),
        Failure.Shape
    )

    @Test
    fun zipMagicIsRequiredOnTheBody() {
        val body = HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries)
        body[0] = 0
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(body) }
        expectKept(
            assess(body, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = temp),
            Failure.NotEPUB
        )
    }

    /** The file the package check would read is a different valid EPUB, so deleting the byte compare accepts. */
    @Test
    fun inspectedEPUBMustBeTheResponseBody() {
        val epub = HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries)
        val body = epub.copyOf()
        val index = body.size / 2
        body[index] = (body[index].toInt() xor 0xFF).toByte()
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(epub) }
        expectKept(
            assess(body, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = temp),
            Failure.NotEPUB
        )
    }

    @Test
    fun packageInspectionIsRequired() {
        val zip = HTMLDownloadFixtures.zip(listOf(HTMLDownloadFixtures.ZipEntry("readme.txt", "hi".encodeToByteArray())))
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(zip) }
        expectKept(
            assess(zip, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = temp),
            Failure.NotEPUB
        )
    }

    @Test
    fun epubContentTypeMustBeApplicationEpub() {
        val body = HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries)
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(body) }
        expectKept(
            assess(body, url = EPUB_URL, mime = "application/epub+zip", format = Format.EPUB, tempFile = temp),
            Failure.ContentType
        )
    }

    /** Android only: a directory passed as the temp file is refused and, unlike iOS's `removeItem`, left in place. */
    @Test
    fun directoryAsTheEPUBTempFileIsRefusedAndKept() {
        val body = HTMLDownloadFixtures.zip(HTMLDownloadFixtures.minimalValidEPUBEntries)
        val directory = File(temporaryDirectory(), "download.epub").apply { mkdirs() }
        File(directory, "inside.txt").writeText("kept")
        expectKept(
            assess(body, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = directory),
            Failure.NotEPUB
        )
        assertTrue(File(directory, "inside.txt").isFile)
    }

    // MARK: - Maintenance

    @Test
    fun liveMaintenancePageAt200FailsShape() =
        expectKept(assess(HTMLDownloadFixtures.liveMaintenancePage()), Failure.Shape)

    /** `ao3_download_maintenance.html` is `public/nomaintenance.html`. */
    @Test
    fun snapshotMaintenancePageAt200FailsShape() =
        expectKept(assess(fixture("ao3_download_maintenance")), Failure.Shape)

    @Test
    fun liveMaintenancePageAt503IsMaintenance() =
        expectKept(assess(HTMLDownloadFixtures.liveMaintenancePage(), status = 503), Failure.Maintenance)

    @Test
    fun snapshotMaintenancePageAt503IsMaintenance() {
        val body = fixture("ao3_download_maintenance")
        assertFalse(AO3Client.isMaintenancePage(body))
        expectKept(assess(body, status = 503), Failure.Maintenance)
    }

    /** A passed HTML arm is not matched as maintenance, even when `isMaintenancePage` is true of the bytes. */
    @Test
    fun chapterThatSaysTheArchiveIsDownStillPasses() {
        val body = oneChapter()
        val spot = indexOf(body, "twelve boats")
        val changed = splice(
            body, spot, spot,
            "<h2>The archive is down for maintenance.</h2><p>AO3 is temporarily down for maintenance.</p>"
        )
        assertTrue(AO3Client.isMaintenancePage(changed))
        expectAccepted(assess(changed))
    }

    private fun assessEPUB(body: ByteArray): AO3DownloadGuard.Assessment {
        val temp = File(temporaryDirectory(), "download.epub").apply { writeBytes(body) }
        return assess(body, url = EPUB_URL, mime = "application/epub", format = Format.EPUB, tempFile = temp)
    }
}
