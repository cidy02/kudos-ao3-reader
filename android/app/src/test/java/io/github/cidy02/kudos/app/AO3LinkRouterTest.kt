package io.github.cidy02.kudos.app

import io.github.cidy02.kudos.app.AO3LinkAction.OpenAuthor
import io.github.cidy02.kudos.app.AO3LinkAction.OpenInAppWeb
import io.github.cidy02.kudos.app.AO3LinkAction.OpenSystemBrowser
import io.github.cidy02.kudos.app.AO3LinkAction.OpenTagWorks
import io.github.cidy02.kudos.app.AO3LinkAction.OpenWork
import io.github.cidy02.kudos.app.AO3LinkAction.Refuse
import io.github.cidy02.kudos.app.AO3LinkRouter.Navigation
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.works.WorkDetailSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Port of the link cases in iOS `KudosTests/AppRouterTests.swift` and
 * `KudosTests/AppRouterM19Tests.swift`. iOS asserts router state (`pendingURL`,
 * `pendingTagWorks`, `isPresentingWebBrowser`); Android's router is a pure decision, so these
 * assert the decision and then the navigation it becomes. Every address is invented.
 */
class AO3LinkRouterTest {
    private val router = AO3LinkRouter

    // iOS AppRouterTests.tagLinkRoutesToNativeTagWorks
    @Test fun tagLinkRoutesToNativeTagWorks() {
        for (path in listOf("/tags/Fluff", "/tags/Fluff/works")) {
            assertEquals(path, OpenTagWorks("Fluff"), router.openAO3Link("https://archiveofourown.org$path"))
        }
    }

    // iOS AppRouterTests.encodedSlashTagInfoURLBecomesAWorksListing
    @Test fun encodedSlashTagInfoUrlBecomesAWorksListing() {
        assertEquals(OpenTagWorks("A/B"), router.openAO3Link("https://archiveofourown.org/tags/A%2FB"))
        assertEquals("https://archiveofourown.org/tags/A%2FB/works",
            router.tagWorksListing("https://archiveofourown.org/tags/A%2FB"))
    }

    // iOS AppRouterTests.workLinksPresentDetailWithoutChangingTabs
    @Test fun workLinksOpenTheNativeWorkWithTheirChapter() {
        assertEquals(OpenWork(123, null), router.openAO3Link("https://archiveofourown.org/works/123"))
        assertEquals(OpenWork(123, 456), router.openAO3Link("https://archiveofourown.org/works/123/chapters/456"))
        assertEquals(OpenWork(123, null), router.openAO3Link("https://archiveofourown.org/collections/Summer/works/123"))
        // Pushed on the current tab's stack: the tab doesn't change.
        assertEquals(
            Navigation.Push(Routes.workDetail(NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.Ao3WorkId(123)))),
            router.navigation(OpenWork(123, null), onAccountSheet = false, isDemo = false)
        )
    }

    // WORK-4 (iOS `LinkedWorkLandingView(workID:chapterID:)`): the chapter travels with the work.
    @Test fun aChapterLinkCarriesItsChapterToWorkDetail() {
        val source = NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.Ao3WorkId(123))
        assertEquals(
            Navigation.Push(Routes.workDetail(source, linkedChapterId = 456)),
            router.navigation(OpenWork(123, 456), onAccountSheet = false, isDemo = false)
        )
        assertEquals("work-detail/ao3%3A123?chapter=456", Routes.workDetail(source, linkedChapterId = 456))
        assertEquals("work-detail/ao3%3A123", Routes.workDetail(source, linkedChapterId = null))
        // From the Account sheet the work still opens on Home, with its chapter.
        assertEquals(
            Navigation.LeaveAccount(Routes.Home, Routes.workDetail(source, linkedChapterId = 456)),
            router.navigation(OpenWork(123, 456), onAccountSheet = true, isDemo = false)
        )
    }

    // iOS AppRouterTests.seriesAndSearchLinksKeepTheWebsiteFallback
    @Test fun seriesSearchAndCollectionLinksKeepTheWebsiteFallback() {
        listOf(
            "/series/77", "/works/search?work_search%5Bquery%5D=Fluff", "/collections/Summer",
            "/works/123/bookmarks", "/comments/42"
        ).forEach { path ->
            val url = "https://archiveofourown.org$path"
            assertEquals(path, OpenInAppWeb(url), router.openAO3Link(url))
        }
    }

    // iOS AppRouterTests.lookalikeTagHostFallsBackToOpenInsteadOfNativeTagWorks and
    // lookalikeHostIsNotRoutedAsANativeTagPage: never native, never the cookie-bearing web view.
    @Test fun lookalikeHostsGoToTheSystemBrowser() {
        listOf(
            "https://archiveofourown.org.evil.example/tags/Fluff/works",
            "https://archiveofourown.org.evil.com/tags/Fluff/works",
            "https://fakearchiveofourown.org/works/123",
            "https://ao3.org.evil.example/users/someone"
        ).forEach { assertEquals(it, OpenSystemBrowser(it), router.openAO3Link(it)) }
    }

    // iOS AppRouterTests.userLinkRoutesToNativeAuthorWithoutChangingTabs, authorWorksLinkKeepsItsNativeProfileRoute
    @Test fun userLinksRouteToTheNativeAuthor() {
        assertEquals(OpenAuthor(AO3AuthorRoute("someone")), router.openAO3Link("https://archiveofourown.org/users/someone"))
        assertEquals(OpenAuthor(AO3AuthorRoute("someone")), router.openAO3Link("https://archiveofourown.org/users/someone/works"))
        assertEquals(
            Navigation.Push(Routes.authorProfile("someone")),
            router.navigation(OpenAuthor(AO3AuthorRoute("someone")), onAccountSheet = false, isDemo = false)
        )
    }

    // iOS AppRouterTests.percentEncodedPseudLinkRoutesToExactNativePseud
    @Test fun percentEncodedPseudLinkKeepsTheExactPseud() {
        val action = router.openAO3Link("https://archiveofourown.org/users/Avery_Archive/pseuds/Avery%20Writes")
        assertEquals(OpenAuthor(AO3AuthorRoute("Avery_Archive", "Avery Writes")), action)
        assertEquals(
            Navigation.Push(Routes.authorProfile(AO3AuthorRoute("Avery_Archive", "Avery Writes"))),
            router.navigation(action, onAccountSheet = false, isDemo = false)
        )
    }

    // iOS AppRouterTests.nonAuthorUserPageFallsBackToWebWithoutChangingTabs
    @Test fun nonAuthorUserPageFallsBackToTheWebView() {
        val url = "https://archiveofourown.org/users/someone/readings"
        assertEquals(OpenInAppWeb(url), router.openAO3Link(url))
        assertEquals(Navigation.Push(Routes.webFallback(url)),
            router.navigation(OpenInAppWeb(url), onAccountSheet = false, isDemo = false))
    }

    // iOS AppRouterTests.httpAO3TagLinkUsesTrustedCanonicalURL
    @Test fun httpAO3LinksUseTheCanonicalHttpsAddress() {
        assertEquals(OpenTagWorks("Fluff"), router.openAO3Link("http://archiveofourown.org/tags/Fluff/works"))
        assertEquals(OpenInAppWeb("https://archiveofourown.org/series/77"), router.openAO3Link("http://archiveofourown.org/series/77"))
        assertEquals(OpenInAppWeb("https://archiveofourown.org/works/1"), router.open("http://archiveofourown.org/works/1"))
    }

    // iOS AppRouterTests.shortHostUsesNativeAuthorAndTagRoutes
    @Test fun shortHostUsesNativeRoutesAndTheFullHostForTheWeb() {
        assertEquals(OpenAuthor(AO3AuthorRoute("someone")), router.openAO3Link("https://ao3.org/users/someone"))
        assertEquals(OpenTagWorks("Fluff"), router.openAO3Link("https://ao3.org/tags/Fluff"))
        assertEquals(OpenWork(9, null), router.openAO3Link("http://ao3.org/works/9"))
        assertEquals(OpenInAppWeb("https://archiveofourown.org/series/77?page=2#top"),
            router.openAO3Link("http://ao3.org/series/77?page=2#top"))
    }

    // iOS AppRouterTests.malformedAndNonAO3UserURLsAreNotAuthorRoutes
    @Test fun malformedAndNonAO3UserUrlsAreNotAuthorRoutes() {
        assertNull(router.authorRoute("https://archiveofourown.org/users/login"))
        assertNull(router.authorRoute("https://example.com/users/someone"))
        assertNull(router.authorRoute("http://archiveofourown.org/users/someone"))
    }

    // iOS AppRouterTests.openRejectsNonHTTPSchemes and AppRouterM19Tests.unguardedURLSinkIsClosed
    @Test fun openRefusesNonHttpAndExternalisesNonAO3() {
        listOf("javascript:alert(1)", "data:text/html,<html>", "file:///etc/passwd", "intent://x#Intent;end",
            "JavaScript:alert(1)", "chapter2.xhtml", "#footnote-1", "   ", "")
            .forEach { assertEquals(it, Refuse, router.open(it)) }
        assertEquals(OpenSystemBrowser("https://evil.com"), router.open("https://evil.com"))
        assertEquals(OpenSystemBrowser("http://example.org"), router.open("http://example.org"))
        // Positive control: an AO3 https page still opens in the app, so the refusals above
        // can't pass against a router that refuses everything.
        assertEquals(OpenInAppWeb("https://archiveofourown.org/works/1"), router.open("https://archiveofourown.org/works/1"))
        // openAO3Link falls through to the same sink.
        listOf("javascript:alert(1)", "javascript://archiveofourown.org/works/123", "file://archiveofourown.org/works/123")
            .forEach { assertEquals(it, Refuse, router.openAO3Link(it)) }
    }

    /** A port is not AO3 (iOS `AO3Link`), so it never opens a native screen. */
    @Test fun anExplicitPortIsNeverNative() {
        assertFalse(router.openAO3Link("https://archiveofourown.org:8443/works/123") is OpenWork)
        assertEquals(OpenSystemBrowser("http://archiveofourown.org:8080/works/1"),
            router.openAO3Link("http://archiveofourown.org:8080/works/1"))
    }

    // iOS AppRouterTests.workLinkWaitsForWebsiteOrAccountSheetToDismiss and
    // openingAURLFromAccountWaitsForAccountDismissal: from Account, leave it first.
    @Test fun fromTheAccountSheetLinksLeaveTheSheetFirst() {
        assertEquals(
            Navigation.LeaveAccount(Routes.Home,
                Routes.workDetail(NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.Ao3WorkId(123)))),
            router.navigation(OpenWork(123, null), onAccountSheet = true, isDemo = false)
        )
        assertEquals(Navigation.LeaveAccount(Routes.Home, Routes.authorProfile("someone")),
            router.navigation(OpenAuthor(AO3AuthorRoute("someone")), onAccountSheet = true, isDemo = false))
        assertEquals(Navigation.LeaveAccount(Routes.Home, Routes.tagWorks("Fluff")),
            router.navigation(OpenTagWorks("Fluff"), onAccountSheet = true, isDemo = false))
        val url = "https://archiveofourown.org/comments/42"
        val (root, route) = Routes.externalWebJump(url)
        assertEquals(Navigation.LeaveAccount(root, route),
            router.navigation(OpenInAppWeb(url), onAccountSheet = true, isDemo = false))
    }

    /** The fixture-only demo never launches the phone's browser; refusals never navigate. */
    @Test fun systemBrowserAndRefusalNavigation() {
        assertEquals(Navigation.External("https://example.org/a"),
            router.navigation(OpenSystemBrowser("https://example.org/a"), onAccountSheet = false, isDemo = false))
        assertEquals(Navigation.External("https://example.org/a"),
            router.navigation(OpenSystemBrowser("https://example.org/a"), onAccountSheet = true, isDemo = false))
        assertEquals(Navigation.None,
            router.navigation(OpenSystemBrowser("https://example.org/a"), onAccountSheet = false, isDemo = true))
        assertEquals(Navigation.None, router.navigation(Refuse, onAccountSheet = false, isDemo = false))
        // AO3 pages still open in the demo: the web view answers them from fixtures.
        assertEquals(Navigation.Push(Routes.webFallback("https://archiveofourown.org/series/1")),
            router.navigation(OpenInAppWeb("https://archiveofourown.org/series/1"), onAccountSheet = false, isDemo = true))
    }

    /** iOS `canonicalAO3URL`: https and the full host, everything else exactly as written. */
    @Test fun canonicalAO3Url() {
        assertEquals("https://archiveofourown.org/tags/Naruto%20*a*%20Manga/works?page=2#x",
            router.canonicalAO3Url("http://ao3.org/tags/Naruto%20*a*%20Manga/works?page=2#x"))
        assertEquals("https://www.archiveofourown.org/works/1", router.canonicalAO3Url("http://www.archiveofourown.org/works/1"))
        // Not AO3: unchanged, whatever it is.
        assertEquals("http://example.org/a", router.canonicalAO3Url("http://example.org/a"))
        assertEquals("http://archiveofourown.org:8080/a", router.canonicalAO3Url("http://archiveofourown.org:8080/a"))
    }

    /**
     * Android difference: the native tag screen takes a name only, so a tag link with a query
     * keeps its exact address in the web view, on the works listing (iOS `worksListing`).
     */
    @Test fun tagLinksWithAQueryKeepTheirAddressInTheWebView() {
        assertEquals(OpenInAppWeb("https://archiveofourown.org/tags/Fluff/works?page=2"),
            router.openAO3Link("https://archiveofourown.org/tags/Fluff/works?page=2"))
        assertEquals(OpenInAppWeb("https://archiveofourown.org/tags/Naruto%20*a*%20Manga/works?page=2"),
            router.openAO3Link("https://archiveofourown.org/tags/Naruto%20*a*%20Manga/?page=2"))
        assertEquals(OpenInAppWeb("https://archiveofourown.org/tags/Fluff/bookmarks?page=2"),
            router.openAO3Link("https://archiveofourown.org/tags/Fluff/bookmarks?page=2"))
        // A fragment is not a query: still native.
        assertEquals(OpenTagWorks("Fluff"), router.openAO3Link("https://archiveofourown.org/tags/Fluff#top"))
    }
}
