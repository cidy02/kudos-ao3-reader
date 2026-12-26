package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.expectThrows
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.wrapDownload
import java.util.Locale
import org.jsoup.Jsoup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android-only hostile inputs beyond iOS's own suite (HTML-1 brief). The sanitised file will be rendered later, so
 * every accepted output is checked against the same invariants: only allowlisted elements, no event handler, style,
 * source or form attribute, every href and cite one the link policy allows, exactly one CSP and no `base` or refresh.
 * Inputs the strict grammar refuses must be refused outright, never half-sanitised.
 */
class AO3HTMLDownloadHostileInputTest {
    private fun chapter(body: String, headExtra: String = "") = wrapDownload(
        headExtra = headExtra,
        chaptersInnerHTML = "<h2 class=\"toc-heading\">Hostile</h2><div class=\"userstuff\">$body</div>"
    )

    private val outputElements = AO3HTMLDownloadSanitizer.ALLOWED_TAGS + setOf("html", "head", "body", "meta", "title")
    private val allowedAttributes = setOf(
        "align", "class", "dir", "id", "lang", "title", "href", "name", "rel", "cite", "span", "width", "open",
        "start", "type", "border", "summary", "abbr", "axis", "colspan", "height", "rowspan", "scope",
        // The document's own head and root.
        "charset", "http-equiv", "content", "xmlns", "xml:lang"
    )

    /** Sanitises [raw] and checks the output invariants. Returns the output. */
    private fun assertSafe(raw: String): String {
        val output = AO3HTMLDownloadSanitizer.sanitize(raw)
        val doc = Jsoup.parse(output)
        for (element in doc.getAllElements()) {
            val name = element.normalName()
            if (name == "#root") continue
            assertTrue("element $name in $output", name in outputElements)
            for (attribute in element.attributes()) {
                val key = attribute.key.lowercase(Locale.ROOT)
                assertTrue("attribute $key on $name", key in allowedAttributes)
                assertFalse("handler $key", key.startsWith("on"))
                if (key == "href" || key == "cite") {
                    val value = attribute.value
                    assertTrue(
                        "link $value",
                        value.startsWith("#") || value.lowercase(Locale.ROOT).startsWith("https://") ||
                            value.lowercase(Locale.ROOT).startsWith("http://") || (value.startsWith("/") && !value.startsWith("//"))
                    )
                }
            }
        }
        val metas = doc.select("meta")
        assertEquals(2, metas.size)
        assertEquals(1, doc.select("meta[http-equiv=Content-Security-Policy]").size)
        assertTrue(doc.select("meta[http-equiv=refresh], base, link, script, style, iframe, object, embed, form, svg, math").isEmpty())
        assertEquals(AO3HTMLDownloadSanitizer.NEUTRAL_DOCUMENT_TITLE, doc.title())
        val lowered = output.lowercase(Locale.ROOT)
        for (scheme in listOf("javascript:", "vbscript:", "data:text", "data:image")) {
            assertFalse("$scheme in output", lowered.contains(scheme))
        }
        return output
    }

    @Test
    fun scriptAndDangerousLinkSchemesNeverSurvive() {
        val links = listOf(
            "javascript:alert(1)", "JaVaScRiPt:alert(1)", "&#106;avascript:alert(1)", "&#x6A;avascript:alert(1)",
            " javascript:alert(1)", "javascript&colon;alert(1)", "vbscript:msgbox(1)",
            "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==", "data:image/svg+xml,<svg onload=alert(1)>",
            "https:evil.example", "http://", "//evil.example/works/1", "\\\\evil.example\\works", "/works/1\\..\\x",
            "/%2e%2e/works", "/works/%2e%2e/etc", "file:///etc/passwd", "intent://scan/#Intent;scheme=zxing;end",
            "content://downloads/1", "about:blank", "blob:https://archiveofourown.org/x", "ws://evil.example"
        )
        val body = links.mapIndexed { index, href ->
            "<p><a id=\"l$index\" href=\"${href.replace("\"", "&quot;")}\">text $index</a>" +
                "<q id=\"q$index\" cite=\"${href.replace("\"", "&quot;")}\">quote $index</q></p>"
        }.joinToString("\n")
        val doc = Jsoup.parse(assertSafe(chapter(body)))
        for (index in links.indices) {
            assertFalse(links[index], doc.selectFirst("a#l$index")!!.hasAttr("href"))
            assertFalse(links[index], doc.selectFirst("q#q$index")!!.hasAttr("cite"))
            assertEquals("text $index", doc.selectFirst("a#l$index")!!.text())
        }
    }

    @Test
    fun allowedLinkFormsKeepTheirExactHref() {
        val kept = listOf(
            "#endnotes1", "HTTPS://archiveofourown.org/works/1", "https://archiveofourown.org/works/1?view_full_work=true#c2",
            "/works/1", "/users/riley/pseuds/Riley", "/tags?query=x", "/series/77"
        )
        val body = kept.mapIndexed { index, href -> "<p><a id=\"k$index\" href=\"$href\">k$index</a></p>" }.joinToString("")
        val doc = Jsoup.parse(assertSafe(chapter(body)))
        kept.forEachIndexed { index, href -> assertEquals(href, doc.selectFirst("a#k$index")!!.attr("href")) }
    }

    @Test
    fun eventHandlersStylesAndSourceAttributesAreDropped() {
        val body = """
<p onclick="a()" ONMOUSEOVER="b()" onfocus ="c()" style="background:url(https://evil.example/1)" class="keep">p</p>
<p x:onclick="d()" xmlns:x="urn:x" data-src="https://evil.example/2" tabindex="1" contenteditable="true">q</p>
<a href="/works/1" target="_blank" ping="https://evil.example/3" download="x" referrerpolicy="unsafe-url">a</a>
<img src="https://evil.example/4.png" srcset="https://evil.example/5.png 2x" sizes="1px" loading="eager" alt="Kept alt" />
<table background="https://evil.example/6.png" border="1"><tbody><tr><td background="https://evil.example/7.png">c</td></tr></tbody></table>
<ol start="3" type="i" reversed="reversed"><li value="9">i</li></ol>
<details open="anything" ontoggle="e()"><summary>s</summary>d</details>
""".trim()
        val output = assertSafe(chapter(body))
        val lowered = output.lowercase(Locale.ROOT)
        for (absent in listOf("evil.example", "onclick", "onmouseover", "onfocus", "ontoggle", "style=", "srcset", "tabindex",
            "contenteditable", "target=", "ping=", "download=", "background=", "reversed", "value=")) {
            assertFalse("$absent in output", lowered.contains(absent))
        }
        assertTrue(output.contains("""<span class="kudos-missing-image">Kept alt</span>"""))
        assertTrue(output.contains("""<details open="open">"""))
        assertTrue(output.contains("""<ol start="3" type="i">"""))
        assertTrue(output.contains("""<p class="keep">p</p>"""))
    }

    @Test
    fun headInjectionsAreReplacedByTheNeutralHead() {
        val head = """
<meta http-equiv="refresh" content="0;url=https://evil.example/" />
<meta http-equiv="Content-Security-Policy" content="default-src *" />
<base href="https://evil.example/" />
<link rel="stylesheet" href="https://evil.example/a.css" />
<script>document.write('x')</script>
<style>@import url(https://evil.example/b.css);</style>
""".trim()
        val output = assertSafe(chapter("<p>Prose.</p>", headExtra = head))
        assertFalse(output.contains("default-src *"))
        assertFalse(output.contains("evil.example"))
        assertTrue(output.contains("<title>Kudos</title>"))
    }

    @Test
    fun activeAndEmbeddedContentInTheBodyIsDroppedWithItsText() {
        val body = """
<p>A</p>
<iframe srcdoc="&lt;script&gt;alert(1)&lt;/script&gt;" src="https://evil.example/f">iframe text</iframe>
<object data="https://evil.example/o"><param name="src" value="https://evil.example/p" /><b>object text</b></object>
<embed src="https://evil.example/e" />
<video src="https://evil.example/v.mp4" poster="https://evil.example/p.png"><source src="https://evil.example/s" /><track src="https://evil.example/t" />video text</video>
<audio src="https://evil.example/a.mp3">audio text</audio>
<button formaction="https://evil.example/b">button text</button>
<input formaction="https://evil.example/i" value="input value" />
<textarea>textarea text</textarea>
<noembed>noembed text</noembed>
<noframes>noframes text</noframes>
<xmp>xmp text</xmp>
<meta http-equiv="refresh" content="0;url=https://evil.example/m" />
<base href="https://evil.example/" />
<link rel="prefetch" href="https://evil.example/l" />
<p>B</p>
""".trim()
        val output = assertSafe(chapter(body))
        for (absent in listOf("evil.example", "iframe text", "object text", "video text", "audio text", "button text",
            "input value", "textarea text", "noembed text", "noframes text", "xmp text")) {
            assertFalse("$absent in output", output.contains(absent))
        }
        assertTrue(output.contains("<p>A</p>"))
        assertTrue(output.contains("<p>B</p>"))
    }

    @Test
    fun formsSvgMathAndTemplatesRefuseTheWholeDownload() {
        for (markup in listOf(
            "<form action=\"https://evil.example/\"><p>x</p></form>",
            "<svg><script>alert(1)</script></svg>", "<svg/onload=alert(1)>", "<svg><a xlink:href=\"javascript:x\">x</a></svg>",
            "<math><mi xlink:href=\"javascript:alert(1)\">x</mi></math>", "<math><mtext><img src=x onerror=alert(1)></mtext></math>",
            "<template><script>alert(1)</script></template>", "<select><option>x</option></select>",
            "<frameset><frame src=\"https://evil.example/\" /></frameset>", "<plaintext>x",
            "<noscript><p>hidden</p></noscript>", "<style><img src=x onerror=alert(1)></style>",
            "<title><script>alert(1)</script></title>", "<script><!--</script><script>alert(1)//--></script>",
            "<section>x</section>", "<p><img src=x onerror=alert(1)></p>"
        )) {
            try {
                AO3HTMLDownloadSanitizer.sanitize(chapter(markup))
                throw AssertionError("accepted $markup")
            } catch (error: SanitizeError) {
                assertTrue("$markup: $error", error == SanitizeError.InvalidMarkup || error == SanitizeError.InvalidDocumentShape)
            }
        }
    }

    @Test
    fun entityTricksStayTextAndAreEscapedOnOutput() {
        val body = "<p id=\"e\">&lt;script&gt;alert(1)&lt;/script&gt; &#60;img src=x onerror=alert(1)&#62; " +
            "&#x3C;iframe&#x3E; &amp;lt;b&amp;gt; &#x110000; &#xD800; &#0; &quot;q&quot; &apos;a&apos; " +
            "&nbsp;&notin; &unknownentity;</p>" +
            "<p id=\"t\" title=\"&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;\">t</p>"
        val output = assertSafe(chapter(body))
        assertFalse(output.contains("<script"))
        assertFalse(output.contains("<img"))
        assertFalse(output.contains("<iframe"))
        assertTrue(output.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        assertTrue(output.contains("&lt;img src=x onerror=alert(1)&gt;"))
        assertTrue(output.contains("&amp;lt;b&amp;gt;"))
        assertTrue(output.contains("&#xa0;∉"))
        assertTrue(output.contains("&amp;unknownentity;"))
        assertTrue(output.contains("""title="&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;""""))
        val doc = Jsoup.parse(output)
        assertEquals("\">&lt;script&gt;alert(1)&lt;/script&gt;".replace("&lt;", "<").replace("&gt;", ">"), doc.selectFirst("p#t")!!.attr("title"))
        assertEquals(1, doc.select("p#e").size)
    }

    @Test
    fun encodingTricksAreRefused() {
        val valid = chapter("<p>Prose.</p>").encodeToByteArray()
        val prose = valid.decodeToString().indexOf("Prose.")
        fun withBytes(bytes: ByteArray) = valid.copyOfRange(0, prose) + bytes + valid.copyOfRange(prose, valid.size)
        // Overlong NUL, a lone continuation byte, an unpaired surrogate (CESU), and 0xFF are not UTF-8.
        for (bad in listOf(byteArrayOf(0xC0.toByte(), 0x80.toByte()), byteArrayOf(0x80.toByte()),
            byteArrayOf(0xED.toByte(), 0xA0.toByte(), 0x80.toByte()), byteArrayOf(0xFF.toByte()))) {
            expectThrows(SanitizeError.InvalidUTF8) { AO3HTMLDownloadSanitizer.sanitize(withBytes(bad)) }
            expectThrows(SanitizeError.InvalidUTF8) { AO3HTMLDownloadParser.chapters(withBytes(bad)) }
        }
        // A byte-order mark is not the leading download declaration.
        expectThrows(SanitizeError.InvalidDocumentShape) {
            AO3HTMLDownloadSanitizer.sanitize(byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()) + valid)
        }
        // UTF-16 is not UTF-8 text with the declaration at the start.
        expectThrows(SanitizeError.InvalidDocumentShape) {
            AO3HTMLDownloadSanitizer.sanitize(chapter("<p>Prose.</p>").toByteArray(Charsets.UTF_16LE))
        }
        // UTF-7 stays inert text.
        val output = assertSafe(chapter("<p>+ADw-script+AD4-alert(1)+ADw-/script+AD4-</p>"))
        assertTrue(output.contains("+ADw-script+AD4-"))
    }

    @Test
    fun structuralIdsAndClassesCannotBeForgedFromChapterText() {
        val body = "<div id=\"chapters\"><p id=\"preface\">x</p><p id=\"afterword\">y</p><p id=\"Chapters\">z</p></div>" +
            "<div id=\"endnotes1\" class=\"meta group\">n</div><a name=\"x onclick=y\">a</a><p id=\" pad\">p</p>"
        val output = assertSafe(chapter(body))
        val doc = Jsoup.parse(output)
        assertEquals(1, doc.select("#chapters").size)
        assertEquals(1, doc.select("#preface").size)
        assertEquals(1, doc.select("#afterword").size)
        assertTrue(doc.select("#Chapters").isEmpty())
        assertTrue(doc.select("a[name]").isEmpty())
        assertEquals(1, AO3HTMLDownloadParser.chapters(output).size)
    }

    @Test
    fun unterminatedAndTruncatedMarkupRefusesTheDownload() {
        val raw = chapter("<p>Prose.</p>")
        for (cut in listOf("<p title=\"x", "<p", "<!-- unterminated", "<script>", "<p><b>bold", "</div", "<a href='/works/1'")) {
            val changed = raw.replace("<p>Prose.</p>", cut)
            expectThrows(SanitizeError.InvalidMarkup, cut) { AO3HTMLDownloadSanitizer.sanitize(changed) }
        }
        // Cut anywhere in the body, the document no longer closes.
        val bytes = raw.encodeToByteArray()
        for (length in listOf(bytes.size - 1, bytes.size - 8, bytes.size / 2, 200)) {
            try {
                AO3HTMLDownloadSanitizer.sanitize(bytes.copyOf(length))
                throw AssertionError("accepted a download cut at $length")
            } catch (_: SanitizeError) {
            }
        }
    }

    /** [raw] with [count] copies of [filler] inserted before [marker], built as bytes so the heap holds it once. */
    private fun inflated(raw: String, marker: String, filler: Char, count: Int): ByteArray {
        val at = raw.indexOf(marker)
        assertTrue(at >= 0)
        val head = raw.substring(0, at).encodeToByteArray()
        val tail = raw.substring(at).encodeToByteArray()
        val bytes = ByteArray(head.size + count + tail.size)
        head.copyInto(bytes)
        bytes.fill(filler.code.toByte(), head.size, head.size + count)
        tail.copyInto(bytes, head.size + count)
        return bytes
    }

    @Test
    fun hugeInputsAreRefusedByTheirCaps() {
        val base = chapter("<p>Prose.</p>")
        val overBytes = inflated(base, "Prose.", 'x', AO3HTMLDownloadSanitizer.MAX_DOCUMENT_BYTES)
        val tooLarge = SanitizeError.DocumentTooLarge(overBytes.size, AO3HTMLDownloadSanitizer.MAX_DOCUMENT_BYTES)
        expectThrows(tooLarge) { AO3HTMLDownloadSanitizer.sanitize(overBytes) }
        expectThrows(tooLarge) { AO3HTMLDownloadParser.chapters(overBytes) }
        expectThrows(SanitizeError.EmptyDocument) { AO3HTMLDownloadSanitizer.sanitize(ByteArray(0)) }

        // A preface over 16 MiB is refused like a chapter region.
        val bigPreface = inflated(base, "Posted originally", 'y', AO3HTMLDownloadSanitizer.MAX_REGION_BYTES)
        try {
            AO3HTMLDownloadSanitizer.sanitize(bigPreface)
            throw AssertionError("accepted a preface over 16 MiB")
        } catch (error: SanitizeError.RegionTooLarge) {
            assertEquals(AO3HTMLDownloadSanitizer.MAX_REGION_BYTES, error.limit)
        }

        // A long but legal attribute value is kept whole.
        val title = "t".repeat(1_000_000)
        assertTrue(assertSafe(chapter("<p title=\"$title\">x</p>")).contains(title))
    }

    @Test
    fun outputIsAFixedPointForTheParserAndStableOnResanitising() {
        for (name in listOf("ao3_download_one_chapter", "ao3_download_multi_chapter", "ao3_download_inline_image",
            "ao3_download_wip_one_chapter", "ao3_download_no_chapters")) {
            val once = assertSafe(HTMLDownloadFixtures.string(name))
            // The sanitised file is itself a download the scanner accepts, with the same chapters.
            assertEquals(name, AO3HTMLDownloadParser.chapters(once), AO3HTMLDownloadParser.chapters(HTMLDownloadFixtures.string(name)))
            // Sanitising again changes nothing, except that the placeholder class is never accepted from input.
            if (name != "ao3_download_inline_image") assertEquals(name, once, AO3HTMLDownloadSanitizer.sanitize(once))
        }
    }
}
