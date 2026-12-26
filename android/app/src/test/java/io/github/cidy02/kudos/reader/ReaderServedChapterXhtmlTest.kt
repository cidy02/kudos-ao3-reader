package io.github.cidy02.kudos.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-18: the page hides the chapter's trailing end note only while the card shows it (iOS
 * `ReaderChapterEndFacts.servedChapterXHTML`). Mirrors the string cases of iOS
 * `ReaderChapterEndHTMLTests`; the EPUB-level cases are in [ReaderEndNoteServingTest].
 */
class ReaderServedChapterXhtmlTest {
    private val marker = "${ReaderChapterEndFacts.TRAILING_END_NOTE_MARKER}=\"\""

    private val withEndNotes = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter 7</title></head><body>
        <div class="meta group"><p>See the end of the chapter for <a href="#endnotes7">notes</a>.</p></div>
        <div class="userstuff"><p>The lantern swung over the flats.</p></div>
        <div class="meta" id="endnotes7"><p>Chapter End Notes</p>
        <blockquote class="userstuff"><p>Thank you &amp; watch out for &lt;spoilers&gt;.</p></blockquote></div>
        </body></html>
    """.trimIndent()

    private val openingOnly = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter 8</title></head><body>
        <div class="meta group"><p>Chapter Notes</p><blockquote class="userstuff"><p>Opening note only.</p></blockquote></div>
        <div class="userstuff"><p>At dawn the bell buoy rang.</p></div>
        </body></html>
    """.trimIndent()

    // iOS trailingEndNoteIsHiddenOnTheServedChapterOnlyWhileTheCardIsOn (string half)
    @Test fun anAo3EndNoteIsHiddenOnlyWhileTheCardIsOnAndItsTextStays() {
        val served = ReaderChapterEndFacts.servedChapterXHTML(withEndNotes, hideTrailingEndNote = true)
        assertTrue(served.contains(ReaderChapterEndFacts.AO3_END_NOTE_HIDE_RULE))
        assertFalse(served.contains(ReaderChapterEndFacts.CONVERTED_TRAILING_END_NOTE_HIDE_RULE))
        assertTrue(served.contains("Thank you &amp; watch out for &lt;spoilers&gt;."))
        assertTrue(served.contains("See the end of the chapter for"))
        assertTrue(ReaderChapterEndFacts.endNote(served)!!.contains("Thank you & watch out for <spoilers>."))
        assertEquals(withEndNotes, ReaderChapterEndFacts.servedChapterXHTML(withEndNotes, hideTrailingEndNote = false))
        // An opening note is never the hide target.
        assertEquals(openingOnly, ReaderChapterEndFacts.servedChapterXHTML(openingOnly, hideTrailingEndNote = true))
        // The rule cannot break the XHTML it is inlined into.
        listOf("<", ">", "&").forEach {
            assertFalse(ReaderChapterEndFacts.AO3_END_NOTE_HIDE_RULE.contains(it))
            assertFalse(ReaderChapterEndFacts.CONVERTED_TRAILING_END_NOTE_HIDE_RULE.contains(it))
        }
    }

    // iOS convertedTrailingAsideIsHiddenOnlyWhenTheCardIsOn (string half)
    @Test fun aConvertedTrailingAsideIsHiddenOnlyWhenTheCardIsOn() {
        val trailing = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
            <aside class="author-note"><p>Opening note stays visible.</p></aside>
            <p>Story prose.</p>
            <aside class="author-note"><p>Closing note &lt;moves&gt; into card.</p></aside>
            </body></html>
        """.trimIndent()
        val served = ReaderChapterEndFacts.servedChapterXHTML(trailing, hideTrailingEndNote = true)
        assertTrue(served.contains(ReaderChapterEndFacts.CONVERTED_TRAILING_END_NOTE_HIDE_RULE))
        assertFalse(served.contains("aside.author-note:last-of-type"))
        assertFalse(served.contains("[id^=\"endnotes\"]"))
        assertTrue(served.contains("Opening note stays visible."))
        assertTrue(served.contains("Closing note &lt;moves&gt; into card."))
        assertEquals(2, served.split(marker).size)
        assertTrue(served.indexOf(marker) > served.indexOf("Opening note stays visible."))
        assertTrue(ReaderChapterEndFacts.endNote(served)!!.contains("Closing note <moves> into card."))
        assertEquals(trailing, ReaderChapterEndFacts.servedChapterXHTML(trailing, hideTrailingEndNote = false))

        val leadingOnly = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
            <aside class="author-note"><p>Opening note only.</p></aside>
            <p>Story prose.</p>
            </body></html>
        """.trimIndent()
        assertEquals(leadingOnly, ReaderChapterEndFacts.servedChapterXHTML(leadingOnly, hideTrailingEndNote = true))
    }

    // iOS openingAsideInAnotherParentStaysOnThePage (string half)
    @Test fun anOpeningAsideInAnotherParentStaysOnThePage() {
        val chapter = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
            <header><aside class="author-note"><p>Opening in header.</p></aside></header>
            <section><p>Prose.</p><aside class="author-note"><p>Closing in section.</p></aside></section>
            </body></html>
        """.trimIndent()
        val served = ReaderChapterEndFacts.servedChapterXHTML(chapter, hideTrailingEndNote = true)
        assertTrue(served.contains(ReaderChapterEndFacts.CONVERTED_TRAILING_END_NOTE_HIDE_RULE))
        assertEquals(2, served.split(marker).size)
        val markedAt = served.indexOf(marker)
        assertTrue(markedAt > served.indexOf("Opening in header."))
        assertTrue(markedAt < served.indexOf("Closing in section."))
        val note = ReaderChapterEndFacts.endNote(served)!!
        assertTrue(note.contains("Closing in section."))
        assertFalse(note.contains("Opening in header."))
    }

    // iOS convertedTrailingAsideSkipsCommentsAndUnquotedClassText
    @Test fun aConvertedTrailingAsideSkipsCommentsAndUnquotedClassText() {
        val chapter = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body>
            <!-- <aside class="author-note"><p>Earlier fake.</p></aside> -->
            <p>Prose.</p>
            <aside data-note="class=foo" class="author-note"><p>Real closing.</p></aside>
            <!-- <aside class="author-note"><p>Commented closing.</p></aside> -->
            </body></html>
        """.trimIndent()
        val marked = ReaderChapterEndFacts.servedChapterXHTML(chapter, hideTrailingEndNote = true)
        assertTrue(marked.contains("data-note=\"class=foo\" class=\"author-note\" $marker>"))
        assertEquals(2, marked.split(marker).size)
        val comment = "<!-- <aside class=\"author-note\"><p>Commented closing.</p></aside> -->"
        assertTrue(marked.contains(comment))
        assertTrue(marked.indexOf(marker) < marked.indexOf(comment))
        assertEquals(marked, ReaderChapterEndFacts.servedChapterXHTML(marked, hideTrailingEndNote = true))
        assertEquals(chapter, ReaderChapterEndFacts.servedChapterXHTML(chapter, hideTrailingEndNote = false))
        val note = ReaderChapterEndFacts.endNote(marked)!!
        assertTrue(note.contains("Real closing."))
        assertFalse(note.contains("Commented closing."))
        assertFalse(note.contains("Earlier fake."))
    }

    // iOS hideStyleStaysInsideTheDocument
    @Test fun theHideStyleStaysInsideTheDocument() {
        val upper = """
            <html><HEAD><title>T</title></HEAD><BODY>
            <div id="endnotes"><p>A real closing note.</p></div>
            </BODY></html>
        """.trimIndent()
        val served = ReaderChapterEndFacts.servedChapterXHTML(upper, hideTrailingEndNote = true)
        val style = served.indexOf("id=\"kudos-hide-trailing-endnote\"")
        assertTrue(style >= 0)
        assertTrue(style < served.indexOf("</HEAD>"))
        assertTrue(style < served.lastIndexOf("</html>", ignoreCase = true))
        assertTrue(served.contains(ReaderChapterEndFacts.AO3_END_NOTE_HIDE_RULE))

        val commented = """
            <html><head><!-- </head> decoy --><title>T</title></head><body>
            <div id="endnotes"><p>A real closing note.</p></div>
            </body></html>
        """.trimIndent()
        val commentedServed = ReaderChapterEndFacts.servedChapterXHTML(commented, hideTrailingEndNote = true)
        val decoyEnd = commentedServed.indexOf("<!-- </head> decoy -->") + "<!-- </head> decoy -->".length
        val realHead = commentedServed.indexOf("</head>", decoyEnd)
        val commentedStyle = commentedServed.indexOf("id=\"kudos-hide-trailing-endnote\"")
        assertTrue(commentedStyle > decoyEnd)
        assertTrue(commentedStyle < realHead)

        val htmlOnly = "<HTML><div id=\"endnotes\"><p>A real closing note.</p></div></HTML>"
        val htmlServed = ReaderChapterEndFacts.servedChapterXHTML(htmlOnly, hideTrailingEndNote = true)
        assertTrue(htmlServed.indexOf("id=\"kudos-hide-trailing-endnote\"") in 0 until htmlServed.indexOf("</HTML>"))

        val fragment = "<div id=\"endnotes\"><p>A real closing note.</p></div>"
        assertNotNull(ReaderChapterEndFacts.endNote(fragment))
        assertEquals(fragment, ReaderChapterEndFacts.servedChapterXHTML(fragment, hideTrailingEndNote = true))

        assertEquals(served, ReaderChapterEndFacts.servedChapterXHTML(served, hideTrailingEndNote = true))
    }
}
