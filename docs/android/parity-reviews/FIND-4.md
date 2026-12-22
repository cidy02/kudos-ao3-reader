# FIND-4: Authenticated Browse reads and refresh semantics (row A-049)

Branch `claude/android-parity-find-4`, cut from `origin/claude/android-parity-wave2` at 5d550d20.
Policy followed: `docs/AO3_NETWORKING_POLICY.md` (maintenance hold, pacing, coordinator, "an
authenticated refusal is never retried anonymously") and iOS `AGENTS.md` rule 10.

## What changed and why

| Area | Android before | Android now | iOS followed |
| --- | --- | --- | --- |
| Fandom and tag works reads | always anonymous (`AO3SearchRepository.searchTagWorks` used `client.get`), so restricted works never showed when signed in | read in the reader's session when signed in, through the same `fetch` Search uses; signed out stays anonymous; a signed-in refusal (expired session) is shown with Try Again, never read again anonymously (repository and screen; the screen part fixed in review round 1) | `NativeBrowseView.swift` `FandomWorksView.load` / `TagWorksView.load` pass `auth.authenticatedRequest()` to `AO3Client.fandomWorksPage` / `worksPage(at:filters:page:request:)` |
| Family union | ids resolved anonymously, union search already authenticated | unchanged (matches iOS) | `AO3Client.fandomFilterID(for:)` uses plain `getHTML`; the union `search` passes the request |
| Browse root pull | `loadNow()`: media index again, then every category through the 7-day catalog, so a pull usually showed the same cached lists; no hold lift; a failed read replaced the cards with the error | `BrowseCatalogLoader.refreshRoot`: lifts the maintenance hold (`invalidateCachedResponses`), reads the media index again, then reads the visible categories (or the first four when none is visible) past the catalog's freshness; a failed media-index read keeps the categories on screen, a failed category keeps its list | `MediaBrowserView.swift` `.refreshable { invalidateCachedResponses(); refresh() }`, `refresh()`; `FandomCatalog.swift` `refresh(_:)`, `fetch(_:onlyStale:)` |
| In-flight categories | the first-open prefetch and a pull could ask for the same category at once | one read per category at a time; at most 2 category pages at once per loader, across passes (Android's existing width; one gate per loader since review round 1) | `FandomCatalog.inFlight` |
| Fandom list (category) pull | bypassed the catalog already | also lifts the maintenance hold | `FandomListView.swift` `.refreshable` |
| Fandom/tag works pull | reloaded the page on screen | also lifts the maintenance hold | `NativeBrowseView.swift` `.refreshable` |
| Session changes on a works page | none (page kept; it was anonymous) | `FandomWorksSessionChange`: a page read as one account is cleared and page 1 read again when another account or nobody is signed in; a page read signed out stays shown while it is read again after a sign-in; a session refresh for the same account reads nothing; a read the session fenced (`getAuthenticated` throws when the generation moves) is asked again instead of leaving the page loading; an expired session (`AO3AuthState.Expired`) clears a page read as the account and shows "Your AO3 session expired. Please log in again." with Try Again, reading nothing; while the generation has moved but the auth state has not caught up, nothing read as the account is cleared or asked again | none on iOS (see possible iOS bugs) |
| Catalog file writes | each category read saved the file as it had read it before its request, so two reads at once lost one list | writes are serialised and merge with the file as it is | iOS keeps entries in memory on the main actor |

"Drop cached responses": iOS empties its `URLCache`. Android has no HTTP cache for Browse
(`AO3PageCache` serves series, inbox and author pages only, and iOS does not clear its author cache
on a pull either), so the Android entry point lifts the hold and the caller bypasses the catalog.
`AO3BrowseRepository.invalidateCachedResponses()` forwards to `AO3Client.invalidateCachedResponses()`,
which `OkHttpAO3Client` already implemented as the coordinator's hold lift; the app's authenticated
client reads through that same client, so one lift covers both. `AO3RequestCoordinator.kt` needed no
change.

Files: `network/ao3/search/AO3SearchRepository.kt`, `network/ao3/browse/AO3BrowseRepository.kt`,
`browse/BrowseScreen.kt`, `browse/FandomListScreen.kt`, `browse/FandomWorksScreen.kt`,
`app/AppNavHost.kt` (passes the auth state), new `browse/BrowseCatalogLoader.kt`,
new `browse/FandomWorksSessionChange.kt`.

## Tests added

- `AO3BrowseRepositoryTest` (FandomWorksURLTests / FandomCatalogCacheTests neighbours; the URL and
  staleness cases themselves were already ported in `AO3FandomWorksUrlTest` and the existing cache
  tests): signed-in fandom works and tag works (name and full address) go through the session and
  never the public client; signed out stays anonymous; a signed-in refusal is not read again
  anonymously; a family resolves ids anonymously and reads the union in the session;
  `readingAccount`; `invalidateCachedResponses` reaches the client; two categories saved at once
  both stay in the catalog.
- `BrowseCatalogLoaderTest` mirrors `MediaBrowserView.refresh()` + `FandomCatalog.refresh` /
  `loadMissing` (iOS has no unit test of the view's refresh; staleness is
  `FandomCatalogCacheTests.stalenessHonorsMaxAge`, the hold lift `AO3MaintenanceTests`): the pull lifts
  the hold before the media-index read; visible categories are read past a fresh catalog and others
  are not; first four when none is visible; a failed pull keeps the categories (no error), with
  nothing on screen it returns the error; a failed category keeps its list; a card with no list is
  loaded as on first open; first open reads only missing or stale categories; no category is asked
  for twice at once; leaving Browse frees every held category; at most two at once; a category with
  no index is never asked; end to end through a real `OkHttpAO3Client` with a local interceptor, a
  maintenance hold fails reads fast with no request and the pull's probe gets through.
- `FandomWorksSessionChangeTest`: showing a page again reads nothing; first open loads; a load left
  mid-way restarts; same-account refresh reads nothing; sign-out clears a signed-in page (also when
  shown again); another account clears even mid-reload; sign-in reloads a signed-out page and keeps
  it shown; a fenced signed-in read is asked again; a signed-out read in flight is asked again after
  a sign-in and left alone while signed out; no page and nothing in flight reads nothing.

All fakes answer locally; nothing contacts AO3.

## Decisions (and how to reverse them)

1. **After a pull, categories with no list in memory that were not just refreshed are loaded as on
   first open** (no request while their cached list is fresh). iOS loads Browse only when it has no
   categories, so a category whose first read failed stays without counts until Browse is rebuilt.
   To match iOS exactly, drop the final `loadMissing` call in `BrowseCatalogLoader.refreshRoot`.
2. **A page read as an account is cleared (skeleton) and page 1 read again when the account changes
   or signs out**, rather than kept on screen while reloading. Rule 10's "never blank" yields to "one
   account's page must not show under another". Signed-out pages are kept while reloading after a
   sign-in. To keep every page on screen instead, map `ClearAndReload` to the `ReloadKeepingPage`
   branch in `FandomWorksScreen`.
3. **A session refresh for the same account (generation moves, same username) reads nothing** unless
   a read was in flight, because the page is that account's. To reload on every generation change,
   return `ReloadKeepingPage` when the generation differs from the page's `sessionGeneration`.
4. **The works page's pull keeps reloading the page on screen**, not page 1 as iOS does (existing
   Android behaviour, kept). Change `refresh()` to read page 1 to match.
5. **`FandomWorksScreen` takes the auth state** (`AO3AuthRepository.state`) besides the generation:
   a sign-in moves the generation when it starts and sets the account later without moving it again,
   so the generation alone missed the end of a sign-in. Remove the `authState` parameter to go back.
6. **"Visible" is the categories laid out in the list** (`LazyListState.layoutInfo.visibleItemsInfo`),
   iOS's `onAppear`/`onDisappear` set. They can differ by a card at the edges.

## Possible iOS bugs (not fixed)

1. `NativeBrowseView.swift` `FandomWorksView` / `TagWorksView`: `.onChange(of: auth.sessionGeneration)`
   only cancels Rank Top 100. The page read with `auth.authenticatedRequest()` stays on screen after
   sign-out or an account switch (restricted works of the previous account included) until the reader
   pages, filters or pulls.
2. `MediaBrowserView.swift`: `.task { if categories.isEmpty { await load() } }` and `refresh()` only
   refreshing visible categories (first four when none is visible yet) mean a category whose first
   `loadMissing` read failed keeps no counts until Browse is rebuilt, and after a failed first load a
   successful pull fills only the first four cards.
3. `FandomFamilyExactCountCache` (both platforms) stores the exact family total from an
   authenticated union, so after signing out the fandom list can show a total that includes
   restricted works. A figure, not a page; left as is on Android for parity.

## Not changed (outside this package)

- Search's pull to refresh does not lift the maintenance hold, and a Search results page kept
  across a sign-out shows the previous account's page (pre-existing, same shape as possible iOS bug 1).
- The Android copy of the networking policy is not edited (rule: only `android/` and this note).

## What I did not verify

- No local Android SDK: compile, lint and tests ran only in GitHub Actions.
- No Compose UI test drives the pull gesture on the Browse root or a session change on a works
  page; the logic is tested through `BrowseCatalogLoader` and `FandomWorksSessionChange`, and the
  screen wiring was read, not run.
- The order of `LaunchedEffect` runs on the first frame and the timing of auth-state emissions
  against `username()` were read from `AO3AuthRepository`, not observed.

## Device-only checks

- Signed in, a tag page shows restricted works that are missing from the same page signed out.
- Sign out (Settings) with a tag page in the back stack, go back: skeleton, then the anonymous page.
- Sign in with a fandom page in the back stack: the page stays and refreshes.
- Pull the Browse root: counts on visible cards update even within the week; offline, the cards stay.
- During AO3 maintenance, with no categories on screen (the error screen), a pull on Browse asks
  once and shows the maintenance message again. With category cards on screen, a pull during
  maintenance asks once and changes nothing on screen, with no message: iOS only logs there too.
- Signed in on a tag page, let the AO3 session expire (or revoke it on AO3 from another device),
  then tap Next: "Your AO3 session expired. Please log in again." with Try Again, and no page.
  Sign in again: the page loads in the session.

## CI

- Run 50878040497 (Android workflow) on 645ac4f8, the last code commit:
  - "Kokoro v1.0 variant (build and unit tests)": passed (`assembleDebug testDebugUnitTest`, every
    unit test, the new ones included).
  - "Build and unit tests" (`./gradlew build --continue`): 5,422 tests, 1 failed, 10 skipped. The one
    failure is `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`
    (a 5 s flow timeout in cover-art backup, on the LESSONS.md flaky list, outside this package).
    Lint and `assembleRelease` ran and passed.
  - Gate: passes (nothing outside the flaky list failed). Not rerun.
- Run 50875750320 (the first push) failed to compile one test (`Path` is `Iterable`, so `+=` on a
  list of paths meant `plus`); fixed in 645ac4f8.
- The final commit adds only this note (`docs/`), which the Android workflow's path filter skips.
