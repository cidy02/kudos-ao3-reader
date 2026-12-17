package io.github.cidy02.kudos.reader

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.readium.r2.shared.publication.Locator
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ReaderSpeechSourceTest {
    @Test fun fallbackIsOnlySpokenWhenThePublicationHasNoProse() = runBlocking {
        val empty = ReaderSpeechSource { null }.withFallback(listOf("Title", "Chapter"))
        assertEquals(ReaderSpeechUnit("Title"), empty.next())
        assertEquals(ReaderSpeechUnit("Chapter"), empty.next())
        assertNull(empty.next())
        var reads = 0
        val prose = ReaderSpeechSource { if (reads++ == 0) ReaderSpeechUnit("Story") else null }
            .withFallback(listOf("Title"))
        assertEquals(0, reads)
        assertEquals("Story", prose.next()?.text)
        assertEquals(1, reads)
        assertNull(prose.next())
    }

    // READ-4: the book's own text keeps its place through the fallback wrapper; the title
    // fallback has none, so it never moves the page (iOS `TTSSpeechUnit.locator` is optional).
    @Test fun proseKeepsItsPlaceAndTheTitleFallbackHasNone() = runBlocking {
        val place = Locator.fromJSON(org.json.JSONObject(
            """{"href":"ch1.xhtml","type":"application/xhtml+xml","text":{"highlight":"Story"}}"""
        ))!!
        var reads = 0
        val prose = ReaderSpeechSource { if (reads++ == 0) ReaderSpeechUnit("Story", place) else null }
            .withFallback(listOf("Title"))
        assertEquals(place, prose.next()?.locator)
        val empty = ReaderSpeechSource { null }.withFallback(listOf("Title"))
        assertNull(empty.next()?.locator)
    }
}
