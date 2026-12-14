package io.github.cidy02.kudos.app

import io.github.cidy02.kudos.app.AO3Link.Kind
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Port of iOS `KudosTests/AO3LinkTests.swift`. URL fixtures follow otwcode/otwarchive
 * `config/routes.rb`; every address is invented and nothing is fetched.
 */
class AO3LinkTest {
    private fun kind(url: String) = AO3Link(url).kind

    // iOS AO3LinkTests.recognizedRoutes
    @Test fun recognizedRoutes() {
        val cases = listOf(
            "https://archiveofourown.org/works/123" to Kind.Work(123, null),
            "https://archiveofourown.org/works/123/chapters/456" to Kind.Work(123, 456),
            "https://archiveofourown.org/collections/Summer/works/123" to Kind.Work(123, null),
            "https://archiveofourown.org/series/77" to Kind.Series(77),
            "https://archiveofourown.org/users/Avery" to Kind.User("Avery", null),
            "https://archiveofourown.org/users/Avery/pseuds/Avery%20Writes" to Kind.User("Avery", "Avery Writes"),
            "https://archiveofourown.org/tags/Fluff/works" to Kind.Tag("Fluff"),
            "https://archiveofourown.org/tags/Fluff" to Kind.Tag("Fluff"),
            "https://archiveofourown.org/tags/Kara%20Danvers*s*Lena%20Luthor/works" to Kind.Tag("Kara Danvers/Lena Luthor"),
            "https://archiveofourown.org/tags/Literal%2520Name" to Kind.Tag("Literal%20Name"),
            "https://archiveofourown.org/tags/A%2FB" to Kind.Tag("A/B"),
            "https://archiveofourown.org/users/Literal%2520Name" to Kind.User("Literal%20Name", null),
            "https://archiveofourown.org/works/search?work_search%5Bquery%5D=Fluff" to Kind.Search,
            "https://archiveofourown.org/collections/Summer" to Kind.Collection("Summer"),
            "https://archiveofourown.org/works/123/bookmarks" to Kind.OtherAO3,
            "http://ao3.org/works/123" to Kind.Work(123, null),
            "https://www.archiveofourown.org/works/123" to Kind.Work(123, null)
        )
        for ((url, expected) in cases) assertEquals(url, expected, kind(url))
    }

    // iOS AO3LinkTests.rejectsOtherOrigins
    @Test fun rejectsOtherOrigins() {
        listOf(
            "https://archiveofourown.org.evil.example/works/123",
            "https://fakearchiveofourown.org/works/123",
            "https://ao3.org.evil.example/works/123",
            "https://example.org/works/123",
            "javascript://archiveofourown.org/works/123",
            "file://archiveofourown.org/works/123",
            "https://archiveofourown.org:8443/works/123"
        ).forEach { assertEquals(it, Kind.NotAO3, kind(it)) }
    }

    // iOS AO3LinkTests.unsupportedPathsStayOnAO3
    @Test fun unsupportedPathsStayOnAO3() {
        listOf(
            "https://archiveofourown.org/works/nope",
            "https://archiveofourown.org/works/0",
            "https://archiveofourown.org/works/+123",
            "https://archiveofourown.org/users/login",
            "https://archiveofourown.org/users/logout",
            "https://archiveofourown.org/users/new",
            "https://archiveofourown.org/users/password",
            "https://archiveofourown.org/series/77/extra",
            "https://archiveofourown.org/tags/Fluff/bookmarks",
            "https://archiveofourown.org/chapters/456"
        ).forEach { assertEquals(it, Kind.OtherAO3, kind(it)) }
    }

    // iOS AppRouterTests.unmungesTagSlug
    @Test fun unmungesTagSlug() {
        assertEquals("Kara Danvers/Lena Luthor", AO3Link.unmungeTag("Kara Danvers*s*Lena Luthor"))
        assertEquals("Literal%20Name", AO3Link.unmungeTag("Literal%20Name"))
        assertEquals("Fluff", AO3Link.unmungeTag("Fluff"))
        assertEquals("Tony&Pepper", AO3Link.unmungeTag("Tony*a*Pepper"))
        assertEquals("Mr. Who? #1", AO3Link.unmungeTag("Mr*d* Who*q* *h*1"))
    }

    /** Only the path names the page: a query or fragment never turns into part of a tag or id. */
    @Test fun queryAndFragmentDoNotChangeTheKind() {
        assertEquals(Kind.Tag("Fluff"), kind("https://archiveofourown.org/tags/Fluff#top"))
        assertEquals(Kind.Tag("Fluff"), kind("https://archiveofourown.org/tags/Fluff?next=/works/123"))
        assertEquals(Kind.Work(5, null), kind("https://archiveofourown.org/works/5?view_adult=true#main"))
    }

    /** Hosts are compared without case; anything else on the way in stays NotAO3. */
    @Test fun edgeCasesOfTheOrigin() {
        assertEquals(Kind.Work(7, null), kind("HTTPS://ArchiveOfOurOwn.ORG/works/7"))
        assertEquals(Kind.Work(7, null), kind("  https://archiveofourown.org/works/7  "))
        assertEquals(Kind.OtherAO3, kind("https://archiveofourown.org"))
        assertEquals(Kind.NotAO3, kind("https://archiveofourown.org:443/works/7"))
        assertEquals(Kind.NotAO3, kind("ftp://archiveofourown.org/works/7"))
        assertEquals(Kind.NotAO3, kind("/works/7"))
        assertEquals(Kind.NotAO3, kind(""))
        assertEquals(Kind.NotAO3, kind("javascript:alert(1)"))
    }

    /** Decoding is strict and once: a bad escape or non-UTF-8 bytes keep the segment as written. */
    @Test fun segmentsAreDecodedOnceAndStrictly() {
        assertEquals(Kind.Tag("C++"), kind("https://archiveofourown.org/tags/C++/works"))
        assertEquals(Kind.Tag("Café"), kind("https://archiveofourown.org/tags/Caf%C3%A9"))
        assertEquals(Kind.Tag("Bad%FFName"), kind("https://archiveofourown.org/tags/Bad%FFName"))
        assertEquals(Kind.Work(12, null), kind("https://archiveofourown.org/works/%31%32"))
        // A loosely written link (a raw space) still reads, as Foundation's URL(string:) does.
        assertEquals(Kind.Tag("Slow Burn"), kind("https://archiveofourown.org/tags/Slow Burn/works"))
    }
}
