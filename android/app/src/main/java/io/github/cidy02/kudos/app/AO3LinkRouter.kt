package io.github.cidy02.kudos.app

import androidx.compose.runtime.staticCompositionLocalOf
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseUrls
import io.github.cidy02.kudos.web.AO3WebUrlPolicy
import io.github.cidy02.kudos.works.WorkDetailSource

/** What a tapped link should do. Decided by [AO3LinkRouter]; carried out by `AppNavHost`. */
sealed interface AO3LinkAction {
    /**
     * A work on AO3 -> its native page. [chapterId] is kept from a chapter link
     * (iOS `pendingWorkLink.chapterID`), so Read opens the reader at that chapter.
     */
    data class OpenWork(val workId: Long, val chapterId: Long?) : AO3LinkAction

    /** An account or pseud page -> the native author screen, keeping the pseud. */
    data class OpenAuthor(val route: AO3AuthorRoute) : AO3LinkAction

    /** A tag's info or works page -> the native tag works list, titled with the readable name. */
    data class OpenTagWorks(val tag: String) : AO3LinkAction

    /** Any other AO3 https page -> the app's own web view, which shares the AO3 sign-in. */
    data class OpenInAppWeb(val url: String) : AO3LinkAction

    /** Any other http(s) address -> the phone's browser, never the AO3 web view. */
    data class OpenSystemBrowser(val url: String) : AO3LinkAction

    /** `javascript:`, `data:`, `file:`, `intent:`, a relative link, nothing -> ignored. */
    data object Refuse : AO3LinkAction
}

/**
 * The app-wide link router: port of iOS `AppRouter.open(_:)`, `openAO3Link(_:)` and
 * `canonicalAO3URL(_:)` (`App/AppRouter.swift`). Pure, so every decision is unit-tested;
 * [AO3LinkOpener] in `AppNavHost` carries the decision out.
 */
object AO3LinkRouter {
    /**
     * iOS `open(_:)`: the scheme and host gate for every address the app opens. Only
     * http(s) is opened at all. An AO3 https page (after [canonicalAO3Url]) stays in the
     * in-app web view; anything else goes to the system browser, so it never shares the
     * AO3 cookies.
     */
    fun open(url: String): AO3LinkAction {
        val trimmed = url.trim()
        val scheme = trimmed.substringBefore(':', missingDelimiterValue = "").lowercase()
        if (scheme != "http" && scheme != "https") return AO3LinkAction.Refuse
        val destination = canonicalAO3Url(trimmed)
        return if (AO3BrowseUrls.isAo3Url(destination)) AO3LinkAction.OpenInAppWeb(destination)
        else AO3LinkAction.OpenSystemBrowser(destination)
    }

    /**
     * iOS `openAO3Link(_:)`: an AO3 link goes to the matching native screen where one
     * exists (a work, an account or pseud, a tag), and to [open] for everything else
     * (series, search, collections, account pages, comments). A link that isn't AO3's is
     * handed to [open] unchanged.
     *
     * Android difference: the native tag screen takes a tag name only, so a tag link that
     * carries a query (`?page=2`, sorting, filters) keeps its exact address in the web view,
     * on the tag's works listing (iOS `AO3TagWorksRequest.worksListing`).
     */
    fun openAO3Link(url: String): AO3LinkAction {
        val trimmed = url.trim()
        val kind = AO3Link(trimmed).kind
        if (kind == AO3Link.Kind.NotAO3) return open(trimmed)
        if (kind is AO3Link.Kind.Work) return AO3LinkAction.OpenWork(kind.id, kind.chapterId)
        val destination = canonicalAO3Url(trimmed)
        authorRoute(destination)?.let { return AO3LinkAction.OpenAuthor(it) }
        if (kind is AO3Link.Kind.Tag && AO3BrowseUrls.isAo3Url(destination)) {
            val hasQuery = AO3Link.parse(destination)?.rawQuery != null
            if (!hasQuery && kind.name.isNotBlank()) return AO3LinkAction.OpenTagWorks(kind.name)
            return open(tagWorksListing(destination))
        }
        return open(destination)
    }

    /** iOS `AppRouter.authorRoute(for:)`: a verified https AO3 account/pseud page, or null. */
    fun authorRoute(url: String): AO3AuthorRoute? =
        if (AO3BrowseUrls.isAo3Url(url)) AO3AuthorRoute.fromUrl(url) else null

    /**
     * iOS `canonicalAO3URL(_:)`: an AO3 link (see [AO3Link]) is made https, and `ao3.org`
     * becomes `archiveofourown.org`. The path, query and fragment are kept exactly as
     * written. Anything that isn't an AO3 link is returned unchanged.
     */
    fun canonicalAO3Url(url: String): String {
        if (AO3Link(url).kind == AO3Link.Kind.NotAO3) return url
        val uri = AO3Link.parse(url) ?: return url
        val host = uri.host ?: return url
        return rebuild(uri, host = if (host.equals("ao3.org", ignoreCase = true)) "archiveofourown.org" else host,
            rawPath = uri.rawPath.orEmpty())
    }

    /**
     * iOS `AO3TagWorksRequest.worksListing(for:)`: a tag's info page (`/tags/<name>`) lists no
     * works, so its works listing is one path segment further on. Built from the original,
     * still-encoded path so AO3's `*a*` and percent escapes survive. Other tag pages are kept.
     */
    internal fun tagWorksListing(url: String): String {
        if (AO3Link(url).kind !is AO3Link.Kind.Tag) return url
        val uri = AO3Link.parse(url) ?: return url
        val rawPath = uri.rawPath.orEmpty()
        if (rawPath.split('/').count { it.isNotEmpty() } != 2) return url
        return rebuild(uri, host = uri.host ?: return url,
            rawPath = if (rawPath.endsWith("/")) "${rawPath}works" else "$rawPath/works")
    }

    /** https, then [uri]'s own user info, [host], [rawPath], query and fragment, all as written. */
    private fun rebuild(uri: java.net.URI, host: String, rawPath: String): String = buildString {
        append("https://")
        uri.rawUserInfo?.let { append(it).append('@') }
        append(host)
        append(rawPath)
        uri.rawQuery?.let { append('?').append(it) }
        uri.rawFragment?.let { append('#').append(it) }
    }

    /** Where in the app a link action leads; pure, so it is tested without a NavController. */
    sealed interface Navigation {
        /** Push [route] on the current tab's stack: the tab doesn't change (iOS keeps the selection). */
        data class Push(val route: String) : Navigation

        /** From the Account sheet: close it, go to [rootRoute], then push [route]. */
        data class LeaveAccount(val rootRoute: String, val route: String) : Navigation

        /** Hand [url] to the system browser. */
        data class External(val url: String) : Navigation

        /** Do nothing. */
        data object None : Navigation
    }

    /**
     * Turns [action] into navigation. On the Account sheet (which hosts only account routes)
     * native pages open on Home, as `native:profile` does, and web pages on Browse, as
     * [Routes.externalWebJump] does; iOS likewise dismisses Account before a work or web link.
     * In the fixture-only demo the system browser is never launched
     * ([AO3WebUrlPolicy.mayOpenExternal]).
     */
    fun navigation(action: AO3LinkAction, onAccountSheet: Boolean, isDemo: Boolean): Navigation {
        fun nativeScreen(route: String) =
            if (onAccountSheet) Navigation.LeaveAccount(Routes.Home, route) else Navigation.Push(route)
        return when (action) {
            is AO3LinkAction.OpenWork -> nativeScreen(
                Routes.workDetail(
                    NavArgCodecs.encodeWorkDetailSource(WorkDetailSource.Ao3WorkId(action.workId)),
                    linkedChapterId = action.chapterId
                )
            )
            is AO3LinkAction.OpenAuthor -> nativeScreen(Routes.authorProfile(action.route))
            is AO3LinkAction.OpenTagWorks -> nativeScreen(Routes.tagWorks(action.tag))
            is AO3LinkAction.OpenInAppWeb ->
                if (onAccountSheet) Routes.externalWebJump(action.url).let { (root, route) -> Navigation.LeaveAccount(root, route) }
                else Navigation.Push(Routes.webFallback(action.url))
            is AO3LinkAction.OpenSystemBrowser ->
                if (AO3WebUrlPolicy.mayOpenExternal(action.url, isDemo)) Navigation.External(action.url)
                else Navigation.None
            AO3LinkAction.Refuse -> Navigation.None
        }
    }
}

/**
 * Opens links from anywhere in the app through [AO3LinkRouter] (iOS `AppRouter`, read from
 * the environment). Provided by `AppNavHost` around both the main graph and the Account sheet.
 */
interface AO3LinkOpener {
    /** iOS `router.open(_:)`: in-app web view for AO3, system browser for other http(s). */
    fun open(url: String)

    /** iOS `router.openAO3Link(_:)`: native screen where one exists, else [open]. */
    fun openAO3Link(url: String)
}

/** Outside `AppNavHost` (previews, isolated tests) there is nowhere to navigate: links do nothing. */
val LocalAO3LinkOpener = staticCompositionLocalOf<AO3LinkOpener> {
    object : AO3LinkOpener {
        override fun open(url: String) = Unit
        override fun openAO3Link(url: String) = Unit
    }
}
