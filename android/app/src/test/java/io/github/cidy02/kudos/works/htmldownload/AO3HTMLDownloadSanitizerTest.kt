package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.expectThrows
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.fragment
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.occurrences
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.passageDigest
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.wrapDownload
import java.io.File
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.jsoup.Jsoup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * iOS `KudosTests/AO3HTMLDownloadSanitizerTests.swift` (T-676), one test per iOS test, named alike; a parameterised
 * iOS test is one test here that loops over the same arguments. Where iOS reparses the output with SwiftSoup to look
 * inside it, this file reparses with Jsoup.
 */
class AO3HTMLDownloadSanitizerTest {
    private fun fixture(name: String) = HTMLDownloadFixtures.string(name)

    private fun expectInvalidMarkupInChapter(markup: String) {
        expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
        val raw = wrapDownload(chaptersInnerHTML = "<h2 class=\"toc-heading\">Probe</h2><div class=\"userstuff\">$markup</div>")
        expectThrows(SanitizeError.InvalidMarkup, markup) { AO3HTMLDownloadParser.chapters(raw) }
    }

    /** otwarchive's stored HTML, including the hand-written examples and generated corpus (editor-core goldens). */
    @Test
    fun acceptsStoredEditorOutputsInDownloadChapters() {
        val golden = File(HTMLDownloadFixtures.repositoryRoot, "editor-core/test/golden/sanitize.golden.json")
        val cases = Json.parseToJsonElement(golden.readText()).jsonObject.getValue("cases").jsonArray
        var checked = 0
        val rejected = ArrayList<String>()
        for (sample in cases) {
            val id = sample.jsonObject.getValue("id").jsonPrimitive.content
            for (field in listOf("content", "notes", "summary")) {
                // Upstream errors have no stored HTML. An empty string is still an output.
                val value = (sample.jsonObject[field] as? JsonObject)?.get("html")
                if (value == null || value is JsonNull) continue
                val html = value.jsonPrimitive.content
                val raw = wrapDownload(
                    chaptersInnerHTML = "<h2 class=\"toc-heading\">Fixture</h2><div class=\"userstuff\">$html</div>"
                )
                if (id == "nested-399" || id == "nested-400") {
                    expectThrows(SanitizeError.MarkupTooDeep(64), id) { AO3HTMLDownloadSanitizer.sanitize(raw) }
                } else {
                    try {
                        AO3HTMLDownloadSanitizer.sanitize(raw)
                    } catch (error: SanitizeError) {
                        rejected.add("$id $field: $error")
                    }
                }
                checked += 1
            }
        }
        assertTrue(rejected.take(20).joinToString("\n"), rejected.isEmpty())
        assertTrue("checked $checked", checked >= 5_915)
    }

    @Test
    fun sanitizeIsDeterministicAndStabilizesAttributeOrder() {
        val raw = fixture("ao3_download_multi_chapter")
        assertEquals(AO3HTMLDownloadSanitizer.sanitize(raw), AO3HTMLDownloadSanitizer.sanitize(raw))

        val attrOrderA = wrapDownload(
            chaptersInnerHTML = "<h2 class=\"toc-heading\">One</h2>\n" +
                "<div class=\"userstuff\"><p dir=\"ltr\" align=\"center\" title=\"note\" lang=\"en\">Same paragraph. e\u0301</p></div>"
        )
        val attrOrderB = wrapDownload(
            chaptersInnerHTML = "<h2 class=\"toc-heading\">One</h2>\n" +
                "<div class=\"userstuff\"><p title=\"note\" lang=\"en\" align=\"center\" dir=\"ltr\">Same paragraph. e\u0301</p></div>"
        )
        val sanitizedA = AO3HTMLDownloadSanitizer.sanitize(attrOrderA)
        val sanitizedB = AO3HTMLDownloadSanitizer.sanitize(attrOrderB)
        assertEquals(sanitizedA, sanitizedB)
        assertTrue(sanitizedA.contains("""<p align="center" dir="ltr" lang="en" title="note">"""))
        assertTrue(sanitizedA.contains("e\u0301"))
    }

    @Test
    fun dropsActiveTagsEventHandlersStylesCSSUrlsAndInjectsCSP() {
        val hostile = wrapDownload(
            headExtra = """
<meta http-equiv="refresh" content="0;url=https://evil.example/redirect" />
<link rel="stylesheet" href="https://evil.example/sheet.css" />
<script src="https://evil.example/head.js"></script>
""".trim(),
            chaptersInnerHTML = """
<div class="meta group"><h2 class="heading">Chapter 1</h2></div>
<div class="userstuff" onclick="steal()" style="background: url(https://evil.example/inline.png)">
  <p id="kept" class="kept" dir="ltr" color="fuchsia" bgcolor="white"
    onmouseover="hover()"
    style="color: red; list-style-image: URL('https://evil.example/bullet.gif')">Kept <em>prose</em>.</p>
  <a id="archive" href="https://archiveofourown.org/works/900000001">Archive link</a>
  <font color="red">font text</font>
  <article>article text</article>
  <script>window.location = 'https://evil.example/script';</script>
  <style>@import url("https://evil.example/body.css");</style>
  <iframe src="https://evil.example/frame">iframe fallback</iframe>
  <object data="https://evil.example/obj">object fallback</object>
  <embed src="https://evil.example/embed" />
    <input type="text" value="secret" />
    <button type="submit">Submit</button>
    <textarea>textarea secret</textarea>
  <audio controls="controls"><source src="https://evil.example/a.mp3" />audio fallback</audio>
  <video controls="controls"><track src="https://evil.example/t.vtt" />video fallback</video>
  <link rel="preload" href="https://evil.example/preload" />
  <meta http-equiv="refresh" content="0;url=https://evil.example/body-refresh" />
</div>
""".trim()
        )

        val sanitized = AO3HTMLDownloadSanitizer.sanitize(hostile)
        val doc = Jsoup.parse(sanitized)
        val lowered = sanitized.lowercase(Locale.ROOT)

        assertTrue(sanitized.contains("Kept"))
        // The period is a text node after `</em>`, so the saved bytes are `prose</em>.`.
        assertTrue(sanitized.contains("<em>prose</em>."))
        for (absent in listOf("evil.example", "tracker.example", "url(", "onclick", "onmouseover")) {
            assertFalse(absent, lowered.contains(absent))
        }
        assertFalse(sanitized.contains("iframe fallback"))
        assertFalse(sanitized.contains("textarea secret"))

        val forbiddenSelector = listOf(
            "script", "iframe", "object", "embed", "form", "input", "button",
            "textarea", "audio", "video", "source", "track", "link", "style", "svg",
            "meta[http-equiv=refresh]"
        ).joinToString(", ")
        assertTrue(doc.select(forbiddenSelector).isEmpty())
        assertTrue(doc.select("[style]").isEmpty())

        val kept = doc.selectFirst("p#kept") ?: throw AssertionError("p#kept is missing")
        assertEquals("kept", kept.attr("class"))
        assertEquals("ltr", kept.attr("dir"))
        assertEquals("kept", kept.attr("id"))
        assertFalse(kept.hasAttr("color"))
        assertFalse(kept.hasAttr("bgcolor"))
        assertEquals("prose", kept.selectFirst("em")?.text())
        assertEquals("Kept prose.", kept.text())
        assertEquals("https://archiveofourown.org/works/900000001", doc.selectFirst("a#archive")!!.attr("href"))
        assertTrue(doc.select("font").isEmpty())
        assertTrue(doc.select("article").isEmpty())

        // The literal from DESIGN.md. Comparing to the constant stays green when that constant, and the meta that
        // copies it, are both weakened.
        val requiredPolicy = listOf(
            "default-src 'none'", "base-uri 'none'", "form-action 'none'", "style-src 'unsafe-inline'",
            "font-src data:", "img-src 'none'", "media-src 'none'", "frame-src 'none'", "connect-src 'none'",
            "script-src 'none'"
        ).joinToString("; ")
        val policies = doc.select("meta[http-equiv=Content-Security-Policy]")
        assertEquals(1, policies.size)
        assertEquals(requiredPolicy, policies[0].attr("content"))
    }

    @Test
    fun replacesDocumentTitleWithNeutralTitleWithoutExposingWorkMetadata() {
        for (name in listOf(
            "ao3_download_one_chapter", "ao3_download_multi_chapter", "ao3_download_inline_image",
            "ao3_download_wip_one_chapter"
        )) {
            val doc = Jsoup.parse(AO3HTMLDownloadSanitizer.sanitize(fixture(name)))
            val headHTML = doc.head().html()
            assertEquals(name, AO3HTMLDownloadSanitizer.NEUTRAL_DOCUMENT_TITLE, doc.title())
            for (secret in listOf("Sodium Lamp", "Two Nights", "Glass Negative", "One Lamp", "Riley", "riley", "Original Work")) {
                assertFalse("$name $secret", headHTML.contains(secret))
            }
        }
    }

    @Test
    fun replacesRemoteImagesWithEscapedAltSpanAndDropsEmptyAlt() {
        val sanitizedFixture = AO3HTMLDownloadSanitizer.sanitize(fixture("ao3_download_inline_image"))
        val fixtureDoc = Jsoup.parse(sanitizedFixture)
        assertTrue(fixtureDoc.select("img").isEmpty())
        assertFalse(sanitizedFixture.contains("cdn.example.org"))
        val fixtureSpans = fixtureDoc.select("span.kudos-missing-image")
        assertEquals(1, fixtureSpans.size)
        assertEquals("A glass plate negative of a street lamp", fixtureSpans[0].text())

        val mixedImages = wrapDownload(
            chaptersInnerHTML = """
<h2 class="toc-heading">Images</h2>
<div class="userstuff">
  <p><img src="https://cdn.example.org/1.png" alt="Diagram &lt;1&gt; &amp; &lt;script&gt;alert(1)&lt;/script&gt;" /></p>
  <p><img src="https://cdn.example.org/2.png" alt="" /></p>
  <p><img src="https://cdn.example.org/3.png" alt="${"   \n\t  "}" /></p>
  <p><img src="https://cdn.example.org/4.png" /></p>
</div>
""".trim()
        )
        val sanitizedMixed = AO3HTMLDownloadSanitizer.sanitize(mixedImages)
        val mixedDoc = Jsoup.parse(sanitizedMixed)
        assertTrue(mixedDoc.select("img").isEmpty())
        assertTrue(mixedDoc.select("script").isEmpty())
        assertFalse(sanitizedMixed.contains("cdn.example.org"))
        assertFalse(sanitizedMixed.contains("<script>"))
        assertTrue(sanitizedMixed.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        val spans = mixedDoc.select("span.kudos-missing-image")
        assertEquals(1, spans.size)
        assertEquals("Diagram <1> & <script>alert(1)</script>", spans[0].text())
        assertTrue(
            sanitizedMixed.contains(
                "<span class=\"kudos-missing-image\">Diagram &lt;1&gt; &amp; &lt;script&gt;alert(1)&lt;/script&gt;</span>"
            )
        )
    }

    @Test
    fun authoredMissingImageClassStaysInTheChapterHash() {
        val raw = wrapDownload(
            chaptersInnerHTML = """
<h2 class="toc-heading">Class Collision</h2>
<div class="userstuff">
  <p class="kudos-missing-image">Genuine authored prose stays.</p>
  <div class="kudos-missing-image story">Nested <em>sentence</em> stays.</div>
  <span class="kudos-missing-image" id="authored">Span prose stays.</span>
  <span class="kudos-missing-image">Span prose stays.</span>
  <span class="Kudos-Missing-Image">Case prose stays.</span>
  <p><img src="https://cdn.example.org/x.png" alt="Only the alt is a placeholder" /></p>
</div>
""".trim()
        )
        val sanitized = AO3HTMLDownloadSanitizer.sanitize(raw)
        assertTrue(sanitized.contains("<span class=\"kudos-missing-image\">Only the alt is a placeholder</span>"))
        val doc = Jsoup.parse(sanitized)
        assertTrue(doc.select("p.kudos-missing-image").isEmpty())
        assertTrue(doc.select("div.kudos-missing-image").isEmpty())
        assertTrue(doc.select("span#authored.kudos-missing-image").isEmpty())
        assertEquals("Span prose stays.", doc.selectFirst("span#authored")?.text())
        assertEquals("Nested sentence stays.", doc.selectFirst("div.story")?.text())
        val placeholders = doc.select("span.kudos-missing-image")
        assertEquals(1, placeholders.size)
        assertEquals("Only the alt is a placeholder", placeholders[0].text())

        val chapters = AO3HTMLDownloadParser.chapters(sanitized)
        assertEquals(1, chapters.size)
        val prose = chapters[0].proseText
        for (kept in listOf("Genuine authored prose stays.", "Nested sentence stays.", "Span prose stays.", "Case prose stays.")) {
            assertTrue(kept, prose.contains(kept))
        }
        assertEquals(2, occurrences(prose, "Span prose stays."))
        assertFalse(prose.contains("Only the alt is a placeholder"))
        assertEquals(listOf("Only the alt is a placeholder"), chapters[0].missingImageAltTexts)
        assertEquals(passageDigest(prose), chapters[0].contentHash)
    }

    @Test
    fun deeplyNestedMarkupUnderTheByteCapIsRejectedBeforeSerialization() {
        val shallow = wrapDownload(
            chaptersInnerHTML = "<h2 class=\"toc-heading\">Nested</h2>\n" +
                "<div class=\"userstuff\">${"<div>".repeat(4)}<p>Shallow prose.</p>${"</div>".repeat(4)}</div>"
        )
        assertTrue(AO3HTMLDownloadSanitizer.sanitize(shallow).contains("Shallow prose."))

        val extra = AO3HTMLDownloadSanitizer.MAX_MARKUP_DEPTH
        val deep = wrapDownload(
            chaptersInnerHTML = "<h2 class=\"toc-heading\">Nested</h2>\n" +
                "<div class=\"userstuff\">${"<div>".repeat(extra)}<p>Deep prose.</p>${"</div>".repeat(extra)}</div>"
        )
        expectThrows(SanitizeError.MarkupTooDeep(AO3HTMLDownloadSanitizer.MAX_MARKUP_DEPTH)) {
            AO3HTMLDownloadSanitizer.sanitize(deep)
        }
    }

    @Test
    fun rejectsNonDownloadTagNames() {
        for (markup in listOf(
            "<div_x></div>", "<div.foo></div>", "<div:foo></div>", "<script.></script>",
            "<div!></div>", "<1div></1div>", "<divé></div>", "<div_x></div_x>"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun refusesAmbiguousAttributes() {
        for (markup in listOf(
            "<span =\"x\"></span>", "<span =\">", "<span x\"></span>", "<span disabled></span>",
            "<p title=unquoted></p>", "<p title=it's>It's a lamp.</p>", "<div title=path/></div>",
            "<p title=\"a\"id=\"b\"></p>", "<p id='x' ID='y'></p>", "<p é='x'></p>",
            "<p <span></p>", "<p title='a\u0000b'></p>"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun refusesElementsOutsideTheDownloadVocabulary() {
        for (name in listOf("section", "nobr", "x")) expectInvalidMarkupInChapter("<$name>text</$name>")
    }

    /** Independent of the production set so removing a member cannot remove its test. */
    @Test
    fun blocksCannotReconstructFormattingAcrossParagraphs() {
        for (name in listOf(
            "address", "article", "blockquote", "center", "dd", "details", "div", "dl", "dt",
            "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "li", "ol",
            "p", "pre", "summary", "table", "ul"
        )) {
            val block = when (name) {
                "hr" -> "<hr>inside"
                "table" -> "<table><tbody><tr><td>inside</td></tr></tbody></table>"
                else -> "<$name>inside</$name>"
            }
            // The block itself must be valid so its own grammar cannot mask a missing guard.
            assertEquals(name, block, fragment(block))
            expectInvalidMarkupInChapter("<p><b title='long'>before$block</b></p>")
        }
    }

    /**
     * iOS `paragraphClosersCoverSwiftSoupInBodyRules`, against the parser Android pins: probe Jsoup's tree builder
     * directly, bypassing the tokenizer. Every allowed tag Jsoup lets close an open `<p>` must be one the tokenizer
     * already treats as a paragraph closer.
     */
    @Test
    fun paragraphClosersCoverJsoupInBodyRules() {
        val closers = HashSet<String>()
        for (tag in AO3HTMLDownloadSanitizer.ALLOWED_TAGS) {
            val doc = Jsoup.parseBodyFragment("<p>before<$tag id='candidate'>")
            if (doc.getElementById("candidate")?.parent()?.normalName() == "body") closers.add(tag)
        }
        assertTrue(closers.contains("div"))
        assertTrue((closers - AO3HTMLDownloadTokenizer.CLOSES_PARAGRAPH).toString(),
            (closers - AO3HTMLDownloadTokenizer.CLOSES_PARAGRAPH).isEmpty())
    }

    @Test
    fun capsNamesAndAttributeCountsIndependently() {
        val name = "a".repeat(65)
        expectInvalidMarkupInChapter("<$name></$name>")
        // Exercise the same name reader on a known element, without a vocabulary refusal.
        expectInvalidMarkupInChapter("<p $name='v'></p>")
        val attributes = (1..64).joinToString("") { " a$it='v'" }
        val valid = "<p$attributes>x</p>"
        assertEquals(valid, fragment(valid))
        expectInvalidMarkupInChapter("<p$attributes a65='v'>x</p>")
    }

    @Test
    fun limitsNodesBeforeBuildingADOM() {
        val limit = 262_144
        val failure = SanitizeError.TooManyNodes(limit)
        val breaks = "<br>".repeat(limit)
        // Exercise the inclusive boundary without allocating a quarter-million DOM nodes.
        assertEquals(limit * 4, fragment(breaks).encodeToByteArray().size)
        expectThrows(failure) { fragment("$breaks<br>") }
        expectThrows(failure) { fragment(breaks + "text") }
        val mixed = "<br>text".repeat(limit / 2)
        expectThrows(failure) { fragment("$mixed<br>") }
    }

    @Test
    fun headerAndBodyShareTheChapterNodeLimit() {
        // Two heading nodes, one body wrapper and 262,142 breaks. Each slice would pass separately. The pair must fail
        // before parsing either.
        val breaks = "<br>".repeat(262_142)
        val raw = wrapDownload(chaptersInnerHTML = "<h2 class=\"toc-heading\">Heading</h2><div class=\"userstuff\">$breaks</div>")
        val failure = SanitizeError.TooManyNodes(262_144)
        expectThrows(failure) { AO3HTMLDownloadSanitizer.sanitize(raw) }
        expectThrows(failure) { AO3HTMLDownloadParser.chapters(raw) }
    }

    @Test
    fun acceptsOnlySeparatedQuotedValuesAndRealNames() {
        val source = """<P title="it's > 1" data-key='value'>Prose.</p >"""
        assertEquals("""<P title="it's > 1" data-key='value'>Prose.</p>""", fragment(source))
    }

    @Test
    fun endTagsMustMatchExactly() {
        for (markup in listOf(
            "<div></1></div>", "<div></ div>", "<div></>", "<div></div.foo>",
            "<div></div x='1'>", "<div></div/>", "<div></div_x>", "<span></div>", "</x>", "<br></br>"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun rejectsAbruptOrInternalCommentDelimiters() {
        for (markup in listOf(
            "<!-->", "<!--->", "<!-- x --!>", "<!-- a--b -->", "<!-->x-->",
            "<!--->x-->", "<!-- x --!> -->", "<!-- a--->"
        )) {
            expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
            val raw = wrapDownload(chaptersInnerHTML = "<div>$markup</div>")
            expectThrows(SanitizeError.InvalidMarkup, markup) { AO3HTMLDownloadParser.chapters(raw) }
        }
    }

    @Test
    fun refusesDeclarationsInsideARegion() {
        for (markup in listOf("<![CDATA[x]]>", "<![cdata[>x]]>", "<?x?>", "<!x>", "<!DOCTYPE html>", "<!x\">", "<?x\">")) {
            expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
        }
    }

    @Test
    fun onlyOneLeadingDownloadDoctypeIsAllowed() {
        val raw = fixture("ao3_download_one_chapter")
        val declaration = raw.split("\n").first()
        val missing = raw.drop(declaration.length).encodeToByteArray()
        expectThrows(SanitizeError.InvalidDocumentShape) { AO3HTMLDownloadRegionScanner.scanDocument(missing) }
        for (changed in listOf(declaration + raw, raw.replace("<body>", "<body>$declaration"))) {
            expectThrows(SanitizeError.InvalidMarkup) { AO3HTMLDownloadRegionScanner.scanDocument(changed.encodeToByteArray()) }
        }
    }

    @Test
    fun onlyVoidElementsMaySelfClose() {
        for (markup in listOf("<div/>", "<span />", "<iframe/>", "<script />", "<svg/>", "<p/ >", "<br/ >")) {
            expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
        }
    }

    @Test
    fun voidElementsCountAtTheDepthBoundary() {
        val valid = "<span>".repeat(63) + "<br/><hr /><img alt='x'>" + "</span>".repeat(63)
        assertEquals(valid, fragment(valid))
        expectThrows(SanitizeError.MarkupTooDeep(64)) { fragment("<div>$valid</div>") }
    }

    @Test
    fun refusesForbiddenElementsEvenWhenBalanced() {
        for (tag in listOf("select", "svg", "math", "template", "form", "frameset", "frame", "plaintext")) {
            expectThrows(SanitizeError.InvalidMarkup, tag) { fragment("<$tag></$tag>") }
        }
    }

    @Test
    fun documentTagsAreIllegalInContent() {
        for (tag in listOf("html", "head", "body")) {
            val inner = "<div><$tag></$tag></div>"
            expectThrows(SanitizeError.InvalidDocumentShape, tag) { fragment(inner) }
            expectThrows(SanitizeError.InvalidDocumentShape, tag) {
                AO3HTMLDownloadParser.chapters(wrapDownload(chaptersInnerHTML = inner))
            }
        }
    }

    @Test
    fun tablePartsRequireTheirParents() {
        for (tag in listOf("caption", "colgroup", "thead", "tbody", "tfoot", "tr", "td", "th", "col")) {
            val markup = if (tag == "col") "<col />" else "<$tag>x</$tag>"
            expectThrows(SanitizeError.InvalidMarkup, tag) { fragment(markup) }
        }
    }

    @Test
    fun refusesImplicitOrFosteredTableParts() {
        for (markup in listOf(
            "<table><tr></tr></table>", "<table><td></td></table>", "<table><col /></table>",
            "<table><tbody><th></th></tbody></table>", "<table><thead><td></td></thead></table>",
            "<table><tfoot><td></td></tfoot></table>", "<table>misplaced</table>",
            "<table><div class='meta group'></div><div class='userstuff'>Note</div></table>",
            "<table><tbody><tr><p>text</p></tr></tbody></table>"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun explicitTableCountsEveryLevel() {
        val row = "<table><tbody><tr><td>x</td></tr></tbody></table>"
        val valid = "<div>".repeat(60) + row + "</div>".repeat(60)
        assertEquals(valid, fragment(valid))
        expectThrows(SanitizeError.MarkupTooDeep(64)) { fragment("<div>$valid</div>") }
    }

    @Test
    fun rawTextRequiresOneExactEndAndNeverReachesTheParser() {
        for (tag in listOf("script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript")) {
            val start = "<${tag.uppercase(Locale.ROOT)}>"
            val end = "</$tag >"
            assertEquals(tag, "ab", fragment("a${start}opaque${end}b"))
            for (invalid in listOf(
                start, start + "text", "$start</$tag", "$start</${tag}x>$end",
                "$start</$tag a='b'>", "$start<span></span>$end", "<$tag/>", "$start</div>$end"
            )) expectThrows(SanitizeError.InvalidMarkup, invalid) { fragment(invalid) }
        }
    }

    @Test
    fun droppedTreesAreGoneAtTheParserBoundary() {
        val source = "<div>A<object><b>hidden</b></object><audio><source /></audio>" +
            "<button>hidden</button><input><title>plain</TiTlE>B</div>"
        assertEquals("<div>AB</div>", fragment(source))
    }

    @Test
    fun mismatchesCannotReopenFormatting() {
        for (markup in listOf(
            "<p><b class='k'>x</p>", "<p><i>x<p>y</i></p>", "<form><span></form>",
            "<span><noscript></span>", "<select><title>hidden</title></select>",
            "<span></x></span>", "<b><i>x</b></i>", "<div><span></div>", "<a><a></a></a>"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun truncatedTokensAndUnclosedElementsAreRefused() {
        for (markup in listOf(
            "<", "</", "<div", "<div ", "<span title='abc", "<span title=\"ok\"",
            "<div></div", "<!-- no end", "<!--x--", "<!doctype", "<span>", "<b>x"
        )) expectThrows(SanitizeError.InvalidMarkup, markup) { fragment(markup) }
    }

    @Test
    fun previousBypassesFailBeforeAnyDOMIsBuilt() {
        val nesting = "<div>".repeat(70) + "</div>".repeat(70)
        val spans = "<span>".repeat(70) + "</span>".repeat(70)
        val repeated = listOf(
            "<div_x></div>", "<div/>", "<span></x>", "<div></1></div>",
            "<p><b class=k>x</p>", "<form><span></form>", "<span><noscript></span>"
        )
        val carried = (1..70).joinToString("") { "<p><b class='a$it'><b class='b$it'>x</p></b>" }
        val attempts = repeated.map { it.repeat(100) } + listOf(
            carried, "<span =\">$nesting\"></span>", "<span x\">$nesting\"></span>",
            "<!x\">$nesting", "<?x\">$nesting", "<![cdata[>$spans]]>",
            "<script.foo>$spans</script>", "<title>$spans</TiTlE>",
            "<title>" + "<x>".repeat(100) + "</title>",
            "<select><title>$nesting</title></select>", "<iframe/>$nesting",
            "<script/>" + "<span title=x/>".repeat(70) + "</script>",
            "<svg>" + "<path/>".repeat(70) + "</svg>",
            "<math>" + "<mi/>".repeat(70) + "</math>",
            "<plaintext>$nesting", "<!-->$nesting-->", "<!--->$nesting-->",
            "<!-- x --!>$nesting-->", "<iframe>" + "</div>".repeat(70) + "</iframe>"
        )
        for (attempt in attempts) {
            expectThrows(SanitizeError.InvalidMarkup, attempt.take(40)) { fragment(attempt) }
        }
        for (tag in listOf("iframe", "textarea", "noembed", "xmp", "style", "script", "noscript", "noframes")) {
            expectThrows(SanitizeError.InvalidMarkup, tag) { fragment("<$tag>$spans</$tag>") }
        }
    }

    @Test
    fun acceptsItemsOnlyWhereTheParserWillKeepThemInPlace() {
        val items = "<li>one<li>two</li><dt>term<dd>meaning</dd>"
        assertEquals("<li>one</li><li>two</li><dt>term</dt><dd>meaning</dd>", fragment(items))
        val wrapped = "<ul><a href='/works/1'><li>link</li></a></ul>"
        val nested = "<li><ol><li>child</li></ol></li><dd><dl><dt>term</dt></dl></dd>"
        assertEquals(wrapped + nested, fragment(wrapped + nested))
        for (invalid in listOf(
            "<li><b><li>x</li></b></li>", "<dd><div><dt>x</dt></div></dd>",
            "<dt><address><dd>x</dd></address></dt>", "<li><p><b><li>x</li></b></p></li>"
        )) expectThrows(SanitizeError.InvalidMarkup, invalid) { fragment(invalid) }
    }

    @Test
    fun annotationsAndHeadingsRespectTheCurrentNodeAndScope() {
        val ruby = "<ruby>漢<rp>(</rp><rt>kan</rt><rp>)</rp></ruby>"
        val heading = "<h2>outer<u><h3>inner</h3></u></h2><h1>next</h1>"
        val links = "<a>one</a><a>two</a>"
        assertEquals(ruby + heading + links, fragment(ruby + heading + links))
        assertEquals("<p>x(</p>", fragment("<p><rt>x</rt><rp>(</rp></p>"))
        val cell = "<ruby><table><tbody><tr><td><rt>x</rt></td></tr></tbody></table></ruby>"
        assertEquals("<ruby><table><tbody><tr><td>x</td></tr></tbody></table></ruby>", fragment(cell))
        for (invalid in listOf(
            "<ruby><b><rt>x</rt></b></ruby>", "<h2><h3>x</h3></h2>",
            "<h2><rt><h3>x</h3></rt></h2>", "<a><b><a>x</a></b></a>"
        )) expectThrows(SanitizeError.InvalidMarkup, invalid) { fragment(invalid) }
    }

    @Test
    fun literalLessThanInsideQuotesIsDataAndImageAltStaysOutOfProse() {
        val body = """<p title="I <3 you">Prose<img alt='<3'></p>"""
        val raw = wrapDownload(chaptersInnerHTML = "<h2 class=\"toc-heading\">Hearts</h2><div class=\"userstuff\">$body</div>")
        val clean = AO3HTMLDownloadSanitizer.sanitize(raw)
        assertTrue(clean.contains("""title="I &lt;3 you""""))
        assertTrue(clean.contains("""<span class="kudos-missing-image">&lt;3</span>"""))
        val chapter = AO3HTMLDownloadParser.chapters(clean).first()
        assertEquals(listOf("<3"), chapter.missingImageAltTexts)
        assertEquals(passageDigest("Prose"), chapter.contentHash)
    }

    @Test
    fun legacyObjectParametersAreVoidAndNeverReachTheParser() {
        val objectMarkup = "<object><param name='movie' value='hidden'></param><param></object>"
        assertEquals("<div>AB</div>", fragment("<div>A$objectMarkup<param/><param>B</div>"))
        expectThrows(SanitizeError.InvalidMarkup) { fragment("<param>text</param>") }
    }

    @Test
    fun stripsRawAndDecodedTextControlsButKeepsHTMLWhitespace() {
        val raw = wrapDownload(
            chaptersInnerHTML = "<div class=\"userstuff\"><p>a\u0000b\u0001c\u000Bd\u001Fe&#1;f&#x0B;g&#31;h&#0;i</p>\n" +
                "<pre>before\t\n\u000Cafter</pre></div>"
        )
        val clean = AO3HTMLDownloadSanitizer.sanitize(raw)
        assertFalse(clean.encodeToByteArray().any { it in 0..31 && it.toInt() !in listOf(9, 10, 12, 13) })
        assertTrue(clean.contains("before\t\n\u000Cafter"))
        assertTrue(clean.contains("<p>abcdefghi</p>"))
    }

    @Test
    fun classTokensUseOnlyHTMLWhitespaceAcrossBothScans() {
        // Structural classes must be literal ASCII. Exercise Unicode inside the chapter, where the sanitizer also has
        // to avoid inventing tokens.
        for (separator in listOf("\u00A0", "\u0085", "\u2028")) {
            val raw = wrapDownload(chaptersInnerHTML = "<div class=\"userstuff\"><p class=\"meta${separator}group keep\">Story.</p></div>")
            assertTrue(separator, AO3HTMLDownloadSanitizer.sanitize(raw).contains("""<p class="keep">Story.</p>"""))
        }
        for (separator in listOf("\u000B", " ", "\r", "\n", "\t", "\u000C")) {
            val raw = wrapDownload(
                chaptersInnerHTML = "<div class=\"meta${separator}group\"><h2 class=\"heading\">Title</h2></div>\n" +
                    "<div class=\"userstuff\"><p>Story.</p></div>"
            )
            val clean = AO3HTMLDownloadSanitizer.sanitize(raw)
            val expected = separator in listOf(" ", "\r", "\n", "\t", "\u000C")
            assertEquals(separator, expected, clean.contains("""class="meta group""""))
            for (document in listOf(raw, clean)) {
                val layout = AO3HTMLDownloadRegionScanner.scanDocument(document.encodeToByteArray())
                assertEquals(separator, expected, layout.chapterRegions.size == 1)
            }
        }
    }

    @Test
    fun omittedEndsAndOrdinaryCommentsRemainShallow() {
        val paragraph = (1..80).joinToString("") { "<p>Paragraph $it" }
        val list = "<li>Item".repeat(80)
        val definitions = "<dt>Term<dd>Definition".repeat(80)
        val rows = "<tr><th>Name<td>Cell".repeat(80)
        val comment = "<!-- " + "<div>".repeat(70) + " -->"
        val raw = wrapDownload(
            chaptersInnerHTML = "<h2 class=\"toc-heading\">Simple</h2>\n" +
                "<div class=\"userstuff\">$comment$paragraph<ul>$list</ul><dl>$definitions</dl>\n" +
                "<table><tbody>$rows</tbody></table><p>Visible prose.</p></div>"
        )
        val clean = AO3HTMLDownloadSanitizer.sanitize(raw)
        assertTrue(clean.contains(">Paragraph 1</p>"))
        assertTrue(clean.contains(">Paragraph 80</p>"))
        assertEquals(80, occurrences(clean, "<li>Item</li>"))
        assertEquals(80, occurrences(clean, "<dt>Term</dt><dd>Definition</dd>"))
        assertEquals(80, occurrences(clean, "<tr><th>Name</th><td>Cell</td></tr>"))
        assertFalse(clean.contains("<!--"))
        assertTrue(clean.contains("Visible prose."))
        assertEquals("", fragment("<datalist><option>x<option>y</datalist>"))
        val closed = "<p><b>x</b></p>".repeat(100)
        assertEquals(closed, fragment(closed))
    }

    @Test
    fun sanitizerChecksDepthBeforeUnwrappingUnknownParents() {
        val nested = "<article>".repeat(64) + "x" + "</article>".repeat(64)
        val raw = wrapDownload(chaptersInnerHTML = "<div class='userstuff'>$nested</div>")
        expectThrows(SanitizeError.MarkupTooDeep(64)) { AO3HTMLDownloadSanitizer.sanitize(raw) }
    }

    @Test
    fun enforcesLinkProtocolAndRelativeHrefRulesWhileKeepingLinkText() {
        val raw = wrapDownload(
            chaptersInnerHTML = """
<div class="meta group"><h2 class="heading">Chapter 1</h2></div>
<div class="userstuff">
  <p><a id="frag" href="#endnotes1">Fragment link</a></p>
  <p><a id="https" href="https://archiveofourown.org/works/900000001">HTTPS link</a></p>
  <p><a id="http" href="http://example.org/reference">HTTP link</a></p>
  <p><a id="workpath" href="/works/900000002/chapters/900000021">Archive work path</a></p>
  <p><a id="userpath" href="/users/riley/pseuds/Riley">Archive user path</a></p>
  <p><a id="mailto" href="mailto:author@example.org">Email author</a></p>
  <p><a id="ftp" href="ftp://files.example.org/story.txt">FTP mirror</a></p>
  <p><a id="js" href="javascript:alert(1)">JS link</a></p>
  <p><a id="relfile" href="chapter2.html">Relative file</a></p>
  <p><a id="dotdot" href="/works/../etc/passwd">Traversal path</a></p>
  <p><a id="localpath" href="/etc/passwd">System path</a></p>
  <p><a id="schemeless" href="//evil.example/works/900000001">Protocol-relative</a></p>
</div>
<div class="meta" id="endnotes1"><p>Chapter End Notes</p></div>
""".trim()
        )
        val doc = Jsoup.parse(AO3HTMLDownloadSanitizer.sanitize(raw))
        for ((id, href, text) in listOf(
            Triple("frag", "#endnotes1", "Fragment link"),
            Triple("https", "https://archiveofourown.org/works/900000001", "HTTPS link"),
            Triple("http", "http://example.org/reference", "HTTP link"),
            Triple("workpath", "/works/900000002/chapters/900000021", "Archive work path"),
            Triple("userpath", "/users/riley/pseuds/Riley", "Archive user path")
        )) {
            val link = doc.selectFirst("a#$id") ?: throw AssertionError("missing $id")
            assertEquals(id, href, link.attr("href"))
            assertEquals(id, text, link.text())
        }
        for ((id, text) in listOf(
            "mailto" to "Email author", "ftp" to "FTP mirror", "js" to "JS link", "relfile" to "Relative file",
            "dotdot" to "Traversal path", "localpath" to "System path", "schemeless" to "Protocol-relative"
        )) {
            val link = doc.selectFirst("a#$id") ?: throw AssertionError("missing $id")
            assertFalse(id, link.hasAttr("href"))
            assertEquals(id, text, link.text())
        }
    }

    @Test
    fun sanitizesPerDirectChildRegionOfChaptersWith16MiBRegionCap() {
        // Two 9 MiB chapters total 18 MiB (> 16 MiB), proving `#chapters` is not capped as a single blob.
        val nineMiBText = "a".repeat(9 * 1024 * 1024)
        val twoNineMiBChapters = wrapDownload(
            chaptersInnerHTML = "<div class=\"meta group\"><h2 class=\"heading\">Chapter 1</h2></div>\n" +
                "<div class=\"userstuff\"><p>$nineMiBText</p></div>\n" +
                "<div class=\"meta group\"><h2 class=\"heading\">Chapter 2</h2></div>\n" +
                "<div class=\"userstuff\"><p>$nineMiBText</p></div>"
        )
        assertTrue(
            AO3HTMLDownloadSanitizer.sanitize(twoNineMiBChapters.encodeToByteArray()).size > AO3HTMLDownloadSanitizer.MAX_REGION_BYTES
        )

        // A single chapter region over 16 MiB is rejected before the DOM is built.
        val oversizedText = "b".repeat(AO3HTMLDownloadSanitizer.MAX_REGION_BYTES)
        val header = """<div class="meta group"><h2 class="heading">Chapter 1</h2></div>"""
        val body = "<div class=\"userstuff\"><p>$oversizedText</p></div>"
        val oneOversizedChapter = wrapDownload(chaptersInnerHTML = "$header\n$body")
        expectThrows(SanitizeError.RegionTooLarge(header.length + body.length, AO3HTMLDownloadSanitizer.MAX_REGION_BYTES)) {
            AO3HTMLDownloadSanitizer.sanitize(oneOversizedChapter.encodeToByteArray())
        }
    }

    /**
     * iOS `rejectsNonDownloadPagesAndPreservesLegacyHTMLWorkSanitizer`. Android's community HTML-to-EPUB path
     * (`works/converters/HTMLWorkConverter.kt`) is untouched by this package; only the refusal half applies.
     */
    @Test
    fun rejectsNonDownloadPages() {
        for (name in listOf(
            "ao3_download_unknown_format", "ao3_download_maintenance", "ao3_download_restricted_signed_out",
            "ao3_download_work_menu", "ao3_download_missing_work", "ao3_download_work_menu_html_only",
            "ao3_download_work_menu_unavailable", "ao3_download_chapter_page", "ao3_download_adult_interstitial"
        )) expectThrows(SanitizeError.InvalidDocumentShape, name) { AO3HTMLDownloadSanitizer.sanitize(fixture(name)) }
    }
}
