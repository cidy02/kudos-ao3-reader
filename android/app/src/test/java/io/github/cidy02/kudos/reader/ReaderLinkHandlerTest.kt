package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.app.AO3LinkAction
import io.github.cidy02.kudos.app.AO3LinkRouter
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A link tapped in a book's text goes to the app's link router (ReaderScreen `onExternalLink`
 * -> `AO3LinkOpener.openAO3Link`), as iOS `ReadiumReaderView` calls `router.openAO3Link`. These
 * are the reader's own cases, kept from the classifier the router replaced (SHELL-5).
 */
class ReaderLinkHandlerTest {
    private fun route(url: String) = AO3LinkRouter.openAO3Link(url)

    @Test
    fun ao3WorkUrlOpensTheWorkKeepingItsChapter() {
        assertEquals(AO3LinkAction.OpenWork(12345L, null), route("https://archiveofourown.org/works/12345"))
        // The chapter was dropped before; it travels with the work now.
        assertEquals(AO3LinkAction.OpenWork(678L, 99L), route("https://archiveofourown.org/works/678/chapters/99"))
    }

    @Test
    fun ao3TagUrlBecomesTagWorksDecoded() {
        assertEquals(AO3LinkAction.OpenTagWorks("Fluff"), route("https://archiveofourown.org/tags/Fluff/works"))
        assertEquals(
            AO3LinkAction.OpenTagWorks("Alternate Universe"),
            route("https://archiveofourown.org/tags/Alternate%20Universe/works")
        )
    }

    @Test
    fun ao3TagNamesAreReadAsAo3WritesThem() {
        assertEquals(
            AO3LinkAction.OpenTagWorks("Harry Potter/Ginny Weasley & Friends"),
            route("https://archiveofourown.org/tags/Harry%20Potter*s*Ginny%20Weasley%20*a*%20Friends/works")
        )
        assertEquals(AO3LinkAction.OpenTagWorks("C++"), route("https://archiveofourown.org/tags/C++/works"))
    }

    @Test
    fun ao3UserAndPseudLinksOpenTheAuthorKeepingThePseud() {
        assertEquals(AO3LinkAction.OpenAuthor(AO3AuthorRoute("avery")), route("https://archiveofourown.org/users/avery"))
        // iOS percentEncodedPseudLinkRoutesToExactNativePseud: the pseud was dropped before.
        assertEquals(
            AO3LinkAction.OpenAuthor(AO3AuthorRoute("avery", "Avery Writes")),
            route("https://archiveofourown.org/users/avery/pseuds/Avery%20Writes/works")
        )
    }

    @Test
    fun ao3ShortHostAndHttpAreAo3Too() {
        assertEquals(AO3LinkAction.OpenWork(5L, null), route("https://ao3.org/works/5"))
        assertEquals(AO3LinkAction.OpenWork(5L, 6L), route("http://archiveofourown.org/works/5/chapters/6"))
        assertEquals(AO3LinkAction.OpenInAppWeb("https://archiveofourown.org/series/8"), route("http://ao3.org/series/8"))
    }

    @Test
    fun onlyThePathNamesThePage() {
        // A query or fragment named another page, or became part of the tag (A49 F5).
        assertEquals(AO3LinkAction.OpenInAppWeb("https://archiveofourown.org/tags/Fluff/works?next=/works/123"),
            route("https://archiveofourown.org/tags/Fluff?next=/works/123"))
        assertEquals(AO3LinkAction.OpenTagWorks("Fluff"), route("https://archiveofourown.org/tags/Fluff#top"))
        assertEquals(AO3LinkAction.OpenWork(123L, null), route("https://archiveofourown.org/collections/winter/works/123"))
    }

    // iOS TagWorksRequestTests: preserve another sublisting, query, raw AO3 escapes and trailing slash.
    @Test fun tagQueriesAndOtherListingsKeepTheirExactDestination() {
        val bookmarks = "https://archiveofourown.org/tags/Fluff/bookmarks?page=2"
        assertEquals(AO3LinkAction.OpenInAppWeb(bookmarks), route(bookmarks))
        assertEquals(AO3LinkAction.OpenInAppWeb("https://archiveofourown.org/tags/Naruto%20*a*%20Manga/works?page=2"),
            route("https://archiveofourown.org/tags/Naruto%20*a*%20Manga/?page=2"))
        val works = "https://archiveofourown.org/tags/Fluff/works?page=2"
        assertEquals(AO3LinkAction.OpenInAppWeb(works), route(works))
        val privatePage = "https://archiveofourown.org/users/Alice/readings"
        assertEquals(AO3LinkAction.OpenInAppWeb(privatePage), route(privatePage))
    }

    @Test
    fun seriesAndOtherAo3PagesStayInTheApp() {
        // iOS seriesAndSearchLinksKeepTheWebsiteFallback. A work's bookmarks page opened the
        // work itself before, because "works" appeared anywhere in the path.
        val series = "https://archiveofourown.org/series/77"
        assertEquals(AO3LinkAction.OpenInAppWeb(series), route(series))
        val workBookmarks = "https://archiveofourown.org/works/123/bookmarks"
        assertEquals(AO3LinkAction.OpenInAppWeb(workBookmarks), route(workBookmarks))
    }

    @Test
    fun externalUrlGoesToTheSystemBrowser() {
        assertEquals(AO3LinkAction.OpenSystemBrowser("https://example.com/page"), route("https://example.com/page"))
    }

    @Test
    fun externalUrlContainingAo3HostIsStillExternal() {
        val url = "https://example.com/redirect?next=https://archiveofourown.org/works/12345"
        assertEquals(AO3LinkAction.OpenSystemBrowser(url), route(url))
        val lookalike = "https://archiveofourown.org.evil.example/works/12345"
        assertEquals(AO3LinkAction.OpenSystemBrowser(lookalike), route(lookalike))
    }

    @Test
    fun relativeEmptyOrNonWebLinksAreRefused() {
        assertEquals(AO3LinkAction.Refuse, route("chapter2.xhtml"))
        assertEquals(AO3LinkAction.Refuse, route("#footnote-1"))
        assertEquals(AO3LinkAction.Refuse, route("   "))
        assertEquals(AO3LinkAction.Refuse, route("javascript:alert(1)"))
        assertEquals(AO3LinkAction.Refuse, route("intent://scan#Intent;scheme=zxing;end"))
    }
}
