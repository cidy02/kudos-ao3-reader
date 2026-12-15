package io.github.cidy02.kudos.writing.store

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WritingAnnotationReanchorTests {
    private fun placedAnchor(outcome: WritingReanchorOutcome): WritingAnnotationAnchor =
        (outcome as? WritingReanchorOutcome.Placed)?.anchor ?: throw AssertionError("Expected a placement, got $outcome")

    /** iOS WritingDocumentPolicyTests.reanchoringReportsWhatItCanPlace. */
    @Test fun reanchoringReportsWhatItCanPlace() {
        val body = "The quick brown fox jumps over the lazy dog."
        val anchor = capture(body, "brown fox")
        assertEquals(WritingReanchorOutcome.Placed(anchor), WritingAnnotationReanchor.reanchor(anchor, body))

        val moved = placedAnchor(WritingAnnotationReanchor.reanchor(anchor, "INTRO $body"))
        assertEquals("brown fox", moved.quote)
        assertNotEquals(anchor.utf16Offset, moved.utf16Offset)

        val edited = placedAnchor(WritingAnnotationReanchor.reanchor(anchor, body.replace("brown fox", "brwn fox")))
        assertEquals("brwn fox", edited.quote)

        val context = placedAnchor(WritingAnnotationReanchor.reanchor(anchor, body.replace("quick", "quik")))
        assertEquals("brown fox", context.quote)

        assertEquals(WritingReanchorOutcome.Placed(anchor), WritingAnnotationReanchor.reanchor(anchor, body + "\n" + body))

        assertEquals(WritingReanchorOutcome.Lost, WritingAnnotationReanchor.reanchor(anchor, body.replace("brown fox", "cat")))

        val lead = "a".repeat(50) + "QUOTE" + "b".repeat(50)
        val captured = capture(lead, "QUOTE")
        assertEquals(32, captured.prefix.length)
        assertEquals(32, captured.suffix.length)

        val emoji = "Hello 👩‍💻 world"
        val emojiAnchor = capture(emoji, "world")
        // "Hello " + one Character + " " puts "world" at Character offset 8; UTF-16 counts the emoji as 5.
        val characterOffset = 8
        assertTrue(emojiAnchor.utf16Offset > characterOffset)
        assertEquals(WritingReanchorOutcome.Placed(emojiAnchor), WritingAnnotationReanchor.reanchor(emojiAnchor, emoji))
    }

    /** iOS ChapterEditorAnnotationTests.newNoteAnchorBuildsFromHTMLAndUTF16RangeIncludingTagsAndEmoji (store half). */
    @Test fun newNoteAnchorBuildsFromHTMLAndUTF16RangeIncludingTagsAndEmoji() {
        val html = "<p>Hello 👩‍💻 and <em>She always knew</em> more than she said.</p>"
        val quote = "<em>She always knew</em>"
        val start = html.indexOf(quote)
        val anchor = checkNotNull(WritingAnnotationReanchor.capture(html, start, start + quote.length))
        assertEquals(quote, anchor.quote)
        assertEquals(start, anchor.utf16Offset)
        assertTrue(anchor.prefix.endsWith(" and "))
        assertTrue(anchor.suffix.startsWith(" more than she said."))
        assertTrue(Clusters.count(anchor.prefix) <= WritingAnnotationReanchor.CONTEXT_LIMIT)
        assertTrue(Clusters.count(anchor.suffix) <= WritingAnnotationReanchor.CONTEXT_LIMIT)
        assertEquals(WritingReanchorOutcome.Placed(anchor), WritingAnnotationReanchor.reanchor(anchor, html))

        // Empty, reversed, negative and out-of-bounds ranges give no anchor.
        assertNull(WritingAnnotationReanchor.capture(html, start, start))
        assertNull(WritingAnnotationReanchor.capture(html, start + 2, start))
        assertNull(WritingAnnotationReanchor.capture(html, -1, 4))
        assertNull(WritingAnnotationReanchor.capture(html, 0, html.length + 5))
    }

    /** Swift Characters are grapheme clusters: the 32-character context keeps a whole emoji. */
    @Test fun contextCountsCharactersNotCodeUnits() {
        val body = "👩‍💻".repeat(40) + "QUOTE" + "🇳🇿".repeat(40)
        val anchor = capture(body, "QUOTE")
        assertEquals(32, Clusters.count(anchor.prefix))
        assertEquals("👩‍💻".repeat(32), anchor.prefix)
        assertEquals("🇳🇿".repeat(32), anchor.suffix)
        assertEquals(WritingReanchorOutcome.Placed(anchor), WritingAnnotationReanchor.reanchor(anchor, body))
    }

    /** A UTF-16 range that splits a Character is not a passage (Swift `String.Index(_:within:)` is nil). */
    @Test fun aRangeInsideACharacterIsNotCaptured() {
        val body = "a👩‍💻b"
        assertNull(WritingAnnotationReanchor.capture(body, 1, 3))
        assertNull(WritingAnnotationReanchor.capture(body, 2, 6))
        assertEquals("👩‍💻", WritingAnnotationReanchor.capture(body, 1, 6)?.quote)
    }

    /** Swift compares Characters by canonical equivalence, so a decomposed é is no edit at all. */
    @Test fun canonicallyEquivalentContextStillAgrees() {
        // Three accented letters in the prefix: as code points that is three edits, one more than allowed.
        val composed = "\u00c9l\u00e9onore r\u00e9sum\u00e9, then the long walk home"
        val anchor = capture(composed, "the long walk")
        val decomposed = "E\u0301le\u0301onore re\u0301sume\u0301, then the long walk home. Again: the long walk"
        val placed = placedAnchor(WritingAnnotationReanchor.reanchor(anchor, decomposed))
        assertEquals(decomposed.indexOf("the long walk"), placed.utf16Offset)
    }

    /** Two equally good passages the hint cannot separate leave the note lost, not guessed. */
    @Test fun anUnbreakableTieIsLost() {
        val body = "echo....echo"
        val between = WritingAnnotationAnchor(quote = "echo", prefix = "", suffix = "", utf16Offset = 4)
        assertEquals(WritingReanchorOutcome.Lost, WritingAnnotationReanchor.reanchor(between, body))
        val nearer = between.copy(utf16Offset = 5)
        assertEquals(8, placedAnchor(WritingAnnotationReanchor.reanchor(nearer, body)).utf16Offset)
    }

    /** iOS traps on `1...0` when a short stored prefix meets a passage at the very start; here it scores. */
    @Test fun aShortPrefixAtTheStartOfTheBodyDoesNotCrash() {
        val anchor = WritingAnnotationAnchor(quote = "quick fox", prefix = "A ", suffix = " ran", utf16Offset = 2)
        val placed = placedAnchor(WritingAnnotationReanchor.reanchor(anchor, "quick fx ran"))
        assertEquals("quick fx", placed.quote)
        assertEquals(0, placed.utf16Offset)
    }
}
