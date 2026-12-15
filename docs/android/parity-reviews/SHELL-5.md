# SHELL-5 — AO3 link parser and app-wide router

## What changed and why

iOS sends every tapped link through `AppRouter` (`App/AppRouter.swift`: `open`, `openAO3Link`,
`canonicalAO3URL`, `authorRoute(for:)`) using the `AO3Link` parser (`App/AO3Link.swift`).
Android had a reader-only classifier (`reader/ReaderLinkHandler.kt`) that knew only
`archiveofourown.org`, dropped chapter ids and pseuds, opened a work for any path containing
`works` (so `/works/123/bookmarks` opened the work), had no port check and no series/search/
collection kinds. Every other screen opened links its own way: the system browser
(`LocalUriHandler`, `ACTION_VIEW`), or a direct push of the web fallback.

- **`app/AO3Link.kt`** (new): port of `AO3Link`. http(s) only, host `ao3.org`,
  `archiveofourown.org` or a subdomain, no port. Kinds: work (with chapter), series, user/pseud,
  tag (unmunged), search, collection, other AO3, not AO3. The path alone names the page; each
  segment is percent-decoded once, strictly, after splitting (as Swift's
  `split` + `removingPercentEncoding`).
- **`app/AO3LinkRouter.kt`** (new): the pure router.
  - `open(url)` = iOS `open`: refuse anything not http(s); canonicalise; AO3 https -> in-app web
    view; anything else -> system browser.
  - `openAO3Link(url)` = iOS `openAO3Link`: not AO3 -> `open`; work -> native Work Detail;
    account/pseud page -> native author (pseud kept); tag -> native tag works; everything else
    (series, search, collections, account pages, comments) -> `open`.
  - `canonicalAO3Url` = iOS `canonicalAO3URL`; `tagWorksListing` = iOS
    `AO3TagWorksRequest.worksListing`.
  - `navigation(action, onAccountSheet, isDemo)`: the decision as navigation, so it is tested
    without a NavController.
  - `AO3LinkOpener` + `LocalAO3LinkOpener`: the app-wide entry point (iOS reads `AppRouter` from
    the environment). `AppNavHost` provides it around both the main graph and the Account sheet.
- **Call sites now going through the router**
  - Reader text links (`ReaderScreen.onExternalLink` -> `openAO3Link`), as iOS
    `ReadiumReaderView`. The old classifier (`reader/ReaderLinkHandler.kt`) is deleted.
  - Links in AO3 rich text (author bio, `ui/components/AO3RichText.kt`) -> `openAO3Link`, as iOS
    `AO3RichTextView`.
  - Work Detail: summary "notes" link, "Open on AO3"/source and the chapter-index web button ->
    `open` (iOS `router.open`); they went to the system browser.
  - Comments (cut-off "read on AO3"), inbox (`openExternalWeb`), author screens, collections,
    challenges (`onOpenExternal`, which launched the system browser for AO3 pages), search,
    Browse fallbacks and series forms -> `open`, replacing direct `webFallback` pushes.
  - About (`account/AboutScreen.kt`) -> `open` (all its links are GitHub, so the system browser).

Comment bodies and work summaries are plain text on both platforms (iOS draws them with `Text`,
not `AO3RichTextView`), so they have no inline links to route; their link buttons are covered
above.

## Tests added

- `app/AO3LinkTest.kt`: ports `KudosTests/AO3LinkTests` (`recognizedRoutes`,
  `rejectsOtherOrigins`, `unsupportedPathsStayOnAO3`) and `AppRouterTests.unmungesTagSlug`, plus
  query/fragment, host case, explicit port (including `:443`), strict decoding and loose (raw
  space) links.
- `app/AO3LinkRouterTest.kt`: ports the link cases of `KudosTests/AppRouterTests`
  (`tagLinkRoutesToNativeTagWorks`, `encodedSlashTagInfoURLBecomesAWorksListing`,
  `workLinksPresentDetailWithoutChangingTabs`, `seriesAndSearchLinksKeepTheWebsiteFallback`,
  `lookalikeTagHostFallsBackToOpenInsteadOfNativeTagWorks`,
  `lookalikeHostIsNotRoutedAsANativeTagPage`, `userLinkRoutesToNativeAuthorWithoutChangingTabs`,
  `authorWorksLinkKeepsItsNativeProfileRoute`, `percentEncodedPseudLinkRoutesToExactNativePseud`,
  `nonAuthorUserPageFallsBackToWebWithoutChangingTabs`, `httpAO3TagLinkUsesTrustedCanonicalURL`,
  `shortHostUsesNativeAuthorAndTagRoutes`, `malformedAndNonAO3UserURLsAreNotAuthorRoutes`,
  `openRejectsNonHTTPSchemes`, `workLinkWaitsForWebsiteOrAccountSheetToDismiss`,
  `openingAURLFromAccountWaitsForAccountDismissal`) and `AppRouterM19Tests.unguardedURLSinkIsClosed`
  (with its positive control). Also the Account-sheet and demo navigation, canonicalisation, and
  the tag-with-query difference below.
- `reader/ReaderLinkHandlerTest.kt`: rewritten against the router, keeping every old reader case
  and adding chapter ids, pseuds, `ao3.org`/http, series, a work's bookmarks page, a lookalike
  host and `javascript:`/`intent:` refusals. REGRESSION_TEST_MATRIX "Network + path boundaries
  (WP-B)" lookalike hosts are covered here and in the two app tests (the matrix doc itself is
  outside `android/` and was not edited).

All addresses in tests are invented; nothing is fetched.

## Decisions (and how to reverse them)

1. **Series, collection and search links open the in-app web view, not a native screen.** The
   audit scope says "native work/author/tag/series screens", but iOS `openAO3Link` deliberately
   keeps series on the website (`seriesAndSearchLinksKeepTheWebsiteFallback`), and collections
   likewise, even though both platforms have native series and collection screens. Android
   follows iOS. To route series natively, add a `Kind.Series` branch in
   `AO3LinkRouter.openAO3Link` returning a new action that navigates to
   `Routes.seriesWorks(canonicalUrl)`; same for collections with `Routes.ao3CollectionDetail`.
   Worth an owner decision for both platforms together.
2. **Tag links with a query stay in the web view.** iOS `AO3TagWorksRequest` keeps the whole URL
   (query included) in its native list; Android's native tag screen takes only a name, so a
   query (`?page=2`, sorting, filters) would be lost. Such links open the tag's works listing in
   the web view, exactly as the old Android classifier did. Reverse by returning
   `OpenTagWorks` regardless of the query in `openAO3Link` once the tag screen accepts a URL.
3. **The chapter of a work link is parsed and carried but not used yet.** `OpenWork.chapterId`
   reaches the navigation step; `WorkDetailSource.Ao3WorkId` has no chapter, so Work Detail opens
   at the work (iOS `LinkedChapterTarget` opens the reader at that chapter). Follow-up for the
   Works/Reader area: add the chapter to `WorkDetailSource.Ao3WorkId` and the reader launch.
4. **The tab does not change.** iOS pushes work and author links on the current stack (or a
   sheet) and opens the website as a root sheet without changing tabs, but switches to Browse for
   a tag. Android pushes every native screen and the web view on the current stack (the reader
   already did this for tags); from the Account sheet it leaves the sheet first, to Home for
   native screens and to Browse for web pages (`Routes.externalWebJump`, unchanged). To switch to
   Browse for tags, return `LeaveAccount(Routes.Browse, ...)` style navigation for
   `OpenTagWorks` in `AO3LinkRouter.navigation` and handle it with `navigateShellRoot`.
   `openExternalWeb` (inbox, dashboard, preferences, login) used to switch to Browse on the main
   graph too; it now stays on the current tab, matching iOS `open`.
5. **Rich-text links: `http` AO3 links stay in the app.** iOS `AO3RichTextView` hands only
   https AO3 links to `openAO3Link` and gives `http://archiveofourown.org` or `ao3.org` links to
   the system. Android sends every rich-text link to `openAO3Link`, which canonicalises them to
   https and keeps them in the app. Reverse by checking `AO3BrowseUrls.isAo3Url` in
   `AO3RichText` and calling `open` for the rest.
6. **Demo mode never launches the system browser**, through `AO3WebUrlPolicy.mayOpenExternal`.
   The reader's and About's own openers had no such guard, so in the debug-only demo the About
   screen's GitHub links now do nothing. AO3 pages still open in the web view, which answers
   from fixtures.
7. **Filter-panel deferral and linked-work login hand-off are not ported.** iOS queues a link
   while the Search/Library filter inspector is dismissing, and keeps a restricted work's chapter
   across a login sheet. Android's filters are screen-local sheets and Work Detail handles its own
   login, so there is no shared state to queue against.
8. **An explicit port** (`archiveofourown.org:8443`) is not AO3 for the parser, exactly as iOS;
   as with iOS `isAO3URL`, an https link with such a port still opens in the web view (whose own
   policy allows it), never natively.

## Open owner question

- **Android VIEW intent filter for AO3 hosts** (scope's optional part): not added;
  `AndroidManifest.xml` is untouched. If wanted, add an `ACTION_VIEW` filter for `https` (and
  `http`) on `archiveofourown.org`, `*.archiveofourown.org` and `ao3.org` (without
  `autoVerify`, since the app cannot own those domains, so Android will show a chooser), and in
  `MainActivity` hand `intent.data` to `AO3LinkOpener.openAO3Link` when `AO3Link(url).kind` is
  not `NotAO3` (iOS `ContentView.onOpenURL`), before `ExternalFileImport`.

## Not done here (other areas)

- iOS Search runs `openAO3Link` when an AO3 address is typed into the search field
  (`SearchView.runSearch`). Android search does not; a Find-area follow-up.
- Links tapped inside the in-app web view still follow `AO3WebUrlPolicy` only; whether they
  should open native screens was not compared with iOS `BrowserModel`.

## Could not check / device-only

No local Android SDK: compile, unit tests and lint ran only on CI. On a phone, check:
tapping work, chapter, series, collection, tag and pseud links in a book's text and an author
bio; Work Detail's "notes", "Open on AO3" and chapter-index buttons now open the in-app web view
rather than the browser; inbox and comment "read on AO3" links from the Account sheet land on
Browse's web view; a non-AO3 link opens the browser; the About screen's links.

## CI

See the final commit's Android run (recorded in the package report).
